defmodule SaffronServer.Mesh.AuthenticatedChannel do
  @moduledoc false

  alias SaffronServer.Config.Service
  alias SaffronServer.Core.Crypto
  alias SaffronServer.Mesh.Peer

  @handshake_timeout_ms 5_000

  @spec connect(Peer.t(), Service.t(), pid()) ::
          {:ok, tuple(), map()} | {:error, atom()}
  def connect(%Peer{} = peer, %Service{} = service, owner_pid) do
    local_private_key = Map.fetch!(service.opts, :identity_private_key)
    local_public_key = Map.fetch!(service.opts, :identity_public_key)

    peer.accepted_identity_keys
    |> Enum.sort_by(& &1.generation, :desc)
    |> Enum.reduce_while({:error, :mesh_peer_auth_failed}, fn identity_key, _acc ->
      connect_opts = [
        :binary,
        packet: :raw,
        active: false,
        nodelay: true,
        ifaddr: Map.get(service.opts, :listen_ip, {127, 0, 0, 1})
      ]

      case :gen_tcp.connect(peer.host, peer.port, connect_opts, @handshake_timeout_ms) do
        {:ok, tcp_socket} ->
          case do_connect(
                 tcp_socket,
                 local_private_key,
                 local_public_key,
                 identity_key.public_key,
                 owner_pid
               ) do
            {:ok, socket_ref} ->
              {:halt,
               {:ok, socket_ref,
                %{
                  peer: peer,
                  identity_key_id: identity_key.key_id,
                  identity_generation: identity_key.generation,
                  topology_generation: peer.topology_generation,
                  remote_ip: peer.host
                }}}

            {:error, _reason} = error ->
              _ = :gen_tcp.close(tcp_socket)
              {:cont, error}
          end

        {:error, _reason} ->
          {:cont, {:error, :mesh_peer_connect_failed}}
      end
    end)
  end

  @spec accept(port(), Service.t(), pid()) :: {:ok, tuple(), map()} | {:error, atom()}
  def accept(tcp_socket, %Service{} = service, owner_pid) when is_port(tcp_socket) do
    with {:ok, {remote_ip, _remote_port}} <- :inet.peername(tcp_socket),
         {:ok, message_1} <- recv_handshake_message(tcp_socket),
         {:ok, matched} <- match_initiator(message_1, remote_ip, service),
         {:ok, socket_ref} <-
           complete_responder_handshake(tcp_socket, matched, service, owner_pid) do
      {:ok, socket_ref,
       %{
         peer: matched.peer,
         identity_key_id: matched.identity_key.key_id,
         identity_generation: matched.identity_key.generation,
         topology_generation: matched.peer.topology_generation,
         remote_ip: remote_ip
       }}
    else
      {:error, _reason} = error -> error
    end
  end

  defp do_connect(tcp_socket, local_private_key, local_public_key, remote_public_key, owner_pid) do
    initiator_ephemeral_private = strong_private_key()
    initiator_ephemeral_public = Crypto.x25519_public_from_private(initiator_ephemeral_private)

    static_secret = Crypto.x25519_shared_secret(local_private_key, remote_public_key)
    es_secret = Crypto.x25519_shared_secret(initiator_ephemeral_private, remote_public_key)

    proof_1 =
      Crypto.hkdf(static_secret <> es_secret, "saffron/mesh-proof-1", 32)
      |> Crypto.hmac_sha256(initiator_ephemeral_public <> local_public_key <> remote_public_key)

    :ok =
      send_handshake_message(
        tcp_socket,
        initiator_ephemeral_public <> local_public_key <> proof_1
      )

    with {:ok, response} <- recv_handshake_message(tcp_socket),
         {:ok, responder_ephemeral_public, proof_2} <- parse_message_2(response),
         true <-
           verify_proof_2(
             proof_2,
             initiator_ephemeral_public,
             responder_ephemeral_public,
             local_private_key,
             initiator_ephemeral_private,
             remote_public_key
           ) || {:error, :mesh_peer_auth_failed},
         {tx_key, rx_key} <-
           derive_session_keys(
             :initiator,
             initiator_ephemeral_public,
             responder_ephemeral_public,
             local_private_key,
             initiator_ephemeral_private,
             local_public_key,
             remote_public_key,
             proof_1,
             proof_2
           ),
         {:ok, socket_ref} <-
           SaffronServer.Mesh.SecureSocket.start_link(tcp_socket, rx_key, tx_key, owner_pid) do
      {:ok, socket_ref}
    else
      {:error, _reason} = error -> error
    end
  end

  defp match_initiator(message_1, remote_ip, %Service{} = service) do
    with {:ok, initiator_ephemeral_public, initiator_public_key, proof_1} <-
           parse_message_1(message_1),
         candidates <-
           service.opts
           |> Map.get(:peers, [])
           |> Enum.filter(fn peer -> peer.admission == :admitted and peer.host == remote_ip end) do
      candidates
      |> Enum.flat_map(fn peer ->
        Enum.map(peer.accepted_identity_keys, fn identity_key -> {peer, identity_key} end)
      end)
      |> Enum.reduce_while({:error, :mesh_peer_not_enrolled}, fn {peer, identity_key}, _acc ->
        local_private_key = Map.fetch!(service.opts, :identity_private_key)
        local_public_key = Map.fetch!(service.opts, :identity_public_key)

        static_secret = Crypto.x25519_shared_secret(local_private_key, initiator_public_key)
        es_secret = Crypto.x25519_shared_secret(local_private_key, initiator_ephemeral_public)

        expected_proof =
          Crypto.hkdf(static_secret <> es_secret, "saffron/mesh-proof-1", 32)
          |> Crypto.hmac_sha256(
            initiator_ephemeral_public <> initiator_public_key <> local_public_key
          )

        if identity_key.public_key == initiator_public_key and proof_1 == expected_proof do
          {:halt,
           {:ok,
            %{
              peer: peer,
              identity_key: identity_key,
              initiator_ephemeral_public: initiator_ephemeral_public,
              initiator_public_key: initiator_public_key,
              proof_1: proof_1
            }}}
        else
          {:cont, {:error, :mesh_peer_auth_failed}}
        end
      end)
    end
  end

  defp complete_responder_handshake(tcp_socket, matched, %Service{} = service, owner_pid) do
    local_private_key = Map.fetch!(service.opts, :identity_private_key)
    local_public_key = Map.fetch!(service.opts, :identity_public_key)
    responder_ephemeral_private = strong_private_key()
    responder_ephemeral_public = Crypto.x25519_public_from_private(responder_ephemeral_private)

    proof_2 =
      build_proof_2(
        matched.initiator_ephemeral_public,
        responder_ephemeral_public,
        matched.initiator_public_key,
        local_private_key,
        responder_ephemeral_private,
        local_public_key
      )

    :ok = send_handshake_message(tcp_socket, responder_ephemeral_public <> proof_2)

    {tx_key, rx_key} =
      derive_session_keys(
        :responder,
        matched.initiator_ephemeral_public,
        responder_ephemeral_public,
        local_private_key,
        responder_ephemeral_private,
        matched.initiator_public_key,
        local_public_key,
        matched.proof_1,
        proof_2
      )

    SaffronServer.Mesh.SecureSocket.start_link(tcp_socket, rx_key, tx_key, owner_pid)
  end

  defp build_proof_2(
         initiator_ephemeral_public,
         responder_ephemeral_public,
         initiator_public_key,
         responder_static_private,
         responder_ephemeral_private,
         responder_public_key
       ) do
    static_secret = Crypto.x25519_shared_secret(responder_static_private, initiator_public_key)
    es_secret = Crypto.x25519_shared_secret(responder_static_private, initiator_ephemeral_public)
    se_secret = Crypto.x25519_shared_secret(responder_ephemeral_private, initiator_public_key)

    ee_secret =
      Crypto.x25519_shared_secret(responder_ephemeral_private, initiator_ephemeral_public)

    Crypto.hkdf(static_secret <> es_secret <> se_secret <> ee_secret, "saffron/mesh-proof-2", 32)
    |> Crypto.hmac_sha256(
      initiator_ephemeral_public <>
        responder_ephemeral_public <> initiator_public_key <> responder_public_key
    )
  end

  defp verify_proof_2(
         proof_2,
         initiator_ephemeral_public,
         responder_ephemeral_public,
         initiator_static_private,
         initiator_ephemeral_private,
         responder_public_key
       ) do
    static_secret = Crypto.x25519_shared_secret(initiator_static_private, responder_public_key)
    es_secret = Crypto.x25519_shared_secret(initiator_ephemeral_private, responder_public_key)
    se_secret = Crypto.x25519_shared_secret(initiator_static_private, responder_ephemeral_public)

    ee_secret =
      Crypto.x25519_shared_secret(initiator_ephemeral_private, responder_ephemeral_public)

    expected =
      Crypto.hkdf(
        static_secret <> es_secret <> se_secret <> ee_secret,
        "saffron/mesh-proof-2",
        32
      )
      |> Crypto.hmac_sha256(
        initiator_ephemeral_public <>
          responder_ephemeral_public <>
          Crypto.x25519_public_from_private(initiator_static_private) <> responder_public_key
      )

    expected == proof_2
  end

  defp derive_session_keys(
         role,
         initiator_ephemeral_public,
         responder_ephemeral_public,
         local_static_private,
         local_ephemeral_private,
         initiator_public_key,
         responder_public_key,
         proof_1,
         proof_2
       ) do
    {static_secret, es_secret, se_secret, ee_secret} =
      case role do
        :initiator ->
          {
            Crypto.x25519_shared_secret(local_static_private, responder_public_key),
            Crypto.x25519_shared_secret(local_ephemeral_private, responder_public_key),
            Crypto.x25519_shared_secret(local_static_private, responder_ephemeral_public),
            Crypto.x25519_shared_secret(local_ephemeral_private, responder_ephemeral_public)
          }

        :responder ->
          {
            Crypto.x25519_shared_secret(local_static_private, initiator_public_key),
            Crypto.x25519_shared_secret(local_static_private, initiator_ephemeral_public),
            Crypto.x25519_shared_secret(local_ephemeral_private, initiator_public_key),
            Crypto.x25519_shared_secret(local_ephemeral_private, initiator_ephemeral_public)
          }
      end

    transcript =
      initiator_ephemeral_public <>
        responder_ephemeral_public <>
        initiator_public_key <>
        responder_public_key <> proof_1 <> proof_2

    session_secret =
      Crypto.hkdf(
        static_secret <> es_secret <> se_secret <> ee_secret <> transcript,
        "saffron/mesh-session",
        32
      )

    initiator_to_responder =
      Crypto.hkdf(session_secret, "saffron/mesh-initiator-to-responder", 32)

    responder_to_initiator =
      Crypto.hkdf(session_secret, "saffron/mesh-responder-to-initiator", 32)

    case role do
      :initiator ->
        {initiator_to_responder, responder_to_initiator}

      :responder ->
        {responder_to_initiator, initiator_to_responder}
    end
  end

  defp parse_message_1(
         <<initiator_ephemeral_public::binary-size(32), initiator_public_key::binary-size(32),
           proof_1::binary-size(32)>>
       ) do
    {:ok, initiator_ephemeral_public, initiator_public_key, proof_1}
  end

  defp parse_message_1(_message), do: {:error, :mesh_peer_auth_failed}

  defp parse_message_2(<<responder_ephemeral_public::binary-size(32), proof_2::binary-size(32)>>) do
    {:ok, responder_ephemeral_public, proof_2}
  end

  defp parse_message_2(_message), do: {:error, :mesh_peer_auth_failed}

  defp recv_handshake_message(tcp_socket) do
    with {:ok, <<length::16>>} <- :gen_tcp.recv(tcp_socket, 2, @handshake_timeout_ms),
         {:ok, message} <- :gen_tcp.recv(tcp_socket, length, @handshake_timeout_ms) do
      {:ok, message}
    else
      {:error, :timeout} -> {:error, :mesh_peer_handshake_timeout}
      {:error, _reason} -> {:error, :mesh_peer_handshake_failed}
    end
  end

  defp send_handshake_message(tcp_socket, message) do
    case :gen_tcp.send(tcp_socket, <<byte_size(message)::16, message::binary>>) do
      :ok -> :ok
      {:error, _reason} -> {:error, :mesh_peer_handshake_send_failed}
    end
  end

  defp strong_private_key do
    :crypto.strong_rand_bytes(32)
  end
end
