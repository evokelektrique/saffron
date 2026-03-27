# Saffron State Machine Appendix

## 1. Purpose

This document defines protocol behavior more formally than the overview documents.

It focuses on:

- client state transitions
- gateway state transitions
- stream lifecycle transitions
- timeout classes
- retry and backoff behavior
- normative message semantics by class

It remains language-neutral and does not define a public carrier-embedding format.

## 2. Conformance Language

The keywords in this document are:

- `MUST`
- `MUST NOT`
- `SHOULD`
- `SHOULD NOT`
- `MAY`

They are used in the ordinary normative engineering sense.

## 3. Global Invariants

All conforming implementations MUST preserve these invariants:

1. A message accepted into authenticated session state MUST be bound to one active session and one active epoch.
2. A message rejected for authentication failure MUST NOT mutate stream state, acknowledgement state, or queue state beyond bounded counters.
3. Control traffic MUST remain serviceable even when bulk traffic is shed.
4. Session Recovery MUST be bounded in time and state retention.
5. Retries MUST be budgeted and MUST NOT create unbounded queue growth.
6. Mode downgrades MUST happen faster than mode upgrades.
7. Failure outside an authenticated session MUST remain low-information.

## 4. Client State Machine

### 4.1 Client States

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

### 4.2 Client Event Table

| Current State | Event | Guard | Action | Next State |
|---|---|---|---|---|
| `idle` | bootstrap data loaded | bootstrap data valid | initialize policy and candidate paths | `bootstrap_ready` |
| `bootstrap_ready` | start requested | candidate path exists | start path scoring and candidate selection | `path_selecting` |
| `path_selecting` | path selected | path acceptable | send authenticated establishment attempt | `authenticating` |
| `path_selecting` | no viable path | retry budget remains | schedule backoff timer | `backoff` |
| `authenticating` | auth success | session accepted | initialize session, keys, credits, queues | `active` |
| `authenticating` | auth timeout | retry budget remains | mark path failure, choose alternate candidate | `path_selecting` |
| `authenticating` | auth rejected | rejection non-terminal | mark path result, reduce confidence | `path_selecting` |
| `authenticating` | auth rejected | retry budget exhausted | enter bounded delay | `backoff` |
| `active` | path impairment | useful delivery below threshold | reduce mode, freeze new low-priority streams | `degraded` |
| `active` | credential expiry | none | stop new sends, flush close intent | `closing` |
| `active` | local close requested | none | emit close intent for active streams | `closing` |
| `degraded` | path recovers | useful delivery restored | re-enable normal scheduler budget | `active` |
| `degraded` | resumable interruption | session recovery profile implemented and permitted | create session recovery attempt | `resuming` |
| `degraded` | non-resumable failure | retry budget remains | clear transient path state | `path_selecting` |
| `resuming` | session recovery accepted | recovery proof valid | restore bounded session state | `active` |
| `resuming` | session recovery rejected | retry budget remains | clear session recovery state, prepare fresh auth | `path_selecting` |
| `resuming` | session recovery timeout | retry budget exhausted | bounded delay | `backoff` |
| `backoff` | timer expires | bootstrap data still valid | restart candidate evaluation | `path_selecting` |
| `closing` | all streams closed | none | delete active session state | `expired` |
| `closing` | close timeout | bounded grace elapsed | force clear stream state | `expired` |
| `expired` | restart requested | bootstrap data valid | reset local state except policy cache | `bootstrap_ready` |

### 4.3 Client State Rules

- The client `MUST NOT` enter `active` without authenticated session confirmation.
- An implementation `MAY` collapse `confirming` into the tail of
  `authenticating` if it still enforces explicit post-derivation confirmation
  before application data is treated as valid.
- If a recovery profile is implemented, the client `MUST` preserve only bounded
  session recovery state when entering `resuming`.
- The current server baseline does not expose a live `resuming` path; session
  interruption falls back to degraded handling or fresh establishment.
- The client `MUST` clear unacknowledged bulk data first when memory pressure occurs.
- The client `SHOULD` preserve control-stream continuity ahead of all other streams during `degraded`.

## 5. Gateway State Machine

### 5.1 Gateway Session States

- `unknown`
- `pending_auth`
- `active`
- `degraded`
- `closing`
- `expired`

