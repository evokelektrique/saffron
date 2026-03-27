# Deployment Tutorial

This is the current bounded deployment path for the Saffron server.

It uses:

- a production Elixir release
- the bundled `bin/saffron-operator` CLI
- an optional interactive setup wizard for the host install path
- one operator-edited YAML deployment file
- generated secret files, bootstrap JSON, and per-role env files
- either host installs or the provided Docker Compose topology

It does not include:

- the client
- provider-specific DNS APIs
- secret-manager integrations
- Kubernetes or broader orchestration

## 1. Production Shape

The production runtime is strict:

- `owner_exit` is rejected
- the owner must have an admitted forwarder and an admitted exit
- exit policy must declare allowed host suffixes
- listener and mesh peer addresses must be non-loopback

So the minimum production-shaped topology is:

```text
owner -> forwarder -> exit
```

## 2. Build The Release

From `server/`:

```bash
MIX_ENV=prod mix release
```

That produces:

- `_build/prod/rel/saffron_server/bin/saffron_server`
- `_build/prod/rel/saffron_server/bin/saffron-operator`

If you want a host-style install tree instead:

```bash
./scripts/install_release.sh /opt/saffron
```

The installed release includes the same `bin/saffron-operator` CLI and copies
the YAML, env, and systemd examples into `/opt/saffron/deploy/`.

For the quickest repo-local path, use the wrapper script:

```bash
./scripts/setup_gateway.sh
```

That script builds the production release if needed and then runs the
interactive operator wizard for you.

For the one-command Docker path, use:

```bash
./scripts/docker_compose_up.sh
```

That script runs the docker-profile setup flow into `deploy/`, starts the
Compose topology, waits for the owner startup log, and prints the emitted
`saffron://...` client import URI.

## 3. Edit The Deployment YAML

Start from:

- [deploy/yaml/production-three-role.example.yml](../deploy/yaml/production-three-role.example.yml)

Edit at least these fields:

- `service.service_id`
- `bootstrap.issuer_id`
- `bootstrap.issuer_key_id`
- `bootstrap.subject_id`
- `bootstrap.record_id`
- `gateway.gateway_id`
- `gateway.gateway_key_id`
- `gateway.zone`
- `gateway.fronting_*`
- each role `node_name`, `listen_ip`, `listen_port`, and `identity_key_id`
- the exit allowlist

For Docker Compose, the provided example already uses the fixed internal role
IPs from `deploy/docker-compose.production.yml`.

If you want the quickest host-side scaffold instead of editing YAML by hand,
run:

```bash
_build/prod/rel/saffron_server/bin/saffron-operator setup init --out-dir deploy
```

That interactive flow defaults to a host-style setup, writes `deploy/config/deployment.yml`,
generates secrets and bootstrap artifacts, and renders `deploy/env/*.env`. It
also accepts `--bootstrap-uri saffron://...` if you want to seed the setup
from an existing bootstrap object. The bootstrap URI only carries bootstrap
trust/policy fields, so the wizard still asks for local fronting and address
details such as zone, bind IP, and role mesh IPs.

## 4. Generate Secrets

Using the built release:

```bash
_build/prod/rel/saffron_server/bin/saffron-operator secret init \
  --config deploy/yaml/production-three-role.example.yml \
  --out-dir deploy/generated
```

That writes:

- `deploy/generated/secrets/gateway_seed.hex`
- `deploy/generated/secrets/issuer_seed.hex`
- `deploy/generated/secrets/owner_mesh_identity.hex`
- `deploy/generated/secrets/forwarder_mesh_identity.hex`
- `deploy/generated/secrets/exit_mesh_identity.hex`
- `deploy/generated/secret-summary.json`

These files are created with owner-readable permissions and are the source of
truth for bootstrap signing and rendered env files.

## 5. Generate The Signed Bootstrap

```bash
_build/prod/rel/saffron_server/bin/saffron-operator bootstrap generate \
  --config deploy/yaml/production-three-role.example.yml \
  --secrets-dir deploy/generated/secrets \
  --out deploy/bootstrap/bootstrap.json
```

