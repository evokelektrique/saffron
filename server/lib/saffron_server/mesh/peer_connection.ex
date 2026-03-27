defmodule SaffronServer.Mesh.PeerConnection do
  @moduledoc false

  use GenServer

  alias SaffronServer.Config.Service
  alias SaffronServer.Mesh.{AuthenticatedChannel, Coordinator, Peer, Transport}

  @reconnect_ms 1_000

  @spec start_link({Peer.t(), Service.t()}) :: GenServer.on_start()
  def start_link({%Peer{} = peer, %Service{} = service}) do
    GenServer.start_link(__MODULE__, {peer, service})
  end

  @impl true
  def init({%Peer{} = peer, %Service{} = service}) do
    send(self(), :connect)
    {:ok, %{peer: peer, service: service, socket: nil, buffer: <<>>}}
  end

  @impl true
  def handle_cast({:send_transport_message, message}, %{socket: socket} = state)
      when is_tuple(socket) do
    :ok = Transport.send(socket, message)
    {:noreply, state}
  end

  def handle_cast({:send_transport_message, _message}, state), do: {:noreply, state}

  def handle_cast(:disconnect, state) do
    _ = close_socket(state.socket)
    {:stop, :normal, state}
  end

  @impl true
  def handle_info(:connect, %{peer: peer, service: service} = state) do
    Coordinator.note_peer_state(peer.node_id_ref, :connecting)

    case AuthenticatedChannel.connect(peer, service, self()) do
      {:ok, noise_socket, binding} ->
        case Coordinator.register_authenticated_connection(self(), binding) do
          {:ok, hello} ->
            :ok = Transport.send(noise_socket, hello)
            :ok = SaffronServer.Mesh.SecureSocket.set_active(noise_socket, :once)
            {:noreply, %{state | socket: noise_socket, buffer: <<>>}}

          {:error, reason} ->
            Coordinator.note_peer_state(peer.node_id_ref, :degraded, reason)
            _ = close_socket(noise_socket)
            Process.send_after(self(), :connect, @reconnect_ms)
            {:noreply, %{state | socket: nil, buffer: <<>>}}
        end

      {:error, reason} ->
        Coordinator.note_peer_state(peer.node_id_ref, :degraded, reason)
        Process.send_after(self(), :connect, @reconnect_ms)
        {:noreply, %{state | socket: nil, buffer: <<>>}}
    end
  end

  def handle_info({:noise, _socket_ref, data}, %{socket: socket, buffer: buffer} = state) do
    {messages, next_buffer} = Transport.receive_data(buffer, data)
    Enum.each(messages, &Coordinator.handle_transport_message(self(), &1))
    :ok = SaffronServer.Mesh.SecureSocket.set_active(socket, :once)
    {:noreply, %{state | buffer: next_buffer}}
  end

  def handle_info({:tcp_closed, _tcp_socket}, %{peer: peer} = state) do
    Coordinator.unregister_connection(self())
    Coordinator.note_peer_state(peer.node_id_ref, :degraded, :tcp_closed)
    Process.send_after(self(), :connect, @reconnect_ms)
    {:noreply, %{state | socket: nil, buffer: <<>>}}
  end

  def handle_info({:mesh_secure_error, _tcp_socket, _reason}, %{peer: peer} = state) do
    Coordinator.unregister_connection(self())
    Coordinator.note_peer_state(peer.node_id_ref, :degraded, :decrypt_error)
    Process.send_after(self(), :connect, @reconnect_ms)
    {:noreply, %{state | socket: nil, buffer: <<>>}}
  end

  @impl true
  def terminate(_reason, %{peer: peer} = state) do
    Coordinator.unregister_connection(self())
    Coordinator.note_peer_state(peer.node_id_ref, :degraded)
    _ = close_socket(state.socket)
    :ok
  end

  defp close_socket(nil), do: :ok

  defp close_socket({:mesh_secure, _pid} = socket),
    do: SaffronServer.Mesh.SecureSocket.close(socket)
end
