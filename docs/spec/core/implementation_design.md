# Saffron Implementation Design

This document expands the protocol into an implementation-oriented design. Read it after [../../protocol.md](../../protocol.md).

## 1. Purpose

This document is for simulation work, bounded prototypes, and implementation planning.

It goes into detail on:

- protocol layering
- abstract headers and frame classes
- session state
- control algorithms
- encryption requirements
- tunneling and multiplexing behavior
- gateway and client responsibilities

It does not provide:

- a public byte-level covert channel format
- resolver-specific evasion recipes
- deployment instructions for bypassing live censorship systems

## 2. System Model

Saffron is a message-oriented transport carried over DNS-compatible exchanges. This document focuses on implementation structure rather than repeating the full protocol overview.

Core principle:

The system should transport authenticated application messages over a thin and unstable substrate, not emulate a full raw network stack.

Implementation note:

This design is language-neutral. The protocol should be implementable in any language that can preserve the described state transitions, cryptographic requirements, and transport semantics.

## 3. Protocol Layers

```mermaid
flowchart TD
    A[Application Proxy Layer] --> B[Stream Multiplexing Layer]
    B --> C[Reliability and Flow Control Layer]
    C --> D[Secure Message Layer]
    D --> E[Carrier Adapter]
    E --> F[DNS-Compatible Exchange]
```

### 3.1 Application Proxy Layer

Responsibilities:

- expose local ingress interfaces
- classify traffic by priority
- segment traffic into bounded messages
- drop or defer low-priority work under scarcity

### 3.2 Stream Multiplexing Layer

Responsibilities:

- map application flows to logical streams
- assign stream priorities
- enforce fair scheduling
- isolate failures between streams

### 3.3 Reliability and Flow Control Layer

Responsibilities:

- sequence messages
- acknowledge receipt
- retransmit missing messages
- bound sender flight size
- apply backpressure

### 3.4 Secure Message Layer

Responsibilities:

- authenticate every message
- encrypt payloads and sensitive metadata
- enforce replay protection
- bind messages to session, epoch, and direction

### 3.5 Carrier Adapter

Responsibilities:

- translate internal messages to carrier-specific exchanges
- report path metrics to the control plane
- preserve request-response semantics

### 3.6 Carrier Profiles

Describe the carrier layer as profiles rather than hard-coded implementations.

Required profile families:

- `web-encrypted`: encrypted request-response transport over a common web channel
- `dns-encrypted`: encrypted request-response transport specialized for DNS carriage
- `dns-plain-emergency`: plain DNS request-response carriage reserved for emergency use

Carrier profile responsibilities:

- expose exchange success/failure
- expose timing and size observations
- expose path capability hints
- hide carrier-specific details from upper layers

## 4. Entities

```mermaid
flowchart LR
    U[Local User Process] --> C[Client Agent]
    C --> R[Recursive Path]
    R --> G[Owner Gateway]
    G --> X[Exit Side]
    X --> I[Public Internet]
```

### 4.1 Client Agent

Maintains:

- local listener state
- active session state
- path score table
- stream table
- retransmission timers
- traffic mode

### 4.2 Owner Gateway

Maintains:

- authenticated session table
- per-session downlink queue
- anti-replay state
- egress bindings
- capability cache

### 4.3 Exit Side

Maintains:

- bounded egress bindings
- policy enforcement
- per-session byte budgets

## 5. Session Lifecycle

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Bootstrap : bootstrap data available
    Bootstrap --> Authenticating : candidate path selected
    Authenticating --> Active : auth success
    Authenticating --> Backoff : auth fail or timeout
    Active --> Degraded : loss or path failure
    Degraded --> Active : path recovers
    Degraded --> Resuming : future recovery profile only
    Resuming --> Active : future recovery profile accepted
    Resuming --> Backoff : future recovery profile rejected
    Active --> Expired : credential/session timeout
    Backoff --> Bootstrap : retry budget allows
    Expired --> Idle
