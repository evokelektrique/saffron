defmodule SaffronServer.Mesh.SecureSocket do
  @moduledoc false

  use GenServer
  import Kernel, except: [send: 2]

  alias SaffronServer.Core.Crypto

  @type socket_ref :: {:mesh_secure, pid()}

  @spec start_link(port(), binary(), binary(), pid()) :: {:ok, socket_ref()} | {:error, term()}
  def start_link(tcp_socket, rx_key, tx_key, owner_pid)
      when is_port(tcp_socket) and is_binary(rx_key) and is_binary(tx_key) and is_pid(owner_pid) do
    state = %{
      tcp_socket: tcp_socket,
      rx_key: rx_key,
      tx_key: tx_key,
      owner: owner_pid,
      owner_ref: nil,
      active: {:once, false},
      rawbuf: <<>>,
      msgbuf: [],
      rx_counter: 0,
      tx_counter: 0
    }

    case GenServer.start_link(__MODULE__, state) do
      {:ok, pid} ->
        case :gen_tcp.controlling_process(tcp_socket, pid) do
          :ok -> {:ok, {:mesh_secure, pid}}
          {:error, _reason} = error -> error
        end

      {:error, _reason} = error ->
        error
    end
  end

  @spec send(socket_ref(), binary()) :: :ok | {:error, term()}
  def send({:mesh_secure, pid}, data), do: GenServer.call(pid, {:send, data})

  @spec set_active(socket_ref(), true | :once) :: :ok | {:error, term()}
  def set_active({:mesh_secure, pid}, mode), do: GenServer.call(pid, {:active, self(), mode})

  @spec close(socket_ref()) :: :ok | {:error, term()}
  def close({:mesh_secure, pid}), do: GenServer.call(pid, :close)

  @impl true
  def init(state) do
    {:ok, %{state | owner_ref: Process.monitor(state.owner)}}
  end

  @impl true
  def handle_call(:close, _from, state) do
    {:stop, :normal, :ok, state}
  end

  def handle_call({:send, data}, _from, state) do
    {reply, next_state} = encrypt_and_send(data, state)
    {:reply, reply, next_state}
  end

  def handle_call({:active, owner_pid, mode}, _from, %{owner: owner_pid} = state)
      when mode in [true, :once] do
    next_state =
      case mode do
        true -> %{state | active: true}
        :once -> %{state | active: {:once, false}}
      end

    maybe_set_active(next_state)
    {:reply, :ok, flush_messages(next_state)}
  end

  def handle_call({:active, _owner_pid, _mode}, _from, state) do
    {:reply, {:error, :not_owner}, state}
  end

  @impl true
  def handle_info({:tcp, tcp_socket, data}, %{tcp_socket: tcp_socket} = state) do
    case receive_data(data, state) do
      {:ok, next_state} ->
        next_state = flush_messages(next_state)
        maybe_set_active(next_state)
        {:noreply, next_state}

      {:error, _reason} ->
        Kernel.send(state.owner, {:mesh_secure_error, tcp_socket, :decrypt_error})
        {:stop, :normal, state}
    end
  end

  def handle_info({:tcp_closed, tcp_socket}, %{tcp_socket: tcp_socket} = state) do
    Kernel.send(state.owner, {:tcp_closed, tcp_socket})
    {:stop, :normal, state}
  end

  def handle_info({:tcp_error, tcp_socket, _reason}, %{tcp_socket: tcp_socket} = state) do
    Kernel.send(state.owner, {:tcp_closed, tcp_socket})
    {:stop, :normal, state}
  end

  def handle_info({:DOWN, owner_ref, :process, _pid, _reason}, %{owner_ref: owner_ref} = state) do
    {:stop, :normal, state}
  end

  def handle_info(_message, state) do
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, state) do
    if is_port(state.tcp_socket) do
      :gen_tcp.close(state.tcp_socket)
    end

    if is_reference(state.owner_ref) do
      Process.demonitor(state.owner_ref, [:flush])
    end

    :ok
  end

  defp encrypt_and_send(data, state) do
    next_counter = state.tx_counter + 1
    nonce = <<0::32, next_counter::64>>
    aad = <<next_counter::64>>
    {ciphertext, tag} = Crypto.aes_gcm_encrypt(state.tx_key, nonce, data, aad)
    body = <<next_counter::64, ciphertext::binary, tag::binary>>

    case :gen_tcp.send(state.tcp_socket, <<byte_size(body)::32, body::binary>>) do
      :ok -> {:ok, %{state | tx_counter: next_counter}}
      {:error, _reason} = error -> {error, state}
    end
  end

  defp receive_data(data, state) do
    do_receive_data(<<state.rawbuf::binary, data::binary>>, %{state | rawbuf: <<>>})
  end

  defp do_receive_data(<<length::32, body::binary-size(length), rest::binary>>, state) do
    with {:ok, plaintext, next_state} <- decrypt_body(body, state) do
      do_receive_data(rest, %{next_state | msgbuf: next_state.msgbuf ++ [plaintext]})
    end
  end

  defp do_receive_data(remaining, state) do
    {:ok, %{state | rawbuf: remaining}}
  end

  defp decrypt_body(
         <<counter::64, ciphertext_and_tag::binary>>,
         state
       ) do
    if counter <= state.rx_counter or byte_size(ciphertext_and_tag) < 16 do
      {:error, :replay_or_truncated}
    else
      ciphertext_size = byte_size(ciphertext_and_tag) - 16
      <<ciphertext::binary-size(ciphertext_size), tag::binary-size(16)>> = ciphertext_and_tag
      nonce = <<0::32, counter::64>>
      aad = <<counter::64>>

      case Crypto.aes_gcm_decrypt(state.rx_key, nonce, ciphertext, aad, tag) do
        {:ok, plaintext} -> {:ok, plaintext, %{state | rx_counter: counter}}
        {:error, _reason} -> {:error, :auth_failed}
      end
    end
  end

  defp flush_messages(%{msgbuf: []} = state), do: state

  defp flush_messages(%{msgbuf: messages, active: true, owner: owner} = state) do
    socket_ref = {:mesh_secure, self()}
    Enum.each(messages, &Kernel.send(owner, {:noise, socket_ref, &1}))
    %{state | msgbuf: []}
  end

  defp flush_messages(%{msgbuf: [message | rest], active: {:once, false}, owner: owner} = state) do
    socket_ref = {:mesh_secure, self()}
    Kernel.send(owner, {:noise, socket_ref, message})
    %{state | msgbuf: rest, active: {:once, true}}
  end

  defp flush_messages(state), do: state

  defp maybe_set_active(%{msgbuf: [], active: {:once, _}, tcp_socket: tcp_socket}) do
    :inet.setopts(tcp_socket, active: :once)
  end

  defp maybe_set_active(%{active: true, tcp_socket: tcp_socket}) do
    :inet.setopts(tcp_socket, active: true)
  end

  defp maybe_set_active(_state), do: :ok
end
