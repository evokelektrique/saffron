defmodule SaffronServer.Sim.Supervisor do
  @moduledoc """
  Foundation supervisor for simulation services.
  """

  use Supervisor

  alias SaffronServer.Config.Service

  @spec start_link(Service.t()) :: Supervisor.on_start()
  def start_link(%Service{} = service) do
    Supervisor.start_link(__MODULE__, service, name: __MODULE__)
  end

  @impl true
  def init(%Service{enabled: false}) do
    Supervisor.init([], strategy: :one_for_one)
  end

  def init(%Service{} = service) do
    children = [
      {SaffronServer.Sim.Coordinator, service}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
