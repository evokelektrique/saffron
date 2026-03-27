# Saffron Protocol

This document is the main protocol overview.

It does four things:

- architecture first
- transport model first
- security model first
- exact field definitions delegated to the normative spec documents

If this document and a lower-level normative spec differ in detail, the lower-level spec wins.

## 1. Overview

Saffron is a DNS-carried emergency-path transport for environments where ordinary proxy or VPN paths are degraded, blocked, or intermittently unavailable.

It is designed for:

- bootstrap and recovery
- control-plane traffic
- light messaging
- short interactive sessions
- small file and configuration transfers

It is not designed to provide:

- perfect anonymity
- perfect undetectability
- sustained high-bandwidth proxying
- immediate suitability for broad public deployment

The protocol is message-oriented. It does not model itself as raw IP-over-DNS.

For exact details, use:

- [spec/core/wire_format.md](spec/core/wire_format.md)
- [spec/core/crypto_baseline.md](spec/core/crypto_baseline.md)
- [spec/transport/mesh_transport_model.md](spec/transport/mesh_transport_model.md)

## Design Goals

Primary goals:

- survivability under scarce connectivity
- transport independence above the carrier layer
- implementation neutrality across programming languages and runtimes
- resolver agility as a first-class behavior
- bounded observability rather than invisibility claims
- operational simplicity for research deployment

Secondary goals:

- graceful degradation
- resumable short-lived sessions
- measurable tradeoffs between throughput and visibility

## Threat Model

Assumed adversary capabilities:

- DNS interference and corruption
- selective blocking of endpoints and resolver families
- broad traffic observation and coarse traffic classification
- selective throttling and packet loss
- intermittent large-scale reachability collapse

Out of scope:

- compromised client endpoints
- global passive correlation at anonymity-network scale
- cryptographic break of standard modern primitives
- claims of indistinguishability from benign traffic

## 2. System Model

Saffron has four logical roles:

- client agent
- carrier path
- gateway
- public destination

The client accepts local proxied traffic, authenticates to the owner gateway, fragments and encrypts messages, and uses DNS-compatible request-response exchanges to reach that gateway. Gateways then form an internal mesh in which per-session roles are `owner`, `forwarder`, and `exit`. The selected exit gateway performs public outbound access for that session path. Mesh membership is not open-join in the baseline; gateways communicate only with operator-enrolled peers over an authenticated internal transport.

## 3. Layering

The protocol is organized into five layers:

1. application proxy layer
2. stream multiplexing layer
3. reliability and flow-control layer
4. secure message layer
5. carrier adapter layer

The carrier adapter maps authenticated protocol messages onto a request-response carrier. Upper layers remain independent of the specific carrier family.

## 3A. Transport Taxonomy

Saffron uses three transport categories:

- `ingress transport`
- `mesh transport`
- `exit transport`

### Ingress Transport

Ingress transport is the client-facing path into the network.

Current ingress class:

- `dns ingress`

For the current DNS carrier shape:

- client requests carry transport query material in the DNS `QNAME`
- owner gateway responses carry transport answer material in DNS `TXT` records
- the DNS question type is `TXT` in class `IN`

Path:

```text
client
-> recursive resolver path
-> owner gateway
```

### Mesh Transport

Mesh transport is the internal gateway-to-gateway path used between owner, forwarder, and exit gateways.

The baseline mesh transport uses authenticated node-to-node channels between
operator-enrolled peers. The current baseline channel uses enrolled static
X25519 node identity keys, authenticated handshake proofs, and encrypted
per-connection traffic keys over TCP. Peer identity is bound to configured peer
records, not to unauthenticated `hello` self-assertion, and mesh control
traffic is trusted only after that channel is established.

Path:

```text
gateway
-> gateway
```

### Exit Transport

Exit transport is the public outbound transport used by the selected exit gateway.

Path:

```text
exit gateway
-> public Internet
```

## 4. Bootstrap Model

The client begins with bootstrap data imported through the `saffron://` URI scheme.

Minimal URI form:

```text
saffron://<base64url(canonical_record_bytes)>
```

The bootstrap data is a signed bootstrap object containing:

