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

### Commit-boundary invariants (corrective pass)

* A publication revalidates that `pendingResult` is still the execution's
  pending result after acquiring the publication gate and immediately before
  calling the shared commit transaction.  The pre-pin check is only a fast
  path; the authoritative check serializes with `beginRefreshResultWithError:`
  and `discardPendingResult:`.  A superseded refresh cannot publish, cannot
  clear a newer operation's pending state, releases only its own pins and
  staging, and leaves the prior verified result, timestamp and receipt intact.
* The committed generation manifest is captured from `generation.json` inside
  the publication transaction's state-install hook while the shared
  publication lock is still held, and is installed together with the result.
  The execution no longer rereads the receipt after releasing the publication
  gate, so a concurrent second writer cannot cause the installed manifest to
  describe a different generation.
* `MADocument` commit validation compares the shared canonical row-semantics
  fingerprint as well as the saved definition digest, refusing a refresh whose
  query, source or runtime parameter binding changed between preparation and
  commit.

```mermaid
sequenceDiagram
  participant A as Refresh A
  participant Exec as MADDocumentExecution
  participant Gate as publication gate
  participant Pub as MADPublication lock
  participant B as Refresh B
  A->>Exec: publishPendingResult(A)
  Exec->>Exec: early pending check (A still pending)
  Note over A,Exec: pause after early check (test seam)
  B->>Exec: beginRefreshResultWithError(B)
  Exec->>Exec: pendingResult = B
  A->>Gate: acquire
  Exec->>Exec: revalidate pendingResult == A
  alt superseded
    Exec->>Gate: release
    Exec->>Exec: release A pins; return stale error
    Note over Exec: B pending state and prior publication untouched
  else still current
    Exec->>Pub: commit A (validate row semantics + digest, write receipt)
    Pub-->>Exec: updateState captures manifest under lock
    Exec->>Gate: release
  end
```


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
through the shared portable
`MADPublicationRowSemanticsFingerprint(document, parameters)`
(`MADPublicationReceipt.h`): a SHA-256 over length-prefixed, typed fields
covering the selected root/default database and query, source endpoint fields,
custom SQL, tables and aliases, joins/links, predicates (including stored
literal operands), grouping, sort, query-limit mode and the typed runtime
publication parameter bindings.  Length prefixing prevents delimiter collisions
in SQL or text; type tags distinguish values with identical display strings
(for example `1`, `"1"`, `1.0`, `YES`, NULL and `""`).  Selected output columns
are intentionally omitted because changing projected display fields does not
change the row set.

* Layout/style edits and placing a label for a field that is already present in
  the verified rows' columns keep the result verified and reuse the materialized
  rows; no source fetch or refresh occurs.
* Field availability is checked structurally, not by row value: the active
  query fields and data-label/aggregate/group/barcode/image references for the
  rendered query are compared with the installed result's `columnKeys`.
  `isCurrentResultIncompleteForCurrentLayout` is true when a required field key
  is absent, or an ordinary report has an unbound/invalid binding.  A newly
  created query field (or a projection-only edit adding one) is not present in
  the prior materialized rows; because projection is excluded from the
  row-semantics fingerprint, it can use labelled design preview with a
  placeholder until a refresh materializes it, while export remains refused.
* A layout-only edit that adds a label for an existing query field absent from
  the materialized rows enters a clearly labelled **Design preview** when the
  row-semantics fingerprint still matches: the absent field renders the
  localized `[Missing field: <key>]` placeholder (or `[Missing field]` for an
  unbound binding), the previous verified result and receipt remain untouched,
  and final print/export is refused with `MADocumentErrorResultIncomplete`.
  SQL NULL, empty strings, numeric zero, empty sections and empty results are
  legitimate values, not missing fields.
* A query change that leaves the row-semantics fingerprint equal (for example a
  projection-only change or adding an unused query field) may display the prior
  rows only as a clearly labelled design preview; `isCurrentResultStaleForQueryChange`
  tracks both the store's query-change revision and the canonical fingerprint,
  so parameter-only changes with no store edit are detected too.  Export
  verification refuses the stale result and the prior receipt is not rewritten.
* A change to source, parameters (including a type change with the same display
  text), custom SQL, table/alias, join, predicate literal, grouping, sort or
  query-limit mode makes the fingerprint differ; the Viewer fails closed with
  "The query changed. Refresh the report to run it and view verified results."
  and does not render stale pages.
