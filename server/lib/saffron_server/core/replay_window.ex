defmodule SaffronServer.Core.ReplayWindow do
  @moduledoc """
  Bounded anti-replay helper for one direction of one session.
  """

  @enforce_keys [:window_size]
  defstruct [:window_size, highest_seen: nil, accepted: MapSet.new()]

  @type verdict :: :new | :duplicate | :too_old

  @type t :: %__MODULE__{
          window_size: pos_integer(),
          highest_seen: non_neg_integer() | nil,
          accepted: MapSet.t(non_neg_integer())
        }

  @spec new(pos_integer()) :: t()
  def new(window_size \\ 128) when is_integer(window_size) and window_size > 0 do
    %__MODULE__{window_size: window_size}
  end

  @spec eligible?(t(), non_neg_integer()) :: verdict()
  def eligible?(%__MODULE__{highest_seen: nil}, _sequence_ref), do: :new

  def eligible?(%__MODULE__{} = window, sequence_ref)
      when is_integer(sequence_ref) and sequence_ref >= 0 do
    cond do
      sequence_ref <= window.highest_seen - window.window_size ->
        :too_old

      MapSet.member?(window.accepted, sequence_ref) ->
        :duplicate

      true ->
        :new
    end
  end

  @spec accept(t(), non_neg_integer()) :: {:ok, t()} | {:error, verdict()}
  def accept(%__MODULE__{} = window, sequence_ref)
      when is_integer(sequence_ref) and sequence_ref >= 0 do
    case eligible?(window, sequence_ref) do
      :new ->
        highest_seen =
          case window.highest_seen do
            nil -> sequence_ref
            current -> max(current, sequence_ref)
          end

        accepted =
          window.accepted
          |> MapSet.put(sequence_ref)
          |> prune(highest_seen, window.window_size)

        {:ok, %__MODULE__{window | highest_seen: highest_seen, accepted: accepted}}

      verdict ->
        {:error, verdict}
    end
  end

  defp prune(accepted, highest_seen, window_size) do
    lower_bound = max(highest_seen - window_size + 1, 0)

    accepted
    |> Enum.filter(&(&1 >= lower_bound))
    |> MapSet.new()
  end
end