- service identity
- trusted keys
- gateway list
- deployment profile defaults
- network rules
- feature flags

The client MUST validate the bootstrap data before using it.

## 5. Client Configuration Model

A client supports multiple bootstrap files and bootstrap data entries.

Each bootstrap data entry represents one independent bootstrap configuration containing:

- bootstrap data identity
- service identity
- trust material
- gateway list
- network rules
- feature flags

The client maintains:

- bootstrap store
- local metadata store
- runtime state

Signed bootstrap data contents remain immutable after import. Local labels and usage metadata are stored separately.

## 6. Gateway Model

A gateway is the authenticated session termination point for the protocol.

Gateway responsibilities:

- participate in authenticated session establishment
- validate and decrypt protocol messages
- enforce replay, epoch, and expiry rules
- manage bounded queues
- preserve control traffic under pressure
- attach to bounded egress bindings
- return authenticated responses within path budget

Each bootstrap data carries a `gateway_list` containing the gateway list authorized for that bootstrap data.

## 7. Authentication Model

Authentication has three layers:

1. bootstrap data trust validation
2. authenticated session establishment
3. continuous in-session message authentication

The authenticated establishment phase MUST provide:

- mutual authentication or equivalent authenticated service identity plus client authorization
- forward secrecy
- key separation
- transcript binding
- explicit session confirmation

The handshake derives:

- session binding
- epoch binding
- client-to-gateway traffic protection state
- gateway-to-client traffic protection state
- optional session recovery material

No session enters `active` until explicit confirmation succeeds.

## 8. Session Lifecycle

The client-side session lifecycle is:

- `idle`
- `bootstrap_ready`
- `path_selecting`
- `authenticating`
- `active`
- `degraded`
- `resuming`
- `backoff`
- `closing`
- `expired`

The gateway-side lifecycle is:

- `unknown`
- `pending_auth`
- `active`
- `degraded`
- `closing`
- `expired`

State transitions are driven by establishment success, timeout, path impairment, session recovery outcome, credential expiry, and close handling.

## 9. Message Model

The protocol defines abstract message classes:

- `control`
- `data`
- `ack`
- `keepalive`
- `capability`
- `error`

All protocol messages conceptually contain:

- version
- message class
- session reference
- epoch reference
- direction
- sequence context
- acknowledgement summary
- stream reference
- priority class
- flags
- payload length class
- authentication tag
- encrypted payload

The public documentation defines message semantics, not a public byte-level wire encoding.

## 10. Stream Model

The protocol supports multiple logical streams inside one authenticated session.

Stream types include:

- control stream
- interactive data stream
- background transfer stream
- egress management stream

Each stream follows this lifecycle:

- `open`
- `half_closed_local`
- `half_closed_remote`
- `reset`
- `closed`

Control streams remain logically distinct from application streams.

## 11. Reliability And Flow Control

The transport layer provides:

- directional sequencing
- acknowledgement
- retransmission
- reordering tolerance
- backpressure
- inflight accounting

The reliability model is message-oriented.

Flow control operates at two levels:

- stream credit
- session inflight credit

This prevents one stream from consuming all session state.

## 12. Modes And Profiles

The protocol defines three operating modes:

- `scarce`
- `steady`
- `opportunistic`

These are realized through deployment profiles:

- `P-SCARCE`
- `P-STEADY`
- `P-OPPORTUNISTIC`

Profiles define:

- timeout classes
- retry budgets
- queue limits
- stream limits
- mode transition thresholds
- credential lifetime policy
- session recovery policy
- telemetry policy

Mode downgrades occur faster than upgrades.

## 13. Transport Budget Model

The protocol treats size as a path-dependent transport budget, not a fixed constant.

Each path is assigned a budget class:

- `B0`: control-only
- `B1`: very small payload
- `B2`: small payload
- `B3`: moderate payload
- `B4`: large payload allowed by local policy

The effective payload budget is determined by:

```text
usable_payload_budget
  = carrier_budget
  - carrier_overhead
  - protocol_overhead
  - security_overhead
  - policy_reserve
```

Fragmentation happens above the carrier layer and is bounded by:

- current path budget class
- current mode
- queue pressure
- retransmission pressure

