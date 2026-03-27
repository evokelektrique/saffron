defmodule SaffronServer.OperatorReporter do
  @moduledoc """
  Emits bounded operator-facing deployment and ingress summary logs.

  Startup output includes the active bootstrap URI for client import and the
  current DNS listener contract. Periodic updates report only coarse ingress and
  health aggregates; they never log raw payload bytes, client addresses, or
  session identifiers.
  """

  use GenServer

  require Logger

  alias SaffronServer.Config.Runtime

  @default_report_interval_ms 30_000

  @spec start_link(Runtime.t(), keyword()) :: GenServer.on_start()
  def start_link(%Runtime{} = runtime, opts \\ []) do
    GenServer.start_link(__MODULE__, runtime, Keyword.put_new(opts, :name, __MODULE__))
  end

  @spec report_startup() :: :ok
  def report_startup do
    GenServer.call(__MODULE__, :report_startup)
  end

  @spec report_now() :: :ok
  def report_now do
    GenServer.call(__MODULE__, :report_now)
  end

  @impl true
  def init(%Runtime{} = runtime) do
    state = %{
      posture: runtime.posture,
      interval_ms: @default_report_interval_ms,
      last_snapshot: nil
    }

    send(self(), :report_startup)
    {:ok, schedule_report(state)}
  end

  @impl true
  def handle_call(:report_startup, _from, state) do
    snapshot = snapshot()
    log_startup(snapshot)
    {:reply, :ok, %{state | last_snapshot: snapshot}}
  end

  def handle_call(:report_now, _from, state) do
    snapshot = snapshot()
    log_ingress(snapshot)
    {:reply, :ok, %{state | last_snapshot: snapshot}}
  end

  @impl true
  def handle_info(:report_startup, state) do
    snapshot = snapshot()
    log_startup(snapshot)
    {:noreply, %{state | last_snapshot: snapshot}}
  end

  def handle_info(:report_interval, state) do
    snapshot = snapshot()

    if should_log_update?(state.last_snapshot, snapshot) do
      log_ingress(snapshot)
    end

    {:noreply, state |> Map.put(:last_snapshot, snapshot) |> schedule_report()}
  end

  defp schedule_report(state) do
    Process.send_after(self(), :report_interval, state.interval_ms)
    state
  end

  defp snapshot do
    runtime = SaffronServer.runtime_status()
    health = SaffronServer.health_status()
    gateway = Map.get(runtime, :gateway, %{})
    listener = Map.get(gateway, :listener, %{})
    admission = Map.get(listener, :ingress_admission, %{})

    %{
      posture: runtime.posture,
      gateway_enabled: Map.get(gateway, :enabled, false),
      gateway_phase: Map.get(gateway, :phase),
      bootstrap_state: get_in(runtime, [:bootstrap, :bootstrap_state]),
      bootstrap_record_id: get_in(runtime, [:bootstrap, :bootstrap_record_id]),
      bootstrap_uri: get_in(runtime, [:bootstrap, :bootstrap_uri]),
      readiness: health.readiness,
      readiness_reason: runtime.readiness_reason,
      alert_state: health.alert_state,
      alert_classes: health.alert_classes,
      protocol: Map.get(listener, :protocol),
      ingress_adapter: Map.get(listener, :ingress_adapter),
      bind_ip: Map.get(listener, :bind_ip),
      port: Map.get(listener, :port),
      zone: Map.get(listener, :zone),
      fronting_mode: Map.get(listener, :fronting_mode),
      fronting_public_udp_port: Map.get(listener, :fronting_public_udp_port),
      fronting_tcp_capable: Map.get(listener, :fronting_tcp_capable, false),
      total_requests: Map.get(admission, :total_requests, 0),
      active_sources: Map.get(admission, :active_sources, 0),
      dampened_sources: Map.get(admission, :dampened_sources, 0),
      denied: Map.get(admission, :denied, %{}),
      dns_exchange_success_ratio: get_in(health, [:slo_rollups, :dns_exchange_success_ratio])
    }
  end

  defp should_log_update?(nil, _snapshot), do: true

  defp should_log_update?(previous, current) do
    current.total_requests != previous.total_requests or
      denied_total(current.denied) != denied_total(previous.denied) or
      current.readiness != previous.readiness or
      current.alert_state != previous.alert_state or
      current.bootstrap_state != previous.bootstrap_state or
      current.bootstrap_record_id != previous.bootstrap_record_id
  end

  defp log_startup(snapshot) do
    log(snapshot, [
      "Saffron deployment",
      "posture=#{snapshot.posture}",
      "gateway_phase=#{snapshot.gateway_phase}",
      "bootstrap_state=#{snapshot.bootstrap_state}",
      "bootstrap_record_id=#{snapshot.bootstrap_record_id}",
      "ingress_adapter=#{inspect(snapshot.ingress_adapter)}",
      "dns_bind=#{format_bind(snapshot)}",
      "zone=#{snapshot.zone}",
      "fronting_mode=#{snapshot.fronting_mode}",
      "fronting_public_udp_port=#{inspect(snapshot.fronting_public_udp_port)}",
      "fronting_tcp_capable=#{snapshot.fronting_tcp_capable}",
      "client_config_uri=#{snapshot.bootstrap_uri}"
    ])
  end

  defp log_ingress(snapshot) do
    log(snapshot, [
      "Saffron DNS ingress",
      "readiness=#{snapshot.readiness}",
      "readiness_reason=#{inspect(snapshot.readiness_reason)}",
      "alert_state=#{snapshot.alert_state}",
      "alert_classes=#{inspect(snapshot.alert_classes)}",
      "ingress_adapter=#{inspect(snapshot.ingress_adapter)}",
      "protocol=#{snapshot.protocol}",
      "bind=#{format_bind(snapshot)}",
      "zone=#{snapshot.zone}",
      "total_requests=#{snapshot.total_requests}",
      "active_sources=#{snapshot.active_sources}",
      "dampened_sources=#{snapshot.dampened_sources}",
      "denied_total=#{denied_total(snapshot.denied)}",
      "denied_breakdown=#{inspect(snapshot.denied)}",
      "dns_exchange_success_ratio=#{inspect(snapshot.dns_exchange_success_ratio)}"
    ])
  end

  defp log(snapshot, parts) do
    message = Enum.join(parts, " ")

    if snapshot.readiness == :ready and snapshot.alert_state == :healthy do
      Logger.info(message)
    else
      Logger.warning(message)
    end
  end

  defp format_bind(%{bind_ip: bind_ip, port: port})
       when is_tuple(bind_ip) and is_integer(port) do
    "#{:inet.ntoa(bind_ip)}:#{port}"
  end

  defp format_bind(_snapshot), do: "not-bound"

  defp denied_total(denied) when is_map(denied) do
    denied
    |> Map.values()
    |> Enum.sum()
  end
end
