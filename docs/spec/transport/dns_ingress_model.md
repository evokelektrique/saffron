# Saffron DNS Ingress Model

## 1. Purpose

This document defines the DNS-facing behavior of the owner gateway.

It covers:

- how the owner gateway receives requests from recursive resolvers
- how those requests map into authenticated session updates
- how the owner gateway returns downlink data through DNS responses
- how the owner gateway should be optimized for throughput under DNS-carried constraints

It remains protocol-level and does not define a public carrier-embedding wire image.

## 2. DNS-Facing Role Of The Owner Gateway

The owner gateway is the authoritative endpoint for the Saffron transport domain.

The client does not usually talk to the owner gateway directly. Instead, the path is:

```text
client
-> recursive resolver
-> authoritative owner gateway
```

The recursive resolver performs normal DNS recursion for the transport domain and forwards the resulting query to the owner gateway.

The current baseline DNS ingress contract is UDP-only.

Lab and prototype deployments may use an explicit configured UDP port. A
broader authoritative DNS deployment contract on the standard service port,
including TCP fallback and truncation handling, is deferred until it is defined
concretely.

The owner gateway therefore acts as:

- authoritative DNS service for the tunnel domain
- session engine for client-facing transport state
- response scheduler for queued downlink data

Later operator-facing profiles MAY place a TCP-capable DNS fronting layer ahead
of the owner gateway. If such a fronting layer is used, it MUST preserve:

- the DNS question and answer semantics expected by the owner gateway
- bounded source and request context needed for carrier validation
- failure behavior that does not create a higher-information confirmation oracle

For the current DNS carrier shape:

- the client encodes request-side transport query material into the DNS `QNAME`
- the owner gateway returns response-side transport answer material in DNS `TXT` records
- the DNS question type is `TXT` in class `IN`

Current baseline DNS posture:

- UDP query handling is the only baseline ingress contract
- TCP fallback, truncation signaling, and TCP retry behavior are not part of
  baseline interoperability or conformance
- ingress anti-abuse controls MUST exist at either the fronting layer, the
  owner gateway, or both
- source and request context used for fragment assembly and abuse controls MUST
  be bounded and operator-visible

## 3. Request Flow

### 3.1 End-To-End Query Path

The client creates a DNS-carried request containing one or more upload chunks or control records.

In the current DNS carrier form, that request is carried in the DNS `QNAME`.

The request shape is:

- the DNS query type is `TXT` and class `IN`
- the payload is Base32hex encoded in lowercase with no padding
- the encoded payload is split across `QNAME` labels
- the per-label width is `48` octets
- the direct decoded payload limit is `1024` bytes

If the encoded payload fits within the direct query-size budget, the request domain is:

```text
<payload-label-1>.<payload-label-2>....<zone>
```

If the encoded payload is too large for one direct query, the client fragments it across multiple DNS queries. In that case each query uses:

```text
frag.<carrier-id-hex>.<index-hex>.<total-hex>.<chunk-label-1>....<zone>
```

Where:

- `carrier-id-hex` is a short carrier identifier used for reassembly
- `index-hex` is the zero-based fragment index
- `total-hex` is the fragment count

The gateway reassembles up to `16` fragments for one carrier message.

Carrier-fragment assembly rules:

- fragment assembly MUST be bounded by time and fragment count
- fragment assembly MUST be scoped to source and request context, not
  `carrier-id` alone
- fragments from different source tuples or incompatible request context MUST
  NOT be merged into one carrier message
- incomplete fragment sets MUST expire without creating authenticated session
  state

For the current DNS carrier form, the bounded request context used for fragment
assembly is the validated zone plus the DNS query type/class and the header
`RD` flag. Full fragment query names are not used because the fragment labels
vary per query.

Unauthenticated fragment assembly failures are classified as:

- fragment timeout
- fragment count exceeded
- source-context mismatch
- malformed fragment syntax

These classes MAY be collapsed for unauthenticated clients, but operator
telemetry SHOULD preserve them in bounded form.

The request path is:

```text
client
-> recursive resolver
-> owner gateway DNS frontend
-> owner gateway session engine
```

### 3.2 Resolver Behavior

The recursive resolver is not part of the Saffron trust domain.

Its role is limited to:

- receiving a query from the client
- performing recursion for the tunnel domain
- forwarding the query to the owner gateway
- relaying the owner gateway's response back to the client

The resolver does not own session state and is not treated as a protocol node.

Resolver-trust rules:

- recursive resolvers are transport intermediaries, not authenticated protocol
  principals
- resolver identity MUST NOT be used as a substitute for client
  authentication
- resolver-facing behavior MUST avoid high-information positive or negative
  confirmation oracles for unauthenticated traffic

