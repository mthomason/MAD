# ROADMAP.md

The plan for the next stretch of work on _MAD Designer_, and the order to take it in.

This file is a **plan**, not a queue you act on. `BUGS.md` is the defect register, `TASKS.md`
is the engineering queue, `TODO.md` is the product wishlist. This one says which of those, and
which of the three design documents written on 2026-10-01, get picked up next and why in that
order. `MAD_STORE_MIGRATION.md` (written the same day, once the store decision was made) is the
plan for the portable store, which is its own track (§4.2 / `TASKS.md` §9). Work starts here when the user asks for a track by name or number.

Written 2026-10-01 against `master` at `073bb2e24`; reordered the same day against `master` at
`c6e5cab0f`, once the user settled what the core task is.

> **Status note (2026-12-14; refreshed 2026-12-28):** The sections below are a historical plan; they are kept for context
> and is not current status or a task queue. Statements below that the `mad` CLI
> does not ship, that plaintext `--credentials user:pass` may be accepted, or that
> the unimplemented CLI surface is two verbs are superseded: the CLI is part of
> the 0.8.0 release and current master, Stage 1/1.2 established the registry and
> credential surface, and the narrow Stage 2 authoring profile (`check --for-save`,
> `madql save|emit|apply`, `layout`, `compose`, `sources`, `labels`, `diff`) is
> implemented on master (PR #111; public stable release remains 0.8.0). Current
> docs are [`docs/developers/cli.md`](../../developers/cli.md) and
> [`docs/developers/madql-spec.md`](../../developers/madql-spec.md); the Stage
> records are [MAD_CLI_STAGE1.md](../design/MAD_CLI_STAGE1.md),
> [MAD_CLI_STAGE1_2.md](../design/MAD_CLI_STAGE1_2.md), and
> [CLI_STAGE2_ACCEPTANCE.md](CLI_STAGE2_ACCEPTANCE.md). The engineering queue is
> `TASKS.md` and the defect register is `BUGS.md`.

## Current roadmap (2026-12-20)

Refreshed 2026-12-29. This is the current planning snapshot. The 2026-10-01 plan below is kept as historical
context and its anchors remain valid; where it conflicts with this section or
[STATUS.md](../STATUS.md), the current snapshot and the registers govern. Planning order
is not authorization to start work; `TASKS.md` remains the approved engineering queue,
and `TODO.md` is never edited by agents.

### Merged facts

- The portable `.mad` container/store, shared Objective-C/C engine, drivers, exporters,
  `mad` CLI and all four platform surfaces exist; 0.8.0 shipped composition reports and
  the version manifest governs intended releases.
- Integrated master at this date (`bef96a590`, PR #141 merging R1.0B at base
  `906a225be`; R1.0B tested production commit `6194f8655`, final head
  `24f1b06` differing only in `BUGS_FIXED.md`) includes the Stage 3E.3B.1 exact
  aggregate corrections (exact decimal AVG/SUM and scale-six rounding across
  Apple and GNUstep), the Stage 3E.3B.2 measured rendering improvements
  (prepared element definitions scoped by revision, page-index builder
  snapshots, UTF-16 export run appending and Viewer navigation/lifecycle
  tests), the continuity package merged by PR #131, PR #132 exact signed
  row-id/type/rendering corrections, PR #134 cleanup reliability, PR #133
  derived layout cache, PR #136 fail-closed canonical binding (`BUG-067` fixed
  and moved to `BUGS_FIXED.md`), PR #135 visible-page aggregate scheduler
  (`BUG-068` fixed and moved to `BUGS_FIXED.md`; `DEBT-015` remains open),
  PR #137 immutable MADQL bound statements (`BUG-069` fixed and moved to
  `BUGS_FIXED.md`), PR #138 cooperative cancellation/test synchronization
  (`BUG-070` and `BUG-072` fixed and moved to `BUGS_FIXED.md`; `BUG-071`
  remains open as a runtime/toolchain finding), PR #140 result-read integrity
  (`BUG-074` and `BUG-075` fixed and moved to `BUGS_FIXED.md`) and PR #141
  result-schema integrity (`BUG-076`, `BUG-077` and `BUG-078` fixed and moved
  to `BUGS_FIXED.md`; native UI paths source-audited only; UI-095 open).
  Live-provider suites remain conditional on available test servers.
- PR #145 merged BUG-083 owner-private managed result storage at master
  `282a9b55e` (owner-private managed cache namespaces/artifacts on
  Apple/Linux/Windows, active-SQLite-lifetime coordination, safe tightening of
  recognizable existing namespaces, structured privacy errors; `BUG-083` fixed
  and moved to `BUGS_FIXED.md`). Execution-context binding, explicit sharing and
  historical snapshots remain pending `DESIGN-017`/`DESIGN-016`.
- PR #147 merged BUG-086 at master `154235ac0` (code/tests commit `d25612007`,
  final branch head `b07df66df`): `MADPosixWriteDataPrivate` and
  `MADPosixCopyFilePrivate` now close each temporary descriptor once, removing
  the process-fd double-close that caused PR #146 concurrent exporter failures;
  publication lock/pin errors preserve underlying causes and render-pin failures
  log safe fields. `BUG-086` fixed and moved to `BUGS_FIXED.md`.
- PR #148 merged R1.0D2B internal verified-result ownership, content
  verification and SQLite lifetime integration at master `301be271e` (base
  `8a3ae9103`; implementation `8cbe0f9f1`, corrections
  `8b425f033`/`2674c5029`, docs `4eb55218c`), and PR #150 merged an unrelated
  issue-chooser configuration at `6412be583`. The internal engine handle
  verifies retained-map/row bytes through descriptor-bound or owner-private
  snapshot connections and preserves BUG-083/086 protections; existing writers
  and ordinary readers are unchanged (no public v3 consumption), and
  `BUG-073`/`BUG-079`/`BUG-080` remain open. `DESIGN-014` automatic-adapter and
  snapshot-copy cost decisions remain with Michael.
- PR #151 merged R1.0D3A internal shared verified-result availability
  observation and consumption at master `bfae2a299` (base `6412be583`;
  implementation/test commit `781f0d837`; PR #151 correction/tested source
  `74bbd9308`; final documentation-only head `4e4e1488c`). D3A established the
  internal availability checks separating metadata validation, structural
  observation (receipt/map/SQLite count, ordinary rowid table kind, ordered
  physical schema and declared types; not every cell), internal digest facts and
  consumer-facing content/consumption readiness; confirmed structure/binding
  failures invalidate affected entries while cancellation, contention and
  resource failures stay non-damaging and retryable. Public receipt v3 reading
  and writing remain inactive: existing writers still emit v1/v2, ordinary
  readers still refuse v3, and no CLI/`serve`/native consumer, save policy,
  layout identity or native withdrawal is enabled. `BUG-073`/`BUG-079`/`BUG-080`
  remain open and `DESIGN-014`/`DESIGN-016`/`DESIGN-017` remain pending.
- The R0 engineering assessment and the R1.0 Authoritative Result Integrity
  experimental investigation (2026-12-21, assessed at `bfa9cbfd`) are complete, and
  Stage R1.0G established the governance baseline: `UI_COVERAGE.md` (authoritative
  capability coverage inventory across all surfaces), `MAD_RESULT_INTEGRITY.md`
  (owner-approved directions D1–D4 separated from pending decisions), `BUG-073`–
  `BUG-080` (confirmed R1.0 findings), `DEBT-016`/`DEBT-017`, `DESIGN-014`–
  `DESIGN-016`, and updated `AGENTS.md`/skills for UI coverage and evidence
  standards. No production code changed.
- R1.0A result-read integrity merged in PR #140 at `906a225be` (base
  `e850da2ce`, reviewed branch head `e5e44be7c`): implementation commits
  `e1e231e`, `83e382a`, correction `28428bc7b`, refinement `0696214cc` and
  test-only follow-up `16ca598` correct `BUG-074` and `BUG-075` and the shared
  load-time/rendering portions of `BUG-076`/`BUG-077`; `BUGS_FIXED.md`,
  `DEBT-017`, `UI_COVERAGE.md` and `MAD_RESULT_INTEGRITY.md` record the
  evidence and remaining scope.
- R1.0B result-schema integrity merged in PR #141 at `bef96a590` (base
  `906a225be`, tested production commit `6194f8655`, docs-only restoration
  `24f1b06`): shared logical map validation, SQLite ordinary-rowid result-table
  identity/column/declared-type and cell storage-class validation (generated/
  hidden/virtual/shadow/`WITHOUT ROWID` and explicit rowid-alias protection),
  query-scoped document type/scale cross-checks, actually-verified serve
  generation state with reviewed-manifest/pin retention, additive verification
  metadata, COUNT aggregate typing and Apple/Linux/Windows/CLI regression
  coverage. Includes `BUG-076`, `BUG-077` and `BUG-078` within the current
  receipt format and documented unresolved-identifier/scale limits. Native UI
  paths remain source-audited only (UI-095 direct-print gap retained). Receipt
  v3/content binding (`BUG-073`), legacy policy (`BUG-079`) and derived layout
  identity (`BUG-080`) remain open.