```

### 5.1 Bootstrap Inputs

Bootstrap data fields:

- `gateway_id`
- `trusted_key`
- `policy_profile`
- `network_rules`
- `credential_reference`
- `epoch_hint`

### 5.2 Authentication Requirements

Requirements:

- mutual authentication
- forward secrecy
- no high-confidence positive oracle for unauthenticated requests
- short-lived or revocable credentials

### 5.3 Session State

Required state fields:

- `session_id`
- `epoch_id`
- `mode`
- `send_seq`
- `recv_seq_floor`
- `ack_ranges`
- `replay_window`
- `max_inflight`
- `session_recovery_token_ref`
- `path_binding_set`

### 5.4 Session Phases

A session progresses through abstract phases:

- `pending`
- `establishing`
- `active`
- `degraded`
- `resuming`
- `closing`
- `expired`

The implementation may use more internal states, but these external semantics should remain stable.

### 5.5 Session Recovery Semantics

Session recovery is optional future profile work.

The current server runtime derives bounded recovery material during
establishment, but falls back to fresh establishment after interruption rather
than exposing a live recovery exchange.

Session Recovery rules:

- a session recovery attempt must be bound to a previous authenticated session
- a session recovery token must be short-lived
- session recovery must not imply that all unacknowledged application data remains valid
- if session recovery fails, the implementation must establish a new session cleanly

## 6. Abstract Message Model

This section defines abstract message structure, not a wire encoding.

### 6.1 Message Envelope

All protocol messages conceptually contain:

| Field | Purpose |
|---|---|
| `version` | protocol revision selector |
| `message_class` | control, data, ack, keepalive, capability, error |
| `session_ref` | identifies active or pending session context |
| `epoch_id` | identifies current key epoch |
| `direction` | client-to-gateway or gateway-to-client |
| `sequence_ref` | per-direction sequencing context |
| `ack_summary` | compact acknowledgement information |
| `stream_ref` | logical stream identifier or control stream |
| `priority_class` | scheduler input |
| `flags` | abstract feature toggles |
| `payload_len_class` | bucketized length classification |
| `auth_tag` | message authentication output |
| `ciphertext` | opaque encrypted payload |

### 6.2 Message Classes

#### `control`

Used for:

- session establishment continuation
- mode transitions
- path capability reports
- flow-control updates

#### `data`

Used for:

- application payload fragments
- egress-bound content
- return traffic fragments

#### `ack`

Used for:

- explicit acknowledgement-only transmissions
- retransmission collapse during idle periods

#### `keepalive`

Used for:

- polling when downlink may be queued
- preserving session liveness with minimal state movement

#### `capability`

Used for:

- path observations
- supported feature subsets
- session recovery eligibility updates

#### `error`

Used only inside authenticated sessions for:

- bounded protocol errors
- stream reset notifications

Unauthenticated errors must not expose a confirmation oracle.

### 6.3 Header Visibility Classes

Each abstract header field belongs to one of three visibility classes:

- `routing-visible`: required for message dispatch or replay management
- `peer-visible`: available only after successful decryption
- `derived-local`: not transmitted directly, reconstructed from local state

Design rule:

- fields should default to `peer-visible` unless `routing-visible` is strictly necessary

### 6.4 Capability Summary

Authenticated control messages may carry a capability summary.

The current baseline establishment protocol does not exchange a capability
summary, so capability summary data is not a baseline handshake transcript
input.

Capability summary categories:

- supported stream classes
- supported session recovery mode
- maximum inflight class
- maximum fragment class
- mode policy identifiers
- optional shaping features

## 7. Header Semantics

### 7.1 Header Design Rules

Rules:

- headers must be minimal and mostly stable across message classes
- values that can fingerprint a session should be encrypted when not required for routing
- header interpretation must be deterministic
- invalid headers must fail closed

### 7.2 Sequence Context

Sequence handling requirements:

- each direction has an independent sequence space
- sequence references must support sparse acknowledgement
- replay rejection must be bounded in memory

The abstract mechanism is:

- monotonic send counter
- sliding receive window
- compact range-based acknowledgements

### 7.3 Priority Classes

Priority classes:

- `P0`: session control
- `P1`: interactive foreground data
- `P2`: background short transfer
- `P3`: bulk best-effort

Scheduler rule:

- never starve `P0`
- aggressively shed `P3` in scarce mode

## 8. Encryption and Authentication

### 8.1 Security Objectives

The secure message layer must provide:

- confidentiality of payloads
- integrity of messages
- direction binding
- epoch binding
- replay resistance
- bounded metadata exposure

### 8.2 Cryptographic Structure

The design should use:

- a mutually authenticated key establishment phase
- short-lived session traffic keys
- periodic epoch rotation
- AEAD for every protocol message
- explicit key separation between handshake, traffic, and session recovery material

The design does not need custom cryptography. The novelty belongs in transport behavior, not cryptographic invention.

### 8.3 Associated Data

Each encrypted message should authenticate associated context that is not safely mutable.

Associated context should include:

- protocol version
- message class
- session reference
- epoch identifier
- direction
- sequence reference
- stream reference

### 8.4 Epoch Rotation

Goals:

- reduce exposure from long-lived keys
- support bounded session recovery
- limit replay scope

Rotation triggers:

- elapsed session lifetime
- byte budget reached
- path-binding changes beyond threshold

### 8.5 Replay Protection

Replay handling:

- maintain a bounded anti-replay window per active session and direction
- reject duplicates outside allowed retransmission semantics
- clear replay state on epoch transition except where session recovery rules preserve it

### 8.6 Key Schedule Requirements

Any concrete key schedule should preserve the following separations:

- handshake confirmation material
- client-to-gateway traffic protection
- gateway-to-client traffic protection
- session recovery token derivation
- exporter material for internal metrics correlation if needed

No key class should be reused across these roles.

## 9. Tunneling Model

Saffron tunnels proxied application messages, not raw packets.

```mermaid
sequenceDiagram
    participant App as App
    participant Client as Client Agent
    participant Gate as Gateway
    participant Egress as Egress

    App->>Client: Application bytes
    Client->>Client: Segment into stream messages
    Client->>Client: Encrypt and schedule
    Client->>Gate: Carrier exchange
    Gate->>Gate: Verify and decrypt
    Gate->>Egress: Forward over egress binding
    Egress-->>Gate: Return bytes
    Gate-->>Client: Queued downlink in response path
    Client-->>App: Reassembled application bytes
