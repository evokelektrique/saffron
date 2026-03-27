defmodule SaffronServer.Gateway.Supervisor do
  @moduledoc """
  Owner-gateway supervisor for DNS ingress, pending-auth, and active sessions.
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
      {SaffronServer.Gateway.CarrierAssembly, service},
      {SaffronServer.Gateway.Selection, service},
      {SaffronServer.Gateway.PendingAuthStore, service},
      SaffronServer.Gateway.SessionSupervisor,
      {SaffronServer.Gateway.Coordinator, service},
      {SaffronServer.Gateway.DnsListener, service}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
