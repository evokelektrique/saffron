defmodule SaffronServer.Acceptance.ChaosCatalogTest do
  use ExUnit.Case, async: false
  @moduletag :chaos

  alias SaffronServer.Test.SimAssertions

  test "ci-safe disaster drills remain executable" do
    for scenario <- [:bootstrap_expiry, :forwarder_failure_return, :exit_failure_recovery_return] do
      run =
        SimAssertions.single_run!(scenario: scenario, profile: :p_steady, seed: 21, trace: true)

      assert run.summary.run_status in [:completed, :completed_with_failures]
    end
  end

  test "disaster catalog is versioned and names the production drill set" do
    path = Path.expand("../docs/disaster-catalog.md", File.cwd!())
    body = File.read!(path)

    assert body =~ "Catalog Version: 1"
    assert body =~ "listener_restart_active_traffic"
    assert body =~ "bootstrap_stale_under_load"
    assert body =~ "bootstrap_revocation_under_load"
    assert body =~ "mesh_peer_flap_recovery"
    assert body =~ "restart_with_durable_operator_state_recovery"
  end
end