```

### 9.1 Ingress Abstraction

Local ingress should be one or more bounded proxy interfaces rather than a general raw device.

Reasons:

- easier priority classification
- simpler accounting
- lower failure blast radius

### 9.2 Segmentation

Segmentation rules:

- messages must fit within current mode and path budget
- large payloads must be fragmented at the stream layer
- fragmentation must preserve application ordering within a stream

### 9.3 Downlink Coupling

The gateway cannot deliver downlink arbitrarily; it can only return data in response opportunities created by the client path.

Implications:

- client polling cadence is part of throughput control
- keepalive and poll messages are first-class response-opportunity creators
- explicit poll-credit semantics are deferred from the current baseline
- downlink fairness depends on request cadence

### 9.4 Egress Binding Model

A egress binding is the gateway-side representation of a proxied upstream interaction.

Required properties:

- bounded lifetime
- explicit byte accounting
- detachable from session state on timeout
- resettable without tearing down the full session

## 10. Multiplexing Design

### 10.1 Stream Model

Each session supports multiple logical streams.

Stream types:

- control stream
- interactive data stream
- background transfer stream
- egress management stream

### 10.2 Stream State Machine

```mermaid
stateDiagram-v2
    [*] --> Open
    Open --> HalfClosedLocal : local finished sending
    Open --> HalfClosedRemote : remote finished sending
    HalfClosedLocal --> Closed : remote finished
    HalfClosedRemote --> Closed : local finished
    Open --> Reset : protocol or policy reset
    HalfClosedLocal --> Reset
    HalfClosedRemote --> Reset
    Reset --> Closed
```

### 10.3 Scheduler

The scheduler chooses which stream emits next based on:

- priority class
- bytes in flight
- age since last service
- mode budget

The scheduling policy is:

- weighted deficit round robin with strict priority override for control traffic

Abstract scheduler loop:

```text
for each scheduling round:
  serve all eligible control messages first
  for remaining streams:
    add deficit quantum by priority class
    if stream has queued data and deficit >= next_fragment_cost:
      emit fragment
      reduce deficit
