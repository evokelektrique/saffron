# Saffron Server

This directory contains the server-side Elixir OTP application for Saffron.

It implements:

- owner gateway DNS ingress
- authenticated session establishment and owner-side session authority
- internal mesh routing with forwarder and owner-exit fallback paths
- signed bootstrap policy enforcement for gateway/profile/carrier trust
- explicit bootstrap runtime state, local revocation handling, bounded staging,
  activation, reload, and stale-policy handling
- bounded gateway candidate selection and local health tracking
- bounded HTTP exit egress
- deterministic simulation
- conformance, integration, and simulation tests

It does not implement:

- the client
- client-side bootstrap store lifecycle beyond signed URI/file bootstrap inputs
- public-facing circumvention operations

## Architecture

The implementation is split by responsibility rather than by framework layer.

- `SaffronServer.Gateway`
  Owner-side DNS ingress, pending auth, active session ownership, replay
  rejection, reassembly, downlink queueing, and response scheduling.
- `SaffronServer.Mesh`
  Owner-selected route management, peer transport, forwarder-local state,
  reverse-path delivery, and fallback handling.
- `SaffronServer.Exit`
  Bounded HTTP request parsing, outbound `Req` execution, binding lifecycle, and
  raw HTTP response serialization back into reverse mesh chunks.
- `SaffronServer.Core`
  Shared protocol types, codecs, crypto helpers, replay/reassembly helpers, and
  the pure gateway state machine.
- `SaffronServer.Sim`
  Deterministic internal simulation harness used by `mix saffron.sim` and
  regression tests.
- `SaffronServer.Config`, `SaffronServer.Cluster`, `SaffronServer.Metrics`,
  `SaffronServer.SystemTables`
  Runtime config loading, optional clustering, metrics definitions/store, and
  shared ETS ownership.

Core ownership rule:

```text
the owner gateway is the only authority for client-facing session state
```

Forwarders never become session owners. Exits own bounded egress bindings, not
authentication or route selection.

## Topologies

Recommended baseline path:

```text
owner -> forwarder -> exit
```

Supported fallback path:

```text
owner -> exit
```

## Runtime Postures

Runtime shape and runtime posture are separate.

Postures:

- `:prototype`
  Explicitly selected only for tests, fixtures, and isolated local examples.
  Synthetic bootstrap, loopback listeners, port `0`, checked-in seed hex, and
  simulation-by-default are allowed here.
- `:production`
  The default runtime contract. Boot fails closed unless the operator provides
  explicit bootstrap input, explicit listener ownership, explicit fronting
  metadata, explicit topology, and production secret sources. Loopback listener
  and peer endpoints are rejected.

Production uses an explicit fronting contract rather than in-app privileged DNS
binding. The server still runs only its bounded UDP DNS listener internally,
and the operator declares the public DNS surface through gateway fronting
config.

Gateway ingress now also has an explicit internal adapter boundary for carrier
decode/encode, listener integration, and fronting metadata. The only supported
adapter remains the current bounded DNS-over-UDP QNAME/TXT path; this is a
maintainability refactor, not an ingress or protocol expansion.

## Runtime Shapes

The runtime surface is organized like this:

| Shape | Role / topology | What it is for |
|---|---|---|
| Base config | production-first owner runtime | fail-closed production startup contract |
| Prototype single-node overlay | one `owner_exit` node with fixed loopback ports | isolated local testing |
| Prototype mesh overlays | separate `owner`, `forwarder`, and `exit` loopback nodes | explicit multi-node prototype testing |

## Commands

Boot the production base runtime:

```bash
mix run --no-halt
```

Boot the prototype single-node `owner_exit` overlay:

```bash
mix run --config examples/config/prototype_single_node.exs --no-halt
```

Boot the explicit three-node prototype mesh overlays in separate shells:

```bash
mix run --config examples/config/prototype_mesh/owner.exs --no-halt
mix run --config examples/config/prototype_mesh/forwarder.exs --no-halt
mix run --config examples/config/prototype_mesh/exit.exs --no-halt
```

Use the staged test and verification commands:

```bash
mix test.unit
mix test.vectors
mix test.integration
mix test.sim
mix saffron.vectors.verify
mix verify
```

Run the simulation harness:

```bash
mix saffron.sim --scenario healthy_owner_exit --profile p_steady --seed 11 --trace true
```

Build local API docs:

```bash
mix docs
```

## Config Model

Static config lives in `config/config.exs`. Environment-specific overrides live
in `config/dev.exs`, `config/test.exs`, and `config/runtime.exs`.

For deployment packaging, the repo now also ships an operator-facing YAML
format and a bundled release CLI:

- `deploy/yaml/production-three-role.example.yml`
- `bin/saffron-operator secret init`
- `bin/saffron-operator bootstrap generate`
- `bin/saffron-operator bootstrap uri`
- `bin/saffron-operator config render`
- `bin/saffron-operator fronting contract`
- `bin/saffron-operator fronting validate`
- `bin/saffron-operator setup init`

That YAML path is additive. The runtime still boots from the native Elixir
config plus env overrides; the operator CLI simply renders those deployment
artifacts in a more portable format.

For the quickest host-side bootstrap, `bin/saffron-operator setup init` now
walks the operator through a production-shaped gateway setup, writes the
deployment YAML scaffold, generates secrets, writes the bootstrap JSON, and
renders the per-role env files. It defaults to a host-style layout and can
optionally seed bootstrap trust from an existing `saffron://...` URI.

Bootstrap handling on the server is intentionally narrow:

- the server enforces one active local or operator-supplied bootstrap policy
- it keeps a bounded local candidate set for operator-driven replacement
- it uses that policy to bind gateway, service, issuer, carrier, and profile trust
- it exposes bounded runtime lifecycle semantics for that active bootstrap:
  `active`, `stale`, `revoked`, and operator-driven replacement
- it does not implement client bootstrap distribution, import UX, or a broader
  client-style bootstrap store lifecycle

Runtime env overrides now cover posture, listener bindings, fronting metadata,
topology inputs, and secret-source descriptors, including:

- `SAFFRON_SERVER_POSTURE`
- `SAFFRON_SERVER_PROFILE`
- `SAFFRON_SERVER_NODE_ROLE`
- `SAFFRON_SERVER_NODE_NAME`
- `SAFFRON_SERVER_SERVICE_ID`
- `SAFFRON_SERVER_BOOTSTRAP_URI`
- `SAFFRON_SERVER_BOOTSTRAP_PATH`
- `SAFFRON_SERVER_STRICT_BOOTSTRAP`
- `SAFFRON_SERVER_CLUSTER_ENABLED`
- `SAFFRON_SERVER_CLUSTER_TOPOLOGIES_JSON`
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
- `SAFFRON_SERVER_EXIT_ALLOWED_HOST_SUFFIXES_JSON`
- `SAFFRON_SERVER_EXIT_ALLOWED_PORTS_JSON`
- `SAFFRON_SERVER_EXIT_ALLOWED_SCHEMES_JSON`
- `SAFFRON_SERVER_EXIT_ALLOW_LITERAL_IPS`
- `SAFFRON_SERVER_EXIT_DENIED_CIDRS_JSON`
- `SAFFRON_SERVER_SIMULATION_ENABLED`

`strict_bootstrap` still exists for stricter server-side trust posture. In
`prototype`, the server may synthesize a local bootstrap record when no
explicit bootstrap input is provided. In `production`, boot fails unless the
operator supplies explicit bootstrap input, explicit listener ownership, and
gateway trust material through env or file sources.

The server also exposes bounded local bootstrap control through the Elixir API:

- `SaffronServer.bootstrap_uri/0`
- `SaffronServer.bootstrap_status/0`
- `SaffronServer.stage_bootstrap/1`
- `SaffronServer.activate_bootstrap/1`
- `SaffronServer.reload_bootstrap/1`
- `SaffronServer.revoke_bootstrap/1`
- `SaffronServer.revoke_authorization_handle/2`

Those lifecycle APIs remain available only in `prototype`. In `production`, the
runtime stays in explicit-bootstrap mode and rejects local staging,
activation, reload, and revocation APIs until durable operator state exists.
Use `SaffronServer.runtime_status/0` and `SaffronServer.bootstrap_status/0` to
inspect posture, listener contracts, bootstrap state, and the active
`saffron://...` client bootstrap URI.

