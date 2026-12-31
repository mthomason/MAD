# ADR-0008 — Derived-layout verification and activation prerequisites

- **Status:** Accepted — architectural direction; layout v2 and activation work proposed/pending
- **Decision date:** Not recorded separately; direction recorded in the 2026-12-27 revision 3 specification
- **Recorded:** 2026-12-27
- **Owner / approval basis:** Engineering Director directions in `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §0.1 item 10, §9.1, §10.1; layout v2 details remain proposed pending D5
- **Normative specification:** [`../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md) §9.1–§9.2, §10.1; [`../design/MAD_LAYOUT_CACHE.md`](../design/MAD_LAYOUT_CACHE.md)
- **Related records:** `BUG-080`, `BUG-083`, `BUG-084`, `DESIGN-013`, `DESIGN-014`, `DESIGN-017`, `UI-104`, `UI-114`, `UI-115`, PR #133, PR #142, PR #143

## Problem and context

Derived layout caches (`.madac`) store page membership and placement records
keyed by a dependency digest (`MAD-LAYOUT-DEPENDENCY-V1`). That digest includes
the render result generation identifier and row count but not row content or
complete per-node consumption. R1.0 experiment C5-05/BUG-080 showed a healthy
derived layout reused against damaged authoritative rows, rendering corrupted
values and shifted totals. Derived layout is disposable and never authoritative
for rows, but reusing it can mask authoritative damage. Activating receipt v3
writers before v3 readers/renderers can safely refuse invalid rows and before
derived layouts stop authorizing stale/unverified data would reintroduce the
defect.

## Decision

### Approved architectural direction

- Verified rows are the primary control: rendering/printing/export obtains rows
  only through the shared verified-reader/ownership contract (ADR-0006); a
  healthy derived layout never authorizes unverified or corrupt rows.
- Derived layout identity (`MAD-LAYOUT-DEPENDENCY-V2`, layout store version 2)
  binds the exact authoritative entries actually consumed, including non-root
  node entries for subreports/nested/composed layouts and any node queried by
  formulas/aggregates. Root-only content binding must not authorize reuse of a
  layout whose consumed inputs include a changed/unverified node.
- Layout identity records, per consumed entry, role/`queryIdentifier`,
  generation, row-file/map content SHA-256 and byte lengths, receipt/publication
  identity or explicit `unbound` marker, storage/column/capability contract
  tokens and verification class (`content-verified` vs `unbound/session/
  historical`). It also retains the layout/definition/render/geometry inputs.
- Unverified layouts never acquire verified status; a layout built from
  unverified/v1/v2/legacy/session/historical rows records `unbound` and is not
  presented as verified. Layout stores never modify authoritative rows,
  receipts or maps; invalidation discards only the affected derived identity
  and rebuilds once from verified rows, preserving destination and returning
  the existing derived-layout-corrupt error on second failure.
- **Activation prerequisites (Engineering Director clarification):** D4
  activation of the v3 writer requires safe rendering of v3 results. If D5
  (layout v2/verified render reads) is incomplete at activation, incompatible
  derived layouts must be bypassed (not reused) and rebuilt exclusively from
  verified authorized inputs, or activation must wait until D5 safe rendering
  is available. Essential native invalid-result withdrawal and safe refusal are
  required on every shipping native surface before activation on that platform;
  `BUG-083` owner-private storage must be addressed before production v3
  activation; `BUG-084` remains *Investigate* pending reproduction.
- No permanent v1/v2/v3 dual-write; v3 activation makes v3 the only emitted
  receipt format and retires v1/v2 writer emission in the same change.

### Proposed implementation details

- `MAD-LAYOUT-DEPENDENCY-V2` / layout store version 2 uses the consumed-entry
  identity set and verification class above; if the consumed-entry dependency
  set cannot be determined for a legacy/unknown render node, conservatively
  include all publication entries or mark unbound/rebuild.
- Cache invalidation triggers include changed content digest, generation,
  definition/schema/platform/locale/geometry/engine, or transition to
  invalid/cancelled; existing single-transaction `completed=1` publication,
  64 KiB decoded-page LRU and scratch isolation remain.
- Version domains stay separate: receipt envelope, physical row storage,
  logical field contract, derived layout identity and future snapshot manifest
  each have their own version/capability; a mismatch causes rebuild/refusal,
  never reinterpretation.

### Implemented today

