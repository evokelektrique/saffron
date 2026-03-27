# Saffron Carrier Mapping Appendix

## 1. Purpose

This document defines carrier mapping at the conformance level.

It does not define a covert carrier wire image or an evasion recipe. It defines the invariants independent implementations must preserve when they map abstract Saffron messages onto request-response carriers.

## 2. Mapping Principles

Carrier mapping MUST preserve:

- one authenticated session model above the carrier
- request-response asymmetry
- bounded per-exchange payload budget
- explicit failure feedback into path management
- independence of upper-layer sequencing and acknowledgement logic

Carrier mapping MUST NOT:

- bypass transport flow control
- leak unauthenticated positive confirmation through carrier-specific behavior
- assume unlimited payload budget

## 3. Carrier Families

The protocol currently recognizes these abstract carrier families:

- `web-encrypted`
- `dns-encrypted`
- `dns-plain-emergency`

Each family MUST expose the same abstract results to upper layers:

- exchange success
- exchange timeout
- exchange corruption or invalidity
- observed size class
- observed latency class

## 4. Mapping Unit

The mapping unit is one carrier exchange carrying authenticated protocol
content subject to budget and policy.

The current baseline carries exactly one authenticated protocol envelope per
carrier exchange.

A later carrier profile MAY define a protected batching container. Until such a
container is defined with exact encoding and parsing rules, a carrier exchange
MUST NOT imply an ad hoc multi-message or aggregate format.

Under the current baseline, a carrier exchange contains exactly one of:

- one control-only envelope
- one data-bearing envelope
- one acknowledgement-only envelope
- one keepalive-oriented envelope

A carrier exchange MUST NOT violate the selected path budget class.

## 5. Downlink Opportunity Model

Because delivery is response-coupled, carrier mapping MUST model downlink opportunity explicitly.

Required behavior:

- the client creates response opportunities through carrier requests
- the gateway chooses what queued authenticated content to return within the current budget
- control content MUST be eligible for return ahead of background content

## 6. Carrier Feedback Contract

Each carrier adapter MUST return feedback to the path manager including:

- attempt timestamp
- completion or failure class
- size class used
- useful bytes delivered if measurable
- timeout or corruption hint

This contract is what lets upper layers remain carrier-independent.

## 7. Budget Interaction

Carrier mapping MUST consume the path budget model from [transport_budget.md](transport_budget.md).

Rules:

- the carrier adapter MUST not exceed the current budget class
- the carrier adapter SHOULD leave policy reserve for uncertainty
- the carrier adapter MUST trigger downgrade signals on repeated size-related failure

## 8. Control and Data Packing

Packing policy MUST follow these rules:

- control messages MUST be serviceable even under tight budgets
- acknowledgement and keepalive information SHOULD be piggybacked when possible
- large background data SHOULD be the first content omitted when budget is tight

## 8A. Metadata-Minimization Guidance

Carrier mapping MUST avoid introducing gratuitous visibility beyond what the
carrier requires.

Rules:

- carrier-visible fields SHOULD be limited to what the carrier needs for
  delivery and bounded parsing
- batching policy MUST NOT create accidental multi-message visibility beyond the
  declared mapping unit
- padding, timing jitter, or cover-traffic behavior MAY exist only as explicit
  deployment policy
- no carrier mapping SHOULD imply stronger traffic-analysis resistance than the
  enabled policy actually provides

The baseline does not require cover traffic or universal padding.

The current production server baseline additionally fixes:

- no batching container beyond one authenticated envelope per exchange
- no cover traffic
- no added timing jitter layer
- no padding layer beyond the bounded carrier framing already defined

When a future deployment enables such measures, the carrier policy MUST state:

- when they are active
- which profile or transport class permits them
- which failure or budget conditions disable them

## 9. Failure Mapping

Carrier failures MUST be normalized into transport-visible classes:

- `carrier_timeout`
- `carrier_reject`
- `carrier_corrupt`
- `carrier_budget_failure`
- `carrier_unknown_failure`

Upper layers MUST react to normalized classes, not carrier-specific details.

## 10. Conformance

An implementation conforms to this document if it:

- preserves the abstract request-response contract
- emits normalized carrier feedback
- enforces path budget classes
- never lets carrier details bypass protocol state and policy

## 11. Further Work

Any later interoperability format would require one concrete mapping profile per carrier family with exact visible fields, exact overhead accounting, and exact failure normalization rules.
