defmodule SaffronServer.Mesh.Supervisor do
  @moduledoc """
  Mesh supervisor for internal transport, route management, and forwarder flow.
  """

  use Supervisor

  alias SaffronServer.Config.Service
  alias SaffronServer.Mesh.Peer

  @spec start_link(Service.t()) :: Supervisor.on_start()
  def start_link(%Service{} = service) do
    Supervisor.start_link(__MODULE__, service, name: __MODULE__)
  end

  @impl true
  def init(%Service{enabled: false}) do
    Supervisor.init([], strategy: :one_for_one)
  end

  def init(%Service{} = service) do
    local_node_id_ref = Map.get(service.opts, :node_id_ref, 0x11)

    children =
      [
        {SaffronServer.Mesh.ForwarderStore, service},
        {SaffronServer.Mesh.RouteManager, service},
        {SaffronServer.Mesh.Coordinator, service},
        {DynamicSupervisor,
         strategy: :one_for_one, name: SaffronServer.Mesh.ConnectionSupervisor},
        {SaffronServer.Mesh.Listener, service}
      ] ++
        outbound_connectors(service, local_node_id_ref)

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp outbound_connectors(%Service{} = service, local_node_id_ref) do
    service.opts
    |> Map.get(:peers, [])
    |> Enum.map(fn peer ->
      %Peer{
        node_id_ref: peer.node_id_ref,
        role: peer.role,
        host: peer.host,
        port: peer.port,
        admission: peer.admission,
        topology_generation: peer.topology_generation,
        accepted_identity_keys: peer.accepted_identity_keys
      }
    end)
    |> Enum.filter(&(&1.node_id_ref > local_node_id_ref and &1.admission == :admitted))
    |> Enum.map(fn peer -> {SaffronServer.Mesh.PeerConnection, {peer, service}} end)
  end
end
