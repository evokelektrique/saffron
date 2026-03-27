# Saffron Mesh Transport Model

## 1. Purpose

This document fixes the recommended internal gateway-mesh transport model.

It covers:

- owner authority
- forwarder behavior
- exit behavior
- internal chunk model
- mesh responsibilities
- mesh route behavior
- state and failure boundaries

## 2. Core Rule

The internal mesh uses:

```text
shared forwarding
single session authority
```

The owner gateway is the only authoritative holder of client-facing session state.

This rule exists to avoid:

- split-brain acknowledgement state
- duplicate retransmission ownership
- ambiguous session recovery authority
- unnecessary spread of client identity context

## 3. Internal Chunk Model

The owner gateway forwards sealed internal chunk objects into the mesh.

A mesh chunk is:

- session-associated
- route-associated
- integrity-protected
- encrypted for the mesh path

A mesh chunk SHOULD also be:

- expiry-bounded
- bounded in forwarding cost
- independent of client-facing carrier details

Forwarders do not need full client-facing session state to move mesh chunks.

## 4. Owner Responsibilities

The owner gateway:

- receives client-facing chunks
- reassembles client-facing stream state
- creates sealed internal mesh chunks
- selects forwarder and exit paths
- remains authoritative for ack, replay, retransmission, and recovery

The owner gateway SHOULD also be responsible for:

- route admission
- forwarder selection
- exit selection
- client-facing downlink packing order
- mesh-chunk retransmission policy when the mesh design requires owner-driven retry

## 5. Forwarder Responsibilities

A forwarder gateway:

- receives internal mesh chunks
- validates mesh routing and integrity context
- forwards chunks to the next gateway
- does not become authoritative for client-facing session state

The forwarder SHOULD hold only bounded transient state for:

- route validity
- duplicate suppression
- local forwarding queues
- expiry enforcement

## 6. Exit Responsibilities

The selected exit gateway:

- receives internal mesh chunks
- reconstructs outbound request bytes for the chosen path
- performs public Internet access
- re-chunks return traffic for the mesh

The exit gateway SHOULD NOT learn the client-authenticated identity in ordinary operation.

## 7. Default Path Length

The baseline default path length is:

```text
owner -> forwarder -> exit
```

This gives one forwarding hop between owner and exit.

Fallback path:

```text
owner -> exit
```

Longer paths MAY exist as advanced profiles, but are not part of the baseline.

## 8. Authority Separation

The exit gateway SHOULD NOT be the owner gateway unless policy or reachability requires it.

The forwarder SHOULD NOT learn full client identity or full destination context.

## 9. Mesh Reliability

The mesh transport MUST support:

- bounded forwarding state
- integrity failure handling
- route failure detection
- route replacement or fallback
- authenticated peer transport
- authenticated control-plane handling

Baseline mesh shell transport:

- mesh peers use a long-lived authenticated TCP channel per admitted peer pair
- the current authenticated channel uses enrolled static X25519 node identity
  keys, authenticated handshake proofs, and encrypted per-connection traffic
  keys over TCP
- each node has an operator-enrolled static mesh identity key
- each peer record contains the expected remote node identity, role, endpoint,
  topology generation, admission state, and one or two accepted remote
  identity-key records
- peer discovery is not part of the baseline; mesh membership comes from
  configured peer enrollment, not open join behavior

Baseline connection flow:

- the initiator opens TCP to the configured peer endpoint
- the initiator authenticates to the configured responder identity key
- the responder authenticates the initiator against an enrolled peer record
- no route or control state may be created until the authenticated channel is
  bound to exactly one admitted peer record
- after channel authentication, `hello` is allowed only as a consistency check
  for the bound node identity, role, topology generation, identity generation,
  and identity key id; `hello` does not authenticate the peer

Mesh peer identity rules:

- a mesh connection MUST be bound to one admitted peer identity
- peer identity MUST NOT be accepted from unauthenticated self-assertion alone
- mesh peer admission for the baseline is driven by operator-configured enrolled
  peer records
- client bootstrap data MAY inform deployment policy, but it is not by itself a
  sufficient mesh peer admission mechanism
- a new connection MUST NOT silently replace a healthy admitted peer without
  explicit replacement policy
- the baseline replacement policy is fail-closed: reject the new connection
  while the healthy authenticated peer connection remains active

Mesh reconnect, revocation, and rotation rules:

- reconnect uses the same enrolled peer identity and authenticated channel rules
- revocation or peer removal MUST cause new connection attempts from that peer
  identity to fail closed
- identity-key rotation requires operator enrollment of the replacement key
  before the new connection is admitted
- the steady-state enrollment set is one accepted remote identity key per peer;
  two-key overlap is the bounded maximum during rotation
- rotation and membership updates are restart-based operator workflows in the
  current server baseline, not live mutation APIs

