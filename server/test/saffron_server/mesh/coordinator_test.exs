defmodule SaffronServer.Mesh.CoordinatorTest do
  use ExUnit.Case, async: false
  @moduletag :integration

  alias SaffronServer.Exit.Coordinator, as: ExitCoordinator
  alias SaffronServer.Mesh.{Coordinator, RouteInstall, Transport}

  test "authenticated hello messages update connection bookkeeping" do
    sender_pid = self()
    peer_id = 0x44

    refute Coordinator.connected_peer?(peer_id)

    binding = %{
      peer: %SaffronServer.Mesh.Peer{
        node_id_ref: peer_id,
        role: :forwarder,
        host: {127, 0, 0, 1},
        port: 41_022,
        admission: :admitted,
        topology_generation: "mesh-topology-test-01",
        accepted_identity_keys: []
      },
      identity_key_id: "mesh-peer-forwarder-01",
      identity_generation: "mesh-generation-01",
      topology_generation: "mesh-topology-test-01"
    }

    assert {:ok, _hello} = Coordinator.register_authenticated_connection(sender_pid, binding)

    :ok =
      Coordinator.handle_transport_message(
        sender_pid,
        Transport.hello(
          peer_id,
          :forwarder,
          "mesh-topology-test-01",
          "mesh-generation-01",
          "mesh-peer-forwarder-01"
        )
      )

    assert_wait(fn ->
      Coordinator.connected_peer?(peer_id) and peer_id in Coordinator.status().connected_peers
    end)

    :ok = Coordinator.unregister_connection(sender_pid)

    assert_wait(fn ->
      not Coordinator.connected_peer?(peer_id) and
        peer_id not in Coordinator.status().connected_peers
    end)
  end

  test "local typed route installs dispatch without framed transport calls from protocol code" do
    local_node_id_ref = Coordinator.local_node_id_ref()
    before_routes = ExitCoordinator.status().routes

    install = %RouteInstall{
      route_id: System.unique_integer([:positive]),
      owner_id_ref: local_node_id_ref,
      forwarder_id_ref: nil,
      exit_id_ref: local_node_id_ref,
      hop_count: 2,
      route_secret: :binary.copy(<<0x55>>, 32)
    }

    assert :ok = Coordinator.send_route_install(local_node_id_ref, install, true)

    assert_wait(fn ->
      ExitCoordinator.status().routes >= before_routes + 1
    end)
  end

  defp assert_wait(fun, attempts \\ 20)
  defp assert_wait(fun, 0), do: assert(fun.())

  defp assert_wait(fun, attempts) do
    if fun.() do
      :ok
    else
      Process.sleep(25)
      assert_wait(fun, attempts - 1)
    end
  end
end
