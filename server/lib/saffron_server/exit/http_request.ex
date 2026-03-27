defmodule SaffronServer.Exit.HttpRequest do
  @moduledoc """
  HTTP/1.1 request decoder for the current bounded exit transport.

  The v1 exit accepts only absolute-URL request lines and one-shot bodies within
  the configured byte limits. Parsing here is intentionally conservative so the
  exit does not drift into a general-purpose proxy surface.
  """

  alias SaffronServer.Exit.EgressRequest

  @allowed_methods ~w(GET HEAD POST PUT PATCH DELETE OPTIONS)

  @hop_by_hop_headers MapSet.new([
                        "connection",
                        "content-length",
                        "host",
                        "proxy-connection",
                        "transfer-encoding"
                      ])

  @spec parse(binary(), map()) :: {:ok, EgressRequest.t()} | {:error, atom()}
  def parse(bytes, opts) when is_binary(bytes) do
    max_request_bytes = Map.get(opts, :max_request_bytes, 16_384)

    cond do
      byte_size(bytes) > max_request_bytes ->
        {:error, :payload_too_large}

      true ->
        do_parse(bytes, opts)
    end
  end

  defp do_parse(bytes, opts) do
    with {:ok, head, body} <- split_message(bytes),
         :ok <- validate_header_bytes(head, opts),
         [request_line | header_lines] <- String.split(head, "\r\n", trim: true),
         {:ok, method, url, scheme, host, port} <- parse_request_line(request_line, opts),
         {:ok, headers, content_length} <- parse_headers(header_lines, opts),
         :ok <- validate_body(content_length, body) do
      {:ok,
       %EgressRequest{
         method: method,
         url: url,
         scheme: scheme,
         headers: headers,
         body: body,
         host: host,
         port: port
       }}
    else
      [] -> {:error, :bad_request}
      error -> error
    end
  end

  defp split_message(bytes) do
    case :binary.match(bytes, "\r\n\r\n") do
      {index, 4} ->
        head = binary_part(bytes, 0, index)
        body = binary_part(bytes, index + 4, byte_size(bytes) - index - 4)
        {:ok, head, body}

      :nomatch ->
        {:error, :bad_request}
    end
  end

  defp validate_header_bytes(head, opts) do
    max_header_bytes = Map.get(opts, :max_header_bytes, 8_192)

    if byte_size(head) <= max_header_bytes do
      :ok
    else
      {:error, :payload_too_large}
    end
  end

  defp parse_request_line(line, opts) do
    case String.split(line, " ", trim: true) do
      [method, url, "HTTP/1.1"] ->
        with :ok <- validate_method(method),
             {:ok, scheme, host, port} <- validate_url(url, opts) do
          {:ok, method, url, scheme, host, port}
        end

      _ ->
        {:error, :bad_request}
    end
  end

  defp validate_method(method) do
    if method in @allowed_methods, do: :ok, else: {:error, :method_not_allowed}
  end

  defp validate_url(url, opts) do
    allowed_schemes = Map.get(opts, :allowed_schemes, [:http, :https])

    case URI.parse(url) do
      %URI{scheme: scheme, host: host, port: port} when is_binary(scheme) and is_binary(host) ->
        scheme_atom = String.to_existing_atom(scheme)
        port = port || default_port(scheme_atom)

        if scheme_atom in allowed_schemes do
          {:ok, scheme_atom, String.downcase(host), port}
        else
          {:error, :bad_request}
        end

      _ ->
        {:error, :bad_request}
    end
  rescue
    ArgumentError -> {:error, :bad_request}
  end

  defp default_port(:http), do: 80
  defp default_port(:https), do: 443

  defp parse_headers(header_lines, opts) do
    max_header_count = Map.get(opts, :max_header_count, 32)

    if length(header_lines) > max_header_count do
      {:error, :payload_too_large}
    else
      do_parse_headers(header_lines, [], nil)
    end
  end

  defp do_parse_headers([], headers, content_length) do
    {:ok, Enum.reverse(headers), content_length}
  end

  defp do_parse_headers([line | rest], headers, content_length) do
    case String.split(line, ":", parts: 2) do
      [name, value] ->
        name = String.downcase(String.trim(name))
        value = String.trim(value)

        cond do
          name == "" or String.contains?(name, [" ", "\t"]) ->
            {:error, :bad_request}

          name == "transfer-encoding" ->
            {:error, :bad_request}

          name == "content-length" and content_length != nil ->
            {:error, :bad_request}

          name == "content-length" ->
            case Integer.parse(value) do
              {parsed, ""} when parsed >= 0 ->
                do_parse_headers(rest, headers, parsed)

              _ ->
                {:error, :bad_request}
            end

          MapSet.member?(@hop_by_hop_headers, name) ->
            do_parse_headers(rest, headers, content_length)

          true ->
            do_parse_headers(rest, [{name, value} | headers], content_length)
        end

      _ ->
        {:error, :bad_request}
    end
  end

  defp validate_body(nil, <<>>), do: :ok
  defp validate_body(nil, _body), do: {:error, :bad_request}
  defp validate_body(content_length, body) when byte_size(body) == content_length, do: :ok
  defp validate_body(_content_length, _body), do: {:error, :bad_request}
end
