# Saffron Conformance Vector Plan

## 1. Purpose

This document fixes the order and scope of the first conformance vector set.

The goal is to make independent implementations test the same semantics before large-scale coding begins.

This is the primary vector and fixture document for the project.

## 2. Priority Order

The first vectors SHOULD be created in this order:

1. bootstrap data canonicalization vectors
2. bootstrap signature verification vectors
3. authentication handshake state vectors
4. chunk encode/decode vectors
5. acknowledgement and reassembly vectors
6. replay rejection vectors
7. mesh route traces

This order follows dependency pressure:

- bootstrap vectors stabilize trust material first
- auth vectors stabilize establishment behavior
- chunk and ack vectors stabilize transport behavior
- mesh traces stabilize multi-hop behavior

## 3. Minimum Initial Set

The minimum useful first set is:

- valid bootstrap data vector
- invalid bootstrap data vector
- auth success trace
- auth failure trace
- in-order chunk trace
- out-of-order chunk trace
- replay rejection trace

Each initial vector SHOULD include:

- input material
- expected parse result
- expected state transition
- expected accept or reject outcome
- expected derived output where applicable

## 4. Vector Classes

The first conformance suite SHOULD cover these classes:

- canonicalization
- signature verification
- authenticated establishment
- transport encoding
- transport ordering
- replay safety
- mesh path behavior

Additional required fixture families for a serious multi-implementation effort are:

- bootstrap data rejection vectors
- state-machine transition traces
- acknowledgement processing traces against the frozen compact-range baseline
- session recovery success and failure traces
- budget-class transition traces
- queue overflow traces

## 5. Acceptance Rule

An implementation SHOULD NOT claim protocol compatibility unless it passes the baseline vector classes applicable to the implemented feature set.

## 6. Baseline Vector Inventory

The first concrete vector inventory is:

- `BV-001`: valid canonical bootstrap data
- `BV-002`: invalid canonical bootstrap data with non-canonical field order
- `BV-003`: valid bootstrap signature verification
- `BV-004`: bootstrap signature rejection
- `AV-001`: authenticated establishment success
- `AV-002`: authorization-expired establishment rejection
- `AV-003`: authorization-revoked establishment rejection
- `AV-101`: authenticated establishment exact-byte fixture
- `WV-001`: client-facing `data` envelope encode/decode success
- `WV-101`: encrypted client-facing `data` envelope fixture
- `WV-002`: reserved visible-header bit rejection
- `WV-003`: replay-window rejection
- `WV-004`: out-of-order fragment reassembly
- `MV-001`: mesh chunk forward success on `owner -> forwarder -> exit`
- `MV-101`: encrypted mesh-chunk fixture
- `MV-002`: forwarder replacement route repair
- `MV-003`: critical congestion signal causes route withdrawal

ACK and mesh-control vectors SHOULD target the current baseline ACK model rather
than treat acknowledgement layout, retry ownership, or loss-hint presence as
open design space.

Each vector SHOULD define:

- vector identifier
- input bytes or canonical object fields
- expected parser result
- expected state transition
- expected accept or reject result
- expected emitted object, if any

## 7. Deferred Items

Deferred until later:

- public interop fixture corpus
- full mesh-failure trace library
- advanced anonymity-path trace set