Reassembly memory and incomplete fragment tracking are bounded.

## 14. Carrier Model

The protocol currently recognizes these abstract carrier families:

- `web-encrypted`
- `dns-encrypted`
- `dns-plain-emergency`

Each carrier adapter must expose the same abstract feedback:

- exchange success
- exchange timeout
- exchange corruption or invalidity
- observed size class
- observed latency class

Upper layers react to normalized carrier outcomes rather than carrier-specific details.

The current public specification defines `dns ingress` as the primary ingress transport class. Additional ingress transport classes may be added later without changing the gateway role model.

## 14A. Compatibility And Version Policy

The production baseline is fail-closed and exact-match only.

The current supported production set is:

- establishment protocol version `1`
- establishment suite id `1`
- client envelope version `1`
- mesh chunk version `1`
- bootstrap record version `1`
- operator-state snapshot schema `1`
- metrics snapshot schema `1`

Rules:

- client, owner gateway, and mesh peers MUST use this exact baseline set
- unsupported version or suite combinations MUST fail closed before session,
  route, or control-plane mutation
- production rollout MUST use restart-based exact-version replacement, not an
  implicit mixed-version window
- rollback is restoring a previous exact baseline snapshot and restarting, not
  attempting ambiguous live negotiation

There is no baseline mixed-version compatibility window in the current
production contract.

## 14B. Metadata-Minimization Posture

Saffron does not claim strong anonymity, but it does claim bounded
metadata-minimization intent.

The protocol therefore requires:

- visible routing state SHOULD remain minimal
- batching and queueing policy SHOULD avoid gratuitous exposure of activity
  shape
- the current production baseline MUST NOT imply cover traffic, universal
  padding, or timing-jitter defenses that the runtime does not implement
- no deployment should imply stronger traffic-analysis resistance than the
  implemented policy actually provides

Production-targeted deployments MUST document which metadata-minimization
measures are in the baseline, which are optional, and which are explicitly out
of scope.

Each production-targeted deployment MUST classify measures as:

- always-on baseline measures
- optional deployment measures
- deferred measures
- explicitly unsupported claims

The current production baseline classifies measures as:

- baseline: bounded queue discipline, one-envelope-per-exchange mapping, and
  redacted production observability
- deferred: coarse timing jitter and bounded padding classes
- unsupported in the current baseline: cover traffic

If a deployment does not enable a measure, it SHOULD say so explicitly rather
than imply it through broad security language.

## 15. Cryptographic Profile

The protocol requires:

- authenticated establishment
- explicit key separation
- AEAD protection for every in-session message
- replay protection
- authenticated epoch rollover
- bounded resume-token semantics

Cryptographic roles remain distinct for:

- handshake authentication
- handshake confirmation
- client-to-gateway traffic protection
- gateway-to-client traffic protection
- resume-token derivation
- exporter material if used

Concrete algorithm identifiers and transcript layout remain intentionally unfrozen in the public specification package.

## 16. Session Recovery Model

Session Recovery is optional but recommended.

Session Recovery rules:

- bound to prior authenticated session state
- bounded in time
- invalidatable by revocation or epoch policy
- restores only bounded state
- falls back to fresh establishment on failure

Session Recovery does not act as a long-lived bearer credential.

## 17. Gateway Selection And Rotation

Gateway selection occurs after bootstrap data selection.

Selection inputs may include:

- bootstrap data validity
- gateway candidate priority
- supported path families
- recent establishment success
- recent useful delivery
- cooldown state
- local policy

Gateway health states are:

- `unknown`
- `candidate`
- `healthy`
- `degraded`
- `cooldown`
- `retired`

Clients may rotate among bootstrap data-authorized gateway list when establishment fails or utility degrades.

## 17A. Gateway Roles Per Session

All network nodes are gateways. For each session, a gateway takes one explicit role:

- `owner`
- `forwarder`
- `exit`

The owner gateway is the only authoritative holder of client-facing session state.
Forwarder gateways carry sealed internal chunk objects.
The exit gateway is selected automatically per session and performs public Internet access for that session path.

## 18. Queue And Admission Rules

The protocol defines three queue classes:

- control queue
- interactive queue
- background queue

Queue rules:

