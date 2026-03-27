defmodule SaffronServer.Mesh.Transport do
  @moduledoc """
  Internal mesh transport boundary.

  The mesh runtime exchanges typed transport messages through this module while
  the concrete framed TCP codec remains an implementation detail.
  """

  alias SaffronServer.Core.MeshChunk
  alias SaffronServer.Mesh.RouteInstall

  @type message ::
          {:hello,
           %{
             node_id_ref: non_neg_integer(),
             role: atom(),
             topology_generation: String.t(),
             identity_generation: String.t(),
             identity_key_id: String.t()
           }}
          | {:route_install, RouteInstall.t()}
          | {:mesh_chunk, binary()}
          | {:mesh_ack,
             %{direction: :forward | :reverse, acknowledgement: MeshChunk.Acknowledgement.t()}}
          | {:congestion_signal, MeshChunk.CongestionSignal.t()}

  @type socket_ref :: {:gen_tcp, port()} | {:mesh_secure, pid()} | {:thousand_island, term()}

  @callback encode(message()) :: binary()
  @callback decode_many(binary()) :: {[message()], binary()}
  @callback send(socket_ref(), message()) :: :ok | {:error, term()}

  @default_impl SaffronServer.Mesh.Transport.FramedTcp

  @spec hello(non_neg_integer(), atom(), String.t(), String.t(), String.t()) :: message()
  def hello(node_id_ref, role, topology_generation, identity_generation, identity_key_id) do
    {:hello,
     %{
       node_id_ref: node_id_ref,
       role: role,
       topology_generation: topology_generation,
       identity_generation: identity_generation,
       identity_key_id: identity_key_id
     }}
  end

  @spec route_install(RouteInstall.t()) :: message()
  def route_install(%RouteInstall{} = install), do: {:route_install, install}

  @spec mesh_chunk(binary()) :: message()
  def mesh_chunk(packet) when is_binary(packet), do: {:mesh_chunk, packet}

  @spec mesh_ack(:forward | :reverse, MeshChunk.Acknowledgement.t()) :: message()
  def mesh_ack(direction, %MeshChunk.Acknowledgement{} = acknowledgement) do
    {:mesh_ack, %{direction: direction, acknowledgement: acknowledgement}}
  end

  @spec congestion_signal(MeshChunk.CongestionSignal.t()) :: message()
  def congestion_signal(%MeshChunk.CongestionSignal{} = signal) do
    {:congestion_signal, signal}
  end

  @spec encode(message(), keyword()) :: binary()
  def encode(message, opts \\ []) do
    impl(opts).encode(message)
  end

  @spec decode_many(binary(), keyword()) :: {[message()], binary()}
  def decode_many(buffer, opts \\ []) when is_binary(buffer) do
    impl(opts).decode_many(buffer)
  end

  @spec receive_data(binary(), binary(), keyword()) :: {[message()], binary()}
  def receive_data(buffer, data, opts \\ []) when is_binary(buffer) and is_binary(data) do
    decode_many(buffer <> data, opts)
  end

  @spec send(socket_ref(), message(), keyword()) :: :ok | {:error, term()}
  def send(socket_ref, message, opts \\ []) do
    impl(opts).send(socket_ref, message)
  end

  @spec send_hello(
          socket_ref(),
          non_neg_integer(),
          atom(),
          String.t(),
          String.t(),
          String.t(),
          keyword()
        ) ::
          :ok | {:error, term()}
  def send_hello(
        socket_ref,
        node_id_ref,
        role,
        topology_generation,
        identity_generation,
        identity_key_id,
        opts \\ []
      ) do
    send(
      socket_ref,
      hello(node_id_ref, role, topology_generation, identity_generation, identity_key_id),
      opts
    )
  end

  defp impl(opts) do
    Keyword.get(opts, :impl, @default_impl)
  end
end
