defmodule SaffronServer.Gateway.TestIngressAdapter do
  @moduledoc false

  @behaviour SaffronServer.Gateway.IngressAdapter

  alias SaffronServer.Config.Service
  alias SaffronServer.Gateway.RequestContext

  @impl true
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

  @impl true
  def status_fields(%{service: %Service{} = service}) do
    status_fields(service)
  end

  def status_fields(%Service{} = service) do
    send(self_pid(service), {:adapter_status_fields, marker(service)})

    %{
      ingress_adapter: __MODULE__,
      zone: "adapter.test",
      fronting_mode: :adapter_fronted,
      fronting_public_udp_port: 5353,
      fronting_tcp_capable: true
    }
  end

  @impl true
  def decode_packet(packet, %Service{} = service) do
    send(self_pid(service), {:adapter_decode_packet, packet, marker(service)})

    {:ok,
     %RequestContext{
       dns_id: 901,
       rd: true,
       domain: ~c"adapter.test",
       query: :inet_dns.make_dns_query(domain: ~c"adapter.test", type: :txt, class: :in),
       payload: Map.fetch!(service.opts, :adapter_payload)
     }}
  end

  @impl true
  def encode_response(%RequestContext{} = request, decision, %Service{} = service) do
    send(self_pid(service), {:adapter_encode_response, request.dns_id, decision, marker(service)})

    response_payload = Map.get(service.opts, :adapter_response_payload, "adapter-response")

    header =
      :inet_dns.make_header(
        id: request.dns_id,
        qr: true,
        aa: true,
        rd: request.rd,
        ra: false
      )

    anlist = [
      :inet_dns.make_rr(
        domain: request.domain,
        type: :txt,
        class: :in,
        ttl: 0,
        data: [to_charlist(response_payload)]
      )
    ]

    :inet_dns.make_msg(header: header, qdlist: [request.query], anlist: anlist)
    |> :inet_dns.encode()
  end

  defp self_pid(%Service{} = service), do: Map.fetch!(service.opts, :adapter_test_pid)
  defp marker(%Service{} = service), do: Map.fetch!(service.opts, :adapter_marker)
end

defmodule SaffronServer.Gateway.DnsListenerTest do
  use ExUnit.Case, async: false
  @moduletag :unit

  alias SaffronServer.Gateway.DnsListener

  test "listener delegates packet handling and status fields through the configured ingress adapter" do
    marker = System.unique_integer([:positive])
    packet = <<1, 2, 3, 4>>
    test_pid = self()
    original_state = :sys.get_state(DnsListener)
    metrics_store = SaffronServer.Metrics.Store
    original_metrics_state = :sys.get_state(metrics_store)

    :sys.replace_state(DnsListener, fn state ->
      current_service = Map.fetch!(state, :service)

      service = %{
        current_service
        | opts:
            current_service.opts
            |> Map.put(:ingress_adapter, SaffronServer.Gateway.TestIngressAdapter)
            |> Map.put(:adapter_test_pid, test_pid)
            |> Map.put(:adapter_marker, marker)
            |> Map.put(:adapter_payload, <<0, 1, 2, 3>>)
            |> Map.put(:adapter_response_payload, "stubbed")
      }

      %{state | adapter: SaffronServer.Gateway.TestIngressAdapter, service: service}
    end)

    on_exit(fn ->
      :sys.replace_state(DnsListener, fn _state -> original_state end)
      :sys.replace_state(metrics_store, fn _state -> original_metrics_state end)
    end)

    assert %{
             ingress_adapter: SaffronServer.Gateway.TestIngressAdapter,
             zone: "adapter.test",
             fronting_mode: :adapter_fronted,
             fronting_public_udp_port: 5353,
             fronting_tcp_capable: true
           } = DnsListener.status()

    assert_receive {:adapter_status_fields, ^marker}

    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    :ok = :gen_udp.send(socket, {127, 0, 0, 1}, DnsListener.port(), packet)

    assert {:ok, {_ip, _port, response_packet}} = :gen_udp.recv(socket, 0, 1_000)
    assert_receive {:adapter_decode_packet, ^packet, ^marker}
    assert_receive {:adapter_encode_response, 901, :empty, ^marker}

    assert {:ok, {:dns_rec, _header, _queries, answers, _authority, _additional}} =
             :inet_dns.decode(response_packet)

    assert [{:dns_rr, _domain, :txt, :in, _cnt, _ttl, data, _tm, _bm, _func}] = answers
    assert IO.iodata_to_binary(data) == "stubbed"
  end
end