* A result acquired under binding A never becomes verified for binding B:
  `resultVerified` is false whenever the current query semantics/binding differ
  from the result's captured fingerprint, and a refresh prepared under changed
  semantics is refused at commit.
* `MADDocumentRenderDataSource` classifies a column key absent from the
  materialized table as an absent value (no error) instead of a datasource read
  failure, while real read/representation failures still produce structured
  render errors.  A cached column-identifier set avoids rescanning columns per
  cell.

```mermaid
stateDiagram-v2
  [*] --> Verified: refresh publishes current rows
  Verified --> Outdated: query revision, source, SQL or parameter change
  Verified --> Incomplete: layout adds field absent from rows
  Outdated --> Preview: row-semantics fingerprint equal
  Outdated --> RefreshRequired: fingerprint differs
  Incomplete --> Preview: row-semantics fingerprint equal
  Incomplete --> RefreshRequired: fingerprint differs
  Preview --> Verified: refresh publishes complete rows
  RefreshRequired --> Verified: refresh publishes complete rows
```

### Print/export refusal

`MADViewerController` verifies the result with
`verifyCurrentResultForExportWithError:` before presenting the print dialog,
share sheet or PDF export.  `MADActivityItemProviderPdf` also verifies before
creating or replacing `preview.pdf`.  A missing result, query-stale result,
incomplete-layout result (`MADocumentErrorResultIncomplete`) or damaged
generation is refused with localized "Print Unavailable" / "Export Unavailable"
messaging before spooling or destination replacement.  A verified prior result
remains exportable, including when the source is offline.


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
  document's own `MADDatabase` object (rejecting nil/unattributed or foreign
  sources), feeds row counts to the tracker, and finalizes on operation
  completion; `MADRefreshOperationReload` and `MADOperationRefreshReload`
  retain their existing formatting-phase message and periodic coalescing.
  Counts are reported as rows received/result rows; formatted pages are a
  separate phase and counter.
* Terminal row finalization is serialized by a lock: the refresh completion
  block and the finishing operation race safely, exactly one terminal delivery
  wins, cancellation claims the terminal state so a late success cannot
  overwrite it, and the MADQL path reports once from the finishing operation
  rather than racing a second terminal call with a different count.  A
  cancelled operation cancels its tracker before finishing and the refresh
  completion block captures the refresh weakly.
* `MADViewerController` owns a current operation identity for both the refresh
  group and reload operation, ignores callbacks from stale/foreign operations,
  accepts queued terminal progress from a just-finished operation until a newer
  operation takes ownership (so clearing the active operation cannot drop the
  final count or page position), cancels active work when
  leaving/dismissing/changing document, clears `_refreshing` only for its own
  operation, and uses the persisted publication timestamp
  (`publishedAtForResult:`) for offline reopen.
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

## 7. Viewer page scrubber (owner-authorized modernization)

The Viewer's right-edge navigation control was rebuilt in
`MADPageSlider.m/.h`, `MADSliderPageVertical.m/.h` and
`MADLabelPageSlider.m/.h`; Designer production gesture files were not changed.

* The permanent column of tiny 9-point page-number labels and the rotated
  `UISlider` were removed.  `MADSliderPageVertical` is now a custom vertical
  proportional control: top is the first page, bottom the last, in a 44-point
  wide right-edge touch column laid out within the superview's safe area.  The
  4-point rounded track uses semantic separator/system colors (redrawn for
  light/dark and enabled/disabled), with a 22-point thumb and highlight halo.
* A transient `MADLabelPageSlider` pill (semantic secondary background, label
  color, separator border, monospaced-digit Dynamic Type font) displays the
  localized grouped "Page 1,234 of 9,212" text beside the thumb while scrubbing
  and fades out through a single rescheduled timer after interaction.  No
  permanent labels or fixed 9-point styling remain.
* Controls are hidden, disabled and removed from accessibility for zero- and
  one-page reports.  The wrapper is an adjustable accessibility element with a
  localized label/value; increment/decrement move one page and deliver the
  terminal page immediately.
* Live scrubbing updates the track, page indicator and accessibility value
  immediately.  Delegate page changes are coalesced to the latest requested page
  at a 1/60 s minimum delivery interval; the released/cancelled page is snapped
  to a whole page and delivered immediately as the exact terminal page, with
  obsolete scheduled deliveries invalidated.
