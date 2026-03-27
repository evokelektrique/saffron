defmodule SaffronServer.Mesh.TransportTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Core.MeshChunk
  alias SaffronServer.Mesh.{RouteInstall, Transport}

  test "framed transport round-trips typed transport messages" do
    route_install = %RouteInstall{
      route_id: 0xA1,
      owner_id_ref: 0x11,
      forwarder_id_ref: 0x22,
      exit_id_ref: 0x33,
      hop_count: 3,
      route_secret: :binary.copy(<<0x44>>, 32)
    }

    acknowledgement = %MeshChunk.Acknowledgement{
      acked_route_id: 0xA1,
      acked_highest_contiguous: 7,
      ack_ranges: [],
      loss_hints: []
    }

    signal = %MeshChunk.CongestionSignal{
      route_id: 0xA1,
      forwarder_id_ref: 0x22,
      queue_pressure_class: 2,
      drop_pressure_class: 1,
      latency_pressure_class: 1,
      signal_flags: 0
    }

    messages = [
      Transport.hello(
        0x22,
        :forwarder,
        "topology-generation-01",
        "mesh-generation-01",
        "mesh-key-forwarder-01"
      ),
      Transport.route_install(route_install),
      Transport.mesh_chunk(<<1, 2, 3>>),
      Transport.mesh_ack(:forward, acknowledgement),
      Transport.congestion_signal(signal)
    ]

    encoded =
      Enum.reduce(messages, <<>>, fn message, acc ->
        acc <> Transport.encode(message)
      end)

    assert {^messages, <<>>} = Transport.decode_many(encoded)
  end

  test "partial buffered decode preserves trailing bytes until the next read" do
    hello =
      Transport.hello(
        0x22,
        :forwarder,
        "topology-generation-01",
        "mesh-generation-01",
        "mesh-key-forwarder-01"
      )

    chunk = Transport.mesh_chunk(<<9, 8, 7, 6>>)

    encoded_hello = Transport.encode(hello)
    encoded_chunk = Transport.encode(chunk)
    split_at = byte_size(encoded_chunk) - 2

    assert {[^hello], buffer} =
             Transport.decode_many(encoded_hello <> binary_part(encoded_chunk, 0, split_at))

    assert {[^chunk], <<>>} =
             Transport.receive_data(buffer, binary_part(encoded_chunk, split_at, 2))
  end

  test "unknown trailing frame bytes remain buffered after valid messages" do
    hello =
      Transport.hello(
        0x22,
        :forwarder,
        "topology-generation-01",
        "mesh-generation-01",
        "mesh-key-forwarder-01"
      )

    unknown_trailer = <<0xFF, 0, 0, 0, 1, 0xAB>>

    assert {[^hello], ^unknown_trailer} =
             Transport.decode_many(Transport.encode(hello) <> unknown_trailer)
  end
end
