defmodule SaffronServer.OperatorReporterTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias SaffronServer.Config
  alias SaffronServer.Gateway.DnsListener
  alias SaffronServer.OperatorReporter

  require Logger

  setup do
    original_listener_state = :sys.get_state(DnsListener)

    :sys.replace_state(DnsListener, fn state ->
      admission = Map.fetch!(state, :admission)

      %{
        state
        | admission:
            admission
            |> Map.put(:sources, %{})
            |> Map.put(:denied, %{malformed_input: 0, source_dampened: 0, global_overload: 0})
            |> Map.put(:total_requests, 0)
            |> Map.put(:dampened_sources, 0)
      }
    end)

    original_logger_level = Application.get_env(:logger, :level, :warning)
    Logger.configure(level: :info)

    on_exit(fn ->
      :sys.replace_state(DnsListener, fn _state -> original_listener_state end)
      Logger.configure(level: original_logger_level)
    end)

    :ok
  end

  test "startup report logs bootstrap uri and dns listener contract" do
    log =
      capture_log(fn ->
        assert :ok == OperatorReporter.report_startup()
      end)

    assert log =~ "Saffron deployment"
    assert log =~ "client_config_uri=saffron://"
    assert log =~ "ingress_adapter=SaffronServer.Gateway.DnsAdapter"
    assert log =~ "zone=saffron.test"
    assert log =~ "fronting_mode=direct_udp"
  end

  test "ingress report logs bounded request counters after dns traffic" do
    {:ok, socket} = :gen_udp.open(0, [:binary, active: false])
    on_exit(fn -> :gen_udp.close(socket) end)

    packet = query_packet(Config.current().gateway.opts.zone, 700, <<1, 2, 3>>)

    assert :ok == :gen_udp.send(socket, {127, 0, 0, 1}, DnsListener.port(), packet)
    assert {:ok, {_ip, _port, _response_packet}} = :gen_udp.recv(socket, 0, 1_000)

    log =
      capture_log(fn ->
        assert :ok == OperatorReporter.report_now()
      end)

    assert log =~ "Saffron DNS ingress"
    assert log =~ "ingress_adapter=SaffronServer.Gateway.DnsAdapter"
    assert log =~ "zone=saffron.test"
    assert log =~ "total_requests=1"
    assert log =~ "denied_total=0"
  end

  defp query_packet(zone, dns_id, payload) do
    encoded = Base.hex_encode32(payload, case: :lower, padding: false)
    domain = "#{encoded}.#{zone}" |> String.to_charlist()
    header = :inet_dns.make_header(id: dns_id, qr: false, rd: true)
    query = :inet_dns.make_dns_query(domain: domain, type: :txt, class: :in)

    :inet_dns.make_msg(header: header, qdlist: [query])
    |> :inet_dns.encode()
  end
end
