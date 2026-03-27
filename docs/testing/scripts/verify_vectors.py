#!/usr/bin/env python3

from __future__ import annotations

import hashlib
import hmac
import struct
import sys
from pathlib import Path

import yaml
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ed25519, x25519
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat


ROOT = Path(__file__).resolve().parents[1]
VECTORS = ROOT / "vectors"


def load_yaml(path: Path) -> dict:
    with path.open("r", encoding="utf-8") as f:
        return yaml.safe_load(f)


def hx(s: str) -> bytes:
    return bytes.fromhex(s)


def u8(x: int) -> bytes:
    return struct.pack(">B", x)


def u16(x: int) -> bytes:
    return struct.pack(">H", x)


def u32(x: int) -> bytes:
    return struct.pack(">I", x)


def u64(x: int) -> bytes:
    return struct.pack(">Q", x)


def lp(b: bytes) -> bytes:
    return u16(len(b)) + b


def pad_fixed_ascii(value: str, width: int) -> bytes:
    return value.encode("utf-8").ljust(width, b"\x00")[:width]


def sha256(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def hkdf(base_ikm: bytes, label: bytes, length: int) -> bytes:
    salt = sha256(b"saffron/baseline-v1")
    return HKDF(algorithm=hashes.SHA256(), length=length, salt=salt, info=label).derive(
        base_ikm
    )


def xor_nonce(base: bytes, suffix: bytes) -> bytes:
    return bytes(a ^ b for a, b in zip(base, suffix.rjust(len(base), b"\x00")))


def verify_bv_001(path: Path) -> None:
    data = load_yaml(path)
    expected = data["expected"]
    payload = data["input"]["payload"]

    required = {
        "service_id",
        "trusted_keys",
        "gateway_list",
        "profile_default",
        "profile_allowlist",
        "network_rules",
        "feature_flags",
    }
    missing = required - set(payload)
    assert not missing, f"BV-001 missing payload fields: {sorted(missing)}"
    assert expected["parse_result"] == "success"
    assert expected["canonicalization"] == "success"
    assert expected["signature_verification"] == "success"
    assert expected["activation_eligibility"] is True


def verify_bv_002(path: Path) -> None:
    data = load_yaml(path)
    expected = data["expected"]
    allowlist = data["input"]["payload"]["profile_allowlist"]
    assert len(allowlist) != len(set(allowlist)), "BV-002 should contain a duplicate entry"
    assert expected["canonicalization"] == "reject"
    assert expected["activation_eligibility"] is False


def verify_av_001(path: Path) -> None:
    data = load_yaml(path)
    suite = data["input"]["suite"]
    expected = data["expected"]

    assert suite["identity_key_profile"] == "ed25519"
    assert suite["handshake_profile"] == "x25519"
    assert suite["hash_kdf_profile"] == "hkdf-sha-256"
    assert suite["aead_profile"] == "aes-256-gcm"
    assert suite["session_recovery_profile"] == "hkdf-sha-256"

    assert data["input"]["transcript"]["client_hello"]["version"] == 1
    assert data["input"]["transcript"]["gateway_hello"]["version"] == 1
    assert data["input"]["transcript"]["client_finish"]["version"] == 1
    assert data["input"]["transcript"]["gateway_finish"]["version"] == 1

    assert expected["state_transition"]["client"] == "authenticating -> active"
    assert expected["state_transition"]["gateway"] == "pending_auth -> active"
    assert expected["authorization_check"] == "success"
    assert expected["gateway_identity_check"] == "success"
    assert expected["suite_selection"] == 1
    assert expected["initial_epoch_ref"] == 1
    assert expected["session_recovery_allowed"] is True

    required = {
        "handshake_secret",
        "handshake_confirm_secret",
        "traffic_secret_c2g",
        "traffic_secret_g2c",
        "nonce_base_c2g",
        "nonce_base_g2c",
        "session_recovery_secret",
        "exporter_secret",
    }
    assert set(expected["derived_secrets"]) == required


def verify_wv_001(path: Path) -> None:
    data = load_yaml(path)
    expected = data["expected"]
    header = data["input"]["header_fields"]
    body = data["input"]["protected_body"]

    assert header["version"] == 1
    assert header["message_class"] == "data"
    assert header["header_flags"]["more_fragments_hint"] is False
    assert header["header_flags"]["ack_present_hint"] is True
    assert header["header_flags"]["control_urgent_hint"] is False
    assert len(hx(data["input"]["visible_header_hex"])) == 18

    assert expected["parse_result"] == "success"
    assert expected["visible_header_length"] == 18
    assert expected["message_class"] == "data"
    assert expected["session_ref_hex"] == header["session_ref_hex"]
    assert expected["epoch_ref"] == header["epoch_ref"]
    assert expected["sequence_ref"] == header["sequence_ref"]
    assert expected["stream_id"] == body["stream_id"]
    assert expected["fragment_id"] == body["fragment_id"]
    assert expected["payload_bytes_hex"] == body["payload_bytes_hex"]
    assert expected["acknowledgement_present"] is True


def verify_mv_001(path: Path) -> None:
    data = load_yaml(path)
    route = data["input"]["route"]
    chunk = data["input"]["mesh_chunk"]
    expected = data["expected"]

    assert route["hop_sequence"] == ["owner", "forwarder", "exit"]
    assert chunk["mesh_version"] == 1
    assert chunk["mesh_flags_hex"] == "00"
    assert chunk["route_id_hex"] == route["route_id_hex"]
    assert chunk["hop_index"] == 1
    assert chunk["hop_count"] == 3

    assert expected["forwarder_action"] == "accept_and_forward"
    assert expected["next_hop_role"] == "exit"
    assert expected["route_validation"] == "success"
    assert expected["session_authority_change"] == "none"
    assert expected["exit_reassembly"]["mesh_fragment_id"] == chunk["body"]["mesh_fragment_id"]
    assert expected["exit_reassembly"]["payload_bytes_hex"] == chunk["body"]["payload_bytes_hex"]
    assert expected["owner_state_effect"] == "no_change_until_ack"


def derive_av_101() -> dict[str, bytes]:
    issuer_seed = bytes.fromhex("10" * 32)
    client_seed = bytes.fromhex("11" * 32)
    gateway_seed = bytes.fromhex("12" * 32)
    client_x_priv = bytes.fromhex("21" * 32)
    gateway_x_priv = bytes.fromhex("22" * 32)

    issuer_sk = ed25519.Ed25519PrivateKey.from_private_bytes(issuer_seed)
    client_sk = ed25519.Ed25519PrivateKey.from_private_bytes(client_seed)
    gateway_sk = ed25519.Ed25519PrivateKey.from_private_bytes(gateway_seed)
    client_x_sk = x25519.X25519PrivateKey.from_private_bytes(client_x_priv)
    gateway_x_sk = x25519.X25519PrivateKey.from_private_bytes(gateway_x_priv)

    issuer_pk = issuer_sk.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    client_pk = client_sk.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    gateway_pk = gateway_sk.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    client_x_pk = client_x_sk.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    gateway_x_pk = gateway_x_sk.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)

    version = 1
    suite_id = 1
    client_key_id = b"client-01"
    gateway_key_id = b"gw-01"
    issuer_key_id = b"issuer-01"
    authorization_id = b"auth-0001"
    service_id = b"main-network"
    revocation_handle = b"rev-0001"
    not_before = 1774310400
    not_after = 1776902400
    feature_flags = 0
    access_class = 0

    auth_prefix = b"".join(
        [
            pad_fixed_ascii(authorization_id.decode(), 16),
            pad_fixed_ascii(service_id.decode(), 16),
            client_pk,
            pad_fixed_ascii(issuer_key_id.decode(), 8),
            u64(not_before),
            u64(not_after),
            u8(access_class),
            u32(feature_flags),
            pad_fixed_ascii(revocation_handle.decode(), 16),
        ]
    )
    auth_sig = issuer_sk.sign(auth_prefix)
    auth_bytes = auth_prefix + lp(auth_sig)
    transcript_nonce = bytes.fromhex("55" * 16)

    client_hello = b"".join(
        [
            u8(version),
            u16(suite_id),
            client_x_pk,
            u8(1),
            lp(auth_bytes),
            transcript_nonce,
        ]
    )
    gateway_sig_input = sha256(
        client_hello + u8(version) + u16(suite_id) + gateway_x_pk + lp(gateway_key_id)
    )
    gateway_signature = gateway_sk.sign(gateway_sig_input)
    gateway_hello = b"".join(
        [
            u8(version),
            u16(suite_id),
            gateway_x_pk,
            lp(gateway_key_id),
            lp(gateway_signature),
            u8(1),
        ]
    )
    client_sig_input = sha256(client_hello + gateway_hello + u8(version) + lp(client_key_id))
    client_signature = client_sk.sign(client_sig_input)

    shared_secret = client_x_sk.exchange(gateway_x_sk.public_key())
    transcript_hash_2 = sha256(client_hello + gateway_hello)
    base_ikm = shared_secret + transcript_hash_2 + client_pk + gateway_pk + u8(version) + u16(
        suite_id
    )

    handshake_secret = hkdf(base_ikm, b"saffron/handshake", 32)
    handshake_confirm_secret = hkdf(base_ikm, b"saffron/handshake-confirm", 32)
    traffic_secret_c2g = hkdf(base_ikm, b"saffron/traffic-c2g", 32)
    traffic_secret_g2c = hkdf(base_ikm, b"saffron/traffic-g2c", 32)
    nonce_base_c2g = hkdf(base_ikm, b"saffron/nonce-c2g", 12)
    nonce_base_g2c = hkdf(base_ikm, b"saffron/nonce-g2c", 12)
    mesh_traffic_secret = hkdf(base_ikm, b"saffron/mesh-traffic", 32)
    mesh_nonce_base = hkdf(base_ikm, b"saffron/mesh-nonce", 12)
    session_recovery_secret = hkdf(base_ikm, b"saffron/recovery", 32)
    exporter_secret = hkdf(base_ikm, b"saffron/exporter", 32)

    client_confirm = hmac.digest(
        handshake_confirm_secret, b"client-finish" + transcript_hash_2, "sha256"
    )[:16]
    client_finish = b"".join(
        [
            u8(version),
            lp(client_key_id),
            lp(client_signature),
            client_confirm,
        ]
    )
    transcript_hash_3 = sha256(client_hello + gateway_hello + client_finish)
    gateway_confirm = hmac.digest(
        handshake_confirm_secret, b"gateway-finish" + transcript_hash_3, "sha256"
    )[:16]
    gateway_finish = b"".join(
        [
            u8(version),
            lp(gateway_key_id),
            gateway_confirm,
            u16(1),
            u8(1),
            lp(exporter_secret[:16]),
        ]
    )

    return {
        "issuer_pk": issuer_pk,
        "client_pk": client_pk,
        "gateway_pk": gateway_pk,
        "client_x_pk": client_x_pk,
        "gateway_x_pk": gateway_x_pk,
        "auth_sig": auth_sig,
        "auth_bytes": auth_bytes,
        "client_hello": client_hello,
        "gateway_sig_input": gateway_sig_input,
        "gateway_signature": gateway_signature,
        "gateway_hello": gateway_hello,
        "client_sig_input": client_sig_input,
        "client_signature": client_signature,
        "client_finish": client_finish,
        "client_confirm": client_confirm,
        "gateway_confirm": gateway_confirm,
        "gateway_finish": gateway_finish,
        "handshake_secret": handshake_secret,
        "handshake_confirm_secret": handshake_confirm_secret,
        "traffic_secret_c2g": traffic_secret_c2g,
        "traffic_secret_g2c": traffic_secret_g2c,
        "nonce_base_c2g": nonce_base_c2g,
        "nonce_base_g2c": nonce_base_g2c,
        "mesh_traffic_secret": mesh_traffic_secret,
        "mesh_nonce_base": mesh_nonce_base,
        "session_recovery_secret": session_recovery_secret,
        "exporter_secret": exporter_secret,
    }


