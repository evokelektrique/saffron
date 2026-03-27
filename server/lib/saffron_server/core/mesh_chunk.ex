defmodule SaffronServer.Core.MeshChunk do
  @moduledoc """
  Baseline mesh chunk codec and AEAD wrapper.
  """

  alias SaffronServer.Core.{AckRangeSet, Binary, Crypto}

  @version 1
  @tag_size 16
  @header_length 22

  defmodule Header do
    @moduledoc """
    Visible mesh chunk header used for hop validation before decryption.
    """

    @enforce_keys [
      :mesh_version,
      :mesh_flags,
      :route_id,
      :mesh_sequence,
      :hop_index,
      :hop_count,
      :mesh_body_length
    ]
    defstruct [
      :mesh_version,
      :mesh_flags,
      :route_id,
      :mesh_sequence,
      :hop_index,
      :hop_count,
      :mesh_body_length
    ]

    @type t :: %__MODULE__{
            mesh_version: pos_integer(),
            mesh_flags: non_neg_integer(),
            route_id: non_neg_integer(),
            mesh_sequence: non_neg_integer(),
            hop_index: non_neg_integer(),
            hop_count: pos_integer(),
            mesh_body_length: non_neg_integer()
          }
  end

  defmodule Body do
    @moduledoc """
    Decrypted mesh chunk body containing route-local fragment payload data.
    """

    @enforce_keys [
      :owner_gateway_id_ref,
      :exit_gateway_id_ref,
      :client_session_ref,
      :mesh_fragment_id,
      :mesh_fragment_offset,
      :mesh_fragment_length,
      :payload_bytes
    ]
    defstruct [
      :owner_gateway_id_ref,
      :exit_gateway_id_ref,
      :client_session_ref,
      :mesh_fragment_id,
      :mesh_fragment_offset,
      :mesh_fragment_length,
      :payload_bytes
    ]

    @type t :: %__MODULE__{
            owner_gateway_id_ref: non_neg_integer(),
            exit_gateway_id_ref: non_neg_integer(),
            client_session_ref: non_neg_integer(),
            mesh_fragment_id: non_neg_integer(),
            mesh_fragment_offset: non_neg_integer(),
            mesh_fragment_length: non_neg_integer(),
            payload_bytes: binary()
          }
  end

  defmodule Acknowledgement do
    @moduledoc """
    Route-local mesh acknowledgement body.
    """

    alias SaffronServer.Core.AckRange

    @enforce_keys [:acked_route_id, :acked_highest_contiguous, :ack_ranges, :loss_hints]
    defstruct [:acked_route_id, :acked_highest_contiguous, :ack_ranges, :loss_hints]

    @type t :: %__MODULE__{
            acked_route_id: non_neg_integer(),
            acked_highest_contiguous: non_neg_integer(),
            ack_ranges: [AckRange.t()],
            loss_hints: [non_neg_integer()]
          }
  end

  defmodule CongestionSignal do
    @moduledoc """
    Forwarder-local congestion advisory sent toward the owner.
    """

    @enforce_keys [
      :route_id,
      :forwarder_id_ref,
      :queue_pressure_class,
      :drop_pressure_class,
      :latency_pressure_class,
      :signal_flags
    ]
    defstruct [
      :route_id,
      :forwarder_id_ref,
      :queue_pressure_class,
      :drop_pressure_class,
      :latency_pressure_class,
      :signal_flags
    ]

    @type t :: %__MODULE__{
            route_id: non_neg_integer(),
            forwarder_id_ref: non_neg_integer(),
            queue_pressure_class: 0..3,
            drop_pressure_class: 0..3,
            latency_pressure_class: 0..3,
            signal_flags: non_neg_integer()
          }
  end

  @enforce_keys [:header, :body]
  defstruct [:header, :body]

  @type t :: %__MODULE__{
          header: Header.t(),
          body: Body.t()
        }

  @spec header_length() :: pos_integer()
  def header_length, do: @header_length

  @spec tag_size() :: pos_integer()
  def tag_size, do: @tag_size

  @spec encode(t()) :: {:ok, %{header: binary(), body: binary()}}
  def encode(%__MODULE__{} = chunk) do
    {:ok, %{header: encode_header!(chunk.header), body: encode_body!(chunk.body)}}
  end

  @spec encrypt(t(), binary(), binary()) :: {:ok, binary()}
  def encrypt(%__MODULE__{} = chunk, key, nonce) do
    {:ok, %{header: aad, body: plaintext}} = encode(chunk)
    {ciphertext, tag} = Crypto.aes_gcm_encrypt(key, nonce, plaintext, aad)
    {:ok, aad <> ciphertext <> tag}
  end

  @spec decode_header(binary()) :: {:ok, Header.t(), binary()} | {:error, atom()}
  def decode_header(
        <<mesh_version::8, mesh_flags::8, route_id::64, mesh_sequence::64, hop_index::8,
          hop_count::8, mesh_body_length::16, rest::binary>>
      ) do
    with :ok <- validate_version(mesh_version) do
      {:ok,
       %Header{
         mesh_version: mesh_version,
         mesh_flags: mesh_flags,
         route_id: route_id,
         mesh_sequence: mesh_sequence,
         hop_index: hop_index,
         hop_count: hop_count,
         mesh_body_length: mesh_body_length
       }, rest}
    end
  end

  def decode_header(_bytes), do: {:error, :truncated_mesh_header}

  @spec decrypt(binary(), binary(), binary()) :: {:ok, t()} | {:error, atom()}
  def decrypt(packet, key, nonce) when is_binary(packet) do
    with {:ok, header, rest} <- decode_header(packet),
         true <- byte_size(rest) >= @tag_size || {:error, :truncated_tag},
         ciphertext_size <- byte_size(rest) - @tag_size,
         <<ciphertext::binary-size(ciphertext_size), tag::binary-size(@tag_size)>> <- rest,
         {:ok, plaintext} <-
           Crypto.aes_gcm_decrypt(key, nonce, ciphertext, encode_header!(header), tag),
         {:ok, body} <- decode_body(plaintext) do
      {:ok, %__MODULE__{header: header, body: body}}
    else
      false -> {:error, :truncated_tag}
      error -> error
    end
  end

  @spec valid_for_hop?(Header.t(), non_neg_integer()) :: boolean()
  def valid_for_hop?(%Header{hop_index: hop_index, hop_count: hop_count}, expected_hop_index) do
    hop_count > 0 and hop_index == expected_hop_index and hop_index < hop_count
  end

  @spec encode_acknowledgement(Acknowledgement.t()) :: {:ok, binary()} | {:error, atom()}
  def encode_acknowledgement(%Acknowledgement{} = acknowledgement) do
    with :ok <- AckRangeSet.validate_ranges(acknowledgement.ack_ranges),
         {:ok, ack_ranges} <-
           AckRangeSet.encode_compact(%AckRangeSet{
             highest_contiguous: acknowledgement.acked_highest_contiguous,
             ranges: acknowledgement.ack_ranges
           }) do
      loss_hints =
        Enum.reduce(acknowledgement.loss_hints, <<>>, fn hint, acc ->
          acc <> Binary.u32(hint)
        end)

      {:ok,
       Binary.u64(acknowledgement.acked_route_id) <>
         Binary.u64(acknowledgement.acked_highest_contiguous) <>
         Binary.u8(length(acknowledgement.ack_ranges)) <>
         ack_ranges <>
         Binary.u8(length(acknowledgement.loss_hints)) <> loss_hints}
    end
  end

  @spec decode_acknowledgement(binary()) :: {:ok, Acknowledgement.t()} | {:error, atom()}
  def decode_acknowledgement(
        <<acked_route_id::64, acked_highest_contiguous::64, ack_range_count::8, rest::binary>>
      ) do
    with {:ok, ack_ranges, rest} <- AckRangeSet.decode_compact(ack_range_count, rest),
         <<loss_hint_count::8, rest::binary>> <- rest,
         {:ok, loss_hints, <<>>} <- decode_loss_hints(loss_hint_count, rest) do
      {:ok,
       %Acknowledgement{
         acked_route_id: acked_route_id,
         acked_highest_contiguous: acked_highest_contiguous,
         ack_ranges: ack_ranges,
         loss_hints: loss_hints
       }}
    else
      _ -> {:error, :invalid_mesh_acknowledgement}
    end
  end

  @spec encode_congestion_signal(CongestionSignal.t()) :: {:ok, binary()} | {:error, atom()}
  def encode_congestion_signal(%CongestionSignal{} = signal) do
    with :ok <- validate_pressure_class(signal.queue_pressure_class),
         :ok <- validate_pressure_class(signal.drop_pressure_class),
         :ok <- validate_pressure_class(signal.latency_pressure_class) do
      {:ok,
       <<signal.route_id::64, signal.forwarder_id_ref::32, signal.queue_pressure_class::8,
         signal.drop_pressure_class::8, signal.latency_pressure_class::8, signal.signal_flags::8>>}
    end
  end

  @spec decode_congestion_signal(binary()) :: {:ok, CongestionSignal.t()} | {:error, atom()}
  def decode_congestion_signal(
        <<route_id::64, forwarder_id_ref::32, queue_pressure_class::8, drop_pressure_class::8,
          latency_pressure_class::8, signal_flags::8>>
      ) do
    with :ok <- validate_pressure_class(queue_pressure_class),
         :ok <- validate_pressure_class(drop_pressure_class),
         :ok <- validate_pressure_class(latency_pressure_class) do
      {:ok,
       %CongestionSignal{
         route_id: route_id,
         forwarder_id_ref: forwarder_id_ref,
         queue_pressure_class: queue_pressure_class,
         drop_pressure_class: drop_pressure_class,
         latency_pressure_class: latency_pressure_class,
         signal_flags: signal_flags
       }}
    end
  end

  def decode_congestion_signal(_bytes), do: {:error, :invalid_congestion_signal}

  defp encode_header!(%Header{} = header) do
    <<header.mesh_version::8, header.mesh_flags::8, header.route_id::64, header.mesh_sequence::64,
      header.hop_index::8, header.hop_count::8, header.mesh_body_length::16>>
  end

  defp encode_body!(%Body{} = body) do
    <<body.owner_gateway_id_ref::32, body.exit_gateway_id_ref::32, body.client_session_ref::32,
      body.mesh_fragment_id::64, body.mesh_fragment_offset::32, body.mesh_fragment_length::16,
      body.payload_bytes::binary>>
  end

  defp decode_body(
         <<owner_gateway_id_ref::32, exit_gateway_id_ref::32, client_session_ref::32,
           mesh_fragment_id::64, mesh_fragment_offset::32, mesh_fragment_length::16,
           payload_bytes::binary>>
       ) do
    {:ok,
     %Body{
       owner_gateway_id_ref: owner_gateway_id_ref,
       exit_gateway_id_ref: exit_gateway_id_ref,
       client_session_ref: client_session_ref,
       mesh_fragment_id: mesh_fragment_id,
       mesh_fragment_offset: mesh_fragment_offset,
       mesh_fragment_length: mesh_fragment_length,
       payload_bytes: payload_bytes
     }}
  end

  defp decode_body(_bytes), do: {:error, :truncated_mesh_body}

  defp validate_version(@version), do: :ok
  defp validate_version(_version), do: {:error, :unsupported_mesh_version}

  defp decode_loss_hints(0, rest), do: {:ok, [], rest}

  defp decode_loss_hints(count, bytes) when count > 0 do
    do_decode_loss_hints(count, bytes, [])
  end

  defp do_decode_loss_hints(0, rest, acc), do: {:ok, Enum.reverse(acc), rest}

  defp do_decode_loss_hints(count, <<hint::32, rest::binary>>, acc) do
    do_decode_loss_hints(count - 1, rest, [hint | acc])
  end

  defp do_decode_loss_hints(_count, _bytes, _acc), do: {:error, :truncated_loss_hints}

  defp validate_pressure_class(value) when value in 0..3, do: :ok
  defp validate_pressure_class(_value), do: {:error, :invalid_pressure_class}
end
