# Saffron Cryptographic Baseline

## 1. Purpose

This document fixes the recommended cryptographic baseline at the profile level.

It covers:

- identity model
- handshake properties
- traffic-key model
- session recovery properties
- algorithm registry expectations
- cryptographic separation requirements
- failure-handling requirements

It does not publish an operational handshake transcript.

## 2. Baseline Identity Model

The baseline identity model is:

- gateway long-term identity keypair
- client long-term identity keypair
- trusted gateway verification material in bootstrap data
- per-client authorization by public-key-based identity or signed authorization object

Long-term identity keys are used for:

- authentication
- authorization binding
- revocation decisions

Long-term identity keys are NOT used directly as traffic-encryption keys.

## 3. Baseline Handshake Properties

The handshake MUST provide:

- mutual authentication
- forward secrecy
- transcript binding
- explicit confirmation
- derivation of short-lived symmetric traffic keys

The handshake SHOULD use authenticated ephemeral key exchange.

The handshake MUST bind at least:

- negotiated cryptographic profile
- session directionality
- selected gateway identity
- client authorization context
- bootstrap-derived trust context

## 4. Traffic Keys

The transport baseline uses symmetric traffic keys derived from the authenticated handshake.

The traffic-key model MUST provide:

- one client-to-gateway traffic key
- one gateway-to-client traffic key
- one mesh-transport traffic key
- separate internal-mesh traffic context
- separate session recovery derivation material

The traffic-key model SHOULD also provide separation by:

- epoch
- purpose
- transport layer

## 5. Baseline Traffic Protection

All traffic after establishment MUST use AEAD.

The baseline requirements are:

- authenticated encryption
- deterministic nonce uniqueness
- direction separation
- epoch separation
- replay-safe sequencing

Traffic protection MUST preserve cryptographic separation between:

- client-facing transport
- mesh transport
- session recovery material

## 6. Session Recovery

Session recovery MUST be:

- short-lived
- derivation-based
- invalidatable by revocation
- weaker than full fresh establishment

Session recovery MUST NOT become a long-lived bearer credential.

Session recovery SHOULD require recent authenticated session continuity and MUST be invalid once:

- authorization is revoked
- the bound epoch expires
- recovery lifetime elapses

## 7. Algorithm Registry

The implementation MUST expose explicit identifiers for:

- identity-key profile
- handshake profile
- AEAD profile
- hash/KDF profile
- session recovery profile

The project SHOULD converge on one baseline suite before allowing many alternatives.

## 8. Concrete Baseline Suite

The baseline cryptographic suite is fixed as:

- long-term client identity key: `Ed25519`
- long-term gateway identity key: `Ed25519`
- authenticated ephemeral key exchange: `X25519`
- hash and KDF: `HKDF-SHA-256`
- traffic protection AEAD: `AES-256-GCM`
- session recovery derivation: `HKDF-SHA-256` over authenticated exporter material

This baseline uses:

- signature-based identity authentication
- ephemeral Diffie-Hellman for forward secrecy
- derived symmetric traffic keys for transport

## 9. Baseline Handshake Structure

The baseline authenticated establishment has four conceptual messages:

1. `client_hello`
2. `gateway_hello`
3. `client_finish`
4. `gateway_finish`

The transcript MUST bind:

- protocol version
- selected crypto suite identifier
- bootstrap service context
- selected gateway identity
- client authorization identity or authorization object reference
- both ephemeral public keys

Compatibility and negotiation rules:

- the baseline handshake version and suite identifiers MUST be explicit inputs
  to transcript binding
- unsupported version or suite combinations MUST be rejected before session
  activation
- the current production baseline supports only exact `version = 1` and
  `suite_id = 1`
- mixed-version or mixed-suite rollout is not part of the current production
  baseline
- a downgraded or fallback suite MUST NOT be selected through ambiguous peer
  behavior alone

### 9.1 `client_hello`

Carries:

