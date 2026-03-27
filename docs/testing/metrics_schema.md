# Saffron Metrics Schema Appendix

## 1. Purpose

This document defines a common metrics schema for simulation, prototype evaluation, and cross-implementation comparison.

It exists so that two implementations can produce comparable measurements without depending on one language runtime or one logging system.

## 2. Design Rules

Metrics MUST be:

- bounded
- structured
- timestamped
- attributable to one scope
- safe to disable for production-sensitive environments

Metrics MUST NOT be required for protocol correctness.

## 3. Metric Scopes

Metrics belong to one of these scopes:

- `bootstrap data`
- `session`
- `stream`
- `path`
- `carrier`
- `system`

Every metric record MUST declare one scope.

## 4. Core Record Shape

Each metric record SHOULD contain:

| Field | Purpose |
|---|---|
| `metric_name` | stable metric identifier |
| `scope` | bootstrap data, session, stream, path, carrier, or system |
| `timestamp` | event time |
| `value` | metric value |
| `unit` | bytes, count, ms, ratio, class, etc. |
| `labels` | bounded key-value label set |

Labels MUST remain bounded and low-cardinality.

## 5. Required Session Metrics

Required metric names:

- `session.setup_attempt`
- `session.setup_success`
- `session.setup_failure`
- `session.session recovery_attempt`
- `session.session recovery_success`
- `session.session recovery_failure`
- `session.lifetime_ms`
- `session.epoch_rollover`
- `session.mode_change`

## 6. Required Path Metrics

Required metric names:

- `path.exchange_attempt`
- `path.exchange_success`
- `path.exchange_timeout`
- `path.exchange_corrupt`
- `path.useful_bytes`
- `path.latency_ms`
- `path.budget_class_change`
- `path.health_score`

## 7. Required Transport Metrics

Required metric names:

- `transport.fragment_sent`
- `transport.fragment_acked`
- `transport.fragment_retransmit`
- `transport.bytes_inflight`
- `transport.queue_overflow`
- `transport.replay_reject`
- `transport.auth_failure`

## 8. Required Stream Metrics

Required metric names:

- `stream.open`
- `stream.close`
- `stream.reset`
- `stream.bytes_sent`
- `stream.bytes_received`
- `stream.queue_drop`

## 9. Metric Units

Allowed canonical units:

- `count`
- `bytes`
- `ms`
- `ratio`
- `class`
- `boolean`

Implementations SHOULD avoid free-form unit names.

## 10. Aggregation Rules

Metrics MAY be emitted as:

- event records
- windowed counters
- windowed aggregates

If an aggregate is emitted, it SHOULD declare:

- aggregation window
- aggregation type

Allowed aggregation types:

- `sum`
- `count`
- `min`
- `max`
- `avg`
- `p50`
- `p95`
- `p99`

## 11. Privacy and Safety Rules

Metrics MUST NOT include:

- raw payload
- long-lived user identifiers
- unbounded high-cardinality labels
- secret material

Metrics SHOULD use ephemeral identifiers where correlation is needed for testing.

## 11A. Production Redaction Policy

Production-targeted telemetry MUST define an explicit redaction boundary.

Rules:

- raw payload bytes MUST NOT appear in logs, metrics, traces, or status output
- long-lived client identifiers MUST NOT appear directly in production metrics
- destination URLs, hostnames, and full route details MUST be omitted, redacted,
  or transformed into bounded policy classes
- mesh peer identifiers and session references MAY appear only in bounded form
  when needed for operator recovery
- any elevated local-debug telemetry mode MUST be operationally distinct from
  normal production telemetry

The goal is bounded operator visibility, not unrestricted introspection into
client, peer, or destination state.

In production telemetry:

- client identity: omit or replace with bounded local correlation handle
- session reference: truncate, hash, or rotate locally
- destination identity: record only policy class, scheme class, or coarse deny
  reason in normal production telemetry
- mesh peer identity: expose only when needed for bounded operator recovery
- route identity: avoid full route graphs in normal production metrics
- persisted production metrics snapshots MUST omit session references and route
  identifiers rather than hashing them into a reusable stable identifier
- persisted production event logs MUST record only bounded reason classes for
  destination-policy or abuse decisions, not full destination identity

When a deployment supports elevated debug telemetry:

- elevated debug telemetry MUST be disabled by default
- elevated debug telemetry SHOULD be time-bounded and operator-initiated
- elevated debug telemetry MUST be auditable

The current production server baseline supports only:

- bounded in-process aggregates
- a redacted local metrics snapshot file
- a redacted local operator event journal

The production metrics snapshot is versioned and currently pinned to schema
version `1`. Unsupported persisted snapshot schema versions fail closed at
startup.

The current metrics snapshot also carries coarse local SLO rollups for:

- session setup success ratio
- DNS exchange success and error ratios
- mesh forward delivery health
- exit success ratio
- bootstrap correctness posture

It does not expose a public metrics or debug endpoint in the base runtime.

## 12. Conformance

An implementation conforms to this document if it:

- emits the required metrics or explicitly documents them as disabled
- uses the common names and units
- keeps labels bounded
- can export records in a structured format

## 13. Further Work

The next companion document should define:

- canonical example records
- trace fixtures for test harnesses
- required dashboards or analysis views for simulation studies
