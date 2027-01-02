# STATUS.md

A short, dated snapshot of where MAD stands. It records merged facts separately from
candidates, owner decisions and proposals; it is not a task queue. `TASKS.md` is the
approved engineering queue, `BUGS.md` and `DESIGN_ISSUES.md` hold the detailed records,
`ROADMAP.md` gives order and history, and `ARCHITECTURE.md` describes the system.

**Snapshot date:** 2026-12-31. **Integrated master at this date:** `82eb191ad` (PR #163 merged export correctness and Windows alignment at `82eb191ad`; PR #162 merged R1.0D3E at `db55984a4`; PR #161 merged CI diagnostics at `250eb7e92`; PR #160 merged designer test reliability at `be8681ffb`; PR #159 merged Compressor lock ownership at `8000e7099`; PR #158 merged the TSV report exporter at `5a3a61d36`; PR #156 merged R1.0D3D native selection and verified data export at `4d6bb8bc1`; PR #152 merged the maintainer wishlist views/refresh and continuity notes at `0c090a379` from reviewed head `d1fd29af8`; PR #151 merged the R1.0D3A internal shared verified-result availability observation and consumption work at `bfae2a299`; PR #148 merged the R1.0D2B internal verified-result ownership and SQLite connection work at `301be271e`; PR #150 merged an unrelated issue-chooser configuration at `6412be583`; PR #146 merged the R1.0D2A receipt v3 metadata infrastructure; PR #147 merged the BUG-086 private-storage descriptor double-close correction at `154235ac0`; PR #145 merged BUG-083 owner-private managed result storage; PR #144 merged
R1.0D1.5 Architecture Decision Records and independent receipt
conformance fixtures; PR #143 merged R1.0D1 shared streaming SHA-256 and
revision-3 design clarifications; PR #142 merged the R1.0C
receipt-v3/verified-consumption
architecture design at `f5aebeb0b`; PR #141 merged R1.0B result-schema
integrity at `bef96a590`, tested production
commit `6194f8655`; PR #140 merged R1.0A result-read integrity at base
`e850da2ce`;
earlier merged facts include Stage 3E.3B.1 exact aggregate corrections,
Stage 3E.3B.2 measured rendering improvements, continuity orientation, PR #132
row-id/type/rendering corrections, PR #134 cleanup reliability, PR #133 derived
layout cache, PR #136 fail-closed canonical binding, PR #135 visible-page
aggregate scheduler, PR #137 immutable MADQL bound statements and PR #138
cooperative cancellation/test synchronization).

## Merged facts

- **Portable document and engine.** `.mad` is a bzip2 tar container whose
  `StoreContent/store.sqlite` holds the portable definition store; materialized results
  and receipts live in separate cache publications. The Objective-C/C engine,
  drivers (SQLite, MySQL, SQL Server, PostgreSQL), exporters and the shared `mad` CLI
  build on macOS, Linux and Windows. Public stable release remains 0.8.0 (composition
  reports, engine 9.1, container 1.0, store revision 2); `Versions.yml` is authoritative.
- **Aggregate correctness.** Exact decimal SUM/AVG checks and scale-six rounding have
  merged coverage on Apple and GNUstep (BUG-061/062/063 fixes). Live-provider suites
  still skip when no server is available; those skips are not integration proof.
- **Measured rendering improvements.** Stage 3E.3B.2 merged prepared element
  frame/style definitions scoped by definition revision, page-index builder snapshots,
  UTF-16 export run appending and UIKit Viewer navigation/lifecycle measurement tests;
  deterministic outputs stayed byte-identical with reduced page-walk/export cost.
- **Continuity and row-id corrections.** The continuity orientation package and
  `mad-continuity` guidance are merged. Stage 3E.3B.3 production changes merged in
  PR #132 at master `66e75c637`: exact signed 64-bit row ids in `MADDataTableFast`
  reads (BUG-064, moved to `BUGS_FIXED.md`), render-scoped prepared field metadata and
  direct scaled-decimal presentation with cached format properties.
- **Cleanup reliability and canonical binding.** PR #134 merged at master
  `b04ccd3aa`: CLI SQLite header alignment with bundled 3.53.3, removal of stale
  `libsqlite3.tbd` references, deterministic MADQL timeout-test readiness with
  independent preparation-deadline coverage, and the BUG-067 malformed-binding
  characterization. PR #136 merged at master `9cab00657` (fix commit `e199b961d`):
  malformed datatype/value pairings are refused in Debug and Release with a
  payload-free `MADDatabaseDataBindingErrorMalformedValuePairing` (code 9) before
  any SQLite bind call, decoded binding archives are revalidated, binary placeholder
  counts are checked and failed bulk statements clear bindings; legitimate values
  and genuine SQL NULL remain unchanged. BUG-067 is fixed and moved to
  `BUGS_FIXED.md` (`docs/project/design/MAD_CLEANUP_RELIABILITY.md`).
- **Visible-page aggregate scheduler.** PR #135 merged at master `e53dd9c02`
  (fix commit `75ffc2d6c`): the bounded UIKit Viewer scheduler adds one active
  operation per session over a global serial worker, coalesced exact keys, latest
  visible-page queued values, localized accessible pending state, stale-delivery
  rejection, visible-page key protection beyond the 64-entry cache bound,
  window-gated page-view participation, shared-exporter live-layout preservation
  and synchronous unchanged headless/print/export paths. BUG-068 is fixed and moved
  to `BUGS_FIXED.md`; DEBT-015 remains open for the measured serial-worker
  head-of-line blocking and obsolete worker computation
  (`docs/project/design/MAD_VISIBLE_PAGE_SCHEDULER.md`).
- **MADQL execution isolation (Stage 3E.3B.5).** PR #137 merged at master
  `74f93529d` (implementation `d5fca42b5`): `MADQLBoundStatement` and its nested
  bound objects are immutable snapshots; runtime column kinds/scales are
  execution-local (`_resolvedColumnsByNodeID`); authoring stable-ID adoption clones
  and remaps the bound graph; document persistence maps authoritative bound node
  IDs. Sequential heterogeneous reuse, deep bound-graph immutability,
  compound/composition, shared-statement concurrent execution and authoring
  round-trip coverage merged across Apple/Linux/Windows; `BUG-069` is fixed and
  moved to `BUGS_FIXED.md`.
