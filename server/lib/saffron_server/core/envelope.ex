defmodule SaffronServer.Core.Envelope do
  @moduledoc """
  Baseline client-facing envelope codec and AEAD wrapper.
  """

  alias SaffronServer.Core.{AckRangeSet, Crypto}

  @version 1
  @tag_size 16
  @visible_header_length 18
  @message_classes %{control: 1, data: 2, ack: 3, keepalive: 4, capability: 5, error: 6}
  @message_classes_by_code Map.new(@message_classes, fn {key, value} -> {value, key} end)

  defmodule VisibleHeader do
    @moduledoc """
    Visible client-facing envelope header parsed before AEAD decryption.
    """

    @enforce_keys [
      :version,
      :message_class,
      :header_flags,
      :session_ref,
      :epoch_ref,
      :sequence_ref
    ]
    defstruct [:version, :message_class, :header_flags, :session_ref, :epoch_ref, :sequence_ref]

    @type t :: %__MODULE__{
            version: pos_integer(),
            message_class: :control | :data | :ack | :keepalive | :capability | :error,
            header_flags: %{
              more_fragments_hint: boolean(),
              ack_present_hint: boolean(),
              control_urgent_hint: boolean()
            },
            session_ref: non_neg_integer(),
            epoch_ref: non_neg_integer(),
            sequence_ref: non_neg_integer()
          }
  end

  defmodule Payload.Data do
    @moduledoc """
    Fragment-carrying data payload for client-facing envelopes.
    """

    alias SaffronServer.Core.AckRange

    @enforce_keys [:fragment_id, :fragment_offset, :fragment_length, :ack_ranges, :payload_bytes]
    defstruct [:fragment_id, :fragment_offset, :fragment_length, :ack_ranges, :payload_bytes]

    @type t :: %__MODULE__{
            fragment_id: non_neg_integer(),
            fragment_offset: non_neg_integer(),
            fragment_length: non_neg_integer(),
            ack_ranges: [AckRange.t()],
            payload_bytes: binary()
          }
  end

  defmodule Payload.Ack do
    @moduledoc """
    Compact acknowledgement payload for client-facing envelopes.
    """

    alias SaffronServer.Core.AckRange

    @enforce_keys [:ack_ranges]
    defstruct [:ack_ranges, hints: <<>>]

    @type t :: %__MODULE__{
            ack_ranges: [AckRange.t()],
            hints: binary()
          }
  end

  defmodule Payload.Control do
    @moduledoc """
    Control payload for urgent owner-to-client or client-to-owner messages.
    """

    @enforce_keys [:control_type, :control_flags, :body]
    defstruct [:control_type, :control_flags, :body]

    @type t :: %__MODULE__{
            control_type: non_neg_integer(),
            control_flags: non_neg_integer(),
            body: binary()
          }
  end

  defmodule Payload.Keepalive do
    @moduledoc """
    Keepalive payload used to create bounded response opportunities.
    """

    @enforce_keys [:body]
    defstruct [:body]

    @type t :: %__MODULE__{body: binary()}
  end

  defmodule Payload.Capability do
    @moduledoc """
    Capability advertisement payload for the baseline protocol surface.
    """

    @enforce_keys [:capability_type, :body]
    defstruct [:capability_type, :body]

    @type t :: %__MODULE__{
            capability_type: non_neg_integer(),
            body: binary()
          }
  end

  defmodule Payload.Error do
    @moduledoc """
    Error payload used for bounded in-session failure signaling.
    """

    @enforce_keys [:error_code, :detail]
    defstruct [:error_code, :detail]

    @type t :: %__MODULE__{
            error_code: non_neg_integer(),
            detail: binary()
          }
  end

  @enforce_keys [:visible_header, :body_flags, :stream_id, :body_length, :payload]
  defstruct [:visible_header, :body_flags, :stream_id, :body_length, :payload]

  @type payload ::
          Payload.Data.t()
          | Payload.Ack.t()
          | Payload.Control.t()
          | Payload.Keepalive.t()
          | Payload.Capability.t()
          | Payload.Error.t()

  @type t :: %__MODULE__{
          visible_header: VisibleHeader.t(),
          body_flags: non_neg_integer(),
          stream_id: non_neg_integer(),
          body_length: non_neg_integer(),
          payload: payload()
        }

  @spec version() :: pos_integer()
  def version, do: @version

  @spec visible_header_length() :: pos_integer()
  def visible_header_length, do: @visible_header_length

  @spec tag_size() :: pos_integer()
  def tag_size, do: @tag_size

  @spec encode(t()) ::
          {:ok, %{visible_header: binary(), protected_body: binary()}} | {:error, atom()}
  def encode(%__MODULE__{} = envelope) do
    with {:ok, visible_header} <- encode_visible_header(envelope.visible_header),
         {:ok, protected_body} <- encode_protected_body(envelope) do
      {:ok, %{visible_header: visible_header, protected_body: protected_body}}
    end
  end

  @spec encrypt(t(), binary(), binary()) :: {:ok, binary()} | {:error, atom()}
  def encrypt(%__MODULE__{} = envelope, key, nonce) do
    with {:ok, %{visible_header: aad, protected_body: plaintext}} <- encode(envelope) do
      {ciphertext, tag} = Crypto.aes_gcm_encrypt(key, nonce, plaintext, aad)
      {:ok, aad <> ciphertext <> tag}
    end
  end

  @spec decode_visible(binary()) :: {:ok, VisibleHeader.t(), binary()} | {:error, atom()}
  def decode_visible(
        <<version::8, class_code::8, flags::16, session_ref::32, epoch_ref::16, sequence_ref::64,
          rest::binary>>
      ) do
    with :ok <- validate_version(version),
         {:ok, message_class} <- decode_message_class(class_code),
         {:ok, header_flags} <- decode_header_flags(flags) do
      {:ok,
       %VisibleHeader{
         version: version,
         message_class: message_class,
         header_flags: header_flags,
         session_ref: session_ref,
         epoch_ref: epoch_ref,
         sequence_ref: sequence_ref
       }, rest}
    end
  end

  def decode_visible(_bytes), do: {:error, :truncated_visible_header}

  @spec decrypt(binary(), binary(), binary()) :: {:ok, t()} | {:error, atom()}
  def decrypt(packet, key, nonce) when is_binary(packet) do
    with {:ok, visible_header, rest} <- decode_visible(packet),
         true <- byte_size(rest) >= @tag_size || {:error, :truncated_tag},
         ciphertext_size <- byte_size(rest) - @tag_size,
         <<ciphertext::binary-size(ciphertext_size), tag::binary-size(@tag_size)>> <- rest,
         {:ok, plaintext} <-
           Crypto.aes_gcm_decrypt(
             key,
             nonce,
             ciphertext,
             encode_visible_header!(visible_header),
             tag
           ) do
      decode_protected_body(visible_header, plaintext)
    else
      false -> {:error, :truncated_tag}
      error -> error
    end
  end

  defp decode_protected_body(
         visible_header,
         <<body_flags::16, stream_id::32, body_length::16, class_specific::binary>>
       ) do
    with {:ok, payload} <- decode_payload(visible_header.message_class, class_specific) do
      {:ok,
       %__MODULE__{
         visible_header: visible_header,
         body_flags: body_flags,
         stream_id: stream_id,
         body_length: body_length,
         payload: payload
       }}
    end
  end

  defp decode_protected_body(_header, _bytes), do: {:error, :truncated_protected_body}

  defp encode_visible_header(%VisibleHeader{} = header) do
    with :ok <- validate_version(header.version),
         {:ok, class_code} <- encode_message_class(header.message_class),
         {:ok, flags} <- encode_header_flags(header.header_flags) do
      {:ok,
       <<header.version::8, class_code::8, flags::16, header.session_ref::32,
         header.epoch_ref::16, header.sequence_ref::64>>}
    end
  end

  defp encode_visible_header!(header) do
    {:ok, encoded} = encode_visible_header(header)
    encoded
  end

  defp encode_protected_body(%__MODULE__{} = envelope) do
    with {:ok, class_specific} <- encode_payload(envelope.payload) do
      body_length =
        if envelope.body_length == nil, do: byte_size(class_specific), else: envelope.body_length

      {:ok,
       <<envelope.body_flags::16, envelope.stream_id::32, body_length::16,
         class_specific::binary>>}
    end
  end

  defp encode_payload(%Payload.Data{} = payload) do
    with :ok <- AckRangeSet.validate_ranges(payload.ack_ranges),
         {:ok, ack_ranges} <-
           AckRangeSet.encode_compact(%AckRangeSet{
             highest_contiguous: 0,
             ranges: payload.ack_ranges
           }) do
      {:ok,
       <<payload.fragment_id::64, payload.fragment_offset::32, payload.fragment_length::16,
         length(payload.ack_ranges)::8, ack_ranges::binary, payload.payload_bytes::binary>>}
    end
  end

  defp encode_payload(%Payload.Ack{} = payload) do
    with :ok <- AckRangeSet.validate_ranges(payload.ack_ranges),
         {:ok, ack_ranges} <-
           AckRangeSet.encode_compact(%AckRangeSet{
             highest_contiguous: 0,
             ranges: payload.ack_ranges
           }) do
      {:ok, <<length(payload.ack_ranges)::8, ack_ranges::binary, payload.hints::binary>>}
    end
  end

  defp encode_payload(%Payload.Control{} = payload) do
    {:ok, <<payload.control_type::8, payload.control_flags::16, payload.body::binary>>}
  end

  defp encode_payload(%Payload.Keepalive{} = payload), do: {:ok, payload.body}

  defp encode_payload(%Payload.Capability{} = payload) do
    {:ok, <<payload.capability_type::8, payload.body::binary>>}
  end

  defp encode_payload(%Payload.Error{} = payload) do
    {:ok, <<payload.error_code::16, payload.detail::binary>>}
  end

  defp decode_payload(
         :data,
         <<fragment_id::64, fragment_offset::32, fragment_length::16, ack_count::8, rest::binary>>
       ) do
    with {:ok, ack_ranges, payload_bytes} <- decode_ack_ranges(ack_count, rest) do
      {:ok,
       %Payload.Data{
         fragment_id: fragment_id,
         fragment_offset: fragment_offset,
         fragment_length: fragment_length,
         ack_ranges: ack_ranges,
         payload_bytes: payload_bytes
       }}
    end
  end

  defp decode_payload(:ack, <<ack_count::8, rest::binary>>) do
    with {:ok, ack_ranges, hints} <- decode_ack_ranges(ack_count, rest) do
      {:ok, %Payload.Ack{ack_ranges: ack_ranges, hints: hints}}
    end
  end

  defp decode_payload(:control, <<control_type::8, control_flags::16, body::binary>>) do
    {:ok, %Payload.Control{control_type: control_type, control_flags: control_flags, body: body}}
  end

  defp decode_payload(:keepalive, body) do
    {:ok, %Payload.Keepalive{body: body}}
  end

  defp decode_payload(:capability, <<capability_type::8, body::binary>>) do
    {:ok, %Payload.Capability{capability_type: capability_type, body: body}}
  end

  defp decode_payload(:error, <<error_code::16, detail::binary>>) do
    {:ok, %Payload.Error{error_code: error_code, detail: detail}}
  end

  defp decode_payload(_message_class, _body), do: {:error, :invalid_payload}

  defp decode_ack_ranges(count, rest) do
    with {:ok, ack_ranges, payload_bytes} <- AckRangeSet.decode_compact(count, rest) do
      {:ok, ack_ranges, payload_bytes}
    end
  end

  defp encode_message_class(class) do
    case Map.fetch(@message_classes, class) do
      {:ok, code} -> {:ok, code}
      :error -> {:error, :unknown_message_class}
    end
  end

  defp decode_message_class(code) do
    case Map.fetch(@message_classes_by_code, code) do
      {:ok, class} -> {:ok, class}
      :error -> {:error, :unknown_message_class}
    end
  end

  defp validate_version(@version), do: :ok
  defp validate_version(_version), do: {:error, :unsupported_version}

  defp encode_header_flags(%{
         more_fragments_hint: more_fragments_hint,
         ack_present_hint: ack_present_hint,
         control_urgent_hint: control_urgent_hint
       }) do
    flags =
      0
      |> set_flag(0, more_fragments_hint)
      |> set_flag(1, ack_present_hint)
      |> set_flag(2, control_urgent_hint)

    {:ok, flags}
  end

  defp encode_header_flags(_flags), do: {:error, :invalid_header_flags}

  defp decode_header_flags(flags) do
    if Bitwise.band(flags, 0xFFF8) != 0 do
      {:error, :reserved_header_flags_set}
    else
      {:ok,
       %{
         more_fragments_hint: flag_set?(flags, 0),
         ack_present_hint: flag_set?(flags, 1),
         control_urgent_hint: flag_set?(flags, 2)
       }}
    end
  end

  defp set_flag(flags, _bit, false), do: flags
  defp set_flag(flags, bit, true), do: Bitwise.bor(flags, Bitwise.bsl(1, bit))

  defp flag_set?(flags, bit), do: Bitwise.band(flags, Bitwise.bsl(1, bit)) != 0
end