At startup the runtime now emits one bounded operator log entry containing the
active bootstrap URI, current ingress adapter identity, and current DNS
listener contract, then later emits
coarse DNS ingress summary logs when traffic or health changes. These logs stay
redacted: no raw payloads, client addresses, session identifiers, or secrets
are printed.

Transport and egress boundaries remain narrow:

- DNS ingress is the only implemented owner-side ingress family
- bounded one-shot HTTP remains the only implemented exit family
- broader ingress and broader egress stay deferred until the root docs require
  them for the current production baseline

Production mesh trust is now explicit:

- every mesh peer must be operator-enrolled
- each peer record carries `admission`, `topology_generation`, and one or two
  `accepted_identity_keys`
- the authenticated channel binds before route or control traffic is trusted
- rotation and peer removal are restart-based operator workflows in the current
  baseline

Use config overlays for mesh peers, ports, seeds, and subsystem settings.

Example configs are included here:

- `examples/config/prototype_single_node.exs`
- `examples/config/prototype_mesh/owner.exs`
- `examples/config/prototype_mesh/forwarder.exs`
- `examples/config/prototype_mesh/exit.exs`

Deployment examples are included here:

- `scripts/setup_gateway.sh`
- `scripts/docker_compose_up.sh`
- `deploy/yaml/production-three-role.example.yml`
- `deploy/env/*.env.example`
- `deploy/docker-compose.production.yml`
- `deploy/systemd/saffron-server.service.example`

The deployment walkthrough for the release CLI, YAML workflow, host install,
and Docker Compose topology is in `docs/deployment-tutorial.md`.
- `examples/config/production_fronted_template.exs`

Deployment assets are now included here:

- `docs/deployment-tutorial.md`
- `Dockerfile`
- `deploy/docker-compose.production.yml`
- `deploy/env/*.env.example`
- `deploy/systemd/saffron-server.service.example`
- `scripts/install_release.sh`

The single-node overlay switches the node role to `owner_exit`, enables the
exit, and binds fixed loopback ports. The prototype mesh overlays keep the owner,
forwarder, and exit roles separate on three loopback nodes with explicit static
peer lists.

The single-node `owner_exit` overlay is a bounded prototype shortcut for local
testing. The recommended transport baseline remains `owner -> forwarder ->
exit`, with `owner -> exit` reserved for explicit fallback or constrained
prototype cases.

The production templates are operator-edited starting points for fronted DNS
deployments. They require real bootstrap paths, real env/file secret sources,
and explicit network addresses before use.

## Code Navigation

If you are starting implementation work, read in this order:

1. `README.md`
2. `lib/saffron_server/bootstrap.ex`
3. `lib/saffron_server/gateway/coordinator.ex`
4. `lib/saffron_server/mesh/coordinator.ex`
5. `lib/saffron_server/exit/coordinator.ex`
6. `lib/saffron_server/core/authentication.ex`
7. `lib/saffron_server/core/envelope.ex`
8. `lib/saffron_server/core/mesh_chunk.ex`

For developer operations:

- `docs/local-runbook.md`
- `docs/testing-and-sim.md`
- `docs/config-examples.md`

## Spec Mapping

This server stays aligned to the root docs in `../docs/`, especially:

- `../docs/spec/bootstrap/bootstrap_schema.md`
- `../docs/spec/core/authentication.md`
- `../docs/spec/core/wire_format.md`
- `../docs/spec/transport/dns_ingress_model.md`
- `../docs/spec/transport/mesh_transport_model.md`
- `../docs/spec/transport/routing_policy.md`
- `../docs/testing/conformance_vector_plan.md`

The implementation target is the bounded production runtime documented in this
repo, with prototype mode retained only for tests and isolated local examples.

## Safety Boundary

This repository still contains prototype fixtures and simulation support for
verification, but the runtime contract and backlog are now organized around the
production target. It is not documented or supported as a public deployment
recipe, a turnkey service, or an operational evasion system.