- protocol version
- requested crypto suite
- client ephemeral public key
- client authorization reference or bounded authorization object
- transcript nonce or transcript binding material

### 9.2 `gateway_hello`

Carries:

- selected crypto suite
- gateway ephemeral public key
- gateway identity proof bound to transcript
- acceptance or bounded rejection context

### 9.3 `client_finish`

Carries:

- client identity proof bound to transcript
- confirmation of selected suite and gateway identity

### 9.4 `gateway_finish`

Carries:

- gateway confirmation
- session activation confirmation
- initial epoch binding
- optional session recovery exporter seed

## 10. Traffic-Key Derivation

The baseline key schedule derives:

- `client_to_gateway_key`
- `gateway_to_client_key`
- `client_to_gateway_nonce_base`
- `gateway_to_client_nonce_base`
- `mesh_traffic_secret`
- `mesh_nonce_base`
- `session_recovery_secret`
- `exporter_secret`

The derivation inputs MUST include:

- shared ephemeral secret
- transcript hash
- authenticated client identity context
- authenticated gateway identity context

Version-separation rule:

- traffic keys, nonce bases, exporter material, and recovery material MUST
  remain bound to the negotiated version and suite context so that mixed-version
  deployments cannot accidentally share transport state across incompatible
  baselines

## 11. Nonce Construction

The baseline transport nonce is derived from:

- direction-specific nonce base
- epoch reference
- sequence reference

Rules:

- nonce uniqueness MUST hold per key
- `sequence_ref` MUST NOT wrap within one active key context
- epoch rollover MUST install new traffic keys before any sequence-space reuse

## 12. Session Recovery Baseline

Session recovery uses a short-lived recovery token derived from:

- `session_recovery_secret`
- session reference
- gateway identity
- client authorization identity
- recovery expiry

The recovery token MUST be:

- bound to one prior authenticated session context
- invalid after expiry
- invalid after client revocation
- unusable as a substitute for fresh long-term client authorization

Recovery compatibility rules:

- recovery tokens MUST NOT bridge unsupported version or suite transitions
- when deployment policy does not explicitly support recovery across a bounded
  compatibility window, fresh authenticated establishment is required

## 13. Baseline Direction

The baseline cryptographic direction is:

```text
long-term identity keys
+ authenticated ephemeral handshake
+ derived symmetric traffic keys
```

This is preferred over:

- static shared symmetric network secrets
- unauthenticated transport encryption
- long-lived bearer recovery tokens

## 14. Separation Rules

The cryptographic baseline MUST preserve the following separations:

- client identity proof != traffic encryption key
- gateway identity proof != traffic encryption key
- session recovery material != long-term client authorization
- mesh protection != client-facing transport protection

Compromise of one session traffic key SHOULD NOT reveal:

- prior session traffic
- other concurrent sessions
- long-term identity private keys

## 15. Failure Rules

Cryptographic failure MUST fail closed.

Examples:

- unsupported crypto profile -> reject establishment
- authentication failure -> reject establishment or message
- nonce-space exhaustion -> terminate affected security context
- recovery-token failure -> reject recovery and fall back to fresh establishment if allowed

Implementations MUST NOT silently downgrade from authenticated encrypted operation to weaker transport semantics.

## 16. Security Rationale

This baseline is recommended because it gives:

- clear identity
- per-client revocation
- forward secrecy
- efficient symmetric traffic protection

without requiring custom cryptography.

## 17. Baseline KDF Tree

The baseline HKDF tree is fixed as:

1. `handshake_secret`
2. `handshake_confirm_secret`
3. `traffic_secret_c2g`
4. `traffic_secret_g2c`
5. `nonce_base_c2g`
6. `nonce_base_g2c`
7. `mesh_traffic_secret`
8. `mesh_nonce_base`
9. `session_recovery_secret`
10. `exporter_secret`

Derivation inputs are:

- shared ephemeral secret
- transcript hash
- client identity context
- gateway identity context
- protocol version
- selected crypto suite id

