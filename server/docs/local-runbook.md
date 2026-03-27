# Local Runbook

## Purpose

This runbook describes the current runtime contract. Production is the default
target posture. Prototype mode exists only for tests and isolated local
examples.

## Runtime Postures

The runtime exposes two postures:

- `prototype`
  Convenience defaults are allowed. Synthetic bootstrap, loopback listeners,
  port `0`, checked-in seed hex, and simulation-by-default are all valid.
- `production`
  Boot fails closed unless the operator supplies explicit bootstrap input,
  explicit gateway and mesh listener ports, explicit DNS fronting metadata, and
  production key material from env or file sources.
  Loopback listener or peer endpoints are rejected.

Production still runs only the internal UDP DNS listener. The public DNS
surface is represented as a fronting contract:

- `fronting_mode: :dns_fronted`
- explicit public UDP port
- `fronting_tcp_capable?: true`

Internally, the owner gateway now represents ingress transport and fronting
through an explicit adapter boundary. The current and only adapter remains the
bounded DNS-over-UDP QNAME/TXT path.

## Production Boot

Start the base production runtime with the checked-in default config and
operator-supplied env:

```bash
mix run --no-halt
```

The base config is production-first and fail-closed. It requires explicit
bootstrap input, explicit listener ports, explicit DNS fronting metadata, and
explicit secret sources. The runtime tracks the active bootstrap state and will
stop new establishment once the bootstrap becomes stale.

The current ingress contract is still UDP-only. Production therefore depends on
an explicit TCP-capable DNS fronting layer in front of the in-app listener.

## Prototype Single-Node `owner_exit` Overlay

Use the explicit single-node example config when you want one process tree with
fixed loopback ports and the exit enabled:

```bash
mix run --config examples/config/prototype_single_node.exs --no-halt
```

This overlay changes the node role to `owner_exit`, keeps gateway, mesh, exit,
and simulation enabled, and is meant for predictable one-process prototype
testing.

Treat this as a prototype shortcut, not the recommended transport baseline. The
baseline route model remains `owner -> forwarder -> exit`, and `owner -> exit`
is the bounded fallback or constrained-prototype shape.

## Prototype Multi-Node Boot

The bounded prototype mesh examples use three loopback nodes:

- owner on mesh port `41001` and DNS port `53001`
- forwarder on mesh port `41002`
- exit on mesh port `41003`

This three-node split is the explicit prototype form of the recommended route
shape used by the transport docs.

Start them in separate shells:

```bash
mix run --config examples/config/prototype_mesh/owner.exs --no-halt
mix run --config examples/config/prototype_mesh/forwarder.exs --no-halt
mix run --config examples/config/prototype_mesh/exit.exs --no-halt
```

These examples keep clustering disabled and rely on explicit static peer lists,
which matches the current mesh implementation. The owner remains an `owner`
node, the forwarder remains forward-only, and the exit remains the bounded HTTP
egress node.

## Environment Overrides

The runtime env surface now covers posture, identity, listener ownership,
topology, and secret-source inputs.

Common inputs:

