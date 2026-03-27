# Config Examples

The example configs in `examples/config/` are real `Config` files for explicit
prototype overlays and production templates.

The base config in `config/config.exs` is not one of these overlays. It is the
default owner-first runtime shape and keeps the exit disabled.

Available examples:

- `examples/config/prototype_single_node.exs`
- `examples/config/prototype_mesh/owner.exs`
- `examples/config/prototype_mesh/forwarder.exs`
- `examples/config/prototype_mesh/exit.exs`
- `examples/config/production_fronted_template.exs`

## Base Config

The base config is the default production boot shape:

- node role `:owner`
- gateway enabled
- mesh enabled
- exit disabled
- simulation disabled
- explicit production listener defaults that fail closed without operator input

Use it when you want the production runtime contract, not a prototype overlay.

The base config now implies `posture: :production`.

## Single-Node Example

The single-node example is the overlay that switches to `owner_exit`, enables
all main server subsystems, and binds to fixed loopback ports for predictable
local testing.

Use it when you want one process tree that owns client-facing session authority
and also acts as the local exit fallback.

It is a bounded prototype shortcut, not the recommended transport baseline. The
baseline route model keeps owner, forwarder, and exit roles distinct as
`owner -> forwarder -> exit`.

## Prototype Mesh Examples

The prototype mesh examples split the topology into three loopback nodes:

- owner
- forwarder
- exit

This is the explicit prototype rendering of the recommended transport baseline
route shape.

The owner example keeps the node role as `:owner`, enables the DNS ingress,
mesh, exit, and simulation subsystems, and points at the forwarder and exit
peers.

The forwarder example disables the owner gateway and exit subsystems so the node
acts only as a bounded forwarder.

The exit example disables the owner gateway, keeps the exit subsystem active
for bounded HTTP egress, and remains a separate `:exit` node in the topology.

## Production Template

The `production_fronted_template.exs` file is not a convenience overlay. It is
an operator-edited template for the production bootstrap/runtime contract.

It makes the production contract explicit:

- `posture` is set to `:production`
- gateway and mesh listeners use fixed ports
- gateway fronting is declared as `:dns_fronted`
- simulation is disabled
- bootstrap input is explicit
- gateway secret material comes from env or file sources
- mesh identity material comes from env or file sources
- mesh peers declare `admission`, `topology_generation`, and
  `accepted_identity_keys`
- issuer trust comes from an env/file seed source or an explicit public key

The production template also uses non-loopback listener and peer addresses
because production rejects loopback-only topology.

## Applying An Example

Each example is a normal Mix config overlay:

```bash
mix run --config examples/config/prototype_single_node.exs --no-halt
```

or:

```bash
mix run --config examples/config/prototype_mesh/owner.exs --no-halt
```

The prototype examples are intentionally minimal and should be edited only for
local addresses, ports, and seeds in an isolated prototype environment.

The template files must be edited before use. They intentionally contain
documentation-safe placeholder paths, source names, and addresses.

For operator-facing deployment input, the repo also includes:

- `deploy/yaml/production-three-role.example.yml`

That YAML file is not a runtime config replacement. It is consumed by the
bundled `saffron-operator` release CLI to generate secrets, signed bootstrap
JSON, fronting contract reports, and per-role env files for the native runtime.

These examples and templates only cover bounded server runtime shape. They do
not add client bootstrap store lifecycle, public-facing operations, or broader
production orchestration beyond the bounded deployment assets in
`docs/deployment-tutorial.md` and `deploy/`.
