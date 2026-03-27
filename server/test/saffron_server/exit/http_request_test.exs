defmodule SaffronServer.Exit.HttpRequestTest do
  use ExUnit.Case, async: true
  @moduletag :unit

  alias SaffronServer.Config
  alias SaffronServer.Exit.{EgressRequest, EgressResponse, HttpRequest, HttpResponse}

  test "parses a bounded absolute-url http request" do
    request = """
    GET http://127.0.0.1:8080/hello HTTP/1.1\r
    user-agent: saffron-test\r
    accept: text/plain\r
    \r
    """

    assert {:ok, parsed} = HttpRequest.parse(request, Config.current().exit.opts)
    assert %EgressRequest{} = parsed
    assert parsed.method == "GET"
    assert parsed.scheme == :http
    assert parsed.host == "127.0.0.1"
    assert parsed.port == 8080
    assert parsed.url == "http://127.0.0.1:8080/hello"
    assert {"user-agent", "saffron-test"} in parsed.headers
  end

  test "rejects chunked request uploads in v1" do
    request = """
    POST http://127.0.0.1:8080/upload HTTP/1.1\r
    transfer-encoding: chunked\r
    \r
    hello
    """

    assert {:error, :bad_request} = HttpRequest.parse(request, Config.current().exit.opts)
  end

  test "rejects body length mismatches at the contract boundary" do
    request = """
    POST http://127.0.0.1:8080/upload HTTP/1.1\r
    content-length: 5\r
    \r
    no
    """

    assert {:error, :bad_request} = HttpRequest.parse(request, Config.current().exit.opts)
  end

  test "rejects oversized header sections at the contract boundary" do
    opts = Map.put(Config.current().exit.opts, :max_header_bytes, 32)

    request = """
    GET http://127.0.0.1:8080/hello HTTP/1.1\r
    user-agent: saffron-header-test\r
    \r
    """

    assert {:error, :payload_too_large} = HttpRequest.parse(request, opts)
  end

  test "serializes bounded http responses from egress response structs" do
    response = HttpResponse.success(200, %{"content-type" => ["text/plain"]}, "ok")

    assert %EgressResponse{} = response

    encoded = HttpResponse.serialize(response)
    assert encoded =~ "HTTP/1.1 200 OK\r\n"
    assert encoded =~ "content-type: text/plain\r\n"
    assert encoded =~ "content-length: 2\r\n"
    assert encoded =~ "\r\n\r\nok"
  end

  test "serializes bounded error responses from egress response structs" do
    encoded =
      502
      |> HttpResponse.error()
      |> HttpResponse.serialize()

    assert encoded =~ "HTTP/1.1 502 Bad Gateway\r\n"
    assert encoded =~ "content-type: text/plain; charset=utf-8\r\n"
    assert encoded =~ "connection: close\r\n"
    assert encoded =~ "\r\n\r\nBad Gateway"
  end
end
