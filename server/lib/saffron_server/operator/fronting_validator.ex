defmodule SaffronServer.Operator.FrontingValidator do
  @moduledoc false

  alias SaffronServer.Operator.DeploymentConfig

  @spec contract(DeploymentConfig.t()) :: map()
  def contract(config), do: DeploymentConfig.fronting_contract(config)

  @spec validate(map()) :: map()
  def validate(opts) when is_map(opts) do
    host = Map.fetch!(opts, :host)
    host_string = ip_to_string(host)
    port = Map.fetch!(opts, :port)
    zone = Map.fetch!(opts, :zone)
    timeout_ms = Map.get(opts, :timeout_ms, 1_500)
    dns_id = System.unique_integer([:positive]) |> rem(65_535)
    packet = probe_packet(zone, dns_id)

    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])

    result =
      try do
        :ok = :gen_udp.send(socket, host, port, packet)

        case :gen_udp.recv(socket, 0, timeout_ms) do
          {:ok, {_ip, _port, response_packet}} ->
            decode_response(response_packet, host_string, port, zone, dns_id)

          {:error, reason} ->
            %{status: :error, reason: reason, host: host_string, port: port, zone: zone}
        end
      after
        :gen_udp.close(socket)
      end

    Map.put(result, :contract, %{host: host_string, port: port, zone: zone})
  end

  defp probe_packet(zone, dns_id) do
    payload = :crypto.strong_rand_bytes(8) |> Base.hex_encode32(case: :lower, padding: false)
    domain = "#{payload}.#{zone}" |> String.to_charlist()
    header = :inet_dns.make_header(id: dns_id, qr: false, rd: true)
    query = :inet_dns.make_dns_query(domain: domain, type: :txt, class: :in)

    :inet_dns.make_msg(header: header, qdlist: [query])
    |> :inet_dns.encode()
  end

  defp decode_response(packet, host, port, zone, dns_id) do
    case :inet_dns.decode(packet) do
      {:ok,
       {:dns_rec, {:dns_header, ^dns_id, true, _, _, _, _, _, _, _}, _queries, answers, _, _}} ->
        %{
          status: :ok,
          response_kind: if(answers == [], do: :empty_answer, else: :txt_answer),
          host: host,
          port: port,
          zone: zone
        }

      {:ok, _other} ->
        %{status: :error, reason: :unexpected_dns_response, host: host, port: port, zone: zone}

      {:error, reason} ->
        %{status: :error, reason: reason, host: host, port: port, zone: zone}
    end
  end

  defp ip_to_string(ip) when is_tuple(ip), do: ip |> :inet.ntoa() |> to_string()
end
