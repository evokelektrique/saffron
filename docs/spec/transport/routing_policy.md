# Saffron Routing Policy

## 1. Purpose

This document fixes the recommended routing and anonymity policy.

It defines the baseline security objective, route shape, and role-knowledge boundaries for the recommended architecture.

## 2. Baseline Security Objective

The baseline objective is:

```text
no ordinary single gateway should know both the real client identity and the final public destination
```

This is a bounded architectural objective, not a claim of perfect anonymity.

## 3. Role Knowledge Model

### Owner

The owner gateway may know:

- client-facing session identity
- client-facing timing and volume

The owner gateway SHOULD NOT be the exit for ordinary sessions.

The owner gateway SHOULD know only the minimum route information needed to establish and maintain the chosen mesh path.

### Forwarder

A forwarder SHOULD know only:

- previous hop
- next hop
- bounded route context

Forwarders SHOULD NOT learn:

- client authorization identity
- final public destination
- full end-to-end route graph

### Exit

The exit gateway may know:

- final public destination
- exit-side timing and volume

The exit SHOULD NOT know the client-facing authenticated identity under ordinary operation.

The exit SHOULD know only the route context required to receive mesh chunks and emit public traffic.

## 4. Routing Objective

Routing SHOULD optimize jointly for:

- path health
- bounded latency
- capacity
- owner/exit separation
- diversity of trust and path

Routing SHOULD also consider:

- route stability
- congestion avoidance
- failure-domain separation

Routing MUST NOT optimize purely for lowest latency if that collapses anonymity separation.

## 5. Baseline Path Policy

The baseline path shape is:

- one owner
- one forwarder
- one exit

Fallback:

- owner
- exit

Advanced longer paths are optional and not the default.

Longer routes MAY improve separation goals but increase:

- latency
- failure surface
- queue pressure
- reassembly delay

## 6. Exit Stability

The exit SHOULD remain stable for the session unless:

- route failure occurs
- exit health drops below threshold
- policy forces a change

This avoids excessive flapping.

Exit rotation SHOULD be conservative once a session is stable.

## 7. Owner And Exit Separation

Default rule:

```text
owner != exit
```

An implementation SHOULD break this rule only for fallback or constrained deployment modes.

## 8. Route Change Policy

Mid-session route change SHOULD be allowed only when:

- the current forwarder path becomes unhealthy
- the exit becomes unavailable or policy-ineligible
- the anonymity objective would otherwise collapse under current placement

Route change SHOULD attempt to preserve:

- owner continuity
- session recovery compatibility
- bounded in-flight loss

The baseline implementation uses this route preference order:

1. healthy owner, healthy forwarder, healthy exit
2. healthy owner, healthy exit
3. degraded owner, healthy exit only when fallback policy allows

## 9. Baseline Route Scoring

The baseline route score SHOULD be computed from:

- owner health
- forwarder health
- exit health
- route latency class
- queue pressure class
- owner/exit separation
- failure-domain diversity

The baseline score SHOULD penalize:

- owner equals exit
- repeated use of the same failure domain
- unstable exits
- overloaded forwarders

An implementation MAY tune weights, but MUST preserve:

- strong preference for `owner != exit`
- stability preference once a session is active
- bounded route length by default

## 10. Failure-Domain Guidance

The owner, forwarder, and exit SHOULD be selected so that ordinary routes avoid avoidable concentration in:

- one operator
- one network domain
- one failure domain

This guidance is qualitative at this stage and the exact scoring model remains deferred.

## 11. Deferred Items

Not frozen here:

- exact trust-domain diversity scoring
- exact route-change thresholds
