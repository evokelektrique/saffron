# Saffron Client Configuration Model

## 1. Purpose

This document defines how a Saffron client stores and manages bootstrap files and bootstrap data entries.

It covers:

- multi-bootstrap data support
- bootstrap store behavior
- active bootstrap data selection
- import, update, and removal rules
- revocation and replacement handling
- local metadata and state separation

## 2. Terminology

User-facing terminology:

- `bootstrap file`

Protocol-facing terminology:

- `bootstrap data`

In this model:

- a bootstrap file contains one bootstrap data
- an imported `saffron://...` URI yields one bootstrap data

## 3. Configuration Model

A client MUST support multiple bootstrap data entries.

The client configuration store therefore consists of:

- bootstrap store
- local metadata store
- local runtime state

These must remain logically separate.

## 4. Bootstrap Store

The bootstrap store contains validated imported bootstrap data entries.

Each stored bootstrap data entry SHOULD include:

- `record_id`
- `service_id`
- `subject_id`
- `bootstrap_issuer_id`
- `imported_at`
- `validity_state`
- `revocation_state`
- `activation_state`
- canonical bootstrap data bytes

The bootstrap store MUST treat the bootstrap data as an immutable signed object after import.

## 5. Local Metadata Store

The client MAY maintain local metadata separate from the signed bootstrap data.

Examples:

- local label
- last used time
- pinned favorite status
- UI grouping
- operator notes added locally

Local metadata MUST NOT override signed bootstrap data contents.

## 6. Runtime State

Runtime state is separate from stored configuration.

Examples:

- current active bootstrap data
- current selected gateway candidate
- current profile
- session state
- path history
- cached health observations

Runtime state MUST be discardable without corrupting stored bootstrap data state.

## 7. Multi-Bootstrap Support

A conforming client MUST be able to store more than one bootstrap data at once.

Reasons:

- multiple services
- multiple operators
- migration and rotation
- fallback between trust domains
- testing and staging environments

The client MUST NOT assume a single global bootstrap file.

## 8. Bootstrap Identity

Each bootstrap data entry MUST be tracked by a stable identifier.

Preferred keys:

- `record_id`
- `service_id`

Rules:

- `record_id` identifies one specific bootstrap data
- `service_id` identifies the logical service the bootstrap data belongs to
- multiple bootstrap data entries MAY exist for one `service_id`

## 9. Import Behavior

### 9.1 Import Procedure

On bootstrap file or URI import, the client MUST:

1. decode and parse the bootstrap data
2. validate canonical structure
3. verify signatures
4. check validity window
5. check revocation state if available
6. apply local acceptance policy
7. store the bootstrap data if accepted

### 9.2 Import Result

The client SHOULD record:

- import source
- import timestamp
- bootstrap data status

The client MUST NOT activate an invalid bootstrap data.

## 10. Update Behavior

An update occurs when a newly imported bootstrap data supersedes or complements an existing one.

Update handling rules:

- a newer valid bootstrap data MAY coexist with an older bootstrap data
- replacement MUST be based on bootstrap data identity and policy
- the client SHOULD preserve overlap during rotation windows
- the client MUST NOT delete a still-valid bootstrap data solely because a new one was imported unless policy requires it

## 11. Replacement Rules

A bootstrap data SHOULD be treated as a replacement candidate when:

- it has the same `service_id`
- it has newer issuance or validity context
- it is signed by an accepted issuer
- local policy allows supersession

A replacement MUST NOT become active automatically if:

- trust validation differs materially
- local policy requires confirmation
- the bootstrap data narrows or expands permissions in a sensitive way

## 12. Removal Behavior

The client SHOULD support removal of stored bootstrap data entries.

Removal rules:

- active sessions using a removed bootstrap data SHOULD be closed or marked non-renewable
- removal MUST delete local runtime linkage to the bootstrap data
- removal MAY preserve local audit metadata if policy allows

The client MUST NOT retain removed bootstrap data entries as active configuration.

## 13. Active Bootstrap Selection

The client MAY store many bootstrap data entries but use one active bootstrap data per session attempt.

Selection inputs may include:

- explicit user selection
- service match
- policy priority
- last successful use
- validity and revocation state

Selection rules:

- only one bootstrap data is active for one session establishment attempt
- a bootstrap data in revoked or invalid state MUST NOT be selected
- a bootstrap data outside its validity window MUST NOT be selected

## 14. Default Selection Policy

A simple default policy is:

1. choose a user-selected bootstrap data if valid
2. otherwise choose the most recently valid bootstrap data for the selected service
3. otherwise choose no bootstrap data

The client SHOULD expose the active bootstrap data to the user or operator.

## 15. Gateway Candidate Handling

Each bootstrap data carries its own `gateway_list`.

Rules:

- gateway list belong to the bootstrap data that imported them
- the client MUST NOT merge gateway sets across unrelated bootstrap data entries automatically
- path scoring occurs only after a bootstrap data has been selected

This keeps gateway trust and policy bound to the bootstrap data that authorized them.

## 16. Revocation Handling

Revocation state MUST be tracked per bootstrap data.

States SHOULD include:

- `not_revoked`
- `revoked`
- `unknown`

Rules:

- a revoked bootstrap data MUST NOT be selected for new sessions
- session recovery derived from a revoked bootstrap data MUST fail
- active sessions tied to a revoked bootstrap data SHOULD be terminated or marked non-renewable according to policy

## 17. Validity State

Validity state SHOULD include:

- `valid`
- `not_yet_valid`
- `expired`
- `invalid_signature`
- `policy_rejected`

Only `valid` bootstrap data entries may be selected for new sessions.

## 18. Local Labels And Presentation

The client MAY present bootstrap data entries using local-friendly labels.

Suggested display fields:

- service label
- issuer label
- validity state
- last used timestamp
- active/inactive marker

These are presentation fields only and MUST remain separate from signed bootstrap data contents.

## 19. Storage Layout

An implementation MAY store configuration in any local format.

Minimum logical layout:

```text
bootstrap data_store/
  record_id -> canonical bootstrap data bytes

metadata_store/
  record_id -> local metadata

runtime_state/
  active_record_id
  session_state
  path_cache
```

The storage format is implementation-specific. The logical separation is normative.

## 20. Conformance

An implementation conforms to this document if it:

- supports multiple bootstrap data entries
- stores bootstrap data entries independently
- separates signed bootstrap data from local metadata
- tracks validity and revocation per bootstrap data
- selects only valid bootstrap data entries for new sessions
- binds gateway candidate use to the selected bootstrap data

## 21. Related Documents

- [uri_scheme.md](uri_scheme.md)
- [bootstrap_schema.md](bootstrap_schema.md)
- [bootstrap_serialization.md](bootstrap_serialization.md)
- [authentication.md](../core/authentication.md)
