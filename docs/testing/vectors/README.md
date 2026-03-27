# Saffron Vector Set

This directory contains the first concrete conformance fixtures for Saffron.

These files are phase-1 vectors:

- fixed semantic fixtures
- fixed field values
- fixed expected parse and state outcomes
- exact header-level encodings where the current baseline already freezes them

These vectors are intended to let implementations agree on:

- bootstrap-data handling
- authenticated-establishment state behavior
- client-facing envelope parsing
- mesh-route behavior

They do not yet form a full cryptographic ciphertext corpus.
That later corpus can be added on top of these fixtures once the project wants byte-for-byte encrypted transcript interoperability tests.

Initial vectors included here:

- `BV-001.yaml`: valid canonical bootstrap data
- `BV-002.yaml`: invalid bootstrap data
- `AV-001.yaml`: authenticated establishment success trace
- `WV-001.yaml`: client-facing data-envelope parse fixture
- `MV-001.yaml`: mesh-chunk forward fixture

Byte-level cryptographic fixtures:

- `AV-101.yaml`: authenticated establishment with exact encoded messages and derived secrets
- `WV-101.yaml`: encrypted client-facing data envelope
- `MV-101.yaml`: encrypted mesh chunk
