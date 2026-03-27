# Saffron Plan

## Scope

This plan phases the project down into work that is defensible, testable, and suitable for a later paper. It keeps the early stages focused on specification, simulation, and bounded prototypes rather than public deployment.

## Phase 0: Research Baseline

Objective:
Establish a defensible problem statement, threat model, and comparison baseline.

Deliverables:

- threat model for hostile network environments with emphasis on unstable resolver reachability
- comparison matrix covering existing DNS-carried transports and their limitations
- explicit goals, non-goals, and success metrics
- terminology and architecture glossary

Tasks:

1. Normalize the system claim.
  Use "emergency-path transport" rather than "stealth broadband tunnel."
2. Freeze the threat model.
  Include active interference, traffic analysis, selective blocking, resolver variability, and periodic reachability collapse.
3. Freeze non-goals.
  Exclude perfect anonymity, perfect indistinguishability, and immediate mass deployment.
4. Define measurable metrics.
  Include session setup success, time to first useful byte, usable goodput, session half-life, and classifier separability.

Exit criteria:

- one agreed system definition
- one agreed threat model
- one agreed metric set

## Phase 1: Protocol Specification

Objective:
Produce a research-grade specification that is detailed enough for review and simulation.

Deliverables:

- layered architecture
- state machines
- control-plane behavior
- reliability model
- resolver selection policy
- operating mode definitions

Tasks:

1. Define the layers.
  Client agent, carrier adapter, authoritative gateway, exit side.
2. Define the session lifecycle.
  Bootstrap, authentication, active session, degraded session, session recovery, teardown.
3. Define operating modes.
  `scarce`, `steady`, `opportunistic`.
4. Define abstract frame classes.
  Control, data, acknowledgement, keepalive, error, capability.
5. Define abstract control algorithms.
  Resolver scoring, mode switching, pacing, batching, retransmission, backpressure.

Exit criteria:

- internal design review can challenge each component without ambiguity
- the system can be modeled without inventing missing behavior

## Phase 2: Simulation and Measurement Harness

Objective:
Test whether the design is coherent before writing production code.

Deliverables:

- network simulation scenarios
- failure injection scenarios
- classifier evaluation harness
- benchmark workload definitions

Tasks:

1. Build a transport simulator.
  Model loss, delay, resolver churn, throttling, and intermittent outages.
2. Build a workload model.
  Bootstrap traffic, light browsing, small API traffic, short file fetches.
3. Build an observability model.
  Packet size buckets, query cadence, burstiness, session length.
4. Compare carrier classes.
  Simulate DoH-like, DoT-like, and Do53-like conditions at a policy level.

Exit criteria:

- baseline results for all modes
- evidence that the control algorithms converge
- evidence that some configurations are not worth implementing

## Phase 3: Bounded Lab Prototype

Objective:
Implement a non-public prototype for correctness and measurement.

Deliverables:

- client skeleton
- gateway skeleton
- egress stub
- test harness

Implementation boundaries:

- no public release
- no turnkey deployment guide
- no production hardening claims

Suggested modules:

- `client_core`
- `carrier_adapter`
- `gateway_core`
- `relay_stub`
- `metrics`
- `sim_bridge`

Tasks:

1. Implement session state machine.
2. Implement abstract frame codec.
3. Implement reliable message transport.
4. Implement resolver scoring and rotation.
5. Implement structured metrics export.

Exit criteria:

- deterministic integration tests pass
- loss and reordering tests pass
- resumption and failover tests pass

## Phase 4: Adversarial Evaluation

Objective:
Measure safety, visibility, and operational risk.

Deliverables:

- classifier results
- failure mode analysis
- deployment risk memo

Tasks:

1. Evaluate classifier separability.
2. Evaluate behavior under active corruption and blocking.
3. Evaluate whether stealth-oriented tuning destroys usability.
4. Document failure safety.
  The system should fail small and predictably.

Exit criteria:

- explicit go/no-go recommendation for any production deployment rehearsal
- clear limits section for the later paper

## Phase 5: Production Deployment Rehearsal

Objective:
Only if earlier phases justify it, run a controlled production deployment
rehearsal.

Requirements:

- informed operators and bounded participants
- explicit stop conditions
- minimal telemetry
- revocation and shutdown procedures

Exit criteria:

- stable enough for a research paper with real-world evidence
- or shutdown with documented reasons

## Phase 6: Paper

Objective:
Convert the validated work into a defensible paper.

Paper structure:

1. problem statement
2. threat model
3. design goals and non-goals
4. architecture
5. control algorithms
6. evaluation
7. limitations
8. deployment guidance

## Recommended Build Order

1. Finalize `docs/spec.md`
   Reference: `docs/core/spec.md`
2. Create a simulation-focused codebase
3. Only then build an isolated prototype
4. Delay any deployment discussion until after adversarial evaluation

## Decision Gates

- Gate A: Is the claim still realistic after phase 0?
- Gate B: Does the control logic survive simulation?
- Gate C: Does the prototype fail safely?
- Gate D: Does adversarial evaluation justify a production deployment rehearsal?

If any gate fails, narrow scope rather than adding complexity.
