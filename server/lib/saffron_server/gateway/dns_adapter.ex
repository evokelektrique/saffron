defmodule SaffronServer.Gateway.DnsAdapter do
  @moduledoc """
  Bounded DNS carrier adapter using QNAME uploads and TXT responses.
  """

  alias SaffronServer.Config.Service
  alias SaffronServer.Gateway.IngressAdapter
  alias SaffronServer.Gateway.{CarrierFragment, RequestContext}
  @max_carrier_fragments 16

  @behaviour IngressAdapter

  @impl IngressAdapter
  def listener_config(%Service{} = service) do
    bind_ip = Map.get(service.opts, :bind_ip, {127, 0, 0, 1})

    %{
      protocol: :udp,
      bind_ip: bind_ip,
      port: Map.get(service.opts, :port, 0),
      socket_opts: [
        :binary,
        {:active, 100},
        {:reuseaddr, true},
        {:ip, bind_ip}
      ]
    }
  end

  @impl IngressAdapter
  def status_fields(%Service{} = service) do
    %{
      ingress_adapter: __MODULE__,
      zone: Map.get(service.opts, :zone),
      fronting_mode: Map.get(service.opts, :fronting_mode),
      fronting_public_udp_port: Map.get(service.opts, :fronting_public_udp_port),
      fronting_tcp_capable: Map.get(service.opts, :fronting_tcp_capable, false)
    }
  end

  @impl IngressAdapter
  def decode_packet(packet, %Service{} = service) when is_binary(packet) do
    decode_query(packet, service)
  end

  @spec decode_query(binary(), Service.t()) ::
          {:ok, RequestContext.t()}
          | {:fragment, RequestContext.t(), CarrierFragment.t()}
          | {:empty, RequestContext.t()}
          | :drop
  def decode_query(packet, %Service{} = service) when is_binary(packet) do
    case :inet_dns.decode(packet) do
      {:ok, {:dns_rec, header, [query], _answers, _authority, _additional}} ->
        decode_single_query(header, query, service)

      {:ok, {:dns_rec, header, queries, _answers, _authority, _additional}}
      when is_list(queries) and queries != [] ->
        reject(:malformed, {:empty, empty_request(header, hd(queries))})

      _ ->
        reject(:decode_error, :drop)
    end
  rescue
    ArgumentError -> reject(:decode_error, :drop)
  end

  @impl IngressAdapter
  @spec encode_response(RequestContext.t(), :empty | {:payload, binary()}, Service.t()) ::
          binary()
  def encode_response(%RequestContext{} = request, decision, %Service{} = service) do
    header =
      :inet_dns.make_header(
        id: request.dns_id,
        qr: true,
        aa: true,
        rd: request.rd,
        ra: false
      )

    anlist =
      case decision do
        {:payload, payload} when is_binary(payload) and payload != <<>> ->
          [txt_rr(request.domain, payload, service)]

        _ ->
          []
      end

    :inet_dns.make_msg(header: header, qdlist: [request.query], anlist: anlist)
    |> :inet_dns.encode()
  end

  defp decode_single_query(
         {:dns_header, id, _qr, _opcode, _aa, _tc, rd, _ra, _pr, _rcode},
         {:dns_query, domain, type, class, _unicast},
         %Service{} = service
       ) do
    request = %RequestContext{
      dns_id: id,
      rd: rd,
      domain: domain,
      query: :inet_dns.make_dns_query(domain: domain, type: type, class: class)
    }

    cond do
      type != :txt or class != :in ->
        reject(:wrong_query, {:empty, request})

      true ->
        decode_payload(domain, service, request)
    end
  end

  defp decode_payload(domain, %Service{} = service, %RequestContext{} = request) do
    domain_string = domain |> to_string() |> String.downcase()
    zone = zone(service)

    if domain_matches_zone?(domain_string, zone) do
      request = put_fragment_scope(request, zone)
      payload_labels = payload_labels(domain_string, zone)
      decode_payload_labels(payload_labels, service, request)
    else
      reject(:wrong_zone, {:empty, request})
    end
  end

  defp decode_payload_labels(
         ["frag", carrier_id_hex, index_hex, total_hex | chunk_labels],
         _service,
         %RequestContext{} = request
       ) do
    with {:ok, carrier_id} <- Base.decode16(carrier_id_hex, case: :mixed),
         {index, ""} <- Integer.parse(index_hex, 16),
         {total, ""} <- Integer.parse(total_hex, 16),
         true <- total in 1..@max_carrier_fragments,
         true <- index < total,
         {:ok, chunk} <- decode_labels(chunk_labels) do
      {:fragment, request,
       %CarrierFragment{carrier_id: carrier_id, index: index, total: total, chunk: chunk}}
    else
      _ -> reject(:malformed, {:empty, request})
    end
  end

  defp decode_payload_labels(payload_labels, service, %RequestContext{} = request) do
    case decode_labels(payload_labels) do
      {:ok, payload} ->
        if byte_size(payload) <= max_dns_payload_bytes(service) do
          {:ok, %RequestContext{request | payload: payload}}
        else
          reject(:oversized, {:empty, request})
        end

      _ ->
        reject(:malformed, {:empty, request})
    end
  end

  defp decode_labels([]), do: {:error, :empty_payload}

  defp decode_labels(labels) do
    labels
    |> Enum.join()
    |> Base.hex_decode32(case: :lower, padding: false)
  end

  defp txt_rr(domain, payload, %Service{} = service) do
    :inet_dns.make_rr(
      domain: domain,
      type: :txt,
      class: :in,
      ttl: Map.get(service.opts, :txt_answer_ttl, 5),
      data: split_txt_chunks(payload)
    )
  end

  defp split_txt_chunks(payload) do
    payload
    |> :binary.bin_to_list()
    |> Enum.chunk_every(255)
  end

  defp empty_request({:dns_header, id, _qr, _opcode, _aa, _tc, rd, _ra, _pr, _rcode}, query) do
    {:dns_query, domain, type, class, _unicast} = query

    %RequestContext{
      dns_id: id,
      rd: rd,
      domain: domain,
      query: :inet_dns.make_dns_query(domain: domain, type: type, class: class)
    }
  end

  defp zone(%Service{} = service) do
    service.opts
    |> Map.get(:zone, "saffron.test")
    |> String.downcase()
  end

  defp max_dns_payload_bytes(%Service{} = service) do
    Map.get(service.opts, :max_dns_payload_bytes, 1_024)
  end

  defp put_fragment_scope(
         %RequestContext{
           query: {:dns_query, _domain, type, class, _unicast},
           rd: rd
         } = request,
         zone
       )
       when is_binary(zone) do
    %RequestContext{request | fragment_scope: {:dns_qname_txt, zone, type, class, rd}}
  end

  defp put_fragment_scope(%RequestContext{} = request, _zone), do: request

  defp reject(reason, result) do
    :telemetry.execute([:saffron_server, :carrier, :parse_reject], %{count: 1}, %{reason: reason})
    result
  end

  defp domain_matches_zone?(domain, zone) do
    domain == zone or String.ends_with?(domain, "." <> zone)
  end

  defp payload_labels(domain, zone) do
    domain
    |> String.trim_trailing("." <> zone)
    |> String.split(".", trim: true)
  end
end