A mesh peer connection moves through these states:

- `connecting`
- `authenticating`
- `bound`
- `degraded`
- `retired`

These states obey the following rules:

- only `bound` connections may carry route or control traffic
- `authenticating` connections MUST NOT replace `bound` peers
- a `degraded` connection MAY finish in-flight bounded work according to local
  policy, but it MUST NOT become the source of new unverified peer state
- `retired` peers MUST be ineligible for reconnect until re-enrolled

Mesh control-plane rules:

- `hello`, route-install, mesh-acknowledgement, and congestion-update traffic
  MUST be integrity-protected and peer-bound
- route-control state MUST NOT be created from unauthenticated transport input
- route secrets or equivalent route-install material MUST remain inside an
  authenticated protection boundary
- `hello`, route-install, mesh-acknowledgement, and congestion-update traffic
  MUST travel only after the authenticated channel is established

In the baseline communication model:

- the owner connects only to operator-configured peers needed by the selected
  route topology
- the owner remains responsible for route selection and route installation
- the baseline path is `owner -> forwarder -> exit`
- `owner -> exit` remains the fallback path when the forwarder path is
  unavailable or policy disallows it

Topology rollout and membership change obey these rules:

- the mesh uses one active topology generation at a time
- peer admission data for a candidate topology generation MUST be validated
  before that generation becomes active
- a peer add MUST NOT affect route selection until the peer reaches `bound`
  connection state under the active topology generation
- a peer remove MUST immediately block new route use and future reconnect under
  the active topology generation
- a role change MUST be treated as peer replacement for trust purposes
- endpoint changes and identity-key changes MUST be validated like fresh peer
  admission, not treated as transport-only updates

Fallback and repair obey these rules:

- owner-exit fallback MUST be explicit route policy, not an implicit side effect
  of peer loss
- route repair MUST preserve owner authority and MUST NOT migrate authority to a
  forwarder or exit during peer churn
- route repair MUST prefer one coherent active route over partial use of mixed
  topology generations

The current route-local acknowledgement body is frozen as the baseline defined
below. Later profiles MAY add alternate encodings only as explicit profile work;
they do not leave the current baseline ACK shape, retry ownership, or loss-hint
semantics open.

## 10. Baseline Mesh Chunk Format

The baseline mesh chunk envelope is fixed as:

- `mesh_version`: 1 byte
- `mesh_flags`: 1 byte
- `route_id`: 8 bytes
- `mesh_sequence`: 8 bytes
- `hop_index`: 1 byte
- `hop_count`: 1 byte
- `mesh_body_length`: 2 bytes
- encrypted mesh body
- mesh authentication tag

The encrypted mesh body contains:

- `owner_gateway_id_ref`: 4 bytes
- `exit_gateway_id_ref`: 4 bytes
- `client_session_ref`: 4 bytes
- `mesh_fragment_id`: 8 bytes
- `mesh_fragment_offset`: 4 bytes
- `mesh_fragment_length`: 2 bytes
- `payload_bytes`: variable length

Rules:

- the current production baseline accepts only `mesh_version = 1`
- unsupported mesh versions fail closed before route or control-plane mutation

- `route_id` identifies one active mesh route instance
- `mesh_sequence` is monotonic per route and direction
- `hop_index` identifies the current forwarding position on the route
- `hop_count` is the total route length
- forwarders MUST reject chunks whose `hop_index` is invalid for the locally configured next hop

AEAD binding for the baseline mesh chunk is:

- additional authenticated data = exact mesh header bytes
- plaintext = exact encrypted mesh body bytes
- nonce = `mesh_nonce_base XOR pad12(mesh_sequence)`

## 11. Route Model

Each mesh route MUST bind:

- owner identity or owner-local route authority
- selected exit
- forwarder sequence
- route lifetime
- route validity epoch

The route model SHOULD allow:

- route replacement after failure
- route expiration
- route-local congestion feedback

The route model SHOULD NOT require every forwarder to know the full session graph.

## 12. Baseline Route Rules

The baseline route shape is:

```text
owner -> forwarder -> exit
```

Route identifiers are owner-assigned and epoch-bound.

Rules:

- one active primary `route_id` per session direction is RECOMMENDED
- one standby replacement route MAY exist
- owner and exit MUST remain stable during normal operation
- forwarder replacement MAY occur without changing the owner
- route installation or repair MUST be accepted only from an authenticated peer
  authorized for that route-control action

## 13. Mesh State Boundaries

The owner gateway is authoritative for:

- client-facing stream state
- client-facing chunk acknowledgement
- client-facing replay acceptance
- session recovery

Forwarders are authoritative only for:

- local forwarding admission
- local duplicate suppression
- local queueing

Exits are authoritative for:

- public-side connection handling
- exit-local outbound buffering
- return-byte slicing back into mesh chunks

