# Ordinary-report execution, publication and progress (UX.3)

This record documents the UX.3 architecture on PR branch `feat/ios-ux3-ordinary-report`, based on
merged master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (PR #125, tree-equivalent to its
candidate `dad077ca5679e20b7bab625152a6b95eb394a21a`).  It covers the
shared portable execution component used by UIKit `MADocument` and headless
`MADHeadlessDocument`, the UIKit offline/publication policy, the design-preview
boundary, responsive row progress, and the measured paging/index behavior.

## 1. Problem and root cause

The customer report and an app-created ordinary report failed on their first
UIKit refresh with `E_GENERATION` code 17 ("This cache belongs to a modern
publication receipt; this document type cannot update it. Refresh it with the
headless engine.").

At the publication commit point `MADPublicationCommitPendingResultWithHooks`
writes the pending generation's `<UUID>.mdcache` map into the cache directory
before taking the publication lock.  `MADPublicationCacheHasRetainedModernGeneration`
then scans every `.mdcache` leaf except the document's stable `<hash>.mdcache`.
The freshly written pending UUID map was counted as a foreign retained modern
generation.  Because UIKit `MADocument` did not implement the receipt read and
install selectors, the commit path had `writeReceipt = NO`; seeing a "foreign"
modern generation without permission to write a receipt, it refused with
`E_GENERATION` code 17.

The same ownership split meant UIKit read its cache through the permissive
legacy path, did not verify a receipt before display/export, staged dirty work
in the shared durable namespace, and had no binding between a saved archive's
bytes and the generation receipt.  Headless had its own copy of table, locks,
publication and cleanup logic in `MADHeadlessDocument`, so fixes landed on only
one adapter.

## 2. Ownership before and after

### Ownership table

| Concern | Before (UIKit / headless) | After UX.3 shared owner | Native adapter keeps |
| --- | --- | --- | --- |
| Current/pending/node results and row table | Separate ivars and locks in `MADocument` and `MADHeadlessDocument` | `MADDocumentExecution` | `dataTable`/`currentResult` forwarding and UIDocument/NSDocument lifecycle |
| Publication gate and staging lease | Duplicated in each document | `MADDocumentExecution` calling `MADPublication` | `cachedFilesDirectory` (durable namespace or private session directory) |
| Generation receipt read/write and parameter verification | Headless only; UIKit had no receipt selectors | `MADPublicationReceipt` through `MADDocumentExecution` | Platform file-write options via `writePublishedColumnMapData:toURL:error:` |
| Ownership exclusion for own pending map | None; UUID pending map counted as foreign | `MADPublicationCacheHasRetainedModernGenerationIgnoring` with exact own staged map leaf names computed by the commit transaction | — |
| Strict cache read state (`Missing`/`Legacy`/`Verified`/`Invalid`) | UIKit fell back to legacy stable-map read | `MADDocumentExecution -loadPublishedResultWithParameters:`; UIKit loads only `Verified` | UI first-use/Refresh-required messaging and user-triggered refresh |
| Durable vs working-definition identity | Dirty refresh could write the shared cache; save did not bind receipt digest | `MADocument` chooses durable namespace only for a clean saved report; `prepareForRefreshWithError:`; session cache for dirty/unsaved work; receipt restamp after same-path save | UIDocument file coordination, save panel, document file URL/digest capture, Save As rebinding |
| Generation pin lifetime | Owned separately by each adapter | `MADDocumentExecution` pins pending/node generations before commit and releases previous pins after install; clears on close/dealloc | Optional `pinnedRenderResult` hook for platform render/export holds |
| Export verification | Advisory/absent on UIKit | `MADocument -verifyCurrentResultForExportWithError:` before print/share/PDF spooling | Localized alert presentation and destination choice |
| Refresh cancellation/publication race | Duplicated | `MADOperationRefresh` commit gate and `MADDocumentExecution` discard/staging ownership | Operation queue and UI progress observation |

### Before

```mermaid
flowchart LR
  Viewer[MADViewerController] --> UIDoc[MADocument UIDocument]
  UIDoc --> UITable[UIKit row table + private locks]
  UIDoc --> LegacyRead[Legacy stable .mdcache read]
  UIDoc --> SharedCache[(Shared document cache directory)]
  MacApp[Mac / CLI / serve] --> Headless[MADHeadlessDocument]
  Headless --> HTable[Headless row table + private locks]
  Headless --> Pub[MADPublication commit]
  Pub --> SharedCache
  Headless --> Receipt[MADPublicationReceipt]
  Pub -. fresh UUID.mdcache seen by scan .-> EGeneration[E_GENERATION code 17 when UIKit writeReceipt=NO]
```

### After

```mermaid
flowchart LR
  Viewer[MADViewerController] --> UIDoc[MADocument UIDocument]
  Viewer --> Progress[MADOperationRefreshReload + MADProgressTracker]
  MacApp[Mac / CLI / serve] --> Headless[MADHeadlessDocument]
  UIDoc -->|MADDocumentExecutionHost| Exec[MADDocumentExecution]
  Headless -->|MADDocumentExecutionHost| Exec
  Exec --> Table[MADDataTableFast row table]
  Exec --> PubLock[MADPublication lock / staging / pins]
  Exec --> Receipt[MADPublicationReceipt generation.json]
  Exec --> Namespace{Clean saved?}
  Namespace -->|yes| Durable[(Shared durable cache namespace)]
  Namespace -->|dirty / unsaved| Session[(Owned private mad-session UUID directory)]
  UIDoc --> SavePath[Save / Save As / external replacement / UIDocument lifecycle]
  SavePath --> Exec
  Viewer --> Preview[Design preview policy: verified rows or row-semantics-safe prior rows]
```

## 3. Shared execution and lifecycle contract

* `MADDocumentExecutionHost` is the complete platform boundary: file URL,
  document store, `cachedFilesDirectory`, the platform column-map writer, an
  optional pinned render result, and the UIKit strict-read flag.  Every other
  publication member is implemented once in `MADDocumentExecution`.
* `MADocument` (UIKit) and `MADHeadlessDocument` forward their cache,
  result, publication, receipt, pin and verification members to their
  `MADDocumentExecution`.  Neither adapter holds a second row table or a
  second publication lock.
* The publication commit excludes only the exact `<generation>.mdcache` leaf
  names belonging to this transaction's own staged results (including node
  results) and only when each result's map URL is directly in the cache
  directory with the canonical leaf name.  Any other UUID map — foreign,
  concurrent, incomplete or corrupt — still counts as a retained modern
  generation.  No general UUID exemption exists.
