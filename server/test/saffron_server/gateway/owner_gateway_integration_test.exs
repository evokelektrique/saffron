defmodule SaffronServer.Gateway.OwnerGatewayIntegrationTest do
  use ExUnit.Case, async: false
  @moduletag :integration

  alias SaffronServer.Config
  alias SaffronServer.Core.Authentication.Establishment
  alias SaffronServer.Core.{AckRange, Binary, Crypto, Envelope}
  alias SaffronServer.Core.Envelope.Payload
  alias SaffronServer.Gateway
  alias SaffronServer.Test.VectorFixture

  test "establishes a session over UDP and serves queued downlink" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {context, client_session} = establish_session(socket)

    assert is_pid(Gateway.lookup_session(client_session.session_ref))

    assert :ok =
             Gateway.enqueue_downlink(client_session.session_ref, %{
               priority: :interactive,
               stream_id: 7,
               payload: "pong"
             })

    keepalive = build_keepalive_request(client_session, 1, "poll")
    {:ok, response_payload} = exchange_payload(socket, keepalive, 301)
    assert {:ok, envelope} = decrypt_response(client_session, 1, response_payload)
    assert envelope.visible_header.message_class == :data
    assert %Payload.Data{payload_bytes: "pong"} = envelope.payload

    assert context.initial_epoch_ref == client_session.epoch_ref
  end

  test "fragmented client hello establishment remains supported" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    context = integration_context()
    client_hello = Establishment.derive(context).client_hello

    assert length(build_query_packets(client_hello, Config.current().gateway, 211)) > 1
    assert {:ok, gateway_hello_bytes} = exchange_payload(socket, client_hello, 211)
    assert {:ok, _gateway_hello} = Establishment.parse_gateway_hello(gateway_hello_bytes)
  end

  test "wrong-zone, wrong-type/class, and malformed fragment queries return empty answers" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    wrong_zone_packet =
      build_payload_packet(<<1, 2, 3>>, Config.current().gateway, 811, zone: "wrong.test")

    wrong_type_packet =
      build_payload_packet(<<1, 2, 3>>, Config.current().gateway, 812, type: :a)

    wrong_class_packet =
      build_payload_packet(<<1, 2, 3>>, Config.current().gateway, 813, class: :chaos)

    malformed_fragment_packet =
      build_packet(["frag", "nothex", "0", "2", "abcd", "saffron", "test"], 814)

    malformed_fragment_index_packet =
      build_packet(["frag", "aabbccdd", "nothex", "2", "abcd", "saffron", "test"], 815)

    assert {:empty, :empty_answer} = exchange_packet(socket, wrong_zone_packet)
    assert {:empty, :empty_answer} = exchange_packet(socket, wrong_type_packet)
    assert {:empty, :empty_answer} = exchange_packet(socket, wrong_class_packet)
    assert {:empty, :empty_answer} = exchange_packet(socket, malformed_fragment_packet)
    assert {:empty, :empty_answer} = exchange_packet(socket, malformed_fragment_index_packet)
  end

  test "oversized carrier payloads return empty answers at the udp boundary" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    with_listener_service_overrides(%{max_dns_payload_bytes: 8}, fn ->
      packet = build_payload_packet(:binary.copy("a", 16), Config.current().gateway, 814)
      assert {:empty, :empty_answer} = exchange_packet(socket, packet)
    end)
  end

  test "oversized fragmented carrier payloads return empty answers at the udp boundary" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    payload = :binary.copy("a", 128)

    assert length(build_query_packets(payload, Config.current().gateway, 824)) > 1

    with_listener_service_overrides(%{max_dns_payload_bytes: 8}, fn ->
      assert {:empty, :empty_answer} = exchange_payload(socket, payload, 824)
    end)
  end

  test "fragment assembly keeps same-source requests isolated by normalized request context" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    original_state = :sys.get_state(SaffronServer.Gateway.CarrierAssembly)
    metrics_store = SaffronServer.Metrics.Store
    original_metrics_state = :sys.get_state(metrics_store)

    on_exit(fn ->
      :sys.replace_state(SaffronServer.Gateway.CarrierAssembly, fn _state -> original_state end)
      :sys.replace_state(metrics_store, fn _state -> original_metrics_state end)
    end)

    service = Config.current().gateway
    carrier_id = "deadbeef"
    payload_a = :binary.copy("a", 128)
    payload_b = :binary.copy("b", 128)

    packets_a = build_query_packets(payload_a, service, 851, carrier_id: carrier_id, rd: true)
    packets_b = build_query_packets(payload_b, service, 861, carrier_id: carrier_id, rd: false)

    assert length(packets_a) > 1
    assert length(packets_b) > 1

    assert {:empty, :empty_answer} = exchange_packet(socket, Enum.at(packets_a, 0))
    assert {:empty, :empty_answer} = exchange_packet(socket, Enum.at(packets_b, 1))

    assembly_state = :sys.get_state(SaffronServer.Gateway.CarrierAssembly)

    assert map_size(assembly_state.messages) == 2

    assert Enum.map(Map.values(assembly_state.messages), &map_size(&1.chunks)) |> Enum.sort() == [
             1,
             1
           ]
  end

  test "replayed authenticated upload gets an error response" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {_context, client_session} = establish_session(socket)

    request = build_data_request(client_session, 1, 11, 1, "hello")

    {:ok, first_response} = exchange_payload(socket, request, 401)
    assert {:ok, ack_envelope} = decrypt_response(client_session, 1, first_response)
    assert ack_envelope.visible_header.message_class == :ack

    {:ok, replay_response} = exchange_payload(socket, request, 402)
    assert {:ok, error_envelope} = decrypt_response(client_session, 2, replay_response)
    assert error_envelope.visible_header.message_class == :error
    assert %Payload.Error{error_code: 1} = error_envelope.payload
  end

  test "interactive downlink sheds queued background bytes before the next poll" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {_context, client_session} = establish_session(socket)
    session_pid = Gateway.lookup_session(client_session.session_ref)

    assert :ok =
             Gateway.enqueue_downlink(client_session.session_ref, %{
               priority: :background,
               stream_id: 9,
               payload: :binary.copy("b", 1_024)
             })

    assert %{queue_bytes: %{background: background_bytes}} =
             SaffronServer.Gateway.Session.status(session_pid)

    assert background_bytes > 0

    assert :ok =
             Gateway.enqueue_downlink(client_session.session_ref, %{
               priority: :interactive,
               stream_id: 7,
               payload: "fast"
             })

    assert %{queue_bytes: %{background: 0, interactive: interactive_bytes}} =
             SaffronServer.Gateway.Session.status(session_pid)

    assert interactive_bytes > 0

    keepalive = build_keepalive_request(client_session, 1, "poll")
    {:ok, response_payload} = exchange_payload(socket, keepalive, 451)
    assert {:ok, envelope} = decrypt_response(client_session, 1, response_payload)
    assert envelope.visible_header.message_class == :data
    assert %Payload.Data{payload_bytes: "fast"} = envelope.payload
  end

  test "client ack clears outbound inflight state and keepalive tracks the current path" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {_context, client_session} = establish_session(socket)
    session_pid = Gateway.lookup_session(client_session.session_ref)

    assert :ok =
             Gateway.enqueue_downlink(client_session.session_ref, %{
               priority: :interactive,
               stream_id: 7,
               payload: "pong"
             })

    keepalive = build_keepalive_request(client_session, 1, "poll")
    {:ok, response_payload} = exchange_payload(socket, keepalive, 471)
    assert {:ok, _envelope} = decrypt_response(client_session, 1, response_payload)

    assert %{outbound_inflight: 1, current_path_id: {{127, 0, 0, 1}, _port}} =
             SaffronServer.Gateway.Session.status(session_pid)

    ack = build_ack_request(client_session, 2, 1)
    assert {:empty, :empty_answer} = exchange_payload(socket, ack, 472)

    assert_wait(fn ->
      match?(
        %{outbound_inflight: 0, last_keepalive_at_ms: last_keepalive_at_ms}
        when is_integer(last_keepalive_at_ms),
        SaffronServer.Gateway.Session.status(session_pid)
      )
    end)
  end

  test "ingress admission dampens repeated malformed traffic per source endpoint" do
    {:ok, bad_socket} = :gen_udp.open(0, [:binary, active: false])
    {:ok, good_socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(bad_socket) end)
    on_exit(fn -> :gen_udp.close(good_socket) end)

    malformed_packet = build_packet(["frag", "nothex", "0", "2", "abcd", "saffron", "test"], 901)

    with_listener_service_overrides(
      %{
        ingress_source_malformed_limit: 2,
        ingress_source_request_limit: 8,
        ingress_source_dampening_ms: 30_000
      },
      fn ->
        assert {:empty, :empty_answer} = exchange_packet(bad_socket, malformed_packet)
        assert {:empty, :empty_answer} = exchange_packet(bad_socket, malformed_packet)

        assert_wait(fn ->
          match?(
            %{
              ingress_admission: %{
                dampened_sources: dampened,
                denied: %{malformed_input: malformed}
              }
            }
            when dampened >= 1 and malformed >= 2,
            Gateway.status().listener
          )
        end)

        context = integration_context()
        client_hello = Establishment.derive(context).client_hello

        assert {:empty, :empty_answer} = exchange_payload(bad_socket, client_hello, 902)
        assert {:ok, _gateway_hello_bytes} = exchange_payload(good_socket, client_hello, 903)
      end
    )
  end

  test "stale bootstrap blocks new establishment and marks active sessions non-renewable" do
    original_bootstrap = Config.current().bootstrap

    on_exit(fn ->
      assert {:ok, _runtime} =
               SaffronServer.reload_bootstrap(canonical_json: original_bootstrap.canonical_bytes)
    end)

    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {_context, client_session} = establish_session(socket)
    session_pid = Gateway.lookup_session(client_session.session_ref)

    assert %{renewable?: true} = SaffronServer.Gateway.Session.status(session_pid)

    assert {:ok, %{bootstrap_state: :stale}} =
             SaffronServer.Config.Provider.mark_bootstrap_stale()

    assert %{bootstrap_state: :stale} = SaffronServer.bootstrap_status()

    assert_wait(fn ->
      match?(
        %{renewable?: false, renewal_block_reason: :bootstrap_stale},
        SaffronServer.Gateway.Session.status(session_pid)
      )
    end)

    context = integration_context()
    client_hello = Establishment.derive(context).client_hello
    assert {:empty, :empty_answer} = exchange_payload(socket, client_hello, 701)
  end

  test "revoked bootstrap blocks new establishment and marks active sessions non-renewable" do
    original_bootstrap = Config.current().bootstrap

    on_exit(fn ->
      assert {:ok, _runtime} =
               SaffronServer.reload_bootstrap(canonical_json: original_bootstrap.canonical_bytes)
    end)

    revoked_record =
      original_bootstrap.canonical_bytes
      |> Jason.decode!()
      |> put_in(["envelope", "record_id"], "bootstrap-revoked-01")
      |> put_in(["envelope", "issued_at"], original_bootstrap.envelope.issued_at + 120)
      |> put_in(["envelope", "not_before"], original_bootstrap.envelope.issued_at + 120)
      |> put_in(["envelope", "not_after"], original_bootstrap.envelope.not_after + 120)
      |> strip_signature_values()

    assert {:ok, _runtime} = SaffronServer.reload_bootstrap(record: revoked_record)

    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {_context, client_session} = establish_session(socket)
    session_pid = Gateway.lookup_session(client_session.session_ref)

    assert {:ok, %{bootstrap_state: :revoked}} =
             SaffronServer.revoke_bootstrap(record_id: "bootstrap-revoked-01")

    assert_wait(fn ->
      match?(
        %{renewable?: false, renewal_block_reason: :bootstrap_revoked},
        SaffronServer.Gateway.Session.status(session_pid)
      )
    end)

    context = integration_context()
    client_hello = Establishment.derive(context).client_hello
    assert {:empty, :empty_answer} = exchange_payload(socket, client_hello, 751)
  end

  test "revoked authorization handle blocks establishment and marks matching session non-renewable" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    context = integration_context(revocation_handle: "rev-int-0001")
    {_context, client_session} = establish_session(socket, context)
    session_pid = Gateway.lookup_session(client_session.session_ref)

    assert {:ok, _status} = SaffronServer.revoke_authorization_handle("rev-int-0001")

    assert_wait(fn ->
      match?(
        %{renewable?: false, renewal_block_reason: :authorization_revoked},
        SaffronServer.Gateway.Session.status(session_pid)
      )
    end)

    fresh_context = integration_context(revocation_handle: "rev-int-0001")
    client_hello = Establishment.derive(fresh_context).client_hello
    assert {:empty, :empty_answer} = exchange_payload(socket, client_hello, 761)
  end

  test "bootstrap replacement activates cleanly, narrowing marks sessions non-renewable, and invalid replacement keeps the previous active bootstrap" do
    original_bootstrap = Config.current().bootstrap

    on_exit(fn ->
      assert {:ok, _runtime} =
               SaffronServer.reload_bootstrap(canonical_json: original_bootstrap.canonical_bytes)
    end)

    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    {_context, client_session} = establish_session(socket)
    session_pid = Gateway.lookup_session(client_session.session_ref)

    narrowed_record =
      original_bootstrap.canonical_bytes
      |> Jason.decode!()
      |> put_in(["envelope", "record_id"], "bootstrap-narrowed-01")
      |> put_in(["payload", "profile_allowlist"], ["P-SCARCE", "P-STEADY"])
      |> put_in(["payload", "network_rules", "session_recovery_allowed"], false)
      |> put_in(["payload", "feature_flags", "allow_session_recovery"], false)
      |> strip_signature_values()

    assert {:ok, runtime} = SaffronServer.reload_bootstrap(record: narrowed_record)
    assert runtime.bootstrap_state == :active
    assert runtime.bootstrap.envelope.record_id == "bootstrap-narrowed-01"

    assert %{bootstrap_record_id: "bootstrap-narrowed-01", bootstrap_state: :active} =
             SaffronServer.bootstrap_status()

    assert_wait(fn ->
      match?(
        %{renewable?: false, renewal_block_reason: :bootstrap_policy_narrowed},
        SaffronServer.Gateway.Session.status(session_pid)
      )
    end)

    invalid_record =
      narrowed_record
      |> put_in(["envelope", "record_id"], "bootstrap-invalid-01")
      |> put_in(["envelope", "subject_id"], "other-subject")
      |> strip_signature_values()

    assert {:error, :bootstrap_subject_mismatch} =
             SaffronServer.reload_bootstrap(record: invalid_record)

    assert %{bootstrap_record_id: "bootstrap-narrowed-01", bootstrap_state: :active} =
             SaffronServer.bootstrap_status()
  end

  defp establish_session(socket, context \\ integration_context()) do
    client_hello = Establishment.derive(context).client_hello

    {:ok, gateway_hello_bytes} = exchange_payload(socket, client_hello, 101)
    {:ok, client_finish_bytes} = Establishment.build_client_finish(context, gateway_hello_bytes)
    {:ok, gateway_finish_bytes} = exchange_payload(socket, client_finish_bytes, 102)

    assert {:ok, gateway_finish} = Establishment.parse_gateway_finish(gateway_finish_bytes)

    client_session = derive_client_session(context, gateway_hello_bytes, client_finish_bytes)
    assert gateway_finish.initial_epoch_ref == client_session.epoch_ref

    {context, client_session}
  end

  defp integration_context(opts \\ []) do
    base = VectorFixture.av101_context()
    now = System.system_time(:second)

    revocation_handle =
      Keyword.get(opts, :revocation_handle, base.authorization_object.revocation_handle)

    %{
      base
      | authorization_object: %{
          base.authorization_object
          | service_id: Config.current().node.service_id,
            revocation_handle: revocation_handle,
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
      %Envelope{
        visible_header: %Envelope.VisibleHeader{
          version: Envelope.version(),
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
        payload: %Payload.Keepalive{body: body}
      }

    nonce =
      Crypto.nonce_from_epoch_sequence(
        client_session.nonce_base_c2g,
        client_session.epoch_ref,
        sequence_ref
      )

    {:ok, packet} = Envelope.encrypt(envelope, client_session.traffic_secret_c2g, nonce)
    packet
  end

  defp build_ack_request(client_session, sequence_ref, acked_sequence_ref) do
    envelope =
      %Envelope{
        visible_header: %Envelope.VisibleHeader{
          version: Envelope.version(),
          message_class: :ack,
          header_flags: %{
            more_fragments_hint: false,
            ack_present_hint: true,
            control_urgent_hint: false
          },
          session_ref: client_session.session_ref,
          epoch_ref: client_session.epoch_ref,
          sequence_ref: sequence_ref
        },
        body_flags: 0,
        stream_id: 0,
        body_length: nil,
        payload: %Payload.Ack{
          ack_ranges: [%AckRange{range_start_delta: acked_sequence_ref, range_length: 1}],
          hints: <<>>
        }
      }

    nonce =
      Crypto.nonce_from_epoch_sequence(
        client_session.nonce_base_c2g,
        client_session.epoch_ref,
        sequence_ref
      )

    {:ok, packet} = Envelope.encrypt(envelope, client_session.traffic_secret_c2g, nonce)
    packet
  end

  defp build_data_request(client_session, sequence_ref, stream_id, fragment_id, payload_bytes) do
    envelope =
      %Envelope{
        visible_header: %Envelope.VisibleHeader{
          version: Envelope.version(),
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
        payload: %Payload.Data{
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

    {:ok, packet} = Envelope.encrypt(envelope, client_session.traffic_secret_c2g, nonce)
    packet
  end

  defp decrypt_response(client_session, response_sequence_ref, packet) do
    nonce =
      Crypto.nonce_from_epoch_sequence(
        client_session.nonce_base_g2c,
        client_session.epoch_ref,
        response_sequence_ref
      )

    Envelope.decrypt(packet, client_session.traffic_secret_g2c, nonce)
  end

  defp exchange_payload(socket, payload, dns_id) do
    service = Config.current().gateway
    packets = build_query_packets(payload, service, dns_id)

    Enum.reduce(packets, {:error, :empty_answer}, fn packet, _last_result ->
      exchange_packet(socket, packet)
    end)
  end

  defp build_query_packets(payload, service, dns_id, opts \\ []) do
    encoded = Base.hex_encode32(payload, case: :lower, padding: false)
    zone = Map.fetch!(service.opts, :zone)
    label_width = Map.get(service.opts, :qname_label_max, 48)

    if byte_size(encoded) + byte_size(zone) + 8 <= 220 do
      [build_packet(chunk_binary(encoded, label_width) ++ [zone], dns_id, opts)]
    else
      carrier_id =
        Keyword.get_lazy(opts, :carrier_id, fn ->
          Crypto.sha256(payload)
          |> binary_part(0, 4)
          |> Base.encode16(case: :lower)
        end)

      encoded
      |> chunk_binary(96)
      |> Enum.with_index()
      |> Enum.map(fn {fragment_chunk, index} ->
        labels =
          [
            "frag",
            carrier_id,
            Integer.to_string(index, 16),
            Integer.to_string(length(chunk_binary(encoded, 96)), 16)
          ] ++
            chunk_binary(fragment_chunk, label_width) ++ [zone]

        build_packet(labels, dns_id + index, opts)
      end)
    end
  end

  defp build_payload_packet(payload, service, dns_id, opts \\ []) do
    zone = Keyword.get(opts, :zone, Map.fetch!(service.opts, :zone))

    labels =
      chunk_binary(
        Base.hex_encode32(payload, case: :lower, padding: false),
        Map.get(service.opts, :qname_label_max, 48)
      )

    build_packet(labels ++ [zone], dns_id, opts)
  end

  defp build_packet(labels, dns_id, opts \\ []) do
    domain = Enum.join(labels, ".") |> String.to_charlist()
    header = :inet_dns.make_header(id: dns_id, qr: false, rd: Keyword.get(opts, :rd, true))

    query =
      :inet_dns.make_dns_query(
        domain: domain,
        type: Keyword.get(opts, :type, :txt),
        class: Keyword.get(opts, :class, :in)
      )

    :inet_dns.make_msg(header: header, qdlist: [query])
    |> :inet_dns.encode()
  end

  defp exchange_packet(socket, packet) do
    port = Gateway.listener_port()

    :ok = :gen_udp.send(socket, {127, 0, 0, 1}, port, packet)
    assert {:ok, {_ip, _port, response_packet}} = :gen_udp.recv(socket, 0, 1_000)
    decode_txt_payload(response_packet)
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

  defp strip_signature_values(%{"signatures" => signatures} = record) do
    Map.put(
      record,
      "signatures",
      Enum.map(signatures, &Map.drop(&1, ["signature_value", "signature_value_hex"]))
    )
  end

  defp assert_wait(fun, attempts \\ 20)

  defp assert_wait(fun, attempts) when attempts > 0 do
    if fun.() do
      true
    else
      Process.sleep(25)
      assert_wait(fun, attempts - 1)
    end
  end

  defp assert_wait(_fun, 0), do: flunk("condition was not satisfied in time")

  defp with_listener_service_overrides(overrides, fun)
       when is_map(overrides) and is_function(fun, 0) do
    listener = SaffronServer.Gateway.DnsListener
    original_state = :sys.get_state(listener)

    :sys.replace_state(listener, fn state ->
      state =
        put_in(state.service.opts, Map.merge(state.service.opts, overrides))

      admission =
        state.admission
        |> Map.put(
          :request_limit,
          Map.get(overrides, :ingress_source_request_limit, state.admission.request_limit)
        )
        |> Map.put(
          :malformed_limit,
          Map.get(overrides, :ingress_source_malformed_limit, state.admission.malformed_limit)
        )
        |> Map.put(
          :dampening_ms,
          Map.get(overrides, :ingress_source_dampening_ms, state.admission.dampening_ms)
        )
        |> Map.put(:window_ms, Map.get(overrides, :ingress_window_ms, state.admission.window_ms))
        |> Map.put(
          :source_entry_limit,
          Map.get(overrides, :ingress_source_entry_limit, state.admission.source_entry_limit)
        )
        |> Map.put(
          :global_active_source_limit,
          Map.get(
            overrides,
            :ingress_global_active_source_limit,
            state.admission.global_active_source_limit
          )
        )

      %{state | admission: admission}
    end)

    try do
      fun.()
    after
      :sys.replace_state(listener, fn _state -> original_state end)
    end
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
