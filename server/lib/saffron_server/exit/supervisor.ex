defmodule SaffronServer.Exit.Supervisor do
  @moduledoc """
  Foundation supervisor for exit services.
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
      {Task.Supervisor, name: SaffronServer.Exit.TaskSupervisor},
      {SaffronServer.Exit.Coordinator, service}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