* `MADocument` uses strict reads: `Missing` (first use), `Legacy` (pre-receipt
  stable cache), `Invalid` (damaged/incomplete/foreign modern publication) and
  `Verified`.  Only `Verified` installs a result.  Error messages shown to users
  contain no receipt/headless-engine jargon.
* A clean saved report refreshes into the durable namespace.  A working copy
  with unsaved edits (or an unsaved report) stages and publishes into an owned
  private `mad-session-<UUID>` directory (`0700`) and never alters the durable
  publication or receipt.  The session directory is removed on close/dealloc.
* A clean saved report whose on-disk bytes changed externally refuses refresh
  before staging (`MADocumentErrorSourceChanged`), preserving the prior result,
  publication files and external bytes.
* A same-path save during a clean refresh rebinds the expected definition
  digest only when the definition the refresh prepared is the one saved; after
  the refresh the committed result is verified against the saved bytes.  A
  Save As during an in-flight refresh is refused with
  `MADocumentErrorSaveDuringRefresh` before any destination or archive write.
* A same-path save after a verified result restamps `definitionSha256` in the
  receipt under the publication lock, preserves `publishedAt` and verifies the
  new archive bytes; failure rolls back or clears the verified mark.  Save As
  rebinds the document store/cache namespace and clears the result because the
  new identity has no publication of its own.
* Publication cancellation before the commitment boundary discards only the
  staging it owns, leaves the previous verified result, timestamp and receipt
  unchanged, and removes the staged generation files.

## 4. Result presentation, missing fields and design preview

### Missing-field characterization (existing + UX.3 boundary)

| Value state | Dynamic text element (normal) | Dynamic text (design preview) | Field-backed image | Barcode field slot |
| --- | --- | --- | --- | --- |
| Typed value | Formatted value | Formatted value | Decodes field PNG | Encodes payload |
| Empty string | Empty text, no error | Empty text, no error | Zero-length = intentional blank placeholder | Canonical payload refusal (empty not encoded) |
| SQL NULL (`NSNull`) | Empty text, no error | Empty text, no error | Blank, no error | Slot suppressed / omitted |
| Missing key or no row (Absent) | Empty text, no error (characterized) | Explicit localized placeholder `[Missing field: <key>]` (or `[Missing field]`) | Structured `MADFieldImageErrorValueAbsent` error naming the key | `MADBarcodePayloadErrorMissingField` |
| Read failure | Structured render error, empty text | Same structured render error | `MADFieldImageErrorReadFailed` wrapped render error | Read error propagated before encoding |

