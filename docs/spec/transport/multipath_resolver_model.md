# Saffron Multipath Resolver Model

## 1. Purpose

This document defines two transport concepts:

- gateway roles per session
- multi-resolver entry transport between the client and the owner gateway

It describes how one logical client session uses multiple resolver paths without duplicating data by default.

It defines the `dns ingress` transport class.

## 2. Gateway Role Model

All network nodes are gateways.

For each session, gateways take one of three roles:

- `owner`
- `forwarder`
- `exit`

### 2.1 Owner

The owner gateway is the only authoritative session controller.

The owner gateway is responsible for:

- client-facing authentication
- session state
- acknowledgement state
- retransmission state
- replay protection
- epoch rollover
- session recovery handling
- client-facing queue state

There is exactly one owner gateway per active session.

### 2.2 Forwarder

A forwarder gateway carries sealed internal chunk objects between the owner and the selected exit gateway.

A forwarder gateway:

- forwards authenticated internal chunk objects
- may contribute path diversity and capacity
- does not own client-facing session state
- does not make authoritative acknowledgement decisions
- does not control session recovery or replay state for the client-facing session

There may be zero or more forwarders per session path.

### 2.3 Exit

The exit gateway is the gateway selected for a session's public Internet access.

The exit gateway:

- receives sealed internal chunk objects
- reconstructs outbound request data for the selected session path
- opens public outbound connections
- receives return traffic
- re-chunks return traffic into sealed internal chunk objects

There is exactly one exit gateway per session path at a time.

### 2.4 Role Separation Rules

- The owner gateway SHOULD NOT be the exit gateway unless policy or reachability requires it.
- A forwarder gateway MAY also be exit-capable in general, but for a given session its role MUST be explicit.
- Session authority remains centralized at the owner even when forwarding is distributed.

## 3. Session Path

The full logical path is:

```text
client
-> recursive resolver path(s)
-> owner gateway
-> forwarder gateway(s)
-> selected exit gateway
-> public Internet
```

The DNS-based bottleneck exists only on the client-to-owner segment. The owner-to-exit segment is an internal overlay path.

## 4. Multi-Resolver Entry Path

The client may use multiple resolver paths in parallel toward the same owner gateway.

The model is:

```text
one client session
-> one owner gateway
-> many resolver paths
```

This is not multiple client sessions and not multiple owners.

This client-to-owner path is the `dns ingress` transport.

For the current DNS carrier shape, client requests use the DNS `QNAME` and owner-gateway answers use DNS `TXT` records.
DNS queries use type `TXT` in class `IN`.

## 5. Entry Chunking

The client converts one logical stream into transport chunks.

Each chunk is:

- bound to one session
- bound to one stream
- bound to one sequence position
- sized according to the current path budget class
- encrypted and authenticated for the owner gateway

The client then assigns different chunks to different resolver paths.

This assignment is called striping.

## 6. Striping Rules

By default:

- data chunks are unique
- control chunks may be duplicated only under narrow policy

The client MUST NOT duplicate normal data chunks across resolver paths by default.

The client SHOULD stripe chunks according to:

- resolver health
- useful delivery rate
- latency
- timeout rate
- current budget class
- outstanding inflight data per path

## 6A. Resolver Selection Rules

The client MUST maintain a score for each candidate resolver path.

The resolver score SHOULD include:

- recent success rate
- useful bytes delivered
- latency
- timeout rate
- current budget class
- cooldown or failure state
- diversity relative to already selected resolver paths

Selection rules:

- the client SHOULD choose a small active set rather than a single path
- the client SHOULD prefer diversity among healthy paths
- resolver downgrade MUST happen quickly after repeated failure
- resolver upgrade MUST happen cautiously after stable recovery

## 6B. Active Resolver Count

The default number of active resolver paths per session is:

- `scarce`: 1
- `steady`: 2
- `opportunistic`: 3

The implementation MUST enforce a hard upper bound of 4 active resolver paths per session unless a later profile explicitly overrides this.

## 6C. Per-Resolver Fragment Size

Each active resolver path MAY use a different fragment size.

Rules:

- striping MUST respect the current fragment size of each resolver path
- unstable resolver paths SHOULD receive smaller or fewer chunks
- stable resolver paths MAY carry larger chunks within current budget class limits

## 7. Client Ordering Model

The client is responsible for stream ordering at the transport layer.

This means:

- the client assigns chunk sequence context before transmission
- the client tracks which chunks have been acknowledged by the owner gateway
- the client retransmits missing chunks when required
- the client does not require chunks to arrive in the same order they were sent on different resolver paths

