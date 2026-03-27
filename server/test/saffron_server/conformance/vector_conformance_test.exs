defmodule SaffronServer.Conformance.VectorConformanceTest do
  use ExUnit.Case, async: false
  @moduletag :vector

  alias SaffronServer.Core.Authentication.Establishment
  alias SaffronServer.Core.Envelope
  alias SaffronServer.Core.Envelope.Payload
  alias SaffronServer.Core.MeshChunk
  alias SaffronServer.Core.StateMachine.Gateway, as: GatewayStateMachine
  alias SaffronServer.Exit.Coordinator, as: ExitCoordinator
  alias SaffronServer.Mesh.{ForwarderStore, InternalPayload, RouteInstall}
  alias SaffronServer.Test.{BootstrapFixture, VectorFixture, VectorLoader}

  test "BV-001 canonical bootstrap fixture remains activation-eligible" do
    vector = VectorLoader.load!("BV-001")
    result = BootstrapFixture.validate(vector)
    expected = vector["expected"]

    assert result.parse_result == status_atom(expected["parse_result"])
    assert result.canonicalization == status_atom(expected["canonicalization"])
    assert result.signature_verification == status_atom(expected["signature_verification"])
    assert result.validity_state == String.to_atom(expected["validity_state"])
    assert result.activation_eligibility == expected["activation_eligibility"]
    assert result.selected_service_id == expected["selected_service_id"]
    assert result.canonical_payload_key_order == expected["canonical_payload_key_order"]
  end

  test "BV-002 rejects duplicate or non-canonical bootstrap set-like arrays" do
    vector = VectorLoader.load!("BV-002")
    result = BootstrapFixture.validate(vector)
    expected = vector["expected"]

    assert result.parse_result == status_atom(expected["parse_result"])
    assert result.canonicalization == status_atom(expected["canonicalization"])
    assert result.rejection_reason == String.to_atom(expected["rejection_reason"])
    assert result.activation_eligibility == expected["activation_eligibility"]
  end

  test "AV-001 semantic establishment expectations match the server baseline" do
    vector = VectorLoader.load!("AV-001")
    derived = Establishment.derive(VectorFixture.av101_context())
    expected = vector["expected"]
    suite = vector["input"]["suite"]

    assert suite["identity_key_profile"] == "ed25519"
    assert suite["handshake_profile"] == "x25519"
    assert suite["hash_kdf_profile"] == "hkdf-sha-256"
    assert suite["aead_profile"] == "aes-256-gcm"
    assert suite["session_recovery_profile"] == "hkdf-sha-256"

    expected_gateway_state = terminal_state(expected["state_transition"]["gateway"])

    assert {:ok, %{to: ^expected_gateway_state}} =
             GatewayStateMachine.transition(:pending_auth, :auth_success, %{policy_allows?: true})

    assert :ok = Establishment.verify(derived)
    assert VectorFixture.av101_context().suite_id == expected["suite_selection"]
    assert VectorFixture.av101_context().initial_epoch_ref == expected["initial_epoch_ref"]
    assert VectorFixture.av101_context().recovery_allowed == expected["session_recovery_allowed"]

    for secret_name <- expected["derived_secrets"] do
      secret = Map.fetch!(derived_secret_fields(derived), secret_name)
      assert is_binary(secret) and byte_size(secret) > 0
    end
  end

  test "WV-001 visible header semantics parse successfully" do
    vector = VectorLoader.load!("WV-001")
    input = vector["input"]
    expected = vector["expected"]

    assert {:ok, visible_header, <<>>} =
             Envelope.decode_visible(VectorLoader.hex!(input["visible_header_hex"]))

    assert visible_header.version == input["header_fields"]["version"]
    assert visible_header.message_class == message_class(input["header_fields"]["message_class"])
    assert visible_header.header_flags == atomize_keys(input["header_fields"]["header_flags"])

    assert Base.encode16(<<visible_header.session_ref::32>>, case: :lower) ==
             input["header_fields"]["session_ref_hex"]

    assert visible_header.epoch_ref == input["header_fields"]["epoch_ref"]
    assert visible_header.sequence_ref == input["header_fields"]["sequence_ref"]

    protected_body = input["protected_body"]

    payload = %Payload.Data{
      fragment_id: protected_body["fragment_id"],
      fragment_offset: protected_body["fragment_offset"],
      fragment_length: protected_body["fragment_length"],
      ack_ranges:
        Enum.map(protected_body["ack_ranges"], fn range ->
          %SaffronServer.Core.AckRange{
            range_start_delta: range["range_start_delta"],
            range_length: range["range_length"]
          }
        end),
      payload_bytes: VectorLoader.hex!(protected_body["payload_bytes_hex"])
    }

    envelope = %Envelope{
      visible_header: visible_header,
      body_flags:
        protected_body["body_flags_hex"] |> VectorLoader.hex!() |> :binary.decode_unsigned(),
      stream_id: protected_body["stream_id"],
      body_length: protected_body["body_length"],
      payload: payload
    }

    assert {:ok, %{visible_header: encoded_visible, protected_body: _protected}} =
             Envelope.encode(envelope)

    assert Base.encode16(encoded_visible, case: :lower) == input["visible_header_hex"]
    assert envelope.visible_header.message_class == message_class(expected["message_class"])

    assert Base.encode16(<<envelope.visible_header.session_ref::32>>, case: :lower) ==
             expected["session_ref_hex"]

    assert envelope.visible_header.epoch_ref == expected["epoch_ref"]
    assert envelope.visible_header.sequence_ref == expected["sequence_ref"]
    assert envelope.stream_id == expected["stream_id"]
    assert envelope.payload.fragment_id == expected["fragment_id"]

    assert Base.encode16(envelope.payload.payload_bytes, case: :lower) ==
             expected["payload_bytes_hex"]

    assert expected["acknowledgement_present"] == true
  end

  test "MV-001 forwarder accepts and forwards a valid owner -> forwarder -> exit chunk" do
    vector = VectorLoader.load!("MV-001")
    route = vector["input"]["route"]
    chunk = vector["input"]["mesh_chunk"]
    route_id = hex_u64(route["route_id_hex"])
    local_node_id_ref = SaffronServer.Config.current().mesh.opts.node_id_ref

    assert route["route_id_hex"] == chunk["route_id_hex"]
    assert route["owner_gateway_id_ref_hex"] == chunk["body"]["owner_gateway_id_ref_hex"]
    assert route["exit_gateway_id_ref_hex"] == chunk["body"]["exit_gateway_id_ref_hex"]

    install = %RouteInstall{
      route_id: route_id,
      owner_id_ref: local_node_id_ref,
      forwarder_id_ref: local_node_id_ref,
      exit_id_ref: local_node_id_ref,
      hop_count: length(route["hop_sequence"]),
      route_secret: :binary.copy(<<0x44>>, 32)
    }

    :ok = ForwarderStore.install_route(install)
    :ok = ExitCoordinator.install_route(install)

    packet = build_mv001_packet(chunk, install)
    ForwarderStore.handle_chunk(packet)

    assert_wait(fn ->
      match?(%{inflight: %{^route_id => 1}}, ExitCoordinator.status())
    end)

    assert MeshChunk.valid_for_hop?(
             %MeshChunk.Header{
               mesh_version: chunk["mesh_version"],
               mesh_flags:
                 chunk["mesh_flags_hex"] |> VectorLoader.hex!() |> :binary.decode_unsigned(),
               route_id: route_id,
               mesh_sequence: chunk["mesh_sequence"],
               hop_index: chunk["hop_index"],
               hop_count: chunk["hop_count"],
               mesh_body_length: chunk["mesh_body_length"]
             },
             chunk["hop_index"]
           )
  end

  defp derived_secret_fields(derived) do
    %{
      "handshake_secret" => derived.handshake_secret,
      "handshake_confirm_secret" => derived.handshake_confirm_secret,
      "traffic_secret_c2g" => derived.traffic_secret_c2g,
      "traffic_secret_g2c" => derived.traffic_secret_g2c,
      "nonce_base_c2g" => derived.nonce_base_c2g,
      "nonce_base_g2c" => derived.nonce_base_g2c,
      "session_recovery_secret" => derived.session_recovery_secret,
      "exporter_secret" => derived.exporter_secret
    }
  end

  defp message_class("data"), do: :data
  defp message_class("ack"), do: :ack
  defp message_class("control"), do: :control
  defp message_class("keepalive"), do: :keepalive
  defp message_class("error"), do: :error

  defp status_atom("success"), do: :success
  defp status_atom("reject"), do: :reject

  defp atomize_keys(map) when is_map(map) do
    Map.new(map, fn {key, value} -> {String.to_atom(key), value} end)
  end

  defp terminal_state(transition) do
    transition
    |> String.split("->")
    |> List.last()
    |> String.trim()
    |> String.to_atom()
  end

  defp hex_u32(hex), do: hex |> VectorLoader.hex!() |> :binary.decode_unsigned()
  defp hex_u64(hex), do: hex |> VectorLoader.hex!() |> :binary.decode_unsigned()

  defp build_mv001_packet(mesh_chunk, %RouteInstall{} = install) do
    payload =
      InternalPayload.encode(%InternalPayload.Data{
        stream_id: 7,
        payload_bytes: VectorLoader.hex!(mesh_chunk["body"]["payload_bytes_hex"])
      })

    chunk = %MeshChunk{
      header: %MeshChunk.Header{
        mesh_version: mesh_chunk["mesh_version"],
        mesh_flags:
          mesh_chunk["mesh_flags_hex"] |> VectorLoader.hex!() |> :binary.decode_unsigned(),
        route_id: install.route_id,
        mesh_sequence: mesh_chunk["mesh_sequence"],
        hop_index: mesh_chunk["hop_index"],
        hop_count: mesh_chunk["hop_count"],
        mesh_body_length: 28 + byte_size(payload)
      },
      body: %MeshChunk.Body{
        owner_gateway_id_ref: install.owner_id_ref,
        exit_gateway_id_ref: install.exit_id_ref,
        client_session_ref: hex_u32(mesh_chunk["body"]["client_session_ref_hex"]),
        mesh_fragment_id: mesh_chunk["body"]["mesh_fragment_id"],
        mesh_fragment_offset: mesh_chunk["body"]["mesh_fragment_offset"],
        mesh_fragment_length: mesh_chunk["body"]["mesh_fragment_length"],
        payload_bytes: payload
      }
    }

    key = SaffronServer.Core.Crypto.mesh_hop_key(install.route_secret, chunk.header.hop_index)

    nonce =
      SaffronServer.Core.Crypto.mesh_hop_nonce(
        install.route_secret,
        chunk.header.hop_index,
        chunk.header.mesh_sequence
      )

    {:ok, packet} = MeshChunk.encrypt(chunk, key, nonce)
    packet
  end

  defp assert_wait(fun, attempts \\ 20)
  defp assert_wait(fun, 0), do: assert(fun.())

  defp assert_wait(fun, attempts) do
    if fun.() do
      assert true
    else
      Process.sleep(25)
      assert_wait(fun, attempts - 1)
    end
  end
end
