# Saffron Operating Profiles

## 1. Purpose

This document defines deployment profiles for Saffron.

A deployment profile is a named bundle of:

- timer classes
- queue budgets
- retry budgets
- stream admission rules
- mode transition thresholds
- observability constraints

The protocol remains unchanged across profiles. A profile only selects policy and operational bounds.

## 2. Profile Model

Each deployment profile MUST define:

- profile identifier
- intended environment
- risk posture
- default mode
- allowed mode transitions
- timeout class values
- retry budgets
- queue limits
- stream limits
- credential lifetime policy
- session recovery policy
- telemetry policy

Profiles MUST be authenticated policy inputs. A session MUST NOT silently switch to a more permissive profile.

## 3. Common Profile Parameters

### 3.1 Timeout Parameters

Each profile sets concrete values for:

- `t_auth`
- `t_rto_initial`
- `t_rto_max`
- `t_keepalive`
- `t_backoff_floor`
- `t_backoff_cap`
- `t_session recovery`
- `t_close_grace`
- `t_credential`

### 3.2 Retry Parameters

Each profile sets concrete budgets for:

- `r_path_budget`
- `r_auth_budget`
- `r_data_budget`
- `r_session recovery_budget`
- `r_close_budget`

### 3.3 Queue Parameters

Each profile sets caps for:

- control queue bytes
- control queue items
- interactive queue bytes
- interactive queue items
- background queue bytes
- background queue items

### 3.4 Stream Parameters

Each profile sets:

- max active streams
- reserved control streams
- max background streams
- max inflight fragments

### 3.5 Mode Policy Parameters

Each profile sets:

- downgrade threshold window
- upgrade threshold window
- impairment threshold
- recovery threshold
- path diversity minimum

## 4. Standard Profiles

This document defines three standard profiles:

- `P-SCARCE`
- `P-STEADY`
- `P-OPPORTUNISTIC`

These profiles correspond to the protocol mode families and may also be used as deployment defaults.

## 5. Profile `P-SCARCE`

### 5.1 Intent

`P-SCARCE` is for severe reachability instability.

Use cases:

- blackout windows
- intermittent resolver reachability
- fragile or high-loss paths
- bootstrap and control-plane preservation

### 5.2 Risk Posture

Goals:

- preserve minimal session continuity
- minimize state growth
- minimize request cadence

Tradeoff:

- interactive usability is secondary to survival

### 5.3 Default Policy

- default mode: `scarce`
- allowed upgrades: `steady` only after sustained recovery
- no direct upgrade to `opportunistic`

### 5.4 Profile Parameter Ranges

| Parameter | Range |
|---|---|
| `t_auth` | 3s to 8s |
| `t_rto_initial` | 800ms to 2000ms |
| `t_rto_max` | 5s to 12s |
| `t_keepalive` | 4s to 15s |
| `t_backoff_floor` | 2s to 6s |
| `t_backoff_cap` | 30s to 180s |
| `t_session recovery` | 15s to 90s |
| `t_close_grace` | 2s to 8s |
| `t_credential` | 10m to 60m |

### 5.5 Retry Budgets

| Retry Budget | Range |
|---|---|
| `r_path_budget` | 1 to 3 |
| `r_auth_budget` | 1 to 2 |
| `r_data_budget` | 1 to 3 |
| `r_session recovery_budget` | 0 to 1 |
| `r_close_budget` | 1 to 2 |

### 5.6 Queue and Stream Limits

Policy guidance:

- reserve a fixed control budget at all times
- restrict interactive streams to a small set
- reject bulk streams by default

The starting limits are:

| Limit | Range |
|---|---|
| active streams | 2 to 8 |
| reserved control streams | 1 to 2 |
| background streams | 0 to 1 |
| max inflight fragments | 2 to 8 |

### 5.7 Admission Rules

- control traffic MUST be admitted if session state exists
- interactive streams MAY be deferred
- bulk streams SHOULD be rejected

### 5.8 Transition Rules

Enter or remain in `P-SCARCE` when:

- path success is intermittent
- timeout rate is elevated
- queue pressure persists
- diversity minimum is not met

Upgrade only when:

- useful delivery remains stable over a long window
- auth and session recovery failures drop below threshold
- at least one fallback path remains healthy

## 6. Profile `P-STEADY`

### 6.1 Intent

`P-STEADY` is the default profile for moderate stability.

Use cases:

- light browsing
- messaging
- small file transfer
- configuration and bootstrap updates

### 6.2 Risk Posture

Goals:

- keep interactive service usable
- preserve conservative queue and retry discipline
- allow bounded background transfer

### 6.3 Default Policy

- default mode: `steady`
- allowed downgrade: `scarce`
- allowed upgrade: `opportunistic`

### 6.4 Profile Parameter Ranges

| Parameter | Range |
|---|---|
| `t_auth` | 2s to 6s |
| `t_rto_initial` | 400ms to 1200ms |
| `t_rto_max` | 4s to 10s |
| `t_keepalive` | 1.5s to 6s |
| `t_backoff_floor` | 1s to 4s |
| `t_backoff_cap` | 20s to 120s |
| `t_session recovery` | 20s to 120s |
| `t_close_grace` | 2s to 10s |
| `t_credential` | 15m to 120m |

### 6.5 Retry Budgets

