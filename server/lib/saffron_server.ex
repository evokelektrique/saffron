defmodule SaffronServer do
  @moduledoc """
  Foundation entrypoint for the Saffron server OTP application.

  The foundation step exposes a stable runtime shape, typed configuration,
  subsystem supervisors, protocol, transport, and a deterministic simulation
  harness for server-side scenario work.
  """

  alias SaffronServer.Config

  @spec config() :: Config.Runtime.t()
  def config do
    Config.current()
  end

  @spec bootstrap_uri() :: String.t()
  def bootstrap_uri do
    config()
    |> Map.fetch!(:bootstrap)
    |> SaffronServer.Bootstrap.uri()
  end

  @spec runtime_status() :: map()
  def runtime_status do
    runtime = Config.current()
    bootstrap = bootstrap_status()

    %{
      posture: runtime.posture,
      readiness: bootstrap.readiness,
      readiness_reason: bootstrap.readiness_reason,
      compatibility: compatibility_status(),
      bootstrap: bootstrap,
      metrics: SaffronServer.Metrics.Store.status(),
      gateway: process_status(SaffronServer.Gateway.Coordinator, runtime.gateway),
      mesh: process_status(SaffronServer.Mesh.Coordinator, runtime.mesh),
      exit: process_status(SaffronServer.Exit.Coordinator, runtime.exit),
      simulation: process_status(SaffronServer.Sim.Coordinator, runtime.simulation),
      cluster: %{
        enabled: runtime.cluster.enabled,
        topology_count: length(runtime.cluster.topologies)
      }
    }
  end

  @spec health_status() :: map()
  def health_status do
    runtime = runtime_status()
    metrics = runtime.metrics

    readiness_ready? =
      runtime.readiness == :ready and
        not (runtime.gateway.enabled and runtime.gateway.phase != :owner_gateway)

    alert_classes =
      []
      |> maybe_add_alert(runtime.readiness != :ready, runtime.readiness_reason || :not_ready)
      |> maybe_add_alert(runtime.bootstrap.bootstrap_state == :stale, :bootstrap_stale)
      |> maybe_add_alert(runtime.bootstrap.bootstrap_state == :revoked, :bootstrap_revoked)
      |> maybe_add_alert(
        runtime.gateway.enabled and runtime.gateway.phase != :owner_gateway,
        :listener_unavailable
      )
      |> maybe_add_alert(
        runtime.exit.enabled and get_in(runtime, [:exit, :circuit, :state]) == :open,
        :exit_circuit_open
      )
      |> Kernel.++(Map.get(metrics, :alert_classes, []))
      |> Enum.uniq()

    %{
      liveness: if(Process.whereis(SaffronServer.Supervisor), do: :live, else: :down),
      readiness: if(readiness_ready?, do: :ready, else: :not_ready),
      alert_state: alert_state(alert_classes),
      alert_classes: alert_classes,
      slo_rollups: Map.get(metrics, :slo_rollups, %{}),
      compatibility: runtime.compatibility
    }
  end

  @spec bootstrap_status() :: map()
  def bootstrap_status do
    SaffronServer.Config.Provider.status()
    |> Map.put(:bootstrap_uri, bootstrap_uri())
  end

  @spec stage_bootstrap(keyword()) :: {:ok, map()} | {:error, atom()}
  def stage_bootstrap(opts) when is_list(opts) do
    SaffronServer.Config.Provider.stage_bootstrap(opts)
  end

  @spec activate_bootstrap(String.t()) :: {:ok, Config.Runtime.t()} | {:error, atom()}
  def activate_bootstrap(record_id) when is_binary(record_id) do
    SaffronServer.Config.Provider.activate_bootstrap(record_id)
  end

  @spec reload_bootstrap(keyword()) :: {:ok, Config.Runtime.t()} | {:error, atom()}
  def reload_bootstrap(opts) when is_list(opts) do
    SaffronServer.Config.Provider.reload_bootstrap(opts)
  end

  @spec revoke_bootstrap(keyword()) :: {:ok, map()} | {:error, atom()}
  def revoke_bootstrap(opts) when is_list(opts) do
    SaffronServer.Config.Provider.revoke_bootstrap(opts)
  end

  @spec revoke_authorization_handle(String.t(), keyword()) :: {:ok, map()} | {:error, atom()}
  def revoke_authorization_handle(handle, opts \\ [])
      when is_binary(handle) and is_list(opts) do
    SaffronServer.Config.Provider.revoke_authorization_handle(handle, opts)
  end

  defp process_status(module, service) do
    case Process.whereis(module) do
      nil -> %{enabled: service.enabled, phase: :not_running}
      _pid -> Map.put(module.status(), :enabled, service.enabled)
    end
  end

  defp compatibility_status do
    %{
      policy: :exact_v1_only,
      protocol_version: 1,
      suite_id: 1,
      envelope_version: SaffronServer.Core.Envelope.version(),
      mesh_version: 1,
      bootstrap_record_version: 1,
      operator_state_schema_version: SaffronServer.OperatorState.Store.schema_version(),
      metrics_snapshot_schema_version: SaffronServer.Metrics.Store.snapshot_schema_version(),
      incompatibility_reasons: [
        :unsupported_client_version,
        :unsupported_suite_id,
        :unsupported_envelope_version,
        :unsupported_mesh_version,
        :unsupported_operator_state_version,
        :unsupported_metrics_snapshot_version
      ]
    }
  end

  defp alert_state([]), do: :healthy

  defp alert_state(alerts) when is_list(alerts) do
    if Enum.any?(
         alerts,
         &(&1 in [
             :bootstrap_revoked,
             :listener_unavailable,
             :unsupported_operator_state_version,
             :unsupported_metrics_snapshot_version
           ])
       ),
       do: :critical,
       else: :degraded
  end

  defp maybe_add_alert(alerts, false, _alert), do: alerts
  defp maybe_add_alert(alerts, true, alert), do: alerts ++ [alert]
end