def verify_av_101(path: Path) -> dict[str, bytes]:
    data = load_yaml(path)
    derived = derive_av_101()

    assert derived["issuer_pk"].hex() == data["fixed_keys"]["issuer_public_key_hex"]
    assert derived["client_pk"].hex() == data["fixed_keys"]["client_public_key_hex"]
    assert derived["gateway_pk"].hex() == data["fixed_keys"]["gateway_public_key_hex"]
    assert derived["client_x_pk"].hex() == data["fixed_keys"]["client_ephemeral_public_key_hex"]
    assert derived["gateway_x_pk"].hex() == data["fixed_keys"]["gateway_ephemeral_public_key_hex"]
    assert derived["auth_sig"].hex() == data["authorization_object"]["signature_hex"]
    assert derived["auth_bytes"].hex() == data["authorization_object"]["canonical_bytes_hex"]
    assert derived["client_hello"].hex() == data["messages"]["client_hello_hex"]
    assert derived["gateway_hello"].hex() == data["messages"]["gateway_hello_hex"]
    assert derived["client_finish"].hex() == data["messages"]["client_finish_hex"]
    assert derived["gateway_finish"].hex() == data["messages"]["gateway_finish_hex"]

    for key, hex_key in [
        ("handshake_secret", "handshake_secret_hex"),
        ("handshake_confirm_secret", "handshake_confirm_secret_hex"),
        ("traffic_secret_c2g", "traffic_secret_c2g_hex"),
        ("traffic_secret_g2c", "traffic_secret_g2c_hex"),
        ("nonce_base_c2g", "nonce_base_c2g_hex"),
        ("nonce_base_g2c", "nonce_base_g2c_hex"),
        ("mesh_traffic_secret", "mesh_traffic_secret_hex"),
        ("mesh_nonce_base", "mesh_nonce_base_hex"),
        ("session_recovery_secret", "session_recovery_secret_hex"),
        ("exporter_secret", "exporter_secret_hex"),
        ("client_confirm", "client_confirm_hex"),
        ("gateway_confirm", "gateway_confirm_hex"),
    ]:
        assert derived[key].hex() == data["derived_values"][hex_key]

    # Explicit signature verification.
    gateway_pk = ed25519.Ed25519PublicKey.from_public_bytes(derived["gateway_pk"])
    client_pk = ed25519.Ed25519PublicKey.from_public_bytes(derived["client_pk"])
    issuer_pk = ed25519.Ed25519PublicKey.from_public_bytes(derived["issuer_pk"])

    # Recompute inputs to verify signatures.
    client_hello = derived["client_hello"]
    gateway_hello = derived["gateway_hello"]
    auth_prefix = derived["auth_bytes"][:-66]  # 64-byte sig + 2-byte LP prefix

    gateway_pk.verify(derived["gateway_signature"], derived["gateway_sig_input"])
    client_pk.verify(derived["client_signature"], derived["client_sig_input"])
    issuer_pk.verify(derived["auth_sig"], auth_prefix)

    return derived


