defmodule SaffronServer.Metrics.Store do
  @moduledoc """
  Stores metric definitions, bounded in-process aggregates, and redacted snapshots.
  """

  use GenServer

  alias SaffronServer.Config
  alias SaffronServer.OperatorState.Store, as: OperatorStateStore

  @snapshot_schema_version 1

  @spec snapshot_schema_version() :: pos_integer()
  def snapshot_schema_version, do: @snapshot_schema_version

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @spec enabled?() :: boolean()
  def enabled? do
    GenServer.call(__MODULE__, :enabled?)
  end

  @spec definitions() :: [Telemetry.Metrics.t()]
  def definitions do
    GenServer.call(__MODULE__, :definitions)
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @impl true
  def init(opts) do
    runtime = Keyword.get_lazy(opts, :runtime, &Config.current/0)
    metrics = Keyword.fetch!(opts, :metrics)
    handler_id = "saffron-metrics-store-#{System.unique_integer([:positive])}"
    metrics_by_event = Enum.group_by(metrics, & &1.event_name)

    with :ok <- validate_existing_snapshot(runtime) do
      if runtime.metrics.enabled do
        :ok =
          :telemetry.attach_many(
            handler_id,
            Map.keys(metrics_by_event),
            &__MODULE__.handle_event/4,
            self()
          )
      end

      state = %{
        enabled: runtime.metrics.enabled,
        definitions: metrics,
        handler_id: handler_id,
        metrics_by_event: metrics_by_event,
        rows: %{},
        snapshot_enabled: runtime.metrics.snapshot_enabled,
        snapshot_path: runtime.metrics.snapshot_path,
        snapshot_interval_ms: runtime.metrics.snapshot_interval_ms,
        operator_state: runtime.operator_state,
        last_snapshot_at_ms: nil,
        last_rollup_at_ms: nil
      }

      {:ok, maybe_schedule_snapshot(state)}
    else
      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def terminate(_reason, state) do
    :telemetry.detach(state.handler_id)
    :ok
  end

  @impl true
  def handle_call(:enabled?, _from, state) do
    {:reply, state.enabled, state}
  end

  def handle_call(:definitions, _from, state) do
    {:reply, state.definitions, state}
  end

  def handle_call(:status, _from, state) do
    {alert_classes, slo_rollups} = current_rollups(state.rows)

    {:reply,
     %{
       enabled: state.enabled,
       snapshot_schema_version: @snapshot_schema_version,
       snapshot_enabled: state.snapshot_enabled,
       snapshot_path: state.snapshot_path,
       snapshot_interval_ms: state.snapshot_interval_ms,
       row_count: map_size(state.rows),
       last_snapshot_at_ms: state.last_snapshot_at_ms,
       alert_classes: alert_classes,
       alert_state: alert_state(alert_classes),
       slo_rollups: slo_rollups,
       last_rollup_at_ms: state.last_rollup_at_ms || System.system_time(:millisecond)
     }, state}
  end

  @impl true
  def handle_info({:telemetry_event, event_name, measurements, metadata}, state) do
    metrics = Map.get(state.metrics_by_event, event_name, [])

    state =
      Enum.reduce(metrics, state, fn metric, acc ->
        update_metric_row(acc, metric, measurements, metadata)
      end)
      |> Map.put(:last_rollup_at_ms, System.system_time(:millisecond))

    maybe_append_operator_event(event_name, metadata, state.operator_state)
    {:noreply, state}
  end

  def handle_info(:write_snapshot, state) do
    state =
      case write_snapshot(state) do
        :ok -> %{state | last_snapshot_at_ms: System.system_time(:millisecond)}
        {:error, _reason} -> state
      end

    {:noreply, maybe_schedule_snapshot(state)}
  end

  @spec handle_event([atom()], map(), map(), pid()) :: :ok
  def handle_event(event_name, measurements, metadata, pid) do
    send(pid, {:telemetry_event, event_name, measurements, metadata})
    :ok
  end

  defp update_metric_row(state, metric, measurements, metadata) do
    labels =
      metric.tags
      |> Enum.map(fn tag -> {tag, Map.get(metadata, tag)} end)
      |> Enum.reject(fn {_tag, value} -> is_nil(value) end)
      |> redact_labels()

    key = {metric.name, labels}
    sample = metric_value(metric, measurements)

    row =
      case Map.get(state.rows, key) do
        nil -> new_row(metric, labels, sample)
        row -> merge_row(row, sample)
      end

    put_in(state.rows[key], row)
  end

  defp new_row(metric, labels, sample) do
    base = %{
      metric_name: Enum.join(metric.name, "."),
      labels: Enum.into(labels, %{}),
      unit: metric.unit
    }

    case metric.__struct__ do
      Telemetry.Metrics.Counter ->
        Map.merge(base, %{type: :counter, value: sample})

      Telemetry.Metrics.Summary ->
        Map.merge(base, %{type: :summary, count: 1, sum: sample, min: sample, max: sample})
    end
  end

  defp merge_row(%{type: :counter} = row, sample) do
    %{row | value: row.value + sample}
  end

  defp merge_row(%{type: :summary} = row, sample) do
    %{
      row
      | count: row.count + 1,
        sum: row.sum + sample,
        min: min(row.min, sample),
        max: max(row.max, sample)
    }
  end

  defp metric_value(metric, measurements) do
    measurements[metric.measurement] || measurements[:count] || measurements[:value] || 1
  end

  defp redact_labels(labels) do
    Enum.reduce(labels, [], fn
      {:path_id, _value}, acc -> acc
      {:record_id, value}, acc -> [{:record_id, value} | acc]
      {key, value}, acc -> [{key, value} | acc]
    end)
    |> Enum.reverse()
  end

  defp maybe_append_operator_event(
         [:saffron_server, :bootstrap, :state_change],
         metadata,
         %{enabled: true} = operator_state
       ) do
    OperatorStateStore.append_event(operator_state, %{
      "kind" => "bootstrap_state_change",
      "state" => Map.get(metadata, :state),
      "scope" => Map.get(metadata, :scope),
      "reason" => Map.get(metadata, :reason),
      "target" => Map.get(metadata, :target)
    })
  end

  defp maybe_append_operator_event(
         [:saffron_server, :mesh, :peer_auth_failure],
         metadata,
         %{enabled: true} = operator_state
       ) do
    OperatorStateStore.append_event(operator_state, %{
      "kind" => "mesh_peer_auth_failure",
      "role" => Map.get(metadata, :role),
      "reason" => Map.get(metadata, :reason),
      "node_id_ref" => Map.get(metadata, :node_id_ref)
    })
  end

  defp maybe_append_operator_event(
         [:saffron_server, :mesh, :peer_auth_success],
         metadata,
         %{enabled: true} = operator_state
       ) do
    OperatorStateStore.append_event(operator_state, %{
      "kind" => "mesh_peer_auth_success",
      "role" => Map.get(metadata, :role),
      "node_id_ref" => Map.get(metadata, :node_id_ref)
    })
  end

  defp maybe_append_operator_event(
         [:saffron_server, :exit, :circuit_state_change],
         metadata,
         %{enabled: true} = operator_state
       ) do
    OperatorStateStore.append_event(operator_state, %{
      "kind" => "exit_circuit_state_change",
      "state" => Map.get(metadata, :state),
      "reason" => Map.get(metadata, :reason)
    })
  end

  defp maybe_append_operator_event(_event_name, _metadata, _operator_state), do: :ok

  defp validate_existing_snapshot(%{metrics: %{snapshot_enabled: false}}), do: :ok

  defp validate_existing_snapshot(%{metrics: %{snapshot_enabled: true, snapshot_path: path}})
       when is_binary(path) do
    case File.read(path) do
      {:ok, bytes} ->
        case Jason.decode(bytes) do
          {:ok, %{"schema_version" => @snapshot_schema_version}} ->
            :ok

          {:ok, %{"schema_version" => _other}} ->
            {:error, :unsupported_metrics_snapshot_version}

          {:ok, _payload} ->
            {:error, :invalid_metrics_snapshot}

          {:error, _reason} ->
            {:error, :invalid_metrics_snapshot}
        end

      {:error, :enoent} ->
        :ok

      {:error, _reason} ->
        {:error, :invalid_metrics_snapshot}
    end
  end

  defp validate_existing_snapshot(_runtime), do: :ok

  defp maybe_schedule_snapshot(%{enabled: true, snapshot_enabled: true} = state) do
    Process.send_after(self(), :write_snapshot, state.snapshot_interval_ms)
    state
  end

  defp maybe_schedule_snapshot(state), do: state

  defp current_rollups(rows) do
    session_attempts = counter_total(rows, "session.setup_attempt")
    session_success = counter_total(rows, "session.setup_success")
    dns_attempts = counter_total(rows, "path.exchange_attempt")
    dns_success = counter_total(rows, "path.exchange_success")

    dns_errors =
      counter_total(rows, "path.exchange_timeout") + counter_total(rows, "path.exchange_corrupt")

    mesh_sent = counter_total(rows, "transport.fragment_sent")
    mesh_acked = counter_total(rows, "transport.fragment_acked")
    exit_attempts = counter_total(rows, "system.exit_request_attempt")
    exit_success = counter_total(rows, "system.exit_request_success")

    bootstrap_bad =
      counter_total(rows, "bootstrap.state_change", %{state: :stale}) +
        counter_total(rows, "bootstrap.state_change", %{state: :revoked})

    alerts =
      []
      |> maybe_add_alert(
        counter_total(rows, "system.exit_circuit_state_change", %{state: :open}) >
          counter_total(rows, "system.exit_circuit_state_change", %{state: :closed}),
        :exit_circuit_open
      )
      |> maybe_add_alert(
        counter_total(rows, "system.exit_request_failure") >= 3,
        :exit_failure_spike
      )
      |> maybe_add_alert(
        counter_total(rows, "mesh.peer_auth_failure") >= 3,
        :mesh_peer_auth_failure_spike
      )

    rollups = %{
      session_setup_success_ratio: ratio(session_success, session_attempts),
      dns_exchange_success_ratio: ratio(dns_success, dns_attempts),
      dns_exchange_error_ratio: ratio(dns_errors, dns_attempts),
      mesh_forward_delivery_health: ratio(mesh_acked, mesh_sent),
      exit_success_ratio: ratio(exit_success, exit_attempts),
      bootstrap_correctness_posture: if(bootstrap_bad == 0, do: 1.0, else: 0.0)
    }

    {alerts, rollups}
  end

  defp alert_state([]), do: :healthy

  defp alert_state(alerts) when is_list(alerts),
    do: if(:exit_circuit_open in alerts, do: :critical, else: :degraded)

  defp counter_total(rows, metric_name, labels \\ %{}) do
    rows
    |> Map.values()
    |> Enum.filter(fn
      %{metric_name: ^metric_name, type: :counter, labels: row_labels} ->
        Enum.all?(labels, fn {key, value} -> Map.get(row_labels, key) == value end)

      _ ->
        false
    end)
    |> Enum.reduce(0, fn row, acc -> acc + row.value end)
  end

  defp ratio(_numerator, 0), do: nil
  defp ratio(numerator, denominator), do: numerator / denominator

  defp maybe_add_alert(alerts, true, alert), do: alerts ++ [alert]
  defp maybe_add_alert(alerts, false, _alert), do: alerts

  defp write_snapshot(%{enabled: true, snapshot_enabled: true, snapshot_path: path} = state)
       when is_binary(path) do
    File.mkdir_p!(Path.dirname(path))

    payload = %{
      "schema_version" => @snapshot_schema_version,
      "generated_at_ms" => System.system_time(:millisecond),
      "rows" =>
        state.rows
        |> Map.values()
        |> Enum.sort_by(&{&1.metric_name, inspect(&1.labels)})
    }

    tmp = path <> ".tmp"
    :ok = File.write(tmp, Jason.encode!(payload))
    {:ok, io} = :file.open(String.to_charlist(tmp), [:append])
    :ok = :file.sync(io)
    :ok = :file.close(io)
    :ok = File.rename(tmp, path)
  rescue
    _ -> {:error, :metrics_snapshot_write_failed}
  end

  defp write_snapshot(_state), do: :ok
end