## 4. Owner Gateway Internal Pipeline

The owner gateway processing path should be modeled as:

```text
DNS request
-> carrier parser
-> session lookup
-> chunk validation
-> replay check
-> stream update
-> response scheduler
-> DNS answer builder
-> DNS response
```

### 4.1 Carrier Parser

The carrier parser extracts:

- session reference
- epoch reference
- message class
- chunk sequence context
- stream reference
- acknowledgement summary
- encrypted payload fragment

Only the minimum routing-visible fields should be visible before authenticated processing.

The parser SHOULD classify unauthenticated failure using only bounded
categories:

- syntax invalid
- budget invalid
- fragment incomplete
- session unknown

### 4.2 Session Lookup

After parsing the request, the owner gateway:

- identifies the active session
- identifies the active epoch
- determines whether the request is establishment, active traffic, session recovery traffic, or invalid

Session lookup MUST be bounded in time and memory.

### 4.3 Chunk Validation

The owner gateway then:

- authenticates the message
- verifies direction and epoch binding
- validates sequence context
- applies replay protection
- rejects invalid or expired chunks

Invalid messages MUST fail closed and MUST NOT widen session state.

### 4.4 Stream Update

For valid chunks, the owner gateway:

- inserts chunks into per-stream reassembly state
- advances acknowledgement state when contiguous progress exists
- updates retransmission-related control state
- records new response opportunities for queued downlink

### 4.5 Response Scheduler

Before building the DNS response, the owner gateway:

- inspects queued downlink state
- inspects control requirements
- inspects the current response opportunity created by the client request
- chooses the highest-value content that fits in the current response budget

The response scheduler MUST preserve bounded room for:

- correctness-critical control
- acknowledgement information that prevents avoidable retransmission
- required protocol overhead and carrier uncertainty reserve

Under overload or abuse pressure, the response scheduler SHOULD:

- preserve correctness-critical control before interactive payload
- preserve interactive payload before background payload
- prefer bounded empty or control-only responses over oversized speculative
  packing

## 5. Request Types

The owner gateway DNS path must support these request purposes:

- establishment request
- upload data request
- acknowledgement-bearing request
- keepalive or poll request
- mixed request carrying upload plus control

Each request creates one response opportunity.

## 6. Response Opportunity Model

The owner gateway cannot send data spontaneously.

It can only return data when:

- a recursive resolver forwards a client request
- the owner gateway is given one response opportunity

This makes the request rate and response efficiency the core throughput bottleneck.

### 6.1 Consequence

Downlink goodput depends on:

- how often the client creates response opportunities
- how much useful data fits in each response
- how little response space is wasted

## 7. Response Construction

In the current DNS carrier form, the owner gateway returns the selected downlink answer material in DNS `TXT` records.

The response shape is:

- the response echoes the original DNS question
- the response sets the answer section to empty when there is no payload to return
- when payload is available, it is returned as one DNS `TXT` resource record
  carrying one authenticated envelope
- the returned payload is the raw binary response payload, not Base32hex text
- the `TXT` record data is split into strings of at most `255` bytes, which the client concatenates in order
- the `TXT` answer TTL is `5` seconds

### 7.1 Inputs To Response Packing

The owner gateway MUST consider:

- current path budget class
- current carrier overhead
- current protocol overhead
- current security overhead
- current response opportunity created by the client request
- queue contents by priority

### 7.2 Packing Order

The owner gateway MUST pack response data in this order:

1. correctness-critical control
2. acknowledgement data that prevents avoidable retransmission
3. chunks that unblock interactive streams
4. remaining foreground data
5. background data if space remains

### 7.3 DNS Metadata-Minimization Posture

The DNS carrier is observably structured and is not an anonymity transport.

The DNS carrier therefore obeys these rules:

- query and answer behavior MUST avoid gratuitous variation not justified by
  budget, protocol correctness, or deployment policy
- deployments SHOULD use stable bounded label widths and answer construction
  rules
- the current production baseline does not add jitter, extra padding, or
  cover-query behavior beyond the defined DNS carrier shape
- any future jitter, padding, or cover-query behavior MUST be explicit
  deployment policy and MUST remain subordinate to budget and abuse controls
- no deployment should imply that DNS carriage alone provides strong
  traffic-analysis resistance

### 7.4 Version And Compatibility Handling

The DNS ingress path MUST fail closed on unsupported protocol versions or
carrier-shape versions.

The DNS ingress path therefore obeys these rules:

- the owner gateway MUST classify version or carrier-shape mismatch before
  authenticated session mutation
- the current production baseline accepts only envelope version `1`
- unsupported versions MUST produce bounded low-information failure behavior