```

### 10.4 Head-of-Line Containment

Requirements:

- loss on one stream must not stall unrelated streams beyond shared inflight limits
- acknowledgements must support partial progress
- background streams must yield quickly under scarcity

### 10.5 Admission Control

New stream creation must be bounded by:

- active stream count limit
- session mode
- queue occupancy
- policy quota

Admission policy:

- always reserve capacity for control traffic
- reject or defer bulk streams before interactive streams

## 11. Reliability and Flow Control

### 11.1 Reliability State

Per direction, maintain:

- `next_send_seq`
- `largest_acked`
- `missing_ranges`
- `retransmit_queue`
- `rto_state`
- `bytes_inflight`

### 11.2 Acknowledgement Strategy

Acknowledgement rules:

- piggyback acknowledgements whenever possible
- send standalone acknowledgement messages only when delay would harm recovery
- represent missing or received spans compactly

### 11.3 Retransmission

Retransmission triggers:

- timeout
- repeated evidence of gap
- path switch with uncertain delivery

Constraints:

- retransmission budget must be mode-aware
- repeated loss should force mode downgrade

### 11.4 Flow Control

There are two independent limits:

- stream credit
- session inflight credit

This separation prevents one stream from consuming all transport state.

### 11.5 Queue Management

Both endpoints should maintain bounded queues.

Queue classes:

- control queue
- interactive queue
- background queue

Queue policies:

- strict byte cap per queue
- strict item cap per queue
- priority-aware drop on overflow
- no unbounded retry accumulation

### 11.6 Timer Classes

An implementation should define timers in abstract classes rather than fixed constants in the protocol specification.

Required timer classes:

- authentication timeout
- initial retransmission timeout
- backoff timeout
- keepalive cadence
- session recovery validity timeout
- credential expiry timeout

Concrete values belong in deployment profiles or simulation profiles, not the core protocol definition.

## 12. Path Management

### 12.1 Path Score Table

Each candidate path entry includes:

| Field | Meaning |
|---|---|
| `path_id` | local path reference |
| `family` | abstract carrier family |
| `health_score` | rolling selection score |
| `success_rate` | recent successful exchanges |
| `useful_delivery_rate` | acknowledged useful bytes |
| `loss_hint` | inferred loss/corruption level |
| `latency_hint` | round-trip estimate |
| `cooldown_until` | temporary suppression horizon |
| `diversity_tag` | grouping signal for correlated failure |

### 12.2 Selection Policy

Selection goals:

- maximize useful delivery
- minimize correlated failure
- adapt quickly to collapse
- avoid unstable oscillation

Selection rules:

- downgrade quickly after repeated path failure
- upgrade slowly after recovery
- preserve at least one fallback candidate when available

### 12.3 Mode Switching Algorithm

Inputs:

- recent setup failures
- recent useful goodput
- recent timeout rate
- number of healthy path candidates

Abstract policy:

```text
if healthy_paths == 0:
  enter scarce backoff
else if timeout_rate high or useful_goodput low:
  downgrade mode
else if useful_goodput stable and timeout_rate low over long enough window:
  cautiously upgrade mode
```

### 12.4 Diversity Policy

The selector should try to avoid correlated failure domains where possible.

Diversity signals may include:

- transport family
- resolver family
- network location class
- historical correlation of failure

This is a policy objective, not a guarantee.

## 13. Client Internal Architecture

```mermaid
flowchart TD
    A[Local Proxy Listener] --> B[Traffic Classifier]
    B --> C[Stream Manager]
    C --> D[Reliability Engine]
    D --> E[Crypto Engine]
    E --> F[Carrier Adapter]
    F --> G[Path Manager]
    G --> F
    D --> H[Metrics]
    G --> H
```

### 13.1 Core Modules

- `traffic_classifier`
- `stream_manager`
- `reliability_engine`
- `crypto_engine`
- `carrier_adapter`
- `path_manager`
- `metrics_exporter`

### 13.2 Responsibilities

`traffic_classifier`

- map local inputs into priority classes
- enforce admission control

`stream_manager`

- allocate and close streams
- fragment and reassemble payloads

`reliability_engine`

- assign sequence references
- manage acknowledgements and retransmissions

`crypto_engine`

- manage session keys and epochs
- produce and verify authenticated ciphertext

`carrier_adapter`

- translate internal messages to carrier requests
- return responses and timing observations

`path_manager`

- maintain candidate path scores
- select active path set
- trigger mode changes

### 13.3 Implementation-Neutral Interface Guidance

Independent implementations should preserve these interface boundaries even if function names differ:

- session manager interface
- stream multiplexer interface
- reliability engine interface
- cryptographic context interface
- carrier adapter interface
- metrics exporter interface

The protocol should not depend on language-specific concurrency models, process models, or serialization frameworks.

## 14. Gateway Internal Architecture

```mermaid
flowchart TD
    A[Ingress Query Handler] --> B[Session Validator]
    B --> C[Anti-Replay Guard]
    C --> D[Decrypt and Parse]
    D --> E[Session Queue Manager]
    E --> F[Egress Broker]
    F --> G[Policy Layer]
    E --> H[Response Builder]
    H --> I[Egress Response]
    B --> J[Low-Information Rejector]
