# Saffron Authentication Appendix

## 1. Purpose

This document defines the authentication model for Saffron at the protocol level.

It covers:

- trust inputs
- authentication phases
- transcript requirements
- confirmation requirements
- credential and revocation behavior
- session recovery interaction
- failure semantics

It does not define a public carrier-embedding format for the handshake.

## 2. Authentication Model

Saffron authentication has three layers:

1. bootstrap data trust validation
2. authenticated session establishment
3. continuous in-session message authentication

Each layer is required for a valid session.

## 3. Trust Inputs

Before session establishment, the client MUST possess valid bootstrap data from an imported bootstrap file.

The bootstrap data provides:

- service identity
- trusted keys
- gateway list
- deployment profile defaults
- network rules
- feature flags

The client MUST validate the bootstrap data before using it for session establishment.

Related documents:

- [bootstrap_schema.md](../bootstrap/bootstrap_schema.md)
- [bootstrap_serialization.md](../bootstrap/bootstrap_serialization.md)

## 4. Authentication Phases

The authenticated session lifecycle consists of these phases:

- `prevalidated`
- `establishing`
- `confirming`
- `active`
- `resuming`
- `expired`

### 4.1 Phase Rules

- `prevalidated` means the bootstrap data and local policy are accepted.
- `establishing` means an authenticated handshake is in progress.
- `confirming` means cryptographic establishment has progressed far enough that both sides can test key agreement, transcript consistency, and explicit post-derivation confirmation.
- `active` means explicit handshake confirmation has succeeded and application data is eligible for authenticated processing.
- `resuming` means a reserved future phase for bounded session restoration when
  a concrete recovery profile is implemented.
- `expired` means the session or credentials are no longer valid.

## 5. Authentication Flow

```mermaid
sequenceDiagram
    participant C as Client
    participant G as Gateway

    C->>C: Validate bootstrap data
    C->>G: Establishment initiation
    G->>G: Validate bootstrap data-linked policy and gateway state
    G-->>C: Establishment response
    C->>C: Verify gateway identity and transcript inputs
    C->>G: Establishment continuation
    G->>G: Verify client authorization and transcript state
    G-->>C: Handshake confirmation material
    C->>C: Verify confirmation and derive active session state
    C-->>G: Active-session confirmation
    G->>G: Mark session active
```

The number of message flights is not fixed by this document. The required semantics are fixed.

### 5.1 Baseline Confirmation Boundary

The baseline protocol requires one explicit authenticated confirmation step
after key derivation and before the gateway treats the session as fully active.

That confirmation step MAY be:

- one standalone authenticated confirmation message
- one authenticated control message whose sole purpose is confirmation
- one authenticated establishment-continuation message that is defined to carry
  confirmation semantics

Rules:

- the gateway MUST NOT process application `data` as valid before confirmation succeeds
- the client MUST verify gateway confirmation material before sending the
  confirmation step
- confirmation failure MUST discard provisional session state except for
  bounded diagnostics

## 6. Establishment Requirements

The establishment phase MUST provide:

- mutual authentication or equivalent authenticated service identity plus client authorization
- forward secrecy
- key separation
- suite negotiation or suite confirmation
- transcript binding
- explicit active-session confirmation, carried by `client_finish` and
  `gateway_finish` in the current baseline

The establishment phase MUST derive:

- session identifier or equivalent session binding
- epoch identifier or equivalent epoch binding
- client-to-gateway traffic protection state
- gateway-to-client traffic protection state
- session recovery derivation material if session recovery is enabled

## 7. Handshake Transcript

### 7.1 Transcript Scope

The handshake transcript MUST bind all context necessary to prevent:

- service confusion
- gateway confusion
- bootstrap data confusion
- suite confusion
- capability confusion within the baseline establishment surface
- confusion about handshake inputs that are explicit on the wire

### 7.2 Transcript Inputs

The transcript MUST cover:

- protocol version
- bootstrap data identity
- bootstrap data issuer or trusted-key context sufficient for verification
- service identity
- selected or negotiated cryptographic suite identifiers
- gateway identity
- client authorization context
- freshness contribution from both sides
- the exact encoded establishment messages in transmission order

For the current baseline:

- transcript inputs are limited to values concretely carried or fixed by the
  handshake itself
- deployment profile identifiers are not transcript inputs because no profile
  choice is negotiated or represented during establishment
- carrier family identifiers are not transcript inputs because the
  carrier-embedding family is not represented inside the authenticated
  establishment messages
- capability summary is not a baseline transcript input because the baseline
  establishment protocol does not exchange one

### 7.3 Transcript Rules

- transcript inputs MUST be immutable once handshake confirmation begins
- transcript validation failure MUST abort establishment
- transcript mismatch MUST NOT yield a positive oracle

## 8. Gateway Authentication

