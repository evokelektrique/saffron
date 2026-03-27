# Saffron Wire Format Principles

## 1. Purpose

This document fixes the wire-format design principles for Saffron without turning them into a public operational carrier recipe.

It covers:

- envelope structure
- visibility boundaries
- field classes
- chunk and acknowledgement principles
- encoding constraints
- versioning and extension behavior
- parsing and failure requirements

## 2. Design Goals

The session wire format MUST be:

- compact
- binary
- deterministic
- AEAD-friendly
- replay-safe
- extensible by version

The wire format MUST NOT:

- expose more metadata than necessary for routing and replay checks
- depend on text parsing
- require per-message schema negotiation

The wire format SHOULD be easy to implement in:

- low-allocation client parsers
- owner-gateway fast paths
- bounded-memory mesh forwarders

## 3. Common Envelope

All client-facing session messages MUST use one common envelope.

The common envelope has two conceptual parts:

- routing-visible header
- authenticated encrypted body

Model:

```text
common header
+ protected body
```

The envelope format MUST be direction-independent at the framing level.
Direction-specific meaning belongs in protected fields and local session state.

## 4. Header Visibility

Fields fall into three classes:

- `visible`
- `protected`
- `derived`

### 4.1 Visible

Visible fields are available before decryption and are limited to what is needed for:

- session lookup
- epoch selection
- replay protection
- message dispatch

Visible fields MUST remain stable enough for:

- constant-time pre-parse validation
- bounded replay-window lookup
- per-session queue admission checks

### 4.2 Protected

Protected fields are present only inside the authenticated encrypted body.

These SHOULD include:

- stream details
- precise acknowledgements
- most control details
- payload fragments
- route-update control
- credit and queue hints

### 4.3 Derived

Derived fields are not transmitted directly and are reconstructed from local session state.

## 5. Envelope Principles

The common envelope MUST support:

- one message class selector
- one session reference
- one epoch reference
- one sequence reference
- one flags field
- one protected body

The common envelope SHOULD also reserve extension space for:

- optional capability markers
- future class-local subtypes
- future internal consistency checks

The common envelope SHOULD NOT expose:

- client identity
- destination identity
- full stream metadata
- queue semantics

The common envelope MUST be parseable without heap growth proportional to payload size.

## 6. Message Class Encoding

The wire format MUST have a compact message-class registry.

Required classes:

- `control`
- `data`
- `ack`
- `keepalive`
- `capability`
- `error`

Class-specific semantics live in the protected body.

The message-class registry MUST be small, fixed-width, and versioned.

## 7. Chunk Principles

Client-facing traffic uses chunked transport units.

Each chunk MUST be:

- session-bound
- epoch-bound
- direction-bound
- sequence-bound
- integrity-protected

Chunking MUST happen above the carrier layer.

Chunk boundaries MUST remain meaningful to:

- retransmission logic
- acknowledgement generation
- reassembly logic
- queue accounting

The abstract wire format MUST NOT require one carrier exchange to equal one
logical chunk.

The current baseline carrier mapping carries exactly one authenticated envelope
per carrier exchange.

Baseline interoperability does not include a batching or aggregate container.

Later carrier profiles MAY carry:

- one chunk
- multiple small authenticated envelopes only inside a protected aggregate with
  a concrete carrier-profile container format
- one partial logical transfer unit when the protected body format allows it

## 8. Acknowledgement Principles

Acknowledgement encoding MUST support:

- sparse acknowledgement
- bounded range representation
- monotonic progress

The current baseline wire format uses a compact range form rather than one
acknowledgement per chunk.

Acknowledgement encoding MUST support:

- contiguous progress
- bounded sparse loss reporting
- duplicate suppression
- explicit upper bound on encoded acknowledgement cost

## 9. Stream Principles

The final wire format MUST support multiple logical streams inside one session.

Stream identifiers SHOULD live in the protected body unless a routing-visible reason requires otherwise.

The wire format MUST permit stream-local closure or reset without terminating the whole session.

## 10. Extensibility

The wire format MUST include:

- protocol version
- feature-flag-compatible extension space

Unknown extensions MUST fail safely.

Safe failure means:

- the message is rejected without partial state mutation
- session-wide corruption is not induced
- unknown mandatory extensions do not silently downgrade behavior

## 11. Fragment Budget Interaction

Wire-format overhead MUST be accounted for in path budget calculations.

The final wire format MUST therefore provide a stable overhead model for:

- visible header bytes
- protected-body framing bytes
- AEAD overhead

The overhead model SHOULD be simple enough to precompute for:

- client-side path budgeting
- owner-gateway response packing
- mesh-chunk rewrapping

## 12. Parsing And Failure Rules

Receivers MUST validate in this order:

1. minimal envelope length
2. version support
3. visible header sanity
4. replay-window eligibility
5. authenticated decryption
6. protected-body semantic validity

Malformed or unauthenticated messages MUST fail closed.

Parsing MUST NOT:

- allocate unbounded memory before authentication
- advance acknowledgement state before authentication
- create new stream state from unauthenticated input

## 13. State Ownership Rules

The owner gateway is authoritative for client-facing:

- sequence acceptance
- acknowledgement advancement
- stream reassembly
- session recovery binding

Forwarders and exits MUST NOT reinterpret client-facing sequence semantics as if they were owner-authoritative session state.

## 14. Baseline Envelope Definition

The baseline client-facing envelope is fixed as:

```text
visible header
+ protected body
+ authentication tag
```