* `MADViewerController` synchronizes programmatic page changes through
  `setCurrentPageIndex:animated:`.  Tapping the existing status label opens a
  localized "Go to Page" alert for direct exact-page entry, validates the
  entered 1-based grouped/plain number against the total page count, moves to
  it and updates status and slider; invalid input is rejected.  Ordinary page
  swipes and page zoom remain the existing `UIPageViewController` and scroll
  view paths.
* Deterministic tests cover page counts 0, 1, 2, 3, 10, 100, 1000, 9212,
  200000, 331604 and 1000000; first/intermediate/final positions; rounding and
  clamping; zero-based index vs one-based display; grouped localized text;
  display-paced coalescing; exact release/cancel/outside-release pages;
  programmatic synchronization; accessibility adjustment; shrinking counts;
  indicator fade; and page-number entry parsing.

## 8. Interactive navigation and Designer gesture measurements

Method: iOS Simulator iPhone 17 Pro (`iPhone18,1`), Debug hosted `MAD Designer`
builds, same staged offline private large-report publication (331,603 rows, 9,212 pages),
isolated proxy endpoint down and simulator credentials removed.  The benchmark
attaches the real Viewer to a visible `UIWindow` and records `CADisplayLink`
callback intervals while driving the real `MADPageSlider` value-changed/release
events (at 1 or 4 events per display frame) and the real
`moveToPageAtIndex:` page-turn path; page movement, final page, frame intervals
and process footprint are recorded in the private evidence plists.  A system
notification permission alert was present over the app during the initial
baseline and corrected recordings; later corrected reruns were taken after the
UI test dismissed the alerts.  These are simulator event-driven measurements,
not physical-device finger measurements.

The table uses the baseline plist `interactive-baseline.plist` and the latest
corrected plist `interactive-corrected-rerun3.plist` (the preceding corrected
rerun `interactive-corrected-rerun2.plist` is within noise: first display
455.1 ms, same move counts ±1, frame p95 within 0.3 ms).  Two earlier corrected
runs in the same harness recorded first display 1760.1 ms and 1734.8 ms; those
were not reproduced by the later warm reruns or by the direct-view
real-layout benchmark below.  The first preview/fingerprint check measured
0.73 ms (fingerprint alone 0.18 ms), so the warm first-display comparison shows
no reproducible slowdown; the earlier cold-state variance and its exact cause
remain a disclosed limitation of this simulator harness.

| Scenario | Baseline `64482231c` | Corrected `dabecfdc8` | Notes |
| --- | --- | --- | --- |
| Slow scrub (120 frames, 120 events, incremental 8 pages/frame, final 2152) | 120 moves; frame p50 16.67 / p95 16.71 / p99 32.80 / worst 33.32 ms; 1 frame >33 ms; final exact | 113 moves; p50 16.67 / p95 17.11 / p99 18.48 / worst 31.73 ms; 0 frames >33 ms; final exact, latency 0.56 ms | live updates preserved; p99 improved |
| Rapid scrub (180 random frames/events, final 7886) | 180 moves; p50 16.67 / p95 16.70 / p99 16.74 / worst 33.35 ms; 1 frame >33 ms; final exact | 170 moves; p50 16.67 / p95 16.94 / p99 17.85 / worst 33.43 ms; 2 frames >33 ms; final exact, latency 0.25 ms | display-paced coalescing |
| Near-end scrub (120 frames/events ending 9211) | 120 moves; p50 16.67 / p95 16.70 / p99 16.76 / worst 33.33 ms; 1 frame >33 ms; final exact | 113 moves; p50 16.67 / p95 16.85 / p99 17.74 / worst 33.36 ms; 1 frame >33 ms; final exact, latency 0.39 ms | exact last-page release |
| Burst scrub (120 frames × 4 events = 480, final 4958) | 480 moves; p50 16.67 / p95 16.70 / p99 33.33 / worst 33.34 ms; 2 frames >33 ms; final exact | 113 moves; p50 16.67 / p95 17.16 / p99 33.33 / worst 33.34 ms; 2 frames >33 ms; final exact, latency 0.13 ms | obsolete moves bounded 480→113 |
| Ordinary page turns (60 frames, 4606→4665) | 60 moves; p50 16.67 / p95 16.71 / p99 16.73 / worst 33.35 ms; 1 frame >33 ms | 60 moves; p50 16.67 / p95 16.70 / p99 33.32 / worst 33.35 ms; 2 frames >33 ms | same UIPageViewController path |
| Warm first display (windowed, offline verified cache) | 459.7 ms | 459.5 ms (rerun2 455.1 ms; earlier cold-state runs 1760.1/1734.8 ms) | warm reruns match baseline |
| Final-page delivery latency | 0.02–0.17 ms | 0.13–0.56 ms | pacing adds sub-millisecond dispatch lag |
| Memory during scenarios (phys_footprint) | 48.9–64.0 MB | 51.0–60.5 MB (warm runs) | earlier corrected runs started ~66–68 MB; no growth trend |