- `SAFFRON_SERVER_POSTURE`
- `SAFFRON_SERVER_PROFILE`
- `SAFFRON_SERVER_NODE_ROLE`
- `SAFFRON_SERVER_NODE_NAME`
- `SAFFRON_SERVER_SERVICE_ID`
- `SAFFRON_SERVER_BOOTSTRAP_PATH`
- `SAFFRON_SERVER_STRICT_BOOTSTRAP`
- `SAFFRON_SERVER_CLUSTER_ENABLED`
- `SAFFRON_SERVER_CLUSTER_TOPOLOGIES_JSON`
- `SAFFRON_SERVER_OPERATOR_STATE_ENABLED`
- `SAFFRON_SERVER_OPERATOR_STATE_DIR`
- `SAFFRON_SERVER_OPERATOR_STATE_SNAPSHOT_FILE`
- `SAFFRON_SERVER_OPERATOR_STATE_EVENTS_FILE`
- `SAFFRON_SERVER_OPERATOR_STATE_MAX_EVENTS`
- `SAFFRON_SERVER_GATEWAY_BIND_IP`
- `SAFFRON_SERVER_GATEWAY_PORT`
- `SAFFRON_SERVER_GATEWAY_ZONE`
- `SAFFRON_SERVER_GATEWAY_ID`
- `SAFFRON_SERVER_GATEWAY_KEY_ID`
- `SAFFRON_SERVER_GATEWAY_FRONTING_MODE`
- `SAFFRON_SERVER_GATEWAY_FRONTING_PUBLIC_UDP_PORT`
- `SAFFRON_SERVER_GATEWAY_FRONTING_TCP_CAPABLE`
- `SAFFRON_SERVER_GATEWAY_SEED_SOURCE`
- `SAFFRON_SERVER_ISSUER_SCOPE`
- `SAFFRON_SERVER_ISSUER_KEY_ID`
- `SAFFRON_SERVER_ISSUER_PUBLIC_KEY_HEX`
- `SAFFRON_SERVER_ISSUER_SEED_SOURCE`
- `SAFFRON_SERVER_MESH_LISTEN_IP`
- `SAFFRON_SERVER_MESH_LISTEN_PORT`
- `SAFFRON_SERVER_MESH_IDENTITY_KEY_SOURCE`
- `SAFFRON_SERVER_MESH_IDENTITY_KEY_ID`
- `SAFFRON_SERVER_MESH_IDENTITY_GENERATION`
- `SAFFRON_SERVER_MESH_TOPOLOGY_GENERATION`
- `SAFFRON_SERVER_MESH_PEERS_JSON`
- `SAFFRON_SERVER_METRICS_ENABLED`
- `SAFFRON_SERVER_METRICS_SNAPSHOT_ENABLED`
- `SAFFRON_SERVER_METRICS_SNAPSHOT_PATH`
- `SAFFRON_SERVER_METRICS_SNAPSHOT_INTERVAL_MS`
- `SAFFRON_SERVER_SIMULATION_ENABLED`

Example:

```bash
SAFFRON_SERVER_PROFILE=p_scarce mix run --no-halt
```

Strict bootstrap example:

```bash
SAFFRON_SERVER_STRICT_BOOTSTRAP=true \
SAFFRON_SERVER_BOOTSTRAP_PATH=/path/to/bootstrap.json \
mix run --no-halt
```

Production example:

```bash
SAFFRON_SERVER_POSTURE=production \
SAFFRON_SERVER_BOOTSTRAP_PATH=/etc/saffron/bootstrap.json \
SAFFRON_SERVER_GATEWAY_PORT=5300 \
SAFFRON_SERVER_GATEWAY_ZONE=production.example.test \
SAFFRON_SERVER_GATEWAY_FRONTING_MODE=dns_fronted \
SAFFRON_SERVER_GATEWAY_FRONTING_PUBLIC_UDP_PORT=53 \
SAFFRON_SERVER_GATEWAY_FRONTING_TCP_CAPABLE=true \
SAFFRON_SERVER_GATEWAY_SEED_SOURCE=env:SAFFRON_GATEWAY_SEED \
SAFFRON_SERVER_ISSUER_PUBLIC_KEY_HEX=... \
SAFFRON_SERVER_MESH_LISTEN_PORT=41010 \
SAFFRON_SERVER_SIMULATION_ENABLED=false \
mix run --no-halt
```

## Bootstrap Lifecycle Operations

The current server supports one active bootstrap policy plus a bounded local
candidate set with these active lifecycle states:

- `active`
- `stale`
- `revoked`

Operator-driven bootstrap control is available through the local Elixir API:

```elixir
SaffronServer.bootstrap_uri()
SaffronServer.bootstrap_status()
SaffronServer.stage_bootstrap(path: "/path/to/bootstrap-next.json")
SaffronServer.activate_bootstrap("bootstrap-next-record-id")
SaffronServer.reload_bootstrap(path: "/path/to/bootstrap.json")
SaffronServer.revoke_bootstrap(record_id: "bootstrap-next-record-id")
SaffronServer.revoke_authorization_handle("rev-0001")
```

`stage_bootstrap/1` validates and stores a candidate without activation.
`activate_bootstrap/1` promotes a staged candidate explicitly.
`reload_bootstrap/1` remains the one-step compatibility wrapper.