The normal rendering path was characterized before changing it; final rendering
keeps the existing blank-for-absent behavior and read failures remain
structured errors.  Design preview is the only place an absent text field
renders as an explicit placeholder, and it never claims the rows are verified.

### Design preview boundary

`MADocument` snapshots the row-producing query semantics at prepare/commit/load
(`MADocumentRowSemanticsSnapshot`): source endpoint fields, custom SQL, tables
and aliases, joins/links, predicates, grouping, sort and runtime publication
parameter values.  Selected output columns are intentionally omitted because
changing the projected display fields does not change the row set.

* Layout/style edits and placing a field that already exists in the verified
  rows keep the result verified and reuse the materialized rows; no source
  fetch or refresh occurs.
* A query change that leaves the row-semantics snapshot equal (for example a
  projection-only change) may display the prior rows only as a clearly labelled
  **Design preview**, with missing fields shown as placeholders.  Export
  verification still refuses the stale result, and the prior receipt is not
  rewritten.
* A change to source, parameters, custom SQL, table/alias, join, predicate,
  grouping, sort (including changed DISTINCT/custom SQL) makes the snapshot
  differ; the Viewer fails closed with "The query changed. Refresh the report to
  run it and view verified results." and does not render stale pages.
* `resultVerified` is false whenever the current query revision differs from
  the revision the result was refreshed for, so a prior snapshot is never
  relabelled verified for a changed query.

### Print/export refusal

`MADViewerController` verifies the result with
`verifyCurrentResultForExportWithError:` before presenting the print dialog,
share sheet or PDF export.  `MADActivityItemProviderPdf` also verifies before
creating or replacing `preview.pdf`.  A missing result, query-stale result or
damaged generation is refused with localized "Print Unavailable" /
"Export Unavailable" messaging before spooling or destination replacement.  A
verified prior result remains exportable.

## 5. Responsive row progress

Inspection of `MADOperationRefreshReload.m` at
`617f6a979d402862ed17b8ad892b756e2f57ebf5` against its parent showed the
replacement queued an unbounded main-queue block per notification, reset
`updatePending` before UI delivery, could drop/duplicate final counts, and
detached the controller from completion; the row notification observer was
also unfiltered by document database.  These defects explain plateau/stale
counts; the original private log did not capture a 98,000-row plateau directly.

UX.3 replaces that path with a reusable, operation-scoped coalescer:

* `MADProgressTracker` (MADFoundation) keeps only the latest value, allows at
  most one pending UI delivery, enforces a minimum interval (~30 Hz for rows),
  delivers the terminal value exactly once with immediate scheduling, drops
  stale scheduled blocks after cancel/finish, and clears its handler/scheduler
  so no timer or block retains the operation.
* `MADOperationRefreshReload` filters `MADNotificationDidReadRowsName` by the
  document's own `MADDatabase` object, feeds row counts to the tracker, and
  finalizes on operation completion; `MADRefreshOperationReload` and
  `MADOperationRefreshReload` retain their existing formatting-phase message and
  periodic coalescing.  Counts are reported as rows received/result rows;
  formatted pages are a separate phase and counter.
* `MADViewerController` owns a current operation identity for both the refresh
  group and reload operation, ignores callbacks from stale/foreign operations,
  cancels active work when leaving/dismissing/changing document, clears
  `_refreshing` only for its own operation, and uses the persisted publication
  timestamp (`publishedAtForResult:`) for offline reopen.
* First use/obsolete/damaged cache shows a localized accessible Refresh-required
  message and never starts an automatic network refresh on open.

Deterministic tests cover a stalled UI, a burst, a final partial batch, a real
phase change, cancellation, rate spacing, cross-document filtering, and stale
viewer callbacks.

## 6. Paging, index inventory and measured behavior

### Index and lookup inventory

