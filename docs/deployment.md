# Saffron Deployment

## 1. Purpose

This document covers deployment structure and operational boundaries.

It focuses on:

- deployment roles
- environment separation
- configuration lifecycle
- staged rollout
- operational state handling
- safety constraints

It does not provide a public step-by-step deployment recipe. It sets the
architectural and operational boundaries for isolated prototype work and
production operation.

## 2. Deployment Model

Saffron deployments are organized around four logical planes:

- client plane
- bootstrap plane
- gateway plane
- exit side

In a prototype, these planes may be colocated, but the protocol does not require that layout.

## 3. Deployment Roles

### 3.1 Client Plane

The client plane consists of end-user or operator-controlled client agents.

Responsibilities:

- import bootstrap data entries
- validate trusted keys and signatures
- store multiple bootstrap data entries
- select active bootstrap data and gateway candidate
- maintain session and path state
- expose local proxy interfaces

### 3.2 Bootstrap Plane

The bootstrap plane distributes signed bootstrap data.

Responsibilities:

- generate bootstrap data
- sign bootstrap data
- rotate bootstrap data and trust material
- distribute bootstrap data out of band
- publish revocation or replacement information

The bootstrap plane is the source of trust and policy, not a live transport endpoint.

### 3.3 Gateway Plane

The gateway plane terminates authenticated Saffron sessions.

Responsibilities:

- participate in authenticated session establishment
- validate and decrypt protocol messages
- enforce replay, expiry, and profile policy
- manage bounded queues
- attach sessions to egress bindings

### 3.4 Exit Side

The exit side provides bounded outbound network access for authenticated sessions.

Responsibilities:

- forward proxied traffic to public destinations
- receive return traffic
- enforce accounting and quota policy
- detach stale or expired egress bindings

## 4. Topology

A minimal deployment topology is:

```text
client
  -> bootstrap data
  -> selected gateway
  -> gateway queue/session layer
  -> egress binding
  -> public network
```

A multi-gateway deployment topology is:

```text
client
  -> bootstrap data with gateway list
  -> one selected owner gateway from candidate set
  -> one forwarder when the baseline route shape is available
  -> exit side
  -> public network
```

Baseline route shape:

```text
owner gateway -> forwarder -> exit side
```

Fallback route shape:

```text
owner gateway -> exit side
```

The fallback route is a bounded degradation mode, not the preferred steady
state for a healthy multi-gateway deployment.

## 5. Environment Separation

Deployments SHOULD distinguish at least these environments:

- development
- simulation
- isolated prototype
- production deployment

### 5.1 Development

Use for:

- protocol implementation work
- bootstrap data tooling
- local integration tests

Properties:

- synthetic trust material
- synthetic gateway records
- no public exposure

### 5.2 Simulation

Use for:

- path impairment modeling
- profile tuning
- metrics validation
- state-machine verification

Properties:

- no public client enrollment
- synthetic or replayed traces

### 5.3 Isolated Prototype

Use for:

- bounded end-to-end tests
- queue and retry validation
- bootstrap data rotation drills
- gateway failover tests

Properties:

- small trusted participant set
- explicit operational boundaries
- no public recruitment

### 5.4 Production Deployment

Use for:

- operator-managed production service posture
- explicit trust material and topology
- readiness, rollback, and durable operator-state validation

Properties:

- no synthetic bootstrap or checked-in deployment keys
- no loopback-only listener defaults
- explicit listener, DNS, and topology configuration
- explicit durable operator-state expectations

## 6. Bootstrap Distribution

Bootstrap data is distributed out of band through the `saffron://` import format or an equivalent local bootstrap file. A deployment may emit the active signed bootstrap as a `saffron://...` import string for operator distribution, but the URI remains only a transport wrapper around the signed bootstrap object.

Deployment rules:

- bootstrap data MUST be signed before distribution
- clients MUST validate bootstrap data before activation
- bootstrap data replacement MUST be authenticated
- stale bootstrap data entries MUST age out

Bootstrap distribution is separate from session transport.

## 7. Gateway Deployment

### 7.1 Gateway Registration