### 5.2 Gateway Event Table

| Current State | Event | Guard | Action | Next State |
|---|---|---|---|---|
| `unknown` | candidate establishment message | auth context parsable | allocate bounded pending-auth context | `pending_auth` |
| `unknown` | unauthenticated non-establishment message | none | low-information reject | `unknown` |
| `pending_auth` | auth success | policy allows | allocate session, queues, replay window | `active` |
| `pending_auth` | auth failure | none | clear pending context, low-information reject | `unknown` |
| `pending_auth` | auth timeout | none | clear pending context | `unknown` |
| `active` | valid data/control message | replay and auth checks pass | update ack state, queues, policy counters | `active` |
| `active` | repeated path starvation | queue pressure or no response opportunities | reduce queued background work | `degraded` |
| `active` | close request | none | mark session draining | `closing` |
| `active` | credential expiry | none | stop accepting new streams | `closing` |
| `degraded` | healthy request opportunities return | queue pressure normalized | restore normal scheduling | `active` |
| `degraded` | session recovery request | session recovery profile implemented and permitted | validate bounded session recovery context | `active` |
| `degraded` | expiry or policy close | none | enter draining close | `closing` |
| `closing` | all queues empty | none | delete session | `expired` |
| `closing` | close timeout | bounded grace elapsed | force clear egress bindings and queues | `expired` |
| `expired` | any message for old session | none | low-information reject | `expired` |

### 5.3 Gateway State Rules

- The gateway `MUST NOT` allocate unbounded state in `pending_auth`.
- The gateway `MUST` validate replay constraints before mutating stream or queue state.
- The gateway `MUST` apply queue caps independently for control, interactive, and background traffic.
- The gateway `SHOULD` degrade by shedding background work before terminating a valid session.
- The gateway `MUST NOT` treat authenticated application `data` as valid until
  explicit session confirmation is complete.
- The gateway `MUST` enforce `t_keepalive`, `t_close_grace`, and
  `t_credential` as live timer classes rather than profile metadata only.
- The gateway `MUST` process authenticated `ack`, `control`, `keepalive`,
  `capability`, and `error` messages according to their message-class rules and
  `MUST NOT` treat them as ignorable placeholders.

## 6. Stream Lifecycle

### 6.1 Stream States

- `open`
- `half_closed_local`
- `half_closed_remote`
- `reset`
- `closed`

### 6.2 Stream Event Table

| Current State | Event | Guard | Action | Next State |
|---|---|---|---|---|
| `open` | local end-of-stream | none | stop local enqueue | `half_closed_local` |
| `open` | remote end-of-stream | none | stop remote delivery expectation | `half_closed_remote` |
| `open` | reset requested | policy or protocol reason | emit reset semantic | `reset` |
| `half_closed_local` | remote end-of-stream | none | release stream resources | `closed` |
| `half_closed_local` | reset requested | none | discard queued remainder | `reset` |
| `half_closed_remote` | local end-of-stream | none | release stream resources | `closed` |
| `half_closed_remote` | reset requested | none | discard queued remainder | `reset` |
| `reset` | reset acknowledged or timeout | none | release stream resources | `closed` |

### 6.3 Stream Rules

- A stream `MUST NOT` reopen after `closed`.
- A stream `MUST NOT` emit new application data after `half_closed_local`.
- A reset `MUST` release queued payload for that stream within bounded time.
- Control streams `MUST` remain logically distinct from application streams.
- Implementations `MUST` maintain explicit stream-admission state sufficient to
  enforce active-stream, reserved-control-stream, and background-stream limits.
- Reserved control-stream capacity `MUST` remain serviceable under pressure
  until the session itself is being closed or rejected.

## 7. Message Class Semantics

### 7.1 `control`

`control` messages carry authenticated protocol coordination.

Normative rules:

- `control` messages `MUST` be processable independently of background stream pressure.
- `control` messages `MAY` update mode, credits, capability summary, close intent, or establishment continuation.
- Invalid `control` messages inside an authenticated session `MUST` fail closed and `MUST NOT` widen session capabilities.

### 7.2 `data`

`data` messages carry stream payload fragments.

Normative rules:

- `data` messages `MUST` belong to one authenticated session and one stream.
- `data` messages `MUST` respect current fragment and inflight limits.
- `data` messages `MUST NOT` bypass scheduler priority or flow-control limits.

### 7.3 `ack`

`ack` messages summarize receipt state.

Normative rules:

- `ack` information `MUST` be monotonic except where bounded reordering semantics require missing-range updates.
- `ack` messages `SHOULD` be piggybacked when practical.
- Standalone `ack` messages `MUST` be rate-limited by the implementation.

### 7.4 `keepalive`

`keepalive` messages preserve liveness and response opportunity.

Normative rules:

- `keepalive` messages `MUST NOT` imply application progress on their own.
- `keepalive` messages `MAY` carry minimal credit or queue-interest hints.
- `keepalive` emission `MUST` remain bounded by mode and retry policy.

### 7.5 `capability`

`capability` messages carry authenticated feature and limit summaries.

Normative rules:

- A `capability` message `MUST` be authenticated.
- Capability reduction `MAY` occur during degradation.
- Capability expansion `MUST` require authenticated confirmation and `MUST NOT` be inferred implicitly from path changes.

### 7.6 `error`

`error` messages carry bounded in-session failure signals.

Normative rules:

- `error` messages `MUST NOT` exist as high-information unauthenticated responses.
- `error` messages `MAY` close a stream, reject session recovery, or indicate a bounded policy failure.
- `error` handling `MUST` preserve session safety over convenience.

## 8. Acknowledgement Semantics

### 8.1 General Rules

- Acknowledgements are directional and session-bound.
- Acknowledgements `MUST` refer only to data valid under the current or explicitly linked prior epoch.
- Acknowledgements `MUST NOT` cause acceptance of unauthenticated payload.

### 8.2 Ack Processing

When an acknowledgement is processed:

1. Validate session and epoch relationship.
2. Validate replay and monotonicity constraints.
3. Remove acknowledged fragments from retransmit state.
4. Update inflight counters.
5. Recompute retransmission urgency for remaining gaps.

### 8.3 Ack Generation

An implementation `SHOULD` generate acknowledgement state:

- after receiving new in-order data
- after detecting meaningful out-of-order progress
- before retransmission timeout would cause avoidable duplicate work

## 9. Replay and Epoch Rules

### 9.1 Replay Rules

- Each direction `MUST` maintain a bounded anti-replay structure.
- Duplicate authenticated messages `MAY` refresh liveness counters but `MUST NOT` duplicate application delivery.
- Messages outside the accepted replay window `MUST` be rejected.

### 9.2 Epoch Rules

- An epoch transition `MUST` be authenticated.
- Traffic from an expired epoch `MUST` be rejected unless explicitly allowed during a bounded transition overlap.
- Session Recovery `MUST` either attach to the current epoch or trigger a fresh establishment.

## 10. Timeout Classes

The protocol defines timeout classes, not fixed universal values.

### 10.1 Required Timeout Classes

| Timeout Class | Purpose |
|---|---|
| `t_auth` | establishment progress deadline |
| `t_rto_initial` | initial retransmission timeout |
| `t_rto_max` | maximum bounded retransmission timeout |
| `t_keepalive` | idle liveness interval |
| `t_backoff` | retry backoff interval |
| `t_session recovery` | resume-token validity window |
| `t_close_grace` | drain-before-force-close interval |
| `t_credential` | credential expiration horizon |

### 10.2 Timeout Rules

- `t_auth` expiration `MUST` clear unauthenticated pending state.
- `t_rto_initial` and `t_rto_max` `MUST` bound retransmission aggressiveness.
- `t_keepalive` `MUST` be mode-sensitive.
- `t_backoff` `SHOULD` widen after repeated failure and `SHOULD` shrink after stable recovery.
- `t_session recovery` `MUST` be short relative to `t_credential`.
- `t_close_grace` expiration `MUST` force bounded session cleanup rather than
  permit indefinite draining.
- `t_credential` expiration `MUST` prevent new authenticated stream admission
  and `MUST` move the session toward closing according to policy.

## 11. Retry and Backoff Matrix

### 11.1 Retry Classes

