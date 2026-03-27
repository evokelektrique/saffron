Place the active signed bootstrap JSON for deployment here as:

```text
bootstrap.json
```

The Docker compose example mounts that file into every role container at:

```text
/etc/saffron/bootstrap.json
```

This file is operator-supplied and intentionally not checked in.

The bundled operator CLI can generate it from a deployment YAML file and issuer
seed:

```bash
bin/saffron-operator bootstrap generate \
  --config deploy/yaml/production-three-role.example.yml \
  --secrets-dir deploy/generated/secrets \
  --out deploy/bootstrap/bootstrap.json
```