A gateway becomes eligible for client selection only if:

- it is represented in valid bootstrap data
- its trust relationship matches bootstrap data policy
- it is within validity scope
- it is not retired or revoked

### 7.2 Gateway Grouping

Gateways MAY be grouped by:

- service identity
- replacement group
- regional hint
- operator scope

Grouping does not weaken per-gateway validation.

### 7.3 Gateway Retirement

A gateway MUST be retired for new session selection when:

- bootstrap data policy removes it
- trust material is revoked
- validity scope ends
- local operator policy disables it

## 8. Exit Deployment

The exit side SHOULD remain logically separate from the gateway plane.

Benefits:

- cleaner policy enforcement
- cleaner accounting
- safer rotation of egress resources
- reduced coupling between DNS-facing and outbound-facing components

A prototype MAY colocate gateway and egress roles, but production-oriented architecture SHOULD model them separately.

## 9. Configuration Lifecycle

Each deployment manages three independent lifecycles:

- bootstrap data lifecycle
- gateway lifecycle
- session lifecycle

### 9.1 Bootstrap Data Lifecycle

States:

- issued
- distributed
- active
- stale
- replaced
- revoked

### 9.2 Gateway Lifecycle

States:

- candidate
- healthy
- degraded
- cooldown
- retired

### 9.3 Session Lifecycle

States:

- pending
- active
- degraded
- resuming
- closing
- expired

These lifecycles are related but not identical.

## 10. Deployment Profiles

Deployments MUST choose profile defaults from:

- `P-SCARCE`
- `P-STEADY`
- `P-OPPORTUNISTIC`

Profile selection governs:

- timeout behavior
- retry budgets
- queue limits
- stream admission
- telemetry policy

Deployments SHOULD start from the most conservative profile consistent with the environment.

## 11. Client Enrollment

Client enrollment is the process by which a client receives and activates one or more bootstrap data entries.

Enrollment rules:

- enrollment MUST occur through a signed bootstrap object
- local metadata MUST remain separate from signed bootstrap data
- invalid bootstrap data entries MUST NOT be activated
- revoked bootstrap data entries MUST NOT be used for new sessions

## 12. Rotation And Replacement

Deployments MUST support rotation of:

- bootstrap data entries
- trusted keys
- gateways
- credentials

Rotation rules:

- overlap windows MUST be bounded
- replacement material MUST be authenticated
- clients SHOULD support coexistence of old and new bootstrap data entries during valid overlap periods

## 13. Revocation

Deployments MUST define revocation handling for:

- bootstrap data entries
- gateway eligibility
- client authorization material
- session recovery material

Revocation effects:

- prevent new session establishment from revoked state
- invalidate session recovery derived from revoked state
- terminate or mark non-renewable active sessions according to policy

## 13A. Time Validity And Clock Discipline

Production-targeted deployments MUST define a trusted time-validity posture.

Rules:

- bootstrap and authorization validity checks MUST use bounded wall-clock policy
- clock skew tolerance MUST be explicit and consistent across the deployment
- if local wall-clock state is missing, implausible, or outside allowed skew,
  trust decisions MUST fail closed
- readiness MUST NOT report healthy when time-validity requirements for trust
  checks are not met
- time-discipline failures SHOULD be operator-visible without leaking client or
  destination data

Controlled prototype runs MAY use simpler time sources, but production
deployments MUST treat time validity as part of the trust boundary, not as an
informal host assumption.

Current server/runtime status:

- bootstrap and authorization validity windows are already checked against the
  local wall clock during trust evaluation
- the current server does not yet expose a separate startup or readiness state
  machine for `time-valid`, `time-uncertain`, and `time-invalid`
- the three-state posture below remains a production deployment contract rather
  than current server conformance

The deployment time-validity policy MUST define:

- maximum accepted positive skew
- maximum accepted negative skew
- startup grace policy before time validity is known
- readiness behavior while time validity is degraded
- operator alarm class for time-discipline failure

The deployment runtime therefore has three relevant time states:

- `time-valid`
- `time-uncertain`
- `time-invalid`

Those states behave as follows:

