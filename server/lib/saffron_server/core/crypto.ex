defmodule SaffronServer.Core.Crypto do
  @moduledoc """
  Baseline cryptographic helpers for TODO-01.
  """

  alias SaffronServer.Core.Binary

  @suite_salt :crypto.hash(:sha256, "saffron/baseline-v1")

  @spec sha256(binary()) :: binary()
  def sha256(data), do: :crypto.hash(:sha256, data)

  @spec hkdf(binary(), binary(), pos_integer()) :: binary()
  def hkdf(ikm, label, length) when is_binary(ikm) and is_binary(label) and length > 0 do
    prk = :crypto.mac(:hmac, :sha256, @suite_salt, ikm)
    hkdf_expand(prk, label, length, <<>>, <<>>, 1)
  end

  defp hkdf_expand(_prk, _info, length, acc, _previous, _counter) when byte_size(acc) >= length do
    binary_part(acc, 0, length)
  end

  defp hkdf_expand(prk, info, length, acc, previous, counter) do
    block = :crypto.mac(:hmac, :sha256, prk, previous <> info <> <<counter>>)
    hkdf_expand(prk, info, length, acc <> block, block, counter + 1)
  end

  @spec xor_nonce(binary(), binary()) :: binary()
  def xor_nonce(base, suffix) when byte_size(base) == 12 do
    Binary.xor(base, Binary.left_pad(suffix, 12))
  end

  @spec nonce_from_epoch_sequence(binary(), non_neg_integer(), non_neg_integer()) :: binary()
  def nonce_from_epoch_sequence(base, epoch_ref, sequence_ref) do
    xor_nonce(base, Binary.u16(epoch_ref) <> Binary.u64(sequence_ref))
  end

  @spec mesh_nonce(binary(), non_neg_integer()) :: binary()
  def mesh_nonce(base, mesh_sequence) do
    xor_nonce(base, Binary.u64(mesh_sequence))
  end

  @spec mesh_route_secret(binary(), non_neg_integer()) :: binary()
  def mesh_route_secret(mesh_traffic_secret, route_id)
      when byte_size(mesh_traffic_secret) == 32 and is_integer(route_id) and route_id >= 0 do
    hkdf(mesh_traffic_secret <> Binary.u64(route_id), "saffron/mesh-route-secret", 32)
  end

  @spec mesh_hop_key(binary(), non_neg_integer()) :: binary()
  def mesh_hop_key(route_secret, hop_index)
      when byte_size(route_secret) == 32 and is_integer(hop_index) and hop_index >= 0 do
    hkdf(route_secret <> Binary.u8(hop_index), "saffron/mesh-hop-key", 32)
  end

  @spec mesh_hop_nonce(binary(), non_neg_integer(), non_neg_integer()) :: binary()
  def mesh_hop_nonce(route_secret, hop_index, mesh_sequence)
      when byte_size(route_secret) == 32 and is_integer(hop_index) and hop_index >= 0 and
             is_integer(mesh_sequence) and mesh_sequence >= 0 do
    base = hkdf(route_secret <> Binary.u8(hop_index), "saffron/mesh-hop-nonce", 12)
    mesh_nonce(base, mesh_sequence)
  end

  @spec ed25519_public_from_seed(binary()) :: binary()
  def ed25519_public_from_seed(seed) when byte_size(seed) == 32 do
    {public_key, _private_key} = :crypto.generate_key(:eddsa, :ed25519, seed)
    public_key
  end

  @spec ed25519_sign(binary(), binary()) :: binary()
  def ed25519_sign(seed, data) when byte_size(seed) == 32 and is_binary(data) do
    :crypto.sign(:eddsa, :none, data, [seed, :ed25519])
  end

  @spec ed25519_verify(binary(), binary(), binary()) :: boolean()
  def ed25519_verify(public_key, data, signature)
      when byte_size(public_key) == 32 and is_binary(data) and is_binary(signature) do
    :crypto.verify(:eddsa, :none, data, signature, [public_key, :ed25519])
  end

  @spec x25519_public_from_private(binary()) :: binary()
  def x25519_public_from_private(private_key) when byte_size(private_key) == 32 do
    {public_key, _private_key} = :crypto.generate_key(:ecdh, :x25519, private_key)
    public_key
  end

  @spec x25519_shared_secret(binary(), binary()) :: binary()
  def x25519_shared_secret(private_key, peer_public_key)
      when byte_size(private_key) == 32 and byte_size(peer_public_key) == 32 do
    :crypto.compute_key(:ecdh, peer_public_key, private_key, :x25519)
  end

  @spec aes_gcm_encrypt(binary(), binary(), binary(), binary()) :: {binary(), binary()}
  def aes_gcm_encrypt(key, nonce, plaintext, aad)
      when byte_size(key) == 32 and byte_size(nonce) == 12 and is_binary(plaintext) and
             is_binary(aad) do
    :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, plaintext, aad, true)
  end

  @spec aes_gcm_decrypt(binary(), binary(), binary(), binary(), binary()) ::
          {:ok, binary()} | {:error, :auth_failed}
  def aes_gcm_decrypt(key, nonce, ciphertext, aad, tag)
      when byte_size(key) == 32 and byte_size(nonce) == 12 and is_binary(ciphertext) and
             is_binary(aad) and
             byte_size(tag) == 16 do
    case :crypto.crypto_one_time_aead(:aes_256_gcm, key, nonce, ciphertext, aad, tag, false) do
      plaintext when is_binary(plaintext) -> {:ok, plaintext}
      :error -> {:error, :auth_failed}
    end
  end

  @spec hmac_sha256(binary(), binary()) :: binary()
  def hmac_sha256(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
end
