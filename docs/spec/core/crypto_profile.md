# Saffron Cryptographic Profile Appendix

## 1. Purpose

This document defines the cryptographic profile requirements for Saffron.

It is intended to make independent implementations converge on the same security properties without inventing custom cryptography.

It does not define an operational carrier-embedding format.

## 2. Design Rules

All conforming implementations MUST:

- use a mutually authenticated session establishment profile
- use forward secrecy
- use explicit key separation
- use authenticated encryption for all in-session messages
- bind cryptographic state to session, direction, and epoch
- implement replay protection
- support credential revocation and epoch rollover

Implementations MUST NOT:

- invent proprietary cryptographic primitives
- reuse one key across handshake, transport, and session recovery roles
- treat transport integrity as optional

## 3. Required Cryptographic Roles

The implementation MUST define distinct material for:

- handshake authentication
- handshake confirmation
- client-to-gateway traffic protection
- gateway-to-client traffic protection
- resume-token derivation
- exporter material, if used for diagnostics or conformance traces

These roles MUST remain cryptographically separated.

## 4. Algorithm Registry Model

Saffron MUST use named algorithm identifiers rather than implicit algorithm choice.

Required registry classes:

- `kex_profile_id`
- `aead_profile_id`
- `hash_profile_id`
- `sig_profile_id`
- `session recovery_profile_id`

Each deployment or bootstrap data MUST identify the allowed set.

## 5. Mandatory-to-Implement Baseline

The protocol package SHOULD define one mandatory-to-implement baseline cryptographic suite for interoperability testing.

That baseline suite SHOULD specify:

- one authenticated key establishment profile
- one AEAD profile
- one hash/KDF profile
- one bootstrap data signature profile
- one resume-token profile

Additional suites MAY be supported, but implementations SHOULD converge on one baseline first.

## 6. Handshake Requirements

The authenticated establishment phase MUST:

- authenticate both peers or equivalent service identity and client authorization
- derive fresh transport keys
- derive an epoch identifier or equivalent epoch-binding state
- derive session recovery material if session recovery is enabled
- produce an explicit handshake confirmation condition before entering `active`

The handshake transcript MUST bind:

- session identity
- chosen cryptographic suite identifiers
- authenticated peer identity and authorization context
- the canonical establishment message sequence or equivalent fixed handshake
  fields

## 7. Traffic Protection Requirements

Every in-session message MUST be protected with AEAD or equivalent authenticated encryption.

Associated data MUST include enough context to prevent:

- direction confusion
- epoch confusion
- stream-context confusion where relevant
- message-class substitution

At minimum, associated data SHOULD bind:

- protocol version
- message class
- session reference
- epoch reference
- direction
- sequence reference
- stream reference when applicable

## 8. Nonce and Sequence Requirements

Implementations MUST define one deterministic nonce construction rule per traffic profile.

The nonce rule MUST:

- be unique per protected message under one traffic key
- be derived from sequence context or equivalent monotonic state
- fail closed when uniqueness cannot be preserved

If retransmission reuses a protected message instance, the retransmitted ciphertext MUST remain consistent with the nonce rule and integrity semantics.

## 9. Epoch Rollover Requirements

Epoch rollover MUST:

- be authenticated
- have explicit transition semantics
- preserve replay safety
- avoid indefinite overlap between old and new traffic keys

An implementation MUST define:

- rollover trigger conditions
- overlap window rules if any
- rejection behavior for expired epochs

## 10. Session Recovery-Token Requirements

Session Recovery tokens or equivalent resumable proof objects MUST:

- be derived from authenticated session state
- be short-lived
- be integrity protected
- be invalidatable by credential revocation or epoch policy

Session Recovery tokens MUST NOT:

- act as long-lived bearer credentials
- imply that old inflight payload remains valid

## 11. Bootstrap record Signature Policy

The bootstrap data layer MUST define:

- allowed signature algorithms by identifier
- key identifier format
- minimum number of valid signatures required by policy
- trusted key selection behavior
- rotation and supersession behavior

One valid signature MAY be sufficient for a small deployment, but this MUST be an explicit policy choice.

## 12. Failure Semantics

Cryptographic failure handling MUST follow these rules:

- handshake verification failure MUST NOT produce a positive oracle
- message authentication failure MUST NOT mutate transport state beyond bounded counters
- replay detection MUST NOT duplicate application delivery
- signature-verification failure MUST reject bootstrap data activation

## 13. Conformance

An implementation conforms to this document if it:

- names its cryptographic suite choices explicitly
- preserves role separation
- protects every in-session message with authenticated encryption
- defines deterministic nonce uniqueness rules
- implements authenticated epoch rollover
- if session recovery is implemented, uses bounded resume-token or equivalent
  recovery-proof semantics

## 14. Further Work

Any later interoperability document would need to define:

- exact baseline suite identifiers
- KDF tree
- nonce construction
- bootstrap data signature algorithm requirements
- any later establishment-time profile, carrier, or capability negotiation
  fields if those are introduced on the wire
