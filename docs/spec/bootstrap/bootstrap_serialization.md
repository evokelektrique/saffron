# Saffron Bootstrap Data Serialization

## 1. Purpose

This document defines the canonical serialization model for Saffron bootstrap data.

The goals are:

- interoperable bootstrap data exchange across implementations
- deterministic signing input
- deterministic validation behavior
- stable versioning and forward-compatibility rules

It covers bootstrap data serialization only. It does not define the session wire format.

## 2. Serialization Model

The bootstrap data is serialized as a canonical structured document with:

- one envelope object
- one payload object
- one or more signatures over a canonical signing input

Conforming implementations MAY support multiple transport encodings internally, but they MUST agree on one canonical logical representation before signing or verification.

## 3. Canonical Logical Structure

The canonical bootstrap data has this logical shape:

```text
BootstrapData = {
  envelope: Envelope,
  payload: Payload,
  signatures: [SignatureEntry, ...]
}
```

Where:

- `Envelope` contains bootstrap data identity and validity metadata
- `Payload` contains policy content
- `SignatureEntry` contains issuer binding and signature material

## 4. Canonical Field Set

### 4.1 Envelope Fields

The canonical envelope fields are:

| Field | Required | Type |
|---|---|---|
| `record_version` | yes | unsigned integer |
| `record_id` | yes | UTF-8 string |
| `issued_at` | yes | integer timestamp or monotonic issuance marker |
| `not_before` | yes | integer timestamp |
| `not_after` | yes | integer timestamp |
| `bootstrap_issuer_id` | yes | UTF-8 string |
| `subject_id` | yes | UTF-8 string |

### 4.2 Payload Fields

The canonical payload fields are:

| Field | Required | Type |
|---|---|---|
| `service_id` | yes | UTF-8 string |
| `trusted_keys` | yes | array |
| `gateway_list` | yes | array |
| `profile_default` | yes | UTF-8 string |
| `profile_allowlist` | yes | array |
| `network_rules` | yes | object |
| `feature_flags` | yes | object |
| `gateway_priority_list` | no | array |
| `path_diversity_hints` | no | object |
| `bootstrap_notes` | no | UTF-8 string |
| `replacement_hint` | no | object |

### 4.3 Signature Fields

Each canonical signature entry contains:

| Field | Required | Type |
|---|---|---|
| `signer_id` | yes | UTF-8 string |
| `algorithm_id` | yes | UTF-8 string |
| `key_id` | yes | UTF-8 string |
| `signature_value` | yes | byte string |

## 5. Canonical Encoding Rules

### 5.1 General Rules

All implementations MUST normalize the bootstrap data into the same canonical representation before signing or verification.

General rules:

1. Object keys MUST be sorted lexicographically by Unicode code point of the key string.
2. Arrays MUST preserve semantic order only where order is meaningful; otherwise they MUST be sorted canonically.
3. Strings MUST be UTF-8 encoded.
4. Integers MUST be encoded in base-10 canonical integer form in the logical representation and without leading zeros in any textual form.
5. Booleans MUST use canonical boolean representation.
6. Null values MUST NOT appear unless explicitly allowed by schema.

### 5.2 Object Rules

- Unknown required-object members MUST cause validation failure if the schema version does not allow extensibility there.
- Unknown optional-object members MAY be preserved but MUST NOT affect signing semantics unless explicitly covered by schema version rules.
- Duplicate keys MUST cause rejection.

### 5.3 Array Rules

Arrays fall into two classes:

- ordered arrays
- set-like arrays

Ordered arrays:

- preserve sender order
- MUST NOT be re-sorted

Set-like arrays:

- MUST be deduplicated
- MUST be sorted canonically

The schema defines these payload arrays as set-like:

- `trusted_keys`
- `gateway_list`
- `profile_allowlist`
- `gateway_priority_list` if expressed as identifiers only

### 5.4 String Normalization

String rules:

- strings MUST be valid UTF-8
- strings MUST NOT contain unpaired surrogates
- control characters outside permitted whitespace MUST cause rejection
- comparison for canonical sorting MUST use raw Unicode code points after UTF-8 decoding

No locale-specific collation is permitted.

### 5.5 Timestamp Rules

Timestamp fields MUST use one canonical representation within a deployment family.

Preferred representation:

- integer seconds since a defined epoch

Rules:

- all timestamp fields within one bootstrap data MUST use the same representation
- `not_before` MUST be less than or equal to `not_after`
- `issued_at` SHOULD be less than or equal to `not_after`

## 6. Canonical Signing Input

### 6.1 Signing Scope

Signatures MUST cover:

- all envelope fields
- all payload fields present after canonical normalization

Signatures MUST NOT cover:

- the `signatures` array itself

### 6.2 Signing Input Structure

The canonical signing input is:

```text
SigningInput = CanonicalSerialize({
  envelope: Envelope,
  payload: Payload
})
```

