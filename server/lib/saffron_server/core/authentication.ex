defmodule SaffronServer.Core.Authentication.AuthorizationObject do
  @moduledoc """
  Canonical authorization object used during authenticated establishment.
  """

  alias SaffronServer.Core.Binary
  alias SaffronServer.Core.Crypto

  @enforce_keys [
    :authorization_id,
    :service_id,
    :client_public_key,
    :issuer_key_id,
    :not_before,
    :not_after,
    :access_class,
    :feature_flags,
    :revocation_handle
  ]
  defstruct [
    :authorization_id,
    :service_id,
    :client_public_key,
    :issuer_key_id,
    :not_before,
    :not_after,
    :access_class,
    :feature_flags,
    :revocation_handle,
    :signature
  ]

  @type t :: %__MODULE__{
          authorization_id: String.t(),
          service_id: String.t(),
          client_public_key: binary(),
          issuer_key_id: String.t(),
          not_before: non_neg_integer(),
          not_after: non_neg_integer(),
          access_class: non_neg_integer(),
          feature_flags: non_neg_integer(),
          revocation_handle: String.t(),
          signature: binary() | nil
        }

  @spec canonical_prefix(t()) :: binary()
  def canonical_prefix(%__MODULE__{} = object) do
    Binary.fixed_ascii(object.authorization_id, 16) <>
      Binary.fixed_ascii(object.service_id, 16) <>
      object.client_public_key <>
      Binary.fixed_ascii(object.issuer_key_id, 8) <>
      Binary.u64(object.not_before) <>
      Binary.u64(object.not_after) <>
      Binary.u8(object.access_class) <>
      Binary.u32(object.feature_flags) <>
      Binary.fixed_ascii(object.revocation_handle, 16)
  end

  @spec sign(t(), binary()) :: t()
  def sign(%__MODULE__{} = object, issuer_seed) when byte_size(issuer_seed) == 32 do
    %__MODULE__{object | signature: Crypto.ed25519_sign(issuer_seed, canonical_prefix(object))}
  end

  @spec canonical_bytes(t()) :: binary()
  def canonical_bytes(%__MODULE__{signature: signature} = object) when is_binary(signature) do
    canonical_prefix(object) <> Binary.lp(signature)
  end

  @spec decode(binary()) :: {:ok, t()} | {:error, atom()}
  def decode(
        <<authorization_id::binary-size(16), service_id::binary-size(16),
          client_public_key::binary-size(32), issuer_key_id::binary-size(8), not_before::64,
          not_after::64, access_class::8, feature_flags::32, revocation_handle::binary-size(16),
          rest::binary>>
      ) do
    with {:ok, signature, <<>>} <- decode_lp(rest) do
      {:ok,
       %__MODULE__{
         authorization_id: trim_fixed_ascii(authorization_id),
         service_id: trim_fixed_ascii(service_id),
         client_public_key: client_public_key,
         issuer_key_id: trim_fixed_ascii(issuer_key_id),
         not_before: not_before,
         not_after: not_after,
         access_class: access_class,
         feature_flags: feature_flags,
         revocation_handle: trim_fixed_ascii(revocation_handle),
         signature: signature
       }}
    end
  end

  def decode(_bytes), do: {:error, :invalid_authorization_object}

  @spec verify(t(), binary()) :: boolean()
  def verify(%__MODULE__{signature: signature} = object, issuer_public_key)
      when is_binary(signature) and byte_size(issuer_public_key) == 32 do
    Crypto.ed25519_verify(issuer_public_key, canonical_prefix(object), signature)
  end

  defp decode_lp(<<length::16, bytes::binary-size(length), rest::binary>>) do
    {:ok, bytes, rest}
  end

  defp decode_lp(_bytes), do: {:error, :truncated_authorization_signature}

  defp trim_fixed_ascii(value) do
    value
    |> :erlang.iolist_to_binary()
    |> String.trim_trailing(<<0>>)
  end
end

