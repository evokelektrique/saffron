# Disaster Catalog

Catalog Version: 1

## Purpose

This catalog defines the named production disaster and chaos drills for the
current exact-version baseline.

## CI-Safe Automated Drills

- `bootstrap_stale_under_load`
  Current automated coverage uses the bounded bootstrap-expiry simulation path.
- `mesh_peer_flap_recovery`
  Current automated coverage uses the forwarder failure and route return
  simulation path.
- `exit_timeout_burst`
  Current automated coverage uses the bounded exit failure and recovery
  simulation path.

## Operator-Run Drills

- `listener_restart_active_traffic`
  Restart the local DNS listener path while active traffic is present and
  confirm readiness and alert transition behavior.
- `bootstrap_revocation_under_load`
  Revoke the active bootstrap during live sessions and confirm new
  establishment is blocked while existing sessions become non-renewable.
- `restart_with_durable_operator_state_recovery`
  Restart with a committed durable operator-state snapshot and confirm the
  active bootstrap, candidates, and revocations are restored.
- `wall_clock_validity_degradation`
  Exercise explicit time-validity degradation and confirm readiness and alert
  behavior fail closed.

## Success Criteria

- fail-closed behavior remains bounded and deterministic
- readiness and alert transitions are visible through local status surfaces
- recovery returns the node to exact-version ready state without manual
  in-memory repair
