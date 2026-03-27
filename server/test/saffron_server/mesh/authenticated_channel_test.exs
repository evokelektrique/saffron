defmodule SaffronServer.Mesh.AuthenticatedChannelTest do
  use ExUnit.Case, async: false
  @moduletag :integration

  alias SaffronServer.Config.Service
  alias SaffronServer.Core.Crypto
  alias SaffronServer.Mesh.{AuthenticatedChannel, Peer, PeerIdentityKey, SecureSocket}

  test "authenticated channel binds enrolled peers and carries encrypted payloads" do
    test_pid = self()
    initiator_private = :binary.copy(<<0x41>>, 32)
    responder_private = :binary.copy(<<0x42>>, 32)
    initiator_public = Crypto.x25519_public_from_private(initiator_private)
    responder_public = Crypto.x25519_public_from_private(responder_private)

    {:ok, listen_socket} =
      :gen_tcp.listen(0, [
        :binary,
        packet: :raw,
        active: false,
        nodelay: true,
        reuseaddr: true,
        ip: {127, 0, 0, 1}
      ])

    {:ok, {_ip, port}} = :inet.sockname(listen_socket)

    responder_service =
      mesh_service(responder_private, responder_public, [
        %Peer{
          node_id_ref: 0x21,
          role: :owner,
          host: {127, 0, 0, 1},
          port: 41_001,
          admission: :admitted,
          topology_generation: "topology-generation-01",
          accepted_identity_keys: [
            %PeerIdentityKey{
              key_id: "mesh-key-owner-01",
              generation: "mesh-generation-01",
              public_key: initiator_public
            }
          ]
        }
      ])

    acceptor =
      Task.async(fn ->
        {:ok, tcp_socket} = :gen_tcp.accept(listen_socket)

        send(
          test_pid,
          {:accept_result, AuthenticatedChannel.accept(tcp_socket, responder_service, test_pid)}
        )
      end)

    initiator_service = mesh_service(initiator_private, initiator_public, [])

    peer =
      %Peer{
        node_id_ref: 0x31,
        role: :forwarder,
        host: {127, 0, 0, 1},
        port: port,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          %PeerIdentityKey{
            key_id: "mesh-key-forwarder-01",
            generation: "mesh-generation-01",
            public_key: responder_public
          }
        ]
      }

    assert {:ok, initiator_socket, initiator_binding} =
             AuthenticatedChannel.connect(peer, initiator_service, test_pid)

    assert_receive {:accept_result, {:ok, responder_socket, responder_binding}}, 1_000
    Task.await(acceptor)

    assert initiator_binding.identity_key_id == "mesh-key-forwarder-01"
    assert responder_binding.identity_key_id == "mesh-key-owner-01"
    assert initiator_binding.topology_generation == "topology-generation-01"
    assert responder_binding.topology_generation == "topology-generation-01"

    assert :ok = SecureSocket.set_active(responder_socket, :once)
    assert :ok = SecureSocket.send(initiator_socket, "mesh-auth-ping")
    assert_receive {:noise, ^responder_socket, "mesh-auth-ping"}, 1_000

    assert :ok = SecureSocket.set_active(initiator_socket, :once)
    assert :ok = SecureSocket.send(responder_socket, "mesh-auth-pong")
    assert_receive {:noise, ^initiator_socket, "mesh-auth-pong"}, 1_000

    assert :ok = close_socket(initiator_socket)
    assert :ok = close_socket(responder_socket)
    :gen_tcp.close(listen_socket)
  end

  test "authenticated channel rejects unenrolled initiators" do
    test_pid = self()
    initiator_private = :binary.copy(<<0x43>>, 32)
    responder_private = :binary.copy(<<0x44>>, 32)
    initiator_public = Crypto.x25519_public_from_private(initiator_private)
    responder_public = Crypto.x25519_public_from_private(responder_private)

    {:ok, listen_socket} =
      :gen_tcp.listen(0, [
        :binary,
        packet: :raw,
        active: false,
        nodelay: true,
        reuseaddr: true,
        ip: {127, 0, 0, 1}
      ])

    {:ok, {_ip, port}} = :inet.sockname(listen_socket)
    responder_service = mesh_service(responder_private, responder_public, [])

    acceptor =
      Task.async(fn ->
        {:ok, tcp_socket} = :gen_tcp.accept(listen_socket)

        send(
          test_pid,
          {:accept_result, AuthenticatedChannel.accept(tcp_socket, responder_service, test_pid)}
        )
      end)

    initiator_service = mesh_service(initiator_private, initiator_public, [])

    peer =
      %Peer{
        node_id_ref: 0x41,
        role: :forwarder,
        host: {127, 0, 0, 1},
        port: port,
        admission: :admitted,
        topology_generation: "topology-generation-01",
        accepted_identity_keys: [
          %PeerIdentityKey{
            key_id: "mesh-key-forwarder-01",
            generation: "mesh-generation-01",
            public_key: responder_public
          }
        ]
      }

    assert {:error, :mesh_peer_handshake_failed} =
             AuthenticatedChannel.connect(peer, initiator_service, test_pid)

    assert_receive {:accept_result, {:error, :mesh_peer_not_enrolled}}, 1_000
    Task.await(acceptor)
    :gen_tcp.close(listen_socket)
  end

  defp mesh_service(identity_private_key, identity_public_key, peers) do
    %Service{
      name: :mesh,
      enabled: true,
      opts: %{
        listen_ip: {127, 0, 0, 1},
        identity_private_key: identity_private_key,
        identity_public_key: identity_public_key,
        identity_key_id: "mesh-key-local-01",
        identity_generation: "mesh-generation-01",
        topology_generation: "topology-generation-01",
        peers: peers
      }
    }
  end

  defp close_socket({:mesh_secure, pid} = socket) do
    try do
      if Process.alive?(pid) do
        SecureSocket.close(socket)
      else
        :ok
      end
    catch
      :exit, _reason -> :ok
    end
  end
end