defmodule SaffronServer.Core.Authentication.Establishment do
  @moduledoc """
  Baseline authenticated establishment derivation matching the frozen TODO-01 vectors.
  """

  alias SaffronServer.Core.Authentication.AuthorizationObject
  alias SaffronServer.Config.Provider
  alias SaffronServer.Core.{Binary, Crypto, GatewayRecord}

  defmodule Context do
    @moduledoc """
    Deterministic establishment input context used to derive the baseline
    handshake transcript and traffic material.
    """

    @enforce_keys [
      :version,
      :suite_id,
      :client_key_id,
      :gateway_key_id,
      :issuer_seed,
      :client_seed,
      :gateway_seed,
      :client_ephemeral_private_key,
      :gateway_ephemeral_private_key,
      :authorization_object,
      :transcript_nonce,
      :initial_epoch_ref,
      :recovery_allowed
    ]
    defstruct [
      :version,
      :suite_id,
      :client_key_id,
      :gateway_key_id,
      :issuer_seed,
      :client_seed,
      :gateway_seed,
      :client_ephemeral_private_key,
      :gateway_ephemeral_private_key,
      :authorization_object,
      :transcript_nonce,
      :initial_epoch_ref,
      :recovery_allowed
    ]

    @type t :: %__MODULE__{
            version: pos_integer(),
            suite_id: pos_integer(),
            client_key_id: binary(),
            gateway_key_id: binary(),
            issuer_seed: binary(),
            client_seed: binary(),
            gateway_seed: binary(),
            client_ephemeral_private_key: binary(),
            gateway_ephemeral_private_key: binary(),
            authorization_object: AuthorizationObject.t(),
            transcript_nonce: binary(),
            initial_epoch_ref: non_neg_integer(),
            recovery_allowed: boolean()
          }
  end

  defmodule Result do
    @moduledoc false

    @enforce_keys [
      :issuer_public_key,
      :client_public_key,
      :gateway_public_key,
      :client_ephemeral_public_key,
      :gateway_ephemeral_public_key,
      :authorization_object,
      :client_hello,
      :gateway_hello,
      :client_finish,
      :gateway_finish,
      :handshake_secret,
      :handshake_confirm_secret,
      :traffic_secret_c2g,
      :traffic_secret_g2c,
      :nonce_base_c2g,
      :nonce_base_g2c,
      :mesh_traffic_secret,
      :mesh_nonce_base,
      :session_recovery_secret,
      :exporter_secret,
      :client_confirm,
      :gateway_confirm,
      :gateway_signature_input,
      :gateway_signature,
      :client_signature_input,
      :client_signature
    ]
    defstruct [
      :issuer_public_key,
      :client_public_key,
      :gateway_public_key,
      :client_ephemeral_public_key,
      :gateway_ephemeral_public_key,
      :authorization_object,
      :client_hello,
      :gateway_hello,
      :client_finish,
      :gateway_finish,
      :handshake_secret,
      :handshake_confirm_secret,
      :traffic_secret_c2g,
      :traffic_secret_g2c,
      :nonce_base_c2g,
      :nonce_base_g2c,
      :mesh_traffic_secret,
      :mesh_nonce_base,
      :session_recovery_secret,
      :exporter_secret,
      :client_confirm,
      :gateway_confirm,
      :gateway_signature_input,
      :gateway_signature,
      :client_signature_input,
      :client_signature
    ]
  end

  defmodule TrustBinding do
    @moduledoc """
    Explicit bootstrap-derived trust context for one owner-side establishment
    attempt.
    """

    @enforce_keys [
      :gateway_id,
      :service_id,
      :issuer_scope,
      :issuer_key_id,
      :issuer_public_key,
      :bootstrap_record_id,
      :bootstrap_subject_id,
      :gateway_record
    ]
    defstruct [
      :gateway_id,
      :service_id,
      :issuer_scope,
      :issuer_key_id,
      :issuer_public_key,
      :bootstrap_record_id,
      :bootstrap_subject_id,
      :gateway_record
    ]

    @type t :: %__MODULE__{
            gateway_id: binary(),
            service_id: binary(),
            issuer_scope: binary(),
            issuer_key_id: binary(),
            issuer_public_key: binary(),
            bootstrap_record_id: binary(),
            bootstrap_subject_id: binary(),
            gateway_record: GatewayRecord.t()
          }
  end

  defmodule ServerConfig do
    @moduledoc """
    Server-side establishment configuration used while accepting a client hello.
    """

    @enforce_keys [
      :version,
      :suite_id,
      :gateway_id,
      :gateway_key_id,
      :gateway_seed,
      :issuer_scope,
      :issuer_key_id,
      :issuer_public_key,
      :service_id,
      :trust_binding,
      :initial_epoch_ref,
      :recovery_allowed
    ]
    defstruct [
      :version,
      :suite_id,
      :gateway_id,
      :gateway_key_id,
      :gateway_seed,
      :issuer_scope,
      :issuer_key_id,
      :issuer_public_key,
      :service_id,
      :trust_binding,
      :initial_epoch_ref,
      :recovery_allowed,
      now_unix: nil
    ]

    @type t :: %__MODULE__{
            version: pos_integer(),
            suite_id: pos_integer(),
            gateway_id: binary(),
            gateway_key_id: binary(),
            gateway_seed: binary(),
            issuer_scope: binary(),
            issuer_key_id: binary(),
            issuer_public_key: binary(),
            service_id: binary(),
            trust_binding: TrustBinding.t(),
            initial_epoch_ref: non_neg_integer(),
            recovery_allowed: boolean(),
            now_unix: non_neg_integer() | nil
          }
  end

  defmodule ClientHello do
    @moduledoc false

    @enforce_keys [
      :version,
      :suite_id,
      :client_ephemeral_public_key,
      :authorization_encoding_type,
      :authorization_bytes,
      :authorization_object,
      :transcript_nonce
    ]
    defstruct [
      :version,
      :suite_id,
      :client_ephemeral_public_key,
      :authorization_encoding_type,
      :authorization_bytes,
      :authorization_object,
      :transcript_nonce
    ]
  end

  defmodule GatewayHello do
    @moduledoc false

    @enforce_keys [
      :version,
      :suite_id,
      :gateway_ephemeral_public_key,
      :gateway_key_id,
      :gateway_signature,
      :recovery_allowed
    ]
    defstruct [
      :version,
      :suite_id,
      :gateway_ephemeral_public_key,
      :gateway_key_id,
      :gateway_signature,
      :recovery_allowed
    ]
  end

  defmodule ClientFinish do
    @moduledoc false

    @enforce_keys [:version, :client_key_id, :client_signature, :client_confirm]
    defstruct [:version, :client_key_id, :client_signature, :client_confirm]
  end

  defmodule GatewayFinish do
    @moduledoc false

    @enforce_keys [
      :version,
      :gateway_key_id,
      :gateway_confirm,
      :initial_epoch_ref,
      :recovery_allowed,
      :exporter_prefix
    ]
    defstruct [
      :version,
      :gateway_key_id,
      :gateway_confirm,
      :initial_epoch_ref,
      :recovery_allowed,
      :exporter_prefix
    ]
  end

  defmodule Pending do
    @moduledoc false

    @enforce_keys [
      :pending_ref,
      :server_config,
      :client_hello,
      :client_hello_bytes,
      :gateway_hello,
      :gateway_hello_bytes,
      :authorization_object,
      :client_public_key,
      :gateway_public_key,
      :gateway_ephemeral_private_key,
      :gateway_ephemeral_public_key,
      :handshake_confirm_secret,
      :traffic_secret_c2g,
      :traffic_secret_g2c,
      :nonce_base_c2g,
      :nonce_base_g2c,
      :mesh_traffic_secret,
      :mesh_nonce_base,
      :session_recovery_secret,
      :exporter_secret
    ]
    defstruct [
      :pending_ref,
      :server_config,
      :client_hello,
      :client_hello_bytes,
      :gateway_hello,
      :gateway_hello_bytes,
      :authorization_object,
      :client_public_key,
      :gateway_public_key,
      :gateway_ephemeral_private_key,
      :gateway_ephemeral_public_key,
      :handshake_secret,
      :handshake_confirm_secret,
      :traffic_secret_c2g,
      :traffic_secret_g2c,
      :nonce_base_c2g,
      :nonce_base_g2c,
      :mesh_traffic_secret,
      :mesh_nonce_base,
      :session_recovery_secret,
      :exporter_secret
    ]
  end

  defmodule ServerResult do
    @moduledoc false

    @enforce_keys [
      :session_ref,
      :pending_ref,
      :client_key_id,
      :authorization_object,
      :client_hello_bytes,
      :gateway_hello_bytes,
      :client_finish_bytes,
      :gateway_finish_bytes,
      :bootstrap_record_id,
      :initial_epoch_ref,
      :recovery_allowed,
      :traffic_secret_c2g,
      :traffic_secret_g2c,
      :nonce_base_c2g,
      :nonce_base_g2c,
      :mesh_traffic_secret,
      :mesh_nonce_base,
      :session_recovery_secret,
      :exporter_secret
    ]
    defstruct [
      :session_ref,
      :pending_ref,
      :client_key_id,
      :authorization_object,
      :client_hello_bytes,
      :gateway_hello_bytes,
      :client_finish_bytes,
      :gateway_finish_bytes,
      :bootstrap_record_id,
      :initial_epoch_ref,
      :recovery_allowed,
      :traffic_secret_c2g,
      :traffic_secret_g2c,
      :nonce_base_c2g,
      :nonce_base_g2c,
      :mesh_traffic_secret,
      :mesh_nonce_base,
      :session_recovery_secret,
      :exporter_secret
    ]
  end

  @spec derive(Context.t()) :: Result.t()
  def derive(%Context{} = context) do
    issuer_public_key = Crypto.ed25519_public_from_seed(context.issuer_seed)
    client_public_key = Crypto.ed25519_public_from_seed(context.client_seed)
    gateway_public_key = Crypto.ed25519_public_from_seed(context.gateway_seed)

    client_ephemeral_public_key =
      Crypto.x25519_public_from_private(context.client_ephemeral_private_key)

    gateway_ephemeral_public_key =
      Crypto.x25519_public_from_private(context.gateway_ephemeral_private_key)

    authorization_object =
      context.authorization_object
      |> Map.put(:client_public_key, client_public_key)
      |> AuthorizationObject.sign(context.issuer_seed)

    authorization_bytes = AuthorizationObject.canonical_bytes(authorization_object)

    client_hello =
      Binary.u8(context.version) <>
        Binary.u16(context.suite_id) <>
        client_ephemeral_public_key <>
        Binary.u8(1) <>
        Binary.lp(authorization_bytes) <>
        context.transcript_nonce

    gateway_signature_input =
      Crypto.sha256(
        client_hello <>
          Binary.u8(context.version) <>
          Binary.u16(context.suite_id) <>
          gateway_ephemeral_public_key <>
          Binary.lp(context.gateway_key_id)
      )

    gateway_signature = Crypto.ed25519_sign(context.gateway_seed, gateway_signature_input)

    gateway_hello =
      Binary.u8(context.version) <>
        Binary.u16(context.suite_id) <>
        gateway_ephemeral_public_key <>
        Binary.lp(context.gateway_key_id) <>
        Binary.lp(gateway_signature) <>
        Binary.u8(if(context.recovery_allowed, do: 1, else: 0))

    client_signature_input =
      Crypto.sha256(
        client_hello <>
          gateway_hello <>
          Binary.u8(context.version) <>
          Binary.lp(context.client_key_id)
      )

    client_signature = Crypto.ed25519_sign(context.client_seed, client_signature_input)

    shared_secret =
      Crypto.x25519_shared_secret(
        context.client_ephemeral_private_key,
        gateway_ephemeral_public_key
      )

    transcript_hash_2 = Crypto.sha256(client_hello <> gateway_hello)

    base_ikm =
      shared_secret <>
        transcript_hash_2 <>
        client_public_key <>
        gateway_public_key <>
        Binary.u8(context.version) <>
        Binary.u16(context.suite_id)

    handshake_secret = Crypto.hkdf(base_ikm, "saffron/handshake", 32)
    handshake_confirm_secret = Crypto.hkdf(base_ikm, "saffron/handshake-confirm", 32)
    traffic_secret_c2g = Crypto.hkdf(base_ikm, "saffron/traffic-c2g", 32)
    traffic_secret_g2c = Crypto.hkdf(base_ikm, "saffron/traffic-g2c", 32)
    nonce_base_c2g = Crypto.hkdf(base_ikm, "saffron/nonce-c2g", 12)
    nonce_base_g2c = Crypto.hkdf(base_ikm, "saffron/nonce-g2c", 12)
    mesh_traffic_secret = Crypto.hkdf(base_ikm, "saffron/mesh-traffic", 32)
    mesh_nonce_base = Crypto.hkdf(base_ikm, "saffron/mesh-nonce", 12)
    session_recovery_secret = Crypto.hkdf(base_ikm, "saffron/recovery", 32)
    exporter_secret = Crypto.hkdf(base_ikm, "saffron/exporter", 32)

    client_confirm =
      Crypto.hmac_sha256(handshake_confirm_secret, "client-finish" <> transcript_hash_2)
      |> binary_part(0, 16)

    client_finish =
      Binary.u8(context.version) <>
        Binary.lp(context.client_key_id) <>
        Binary.lp(client_signature) <>
        client_confirm

    transcript_hash_3 = Crypto.sha256(client_hello <> gateway_hello <> client_finish)

    gateway_confirm =
      Crypto.hmac_sha256(handshake_confirm_secret, "gateway-finish" <> transcript_hash_3)
      |> binary_part(0, 16)

    gateway_finish =
      Binary.u8(context.version) <>
        Binary.lp(context.gateway_key_id) <>
        gateway_confirm <>
        Binary.u16(context.initial_epoch_ref) <>
        Binary.u8(if(context.recovery_allowed, do: 1, else: 0)) <>
        Binary.lp(binary_part(exporter_secret, 0, 16))

    %Result{
      issuer_public_key: issuer_public_key,
      client_public_key: client_public_key,
      gateway_public_key: gateway_public_key,
      client_ephemeral_public_key: client_ephemeral_public_key,
      gateway_ephemeral_public_key: gateway_ephemeral_public_key,
      authorization_object: authorization_object,
      client_hello: client_hello,
      gateway_hello: gateway_hello,
      client_finish: client_finish,
      gateway_finish: gateway_finish,
      handshake_secret: handshake_secret,
      handshake_confirm_secret: handshake_confirm_secret,
      traffic_secret_c2g: traffic_secret_c2g,
      traffic_secret_g2c: traffic_secret_g2c,
      nonce_base_c2g: nonce_base_c2g,
      nonce_base_g2c: nonce_base_g2c,
      mesh_traffic_secret: mesh_traffic_secret,
      mesh_nonce_base: mesh_nonce_base,
      session_recovery_secret: session_recovery_secret,
      exporter_secret: exporter_secret,
      client_confirm: client_confirm,
      gateway_confirm: gateway_confirm,
      gateway_signature_input: gateway_signature_input,
      gateway_signature: gateway_signature,
      client_signature_input: client_signature_input,
      client_signature: client_signature
    }
  end

  @spec verify(Result.t()) :: :ok | {:error, atom()}
  def verify(%Result{} = result) do
    cond do
      not AuthorizationObject.verify(result.authorization_object, result.issuer_public_key) ->
        {:error, :invalid_authorization_signature}

      not Crypto.ed25519_verify(
        result.gateway_public_key,
        result.gateway_signature_input,
        result.gateway_signature
      ) ->
        {:error, :invalid_gateway_signature}

      not Crypto.ed25519_verify(
        result.client_public_key,
        result.client_signature_input,
        result.client_signature
      ) ->
        {:error, :invalid_client_signature}

      true ->
        :ok
    end
  end

  @spec parse_client_hello(binary()) :: {:ok, ClientHello.t()} | {:error, atom()}
  def parse_client_hello(
        <<version::8, suite_id::16, client_ephemeral_public_key::binary-size(32),
          authorization_encoding_type::8, rest::binary>>
      ) do
    with {:ok, authorization_bytes, transcript_nonce} <- decode_lp_exact(rest, 16),
         {:ok, authorization_object} <- AuthorizationObject.decode(authorization_bytes) do
      {:ok,
       %ClientHello{
         version: version,
         suite_id: suite_id,
         client_ephemeral_public_key: client_ephemeral_public_key,
         authorization_encoding_type: authorization_encoding_type,
         authorization_bytes: authorization_bytes,
         authorization_object: authorization_object,
         transcript_nonce: transcript_nonce
       }}
    end
  end

  def parse_client_hello(_bytes), do: {:error, :invalid_client_hello}

  @spec parse_gateway_hello(binary()) :: {:ok, GatewayHello.t()} | {:error, atom()}
  def parse_gateway_hello(
        <<version::8, suite_id::16, gateway_ephemeral_public_key::binary-size(32), rest::binary>>
      ) do
    with {:ok, gateway_key_id, rest} <- decode_lp(rest),
         {:ok, gateway_signature, rest} <- decode_lp(rest),
         <<recovery_allowed::8>> <- rest do
      {:ok,
       %GatewayHello{
         version: version,
         suite_id: suite_id,
         gateway_ephemeral_public_key: gateway_ephemeral_public_key,
         gateway_key_id: gateway_key_id,
         gateway_signature: gateway_signature,
         recovery_allowed: recovery_allowed == 1
       }}
    else
      _ -> {:error, :invalid_gateway_hello}
    end
  end

  @spec parse_client_finish(binary()) :: {:ok, ClientFinish.t()} | {:error, atom()}
  def parse_client_finish(<<version::8, rest::binary>>) do
    with {:ok, client_key_id, rest} <- decode_lp(rest),
         {:ok, client_signature, rest} <- decode_lp(rest),
         <<client_confirm::binary-size(16)>> <- rest do
      {:ok,
       %ClientFinish{
         version: version,
         client_key_id: client_key_id,
         client_signature: client_signature,
         client_confirm: client_confirm
       }}
    else
      _ -> {:error, :invalid_client_finish}
    end
  end

  def parse_client_finish(_bytes), do: {:error, :invalid_client_finish}

  @spec parse_gateway_finish(binary()) :: {:ok, GatewayFinish.t()} | {:error, atom()}
  def parse_gateway_finish(<<version::8, rest::binary>>) do
    with {:ok, gateway_key_id, rest} <- decode_lp(rest),
         <<gateway_confirm::binary-size(16), initial_epoch_ref::16, recovery_allowed::8,
           rest::binary>> <- rest,
         {:ok, exporter_prefix, <<>>} <- decode_lp(rest) do
      {:ok,
       %GatewayFinish{
         version: version,
         gateway_key_id: gateway_key_id,
         gateway_confirm: gateway_confirm,
         initial_epoch_ref: initial_epoch_ref,
         recovery_allowed: recovery_allowed == 1,
         exporter_prefix: exporter_prefix
       }}
    else
      _ -> {:error, :invalid_gateway_finish}
    end
  end

  def parse_gateway_finish(_bytes), do: {:error, :invalid_gateway_finish}

  @spec build_client_finish(Context.t(), binary()) :: {:ok, binary()} | {:error, atom()}
  def build_client_finish(%Context{} = context, gateway_hello_bytes) do
    with {:ok, gateway_hello} <- parse_gateway_hello(gateway_hello_bytes),
         true <- gateway_hello.version == context.version || {:error, :version_mismatch},
         true <- gateway_hello.suite_id == context.suite_id || {:error, :suite_mismatch},
         client_hello <- derive(context).client_hello,
         gateway_signature_input <-
           Crypto.sha256(
             client_hello <>
               Binary.u8(context.version) <>
               Binary.u16(context.suite_id) <>
               gateway_hello.gateway_ephemeral_public_key <>
               Binary.lp(context.gateway_key_id)
           ),
         gateway_public_key <- Crypto.ed25519_public_from_seed(context.gateway_seed),
         true <-
           Crypto.ed25519_verify(
             gateway_public_key,
             gateway_signature_input,
             gateway_hello.gateway_signature
           ) || {:error, :invalid_gateway_signature},
         client_signature_input <-
           Crypto.sha256(
             client_hello <>
               gateway_hello_bytes <>
               Binary.u8(context.version) <> Binary.lp(context.client_key_id)
           ),
         client_signature <- Crypto.ed25519_sign(context.client_seed, client_signature_input),
         client_public_key <- Crypto.ed25519_public_from_seed(context.client_seed),
         shared_secret <-
           Crypto.x25519_shared_secret(
             context.client_ephemeral_private_key,
             gateway_hello.gateway_ephemeral_public_key
           ),
         transcript_hash_2 <- Crypto.sha256(client_hello <> gateway_hello_bytes),
         base_ikm <-
           shared_secret <>
             transcript_hash_2 <>
             client_public_key <>
             gateway_public_key <>
             Binary.u8(context.version) <>
             Binary.u16(context.suite_id),
         handshake_confirm_secret <- Crypto.hkdf(base_ikm, "saffron/handshake-confirm", 32),
         client_confirm <-
           Crypto.hmac_sha256(handshake_confirm_secret, "client-finish" <> transcript_hash_2)
           |> binary_part(0, 16) do
      {:ok,
       Binary.u8(context.version) <>
         Binary.lp(context.client_key_id) <>
         Binary.lp(client_signature) <>
         client_confirm}
    else
      false -> {:error, :invalid_gateway_signature}
      error -> error
    end
  end

  @spec start_server(ServerConfig.t(), binary()) ::
          {:ok, Pending.t(), binary()} | {:error, atom()}
  def start_server(%ServerConfig{} = config, client_hello_bytes) do
    with {:ok, client_hello} <- parse_client_hello(client_hello_bytes),
         :ok <- validate_trust_binding(config),
         true <- client_hello.version == config.version || {:error, :version_mismatch},
         true <- client_hello.suite_id == config.suite_id || {:error, :suite_mismatch},
         true <-
           client_hello.authorization_encoding_type == 1 ||
             {:error, :unsupported_authorization_encoding},
         :ok <- validate_authorization(client_hello.authorization_object, config) do
      gateway_ephemeral_private_key = :crypto.strong_rand_bytes(32)

      gateway_ephemeral_public_key =
        Crypto.x25519_public_from_private(gateway_ephemeral_private_key)

      gateway_signature_input =
        Crypto.sha256(
          client_hello_bytes <>
            Binary.u8(config.version) <>
            Binary.u16(config.suite_id) <>
            gateway_ephemeral_public_key <>
            Binary.lp(config.gateway_key_id)
        )

      gateway_signature = Crypto.ed25519_sign(config.gateway_seed, gateway_signature_input)

      gateway_hello_bytes =
        Binary.u8(config.version) <>
          Binary.u16(config.suite_id) <>
          gateway_ephemeral_public_key <>
          Binary.lp(config.gateway_key_id) <>
          Binary.lp(gateway_signature) <>
          Binary.u8(if(config.recovery_allowed, do: 1, else: 0))

      gateway_public_key = Crypto.ed25519_public_from_seed(config.gateway_seed)

      shared_secret =
        Crypto.x25519_shared_secret(
          gateway_ephemeral_private_key,
          client_hello.client_ephemeral_public_key
        )

      transcript_hash_2 = Crypto.sha256(client_hello_bytes <> gateway_hello_bytes)

      base_ikm =
        shared_secret <>
          transcript_hash_2 <>
          client_hello.authorization_object.client_public_key <>
          gateway_public_key <>
          Binary.u8(config.version) <>
          Binary.u16(config.suite_id)

      pending_ref =
        transcript_hash_2
        |> binary_part(0, 8)
        |> :binary.decode_unsigned()

      pending = %Pending{
        pending_ref: pending_ref,
        server_config: config,
        client_hello: client_hello,
        client_hello_bytes: client_hello_bytes,
        gateway_hello: %GatewayHello{
          version: config.version,
          suite_id: config.suite_id,
          gateway_ephemeral_public_key: gateway_ephemeral_public_key,
          gateway_key_id: config.gateway_key_id,
          gateway_signature: gateway_signature,
          recovery_allowed: config.recovery_allowed
        },
        gateway_hello_bytes: gateway_hello_bytes,
        authorization_object: client_hello.authorization_object,
        client_public_key: client_hello.authorization_object.client_public_key,
        gateway_public_key: gateway_public_key,
        gateway_ephemeral_private_key: gateway_ephemeral_private_key,
        gateway_ephemeral_public_key: gateway_ephemeral_public_key,
        handshake_secret: Crypto.hkdf(base_ikm, "saffron/handshake", 32),
        handshake_confirm_secret: Crypto.hkdf(base_ikm, "saffron/handshake-confirm", 32),
        traffic_secret_c2g: Crypto.hkdf(base_ikm, "saffron/traffic-c2g", 32),
        traffic_secret_g2c: Crypto.hkdf(base_ikm, "saffron/traffic-g2c", 32),
        nonce_base_c2g: Crypto.hkdf(base_ikm, "saffron/nonce-c2g", 12),
        nonce_base_g2c: Crypto.hkdf(base_ikm, "saffron/nonce-g2c", 12),
        mesh_traffic_secret: Crypto.hkdf(base_ikm, "saffron/mesh-traffic", 32),
        mesh_nonce_base: Crypto.hkdf(base_ikm, "saffron/mesh-nonce", 12),
        session_recovery_secret: Crypto.hkdf(base_ikm, "saffron/recovery", 32),
        exporter_secret: Crypto.hkdf(base_ikm, "saffron/exporter", 32)
      }

      {:ok, pending, gateway_hello_bytes}
    end
  end

  @spec complete_server(Pending.t(), binary()) :: {:ok, ServerResult.t()} | {:error, atom()}
  def complete_server(%Pending{} = pending, client_finish_bytes) do
    with {:ok, client_finish} <- parse_client_finish(client_finish_bytes),
         true <-
           client_finish.version == pending.server_config.version || {:error, :version_mismatch},
         client_signature_input <-
           Crypto.sha256(
             pending.client_hello_bytes <>
               pending.gateway_hello_bytes <>
               Binary.u8(pending.server_config.version) <>
               Binary.lp(client_finish.client_key_id)
           ),
         true <-
           Crypto.ed25519_verify(
             pending.client_public_key,
             client_signature_input,
             client_finish.client_signature
           ) || {:error, :invalid_client_signature},
         transcript_hash_2 <-
           Crypto.sha256(pending.client_hello_bytes <> pending.gateway_hello_bytes),
         expected_confirm <-
           Crypto.hmac_sha256(
             pending.handshake_confirm_secret,
             "client-finish" <> transcript_hash_2
           )
           |> binary_part(0, 16),
         true <-
           expected_confirm == client_finish.client_confirm || {:error, :invalid_client_confirm},
         transcript_hash_3 <-
           Crypto.sha256(
             pending.client_hello_bytes <> pending.gateway_hello_bytes <> client_finish_bytes
           ),
         gateway_confirm <-
           Crypto.hmac_sha256(
             pending.handshake_confirm_secret,
             "gateway-finish" <> transcript_hash_3
           )
           |> binary_part(0, 16),
         gateway_finish_bytes <-
           Binary.u8(pending.server_config.version) <>
             Binary.lp(pending.server_config.gateway_key_id) <>
             gateway_confirm <>
             Binary.u16(pending.server_config.initial_epoch_ref) <>
             Binary.u8(if(pending.server_config.recovery_allowed, do: 1, else: 0)) <>
             Binary.lp(binary_part(pending.exporter_secret, 0, 16)) do
      session_ref =
        Crypto.sha256(transcript_hash_3 <> pending.exporter_secret)
        |> binary_part(0, 4)
        |> :binary.decode_unsigned()

      {:ok,
       %ServerResult{
         session_ref: session_ref,
         pending_ref: pending.pending_ref,
         client_key_id: client_finish.client_key_id,
         authorization_object: pending.authorization_object,
         client_hello_bytes: pending.client_hello_bytes,
         gateway_hello_bytes: pending.gateway_hello_bytes,
         client_finish_bytes: client_finish_bytes,
         gateway_finish_bytes: gateway_finish_bytes,
         bootstrap_record_id: pending.server_config.trust_binding.bootstrap_record_id,
         initial_epoch_ref: pending.server_config.initial_epoch_ref,
         recovery_allowed: pending.server_config.recovery_allowed,
         traffic_secret_c2g: pending.traffic_secret_c2g,
         traffic_secret_g2c: pending.traffic_secret_g2c,
         nonce_base_c2g: pending.nonce_base_c2g,
         nonce_base_g2c: pending.nonce_base_g2c,
         mesh_traffic_secret: pending.mesh_traffic_secret,
         mesh_nonce_base: pending.mesh_nonce_base,
         session_recovery_secret: pending.session_recovery_secret,
         exporter_secret: pending.exporter_secret
       }}
    else
      false -> {:error, :invalid_client_confirm}
      error -> error
    end
  end

  defp validate_authorization(%AuthorizationObject{} = object, %ServerConfig{} = config) do
    now_unix = config.now_unix || System.system_time(:second)
    %TrustBinding{} = trust_binding = config.trust_binding

    cond do
      object.service_id != trust_binding.service_id ->
        {:error, :service_mismatch}

      not fixed_id_matches?(object.issuer_key_id, trust_binding.issuer_key_id, 8) ->
        {:error, :issuer_key_mismatch}

      object.not_before > now_unix or object.not_after < now_unix ->
        {:error, :authorization_not_current}

      Provider.authorization_revoked?(object.revocation_handle) ->
        {:error, :authorization_revoked}

      not AuthorizationObject.verify(object, trust_binding.issuer_public_key) ->
        {:error, :invalid_authorization_signature}

      true ->
        :ok
    end
  end

  defp validate_trust_binding(
         %ServerConfig{trust_binding: %TrustBinding{} = trust_binding} = config
       ) do
    cond do
      trust_binding.gateway_id != config.gateway_id ->
        {:error, :gateway_identity_mismatch}

      trust_binding.service_id != config.service_id ->
        {:error, :service_mismatch}

      trust_binding.issuer_scope != config.issuer_scope ->
        {:error, :issuer_scope_mismatch}

      not fixed_id_matches?(trust_binding.issuer_key_id, config.issuer_key_id, 8) ->
        {:error, :issuer_key_mismatch}

      trust_binding.issuer_public_key != config.issuer_public_key ->
        {:error, :issuer_public_key_mismatch}

      trust_binding.gateway_record.gateway_id != trust_binding.gateway_id ->
        {:error, :gateway_identity_mismatch}

      trust_binding.gateway_record.service_id != trust_binding.service_id ->
        {:error, :service_mismatch}

      true ->
        :ok
    end
  end

  defp validate_trust_binding(%ServerConfig{trust_binding: nil}),
    do: {:error, :missing_trust_binding}

  defp decode_lp(<<length::16, value::binary-size(length), rest::binary>>) do
    {:ok, value, rest}
  end

  defp decode_lp(_bytes), do: {:error, :truncated_length_prefixed_field}

  defp decode_lp_exact(bytes, trailing_size) when byte_size(bytes) >= 2 + trailing_size do
    with {:ok, value, rest} <- decode_lp(bytes),
         true <- byte_size(rest) == trailing_size || {:error, :invalid_trailing_size} do
      {:ok, value, rest}
    end
  end

  defp decode_lp_exact(_bytes, _trailing_size), do: {:error, :truncated_length_prefixed_field}

  defp fixed_id_matches?(left, right, width) when is_binary(left) and is_binary(right) do
    Binary.fixed_ascii(left, width) == Binary.fixed_ascii(right, width)
  end
end