These local lifecycle APIs are always available in `prototype`. In
`production`, they are available only when the durable operator-state store
loads successfully. Bootstrap candidates, revocations, and last-decision state
are persisted to the local operator-state snapshot, and operator actions are
recorded in the bounded local event journal.

If replacement narrows policy, if the active bootstrap becomes stale, or if a
bootstrap or authorization handle is revoked, new establishment is blocked as
required and affected existing sessions are marked non-renewable.

The current runtime can emit the active bootstrap as a `saffron://...` import
URI for operator sharing, and it also accepts bootstrap `uri:` input anywhere
the local APIs or config loader accept `path:`, `record:`, or `canonical_json:`
input. This remains server-local and operator-driven; it does not implement a
broader client-side bootstrap store lifecycle or client import UX beyond the
signed URI/file formats.

Use config files for ports, peer lists, node identity, and service-specific
options. The runtime loader now accepts peer and topology JSON through env
overrides, but large mesh and cluster layouts are still easier to manage in
config files.

For production mesh operation, each peer record is an enrollment record rather
than a casual endpoint:

- `admission` controls whether the peer may bind or reconnect
- `topology_generation` must match the local active topology generation
- `accepted_identity_keys` contains one steady-state remote key or a bounded
  two-key overlap during restart-based rotation

Use `SaffronServer.runtime_status/0` and `SaffronServer.Mesh.Coordinator.status/0`
to confirm active topology generation, local identity key metadata, and the
bound or rejected state of each peer.

Use `SaffronServer.health_status/0` for the local production health surface.
It reports:

- `liveness`
- `readiness`
- bounded `alert_classes`
- current SLO rollups
- exact compatibility policy metadata

Acceptance stages:

```bash
mix test.load
mix test.chaos
mix test.acceptance
```

Ingress and egress scope remain intentionally narrow in the current server
baseline:

- DNS is the only implemented ingress family
- bounded HTTP is the only implemented exit family

Current DNS carrier limits for the prototype adapter:

- request payload bytes are lowercase Base32hex in QNAME labels with no padding
- the default per-label width is `48` octets
- the default direct decoded payload limit is `1024` bytes
- fragmented requests use `frag.<carrier-id-hex>.<index-hex>.<total-hex>...`
- the gateway reassembles at most `16` fragments for one carrier message
- response payload bytes are returned in one TXT answer split into strings of at
  most `255` bytes with default TTL `5`
- the current ingress contract is UDP-only; there is no baseline TCP retry or
  truncation path
- wrong-zone, wrong-type/class, malformed, or oversized parseable requests
  return empty answers; undecodable DNS packets are dropped silently

## Metrics And Runtime State

The in-memory metrics store is available whenever metrics are enabled. The
current server now attaches telemetry handlers, keeps bounded in-process
aggregates, and writes a redacted local metrics snapshot file when metrics
snapshot export is enabled.

Production observability files are local-node only:

- `operator_state.json`
- `operator_events.jsonl`
- `metrics_snapshot.json`

These files omit raw payloads, raw request bytes, full destination URLs or
hostnames, session references, route identifiers, and secret material.

The runtime keeps bounded shared indexes in ETS:

- session index
- route index
- pending auth index

These are owned by the application and are reset on restart. They are not part
of the durable operator-state contract.

Operator-facing status entrypoints:

- `SaffronServer.bootstrap_uri/0`
- `SaffronServer.runtime_status/0`
- `SaffronServer.bootstrap_status/0`

These surface the active posture, readiness state, the in-app listener bind,
the declared fronting contract, the durable operator-state store status, the
current operator-state mode, and the active client bootstrap URI.

The runtime also writes bounded operator logs:

- one startup line with the active bootstrap URI and DNS listener contract
- later DNS ingress summary lines when request counters or health state change

Use `SaffronServer.OperatorReporter.report_now/0` if you want an immediate
redacted ingress summary on demand from a local shell.

## Safety Boundary

This runbook documents the current bounded server runtime. It does not provide
public deployment steps, external exposure guidance, or operational evasion
advice.