def verify_wv_101(path: Path, derived: dict[str, bytes]) -> None:
    data = load_yaml(path)
    visible_header = hx(data["input"]["visible_header_hex"])
    aad = hx(data["input"]["aad_hex"])
    nonce = hx(data["input"]["nonce_hex"])
    plaintext = hx(data["input"]["protected_plaintext_hex"])
    key = hx(data["input"]["traffic_secret_c2g_hex"])

    assert visible_header == aad
    assert key == derived["traffic_secret_c2g"]

    expected_nonce = xor_nonce(derived["nonce_base_c2g"], u16(1) + u64(9))
    assert nonce == expected_nonce

    ciphertext_and_tag = AESGCM(key).encrypt(nonce, plaintext, aad)
    assert ciphertext_and_tag[:-16].hex() == data["expected"]["ciphertext_hex"]
    assert ciphertext_and_tag[-16:].hex() == data["expected"]["tag_hex"]


def verify_mv_101(path: Path, derived: dict[str, bytes]) -> None:
    data = load_yaml(path)
    header = hx(data["input"]["mesh_header_hex"])
    aad = hx(data["input"]["aad_hex"])
    nonce = hx(data["input"]["mesh_nonce_hex"])
    plaintext = hx(data["input"]["mesh_plaintext_hex"])
    key = hx(data["input"]["mesh_traffic_secret_hex"])

    assert header == aad
    assert key == derived["mesh_traffic_secret"]

    expected_nonce = xor_nonce(derived["mesh_nonce_base"], u64(12))
    assert nonce == expected_nonce

    ciphertext_and_tag = AESGCM(key).encrypt(nonce, plaintext, aad)
    assert ciphertext_and_tag[:-16].hex() == data["expected"]["mesh_ciphertext_hex"]
    assert ciphertext_and_tag[-16:].hex() == data["expected"]["mesh_tag_hex"]


def main() -> int:
    verify_bv_001(VECTORS / "BV-001.yaml")
    verify_bv_002(VECTORS / "BV-002.yaml")
    verify_av_001(VECTORS / "AV-001.yaml")
    verify_wv_001(VECTORS / "WV-001.yaml")
    verify_mv_001(VECTORS / "MV-001.yaml")
    derived = verify_av_101(VECTORS / "AV-101.yaml")
    verify_wv_101(VECTORS / "WV-101.yaml", derived)
    verify_mv_101(VECTORS / "MV-101.yaml", derived)
    print("Verified: BV-001 BV-002 AV-001 AV-101 WV-001 WV-101 MV-001 MV-101")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