The command emits JSON including:

- `bootstrap_path`
- `bootstrap_uri`
- `record_id`
- `subject_id`
- `issuer_id`

The same CLI can inspect an existing bootstrap file:

```bash
_build/prod/rel/saffron_server/bin/saffron-operator bootstrap uri \
  --path deploy/bootstrap/bootstrap.json
```

The `bootstrap_uri` is the client-facing `saffron://...` import string.

## 6. Render Per-Role Env Files

Render one env file for each role:

```bash
_build/prod/rel/saffron_server/bin/saffron-operator config render \
  --config deploy/yaml/production-three-role.example.yml \
  --role owner \
  --secrets-dir deploy/generated/secrets \
  --out deploy/env/owner.env

_build/prod/rel/saffron_server/bin/saffron-operator config render \
  --config deploy/yaml/production-three-role.example.yml \
  --role forwarder \
  --secrets-dir deploy/generated/secrets \
  --out deploy/env/forwarder.env

_build/prod/rel/saffron_server/bin/saffron-operator config render \
  --config deploy/yaml/production-three-role.example.yml \
  --role exit \
  --secrets-dir deploy/generated/secrets \
  --out deploy/env/exit.env
```

Useful inspection commands:

```bash
_build/prod/rel/saffron_server/bin/saffron-operator config render \
  --config deploy/yaml/production-three-role.example.yml \
  --format summary

_build/prod/rel/saffron_server/bin/saffron-operator fronting contract \
  --config deploy/yaml/production-three-role.example.yml
```

The rendered env files preserve the native `.exs` runtime config path. YAML is
an operator-facing deployment format, not a runtime replacement.

## 7. Host Install Flow

If you used `install_release.sh`, run the same operator commands from the
installed tree:

```bash
/opt/saffron/bin/saffron-operator ...
```

Then point one systemd unit per role at the rendered env file and the shared
bootstrap path. Start from
[deploy/systemd/saffron-server.service.example](../deploy/systemd/saffron-server.service.example)
and change:

- `EnvironmentFile=`
- `WorkingDirectory=`
- `ExecStart=`
- `User=` and `Group=`

## 8. Docker Compose Flow

Generate these files before boot:

- `deploy/bootstrap/bootstrap.json`
- `deploy/env/owner.env`
- `deploy/env/forwarder.env`
- `deploy/env/exit.env`

Then start the topology:

```bash
docker compose -f deploy/docker-compose.production.yml up --build
```

The compose topology creates:

- owner at `172.31.0.11`
- forwarder at `172.31.0.22`
- exit at `172.31.0.33`

The owner publishes UDP `5300` from the internal DNS listener.

## 9. Validate The Fronting Contract

The operator CLI can print the expected ingress contract:

```bash
_build/prod/rel/saffron_server/bin/saffron-operator fronting contract \
  --config deploy/yaml/production-three-role.example.yml
```

It can also run a bounded UDP DNS probe:

```bash
_build/prod/rel/saffron_server/bin/saffron-operator fronting validate \
  --config deploy/yaml/production-three-role.example.yml \
  --host 127.0.0.1
```

Use `--host` whenever `gateway.bind_ip` is wildcard like `0.0.0.0`.

## 10. What You Should See After Boot

Each node emits one bounded startup log line.

On the owner, it includes:

- `client_config_uri=saffron://...`
- `ingress_adapter=SaffronServer.Gateway.DnsAdapter`
- `fronting_mode=...`
- `fronting_public_udp_port=...`
- `dns_bind=...`

Later you should also see bounded ingress summary logs when traffic arrives or
health changes.

Useful runtime checks:

```elixir
SaffronServer.bootstrap_uri()
SaffronServer.bootstrap_status()
SaffronServer.runtime_status()
SaffronServer.health_status()
SaffronServer.OperatorReporter.report_now()
```

The important checks are:

- the bootstrap URI is present
- the listener shows `ingress_adapter`
- the owner listener shows the expected fronting metadata
- the runtime reports `:ready`