Real-layout paging benchmark (`testLiveEmployeesPagingBenchmarkRealLayout`) on
the same simulator and cache (80 seeks × 2 passes plus sequential 30-page
draws): baseline layout lookup p50 0.216/0.001 ms, controller lookup p50
0.153/0.153 ms, visible draw p50 3.785/3.726 ms, sequential p50 3.691 ms;
corrected layout 0.220/0.001 ms, controller 0.157/0.150 ms, draw
3.919/3.715 ms, sequential p50 3.884 ms; warm/cold first display 220/204 ms
baseline and 207/210 ms corrected.  Differences are within simulator noise and
show no material paging/draw regression from the corrective pass; the
`MADDataTableFast` paging engine was not changed.  The synthetic interactive
harness did not reproduce the owner's subjective jumpiness on either revision;
both maintained ~60 Hz callback cadence, with the corrected scrubber reducing
page-controller work during burst/high-rate scrubbing and removing the old
label-column/layout rendering.  Real touch-scrubbing smoothness on physical
hardware remains unverified.

### Designer gestures (protected Baseline / final check)

Designer production gesture and scroll sources have no diff in this pass.
A focused XCTest UI automation run (`MADDesignerUITests
testDesignerNestedScrollingZoomAndElementGestures`) opens the grouped London
sample in Designer and uses real coordinate touch events (not just
`zoomScale` assignment): double-tap zoom, pinch, outer document pan, nested
section pan, element selection/tap and element drag, followed by double-tap
zoom cycling.  Baseline `64482231c` and corrected runs both completed with
screenshots and simulator recordings; the final recording shows the grouped
report with overflowing sections scrolling, an element selected and dragged
with its selection outline, and the zoom cycle.  This complements the
existing unit suites covering scroll-view frame geometry, rotation invariance
and element/section lookup.  The environment's XCUITest accessibility tree is
empty (pre-existing test-infrastructure limitation), so verification is
visual/gesture-video plus non-crash/foreground assertions rather than
accessibility queries.

## 9. Verification summary (UX.3 branch)

### Corrective pass (2026-12-18)

Corrective pass commits on `feat/ios-ux3-ordinary-report` (start head
`64482231c`, branch base `5526272`):
`fe96043b7` (owner-provided `mad-ios-navigation` guide and skill check),
`8177ecc2f` (shared publication-gate/manifest hardening, structural
field-availability/design-preview/export refusal, canonical typed
row-semantics fingerprint, render absent-column classification) and
`dabecfdc8` (progress terminal/lifecycle hardening, Viewer page scrubber and
page entry, localization, deterministic tests and benchmarks), plus test-only
commit `8ce87306a` (adds the newly created unmaterialized query-field preview
placeholder assertion to `testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification`;
executable source is identical to `dabecfdc8`).  The
owner patch `MAD-iOS-Navigation.patch` matched the expected SHA-256
`54de4fbe2d81ee23a8b1ffc43f118cdab5627c697f79c1fac55cc4cdd1d4a25c`,
applied cleanly and `python3 scripts/dev/check_mad_skills.py` verified 17 guide
headers and 112 literal anchors.

* Shared execution/publication tests (`MADOrdinaryReportTests`): superseded
  refresh rejection and newer pending preservation, commit-locked manifest
  identity under receipt replacement, parameter-only/typed binding
  invalidation, delimiter-collision and predicate-literal fingerprint
  differences, unmaterialized existing-field incomplete preview with placeholder
  rendering and export refusal, newly created/projection-field incomplete
  preview with placeholder, unbound/invalid binding incompleteness, and
  legitimate NULL/empty/zero preservation.  Layout-only reuse of a materialized
  field remains verified; prior results, receipts, timestamps and pins are
  preserved on refusal/cancellation; offline reopen, dirty session refresh,
  Save/Save As and external-replacement tests pass.
