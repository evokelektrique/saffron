defmodule SaffronServer.Exit.Policy do
  @moduledoc false

  import Bitwise

  alias SaffronServer.Exit.EgressRequest

  @metadata_hosts MapSet.new(["169.254.169.254", "metadata.google.internal"])

  @spec validate_request(EgressRequest.t(), map()) ::
          :ok | {:error, :egress_policy_denied, atom()}
  def validate_request(%EgressRequest{} = request, opts) do
    with :ok <- validate_scheme(request, opts),
         :ok <- validate_host(request, opts),
         :ok <- validate_port(request, opts),
         {:ok, addresses} <- resolve_addresses(request, opts),
         :ok <- validate_addresses(addresses, opts) do
      :ok
    end
  end

  @spec next_redirect_request(EgressRequest.t(), binary(), map()) ::
          {:ok, EgressRequest.t()} | {:error, :egress_policy_denied, atom()}
  def next_redirect_request(%EgressRequest{} = request, location, opts)
      when is_binary(location) do
    uri =
      case URI.parse(location) do
        %URI{scheme: nil, host: nil} = relative ->
          request.url
          |> URI.parse()
          |> URI.merge(relative)

        %URI{} = absolute ->
          absolute
      end

    with %URI{scheme: scheme, host: host} when is_binary(scheme) and is_binary(host) <- uri,
         scheme_atom <- String.to_existing_atom(scheme),
         port <- uri.port || default_port(scheme_atom),
         next_request <- %EgressRequest{
           request
           | url: URI.to_string(uri),
             scheme: scheme_atom,
             host: String.downcase(host),
             port: port
         },
         :ok <- validate_request(next_request, opts) do
      {:ok, next_request}
    else
      _ -> {:error, :egress_policy_denied, :redirect_policy}
    end
  rescue
    ArgumentError -> {:error, :egress_policy_denied, :redirect_policy}
  end

  defp validate_scheme(%EgressRequest{scheme: scheme}, opts) do
    allowed_schemes = Map.get(opts, :allowed_schemes, [:http, :https])
    if scheme in allowed_schemes, do: :ok, else: {:error, :egress_policy_denied, :scheme}
  end

  defp validate_host(%EgressRequest{host: host}, opts) do
    suffixes = Map.get(opts, :allowed_host_suffixes, [])
    allow_literal_ips = Map.get(opts, :allow_literal_ips, true)

    cond do
      MapSet.member?(@metadata_hosts, host) ->
        {:error, :egress_policy_denied, :metadata_host}

      literal_ip?(host) and not allow_literal_ips ->
        {:error, :egress_policy_denied, :literal_ip}

      suffixes == [] ->
        :ok

      Enum.any?(suffixes, &host_matches_suffix?(host, &1)) ->
        :ok

      true ->
        {:error, :egress_policy_denied, :host_suffix}
    end
  end

  defp validate_port(%EgressRequest{port: port}, opts) do
    allowed_ports = Map.get(opts, :allowed_ports, [80, 443])

    if allowed_ports == [] or port in allowed_ports,
      do: :ok,
      else: {:error, :egress_policy_denied, :port}
  end

  defp resolve_addresses(%EgressRequest{host: host}, _opts) do
    case parse_ip(host) do
      {:ok, address} ->
        {:ok, [address]}

      :error ->
        case :inet.getaddrs(String.to_charlist(host), :inet) do
          {:ok, addresses} when addresses != [] -> {:ok, addresses}
          _ -> {:error, :egress_policy_denied, :resolution}
        end
    end
  end

  defp validate_addresses(addresses, opts) do
    denied_cidrs = Map.get(opts, :denied_cidrs, [])

    if Enum.any?(addresses, fn address -> blocked_address?(address, denied_cidrs) end) do
      {:error, :egress_policy_denied, :address}
    else
      :ok
    end
  end

  defp blocked_address?(address, denied_cidrs) do
    Enum.any?(denied_cidrs, fn {network, mask, family} ->
      same_family?(address, family) and masked_match?(address, network, mask)
    end)
  end

  defp masked_match?(address, network, mask) when tuple_size(address) == 4 do
    (ipv4_to_int(address) &&& mask) == (ipv4_to_int(network) &&& mask)
  end

  defp masked_match?(address, network, mask) when tuple_size(address) == 8 do
    (ipv6_to_int(address) &&& mask) == (ipv6_to_int(network) &&& mask)
  end

  defp same_family?(address, :inet), do: tuple_size(address) == 4
  defp same_family?(address, :inet6), do: tuple_size(address) == 8

  defp literal_ip?(host), do: parse_ip(host) != :error

  defp parse_ip(host) do
    case :inet.parse_address(String.to_charlist(host)) do
      {:ok, address} -> {:ok, address}
      {:error, _reason} -> :error
    end
  end

  defp host_matches_suffix?(host, suffix) do
    normalized = String.trim_leading(String.downcase(suffix), ".")
    host == normalized or String.ends_with?(host, "." <> normalized)
  end

  defp default_port(:http), do: 80
  defp default_port(:https), do: 443

  defp ipv4_to_int({a, b, c, d}), do: (a <<< 24) + (b <<< 16) + (c <<< 8) + d

  defp ipv6_to_int(address) do
    address
    |> Tuple.to_list()
    |> Enum.reduce(0, fn part, acc -> (acc <<< 16) + part end)
  end
end
