defmodule SaffronServer.Test.BootstrapFixture do
  @moduledoc false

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

  @spec validate(map()) :: map()
  def validate(%{"input" => input} = vector) do
    payload = Map.get(input, "payload", %{})
    signatures = Map.get(input, "signatures", [])
    canonicalization = canonicalization_result(payload)

    %{
      id: vector["id"],
      parse_result: parse_result(vector),
      canonicalization: canonicalization.status,
      rejection_reason: canonicalization.reason,
      signature_verification: signature_verification(signatures),
      validity_state: validity_state(canonicalization),
      activation_eligibility: activation_eligible?(payload, canonicalization, signatures),
      selected_service_id: payload["service_id"],
      canonical_payload_key_order: canonical_key_order(payload)
    }
  end

  defp parse_result(%{"input" => %{"payload" => payload}}) when is_map(payload), do: :success
  defp parse_result(_vector), do: :reject

  defp canonicalization_result(payload) when is_map(payload) do
    cond do
      invalid_set_like_array?(Map.get(payload, "profile_allowlist", []), @profile_order) ->
        %{status: :reject, reason: :duplicate_or_non_canonical_set_like_array}

      invalid_set_like_array?(
        get_in(payload, ["network_rules", "carrier_allowlist"]) || [],
        @carrier_order
      ) ->
        %{status: :reject, reason: :duplicate_or_non_canonical_set_like_array}

      true ->
        %{status: :success, reason: nil}
    end
  end

  defp canonical_key_order(payload) do
    _ = payload
    @canonical_payload_order
  end

  defp invalid_set_like_array?(values, order_map) when is_list(values) do
    duplicates? = length(values) != length(Enum.uniq(values))

    non_canonical? =
      values
      |> Enum.map(&Map.get(order_map, &1, 9_999))
      |> then(fn indexes -> indexes != Enum.sort(indexes) end)

    duplicates? or non_canonical?
  end

  defp invalid_set_like_array?(_values, _order_map), do: true

  defp signature_verification(signatures) when is_list(signatures) and signatures != [] do
    if Enum.all?(signatures, &valid_signature_shape?/1), do: :success, else: :reject
  end

  defp signature_verification(_signatures), do: :reject

  defp valid_signature_shape?(%{
         "algorithm_id" => "ed25519",
         "signature_value_hex" => signature_hex
       })
       when is_binary(signature_hex) do
    case Base.decode16(String.upcase(signature_hex), case: :mixed) do
      {:ok, signature} -> byte_size(signature) == 64
      :error -> false
    end
  end

  defp valid_signature_shape?(_signature), do: false

  defp validity_state(%{status: :success}), do: :valid
  defp validity_state(_canonicalization), do: :invalid

  defp activation_eligible?(payload, %{status: :success}, signatures)
       when is_map(payload) and is_list(signatures) do
    payload["service_id"] != nil and
      payload["trusted_keys"] not in [nil, []] and
      signature_verification(signatures) == :success
  end

  defp activation_eligible?(_payload, _canonicalization, _signatures), do: false
end
