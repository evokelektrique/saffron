defmodule SaffronServer.Core.CryptoAndVectorsTest do
  use ExUnit.Case, async: true
  @moduletag :vector

  alias SaffronServer.Core.Authentication.{AuthorizationObject, Establishment}
  alias SaffronServer.Core.Envelope
  alias SaffronServer.Core.Envelope.{Payload, VisibleHeader}
  alias SaffronServer.Core.{AckRange, MeshChunk}
  alias SaffronServer.Test.{VectorFixture, VectorLoader}

  test "AV-101 establishment bytes and derived values are exact" do
    vector = VectorLoader.load!("AV-101")
    fixed_keys = vector["fixed_keys"]
    messages = vector["messages"]
    derived_values = vector["derived_values"]
    result = Establishment.derive(VectorFixture.av101_context())

    assert Base.encode16(result.issuer_public_key, case: :lower) ==
             fixed_keys["issuer_public_key_hex"]

    assert Base.encode16(result.client_public_key, case: :lower) ==
             fixed_keys["client_public_key_hex"]

    assert Base.encode16(result.gateway_public_key, case: :lower) ==
             fixed_keys["gateway_public_key_hex"]

    assert Base.encode16(result.client_ephemeral_public_key, case: :lower) ==
             fixed_keys["client_ephemeral_public_key_hex"]

    assert Base.encode16(result.gateway_ephemeral_public_key, case: :lower) ==
             fixed_keys["gateway_ephemeral_public_key_hex"]

    assert Base.encode16(AuthorizationObject.canonical_bytes(result.authorization_object),
             case: :lower
           ) ==
             vector["authorization_object"]["canonical_bytes_hex"]

    assert Base.encode16(result.client_hello, case: :lower) ==
             messages["client_hello_hex"]

    assert Base.encode16(result.gateway_hello, case: :lower) ==
             messages["gateway_hello_hex"]

    assert Base.encode16(result.client_finish, case: :lower) ==
             messages["client_finish_hex"]

    assert Base.encode16(result.gateway_finish, case: :lower) ==
             messages["gateway_finish_hex"]

    assert Base.encode16(result.handshake_secret, case: :lower) ==
             derived_values["handshake_secret_hex"]

    assert Base.encode16(result.handshake_confirm_secret, case: :lower) ==
             derived_values["handshake_confirm_secret_hex"]

    assert Base.encode16(result.traffic_secret_c2g, case: :lower) ==
             derived_values["traffic_secret_c2g_hex"]

    assert Base.encode16(result.traffic_secret_g2c, case: :lower) ==
             derived_values["traffic_secret_g2c_hex"]

    assert Base.encode16(result.nonce_base_c2g, case: :lower) ==
             derived_values["nonce_base_c2g_hex"]

    assert Base.encode16(result.nonce_base_g2c, case: :lower) ==
             derived_values["nonce_base_g2c_hex"]

    assert Base.encode16(result.mesh_traffic_secret, case: :lower) ==
             derived_values["mesh_traffic_secret_hex"]

    assert Base.encode16(result.mesh_nonce_base, case: :lower) ==
             derived_values["mesh_nonce_base_hex"]

    assert Base.encode16(result.session_recovery_secret, case: :lower) ==
             derived_values["session_recovery_secret_hex"]

    assert Base.encode16(result.exporter_secret, case: :lower) ==
             derived_values["exporter_secret_hex"]

    assert Base.encode16(result.client_confirm, case: :lower) ==
             derived_values["client_confirm_hex"]

    assert Base.encode16(result.gateway_confirm, case: :lower) ==
             derived_values["gateway_confirm_hex"]

    assert :ok = Establishment.verify(result)
  end

  test "WV-101 client-facing encrypted data envelope is exact" do
    vector = VectorLoader.load!("WV-101")
    input = vector["input"]
    expected = vector["expected"]
    key = VectorLoader.hex!(input["traffic_secret_c2g_hex"])
    nonce = VectorLoader.hex!(input["nonce_hex"])

    envelope = %Envelope{
      visible_header: %VisibleHeader{
        version: 1,
        message_class: :data,
        header_flags: %{
          more_fragments_hint: false,
          ack_present_hint: true,
          control_urgent_hint: false
        },
        session_ref: 0x01020304,
        epoch_ref: 1,
        sequence_ref: 9
      },
      body_flags: 0x0001,
      stream_id: 7,
      body_length: 31,
      payload: %Payload.Data{
        fragment_id: 1001,
        fragment_offset: 0,
        fragment_length: 5,
        ack_ranges: [%AckRange{range_start_delta: 0, range_length: 1}],
        payload_bytes: "hello"
      }
    }

    assert Base.encode16(nonce, case: :lower) == input["nonce_hex"]

    {:ok, packet} = Envelope.encrypt(envelope, key, nonce)

    assert Base.encode16(packet, case: :lower) ==
             input["visible_header_hex"] <> expected["ciphertext_hex"] <> expected["tag_hex"]

    {:ok, parsed} = Envelope.decrypt(packet, key, nonce)
    assert parsed.visible_header.message_class == :data

    assert Base.encode16(<<parsed.visible_header.session_ref::32>>, case: :lower) ==
             expected["session_ref_hex"]

    assert parsed.visible_header.epoch_ref == expected["epoch_ref"]
    assert parsed.visible_header.sequence_ref == expected["sequence_ref"]
    assert parsed.stream_id == expected["stream_id"]
    assert parsed.body_length == 31

    assert %Payload.Data{
             fragment_id: 1001,
             payload_bytes: payload_bytes
           } = parsed.payload

    assert Base.encode16(payload_bytes, case: :lower) == expected["payload_bytes_hex"]
  end

  test "MV-101 mesh encrypted chunk is exact" do
    vector = VectorLoader.load!("MV-101")
    input = vector["input"]
    expected = vector["expected"]
    key = VectorLoader.hex!(input["mesh_traffic_secret_hex"])
    nonce = VectorLoader.hex!(input["mesh_nonce_hex"])

    chunk = %MeshChunk{
      header: %MeshChunk.Header{
        mesh_version: 1,
        mesh_flags: 0,
        route_id: 0xA1,
        mesh_sequence: 12,
        hop_index: 1,
        hop_count: 3,
        mesh_body_length: 30
      },
      body: %MeshChunk.Body{
        owner_gateway_id_ref: 0x11,
        exit_gateway_id_ref: 0x33,
        client_session_ref: 0x01020304,
        mesh_fragment_id: 501,
        mesh_fragment_offset: 0,
        mesh_fragment_length: 5,
        payload_bytes: "hello"
      }
    }

    assert Base.encode16(nonce, case: :lower) == input["mesh_nonce_hex"]

    {:ok, packet} = MeshChunk.encrypt(chunk, key, nonce)

    assert Base.encode16(packet, case: :lower) ==
             input["mesh_header_hex"] <>
               expected["mesh_ciphertext_hex"] <> expected["mesh_tag_hex"]

    {:ok, parsed} = MeshChunk.decrypt(packet, key, nonce)
    assert parsed.header.route_id == 0xA1
    assert parsed.header.hop_index == 1
    assert MeshChunk.valid_for_hop?(parsed.header, 1)
    assert parsed.body.mesh_fragment_id == 501
    assert Base.encode16(parsed.body.payload_bytes, case: :lower) == expected["payload_bytes_hex"]
  end
end
