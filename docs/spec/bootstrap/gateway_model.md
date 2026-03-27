# Saffron Gateway Model

## 1. Purpose

This document defines the gateway role in Saffron.

It covers:

- gateway identity
- gateway records inside bootstrap data
- gateway responsibilities
- gateway selection and rotation
- gateway health and lifecycle states
- cluster and replacement behavior
- gateway-related policy inputs

## 2. Gateway Role

A gateway is the network-facing entry point that terminates authenticated Saffron sessions and mediates traffic between the client and the public network side.

The gateway is responsible for:

- receiving carrier exchanges
- participating in authenticated session establishment
- validating and decrypting authenticated messages
- maintaining bounded per-session state
- managing downlink queues
- forwarding public-bound traffic toward the selected session exit
- returning authenticated responses within the active path budget

The gateway is not the same thing as the session exit role and is not required to provide final outbound network access itself.

## 3. Gateway Identity

Each gateway MUST have a stable logical identity.

Required identity fields:

- `gateway_id`
- `service_id`
- `issuer_scope`

Rules:

- `gateway_id` identifies one gateway or one gateway endpoint class
- `service_id` binds the gateway to one logical Saffron service
- `issuer_scope` identifies the trust domain that authorized the gateway

Gateway identity MUST be bound to bootstrap data trust and to session establishment transcript inputs.

## 4. Gateway Records

Bootstrap data carries the gateway list through `gateway_list`.

Each gateway record SHOULD contain:

- `gateway_id`
- `service_id`
- `path_family_set`
- `priority_class`
- `validity_hint`

Optional fields MAY include:

- `region_hint`
- `replacement_group`
- `capacity_hint`
- `operator_hint`

Rules:

- gateway records are candidates, not guarantees
- a client MUST treat them as policy-bound options
- a gateway record MUST NOT override trust validation

## 5. Gateway Responsibilities

### 5.1 Session Responsibilities

The gateway MUST:

- accept establishment attempts only under bootstrap data-approved trust and policy
- allocate bounded pending-auth state
- enter active session state only after explicit confirmation
- enforce epoch, replay, and expiry rules

### 5.2 Queue Responsibilities

The gateway MUST:

- maintain bounded queues
- preserve control-plane service under pressure
- prioritize foreground traffic over background traffic
- avoid unbounded buffering

### 5.3 Egress Responsibilities

The gateway MUST:

- create or attach to bounded egress bindings
- account for forwarded traffic according to policy
- detach egress bindings on timeout or close

## 6. Gateway Health Model

Each client SHOULD track gateway health independently from path health.

Gateway health states:

- `unknown`
- `candidate`
- `healthy`
- `degraded`
- `cooldown`
- `retired`

### 6.1 State Meanings

`unknown`

- no usable prior health data

`candidate`

- gateway is bootstrap data-authorized but not yet proven healthy in current conditions

`healthy`

- recent authenticated establishment or useful delivery succeeded

`degraded`

- gateway is reachable but current session utility is impaired

`cooldown`

- recent repeated failure suggests temporary suppression

`retired`

- gateway is no longer eligible due to revocation, expiry, or local operator policy

## 7. Gateway Selection

Gateway selection happens after bootstrap data selection.

Selection inputs MAY include:

- bootstrap data trust validity
- gateway hint priority
- supported path families
- recent establishment success
- useful delivery history
- cooldown state
- local policy

Selection rules:

- a gateway in `retired` state MUST NOT be selected
- a gateway in `cooldown` state SHOULD be deprioritized
- a gateway inconsistent with the selected path family MUST NOT be selected
- a gateway inconsistent with bootstrap data trust MUST NOT be selected

## 8. Gateway Rotation

Gateway rotation is the process of moving from one gateway candidate to another.

Rotation MAY occur because of:

- establishment failure
- degraded useful delivery
- gateway retirement
- policy update
- bootstrap data replacement

Rotation rules:

- rotation MUST preserve bootstrap data trust boundaries
- rotation MUST clear gateway-specific runtime linkage that is not resumable
- rotation SHOULD prefer healthy candidates before unknown candidates when both are valid

