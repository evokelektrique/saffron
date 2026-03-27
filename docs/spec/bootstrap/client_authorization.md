# Saffron Client Authorization Lifecycle

## 1. Purpose

This document fixes the recommended lifecycle for client authorization.

It describes how a client becomes eligible to establish sessions and how that eligibility changes over time.

## 2. Baseline Model

Each client has:

- long-term identity keypair

The gateway side uses:

- allowed client public keys
- or signed client authorization objects bound to client public keys

The baseline model separates:

- client identity material
- proof of current access
- session traffic keys derived later during establishment

## 3. Lifecycle Stages

- create
- enroll
- active
- rotating
- revoked
- expired

Implementations MAY track additional local substates, but they MUST preserve these conceptual lifecycle stages.

## 4. Create

The client generates or imports its long-term identity keypair.

Private keys remain client-local.

Private keys MUST NOT be distributed inside bootstrap files.

## 5. Enroll

Enrollment establishes that the client public key is authorized for network access.

The exact enrollment mechanism remains deployment-specific. The baseline model is defined later in this document.

Enrollment SHOULD bind at least:

- client public key
- validity window
- allowed network scope or service scope
- revocation handle or equivalent identifier

## 6. Active

An active authorized client may establish sessions under current network rules.

Active authorization MAY still be denied at runtime due to:

- quota exhaustion
- route unavailability
- current feature restrictions

## 7. Rotating

Client authorization may rotate by:

- replacing the authorized public key
- issuing a new authorization object
- expiring the old authorization on a bounded schedule

Rotation SHOULD avoid abrupt loss of service by allowing bounded overlap between old and new authorization when policy allows.

## 8. Revoked

A revoked client:

- MUST NOT establish new sessions
- MUST NOT use session recovery

Active sessions SHOULD terminate or become non-renewable according to policy.

Revocation SHOULD take effect before any later recovery attempt.

## 9. Expired

Expired authorization behaves like revoked authorization unless renewed.

## 10. Authorization Checks During Establishment

During authenticated establishment, the owner gateway SHOULD verify:

- client proof of key possession
- authorization validity window
- revocation status
- compatibility with current network rules

The gateway SHOULD reject invalid authorization without revealing high-information failure details.

## 10A. Time Validity Discipline

Authorization validity depends on explicit wall-clock discipline.

Rules:

- `not_before` and `not_after` MUST be checked against local wall-clock time
- deployments MUST define one bounded skew tolerance for these checks
- authorization MUST be rejected if the local clock is outside the allowed
  validity discipline for trust decisions
- a node with uncertain wall-clock state MUST fail closed for new
  authorization-dependent session establishment
- readiness SHOULD expose time-validity failure without exposing the full
  authorization object

Current server/runtime status:

- authorization validity windows are checked against the local wall clock during
  session establishment
- broader startup and readiness handling for uncertain or invalid wall-clock
  state remains deferred from current server baseline conformance

The deployment validity policy MUST define:

- one skew budget for future-dated authorization
- one skew budget for expired authorization
- one operator-visible failure class for time-invalid rejection

Internal telemetry distinguishes these rejection classes:

- `authorization_not_yet_valid`
- `authorization_expired`
- `authorization_time_invalid`

These classes MAY be collapsed for external clients, but internal operator
telemetry SHOULD preserve the distinction.

## 11. Baseline Authorization Object

The baseline signed client authorization object is fixed to the following logical fields:

- `authorization_id`
- `service_id`
- `client_public_key`
- `issuer_key_id`
- `not_before`
- `not_after`
- `access_class`
- `feature_flags`
- `revocation_handle`
- `signature`

Rules:

- `authorization_id` identifies one authorization instance
- `service_id` binds the authorization to one Saffron service scope
- `client_public_key` is the long-term client identity key being authorized
- `issuer_key_id` identifies the signing authorization issuer
- `not_before` and `not_after` define the validity window
- `access_class` defines the bounded access level
- `feature_flags` carry optional bounded capabilities
- `revocation_handle` identifies the object for later revocation

The authorization object MUST NOT contain:

- client private key material
- reusable traffic keys
- session recovery secrets

## 12. Baseline Access Classes

The baseline `access_class` registry is:

- `standard`
- `restricted`
- `operator`

Rules:

- `standard` is the normal client class
- `restricted` may impose tighter quotas or route constraints
- `operator` is for bounded operational tooling and MUST NOT be used as a generic public default

## 13. Baseline Revocation Distribution

Revocation is distributed as a signed revocation object or equivalent signed revocation list entry containing:

- `revocation_handle`
- `issuer_key_id`
- `revoked_at`
- `reason_code`
- `signature`

The owner gateway MUST reject authorization objects whose `revocation_handle` is revoked.

## 14. Baseline Authorization Object Encoding

The baseline authorization object uses canonical binary encoding with:

- fixed field order
- unsigned integers in network byte order
- length-prefixed variable-length fields
- canonical boolean and flag encoding
- signature over the exact canonical bytes preceding the signature field

The canonical field order is:

1. `authorization_id`
2. `service_id`
3. `client_public_key`
4. `issuer_key_id`
5. `not_before`
6. `not_after`
7. `access_class`
8. `feature_flags`
9. `revocation_handle`
10. `signature`

Baseline field widths:

- `authorization_id`: 16 bytes
- `service_id`: 16 bytes
- `client_public_key`: 32 bytes for the baseline suite
- `issuer_key_id`: 8 bytes
- `not_before`: 8 bytes
- `not_after`: 8 bytes
- `access_class`: 1 byte
- `feature_flags`: 4 bytes
- `revocation_handle`: 16 bytes
- `signature`: variable length, length-prefixed

Unknown trailing fields are invalid in the baseline version.

## 15. Baseline Authorization Posture

The baseline authorization posture is:

- long-term client keypair
- per-client authorization
- bounded lifetime
- explicit revocation

## 16. Deferred Items

Not frozen here:

none at the authorization-lifecycle level

## 17. Baseline Enrollment Transport

The baseline enrollment transport is out-of-band bootstrap distribution plus signed authorization delivery.

Enrollment proceeds in this order:

1. client generates long-term identity keypair locally
2. client exports only `client_public_key`
3. enrollment authority validates client eligibility by deployment-specific means
4. enrollment authority issues signed authorization object
5. client imports:
   - bootstrap file
   - signed authorization object

Enrollment transport rules:

- private keys MUST remain client-local
- enrollment MAY use file import, QR import, local secure transfer, or administrative provisioning
- enrollment MUST NOT depend on an unauthenticated live session to the gateway
- authorization issuance and bootstrap distribution MAY be separate steps

The baseline protocol therefore assumes:

- bootstrap file import is out-of-band
- client authorization import is out-of-band
- authenticated network access begins only after both are present
