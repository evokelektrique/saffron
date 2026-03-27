defmodule SaffronServer.Mesh.ForwarderStore do
  @moduledoc """
  Bounded forwarder-local mesh state and duplicate suppression.

  The forwarder store validates route installs, suppresses duplicate mesh
  sequences, and forwards accepted chunks toward the exit. It does not own
  client session state, authentication policy, or route selection.
  """

  use GenServer

  alias SaffronServer.Config.Service
  alias SaffronServer.Core.{Crypto, MeshChunk, ReplayWindow}
  alias SaffronServer.Mesh.{Coordinator, RouteContext, RouteInstall}

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec install_route(RouteInstall.t()) :: :ok
  def install_route(%RouteInstall{} = install) do
    GenServer.call(__MODULE__, {:install_route, install})
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @spec handle_chunk(binary()) :: :ok
  def handle_chunk(packet) when is_binary(packet) do
    GenServer.cast(__MODULE__, {:chunk, packet})
  end

  @spec handle_ack(:forward | :reverse, MeshChunk.Acknowledgement.t()) :: :ok
  def handle_ack(direction, acknowledgement) do
    GenServer.cast(__MODULE__, {:ack, direction, acknowledgement})
  end

  @impl true
  def init(%Service{} = service) do
    {:ok,
     %{
       duplicate_window_size: Map.get(service.opts, :duplicate_window_size, 256),
       routes: %{},
       windows: %{}
     }}
  end

  @impl true
  def handle_call({:install_route, %RouteInstall{} = install}, _from, state) do
    route = %RouteContext{
      route_id: install.route_id,
      session_ref: 0,
      owner_id_ref: install.owner_id_ref,
      forwarder_id_ref: install.forwarder_id_ref,
      exit_id_ref: install.exit_id_ref,
      hop_count: install.hop_count,
      route_secret: install.route_secret,
      created_at_ms: System.monotonic_time(:millisecond),
      fallback?: false
    }

    {:reply, :ok, %{state | routes: Map.put(state.routes, install.route_id, route)}}
  end

  def handle_call(:status, _from, state) do
    {:reply, %{routes: map_size(state.routes), windows: map_size(state.windows)}, state}
  end

  @impl true
  def handle_cast({:chunk, packet}, state) do
    {:noreply, forward_chunk(state, packet)}
  end

  def handle_cast(
        {:ack, direction, %MeshChunk.Acknowledgement{acked_route_id: route_id} = acknowledgement},
        state
      ) do
    case Map.get(state.routes, route_id) do
      nil ->
        {:noreply, state}

      route ->
        target =
          case direction do
            :forward -> route.owner_id_ref
            :reverse -> route.exit_id_ref
          end

        :ok =
          Coordinator.send_mesh_ack(
            target,
            direction,
            acknowledgement,
            target == Coordinator.local_node_id_ref()
          )

        {:noreply, state}
    end
  end

  defp forward_chunk(state, packet) do
    with {:ok, header, _rest} <- MeshChunk.decode_header(packet),
         %RouteContext{} = route <- Map.get(state.routes, header.route_id),
         expected_hop_index <- 1,
         true <- MeshChunk.valid_for_hop?(header, expected_hop_index),
         direction <- mesh_direction(header.mesh_flags),
         {:ok, window} <- accept_window(state, route.route_id, direction, header.mesh_sequence),
         key <- Crypto.mesh_hop_key(route.route_secret, header.hop_index),
         nonce <-
           Crypto.mesh_hop_nonce(route.route_secret, header.hop_index, header.mesh_sequence),
         {:ok, %MeshChunk{} = chunk} <- MeshChunk.decrypt(packet, key, nonce) do
      state = put_window(state, route.route_id, direction, window)

      next_hop_index =
        case direction do
          :forward -> header.hop_index + 1
          :reverse -> header.hop_index - 1
        end

      target =
        case direction do
          :forward -> route.exit_id_ref
          :reverse -> route.owner_id_ref
        end

      forwarded =
        %MeshChunk{
          header: %{chunk.header | hop_index: next_hop_index},
          body: chunk.body
        }

      key = Crypto.mesh_hop_key(route.route_secret, next_hop_index)
      nonce = Crypto.mesh_hop_nonce(route.route_secret, next_hop_index, header.mesh_sequence)
      {:ok, forwarded_packet} = MeshChunk.encrypt(forwarded, key, nonce)

      case Coordinator.send_mesh_chunk(
             target,
             forwarded_packet,
             target == Coordinator.local_node_id_ref()
           ) do
        :ok ->
          state

        {:error, :unknown_peer} ->
          signal =
            congestion_signal(
              route.route_id,
              route.forwarder_id_ref || Coordinator.local_node_id_ref(),
              3
            )

          :ok =
            Coordinator.send_congestion(
              route.owner_id_ref,
              signal,
              route.owner_id_ref == Coordinator.local_node_id_ref()
            )

          state
      end
    else
      _ -> state
    end
  end

  defp congestion_signal(route_id, forwarder_id_ref, pressure_class) do
    %MeshChunk.CongestionSignal{
      route_id: route_id,
      forwarder_id_ref: forwarder_id_ref,
      queue_pressure_class: pressure_class,
      drop_pressure_class: pressure_class,
      latency_pressure_class: 1,
      signal_flags: 0
    }
  end

  defp accept_window(state, route_id, direction, mesh_sequence) do
    window =
      get_in(state.windows, [{route_id, direction}]) ||
        ReplayWindow.new(state.duplicate_window_size)

    ReplayWindow.accept(window, mesh_sequence)
  end

  defp put_window(state, route_id, direction, window) do
    %{state | windows: Map.put(state.windows, {route_id, direction}, window)}
  end

  defp mesh_direction(flags) when Bitwise.band(flags, 0x01) == 0x01, do: :reverse
  defp mesh_direction(_flags), do: :forward
end
