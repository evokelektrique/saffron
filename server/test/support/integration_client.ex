defmodule SaffronServer.Test.IntegrationClient do
  @moduledoc false

  alias SaffronServer.Config
  alias SaffronServer.Core.Authentication.{AuthorizationObject, Establishment}
  alias SaffronServer.Core.{Binary, Crypto, Envelope}
  alias SaffronServer.Core.Envelope.Payload

  def integration_context(opts \\ []) do
    base = av101_context()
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

  def establish_session(socket, context \\ integration_context()) do
    client_hello = Establishment.derive(context).client_hello

    {:ok, gateway_hello_bytes} = exchange_payload(socket, client_hello, 101)
    {:ok, client_finish_bytes} = Establishment.build_client_finish(context, gateway_hello_bytes)
    {:ok, gateway_finish_bytes} = exchange_payload(socket, client_finish_bytes, 102)
    {:ok, gateway_finish} = Establishment.parse_gateway_finish(gateway_finish_bytes)

    client_session = derive_client_session(context, gateway_hello_bytes, client_finish_bytes)
    true = gateway_finish.initial_epoch_ref == client_session.epoch_ref
    {context, client_session}
  end

  def build_keepalive_request(client_session, sequence_ref, body) do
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

  def decrypt_response(client_session, response_sequence_ref, packet) do
    nonce =
      Crypto.nonce_from_epoch_sequence(
        client_session.nonce_base_g2c,
        client_session.epoch_ref,
        response_sequence_ref
      )

    Envelope.decrypt(packet, client_session.traffic_secret_g2c, nonce)
  end

  def exchange_payload(socket, payload, dns_id) do
    service = Config.current().gateway
    packets = build_query_packets(payload, service, dns_id)

    Enum.reduce(packets, {:error, :empty_answer}, fn packet, _last_result ->
      exchange_packet(socket, packet)
    end)
  end

  def exchange_packet(socket, packet) do
    :ok =
      :gen_udp.send(
        socket,
        {127, 0, 0, 1},
        SaffronServer.Gateway.DnsListener.port(),
        packet
      )

    case :gen_udp.recv(socket, 0, 1_000) do
      {:ok, {_ip, _port, response_packet}} ->
        decode_response(response_packet)

      {:error, reason} ->
        {:error, reason}
    end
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

      Enum.with_index(chunks)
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

  defp decode_response(response_packet) do
    {:ok, {:dns_rec, _header, _queries, answers, _authority, _additional}} =
      :inet_dns.decode(response_packet)

    case answers do
      [] ->
        {:empty, :empty_answer}

      [{:dns_rr, _domain, :txt, :in, _cnt, _ttl, data, _tm, _bm, _func}] ->
        {:ok, IO.iodata_to_binary(data)}
    end
  end

  defp chunk_binary(binary, width) when is_binary(binary) and width > 0 do
    chunk_binary(binary, width, [])
  end

  defp chunk_binary(<<>>, _width, acc), do: Enum.reverse(acc)

  defp chunk_binary(binary, width, acc) do
    take = min(width, byte_size(binary))
    <<chunk::binary-size(take), rest::binary>> = binary
    chunk_binary(rest, width, [chunk | acc])
  end

  defp av101_context do
    %Establishment.Context{
      version: 1,
      suite_id: 1,
      client_key_id: "client-01",
      gateway_key_id: "gw-01",
      issuer_seed: :binary.copy(<<0x10>>, 32),
      client_seed: :binary.copy(<<0x11>>, 32),
      gateway_seed: :binary.copy(<<0x12>>, 32),
      client_ephemeral_private_key: :binary.copy(<<0x21>>, 32),
      gateway_ephemeral_private_key: :binary.copy(<<0x22>>, 32),
      authorization_object: %AuthorizationObject{
        authorization_id: "auth-0001",
        service_id: "main-network",
        client_public_key: <<>>,
        issuer_key_id: "issuer-01",
        not_before: 1_774_310_400,
        not_after: 1_776_902_400,
        access_class: 0,
        feature_flags: 0,
        revocation_handle: "rev-0001"
      },
      transcript_nonce: :binary.copy(<<0x55>>, 16),
      initial_epoch_ref: 1,
      recovery_allowed: true
    }
  end
end