The labeled HKDF `info` strings are fixed as:

- `saffron/handshake`
- `saffron/handshake-confirm`
- `saffron/traffic-c2g`
- `saffron/traffic-g2c`
- `saffron/nonce-c2g`
- `saffron/nonce-g2c`
- `saffron/mesh-traffic`
- `saffron/mesh-nonce`
- `saffron/recovery`
- `saffron/exporter`

## 18. Baseline Handshake Object Encoding

The baseline handshake object encoding is:

- fixed field order
- unsigned integer fields in network byte order
- length-prefixed variable-length fields
- canonical transcript hashing over the exact encoded object bytes

Signature inputs are:

- the transcript hash up to the signing point
- the protocol version
- the selected crypto suite id
- the signer's long-term identity key id

The baseline handshake message bodies use these logical field orders:

### 19.1 `client_hello`

1. `version`
2. `requested_suite_id`
3. `client_ephemeral_public_key`
4. `authorization_encoding_type`
5. `authorization_bytes`
6. `transcript_binding_nonce`

### 19.2 `gateway_hello`

1. `version`
2. `selected_suite_id`
3. `gateway_ephemeral_public_key`
4. `gateway_key_id`
5. `gateway_signature`
6. `gateway_status`

### 19.3 `client_finish`

1. `version`
2. `client_key_id`
3. `client_signature`
4. `client_confirm`

### 19.4 `gateway_finish`

1. `version`
2. `gateway_key_id`
3. `gateway_confirm`
4. `initial_epoch_ref`
5. `recovery_mode`
6. optional `recovery_export_seed`

## 19. Signature Staging Points

The baseline transcript hash evolves cumulatively over canonical encoded handshake objects in transmission order.

The signature staging points are fixed as:

- `gateway_signature` signs the transcript hash after `client_hello` and before the unsigned fields of `gateway_hello` are finalized
- `client_signature` signs the transcript hash after `gateway_hello` is finalized
- `gateway_confirm` is derived from the transcript hash after `client_finish`

The baseline signing inputs are:

### 19.1 Gateway Signature Input

```text
H(
  encode(client_hello)
  || version
  || selected_suite_id
  || gateway_ephemeral_public_key
  || gateway_key_id
)
```

### 19.2 Client Signature Input

```text
H(
  encode(client_hello)
  || encode(gateway_hello)
  || version
  || client_key_id
)
```

### 19.3 Gateway Confirm Input

```text
H(
  encode(client_hello)
  || encode(gateway_hello)
  || encode(client_finish)
  || version
  || initial_epoch_ref
)
```

Where `H` is the transcript hash function implied by the selected baseline suite.

## 20. Deferred Items

Not frozen here:

none at the cryptographic-baseline level

## 21. Failed Establishment Rejection Body

Failed establishment responses MUST remain low-information and bounded.

The baseline rejection body carried in a failed `gateway_hello` or equivalent rejection response is:

- `version`: 1 byte
- `selected_suite_id`: 2 bytes
- `rejection_code`: 2 bytes
- `retry_after_class`: 1 byte
- `rejection_flags`: 2 bytes

Baseline `rejection_code` registry:

- `0x0001`: malformed_request
- `0x0002`: unsupported_version
- `0x0003`: unsupported_suite
- `0x0004`: authorization_invalid
- `0x0005`: authorization_expired
- `0x0006`: authorization_revoked
- `0x0007`: gateway_unavailable
- `0x0008`: policy_denied

Rules:

- rejection bodies MUST NOT disclose whether a near-valid client identity was otherwise acceptable
- rejection bodies MUST NOT include route details
- rejection bodies MUST NOT include quota internals
- `retry_after_class` is advisory and class-based, not an exact timestamp

Baseline `retry_after_class` registry:

- `0`: no retry guidance
- `1`: short backoff
- `2`: medium backoff
- `3`: long backoff
