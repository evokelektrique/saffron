# Saffron URI Scheme

## 1. Purpose

This document defines the `saffron://` URI scheme used to import Saffron bootstrap data.

The scheme is intentionally minimal:

- one scheme
- one payload form
- one imported object type

Each URI carries exactly one signed bootstrap data object.

## 2. Scheme Definition

The URI scheme is:

```text
saffron://
```

The complete URI format is:

```text
saffron://<payload>
```

Where:

- `<payload>` is the base64url encoding of canonical bootstrap data bytes
- the bootstrap data bytes already include the bootstrap data body and its signature set

## 3. Semantics

A `saffron://` URI always means:

```text
import one signed bootstrap data
```

The URI is an import wrapper. It is not a live transport endpoint and it does not carry session traffic.

## 4. Payload Encoding

The payload MUST be:

- base64url encoded
- unpadded
- derived from canonical bootstrap data bytes

The payload MUST NOT be:

- free-form plain text
- unsigned configuration text
- a partially serialized object

Encoding pipeline:

```text
bootstrap data
-> canonical serialization
-> signature set included
-> base64url encoding
-> saffron://<payload>
```

## 5. URI Grammar

```text
saffron-uri = "saffron://" payload
payload     = 1*( ALPHA / DIGIT / "-" / "_" )
```

The payload uses unpadded base64url characters only.

## 6. Import Procedure

A conforming client MUST process a `saffron://` URI using this order:

1. verify the URI scheme is `saffron`
2. extract the payload
3. base64url decode the payload
4. parse the canonical bootstrap data
5. validate bootstrap data schema
6. verify bootstrap data signature set
7. check validity window and revocation state
8. apply local policy filters
9. store or activate the bootstrap data if accepted

If any mandatory step fails, the client MUST reject the import.

## 7. Validation Rules

A client MUST reject the URI if:

- the scheme is not `saffron`
- the payload is empty
- the payload is not valid base64url
- decoding fails
- canonical bootstrap data parsing fails
- schema validation fails
- signature verification fails
- the bootstrap data is expired
- the bootstrap data is revoked
- local policy rejects the bootstrap data

## 8. Versioning

Versioning belongs inside the bootstrap data, not in the URI scheme.

Valid form:

```text
saffron://<payload-with-versioned-record-inside>
```

Invalid design pattern:

```text
saffronv2://...
```

The URI scheme remains stable while the bootstrap data schema evolves internally.

## 9. Storage Semantics

After successful import:

- the persistent object is the decoded bootstrap data
- the URI string itself is only a transport wrapper

Implementations MAY store the original URI for operator convenience, but MUST treat the parsed bootstrap data as the authoritative object.

## 10. Sharing Semantics

The URI format is intended to be easy to:

- copy and paste
- embed in QR codes
- share through text channels
- import through local client tooling

Because the payload is base64url, it avoids characters that commonly complicate transport and parsing.

## 11. Security Properties

The URI format does not provide trust by itself.

Trust comes from:

- bootstrap data signature validation
- trusted key validation
- validity-window checks
- revocation handling
- local policy checks

The URI wrapper MUST NOT override signed bootstrap data contents.

## 12. Example

Illustrative form:

```text
saffron://ZXlKaGJHY2lPaUpJVXpJMU5pSjkuLi4
```

This example is not a canonical test vector.

## 13. Conformance

An implementation conforms to this document if it:

- accepts only the `saffron://<payload>` form
- treats the payload as base64url-encoded canonical bootstrap data bytes
- validates the bootstrap data before activation
- keeps versioning inside the bootstrap data

## 14. Related Documents

- [bootstrap_schema.md](bootstrap_schema.md)
- [bootstrap_serialization.md](bootstrap_serialization.md)
- [authentication.md](../core/authentication.md)