- R1.0C receipt v3 and verified-consumption architecture merged in PR #142 at
  `f5aebeb0b` (documentation and bounded private experiments only; proposals
  not approved; design branch `design/r10c-result-publication-integrity`):
  `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`
  proposes receipt v3 with whole-file SHA-256 binding, a shared verified-reader
  contract and verification states, historical/legacy policy, derived-layout
  content identity, the field-type boundary, measurements and the R1.0D/R1.0E
  roadmap. **Independent architecture review reconciliation revision 2**
  (reviewed design HEAD `d1e107469a`) adds separate identity/ownership,
  private-by-default result storage and execution context binding,
  engine-owned verified-result/file-identity ownership (pathname replacement
  experiments), receipt commit authority/failure states and digest outside the
  short publication lock, metadata integrity/associations (proposed schema and
  four validated synthetic examples plus 60/60 private validation cases),
  immutable-receipt/no-restamp save/edit/promotion semantics, explicit
  verification states and streaming-delivery guarantees, historical categories/
  snapshot requirements, per-consumed-entry layout identity, version
  boundaries, parameter UX and a D1–D6 sequence gating v3 writer activation on
  safe v3 consumption (no permanent dual-write). All proposals await owner
  approval; no production change or implementation is authorized by this
  record. New follow-ups: `BUG-081`, `BUG-082`, `BUG-083`, `BUG-084`,
  `DEBT-018`, `DEBT-019`, `DESIGN-017`, `UI-115`. **Revision 3 (merged in PR #143 at `34c35e383`; proposal only)** records the
  approved Engineering Director clarifications: deterministic canonical JSON/
  `metadataSha256` and single-LF receipt bytes, opaque
  `MAD-SOURCE-IDENTITY-V1` source identities with no raw endpoints,
  commit-attempt `publishedAt` finalized under lock and maintenance identity
  revalidation, per-adapter new-connection verified-result proof/fallback, and
  D4 activation prerequisites (safe rendering/layout bypass, native invalid-
  result withdrawal/refusal, BUG-083/084). R1.0D1 adds the shared streaming
  SHA-256 component (CommonCrypto/OpenSSL EVP/CNG BCrypt with portable
  `MADSHA256` fallback), permanent cross-platform tests and benchmarks; no
  receipt format, SQLite row or publication behavior change.
- Verified result publication, pinned/offline reads, private operation scratch and
  shared-engine contracts are in force across UIKit, AppKit, WPF/serve and the headless
  Linux/Windows builds.
- Layout index/placement caches are derived, disposable and keyed to publication,
  layout identity and a canonical dependency digest. PR #133 (merged at master
  `0868ba04f`) implements DESIGN-013: compact `MADPG001` records in a versioned
  namespace, open/access validation, one offline rebuild or explicit failure, and a
  64 KiB decoded-page LRU (BUG-065/066 fixed and moved to `BUGS_FIXED.md`). The
  corrected head includes the independent oracle, corruption/receipt/stream stress
  coverage, ASan+UBSan/TSan checks and a cold/warm/budget performance recheck.

### Maintainer priorities (2026-12-29)

- Protect correct report results, saved work, stable shared architecture and
  ordinary workflows before adding new surface.
- Prioritize independent expected answers for numerical and relational/reporting
  correctness (R1.1 and R1.2).
- Bound R1.0E and R1.3 around credible failures and defer speculative recovery
  scenarios. An interrupted refresh may require a manual retry but must never
  claim partial data is complete.
- Preserve existing gates, historical decisions and the path back to 3E.3C field
  types and storage.

### Candidates

- **R1.0D2A receipt v3 metadata infrastructure (merged in PR #146 at
  `8a3ae9103`).** Implements the approved R1.0D2A metadata read contract,
  canonical serialization, identity model and semantic validation in
  `MAD/Source/MADReceiptV3*.{h,m}`, with permanent Apple/Linux/Windows tests
  consuming the committed D1.5 conformance corpus. Existing writers emit
  v1/v2 and existing readers refuse v3 generation receipts as unsupported;
  no verified-result ownership, file content verification, consumer/delivery
  integration, writer activation, layout identity or native UI is enabled.
- **R1.0D3B CLI and `serve` verified-result delivery (merged in PR #154 at
  `d6867762bfdf18a3ffffbf19c4be348a02e57a09`; base
  `0c090a3796abb7ce2191eac4e721b68b7289360a`; reviewed head
  `db36ca43973136f6c615a7a96be7325b0593f054`; tested source ancestor
  `cb0ab5f7ee3a4dd51223fb0f3bb87ebd4884fe7a`).** Delivers the shared D3A
  observation and consumption through the existing CLI and `serve` machinery
  with one shared `MADCLIVerifiedDelivery` handoff and the existing row/export
  writers: CLI `result` summary/rows/data-file output, `inspect` availability
  and data-format `export` (including exact JSON); serve `open` binding,
  `node-result` summary/rows/exact, reviewed-generation `export` and session
  cleanup. Public activation remains closed: ordinary `mad` has no v3
  option/env switch/provisioning path, still refuses v3, and preserves
  v1/v2/legacy and session behavior; synthetic v3 publications and independent
  evidence are confined to a test-only compiled harness calling the production
  handlers/writers. PR #154 review corrections validate per-request serve
  parameter bindings, retire old verified deliveries on refresh/write/source
  changes, refuse unsupported live verified exports, and run final JSON stdout
  validation before copying; the extended 205-check suite passes on
  Linux/ASan/macOS/Windows. Verification and paired performance evidence are in
  the PR and private review.
- **R1.0D3C result compatibility on save/reuse (merged in PR #155 at
  `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2`; base `d6867762b`; parent
  `cdbb26d00`; tested source `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`).**
  Adds the shared deterministic `MAD-EXECUTION-DEFINITION-V1` projection and
  `MAD-EXECUTION-SOURCE-CONTEXT-V1` observation, compatibility decisions over
  immutable captured provenance, preview-promotion eligibility without a
  writer, guarded legacy restamp with complete candidate validation before
  replacement, and v3 execution-time age for internal result/export checks
  (preserving actual publication time). Public v3 activation and native
  consumption remain closed; `BUG-084` reproduction/fix is recorded in the
  register as open pending remaining MADQL same-path authoring reachability.
  PR #155 review corrections validate non-string legacy receipt binding fields
  before comparison, require coherent preview evidence/refuse session source
  overrides, and record each classic/composed query's owning database
  identifier in the internal projection with an updated independent fixed
  vector; `BUG-087`/`BUG-088` were fixed and archived. Merged-D3C/app-fixture
  findings `BUG-089`/`BUG-090` were fixed on the D3D branch (`1e940f149`,
  `63d6ddbc3`; complete iOS unit target green) and remain recorded in
  `BUGS.md`; `BUG-093` records the pre-existing resolver fallback. Details and
  verification are in the PR and private review.
- **R1.0D3D native selection and verified data export (merged in PR #156 at
  `4d6bb8bc1`; base merged PR #155 `02ac9a19b`; reviewed head `5029b9704`;
  branch `feat/r10d3d-native-selection-export`; corrections `517b7ffcd`,
  `fe239b5ac`, `4dd9f1833`, `baa894b58`, `8f2ffca` test-only).** Extracts
  shared `MADVerifiedResultDelivery` from the CLI for the macOS AppKit
  document/Viewer export path behind a test-only provider, preserving the
  reviewed identity captured at save-panel open (document/owner lifetime,
  namespace, query, actual ordinary or verified selection kind,
  result/publication/generation, effective parameters, store/source context
  and paper guards) through fresh verification and final staged destination
  replacement; data exporters use the engine verified source and rendered
  formats refuse without fallback. The PR #156 correction fixes `BUG-094`
  (reviewed identity binding and detached/superseded late callbacks), `BUG-095`
  (D3C session-source compatibility rechecked for existing deliveries at use
  and commit) and `BUG-096` (operation-scoped verified observation
  cancellation without handle invalidation; per-operation source cleanup
  separate from document-owned delivery lifetime). The second review
  correction (`baa894b58`) makes verified selection explicit/engine-backed
  (never inferred from provider availability; `reviewed_selection_missing`
  when unselected) with one authoritative selection decision across capture,
  readiness, display, direct helpers and legacy paths, and stops warm repeated
  hashes on operation cancellation without invalidating prior observations or
  sibling entries. Fixes ordinary macOS document-helper node selection and
  node-scoped declared decimal scale
  (`BUG-091`, `BUG-092`), exercises UIKit export-eligibility/PDF-share/print
  refusal without adding iOS CSV UI, and preserves the Windows `serve`
  reviewed-generation boundary. Public v3 activation, writer, native
  verification presentation and WPF changes remain inactive; `BUG-089`/
  `BUG-090` are fixed on this branch and `BUG-093` records the separate
  pre-existing resolver fallback; `BUG-073`/`BUG-079`/`BUG-080` remain open.
  Verification at `baa894b58`: native macOS full smoke 81 PASS/0 FAIL, iOS six
  suites 275/0, complete iOS unit target 179 total (164 pass/0 fail/15 skip),
  macOS six suites 259/0, macOS D3B 205/0 and D3C 141/0, Linux Debug/ASan
  shared 24/1,515 + D3B 205/0 + D3C 141/0, clean Linux full gate 138/138
  (build 5951, dirty=false), Windows fresh build 138 executables + smoke/six
  suites + D3B 205/0 + D3C 141/0 + normal harness-absent check green at
  hash-verified `baa894b58`; details and
  limitation/performance evidence are in the PR and private correction
  reviews.
