defmodule SaffronServer.ApplicationTest do
  use ExUnit.Case, async: false
  @moduletag :unit

  test "the root supervisor starts the planned subsystem children" do
    assert Process.whereis(SaffronServer.Supervisor)
    assert Process.whereis(SaffronServer.Config.Provider)
    assert Process.whereis(SaffronServer.Cluster)
    assert Process.whereis(SaffronServer.SystemTables)
    assert Process.whereis(SaffronServer.OperatorReporter)
    assert Process.whereis(SaffronServer.Gateway.Supervisor)
    assert Process.whereis(SaffronServer.Mesh.Supervisor)
    assert Process.whereis(SaffronServer.Exit.Supervisor)
    assert Process.whereis(SaffronServer.Sim.Supervisor)
  end

  test "gateway starts with live dns ingress and simulation harness is available" do
    assert %{phase: :owner_gateway, listener: %{port: port}} =
             SaffronServer.Gateway.Coordinator.status()

    assert is_integer(port) and port > 0

    assert %{phase: :mesh_runtime, local_node_id_ref: 0x11} =
             SaffronServer.Mesh.Coordinator.status()

    assert %{phase: :http_exit} = SaffronServer.Exit.Coordinator.status()

    assert %{phase: :simulation_harness, scenarios: scenarios} =
             SaffronServer.Sim.Coordinator.status()

    assert :healthy_owner_exit in scenarios
  end

  test "runtime status exposes posture, operator state mode, and listener fronting" do
    status = SaffronServer.runtime_status()

    assert status.posture == :prototype
    assert status.readiness == :ready
    assert status.readiness_reason == nil

    assert %{
             operator_state_mode: :ephemeral_prototype_only,
             bootstrap_state: :active,
             readiness: :ready,
             bootstrap_uri: bootstrap_uri
           } =
             status.bootstrap

    assert bootstrap_uri == SaffronServer.bootstrap_uri()
    assert String.starts_with?(bootstrap_uri, "saffron://")

    assert %{enabled: true, snapshot_enabled: false} = status.metrics

    assert %{
             enabled: true,
             phase: :owner_gateway,
             listener: %{
               protocol: :udp,
               ingress_adapter: SaffronServer.Gateway.DnsAdapter,
               fronting_mode: :direct_udp,
               fronting_tcp_capable: false
             }
           } = status.gateway

    assert %{enabled: true, listen_ip: {127, 0, 0, 1}} = status.mesh
    assert %{enabled: true, phase: :simulation_harness} = status.simulation
    assert %{policy: :exact_v1_only, protocol_version: 1, suite_id: 1} = status.compatibility
  end

  test "health status exposes liveness readiness and slo rollups" do
    status = SaffronServer.health_status()

    assert status.liveness == :live
    assert status.readiness == :ready
    assert status.alert_state == :healthy
    assert status.alert_classes == []
    assert Map.has_key?(status.slo_rollups, :session_setup_success_ratio)
    assert Map.has_key?(status.slo_rollups, :dns_exchange_success_ratio)
    assert status.compatibility.policy == :exact_v1_only
  end

  test "foundation ets tables exist" do
    for table_name <- SaffronServer.SystemTables.table_names() do
      assert :undefined != :ets.whereis(table_name)
    end
  end
end
