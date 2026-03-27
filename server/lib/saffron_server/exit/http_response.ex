defmodule SaffronServer.Exit.HttpResponse do
  @moduledoc """
  HTTP/1.1 response encoder for reverse-path delivery from the exit.

  Responses are first represented as bounded internal egress responses, then
  normalized to one-shot HTTP/1.1 payloads with explicit `content-length` and
  `connection: close` semantics before reverse mesh slicing.
  """

  alias SaffronServer.Exit.EgressResponse

  @hop_by_hop_headers MapSet.new(["connection", "content-length", "transfer-encoding"])

  @spec success(non_neg_integer(), map() | [{binary(), binary()}], binary()) :: EgressResponse.t()
  def success(status, headers, body) when is_integer(status) and is_binary(body) do
    %EgressResponse{status: status, headers: normalize_headers(headers), body: body}
  end

  @spec error(non_neg_integer()) :: EgressResponse.t()
  def error(status) when is_integer(status) do
    body = reason_phrase(status)

    %EgressResponse{
      status: status,
      headers: [{"content-type", "text/plain; charset=utf-8"}],
      body: body
    }
  end

  @spec serialize(EgressResponse.t()) :: binary()
  def serialize(%EgressResponse{status: status, headers: headers, body: body})
      when is_integer(status) and is_binary(body) do
    serialize(status, normalize_headers(headers), body)
  end

  @spec reason_phrase(non_neg_integer()) :: binary()
  def reason_phrase(200), do: "OK"
  def reason_phrase(400), do: "Bad Request"
  def reason_phrase(405), do: "Method Not Allowed"
  def reason_phrase(413), do: "Payload Too Large"
  def reason_phrase(500), do: "Internal Server Error"
  def reason_phrase(502), do: "Bad Gateway"
  def reason_phrase(503), do: "Service Unavailable"
  def reason_phrase(504), do: "Gateway Timeout"
  def reason_phrase(_status), do: "Status"

  defp serialize(status, headers, body) do
    headers =
      headers
      |> Enum.reject(fn {name, _value} ->
        MapSet.member?(@hop_by_hop_headers, String.downcase(name))
      end)
      |> Kernel.++([
        {"content-length", Integer.to_string(byte_size(body))},
        {"connection", "close"}
      ])

    [
      "HTTP/1.1 ",
      Integer.to_string(status),
      " ",
      reason_phrase(status),
      "\r\n",
      Enum.map(headers, fn {name, value} -> [String.downcase(name), ": ", value, "\r\n"] end),
      "\r\n",
      body
    ]
    |> IO.iodata_to_binary()
  end

  defp normalize_headers(headers) when is_list(headers) do
    Enum.map(headers, fn {name, value} -> {to_string(name), to_string(value)} end)
  end

  defp normalize_headers(headers) when is_map(headers) do
    headers
    |> Enum.flat_map(fn {name, values} ->
      values = if is_list(values), do: values, else: [values]
      Enum.map(values, fn value -> {to_string(name), to_string(value)} end)
    end)
  end
end
