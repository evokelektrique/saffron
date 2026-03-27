# Scripts

## `verify_vectors.py`

Runs the first executable Saffron vector checks against the fixtures in [`../vectors/`](../vectors/).

Usage:

```bash
python3 docs/scripts/verify_vectors.py
```

Current coverage:

- `BV-001`
- `BV-002`
- `AV-101`
- `WV-101`
- `MV-101`

This verifier currently checks:

- bootstrap-data semantic validity expectations
- deterministic authorization-object signing
- authenticated-establishment byte fixtures
- derived key material
- AES-GCM client-facing envelope bytes
- AES-GCM mesh-chunk bytes