| Layer | Created by | Schema / reader | Query plan / mechanism | Purpose |
| --- | --- | --- | --- | --- |
| Portable document store | `MADStoreSchema` (`CREATE INDEX IF NOT EXISTS idx_<Entity>_<rel>`) | 25 entity tables and 52 relationship/position indexes in the customer report store; `MADStore` reads rows via `objectForEntity:identifier:` and relation queries | `SQLite` B-tree indexes on relation identifier columns and positions | Keep document load, store hydration and edits bounded without scanning entities |
| Materialized row table `.maddb` | `MADDataTableFast -createIndex` / `MADQueryCacheIndexCreate` during bulk load | Table `t<namespace>` with one column per result field; composite sort index `i0` over all sort/group columns plus single-column indexes `i1..iN`; all use the report's typed collation (`LSASC` etc.) | SQLite index scan/order for `enumeratorForKeyObjectsSorted` and group aggregate lookups; `MADDataTableFast -sortUsingDescriptors:` records `groupKeyIndexes` used by formatter group comparison | Order/group rows and serve group-key aggregation without sorting in memory |
| Row cell lookup | `MADDataTableFast -selectStatementForColumn:database:error:` | Prepared `SELECT <col> FROM t<namespace> WHERE rowid = ?`, reused per column | Observed plan: `SEARCH t… USING INTEGER PRIMARY KEY (rowid=?)` | O(log N) row/column access for page drawing and group aggregate row slices |
| Page index / layout cache `.madac` | `MADArrayCaching` (`ac (ci INTEGER PRIMARY KEY, ck NONE)`) | `INSERT INTO ac (ci, ck)`, `SELECT ck FROM ac WHERE ci = ? LIMIT 1 OFFSET 0`, count `SELECT ci FROM ac ORDER BY ci DESC LIMIT 1 OFFSET 0`, in-memory `_cachedElements` after first read | Observed page lookup plan: `SEARCH ac USING INTEGER PRIMARY KEY (rowid=?)`; observed count plan: `SCAN ac` (one-time cached count) | Deep page seek resolves page layout/index by integer page key through the primary-key B-tree, then unarchives once and caches in memory |
| Formatter page access | `MADReportFormatter -layoutEnumerator:` / `rowIDFirstOfPage:` / `rowIDLastOfPage:` | Indexed `reportLayout[pageIndex]` and `reportIndexes[pageIndex]` reads (not cursor enumeration) | Direct primary-key lookup in `ac`, O(log pages) per page + unarchive; subsequent same-page reads hit `_cachedElements` | Serve deep random seeks and page navigation without replaying rows from page 0 |
| Row pagination | `MADReportFormatter` page/index caches keyed by layout hash, paper size and generation identifier | Page layout points at `detailRowId`; formatter does not re-query the source | Page draw reads only the row IDs on that page through rowid lookup | Keep deep page display independent of source access and result row count |

Bulk insertion uses `beginBulkInserts`/`endBulkInserts` transactions, index
creation after insert, and immutable/pinned read connections; no UX.3 change
modified `MADDataTableFast`, its synchronization, bulk insert, transaction
semantics, ownership, or type system.  No speculative optimization or cache
migration was introduced.

### Real-layout paging measurement (iOS Simulator iPhone18,1, not a physical device)

Offline fresh-process fixture, 331,603 materialized rows → **9,212 actual pages**
(rows are not pages).  The report's published generation was loaded from
verified storage with the isolated MySQL endpoint disconnected and simulator
credentials removed.

| Measurement | Value |
| --- | --- |
| Warm first display (existing `.madac` cache, view ready) | 212 ms |
| Cold first display (document `.madac` files removed, reformat from rows) | 208 ms |
| Open time warm / cold | 111 ms / 35 ms |
| First page draw warm / cold | 18 ms / 12 ms |
| Random seeks (80 pages: 50% uniform, 50% final 10%, including last page) | pass 0 layout lookup p50 0.22 ms / p95 0.30 ms / worst 1.32 ms; controller lookup p50 0.16 ms / p95 0.31 ms / worst 0.55 ms; visible draw p50 3.76 ms / p95 4.60 ms / worst 6.06 ms |
| Same 80 pages, second pass | layout lookup p50 0.001 ms (in-memory hit); visible draw p50 3.71 ms / p95 3.81 ms / worst 3.88 ms |
| Sequential 30-page draw near middle | p50 3.63 ms / p95 3.90 ms / worst 4.84 ms (stall proxy; no multi-frame stalls observed in this sample) |
| Memory (phys_footprint) | 32.5 MB before display → 57.5 MB after cold display → 69.9 MB after 80×2 seeks |
| Cache storage (result, receipt, layout `.madac`) | ~63.6 MB |
| Source activity | 0 endpoint accepts during offline open/display/seeks; proxy log unchanged |