| Retry Budget | Range |
|---|---|
| `r_path_budget` | 2 to 4 |
| `r_auth_budget` | 1 to 3 |
| `r_data_budget` | 2 to 6 |
| `r_session recovery_budget` | 1 to 2 |
| `r_close_budget` | 1 to 3 |

### 6.6 Queue and Stream Limits

The starting limits are:

| Limit | Range |
|---|---|
| active streams | 4 to 16 |
| reserved control streams | 1 to 2 |
| background streams | 1 to 4 |
| max inflight fragments | 4 to 16 |

### 6.7 Admission Rules

- control traffic MUST be admitted
- interactive streams SHOULD be preferred
- background streams MAY be admitted if queue pressure is low
- bulk transfer SHOULD remain bounded and preemptible

### 6.8 Transition Rules

Downgrade to `P-SCARCE` when:

- timeout rate rises quickly
- useful delivery drops below impairment threshold
- queue eviction becomes frequent

Upgrade to `P-OPPORTUNISTIC` only when:

- useful delivery is stable over a longer recovery window
- path diversity minimum is satisfied
- queue occupancy remains below steady-state threshold

## 7. Profile `P-OPPORTUNISTIC`

### 7.1 Intent

`P-OPPORTUNISTIC` is for temporary periods of stronger path stability.

Use cases:

- short bursts of improved browsing
- short background transfer windows
- accelerated synchronization

### 7.2 Risk Posture

Goals:

- exploit temporary capacity safely
- preserve bounded retries and queue growth

Tradeoff:

- higher observability risk than `P-SCARCE` and `P-STEADY`

### 7.3 Default Policy

- default mode: `opportunistic`
- immediate downgrade to `steady` on impairment
- immediate downgrade to `scarce` on severe collapse

### 7.4 Profile Parameter Ranges

| Parameter | Range |
|---|---|
| `t_auth` | 2s to 5s |
| `t_rto_initial` | 250ms to 900ms |
| `t_rto_max` | 3s to 8s |
| `t_keepalive` | 1s to 4s |
| `t_backoff_floor` | 1s to 3s |
| `t_backoff_cap` | 15s to 90s |
| `t_session recovery` | 15s to 90s |
| `t_close_grace` | 2s to 10s |
| `t_credential` | 10m to 90m |

### 7.5 Retry Budgets

| Retry Budget | Range |
|---|---|
| `r_path_budget` | 2 to 5 |
| `r_auth_budget` | 1 to 3 |
| `r_data_budget` | 3 to 8 |
| `r_session recovery_budget` | 1 to 2 |
| `r_close_budget` | 1 to 3 |

### 7.6 Queue and Stream Limits

The starting limits are:

| Limit | Range |
|---|---|
| active streams | 8 to 24 |
| reserved control streams | 1 to 2 |
| background streams | 2 to 6 |
| max inflight fragments | 8 to 32 |

### 7.7 Admission Rules

- control traffic MUST remain reserved
- interactive traffic SHOULD remain favored
- background traffic MAY expand within hard caps
- no policy may permit unbounded inflight growth

### 7.8 Transition Rules

Downgrade immediately when:

- impairment threshold is crossed
- corruption or timeout spikes are detected
- queue pressure exceeds opportunistic limits

## 8. Profile Selection Procedure

### 8.1 Initial Selection

Implementations SHOULD choose a profile based on:

- local operator policy
- bootstrap data-provided defaults
- most recent path history
- memory and battery constraints

### 8.2 Runtime Selection

Implementations MAY switch among profiles if:

- the new profile is authenticated and permitted
- the switch does not silently become more permissive
- state transitions remain valid

### 8.3 Runtime Selection Algorithm

```text
if no stable path exists:
  select P-SCARCE
else if path stability is moderate and queue pressure bounded:
  select P-STEADY
else if path stability is strong over a sustained window:
  select P-OPPORTUNISTIC

on any severe impairment:
  downgrade one or more levels immediately
```

## 9. Credential and Session Recovery Policy by Profile

| Profile | Credential Lifetime | Session Recovery Policy |
|---|---|---|
| `P-SCARCE` | short | optional, conservative |
| `P-STEADY` | short to medium | recommended |
| `P-OPPORTUNISTIC` | short to medium | recommended but tightly bounded |

Rules:

- credentials SHOULD remain short-lived in all profiles
- session recovery tokens MUST have shorter lifetime than credentials
- session recovery budgets MUST be lowest in `P-SCARCE`

## 10. Telemetry Policy by Profile

All telemetry MUST be minimal and bounded.

Per-profile telemetry policy:

- `P-SCARCE`: counters only, delayed export if any
- `P-STEADY`: bounded counters and coarse aggregates
- `P-OPPORTUNISTIC`: bounded counters and short-window aggregates

No profile should require detailed per-message telemetry for normal operation.

## 11. Profile Conformance

An implementation conforms to this document if it:

- defines profile parameters explicitly
- enforces stricter controls in lower-capacity profiles
- reserves control traffic in all profiles
- keeps retries, queues, and session recovery bounded
- downgrades faster than it upgrades

## 12. Related Specification Inputs

Deployment profiles depend on an authenticated bootstrap data carrying:

- profile defaults
- trusted keys
- path family policy
- credential references
- allowed session recovery policy