- **R1.0D3E open the last successful local result (review-ready on branch
  `feat/r10d3e-open-last-successful`; base merged master `250eb7e92`; PR open,
  not merged).** Extends Windows WPF cold open to display the last verified
  local publication through existing `serve` `node-result`/`export`, with
  neutral cached status, localized first-use Refresh guidance and explicit
  refusal for damaged or incompatible publications; preserves offline reopen
  and fixes AppKit's damaged app-owned cache classification (`BUG-099`).
  UIKit adds regression coverage for verified empty reopen, first-use Viewer
  guidance and definition-only Save. No persistent format, protocol, public
  receipt-v3 activation, automatic refresh or cache sharing changes; UI-104
  remains partial and UI-114 proposed. Merged in PR #162 at `db55984a4`;
  verification and private evidence are in the PR.
- **Export correctness and Windows alignment (review-ready on branch
  `fix/export-correctness-contract`; base merged master `db55984a4`; PR open,
  not merged).** Direct result exports require positive evidence of an eligible
  execution across every registered data and rendered format: never-executed
  reports refuse with stable `not_refreshed` / `node_not_refreshed` reasons and
  localized Refresh guidance before payload or destination changes; successful
  zero-row results export normally; populated, reviewed, legacy, session and
  verified paths are preserved; `json-report` keeps the node restriction.
  `BUG-101` records the confirmed defect, `BUG-100` its branch fix, and
  `BUG-102` the fresh Windows profile cache-root creation fix and `BUG-103`
  the 8.3 short-path comparison fix exposed by the refreshed engine; the
  Windows CI engine pin is refreshed to the CI-only prerelease
  `ci-windows-engine-758ad693` built from `758ad6930` (engine 9.1 r5986,
  earlier assets intact). No persistent format, D4 activation or new CI
  infrastructure.
