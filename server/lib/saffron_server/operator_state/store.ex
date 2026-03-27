defmodule SaffronServer.OperatorState.Store do
  @moduledoc """
  Bounded production operator-state persistence.
  """

  alias SaffronServer.Bootstrap
  alias SaffronServer.Bootstrap.Revocation
  alias SaffronServer.Bootstrap.Store, as: BootstrapStore
  alias SaffronServer.Bootstrap.Store.Entry
  alias SaffronServer.Config
  alias SaffronServer.Config.Runtime

  @schema_version 1

  @spec schema_version() :: pos_integer()
  def schema_version, do: @schema_version

  @spec load_or_initialize(Runtime.t(), BootstrapStore.t()) ::
          {:ok, Runtime.t(), BootstrapStore.t(), map()} | {:error, atom()}
  def load_or_initialize(%Runtime{} = runtime, %BootstrapStore{} = store) do
    if runtime.operator_state.enabled do
      with {:ok, paths} <- ensure_paths(runtime),
           {:ok, snapshot} <- read_snapshot(paths.snapshot_path) do
        case snapshot do
          nil ->
            state_info = state_info(paths, true, :ready, nil)

            with :ok <- persist(runtime, store, state_info) do
              {:ok, runtime, store, state_info}
            end

          snapshot ->
            with {:ok, loaded_store, bootstrap_state} <- store_from_snapshot(snapshot, runtime),
                 :ok <- ensure_bootstrap_compatible(runtime, loaded_store),
                 loaded_runtime <- rebuild_runtime(runtime, loaded_store, bootstrap_state) do
              {:ok, loaded_runtime, loaded_store, state_info(paths, true, :ready, nil)}
            end
        end
      end
    else
      {:ok, runtime, store, state_info(%{}, false, :ready, nil)}
    end
  end

  @spec persist(Runtime.t(), BootstrapStore.t(), map()) :: :ok | {:error, atom()}
  def persist(%Runtime{} = runtime, %BootstrapStore{} = store, state_info) do
    if runtime.operator_state.enabled do
      paths = paths(runtime)

      payload =
        snapshot_payload(runtime, store)
        |> Map.put("readiness", Atom.to_string(Map.get(state_info, :readiness, :ready)))
        |> maybe_put("readiness_reason", Map.get(state_info, :readiness_reason))

      write_json_atomic(paths.snapshot_path, payload)
    else
      :ok
    end
  end

  @spec append_event(Runtime.t() | map(), map()) :: :ok | {:error, atom()}
  def append_event(%Runtime{} = runtime, event), do: append_event(runtime.operator_state, event)

  def append_event(%{enabled: true} = operator_state, event) do
    path = Path.join(operator_state.dir, operator_state.events_file)
    event = Map.put_new(event, "recorded_at_ms", System.system_time(:millisecond))

    with {:ok, existing} <- read_jsonl(path),
         lines <-
           (existing ++ [Jason.encode!(stringify_map(event))])
           |> Enum.take(-operator_state.max_events),
         :ok <- write_lines_atomic(path, lines) do
      :ok
    end
  end

  def append_event(_operator_state, _event), do: :ok

  @spec state_info(map(), boolean(), atom(), atom() | nil) :: map()
  def state_info(paths, loaded?, readiness, readiness_reason) do
    %{
      loaded?: loaded?,
      readiness: readiness,
      readiness_reason: readiness_reason,
      snapshot_path: Map.get(paths, :snapshot_path),
      events_path: Map.get(paths, :events_path),
      last_loaded_at_ms: System.system_time(:millisecond),
      last_event_at_ms: nil
    }
  end

  defp rebuild_runtime(%Runtime{} = _runtime, %BootstrapStore{} = store, bootstrap_state) do
    bootstrap = BootstrapStore.active_entry(store).bootstrap
    rebuilt = Config.load!(bootstrap_override: {:canonical_json, bootstrap.canonical_bytes})
    %{rebuilt | bootstrap_state: bootstrap_state}
  end

  defp snapshot_payload(%Runtime{} = runtime, %BootstrapStore{} = store) do
    %{
      "schema_version" => @schema_version,
      "bootstrap_state" => Atom.to_string(runtime.bootstrap_state),
      "active_record_id" => store.active_record_id,
      "entries" => Enum.map(store.entries, fn {_id, entry} -> entry_to_map(entry) end),
      "revocations" =>
        Enum.map(store.revocations, fn {_id, revocation} -> revocation_to_map(revocation) end),
      "last_decision" =>
        if(store.last_decision, do: stringify_map(store.last_decision), else: nil),
      "updated_at_ms" => System.system_time(:millisecond)
    }
  end

  defp entry_to_map(%Entry{} = entry) do
    %{
      "record_id" => entry.record_id,
      "subject_id" => entry.subject_id,
      "service_id" => entry.service_id,
      "state" => Atom.to_string(entry.state),
      "inserted_at_ms" => entry.inserted_at_ms,
      "activation_eligible" => entry.activation_eligible?,
      "activation_reason" => Atom.to_string(entry.activation_reason),
      "canonical_json" => entry.bootstrap.canonical_bytes
    }
  end

  defp revocation_to_map(%Revocation{scope: :bootstrap_record} = revocation) do
    %{
      "scope" => "bootstrap_record",
      "record_id" => revocation.target,
      "revoked_at" => revocation.revoked_at,
      "reason_code" => revocation.reason_code
    }
  end

  defp revocation_to_map(%Revocation{scope: :bootstrap_subject} = revocation) do
    %{
      "scope" => "bootstrap_subject",
      "subject_id" => revocation.target,
      "revoked_at" => revocation.revoked_at,
      "reason_code" => revocation.reason_code
    }
  end

  defp revocation_to_map(%Revocation{scope: :authorization_handle} = revocation) do
    %{
      "scope" => "authorization_handle",
      "revocation_handle" => revocation.target,
      "revoked_at" => revocation.revoked_at,
      "reason_code" => revocation.reason_code
    }
  end

  defp store_from_snapshot(
         %{"schema_version" => @schema_version} = snapshot,
         %Runtime{} = runtime
       ) do
    with {:ok, entries} <- entries_from_snapshot(Map.get(snapshot, "entries", []), runtime),
         {:ok, revocations} <- revocations_from_snapshot(Map.get(snapshot, "revocations", [])),
         {:ok, active_record_id} <- active_record_id_from_snapshot(snapshot, entries),
         {:ok, bootstrap_state} <- bootstrap_state_from_snapshot(snapshot) do
      store = %BootstrapStore{
        active_record_id: active_record_id,
        entries: entries,
        revocations: revocations,
        last_decision: nil
      }

      {:ok, store, bootstrap_state}
    end
  end

  defp store_from_snapshot(%{"schema_version" => _other}, _runtime),
    do: {:error, :unsupported_operator_state_version}

  defp store_from_snapshot(_snapshot, _runtime), do: {:error, :invalid_operator_state_snapshot}

  defp entries_from_snapshot(entries, _runtime) when is_list(entries) do
    entries =
      Enum.reduce_while(entries, %{}, fn entry_source, acc ->
        try do
          bootstrap =
            Config.load!(
              bootstrap_override: {:canonical_json, Map.fetch!(entry_source, "canonical_json")}
            ).bootstrap

          entry = %Entry{
            record_id: Bootstrap.record_id(bootstrap),
            subject_id: Bootstrap.subject_id(bootstrap),
            service_id: bootstrap.payload.service_id,
            bootstrap: bootstrap,
            state:
              decode_atom!(Map.get(entry_source, "state"), [
                :active,
                :candidate,
                :superseded,
                :revoked
              ]),
            inserted_at_ms:
              Map.get(entry_source, "inserted_at_ms", System.system_time(:millisecond)),
            activation_eligible?: Map.get(entry_source, "activation_eligible", false),
            activation_reason:
              decode_atom!(Map.get(entry_source, "activation_reason", "stored"), [
                :stored,
                :active_record,
                :revoked,
                :superseded,
                :operator_requested,
                :replacement_preferred,
                :replacement_allowed,
                :bootstrap_subject_mismatch,
                :bootstrap_service_mismatch,
                :bootstrap_version_mismatch
              ])
          }

          {:cont, Map.put(acc, entry.record_id, entry)}
        rescue
          _ -> {:halt, {:error, :invalid_operator_state_entry}}
        end
      end)

    case entries do
      {:error, reason} -> {:error, reason}
      entries -> {:ok, entries}
    end
  end

  defp entries_from_snapshot(_entries, _runtime), do: {:error, :invalid_operator_state_entries}

  defp revocations_from_snapshot(revocations) when is_list(revocations) do
    revocations =
      Enum.reduce_while(revocations, %{}, fn source, acc ->
        try do
          revocation = Revocation.from_source!(source)
          {:cont, Map.put(acc, revocation_key(revocation), revocation)}
        rescue
          _ -> {:halt, {:error, :invalid_operator_state_revocation}}
        end
      end)

    case revocations do
      {:error, reason} -> {:error, reason}
      revocations -> {:ok, revocations}
    end
  end

  defp revocations_from_snapshot(_revocations), do: {:error, :invalid_operator_state_revocations}

  defp active_record_id_from_snapshot(snapshot, entries) do
    case Map.get(snapshot, "active_record_id") do
      record_id when is_binary(record_id) ->
        if map_size(entries) > 0 and Map.has_key?(entries, record_id) do
          {:ok, record_id}
        else
          {:error, :invalid_operator_state_active_record}
        end

      _ ->
        {:error, :invalid_operator_state_active_record}
    end
  end

  defp bootstrap_state_from_snapshot(snapshot) do
    state =
      Map.get(snapshot, "bootstrap_state", "active")
      |> decode_atom!([:active, :stale, :revoked])

    {:ok, state}
  rescue
    _ -> {:error, :invalid_operator_state_bootstrap_state}
  end

  defp ensure_bootstrap_compatible(%Runtime{} = runtime, %BootstrapStore{} = store) do
    active = BootstrapStore.active_entry(store).bootstrap

    cond do
      active.payload.service_id != runtime.bootstrap.payload.service_id ->
        {:error, :operator_state_bootstrap_service_mismatch}

      active.envelope.subject_id != runtime.bootstrap.envelope.subject_id ->
        {:error, :operator_state_bootstrap_subject_mismatch}

      active.envelope.bootstrap_issuer_id != runtime.bootstrap.envelope.bootstrap_issuer_id ->
        {:error, :operator_state_bootstrap_issuer_mismatch}

      true ->
        :ok
    end
  end

  defp ensure_paths(%Runtime{} = runtime) do
    cfg = runtime.operator_state

    cond do
      is_nil(cfg.dir) ->
        {:error, :missing_operator_state_dir}

      File.mkdir_p(cfg.dir) != :ok ->
        {:error, :operator_state_dir_unwritable}

      true ->
        {:ok, paths(runtime)}
    end
  end

  defp paths(%Runtime{} = runtime) do
    %{
      snapshot_path: Path.join(runtime.operator_state.dir, runtime.operator_state.snapshot_file),
      events_path: Path.join(runtime.operator_state.dir, runtime.operator_state.events_file)
    }
  end

  defp read_snapshot(path) do
    case File.read(path) do
      {:ok, bytes} ->
        case Jason.decode(bytes) do
          {:ok, snapshot} -> {:ok, snapshot}
          {:error, _} -> {:error, :invalid_operator_state_snapshot}
        end

      {:error, :enoent} ->
        {:ok, nil}

      {:error, _} ->
        {:error, :operator_state_snapshot_unreadable}
    end
  end

  defp read_jsonl(path) do
    case File.read(path) do
      {:ok, bytes} ->
        {:ok, bytes |> String.split("\n", trim: true)}

      {:error, :enoent} ->
        {:ok, []}

      {:error, _} ->
        {:error, :operator_state_events_unreadable}
    end
  end

  defp write_json_atomic(path, payload) do
    write_atomic(path, Jason.encode!(payload))
  rescue
    _ -> {:error, :operator_state_snapshot_write_failed}
  end

  defp write_lines_atomic(path, lines) do
    write_atomic(path, Enum.join(lines, "\n") <> if(lines == [], do: "", else: "\n"))
  rescue
    _ -> {:error, :operator_state_events_write_failed}
  end

  defp write_atomic(path, bytes) do
    tmp = path <> ".tmp"
    :ok = File.write(tmp, bytes)
    {:ok, io} = :file.open(String.to_charlist(tmp), [:append])
    :ok = :file.sync(io)
    :ok = :file.close(io)
    :ok = File.rename(tmp, path)
  end

  defp decode_atom!(value, allowed) when is_atom(value) do
    if value in allowed do
      value
    else
      raise ArgumentError, "unsupported atom"
    end
  end

  defp decode_atom!(value, allowed) when is_binary(value) do
    atom = String.to_existing_atom(value)

    if atom in allowed do
      atom
    else
      raise ArgumentError, "unsupported atom"
    end
  rescue
    ArgumentError -> raise ArgumentError, "unsupported atom"
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp stringify_map(%{} = value) do
    value
    |> Enum.map(fn {key, inner} -> {to_string(key), stringify_value(inner)} end)
    |> Map.new()
  end

  defp stringify_value(%{} = value), do: stringify_map(value)
  defp stringify_value(value) when is_list(value), do: Enum.map(value, &stringify_value/1)
  defp stringify_value(value) when is_atom(value), do: Atom.to_string(value)
  defp stringify_value(value), do: value

  defp revocation_key(%Revocation{} = revocation) do
    "#{revocation.scope}:#{revocation.target}"
  end
end
