defmodule SaffronServer.MetricsTest do
  use ExUnit.Case, async: false
  @moduletag :unit

  alias SaffronServer.Config.{Metrics, OperatorState}

  setup do
    store = SaffronServer.Metrics.Store
    original_state = :sys.get_state(store)

    :sys.replace_state(store, fn state ->
      %{state | rows: %{}, last_rollup_at_ms: nil}
    end)

    on_exit(fn ->
      :sys.replace_state(store, fn _state -> original_state end)
    end)

    :ok
  end

  test "metrics definitions load and remain bounded" do
    metrics = SaffronServer.Metrics.metrics()

    assert length(metrics) >= 10
    assert Enum.any?(metrics, &(&1.name == [:bootstrap, :replacement_decision]))
    assert Enum.any?(metrics, &(&1.name == [:bootstrap, :gateway_candidate_state_change]))
    assert Enum.any?(metrics, &(&1.name == [:carrier, :parse_reject]))
    assert Enum.any?(metrics, &(&1.name == [:path, :fallback_activation]))
    assert Enum.any?(metrics, &(&1.name == [:mesh, :route_selection]))
    assert Enum.any?(metrics, &(&1.name == [:quota, :denied]))
    assert Enum.any?(metrics, &(&1.name == [:system, :exit_policy_reject]))
    assert Enum.any?(metrics, &(&1.name == [:system, :exit_circuit_state_change]))
    assert SaffronServer.Metrics.Store.enabled?()
    assert length(SaffronServer.Metrics.Store.definitions()) == length(metrics)
  end

  test "metrics store status exposes alert and slo surfaces" do
    :telemetry.execute([:saffron_server, :session, :setup_attempt], %{count: 2}, %{profile: "p"})
    :telemetry.execute([:saffron_server, :session, :setup_success], %{count: 2}, %{profile: "p"})
    :telemetry.execute([:saffron_server, :path, :exchange_attempt], %{count: 3}, %{path_id: :dns})
    :telemetry.execute([:saffron_server, :path, :exchange_success], %{count: 3}, %{path_id: :dns})

    status = SaffronServer.Metrics.Store.status()

    assert status.snapshot_schema_version == 1
    assert status.alert_state in [:healthy, :degraded, :critical]
    assert is_list(status.alert_classes)
    assert status.slo_rollups.session_setup_success_ratio >= 1.0
    assert status.slo_rollups.dns_exchange_success_ratio >= 1.0
    assert is_integer(status.last_rollup_at_ms)
  end

  test "metrics store writes redacted snapshots" do
    dir =
      Path.join(System.tmp_dir!(), "saffron-metrics-store-#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf(dir) end)

    runtime =
      SaffronServer.Config.load!()
      |> then(fn runtime ->
        %{
          runtime
          | metrics: %Metrics{
              enabled: true,
              snapshot_enabled: true,
              snapshot_path: Path.join(dir, "metrics_snapshot.json"),
              snapshot_interval_ms: 60_000
            },
            operator_state: %OperatorState{
              enabled: true,
              dir: dir,
              snapshot_file: "operator_state.json",
              events_file: "operator_events.jsonl",
              max_events: 64
            }
        }
      end)

    {:ok, pid} =
      GenServer.start_link(SaffronServer.Metrics.Store,
        metrics: SaffronServer.Metrics.metrics(),
        runtime: runtime
      )

    :telemetry.execute([:saffron_server, :path, :exchange_attempt], %{count: 1}, %{
      path_id: "secret"
    })

    :telemetry.execute([:saffron_server, :quota, :denied], %{count: 1}, %{
      surface: :exit_dispatch,
      reason: :exit_circuit_open
    })

    send(pid, :write_snapshot)
    Process.sleep(50)

    snapshot =
      dir
      |> Path.join("metrics_snapshot.json")
      |> File.read!()
      |> Jason.decode!()

    assert Enum.any?(snapshot["rows"], &(&1["metric_name"] == "path.exchange_attempt"))
    assert Enum.any?(snapshot["rows"], &(&1["metric_name"] == "quota.denied"))

    path_row = Enum.find(snapshot["rows"], &(&1["metric_name"] == "path.exchange_attempt"))
    refute Map.has_key?(path_row["labels"], "path_id")

    GenServer.stop(pid)
  end

  test "metrics store rejects unsupported persisted snapshot schema versions" do
    previous_flag = Process.flag(:trap_exit, true)
    on_exit(fn -> Process.flag(:trap_exit, previous_flag) end)

    dir =
      Path.join(
        System.tmp_dir!(),
        "saffron-metrics-schema-#{System.unique_integer([:positive])}"
      )

    on_exit(fn -> File.rm_rf(dir) end)
    File.mkdir_p!(dir)

    snapshot_path = Path.join(dir, "metrics_snapshot.json")
    File.write!(snapshot_path, Jason.encode!(%{"schema_version" => 99}))

    runtime =
      SaffronServer.Config.load!()
      |> then(fn runtime ->
        %{
          runtime
          | metrics: %Metrics{
              enabled: true,
              snapshot_enabled: true,
              snapshot_path: snapshot_path,
              snapshot_interval_ms: 60_000
            },
            operator_state: %OperatorState{
              enabled: true,
              dir: dir,
              snapshot_file: "operator_state.json",
              events_file: "operator_events.jsonl",
              max_events: 64
            }
        }
      end)

    assert {:error, :unsupported_metrics_snapshot_version} =
             GenServer.start_link(SaffronServer.Metrics.Store,
               metrics: SaffronServer.Metrics.metrics(),
               runtime: runtime
             )
  end
end
