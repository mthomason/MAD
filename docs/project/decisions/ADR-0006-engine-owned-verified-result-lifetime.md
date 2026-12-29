# ADR-0006 — Engine-owned verified-result lifetime and connection ownership; no pathname reopen inherits verification

- **Status:** Accepted — architectural direction; engine handle/connection factory implemented in R1.0D2B (merged PR #148 at `301be271e`); internal observation/consumption merged in R1.0D3A (PR #151 at `bfae2a299`); test-only CLI/`serve` delivery integration merged in R1.0D3B (PR #154 at `d6867762b`); D3C compatibility/save integration merged in PR #155 at `02ac9a19b`; D3D internal native verified export is review-ready on `feat/r10d3d-native-selection-export` (not merged); public v3 consumption/writing, native presentation and writer activation proposed
- **Decision date:** Not recorded separately; direction recorded in the 2026-12-27 revision 3 specification
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Engineering Director direction and independent-review experiments in `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §0.1 item 3, §3.3–§3.6; implementation details remain proposed
- **Normative specification:** [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §3.3–§3.6, §6.2, §6.6
- **Related records:** `BUG-073`, `BUG-079`, `BUG-080`, `DESIGN-014`, `DEBT-016`, `DEBT-017`, PR #142, PR #143

## Problem and context

Verification performed over a row file pathname does not bind later SQLite
connections to the verified bytes. The Engineering Director reproduced a
pathname-replacement defect: a verified SQLite database held `1250`; the
pathname was replaced by a same-size valid database holding `1350`; a new
read-only connection opened through the pathname read `1350` although the
original verified descriptor remained open. On POSIX, `/dev/fd/<fd>` or
`/proc/self/fd/<fd>` bound connections continued reading the verified inode;
Windows rename replacement was blocked only while open handles existed, while
in-place writes remained visible. `MADDataTableFast` and exporters/enumerators
also create read-only SQLite connections through cache pathnames. Pins protect
against pruning, not mutation, and identity checks alone cannot prevent a
pathname reopen from reading replacement bytes if the check is omitted or
raced.

## Decision

### Approved architectural direction

- One shared engine-owned verified-result object (working name
  `MADVerifiedResult`, no API name approved) owns the verified view of a
  selected publication entry or set of entries.
- The **connection factory** on that object is the only path by which SQLite
  read-only connections and enumerators for a verified result may be created.
  No enumerator or consumer may independently reopen `urlFastCache` or any
  cache pathname and inherit verified status.
- Every platform adapter must demonstrate with deterministic tests that **new**
  connections/enumerators consume the verified file bytes (descriptor-bound or
  verified private snapshot) or refuse in a controlled way. An experiment that
  only reuses an already-open connection, or identity checks alone, is not
  sufficient evidence.
- The parsed column map/columns/rowCounter must come from the same verified map
  byte buffer whose length and SHA-256 matched the receipt entry; SQLite reads
  must come from connections bound to the verified row descriptor/content epoch.

### Proposed implementation details

- Owned state: durable pins for every entry that may be read; validated receipt
  snapshot/entry metadata; verification epoch (process/session identity,
  metadata digest, `publicationId`, expected content identities); open verified
  descriptors for row file and retained map, file identities captured from
  them; map parsed only from verified bytes; connection factory and leases;
  cancellation/invalidation registry.
- Lifecycle: `discovered → selected/pinned → identity-captured →
  content-verified → consuming → operation revalidation → (reuse within epoch |
  verify-again | invalidated | released)`. Release closes leased connections/
  enumerators before dropping verified bytes and releasing pins.
- Approaches: make engine-owned connection management (B) mandatory; use
  descriptor-bound connections (A) where POSIX descriptor paths are verified for
  the platform SQLite build with read-only/immutable/no-sidecar rules; use file
  identity validation (C) as defense-in-depth at acquisition/operation
  boundaries; use verified private snapshot (D) or controlled refusal where A
  is unavailable/invalid; do not require a custom SQLite VFS (E).
- Revalidation: fresh whole-entry verification at export/reviewed
  export/print/full enumeration; ordinary page navigation may reuse an
  in-session epoch with identity checks; any mismatch invalidates, closes/stops
  consumers, withdraws displayed output per D1 and preserves destinations and
  files for evidence.

### Implemented today

- R1.0D2A (merged in PR #146 at `8a3ae9103`) implements receipt v3 metadata
  validation only. R1.0D2B (merged in PR #148 at `301be271e`; implementation
  commit `8cbe0f9f1`, corrections `8b425f033`/`2674c5029`) implements the
  internal engine-owned `MADVerifiedResult` handle, lease/connection factory,
  verified map-from-verified-bytes parsing, paired descriptor-bound
  POSIX/owner-private snapshot adapters, verified enumerator/export-source
  routing, cancellation/invalidation and BUG-083-preserving active-SQLite
  coordination. R1.0D3A (merged in PR #151 at `bfae2a299`; tested source
  `74bbd9308`) adds immutable availability observations, declared-versus-
  observed counts, structure/content/consumption facts and fresh/reused work
  accounting while keeping inspection row-free and siblings independent.
  R1.0D3B (review-ready on branch `feat/r10d3b-verified-result-delivery`;
  base `0c090a379`; PR #154 open, not merged) integrates those observations into
  a shared CLI/`serve` verified-delivery handoff: declared-only metadata
  projection, document/query/parameter/evidence/publication/generation binding,
  boundary revalidation that preserves pins/leases through the last read,
  existing row and data-export writers, atomic file staging, reviewed-data
  generation checks, accurate non-retractable streaming failure reporting and
  in-session cleanup. A test-only compiled harness (never in the shipping
  executable) provisions synthetic v3 publications and independently supplied
  evidence and calls the real CLI parser/handlers and serve loop; public v3
  activation remains closed, ordinary v1/v2/legacy behavior is unchanged, and
  rendered layout/PDF/HTML verified export is refused. Permanent shared
  Apple/Linux/Windows tests cover deterministic identity/pathname replacement,
  corruption, concurrency, cancellation and release; residual same-inode
  post-boundary limits remain disclosed.

### Deferred or unresolved

- Owner acceptance of the D2B implementation choice (automatic POSIX descriptor
  path where `/dev/fd` or `/proc/self/fd` is verified usable; owner-private
  verified snapshot fallback on Windows and where descriptor binding is
  unavailable; explicit adapter selection/refusal), acceptable snapshot-copy
  costs and default policy remain open under `DESIGN-014` /
  `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §11 row 3; no universal budget
  is set.
- Residual same-inode in-place modification after the last verification boundary
  when no snapshot/OS control applies remains disclosed and is tested at fresh
  operation boundaries; per-row hashing is intentionally not performed.
- R1.0D3B merged in PR #154; D3C compatibility/save integration merged in PR
  #155; D3D internal native verified export is review-ready and unmerged;
  public native presentation/activation, rendered verified layout/PDF/HTML
  delivery, historical snapshots, layout identity and gated v3 writer
  activation are deferred to their authorized stages, and
  `BUG-073`/`BUG-079`/`BUG-080` remain open.

## Alternatives and rationale

- **Pathname identity checks alone (C):** low cost and detects rename
  replacement at checked points, but a connection can still read replacement B
  if opened before the check is enforced; it does not bind SQLite reads.
- **Reuse an already-open connection without a factory:** leaves enumerators and
  exporter paths free to reopen by pathname; insufficient.
- **Full custom SQLite VFS (E):** large portability/performance surface and does
  not solve same-user adversarial writes without keys/OS controls; not justified
  for the accidental objective.
- **Verified private snapshot (D) as mandatory everywhere:** portable and
  insulating, but copying multi-GB results adds disk/time cost; use as fallback
  or stronger-isolation mode where selected.
- **Pins as content immutability:** pins only prevent prune deletion; they do
  not detect or prevent file modification.

## Consequences and trade-offs

- Requires refactoring `MADDataTableFast` enumerators and export sources to
  borrow connections/leases from the engine handle; affects CLI, `serve` and
  native adapters equally.
- Descriptor-bound connections avoid pathname replacement on POSIX but not
  same-inode in-place writes; Windows sharing narrows rename replacement only
  while handles stay open. Fresh verification at export/print/full-read
  boundaries catches changes present at those boundaries; ordinary paging
  retains a documented residual TOCTOU window unless snapshot/stronger controls
  are used.
- No authenticity claim: coherent rewrites and malicious same-user access
  remain outside scope.

## Compatibility implications

No pathname-based consumer may claim verified status after this direction is
implemented; a pathname opening outside the verified handle starts unverified
and cannot produce verified output. Existing v1/v2/legacy consumers keep their
current labels. Platform/API choices must preserve shared engine semantics; a
change to connection or map-ownership contract requires a superseding ADR.

## Normative specification

`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §3.3 (reproduced defect and
experiments), §3.4 (owned state/lifecycle/connection factory), §3.5 (approach
table, guarantees/residual limits), §3.6 (deterministic ownership acceptance
cases), §6.2 (shared verified-reader contract), §6.6 (concurrency/TOCTOU).
`MAD_RESULT_INTEGRITY.md` D1/D3 and `MAD_RECEIPT_V3_SCHEMA.json`
`integrity`/`madPublication` associations.

## Enforcement and regression tests

- Existing: PR #143 `MADStreamingSHA256Tests.m` (Apple/Linux/Windows) covers
  streaming digest and descriptor reading; it does not validate verified-result
  ownership. R1.0A/B tests cover pathname-based structural validation only.
- Added in R1.0D1.5: conformance fixtures cover map-marker association,
  substituted-generation/map expectations and content-digest comparison at the
  fixture level; they do not exercise production SQLite connection ownership.
- Pending: D2/D3 mandatory deterministic replacement-after-digest-before-SQLite-
  open test, replacement between SQLite open and enumerator creation, map-parse
  replacement, during-export mutation, concurrent connection, release/pin
  ordering and cancellation tests on macOS/Linux/Windows, with per-adapter
  new-connection proof or documented refusal/fallback.

## Related issues, PRs and superseding decisions

`BUG-073` (content binding), `BUG-079` (stripped modern/legacy), `BUG-080`
(layout), `DESIGN-014` (decision item 3), `DEBT-017` (permanent acceptance
tests). PR #142 merged the architecture; PR #143 implemented the independent
streaming SHA-256 component and revision-3 adapter-proof requirements.
