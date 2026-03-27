defmodule SaffronServer.Mesh.Frame do
  @moduledoc """
  Framed TCP codec for the current mesh transport implementation.

  This remains an internal transport helper. Mesh protocol code should prefer
  `SaffronServer.Mesh.Transport` unless it is implementing the framed TCP
  transport itself.
  """

  alias SaffronServer.Core.MeshChunk
  alias SaffronServer.Mesh.RouteInstall

  @hello 1
  @route_install 2
  @mesh_chunk 3
  @mesh_ack 4
  @congestion_signal 5

  @type decoded ::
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

  @spec encode_hello(non_neg_integer(), atom(), String.t(), String.t(), String.t()) :: binary()
  def encode_hello(
        node_id_ref,
        role,
        topology_generation,
        identity_generation,
        identity_key_id
      ) do
    encode_frame(
      @hello,
      <<node_id_ref::32, role_code(role)::8, byte_size(topology_generation)::8,
        topology_generation::binary, byte_size(identity_generation)::8,
        identity_generation::binary, byte_size(identity_key_id)::8, identity_key_id::binary>>
    )
  end

  @spec encode_route_install(RouteInstall.t()) :: binary()
  def encode_route_install(%RouteInstall{} = install) do
    forwarder_id_ref = install.forwarder_id_ref || 0

    encode_frame(
      @route_install,
      <<install.route_id::64, install.owner_id_ref::32, forwarder_id_ref::32,
        install.exit_id_ref::32, install.hop_count::8, install.route_secret::binary-size(32)>>
    )
  end

  @spec encode_mesh_chunk(binary()) :: binary()
  def encode_mesh_chunk(packet), do: encode_frame(@mesh_chunk, packet)

  @spec encode_mesh_ack(:forward | :reverse, MeshChunk.Acknowledgement.t()) :: binary()
  def encode_mesh_ack(direction, %MeshChunk.Acknowledgement{} = acknowledgement) do
    {:ok, body} = MeshChunk.encode_acknowledgement(acknowledgement)
    encode_frame(@mesh_ack, <<direction_code(direction)::8, body::binary>>)
  end

  @spec encode_congestion_signal(MeshChunk.CongestionSignal.t()) :: binary()
  def encode_congestion_signal(%MeshChunk.CongestionSignal{} = signal) do
    {:ok, body} = MeshChunk.encode_congestion_signal(signal)
    encode_frame(@congestion_signal, body)
  end

  @spec decode_many(binary()) :: {[decoded()], binary()}
  def decode_many(buffer) when is_binary(buffer) do
    do_decode_many(buffer, [])
  end

  defp do_decode_many(<<type::8, length::32, body::binary-size(length), rest::binary>>, acc) do
    case decode_frame(type, body) do
      {:ok, frame} ->
        do_decode_many(rest, [frame | acc])

      {:error, _reason} ->
        {Enum.reverse(acc), <<type::8, length::32, body::binary, rest::binary>>}
    end
  end

  defp do_decode_many(rest, acc), do: {Enum.reverse(acc), rest}

  defp decode_frame(
         @hello,
         <<node_id_ref::32, role_code::8, topology_length::8, rest::binary>>
       ) do
    with <<topology_generation::binary-size(topology_length), identity_length::8, rest::binary>> <-
           rest,
         <<identity_generation::binary-size(identity_length), key_id_length::8, rest::binary>> <-
           rest,
         <<identity_key_id::binary-size(key_id_length)>> <- rest do
      {:ok,
       {:hello,
        %{
          node_id_ref: node_id_ref,
          role: decode_role_code(role_code),
          topology_generation: topology_generation,
          identity_generation: identity_generation,
          identity_key_id: identity_key_id
        }}}
    else
      _ -> {:error, :invalid_hello}
    end
  end

  defp decode_frame(
         @route_install,
         <<route_id::64, owner_id_ref::32, forwarder_id_ref::32, exit_id_ref::32, hop_count::8,
           route_secret::binary-size(32)>>
       ) do
    {:ok,
     {:route_install,
      %RouteInstall{
        route_id: route_id,
        owner_id_ref: owner_id_ref,
        forwarder_id_ref: if(forwarder_id_ref == 0, do: nil, else: forwarder_id_ref),
        exit_id_ref: exit_id_ref,
        hop_count: hop_count,
        route_secret: route_secret
      }}}
  end

  defp decode_frame(@mesh_chunk, packet) do
    {:ok, {:mesh_chunk, packet}}
  end

  defp decode_frame(@mesh_ack, <<direction_code::8, body::binary>>) do
    with {:ok, acknowledgement} <- MeshChunk.decode_acknowledgement(body) do
      {:ok,
       {:mesh_ack,
        %{direction: decode_direction_code(direction_code), acknowledgement: acknowledgement}}}
    end
  end

  defp decode_frame(@congestion_signal, body) do
    with {:ok, signal} <- MeshChunk.decode_congestion_signal(body) do
      {:ok, {:congestion_signal, signal}}
    end
  end

  defp decode_frame(_type, _body), do: {:error, :unknown_frame}

  defp encode_frame(type, body), do: <<type::8, byte_size(body)::32, body::binary>>

  defp role_code(:owner), do: 1
  defp role_code(:forwarder), do: 2
  defp role_code(:exit), do: 3
  defp role_code(:owner_exit), do: 4

  defp decode_role_code(1), do: :owner
  defp decode_role_code(2), do: :forwarder
  defp decode_role_code(3), do: :exit
  defp decode_role_code(4), do: :owner_exit
  defp decode_role_code(_), do: :unknown

  defp direction_code(:forward), do: 0
  defp direction_code(:reverse), do: 1

  defp decode_direction_code(0), do: :forward
  defp decode_direction_code(1), do: :reverse
end
