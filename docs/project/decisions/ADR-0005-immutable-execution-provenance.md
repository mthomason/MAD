# ADR-0005 — Immutable execution provenance, separate execution/publication time and presentation-only edits

- **Status:** Accepted — architectural direction; receipt v3 provenance metadata representation/validation implemented in R1.0D2A (merged PR #146 at `8a3ae9103`); D3C shared execution-definition/source-context compatibility, provenance/eligibility and guarded restamp merged in PR #155 at `02ac9a19b`; public writer/save/promotion activation proposed
- **Decision date:** Not recorded separately; direction recorded in the 2026-12-27 revision 3 specification
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Engineering Director direction in `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §0.1 items 6–7 and §7; implementation remains proposed
- **Normative specification:** [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §1, §7, §8.1; proposed schema [`MAD_RECEIPT_V3_SCHEMA.json`](../design/MAD_RECEIPT_V3_SCHEMA.json)
- **Related records:** `BUG-084`, `DESIGN-014`, `DESIGN-017`, `DESIGN-008`, PR #142, PR #143

## Problem and context

Current same-path saves can call
`-[MADDocumentExecution restampReceiptAfterSaveFromDigest:toDigest:error:]`,
which mutates a committed receipt's `definitionSha256` in place. This conflates
the saved document revision with execution provenance and depends on an
incomplete query-change revision/fingerprint predicate (`BUG-084` was
*Investigate* for MADQL/relative-source/selected-field gaps; R1.0D3C reproduced
it through the real UIKit save API and added guarded legacy restamp/digest
validation on its unmerged branch). Preview promotion
currently assigns a new `publishedAt` without an explicit original execution
ID/time, so promoted data can appear as fresh as the promotion. Result age
checks currently use `publishedAt`. Saving or editing must never make old result
data appear newly refreshed.

## Decision

### Approved architectural direction

Separate the conceptual identities and keep provenance immutable:

- **Document revision** (`documentRevisionSha256`) is provenance for the exact
  `.mad` bytes captured for an execution; it changes on save.
- **Execution-defining definition** (`executionDefinition` with
  `MAD-EXECUTION-DEFINITION-V1`) is the conservative projection of query
  graph, selected fields, filters, joins, grouping/sorting/limits, materialized
  formulas/aggregations, parameter declarations, sources and composition/MADQL
  semantics. Unproven equivalence defaults to execution-affecting.
- **Execution/run** (`execution.id`, `execution.executedAt`) records one actual
  execution and when data was produced. Parameters are inputs, not identity; a
  retry gets a new execution ID.
- **Publication** (`publicationId`, `publishedAt`) records one commit event.
  Promotion of an earlier session/preview creates a new publication while
  preserving the original execution provenance.
- Committed v3 receipts are immutable: no save/edit/promotion restamps
  `documentRevisionSha256`, `executionDefinition`, `publishedAt`, `executedAt`,
  `publicationId`, content digests or markers. Presentation-only edits reuse
  verified rows without rewriting the receipt; execution-affecting edits
  require a new execution/publication; Save As does not implicitly transfer
  results to a new namespace.

### Proposed implementation details

- v3 receipt fields: `execution {id, executedAt}`, `publicationId`,
  `publishedAt` (commit-attempt timestamp finalized under the publication lock
  after precondition revalidation, immediately before the receipt commit
  rename), `documentRevisionSha256`, `executionDefinition {scheme,digest}`.
- `executedAt <= publishedAt` is required; both timestamps are integrity-
  protected and strictly UTC-valid. For v3 freshness/age checks, `executedAt`
  is data age; `publishedAt` is commit/audit time and does not claim when a
  later durability operation completed. v1/v2 behavior remains `publishedAt`-
  based with `content: not-checked`.
- Preview promotion requires recorded provenance at session-result creation; a
  preview lacking execution provenance is refused or requires explicit refresh
  rather than fabricating `executedAt`.
- The restamp path must be unreachable for v3; legacy v1/v2 disposition is
  decided after the `BUG-084` investigation.

### Implemented today

- v1/v2 same-path presentation saves can restamp `definitionSha256` under the
  conditions above; Save As does not restamp; serve preview promotion creates a
  new publication with new `publishedAt` and preserves the generation UUID but
  has no explicit original execution ID/time. No production execution-definition
  digest capture, v3 writer or promotion path is implemented.
- **R1.0D2A (2026-12-27, branch `feat/r10d2a-receipt-v3-metadata`,
  implementation commit `20d42fafe`, in review):** the receipt v3 metadata model
  represents `publicationId`, `execution.{id,executedAt}`, `publishedAt`,
  `documentRevisionSha256` and `executionDefinition.{scheme,digest}`, validates
  strict UTC calendar timestamps and `executedAt <= publishedAt`, keeps
  publication identity distinct from generations/execution ID, and reports a
  supplied differing current document revision only as the
  `presentation_only_revision_difference` warning. Execution-definition digest
  computation/capture, immutable v3 writes, save/edit/promotion integration and
  restamp reachability changes remain D3/D4; `BUG-084` remains open
  Investigate.
- R1.0D1.5 adds conformance expectations for timestamp ordering/calendar
  validity, execution-definition/context/parameter binding and presentation-only
  revision warning; these are reference fixtures, not production enforcement.
- **R1.0D3C (2026-12-29, branch `feat/r10d3c-result-compatibility`, base
  `d6867762b`, review-ready; not merged):** implements the shared deterministic
  `MAD-EXECUTION-DEFINITION-V1` projection (classic/MADQL/composed, including
  each query's stable owning database identifier) and
  `MAD-EXECUTION-SOURCE-CONTEXT-V1` observation; `MADExecutionCompatibility`
  decisions classify definition/context/parameter mismatch and missing
  evidence; `MADExecutionProvenance` plus
  `MADExecutionPreviewPromotionCreate` retain original execution ID/time and
  refuse missing provenance/ordering/identity, incoherent source key/ordered
  driver or declaration facts and an active session source override whose
  effective endpoint the stored snapshot cannot establish, without a writer.
  The UIKit `MADocument` same-path restamp path now requires the captured
  definition digest and validates a complete legacy candidate before any write,
  validating non-string `generation`/`definitionSha256` values before
  comparison or mutation and refusing v3/unknown/malformed receipts without
  temporary replacement. Internal v3 result/export age checks use `executedAt`
  and preserve `publishedAt`; ordinary v1/v2 age checks remain publication-time
  based. Fixed public `mad` and new writer/public activation, native UI
  promotion and legacy retention policy are not implemented; legacy v1/v2
  restamp remains under `BUG-084`/owner decision.

### Deferred or unresolved

- D3C branch defines the included/excluded fields of
  `MAD-EXECUTION-DEFINITION-V1` with fixed vectors on Apple/Linux/Windows and
  covers the demonstrated classic stale-restamp/v3 guard cases; legacy v1/v2
  restamp retention policy, public writer activation, MADQL same-path authoring
  reachability and public adapter/legacy policy remain owner decisions
  (`DESIGN-014`/`DESIGN-017`, `BUG-084`).
- Whether a future optimization proves more changes presentation-only — if so,
  it needs a new digest scheme/capability and tests, not silent equivalence.

## Alternatives and rationale

- **Keep restamping `definitionSha256` on save:** preserves v1/v2 staleness
  convenience but mutates committed provenance, cannot distinguish presentation
  from execution changes safely and blocks correct promotion provenance. v3
  receipts are immutable instead.
- **Compare whole-file document revision for compatibility:** any save
  invalidates data or forces a refresh even for logo/margin/format edits; the
  execution-definition projection keeps presentation-only edits usable while
  defaulting uncertain layers to execution-affecting.
- **Use `publishedAt` for freshness:** publication/promotion time would make old
  data look newly refreshed; `executedAt` records when data was actually
  produced.
- **Treat parameters as execution identity:** identical definition, parameters
  and context can legitimately produce different data on later executions;
  every execution gets a new ID and generation/content identity.

## Consequences and trade-offs

- Presentation-only saves preserve verified data, require no restamp and show a
  provenance note when the current document revision differs; derived layout
  rebuilds as needed (ADR-0008).
- Execution-affecting changes and parameter-value changes never relabel old
  rows; they require explicit refresh/new execution.
- Conservative classification may refresh more often than a semantic query
  canonicalizer would, but avoids a full equivalence prover and wrong reuse.
- Preview promotion without provenance cannot pretend to be fresh; it is
  refused until explicit refresh executes again.

## Compatibility implications

v1/v2 exact-file `definitionSha256` staleness behavior remains unchanged for
v1/v2 receipts only. v3 readers must not reinterpret v1/v2 receipts as v3 or
mutate v3 receipts in place. A future change to the execution-definition
projection requires a new scheme version/capability and a superseding ADR.
`DESIGN-015` defers the formal compatibility baseline.

## Normative specification

`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §1 (identity definitions/rules),
§7 (change classification, immutable receipt policy, promotion, acceptance
cases), §8.1 (timestamp integrity/freshness semantics). Proposed schema fields
`execution`, `publishedAt`, `documentRevisionSha256`, `executionDefinition`,
`publicationId`.

## Enforcement and regression tests

- Existing: CLI/serve parameter identity and receipt v2 tests; no permanent test
  yet proves the MADQL/restamp gap or execution-definition compatibility across
  save/edit/promotion.
- Added in R1.0D1.5: fixture `negative/semantic/executedAt-after-publishedAt`
  and related digest/binding fixtures; reference checker validates timestamp
  ordering, parameter presence/binding, definition/context comparison and
  presentation-only revision warning against fixed facts.
- Pending: D3 save/edit/promotion acceptance cases (presentation-only save
  unchanged receipt; execution-affecting edit refusal/new execution; parameter
  value change no relabel; Save As no transfer; preview promotion provenance;
  restamp unreachable on v3) from §7.4/§10.2; `BUG-084` investigation.
- Added in R1.0D3C (branch `feat/r10d3c-result-compatibility`, not merged):
  shared `MADExecutionDefinitionTestBody.h` fixed independent vector/determinism,
  order-sensitive, save/reload, presentation-exclusion, compatibility, coherent
  preview-evidence refusals, session source override refusal, owning-database
  rebinding sensitivity and preview-promotion eligibility tests on
  Apple/Linux/Windows; `MADDocumentTests` real-save presentation/filter/
  field-binding/Save As/unsupported-receipt controls, including non-string JSON
  receipt fields; CLI `run-result-integrity-r10d3c-tests.py`
  payload/compatibility/age and composed leaf-database rebinding acceptance
  cases on the compiled harness. Public
  v3 writer/save/promotion integration remains without a production consumer.

## Related issues, PRs and superseding decisions

`BUG-084` (primary open investigation), `DESIGN-014` (receipt/compatibility
details), `DESIGN-017` (context/ownership). PR #142 merged R1.0C; PR #143
merged revision-3 `publishedAt` finalization and source/privacy clarifications.