- **Reliability sequence (intended order, not authorization).** R1.0A SQLite read
  failures and row-count integrity (`BUG-074`, `BUG-075`) merged in PR #140;
  R1.0B schema validation and complete error propagation (`BUG-076`, `BUG-077`,
  `BUG-078`) merged in PR #141; R1.0C receipt v3 architecture and compatibility
  specification (`DESIGN-014`, `DESIGN-015`, `DESIGN-017`) merged in PR #142 at
  `f5aebeb0b` (revision 3 clarifications merged in PR #143 at `34c35e383`;
  proposal awaiting owner approval); R1.0D1 streaming SHA-256 component merged
  in PR #143; R1.0D1.5 Architecture Decision Records and independent receipt
  conformance fixtures/checker merged in PR #144 at `3f1349302`
  (documentation/fixture-only); `BUG-083` owner-private managed result storage
  merged in PR #145 at `282a9b55e`; PR #147 merged BUG-086 private-storage
  descriptor fix at `154235ac0`; R1.0D2A receipt v3 metadata infrastructure
  merged in PR #146 at `8a3ae9103` (metadata only); R1.0D2B verified-result
  ownership/content verification merged in PR #148 at `301be271e` (internal
  engine path only); R1.0D3A internal availability observation/consumption
  merged in PR #151 at `bfae2a299` (base `6412be583`; implementation
  `781f0d837`, PR #151 correction/tested source `74bbd9308`, final docs head
  `4e4e1488c`; internal only, public receipt v3 reading and writing inactive);
  R1.0D3B CLI and `serve` delivery merged in PR #154 at `d6867762b` (base
  `0c090a379`; reviewed head `db36ca439`; tested source ancestor `cb0ab5f7e`;
  test-only provisioning, public v3 inactive); R1.0D3C shared
  execution-definition/compatibility/provenance and guarded save/restamp
  merged in PR #155 at `02ac9a19b` (base `d6867762b`; tested correction source
  `c95fa847b`; public v3 and native activation still inactive); R1.0D3D
  native selection and verified data export merged in PR #156 at
  `4d6bb8bc1` (base `02ac9a19b`; internal/test-only
  provider, no public v3 activation); R1.0D3E open the last successful local
  result merged in PR #162 at `db55984a4` (base `250eb7e92`; existing verified
  cache rendering on all native viewers, no public v3 activation);
  export correctness and Windows alignment review-ready on
  `fix/export-correctness-contract` (base `db55984a4`; deterministic export
  eligibility and refreshed CI engine pin); R1.0D3 remaining native consumption
  and
  public activation prerequisites; R1.0D4 gated
  writer/commit activation; R1.0D5 derived layout identity and safe withdrawal;
  R1.0D publication content integrity implementation (`BUG-073`, `BUG-079`,
  `BUG-080`, `BUG-084`) with the D1 digest component independent and required
  readers/verified consumption before gated v3 writer activation (no permanent
  dual-write); R1.0E pinned verification and durability/performance acceptance
  bounded around credible failures (`DEBT-016`, `DEBT-017`); R1.1 independent
  numerical expected answers; R1.2 relational and reporting correctness; R1.3
  expanded fault injection and recovery bounded around credible failures
  (speculative recovery scenarios deferred); 3E.3C field-type and storage
  architecture. Each stage needs a separate assignment and owner approval.
  Approved directions (D1–D4) are recorded in
  `docs/project/design/MAD_RESULT_INTEGRITY.md`; R1.0C revision-3 proposals
  (receipt v3 identity/context/metadata/associations, whole-file SHA-256,
  verified-result ownership, commit/lock semantics, verification states/delivery,
  save/restamp, private context, three historical categories/snapshot
  requirements, per-consumed-entry layout identity, parameter UX and D1–D6
  activation sequence) are in `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §11
  and are not approved.
- **Capability coverage inventory.** `docs/project/registers/UI_COVERAGE.md`
  records platform coverage and gaps (for example iOS composition authoring,
  classic-composition viewing/refresh, typed parameters, MADQL authoring, export
  formats, refresh cancellation, verification labelling and selected-result grids);
  an inventory entry is not a task and does not authorize implementation.

Candidates are evidenced directions awaiting scope approval, not self-starting tasks:

1. **3E.3C.1 SQLite ownership — all targets.** Ownership evidence now identifies
   bundled SQLite 3.53.3 across targets, the separately loaded macOS system library,
   CLI SDK-header skew, flags, features and handle ownership; any vendor/flag/linkage or
   header cleanup awaits owner approval.
2. **3E.3C.2 Field types and storage.** Acquired values, explicit interpretation,
   typed comparison, cache encoding, receipt versioning and canonical export; preserve
   precision, temporal semantics, offsets where applicable and offline results.
3. **3E.3D.1 Local organization and independent invalidation.** Separate acquisition,
   report organization, pagination and appearance dependencies; regroup materialized
   fields offline when safe and explain when new acquisition is required.
4. **3E.3D.2 Sampled preview.** Eligible fields under explicit row/byte budgets, sample
   storage separate from verified results, clear labels for sample counts/totals and
   opt-in large binary values.
5. **3E.3D.3 Persistent preview.** AppKit and WPF docked/separate preview preserving UIKit
   navigation, zoom and fast mode switching; only the latest preview may update the
   screen and its source must show verified/sample/placeholder state.
6. **3E.3E Expressions.** Typed formulas and conditional formatting with defined row,
   group, page and report evaluation contexts (DESIGN-004, DESIGN-007).
7. **3E.4 Generated layouts.** Printable bounds, wrapping and pagination without losing
   manual placement or the 11-column overflow case (DESIGN-005).
8. **3F Data grid.** Bounded grid over a reviewed result, comparing alternate sorting
   before adding indexes (DESIGN-006).
9. **3G MADQL exchange.** User-controlled MADQL round trips and the two-database
   acceptance demonstration.
10. **Scheduling review.** Derived layout cache work merged in PR #133
    (`docs/project/design/MAD_LAYOUT_CACHE.md`; DESIGN-013 resolved, BUG-065/066
    fixed). Visible-page aggregate scheduling merged in PR #135 at master
    `e53dd9c02` (`BUG-068` fixed and moved to `BUGS_FIXED.md`; `DEBT-015` records
    the measured serial-worker head-of-line blocking and obsolete worker
    computation). Do not ship further scheduling changes before the owner's
    `DEBT-015` cancellation/prioritization decision.

### Wishlist pilot candidate (2026-12-29)

- [TODO.md §7 Extensibility](TODO.md#7-extensibility) keeps the data view and
  data explorer visible alongside charts, data labels, database/export support
  and a future plugin system;
  [§8 Connection Setup & Refresh for Shared Reports](TODO.md#8-connection-setup--refresh-for-shared-reports)
  describes opening and refreshing a shared report.
- Proposed pilot: a recipient opens a shared report on another machine, sets up
  access and refreshes without copying the designer's environment. It should
  include localized guidance for missing drivers, authentication and successful
  login with denied table access, plus safe support details.
- This is a pilot candidate only: no new deadline, plugin design or approved
  implementation stage. Existing gates, owner decisions and sequencing are
  unchanged.

### Owner decisions

Michael retains architecture and merge authority. Decisions that block or reshape the
candidates:

- Result integrity (DESIGN-014/017; R1.0C design revision 3 §11): approve the
  receipt v3 revision-3 schema (including canonical serialization and opaque
  source identities) and whole-file SHA-256 binding, accelerated
  SHA-256 backend/linkage stance with `MADSHA256` fallback, engine-owned
  verified-result ownership/platform adapters, receipt commit authority/lock
  discipline/failure reporting, verification states/delivery guarantees and
  performance budgets, private cache/context binding and explicit sharing,
  immutable receipts/no-restamp save/edit/promotion semantics (`BUG-084`),
  legacy/unverified surface policy (D5), derived-layout per-consumed-entry
  content identity, separate version boundaries/parameter UX and the error/
  machine contracts (including root-vs-node composition semantics). R1.0C
  recommendations are proposals awaiting approval; approved D1/D3 directions are
  recorded in `docs/project/design/MAD_RESULT_INTEGRITY.md`.
- Compatibility baseline (DESIGN-015): decide when the storage/field-type
  architecture is stable enough and approve the supported containers, store
  revisions, receipt versions, logical field-type contracts, snapshot
  representations and migration/refusal matrix; no current revision is designated.
- Historical report snapshots (DESIGN-016): decide whether and when to pursue the
  recorded proposal and its format/consent/confidentiality/compatibility rules.
- SQLite vendor/linkage/flag changes, if the ownership evidence justifies them.
- DESIGN-008 temporal/type fidelity contract; DESIGN-003 financial decimal mappings;
  DESIGN-011 group hierarchy/detail ordering; DESIGN-010 UIKit result trust boundary;
  DESIGN-012 aggregate authoring surface.
- DESIGN-004/007 formula representation and conditional appearance; DESIGN-005 generated
  overflow policy; DESIGN-006 bounded grid contract; DESIGN-009 arrangement persistence.
- Decide whether to update or pin GNUstep libobjc2 so `@synchronized` initializes its
  hidden-class mutex before publishing it (`BUG-071`); requires separate runtime
  reproduction/patch and approval.
- Decide whether to add safe in-flight cancellation and/or prioritization for the
  merged visible-page scheduler (`DEBT-015`); any bounded scheduling strategy for
  expensive first-page aggregates must avoid shared mutable renderer state across
  queues and added stalls on every open.

### Proposals

- Prefer one canonical shared-engine implementation; add platform adapters only for
  genuine platform needs.
- For any storage or scheduling proposal, measure against an unchanged baseline on
  realistic large fixtures, preserve offline results and the previous valid publication,
  and provide a compatibility and rollback path.
- Keep PR evidence private and sanitized, bound to the tested head, with one CI snapshot;
  report failures, skips and platform limitations honestly.

### Platform coverage

| Platform | Surfaces and verification | Current focus |
|---|---|---|
| iOS/iPadOS | UIKit Designer/Viewer; simulator suites and native interaction evidence | Preserve ordinary reporting, nested scrolling, zoom, gestures and bounded memory; composition authoring/navigation, explicit Save As/recovery, typed parameters, MADQL authoring and non-PDF exports are recorded gaps in `UI_COVERAGE.md`. |
| macOS | AppKit Designer/Viewer, native CLI; Xcode workspace suites | Print/export, Viewer navigation, composition authoring/per-node reports and layout-dependent rendering share engine contracts. |
| Windows | WPF Designer/Viewer, `.NET` client, headless engine/CLI; isolated GNUstep/Clang source build and Windows workstation UI checks | Keep provider/transport, serve and WPF preview behavior aligned with the shared engine; composition authoring is implemented; numeric-format/aggregate inspector gaps are tracked. |
| Linux | Headless engine/tests/CLI in the pinned Docker toolchain | Linux suites are the arbiter of headless behavior; full source build is the PR-time gate; no native Designer or Viewer exists on Linux. |

### Route to retained work

| Retained concern | Read first | Track |
|---|---|---|
| Field types and exact values | [ARCHITECTURE.md](../ARCHITECTURE.md), `mad-types`, DESIGN-008 | 3E.3C.2 |
| Driver fixes | `mad-driver`, `mad-test-lab`, framework suites | 3E.3B follow-ups, 3E.3C.2 |
| Independent invalidation | `mad-reporting`, `mad-cache`, ARCHITECTURE | 3E.3D.1 |
| Local grouping | DESIGN-011, `mad-madql`, `mad-reporting` | 3E.3D.1 |
| Sampled preview | [STATUS.md](../STATUS.md), `mad-performance` | 3E.3D.2 |
| MADQL | `mad-madql`, public MADQL spec, DESIGN-011 | 3E.3D.1, 3E.3E, 3G |
| Expressions | DESIGN-004/007, `mad-report-element` | 3E.3E |
| Data grid | DESIGN-006, `mad-performance` | 3F |
| Result integrity and receipt contents | [MAD_RESULT_INTEGRITY.md](../design/MAD_RESULT_INTEGRITY.md), [MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md](../design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md), DESIGN-014, `mad-cache`, `mad-engineering-review` | R1.0A–R1.0E, R1.3 |
| Capability coverage and platform parity | [UI_COVERAGE.md](UI_COVERAGE.md), `mad-ui-coverage` | Cross-cutting governance |

Update this snapshot through `.claude/skills/mad-continuity/SKILL.md` as substantial PRs
land; keep detailed evidence in the registers or private review material, not here.

---

## The core task

**Define the `.mad` document.** What it is today, what it should be, what travels with it,
and how a reader on another platform opens it. Every other track in this file is either a step
toward that or an instrument for seeing it.

The user's words:

> *"The core task is to define this `.mad` document; we also need to define the files related
> to it... all the caches that are built... we need to understand what it is, and then define
> what it will be, and then make it portable. Rebuilding static libraries at this point doesn't
> get it closer to it."*

Two consequences reorder the whole plan:

- **The macOS library builds are not on the path.** Deferred 2026-10-01; Track 2 records why
  the deferral costs nothing.
- **The `mad` CLI is the instrument, not the product.** It does not ship. It exists so the
  document can be read, exercised and tested with the app out of the way — which makes Track 3
  a means and Track 4 the end.

---

## Where the project stands

Recorded so the plan can be read cold.

**The repository is clean and backed up.** `master` is at `c6e5cab0f`, pushed. Track 1's fixes
and Track 2.1's reconciliation have both landed on it, and the two merged working branches have
been deleted.

**The tree builds and the suite is broad.** `MAD Designer` builds. 885 test methods across 11
suites, with `MADMySQL` and `MADTdsClient` carrying live suites that skip when no server is
reachable. Both a MySQL and a SQL Server instance are available for live work, and the `mad`
CLI can drive a report without the UI.

**The format is already measured.** `MAD_FORMAT.md` describes the container, the store and the
hazards from the two shipping samples, and states the normative target. What it treats thinly
is the companion files — Track 4.1.

**The registers are in much better shape than their headline counts suggest.** `BUGS.md` holds
76 entries; 56 are fully fixed. Of the 20 that are not, **12 are documented deliberate
non-defects** — load-bearing shapes recorded so nobody "fixes" them. That leaves roughly four
genuinely open defects, all listed in Track 1.

---

## Track 1 — Close the real bug backlog — **done 2026-10-01**

Kept here because the evidence is worth being able to read without going to git. The full
record, with tests, is in `BUGS.md`.

### 1.1 SQL Server loses every modern date/time value — **done 2026-10-01**

`DATE`, `TIME`, `DATETIME2` and `DATETIMEOFFSET` came back as `[NSNull null]`. Only the column
*type* had been corrected; the values were dropped. This was the worst remaining defect because
it is silent data loss on a shipped driver.

The values are now fetched. The fix is smaller than it looked: these type codes need **no bind
array at all**. freetds keeps each value in the row buffer already decoded into its own internal
layout, and `dbanydatecrack()` — handed that buffer plus the column's own type code — does the
rest. Binding would have copied a *converted* layout somewhere else and then cracked the wrong
thing.

Doing this surfaced a second, older defect in the same freetds record: the classic `DATETIME`
and `DATETIMEN` cases were adding a month that freetds had already applied, so every SQL
`DATETIME` came back a month late and December came back a year late. That is fixed too, by the
same live tests. `SYBDATETIME4`'s base-date arithmetic is newly recorded as open.

`BUGS.md`, MADTdsClient, **Fixed**; tests `testSelectModernDateTimeTypes`,
`testSelectModernDateTimeTypesNull`, `testSelectClassicDateTimeKeepsItsMonth` (live).

### 1.2 The `MADDataTableFast` row counter — two documents disagree — **done 2026-10-01**

The two documents were `BUGS.md` and `BUGS.md`. The older entry, under *Already fixed (for
reference)*, still read "Fixed for the reload path; the in-memory path is still open" and asked
for the caller audit; the newer entry in the `MADSqlite3` section reads **Fixed** at `850c32f51`
with four tests, and that is what the architecture report's Revision 5 is describing. So the
report was right and the stale document was the older `BUGS.md` entry.

The code settles it: `-dropTableName:` (`MADDataTableFast.m:887`) and `-deleteAll` (`:904`) zero
the counter, `-vacuumCacheDb` (`:868`) deliberately does not, and `-removeAllObjects` (`:756`)
does. `-numberOfRows` / `-count` returning the ivar rather than querying the file is the design —
`-recountRows` is the reload path's check, not a per-read cost.

Corrected the stale entry's status and `Now:` line to point at `850c32f51`, so the register no
longer contradicts itself. No code changed; nothing was open.

### 1.3 The MySQL `MADDataTypeMySQL` mapping — **done 2026-10-01**

Two mappings were a standing "deferred". Both are now decided and written down.

`MYSQL_TYPE_TIME` **is corrected** to `MADDataTypeTime`. The mapping was live
(`MADDatabaseMySQL.m:247`) and wrong in a way that showed: `MADMySQLFetch+DataTable.m:431` builds
the value from hour/minute/second alone, so the `NSDate` carries the calendar's default date,
and `dateTimeformatter` rendered "1/1/01, 1:45 PM" for a pure clock. `MADDataTypeTime` is not a
dormant case — the SQL Server driver has produced it for years and its live suite asserts it —
so the clock-only branch is already exercised. Test flipped: `MADMySQLTests.m`.

`MYSQL_TYPE_NULL` **stays `MADDataTypeNumber`**, and now says why. `MADDataTypeNull` is the
*binding* null (`MADDatabaseDataBinding` for null parameters, `MADQuery+Sqlite3.m`), not a
column type, and it has no schema display case, so it would render as "Type 24". A NULL-typed
column can never hold a value, so the mapping only picks a schema label and a formatting branch.

`MADMySQL` suite: 58 tests, 0 failures.

### 1.4 Unblock `MADTestReportFormatter` — **done 2026-10-01**

The recorded reason was wrong. The test was said to be blocked until the Core Data model went
into a build phase; `MAD.xcdatamodeld` has been in the `MADTests` Sources phase all along, and
`MADCoreDataModelTests` has been loading `MAD.momd` from the test bundle for as long as it has
existed. So the item was not "solve the model" — the model was already solved, and what was
left was a fixture that had never run.

Reviving it took four independent fixes, recorded in `BUGS.md` under *Test infrastructure*:

- A `MADTestReportFormatterDocument` double, because the test cast a plain `RptqDocument` to
  `MADocument *` and the formatter reads `-filename` and `-database` off it. A real
  `MADocument` cannot stand in — opening one unarchives a `.mad` the app's create path makes.
- The model loaded from the test bundle rather than the framework bundle, which has no
  `MAD.momd`.
- A parent context, because every `Rptq` class sets its required `identifier` in
  `-awakeFromInsert` only when `managedObjectContext.parentContext` is set.
- Saving before formatting, because `MADSectionsLayout` fetches sections as dictionaries and a
  dictionary-result fetch is answered from the store.

Two more were about modelling the cache rather than Core Data: the group value has to be keyed
by `MADSectionGroupLayout -safeSortKey`, and each row needs a `MADIdentifierROWID`.

**This unblocks more than the test.** It is the first proof that a document's section tree can
be built, saved, fetched and formatted headlessly — which is the shape `MAD_CLI.md` §5.1 needs
from the CLI, and the same constraint the test suite had already hit from the other side.

**Found while doing it:** `MADSectionGroupLayout` segfaults on a group whose field has no query
table — it hands nil to `CFNumberGetValue` at `:43`, `:46`, `:49` and `:58`. The test host died
rather than the test failing, which is how it surfaced. Recorded in `BUGS.md` as **still open**:
wiring the fixture past it was the right call for this item, but *what the layout should do*
with a group it cannot place is a behaviour decision that has not been made.

`MAD` suite: 175 tests, 0 failures.

### 1.5 The `"<null>"` / `"<NULL>"` string hacks — **done 2026-10-01**

The user's own description: "clearly a hack on my part, and should be addressed", qualified by
"while it may not be perfect, it's also not an accident."

So these were fair game, but only with the consumers understood. The audit sorted the hits
into three kinds, and only the first was a defect.

**The sentinel round-trip was already broken.** `RptqDocumentElement -formattedString:forValue:`
guarded with `if (!value)`, which misses `NSNull` — an object, and truthy. A NULL read from a
source database arrives as `NSNull` (that representation is deliberate and stays), so it fell
through to the branches, whose text paths all end in `-initWithFormat:@"%@"`. `[NSNull
description]` is `"<null>"`; a NULL therefore printed on the report as the literal text
`<null>`. The date branches had no guard at all and printed the epoch.

The four callers that were meant to undo this compared against `MTNullIdentifier`, declared
`@"(null)"` — *parentheses*, the way a nil pointer formats, not the way `NSNull` does. The
comparison was never true. The constant was dead from the day it was written; the one string
that could have matched it is real data spelling `(null)`, which it would then have blanked.

Fixed at the source, where the other `NSNull` case in this family
(`MADQueryCacheSelectGroupKeys`) was already fixed: the guard now covers `NSNull`, the four
comparisons are gone, and so is the constant.

**Left alone, and recorded.** The SQL `NULL` keyword sites stay — they are the keyword, not
a string standing in for a value. And `MADQueryValueFromFieldController`'s picker label
`"NULL"` is a string that does reach SQL, but it is display text the selection handler copies
into a value field, and the correct answer — `IS NULL` — needs the operator enum, the SQL
builder and the UI together. Recorded in `BUGS.md` as **still open**; it is a product decision.

`MAD` suite: 176 tests, 0 failures.

### Deliberately not in Track 1

The 12 documented quirks. Each already carries an in-code comment naming the callers that
depend on it. They are recorded correctly and changing them would break working behaviour.

---

## Track 2 — The build wiring — **deferred 2026-10-01**

**§2.2 and §2.3 are deferred — the user's decision, 2026-10-01.** The macOS builds are not
wanted yet ("we will build for MacOS later"), and the declarative build system is agreed to
be important but not now ("we will also put off the declarative build system, though I
believe it's important. This info should be stored in a plist or something"). Both are
recorded in `TASKS.md` §6, so the deferral is a tracked intent rather than a dropped thread.

**The user's reason, and it is the right one:** rebuilding static libraries does not move the
core task forward. Nothing in Tracks 3, 4 or 5 needs a macOS slice.

**This track does not gate anything.** The claim in the original heading — "gates Tracks 3 and
4" — was written before `CLI/build.sh` had been read. Track 3 builds and runs entirely on iOS
Simulator artifacts. If anything the dependency runs the other way: Track 5.1's decoupling is
what a native macOS binary is actually waiting on.

This is `LIBRARIES.md` §7, minus the pruning.

**The finding is good news.** Five of the eight library rows need only *wiring*. macOS slices
for bzip2, libarchive, openssl, libpng and freetds already exist on disk. They are unreachable
by construction: there are 10 `LIBRARY_SEARCH_PATHS[sdk=iphoneos*]` arms and 10
`[sdk=iphonesimulator*]` arms, and **zero** `[sdk=macosx*]` arms. (The 84 `sdk=macosx*` hits in
the project files are all `CODE_SIGN_IDENTITY`, `PROVISIONING_PROFILE_SPECIFIER` and
`DEVELOPMENT_TEAM` — signing boilerplate, not library paths.)

§2.1 then clarified what "wiring" has to mean. The slices are not merely unreachable through a
missing setting: the file references themselves are not SDK-conditional, so adding the
`[sdk=macosx*]` arms would not have been enough to link them. See §2.1.

**There is a second `Compressor` checkout on the desktop.** A separate checkout outside this repository is a
standalone git repository last touched June 2025; the tree in this workspace is the newer of
the two (it carries `gettext`, `libffi` and `sqlite3` build outputs the desktop copy lacks, and
`build_sqlite3.sh` as of 2026-10-01). Which archive actually went into the last shipped build
is not answerable from here and does not need to be — but it is why the desktop copy should not
be deleted without asking.

### 2.1 Reconcile the Xcode references — **done 2026-10-01; the third bullet is done 2026-10-04 by the XCFramework rewiring**

Two of the three bullets landed:

- **Done.** The three dangling references are deleted — `MAD`'s `libct.a` and `libsybdb.a` at
  `../opt/lib/freetds/`, and `Scrimpter`'s `MADDataStructures.framework` at
  `../MADDataStructures/build/Debug-iphoneos/`. They linked anyway, because `ld` falls back to
  `LIBRARY_SEARCH_PATHS`; MAD's two were confirmed unneeded first with `nm -u` on the built
  framework.
- **Done.** The search paths naming directories that were never created are deleted:
  `MADMySQL`'s base value (`openssl/lib/iOS`, where the real path is `openssl/iOS/lib`) and the
  MAD Viewer target's five dead entries and duplicated `$(PROJECT_DIR)`.
- **Done 2026-10-04.** The third bullet could not be done as written — `[sdk=macosx*]` arms and
  `SUPPORTED_PLATFORMS` do not work from here, for two independent reasons: every framework sits
  on `MADFoundation`, whose `MADApplication.h:13` imports UIKit, and
  `PBXFileReference.path` is not SDK-conditional, so the arms would still hand the linker an
  iOS file. The Compressor rework closed it the way this section said it should: every consumer
  now links an XCFramework whose slice the toolchain picks, the SDK-conditional search-path arms
  are deleted everywhere, and the matrix builds macOS slices for every library. The
  `SUPPORTED_PLATFORMS`/UIKit half remains blocked, as noted in `BUGS.md`.

**Found on the way:** the MAD Viewer target has not built since `09e0e7b8d`. Its
`CODE_SIGN_ENTITLEMENTS`, `GCC_PREFIX_HEADER` and `INFOPLIST_FILE` all pointed into the
`MADStack/` directory that commit deleted. They now point at the viewer's own files under
`Targets/MADViewer/`, which carries the build as far as the link step — where it fails on seven
classes belonging to the Designer target. What the stand-alone viewer should be is a product
decision; recorded, not patched.

Both are in `BUGS.md` under *Build wiring*.

**This removes references, not libraries.** The standing constraint holds: nothing on disk is
deleted until the replacement builds every combination.

### 2.2 The two real builds — **in progress since 2026-10-04**

zlib/macOS and mysqlclient/macOS. Five rows are already built; these two are not.

Resumed by the user as part of the Compressor rework: the new matrix builds every
platform for every library, so these two rows arrive with Phase 4 (the openssl/macosx
slice already builds, because the mysqlclient recipe's native host-tools stage needs it).

### 2.3 The declarative build system — **in progress since 2026-10-04**

`Compressor/matrix.conf`, `Compressor/build.sh`, per-library `manifest.json`, and an XCFramework
as the single artifact Xcode links. Kept as a third entry point alongside the existing scripts
until trusted. The `manifest.json` is what makes "which flags built this?" answerable — today
that question can only be answered by disassembling the archive.

Resumed by the user as part of the Compressor rework; `TASKS.md` §6 carries the phase
checklist. Worth keeping from the deferral exchange: the user's instinct was that
"this info should be stored in a plist or something" — which is precisely what the
`manifest.json` is, so the design as written already answers the concern that prompted it.
The per-library manifest was built **first**: it is what makes every other piece of the
matrix checkable rather than merely runnable.

The XCFramework is still the answer to §2.1's third bullet. That finding does not expire with
the deferral — `PBXFileReference.path` names an iOS slice directly, so no search path can fix
it whenever the macOS work is picked back up.

### 2.4 Prune last

Only after the matrix builds every row **and** the app builds and its tests pass against the new
artifacts. One commit per item, with the matrix diff in the message as evidence.

---

## Track 3 — The headless CLI (the instrument)

**The CLI does not ship.** The user's decision, 2026-10-01:

> *"the CLI isn't going to be shipped (least not now, it's only for our understanding of how
> the software works, and testing)."*

That settles `MAD_CLI.md` §8.1 — it is a developer tool — and with it several questions that
were only hard because shipping was assumed: no signing, no notarisation, no installer, and
`--credentials user:pass` may take a plaintext argument.

> **Superseded (2026-12-14):** The CLI now runs on macOS, Linux and Windows and is
> part of the 0.8.0 release; `--credentials user:pass` was removed in Stage 1.2
> (passwords are never accepted in argv). See the status note at the top and
> [`docs/developers/cli.md`](../../developers/cli.md).

**Why it comes first anyway.** It is the only way to see the document with the app out of the
way. `mad inspect` already reads the container and the store as raw SQLite — no Core Data, no
UI — which is precisely the reader `MAD_FORMAT.md` §7 asks a second platform to be able to
write. So the CLI is not a detour from the core task; it is how the core task gets checked.

**Track 2 does not gate this track.** `CLI/build.sh` builds `mad` for the **iOS Simulator** and
runs it on the Mac through `xcrun simctl spawn`, linking the existing frameworks and the existing
iOS static libraries unchanged. The macOS slices are only needed for a *native* macOS binary,
and what blocks that is Track 5.1.

**The track is smaller than it reads.** `CLI/Source` is 1011 lines and the entire unimplemented
surface is two entries, both greppable as `"not implemented yet"`:

- `schema` — the whole of `MADCLIUnimplemented.m` (15 lines).
- `refresh --rows N` — rejected at `MADCLIRefresh.m:17`.

`inspect` (115 lines), `query` (36), `refresh` (54) and `export` (66) are real implementations
that open a document and do the work. So §3.2 below is as much a description of what exists as
a specification of what to build.

### 3.1 Phase 1 — prove the path — **done 2026-10-01**

**All four runs pass, on both samples, first time, with no code changed.** The headless path had
never been exercised end to end before; it works.

| # | Run | London | Music |
|---|---|---|---|
| 1 | `mad inspect` | 6 members, 41 sections, 25 elements | 6 members, 29 sections, 10 elements |
| 2 | `mad query` | 6-table join, `WHERE "Customer0"."City" = 'London'` | 4-table join |
| 3 | `mad refresh` | **76 rows, 0.02 s** | **3503 rows, 0.10 s** |
| 4 | `mad export --out` | 5 pages, 43 KB | 77 pages, 354 KB |

The London PDF was checked for content, not just for existing: it carries the real chinook
data — *"Sales Report"*, customer Phil Hughes, invoice #335, R.E.M.'s *The Wrong Child* at
$0.99. The text predicate is what makes this meaningful: run 2 emits
`WHERE "Customer0"."City" = 'London'`, and run 3 is the first proof that a headless refresh
executes it correctly. Both halves of the literal-quoting fix (`0c187aca3`) are confirmed live.

**One false alarm, worth knowing about.** `file` reports Music's export as 8 pages where `mad`
says 77. `mad` is right — the PDF has 77 `/Type /Page` objects and a root `/Count 77`; `file`
takes one node's `/Count` out of 13 nested page-tree nodes. Do not use `file` to check page
counts on these.

Four runs against the two shipping samples. Each was an acceptance test; nothing broke. The
runs as written, for the record:

| # | Run | What it proves |
|---|---|---|
| 1 | `mad inspect` on London and Music | the container and the store read without Core Data |
| 2 | `mad query` on both | the query model loads headlessly |
| 3 | `mad refresh` on **London first**, then Music | the data path, end to end |
| 4 | `mad export --out` | a PDF produced from a headless run |

London goes first in run 3 because its driver is **Sqlite 3** over a local `chinook.sqlite3`:
no server sits in the path, so a failure is the code's rather than the network's. Music is the
control.

Precondition: `xcrun simctl spawn booted` wants a booted simulator. `CLI/build/mad` is already
built.

**Do not do §3.4 first.** Moving `MADOperationRefresh` into `MAD` is housekeeping with a working
workaround — `CLI/build.sh`'s `REFRESH_SOURCES` reaches across the target boundary and compiles
it today. Reorganising before the runs have said what shape the code wants is the wrong order.

### 3.2 Phase 2 — close the surface — **done 2026-10-01**

`mad schema`, and `refresh --rows N`. Both landed and both are verified against the samples.

**`schema`** was the only stub verb (`MADCLIUnimplemented.m` held nothing else, and that file is
now deleted). It reads the snapshot stored at creation time out of the store's own `Rptq`
entities — `RptqDocument` → `RptqDatabase` → `RptqDatabaseSchemaTable` → `RptqDatabaseSchemaField`
— and prints the driver, the tables sorted by name, and each table's fields with their display
type and a `pk` marker. It needs no credentials and no database, because it is not a live read.

```
London.mad
  schema 1   Sqlite 3
  tables     11
    Album (3 fields)
      AlbumId  Integer  pk
      Title  String
      ArtistId  Integer
    …