- byte cap per queue
- item cap per queue
- deterministic overflow policy
- preservation of control-plane traffic

Admission for new streams checks:

1. session validity
2. mode restrictions
3. active stream cap
4. queue budget
5. policy quota

Bulk traffic is shed before interactive traffic under pressure.

## 19. Failure Semantics

Failures outside an authenticated session must remain low-information.

Required behavior:

- invalid unauthenticated input does not create a positive oracle
- message-authentication failure does not mutate transport state beyond bounded counters
- replayed messages do not duplicate application delivery
- queue overflow triggers bounded eviction or stream rejection
- credential expiry prevents new authenticated session state

The protocol is designed to fail small rather than fail loud.

## 20. Metrics And Conformance

The protocol package defines:

- common metric scopes
- common metric names
- common units
- interoperability vector classes
- conformance boundaries

Metrics are optional for correctness but required for serious evaluation and comparison.

Conformance currently exists at the level of:

- state transitions
- message semantics
- profile behavior
- bootstrap data validation
- transport-budget behavior
- authentication and session recovery semantics

## 21. Readiness Boundary

The current specification package is sufficient for:

- design review
- simulator construction
- bootstrap data tooling
- metrics tooling
- bounded prototype planning

It does not yet freeze:

- session wire format
- concrete carrier embedding
- baseline cryptographic suite identifiers
- exact payload budgets by carrier family
- shared executable test vectors

Those boundaries remain intentionally unfrozen in the public specification package.

## 22. Document Map

Recommended reading order:

1. this document
2. [spec/bootstrap/bootstrap_schema.md](spec/bootstrap/bootstrap_schema.md)
3. [spec/core/authentication.md](spec/core/authentication.md)
4. [spec/core/crypto_baseline.md](spec/core/crypto_baseline.md)
5. [spec/core/wire_format.md](spec/core/wire_format.md)
6. [spec/transport/mesh_transport_model.md](spec/transport/mesh_transport_model.md)
7. [testing/conformance_vector_plan.md](testing/conformance_vector_plan.md)

Core protocol and architecture:

- [spec/core/implementation_design.md](spec/core/implementation_design.md)
- [spec/core/state_machine.md](spec/core/state_machine.md)

Bootstrap, configuration, and trust:

- [spec/bootstrap/uri_scheme.md](spec/bootstrap/uri_scheme.md)
- [spec/bootstrap/bootstrap_schema.md](spec/bootstrap/bootstrap_schema.md)
- [spec/bootstrap/bootstrap_serialization.md](spec/bootstrap/bootstrap_serialization.md)
- [spec/bootstrap/client_configuration.md](spec/bootstrap/client_configuration.md)

Authentication and crypto:

- [spec/core/authentication.md](spec/core/authentication.md)
- [spec/core/crypto_baseline.md](spec/core/crypto_baseline.md)
- [spec/core/crypto_profile.md](spec/core/crypto_profile.md)
- [spec/core/wire_format.md](spec/core/wire_format.md)

Gateways, mesh transport, carriers, and budgeting:

- [spec/bootstrap/gateway_model.md](spec/bootstrap/gateway_model.md)
- [spec/transport/carrier_mapping.md](spec/transport/carrier_mapping.md)
- [spec/transport/mesh_transport_model.md](spec/transport/mesh_transport_model.md)
- [spec/transport/multipath_resolver_model.md](spec/transport/multipath_resolver_model.md)
- [spec/transport/dns_ingress_model.md](spec/transport/dns_ingress_model.md)
- [spec/transport/routing_policy.md](spec/transport/routing_policy.md)
- [spec/transport/transport_budget.md](spec/transport/transport_budget.md)

Profiles, authorization, quotas, and testing:

- [spec/bootstrap/client_authorization.md](spec/bootstrap/client_authorization.md)
- [spec/operations/operating_profiles.md](spec/operations/operating_profiles.md)
- [spec/operations/quota_policy.md](spec/operations/quota_policy.md)
- [testing/conformance_vector_plan.md](testing/conformance_vector_plan.md)
- [testing/metrics_schema.md](testing/metrics_schema.md)
- [testing/vectors/README.md](testing/vectors/README.md)
