defmodule SaffronServer.Mesh.Transport.FramedTcp do
  @moduledoc false

  @behaviour SaffronServer.Mesh.Transport

  alias SaffronServer.Mesh.Frame
  alias SaffronServer.Mesh.Transport

  @impl Transport
  def encode(
        {:hello,
         %{
           node_id_ref: node_id_ref,
           role: role,
           topology_generation: topology_generation,
           identity_generation: identity_generation,
           identity_key_id: identity_key_id
         }}
      ) do
    Frame.encode_hello(
      node_id_ref,
      role,
      topology_generation,
      identity_generation,
      identity_key_id
    )
  end

  def encode({:route_install, install}) do
    Frame.encode_route_install(install)
  end

  def encode({:mesh_chunk, packet}) do
    Frame.encode_mesh_chunk(packet)
  end

  def encode({:mesh_ack, %{direction: direction, acknowledgement: acknowledgement}}) do
    Frame.encode_mesh_ack(direction, acknowledgement)
  end

  def encode({:congestion_signal, signal}) do
    Frame.encode_congestion_signal(signal)
  end

  @impl Transport
  def decode_many(buffer) do
    Frame.decode_many(buffer)
  end

  @impl Transport
  def send({:gen_tcp, socket}, message) do
    :gen_tcp.send(socket, encode(message))
  end

  def send({:mesh_secure, socket}, message) do
    SaffronServer.Mesh.SecureSocket.send(socket, encode(message))
  end

  def send({:thousand_island, socket}, message) do
    ThousandIsland.Socket.send(socket, encode(message))
  end
end
