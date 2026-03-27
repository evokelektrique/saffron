defmodule SaffronServer.Config.Provider do
  @moduledoc """
  Stores the validated runtime configuration for the lifetime of the application.
  """

  use GenServer

  alias SaffronServer.Bootstrap.Revocation
  alias SaffronServer.Bootstrap.Store, as: BootstrapStore
  alias SaffronServer.Config
  alias SaffronServer.Config.Runtime
  alias SaffronServer.Gateway.SessionSupervisor
  alias SaffronServer.OperatorState.Store, as: OperatorStateStore

  @spec start_link(Runtime.t(), keyword()) :: GenServer.on_start()
  def start_link(%Runtime{} = runtime_config, opts \\ []) do
    GenServer.start_link(__MODULE__, runtime_config, Keyword.put_new(opts, :name, __MODULE__))
  end

  @spec current() :: Runtime.t()
  def current do
    GenServer.call(__MODULE__, :current)
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @spec stage_bootstrap(keyword()) :: {:ok, map()} | {:error, atom()}
  def stage_bootstrap(opts) when is_list(opts) do
    GenServer.call(__MODULE__, {:stage_bootstrap, opts})
  end

  @spec activate_bootstrap(String.t()) :: {:ok, Runtime.t()} | {:error, atom()}
  def activate_bootstrap(record_id) when is_binary(record_id) do
    GenServer.call(__MODULE__, {:activate_bootstrap, record_id})
  end

  @spec reload_bootstrap(keyword()) :: {:ok, Runtime.t()} | {:error, atom()}
  def reload_bootstrap(opts) when is_list(opts) do
    GenServer.call(__MODULE__, {:reload_bootstrap, opts})
  end

  @spec revoke_bootstrap(keyword()) :: {:ok, map()} | {:error, atom()}
  def revoke_bootstrap(opts) when is_list(opts) do
    GenServer.call(__MODULE__, {:revoke_bootstrap, opts})
  end

  @spec revoke_authorization_handle(String.t(), keyword()) :: {:ok, map()} | {:error, atom()}
  def revoke_authorization_handle(handle, opts \\ [])
      when is_binary(handle) and is_list(opts) do
    GenServer.call(__MODULE__, {:revoke_authorization_handle, handle, opts})
  end

  @spec authorization_revoked?(String.t()) :: boolean()
  def authorization_revoked?(handle) when is_binary(handle) do
    GenServer.call(__MODULE__, {:authorization_revoked?, handle})
  end

  @spec mark_bootstrap_stale() :: {:ok, Runtime.t()}
  def mark_bootstrap_stale do
    GenServer.call(__MODULE__, :mark_bootstrap_stale)
  end

  @impl true
  def init(runtime_config) do
    store = BootstrapStore.new(runtime_config.bootstrap)

    with {:ok, runtime, store, operator_state} <-
           OperatorStateStore.load_or_initialize(runtime_config, store) do
      state = %{
        runtime: runtime,
        stale_timer_ref: nil,
        store: store,
        operator_state: operator_state
      }

      state =
        state
        |> schedule_stale_timer()
        |> load_configured_bootstrap_inventory()

      {:ok, state}
    else
      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:current, _from, state) do
    {:reply, state.runtime, state}
  end

  def handle_call(:status, _from, state) do
    {:reply, status_reply(state), state}
  end

  def handle_call({:authorization_revoked?, handle}, _from, state) do
    {:reply, BootstrapStore.authorization_revoked?(state.store, handle), state}
  end

  def handle_call(:mark_bootstrap_stale, _from, state) do
    case do_mark_bootstrap_stale(state, :operator_marked_stale) do
      {:ok, next_state} -> {:reply, {:ok, next_state.runtime}, next_state}
      {:error, reason, next_state} -> {:reply, {:error, reason}, next_state}
    end
  end

  def handle_call({:stage_bootstrap, opts}, _from, state) do
    with :ok <- ensure_operator_lifecycle_allowed(state),
         {:ok, override} <- normalize_bootstrap_override(opts),
         {:ok, bootstrap} <- load_bootstrap_from_override(override) do
      {store, entry} = BootstrapStore.stage_candidate(state.store, bootstrap)

      case persist_operator_state(%{state | store: store}, %{
             "kind" => "bootstrap",
             "action" => "staged",
             "record_id" => entry.record_id,
             "activation_eligible" => entry.activation_eligible?,
             "reason" => entry.activation_reason
           }) do
        {:ok, next_state} -> {:reply, {:ok, entry_summary(entry)}, next_state}
        {:error, reason, next_state} -> {:reply, {:error, reason}, next_state}
      end
    else
      {:error, reason} ->
        {:reply, {:error, reason}, state}

      error ->
        {:reply, {:error, normalize_reload_error(error)}, state}
    end
  end

  def handle_call({:activate_bootstrap, record_id}, _from, state) do
    with :ok <- ensure_operator_lifecycle_allowed(state) do
      case do_activate_bootstrap(state, record_id) do
        {:ok, state} -> {:reply, {:ok, state.runtime}, state}
        {:error, reason, state} -> {:reply, {:error, reason}, state}
      end
    else
      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:reload_bootstrap, opts}, _from, state) do
    result =
      with :ok <- ensure_operator_lifecycle_allowed(state),
           {:ok, override} <- normalize_bootstrap_override(opts),
           {:ok, bootstrap} <- load_bootstrap_from_override(override),
           {store, entry} <- BootstrapStore.stage_candidate(state.store, bootstrap),
           state = %{state | store: store},
           {:ok, state} <- do_activate_bootstrap(state, entry.record_id) do
        :telemetry.execute(
          [:saffron_server, :bootstrap, :reload_success],
          %{count: 1},
          %{record_id: state.runtime.bootstrap.envelope.record_id}
        )

        {:ok, state}
      else
        {:error, reason} ->
          :telemetry.execute(
            [:saffron_server, :bootstrap, :reload_failure],
            %{count: 1},
            %{reason: reason}
          )

          {:error, reason, state}

        {:error, reason, next_state} ->
          :telemetry.execute(
            [:saffron_server, :bootstrap, :reload_failure],
            %{count: 1},
            %{reason: reason}
          )

          {:error, reason, next_state}

        error ->
          reason = normalize_reload_error(error)

          :telemetry.execute(
            [:saffron_server, :bootstrap, :reload_failure],
            %{count: 1},
            %{reason: reason}
          )

          {:error, reason, state}
      end

    case result do
      {:ok, next_state} -> {:reply, {:ok, next_state.runtime}, next_state}
      {:error, reason, next_state} -> {:reply, {:error, reason}, next_state}
    end
  end

  def handle_call({:revoke_bootstrap, opts}, _from, state) do
    with :ok <- ensure_operator_lifecycle_allowed(state),
         {:ok, revocation} <- build_bootstrap_revocation(opts) do
      case apply_revocation(state, revocation) do
        {:ok, next_state} -> {:reply, {:ok, status_reply(next_state)}, next_state}
        {:error, reason, next_state} -> {:reply, {:error, reason}, next_state}
      end
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:revoke_authorization_handle, handle, opts}, _from, state) do
    with :ok <- ensure_operator_lifecycle_allowed(state) do
      revocation = build_authorization_revocation(handle, opts)

      case apply_revocation(state, revocation) do
        {:ok, next_state} -> {:reply, {:ok, status_reply(next_state)}, next_state}
        {:error, reason, next_state} -> {:reply, {:error, reason}, next_state}
      end
    else
      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_info(:bootstrap_stale, state) do
    case do_mark_bootstrap_stale(state, :bootstrap_expired) do
      {:ok, next_state} -> {:noreply, next_state}
      {:error, _reason, next_state} -> {:noreply, next_state}
    end
  end

  defp do_activate_bootstrap(state, record_id) do
    case BootstrapStore.activate_candidate(state.store, record_id) do
      {:ok, store, _old_entry, new_entry} ->
        old_runtime = state.runtime
        new_runtime = load_runtime_for_bootstrap(new_entry.bootstrap)
        narrowing? = narrowing_policy?(old_runtime, new_runtime)

        state =
          state
          |> cancel_stale_timer()
          |> Map.put(:store, store)
          |> Map.put(:runtime, %{new_runtime | bootstrap_state: :active})
          |> schedule_stale_timer()

        case persist_operator_state(state, %{
               "kind" => "bootstrap",
               "action" => "activated",
               "old_record_id" => old_runtime.bootstrap.envelope.record_id,
               "record_id" => state.runtime.bootstrap.envelope.record_id,
               "narrowing" => narrowing?
             }) do
          {:ok, next_state} ->
            notify_bootstrap_reloaded(old_runtime, next_state.runtime, narrowing?)
            {:ok, next_state}

          {:error, reason, next_state} ->
            {:error, reason, next_state}
        end

      {:error, reason, store} ->
        {:error, reason, %{state | store: store}}
    end
  end

  defp load_configured_bootstrap_inventory(state) do
    values =
      :saffron_server
      |> Application.get_env(:bootstrap, [])
      |> Enum.into(%{})

    state =
      values
      |> Map.get(:candidates, [])
      |> Enum.reduce(state, fn candidate_source, acc ->
        override = normalize_bootstrap_config_override!(candidate_source)
        {:ok, bootstrap} = load_bootstrap_from_override(override)
        {store, _entry} = BootstrapStore.stage_candidate(acc.store, bootstrap)
        %{acc | store: store}
      end)

    values
    |> Map.get(:revocations, [])
    |> Enum.reduce(state, fn revocation_source, acc ->
      revocation = normalize_revocation_config_source!(revocation_source)

      case apply_revocation(acc, revocation) do
        {:ok, next_state} -> next_state
        {:error, _reason, next_state} -> next_state
      end
    end)
  end

  defp apply_revocation(state, %Revocation{} = revocation) do
    {store, affected_record_ids} = BootstrapStore.apply_revocation(state.store, revocation)
    state = %{state | store: store}

    cond do
      revocation.scope == :authorization_handle ->
        SessionSupervisor.mark_matching_non_renewable(
          {:authorization_revocation_handle, revocation.target},
          :authorization_revoked
        )

        persist_operator_state(state, %{
          "kind" => "revocation",
          "scope" => revocation.scope,
          "target" => revocation.target,
          "reason_code" => revocation.reason_code
        })

      state.runtime.bootstrap.envelope.record_id in affected_record_ids ->
        do_mark_bootstrap_revoked(state, revocation)

      true ->
        persist_operator_state(state, %{
          "kind" => "revocation",
          "scope" => revocation.scope,
          "target" => revocation.target,
          "reason_code" => revocation.reason_code
        })
    end
  end

  defp do_mark_bootstrap_revoked(state, %Revocation{} = revocation) do
    runtime = %{state.runtime | bootstrap_state: :revoked}
    state = cancel_stale_timer(%{state | runtime: runtime})

    case persist_operator_state(state, %{
           "kind" => "bootstrap",
           "action" => "revoked",
           "scope" => revocation.scope,
           "target" => revocation.target
         }) do
      {:ok, next_state} ->
        notify_bootstrap_revoked(revocation)

        :telemetry.execute(
          [:saffron_server, :bootstrap, :state_change],
          %{count: 1},
          %{state: :revoked, scope: revocation.scope, target: revocation.target}
        )

        {:ok, next_state}

      {:error, reason, next_state} ->
        {:error, reason, next_state}
    end
  end

  defp normalize_bootstrap_override(opts) do
    cond do
      Keyword.has_key?(opts, :record) ->
        {:ok, {:record, Keyword.fetch!(opts, :record)}}

      Keyword.has_key?(opts, :path) ->
        {:ok, {:path, Keyword.fetch!(opts, :path)}}

      Keyword.has_key?(opts, :canonical_json) ->
        {:ok, {:canonical_json, Keyword.fetch!(opts, :canonical_json)}}

      Keyword.has_key?(opts, :uri) ->
        {:ok, {:uri, Keyword.fetch!(opts, :uri)}}

      true ->
        {:error, :missing_bootstrap_reload_input}
    end
  end

  defp normalize_bootstrap_config_override!(source) do
    source =
      case source do
        values when is_list(values) -> Enum.into(values, %{})
        values when is_map(values) -> values
        value when is_binary(value) -> %{path: value}
        _ -> raise ArgumentError, "invalid bootstrap candidate source"
      end

    cond do
      is_map(source[:record] || source["record"]) ->
        {:record, source[:record] || source["record"]}

      is_binary(source[:path] || source["path"]) ->
        {:path, source[:path] || source["path"]}

      is_binary(source[:canonical_json] || source["canonical_json"]) ->
        {:canonical_json, source[:canonical_json] || source["canonical_json"]}

      is_binary(source[:uri] || source["uri"]) ->
        {:uri, source[:uri] || source["uri"]}

      true ->
        raise ArgumentError, "invalid bootstrap candidate source"
    end
  end

  defp load_bootstrap_from_override(override) do
    runtime = Config.load!(bootstrap_override: override)
    bootstrap = runtime.bootstrap

    if BootstrapStore.bootstrap_revoked?(BootstrapStore.new(bootstrap), bootstrap) do
      {:error, :bootstrap_revoked}
    else
      {:ok, bootstrap}
    end
  rescue
    error in ArgumentError ->
      {:error, normalize_reload_error({:error, error.message})}
  end

  defp load_runtime_for_bootstrap(bootstrap) do
    Config.load!(bootstrap_override: {:canonical_json, bootstrap.canonical_bytes})
  end

  defp build_bootstrap_revocation(opts) do
    now_unix = Keyword.get(opts, :revoked_at, System.system_time(:second))
    reason_code = Keyword.get(opts, :reason_code, "operator_revoked")

    cond do
      is_binary(opts[:record_id]) ->
        {:ok,
         Revocation.from_source!(%{
           scope: :bootstrap_record,
           record_id: opts[:record_id],
           revoked_at: now_unix,
           reason_code: reason_code
         })}

      is_binary(opts[:subject_id]) ->
        {:ok,
         Revocation.from_source!(%{
           scope: :bootstrap_subject,
           subject_id: opts[:subject_id],
           revoked_at: now_unix,
           reason_code: reason_code
         })}

      true ->
        {:error, :missing_bootstrap_revocation_target}
    end
  end

  defp build_authorization_revocation(handle, opts) do
    Revocation.from_source!(%{
      scope: :authorization_handle,
      revocation_handle: handle,
      revoked_at: Keyword.get(opts, :revoked_at, System.system_time(:second)),
      reason_code: Keyword.get(opts, :reason_code, "authorization_revoked")
    })
  end

  defp normalize_revocation_config_source!(source) do
    source =
      case source do
        values when is_list(values) -> Enum.into(values, %{})
        values when is_map(values) -> values
        path when is_binary(path) -> Jason.decode!(File.read!(path))
        _ -> raise ArgumentError, "invalid revocation source"
      end

    Revocation.from_source!(source)
  end

  defp status_reply(state) do
    runtime = state.runtime
    entries = BootstrapStore.entries(state.store)

    %{
      posture: runtime.posture,
      operator_state_mode: operator_state_mode(runtime),
      readiness: state.operator_state.readiness,
      readiness_reason: state.operator_state.readiness_reason,
      operator_state_store: %{
        loaded?: state.operator_state.loaded?,
        snapshot_path: state.operator_state.snapshot_path,
        events_path: state.operator_state.events_path,
        last_loaded_at_ms: state.operator_state.last_loaded_at_ms,
        last_event_at_ms: state.operator_state.last_event_at_ms
      },
      bootstrap_state: runtime.bootstrap_state,
      bootstrap_record_id: runtime.bootstrap.envelope.record_id,
      bootstrap_subject_id: runtime.bootstrap.envelope.subject_id,
      bootstrap_not_after: runtime.bootstrap.envelope.not_after,
      active_bootstrap: entry_summary(BootstrapStore.active_entry(state.store)),
      bootstrap_candidates:
        entries
        |> Map.values()
        |> Enum.reject(&(&1.record_id == runtime.bootstrap.envelope.record_id))
        |> Enum.sort_by(& &1.record_id)
        |> Enum.map(&entry_summary/1),
      revocations:
        state.store
        |> BootstrapStore.revocations()
        |> Map.values()
        |> Enum.sort_by(fn revocation -> {revocation.scope, revocation.target} end)
        |> Enum.map(fn revocation ->
          %{
            scope: revocation.scope,
            target: revocation.target,
            revoked_at: revocation.revoked_at,
            reason_code: revocation.reason_code
          }
        end),
      last_bootstrap_decision: BootstrapStore.last_decision(state.store)
    }
  end

  defp operator_state_mode(%Runtime{posture: :prototype}), do: :ephemeral_prototype_only

  defp operator_state_mode(%Runtime{posture: :production, operator_state: %{enabled: true}}),
    do: :durable_production

  defp operator_state_mode(%Runtime{}), do: :explicit_production_only

  defp ensure_operator_lifecycle_allowed(%{runtime: %Runtime{posture: :prototype}}), do: :ok

  defp ensure_operator_lifecycle_allowed(%{
         runtime: %Runtime{posture: :production, operator_state: %{enabled: true}},
         operator_state: %{loaded?: true, readiness: :ready}
       }),
       do: :ok

  defp ensure_operator_lifecycle_allowed(_state),
    do: {:error, :operator_lifecycle_requires_durable_state}

  defp persist_operator_state(state, event) do
    case OperatorStateStore.persist(state.runtime, state.store, state.operator_state) do
      :ok ->
        case OperatorStateStore.append_event(state.runtime, event) do
          :ok ->
            {:ok, put_in(state.operator_state.last_event_at_ms, System.system_time(:millisecond))}

          {:error, reason} ->
            {:error, reason, state}
        end

      {:error, reason} ->
        {:error, reason, state}
    end
  end

  defp entry_summary(entry) do
    %{
      record_id: entry.record_id,
      subject_id: entry.subject_id,
      service_id: entry.service_id,
      state: entry.state,
      activation_eligible?: entry.activation_eligible?,
      activation_reason: entry.activation_reason,
      not_after: entry.bootstrap.envelope.not_after
    }
  end

  defp narrowing_policy?(old_runtime, new_runtime) do
    profile_narrowing?(old_runtime, new_runtime) or
      carrier_narrowing?(old_runtime, new_runtime) or
      gateway_narrowing?(old_runtime, new_runtime) or
      recovery_narrowing?(old_runtime, new_runtime)
  end

  defp profile_narrowing?(old_runtime, new_runtime) do
    strict_subset?(
      old_runtime.bootstrap.payload.profile_allowlist,
      new_runtime.bootstrap.payload.profile_allowlist
    )
  end

  defp carrier_narrowing?(old_runtime, new_runtime) do
    strict_subset?(
      Map.get(old_runtime.bootstrap.payload.network_rules, "carrier_allowlist", []),
      Map.get(new_runtime.bootstrap.payload.network_rules, "carrier_allowlist", [])
    )
  end

  defp gateway_narrowing?(old_runtime, new_runtime) do
    strict_subset?(
      Enum.map(old_runtime.bootstrap.payload.gateway_list, & &1.gateway_id),
      Enum.map(new_runtime.bootstrap.payload.gateway_list, & &1.gateway_id)
    )
  end

  defp recovery_narrowing?(old_runtime, new_runtime) do
    old_runtime.gateway.opts.recovery_allowed and not new_runtime.gateway.opts.recovery_allowed
  end

  defp strict_subset?(old_values, new_values) do
    old_set = MapSet.new(old_values)
    new_set = MapSet.new(new_values)
    MapSet.subset?(new_set, old_set) and not MapSet.equal?(new_set, old_set)
  end

  defp do_mark_bootstrap_stale(%{runtime: %{bootstrap_state: :revoked}} = state, _reason),
    do: {:ok, state}

  defp do_mark_bootstrap_stale(state, reason) do
    runtime = %{state.runtime | bootstrap_state: :stale}
    state = cancel_stale_timer(%{state | runtime: runtime})

    case persist_operator_state(state, %{
           "kind" => "bootstrap",
           "action" => "stale",
           "reason" => reason
         }) do
      {:ok, next_state} ->
        notify_bootstrap_stale(reason)

        :telemetry.execute(
          [:saffron_server, :bootstrap, :state_change],
          %{count: 1},
          %{state: :stale, reason: reason}
        )

        {:ok, next_state}

      {:error, error_reason, next_state} ->
        {:error, error_reason, next_state}
    end
  end

  defp notify_bootstrap_reloaded(old_runtime, new_runtime, narrowing?) do
    if narrowing?, do: SessionSupervisor.mark_all_non_renewable(:bootstrap_policy_narrowed)

    if alive_process?(SaffronServer.Gateway.Selection) do
      SaffronServer.Gateway.Selection.apply_bootstrap(new_runtime.bootstrap, state: :active)
    end

    :telemetry.execute(
      [:saffron_server, :bootstrap, :state_change],
      %{count: 1},
      %{
        state: :active,
        old_record_id: old_runtime.bootstrap.envelope.record_id,
        record_id: new_runtime.bootstrap.envelope.record_id
      }
    )
  end

  defp notify_bootstrap_stale(reason) do
    SessionSupervisor.mark_all_non_renewable(:bootstrap_stale)

    if alive_process?(SaffronServer.Gateway.Selection) do
      SaffronServer.Gateway.Selection.apply_bootstrap_state(:stale)
    end

    _ = reason
    :ok
  end

  defp notify_bootstrap_revoked(revocation) do
    SessionSupervisor.mark_all_non_renewable(:bootstrap_revoked)

    if alive_process?(SaffronServer.Gateway.Selection) do
      SaffronServer.Gateway.Selection.apply_bootstrap_state(:revoked)
    end

    _ = revocation
    :ok
  end

  defp schedule_stale_timer(%{runtime: %{bootstrap_state: :active} = runtime} = state) do
    now_unix = System.system_time(:second)
    remaining_ms = max(runtime.bootstrap.envelope.not_after - now_unix, 0) * 1_000
    timer_ref = Process.send_after(self(), :bootstrap_stale, remaining_ms)
    %{state | stale_timer_ref: timer_ref}
  end

  defp schedule_stale_timer(state), do: state

  defp cancel_stale_timer(%{stale_timer_ref: timer_ref} = state) when is_reference(timer_ref) do
    Process.cancel_timer(timer_ref)
    %{state | stale_timer_ref: nil}
  end

  defp cancel_stale_timer(state), do: state

  defp normalize_reload_error({:error, reason}) when is_atom(reason), do: reason

  defp normalize_reload_error({:error, message}) when is_binary(message),
    do: :invalid_reload_request

  defp normalize_reload_error(%Runtime{}), do: :invalid_reload_request
  defp normalize_reload_error(_error), do: :invalid_reload_request

  defp alive_process?(name) do
    case Process.whereis(name) do
      pid when is_pid(pid) -> Process.alive?(pid)
      _ -> false
    end
  end
end
