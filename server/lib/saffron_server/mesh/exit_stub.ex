defmodule SaffronServer.Mesh.ExitStub do
  @moduledoc false

  def install_route(install), do: SaffronServer.Exit.Coordinator.install_route(install)
  def status, do: SaffronServer.Exit.Coordinator.status()
  def handle_chunk(packet), do: SaffronServer.Exit.Coordinator.handle_chunk(packet)

  def handle_ack(direction, acknowledgement) do
    SaffronServer.Exit.Coordinator.handle_ack(direction, acknowledgement)
  end
end