- **Cooperative cancellation and test synchronization (Stage 3E.3B.6).** PR #138
  merged at master `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (implementation
  `f051d7aaa`, final PR head `e895573df`): `MADQLExecutionOptions` cooperative
  cancellation is a C11 `stdatomic` release/acquire latch; the executor's
  production/test deadline is an `_Atomic NSTimeInterval` with relaxed access for
  the test-only readiness seam; `MADQLTestProbeCanceller` publishes observed and
  completion state under an `NSCondition` and waits deterministically. TSan
  eliminated the baseline Groups B, C and D; cross-platform tests cover
  cancellation, concurrency, precedence, cleanup and probe synchronization.
  `BUG-070` and `BUG-072` are fixed and moved to `BUGS_FIXED.md`; `BUG-071`
  remains open as a runtime/toolchain finding.
- **Reliability governance and R1.0 intake (Stage R1.0G).** The R0 engineering
  assessment and the R1.0 Authoritative Result Integrity experimental
  investigation (2026-12-21, assessed at `bfa9cbfd`) are complete; R1.0's
  confirmed silent incorrect-success findings are recorded as `BUG-073`–`BUG-080`,
  its coverage limits as `DEBT-016`/`DEBT-017`, and its pending decisions as
  `DESIGN-014`–`DESIGN-016`. `docs/project/design/MAD_RESULT_INTEGRITY.md`
  records owner-approved directions D1 (graceful failure on confirmed invalid
  data), D2 (deferred compatibility baseline), D3 (integrity objective scope,
  excluding authenticity) and D4 (historical report snapshot proposal) separately
  from pending decisions. `docs/project/registers/UI_COVERAGE.md` establishes the
  authoritative user-facing capability inventory across engine, CLI, `serve` and
  native apps; `mad-ui-coverage`, `mad-engineering-review`, `mad-continuity`,
  `mad-docs`, `mad-pr-workflow` and `mad-verify` carry the maintenance and
  evidence rules. No production code changed in R1.0G.
- **R1.0A result-read integrity (merged in PR #140 at `906a225be`).**
  Implementation commits `e1e231e`, `83e382a`, independent-review correction
  `28428bc7b`, extraction refinement `0696214cc` and test-only follow-up
  `16ca598` (reviewed branch head `e5e44be7c`; base `e850da2ce`) correct
  `BUG-074` and `BUG-075` and the shared load-time/rendering portions of
  `BUG-076`/`BUG-077`: load-time physical row-database consistency, observed
  `COUNT(*)` enforcement against the recorded receipt/map count, strict
  validation of the original recorded row-count representation, error-aware
  source acquisition and SQLite cell/enumerator reads with retained enumerator
  errors, shared formatter refusal with layout rollback, and CLI/`serve`
  refusal with preserved destinations. `BUG-074`/`BUG-075` are archived in
  `BUGS_FIXED.md`; `DEBT-017` records the permanent tests. R1.0B (merged in PR #141 at
  `bef96a590`) addresses the remaining schema/verification scope; same-count content
  binding (`BUG-073`), legacy policy (`BUG-079`), derived layout reuse
  (`BUG-080`) and R1.0C–R1.0E remain open.
- **R1.0B result-schema integrity (merged in PR #141 at `bef96a590`).**
  Implementation commits `8e02683c6` and `08e946f15`, independent-review
  corrections `6194f8655` and docs-only register restoration `24f1b06` (tested
  production tree identical to `6194f8655`; final head differs only in
  `BUGS_FIXED.md`) add logical column-map validation, SQLite ordinary-rowid
  table identity/column/declared-type inspection (rejecting views, virtual/
  shadow/`WITHOUT ROWID`, generated/hidden columns and explicit physical rowid
  aliases), cell storage-class validation, query-scoped document type/scale
  cross-checks, actually-verified serve generation labels with reviewed
  manifest/pin retention, additive verification metadata (`structure`, `rows`,
  `content: not-checked`) on `inspect`/`result --summary`/`serve node-result`,
  and Apple/Linux/Windows/CLI coverage (CLI suite **457 checks**). It corrects
  `BUG-076`, `BUG-077` and `BUG-078` within receipt v1/v2 and documented
  limits (`BUGS_FIXED.md`). Native UI error/printing paths were source-audited
  only, not runtime-exercised (UI-095 remains open). `BUG-073`, `BUG-079`,
  `BUG-080` and DESIGN-008/014 remain open.
- **Platforms.** UIKit Designer/Viewer, AppKit Designer/Viewer, WPF Designer/Viewer
  through the shared engine and `serve`, and the Linux/Windows headless engine and CLI
  share the engine contracts. Platform-specific UI remains in each app target.
- **Layout cache.** Published rows and receipts are authoritative. Layout pages
  (`reportIndexes` membership and `reportLayout` placements) are derived caches in
  versioned `.madac` stores with a canonical dependency identity, compact validated
  `MADPG001` records, open-vs-access validation, one offline rebuild from pinned rows
  or explicit failure, and a 64 KiB decoded-page LRU; scratch overrides keep preview
  and export pagination isolated. Merged in PR #133 at master `0868ba04f`; DESIGN-013
  is resolved and BUG-065/BUG-066 are fixed and moved to `BUGS_FIXED.md`. The corrected
  head includes the checked-in independent correctness oracle, record/store corruption
  and receipt-preservation stress tests, concurrent export/stream contract coverage,
  ASan+UBSan and TSan checks, and the cold/warm/budget performance recheck; see
  `docs/project/design/MAD_LAYOUT_CACHE.md`.
- **Contracts in force.** Publication pinning, offline reads, private operation scratch,
  credential separation, exact numeric/NULL/date semantics and the shared engine
  boundaries in `AGENTS.md` apply to all interfaces.

- **R1.0D1 streaming SHA-256 component (merged in PR #143 at `34c35e383`).**
  `MADFoundation` adds shared `MADStreamingSHA256` (CommonCrypto, OpenSSL EVP
  where linked, Windows CNG BCrypt, portable `MADSHA256` fallback) with bounded
  memory, cancellation, unconditional terminal-failure recording including
  `error:NULL` callers, Windows raw-handle descriptor reading, and permanent
  Apple/Linux/Windows tests and benchmarks. Revision-3 canonical-receipt and
  opaque-source-identity clarifications merged in the same PR as proposal-only
  design updates; no receipt v3 format, SQLite row handling or publication
  behavior is implemented. `BUG-083`/`BUG-084` and `DESIGN-014`/`DESIGN-017`
  remain open/pending; `DEBT-020` (documentation-only CI optimization) and
  `DEBT-021` (optional-NSError/state-transition bounded review) were recorded
  with the R1.0D1.5 record.
- **Architecture decisions and receipt conformance assets (R1.0D1.5, merged in
  PR #144 at `3f1349302`).** `docs/project/decisions/` establishes
  ADR-0001–ADR-0009 preserving accepted architectural directions and rationale
  separately from pending DESIGN decisions and normative specs;
  `scripts/conformance/` adds independent receipt-v3 revision-3 fixtures,
  fixed expected bytes/digests and a standard-library reference checker
  (specification conformance only; no production receipt enforcement or
  user-facing capability). Details and verification stay in the PR/review
  record.
- **Owner-private managed result storage (BUG-083, merged in PR #145 at
  `282a9b55e`).** `MADFoundation/Source/MADPrivateStorage.{h,m}` enforces
  owner-private managed cache namespaces and artifacts (POSIX/Apple
  `0700`/`0600` with Apple ACL checks; Windows protected per-user DACLs on
  local persistent-ACL volumes; refusal of protected/unsafe/shared/network
  locations and links), with active-SQLite-lifetime coordination, safe repair
  of recognizable existing namespaces, untrusted parameter-key refusal with
  deliberate recovery, failed-reopen propagation and structured errors.
  Report definitions remain shareable; explicit exports are unchanged.
  Execution-context binding, explicit sharing and historical snapshots remain
  pending `DESIGN-017`/`DESIGN-016`; the fixed-bug record is in
  `BUGS_FIXED.md`. PR #147 merged BUG-086 at master `154235ac0`
  (single-close `MADPrivateStorage` POSIX write/copy correction plus
  publication-lock/pin diagnostics; `BUG-086` fixed and moved to
  `BUGS_FIXED.md`).

- **R1.0D2A receipt v3 metadata infrastructure (merged in PR #146 at
  `8a3ae9103`).** `MAD/Source/MADReceiptV3*.{h,m}` implements strict UTF-8/JSON
  parsing with duplicate-key/Unicode/exact-integer rules, canonical JSON/
  `metadataSha256`/single-LF framing, immutable receipt/entry/column/
  integrity/source/parameter/context/map-marker models, internal and
  expectation-based contextual validation, indistinguishable failure outcomes,
  checked-facts honesty, sentinel-safe diagnostics and permanent
  Apple/Linux/Windows tests consuming the committed D1.5 conformance corpus.
  Existing writers still emit v1/v2 and existing readers still refuse v3
  generation receipts as unsupported; no content verification, verified-result
  ownership or public v3 consumer is enabled by D2A.

- **R1.0D2B verified-result ownership, content verification and SQLite lifetime
  integration (merged in PR #148 at `301be271e`; base `8a3ae9103`; implementation
  commit `8cbe0f9f1`, corrections `8b425f033`/`2674c5029`, docs `4eb55218c`).**
  `MAD/Source/MADVerifiedResult.{h,m}`, `MADSqlite3/Source/MADVerifiedRowAccess.h`
  and `MADDataTableFast` provide the internal verified-result handle and lease/
  connection factory: select and pin a coherent receipt v3 publication, validate
  D2A metadata against independently supplied evidence and actual map
  observations, verify retained-map and row bytes over descriptors or owner-
  private snapshots, parse maps only from verified bytes and serve new
  connections/enumerators/export sources through bound leases. It preserves
  BUG-083 active SQLite coordination, BUG-086 single-close behavior and
  fail-closed cancellation/invalidation/ordered release. Apple automatic mode
  uses verified `/dev/fd` descriptor binding; Linux linked SQLite resolves
  descriptor URIs to ordinary pathnames, so explicit Linux descriptor refuses
  (`adapter_unavailable`/`descriptor_path_unavailable`) and automatic mode uses
  the owner-private verified snapshot; Windows uses a share-protected snapshot.
  Existing writers emit v1/v2 and ordinary readers refuse v3; no CLI/`serve`/
  native consumer (D3), writer activation (D4), derived-layout identity (D5) or
  native presentation/recovery (D6) is enabled, and `BUG-073`/`BUG-079`/`BUG-080`
  remain open. The automatic-adapter/snapshot-cost policy remains with Michael
  under `DESIGN-014`.

- **R1.0D3A shared verified-result availability observation and consumption
  (merged in PR #151 at `bfae2a299`; base `6412be583`; implementation/test
  commit `781f0d837`; PR #151 correction/tested source `74bbd9308`; final PR
  head `4e4e1488c`, documentation-only).** Adds the first internal shared
  consumer of the merged D2B handle: immutable `MADVerifiedResultObservation`
  and per-entry observations answering what was checked for a requested
  operation/selection, whether structure is available with declared versus
  observed SQLite counts (unknown versus zero), and whether this operation may
  consume rows. Distinguishes metadata validation, structural observation
  (receipt/map/SQLite agreement on count, ordinary rowid table kind, ordered
  physical schema and declared types; not every cell), internal digest facts
  and consumer-facing content/consumption readiness; adds metadata-only open
  depth and structural observation through real verified tables; invalidates
  entries on confirmed structure/binding failure while preserving error
  categories and keeping cancellation, contention and resource failures
  non-damaging and retryable. Inspection exposes no rows; per-entry verification
  prevents unchecked siblings inheriting verified status and a bad required
  entry prevents combined partial success. Public receipt v3 reading and
  writing remain inactive: existing writers still emit v1/v2, ordinary readers
  still refuse v3, and no CLI/`serve`/native consumer, save/restamp/promotion
  policy, layout identity or native presentation/recovery is enabled.
  `BUG-073`/`BUG-079`/`BUG-080` remain open pending delivered consumption (D3),
  writer activation (D4), per-consumed-entry layout identity (D5), native
  presentation/recovery (D6) and owner delivery/context/save decisions. PR #151
  review correction fixes immutable canonical selection capture and ordered
  validation, non-damaging lazy map/capacity classification and terminal-damage
  preservation, and operation-local completed work accounting, with test-only
  SQL statement counters reporting repeated load and enumerator checks
  separately from hashing; verified by a 27-check reviewed-head failing control
  and 1,391 corrected shared checks plus platform/gate evidence. Verification
  and paired performance evidence are in the PR and private review.

- **R1.0D3B CLI and `serve` verified-result delivery (merged in PR #154 at
  `d6867762bfdf18a3ffffbf19c4be348a02e57a09`; base
  `0c090a3796abb7ce2191eac4e721b68b7289360a`; reviewed head
  `db36ca43973136f6c615a7a96be7325b0593f054`; tested source ancestor
  `cb0ab5f7ee3a4dd51223fb0f3bb87ebd4884fe7a`).** Integrates the shared D3A
  observation/consumption boundary into the existing CLI and `serve` machinery
  through `MADCLIVerifiedDelivery`: CLI `result` (summary, JSON/CSV/NDJSON/
  table/text and result-file delivery), `inspect` availability, and data-format
  `export` (including exact JSON); and `serve` `open` binding, `node-result`
  summary/rows/exact, reviewed-generation `export`, and `close`/session
  cleanup. Views expose a declared-only metadata projection, fresh versus
  reused structure/consume observations, document/query/parameter/evidence/
  publication/generation binding, and boundary revalidation preserving pins
  and leases. Data exports use the existing exporter writers and atomic file
  staging; rendered layout/PDF/HTML/JSON-report verified export is refused.
  Public activation remains closed: the shipping `mad` executable has no v3
  option, environment switch or provisioning path, still refuses receipt v3,
  and retains ordinary v1/v2/legacy and session behavior. Synthetic v3
  publications and independently supplied evidence are provisioned only by
  the test-only compiled `mad-verified-delivery-harness`. PR #154 review
  corrections validate per-request serve parameter bindings, retire old
  verified deliveries on refresh/write/source changes, refuse unsupported live
  verified exports, and run final JSON stdout validation before copying; the
  extended 205-check suite passes on Linux/ASan/macOS/Windows. Deferred:
  native consumption, v3 writing/D4 activation, shared context/save
  compatibility integration (D3C), layout identity (D5), historical snapshots,
  rendered verified delivery and owner decisions
  `DESIGN-014`/`DESIGN-016`/`DESIGN-017`; `BUG-073`/`BUG-079`/`BUG-080` remain
  open. Verification and paired performance evidence are in the PR and private
  review.

- **R1.0D3C result compatibility on save/reuse (merged in PR #155 at
  `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2`; base PR #154 merge
  `d6867762b`; parent `cdbb26d00`; tested source
  `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`).** Adds the shared deterministic
  `MAD-EXECUTION-DEFINITION-V1` projection (`MAD/Source/MADExecutionDefinition.h`
  and `.m`) for classic, MADQL and composed documents, an effective
  `MAD-EXECUTION-SOURCE-CONTEXT-V1` observation using real SQLite relative
  resolution and MADQL source descriptors, compatibility decisions over
  immutable captured execution provenance, and preview-promotion eligibility
  preserving original execution identity/time without a writer. The shipping
  UIKit `MADocument` same-path save path requires a matching captured
  execution-definition digest before legacy restamp, validates the complete
  candidate legacy receipt before replacement, and never writes v3, unknown or
  malformed receipts; `BUG-084` was reproduced and its demonstrated classic
  field-binding stale-restamp and v3/unknown/malformed temporary-write defects
  were fixed in PR #155 while the entry remains open pending remaining MADQL
  same-path authoring reachability. Internal v3 result/export age checks use
  `executedAt` while preserving actual `publishedAt`; ordinary v1/v2 age
  behavior remains publication-time based. Public v3 consumption/writing,
  native presentation, layout identity, historical snapshots and D4 activation
  remain inactive/owner decisions; synthetic v3 facts/evidence are provisioned
  only by the extended test-only harness. Compatibility review: no persistent
  format or public response-shape change; projection encoding is deterministic
  across Apple/Linux/Windows with fixed independent vectors; unknown/unprovable
  definitions refuse reuse. PR #155 review corrections validate non-string
  `generation`/`definitionSha256` JSON values before restamp comparison,
  enforce coherent preview evidence/session source override refusal, and
  include each classic/composed query's stable owning database identifier in
  the internal projection. `BUG-087` and `BUG-088` were fixed and archived in
  `BUGS_FIXED.md`; merged/app-fixture findings `BUG-089` and `BUG-090` are
  fixed on the merged D3D branch (`1e940f149`, `63d6ddbc3`; complete
  `MADDesignerUnitTests` target 179 tests, 164 passed, 15 skipped, 0 failed)
  and remain recorded in `BUGS.md`; `BUG-093` records the
  pre-existing actual-resolver SQLite fallback for missing credential
  driverID. Verification spans iOS Simulator, native macOS suites and native macOS CLI
  D3C/D3B process suites, Linux Debug/ASan/clean full gate, and the
  provenance-checked native Windows source build with shared and process
  suites; details and raw evidence are in the PR and private correction
  review.

## Candidates for upcoming work

- **Foundation, compatibility and storage modernization (in review 2027-01-01; not merged).** Two stacked feature branches implement the authorized research review: `feat/fnd-a-compat-cleanup` (`074138fb4`, `349ef829b`, `f9bea8c19`) consolidates the GNUstep compatibility shims into `GNUstepCompat/` with one shared inventory, fixes the Linux NSData error, undo proxy ownership and ubiquity error contracts, retires the proven dead compatibility/helper APIs, moves `MADApplication`'s UI delegate surface to the iOS app targets, and corrects Windows narrow-path uses; `feat/fnd-b-storage-privacy` (`9d8f9a416`, `d2c3acbfc`, `69f28a6ad`, and follow-ups through `d16b31c60`) makes `MADURLFactory` a pure location policy with platform temporary/cache roots, adds `MADTemporaryWorkspace` for owner-private working copies and private archive extraction, separates thumbnail identity (full-path SHA-256) from the existing result namespace, adds atomic filename reservations, hardens recovery directories, and implements the narrow `OWNER RIGHTS` policy for `BUG-107` (verified current-user owner only) while keeping credential policy strict, keeps per-operation formatter scratch layout filenames below Windows `MAX_PATH` (`8cded0f04`), and wires atomic reservations/no-replace publication into actual creation, duplicate, rename and sample flows with managed-boundary recovery hardening (PR #168 review corrective commits through `bc3e53468`, including current-user-only OWNER RIGHTS, LoadLibrary Known Folder resolution, per-fixture Windows test isolation, preserved Save As overwrite semantics, shortened checkpoint staging filenames and localized error descriptions). The second review corrective pass (`34b9861da`, `e59650c4a`) replaces writable destination-pathname reservations with owned private-staging `MADFileReservation` handles (source-first duplicate, exclusive no-replace publication, destination-preserving failure cleanup, pre-publication attribute staging) across create/duplicate/paste/sample flows, and gives Linux CTest targets owner-private `TMP`/`TEMP` roots plus atomic direct-run GNUstep secure-directory preparation so parallel test startup cannot race shared `/tmp/GNUstepSecure<uid>`. The hosted-CI corrective pass (`d79018961`, `518ff42ee`) makes document-open store notification handlers observe only an already-open context and reload after archive extraction (`BUG-116`), and routes shared/CLI temporary workspaces, spools, previews, session caches and verified snapshots through `MADURLFactory`'s temporary root so an isolated `TMPDIR` works when GNUstep's `NSTemporaryDirectory()` ignores it (`BUG-115`). Broader Windows customer/export long-path support beyond the BUG-107 scratch correction is recorded separately as `BUG-114`. Contract and remaining owner decisions are recorded in [MAD_STORAGE_LAYOUT.md](design/MAD_STORAGE_LAYOUT.md), `BUG-107`, `DESIGN-017`, `DEBT-022` and `DEBT-023`; neither branch is merged and this note is not a merged fact. Legacy `~/tmp` working copies and old cache roots are left untouched by design.

- **FS01 filesystem ownership and Windows long paths (review-ready on branch `feat/fs01-filesystem-ownership`, base `d4cc637e08b8cc820fc2983a534cdd8d7cc1343b`, implementation commit `ee218a8ff7301d4b2ca01e19f5de083edaf97c3a`; PR open, not merged).** Centralizes every MAD-owned root, artifact name, staging sibling and publication/recovery/credential/cache leaf in `MADURLFactory`, adds `MADFileSystemPath` as the single Windows logical/native path boundary and long-path-safe file-operation layer, centralizes WPF app storage in `MadStoragePaths.cs`, adds the `mad-filesystem` skill and `scripts/dev/check_filesystem_policy.py` checker/tests, and migrates shipping consumers. Export staging is compact and exclusively reserved; atomic-write staging is independent of user leaf names; `mad write --no-clobber` publishes exclusively; over-limit components fail safely with source/sentinel preservation and no owned debris. Verified by Windows branch and packaged long-path matrices (261/261 each, including 400-UTF16 document/output paths, deep private roots, Unicode, PDF, failure, concurrency and serve), Windows native engine suites (141/141), .NET client/app suites on the final packaged engine (43/0 and 408/0), Linux full CTest 141/141 plus all D3B/D3C/D4/D5 and storage/credential/CLI gates (0 failures), ASan+UBSan targeted tests (0 findings) and final macOS/iOS suites; `BUG-114` moved to `BUGS_FIXED.md`. Interactive WPF UI and real UNC share execution are recorded limitations. Remaining DESIGN-017 execution-context/sharing/result-key decisions and legacy `~/tmp` policy stay open.

- **R1.0D3D native selection and verified data export (merged in PR #156 at
  `4d6bb8bc1`; base merged PR #155 `02ac9a19b`; reviewed head `5029b9704`;
  branch `feat/r10d3d-native-selection-export`; corrections `517b7ffcd`,
  `fe239b5ac`, `4dd9f1833`, `baa894b58`, `8f2ffca` test-only).** Extracts
  shared `MADVerifiedResultDelivery` from the CLI for reuse by the macOS AppKit
  document/Viewer export path behind a test-only provider; keeps the reviewed
  identity captured at save-panel open (document/owner lifetime, namespace,
  query, actual ordinary or verified selection kind, result/publication/
  generation, effective parameters, store/source context and paper guards)
  bound through fresh verification and final staged destination replacement;
  data exporters consume the engine-owned verified source and rendered formats
  refuse without fallback. The PR #156 correction fixes `BUG-094` (review
  identity binding and late detached/superseded callbacks), `BUG-095` (D3C
  session-source compatibility rechecked for existing deliveries at bind, use
  and commit, exact `session_source_override_evidence_unavailable` refusal) and
  `BUG-096` (operation-scoped `MADReportExportCancellation` stops in-flight
  verified observation scans without invalidating the handle; per-operation
  source cleanup is distinct from document-owned delivery/handle lifetime).
  The second review correction (`baa894b58`) makes verified review selection
  explicit and engine-metadata-backed (`selectVerifiedResultForReviewForQuery`)
  rather than inferred from provider availability/delivery existence, uses one
  authoritative selection decision across capture/readiness/display/direct
  helpers/legacy paths (`reviewed_selection_missing` refusal when unselected),
  and threads operation cancellation through warm repeated hashes without
  invalidating prior valid observations or unrelated entries. Corrects the
  ordinary macOS document-helper selected-node root fallback
  (`BUG-091`) and node-scoped ordinary export decimal scale (`BUG-092`);
  exercises the UIKit `MADocument` export-eligibility/PDF-share/print refusal
  boundary for unsupported/corrupt publications without adding iOS CSV UI;
  preserves the Windows `serve` reviewed-generation boundary; no public v3
  activation, writer, WPF change or native verification presentation is
  introduced. `BUG-089`/`BUG-090` are fixed on this branch (preview/definition
  separation and explicit fixture driver metadata; complete iOS unit target
  green) and `BUG-093` records the separate pre-existing resolver fallback;
  `BUG-073`/`BUG-079`/`BUG-080` remain open. Verification at `baa894b58`:
  native macOS full smoke 81 PASS assertions/0 FAIL (all prior assertions and
  correction-1 controls retained; final head docs-only rerun green); iOS six
  engine suites 275/0; complete iOS `MADDesignerUnitTests` target 179 total
  (164 passed, 0 failed, 15 skipped, one suite-identifier invocation);
  macOS six suites 259/0; native macOS D3B 205/0 and D3C 141/0; Linux Debug
  and ASan shared 24 tests/1,515 checks plus D3B 205/0 and D3C 141/0; clean
  Linux full gate 138/138 at `baa894b58` (build 5951, dirty=false); Windows
  source-matched fresh build OK (138 executables) at hash-verified
  `baa894b58`, engine smoke + six unit suites and D3B 205/0/D3C 141/0 green,
  normal build without harness exposes no harness (third-party dependency
  outputs reused; MAD engine/tests/CLI compiled fresh); native measurement
  retained from `fe239b5ac` on a 3,500-row fixture (background verify
  0.53–0.60 ms, main-thread completion/export phase 85.8–135.0 ms, cancel
  latency 1.4–2.5 ms; streaming output remains on the main thread; no new
  broad timing campaign for `baa894b58`, whose warm cancellation stop is
  proven deterministically at the second 1 MiB chunk boundary). Correction
  evidence and prior performance/acceptance evidence are in the PR and private
  correction reviews.

- **R1.0D3E open the last successful local result (review-ready on branch
  `feat/r10d3e-open-last-successful`; base merged master `250eb7e92`; PR open,
  not merged).** Windows WPF now loads the last verified local publication for
  the selected node through the existing `serve` `node-result` and `export`
  commands, shows its generation/publication time with a neutral cached status,
  preserves first-use localized Refresh guidance when no result exists, and
  gives a damaged or incompatible publication an explicit localized refusal
  instead of first-use state; while that refusal is active Export/Print
  commands are unavailable and direct Export/Print paths refuse without
  provider contact, output replacement, printing or publication until a
  successful explicit Refresh. Verification metadata is parsed strictly:
  a wholly absent member is accepted only for the pinned engine's usable UUID
  generation, while incomplete/malformed/unsupported structures and verified
  labels without a usable generation become explicit invalid refusals. AppKit keeps
  verified offline reopen and now treats a damaged app-owned shared cache as
  its own publication so malformed receipts reach the established verification
  warning and refusal instead of falling through to an empty namespace
  (`BUG-099`). UIKit's verified open behavior is unchanged and gained
  regression coverage for verified empty reopen, first-use Viewer guidance and
  definition-only Save. No persistent format, public protocol, writer,
  receipt-v3 activation, automatic refresh, cache sharing or portable saved
  result is introduced; UI-104 remains partial and UI-114 proposed. A
  pre-existing source-built Windows engine/test divergence found during
  verification is recorded as `BUG-100` (unrelated to the branch changes).
  Merged in PR #162 at `db55984a4`; branch evidence is in the PR and private review.

- **Export correctness and Windows alignment (review-ready on branch
  `fix/export-correctness-contract`; base merged master `db55984a4`; PR open,
  not merged).** Direct result exports now require positive evidence of an
  eligible execution across all registered data and rendered formats: a report
  that has never executed refuses with stable `not_refreshed` /
  `node_not_refreshed` reasons and localized Refresh guidance before writing a
  payload or replacing a destination; a successful zero-row execution exports
  normally with its schema, headers, empty representation and layout; populated
  results, reviewed generations, legacy caches, session previews and verified
  delivery are unchanged; `json-report` on a non-root node keeps
  `node_unsupported`. `serve export` carries the additive structured `reason`
  and the Windows client exposes `MadEngineException.Reason`; direct exports
  and refusals never open a source or request credentials. `BUG-101` records the
  newly confirmed silent-empty defect and `BUG-100` its branch fix; the two
  Windows BUG-100 tests now assert the stable refusal before refresh, real
  output after explicit refresh, the child restriction before and after
  refresh, a genuine zero-row control and a source-access trace control.
  `BUG-102` records the fresh Windows profile cache-root creation defect exposed
  when the newer engine ran on a hosted runner and `BUG-103` the 8.3 short-path
  comparison defect exposed by its first hosted verification; the Windows
  private-storage anchor now creates a missing per-user root privately,
  validates existing roots and compares canonical long paths while preserving
  reparse rejection. The Windows CI engine pin is refreshed to the CI-only
  prerelease `ci-windows-engine-758ad693` built from `758ad6930` (engine 9.1
  r5986); earlier CI assets remain intact. No
  persistent format, D4 writer/receipt activation, legacy policy change or new
  CI infrastructure is introduced.

- **R1.0D4 internal receipt-v3 writer and publication lifecycle (review-ready
  on branch `feat/r10d4-receipt-v3-writer`; base merged master `82eb191ad`,
  which includes PR #163; implementation commit `8dca369d4`; corrective pass
  `ed9171e4a0deb6818eaa18498ee0f659c234b22f`; PR open, not merged).** The internal engine writer is reached at real refresh, session
  preview/save and promotion entry points only through the test-only compiled
  `mad-verified-delivery-harness` trusted provider; shipping builds still
  emit/read v1/v2 and refuse v3 without fallback and expose no selector,
  environment variable, preference or command option. It captures execution
  provenance at production, stages privately under leases, prepares and
  streams whole-file digests outside the publication lock, revalidates
  ownership/base/definition/parameters/context/source/nodes under a short lock,
  finalizes `publishedAt`/`metadataSha256` immediately before atomic receipt
  replacement, distinguishes failed-before-commit, unconfirmed-possible-commit
  and committed-with-maintenance-warnings outcomes, reconciles auxiliary state
  against authoritative receipt identity without rollback, and supports
  inspection/restart recovery and preview promotion (new publication identity/
  time preserving execution identity/time, no silent re-execution).
  Owner-approved DESIGN-014 §11 items 1, 4 and 7 apply to this internal scope
  only. `BUG-104` records the directory-first case-probe fix resolving the
  R1.0B host-mount preview-promotion discrepancy; `BUG-105` records GNUstep
  integral JSON marker/receipt parsing (v3 paths also generate canonical
  RFC 4122 v4 identifiers); `BUG-106` records Windows local source-path
  canonicalization for D3C source-context identity. Public activation, shipping v3 reader coverage,
  safe rendering/verified bypass, invalid-result withdrawal, context/legacy
  policy and platform gaps remain outstanding. Evidence is in the PR, its
  sanitized artifacts and the private engineering review. Windows clean-source
  engine/native verification (138 executables, 1,734 native tests, 0 failures),
  R1.0D4 Windows suite (99/0 with the documented `fcntl` lock-timeout skip) and
  small Windows scaling (5/0) also pass. In a normal-ACL workspace, Windows
  R1.0A (535/0/0), R1.0B (457/0), D3B (205/0/0), D3C (141/0/0), export
  eligibility (254/0), `Mad.Client.Tests` (43/0) and
  `Mad.Designer.Windows.Tests` (408/0) pass; the default Python temp workspace
  failed rendered exports (then attributed to the open `BUG-107` OWNER RIGHTS DACL issue; re-investigated on 2027-01-01 as a Windows MAX_PATH scratch-layout path length issue, fixed on `feat/fnd-b-storage-privacy` at `8cded0f04`).
  The PR #164 corrective pass (`ed9171e4a0deb6818eaa18498ee0f659c234b22f`) revalidates recovery under the
  publication lock (including active same-PID leases, referenced-file presence
  and exact two-UUID temporary names), classifies uncertain replacements
  conservatively from error-aware readback for ordinary refresh and promotion,
  carries committed manifests through outcomes for live A after B wins, makes
  the internal writer/fault hooks compile-time test-only across Apple/Linux/
  Windows builds (shipping binaries, frameworks and headers expose no writer
  API/symbol; normal consumers cannot compile or link it; shipping CLI/serve
  refusal preserved), and stops document case probing at mount boundaries with
  both-direction real Linux mount fixtures plus shared Apple/iOS path
  normalization coverage. Corrective verification: macOS and Linux D4
  `NRMCFSP` 124/0 and 126/0, Linux ASan/UBSan 118/0, clean Linux 138/138 ctest,
  macOS/iOS `MADTests` 1029/0 and 1099/0; Windows final-source shipping/native
  build 138 executables/0 failures (137 suites, 1,733 tests, 13 needs, 56
  skips, 0 failed), D4 `RMCFS` 111/0 with the documented `fcntl` skip, small
  scaling 5/0, isolation 7/0 with the Linux-only link-control skip, and
  CLI/serve regressions R1.0A 535/0/0, R1.0B 457/0, D3B 205/0/0, D3C 141/0/0
  and export 254/0; BUG-107 base-versus-candidate comparison shows the same
  pre-existing OWNER RIGHTS failure and normal-workspace pass on both engines
  with permissions unchanged. The second PR #164 staging-lifecycle corrective
  pass (`702cd2c5d1bd053ffffdc19abd59e5b8b7dce110`) removes duplicate writer
  staging registration for ordinary/composed refresh (callers own the lease;
  `MADDocumentExecution` releases root/node ownership after confirmed v3
  install; promotion owns/releases target leases with an explicit acquired
  flag; composed uncertain commits preserve node staging), makes
  `MADPublicationEndStaging` keep the physical marker and protection until the
  final nested release, and cleans stale writer header symlinks, harness and
  objects when switching a Linux build directory from `MAD_TEST_HOOKS=ON` to
  shipping (and includes the hook-gated publication/formatter objects in the
  Windows hook-build cache cleanup). Persistent-process section `L` tests cover ordinary/composed
  successive publications, pins, pruning without restart, cancellation/failed
  preparation/failed publication, unconfirmed ordinary/composed/promotion
  retention, active-writer same-process recovery, nested staging, repeated
  preview promotion and shipping v1/v2 controls; `BUG-109` and `BUG-110`
  record the fixes pending merge. Verification at `702cd2c5d`: macOS
  `NRMCFSPL` 133/0 (1 mount-fixture skip), macOS/iOS `MADTests` 1029/0 and
  1099/0, Linux clean shipping `ctest` 138/138, Linux privileged `NRMCFSPL`
  135/0, Linux ASan/UBSan `NRMCFSL` 127/0 clean, Linux unit `MADReceiptV3Tests`
  17/4,063/0, Linux host-mount regressions R1.0A 535/0/0, R1.0B 457/0, D3B
  205/0/0, D3C 141/0/0, export 254/0, and Linux hook→shipping build switch
  headers/harness/objects/symbols clean; Windows final-source shipping/native
  build 138 executables/0 failures (137 suites, 1,733 tests, 13 needs, 56
  skips, 0 failed), D4 `RMCFSL` 120/0 + documented `fcntl` skip, small scaling
  5/0, isolation `P` 7/0 + Linux-only link skip, regressions R1.0A 535/0/0,
  R1.0B 457/0, D3B 205/0/0, D3C 141/0/0, export 254/0, and hook→shipping
  cache switch-back removing harness/marker with no writer/diagnostics strings.

- **R1.0D5 verified rendering and derived layout identity v2 (review-ready on
  branch `feat/r10d5-verified-rendering`; integrated with merged master
  `abcea462891bbc6308b2502c2f2646129f23fe01`, which includes PR #164 and the
  BUG-112 SQLite source-preservation fix from PR #166;
  internal/test-only verified provider, no public v3 activation).** The PR
  #165 corrective pass (`95974627f`, with cleanup-ordering follow-up
  `6a1c17329`) binds each verified formatter pass to its originating operation
  (stale page/cached row-ID requests refuse after unbind, handle
  close/invalidation, rebinding or a same-role generation swap), makes
  `MADCLIServeExport` cleanup exception-safe across normal and exceptional
  exits, completes it before reporting a successful export, and runs the same
  idempotent cleanup guard before every export response — including ordinary
  error, finalization and capture failures — so no owned binding, lease,
  temporary/staged file or formatter scratch remains observable at the response
  boundary; the pass also moves the new verified-rendering declarations and
  stream-reuse control into engine-internal headers and documents the
  one-query-per-binding assumption.
  The shared
  renderer binds one authorized operation to fresh whole-entry `ConsumeRows`
  verification before layout lookup or acceptance, owns the verified
  result/table through formatter, page, print and supported rendered export
  routes (`json-report`, HTML, HTML-flow, PDF), keeps errors sticky with
  null-or-valued diagnostic slots, revalidates binding lifetime at page/print
  boundaries without per-page re-hashing and restores prior render state/pins
  on unbind. `MAD-LAYOUT-DEPENDENCY-V2` frames verification class plus
  canonical consumed-entry identity (role/query, generation, row/map SHA-256
  and lengths, publication/metadata identity, storage/capability/column/
  parameter-contract tokens) without credentials, raw parameter values or
  private context keys; identity stays independent of receipt/page-record/
  document/protocol versions. BUG-080's reproduction is retained in private D5
  evidence: the internal verified path refuses same-length row mutation even
  with a healthy layout, derived-only damage recovers once from verified rows
  without changing authoritative receipt/map/row bytes, persistent damage
  surfaces `MADReportRenderErrorDerivedLayoutCorrupt`, and cancellation/close/
  path replacement/concurrent publication keep bounded ownership. Shipping
  v1/v2 behavior, public CLI/`serve`/apps v3 refusal without fallback,
  `DESIGN-014` public activation and native withdrawal/context/legacy policy
  remain unchanged and pending; `BUG-080` remains open for shipping exposure.
  Design details are in `docs/project/design/MAD_LAYOUT_CACHE.md`; platform,
  sanitizer, performance and register evidence are recorded in the private D5
  engineering review and its PR artifact (not in this repository).
- **R1.0D3B CLI and `serve` verified-result delivery (merged in PR #154; see
  facts above).** Delivery, test provisioning and verification are recorded in
  the merged fact above; no further D3B work is open.

- **R1.0C receipt v3 and verified-consumption architecture (merged in PR #142
  at `f5aebeb0b`; proposals not approved).** The R1.0C design specification
  `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` documents the
  current lifecycle/finalization invariants, proposes a strict receipt v3 with
  whole-file SHA-256 binding of finalized row databases and retained column
  maps, a shared verified-reader contract and verification-state policy,
  historical/legacy/unverified handling, derived-layout content identity
  (BUG-080), the DESIGN-008/3E.3C boundary and the R1.0D/R1.0E/R1.1/3E.3C
  roadmap. **Independent architecture review reconciliation revision 2**
  (reviewed design HEAD `d1e107469a`) revises it with a separate identity/
  ownership model (document revision, execution-defining definition, execution,
  context, publication, content, layout, historical), private-by-default
  execution storage and opaque local context binding, engine-owned verified-
  result lifetime/connection contract (no pathname reopen inherits verified
  status), receipt atomic durable commit authority with non-rolling-back
  maintenance and digest/preparation outside the short publication lock,
  corrected `publishedAt`/`executedAt` classification plus `metadataSha256`/
  map-marker/node associations, immutable v3 receipts/no-restamp save/edit/
  promotion policy, explicit states/availability and atomic-vs-streaming
  delivery guarantees, three result categories with historical snapshot
  requirements, per-consumed-entry layout identity including nodes, separate
  version boundaries, parameter UX requirements and a D1–D6 sequence in which
  required readers/consumption must safely consume v3 before writer activation
  (no permanent dual-write). Four complete synthetic receipt examples plus
  private schema/semantic experiments (60/60) and macOS/Linux/Windows identity
  experiments were performed; original SHA benchmark evidence is preserved.
  The repository change is documentation/register/continuity only; no
  production source, test, persistent format, API, dependency, CI, skill or
  `TODO.md` change. New follow-ups recorded: `BUG-081`, `BUG-082`, `BUG-083`,
  `BUG-084`, `DEBT-018`, `DEBT-019`, `DESIGN-017`, `UI-115`. Receipt v3,
  verified-result ownership, private context, save/restamp, verification states/
  delivery, legacy policy (D5), layout identity and error/machine contracts
  remain owner decisions (DESIGN-014/017; design §11).
- **BUG-112 SQLite source preservation (review-ready on branch
  `fix/bug112-sqlite-source-preservation`; base merged master `d83d45b38`; PR
  open, not merged).** Connecting to or validating a configured SQLite source
  never removes, truncates, recreates or replaces it. The legacy
  `[attrs fileSize] == 0` removal branch in `MADDatabaseSqlite3
  -connectWithConnection:` and the resolver's zero-byte cleanup are replaced by
  a shared read-only 64-bit classifier distinguishing missing, zero-length,
  inaccessible/non-regular and readable sources (`MADDatabaseSqlite3ErrorFileEmpty`
  = 4834 for zero-length; `FileNotFound`/`ConnectFailed`/`ExecuteFailed`
  otherwise); invalid non-empty data fails its first query without modifying
  bytes and >2 GiB sources are classified readable. A `MAD_TEST_HOOKS`-only
  metadata-failure seam covers unavailable metadata. Verification: Apple
  `MADSqlite3` macOS/iOS 224/223 tests (5 documented benchmark skips, 0
  failures), Linux MADSqlite3 65 tests/1 need/0 failed, public CLI acceptance
  `run-source-preservation-bug112-tests.py` 83/0 macOS and Linux 79/0 (1
  root-only permission skip) and Windows 79/0 (1 POSIX-permission skip, after
  acceptance-script UTF-8 child-output decoding fix `f30628da1`); Windows
  native build 138 executables/137 suites/1,738 tests/13 needs/56 skips/0
  failures and original unscaled D4 X scenario 5/0 against the fixed
  source-built engine; `BUG-112` moved to `BUGS_FIXED.md` (`420778d01`,
  `f30628da1`). The safety PR is independent
  of PR #165; the R1.0D5 branch's open BUG-112 register entry resolves to this
  fixed record at merge reconciliation.
- **Result-integrity sequence (intended, not authorization).** R1.0A SQLite
  read failures and row-count integrity (`BUG-074`, `BUG-075`) merged in PR
  #140; R1.0B schema validation and complete error propagation (`BUG-076`,
  `BUG-077`, `BUG-078`) merged in PR #141 at `bef96a590`; R1.0C receipt v3
  architecture and compatibility specification (`DESIGN-014`, `DESIGN-015`)
  merged in PR #142 at `f5aebeb0b` (proposals await owner approval); R1.0D1
  shared streaming SHA-256 component and revision-3 design clarifications
  merged in PR #143 at `34c35e383` (implementation still proposal-only for
  receipt format/behavior); R1.0D1.5 Architecture Decision Records and
  independent receipt conformance fixtures/checker merged in PR #144 at
  `3f1349302` (documentation/fixture-only, no capability change); BUG-083
  owner-private managed result storage merged in PR #145 at `282a9b55e`;
  R1.0D2A receipt v3 metadata infrastructure merged in PR #146 at `8a3ae9103`
  (metadata only); R1.0D2B verified-result ownership, content verification and
  SQLite lifetime integration merged in PR #148 at `301be271e` (internal engine
  path only, no public v3 consumption); R1.0D3A internal availability
  observation/consumption merged in PR #151 at `bfae2a299` (base `6412be583`;
  implementation `781f0d837`, PR #151 correction/tested source `74bbd9308`,
  final docs head `4e4e1488c`; internal only, public receipt v3 reading and
  writing inactive); R1.0D3B CLI and `serve` delivery merged in PR #154 at
  `d6867762b` (base `0c090a379`; reviewed head `db36ca439`; tested source
  ancestor `cb0ab5f7e`; public v3 receipt reading and writing still inactive,
  test-only harness provisioning); R1.0D3C shared execution-definition/
  compatibility/provenance and save/restamp guard merged in PR #155 at
  `02ac9a19b` (base `d6867762b`; tested correction source `c95fa847b`; public
  v3 reading/writing and native activation still inactive); R1.0D3D native
  selection and verified data export merged in PR #156 at `4d6bb8bc1`
  (base `02ac9a19b`; internal/test-only provider, no public v3 activation); R1.0D3E open the last successful local
  result merged in PR #162 at `db55984a4` (base `250eb7e92`; existing verified
  cache rendering on all native viewers, no public v3 activation);
  export correctness and Windows alignment merged in PR #163 at `82eb191ad`
  (base `db55984a4`; deterministic direct result-export eligibility and
  refreshed CI engine pin); R1.0D4 internal receipt-v3 writer/publication
  lifecycle review-ready on `feat/r10d4-receipt-v3-writer` (base `82eb191ad`;
  internal/test-only harness, no public v3 activation); R1.0D3 remaining
  native consumption and public activation prerequisites; R1.0D4 activation
  remains gated on shipping reader coverage, safe rendering/verified bypass,
  invalid-result withdrawal, context/legacy policy and platform closure; R1.0D5 derived layout identity and
  safe withdrawal; R1.0D publication content integrity implementation
  (`BUG-073`, `BUG-079`, `BUG-080`); R1.0E pinned verification and durability/
  performance acceptance bounded around credible failures (`DEBT-016`,
  `DEBT-017`); then R1.1 independent numerical expected answers and R1.2
  relational and reporting correctness prioritized per the maintainer
  priorities in `ROADMAP.md`, R1.3 expanded fault injection and recovery
  bounded around credible failures, and 3E.3C field-type and storage
  architecture. Each stage needs its own assignment and owner approval; no
  implementation is authorized by their listing here. Approved directions are
  in `docs/project/design/MAD_RESULT_INTEGRITY.md`.
- **Capability coverage gaps.** `docs/project/registers/UI_COVERAGE.md` records
  native parity gaps such as iOS composition authoring (desktop macOS/Windows
  authoring is implemented), iOS classic-composition viewing/refresh, typed
  parameter entry, MADQL authoring, export-format coverage on iOS, refresh
  cancellation, verification-state labelling and selected-result grids. An
  inventory entry is not a task.

These are evidenced candidates, not authorization to start them:

- **SQLite ownership (3E.3C.1).** Evidence resolves bundled SQLite 3.53.3 across
  targets and records the separately loaded system library, CLI SDK-header skew, flags,
  features and handle ownership; any vendor/flag/header/linkage cleanup still needs
  owner approval.
- **Field types and storage (3E.3C.2).** Agree acquired values, explicit
  interpretation, typed comparison, cache encoding, receipt versioning and canonical
  export; preserve precision, original offsets where applicable and existing offline
  results.
- **Local organization and independent invalidation (3E.3D.1).** Separate acquisition,
  report organization, pagination and appearance dependencies so regrouping and
  display changes can reuse verified materialized fields offline when safe.
- **Sampled preview (3E.3D.2).** Offer eligible fields under explicit row/byte budgets,
  separate sample storage from verified results, and label sample counts and totals.
- **Persistent preview (3E.3D.3).** AppKit and WPF docked/separate preview without
  weakening UIKit navigation, zoom and fast mode switching; only the latest preview
  may update the screen and its data source must be labelled.
- **Expressions, layout and grid.** Typed formulas/conditional formatting (3E.3E),
  generated layouts and printable bounds (3E.4), and a bounded data grid over a
  reviewed result (3F). User-controlled MADQL exchange (3G) remains the end-to-end
  acceptance direction.

## Owner decisions needed

- **Result integrity and verification (DESIGN-014/017, `MAD_RESULT_INTEGRITY.md`,
  R1.0C design revision 3 §11):** decide receipt v3 revision-3 schema (identity/
  execution/context/metadata/associations, canonical JSON/`metadataSha256`,
  opaque `MAD-SOURCE-IDENTITY-V1` sources with no raw endpoints) and whole-file
  SHA-256 binding,
  accelerated SHA-256 backend/linkage stance (`MADSHA256` fallback),
  verified-result ownership/platform adapters and private snapshot policy,
  receipt commit authority/lock discipline/failure reporting, verification
  states/delivery guarantees and performance budgets, private cache/context
  binding and explicit sharing, save/edit/no-restamp/promotion compatibility
  (`DESIGN-017`, `BUG-084`), legacy/unverified surface policy (D5), three
  historical categories/snapshot requirements (DESIGN-016), per-consumed-entry
  derived-layout content identity, field-version boundaries/parameter UX and
  the D1–D6 activation sequence. R1.0C recommendations are recorded as
  proposals only; approved D1/D3 directions are in `MAD_RESULT_INTEGRITY.md`;
  exact mechanisms are not approved.
- **Compatibility baseline (DESIGN-015):** decide when the storage and field-type
  architecture is stable enough to commit the supported containers, store
  revisions, receipt versions, logical field-type contracts, historical snapshot
  representations and migration/refusal matrix. No baseline or current revision
  is designated.
- **Historical report snapshots (DESIGN-016):** decide whether and when to pursue
  user-managed snapshots under the recorded proposal (format, consent,
  confidentiality, compatibility); no implementation is authorized.
- SQLite linkage and build-flag changes, if ownership evidence supports them.
- Field interpretation and temporal representation (DESIGN-008), group hierarchy and
  detail ordering (DESIGN-011), formula evaluation (DESIGN-004, DESIGN-007), generated
  layout overflow (DESIGN-005), selected-result grid (DESIGN-006), arrangement
  persistence (DESIGN-009), UIKit result trust (DESIGN-010), aggregate authoring
  surface (DESIGN-012) and financial decimal mappings (DESIGN-003).
- Decide whether to update or pin GNUstep libobjc2 so `@synchronized` initializes its
  hidden-class mutex before publishing it (`BUG-071`); requires separate runtime
  reproduction/patch and approval.
- Decide whether to add safe in-flight cancellation and/or prioritization for the
  merged visible-page scheduler (`DEBT-015`); any scheduling change must stay
  bounded, cancellable and isolated from shared renderer state.

## Proposals

- Measure and review before changing storage or scheduling. Any approved change needs
  a compatibility path for existing documents/caches and a rollback that preserves the
  prior valid publication and offline results.
- Keep one canonical shared-engine implementation per operation and keep platform
  adapters limited to genuine platform needs.
- Every substantive capability change records a UI coverage disposition through
  `mad-ui-coverage` (update, create, confirm or intentionally headless), and keeps
  owner-approved directions separate from pending implementation decisions.
- Maintainer priorities, the wishlist [§7 Extensibility](registers/TODO.md#7-extensibility)
  (including the data view and data explorer) and
  [§8 Connection Setup & Refresh for Shared Reports](registers/TODO.md#8-connection-setup--refresh-for-shared-reports)
  pilot candidate are recorded in
  [ROADMAP.md](registers/ROADMAP.md#maintainer-priorities-2026-12-29).

## Platform view

| Platform | Surface | Current status |
|---|---|---|
| iOS/iPadOS | UIKit Designer and Viewer, shared engine | Ordinary reporting, verification-state status and Viewer navigation are pinned by simulator suites; composition authoring/navigation, explicit Save As/recovery, typed-parameter entry, MADQL authoring and non-PDF exports are recorded gaps in `UI_COVERAGE.md`. |
| macOS | AppKit Designer/Viewer, native CLI, shared engine | Builds and tests with the Xcode workspace; AppKit print/export and Viewer paths share engine publication rules; composition authoring and per-node reports are implemented (smoke suites). |
| Windows | WPF Designer/Viewer, `.NET` client, headless engine/CLI | WPF uses `mad serve`; composition authoring/pane and per-node reports are implemented; numeric-format and aggregate inspector gaps are recorded in `UI_COVERAGE.md`/`DEBT-008`. |
| Linux | Headless engine/CLI, Docker toolchain | Source build and tests run in the pinned container; Linux suites govern headless behavior; no native Designer or Viewer exists on Linux. |

## Update contract

Substantial PRs update this file and `ROADMAP.md` when they change merged facts,
candidates, owner decisions or proposals. Follow `.claude/skills/mad-continuity/SKILL.md`.
Keep this file short: detailed evidence belongs in the registers, design documents or
private review evidence, never in private paths or raw logs here. Never move approved
queue items into this file by copy; link `TASKS.md` instead. Never edit `TODO.md`.