* Hosted `MAD Designer` unit suite final run (rerun at test commit `8ce87306a`): 154 passed, 0 failed, 6 skipped
  (`MADOrdinaryReportTests` 20 cases including private-fixture cases;
  `MADStatusLabelRefreshTests` 32 cases).  The 6 skips are private-fixture/live
  benchmark tests when simulator staging is absent; five were executed
  separately with staged private data and passed (live phases A/B/C, interactive
  navigation benchmark, real-layout paging benchmark); the disposable
  331,604-page variant was not rerun in this corrective pass and retains its
  earlier branch measurement.  The final focused hosted run with staged fixture
  also passed all deterministic progress/scrubber tests (paced delivery, exact
  final page, cancellation/replacement, nil/foreign database notifications,
  concurrent terminal finalization, terminal survival after completion,
  page-number parsing, localization, accessibility adjustment).
* `MAD` framework simulator suite: 970 tests, 0 failures, 0 skipped.
* `MAD Viewer` target built successfully; `MADDesignerUITests
  testDesignerNestedScrollingZoomAndElementGestures` ran with real coordinate
  gestures on the grouped London sample and passed (visual/recording
  evidence); Designer production gesture handling has no diff.
* Private live report acceptance (three separate simulator processes):
  phase A refreshed twice, materialized/verified 331,603 rows and 9,212 pages,
  browsed sampled pages, edited label style, saved and closed (exit 0, 28.5 s);
  phase B reopened in a fresh process offline with verified generation, patched
  layout, unchanged timestamp and zero endpoint accepts; phase C rejected a
  refresh against the isolated endpoint down, retained the prior verified
  result and page, then reconnected and retried successfully (exit 0; accept
  count 2→2 during offline phase, 3 total after successful retry).  Private
  recordings/screenshots/state remain in the private evidence directory.
* Performance: baseline `64482231c` and corrected `dabecfdc8` measured on the
  same simulator, build configuration and staged offline private large-report cache;
  interactive scrub/page-turn scenarios and real-layout paging tables are in
  §8.  No material paging/draw regression was observed; the synthetic harness
  did not reproduce subjective touch jumpiness on either revision, and physical
  device touch smoothness remains unverified.  Private raw plist/JSON/log
  evidence is retained outside the repository; only sanitized summaries are
  published.
* Localization: 9 new UI keys catalogued in `Localizable.xcstrings` with
  de/es/ja/pt-BR/zh-Hans translations; `scripts/localization/sync_catalog.py
  --check` (1383 literal keys, 30 constants, 0 unresolved) and
  `check_translations.py --require-complete` clean; repository static gates
  (`check_links.py`, `check_site_facts.py`, `localization/audit.py`,
  `check_source_lists.py` 397 files, `versions.py check`,
  `check_mad_skills.py`, `scripts/docs/check_registers.py`) passed.
* macOS: clean `./Mac/build.sh --smoke-test` passed all suites and rebuilt the
  12 frameworks/app; native CLI build (`./Mac/build.sh --cli`) succeeded and
  `CLI/Tests/run-cli-tests.sh` passed 284/284.
* Linux: full `./Linux/build.sh` passed 135/135 suites and
  `./Linux/build.sh --verify` passed 58 verify items and MADSERVE 493/493 at
  code head `dabecfdc8`.
* Windows: isolated source snapshot of `dabecfdc8` (archive SHA-256
  `c190669f454577a5bb67338a9eb858d1d884bf3ccad7aa3c43f7222cf99a1b6c`;
  test-only `8ce87306a` changes only a Designer unit test not compiled on
  Windows) built and tested in `C:\dev\MAD-ux3-corr-dabecfdc8`, leaving
  `C:\dev\MAD` clean at `1d81b399c`: `build.ps1 -SkipToolchain` built 135
  executables with 0 failures and all 134 engine suites plus smoke passed
  (1,582 tests, 13 needs, 118 skips, 0 failures; `MADPublicationIntegrityTests`
  5/5); `Mad.Client.Tests` 25/25 and `Mad.Designer.Windows.Tests` 229/229
  passed. Logs are retained in the private evidence directory; the isolated
  Windows build directory was removed after copying logs.

### Earlier UX.3 branch verification

* Red base evidence: first ordinary refresh red on base reproduced
  `E_GENERATION` code 17 before the shared execution change; after the change
  the same test passes.
* Private live UIKit workflow (three separate simulator test processes) and
  `MAD`/`MAD Designer` hosted suites passed as described above; macOS, Linux
  and Windows portable verification passed on the branch, with the earlier
  Windows isolated checkout of pre-rebase commit `486c091ed` (content-equivalent
  to rebased `3dfac0b3a`) producing 135 executables and `Mad.Client.Tests`
  25/25, `Mad.Designer.Windows.Tests` 229/229.
