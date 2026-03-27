defmodule SaffronServer.Cluster do
  @moduledoc """
  Mesh-aware cluster wrapper that starts libcluster when topologies are configured.
  """

  use Supervisor

  alias SaffronServer.Config.Cluster, as: ClusterConfig

  @spec child_spec(ClusterConfig.t()) :: Supervisor.child_spec()
  def child_spec(%ClusterConfig{} = config) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [config]},
      type: :supervisor
    }
  end

  @spec start_link(ClusterConfig.t()) :: Supervisor.on_start()
  def start_link(%ClusterConfig{} = config) do
    Supervisor.start_link(__MODULE__, config, name: __MODULE__)
  end

  @impl true
  def init(%ClusterConfig{enabled: false}) do
    Supervisor.init([], strategy: :one_for_one)
  end

  def init(%ClusterConfig{enabled: true, topologies: []}) do
    if Application.get_env(:saffron_server, :posture, :production) == :production do
      raise ArgumentError, "cluster.enabled requires at least one usable topology"
    else
      Supervisor.init([], strategy: :one_for_one)
    end
  end

  def init(%ClusterConfig{enabled: true, topologies: topologies}) do
    children = [
      {Cluster.Supervisor, [topologies, [name: SaffronServer.Cluster.Supervisor]]}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
