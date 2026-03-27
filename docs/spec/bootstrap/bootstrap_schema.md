# Saffron Bootstrap Data Schema

## 1. Purpose

This document defines the bootstrap data used to initialize a client before any session exists.

The bootstrap data is an authenticated policy object distributed out of band. It is not discovered through the same unstable path it is meant to help establish.

The bootstrap data carries:

- trusted keys
- gateway list
- profile defaults
- network rules
- feature flags

## 2. Design Goals

The bootstrap data MUST be:

- language-neutral
- compact
- versioned
- authenticated
- revocable
- safe to cache for bounded time

The bootstrap data MUST NOT:

- require live network discovery to become usable
- contain unbounded mutable state
- imply unlimited trust in stale configuration

## 3. Bootstrap Data Lifecycle

```mermaid
stateDiagram-v2
    [*] --> Unavailable
    Unavailable --> Loaded : bootstrap data acquired
    Loaded --> Validated : signature/trust check passes
    Validated --> Active : policy accepted locally
    Active --> Stale : validity window exceeded
    Active --> Revoked : revocation recognized
    Stale --> Replaced : newer bootstrap data acquired
    Revoked --> Replaced : replacement bootstrap data acquired
    Replaced --> Validated
```

## 4. Bootstrap Data Envelope

The bootstrap data envelope conceptually contains:

| Field | Purpose |
|---|---|
| `record_version` | schema version |
| `record_id` | unique bootstrap data identifier |
| `issued_at` | issuance timestamp or monotonic issuance marker |
| `not_before` | earliest validity point |
| `not_after` | latest validity point |
| `bootstrap_issuer_id` | identity of issuing authority |
| `subject_id` | target service or deployment identity |
| `payload` | authenticated bootstrap data body |
| `signature_set` | one or more signatures or equivalent proofs |

The exact serialization format is defined separately in [bootstrap_serialization.md](bootstrap_serialization.md).

## 5. Bootstrap Data Body

### 5.1 Required Fields

| Field | Purpose |
|---|---|
| `service_id` | logical network/service identifier |
| `trusted_keys` | verification material for session establishment |
| `gateway_list` | bounded set of gateway identifiers or hints |
| `profile_default` | default deployment profile |
| `profile_allowlist` | allowed deployment profiles |
| `network_rules` | structured rules for transport, access, session recovery, updates, and telemetry |
| `feature_flags` | bounded feature toggles |

### 5.2 Optional Fields

| Field | Purpose |
|---|---|
| `gateway_priority_list` | local preference hints |
| `path_diversity_hints` | diversity goals or constraints |
| `bootstrap_notes` | human-readable operator notes |
| `replacement_hint` | bootstrap data replacement guidance |

Optional fields MUST NOT weaken validation of required fields.

## 6. Trusted Keys

The `trusted_keys` MUST be sufficient to authenticate later session establishment.

Requirements:

- MUST support rotation
- MUST support overlap during transition
- MUST be bounded in size
- MUST be tied to validity windows

An implementation MAY accept multiple concurrent trusted keys to enable phased rotation.

## 7. Gateway List

The `gateway_list` is a bounded list of possible service endpoints or gateway identities.

Rules:

- hints MAY include names, identifiers, or abstract endpoint references
- hints MUST be treated as candidates, not guarantees
- hints MUST be safe to ignore if local policy or runtime conditions reject them
- stale hints MUST NOT override valid trust material

## 8. Profile Policy

### 8.1 `profile_default`

The default profile selected when no stronger local reason exists.

Rules:

- MUST be one of the allowed profiles
- MUST NOT become more permissive without bootstrap data replacement or authenticated policy update

### 8.2 `profile_allowlist`

The complete set of profiles that a client may use for this service.

Rules:

- local policy MAY further restrict the allowlist
- the bootstrap data MUST NOT enable profiles outside known protocol semantics

## 9. Network Rules

The `network_rules` field is a structured rules object.

It SHOULD include:

- allowed transport classes
- allowed carrier classes
- client access requirements
- session recovery behavior
- update and replacement behavior
- telemetry behavior

Example abstract families:

- `web-encrypted`
- `dns-encrypted`
- `dns-plain-emergency`

Rules:

- at least one carrier class MUST be allowed
- local policy MAY narrow the rules further
- network rules MUST NOT imply unlimited fallback behavior
- client access requirements MUST remain bounded
- session recovery MUST remain stricter than full fresh establishment
- update and replacement behavior MUST remain authenticated
- telemetry behavior MUST remain optional for protocol correctness

## 10. Feature Flags

`feature_flags` are bounded booleans or enums for coarse behavior control.

Examples:

- `allow_session_recovery`
- `force_conservative_profile`
- `forbid_background_streams`
- `allow_profile_upgrade`

Rules:

- flags MUST be authenticated
- unknown flags MUST be ignored or rejected by local policy
- flags MUST NOT silently weaken trust checks

## 11. Validation Procedure

A client validating bootstrap data MUST:

1. parse the bootstrap data envelope
2. check schema version support
3. verify validity window
4. verify one or more trusted signatures or equivalent proofs
5. validate required fields
6. apply local policy filters
7. activate the bootstrap data only if it remains acceptable

A client MUST reject bootstrap data that fails any mandatory validation step.

## 12. Revocation and Replacement

### 12.1 Revocation

Bootstrap data MAY be revoked by:

- explicit revocation object
- superseding bootstrap data with revocation semantics
- local operator policy

### 12.2 Replacement

Replacement rules:

- newer bootstrap data entries SHOULD supersede older bootstrap data entries with the same subject
- replacement SHOULD preserve overlap for trusted key rotation where possible
- replacement MUST NOT bypass signature verification

## 13. Caching Rules

Caching rules:

- bootstrap data MAY be cached locally until `not_after`
- implementations SHOULD refresh before expiry when safe
- stale bootstrap data entries MAY be retained for operator visibility but MUST NOT remain active

## 14. Abstract Example

Illustrative example. This is not a canonical serialization:

```text
record_version = 1
record_id = "bootstrap-2026-03-a"
bootstrap_issuer_id = "saffron-operator-a"
subject_id = "saffron-main"
service_id = "main-network"
profile_default = "P-STEADY"
profile_allowlist = ["P-SCARCE", "P-STEADY"]
network_rules = {carrier_allowlist: ["web-encrypted", "dns-encrypted", "dns-plain-emergency"], session_recovery_allowed: true, max_attempts: 1}
```

## 15. Conformance

An implementation conforms to this document if it:

- validates bootstrap data authenticity
- enforces bootstrap data validity windows
- applies profile and path constraints from the bootstrap data
- treats the bootstrap data as a bounded policy object
- supports revocation and replacement handling

## 16. Further Work

Bootstrap record interchange between implementations requires a concrete serialization and canonical signing procedure.
