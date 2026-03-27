defmodule SaffronServer.Bootstrap do
  @moduledoc """
  Authenticated bootstrap policy object used to authorize service identity,
  gateway candidates, and profile/carrier policy before session establishment.

  The server uses this module as a bounded runtime view over the bootstrap
  schema. It accepts canonical bootstrap bytes, JSON bytes, or already-parsed
  maps, verifies the signed policy object, and exposes the small set of policy
  checks the owner gateway needs at runtime.
  """

  alias SaffronServer.Config.Profile
  alias SaffronServer.Core.Crypto
  alias SaffronServer.Core.GatewayRecord

  @canonical_payload_order [
    "bootstrap_notes",
    "network_rules",
    "gateway_list",
    "gateway_priority_list",
    "path_diversity_hints",
    "feature_flags",
    "profile_allowlist",
    "profile_default",
    "replacement_hint",
    "service_id",
    "trusted_keys"
  ]

  @envelope_order [
    "record_id",
    "record_version",
    "issued_at",
    "bootstrap_issuer_id",
    "not_after",
    "not_before",
    "subject_id"
  ]

  @signature_order ["algorithm_id", "key_id", "signature_value", "signer_id"]
  @trusted_key_order ["algorithm_id", "key_id", "public_key_hex"]
  @gateway_record_order [
    "gateway_id",
    "service_id",
    "path_family_set",
    "priority_class",
    "validity_hint",
    "region_hint",
    "replacement_group",
    "capacity_hint",
    "operator_hint"
  ]

  @profile_order %{
    "P-SCARCE" => 0,
    "P-STEADY" => 1,
    "P-OPPORTUNISTIC" => 2
  }

  @carrier_order %{
    "web-encrypted" => 0,
    "dns-encrypted" => 1,
    "dns-plain-emergency" => 2
  }

  @uri_scheme_prefix "saffron://"

  @path_family_order %{
    "dns-ingress" => 0,
    "dns-encrypted" => 1,
    "web-encrypted" => 2
  }

  defmodule Envelope do
    @moduledoc """
    Signed bootstrap envelope metadata.
    """

    @enforce_keys [
      :record_version,
      :record_id,
      :issued_at,
      :not_before,
      :not_after,
      :bootstrap_issuer_id,
      :subject_id
    ]
    defstruct [
      :record_version,
      :record_id,
      :issued_at,
      :not_before,
      :not_after,
      :bootstrap_issuer_id,
      :subject_id
    ]

    @type t :: %__MODULE__{
            record_version: pos_integer(),
            record_id: String.t(),
            issued_at: non_neg_integer(),
            not_before: non_neg_integer(),
            not_after: non_neg_integer(),
            bootstrap_issuer_id: String.t(),
            subject_id: String.t()
          }
  end

  defmodule TrustedKey do
    @moduledoc """
    Trusted verification key published by bootstrap policy.
    """

    @enforce_keys [:key_id, :algorithm_id, :public_key]
    defstruct [:key_id, :algorithm_id, :public_key]

    @type t :: %__MODULE__{
            key_id: String.t(),
            algorithm_id: String.t(),
            public_key: binary()
          }
  end

  defmodule Payload do
    @moduledoc """
    Active policy body from bootstrap data.
    """

    @enforce_keys [
      :service_id,
      :trusted_keys,
      :gateway_list,
      :profile_default,
      :profile_allowlist,
      :network_rules,
      :feature_flags
    ]
    defstruct [
      :service_id,
      :trusted_keys,
      :gateway_list,
      :profile_default,
      :profile_allowlist,
      :network_rules,
      :feature_flags,
      :gateway_priority_list,
      :path_diversity_hints,
      :bootstrap_notes,
      :replacement_hint
    ]

    @type t :: %__MODULE__{
            service_id: String.t(),
            trusted_keys: [TrustedKey.t()],
            gateway_list: [GatewayRecord.t()],
            profile_default: String.t(),
            profile_allowlist: [String.t()],
            network_rules: map(),
            feature_flags: map(),
            gateway_priority_list: [String.t()] | nil,
            path_diversity_hints: map() | nil,
            bootstrap_notes: String.t() | nil,
            replacement_hint: map() | nil
          }
  end

  defmodule Signature do
    @moduledoc """
    One bootstrap signature entry over the canonical signing input.
    """

    @enforce_keys [:signer_id, :algorithm_id, :key_id]
    defstruct [:signer_id, :algorithm_id, :key_id, :signature_value]

    @type t :: %__MODULE__{
            signer_id: String.t(),
            algorithm_id: String.t(),
            key_id: String.t(),
            signature_value: binary() | nil
          }
  end

  @enforce_keys [:envelope, :payload, :signatures, :signing_input, :canonical_bytes]
  defstruct [:envelope, :payload, :signatures, :signing_input, :canonical_bytes]

  @type t :: %__MODULE__{
          envelope: Envelope.t(),
          payload: Payload.t(),
          signatures: [Signature.t()],
          signing_input: binary(),
          canonical_bytes: binary()
        }

  @type trusted_signer :: %{
          signer_id: String.t(),
          algorithm_id: String.t(),
          key_id: String.t(),
          public_key: binary()
        }

  @spec from_source(map() | binary(), keyword()) :: {:ok, t()} | {:error, atom()}
  def from_source(source, opts \\ [])

  def from_source(bytes, opts) when is_binary(bytes) do
    with {:ok, canonical_bytes} <- canonical_bytes_from_source(bytes) do
      case Jason.decode(canonical_bytes) do
        {:ok, decoded} -> from_source(decoded, opts)
        _ -> {:error, :invalid_bootstrap_encoding}
      end
    else
      {:error, reason} -> {:error, reason}
    end
  end

  def from_source(%{} = input, opts) do
    with {:ok, envelope} <-
           normalize_envelope(Map.get(input, "envelope") || Map.get(input, :envelope)),
         {:ok, payload} <-
           normalize_payload(Map.get(input, "payload") || Map.get(input, :payload)),
         {:ok, signatures} <-
           normalize_signatures(Map.get(input, "signatures") || Map.get(input, :signatures)),
         signing_input <- canonical_signing_input_bytes(envelope, payload),
         signatures <- maybe_sign(signatures, signing_input, opts),
         record <- build_record(envelope, payload, signatures, signing_input),
         :ok <- validate(record, opts) do
      {:ok, record}
    end
  end

  def from_source(_source, _opts), do: {:error, :invalid_bootstrap_source}

  @spec from_source!(map() | binary(), keyword()) :: t()
  def from_source!(source, opts \\ []) do
    case from_source(source, opts) do
      {:ok, record} -> record
      {:error, reason} -> raise ArgumentError, "invalid bootstrap source: #{inspect(reason)}"
    end
  end

  @spec uri(t()) :: String.t()
  def uri(%__MODULE__{canonical_bytes: canonical_bytes}) when is_binary(canonical_bytes) do
    @uri_scheme_prefix <> Base.url_encode64(canonical_bytes, padding: false)
  end

  @spec canonical_bytes_from_uri(String.t()) :: {:ok, binary()} | {:error, atom()}
  def canonical_bytes_from_uri(@uri_scheme_prefix <> payload) when byte_size(payload) > 0 do
    case Base.url_decode64(payload, padding: false) do
      {:ok, canonical_bytes} -> {:ok, canonical_bytes}
      :error -> {:error, :invalid_bootstrap_uri_payload}
    end
  end

  def canonical_bytes_from_uri(@uri_scheme_prefix), do: {:error, :invalid_bootstrap_uri}
  def canonical_bytes_from_uri(_value), do: {:error, :invalid_bootstrap_uri}

  @spec canonical_payload_key_order() :: [String.t()]
  def canonical_payload_key_order, do: @canonical_payload_order

  @spec profile_default_id(t()) :: Profile.profile_id()
  def profile_default_id(%__MODULE__{payload: %Payload{profile_default: profile_default}}) do
    profile_from_string!(profile_default)
  end

  @spec profile_allowed?(t(), Profile.profile_id()) :: boolean()
  def profile_allowed?(%__MODULE__{payload: %Payload{profile_allowlist: allowlist}}, profile_id) do
    case profile_to_string(profile_id) do
      nil -> false
      value -> value in allowlist
    end
  end

  @spec carrier_allowed?(t(), String.t()) :: boolean()
  def carrier_allowed?(%__MODULE__{payload: %Payload{network_rules: rules}}, carrier) do
    carrier in Map.get(rules, "carrier_allowlist", [])
  end

  @spec gateway_authorized?(t(), String.t(), String.t()) :: boolean()
  def gateway_authorized?(
        %__MODULE__{payload: %Payload{gateway_list: gateways}},
        gateway_id,
        service_id
      ) do
    Enum.any?(gateways, fn gateway ->
      gateway.gateway_id == gateway_id and gateway.service_id == service_id
    end)
  end

  @spec gateway_record(t(), String.t(), String.t()) ::
          {:ok, GatewayRecord.t()} | {:error, :bootstrap_gateway_not_authorized}
  def gateway_record(
        %__MODULE__{payload: %Payload{gateway_list: gateways}},
        gateway_id,
        service_id
      ) do
    case Enum.find(gateways, &(&1.gateway_id == gateway_id and &1.service_id == service_id)) do
      %GatewayRecord{} = gateway -> {:ok, gateway}
      nil -> {:error, :bootstrap_gateway_not_authorized}
    end
  end

  @spec trusted_public_key(t(), String.t()) :: {:ok, binary()} | {:error, atom()}
  def trusted_public_key(%__MODULE__{payload: %Payload{trusted_keys: trusted_keys}}, key_id) do
    case Enum.find(trusted_keys, &(&1.key_id == key_id and &1.algorithm_id == "ed25519")) do
      %TrustedKey{public_key: public_key} -> {:ok, public_key}
      nil -> {:error, :unknown_trusted_key}
    end
  end

  @spec session_recovery_allowed?(t()) :: boolean()
  def session_recovery_allowed?(%__MODULE__{
        payload: %Payload{network_rules: rules, feature_flags: flags}
      }) do
    Map.get(rules, "session_recovery_allowed", false) and
      Map.get(flags, "allow_session_recovery", true)
  end

  @spec issuer_scope(t()) :: String.t()
  def issuer_scope(%__MODULE__{envelope: %Envelope{bootstrap_issuer_id: issuer_id}}),
    do: issuer_id

  @spec record_id(t()) :: String.t()
  def record_id(%__MODULE__{envelope: %Envelope{record_id: record_id}}), do: record_id

  @spec subject_id(t()) :: String.t()
  def subject_id(%__MODULE__{envelope: %Envelope{subject_id: subject_id}}), do: subject_id

  @spec validate(t(), keyword()) :: :ok | {:error, atom()}
  def validate(%__MODULE__{} = record, opts \\ []) do
    now_unix = Keyword.get(opts, :now_unix, System.system_time(:second))
    require_gateway_id = Keyword.get(opts, :require_gateway_id)
    require_service_id = Keyword.get(opts, :require_service_id)
    require_profile_id = Keyword.get(opts, :require_profile_id)
    require_carrier = Keyword.get(opts, :require_carrier)
    require_issuer_scope = Keyword.get(opts, :require_issuer_scope)

    cond do
      record.envelope.record_version != 1 ->
        {:error, :unsupported_bootstrap_version}

      record.envelope.not_before > record.envelope.not_after ->
        {:error, :invalid_bootstrap_window}

      record.envelope.issued_at > record.envelope.not_after ->
        {:error, :invalid_bootstrap_issuance}

      record.envelope.not_before > now_unix or record.envelope.not_after < now_unix ->
        {:error, :bootstrap_not_current}

      record.payload.service_id == "" ->
        {:error, :missing_bootstrap_service_id}

      record.payload.trusted_keys == [] ->
        {:error, :missing_bootstrap_trusted_keys}

      record.payload.gateway_list == [] ->
        {:error, :missing_bootstrap_gateways}

      record.payload.profile_default not in record.payload.profile_allowlist ->
        {:error, :invalid_bootstrap_profile_default}

      Map.get(record.payload.network_rules, "carrier_allowlist", []) == [] ->
        {:error, :missing_bootstrap_carriers}

      require_service_id && record.payload.service_id != require_service_id ->
        {:error, :bootstrap_service_mismatch}

      require_gateway_id &&
          not gateway_authorized?(
            record,
            require_gateway_id,
            require_service_id || record.payload.service_id
          ) ->
        {:error, :bootstrap_gateway_not_authorized}

      require_profile_id && not profile_allowed?(record, require_profile_id) ->
        {:error, :bootstrap_profile_not_allowed}

      require_carrier && not carrier_allowed?(record, require_carrier) ->
        {:error, :bootstrap_carrier_not_allowed}

      require_issuer_scope && issuer_scope(record) != require_issuer_scope ->
        {:error, :bootstrap_issuer_scope_mismatch}

      true ->
        verify_signatures(record, opts)
    end
  end

  defp verify_signatures(%__MODULE__{} = record, opts) do
    trust_store = trusted_signers(opts)

    if trust_store == [] do
      {:error, :missing_bootstrap_trust}
    else
      if Enum.any?(record.signatures, &valid_signature?(&1, record.signing_input, trust_store)) do
        :ok
      else
        {:error, :invalid_bootstrap_signature}
      end
    end
  end

  defp build_record(envelope, payload, signatures, signing_input) do
    canonical_bytes = canonical_record_bytes(envelope, payload, signatures)

    %__MODULE__{
      envelope: envelope,
      payload: payload,
      signatures: signatures,
      signing_input: signing_input,
      canonical_bytes: canonical_bytes
    }
  end

  defp normalize_envelope(nil), do: {:error, :missing_bootstrap_envelope}

  defp normalize_envelope(%{} = envelope) do
    with {:ok, record_version} <- require_integer(envelope, "record_version"),
         {:ok, record_id} <- require_string(envelope, "record_id"),
         {:ok, issued_at} <- require_integer(envelope, "issued_at"),
         {:ok, not_before} <- require_integer(envelope, "not_before"),
         {:ok, not_after} <- require_integer(envelope, "not_after"),
         {:ok, issuer_id} <- require_string(envelope, "bootstrap_issuer_id"),
         {:ok, subject_id} <- require_string(envelope, "subject_id") do
      {:ok,
       %Envelope{
         record_version: record_version,
         record_id: record_id,
         issued_at: issued_at,
         not_before: not_before,
         not_after: not_after,
         bootstrap_issuer_id: issuer_id,
         subject_id: subject_id
       }}
    end
  end

  defp normalize_payload(nil), do: {:error, :missing_bootstrap_payload}

  defp normalize_payload(%{} = payload) do
    with {:ok, service_id} <- require_string(payload, "service_id"),
         {:ok, trusted_keys} <- normalize_trusted_keys(Map.get(payload, "trusted_keys")),
         {:ok, gateway_list} <-
           normalize_gateway_list(Map.get(payload, "gateway_list"), service_id),
         {:ok, profile_default} <- require_string(payload, "profile_default"),
         {:ok, profile_allowlist} <-
           normalize_profile_allowlist(Map.get(payload, "profile_allowlist")),
         {:ok, network_rules} <- normalize_network_rules(Map.get(payload, "network_rules")),
         {:ok, feature_flags} <-
           normalize_object(Map.get(payload, "feature_flags"), :feature_flags),
         {:ok, gateway_priority_list} <-
           normalize_optional_string_list(Map.get(payload, "gateway_priority_list")),
         {:ok, path_diversity_hints} <-
           normalize_optional_object(Map.get(payload, "path_diversity_hints")),
         {:ok, bootstrap_notes} <- normalize_optional_string(Map.get(payload, "bootstrap_notes")),
         {:ok, replacement_hint} <-
           normalize_optional_object(Map.get(payload, "replacement_hint")) do
      {:ok,
       %Payload{
         service_id: service_id,
         trusted_keys: trusted_keys,
         gateway_list: gateway_list,
         profile_default: profile_default,
         profile_allowlist: profile_allowlist,
         network_rules: network_rules,
         feature_flags: feature_flags,
         gateway_priority_list: gateway_priority_list,
         path_diversity_hints: path_diversity_hints,
         bootstrap_notes: bootstrap_notes,
         replacement_hint: replacement_hint
       }}
    end
  end

  defp normalize_signatures(nil), do: {:error, :missing_bootstrap_signatures}

  defp normalize_signatures(signatures) when is_list(signatures) and signatures != [] do
    signatures
    |> Enum.reduce_while({:ok, []}, fn entry, {:ok, acc} ->
      case normalize_signature(entry) do
        {:ok, signature} -> {:cont, {:ok, acc ++ [signature]}}
        error -> {:halt, error}
      end
    end)
  end

  defp normalize_signatures(_signatures), do: {:error, :invalid_bootstrap_signatures}

  defp canonical_bytes_from_source(@uri_scheme_prefix <> _payload = uri),
    do: canonical_bytes_from_uri(uri)

  defp canonical_bytes_from_source(bytes) when is_binary(bytes), do: {:ok, bytes}

  defp normalize_signature(%{} = entry) do
    with {:ok, signer_id} <- require_string(entry, "signer_id"),
         {:ok, algorithm_id} <- require_string(entry, "algorithm_id"),
         {:ok, key_id} <- require_string(entry, "key_id"),
         {:ok, signature_value} <- normalize_signature_value(entry) do
      {:ok,
       %Signature{
         signer_id: signer_id,
         algorithm_id: algorithm_id,
         key_id: key_id,
         signature_value: signature_value
       }}
    end
  end

  defp normalize_signature(_entry), do: {:error, :invalid_bootstrap_signature_entry}

  defp normalize_signature_value(%{"signature_value" => value}) when is_binary(value) do
    case Base.url_decode64(value, padding: false) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> {:error, :invalid_bootstrap_signature_value}
    end
  end

  defp normalize_signature_value(%{"signature_value_hex" => value}) when is_binary(value) do
    case Base.decode16(String.upcase(value), case: :mixed) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> {:error, :invalid_bootstrap_signature_value}
    end
  end

  defp normalize_signature_value(%{signature_value: value}) when is_binary(value),
    do: {:ok, value}

  defp normalize_signature_value(%{signature_value_hex: value}) when is_binary(value),
    do: normalize_signature_value(%{"signature_value_hex" => value})

  defp normalize_signature_value(_entry), do: {:ok, nil}

  defp normalize_trusted_keys(values) when is_list(values) and values != [] do
    with :ok <- validate_set_like_array(values, &trusted_key_sort_value/1),
         {:ok, trusted_keys} <-
           Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
             case normalize_trusted_key(value) do
               {:ok, trusted_key} -> {:cont, {:ok, acc ++ [trusted_key]}}
               error -> {:halt, error}
             end
           end) do
      {:ok, trusted_keys}
    end
  end

  defp normalize_trusted_keys(_values), do: {:error, :invalid_bootstrap_trusted_keys}

  defp normalize_trusted_key(%{} = value) do
    with {:ok, key_id} <- require_string(value, "key_id"),
         {:ok, algorithm_id} <- require_string(value, "algorithm_id"),
         {:ok, public_key_hex} <- require_string(value, "public_key_hex"),
         {:ok, public_key} <- decode_hex(public_key_hex, :invalid_bootstrap_trusted_key) do
      {:ok, %TrustedKey{key_id: key_id, algorithm_id: algorithm_id, public_key: public_key}}
    end
  end

  defp normalize_trusted_key(_value), do: {:error, :invalid_bootstrap_trusted_key}

  defp normalize_gateway_list(values, service_id) when is_list(values) and values != [] do
    with :ok <- validate_set_like_array(values, &gateway_sort_value/1),
         {:ok, gateways} <-
           Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
             case normalize_gateway_record(value, service_id) do
               {:ok, gateway} -> {:cont, {:ok, acc ++ [gateway]}}
               error -> {:halt, error}
             end
           end) do
      {:ok, gateways}
    end
  end

  defp normalize_gateway_list(_values, _service_id), do: {:error, :invalid_bootstrap_gateway_list}

  defp normalize_gateway_record(%{} = value, service_id) do
    with {:ok, gateway_id} <- require_string(value, "gateway_id"),
         {:ok, gateway_service_id} <- require_string(value, "service_id"),
         true <-
           gateway_service_id == service_id || {:error, :invalid_bootstrap_gateway_service_id},
         {:ok, path_family_set} <- normalize_path_family_set(Map.get(value, "path_family_set")),
         {:ok, priority_class} <- require_integer(value, "priority_class"),
         {:ok, validity_hint} <- require_string(value, "validity_hint"),
         {:ok, region_hint} <- normalize_optional_string(Map.get(value, "region_hint")),
         {:ok, replacement_group} <-
           normalize_optional_string(Map.get(value, "replacement_group")),
         {:ok, capacity_hint} <- normalize_optional_string(Map.get(value, "capacity_hint")),
         {:ok, operator_hint} <- normalize_optional_string(Map.get(value, "operator_hint")) do
      {:ok,
       %GatewayRecord{
         gateway_id: gateway_id,
         service_id: gateway_service_id,
         path_family_set: path_family_set,
         priority_class: priority_class,
         validity_hint: validity_hint,
         region_hint: region_hint,
         replacement_group: replacement_group,
         capacity_hint: capacity_hint,
         operator_hint: operator_hint
       }}
    end
  end

  defp normalize_gateway_record(_value, _service_id),
    do: {:error, :invalid_bootstrap_gateway_record}

  defp normalize_path_family_set(values) when is_list(values) and values != [] do
    with :ok <- validate_set_like_array(values, &path_family_sort_value/1) do
      Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
        if is_binary(value) and value != "" do
          {:cont, {:ok, acc ++ [value]}}
        else
          {:halt, {:error, :invalid_bootstrap_path_family}}
        end
      end)
    end
  end

  defp normalize_path_family_set(_values), do: {:error, :invalid_bootstrap_path_family_set}

  defp normalize_profile_allowlist(values) when is_list(values) and values != [] do
    with :ok <- validate_set_like_array(values, &profile_sort_value/1) do
      Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
        if Map.has_key?(@profile_order, value) do
          {:cont, {:ok, acc ++ [value]}}
        else
          {:halt, {:error, :invalid_bootstrap_profile}}
        end
      end)
    end
  end

  defp normalize_profile_allowlist(_values), do: {:error, :invalid_bootstrap_profile_allowlist}

  defp normalize_network_rules(%{} = rules) do
    with {:ok, carrier_allowlist} <-
           normalize_carrier_allowlist(Map.get(rules, "carrier_allowlist")),
         normalized = normalize_generic_object(rules),
         true <- map_size(normalized) > 0 || {:error, :invalid_bootstrap_network_rules} do
      {:ok, Map.put(normalized, "carrier_allowlist", carrier_allowlist)}
    end
  end

  defp normalize_network_rules(_rules), do: {:error, :invalid_bootstrap_network_rules}

  defp normalize_carrier_allowlist(values) when is_list(values) and values != [] do
    with :ok <- validate_set_like_array(values, &carrier_sort_value/1) do
      Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
        if Map.has_key?(@carrier_order, value) do
          {:cont, {:ok, acc ++ [value]}}
        else
          {:halt, {:error, :invalid_bootstrap_carrier}}
        end
      end)
    end
  end

  defp normalize_carrier_allowlist(_values), do: {:error, :invalid_bootstrap_carrier_allowlist}

  defp normalize_object(%{} = value, _label), do: {:ok, normalize_generic_object(value)}
  defp normalize_object(_value, label), do: {:error, :"invalid_#{label}"}

  defp normalize_optional_object(nil), do: {:ok, nil}
  defp normalize_optional_object(%{} = value), do: {:ok, normalize_generic_object(value)}
  defp normalize_optional_object(_value), do: {:error, :invalid_bootstrap_optional_object}

  defp normalize_optional_string(nil), do: {:ok, nil}
  defp normalize_optional_string(value) when is_binary(value) and value != "", do: {:ok, value}
  defp normalize_optional_string(_value), do: {:error, :invalid_bootstrap_optional_string}

  defp normalize_optional_string_list(nil), do: {:ok, nil}

  defp normalize_optional_string_list(values) when is_list(values) do
    with :ok <- validate_set_like_array(values, & &1) do
      Enum.reduce_while(values, {:ok, []}, fn value, {:ok, acc} ->
        if is_binary(value) and value != "" do
          {:cont, {:ok, acc ++ [value]}}
        else
          {:halt, {:error, :invalid_bootstrap_string_list}}
        end
      end)
    end
  end

  defp normalize_optional_string_list(_value), do: {:error, :invalid_bootstrap_string_list}

  defp trusted_signers(opts) do
    explicit =
      opts
      |> Keyword.get(:trusted_signers, [])
      |> Enum.map(fn signer ->
        signer = Enum.into(signer, %{})

        %{
          signer_id: Map.fetch!(signer, :signer_id),
          algorithm_id: Map.fetch!(signer, :algorithm_id),
          key_id: Map.fetch!(signer, :key_id),
          public_key: Map.fetch!(signer, :public_key)
        }
      end)

    case {explicit, Keyword.get(opts, :issuer_seed)} do
      {[], issuer_seed} when is_binary(issuer_seed) and byte_size(issuer_seed) == 32 ->
        [
          %{
            signer_id: Keyword.get(opts, :issuer_signer_id, "issuer"),
            algorithm_id: "ed25519",
            key_id: Keyword.get(opts, :issuer_key_id, "issuer-01"),
            public_key: Crypto.ed25519_public_from_seed(issuer_seed)
          }
        ]

      _ ->
        explicit
    end
  end

  defp maybe_sign(signatures, signing_input, opts) do
    case Keyword.get(opts, :issuer_seed) do
      issuer_seed when is_binary(issuer_seed) and byte_size(issuer_seed) == 32 ->
        Enum.map(signatures, fn
          %Signature{algorithm_id: "ed25519", signature_value: nil} = signature ->
            %Signature{
              signature
              | signature_value: Crypto.ed25519_sign(issuer_seed, signing_input)
            }

          signature ->
            signature
        end)

      _ ->
        signatures
    end
  end

  defp valid_signature?(
         %Signature{
           signer_id: signer_id,
           algorithm_id: "ed25519",
           key_id: key_id,
           signature_value: signature_value
         },
         signing_input,
         trust_store
       )
       when is_binary(signature_value) do
    Enum.any?(trust_store, fn signer ->
      signer.signer_id == signer_id and signer.algorithm_id == "ed25519" and
        signer.key_id == key_id and
        Crypto.ed25519_verify(signer.public_key, signing_input, signature_value)
    end)
  end

  defp valid_signature?(_signature, _signing_input, _trust_store), do: false

  defp canonical_signing_input_bytes(%Envelope{} = envelope, %Payload{} = payload) do
    canonical_encode(%{
      "envelope" => envelope_to_map(envelope),
      "payload" => payload_to_map(payload)
    })
  end

  defp canonical_record_bytes(%Envelope{} = envelope, %Payload{} = payload, signatures) do
    canonical_encode(%{
      "envelope" => envelope_to_map(envelope),
      "payload" => payload_to_map(payload),
      "signatures" => Enum.map(signatures, &signature_to_map/1)
    })
  end

  defp envelope_to_map(%Envelope{} = envelope) do
    %{
      "record_id" => envelope.record_id,
      "record_version" => envelope.record_version,
      "issued_at" => envelope.issued_at,
      "bootstrap_issuer_id" => envelope.bootstrap_issuer_id,
      "not_after" => envelope.not_after,
      "not_before" => envelope.not_before,
      "subject_id" => envelope.subject_id
    }
  end

  defp payload_to_map(%Payload{} = payload) do
    %{
      "bootstrap_notes" => payload.bootstrap_notes,
      "network_rules" => payload.network_rules,
      "gateway_list" => Enum.map(payload.gateway_list, &gateway_to_map/1),
      "gateway_priority_list" => payload.gateway_priority_list,
      "path_diversity_hints" => payload.path_diversity_hints,
      "feature_flags" => payload.feature_flags,
      "profile_allowlist" => payload.profile_allowlist,
      "profile_default" => payload.profile_default,
      "replacement_hint" => payload.replacement_hint,
      "service_id" => payload.service_id,
      "trusted_keys" => Enum.map(payload.trusted_keys, &trusted_key_to_map/1)
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  defp trusted_key_to_map(%TrustedKey{} = trusted_key) do
    %{
      "algorithm_id" => trusted_key.algorithm_id,
      "key_id" => trusted_key.key_id,
      "public_key_hex" => Base.encode16(trusted_key.public_key, case: :lower)
    }
  end

  defp gateway_to_map(%GatewayRecord{} = gateway) do
    %{
      "gateway_id" => gateway.gateway_id,
      "service_id" => gateway.service_id,
      "path_family_set" => gateway.path_family_set,
      "priority_class" => gateway.priority_class,
      "validity_hint" => gateway.validity_hint,
      "region_hint" => gateway.region_hint,
      "replacement_group" => gateway.replacement_group,
      "capacity_hint" => gateway.capacity_hint,
      "operator_hint" => gateway.operator_hint
    }
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end

  defp signature_to_map(%Signature{} = signature) do
    %{
      "algorithm_id" => signature.algorithm_id,
      "key_id" => signature.key_id,
      "signature_value" => Base.url_encode64(signature.signature_value || <<>>, padding: false),
      "signer_id" => signature.signer_id
    }
  end

  defp canonical_encode(map) when is_map(map) do
    "{" <>
      Enum.map_join(canonical_entries(map), ",", fn {key, value} ->
        Jason.encode!(key) <> ":" <> canonical_encode(value)
      end) <> "}"
  end

  defp canonical_encode(list) when is_list(list) do
    "[" <> Enum.map_join(list, ",", &canonical_encode/1) <> "]"
  end

  defp canonical_encode(value) when is_binary(value), do: Jason.encode!(value)
  defp canonical_encode(value) when is_integer(value), do: Integer.to_string(value)
  defp canonical_encode(true), do: "true"
  defp canonical_encode(false), do: "false"
  defp canonical_encode(nil), do: "null"

  defp canonical_entries(%{
         "envelope" => envelope,
         "payload" => payload,
         "signatures" => signatures
       }) do
    [{"envelope", envelope}, {"payload", payload}, {"signatures", signatures}]
  end

  defp canonical_entries(%{"envelope" => envelope, "payload" => payload}) do
    [{"envelope", envelope}, {"payload", payload}]
  end

  defp canonical_entries(map) when is_map(map) do
    keys = Map.keys(map)

    ordered_keys =
      cond do
        Enum.all?(@envelope_order, &(&1 in keys)) ->
          @envelope_order

        Enum.all?(@signature_order, &(&1 in keys)) ->
          @signature_order

        "gateway_id" in keys and "service_id" in keys ->
          Enum.filter(@gateway_record_order, &(&1 in keys))

        "public_key_hex" in keys and "key_id" in keys ->
          @trusted_key_order

        Enum.any?(@canonical_payload_order, &(&1 in keys)) ->
          Enum.filter(@canonical_payload_order, &(&1 in keys))

        true ->
          Enum.sort(keys)
      end

    Enum.map(ordered_keys, &{&1, Map.fetch!(map, &1)})
  end

  defp validate_set_like_array(values, sorter) when is_list(values) do
    duplicates? = length(values) != length(Enum.uniq(values))
    sorted? = Enum.map(values, sorter) == Enum.sort(Enum.map(values, sorter))

    if duplicates? or not sorted? do
      {:error, :duplicate_or_non_canonical_set_like_array}
    else
      :ok
    end
  end

  defp trusted_key_sort_value(%{
         "key_id" => key_id,
         "algorithm_id" => algorithm_id,
         "public_key_hex" => key
       }) do
    {key_id, algorithm_id, key}
  end

  defp gateway_sort_value(%{"gateway_id" => gateway_id, "service_id" => service_id}) do
    {gateway_id, service_id}
  end

  defp profile_sort_value(value) when is_binary(value), do: Map.get(@profile_order, value, 9_999)
  defp carrier_sort_value(value) when is_binary(value), do: Map.get(@carrier_order, value, 9_999)

  defp path_family_sort_value(value) when is_binary(value),
    do: Map.get(@path_family_order, value, 9_999)

  defp require_string(map, key) do
    case fetch_key(map, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, :"invalid_#{key}"}
    end
  end

  defp require_integer(map, key) do
    case fetch_key(map, key) do
      value when is_integer(value) and value >= 0 -> {:ok, value}
      _ -> {:error, :"invalid_#{key}"}
    end
  end

  defp fetch_key(map, key) when is_binary(key) do
    case Map.fetch(map, key) do
      {:ok, value} ->
        value

      :error ->
        atom_key = String.to_atom(key)

        case Map.fetch(map, atom_key) do
          {:ok, value} -> value
          :error -> nil
        end
    end
  end

  defp decode_hex(value, error_reason) do
    case Base.decode16(String.upcase(value), case: :mixed) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> {:error, error_reason}
    end
  end

  defp normalize_generic_object(value) when is_map(value) do
    value
    |> Enum.map(fn
      {key, nested} when is_map(nested) ->
        {to_string(key), normalize_generic_object(nested)}

      {key, nested} when is_list(nested) ->
        {to_string(key), Enum.map(nested, &normalize_generic_value/1)}

      {key, nested} ->
        {to_string(key), normalize_generic_value(nested)}
    end)
    |> Enum.into(%{})
  end

  defp normalize_generic_value(value) when is_map(value), do: normalize_generic_object(value)

  defp normalize_generic_value(value) when is_list(value),
    do: Enum.map(value, &normalize_generic_value/1)

  defp normalize_generic_value(value), do: value

  defp profile_from_string!("P-SCARCE"), do: :p_scarce
  defp profile_from_string!("P-STEADY"), do: :p_steady
  defp profile_from_string!("P-OPPORTUNISTIC"), do: :p_opportunistic

  defp profile_to_string(:p_scarce), do: "P-SCARCE"
  defp profile_to_string(:p_steady), do: "P-STEADY"
  defp profile_to_string(:p_opportunistic), do: "P-OPPORTUNISTIC"
  defp profile_to_string(_value), do: nil
end
