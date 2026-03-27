defmodule SaffronServer.Sim.EventQueue do
  @moduledoc false

  @type event :: %{at_ms: non_neg_integer(), order: non_neg_integer(), type: atom(), data: map()}
  @type t :: %{events: [event()], next_order: non_neg_integer()}

  @spec new() :: t()
  def new do
    %{events: [], next_order: 0}
  end

  @spec push(t(), non_neg_integer(), atom(), map()) :: t()
  def push(%{events: events, next_order: next_order} = queue, at_ms, type, data) do
    event = %{at_ms: at_ms, order: next_order, type: type, data: data}

    %{
      queue
      | events: Enum.sort_by([event | events], &{&1.at_ms, &1.order}),
        next_order: next_order + 1
    }
  end

  @spec pop(t()) :: {:ok, event(), t()} | :empty
  def pop(%{events: []}), do: :empty

  def pop(%{events: [event | rest]} = queue) do
    {:ok, event, %{queue | events: rest}}
  end
end
