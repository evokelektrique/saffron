# Saffron Quota Policy

## 1. Purpose

This document freezes the baseline for quota and accounting.

It defines operational limits intended to keep the first implementation bounded and defensible.

## 2. Baseline Simplicity Rule

The first implementation SHOULD use bounded operational quotas, not a complex billing model.

Quota decisions SHOULD protect:

- gateway memory
- exit capacity
- queue stability
- fairness between clients

## 3. Baseline Quotas

Per client:

- max concurrent sessions
- max active streams
- max queued bytes

Per session:

- max inflight bytes
- max background transfer class
- max session lifetime

Per exit:

- max exit bandwidth class
- max queued outbound work

Implementations MAY add stricter local limits, but SHOULD preserve these baseline categories.

## 4. Denial Reasons

The system SHOULD expose bounded denial reasons such as:

- not authorized
- quota exceeded
- network rules disallow action
- exit unavailable
- route unavailable

Denial reasons SHOULD be enumerable and machine-readable, even if user-facing strings differ.

## 5. Accounting Scope

The baseline accounting model SHOULD count:

- sessions
- streams
- queued bytes
- useful bytes delivered
- exit usage

Accounting SHOULD be sufficient to answer:

- why a session was denied
- why a session was throttled
- where queue pressure accumulated
- which role absorbed the limiting pressure

## 6. Enforcement Guidance

Quota enforcement SHOULD happen at:

- session creation
- stream creation
- queue admission
- exit assignment

Quota enforcement MUST fail closed and SHOULD prefer explicit bounded denial over silent overcommit.

## 6A. Ingress Anti-Abuse And Admission Control

Production-targeted deployments MUST define ingress admission and abuse policy.

Baseline requirements:

- malformed ingress traffic MUST be rejected without unbounded work
- ingress overload MUST prefer explicit bounded denial or shedding over silent
  overcommit
- admission control MUST preserve required control-path capacity
- source-based dampening, equivalent rate control, or another bounded abuse
  control MUST be part of deployment policy
- anti-abuse counters and denial classes SHOULD be operator-visible through
  bounded telemetry

This document does not require one universal rate-limit algorithm, but it does
require a bounded anti-abuse posture rather than a correctness-only ingress
path.

Ingress denial uses these classes:

- malformed input
- source dampened
- global overload
- control-capacity reserved
- policy quota exceeded

Ingress anti-abuse enforcement occurs at:

- parse-time rejection for obviously invalid input
- source or prefix dampening for repeated bad traffic
- global shed mode under resource pressure
- reserved capacity protection for required control-path work

Abuse handling MUST NOT create:

- unbounded per-source memory
- high-information unauthenticated error oracles
- silent starvation of control-path traffic

## 7. Deferred Items

Not frozen here:

- exact accounting record schema
- exact export format
- charging/billing semantics