- Current layout cache (`MAD_LAYOUT_CACHE.md`, layout dependency v1, merged
  PR #133 at `0868ba04f`) implements versioned `.madac` namespace, `MADPG001`
  page records, manifest/coverage validation, transactional completion,
  corrupt-cache detection and one offline rebuild from pinned rows. It does not
  bind row content or per-node consumption; `BUG-080` remains open.
- At the R1.0D1.5/R1.0D2A implementation points, no
  `MAD-LAYOUT-DEPENDENCY-V2`, verification-class binding, layout bypass or v3
  writer/activation existed. R1.0D1.5 added no production layout changes.
  R1.0D2A (2026-12-27, implementation commit `20d42fafe`, in review) added only
  receipt v3 metadata infrastructure and made no derived layout storage or
  identity changes; prior to the R1.0D5 internal progress below, `BUG-080`
  remained open and D5 pending.
- **R1.0D5 internal progress (2026-12-31, branch `feat/r10d5-verified-rendering`,
  base master `d83d45b382266a863db311011884bd71691fea9e`, in review; not
  merged):** implements the internal rendering direction for the test-only
  verified provider: fresh whole-entry verification before layout
  lookup/acceptance, bound render result/table ownership through formatter,
  page, print and supported rendered export delivery, sticky refusals, bounded
  derived-layout recovery, and `MAD-LAYOUT-DEPENDENCY-V2` verification-class
  and canonical consumed-entry identity (see `MAD_LAYOUT_CACHE.md`). Shipping
  v1/v2 behavior, v3 refusal without fallback and public surfaces are
  unchanged; production v3 activation, native withdrawal and the remaining
  activation prerequisites in this ADR remain pending owner approval.

### Deferred or unresolved

- D5 implementation and BUG-080 resolution (layout v2 identity + verified
  render reads); exact consumed-entry identity schema and invalidation tests;
  native withdrawal/refusal per-platform acceptance before activation;
  `BUG-083`/`BUG-084` resolution; `DESIGN-014` item 6/10 and §11 row 8 pending
  owner approval.

## Alternatives and rationale

- **Bind only root generation/row count (current v1):** cheap, but nodes and
  content changes are invisible; damaged rows render stale/corrupt output
  (BUG-080). Requiring actual consumed entries closes that gap.
- **Trust layout-cache checksums as integrity proof:** layout checksums validate
  only the derived store, not authoritative rows; derived cache can never
  promote unverified data.
- **Invalidate all derived layouts on any content change/root change:** overly
  broad and still unsafe if it binds only root; conservative include-all/rebuild
  is allowed only when the consumed set cannot be determined.
- **Activate v3 writer before readers/layout safety:** would let v3 publications
  flow into old render paths that reuse unsafe layouts or cannot withdraw
  invalid displayed results; gated activation prevents that.

## Consequences and trade-offs

- Renders/prints/exports pay fresh verification and slower first operations;
  layout reuse remains available only while content/identity/epoch hold.
- A node content change invalidates layouts consuming that node; layouts that do
  not consume it may remain reusable (when identity excludes it), while
  conservative fallback rebuilds more if dependency determination is unknown.
- Derived caches remain disposable; rebuilds from verified rows are allowed,
  but second failures fail explicitly without partial output.
- No change to current v1 layout behavior until D5 is implemented; the
  activation gate may delay v3 writer activation until safe rendering/withdrawal
  exists on all shipping native surfaces.

## Compatibility implications

`MAD-LAYOUT-DEPENDENCY-V2` changes the layout identity domain, so old v1 derived
caches are disposable and rebuilt rather than reinterpreted. Legacy/session/
historical unbound layouts are labelled and never promoted to verified.
Receipt/row-storage/field-contract/snapshot versions remain independent; a
change to layout dependency semantics requires a new version and superseding
ADR if it alters the contract.

## Normative specification

`MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §9.1 (consumed-entry layout
identity, verification class, invalidation, activation prerequisite), §9.2
(version boundaries), §10.1 (D4/D5/D6 activation gates). Current implemented
layout contract: `MAD_LAYOUT_CACHE.md` (DESIGN-013).

## Enforcement and regression tests

- Existing: layout cache correctness/oracle, corruption/rebuild, concurrent
  export/stream and performance tests merged in PR #133; they pin v1 behavior
  and do not cover content binding of consumed rows.
- Added in R1.0D1.5: no layout tests added; receipt conformance fixtures
  establish fixed row/map content identities that future D5 layout identity
  tests can reuse. Reference checker does not exercise `.madac` caches.
- Pending: D5 tests — healthy layout + damaged/unverified rows refuses;
  per-node change/damage invalidates only consuming layouts; root-only binding
  never authorizes unrelated node; identical rebuild output; partial/cancel
  rollback; session/historical/unverified layouts never gain verified status;
  activation bypass/refusal tests; native withdrawal tests (`UI-104`/`UI-114`).

## Related issues, PRs and superseding decisions

`BUG-080` (open primary defect), `BUG-083`/`BUG-084` (activation prerequisites),
`DESIGN-013` (resolved layout cache decision), `DESIGN-014`/`DESIGN-017`,
`UI-104`/`UI-114`/`UI-115`. PR #133 merged v1 layout cache; PR #142 merged
layout v2 design and gated sequence; PR #143 merged revision-3 activation
prerequisites clarification.