```

### 14.1 Core Modules

- `query_handler`
- `session_validator`
- `replay_guard`
- `message_parser`
- `queue_manager`
- `relay_broker`
- `policy_layer`
- `response_builder`

### 14.2 Queue Model

Per-session queues:

- control queue
- foreground downlink queue
- background downlink queue

Queue rules:

- strict cap per queue
- oldest-drop or lowest-priority-drop policy on overflow
- no unbounded buffering

### 14.3 Gateway Role Separation

The gateway deployment should separate roles where practical:

- owner role for DNS-facing ingress, authenticated session authority, and route
  selection
- forwarder role for bounded relay between owner and exit
- exit role for bounded egress brokerage
- policy and accounting role

The recommended transport baseline keeps the route shape `owner -> forwarder ->
exit`.

An `owner -> exit` or colocated `owner_exit` shape is a prototype or fallback
shortcut, not the default route model.

These roles may be colocated in a bounded prototype, but the protocol must not
require that they are.

## 15. Error Handling

### 15.1 Authenticated Errors

Inside valid sessions, errors may communicate:

- stream reset
- capability mismatch
- session recovery rejection
- policy quota exceeded

### 15.2 Unauthenticated Errors

Outside valid sessions:

- do not disclose whether a tunnel endpoint is present
- do not disclose whether credentials were close to valid
- keep response behavior low-information and rate-limited

## 16. Metrics

### 16.1 Session Metrics

- setup attempts
- setup success ratio
- session recovery success ratio
- session lifetime
- epoch rotations

### 16.2 Transport Metrics

- useful bytes sent
- useful bytes acknowledged
- retransmission count
- inflight occupancy
- timeout count
- corruption rejection count

### 16.3 Path Metrics

- per-path success rate
- per-path useful delivery
- mode-switch events
- fallback frequency

### 16.4 Safety Metrics

- reject rate for invalid messages
- replay rejection count
- queue overflow events
- state exhaustion near-misses

## 17. Conformance Surfaces

The protocol should define conformance at these surfaces:

- session state transitions
- message class semantics
- acknowledgement semantics
- replay and epoch behavior
- stream lifecycle behavior
- mode transition behavior

Two implementations in different languages should be considered compatible if they preserve these semantics and any later wire-format specification.

## 18. Implementation Guidance

Implementation guidance for any language:

- keep protocol state explicit and serializable for testing
- isolate cryptographic context from carrier code
- isolate path scoring from stream scheduling
- make timer behavior observable in tests
- support deterministic simulation hooks

## 19. Prototype Order

The prototype order is:

1. shared structs and state transitions
2. stream multiplexer
3. reliability engine
4. session crypto wrapper
5. path manager
6. simulator harness
7. dummy carrier adapter
8. bounded end-to-end prototype runtime

## 20. Additional Missing Areas From Early Discussion

Areas that still need a future companion document:

- concrete deployment profiles for scarce, steady, and opportunistic modes
- authenticated bootstrap data format
- establishment-time capability negotiation rules, if that surface is later
  added to the protocol
- quota and abuse-control policy
- failure-handling matrix by message class
- compatibility or migration stance relative to existing DNS-carried transports
- evaluation dataset format for classifier testing

## 21. Open Research Questions

- What minimum message cadence preserves usefulness without making the transport trivially classifiable?
- How much path diversity actually survives correlated blocking?
- Which scheduler policy best balances control-plane survival and interactive usability?
- How much session recovery state is worth retaining before it becomes a liability?
- At what point does stealth-oriented tuning erase the practical value of the system?

## 22. Related Appendix Set

The companion spec set for this document contains:

- client event table
- gateway event table
- stream transition table
- timeout and retry matrix
- metrics schema
