defmodule SaffronServer.Gateway.Selection do
  @moduledoc """
  Bounded gateway candidate selection and local health tracking.
  """

  use GenServer

  alias SaffronServer.Bootstrap
  alias SaffronServer.Config
  alias SaffronServer.Config.Service
  alias SaffronServer.Core.GatewayRecord

  @health_rank %{
    healthy: 0,
    candidate: 1,
    unknown: 2,
    degraded: 3,
    cooldown: 4,
    retired: 5
  }

  defmodule Candidate do
    @moduledoc false

    @enforce_keys [:gateway_id, :service_id, :gateway_record, :health_state]
    defstruct [
      :gateway_id,
      :service_id,
      :gateway_record,
      :health_state,
      :priority_index,
      :cooldown_until_ms,
      :last_success_ms,
      consecutive_failures: 0
    ]

    @type health_state :: :unknown | :candidate | :healthy | :degraded | :cooldown | :retired

    @type t :: %__MODULE__{
            gateway_id: String.t(),
            service_id: String.t(),
            gateway_record: GatewayRecord.t(),
            health_state: health_state(),
            priority_index: non_neg_integer(),
            cooldown_until_ms: non_neg_integer() | nil,
            last_success_ms: non_neg_integer() | nil,
            consecutive_failures: non_neg_integer()
          }
  end

  @type selection_state :: %{
          bootstrap_state: :active | :stale | :revoked,
          candidates: %{String.t() => Candidate.t()},
          local_gateway_id: String.t() | nil,
          cooldown_ms: pos_integer(),
          failure_threshold: pos_integer()
        }

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @spec selected_gateway(keyword()) :: {:ok, Candidate.t()} | {:error, atom()}
  def selected_gateway(opts \\ []) do
    GenServer.call(__MODULE__, {:selected_gateway, opts})
  end

  @spec apply_bootstrap(Bootstrap.t(), keyword()) :: :ok
  def apply_bootstrap(%Bootstrap{} = bootstrap, opts \\ []) do
    GenServer.call(__MODULE__, {:apply_bootstrap, bootstrap, opts})
  end

  @spec apply_bootstrap_state(:active | :stale | :revoked) :: :ok
  def apply_bootstrap_state(state) when state in [:active, :stale, :revoked] do
    GenServer.call(__MODULE__, {:apply_bootstrap_state, state})
  end

  @spec report_establishment_success(String.t()) :: :ok
  def report_establishment_success(gateway_id) when is_binary(gateway_id) do
    GenServer.cast(__MODULE__, {:report_success, gateway_id})
  end

  @spec report_useful_delivery(String.t()) :: :ok
  def report_useful_delivery(gateway_id) when is_binary(gateway_id) do
    GenServer.cast(__MODULE__, {:report_success, gateway_id})
  end

  @spec report_failure(String.t()) :: :ok
  def report_failure(gateway_id) when is_binary(gateway_id) do
    GenServer.cast(__MODULE__, {:report_failure, gateway_id})
  end

  @spec new(Bootstrap.t(), keyword()) :: selection_state()
  def new(%Bootstrap{} = bootstrap, opts \\ []) do
    local_gateway_id = Keyword.get(opts, :local_gateway_id)
    cooldown_ms = Keyword.get(opts, :cooldown_ms, 5_000)
    failure_threshold = Keyword.get(opts, :failure_threshold, 2)

    priority_index =
      bootstrap.payload.gateway_priority_list
      |> List.wrap()
      |> Enum.with_index()
      |> Map.new()

    candidates =
      bootstrap.payload.gateway_list
      |> Enum.map(fn %GatewayRecord{} = gateway ->
        candidate = %Candidate{
          gateway_id: gateway.gateway_id,
          service_id: gateway.service_id,
          gateway_record: gateway,
          health_state: :candidate,
          priority_index:
            Map.get(priority_index, gateway.gateway_id, 1_000 + gateway.priority_class)
        }

        {gateway.gateway_id, candidate}
      end)
      |> Map.new()

    %{
      bootstrap_state: :active,
      candidates: candidates,
      local_gateway_id: local_gateway_id,
      cooldown_ms: cooldown_ms,
      failure_threshold: failure_threshold
    }
  end

  @spec apply_bootstrap_to_state(selection_state(), Bootstrap.t(), keyword()) :: selection_state()
  def apply_bootstrap_to_state(state, %Bootstrap{} = bootstrap, opts \\ []) do
    merged =
      new(bootstrap,
        local_gateway_id: state.local_gateway_id,
        cooldown_ms: state.cooldown_ms,
        failure_threshold: state.failure_threshold
      )

    candidates =
      merged.candidates
      |> Enum.map(fn {gateway_id, %Candidate{} = candidate} ->
        previous = Map.get(state.candidates, gateway_id)

        candidate =
          if previous do
            health_state =
              case previous.health_state do
                :retired when state.bootstrap_state in [:stale, :revoked] -> :candidate
                other -> other
              end

            candidate =
              %Candidate{
                candidate
                | health_state: health_state,
                  cooldown_until_ms: previous.cooldown_until_ms,
                  last_success_ms: previous.last_success_ms,
                  consecutive_failures: previous.consecutive_failures
              }

            emit_candidate_state_change(previous, candidate, :bootstrap_replaced)
            candidate
          else
            candidate
          end

        {gateway_id, refresh_candidate(candidate, opts)}
      end)
      |> Map.new()

    retired =
      state.candidates
      |> Enum.reject(fn {gateway_id, _candidate} -> Map.has_key?(candidates, gateway_id) end)
      |> Enum.map(fn {gateway_id, %Candidate{} = candidate} ->
        retired = %Candidate{candidate | health_state: :retired, cooldown_until_ms: nil}
        emit_candidate_state_change(candidate, retired, :bootstrap_replaced)
        {gateway_id, retired}
      end)
      |> Map.new()

    %{
      merged
      | bootstrap_state: Keyword.get(opts, :state, :active),
        candidates: Map.merge(retired, candidates)
    }
  end

  @spec mark_state(selection_state(), :active | :stale | :revoked) :: selection_state()
  def mark_state(state, :active) do
    %{state | bootstrap_state: :active}
  end

  def mark_state(state, state_name) when state_name in [:stale, :revoked] do
    retired =
      Map.new(state.candidates, fn {gateway_id, %Candidate{} = candidate} ->
        retired = %Candidate{candidate | health_state: :retired, cooldown_until_ms: nil}
        emit_candidate_state_change(candidate, retired, :bootstrap_state_retired)
        {gateway_id, retired}
      end)

    %{state | bootstrap_state: state_name, candidates: retired}
  end

  @spec select_candidate(selection_state(), keyword()) :: {:ok, Candidate.t()} | {:error, atom()}
  def select_candidate(state, opts \\ []) do
    state = normalize_cooldowns(state, opts)
    path_family = Keyword.get(opts, :path_family)

    candidates =
      eligible_candidates(state, path_family)
      |> maybe_limit_to_local_candidate(state, opts)

    case candidates do
      [] -> {:error, :no_gateway_candidate}
      [candidate | _rest] -> {:ok, candidate}
    end
  end

  @spec report_success(selection_state(), String.t(), keyword()) :: selection_state()
  def report_success(state, gateway_id, opts \\ []) do
    update_candidate(state, gateway_id, fn %Candidate{} = candidate ->
      %Candidate{} = candidate = refresh_candidate(candidate, opts)

      next_candidate =
        %Candidate{
          candidate
          | health_state: :healthy,
            consecutive_failures: 0,
            cooldown_until_ms: nil,
            last_success_ms: now_ms(opts)
        }

      emit_candidate_state_change(candidate, next_candidate, :report_success)
      next_candidate
    end)
  end

  @spec report_failure(selection_state(), String.t(), keyword()) :: selection_state()
  def report_failure(state, gateway_id, opts \\ []) do
    update_candidate(state, gateway_id, fn %Candidate{} = candidate ->
      %Candidate{} = candidate = refresh_candidate(candidate, opts)
      failures = candidate.consecutive_failures + 1

      next_candidate =
        if failures >= state.failure_threshold do
          %Candidate{
            candidate
            | health_state: :cooldown,
              consecutive_failures: failures,
              cooldown_until_ms: now_ms(opts) + state.cooldown_ms
          }
        else
          %Candidate{candidate | health_state: :degraded, consecutive_failures: failures}
        end

      emit_candidate_state_change(candidate, next_candidate, :report_failure)
      next_candidate
    end)
  end

  @impl true
  def init(%Service{} = service) do
    runtime = Config.current()

    {:ok,
     new(runtime.bootstrap,
       local_gateway_id: Map.get(runtime.gateway.opts, :gateway_id),
       cooldown_ms: Map.get(service.opts, :gateway_selection_cooldown_ms, 5_000),
       failure_threshold: Map.get(service.opts, :gateway_selection_failure_threshold, 2)
     )}
  end

  @impl true
  def handle_call(:status, _from, state) do
    {:reply,
     %{
       bootstrap_state: state.bootstrap_state,
       selected_gateway:
         case select_candidate(state, path_family: "dns-ingress") do
           {:ok, candidate} -> candidate.gateway_id
           _ -> nil
         end,
       candidates:
         Map.new(state.candidates, fn {gateway_id, candidate} ->
           {gateway_id,
            %{
              health_state: candidate.health_state,
              priority_index: candidate.priority_index,
              cooldown_until_ms: candidate.cooldown_until_ms
            }}
         end)
     }, state}
  end

  def handle_call({:selected_gateway, opts}, _from, state) do
    state = normalize_cooldowns(state, opts)
    {:reply, select_candidate(state, opts), state}
  end

  def handle_call({:apply_bootstrap, bootstrap, opts}, _from, state) do
    {:reply, :ok, apply_bootstrap_to_state(state, bootstrap, opts)}
  end

  def handle_call({:apply_bootstrap_state, bootstrap_state}, _from, state) do
    {:reply, :ok, mark_state(state, bootstrap_state)}
  end

  @impl true
  def handle_cast({:report_success, gateway_id}, state) do
    {:noreply, report_success(state, gateway_id)}
  end

  def handle_cast({:report_failure, gateway_id}, state) do
    {:noreply, report_failure(state, gateway_id)}
  end

  defp eligible_candidates(state, path_family) do
    state.candidates
    |> Map.values()
    |> Enum.map(&refresh_candidate(&1, []))
    |> Enum.reject(&(&1.health_state == :retired))
    |> Enum.filter(fn candidate ->
      is_nil(path_family) or path_family in candidate.gateway_record.path_family_set
    end)
    |> Enum.sort_by(fn candidate ->
      {
        Map.fetch!(@health_rank, candidate.health_state),
        candidate.priority_index,
        candidate.gateway_record.priority_class,
        candidate.gateway_id
      }
    end)
  end

  defp normalize_cooldowns(state, opts) do
    %{
      state
      | candidates:
          Map.new(state.candidates, fn {gateway_id, candidate} ->
            {gateway_id, refresh_candidate(candidate, opts)}
          end)
    }
  end

  defp refresh_candidate(
         %Candidate{health_state: :cooldown, cooldown_until_ms: cooldown_until_ms} = candidate,
         opts
       )
       when is_integer(cooldown_until_ms) do
    if cooldown_until_ms <= now_ms(opts) do
      next_candidate =
        %Candidate{
          candidate
          | health_state: :candidate,
            cooldown_until_ms: nil,
            consecutive_failures: 0
        }

      emit_candidate_state_change(candidate, next_candidate, :cooldown_elapsed)
      next_candidate
    else
      candidate
    end
  end

  defp refresh_candidate(candidate, _opts), do: candidate

  defp update_candidate(state, gateway_id, fun) do
    update_in(state.candidates, fn candidates ->
      case Map.fetch(candidates, gateway_id) do
        {:ok, candidate} -> Map.put(candidates, gateway_id, fun.(candidate))
        :error -> candidates
      end
    end)
  end

  defp maybe_limit_to_local_candidate(candidates, %{local_gateway_id: nil}, _opts), do: candidates

  defp maybe_limit_to_local_candidate(candidates, %{local_gateway_id: local_gateway_id}, opts) do
    if Keyword.get(opts, :allow_remote, false) do
      candidates
    else
      Enum.filter(candidates, &(&1.gateway_id == local_gateway_id))
    end
  end

  defp now_ms(opts) do
    Keyword.get(opts, :now_ms, System.monotonic_time(:millisecond))
  end

  defp emit_candidate_state_change(
         %Candidate{gateway_id: gateway_id, health_state: from_state},
         %Candidate{health_state: to_state},
         reason
       )
       when from_state != to_state do
    :telemetry.execute(
      [:saffron_server, :bootstrap, :gateway_candidate_state_change],
      %{count: 1},
      %{gateway_id: gateway_id, from_state: from_state, to_state: to_state, reason: reason}
    )
  end

  defp emit_candidate_state_change(_previous, _next, _reason), do: :ok
end
