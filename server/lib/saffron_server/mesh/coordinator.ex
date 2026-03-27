defmodule SaffronServer.Mesh.Coordinator do
  @moduledoc """
  Mesh runtime coordinator for peer enrollment, authenticated bindings, and
  inbound frame dispatch.
  """

  use GenServer

  alias SaffronServer.Config
  alias SaffronServer.Config.Service
  alias SaffronServer.Core.MeshChunk
  alias SaffronServer.Exit.Coordinator, as: ExitCoordinator
  alias SaffronServer.Mesh.{ForwarderStore, Peer, RouteInstall, RouteManager, Transport}

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec status() :: map()
  def status do
    GenServer.call(__MODULE__, :status)
  end

  @spec local_node_id_ref() :: non_neg_integer()
  def local_node_id_ref do
    GenServer.call(__MODULE__, :local_node_id_ref)
  end

  @spec local_role() :: atom()
  def local_role do
    GenServer.call(__MODULE__, :local_role)
  end

  @spec peer_status() :: %{non_neg_integer() => map()}
  def peer_status do
    GenServer.call(__MODULE__, :peer_status)
  end

  @spec connected_peer?(non_neg_integer()) :: boolean()
  def connected_peer?(node_id_ref) do
    GenServer.call(__MODULE__, {:connected_peer?, node_id_ref})
  end

  @spec register_authenticated_connection(pid(), map()) ::
          {:ok, Transport.message()} | {:error, atom()}
  def register_authenticated_connection(sender_pid, binding)
      when is_pid(sender_pid) and is_map(binding) do
    GenServer.call(__MODULE__, {:register_authenticated_connection, sender_pid, binding})
  end

  @spec note_peer_state(non_neg_integer(), atom(), atom() | nil) :: :ok
  def note_peer_state(node_id_ref, state, reason \\ nil) do
    GenServer.cast(__MODULE__, {:note_peer_state, node_id_ref, state, reason})
  end

  @spec handle_transport_message(pid(), Transport.message()) :: :ok
  def handle_transport_message(sender_pid, message) do
    GenServer.cast(__MODULE__, {:transport_message, sender_pid, message})
  end

  @spec unregister_connection(pid()) :: :ok
  def unregister_connection(sender_pid) do
    GenServer.cast(__MODULE__, {:unregister_connection, sender_pid})
  end

  @spec send_mesh_chunk(non_neg_integer(), binary(), boolean()) :: :ok | {:error, atom()}
  def send_mesh_chunk(node_id_ref, packet, local?) do
    send_transport_message(node_id_ref, Transport.mesh_chunk(packet), local?)
  end

  @spec send_mesh_ack(
          non_neg_integer(),
          :forward | :reverse,
          MeshChunk.Acknowledgement.t(),
          boolean()
        ) :: :ok | {:error, atom()}
  def send_mesh_ack(node_id_ref, direction, acknowledgement, local?) do
    send_transport_message(node_id_ref, Transport.mesh_ack(direction, acknowledgement), local?)
  end

  @spec send_route_install(non_neg_integer(), RouteInstall.t(), boolean()) ::
          :ok | {:error, atom()}
  def send_route_install(node_id_ref, %RouteInstall{} = install, local?) do
    send_transport_message(node_id_ref, Transport.route_install(install), local?)
  end

  @spec send_congestion(non_neg_integer(), MeshChunk.CongestionSignal.t(), boolean()) ::
          :ok | {:error, atom()}
  def send_congestion(node_id_ref, %MeshChunk.CongestionSignal{} = signal, local?) do
    send_transport_message(node_id_ref, Transport.congestion_signal(signal), local?)
  end

  @impl true
  def init(%Service{} = service) do
    runtime = Config.current()

    peers =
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

    {:ok,
     %{
       service: service,
       phase: :mesh_runtime,
       started_at_ms: System.monotonic_time(:millisecond),
       local_node_id_ref: Map.get(service.opts, :node_id_ref, 0x11),
       local_role: runtime.node.role,
       local_identity_key_id: Map.fetch!(service.opts, :identity_key_id),
       local_identity_generation: Map.fetch!(service.opts, :identity_generation),
       topology_generation: Map.fetch!(service.opts, :topology_generation),
       peers: Map.new(peers, fn peer -> {peer.node_id_ref, peer} end),
       peer_health: %{},
       pending_connections: %{},
       connections: %{},
       sender_to_peer: %{}
     }}
  end

  @impl true
  def handle_call(:status, _from, state) do
    {:reply,
     %{
       phase: state.phase,
       local_node_id_ref: state.local_node_id_ref,
       local_role: state.local_role,
       listen_ip: Map.get(state.service.opts, :listen_ip, {127, 0, 0, 1}),
       listen_port: Map.get(state.service.opts, :listen_port, 0),
       topology_generation: state.topology_generation,
       identity_key_id: state.local_identity_key_id,
       identity_generation: state.local_identity_generation,
       connected_peers: Map.keys(state.connections),
       peers: peer_status_reply(state)
     }, state}
  end

  def handle_call(:local_node_id_ref, _from, state), do: {:reply, state.local_node_id_ref, state}
  def handle_call(:local_role, _from, state), do: {:reply, state.local_role, state}
  def handle_call(:peer_status, _from, state), do: {:reply, peer_status_reply(state), state}

  def handle_call({:connected_peer?, node_id_ref}, _from, state) do
    {:reply, Map.has_key?(state.connections, node_id_ref), state}
  end

  def handle_call({:register_authenticated_connection, sender_pid, binding}, _from, state) do
    %{peer: %Peer{} = peer} = binding

    reply_state =
      cond do
        peer.admission != :admitted ->
          emit_peer_reject(peer, :peer_retired)

          {:error, :peer_retired,
           put_peer_health(state, peer.node_id_ref, :retired, :peer_retired)}

        peer.topology_generation != state.topology_generation ->
          emit_peer_reject(peer, :topology_generation_mismatch)

          {:error, :topology_generation_mismatch,
           put_peer_health(state, peer.node_id_ref, :degraded, :topology_generation_mismatch)}

        duplicate_bound?(state, peer.node_id_ref, sender_pid) ->
          emit_peer_reject(peer, :peer_already_bound)

          {:error, :peer_already_bound,
           put_peer_health(state, peer.node_id_ref, :degraded, :peer_already_bound)}

        true ->
          binding = Map.put(binding, :connection_state, :authenticating)

          next_state =
            state
            |> put_in([:pending_connections, sender_pid], binding)
            |> put_peer_health(peer.node_id_ref, :authenticating, nil)

          {:ok, local_hello(state), next_state}
      end

    case reply_state do
      {:ok, hello, next_state} -> {:reply, {:ok, hello}, next_state}
      {:error, reason, next_state} -> {:reply, {:error, reason}, next_state}
    end
  end

  def handle_call({:send_transport_message, _node_id_ref, message, true}, _from, state) do
    reply =
      dispatch_transport_message(
        message,
        state.local_role,
        state.local_node_id_ref,
        local_sender(state)
      )

    {:reply, reply, state}
  end

  def handle_call({:send_transport_message, node_id_ref, message, false}, _from, state) do
    reply =
      cond do
        node_id_ref == state.local_node_id_ref ->
          dispatch_transport_message(
            message,
            state.local_role,
            state.local_node_id_ref,
            local_sender(state)
          )

        true ->
          case Map.get(state.connections, node_id_ref) do
            nil ->
              {:error, :unknown_peer}

            sender_pid ->
              GenServer.cast(sender_pid, {:send_transport_message, message})
              :ok
          end
      end

    {:reply, reply, state}
  end

  @impl true
  def handle_cast({:note_peer_state, node_id_ref, connection_state, reason}, state) do
    {:noreply, put_peer_health(state, node_id_ref, connection_state, reason)}
  end

  def handle_cast({:transport_message, sender_pid, {:hello, hello}}, state) do
    {:noreply, bind_hello(sender_pid, hello, state)}
  end

  def handle_cast({:transport_message, sender_pid, message}, state) do
    case Map.get(state.sender_to_peer, sender_pid) do
      nil ->
        {:noreply, state}

      sender ->
        _ = dispatch_transport_message(message, state.local_role, state.local_node_id_ref, sender)
        {:noreply, state}
    end
  end

  def handle_cast({:unregister_connection, sender_pid}, state) do
    {:noreply, drop_connection(sender_pid, state)}
  end

  defp bind_hello(sender_pid, hello, state) do
    case Map.pop(state.pending_connections, sender_pid) do
      {nil, _pending_connections} ->
        state

      {%{peer: %Peer{} = peer} = binding, pending_connections} ->
        if valid_post_auth_hello?(binding, hello) and
             not duplicate_bound?(state, peer.node_id_ref, sender_pid) do
          emit_peer_auth_success(peer)

          state
          |> Map.put(:pending_connections, pending_connections)
          |> put_in([:connections, peer.node_id_ref], sender_pid)
          |> put_in(
            [:sender_to_peer, sender_pid],
            binding
            |> Map.put(:connection_state, :bound)
            |> Map.put(:connected_at_ms, System.monotonic_time(:millisecond))
          )
          |> put_peer_health(peer.node_id_ref, :bound, nil, %{
            bound_identity_key_id: binding.identity_key_id,
            bound_identity_generation: binding.identity_generation,
            connected_at_ms: System.monotonic_time(:millisecond)
          })
        else
          emit_peer_reject(peer, :post_auth_hello_mismatch)
          GenServer.cast(sender_pid, :disconnect)

          state
          |> Map.put(:pending_connections, pending_connections)
          |> put_peer_health(peer.node_id_ref, :degraded, :post_auth_hello_mismatch)
        end
    end
  end

  defp drop_connection(sender_pid, state) do
    case Map.pop(state.sender_to_peer, sender_pid) do
      {nil, sender_to_peer} ->
        %{
          state
          | sender_to_peer: sender_to_peer,
            pending_connections: Map.delete(state.pending_connections, sender_pid)
        }

      {%{peer: %Peer{} = peer}, sender_to_peer} ->
        now_ms = System.monotonic_time(:millisecond)

        state
        |> Map.put(:sender_to_peer, sender_to_peer)
        |> Map.put(:pending_connections, Map.delete(state.pending_connections, sender_pid))
        |> update_in([:connections], &Map.delete(&1, peer.node_id_ref))
        |> put_peer_health(peer.node_id_ref, peer_state_after_disconnect(peer), nil, %{
          disconnected_at_ms: now_ms
        })
    end
  end

  defp dispatch_mesh_chunk(packet, local_role, local_node_id_ref) do
    with {:ok, header, _rest} <- MeshChunk.decode_header(packet) do
      direction = if(Bitwise.band(header.mesh_flags, 0x01) == 0x01, do: :reverse, else: :forward)

      cond do
        local_role in [:forwarder] and header.hop_index == 1 ->
          ForwarderStore.handle_chunk(packet)

        local_role in [:exit, :owner_exit] and direction == :forward ->
          ExitCoordinator.handle_chunk(packet)

        local_role in [:owner, :owner_exit] and direction == :reverse and header.hop_index == 0 ->
          RouteManager.handle_reverse_chunk(packet)

        local_node_id_ref == 0 ->
          :ok

        true ->
          :ok
      end
    end
  end

  defp dispatch_mesh_ack(direction, acknowledgement, local_role, _local_node_id_ref) do
    cond do
      local_role in [:forwarder] ->
        ForwarderStore.handle_ack(direction, acknowledgement)

      local_role in [:owner, :owner_exit] ->
        RouteManager.handle_mesh_ack(direction, acknowledgement)

      local_role in [:exit, :owner_exit] and direction == :reverse ->
        ExitCoordinator.handle_ack(direction, acknowledgement)

      true ->
        :ok
    end
  end

  defp route_install(install, local_role, local_node_id_ref) do
    cond do
      local_role in [:forwarder] and install.forwarder_id_ref == local_node_id_ref ->
        ForwarderStore.install_route(install)

      local_role in [:exit, :owner_exit] and install.exit_id_ref == local_node_id_ref ->
        ExitCoordinator.install_route(install)

      true ->
        :ok
    end
  end

  defp send_transport_message(node_id_ref, message, local?) do
    GenServer.call(__MODULE__, {:send_transport_message, node_id_ref, message, local?})
  end

  defp dispatch_transport_message({:hello, _hello}, _local_role, _local_node_id_ref, _sender),
    do: :ok

  defp dispatch_transport_message(
         {:route_install, install},
         local_role,
         local_node_id_ref,
         sender
       ) do
    if authorized_route_install?(sender, install, local_role, local_node_id_ref) do
      route_install(install, local_role, local_node_id_ref)
      :ok
    else
      :ok
    end
  end

  defp dispatch_transport_message({:mesh_chunk, packet}, local_role, local_node_id_ref, sender) do
    if authorized_mesh_chunk?(sender, packet, local_role) do
      dispatch_mesh_chunk(packet, local_role, local_node_id_ref)
    end

    :ok
  end

  defp dispatch_transport_message(
         {:mesh_ack, %{direction: direction, acknowledgement: acknowledgement}},
         local_role,
         local_node_id_ref,
         sender
       ) do
    if authorized_mesh_ack?(sender, direction, local_role) do
      dispatch_mesh_ack(direction, acknowledgement, local_role, local_node_id_ref)
    end

    :ok
  end

  defp dispatch_transport_message(
         {:congestion_signal, signal},
         local_role,
         _local_node_id_ref,
         sender
       ) do
    if authorized_congestion?(sender, signal, local_role) do
      RouteManager.handle_congestion(signal)
    end

    :ok
  end

  defp local_sender(state) do
    %{
      peer: %Peer{
        node_id_ref: state.local_node_id_ref,
        role: state.local_role,
        host: Map.get(state.service.opts, :listen_ip, {127, 0, 0, 1}),
        port: Map.get(state.service.opts, :listen_port, 0),
        admission: :admitted,
        topology_generation: state.topology_generation,
        accepted_identity_keys: []
      },
      identity_key_id: state.local_identity_key_id,
      identity_generation: state.local_identity_generation,
      topology_generation: state.topology_generation,
      connection_state: :bound
    }
  end

  defp local_hello(state) do
    Transport.hello(
      state.local_node_id_ref,
      state.local_role,
      state.topology_generation,
      state.local_identity_generation,
      state.local_identity_key_id
    )
  end

  defp valid_post_auth_hello?(binding, hello) do
    binding.peer.node_id_ref == hello.node_id_ref and
      binding.peer.role == hello.role and
      binding.topology_generation == hello.topology_generation and
      binding.identity_generation == hello.identity_generation and
      binding.identity_key_id == hello.identity_key_id
  end

  defp authorized_route_install?(sender, install, local_role, local_node_id_ref) do
    sender.peer.role in [:owner, :owner_exit] and
      sender.peer.node_id_ref == install.owner_id_ref and
      ((local_role in [:forwarder] and install.forwarder_id_ref == local_node_id_ref) or
         (local_role in [:exit, :owner_exit] and install.exit_id_ref == local_node_id_ref))
  end

  defp authorized_mesh_ack?(sender, :forward, local_role) do
    sender.peer.role in case local_role do
      role when role in [:forwarder] -> [:exit, :owner_exit]
      role when role in [:owner, :owner_exit] -> [:forwarder, :exit, :owner_exit]
      _ -> []
    end
  end

  defp authorized_mesh_ack?(sender, :reverse, local_role) do
    sender.peer.role in case local_role do
      role when role in [:forwarder] -> [:owner, :owner_exit]
      role when role in [:exit, :owner_exit] -> [:forwarder, :owner, :owner_exit]
      role when role in [:owner, :owner_exit] -> [:forwarder, :exit, :owner_exit]
      _ -> []
    end
  end

  defp authorized_congestion?(sender, signal, local_role) do
    local_role in [:owner, :owner_exit] and sender.peer.role == :forwarder and
      sender.peer.node_id_ref == signal.forwarder_id_ref
  end

  defp authorized_mesh_chunk?(sender, packet, local_role) do
    with {:ok, header, _rest} <- MeshChunk.decode_header(packet) do
      direction = if(Bitwise.band(header.mesh_flags, 0x01) == 0x01, do: :reverse, else: :forward)

      sender.peer.role in case {local_role, direction} do
        {role, :forward} when role in [:forwarder] -> [:owner, :owner_exit]
        {role, :forward} when role in [:exit, :owner_exit] -> [:forwarder, :owner, :owner_exit]
        {role, :reverse} when role in [:forwarder] -> [:exit, :owner_exit]
        {role, :reverse} when role in [:owner, :owner_exit] -> [:forwarder, :exit, :owner_exit]
        _ -> []
      end
    else
      _ -> false
    end
  end

  defp peer_status_reply(state) do
    Map.new(state.peers, fn {node_id_ref, peer} ->
      health = Map.get(state.peer_health, node_id_ref, %{})

      {node_id_ref,
       %{
         role: peer.role,
         admission: peer.admission,
         topology_generation: peer.topology_generation,
         connected?: Map.has_key?(state.connections, node_id_ref),
         connection_state: Map.get(health, :connection_state, default_connection_state(peer)),
         connected_at_ms: Map.get(health, :connected_at_ms),
         disconnected_at_ms: Map.get(health, :disconnected_at_ms),
         bound_identity_key_id: Map.get(health, :bound_identity_key_id),
         bound_identity_generation: Map.get(health, :bound_identity_generation),
         last_rejection_reason: Map.get(health, :last_rejection_reason)
       }}
    end)
  end

  defp put_peer_health(state, node_id_ref, connection_state, reason, extra \\ %{}) do
    health =
      state.peer_health
      |> Map.get(node_id_ref, %{})
      |> Map.put(:connection_state, connection_state)
      |> maybe_put(:last_rejection_reason, reason)
      |> Map.merge(extra)

    %{state | peer_health: Map.put(state.peer_health, node_id_ref, health)}
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp default_connection_state(%Peer{admission: :retired}), do: :retired
  defp default_connection_state(_peer), do: :degraded

  defp peer_state_after_disconnect(%Peer{admission: :retired}), do: :retired
  defp peer_state_after_disconnect(_peer), do: :degraded

  defp duplicate_bound?(state, node_id_ref, sender_pid) do
    case Map.get(state.connections, node_id_ref) do
      nil -> false
      ^sender_pid -> false
      pid -> Process.alive?(pid)
    end
  end

  defp emit_peer_auth_success(peer) do
    :telemetry.execute(
      [:saffron_server, :mesh, :peer_auth_success],
      %{count: 1},
      %{node_id_ref: peer.node_id_ref, role: peer.role}
    )
  end

  defp emit_peer_reject(peer, reason) do
    :telemetry.execute(
      [:saffron_server, :mesh, :peer_auth_failure],
      %{count: 1},
      %{node_id_ref: peer.node_id_ref, role: peer.role, reason: reason}
    )
  end
end
