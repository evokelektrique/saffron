defmodule SaffronServer.OperatorState.StoreTest do
  use ExUnit.Case, async: false
  @moduletag :unit

  alias SaffronServer.Bootstrap.Revocation
  alias SaffronServer.Bootstrap.Store, as: BootstrapStore
  alias SaffronServer.Config.{Metrics, OperatorState}
  alias SaffronServer.OperatorState.Store

  test "durable operator state snapshot reloads active bootstrap and revocations" do
    dir =
      Path.join(System.tmp_dir!(), "saffron-operator-state-#{System.unique_integer([:positive])}")

    on_exit(fn -> File.rm_rf(dir) end)

    runtime = durable_runtime(dir)

    revocation =
      Revocation.from_source!(%{
        scope: :authorization_handle,
        revocation_handle: "rev-0001",
        revoked_at: System.system_time(:second),
        reason_code: "authorization_revoked"
      })

    {store, _affected} =
      runtime.bootstrap
      |> BootstrapStore.new()
      |> BootstrapStore.apply_revocation(revocation)

    assert {:ok, persisted_runtime, _persisted_store, info} =
             Store.load_or_initialize(runtime, store)

    assert info.loaded? == true
    assert File.exists?(Path.join(dir, "operator_state.json"))

    assert {:ok, loaded_runtime, loaded_store, _info} =
             Store.load_or_initialize(runtime, BootstrapStore.new(runtime.bootstrap))

    assert loaded_runtime.bootstrap.envelope.record_id ==
             persisted_runtime.bootstrap.envelope.record_id

    assert BootstrapStore.authorization_revoked?(loaded_store, "rev-0001")
  end

  test "corrupt durable operator state snapshot fails closed" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "saffron-operator-corrupt-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "operator_state.json"), "{not-json")
    on_exit(fn -> File.rm_rf(dir) end)

    runtime = durable_runtime(dir)

    assert {:error, :invalid_operator_state_snapshot} =
             Store.load_or_initialize(runtime, BootstrapStore.new(runtime.bootstrap))
  end

  test "unsupported durable operator state snapshot schema fails closed" do
    dir =
      Path.join(
        System.tmp_dir!(),
        "saffron-operator-schema-#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "operator_state.json"), Jason.encode!(%{"schema_version" => 99}))
    on_exit(fn -> File.rm_rf(dir) end)

    runtime = durable_runtime(dir)

    assert {:error, :unsupported_operator_state_version} =
             Store.load_or_initialize(runtime, BootstrapStore.new(runtime.bootstrap))
  end

  defp durable_runtime(dir) do
    runtime = SaffronServer.Config.load!()

    %{
      runtime
      | posture: :production,
        operator_state: %OperatorState{
          enabled: true,
          dir: dir,
          snapshot_file: "operator_state.json",
          events_file: "operator_events.jsonl",
          max_events: 64
        },
        metrics: %Metrics{
          enabled: true,
          snapshot_enabled: true,
          snapshot_path: Path.join(dir, "metrics_snapshot.json"),
          snapshot_interval_ms: 1_000
        }
    }
  end
end
