defmodule SaffronServer.Core.EnvelopeTest do
  use ExUnit.Case, async: true

  alias SaffronServer.Core.{AckRange, Envelope}
  alias SaffronServer.Core.Envelope.{Payload, VisibleHeader}

  test "visible header is fixed-width and exposes only the routing fields" do
    {:ok, packet} =
      Envelope.encrypt(sample_envelope(), :binary.copy(<<1>>, 32), :binary.copy(<<2>>, 12))

    assert Envelope.visible_header_length() == 18
    assert {:ok, visible_header, ciphertext_and_tag} = Envelope.decode_visible(packet)
    assert byte_size(ciphertext_and_tag) > Envelope.tag_size()

    assert %VisibleHeader{
             version: 1,
             message_class: :data,
             session_ref: 0x01020304,
             epoch_ref: 7,
             sequence_ref: 99
           } = visible_header

    refute Map.has_key?(Map.from_struct(visible_header), :stream_id)
    refute Map.has_key?(Map.from_struct(visible_header), :body_length)
    refute Map.has_key?(Map.from_struct(visible_header), :payload)
  end

  test "protected fields remain unavailable until decrypt" do
    key = :binary.copy(<<3>>, 32)
    nonce = :binary.copy(<<4>>, 12)
    envelope = sample_envelope()

    {:ok, packet} = Envelope.encrypt(envelope, key, nonce)

    assert {:ok, _visible_header, _rest} = Envelope.decode_visible(packet)
    assert {:ok, decrypted} = Envelope.decrypt(packet, key, nonce)

    assert decrypted.stream_id == 7
    assert decrypted.body_length == 31

    assert %Payload.Data{
             fragment_id: 1001,
             ack_ranges: [%AckRange{range_start_delta: 0, range_length: 1}],
             payload_bytes: "hello"
           } = decrypted.payload
  end

  defp sample_envelope do
    %Envelope{
      visible_header: %VisibleHeader{
        version: 1,
        message_class: :data,
        header_flags: %{
          more_fragments_hint: false,
          ack_present_hint: true,
          control_urgent_hint: false
        },
        session_ref: 0x01020304,
        epoch_ref: 7,
        sequence_ref: 99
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
  end
end