- `time-valid`: full trust decisions allowed
- `time-uncertain`: existing bounded local recovery MAY continue according to
  policy, but new trust-dependent admission SHOULD remain blocked
- `time-invalid`: trust-dependent actions MUST fail closed

When time validity changes:

- restoring local clock validity MUST NOT retroactively make previously rejected
  trust input succeed without re-evaluation
- wall-clock repair SHOULD trigger readiness re-evaluation
- repeated oscillation between valid and invalid time state SHOULD be
  operator-visible

## 13B. Mesh Node Identity Rotation

Production deployments MUST define a staged rotation workflow for mesh
node identity keys.

Rules:

- replacement node identity material MUST be enrolled before cutover
- overlap between old and new identity material MUST be bounded
- connection cutover behavior during rotation MUST be explicit
- partially rotated topology state MUST fail closed rather than silently accept
  ambiguous peer identity
- retirement of old identity material MUST be explicit and operator-visible

Node-identity rotation uses this sequence:

1. enroll replacement node identity key alongside the existing node record
2. distribute the updated topology or peer enrollment set
3. confirm that peers accept the replacement identity material
4. cut over new authenticated connections to the replacement identity
5. retire the old identity material after the bounded overlap window ends

During this sequence:

- one live connection MUST map to one identity generation only
- if peers disagree about the active identity generation, new connections MUST
  fail closed
- route or control state MUST NOT migrate across ambiguous peer identity
- the overlap window SHOULD be as short as operationally practical

## 13C. Trust Compromise Recovery

Deployments MUST distinguish at least these compromise classes:

- mesh node identity compromise
- gateway identity or issuer compromise
- bootstrap signer or trust-anchor compromise

For each class, deployments MUST define:

- immediate containment behavior
- revocation and replacement order
- restart and reconnect expectations
- state invalidation requirements
- operator-visible recovery status

Compromise recovery MUST NOT depend on undocumented manual convention.

Compromise recovery proceeds through these phases:

1. detect or declare suspected compromise
2. contain by disabling further admission of the affected trust material
3. revoke or quarantine affected identity or authorization material
4. distribute replacement trust material if continuing operation is allowed
5. re-evaluate active sessions, recovery state, and topology state
6. return to normal operation only after bounded verification succeeds

Each compromise class then behaves as follows:

- mesh node identity compromise:
  the compromised peer MUST be removed or quarantined from mesh admission
- gateway identity or issuer compromise:
  new client-facing establishment using that identity MUST stop immediately
- bootstrap signer or trust-anchor compromise:
  replacement trust distribution and client re-bootstrap posture MUST be
  treated as a deployment-wide incident

While a deployment remains in recovery mode:

- readiness SHOULD indicate degraded recovery posture while compromise response
  is active
- replacement material MUST NOT be accepted from the same compromised trust path
  unless policy explicitly allows a bounded emergency bridge

## 13D. Topology And Membership Change Discipline

Production deployments MUST define how topology changes become active.

Rules:

- peer enrollment, peer removal, and role replacement MUST have explicit
  activation semantics
- existing routes MUST either remain valid under the new topology or fail closed
- partial topology rollout MUST NOT create split trust or ambiguous peer
  authority
- fallback behavior during topology transition MUST be explicit
- operator-visible state SHOULD indicate active topology generation or
  equivalent membership version

Topology activation follows this model:

- topology changes are prepared as one candidate generation
- the candidate generation becomes active only after validation succeeds
- route selection uses only one active topology generation at a time
- partially distributed candidate generations MUST NOT silently become active

Membership changes fall into these classes:

- peer add
- peer remove
- role change
- endpoint change
- identity-key change

Those classes behave as follows:

- peer add MUST NOT imply immediate route use before admission is active
- peer remove MUST prevent new route use and reconnect attempts once active
- role change MUST be treated like membership replacement, not a casual label
  edit
- endpoint or identity change MUST follow the same trust checks as fresh
  admission

## 14. Observability And Telemetry

Deployments SHOULD collect only bounded telemetry.

Permitted categories:

- aggregate session counts
- aggregate path outcomes
- bounded retry and queue metrics
- bounded gateway health metrics

Deployments SHOULD avoid retaining:

- raw payload
- long-lived user identifiers
- unbounded high-cardinality labels

Production deployments MUST also define:

- which session, peer, route, and destination identifiers are redacted,
  truncated, hashed, or omitted
- which high-detail telemetry is forbidden in normal production operation
- whether any elevated local-debug telemetry mode exists and how it is
  operationally bounded

The deployment telemetry model distinguishes:

- `production-default`: aggregate and bounded only
- `incident-response`: temporarily elevated, still redacted
- `local-debug`: local-only, explicitly time-bounded, never the default

Retention rules MUST be explicit for each class.

The current server runtime makes these production rules concrete:

- mesh identity private keys and gateway private keys come only from env or
  file sources in production
- local file-backed private keys MUST be regular files and MUST NOT be group-
  or world-readable
- each admitted mesh peer record carries one active topology generation and one
  or two accepted remote identity-key records
- key rotation, peer retirement, and compromise recovery are restart-based
  operator workflows in the current baseline

## 15. Safety Constraints

All deployments MUST respect these constraints:

- bounded queues
- bounded retries
- bounded bootstrap data validity windows
- bounded session recovery windows
- explicit shutdown procedures
- explicit replacement and revocation procedures

A deployment MUST NOT treat prototype success as sufficient evidence for broad public rollout.

## 16. Rollout Stages

### Stage 0

Bootstrap record tooling and simulator only.

### Stage 1

Single-gateway isolated prototype with synthetic traffic.

### Stage 2

Multi-gateway isolated prototype with failover and rotation drills.

### Stage 3

Production deployment rehearsal with explicit rollback, shutdown, and
revocation procedures.

### Stage 4

Expanded production readiness review with updated threat and observability
assessment.

Advancing between stages requires:

- successful state-machine and retry validation
- successful bootstrap data rotation tests
- successful revocation tests
- successful gateway retirement and replacement tests

## 17. Shutdown And Recovery

Deployments MUST define:

- emergency bootstrap data revocation path
- gateway retirement path
- client re-bootstrap path
- controlled session shutdown behavior

Recovery procedures MUST preserve trust validation and MUST NOT bypass bootstrap data policy.

## 17A. Secret Storage Posture

Production deployments MUST define where long-term trust material is
stored and how it is loaded.

Rules:

- checked-in deterministic deployment keys MUST NOT be part of production
  operation
- secret sources MUST be explicit and operator-managed
- malformed, missing, or weakly protected secret material MUST fail startup
  closed
- long-term secret storage permissions and local isolation expectations MUST be
  documented
- only test fixtures and isolated local examples may rely on synthetic or
  convenience key sources

Secret source classes MUST be explicit. They MAY include:

- local protected file
- platform secret store or HSM-backed handle
- operator-injected runtime secret

Secret storage obeys these rules:

- the same secret SHOULD have one clear source of truth
- secret replacement MUST follow authenticated operator procedure
- secret material SHOULD be loaded only at startup or through an explicit
  rotation path
- secret material MUST NOT be recoverable from ordinary status or telemetry
  surfaces

## 18. Bounded Deployment Readiness

A deployment is minimally ready for bounded production operation if it has:

- signed bootstrap data generation
- bootstrap data import and validation
- gateway candidate management
- bounded egress policy
- metrics export
- revocation and replacement handling

## 19. Deployment Boundaries

This document supports:

- architecture planning
- environment separation
- staged prototype work
- production readiness preparation

It does not claim readiness for:

- public production rollout
- third-party interoperable deployment
- unrestricted multi-operator federation

## 20. Related Documents

- [protocol.md](protocol.md)
- [docs/plan.md](docs/plan.md)
- [spec/operations/operating_profiles.md](spec/operations/operating_profiles.md)
- [spec/bootstrap/client_configuration.md](spec/bootstrap/client_configuration.md)
- [spec/bootstrap/gateway_model.md](spec/bootstrap/gateway_model.md)
- [spec/core/authentication.md](spec/core/authentication.md)