### 14.1 Visible Header

The baseline visible header is 18 bytes:

- `version`: 1 byte
- `message_class`: 1 byte
- `header_flags`: 2 bytes
- `session_ref`: 4 bytes
- `epoch_ref`: 2 bytes
- `sequence_ref`: 8 bytes

These fields are the minimum visible surface needed for version sanity,
message-family dispatch, session lookup, epoch lookup, and replay sequencing
before decryption.

Rules:

- `version` identifies the wire-format version
- `message_class` identifies the protected-body semantic family
- `header_flags` carries only version-stable envelope flags
- `session_ref` is a compact session lookup handle
- `epoch_ref` identifies the active key epoch
- `sequence_ref` is the monotonic direction-local sequence number

The visible header MUST NOT contain:

- client identity
- destination identity
- stream identifier
- acknowledgement ranges
- route identifiers

### 14.2 Protected Body

The protected body is AEAD-encrypted and begins with a fixed protected prelude:

- `body_flags`: 2 bytes
- `stream_id`: 4 bytes
- `body_length`: 2 bytes

The protected prelude is followed by a class-specific protected payload.

### 14.3 Authentication Tag

The authentication tag is fixed by the selected AEAD profile.
The baseline cryptographic suite defined in [crypto_baseline.md](crypto_baseline.md) uses a 16-byte tag.

### 14.4 AEAD Binding Rules

For the baseline client-facing envelope:

- AEAD additional authenticated data is the exact visible-header bytes
- AEAD plaintext is the exact protected-body bytes
- the transport nonce is:
  - `client_to_gateway_nonce_base XOR pad12(epoch_ref || sequence_ref)` for client-to-gateway traffic
  - `gateway_to_client_nonce_base XOR pad12(epoch_ref || sequence_ref)` for gateway-to-client traffic

Where `pad12(...)` means left-padding the concatenated `epoch_ref` and `sequence_ref` bytes to 12 bytes.

## 15. Baseline Protected Payloads

### 15.1 `data`

The protected payload for `data` contains:

- `fragment_id`: 8 bytes
- `fragment_offset`: 4 bytes
- `fragment_length`: 2 bytes
- `ack_range_count`: 1 byte
- `ack_ranges`: repeated compact acknowledgement ranges
- `payload_bytes`: variable length

### 15.2 `ack`

The protected payload for `ack` contains:

- `ack_range_count`: 1 byte
- `ack_ranges`: repeated compact acknowledgement ranges
- optional bounded control hints

### 15.3 `control`

The protected payload for `control` contains:

- `control_type`: 1 byte
- `control_flags`: 2 bytes
- control-type-specific body

### 15.4 `keepalive`

The protected payload for `keepalive` contains:

- optional `ack_ranges`
- optional bounded credit hints reserved for future profile work

Rules:

- a `keepalive` payload MUST remain small enough that it does not crowd out
  correctness-critical control under tight budgets
- if credit hints are present, they MUST use a bounded profile-defined unit and
  MUST NOT implicitly widen capability or mode
- baseline interoperability MUST NOT require credit hints to be present or
  interpreted

### 15.5 `capability`

The protected payload for `capability` contains:

- `capability_type`: 1 byte
- capability-type-specific body

### 15.6 `error`

The protected payload for `error` contains:

- `error_code`: 2 bytes
- optional bounded detail fields

## 16. Baseline Acknowledgement Encoding

Acknowledgements use compact ranges in the current baseline. This compact range
encoding is the baseline that current implementations and vectors should target.

Each acknowledgement range is encoded as:

- `range_start_delta`: 4 bytes
- `range_length`: 2 bytes

Rules:

- ranges are encoded relative to the highest cumulatively accepted sequence
- ranges MUST be strictly ordered
- overlapping ranges are invalid
- receivers MUST reject acknowledgement bodies whose range section exceeds bounded local limits

## 17. Baseline Stream And Fragment Rules

`stream_id` is a 32-bit protected identifier.

Rules:

- `stream_id = 0` is reserved for session-control semantics
- application streams MUST use non-zero `stream_id`
- `fragment_id` is 64-bit and unique within a session direction and epoch
- `fragment_offset` and `fragment_length` describe the fragment within the logical stream payload unit

Receivers MUST NOT release application bytes until fragment reassembly is complete according to local delivery policy.

## 18. Baseline Header Flags

The 16-bit `header_flags` field is fixed as:

- bit 0: `more_fragments_hint`
- bit 1: `ack_present_hint`
- bit 2: `control_urgent_hint`
- bits 3-15: reserved, MUST be zero in the baseline version

Unknown non-zero reserved bits MUST cause rejection.

## 19. Baseline Parsing Order

The baseline parser order is:

1. verify minimum envelope length
2. verify `version`
3. verify reserved visible-header bits are zero
4. perform session lookup using `session_ref`
5. verify `epoch_ref`
6. verify replay-window eligibility using `sequence_ref`
7. decrypt and authenticate protected body
8. parse protected prelude
9. parse class-specific payload
10. apply semantic validation

No state mutation that advances delivery, acknowledgement, or stream closure may occur before step 7 succeeds.

## 20. Baseline Freeze

The baseline final session wire format shape is:

- one compact binary common envelope
- 18-byte visible header
- encrypted typed body with fixed protected prelude
- compact range acknowledgements
- class registry
- version field

## 21. Deferred Items

Not frozen here:

- exact extension registry values
- exact control-type registry