## 14. Failure Behavior

Mesh failures MUST degrade safely.

Examples:

- forwarder unavailable -> owner selects replacement route or fallback path
- exit unavailable -> owner reselects exit or fails affected streams
- integrity failure on mesh chunk -> discard chunk and account for route health degradation

A mesh failure MUST NOT implicitly transfer client-facing session authority away from the owner.

## 15. Baseline Mesh Acknowledgement Format

Mesh acknowledgement is route-local and direction-local.

The baseline mesh acknowledgement body is normative for the current protocol
baseline:

- `acked_route_id`: 8 bytes
- `acked_highest_contiguous`: 8 bytes
- `ack_range_count`: 1 byte
- `ack_ranges`: repeated compact ranges
- `loss_hint_count`: 1 byte
- `loss_hints`: repeated bounded sequence references

Each mesh acknowledgement range is encoded as:

- `range_start_delta`: 4 bytes
- `range_length`: 2 bytes

Each loss hint is encoded as:

- `missing_sequence_delta`: 4 bytes

Rules:

- acknowledgement ranges are relative to `acked_highest_contiguous`
- overlapping acknowledgement ranges are invalid
- loss hints are advisory and MUST NOT override acknowledged delivery
- loss hints are part of the current baseline ACK body, not a deferred field
- receivers MUST reject acknowledgement bodies that exceed bounded route-local limits
- receivers MUST apply sparse acknowledgement ranges to retry state rather than
  treat `acked_highest_contiguous` as the whole acknowledgement model

## 16. Baseline Mesh Retry Rules

The baseline retry owner is the sender on that mesh direction, and this retry
ownership is normative for the current baseline.

For owner-to-exit traffic:

- the owner is retry-authoritative
- forwarders do not invent retries
- exits acknowledge route-local receipt back toward the owner

For exit-to-owner traffic:

- the exit is retry-authoritative
- forwarders do not invent retries
- owners acknowledge route-local receipt back toward the exit

Retry rules:

- retries MUST preserve `route_id`
- retries MUST use a new `mesh_sequence`
- retries MUST preserve `mesh_fragment_id`
- retries SHOULD be bounded by route-local retry budget
- retries SHOULD stop after route failure is declared

## 17. Baseline Route Repair Procedure

When a mesh path becomes unhealthy, the owner performs route repair in this order:

1. replace the forwarder while preserving owner and exit
2. replace the exit if no healthy forwarder path remains
3. fall back to `owner -> exit` if policy allows
4. fail the affected route and surface bounded transport failure

Route repair MUST preserve:

- owner session authority
- session reference continuity
- epoch continuity unless fresh epoch installation is required

Route repair SHOULD minimize:

- in-flight fragment duplication
- route flapping
- unnecessary exit changes

## 18. Forwarder-Local Congestion Signals

Forwarders expose bounded local congestion state to the owner through route-local control updates.

The baseline congestion signal object contains:

- `route_id`: 8 bytes
- `forwarder_id_ref`: 4 bytes
- `queue_pressure_class`: 1 byte
- `drop_pressure_class`: 1 byte
- `latency_pressure_class`: 1 byte
- `signal_flags`: 1 byte

Baseline pressure classes are:

- `0`: nominal
- `1`: elevated
- `2`: high
- `3`: critical

Signal rules:

- congestion signals are advisory
- only the owner decides route replacement
- forwarders MUST NOT rewrite session authority because of local congestion
- critical congestion SHOULD cause the owner to reduce route assignment or replace the forwarder

## 19. Deferred Items

Not frozen here:

none at the mesh-transport baseline level

## 20. Baseline Owner Reaction Policy

The owner gateway reacts to forwarder congestion signals using this baseline policy:

### 20.1 `queue_pressure_class`

- `0` nominal: no change
- `1` elevated: reduce new assignment to that forwarder
- `2` high: stop assigning new background traffic
- `3` critical: remove the forwarder from new route selection and initiate route repair

### 20.2 `drop_pressure_class`

- `0` nominal: no change
- `1` elevated: increase retry caution
- `2` high: reduce fragment assignment and prefer standby route if available
- `3` critical: treat route as unhealthy and initiate replacement

### 20.3 `latency_pressure_class`

- `0` nominal: no change
- `1` elevated: deprioritize latency-sensitive assignment
- `2` high: avoid using the route for interactive traffic
- `3` critical: deprioritize the route globally and prepare replacement

### 20.4 Combined Reaction

If any pressure class is `3`, the owner SHOULD treat the forwarder as route-unhealthy.

If two or more pressure classes are `2` or higher, the owner SHOULD:

- stop assigning new background traffic
- reduce fragment size if path policy allows
- prefer standby or replacement routes

If all pressure classes return to `0` over a sustained local observation window, the owner MAY restore normal assignment gradually.