## 9. Gateway Replacement Groups

Implementations MAY group gateways into replacement sets.

A replacement group is a logical set of gateways that serve the same service role.

Uses:

- planned rotation
- regional substitution
- failover

Replacement-group semantics MUST remain local policy or bootstrap data policy and MUST NOT weaken trust validation.

## 10. Gateway Cluster Behavior

Multiple gateways MAY serve one service.

Cluster-level expectations:

- all gateways in one service cluster share the same service identity semantics
- gateways MAY differ in carrier support
- gateways MAY differ in capacity or regional placement

Cluster rules:

- a client MUST treat each gateway as an independent candidate
- cluster membership MUST NOT imply transitive trust beyond bootstrap data authorization

## 11. Gateway Lifecycle

Gateway lifecycle states from the client perspective:

```mermaid
stateDiagram-v2
    [*] --> Unknown
    Unknown --> Candidate : bootstrap data imported
    Candidate --> Healthy : establishment or useful delivery succeeds
    Candidate --> Cooldown : repeated failure
    Healthy --> Degraded : utility drops
    Degraded --> Healthy : recovery observed
    Degraded --> Cooldown : repeated failure
    Cooldown --> Candidate : suppression expires
    Candidate --> Retired : revoked or policy removed
    Healthy --> Retired : revoked or policy removed
    Degraded --> Retired : revoked or policy removed
    Cooldown --> Retired : revoked or policy removed
```

## 12. Gateway Retirement

A gateway enters `retired` state when:

- the bootstrap data replacing it no longer authorizes it
- revocation affects the gateway or its trust material
- validity context expires
- local operator policy disables it

Retirement rules:

- a retired gateway MUST NOT be selected for new sessions
- active sessions using a retired gateway SHOULD be closed or marked non-renewable according to policy

## 13. Gateway Policy Inputs

Gateway behavior is constrained by:

- bootstrap data trusted keys
- carrier allowlist
- deployment profile
- credential policy
- session recovery policy
- local operator policy

The gateway itself MAY expose capability information only after authentication.

## 14. Gateway Capability Exposure

Authenticated sessions MAY learn gateway capability summaries such as:

- supported path families
- supported profile subset
- inflight or queue class limits
- session recovery support

Capability exposure rules:

- capability information MUST be authenticated
- capability reduction MAY occur during degradation
- capability expansion MUST require authenticated confirmation

## 15. Gateway And Bootstrap record Relationship

Gateway list belong to the bootstrap data that imported them.

Rules:

- a client MUST NOT merge gateway sets across unrelated bootstrap data entries automatically
- a gateway candidate is only meaningful under the bootstrap data that authorized it
- bootstrap data replacement may change the eligible gateway set

## 16. Gateway Failure Handling

Gateway-related failure classes include:

- establishment failure
- authenticated session failure
- queue starvation
- policy rejection
- retirement or revocation

Client response:

- update gateway health state
- rotate if policy permits
- avoid unbounded retry on the same failing candidate

## 17. Storage Model

Gateway state SHOULD be split between:

- signed bootstrap data-provided gateway records
- local health and usage metadata
- runtime binding state

Example logical structure:

```text
bootstrap data:
  gateway_list:
    - gateway_id
    - path_family_set
    - priority_class

local_metadata:
  gateway_id:
    - health_state
    - last_success
    - cooldown_until

runtime_state:
  selected_gateway_id
  active_session_binding
```

## 18. Conformance

An implementation conforms to this document if it:

- binds gateway list to bootstrap data trust
- tracks gateway health separately from bootstrap data validity
- selects only eligible gateways
- supports rotation among bootstrap data-authorized candidates
- retires gateways on revocation, expiry, or policy removal
- keeps gateway capability changes authenticated

## 19. Related Documents

- [spec.md](../core/spec.md)
- [implementation_design.md](../core/implementation_design.md)
- [state_machine.md](../core/state_machine.md)
- [bootstrap_schema.md](bootstrap_schema.md)
- [client_configuration.md](client_configuration.md)
