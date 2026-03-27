defmodule SaffronServer.Core.AckRange do
  @moduledoc """
  One compact acknowledgement range entry.
  """

  @enforce_keys [:range_start_delta, :range_length]
  defstruct [:range_start_delta, :range_length]

  @type t :: %__MODULE__{
          range_start_delta: non_neg_integer(),
          range_length: pos_integer()
        }
end

defmodule SaffronServer.Core.AckRangeSet do
  @moduledoc """
  Direction-local acknowledgement summary with strictly ordered sparse ranges.
  """

  alias SaffronServer.Core.{AckRange, Binary}

  @max_ranges 255

  @enforce_keys [:highest_contiguous, :ranges]
  defstruct [:highest_contiguous, :ranges]

  @type t :: %__MODULE__{
          highest_contiguous: non_neg_integer(),
          ranges: [AckRange.t()]
        }

  @spec new(non_neg_integer(), [AckRange.t()]) :: {:ok, t()} | {:error, atom()}
  def new(highest_contiguous \\ 0, ranges \\ [])

  def new(highest_contiguous, ranges)
      when is_integer(highest_contiguous) and highest_contiguous >= 0 do
    with :ok <- validate_ranges(ranges) do
      {:ok, %__MODULE__{highest_contiguous: highest_contiguous, ranges: ranges}}
    end
  end

  @spec encode_compact(t()) :: {:ok, binary()} | {:error, atom()}
  def encode_compact(%__MODULE__{ranges: ranges}) do
    with :ok <- validate_ranges(ranges) do
      encoded =
        Enum.reduce(ranges, <<>>, fn %AckRange{} = range, acc ->
          acc <> Binary.u32(range.range_start_delta) <> Binary.u16(range.range_length)
        end)

      {:ok, encoded}
    end
  end

  @spec decode_compact(non_neg_integer(), binary(), keyword()) ::
          {:ok, [AckRange.t()], binary()} | {:error, atom()}
  def decode_compact(count, bytes, opts \\ [])
      when is_integer(count) and count >= 0 and is_binary(bytes) do
    max_ranges = Keyword.get(opts, :max_ranges, @max_ranges)

    cond do
      count > max_ranges ->
        {:error, :too_many_ranges}

      true ->
        decode_ranges(count, bytes, [])
    end
  end

  @spec validate_ranges([AckRange.t()]) :: :ok | {:error, atom()}
  def validate_ranges(ranges) when is_list(ranges) do
    if length(ranges) > @max_ranges do
      {:error, :too_many_ranges}
    else
      do_validate_ranges(ranges, nil)
    end
  end

  @spec strictly_ordered?([AckRange.t()]) :: boolean()
  def strictly_ordered?(ranges), do: validate_ranges(ranges) == :ok

  @spec acknowledged_sequences(non_neg_integer(), [AckRange.t()]) ::
          {:ok, MapSet.t(non_neg_integer())} | {:error, atom()}
  def acknowledged_sequences(highest_contiguous, ranges)
      when is_integer(highest_contiguous) and highest_contiguous >= 0 do
    with :ok <- validate_ranges(ranges) do
      contiguous =
        if highest_contiguous > 0 do
          MapSet.new(1..highest_contiguous)
        else
          MapSet.new()
        end

      sparse =
        Enum.reduce(ranges, contiguous, fn %AckRange{} = range, acc ->
          Enum.reduce(
            range.range_start_delta..(range.range_start_delta + range.range_length - 1),
            acc,
            &MapSet.put(&2, &1)
          )
        end)

      {:ok, sparse}
    end
  end

  defp decode_ranges(0, rest, acc) do
    {:ok, Enum.reverse(acc), rest}
  end

  defp decode_ranges(count, <<start_delta::32, length::16, rest::binary>>, acc) do
    decode_ranges(count - 1, rest, [
      %AckRange{range_start_delta: start_delta, range_length: length} | acc
    ])
  end

  defp decode_ranges(_count, _bytes, _acc), do: {:error, :truncated_ranges}

  defp do_validate_ranges([], _previous_end), do: :ok

  defp do_validate_ranges([%AckRange{range_length: length} | _], _previous_end) when length <= 0,
    do: {:error, :invalid_range_length}

  defp do_validate_ranges([%AckRange{} = range | rest], nil) do
    do_validate_ranges(rest, range.range_start_delta + range.range_length)
  end

  defp do_validate_ranges([%AckRange{} = range | rest], previous_end) do
    current_end = range.range_start_delta + range.range_length

    cond do
      range.range_start_delta < previous_end ->
        {:error, :overlapping_ranges}

      range.range_start_delta == previous_end ->
        {:error, :non_sparse_ranges}

      true ->
        do_validate_ranges(rest, current_end)
    end
  end
end
