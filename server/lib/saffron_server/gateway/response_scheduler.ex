defmodule SaffronServer.Gateway.ResponseScheduler do
  @moduledoc """
  Pure owner-gateway response scheduler preserving the documented packing order.
  """

  alias SaffronServer.Gateway.{DownlinkItem, SessionState}

  @spec next_response(SessionState.t()) ::
          {:ack, list(), SessionState.t()}
          | {:item, DownlinkItem.t(), SessionState.t()}
          | :empty
  def next_response(%SessionState{} = state) do
    cond do
      state.control_queue != [] ->
        {item, queue} = pop_fifo(state.control_queue)
        {:item, item, update_queue(state, :control, queue, -DownlinkItem.size(item))}

      state.pending_ack_ranges != [] ->
        {:ack, state.pending_ack_ranges, %SessionState{state | pending_ack_ranges: []}}

      state.interactive_queue != [] ->
        {item, queue} = pop_fifo(state.interactive_queue)
        {:item, item, update_queue(state, :interactive, queue, -DownlinkItem.size(item))}

      state.foreground_queue != [] ->
        {item, queue} = pop_fifo(state.foreground_queue)
        {:item, item, update_queue(state, :foreground, queue, -DownlinkItem.size(item))}

      state.background_queue != [] ->
        {item, queue} = pop_fifo(state.background_queue)
        {:item, item, update_queue(state, :background, queue, -DownlinkItem.size(item))}

      true ->
        :empty
    end
  end

  defp pop_fifo([item | rest]), do: {item, rest}

  defp update_queue(%SessionState{} = state, queue_key, queue, byte_delta) do
    queue_bytes =
      Map.update!(state.queue_bytes, queue_key, fn current ->
        max(current + byte_delta, 0)
      end)

    case queue_key do
      :control -> %SessionState{state | control_queue: queue, queue_bytes: queue_bytes}
      :interactive -> %SessionState{state | interactive_queue: queue, queue_bytes: queue_bytes}
      :foreground -> %SessionState{state | foreground_queue: queue, queue_bytes: queue_bytes}
      :background -> %SessionState{state | background_queue: queue, queue_bytes: queue_bytes}
    end
  end
end
