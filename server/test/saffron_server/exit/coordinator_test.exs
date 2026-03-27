defmodule SaffronServer.Exit.CoordinatorTest do
  use ExUnit.Case, async: false
  @moduletag :integration

  alias SaffronServer.Config
  alias SaffronServer.Core.{Crypto, MeshChunk}
  alias SaffronServer.Exit.Coordinator
  alias SaffronServer.Mesh.{InternalPayload, RouteInstall}

  test "exit coordinator executes the request contract and emits serialized response bytes" do
    handler_id = "exit-contract-success-#{System.unique_integer([:positive])}"
    test_pid = self()

    :ok =
      :telemetry.attach_many(
        handler_id,
        [
          [:saffron_server, :exit, :request_success],
          [:saffron_server, :exit, :response_bytes]
        ],
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        test_pid
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    {http_port, http_server} = start_http_server("exit-ok")
    on_exit(fn -> stop_http_server(http_server) end)

    route_id = System.unique_integer([:positive])
    route_secret = :binary.copy(<<0x44>>, 32)
    install = local_route_install(route_id, route_secret)
    :ok = Coordinator.install_route(install)

    packet =
      build_exit_packet(
        install,
        7,
        build_http_get_request(http_port, "/contract")
      )

    :ok = Coordinator.handle_chunk(packet)

    assert_receive {
                     :telemetry_event,
                     [:saffron_server, :exit, :request_success],
                     %{count: 1},
                     %{scheme: :http}
                   },
                   1_000

    assert_receive {
                     :telemetry_event,
                     [:saffron_server, :exit, :response_bytes],
                     %{value: value},
                     %{scheme: :http}
                   },
                   1_000

    assert value > byte_size("exit-ok")

    assert_wait(fn ->
      match?(%{inflight: %{^route_id => count}} when count >= 1, Coordinator.status())
    end)
  end

  test "exit coordinator maps execution failures to bounded error responses" do
    handler_id = "exit-contract-failure-#{System.unique_integer([:positive])}"
    test_pid = self()

    :ok =
      :telemetry.attach_many(
        handler_id,
        [[:saffron_server, :exit, :request_failure]],
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        test_pid
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    {:ok, closed_listener} =
      :gen_tcp.listen(0, [:binary, packet: :raw, active: false, reuseaddr: true])

    {:ok, closed_port} = :inet.port(closed_listener)
    :gen_tcp.close(closed_listener)

    route_id = System.unique_integer([:positive])
    route_secret = :binary.copy(<<0x45>>, 32)
    install = local_route_install(route_id, route_secret)
    :ok = Coordinator.install_route(install)

    packet =
      build_exit_packet(
        install,
        8,
        build_http_get_request(closed_port, "/failure")
      )

    :ok = Coordinator.handle_chunk(packet)

    assert_receive {
                     :telemetry_event,
                     [:saffron_server, :exit, :request_failure],
                     %{count: 1},
                     %{reason: 502}
                   },
                   1_000

    assert_wait(fn ->
      match?(%{inflight: %{^route_id => count}} when count >= 1, Coordinator.status())
    end)
  end

  defp local_route_install(route_id, route_secret) do
    node_id_ref = Config.current().mesh.opts.node_id_ref

    %RouteInstall{
      route_id: route_id,
      owner_id_ref: node_id_ref,
      forwarder_id_ref: nil,
      exit_id_ref: node_id_ref,
      hop_count: 2,
      route_secret: route_secret
    }
  end

  defp build_exit_packet(%RouteInstall{} = install, fragment_id, request_bytes) do
    payload =
      InternalPayload.encode(%InternalPayload.Data{stream_id: 7, payload_bytes: request_bytes})

    chunk = %MeshChunk{
      header: %MeshChunk.Header{
        mesh_version: 1,
        mesh_flags: 0x00,
        route_id: install.route_id,
        mesh_sequence: 1,
        hop_index: install.hop_count - 1,
        hop_count: install.hop_count,
        mesh_body_length: 28 + byte_size(payload)
      },
      body: %MeshChunk.Body{
        owner_gateway_id_ref: install.owner_id_ref,
        exit_gateway_id_ref: install.exit_id_ref,
        client_session_ref: fragment_id,
        mesh_fragment_id: fragment_id,
        mesh_fragment_offset: 0,
        mesh_fragment_length: byte_size(request_bytes),
        payload_bytes: payload
      }
    }

    key = Crypto.mesh_hop_key(install.route_secret, install.hop_count - 1)
    nonce = Crypto.mesh_hop_nonce(install.route_secret, install.hop_count - 1, 1)
    {:ok, packet} = MeshChunk.encrypt(chunk, key, nonce)
    packet
  end

  defp build_http_get_request(port, path) do
    [
      "GET http://127.0.0.1:",
      Integer.to_string(port),
      path,
      " HTTP/1.1\r\n",
      "user-agent: saffron-exit-test\r\n",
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
      :ok
    else
      Process.sleep(25)
      assert_wait(fun, attempts - 1)
    end
  end
end
