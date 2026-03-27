# Testing And Simulation

## Test Stages

The server test surface is split into explicit stages:

```bash
mix test.unit
mix test.vectors
mix test.integration
mix test.sim
mix test.load
mix test.chaos
mix test.acceptance
mix saffron.vectors.verify
mix verify
```

Stage meaning:

- `test.unit`: pure helpers, config loading, metrics definitions, adapters, and
  schedulers
- `test.vectors`: fixture-backed conformance against the root
  `docs/testing/vectors/*.yaml` files
- `test.integration`: owner, mesh, and exit behavior over the live OTP runtime
- `test.sim`: deterministic simulation regression subset
- `test.load`: bounded production smoke checks over the live OTP runtime
- `test.chaos`: CI-safe disaster and recovery drills plus disaster-catalog checks
- `test.acceptance`: runs both acceptance stages
- `verify`: formatting, docs generation, and all staged tests in order

## Vector Conformance

The conformance harness reads the root YAML fixtures directly and keeps bootstrap
coverage test-only. The vector layer is unified by `@moduletag :vector` and is
currently split across the semantic conformance tests and the exact-bytes
crypto/vector tests; `mix saffron.vectors.verify` runs both together. The
current vector inventory exercised by the server is:

- `BV-001`
- `BV-002`
- `AV-001`
- `AV-101`
- `WV-001`
- `WV-101`
- `MV-001`
- `MV-101`

Run just the vector layer with:

```bash
mix saffron.vectors.verify
```

If new root vectors are added, wire them into the existing vector-tagged test
surface rather than creating a separate parallel conformance harness.

## Simulation

Run one deterministic scenario:

```bash
mix saffron.sim --scenario healthy_owner_exit --profile p_steady --seed 11 --trace true
```

Run every built-in scenario/profile combination and write artifacts:

```bash
mix saffron.sim --scenario all --profile all --seed 1 --output tmp/sim --trace true
```

The simulator writes:

- `summary.json`
- `metrics.ndjson`
- `trace.ndjson` when enabled
- `index.json`

## API Docs

Build local API docs with:

```bash
mix docs
```

The generated docs are build-only and are not committed. They are intended for
developer navigation of the current implementation.

## Disaster Catalog

The production disaster drill catalog is versioned in
`docs/disaster-catalog.md`.

Use `mix test.chaos` for the CI-safe automated subset. Operator-run drills are
listed in the same catalog and remain manual because they require restart,
fronting, or wall-clock intervention that is intentionally outside the normal
test environment.
