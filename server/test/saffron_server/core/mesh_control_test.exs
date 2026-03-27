defmodule SaffronServer.Core.MeshControlTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Core.{AckRange, MeshChunk}

  test "mesh acknowledgement bodies round-trip" do
    acknowledgement = %MeshChunk.Acknowledgement{
      acked_route_id: 0xA1,
      acked_highest_contiguous: 12,
      ack_ranges: [%AckRange{range_start_delta: 20, range_length: 2}],
      loss_hints: [25, 30]
    }

    assert {:ok, encoded} = MeshChunk.encode_acknowledgement(acknowledgement)
    assert {:ok, decoded} = MeshChunk.decode_acknowledgement(encoded)
    assert decoded == acknowledgement
  end

  test "congestion signals round-trip" do
    signal = %MeshChunk.CongestionSignal{
      route_id: 0xB1,
      forwarder_id_ref: 0x22,
      queue_pressure_class: 2,
      drop_pressure_class: 1,
      latency_pressure_class: 3,
      signal_flags: 0
    }

    assert {:ok, encoded} = MeshChunk.encode_congestion_signal(signal)
    assert {:ok, decoded} = MeshChunk.decode_congestion_signal(encoded)
    assert decoded == signal
  end
end