The current baseline DNS carrier returns exactly one authenticated envelope per
response opportunity and does not define a batching or aggregate container.
Later batching profiles MAY return a protected aggregate only when a concrete
carrier-profile container format is defined.

### 7.3 No Push Assumption

If the owner gateway has no response opportunity, queued downlink remains buffered until the next client request arrives.

## 8. Upload Chunk Handling

### 8.1 Client Responsibilities

The client:

- fragments stream data into budget-sized chunks
- assigns sequence context
- chooses resolver path per chunk
- keeps track of transmitted but unacknowledged chunks

### 8.2 Gateway Responsibilities

The owner gateway:

- accepts upload chunks from any active resolver path
- does not assume arrival order across paths
- reassembles stream data by authenticated sequence context
- acknowledges received progress through later responses

## 9. Downlink Chunk Handling

### 9.1 Gateway Responsibilities

The owner gateway:

- fragments return-side stream data into response-sized chunks
- queues them by stream and priority
- selects chunks per response opportunity

### 9.2 Client Responsibilities

The client:

- receives downlink chunks over many responses
- verifies integrity and replay constraints
- stores out-of-order chunks
- reassembles ordered stream data
- acknowledges successfully received chunks in later requests

Yes, the client must be responsible for ordering and reassembly.

## 10. Multi-Resolver Throughput Model

The owner gateway can be made faster primarily by giving it more useful request opportunities.

That is achieved through:

- multiple active resolver paths per client session
- chunk striping across those resolver paths
- minimal duplication
- efficient response packing

### 10.1 What Multi-Resolver Actually Improves

Multi-resolver transport improves:

- upload concurrency
- downlink opportunity frequency
- resilience to one failing resolver path
- total useful response budget over time

### 10.2 What It Does Not Remove

Multi-resolver transport does not remove:

- DNS request-response asymmetry
- per-request carrier overhead
- the need for bounded chunk size
- the need for client polling or upload cadence

## 11. Performance Engineering Rules

The owner gateway SHOULD be engineered around these rules:

### 11.1 Keep Session State Hot

Per-request work should be minimal:

- parse
- validate
- update stream state
- pack response
- return

### 11.2 Keep Downlink Queues Ready

Queued response chunks SHOULD already be prepared so a request can be answered with minimal scheduling delay.

### 11.3 Avoid Wasted Response Space

The owner gateway SHOULD minimize:

- empty responses when queued data exists
- oversized control records
- inefficient chunk packing

### 11.4 Separate Control From Data

Small control chunks SHOULD be handled separately from larger data chunks so correctness is not blocked by payload congestion.

### 11.5 Respect Path Budget Classes

The owner gateway MUST adapt response size to the currently effective path budget and MUST downgrade quickly when larger responses correlate with instability.

## 12. Fast Path For The Owner Gateway

The owner gateway fast path should look like this:

```text
receive DNS query
-> extract routing-visible fields
-> locate session
-> authenticate and replay-check
-> update chunk/ack state
-> select response payload from ready queues
-> emit DNS response
```

Any slow-path work such as:

- rotation handling
- session cleanup
- metrics aggregation
- gateway role coordination

should be kept away from the per-query critical path where possible.

## 13. Request/Response Example

Example for one application request:

```text
browser requests google.com
-> client creates stream data
-> client splits stream data into chunk A, B, C
-> chunk A goes through resolver 1
-> chunk B goes through resolver 2
-> chunk C goes through resolver 3
-> all chunks reach the owner gateway
-> owner gateway reassembles stream data
-> owner gateway forwards sealed internal chunks toward the selected exit path
-> return traffic arrives back to owner gateway
-> owner gateway fragments return data into downlink chunks
-> next client requests create response opportunities
-> owner gateway returns queued downlink chunks in DNS responses
-> client reassembles and delivers to the browser
```

## 14. Bottlenecks

The main bottlenecks at the DNS-facing owner gateway are:

- limited request-response cadence
- limited payload budget per response opportunity
- client polling dependency
- per-request overhead
- resolver variability

The owner gateway can optimize these, but cannot eliminate the DNS-carried bottleneck entirely.

## 15. Conformance

An implementation conforms to this document if it:

- models the owner gateway as the authoritative DNS-facing endpoint for the tunnel domain
- defines the current support boundary as UDP-only DNS ingress
- accepts upload chunks through recursive resolver requests
- uses those requests as the only response opportunities
- reassembles upload and downlink data by authenticated sequence context
- uses response packing by strict priority
- treats multi-resolver entry transport as request striping rather than data duplication by default

## 16. Related Documents

- [multipath_resolver_model.md](multipath_resolver_model.md)
- [carrier_mapping.md](carrier_mapping.md)
- [transport_budget.md](transport_budget.md)
- [../core/state_machine.md](../core/state_machine.md)
