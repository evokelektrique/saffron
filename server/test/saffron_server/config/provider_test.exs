defmodule SaffronServer.Config.ProviderTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Bootstrap.Store, as: BootstrapStore
  alias SaffronServer.Config
  alias SaffronServer.Config.Provider

  test "production lifecycle APIs require durable state readiness" do
    runtime = %{Config.load!() | posture: :production}

    state = %{
      runtime: runtime,
      stale_timer_ref: nil,
      store: BootstrapStore.new(runtime.bootstrap),
      operator_state: %{loaded?: false, readiness: :blocked}
    }

    assert {:reply, {:error, :operator_lifecycle_requires_durable_state}, ^state} =
             Provider.handle_call(
               {:stage_bootstrap, [path: "/tmp/bootstrap.json"]},
               self(),
               state
             )

    assert {:reply, {:error, :operator_lifecycle_requires_durable_state}, ^state} =
             Provider.handle_call({:activate_bootstrap, "bootstrap-next"}, self(), state)

    assert {:reply, {:error, :operator_lifecycle_requires_durable_state}, ^state} =
             Provider.handle_call(
               {:reload_bootstrap, [path: "/tmp/bootstrap.json"]},
               self(),
               state
             )

    assert {:reply, {:error, :operator_lifecycle_requires_durable_state}, ^state} =
             Provider.handle_call(
               {:revoke_bootstrap, [record_id: "bootstrap-next"]},
               self(),
               state
             )

    assert {:reply, {:error, :operator_lifecycle_requires_durable_state}, ^state} =
             Provider.handle_call(
               {:revoke_authorization_handle, "rev-0001", []},
               self(),
               state
             )
  end
end