### 6.3 Signature Rules

- every signature entry MUST verify against the exact canonical signing input
- one or more valid signatures MAY be sufficient depending on local policy
- unknown signature algorithms MUST be ignored or rejected according to local policy
- a valid signature MUST NOT override failed schema validation

## 7. Schema Versioning

### 7.1 Version Field

`record_version` identifies the canonical schema and normalization rules.

Rules:

- a client MUST reject unsupported major versions
- a client MAY accept known-compatible minor revisions if versioning is split further by implementation

### 7.2 Forward Compatibility

Forward compatibility rules:

- new optional fields MAY be added in newer versions
- new required fields MUST require a version change
- canonical ordering rules MUST remain stable within a version

### 7.3 Backward Compatibility

Backward compatibility is not assumed automatically.

An implementation MUST validate that:

- all required fields for the advertised version exist
- no forbidden fields exist
- normalization rules match the advertised version

## 8. Canonical Field Ordering

The canonical top-level ordering is:

1. `envelope`
2. `payload`
3. `signatures`

Within `envelope`, canonical key order is:

1. `record_id`
2. `record_version`
3. `issued_at`
4. `bootstrap_issuer_id`
5. `not_after`
6. `not_before`
7. `subject_id`

Within `payload`, canonical key order is:

1. `bootstrap_notes`
2. `network_rules`
3. `gateway_list`
4. `gateway_priority_list`
5. `path_diversity_hints`
6. `feature_flags`
7. `profile_allowlist`
8. `profile_default`
9. `replacement_hint`
10. `service_id`
11. `trusted_keys`

Within each `SignatureEntry`, canonical key order is:

1. `algorithm_id`
2. `key_id`
3. `signature_value`
4. `signer_id`

If an implementation uses a canonical serializer that already imposes lexicographic ordering, it MAY use that order instead, provided all conforming implementations produce the same result for the same version.

## 9. Canonicalization Procedure

Every conforming implementation MUST canonicalize bootstrap data using this procedure:

1. Parse raw input into an internal structured representation.
2. Reject duplicate keys, invalid UTF-8, or invalid types.
3. Verify schema version support.
4. Normalize objects by canonical key order.
5. Normalize set-like arrays by deduplication and canonical sort.
6. Normalize timestamps and integers.
7. Construct canonical envelope and payload objects.
8. Serialize canonical signing input.
9. Verify one or more signatures as required by local policy.
10. Only after successful verification, activate the bootstrap data for policy use.

## 10. Validation Order

The required validation order is:

1. parse
2. structural validation
3. schema validation
4. canonicalization
5. signature verification
6. semantic validation
7. local policy filtering
8. activation

Semantic validation includes:

- validity window checks
- profile and path family consistency
- trusted key set non-emptiness
- session recovery policy consistency

## 11. Deterministic Re-serialization

If a bootstrap data is parsed and then re-emitted without semantic changes:

- the canonical serialization MUST remain byte-for-byte identical
- signatures MUST continue to verify

This property is required for cross-language interoperability testing.

## 12. Error Handling

Implementations MUST reject bootstrap data when:

- required fields are missing
- duplicate keys are present
- unsupported schema version is advertised
- canonicalization fails
- no required signature verifies
- validity windows are invalid

Implementations SHOULD distinguish internally between:

- parse errors
- schema errors
- signature errors
- semantic validation errors

Externally visible behavior MAY compress these categories.

## 13. Canonical Example

Canonical logical example:

```text
{
  envelope: {
    record_id: "desc-2026-03-a",
    record_version: 1,
    issued_at: 1774224000,
    bootstrap_issuer_id: "operator-a",
    not_after: 1774310400,
    not_before: 1774224000,
    subject_id: "saffrondns-main"
  },
  payload: {
    network_rules: {...},
    gateway_list: ["gw-a", "gw-b"],
    network_rules: ["dns-encrypted", "dns-plain-emergency", "web-encrypted"],
    feature_flags: {allow_session recovery: true},
    profile_allowlist: ["P-SCARCE", "P-STEADY"],
    profile_default: "P-STEADY",
    network_rules: {...},
    network_rules: {...},
    service_id: "main-network",
    network_rules: {...},
    trusted_keys: ["ta-1", "ta-2"]
  },
  signatures: [
    {
      algorithm_id: "sig-v1",
      key_id: "key-a",
      signature_value: <bytes>,
      signer_id: "operator-a"
    }
  ]
}
```

## 14. Conformance

An implementation conforms to this document if it:

- produces a deterministic canonical bootstrap data form
- signs and verifies the same canonical signing input
- rejects structurally invalid or ambiguously encoded bootstrap data
- preserves canonical re-serialization identity

## 15. Further Work

The next document should define test vectors for:

- canonicalization
- signature verification
- invalid bootstrap data rejection
- version compatibility behavior