The owner gateway reconstructs ordered stream data from chunk sequence state.

## 8. Owner Gateway Receive Path

When the owner gateway receives chunks over multiple resolver paths, it:

1. validates session and epoch
2. verifies integrity and replay constraints
3. inserts chunks into per-stream reassembly state
4. advances acknowledgement state when contiguous progress exists
5. queues any required acknowledgement or control response

The owner gateway does not assume resolver-path ordering.

## 9. Response Model

The owner gateway cannot push data to the client unilaterally. The client must create response opportunities through requests or polls.

The client therefore uses resolver-path traffic for two purposes:

- upload chunks
- create response opportunities

The owner gateway uses each response opportunity to choose one authenticated
envelope for return according to the current response budget and packing order.

That envelope may carry:

- queued downlink data
- acknowledgement state
- control state

## 9A. Downlink Credit

Explicit downlink credit is not part of the current baseline.

In the current baseline, the client creates response opportunities by sending
requests or keepalives, and the owner gateway uses each opportunity within the
current response budget and packing order.

Future profiles MAY define explicit downlink credit hints. Until then, clients
SHOULD include in each request:

- upload chunk data if available
- acknowledgement summary
- keepalive only when no more useful payload is available

The owner gateway MUST NOT exceed the current response opportunity budget for
that request path, but it does not interpret a mandatory baseline downlink
credit grant.

## 10. Downlink Scheduling

The owner gateway SHOULD pack each response opportunity in this order:

1. control needed to preserve session correctness
2. acknowledgements that materially reduce retransmission waste
3. chunks that unblock interactive streams
4. background data

This allows the client to get useful return progress even under a thin entry path.

## 10A. Response Packing Order

The owner gateway MUST spend each response opportunity in this order:

1. correctness-critical control
2. acknowledgement information that materially reduces retransmission waste
3. chunks that unblock interactive streams
4. remaining foreground data
5. background data if space remains

## 11. Client Downlink Reassembly

The client receives downlink chunks over multiple response opportunities and may receive them out of order.

The client therefore:

- verifies integrity and replay constraints
- places chunks into per-stream reassembly buffers
- delivers data to the local application only when stream ordering permits
- emits acknowledgement state for successfully received chunks

Yes, the client must track ordering and reassembly. That is part of the transport layer.

## 12. Why Multi-Resolver Helps

Multi-resolver entry transport improves:

- number of response opportunities
- number of concurrent upload opportunities
- resilience against one failing resolver path
- useful goodput when resolvers have heterogeneous behavior

It does not remove the DNS-carried bottleneck entirely. It spreads it across multiple resolver paths.

## 12A. Sizing And Striping Interaction

Resolver striping MUST take per-path sizing into account.

The client SHOULD prefer:

- larger chunks on healthy resolver paths
- smaller chunks on uncertain or degraded resolver paths
- fast rebalancing when a resolver path begins failing at its current size

## 13. Control Redundancy

The protocol MAY allow limited redundancy for:

- critical control state
- sparse acknowledgement summaries
- session liveness signals

The protocol SHOULD NOT duplicate normal data chunks by default.

## 13A. Duplication Rules

The client MUST NOT duplicate normal data chunks across resolver paths by default.

The protocol MAY duplicate only small control chunks when:

- the session is in `scarce` or `degraded` behavior
- resolver instability is elevated
- the duplicated control materially improves session correctness or liveness

Allowed duplication targets include:

- small acknowledgement summaries
- keepalive or liveness signals
- critical credit or mode updates
- close or reset control

Bulk data duplication is not part of the default transport behavior.

## 14. Exit Selection

The selected exit gateway for a session SHOULD be chosen automatically based on:

- current gateway health
- path diversity
- exit capacity
- current load
- policy constraints

Exit selection is separate from client-to-owner resolver striping.

## 15. Conformance

An implementation conforms to this document if it:

- uses one owner gateway per session
- permits multiple resolver paths toward that owner
- stripes unique data chunks across resolver paths
- treats client and owner reassembly as ordered stream functions
- returns downlink only through client-created response opportunities
- keeps exit selection distinct from session ownership

## 16. Related Documents

- [../bootstrap/gateway_model.md](../bootstrap/gateway_model.md)
- [../core/state_machine.md](../core/state_machine.md)
- [carrier_mapping.md](carrier_mapping.md)
- [transport_budget.md](transport_budget.md)