| Retry Class | Scope | Examples |
|---|---|---|
| `r_path` | candidate path retry | establishment on alternate path |
| `r_auth` | authentication retry | establishment restart after timeout |
| `r_data` | data retransmission | missing fragment resend |
| `r_session recovery` | session recovery retry | one bounded session recovery attempt |
| `r_close` | close retry | repeated close intent before force close |

### 11.2 Retry Rules

- `r_auth` `MUST` be bounded tightly.
- `r_session recovery` `MUST NOT` exceed the configured session recovery budget.
- `r_data` `MUST` respect stream and session inflight limits.
- `r_close` `SHOULD` be minimal; force close is preferred over indefinite draining.
- Retry budgets `MUST` be stricter in `scarce` mode for non-control traffic.

### 11.3 Backoff Policy

Backoff policy requirements:

- increase delay after repeated failure
- randomize within a bounded interval
- reset gradually after sustained healthy operation

Abstract policy:

```text
on repeated failure:
  backoff = min(backoff * growth_factor, backoff_cap)
  next_attempt = now + jitter(backoff)

on sustained success:
  backoff = max(backoff / decay_factor, backoff_floor)
```

## 12. Mode Semantics

### 12.1 `scarce`

Rules:

- new `P3` streams `MUST` be rejected or deferred
- standalone acknowledgements `SHOULD` be minimized
- keepalive cadence `MUST` be sparse
- retransmission budget for bulk data `MUST` be low

### 12.2 `steady`

Rules:

- interactive streams `SHOULD` receive regular service
- background streams `MAY` proceed when queue pressure is low
- acknowledgement delay `SHOULD` favor recovery without excess chatter

### 12.3 `opportunistic`

Rules:

- inflight windows `MAY` expand within authenticated policy limits
- the implementation `MUST` downgrade quickly on increased timeout, corruption, or path collapse
- temporary gain `MUST NOT` justify unbounded queue growth

## 13. Queue and Admission Semantics

### 13.1 Queue Rules

- Each queue class `MUST` have a byte cap and item cap.
- Overflow handling `MUST` prefer retaining control traffic.
- Queue eviction policy `MUST` be deterministic within one implementation profile.

### 13.2 Admission Rules

When opening a new stream:

1. Check session validity.
2. Check mode restrictions.
3. Check active stream cap.
4. Check queue budget.
5. Check policy quota.
6. Admit, defer, or reject.

Bulk streams `SHOULD` be rejected before interactive streams under pressure.
Reserved control-stream capacity `MUST` be evaluated independently from general
application-stream capacity.

## 14. Session Recovery Semantics

### 14.1 Session Recovery Preconditions

This section describes a reserved future recovery profile. The current server
runtime derives recovery eligibility material during establishment but does not
implement live session recovery or a public resume-token exchange.

Session Recovery requires:

- prior authenticated session
- valid session recovery token or equivalent bound proof
- unexpired session recovery window
- policy acceptance

### 14.2 Session Recovery Restoration Rules

On successful session recovery, an implementation `MAY` restore:

- session identity
- current mode
- bounded inflight accounting
- stream metadata for surviving streams

An implementation `MUST NOT` assume that all prior unacknowledged payload remains deliverable.

### 14.3 Session Recovery Failure Rules

On session recovery failure:

- clear session recovery-specific temporary state
- preserve only diagnostic counters
- fall back to fresh establishment if allowed

## 15. Failure Handling Matrix

| Condition | Required Response |
|---|---|
| unauthenticated invalid message | low-information reject or silent drop |
| authenticated invalid message | bounded in-session error handling or drop |
| replayed message | reject without duplicate delivery |
| queue overflow | priority-aware eviction or stream rejection |
| path collapse | downgrade mode and re-enter path selection if needed |
| credential expiry | enter closing and refuse new streams |
| session recovery rejection | clear session recovery context and re-establish if permitted |

## 16. Minimal Conformance Checklist

An implementation is minimally conformant if it:

- enforces authenticated session entry
- preserves message-class semantics
- enforces bounded replay protection
- implements bounded retries and backoff
- enforces mode downgrade behavior
- preserves control-stream service under pressure
- implements bounded queue and stream admission behavior
- supports deterministic state transitions suitable for test harnesses

## 17. Suggested Next Appendix

The next document should define:

- deployment profiles
- metrics schema
- authenticated bootstrap data schema
- interop test vectors once a wire format exists