```

**`--rows N`** caps the query rather than the fetch: it sets `MADQueryFull.limitResults` before
the refresh runs, so the SQL carries a real `LIMIT N` instead of pulling every row and discarding
the surplus. `refresh --rows 7` returns 7 rows; no flag returns the full 76 (London) / 3503
(Music). The cap is the SQL limit, so the cached `.maddb` afterwards holds N rows — a refresh
replaces the cache, it does not preview alongside it.

### 3.3 Phase 3 — make the CLI the document's spec — **done 2026-10-01**

`mad inspect` now reports the companion files, grouped by extension, with a per-kind description
and a per-file listing under `--verbose`:

```
  cache       7308922102201200 (6 files, 402.7 KB)
    madac 4 files  320.0 KB  rendered-page cache
    maddb 1 file   80.0 KB   row data
    mdcache 1 file   2.7 KB   virtual-table index
```

The directory is located with the app's own rule — `MADURLFactory
newURLCacheFilesDirectoryForFilename:` — rather than re-derived, so the CLI cannot drift from the
app's idea of where the cache lives. A subdirectory is skipped (a manual backup is not part of
the footprint), and an un-refreshed document reports `cache none`.

This is the first time the companion files have been *reported* rather than measured by hand, and
it immediately makes Track 4.1 concrete: Music's cache is 15.0 MB and every byte of it is
`.madac`; London's is 402.7 KB and 79% `.madac`. The two render-cache layout identifiers
(`1138777405839048766` and Music's own `14013296909766`) are now visible side by side instead of
inferred from a directory listing.

The success criterion for this track — **`mad inspect` can state everything `MAD_FORMAT.md`
claims, from a file, without the app** — is met for the container, the store, the members, the
WAL/SHM and the companion files. The one claim `inspect` does not yet state is the store's
*schema*, which is `schema`'s job, not `inspect`'s; the two together cover the document.

### 3.4 Move `MADOperationRefresh` into the `MAD` framework — **coupled to §5.1**

`MADDesigner/Source/MADOperationRefresh.m` — 131 lines, zero UIKit symbols, importing only
`MADAPI`, `MADFoundation` and `MAD`. It is already the CLI's refresh verb; it is merely in the
wrong target. The two `Reload` operations stay behind in the app.

The workaround is visible in `CLI/build.sh`: its `REFRESH_SOURCES` list reaches across the
target boundary and compiles `MADOperationRefresh.m` and the two `MADOperationRefreshInitial*`
files straight out of `MADDesigner/Source`. So the CLI works today.

**Why it is not plain housekeeping.** The refresh *chain* has to reach the concrete drivers:
`MADOperationRefreshInitialize` imports `MADDatabase+Constructor`, and that file (and its
sibling `MADDatabaseConnection+Constructor`) import all three drivers —
`<MADSqlite3/MADDatabaseSqlite3.h>`, `<MADMySQL/MADDatabaseMySQL.h>`,
`<MADTdsClient/MADDatabaseSQLServer.h>`. That is why refresh was kept in the app target, which
links everything. It is also why this is half-resolved already: the `Constructor` files live in
`MAD`, and `MAD.framework` already links `MADSqlite3`, `MADMySQL` and `MADTdsClient`, so the
mechanical move would compile. But it would re-assert the cycle the drivers already form with
`MAD` — they subclass `MADDatabase` (they depend on `MAD`), while `MAD`'s `Constructor` imports
them. Moving the refresh operations on top of that pile makes the seam §5.1 wants *harder* to
cut, not easier.

So do **not** move the files until §5.1's driver registry exists; then the move and the registry
are one change, and refresh constructs a driver through the registry instead of through a
`Constructor` that hard-imports them.

---

## Track 4 — The `.mad` document (the core task)

`MAD_FORMAT.md` is the definition: what the format is today, measured from the two shipping
samples; its hazards; and the normative target. This track is the work that document implies.

### 4.1 The companion files — **now fully described**

`MAD_FORMAT.md` §5 now covers all three companion kinds — `.maddb` (rows), `.mdcache` (the
virtual-table schema plist) and `.madac` (the rendered-page cache, which is itself a SQLite
database) — plus the cache directory as a unit: its `dataTableIdHash` naming, the measured
sizes, and the design rationale for why it is deliberately large (§5.1). Two things that were
open gaps are now answered, both by reading the code rather than guessing:

- **The `.mdcache` schema** is the serialized result-table metadata (`MADDataTableFast
  -copyPlist` / `-loadWithPlist:`): `name`, `columnKeys`, `columns` (a `MADDataColumn` plist
  each), `rowCounter`, `sortDescriptors`, `bulkInsertLoop`. Documented in §5.3.
- **The render cache is keyed by filename, not content.** `MADReportFormatter -layoutIdentifier`
  returns `_filename.hash` (or the override), and `MADArrayCaching` reuses the SQLite file
  whenever its table exists, with no version or content hash anywhere in the path. So editing a
  document under the same filename does not invalidate its `.madac` pages. Recorded in §5.3 and
  §8.4 as a confirmed mechanism with a still-open product decision ("should it?"), not as a
  defect to fix unprompted — the user has said the cache is load-bearing and not the pressing
  thing.

That was the whole of "understand what it is, and define what it will be" for the companion
files. What remains for the document itself is §4.2's decisions and then §4.3's v1.

### 4.2 The decisions

`MAD_FORMAT.md` §8. The big one is now decided; the rest stay open.

- **Does the store stay Core Data? — decided 2026-10-01: no.** The store moves to a portable
  SQLite file format of our own. The approach, in the user's words: keep using the auto-generated
  `Rptq` headers as-is (stop regenerating them, just use them), and write the insert/update/read
  code ourselves for the `Rptq` tables. This is a large migration — it must convert existing
  reports, so it needs its own plan and is a track on its own, not part of v1. Recorded in
  `TASKS.md` §9.
- **The byte-identical `.mad` — done 2026-10-16.** The user's requirement ("Linux and iOS
  should produce the same exact MAD file") is met and measured: `mad write --reproducible`
  writes 16,261 bytes with sha256 `09815b24…` on both platforms for the London fixture
  (16,243 / `22dd3123…` before SQL entry Phase A's store migration changed the written
  bytes), and `Linux/Tests/MADArchiveManagerTests.m` pins it. The mode is opt-in
  (`MADArchiveManager.reproducible`), ordinary saves keep the filesystem's metadata, and
  the two Linux-only defects it turned up are fixed. What remains for a later pass is a
  writer that creates a *store* on Linux — the comparison covers the container today.
- Should the thumbnail be in the document, or is it regenerable like everything else? — open,
  minor.
- Should `.mad` optionally carry the row cache, making a document openable offline elsewhere? —
  open; a new variant can be added later without breaking v0/v1.
- Should content changes invalidate the render cache? — mechanism now known (§5.3); the fix is
  cheap when it is wanted, and it is not wanted yet.

### 4.3 `.mad` v1

A fixed header outside the compression stream (`"MADFILE\0"` + version + flags) and a
checkpointed store, per `MAD_FORMAT.md` §7. Backwards-compatible by design: absence of the
magic means legacy v0, so both shipping samples keep opening. It also pays for itself — the
Music sample spends a third of its bytes on WAL.

**Part 1 — the header — done 2026-10-01.** `MADConstants` carries the magic, header length and
version; `MADArchiveManager` writes the 16-byte header on save (archive to a temp file, then
compose header + body) and strips it on open (detect `MADFILE\0`, extract from a headerless
copy). Both shipping samples stay v0 and open unchanged. Verified by a round-trip unit test and
by reading a v1 copy through both the CLI container and the app's open path.

**Part 2 — the checkpoint — done 2026-10-01.** `MADDatabaseSqlite3
+checkpointStoreAtURL:` folds the store's WAL into `analyitics` before archiving
(`PRAGMA wal_checkpoint(TRUNCATE)`, returning whether it completed). `MADocument
-writeContents:` calls it after the store save and sets `MADArchiveManager.checkpointed`, which
sets flag bit 0. If the checkpoint cannot complete (Core Data still holds the store), the archive
ships the WAL and the flag records `0`. The checkpoint status lives in the header flag, not in
`meta.plist`, because the meta plist is written before the checkpoint runs — the flag is the
authoritative record and is readable without decompressing.

Pinned by `MADSqlite3Tests testCheckpointStoreAtURLFoldsTheWal` (a WAL-mode write is folded and
the WAL reset to zero bytes) and `MADDocumentTests testArchiveHeaderRecordsTheCheckpointFlag`.

**v1 is independent of §4.2.** The header and the checkpoint are orthogonal to the store
migration: the migration removes H3 later, while v1 is identification-by-content and a
checkpoint, neither of which cares whether the store is Core Data or our own SQLite. So v1
proceeds now, and the migration is its own track (`TASKS.md` §9).

---

## Track 5 — The three seams

The project's synopsis names three things a developer should be able to extend without editing
the core: **database types**, **document element types**, and **export formats**. Today none of
the three has a seam, and this file had a plan for none of them.

### 5.1 Database types

Today the core `MAD` framework imports the concrete drivers in exactly three files:

- `MAD/Source/MADDatabaseConnection+Constructor.m` — MySQL, SQL Server
- `MAD/Source/MADDatabase+Constructor.m` — MySQL, SQL Server
- `MAD/Source/MADPrintPageElementBarcode.m` — MADBarcodes

A driver registry turns "add a driver" from *edit the core* into *add a framework*. It is also
what a native macOS build is waiting on: three of those imports lead to UIKit, which is why no
target compiles for macOS today.

### 5.2 Export formats

**Landed 2026-10-16, in the roadmap's own order: the seam, then text, then JSON and
CSV.** `<MADReportExporting>` + `MADReportExporterRegistry` are the driver registry's
shape (§5.1) — a format registers itself in `+load` and the CLI looks it up by name; the
usage text names whatever the build links. `text`, `csv` and `json` are pure Foundation
and run on both platforms; `mad export --format json` is the data contract of
`MAD_DATA_OBJECT.md` §6, `MAD_CLI.md` §8.3 now answers the shape question, and the
three formats write **byte-identical output on Apple and Linux** for the London fixture
(digests compared, `Linux/README.md` § the CLI), and `json-report` — the same schema
with the rendered report as an extra member — landed with them, built from the page
renderer's own walk (now split from its draw) so it cannot drift from what a PDF
shows. **Then HTML and the render half's move (2026-10-16).**
`MADReportFormatter` takes `id <MADDocumentRenderProtocol>` and `MADHeadlessDocument`
conforms, so there is one formatter on both platforms; the page walk moved out of
`MADPrintPageRenderer` into `MADReportPageBuilder` and the render half's reads into
`MADDocumentRenderDataSource`, so there is one walk and one set of reads. `json-report`
runs on both platforms. Two HTML formats landed with it, on the user's choice:
`html` is the facsimile (one CSS page box per page, every element positioned at its
walked frame) and `html-flow` the reflowable reading view (sections as tables). `pdf`
is on the seam too — `MADReportExporterPDF`, Apple's body, registering everywhere and
saying why off Apple — and the CLI has no local arms; its output is byte-identical
(43,177 bytes / 5 pages, `sha256 3eb2f1c4…`, before and after). The headless PDF
writer landed 2026-11-20 (`MADReportExporterPDFCairo`: Cairo + FreeType + bundled
Liberation faces; `MAD_PDF_LINUX.md`), and the currency-format divergence GNUstep's
formatter carried is closed (`BUGS.md`). The columns the formats carry are
the query's own, in the alias order the SELECT list now defines (`BUGS.md`).

`mad export` used to have one arm: PDF, behind a string comparison in `MADCLIExport.m`.
`MAD_CLI.md` §5.3 asks for a `<MADReportExporting>` protocol so `--format json` is a
*new class* rather than a new branch — the same shape as 5.1's driver registry, which is
why the two belong in one track.

The user's framing, 2026-10-01:

> *"You can also create a new export format if you want... put that in the task... export to
> text or email or markdown or any of a hundred things. That's part of the app that is supposed
> to be expandable."*

**When this is picked up, build a text exporter first.** Not because text is wanted, but because
it is the cheapest proof the seam is real: pure Foundation, no Core Graphics, and it makes the
report's *content* visible in the CLI without a PDF viewer — which Track 3.1 wants anyway. If
the seam is right, text is an afternoon; if it is not, text is where that shows.

**But not before Track 3.1.** An exporter that renders nothing because refresh is broken proves
nothing about the seam.

### 5.3 Document element types

The third seam, and the one this file says nothing about. `RptqDocumentElement` and its
subclasses are the extension point — the synopsis names static labels, data labels, aggregates
and barcode labels as the family — but nothing describes how a third party adds one. Worth a
design pass before it is worth code.

---

## Decisions the user has to make

These block work rather than being work.

| Decision | Where | Why it blocks |
|---|---|---|
| Which system owns the database password — the app's own keychain item, or the platform AutoFill / `kSecClassInternetPassword` path? | `TASKS.md` §1 | The double prompt is the symptom. `TASKS.md` §4 is blocked behind it. |
| Does the `.mad` store stay Core Data? | `MAD_FORMAT.md` §8.1 | **Decided 2026-10-01: no** — a portable SQLite format of our own, using the `Rptq` headers as-is with hand-written CRUD. Its own migration track, `TASKS.md` §9. |
| Is the render cache invalidated when the document changes? | `MAD_FORMAT.md` §5.3, §8.4 | Mechanism is now known (keyed by filename, no content hash — so a stale page is served on edit). The open part is *should it* invalidate. |
| Should the thumbnail and row cache live in the document? | `MAD_FORMAT.md` §8.2–8.3 | Decides whether every member of a `.mad` is authoritative. |
| Is `.mad` v1 worth doing? | `MAD_FORMAT.md` §7 | It is compatible, but it is a format decision. |
| What is the JSON export shape? | `MAD_CLI.md` §8.3 | **Decided 2026-10-16: both, the report half as its own format** — `json` is the data contract (schema + rows), `json-report` adds the rendered report's sections. The SELECT list's order is the column alias, sorted, so SQL/cache/exports agree on both platforms. |
| Which renderer, and in what order? | `MAD_LINUX.md` §10.2 | **Decided 2026-10-16: HTML/SVG next, PDF last** — no Linux PDF renderer, no macOS-side workers; the HTML step is also where the render half moves to Linux. |
| Is the byte-identical `.mad` a writer mode, and when? | `BUGS.md` (the `.mad` byte-identity entry) | **Decided 2026-10-16: an opt-in reproducible mode on `-archive:` (like `-checkpointed:`), landing after the export formats** — fixed mtime, fixed uid/gid, sorted member walk; ordinary saves keep today's metadata. |

Struck: *"Does `mad` ship, or is it a developer tool?"* — settled 2026-10-01; it is a developer
tool, for now.

---

## Order

1. **Track 3.1** — the four runs. Next, and nothing should precede it.
2. **Track 3.2–3.3** — close the surface, then make `inspect` describe the whole document.
3. **Track 4** — the companion files, the decisions, then v1. This is the core task; it starts
   in earnest once the CLI can show the document.
4. **Track 5.2** — the export seam, text first, because it is cheap and it makes the report
   visible.
5. **Track 5.1** — the driver registry, which is also the macOS prerequisite.
6. **Track 5.3** — document element types; needs a design pass first.
7. **Track 2.2–2.4** — deferred; resume only when a native macOS build is wanted, and build the
   `manifest.json` first.
8. **Prune** — `LIBRARIES.md` §7.4, only once its gate is met.

## Standing constraints

- Nothing in `Compressor/library` is deleted until the replacement builds every combination.
- A second `Compressor` checkout on the developer desktop is a separate repository; do not
  delete or reconcile it without asking.
- `TEST-DB-INFO.md` and `MADDesigner/run.log` stay untracked.
- `+[NSString stringWithFormat:]` is avoided in this codebase, deliberately — tight loops on a
  mobile device. Match the `initWithFormat:` / `appendFormat:` house style instead. (The
  constraint is about hot paths, and the codebase is not literally free of the call: it appears
  in one-shot paths, including the CLI. New code in a loop should not add one.)
- Behaviour-safe refactoring and cleanup are welcome without being asked for; the `MTPaper`
  paper classes are the known example. "Behaviour-safe" means provable by the suite.
- Deliberately-unused code is marked with the right clang attribute at the declaration
  (`__attribute__((unused))`, `__unused`, `NS_UNAVAILABLE`).