The client authenticates the gateway using:

- trusted keys derived from the validated bootstrap data
- gateway identity bound into the establishment transcript
- handshake confirmation material derived from the agreed transcript

Gateway authentication MUST fail if:

- the gateway identity is inconsistent with bootstrap data trust
- the transcript cannot be validated
- confirmation material is invalid

## 9. Client Authentication And Authorization

The gateway authenticates and authorizes the client using:

- bootstrap data-approved network rules
- establishment transcript bindings
- proof of credential possession or equivalent authorization proof

The protocol requires that client authentication and authorization be tied to the same establishment context. Authorization MUST NOT be evaluated on unauthenticated metadata alone.

## 10. Confirmation Rules

Entering `active` requires explicit confirmation.

Rules:

- both peers MUST verify that they derived consistent session context
- at least one authenticated confirmation step MUST occur after key derivation
- application data MUST NOT be processed as valid until confirmation succeeds
- the gateway MUST keep any pre-active session context bounded until
  confirmation completes or times out

If one side derives keys but confirmation fails:

- the session MUST be discarded
- no partial active state may survive except bounded diagnostics

## 11. In-Session Authentication

After establishment, every protocol message MUST be authenticated.

In-session authentication properties:

- each message is bound to the active session
- each message is bound to the current epoch
- each message is bound to one direction
- sequence context is authenticated
- stream context is authenticated where applicable

This prevents the session from degrading into an unauthenticated carrier after initial login.

## 12. Client Access

Client access handling MUST follow bootstrap data network rules.

Rules:

- credentials MUST be short-lived or revocable
- credential acceptance MUST be policy-driven
- credential expiry MUST prevent creation of new authenticated session state
- credential revocation MUST terminate or prevent future establishment according to policy

The protocol does not require one credential type. It requires bounded client access rules and authenticated establishment semantics.

## 13. Revocation Behavior

Revocation may apply to:

- bootstrap data trust material
- gateway trust material
- client authorization material
- session recovery material

Revocation effects:

- future establishment attempts MUST fail after revocation is recognized
- session recovery derived from revoked state MUST fail
- active sessions MAY be terminated immediately or at the next policy check, depending on deployment policy

## 14. Session Recovery Interaction

Session Recovery is a continuation of an already authenticated relationship,
not a substitute for full authentication.

Current baseline status:

- explicit post-derivation confirmation remains baseline and is carried by
  `client_finish` and `gateway_finish`
- establishment may derive bounded recovery material and signal
  `recovery_allowed`
- live session recovery and `resuming` transitions are deferred from current
  server baseline conformance

If a later recovery profile is implemented:

Session Recovery rules:

- session recovery MUST be bound to prior authenticated session state
- session recovery MUST be bounded in time
- session recovery MUST be invalidatable by revocation or epoch policy
- session recovery success MUST restore only bounded state
- session recovery failure MUST fall back to fresh establishment if policy allows
- session recovery proof MUST be bound to session identity, epoch policy, and a
  bounded expiration window
- session recovery MUST NOT recreate streams or queued payload beyond the
  implementation's bounded retained-state policy

Session Recovery MUST NOT be treated as a long-lived bearer token mechanism.

## 15. Failure Semantics

Authentication failure behavior MUST minimize confirmation value for unauthorized observers.

### 15.1 Unauthenticated Failure

Before establishment succeeds:

- failures MUST remain low-information
- the gateway MUST NOT expose whether a near-valid credential or transcript was presented
- no long-lived session state may be allocated

### 15.2 Authenticated Failure

After a session exists:

- invalid authenticated messages MUST fail closed
- replayed messages MUST NOT duplicate delivery
- epoch mismatch MUST trigger rejection according to epoch policy

## 16. State Transitions

Authentication-relevant transitions are summarized here:

```mermaid
stateDiagram-v2
    [*] --> Prevalidated
    Prevalidated --> Establishing : establishment started
    Establishing --> Confirming : key agreement and transcript checks passed
    Confirming --> Active : explicit confirmation passed
    Confirming --> Expired : confirmation failed
    Active --> Expired : credential expiry, revocation, or teardown
```

A later recovery profile may add the reserved `resuming` transitions once its
recovery proof and restoration rules are defined concretely.

## 17. Conformance Requirements

An implementation conforms to this document if it:

- validates bootstrap trust before establishment
- implements authenticated establishment with forward secrecy
- binds transcript inputs to service, suite, bootstrap, and peer context
- requires explicit confirmation before entering `active`
- authenticates every in-session message
- if session recovery is implemented, enforces bounded session recovery
  semantics
- enforces revocation and expiry behavior

## 18. Related Documents

- [spec.md](spec.md)
- [implementation_design.md](implementation_design.md)
- [state_machine.md](state_machine.md)
- [crypto_profile.md](crypto_profile.md)
