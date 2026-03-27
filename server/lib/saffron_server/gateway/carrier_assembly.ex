defmodule SaffronServer.Gateway.CarrierAssembly do
  @moduledoc """
  Bounded prototype-only carrier fragment reassembly for oversized DNS QNAME uploads.
  """

  use GenServer

  alias SaffronServer.Config.Service
  alias SaffronServer.Gateway.{CarrierFragment, RequestContext}

  @spec start_link(Service.t()) :: GenServer.on_start()
  def start_link(service) do
    GenServer.start_link(__MODULE__, service, name: __MODULE__)
  end

  @spec submit(CarrierFragment.t()) ::
          {:pending, non_neg_integer(), pos_integer()} | {:ok, binary()}
  def submit(%CarrierFragment{} = fragment) do
    submit(fragment, %RequestContext{
      dns_id: 0,
      rd: false,
      domain: ~c"",
      query: nil,
      source_ip: nil,
      source_port: nil,
      fragment_scope: nil
    })
  end

  @spec submit(CarrierFragment.t(), RequestContext.t()) ::
          {:pending, non_neg_integer(), pos_integer()} | {:ok, binary()}
  def submit(%CarrierFragment{} = fragment, %RequestContext{} = request) do
    GenServer.call(__MODULE__, {:submit, fragment, request})
  end

  @impl true
  def init(%Service{} = service) do
    {:ok,
     %{
       ttl_ms: Map.get(service.opts, :pending_auth_ttl_ms, 4_000),
       limit: Map.get(service.opts, :pending_auth_limit, 32),
       messages: %{}
     }}
  end

  @impl true
  def handle_call(
        {:submit, %CarrierFragment{} = fragment, %RequestContext{} = request},
        _from,
        state
      ) do
    message_key = message_key(fragment, request)

    cond do
      fragment.total <= 0 or fragment.total > 16 ->
        {:reply, {:pending, fragment.index, fragment.total}, state}

      map_size(state.messages) >= state.limit and
          not Map.has_key?(state.messages, message_key) ->
        {:reply, {:pending, fragment.index, fragment.total}, state}

      true ->
        {reply, state} = put_fragment(state, message_key, fragment)
        {:reply, reply, state}
    end
  end

  @impl true
  def handle_info({:expire, message_key}, state) do
    {:noreply, delete_message(state, message_key)}
  end

  defp put_fragment(state, message_key, fragment) do
    entry =
      Map.get(state.messages, message_key, %{
        total: fragment.total,
        chunks: %{},
        timer_ref: Process.send_after(self(), {:expire, message_key}, state.ttl_ms)
      })

    entry = %{
      entry
      | total: fragment.total,
        chunks: Map.put(entry.chunks, fragment.index, fragment.chunk)
    }

    state = %{state | messages: Map.put(state.messages, message_key, entry)}

    if map_size(entry.chunks) == entry.total do
      payload =
        0..(entry.total - 1)
        |> Enum.map(&Map.fetch!(entry.chunks, &1))
        |> IO.iodata_to_binary()

      {{:ok, payload}, delete_message(state, message_key)}
    else
      {{:pending, map_size(entry.chunks), entry.total}, state}
    end
  end

  defp delete_message(state, message_key) do
    case Map.pop(state.messages, message_key) do
      {nil, _messages} ->
        state

      {%{timer_ref: timer_ref}, messages} ->
        if is_reference(timer_ref), do: Process.cancel_timer(timer_ref)
        %{state | messages: messages}
    end
  end

  defp message_key(%CarrierFragment{} = fragment, %RequestContext{} = request) do
    {fragment.carrier_id, request.source_ip || :unknown, request.source_port || 0,
     request.fragment_scope}
  end
end