The measurement separates indexed page-layout lookup, page-controller/view
lookup and visible bitmap draw.

### Disposable large-page variant (same simulator, not a physical device)

An in-memory, never-saved disposable variant of the lab layout marked the detail
band as **Page Break After** (`wrappingStyle = 2`, a supported report pagination
rule).  With the same 331,603 verified rows this produced **331,604 actual
pages** (exceeding the 200,000-page target; rows were not counted as pages):

| Measurement | Value |
| --- | --- |
| Achieved pages / target | 331,604 / 200,000 |
| Layout build (cold, forced reformat from rows) | 8.70 s |
| Memory (phys_footprint) before / after layout | 52.6 MB → 58.8 MB |
| Layout/index cache storage after build | ~270.6 MiB (283,776,136 bytes) |
| Near-end + uniform random seeks (60 pages, including last page) | layout lookup p50 0.03 ms / p95 0.21 ms / worst 0.30 ms; controller lookup p50 0.16 ms / p95 0.22 ms / worst 0.42 ms; visible draw p50 0.77 ms / p95 0.85 ms / worst 1.51 ms |
| Source activity | none during layout build/seeks (variant result comes from the verified generation; isolated endpoint disconnected) |

The page-layout lookup stays sub-millisecond near page 331,604 because the
`.madac` primary-key lookup is O(log pages) and the drawn page reads only its
own row IDs; visible draw is the dominant cost.  Simulator timings are not
physical-device results.

## 7. Verification summary (UX.3 branch)

* UIKit hosted tests: `MADOrdinaryReportTests` (14 tests) and
  `MADStatusLabelRefreshTests` (25 tests); full `MAD Designer` unit suite 147
  tests, 0 failures (5 live-fixture tests skipped when private staging absent).
* Red base evidence: first ordinary refresh red on base reproduced
  `E_GENERATION` code 17 before the shared execution change; after the change
  the same test passes.
* Private live UIKit workflow (three separate simulator test processes):
  phase A refreshed twice, verified 331,603 rows / 9 distinct departments
  against independent native SQL multiset digest (327,309 distinct tuples),
  browsed 8 sampled pages including first/middle/last, edited label style,
  saved, removed credentials and closed; phase B reopened in a fresh process
  offline with verified generation, unchanged timestamp/patched layout, 9,212
  pages and zero endpoint accepts; phase C rejected a refresh with the isolated
  endpoint down, retained the prior result and rendered a retained page, then
  reconnected and retried successfully to a new verified generation.  Sanitized
  screenshots and state are in the private evidence run directory.
* `MAD` framework suite: 970 tests, 0 failures (including the new
  missing-field characterization and own-pending-map tests).
* Localization: new UI strings catalogued and translated for de/es/ja/pt-BR/
  zh-Hans; `scripts/localization/sync_catalog.py --check` and
  `check_translations.py --require-complete` clean; repository static gates
  (source lists 397 files, links, site facts, translations, versions, register
  check) passed.
* macOS: clean `./Mac/build.sh --smoke-test` passed all suites and rebuilt the
  12 frameworks/app; native CLI build succeeded and `CLI/Tests/run-cli-tests.sh`
  passed 284/284.
* Linux: `./Linux/build.sh` passed 135/135 suites (including
  `MADPublicationIntegrityTests` 5 checks) and `./Linux/build.sh --verify`
  passed 58 verify items and MADSERVE 493/493.
* iOS apps: `MAD Designer` hosted unit suite 147 tests passed (5 live-fixture
  tests skipped without private staging) and `MAD Viewer` built successfully.
* Windows: isolated checkout of pre-rebase commit `486c091ed` (content-equivalent
  to rebased `3dfac0b3a`; shared/engine source identical through `d6803fd56`)
  under `C:\dev\MAD-ux3-486c091ed`, leaving `C:\dev\MAD`
  untouched; `Windows/Engine/build.ps1 -SkipToolchain` built 135 executables
  with 0 failures, including `MADPublicationIntegrityTests` (5/5);
  `dotnet test` passed `Mad.Client.Tests` 25/25 and
  `Mad.Designer.Windows.Tests` 229/229.  Evidence logs stay in the private run
  directory.
