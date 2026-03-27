# Saffron

Saffron is an experimental project focused on a DNS-carried emergency-path
transport for hostile and unstable network environments.

The project combines protocol design, specification work, and a bounded server
implementation. Its scope is intentionally narrow: bootstrap, coordination,
light messaging, and short bursts of proxied access when conventional
transports are degraded or unavailable.

Saffron should not be understood as:

- a stealth guarantee
- a broadband VPN replacement
- a general-purpose anonymity network
- a turnkey public circumvention service

## Repository Layout

- `docs/`
  Protocol documentation, normative specifications, deployment notes, and
  testing material.
- `server/`
  Elixir OTP server implementation, including gateway ingress, mesh routing,
  bounded exit behavior, simulation support, and deployment tooling.
- `client/`
  Reserved for future client implementation work.

## Current State

The server runtime is implemented under `server/`.

Current server capabilities include:

- owner-side DNS ingress
- authenticated session establishment
- internal mesh routing across owner, forwarder, and exit roles
- signed bootstrap policy enforcement
- bounded HTTP exit behavior
- release packaging, operator tooling, and deployment scaffolding

The client is not implemented yet.

## Getting Started

Start with:

- [server/README.md](server/README.md) for the server architecture and runtime model
- [server/docs/deployment-tutorial.md](server/docs/deployment-tutorial.md) for deployment and operator workflows

Convenience entrypoints:

- `server/scripts/setup_gateway.sh` for interactive host-side setup
- `server/scripts/docker_compose_up.sh` for the one-command Docker deployment path

## Status

Saffron is an active experimental engineering project. The server-side system
exists in a bounded, test-backed form; broader productization work, client
implementation, and wider operational packaging remain out of scope for the
current baseline.
