defmodule SaffronServer.Application do
  @moduledoc false

  use Application

  alias SaffronServer.Config

  @impl true
  def start(_type, _args) do
    runtime_config = Config.load!()

    children =
      [
        {Config.Provider, runtime_config},
        SaffronServer.Metrics,
        SaffronServer.SystemTables
      ] ++
        optional_child(
          runtime_config.cluster.enabled,
          {SaffronServer.Cluster, runtime_config.cluster}
        ) ++
        optional_child(
          runtime_config.gateway.enabled,
          {SaffronServer.Gateway.Supervisor, runtime_config.gateway}
        ) ++
        optional_child(
          runtime_config.mesh.enabled,
          {SaffronServer.Mesh.Supervisor, runtime_config.mesh}
        ) ++
        optional_child(
          runtime_config.exit.enabled,
          {SaffronServer.Exit.Supervisor, runtime_config.exit}
        ) ++
        optional_child(
          runtime_config.simulation.enabled,
          {SaffronServer.Sim.Supervisor, runtime_config.simulation}
        ) ++
        [{SaffronServer.OperatorReporter, runtime_config}]

    Supervisor.start_link(children,
      strategy: :one_for_one,
      name: SaffronServer.Supervisor
    )
  end

  defp optional_child(true, child), do: [child]
  defp optional_child(false, _child), do: []
end
