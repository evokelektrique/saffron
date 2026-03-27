defmodule SaffronServer.Gateway.PendingAuthStore do
  @moduledoc """
  Bounded pending-auth context store with expiry.
  """

  use GenServer

  alias SaffronServer.Config.Service
  alias SaffronServer.Core.Authentication.Establishment
  alias SaffronServer.Gateway.PendingAuthContext
  alias SaffronServer.SystemTables

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec begin(binary(), Establishment.ServerConfig.t(), term()) ::
          {:ok, binary()} | {:error, atom()}
  def begin(
        client_hello_bytes,
        %Establishment.ServerConfig{} = server_config,
        source_key \\ :unknown
      ) do
    GenServer.call(__MODULE__, {:begin, client_hello_bytes, server_config, source_key})
  end

  @spec complete(binary()) :: {:ok, Establishment.ServerResult.t()} | {:error, atom()}
  def complete(client_finish_bytes) when is_binary(client_finish_bytes) do
    GenServer.call(__MODULE__, {:complete, client_finish_bytes})
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @impl true
  def init(%Service{} = service) do
    {:ok,
     %{
       limit: Map.get(service.opts, :pending_auth_limit, 32),
       ttl_ms: Map.get(service.opts, :pending_auth_ttl_ms, 4_000),
       contexts: %{},
       window_ms: Map.get(service.opts, :establishment_window_ms, 10_000),
       source_limit: Map.get(service.opts, :establishment_source_limit, 8),
       attempts: %{}
     }}
  end

  @impl true
  def handle_call({:begin, client_hello_bytes, server_config, source_key}, _from, state) do
    state = roll_attempts(state)

    cond do
      map_size(state.contexts) >= state.limit ->
        emit_quota_denied(:session_creation, :pending_auth_limit_reached)
        {:reply, {:error, :pending_auth_limit_reached}, state}

      source_rate_limited?(state, source_key) ->
        emit_quota_denied(:session_creation, :establishment_rate_limited)
        {:reply, {:error, :establishment_rate_limited}, state}

      true ->
        case Establishment.start_server(server_config, client_hello_bytes) do
          {:ok, pending, gateway_hello_bytes} ->
            state = state |> record_attempt(source_key) |> put_context(pending)
            {:reply, {:ok, gateway_hello_bytes}, state}

          error ->
            {:reply, error, state}
        end
    end
  end

  def handle_call({:complete, client_finish_bytes}, _from, state) do
    case find_completion(state.contexts, client_finish_bytes) do
      {pending_ref, result} ->
        {:reply, {:ok, result}, delete_context(state, pending_ref)}

      nil ->
        {:reply, {:error, :unknown_pending_auth}, state}
    end
  end

  def handle_call(:status, _from, state) do
    {:reply,
     %{
       pending: map_size(state.contexts),
       limit: state.limit,
       ttl_ms: state.ttl_ms,
       establishment_window_ms: state.window_ms,
       establishment_source_limit: state.source_limit,
       tracked_sources: map_size(state.attempts)
     }, state}
  end

  @impl true
  def handle_info({:expire, pending_ref}, state) do
    {:noreply, delete_context(state, pending_ref)}
  end

  defp find_completion(contexts, client_finish_bytes) do
    Enum.find_value(contexts, fn {pending_ref, %PendingAuthContext{pending: pending}} ->
      case Establishment.complete_server(pending, client_finish_bytes) do
        {:ok, result} -> {pending_ref, result}
        _ -> nil
      end
    end)
  end

  defp put_context(state, pending) do
    state = delete_context(state, pending.pending_ref)
    timer_ref = Process.send_after(self(), {:expire, pending.pending_ref}, state.ttl_ms)

    context = %PendingAuthContext{
      pending_ref: pending.pending_ref,
      inserted_at_ms: System.monotonic_time(:millisecond),
      pending: pending,
      timer_ref: timer_ref
    }

    :ets.insert(SystemTables.pending_auth_index(), {pending.pending_ref, context.inserted_at_ms})

    %{state | contexts: Map.put(state.contexts, pending.pending_ref, context)}
  end

  defp roll_attempts(state) do
    now_ms = System.monotonic_time(:millisecond)

    attempts =
      state.attempts
      |> Enum.reduce(%{}, fn {source_key, %{window_started_ms: started_ms} = entry}, acc ->
        if started_ms + state.window_ms > now_ms do
          Map.put(acc, source_key, entry)
        else
          acc
        end
      end)

    %{state | attempts: attempts}
  end

  defp source_rate_limited?(state, source_key) do
    case Map.get(state.attempts, source_key) do
      %{count: count} -> count >= state.source_limit
      nil -> false
    end
  end

  defp record_attempt(state, source_key) do
    now_ms = System.monotonic_time(:millisecond)

    attempts =
      Map.update(state.attempts, source_key, %{count: 1, window_started_ms: now_ms}, fn entry ->
        %{entry | count: entry.count + 1}
      end)

    %{state | attempts: attempts}
  end

  defp emit_quota_denied(surface, reason) do
    :telemetry.execute([:saffron_server, :quota, :denied], %{count: 1}, %{
      surface: surface,
      reason: reason
    })
  end

  defp delete_context(state, pending_ref) do
    case Map.pop(state.contexts, pending_ref) do
      {nil, _contexts} ->
        state

      {%PendingAuthContext{timer_ref: timer_ref}, contexts} ->
        if is_reference(timer_ref), do: Process.cancel_timer(timer_ref)
        :ets.delete(SystemTables.pending_auth_index(), pending_ref)
        %{state | contexts: contexts}
    end
  end
end
