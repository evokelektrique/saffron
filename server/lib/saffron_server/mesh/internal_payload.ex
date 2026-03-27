defmodule SaffronServer.Mesh.InternalPayload do
  @moduledoc false

  defmodule Data do
    @moduledoc false

    @enforce_keys [:stream_id, :payload_bytes]
    defstruct [:stream_id, :payload_bytes]

    @type t :: %__MODULE__{
            stream_id: non_neg_integer(),
            payload_bytes: binary()
          }
  end

  @data_kind 1

  @spec encode(Data.t()) :: binary()
  def encode(%Data{} = data) do
    <<@data_kind::8, data.stream_id::32, byte_size(data.payload_bytes)::16,
      data.payload_bytes::binary>>
  end

  @spec decode(binary()) :: {:ok, Data.t()} | {:error, atom()}
  def decode(<<@data_kind::8, stream_id::32, length::16, payload::binary-size(length)>>) do
    {:ok, %Data{stream_id: stream_id, payload_bytes: payload}}
  end

  def decode(_bytes), do: {:error, :invalid_internal_payload}
end
