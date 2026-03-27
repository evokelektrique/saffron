defmodule SaffronServer.Core.Binary do
  @moduledoc false

  @spec u8(non_neg_integer()) :: binary()
  def u8(value), do: <<value::unsigned-big-integer-size(8)>>

  @spec u16(non_neg_integer()) :: binary()
  def u16(value), do: <<value::unsigned-big-integer-size(16)>>

  @spec u32(non_neg_integer()) :: binary()
  def u32(value), do: <<value::unsigned-big-integer-size(32)>>

  @spec u64(non_neg_integer()) :: binary()
  def u64(value), do: <<value::unsigned-big-integer-size(64)>>

  @spec lp(binary()) :: binary()
  def lp(bytes) when is_binary(bytes), do: u16(byte_size(bytes)) <> bytes

  @spec fixed_ascii(String.t(), pos_integer()) :: binary()
  def fixed_ascii(value, width) when is_binary(value) and width > 0 do
    value
    |> :erlang.iolist_to_binary()
    |> binary_part(0, min(byte_size(value), width))
    |> String.pad_trailing(width, <<0>>)
  end

  @spec xor(binary(), binary()) :: binary()
  def xor(left, right) when byte_size(left) == byte_size(right) do
    left
    |> :binary.bin_to_list()
    |> Enum.zip(:binary.bin_to_list(right))
    |> Enum.reduce(<<>>, fn {l, r}, acc -> acc <> <<Bitwise.bxor(l, r)>> end)
  end

  @spec left_pad(binary(), pos_integer()) :: binary()
  def left_pad(bytes, size) when is_binary(bytes) and byte_size(bytes) <= size do
    :binary.copy(<<0>>, size - byte_size(bytes)) <> bytes
  end
end
