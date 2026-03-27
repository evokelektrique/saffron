# Saffron Transport Budget Appendix

## 1. Purpose

This document defines the transport budget model for Saffron.

It specifies:

- authenticated payload budgeting per carrier exchange
- fragment selection constraints
- the interaction between path constraints and scheduling
- downgrade behavior under size-related instability

It is intentionally expressed as a budgeting model, not as a covert-channel tuning guide.

## 2. Core Principle

Saffron MUST treat size as a path-dependent budget, not a fixed constant.

The protocol therefore uses:

- abstract message size classes
- per-path transport budgets
- bounded fragmentation at the stream layer
- conservative fallback when path observations become uncertain

## 3. Terminology

### 3.1 Budget Terms

| Term | Meaning |
|---|---|
| `carrier_budget` | maximum safe bytes available to one carrier exchange |
| `protocol_overhead` | bytes consumed by envelope, authentication, and control metadata |
| `usable_payload_budget` | bytes remaining for encrypted payload after overhead |
| `fragment_budget` | per-fragment payload ceiling selected by scheduler |
| `path_budget_class` | coarse size class assigned to a path |

### 3.2 Fragment Terms

| Term | Meaning |
|---|---|
| `fragment` | one transport-sized piece of a stream message |
| `fragment_group` | set of fragments belonging to one higher-level application message |
| `reassembly_budget` | maximum memory reserved for reassembling one group |

## 4. Budget Layers

The effective payload budget is derived in layers:

```mermaid
flowchart TD
    A[Carrier Exchange Limit] --> B[Carrier-Specific Overhead]
    B --> C[Protocol Envelope Overhead]
    C --> D[Security Overhead]
    D --> E[Usable Payload Budget]
    E --> F[Scheduler Fragment Budget]
```

Each implementation MUST compute a conservative `usable_payload_budget` before placing any fragment into a carrier exchange.

## 5. Path Budget Classes

Every candidate path MUST be assigned one budget class.

Required classes:

- `B0`: control-only
- `B1`: very small payload
- `B2`: small payload
- `B3`: moderate payload
- `B4`: large payload allowed by local policy

These are semantic classes, not universal byte values.

Rules:

- a path MAY be upgraded to a larger class only after stable observations
- a path MUST be downgraded quickly after size-related failure
- the scheduler MUST honor the current path class

## 5A. Client-Controlled Sizing

The client is responsible for transport sizing on the DNS ingress path.

Rules:

- the client MUST control fragment sizing for client-to-owner traffic
- the server MUST NOT assume one fixed client fragment size
- sizing decisions MUST respect path budget class and mode

## 5B. Per-Path Sizing

Sizing state MUST be tracked per resolver path.

Each active resolver path MUST maintain:

- current budget class
- current fragment size
- recent size-related success and failure state

The protocol MUST NOT assume one global fixed DNS query size for all resolver paths.

## 5C. Mode-Aware Sizing

The default sizing posture per mode is:

- `scarce`: smaller, safer fragments
- `steady`: moderate fragments
- `opportunistic`: larger fragments only on stable paths

## 6. Overhead Model

### 6.1 Carrier Overhead

Carrier overhead includes:

- carrier framing
- request-response metadata
- carrier-visible routing metadata

### 6.2 Protocol Overhead

Protocol overhead includes:

- message class fields
- session and epoch references
- sequence and acknowledgement fields
- priority and flag fields

### 6.3 Security Overhead

Security overhead includes:

- nonce or nonce-equivalent contribution
- authentication tag
- padding if policy requires it

### 6.4 Budget Formula

Each implementation SHOULD compute:

```text
usable_payload_budget
  = carrier_budget
  - carrier_overhead
  - protocol_overhead
  - security_overhead
  - policy_reserve
```

Where `policy_reserve` is a conservative margin for uncertainty.

## 7. Fragmentation Rules

### 7.1 General Rules

- Fragmentation MUST happen above the carrier layer.
- Fragmentation MUST preserve ordering semantics within a stream.
- Fragmentation MUST remain bounded by stream and session inflight limits.
- Fragmentation MUST NOT depend on raw packet-device semantics.

### 7.2 Fragment Selection

The scheduler MUST select fragment size from:

- current path budget class
- current mode
- current queue pressure
- retransmission pressure

Guidance:

- `scarce` mode SHOULD favor smaller fragments and lower reassembly pressure
- `steady` mode SHOULD balance recovery cost and efficiency
- `opportunistic` mode MAY use larger fragments only while path health remains stable

### 7.3 Retransmission Cost

Larger fragments increase retransmission cost.

Therefore:

- unstable paths SHOULD prefer smaller fragments
- stable paths MAY permit larger fragments within hard caps
- repeated loss SHOULD force fragment-budget reduction before other escalation

## 8. Reassembly Rules

### 8.1 Reassembly State

Each endpoint MUST bound:

- fragments tracked per stream
- fragment groups tracked per session
- bytes reserved for incomplete reassembly

### 8.2 Reassembly Failure

When reassembly budget is exceeded:

- the implementation SHOULD drop lowest-priority incomplete groups first
- the implementation MUST preserve control-plane state
- the implementation MUST NOT allow unbounded memory growth

## 9. Path Observation and Budget Adjustment

### 9.1 Upgrade Conditions

A path MAY move to a larger budget class only if:

- exchanges at the current class remain stable
- timeout and corruption rates are low over a sustained window
- no recent size-related failures were observed

Upgrade behavior:

- the client SHOULD increase fragment size slowly
- no path should be upgraded aggressively after only brief apparent success

### 9.2 Downgrade Conditions

A path MUST move to a smaller budget class when:

- repeated timeout occurs after larger exchanges
- corruption or truncation behavior increases
- queue drain efficiency worsens after size increases

Downgrade behavior:

- the client MUST reduce fragment size quickly after repeated size-related instability
- unstable paths SHOULD receive smaller or fewer chunks until recovery is observed

### 9.3 Conservative Fallback

If the implementation cannot determine a reliable budget:

- it MUST fall back to a smaller class
- it SHOULD preserve control and interactive traffic only

## 9A. Bounded Local Overrides

An implementation SHOULD allow bounded local configuration of:

- initial fragment size
- minimum fragment size
- maximum fragment size
- upgrade aggressiveness
- downgrade aggressiveness

Any local override MUST remain within protocol safety limits and MUST NOT bypass path-budget enforcement.

## 10. Relation to Existing Systems

Systems such as SlipNet operationally care about DNS query sizing, transport overhead, and path-specific ceilings. Saffron should do the same, but the difference in this design is architectural:

- size is a first-class transport budget, not an implementation afterthought
- fragment classes are protocol concepts, not just ad hoc implementation tuning
- path budget adjustment is tied to mode switching, queue policy, and retransmission policy
- reassembly and memory ceilings are explicitly part of conformance

This document establishes MTU and query-size handling as a normative part of the transport model rather than an implementation detail.

## 11. Deferred Low-Level Items

It still avoids hard byte values on purpose.

Any future lower-level interoperability document would need to define:

- concrete budget classes for each carrier family
- exact overhead accounting for the chosen wire format
- path-probing policy for budget discovery
- compatibility rules for truncation, retry, and fallback

## 12. Conformance

An implementation conforms to this document if it:

- computes payload budgets conservatively
- assigns every active path a budget class
- fragments above the carrier layer
- bounds reassembly memory and inflight state
- downgrades size aggressively on instability
