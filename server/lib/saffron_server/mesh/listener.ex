defmodule SaffronServer.Mesh.Listener do
  @moduledoc false

  use GenServer

  alias SaffronServer.Config.Service

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(%Service{} = service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @impl true
  def init(%Service{} = service) do
    {:ok, listen_socket} =
      :gen_tcp.listen(Map.get(service.opts, :listen_port, 0), [
        :binary,
        packet: :raw,
        active: false,
        nodelay: true,
        reuseaddr: true,
        ip: Map.get(service.opts, :listen_ip, {127, 0, 0, 1})
      ])

    send(self(), :accept)
    {:ok, %{service: service, listen_socket: listen_socket}}
  end

  @impl true
  def handle_info(:accept, %{listen_socket: listen_socket, service: service} = state) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, tcp_socket} ->
        {:ok, pid} =
          DynamicSupervisor.start_child(
            SaffronServer.Mesh.ConnectionSupervisor,
            {SaffronServer.Mesh.ConnectionHandler, service}
          )

        :ok = :gen_tcp.controlling_process(tcp_socket, pid)
        GenServer.cast(pid, {:adopt_socket, tcp_socket})
        send(self(), :accept)
        {:noreply, state}

      {:error, :closed} ->
        {:stop, :normal, state}

      {:error, _reason} ->
        send(self(), :accept)
        {:noreply, state}
    end
  end

  @impl true
  def terminate(_reason, %{listen_socket: listen_socket}) do
    :gen_tcp.close(listen_socket)
    :ok
  end
end
