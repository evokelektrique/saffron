defmodule SaffronServer.Mesh.RuntimeTest do
  use ExUnit.Case, async: false
  @moduletag :integration

  alias SaffronServer.Config
  alias SaffronServer.Core.Authentication.Establishment
  alias SaffronServer.Core.{Binary, Crypto, MeshChunk}
  alias SaffronServer.Exit.Coordinator, as: ExitCoordinator
  alias SaffronServer.Gateway
  alias SaffronServer.Mesh.{ForwarderStore, InternalPayload}
  alias SaffronServer.Test.VectorFixture

  test "owner fallback route returns a real http response through the exit pipeline" do
    handler_id = "mesh-fallback-test-#{System.unique_integer([:positive])}"
    test_pid = self()

    :ok =
      :telemetry.attach(
        handler_id,
        [:saffron_server, :mesh, :fallback_activation],
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        test_pid
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {http_port, http_server} = start_http_server("mesh-ok")
    on_exit(fn -> stop_http_server(http_server) end)

    {_context, client_session} = establish_session(socket)

    request =
      build_data_request(
        client_session,
        1,
        7,
        1,
        build_http_get_request(http_port, "/mesh")
      )

    {:ok, first_response} = exchange_payload(socket, request, 501)
    assert {:ok, first_envelope} = decrypt_response(client_session, 1, first_response)
    assert first_envelope.visible_header.message_class == :ack

    assert_wait(fn ->
      case SaffronServer.Mesh.route_status(client_session.session_ref) do
        %{fallback?: true} -> true
        _ -> false
      end
    end)

    assert_receive {
      :telemetry_event,
      [:saffron_server, :mesh, :fallback_activation],
      %{count: 1},
      %{cause: :local_owner_exit}
    }

    second_response = poll_until_payload(socket, client_session, 2, 502)
    assert {:ok, second_envelope} = decrypt_response(client_session, 2, second_response)

    assert second_envelope.visible_header.message_class == :data
    assert second_envelope.payload.payload_bytes =~ "HTTP/1.1 200 OK"
    assert second_envelope.payload.payload_bytes =~ "\r\n\r\nmesh-ok"
  end

  test "forwarder rejects invalid hop and suppresses duplicate chunks" do
    local_node_id_ref = Config.current().mesh.opts.node_id_ref
    route_secret = :binary.copy(<<0x44>>, 32)

    install = %SaffronServer.Mesh.RouteInstall{
      route_id: 0xDEAD,
      owner_id_ref: local_node_id_ref,
      forwarder_id_ref: local_node_id_ref,
      exit_id_ref: local_node_id_ref,
      hop_count: 3,
      route_secret: route_secret
    }

    :ok = ForwarderStore.install_route(install)
    :ok = ExitCoordinator.install_route(install)

    valid_packet = build_forwarder_packet(install.route_id, route_secret, 12, 1)
    invalid_packet = build_forwarder_packet(0xBEEF, route_secret, 15, 0)

    ForwarderStore.handle_chunk(valid_packet)

    assert_wait(fn ->
      match?(%{inflight: %{0xDEAD => 1}}, ExitCoordinator.status())
    end)

    ForwarderStore.handle_chunk(valid_packet)
    Process.sleep(50)
    assert %{inflight: %{0xDEAD => 1}} = ExitCoordinator.status()

    assert %{inflight: inflight_before} = ExitCoordinator.status()
    ForwarderStore.handle_chunk(invalid_packet)
    Process.sleep(50)
    assert %{inflight: ^inflight_before} = ExitCoordinator.status()
  end

  test "owner fallback route returns a bounded 502 response when upstream connect fails" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {:ok, closed_listener} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, closed_port} = :inet.port(closed_listener)
    :gen_tcp.close(closed_listener)

    {_context, client_session} = establish_session(socket)

    request =
      build_data_request(
        client_session,
        1,
        7,
        1,
        build_http_get_request(closed_port, "/unreachable")
      )

    {:ok, first_response} = exchange_payload(socket, request, 551)
    assert {:ok, first_envelope} = decrypt_response(client_session, 1, first_response)
    assert first_envelope.visible_header.message_class == :ack

    second_response = poll_until_payload(socket, client_session, 2, 552)
    assert {:ok, second_envelope} = decrypt_response(client_session, 2, second_response)

    assert second_envelope.visible_header.message_class == :data
    assert second_envelope.payload.payload_bytes =~ "HTTP/1.1 502 Bad Gateway"
    assert second_envelope.payload.payload_bytes =~ "connection: close"
  end

  defp establish_session(socket) do
    context = integration_context()
    client_hello = Establishment.derive(context).client_hello

    {:ok, gateway_hello_bytes} = exchange_payload(socket, client_hello, 101)
    {:ok, client_finish_bytes} = Establishment.build_client_finish(context, gateway_hello_bytes)
    {:ok, gateway_finish_bytes} = exchange_payload(socket, client_finish_bytes, 102)

    assert {:ok, gateway_finish} = Establishment.parse_gateway_finish(gateway_finish_bytes)

    client_session = derive_client_session(context, gateway_hello_bytes, client_finish_bytes)
    assert gateway_finish.initial_epoch_ref == client_session.epoch_ref

    {context, client_session}
  end

  defp integration_context do
    base = VectorFixture.av101_context()
    now = System.system_time(:second)

    %{
      base
      | authorization_object: %{
          base.authorization_object
          | service_id: Config.current().node.service_id,
            not_before: now - 60,
            not_after: now + 3_600
        }
    }
  end

  defp derive_client_session(context, gateway_hello_bytes, client_finish_bytes) do
    {:ok, gateway_hello} = Establishment.parse_gateway_hello(gateway_hello_bytes)
    derived = Establishment.derive(context)
    client_public_key = Crypto.ed25519_public_from_seed(context.client_seed)
    gateway_public_key = Crypto.ed25519_public_from_seed(context.gateway_seed)

    shared_secret =
      Crypto.x25519_shared_secret(
        context.client_ephemeral_private_key,
        gateway_hello.gateway_ephemeral_public_key
      )

    transcript_hash_2 = Crypto.sha256(derived.client_hello <> gateway_hello_bytes)

    base_ikm =
      shared_secret <>
        transcript_hash_2 <>
        client_public_key <>
        gateway_public_key <>
        Binary.u8(context.version) <>
        Binary.u16(context.suite_id)

    traffic_secret_c2g = Crypto.hkdf(base_ikm, "saffron/traffic-c2g", 32)
    traffic_secret_g2c = Crypto.hkdf(base_ikm, "saffron/traffic-g2c", 32)
    nonce_base_c2g = Crypto.hkdf(base_ikm, "saffron/nonce-c2g", 12)
    nonce_base_g2c = Crypto.hkdf(base_ikm, "saffron/nonce-g2c", 12)
    exporter_secret = Crypto.hkdf(base_ikm, "saffron/exporter", 32)

    transcript_hash_3 =
      Crypto.sha256(derived.client_hello <> gateway_hello_bytes <> client_finish_bytes)

    session_ref =
      Crypto.sha256(transcript_hash_3 <> exporter_secret)
      |> binary_part(0, 4)
      |> :binary.decode_unsigned()

    %{
      session_ref: session_ref,
      epoch_ref: context.initial_epoch_ref,
      traffic_secret_c2g: traffic_secret_c2g,
      traffic_secret_g2c: traffic_secret_g2c,
      nonce_base_c2g: nonce_base_c2g,
      nonce_base_g2c: nonce_base_g2c
    }
  end

  defp build_keepalive_request(client_session, sequence_ref, body) do
    envelope =
      %SaffronServer.Core.Envelope{
        visible_header: %SaffronServer.Core.Envelope.VisibleHeader{
          version: SaffronServer.Core.Envelope.version(),
          message_class: :keepalive,
          header_flags: %{
            more_fragments_hint: false,
            ack_present_hint: false,
            control_urgent_hint: false
          },
          session_ref: client_session.session_ref,
          epoch_ref: client_session.epoch_ref,
          sequence_ref: sequence_ref
        },
        body_flags: 0,
        stream_id: 0,
        body_length: nil,
        payload: %SaffronServer.Core.Envelope.Payload.Keepalive{body: body}
      }

    nonce =
      Crypto.nonce_from_epoch_sequence(
        client_session.nonce_base_c2g,
        client_session.epoch_ref,
        sequence_ref
      )

    {:ok, packet} =
      SaffronServer.Core.Envelope.encrypt(envelope, client_session.traffic_secret_c2g, nonce)

    packet
  end

  defp build_data_request(client_session, sequence_ref, stream_id, fragment_id, payload_bytes) do
    envelope =
      %SaffronServer.Core.Envelope{
        visible_header: %SaffronServer.Core.Envelope.VisibleHeader{
          version: SaffronServer.Core.Envelope.version(),
          message_class: :data,
          header_flags: %{
            more_fragments_hint: false,
            ack_present_hint: false,
            control_urgent_hint: false
          },
          session_ref: client_session.session_ref,
          epoch_ref: client_session.epoch_ref,
          sequence_ref: sequence_ref
        },
        body_flags: 0,
        stream_id: stream_id,
        body_length: nil,
        payload: %SaffronServer.Core.Envelope.Payload.Data{
          fragment_id: fragment_id,
          fragment_offset: 0,
          fragment_length: byte_size(payload_bytes),
          ack_ranges: [],
          payload_bytes: payload_bytes
        }
      }

    nonce =
      Crypto.nonce_from_epoch_sequence(
        client_session.nonce_base_c2g,
        client_session.epoch_ref,
        sequence_ref
      )

    {:ok, packet} =
      SaffronServer.Core.Envelope.encrypt(envelope, client_session.traffic_secret_c2g, nonce)

    packet
  end

  defp decrypt_response(client_session, response_sequence_ref, packet) do
    nonce =
      Crypto.nonce_from_epoch_sequence(
        client_session.nonce_base_g2c,
        client_session.epoch_ref,
        response_sequence_ref
      )

    SaffronServer.Core.Envelope.decrypt(packet, client_session.traffic_secret_g2c, nonce)
  end

  defp exchange_payload(socket, payload, dns_id) do
    service = Config.current().gateway
    port = Gateway.listener_port()
    packets = build_query_packets(payload, service, dns_id)

    Enum.reduce(packets, {:error, :empty_answer}, fn packet, _last_result ->
      :ok = :gen_udp.send(socket, {127, 0, 0, 1}, port, packet)
      assert {:ok, {_ip, _port, response_packet}} = :gen_udp.recv(socket, 0, 1_000)
      decode_txt_payload(response_packet)
    end)
  end

  defp build_query_packets(payload, service, dns_id) do
    encoded = Base.hex_encode32(payload, case: :lower, padding: false)
    zone = Map.fetch!(service.opts, :zone)
    label_width = Map.get(service.opts, :qname_label_max, 48)

    if byte_size(encoded) + byte_size(zone) + 8 <= 220 do
      [build_packet(chunk_binary(encoded, label_width) ++ [zone], dns_id)]
    else
      carrier_id =
        Crypto.sha256(payload)
        |> binary_part(0, 4)
        |> Base.encode16(case: :lower)

      chunks = chunk_binary(encoded, 96)

      chunks
      |> Enum.with_index()
      |> Enum.map(fn {fragment_chunk, index} ->
        labels =
          [
            "frag",
            carrier_id,
            Integer.to_string(index, 16),
            Integer.to_string(length(chunks), 16)
          ] ++
            chunk_binary(fragment_chunk, label_width) ++ [zone]

        build_packet(labels, dns_id + index)
      end)
    end
  end

  defp build_packet(labels, dns_id) do
    domain = Enum.join(labels, ".") |> String.to_charlist()
    header = :inet_dns.make_header(id: dns_id, qr: false, rd: true)
    query = :inet_dns.make_dns_query(domain: domain, type: :txt, class: :in)

    :inet_dns.make_msg(header: header, qdlist: [query])
    |> :inet_dns.encode()
  end

  defp decode_txt_payload(response_packet) do
    {:ok, {:dns_rec, _header, _queries, answers, _authority, _additional}} =
      :inet_dns.decode(response_packet)

    case answers do
      [] ->
        {:empty, :empty_answer}

      [{:dns_rr, _domain, :txt, :in, _cnt, _ttl, data, _tm, _bm, _func}] ->
        payload =
          data
          |> Enum.map(&:erlang.iolist_to_binary/1)
          |> IO.iodata_to_binary()

        {:ok, payload}
    end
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

  defp build_forwarder_packet(route_id, route_secret, mesh_sequence, hop_index) do
    payload = InternalPayload.encode(%InternalPayload.Data{stream_id: 7, payload_bytes: "hello"})

    chunk = %MeshChunk{
      header: %MeshChunk.Header{
        mesh_version: 1,
        mesh_flags: 0x00,
        route_id: route_id,
        mesh_sequence: mesh_sequence,
        hop_index: hop_index,
        hop_count: 3,
        mesh_body_length: 28 + byte_size(payload)
      },
      body: %MeshChunk.Body{
        owner_gateway_id_ref: Config.current().mesh.opts.node_id_ref,
        exit_gateway_id_ref: Config.current().mesh.opts.node_id_ref,
        client_session_ref: 1,
        mesh_fragment_id: 1,
        mesh_fragment_offset: 0,
        mesh_fragment_length: byte_size("hello"),
        payload_bytes: payload
      }
    }

    key = Crypto.mesh_hop_key(route_secret, hop_index)
    nonce = Crypto.mesh_hop_nonce(route_secret, hop_index, mesh_sequence)
    {:ok, packet} = MeshChunk.encrypt(chunk, key, nonce)
    packet
  end

  defp poll_until_payload(socket, client_session, sequence_ref, dns_id, attempts \\ 10)

  defp poll_until_payload(_socket, _client_session, _sequence_ref, _dns_id, 0) do
    flunk("expected downlink payload but only received empty answers")
  end

  defp poll_until_payload(socket, client_session, sequence_ref, dns_id, attempts) do
    poll = build_keepalive_request(client_session, sequence_ref, "poll")

    case exchange_payload(socket, poll, dns_id) do
      {:ok, response} ->
        response

      {:empty, :empty_answer} ->
        Process.sleep(25)
        poll_until_payload(socket, client_session, sequence_ref + 1, dns_id + 1, attempts - 1)
    end
  end

  defp build_http_get_request(port, path) do
    [
      "GET http://127.0.0.1:",
      Integer.to_string(port),
      path,
      " HTTP/1.1\r\n",
      "user-agent: saffron-test\r\n",
      "\r\n"
    ]
    |> IO.iodata_to_binary()
  end

  defp start_http_server(body) do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listener)

    task =
      Task.async(fn ->
        {:ok, socket} = :gen_tcp.accept(listener)
        {:ok, _request} = :gen_tcp.recv(socket, 0, 1_000)

        response = [
          "HTTP/1.1 200 OK\r\n",
          "content-type: text/plain\r\n",
          "content-length: ",
          Integer.to_string(byte_size(body)),
          "\r\n",
          "connection: close\r\n",
          "\r\n",
          body
        ]

        :ok = :gen_tcp.send(socket, response)
        :gen_tcp.close(socket)
        :gen_tcp.close(listener)
      end)

    {port, task}
  end

  defp stop_http_server(task) do
    if Process.alive?(task.pid) do
      Task.shutdown(task, 100)
    end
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
