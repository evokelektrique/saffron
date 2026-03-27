defmodule SaffronServer.Gateway.DnsAdapterTest do
  use ExUnit.Case, async: false
  @moduletag :unit

  alias SaffronServer.Config
  alias SaffronServer.Gateway.DnsAdapter
  alias SaffronServer.Gateway.RequestContext

  setup do
    handler_id = "dns-adapter-test-#{System.unique_integer([:positive])}"
    test_pid = self()

    :ok =
      :telemetry.attach(
        handler_id,
        [:saffron_server, :carrier, :parse_reject],
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        test_pid
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)
    :ok
  end

  test "decodes valid qname-carried payloads for the configured zone" do
    service = Config.current().gateway
    payload = <<1, 2, 3, 4, 5, 6, 7, 8>>
    packet = build_query_packet(payload, service, "saffron.test")

    assert {:ok,
            %RequestContext{
              payload: ^payload,
              fragment_scope: {:dns_qname_txt, "saffron.test", :txt, :in, true}
            }} = DnsAdapter.decode_query(packet, service)

    refute_received {:telemetry_event, _, _, _}
  end

  test "fragment requests carry normalized fragment scope for assembly" do
    service = Config.current().gateway

    packet =
      build_label_packet(
        ["frag", "aabbccdd", "0", "2", "c5h66", "saffron", "test"],
        41,
        rd: false
      )

    assert {:fragment,
            %RequestContext{fragment_scope: {:dns_qname_txt, "saffron.test", :txt, :in, false}},
            _fragment} = DnsAdapter.decode_query(packet, service)
  end

  test "listener config exposes udp bind settings for the dns adapter" do
    service = Config.current().gateway

    assert %{
             protocol: :udp,
             bind_ip: {127, 0, 0, 1},
             port: 0,
             socket_opts: socket_opts
           } = DnsAdapter.listener_config(service)

    assert :binary in socket_opts
    assert {:active, 100} in socket_opts
    assert {:reuseaddr, true} in socket_opts
    assert {:ip, {127, 0, 0, 1}} in socket_opts
  end

  test "status fields expose operator-facing zone and fronting metadata" do
    service = Config.current().gateway

    assert %{
             zone: "saffron.test",
             fronting_mode: :direct_udp,
             fronting_public_udp_port: nil,
             fronting_tcp_capable: false
           } = DnsAdapter.status_fields(service)
  end

  test "returns low-information empty result for wrong zone" do
    service = Config.current().gateway
    packet = build_query_packet(<<1, 2, 3>>, service, "wrong.test")

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:wrong_zone)
  end

  test "returns low-information empty result for wrong query type" do
    service = Config.current().gateway
    packet = build_query_packet(<<1, 2, 3>>, service, "saffron.test", type: :a)

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:wrong_query)
  end

  test "returns low-information empty result for wrong query class" do
    service = Config.current().gateway
    packet = build_query_packet(<<1, 2, 3>>, service, "saffron.test", class: :chaos)

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:wrong_query)
  end

  test "returns empty for malformed fragment labels" do
    service = Config.current().gateway
    packet = build_label_packet(["frag", "zz-not-hex", "0", "2", "bad", "saffron", "test"], 41)

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:malformed)
  end

  test "returns empty for malformed fragment index labels" do
    service = Config.current().gateway

    packet =
      build_label_packet(
        ["frag", "aabbccdd", "not-hex", "2", "c5h66", "saffron", "test"],
        41
      )

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:malformed)
  end

  test "returns empty for malformed fragment total labels" do
    service = Config.current().gateway

    packet =
      build_label_packet(
        ["frag", "aabbccdd", "0", "not-hex", "c5h66", "saffron", "test"],
        41
      )

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:malformed)
  end

  test "returns empty for invalid fragment bounds" do
    service = Config.current().gateway

    packet =
      build_label_packet(
        ["frag", "aabbccdd", "2", "2", "c5h66", "saffron", "test"],
        41
      )

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:malformed)
  end

  test "returns empty for fragment totals outside the supported range" do
    service = Config.current().gateway

    zero_total_packet =
      build_label_packet(
        ["frag", "aabbccdd", "0", "0", "c5h66", "saffron", "test"],
        41
      )

    oversized_total_packet =
      build_label_packet(
        ["frag", "aabbccdd", "0", "11", "c5h66", "saffron", "test"],
        42
      )

    assert {:empty, %RequestContext{payload: nil}} =
             DnsAdapter.decode_query(zero_total_packet, service)

    assert_reject_event(:malformed)

    assert {:empty, %RequestContext{payload: nil}} =
             DnsAdapter.decode_query(oversized_total_packet, service)

    assert_reject_event(:malformed)
  end

  test "returns empty for malformed fragment chunk payloads" do
    service = Config.current().gateway

    packet =
      build_label_packet(
        ["frag", "aabbccdd", "0", "1", "not-base32", "saffron", "test"],
        41
      )

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:malformed)
  end

  test "returns empty for oversized direct payloads" do
    service = %{
      Config.current().gateway
      | opts: Map.put(Config.current().gateway.opts, :max_dns_payload_bytes, 8)
    }

    packet = build_query_packet(:binary.copy(<<1>>, 16), service, "saffron.test")

    assert {:empty, %RequestContext{payload: nil}} = DnsAdapter.decode_query(packet, service)
    assert_reject_event(:oversized)
  end

  test "drops undecodable dns packets with a decode_error reject event" do
    service = Config.current().gateway

    assert :drop = DnsAdapter.decode_query(<<0, 1, 2>>, service)
    assert_reject_event(:decode_error)
  end

  defp build_query_packet(payload, service, zone, opts \\ []) do
    encoded = Base.hex_encode32(payload, case: :lower, padding: false)
    labels = chunk_binary(encoded, Map.get(service.opts, :qname_label_max, 48))
    build_label_packet(labels ++ [zone], 41, opts)
  end

  defp build_label_packet(labels, dns_id, opts \\ []) do
    domain = Enum.join(labels, ".") |> String.to_charlist()
    header = :inet_dns.make_header(id: dns_id, qr: false, rd: Keyword.get(opts, :rd, true))

    query =
      :inet_dns.make_dns_query(
        domain: domain,
        type: Keyword.get(opts, :type, :txt),
        class: Keyword.get(opts, :class, :in)
      )

    :inet_dns.make_msg(header: header, qdlist: [query]) |> :inet_dns.encode()
  end

  defp assert_reject_event(reason) do
    assert_receive {:telemetry_event, [:saffron_server, :carrier, :parse_reject], %{count: 1},
                    %{reason: ^reason}}
  end

  defp chunk_binary(binary, width) do
    do_chunk_binary(binary, width, [])
  end

  defp do_chunk_binary(<<>>, _width, acc), do: Enum.reverse(acc)

  defp do_chunk_binary(binary, width, acc) when byte_size(binary) <= width do
    Enum.reverse([binary | acc])
  end

  defp do_chunk_binary(binary, width, acc) do
    <<chunk::binary-size(width), rest::binary>> = binary
    do_chunk_binary(rest, width, [chunk | acc])
  end
end
