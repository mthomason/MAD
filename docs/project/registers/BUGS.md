# BUGS.md

A running triage list of defects, quirks, and suspicious behavior surfaced by the
unit-testing effort. Each entry is locked down by a characterization test so the
behavior is documented even before it is fixed.

**Fixed defects are archived.** An entry whose defect is fixed moves -- full text,
commit hashes, tests and all -- to [`BUGS_FIXED.md`](BUGS_FIXED.md), and a one-line
index of it stays below its framework heading here, so a reference to "BUGS.md, the X
entry" still lands. This file is the open record: what is still wrong, still
suspicious, or deliberately left as it is.

Status key:

- **Confirmed** -- reproducible proof (test, command or source-level reproducer)
  shows the behavior is wrong; treat as a defect.
- **Investigate** -- suspicious but missing evidence or a needed decision; record
  what proof is missing.
- **Quirk** -- odd implementation detail that happens to produce correct output;
  state the rationale.
- **Intentional** -- deliberate behavior; state the rationale and authority.
- **Open** -- legacy status for known, unfixed entries.
- **Fixed** -- corrected; the complete entry has been moved to `BUGS_FIXED.md`.

New structured entries use stable `BUG-NNN` identifiers and the fields required by
`mad-engineering-review` (component, status, source path/symbol, evidence or reproducer,
impact, next decision or missing proof). Cross-links name one primary entry. Legacy
entries without an ID remain valid legacy text and are not rewritten. Partly fixed
entries stay open, and a pending PR issue stays open until the target revision supports
the fix; only then is the complete entry moved to `BUGS_FIXED.md`.

## MADAPI

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADDatabaseConnection` subclasses do not survive the base class's `NSCopying` / `NSCoding`
- `MADDatabase` is NSCoding-only, so secure archiving rejects it
- `MADConnectionViewController` / `MADConnectionSQLGenericViewController` `-databaseConnection` threw an NSString
- `MADDatabaseDataBinding`: `nil` vs `[NSNull null]` handled inconsistently
- `MADDatabaseDataBinding` turned malformed, empty or out-of-range Decimal values into SQL NULL
- `NSStringFromMADQueryType`: "TypeCache" missing for `MADQueryTypeCacheIndexDropParameters`
- `NSStringFromMADQueryType`: `MADQueryTypeSampleDataTableRange` unmapped

## MADDataStructures

*Archived (fixed; full text and tests in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The linked list and queue leaked their node chains on deallocation
- `MTEdge`'s convenience initializer dropped its object
- `MTGraph -removeVertex:` left edges that name the removed vertex

## MAD (framework)

### BUG-056 — Invalid or unset aggregate functions and scopes silently became SUM or an unfiltered report
- **Component:** MAD aggregate query generation / CLI layout interchange
- **Status:** Confirmed (reproduced by unit and CLI process tests; fixed on PR branch `fix/3e3b1-aggregates` commit `449bcb9f5`, pending review/merge)
- **Where:** `MAD/Source/MADQueryCacheAggregateFunction.m` (`NSStringForAggregateFunctionType`, `-getSql:`), `CLI/Source/Authoring/MADCLILayoutInterchange.m` (`+modelForDocument:query:error:` aggregate emit branch).
- **Reproducer:** On base `a28e3afaf`, `MADQueryCacheAggregateFunction` mapped `MTAggregateFunctionTypeUnknown`, `MTAggregateFunctionTypeNotSet` and every unmatched function value to `SUM`, and its scope switch let any non-page/section value fall through to report scope. CLI layout emit likewise initialized `function = @"sum"` and `scope = @"report"` and only replaced known enum cases, so a stored aggregate with an unknown function or scope was emitted as SUM or report instead of being refused. Unit tests now feed unknown/unset/numeric-invalid function values and unknown scope and assert nil SQL plus an error; CLI `run-aggregate-render-tests.py` checks layout rejection for `median`/`worksheet`/missing group, and mutates a stored aggregate's `functionType` and `groupType` to 99 (`layout emit` refuses E_LAYOUT and creates no output).
- **Impact:** A malformed, newer or older stored aggregate could silently render a whole-column SUM or an unfiltered report aggregate, producing plausible but wrong totals. It now fails with an actionable aggregate/layout error before display or export.
- **Next decision / missing proof:** Fix is on branch `fix/3e3b1-aggregates` (commit `449bcb9f5`), pending review/merge; keep open until merged. Existing invalid-function authoring checks remain the user-facing validation; no new functions are added.
- **Test:** `MADQueryCacheAggregateFunctionTests testUnknownAndUnsetAggregateFunctionsAreRefused`, `testUnsupportedAggregateScopeIsRefused` (Apple/Linux/Windows copies); `CLI/Tests/run-aggregate-render-tests.py` `unknown_function`, `unknown_scope`, `unknown_group`, `stored_unknown_function`, `stored_unknown_scope`.

### BUG-057 — SUM and AVG over non-numeric fields rendered a fabricated zero instead of refusing
- **Component:** MAD aggregate query generation / rendered exports
- **Status:** Confirmed (reproduced on base `a28e3afaf`; fixed on PR branch `fix/3e3b1-aggregates` commit `449bcb9f5`, pending review/merge)
- **Where:** `MAD/Source/MADQueryCacheAggregateFunction.m` (`-getSql:` arithmetic field-type check).
- **Reproducer:** On base, a report-footer `SUM` over the synthetic text column `label` (`Beta`, `alpha`, `gamma`) rendered `0` in JSON-report; `SUM` over a BLOB column was likewise not refused. The candidate refuses the query with `SUM requires a numeric field` and the export exits E_OUTPUT without producing a file; `MEAN` is covered identically. `COUNT`, `MIN` and `MAX` remain supported for non-numeric fields. Tests cover String, Blob, Date and Unknown column types; numeric Bit/Integer/Short/Long/LongLong/Int24/Float/Double/Number/Decimal types remain accepted.
- **Impact:** Users could receive a convincing zero total for an aggregate that has no numeric meaning. Unsupported arithmetic now fails explicitly instead of inventing a value.
- **Next decision / missing proof:** Fix is on branch `fix/3e3b1-aggregates` (commit `449bcb9f5`), pending review/merge; keep open until merged. Numeric coercion or string parsing is not performed.
- **Test:** `MADQueryCacheAggregateFunctionTests testArithmeticAggregatesRequireNumericField` (Apple/Linux/Windows copies); `CLI/Tests/run-aggregate-render-tests.py` `sum_text`, `mean_text`, `sum_blob`.

### BUG-058 — Text MIN/MAX used SQLite binary collation instead of the report's LSASC fold
- **Component:** MAD aggregate query generation / text extrema rendering
- **Status:** Confirmed (reproduced on base `a28e3afaf`; fixed on PR branch `fix/3e3b1-aggregates` commit `449bcb9f5`, pending review/merge)
- **Where:** `MAD/Source/MADQueryCacheAggregateFunction.m` (`-getSql:` non-decimal MIN/MAX column expression), `MADFoundation/Source/NSString+Comparison.m` (`MADStringOrderedCompareUTF8` order).
- **Reproducer:** On the synthetic `text_probe` rows `label = Beta, alpha, gamma` (explicit MADQL order), base JSON-report rendered `MIN(label) = Beta` because SQLite's default binary collation places uppercase `B` before lowercase `alpha`; the report formatter's LSASC fold orders `alpha < beta < gamma`, so the candidate renders `alpha` for MIN and `gamma` for MAX. Exact-decimal MIN/MAX continue through the decimal UDFs; numeric/blob types keep plain comparison. Unit tests assert `MIN(main.tbl.amount COLLATE LSASC)`/`MAX(...)` for text and unchanged SQL for integer columns.
- **Impact:** Text extrema could disagree with report group ordering and folded group equality, including for case/accent-folded keys fixed under BUG-053. MIN/MAX now use the same type-derived collation as cache indexes and group boundaries.
- **Next decision / missing proof:** Fix is on branch `fix/3e3b1-aggregates` (commit `449bcb9f5`), pending review/merge; keep open until merged. SQLite's tie result among fold-equal distinct spellings remains SQLite's choice; the selected value is a row value from the extremal folded key.
- **Test:** `MADQueryCacheAggregateFunctionTests testTextMinMaxUseReportCollation` (Apple/Linux/Windows copies); `CLI/Tests/run-aggregate-render-tests.py` text-probe `MINLABEL`/`MAXLABEL`/`COUNTLABEL`.

### BUG-059 — Render aggregate cache key omitted group-column identity and order, reusing results across different group memberships
- **Component:** MAD render data source / render-local aggregate result cache
- **Status:** Confirmed (reproduced by unit tests against PR head `f9ceec5f6`; fixed on PR branch `fix/3e3b1-aggregates`, pending review/merge)
- **Where:** `MAD/Source/MADDocumentRenderDataSource.m` (`-cacheKeyForColumnKey:...`, `MADRenderAggregateCacheKey`).
- **Reproducer:** The incoming cache key for section-scope aggregates held the normalized ancestor key values and their types, but not the table sort-descriptor columns that `MADDataTableFast -whereClauseForGroupKeys:` pairs positionally with those values. In `MADRenderAggregateDataSourceTests testSectionSumTracksGroupFieldMembership` (rows with `(g1,g2,amount)` = `(A,B,1),(A,C,10),(D,A,100),(E,A,1000)`), grouping by `g1` and then changing the table sort to `g2` with the same group label `A` returned 11 instead of 1100; `testSectionSumTracksReversedGroupOrder` returned 10 instead of 20 when `(g1,g2)` was reversed. The cache key now includes the ordered group column keys as well as types and normalized values, and both tests pass.
- **Impact:** Changing a group field or group-level order within one pinned generation could reuse a sum/mean/count/min/max computed for a different row set, silently producing a wrong report value. Section membership is now keyed by the same positional columns the SQL predicate evaluates.
- **Next decision / missing proof:** Fix is on branch `fix/3e3b1-aggregates`, pending review/merge; keep open until merged. Regression tests: `MADRenderAggregateDataSourceTests testSectionSumTracksGroupFieldMembership`, `testSectionSumTracksReversedGroupOrder`, plus folded/NULL/empty and decimal-scale key tests.

### BUG-060 — Render aggregate cache key collapsed adjacent floating-point group keys through NSNumber.stringValue
- **Component:** MAD render data source / render-local aggregate result cache
- **Status:** Confirmed (reproduced against PR head `f9ceec5f6`; fixed on PR branch `fix/3e3b1-aggregates`, pending review/merge)
- **Where:** `MAD/Source/MADDocumentRenderDataSource.m` (`MADRenderNormalizeAggregateGroupValue`).
- **Reproducer:** Floating group values were normalized through `NSNumber -stringValue`, which keeps about 16 significant digits: `@(1.0000000000000002).stringValue` and `@(1.0000000000000004).stringValue` both equal `"1"`, while SQLite's `column = ?` predicate binds the exact doubles and distinguishes them. A Double group column with rows `(1.0000000000000002, 10)` and `(1.0000000000000004, 20)` returned 10 for the second group from the cache (`testSectionSumDistinguishesCloselySpacedDoubleGroupKeys` before correction). Floating/Number column values now normalize with a round-trip (`%.17g`) spelling before canonicalization; integer and NSDecimalNumber spellings are unchanged.
- **Impact:** Distinct floating group keys could silently share one cached aggregate result. The corrected key matches the exact predicate equality while retaining canonical decimal reuse for equal numeric values.
- **Next decision / missing proof:** Fix is on branch `fix/3e3b1-aggregates`, pending review/merge; keep open until merged. Regression test: `MADRenderAggregateDataSourceTests testSectionSumDistinguishesCloselySpacedDoubleGroupKeys`.

### BUG-061 — Enum-backed integer columns were refused by the numeric SUM/AVG field-type check
- **Component:** MAD aggregate query generation (`MADQueryCacheAggregateFunction`)
- **Status:** Confirmed (introduced by the PR head's BUG-057 numeric check; fixed on PR branch `fix/3e3b1-aggregates`, pending review/merge)
- **Where:** `MAD/Source/MADQueryCacheAggregateFunction.m` (`MADAggregateFunctionSupportsArithmetic`).
- **Reproducer:** `MADDataTypeEnum` is stored as SQLite `INTEGER` (`+[MADDatabaseSqlite3 sqlite3NativeType:]`) and maps to `MADDataTypeInteger` in `MADDataType`/data binding, but the new arithmetic allow-list omitted it, so `SUM`/`AVG` over an Enum field returned the "requires a numeric field" refusal while `Integer`/`Short`/`Bit` passed. `MADRenderAggregateDataSourceTests testEnumArithmeticAggregateIsAccepted` asserts `SUM(main.tbl.status)` is generated for `MADDataTypeEnum`; it passed after adding Enum to the allow-list.
- **Impact:** Existing reports with integer-backed enum fields could no longer compute SUM or AVG after the BUG-057 validation was added. Non-numeric String/Blob/Date/Unknown types remain refused.
- **Next decision / missing proof:** Fix is on branch `fix/3e3b1-aggregates`, pending review/merge; keep open until merged. Regression test: `MADRenderAggregateDataSourceTests testEnumArithmeticAggregateIsAccepted`.

### BUG-065 — Layout cache key omits saved layout revision; edited report can reuse stale pages
- **Component:** MAD framework formatter layout/index cache (`MADReportFormatter`, `MADArrayCaching`)
- **Status:** Confirmed (reproduced at baseline `243974245`, `58ef1295f` and `66e75c637`; fixed on candidate branch `fix/3e3b4-layout-cache` commit `4ae98a70e818a6dd15a21060c80b0cb3a66ce229`, pending PR review/merge)
- **Where:** `MAD/Source/MADReportFormatter.m` — `-newStringNameCurrentReportIndexes:andHash:` and `-newStringNameCurrentReportLayout:andHash:` build the cache name from `layoutIdentifier` (`_filename.hash` or `overrideIdentifier.hash`), `"ih"`/`"lh"`, printable size and generation identifier; no saved layout/definition/formatter dependency digest is included. `-format:contentChanged:NO` loads those stores and `needsFormat` returns NO when both counts are non-zero and the row cache exists.
- **Reproducer:** In an isolated cache environment, refresh `fixtures/layouts/base.mad` saved as `report.mad`, format it (114 pages), then overwrite `report.mad` with `fixtures/layouts/groups1.mad` (same filename and published generation). Calling `document format` or `[formatter format:size contentChanged:NO]` returns the stale 114-page layout with `layoutPasses=0`; the same layout in a fresh cache produces 115 pages. A font-style variant also reuses the old layout (`layoutPasses=0`); changing the printable size creates a new key and repaginates 186 pages; a refresh publishes a new generation key and repaginates correctly. `mad export --cached --deterministic --format json-report` refuses the changed definition with `E_STALE` before rendering.
- **Impact:** Direct formatter/document render paths that use `contentChanged:NO` (or an existing cache after a layout/group/font edit in the same filename and generation) can display pages, membership and totals from the previous saved definition instead of invalidating derived layout. CLI export is protected by the definition-receipt check, but the cache key itself does not derive validity from the layout definition or formatting dependencies.
- **Next decision / missing proof:** Owner review of a derived-layout dependency identity (definition/layout revision, group/font/style/paper selection, pinned generation) and rebuild/invalidations rules; no cache-key or format change is made here. Add a regression test with the approved contract.
- **Now:** `MADReportFormatter` derives a canonical SHA-256 dependency identity (`MAD-LAYOUT-DEPENDENCY-V1`) over engine/platform/locale, document path/name/override, render node, pinned result identifier and row count, result schema identity/types/precision, page geometry/margins/paper/options, and the canonical store graph of the effective definition (including unsaved edits, grouping/detail ordering, bands, frames, typography, formats, metrics); credentials are excluded. Versioned layout stores live in `<legacyIdentifier>_v2_<digest>.madac`, so a changed definition/group/font/paper/locale yields a different namespace and rebuilds while an unchanged document reopened in another process reuses the same layout. Existing result receipts, legacy-result policy, `E_STALE` export checks and provider SQL are unchanged; `E_STALE` still refuses CLI export of a changed definition before rendering. Presentation edits reuse only when the canonical identity matches; conservative local reformat is accepted. Design record: `docs/project/design/MAD_LAYOUT_CACHE.md` (`DESIGN-013`).
- **Test:** `MADReportExporterTests testLayoutCacheIdentityInvalidatesAndReusesByDependency` (Apple/Linux/Windows copies) verifies canonical digest, unchanged reuse, font edit and exact restore, page-height geometry, paper size, numeric-format locale, nested groups, refresh generation and same-named documents in different folders.
- **Commit:** `4ae98a70e818a6dd15a21060c80b0cb3a66ce229` (candidate branch `fix/3e3b4-layout-cache`).

### BUG-066 — Damaged layout cache page yields a partial page without error instead of rebuilding or failing
- **Component:** MAD framework/MADSqlite3 layout cache reads (`MADArrayCaching`, `MADReportPageBuilder`)
- **Status:** Confirmed (reproduced at baseline `243974245`, with the disposable compact-page experiment on `58ef1295f`, and on `66e75c637`; fixed on candidate branch `fix/3e3b4-layout-cache` commit `4ae98a70e818a6dd15a21060c80b0cb3a66ce229`, pending PR review/merge)
- **Where:** `MADSqlite3/Source/MADArrayCaching.m` `-objectAtIndex:` returns nil when unarchiving or page validation fails; `MAD/Source/MADReportPageBuilder.m` builds a page from a nil page-layout array instead of treating the damaged derived record as a cache miss to rebuild or a structural failure.
- **Reproducer:** Refresh the 5,000-row/114-page base fixture and build its `.madac` layout cache; flip one payload byte in row `ci=0` of both cache files. A full page build returns exit 0 with no reported render error, but sections drop 5230→5184, rowRepresentations 5230→5184, lines 30230→29969 and chars 663957→658424 (46 sections/261 lines lost on page 0). Removing the derived `.madac` files and rendering offline rebuilds the same 5230/30230/663957 counts with `layoutPasses=1`. With the compact experiment record, the damaged payload increments `binaryDecodes` with `legacyDecodes=0`, so no legacy archive fallback succeeds.
- **Impact:** Corrupt or partially written derived layout silently omits page content while the API reports a successful page/report; a failed derived-cache read must invalidate and rebuild from verified rows when possible, or explicitly fail without presenting partial output.
- **Next decision / missing proof:** Owner approval of derived-layout validation, invalidation and local-rebuild rules (including generation-preserving scratch isolation and never treating a damaged modern record as legacy). Add deterministic fault-injection tests once the contract is approved.
- **Now:** compact `MADPG001` records are validated before consumption (magic/version/kind/flags/count with checked arithmetic/length/page identity/identity hash/FNV-1a checksum/section fields) and v2 stores validate schema, manifest checksum/version/digest/completion and contiguous page coverage (`count/min/max`, kind, blob type/length) at open without scanning every payload. `MADReportFormatter` validates page layout/row-ID correspondence before page building and on data-source row reads. On open or access failure it discards only that identity's v2 files/sidecars and rebuilds once from pinned verified rows offline with zero provider opens; a second failure returns structured `MADReportRenderErrorDerivedLayoutCorrupt` (code 7) with explicit localized error. No retry loops, omitted sections, mixed generations, blank success or partial export; existing output destination and prior valid result/receipt are preserved. Legacy `.madac` archives are never decoded as modern records and are rebuilt from verified rows. Scratch/export operation namespace tracking survives `overrideIdentifier` restoration. Design record: `docs/project/design/MAD_LAYOUT_CACHE.md`.
- **Test:** `MADDatabaseSqlite3DatabaseTests` golden/malformed/namespace/rollback/budget/concurrency tests (Apple/Linux/Windows); `MADReportExporterTests testLayoutCacheCorruptionRecoversOfflineAndMatchesCleanOutput` (late-page export corruption, swapped pages, damaged index page, incomplete manifests, direct shared-cache corruption, offline source-deleted rebuild matching clean output) and `testLayoutCacheUnrecoverableFailurePreservesDestination` (Apple/Linux; intentionally skipped on Windows where the directory-removal fault is unavailable).
- **Commit:** `4ae98a70e818a6dd15a21060c80b0cb3a66ce229` (candidate branch `fix/3e3b4-layout-cache`).

### BUG-067 — Assertion-disabled SQLite binder substitutes SQL NULL for a malformed hand-built binding and reports success
- **Component:** MADAPI database binding / MADSqlite3 binder (`MADDatabaseDataBinding`, `MADDatabaseSqlite3 -bindStatement:withBindings:`)
- **Status:** Confirmed (reproduced on master `66e75c637` in Release; candidate characterization on branch `fix/3e3b4-cleanup-reliability` commit `99138e91c`, owner review of production binding contract deferred)
- **Where:** `MADAPI/Source/MADDatabaseDataBinding.m` (`-initWithCoder:`, `-copyWithZone:`), `MADSqlite3/Source/MADDatabaseSqlite3.m` (`-bindStatement:withBindings:`).
- **Reproducer:** `MADDatabaseSqlite3BindingTests testHandBuiltBindingOutsideTheContractAsserts` (Apple/Linux/Windows copies) creates a binding through the validating initializer, then mutates readonly `value` through KVC to a class outside the declared type. In assertion-enabled Debug the binder raises `NSInternalInconsistencyException` and inserts no row. In assertion-disabled Release `NSAssert` compiles out; the binder logs once, calls `sqlite3_bind_null` and returns YES; the inserted row has SQLite storage class `null` (`typeof(c) = 'null'`, read back as `[NSNull null]`), identical at the database to a genuine `[NSNull null]` binding of the same Integer type.
- **Evidence:** Production construction sites (`MADDataTableFast` insert/select/group paths, `MADQueryCacheAddRow`, `MADQuery+Sqlite3`, typed parameter paths) use validating constructors and fail on `error` or a NO bind; no production archive/unarchive caller for `MADDatabaseDataBinding` was found. Malformed bindings are currently reachable through KVC/direct ivar mutation, copying such a binding, or public `NSCopying`/`NSSecureCoding` decoding (`initWithCoder:` accepts canonical Foundation value classes without re-validating the datatype/value-class pairing). Any such binding reaching a Release bind silently becomes SQL NULL instead of failing closed.
- **Impact:** A malformed or crafted binding in an assertion-disabled process can silently store SQL NULL and report success, making invalid input indistinguishable from genuine SQL NULL; it does not currently affect the validated internal callers. Valid bindings and genuine SQL NULL behavior are unchanged.
- **Next decision / missing proof:** Owner reviews the concrete fail-closed proposal in `docs/project/design/MAD_CLEANUP_RELIABILITY.md`: return `NO` from `bindStatement:withBindings:` for non-canonical value/type combinations without binding NULL, keep genuine SQL NULL as the explicit `MADDataTypeNull`/`[NSNull null]` path, and re-validate or reject malformed archives in `-initWithCoder:`. No production binding contract change is made in this cleanup.

### BUG-068 — Shared render exports reformatted a live Viewer document and changed its displayed pagination
- **Component:** MAD render/export lifecycle (`MADReportFormatter`, `MADReportPageBuilder`, JSON-report/HTML/HTML-flow/PDF exporters) with the UIKit Viewer.
- **Status:** Confirmed (live Release simulator acceptance on `perf/3e3b4-visible-page-scheduler`; fixed on that branch, pending review/merge).
- **Where:** `MAD/Source/MADReportPageBuilder.m` (`+prepareDocumentForRender:error:`, `+builderForDocument:error:`), `MAD/Source/MADReportFormatter.m` (`-format:contentChanged:`, `-captureLiveRenderState`, `-restoreLiveRenderState:`), exporters `MADReportExporterJSONReport.m`, `MADReportExporterHTML.m`, `MADReportExporterHTMLFlow.m`, `MADReportExporterPDF.m`, `MADReportExporterPDFCairo.m`.
- **Reproducer:** On the live 331,603-row `sched_stress` Release simulator Viewer, page 6,659 initially rendered 44 rows, group/report aggregates and a page-footer SUM of `20314.8000`; after calling the shared JSON-report or HTML exporter on the same document while the page was pending, the formatter retained the exporter's preview margins `{1,1,1,1}` and a 6,660-page layout: the subsequent Viewer draw of page 6,659 showed 47 rows, page-footer `21968.0100` and no report footer, while the View slider still reported 6,659 pages. The export itself did not contain pending placeholders; the defect was the destructive change to the live document's formatter layout after the export returned.
- **Evidence:** `MADReportExporterTests testSharedExportsPreserveLiveDocumentFormatterLayout` formats a document through the live path (zero margins), exports JSON-report, HTML, HTML-flow and PDF, and asserts after each export (and after a failed HTML export) that the same formatter keeps the original page count, margins, layout size, override namespace and first-page row membership/rendered text. The live simulator scenario asserts the formatter state before/after JSON and HTML exports remains `{612,792}` margins `{0,0,0,0}`, 6,659 pages, then renders the restored final page with the exact oracle multiset.
- **Impact:** A shared in-process exporter invoked on an open document could silently repaginate the Viewer, alter page membership and page-scope aggregate values, and drop the report footer from the displayed last page. The fix snapshots an existing formatted layout before preview preparation and returns a retained `MADReportRenderGuard`; releasing/restoring it discards the preview scratch, restores the live page options/namespace and reloads the shared layout cache (or rebuilds it if unavailable). Exports on fresh/headless documents keep their existing preview behavior.
- **Next decision / missing proof:** Fix is on `perf/3e3b4-visible-page-scheduler`, pending review/merge; full Apple suite and Linux/Windows builds re-run on that head.

### BUG-040 — Normal text rendering collapses absent fields with SQL NULL and empty text
- **Component:** MAD report element text rendering / design-preview value resolution
- **Status:** Quirk (characterized behavior; design-preview distinction added on PR branch `feat/ios-ux3-ordinary-report`, pending review/merge)
- **Rationale:** Existing documents and tests rely on normal rendering leaving an absent field blank; changing final rendering to an error is a product decision recorded for owner review under `DESIGN-010`, while design preview safely distinguishes absence only when row semantics are proven unchanged.
- **Where:** `MAD/Source/MADValueProvider.h`, `MAD/Source/MADDocumentObjectDataReference.m` (`MADResolveRowValue`), `MAD/Source/MADPrintPageElement.m` (`MADPrintPageElementResolveText`), `MADPrintPageRendererDataSource.h` (`isDesignPreviewMode` optional hook), `MADDocumentObjectDataReferenceLabelDynamic`.
- **Evidence:** Characterization tests show dynamic text renders SQL NULL (`NSNull`), empty string and an absent row/key all as empty text with no error in normal mode; read failures produce a structured `MADReportRenderErrorDomain` error. Image elements distinguish absent (`MADFieldImageErrorValueAbsent`), NULL (blank) and zero-length bytes (intentional blank placeholder); barcode slots suppress NULL, refuse absent keys (`MADBarcodePayloadErrorMissingField`) and refuse empty payloads. The existing normal-mode blank behavior is pinned by `MADPrintPageElementTests testDynamicLabelWithoutRowDataFallsBackToEmptyString`, `testDynamicLabelWithNilValueUsesTheEmptyString`, and the new characterization test `testDynamicLabelDistinguishesNullEmptyAbsentFailureAndPreviewPlaceholder`; the latter also proves design preview shows a localized placeholder for an absent field while NULL/empty remain blank and read failures remain errors.
- **Impact:** In normal final rendering a missing field can look identical to a NULL/blank value; users must rely on design preview to see the difference. Changing normal rendering to fail would alter existing documents/tests and requires an explicit product decision.
- **Next decision / missing proof:** Owner decides whether final print/export should refuse absent fields (as images/barcodes do) or retain the characterized blank behavior for values in normal mode; the corrective pass now refuses a layout that references an existing query field absent from the materialized result (`MADocumentErrorResultIncomplete`, see `BUG-043`) and renders placeholders only in design preview, while SQL NULL, empty text, zero, empty sections and zero-row results remain legitimate values. Review on `feat/ios-ux3-ordinary-report` branch before merge (commits `b791f424c`, `5b5d0a20e`, `3dfac0b3a`, `8177ecc2f`).

### BUG-041 — A superseded refresh could publish over newer pending state and clear the new operation
- **Component:** Shared portable document execution / publication commit boundary (UIKit and headless)
- **Status:** Confirmed (deterministic interleaving test; fixed on PR branch `feat/ios-ux3-ordinary-report`, pending review and merge)
- **Where:** `MAD/Source/MADDocumentExecution.m` (`publishPendingResult:...`, `beginRefreshResultWithError:`, `discardPendingResult:`, publication gate).
- **Evidence:** `publishPendingResult:` checked `_pendingResult == pendingResult` before acquiring `_publicationGateLock`; a newer refresh could replace `_pendingResult` while the older refresh waited for the gate. The older refresh then committed its staged result, and its commit-state installation cleared `_pendingResult` unconditionally, erasing the newer operation's pending state. `MADOrdinaryReportTests testSupersededRefreshCannotPublishOrClearNewerPendingState` pauses refresh A after the early check, starts B staging, releases A, and verifies A is refused with `MADDocumentExecutionErrorStaleResult`, B's pending state remains staged and discardable, the prior verified result/receipt/timestamp are unchanged, only A's staging is removed and the baseline pin remains. The fix revalidates under `_publicationStateLock` after acquiring the publication gate, releases only the superseded operation's pins/staging, and clears pending state only when it still equals the operation's result.
- **Impact:** Under overlapping refreshes, an older result could overwrite a newer publication or erase the newer pending result, leaking or misreporting publication state and violating latest-intent semantics.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `8177ecc2f`), pending review/merge. Keep open until merged; cross-links `DESIGN-010`.
- **Test:** `MADOrdinaryReportTests testSupersededRefreshCannotPublishOrClearNewerPendingState`; `MADPublicationIntegrityTests` and the existing cancellation/fresh-process tests.

### BUG-042 — Installed publication manifest could be reread after the publication lock was released
- **Component:** Shared portable document execution / committed manifest identity
- **Status:** Confirmed (deterministic receipt-replacement test; fixed on PR branch `feat/ios-ux3-ordinary-report`, pending review and merge)
- **Where:** `MAD/Source/MADDocumentExecution.m` (`publishPendingResult:...` commit state installation), `MADPublicationReceipt` `generation.json`.
- **Evidence:** The execution reread `generation.json` after releasing the shared publication lock, so a second writer/committed generation could replace the receipt between commit and installation; the installed in-memory manifest could then describe a different generation from the installed result. `MADOrdinaryReportTests testCommittedPublicationManifestMatchesInstalledResultDespiteReceiptReplacement` swaps `generation.json` in the `didCommit` observer, then verifies the installed manifest matches the installed result identifier even though the on-disk receipt now names another generation, and that publication load state/error remain consistent. The fix captures and validates the manifest inside the commit transaction's state-install hook while the shared publication lock is held and never rereads it afterward.
- **Impact:** Readers could observe metadata and data from different generations, undermining verification and cache trust after concurrent publication.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `8177ecc2f`), pending review/merge. Keep open until merged; cross-links `DESIGN-010`.
- **Test:** `MADOrdinaryReportTests testCommittedPublicationManifestMatchesInstalledResultDespiteReceiptReplacement`.

### BUG-043 — Existing query fields absent from materialized rows were not treated as incomplete design previews
- **Component:** MAD document result verification / layout field availability / print-export refusal
- **Status:** Confirmed (source inspection and deterministic rendered-page test; fixed on PR branch `feat/ios-ux3-ordinary-report`, pending review and merge)
- **Where:** `MAD/Source/MADocument.m` (`computeFieldsIncompleteForResult:`, `resultColumnKeyForQueryField:`, `isCurrentResultIncompleteForCurrentLayout`, `updatePreviewStateIfNeeded`, `verifyCurrentResultForExportWithError:`), `MAD/Source/MADocumentResult.h` (`MADocumentErrorResultIncomplete`).
- **Evidence:** Corrective branch lacked a structural check that active query fields and element bindings are present in the materialized result's `columnKeys`; a label for an existing query field not in the materialized rows could be treated as verified and was not refused for final print/export, and preview could not distinguish it from NULL/empty values. `MADOrdinaryReportTests testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification` materializes a subset (`amount` only), adds a layout label bound to existing unmaterialized `name`, verifies the result becomes incomplete design preview, rendering emits the localized placeholder, export fails with `MADocumentErrorResultIncomplete`, the receipt and prior verified result stay unchanged, and layout-only reuse of a materialized field remains verified. It also adds a projection-only newly created query field bound to a new label and verifies incomplete/preview placeholder classification (test-only commit `8ce87306a`). `testUnboundAndInvalidFieldBindingsAreIncompleteDesignPreview` covers unbound/invalid bindings; `testLegitimateNullEmptyAndZeroValuesAreNotMissingFields` proves NULL, empty string and zero are not missing fields.
- **Impact:** A report layout could display a blank/error for a real but unmaterialized field and final output could proceed as if complete; users could not tell a missing field from a legitimate NULL/blank/zero value.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `8177ecc2f`), pending review/merge. Keep open until merged; cross-links `BUG-040`, `DESIGN-010`.
- **Test:** `MADOrdinaryReportTests testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification`, `testUnboundAndInvalidFieldBindingsAreIncompleteDesignPreview`, `testLegitimateNullEmptyAndZeroValuesAreNotMissingFields`.

### BUG-044 — Absent render column was reported as a datasource read failure
- **Component:** MAD report data source / preview placeholder resolution
- **Status:** Confirmed (deterministic preview page-render test hit `MADDataTableFast` error 8927 before fix; fixed on PR branch `feat/ios-ux3-ordinary-report`, pending review and merge)
- **Where:** `MAD/Source/MADDocumentRenderDataSource.m` (`table:hasColumnKey:`, `dataForRow:column:error:`).
- **Evidence:** Looking up a bound column key absent from the materialized table propagated `MADDataTableFast` code 8927 ("Missing results") as a datasource failure, rather than classifying the cell as absent so design preview can render `[Missing field: <key>]` while keeping real read errors. The data source now caches the table's column identifiers by table identity and column count and returns nil without error for an absent key; underlying representation/read failures still return structured errors. Verified by `testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification` rendering a preview page with an unmaterialized field and by the existing render failure tests.
- **Impact:** Design preview of an existing-but-unmaterialized field failed as a technical datasource error instead of showing a safe placeholder, and final export could not cleanly distinguish absence from failure.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `8177ecc2f`), pending review/merge. Keep open until merged; cross-links `BUG-043`, `BUG-040`.
- **Test:** `MADOrdinaryReportTests testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification`; existing `MADReportRenderFailure`/render error tests.

### BUG-045 — Row-semantics snapshots missed parameter/typed binding changes and admitted delimiter collisions
- **Component:** MAD publication receipt / row-semantics identity used by design preview and commit verification
- **Status:** Confirmed (deterministic fingerprint and verification tests; fixed on PR branch `feat/ios-ux3-ordinary-report`, pending review and merge)
- **Where:** `MAD/Source/MADPublicationReceipt.{h,m}` (`MADPublicationRowSemanticsFingerprint`), `MAD/Source/MADocument.m` (`MADocumentRowSemanticsSnapshot`, refresh expected snapshot, commit validation, preview state), parameter revision tracking.
- **Evidence:** A textual snapshot concatenated source/query/join/filter/group/sort/parameter fields without unambiguous framing or value typing: values could collide across field boundaries, display-identical values of different types could compare equal, and parameter-only changes were not tracked when the store query-change revision was unchanged. The shared canonical fingerprint now hashes length-prefixed, tagged fields including selected database/query, source credentials (excluding sensitive key material), SQL, tables, links, predicates including literal operands, groups, sort, limit mode and typed runtime parameter bindings; `MADocument` compares it for preview, refresh validation and export. `testParameterAndTypedBindingChangesInvalidateVerification` verifies a parameter-only or typed-binding change invalidates verification and fails closed while preserving prior state; `testRowSemanticsFingerprintDistinguishesTypedAndDelimitedBindings` covers delimiter collisions, type differences and predicate literal changes.
- **Impact:** A result acquired under binding A or a row-set-changing edit could remain verified under binding B or be misclassified as a safe projection-only preview; commit could publish rows under changed semantics.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `8177ecc2f`), pending review/merge. Keep open until merged; cross-links `DESIGN-010`, `BUG-043`.
- **Test:** `MADOrdinaryReportTests testParameterAndTypedBindingChangesInvalidateVerification`, `testRowSemanticsFingerprintDistinguishesTypedAndDelimitedBindings`, `testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification`.

### BUG-028 — MAD result cache and rendering lose temporal type, precision and zone semantics
- **Component:** MADAPI cache binding, MADSqlite3 native cache column types, MAD report value formatting/presentation
- **Status:** Confirmed (fixture/live research 2026-12-18; open; no production type change)
- **Where:** `MADAPI/Source/MADDatabaseDataBinding.m` (:146-250, 597-626), `MADSqlite3/Source/MADDatabaseSqlite3.m` (`sqlite3NativeType:` :2604-2614, `bindStatement:` :1130-1138), `MAD/Source/rptq/RptqDocumentElement+Extras.m` (:881-936), `MAD/MADTests/MADTestReportFormatter.m:682-725`, `MAD/MADTests/MADDocumentTests.m:140`.
- **Reproducer:** A temporal-typed MADQL fixture was run through `mad run`/`result`/`export` and inspected in the cache and HTML. `MADDataTypeDate`/`Time`/`DateTime`/`TimeStamp` map cache columns to TEXT affinity, but binding converts values to an epoch `NSNumber` double (`sqlite3_bind_double`), which SQLite stores as decimal text such as `"1710028800.0"`; reopened result/CSV/JSON expose epoch text. Rendering applies a fixed `NSDateFormatterShortStyle` in the process-local time zone (ignoring report/`--time-zone` settings), shifts `Time` through the host zone, renders `MADDataTypeTimeStamp` with the date-only formatter and truncates fractional epoch values with `longLongValue`. UX.2B live probes reproduced MySQL/PostgreSQL rendered times differing from provider values and confirmed same-instant offsets collapse to one epoch text.
- **Impact:** Typed temporal values, comparisons, grouping, sorting and projections across providers/caches/compositions do not preserve the source logical kind, precision or zone; display/locale changes alone cannot recover discarded source values. Changing formatting strings must never be used as a substitute for typed values.
- **Next decision / missing proof:** Owner decides the versioned logical temporal/cache contract and migration policy in `DESIGN-008`; no temporal conversion or cache migration is allowed in UX.2A. Immediate safe refusal and display-zone fixes can be scoped as follow-up work. Related: `BUG-024`, `DESIGN-003`, `DESIGN-008`.
- **Evidence:** UX.2B private research `TYPE-MATRIX.md` / `TEMPORAL-DESIGN.md` and reproducible probes (`typed-run`, `temporal-out`, live provider comparisons) at base `50e39ca39`; source anchors above. No committed type-contract tests in UX.2A. Stage 3E.3A base `6002a15e1` re-characterization: persisted typed literals render in UTC vs host `TZ=America/New_York` (`3/10/24`→`3/9/24`, `3:04 AM`→`10:04 PM`, `11/3/24`→`11/2/24`), `--time-zone UTC` accepted but ignored by renderer, non-UTC refused (`E_USAGE`), CSV host-zone independent; live MySQL TIME `-01:30:00.500000`→`01:30:00`, `838:59:58.123456`→`22:59:58`, DATETIME fraction dropped, TIMESTAMP(6) returned NULL, SQL Server `datetimeoffset` converted to wall-clock+`Z` (wrong instant), `datetime2` fraction dropped, PG microsecond/offset text preserved; see `REPORT.md` §3 and `out-live/live-results.json`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*
- BUG-014 — Apple print path swallows report render errors (fixed in merged PR #123; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-017 — Incremental store writes omit a cleared to-one relationship (fixed in merged PR #123; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-051 — Revision-5 MADQL document schema writes exact Decimal fields as Number and renderer/aggregates lose final digits (fixed on PR head `23e93f1ad`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-052 — Report JSON and serve node-result lose exact decimals/64-bit integers and crash on binary values (fixed on PR head `a48d1da2e`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-053 — Group-scoped aggregate and group-key lookups use SQLite binary equality instead of the report group collation (fixed on PR head `8213a0601`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))



*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*
- BUG-006 — SIGINT during a Cairo PDF export leaves a `.mad-pdf-*.part` staging file (fixed in merged PR #121; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-009 — Concurrent cached exports of the same document crash or fail intermittently (fixed in merged PR #121; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))

- `+[MADDatabaseConnection newDatabaseConnection:documentURL:]` recursed until the stack ended for every non-SQLite driver
- `MADStore` opened and migrated a newer store revision, and the container reader ignored the header's version words
- The Apple print page walk's node substitution is inside a block comment
- `MADAlignment`'s coder read decoded bytes without checking the pointer or length
- BUG-001 — Cairo PDF image drawing scales image pixels by the frame size instead of contain-fit (fixed in merged PR #119; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-002 — Apple byte-consuming exports omit static images because `renderedImageData` returns nil (fixed in merged PR #119; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-003 — Malformed present static-image bytes silently degrade instead of failing explicitly (fixed in merged PR #119; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))

### The document thumbnail uses the deprecated QuickLook file-attribute keys
- **Status:** Open -- kept deliberately, behind a scoped pragma.
- **What:** `MAD/Source/MADocument.m -fileAttributesToWriteToURL:forSaveOperation:error:`
  writes the document's thumbnail with `NSThumbnail1024x1024SizeKey` and
  `NSURLThumbnailDictionaryKey` (`:667`, `:671`), both deprecated in iOS 15 in favour of
  QuickLookThumbnailing.
- **Why it is not changed here:** there is no drop-in replacement.  The modern route is a
  QuickLook thumbnail extension target that renders the icon on demand; deleting this
  code without it would silently drop the custom document icon.  The build warning is
  suppressed locally with a `#pragma clang diagnostic` pair and a pointer to this entry.
- **Where:** `MAD/Source/MADocument.m:661-676`.
- **Follow-up:** decide whether the app wants a thumbnail extension; if not, the code can
  go entirely and the pragma with it.
- **Update (2026-10-17):** the attribute is now populated from the cached thumbnail PNG
  when the old `-thumbnail` property is empty
  (`MADocument.m -fileAttributesToWriteToURL:...`), so the Files-app icon gets the
  report's first page on the next save.  The keys are still deprecated; the QuickLook
  extension remains the follow-up.  Pinned by
  `MADDocumentTests testFileAttributesUseTheCachedThumbnailWhenThePropertyIsNil`
  (commit `8254c7264`).

### PDF exports and thumbnails have no paper margin
- **Status:** Recorded limitation -- not a defect; there is no user-facing margin setting.
- **What:** The geometry the PDF exporters and thumbnails draw into is the paper bounds
  with at most a one-point trim.  `+[MADReportPageBuilder pageTrimBoxForDocument:]` insets
  by 1 pt (`MADReportPageBuilder.m:116-117`), and both PDF paths draw
  `-drawPageAtIndex:inRect:trimBox` (`MADReportExporterPDF.m:264,279`;
  `MADReportExporterPDFCairo.m:831`).  The share-sheet export's `PdfTrimBox` is also 1 pt:
  `PdfBorder()` uses `halfinch()`, which is `72.0 / 72.0`
  (`MADActivityItemProviderPdf.m:42-45`).  The thumbnail factory passes the full paper
  rect (`MADImageThumbnail.m:37-45`).  A page's content therefore reaches the paper edge,
  and a thumbnail has no margin inside the page rectangle.
- **Where margins do exist:** `MADPageOptions.margins` (`MADPageOptions.h:24`) is used by
  pagination (`PrintableHeightForPage`, `MADReportFormatter.m:71`, and
  `machineState.cumulativePageHeight += self.page.margins.top`, `:681`); the formatter
  fills it from a printable rect (`-setMarginUsingPrintableRect:`, `:464`), and UIKit
  printing supplies the printer's own `printableRect` (`MADocument.m:849`).  A
  quarter-inch default exists behind `MADReportFormatterOptionsMargin`
  (`MADReportFormatter.m:142`).  The page builder receives a rect and lays sections out
  from its origin; it does not inset by the formatter's margins.
- **Why record it:** the behaviour is correct for the current design -- the page is the
  paper -- but a user cannot set a margin, and the PDF and thumbnail paths do not use the
  quarter-inch option.  `halfinch()` returning 1 pt is a separate naming question, not a
  regression: the one-point trim is deliberate in the page builder and the exporter.
- **Follow-up:** choose the margin's source (a document setting, or a default), pass the
  inset rect to the renderer, the exporters and the thumbnail factory, and keep pagination
  and drawing in agreement.  The quarter-inch option is a ready default.
- **Test:** none; `MADImageThumbnailTests` pins the current full-paper/1-pt geometry.

### The renderer's page representation keeps only the last page it built
- **Status:** Quirk (inert -- nothing reads it)
- **Where:** `MAD/Source/MADPrintPageRenderer.m:300-301`
  (`-buildPageAtIndex:context:inPageRect:`), `MAD/Source/MADReportTextRepresentation.m`
  (`-removeAllPages`, `-setPage:forPageIndex:`).
- **Behavior:** Every page build clears the renderer's `textRepresentation` and then
  stores the page it just built, so after a full run of page 0 to page N-1 the
  representation holds page N-1 alone -- not every page, which is what a "text
  representation of the report" sounds like.  The call is `removeAllPages` *before*
  the walk, so it is a per-build reset, not a bug in the dictionary.
- **Why it does not bite:** the only reader is `-debugQuickLookObject`
  (`MADPrintPageRenderer.m:351`), which is a debugging view of the last page built;
  nothing else in the tree asks the representation for a page (`-pageIndex:` has no
  caller).  The headers' promise -- "the page is also recorded in -textRepresentation
  either way" -- is true per page.  A caller that wants all pages would get one.
- **Left as is** when the walk moved to `MADReportPageBuilder`
  (2026-10-16): the reset stayed with the renderer, where it was, so the behaviour
  the PDF and thumbnail paths see is unchanged.  If something ever needs the whole
  report's text, the reset belongs after the page loop (or in `-textRepresentation`'s
  owner), not inside `-buildPageAtIndex:`.
- **Test:** none -- there is no caller to characterize.  Recorded so the next reader
  does not mistake the one-page result for a lost page.

### MADMySQLFetch passes an uninitialized value to a function
- **Status:** Open -- documented from the analyzer run.
- **What:** `core.CallAndMessage` reports that the first argument of a function call at
  `MADMySQLFetch+DataTable.m:668` is uninitialized on some paths.
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m:668`.

### The nullability analyzer reports nil crossing nonnull boundaries
- **Status:** Open -- documented from the analyzer run; each site is a crash risk if its
  value is ever nil.
- **What:** `xcodebuild analyze` reports fourteen sites where nil crosses a boundary the
  declarations call non-null.  The return sites (the method promises non-nil and then
  `return nil` on a guard path): `MADDocumentObjectDataReference.m:219,225,231,243,253,258`,
  `MADocument.m:978`, `MADStoreGraph.m:65`.  The argument sites (a possibly-nil value
  passed to a non-null parameter): `MADModelQuery.m:462,483` (a nil table into a
  dictionary), `MADPrintPageElement.m:222`, `RptqDocument+Extras.m:610`
  (`[hasObjects insertObject:reportObject atIndex:0]` with a possibly-nil object).
- **Note:** `MADocument.m:598,624` used to appear here too, covered by the
  `writeContents:` entry above; those two are gone with that entry's fix.
- **Where:** the file:line list above.
- **Evidence:** `nullability.NullReturnedFromNonnull` and
  `nullability.NullPassedToNonnull` in `xcodebuild analyze`.

### The store's per-column read loop relies on schema names being non-nil
- **Status:** Invariant, not a defect -- recorded so the next reader knows.
- **What:** `MADStore.m`'s row loop passes `column.attribute.name` (and
  `column.relationship.name`) to `setAttributeValue:forName:`, whose implementation does
  `self.values[name] = value`.  A nil key throws, but the schema always names its
  attributes, so the call sites carry an explicit `(NSString *)` cast rather than a
  guard: this is the per-column, per-row loop that fills every document, and a branch
  there buys nothing when a nil name would mean a malformed schema.
- **Where:** `MAD/Source/rptq/store/MADStore.m:273-278`.

### `MADOperationCreateDocumentAddConnection` reports success without a document
- **Status:** Confirmed (latent -- only reached when the queue is mis-wired)
- **Where:** `MAD/Source/MADOperationCreateDocumentAddConnection.m:38-58`
- **Behavior:** `-execute` scans its dependencies for a
  `MADOperationCreateDocumentProtocol`, leaves `document` nil when none matches, sends
  `[document activeDocumentModel]` (a message to nil, so a no-op), then sets
  `self.success = YES` and finishes -- no error, no document.  Its siblings
  (`MADOperationCreateDocumentImportSchema`, `...SaveAndCloseNewDocument`) finish with
  an error in the same situation, and `MADOperationCreateDocumentFirstTimeSetup` trips
  `RptqDocument`'s nil-context `NSAssert` instead, so the family has three different
  answers to the same missing dependency.
- **Why it matters:** `success` is the only signal the queued consumer gets; a queue
  assembled in the wrong order reports "connection added" for work that never happened.
- **Test:** `MADOperationCreateDocumentAddConnectionTests
  testExecuteWithoutADocumentDependencyStillReportsSuccess`.

### `MADOperationKeyChainDeletePassword`'s `success` never leaves NO
- **Status:** Confirmed (latent -- nothing reads the property in-tree today)
- **Where:** `MAD/Source/MADOperationKeyChainDeletePassword.m:19,36-50`
- **Behavior:** The initializer sets `_success = NO`, and `-execute` never assigns it:
  a delete MADKeyChain reports as clean still finishes with `success == NO`.  The error
  path is also silent -- a failed delete carries the error through
  `-finishWithError:` but leaves the flag at NO too, so the two outcomes are
  indistinguishable from the property.
- **Why it matters:** Any future consumer that reads `success` instead of checking
  `errors` will treat every successful delete as a failure.
- **Test:** `MADOperationKeyChainDeletePasswordTests
  testExecuteWithAMissingKeyFinishesWithoutError`.

### `MADOperationDeleteFile`'s dependency scan is order-dependent and can coordinate a nil URL
- **Status:** Confirmed (nil-URL path fixed; order-dependent scan remains)
- **Where:** `MAD/Source/MADOperationDeleteFile.m:34-60`
- **Behavior:** Two separate hazards in the same loop:
  1. The scan `break`s as soon as it sees a `MADOperationCreateDocumentProtocol`
     dependency, so a `MADOperationTestResults` dependency that happens to appear later
     in `-dependencies` (whose order is undefined) is never consulted: `deleteFile`
     stays NO and the failed create's file is left on disk, even though a unique URL
     was reserved for it.
  2. When `deleteFile` is YES but no `MADOperationUniqueUrlForFilenameProtocol`
     dependency was seen, the local `fileURL` is nil and is handed to
     `MADFileUtilities -removeFileAtURL:completion:`, which passes it to
     `NSFileAccessIntent`/`NSFileCoordinator` -- a likely invalid-argument crash.
- **Why it matters:** The order-dependent path is unreachable deterministically, and
  the nil-URL path crashed rather than failing the operation.  The nil URL is now
  guarded; splitting the scan loop remains open.
- **Fix (2026-11-28):** `MADFileUtilities -removeFileAtURL:completion:` checks the URL
  before entering `NSFileCoordinator`: a nil or missing URL answers an
  `NSCocoaErrorDomain`/`NSFileNoSuchFileError` error without coordinating.  That removes
  the nil-URL hazard and fixes the macOS-runner hang where the coordinator never called
  back for a missing file (`MADOperationDeleteFileTests
  testExecuteWithFailingResultsOnAMissingFileFinishesWithAnError`).  The order-dependent
  scan in the operation itself is unchanged.
- **Test:** `MADOperationDeleteFileTests` pins the three deterministic paths
  (`testExecuteWithFailingResultsDeletesTheFile`,
  `testExecuteWithSuccessfulResultsLeavesTheFile`,
  `testExecuteWithOnlyADocumentDependencyDoesNotDelete`), and
  `MADFileUtilitiesTests testRemoveMissingFileReportsAnError` /
  `testRemoveNilFileReportsAnError` pin the guard on both Apple and Linux.  The
  order-dependent combination still cannot be pinned.

### `MADOperationDocumentCloseDocument` treats "no document" as a successful close
- **Status:** Quirk (hazard -- documented, not changed)
- **Where:** `MAD/Source/MADOperationDocumentCloseDocument.m:30-52`
- **Behavior:** With no `MADOperationCreateDocumentProtocol` dependency, `doc` is nil;
  `(doc.documentState & UIDocumentStateClosed)` is 0 and `doc.storeContext == nil` is
  true, so the guard falls through to `[MADocument close:nil completion:]`, which reads
  nil as "already closed" and reports success.  Nothing distinguishes closing a
  document from having none -- the same shape as the AddConnection entry above.
- **Test:** `MADOperationDocumentCloseDocumentTests
  testExecuteWithoutDependencyFinishes`.

### `MADReportSection -identifier` recurses forever when its section is unwired
- **Status:** Confirmed (latent)
- **Where:** `MAD/Source/MADReportSection.m:109-120` (`-documentSection`) and
  `:122` (`-identifier`)
- **Behavior:** `-identifier` reads `self.documentSection.identifier`.  The lazy
  `-documentSection` getter, when `_documentSection` is nil, builds one with
  `newDocumentSectionWithIdentifier:self.identifier` -- which re-enters `-identifier`
  before the getter can store anything: unbounded recursion (stack overflow), not a
  nil answer.  `-type`, `-height`, `-isVisible` go through the same getter and would
  recurse the same way on an unwired section.  Related: `+initWithReportSection:`
  returns nil for `MADDocumentSectionTypeUnknown` (the switch's default leaves the
  strong local zero-initialised), so an unknown row is silently dropped rather than
  surfaced.
- **Test:** none -- exercising the recursion would take the process down; recorded
  from reading.  The Unknown-type nil is pinned by
  `MADReportSectionTests testInitWithAnUnknownTypeReturnsNil` (added with this entry).

### `RptqDocumentSectionEnumerator`'s two enumerators disagree with their own counts
- **Status:** Confirmed (latent -- the enumerators have no callers in-tree)
- **Where:** `MAD/Source/rptq/RptqDocumentSectionEnumerator.m:58-61` (the type
  enumerator's `-nextObject`) and `:102-106` (the row enumerator's)
- **Behavior:** The *type* enumerator pre-increments the row
  (`getSectionTypeforRow:++_current`), so the first call skips row 0 (the report
  header) and no call ever terminates -- past the last row it keeps answering
  `GroupFooter`.  The *row* enumerator ignores its `_total`: with no query it answers
  row 0 anyway (a `MADReportSection` that does not exist), and it never ends either.
- **Why it matters:** Both are `NSFastEnumeration` sources; anything that iterates one
  gets an endless stream with the first row missing (or a phantom row).
- **Test:** `RptqDocumentSectionEnumeratorTests
  testTypeEnumeratorNextObjectSkipsRowZeroAndHasNoEnd` and
  `testNextObjectIgnoresTheCountWhenThereIsNoQuery`.

### `MADQueryFullTableEnumerator` overrides no enumeration method
- **Status:** Quirk (dead class -- left as is)
- **Where:** `MAD/Source/MADQueryFullTableEnumerator.m`
- **Behavior:** It subclasses `NSEnumerator` and stores a document identifier and
  context, but never overrides `-nextObject`; enumerating it raises
  `NSInvalidArgumentException` from `NSEnumerator`'s abstract implementation.  Nothing
  in the tree instantiates it.
- **Test:** `MADQueryFullTableEnumeratorTests
  testNextObjectIsStillNSEnumeratorsAbstractImplementation`, which pins the inherited
  IMP rather than calling it.

### `MADModelQueryTable -addField:schemaField:` never wires the field's query table
- **Status:** Quirk (documented, not changed)
- **Where:** `MAD/Source/model/MADModelQueryTable.m:92-105`
- **Behavior:** The field is registered in the table's dictionary under its identifier,
  but its `inQueryTable` back-reference is never set (nothing in the class's own
  initialiser sets it either), so every `MADModelQueryField` reports a nil query table.
- **Why it matters:** Low today -- nothing reads the back-reference -- but it makes the
  registration one-directional and surprises the next reader.
- **Test:** `MADModelQueryTableTests testAddFieldRegistersTheFieldUnderItsIdentifier`.

### `MADDocumentObjectDataReference -copyWithZone:` drops the delegate
- **Status:** Quirk (documented, not changed)
- **Where:** `MAD/Source/MADDocumentObjectDataReference.m:134-144`
- **Behavior:** The copy carries item, page, row and the weak datasource but not the
  delegate, so `-fontAttributes` on a copy is always nil (it is built from the
  delegate).  Note the delegate is a strong property here while the datasource is weak.
- **Test:** `MADDocumentObjectDataReferenceTests
  testCopyCarriesItemAndIndexesButNotTheDelegate`.

### `MADSectionLayoutManager -removeItemWithID:` corrupts indexes for an unknown ID
- **Status:** Confirmed (latent)
- **Where:** `MAD/Source/MADSectionLayoutManager.m:244-263`
- **Behavior:** The lookup for an ID not in `items` answers nil, `pathToRemvoe` is nil,
  and `[nil indexAtPosition:]` reads 0 -- so the "shift later items down" comparison
  passes for *every* item, each index is decremented, the item at index 0 underflows to
  `NSUIntegerMax`, and nothing is removed.  The manager is left with corrupt
  index-paths; `NSIndexPath` tolerates the huge value, so the corruption surfaces later
  (or crashes downstream) rather than in the call.
- **Test:** `MADSectionLayoutManagerTests
  testRemoveWithAnUnknownIDLeavesEveryIndexDecremented`.

### `MADReportSectionRowsRepresentation` declares `itemCount` but implements `isItemCount`
- **Status:** Confirmed (latent -- nothing reads either accessor)
- **Where:** `MAD/Source/MADReportSectionRowsRepresentation.h:20`,
  `MAD/Source/MADReportSectionRowsRepresentation.m:50`
- **Behavior:** The header declares `@property (nonatomic, readonly) NSUInteger itemCount;`.
  The implementation never implements that getter; it implements
  `- (NSUInteger)isItemCount` instead.  The declared property is therefore
  auto-synthesised against an `_itemCount` ivar nothing writes, so `-itemCount` returns
  0 however many lines the container holds, while `-isItemCount` returns the real count.
- **Why it matters:** A caller using the declared API silently sees an empty container.
  No production code reads either selector today (checked: `itemCount` appears only in
  the declaration), so the defect is latent.  The honest fix is to either rename the
  implementation or declare the property `getter=isItemCount` -- a one-line change left
  for a deliberate decision.
- **Test:** `MADReportSectionRepresentationTests testDeclaredItemCountGetterReadsZero`,
  which asserts the declared getter reads 0 and the implemented one reads 2, via the
  test-only bridge the suite already uses for undeclared implementation selectors.

### `RptqQueryTable -isEqualTo:` compares every non-nil table as equal
- **Status:** Confirmed (latent -- conforms to MTProtocolCompare, but no production caller)
- **Where:** `MAD/Source/rptq/RptqQueryTable+Extras.m:97`
- **Behavior:** The first clause is `if ([sender isEqual:sender]) return YES;` -- a
  tautology -- so any non-nil argument compares equal.  The fallback branch is
  unreachable and, if it were reached, compares two uninitialised `NSNumber` locals
  (nil under ARC), yielding `NO`.  The method therefore answers "equal" for every
  non-nil pair and "not equal" only for nil.
- **Why it matters:** Anything treating query tables as graph nodes would see every
  table as the same node.  Today `MADQueryFull`'s graph wraps `NSNumber` identifiers
  (`MADQueryFull.m:176-193`), and `MTVertex`/`MTEdge` equality is by
  `uniqueIdForStructure`, so nothing reaches this method -- checked across MAD,
  MADDataStructures, and MADDesigner.
- **Test:** `MADRptqQueryTests testQueryTableIsEqualToIsDegenerate`.

### `MADReportFormatterCache` is in no target's Sources build phase
- **Status:** Quirk (dead file -- left as is)
- **Where:** `MAD/Source/MADReportFormatterCache.m`
- **Behavior:** The file sits in the MAD project group and its header is in the Headers
  phase, but the `.m` appears in no `Sources` build phase, so the class is in no binary.
  Nothing in the tree references it (checked: the only reference is this test suite,
  which cannot link it).
- **Why it matters:** It looks like a live size-keyed layout cache, so a reader could
  "use" a class that does not exist at link time.  Either wiring it into the framework
  or deleting the file is the real fix; both are project changes, deferred.
- **Test:** none possible -- `MADQuerySimpleTypesTests` records why the class is not
  covered.

### `MADQueryCacheIndexCreateTemplate -parameterCount` is declared nowhere and called nowhere
- **Status:** Quirk (dead code -- left as is)
- **Where:** `MAD/Source/MADQueryCacheIndexCreateTemplate.m:54`
- **Behavior:** `-parameterCount` (`_groupCount * 2 + 2`) is implemented, but no header
  declares it and no code in the tree calls it.  The class's own `-getSql:` template
  emits the same number of `?` placeholders, so the count is presumably meant for the
  statement binder, which today must count placeholders itself (or not at all).
  The class is also absent from the `MADQuery (Extras)` factory switch -- callers
  construct it directly.
- **Why it matters:** Low; it is internal bookkeeping with no consumer.  Recorded so a
  future binder work does not reinvent it without noticing the existing convention.
- **Test:** `MADQuerySimpleTypesTests testIndexCreateTemplateWithGroupCount` and
  `testIndexCreateTemplateWithZeroGroupCount`, through the test-only bridge.

### `MADQueryFull` treats its `error` out-parameter as an input, and drops the sort error
- **Status:** Confirmed (latent -- no test; both paths need inputs the app does not produce yet)
- **Where:** `MAD/Source/MADQueryFull.m:206`, `:260`
- **Behavior:** Three related contracts are broken in
  `-SQLOnlyActiveFields:managedObjectContext:error:`:
  1. `if (*error != NULL)` at `:206` reads the caller's out-parameter as if it were an
     incoming value.  A caller who passes an `NSError **` whose pointee is not nil
     (garbage from an uninitialised local, or a reused variable) takes the "bad
     conditions" branch and gets empty SQL for a perfectly good query.  The topological
     sort's own error is written to the local `sortError` and never read, so a circular
     query -- the one thing that branch exists for -- is silently ignored and the
     generator proceeds.
  2. The same `*error` read crashes outright when the caller passes `NULL`, which both
     this method and `-copySQLWithManagedObjectContext:error:` accept as nullable.  The
     crash happens on every call, before any SQL is built.
  3. The "no active fields" branch writes `*error = ...` (code 5774) at `:260` without
     checking `error != NULL`, a second unguarded write on the same parameter.
- **Why it matters:** Contract violations a caller can trip with ordinary C habits;
  none have bitten yet because the app always passes a live `NSError **` and
  (presumably) never builds a cyclic query.  Fixing means NULL-checking the parameter
  and reading `sortError` in the guard -- a deliberate behaviour change left for the
  queue.
- **Test:** The non-nil error path is pinned by `MADQueryFullTests
  testNoActiveFieldsReportsError` (code 5774, domain `MADQuery`); the NULL and cyclic
  paths are deliberately untested because both currently crash or emit garbage.

### `MADElementStylizedText` accepts a nullable font name that crashes when nil
- **Status:** Confirmed (latent -- callers always pass a font name)
- **Where:** `MAD/Source/MADElementStylizedText.h:21`,
  `MAD/Source/UIFontDescriptor+MADAdditions.m:21-25`
- **Behavior:** `-initWithFontName:fontSize:textStyle:horizontalAlignment:` annotates
  `fontname` (and its return value) nullable, but it hands the name straight to
  `UIFontDescriptorFamilyAttribute` in a dictionary literal.  A nil name throws
  `NSInvalidArgumentException` from `+[NSDictionary dictionaryWithObjects:forKeys:count:]`
  rather than returning nil.
- **Why it matters:** The annotation promises a graceful nil; the caller gets a crash.
  Every current caller passes a name, so it is latent.  Either the annotation or the
  nil handling has to give.
- **Test:** `MADElementStylizedTextTests testNilFontNameThrows` pins the current
  throw.

### `RptqDocumentSection -addDocumentObject:withDropPoint:managedObjectContext:` writes `rect.origin` and leaves `dropPoint` at `(0, 0)`
- **Status:** Quirk / defect (found during the macOS Report Designer implementation)
- **Where:** `MAD/Source/rptq/RptqDocumentSection+Extras.m:472-489`,
  `MAD/Source/rptq/RptqDocumentElement+Extras.m:578-596`
- **Behavior:** Despite the parameter name `withDropPoint:(CGPoint)origin`,
  `-addDocumentObject:withDropPoint:managedObjectContext:` calls
  `[documentObject setOriginPoint:origin]` (`:476`), which writes `self.rect.origin.x`
  and `self.rect.origin.y` (`RptqDocumentElement+Extras.m:593-596`) and leaves
  `documentObject.dropPoint` (`x`, `y`) at `(0, 0)`.  Meanwhile,
  `-[RptqDocumentElement placementPoint]` (`:578-581`) and the commented-out
  `-[RptqDocumentSection layoutHeightCalculated]` (`:503`) read `self.dropPoint`.
- **Why it matters:** Any caller or inspector that reads `element.dropPoint` (or
  `-placementPoint`) while writing element coordinates through `-setOriginPoint:` or
  `-addDocumentObject:withDropPoint:managedObjectContext:` always reads `(0, 0)` back,
  pinning elements to the origin.  In the macOS Report Designer, both `rect.origin` and
  `dropPoint` are now kept synchronized (`MADMacDesignerCanvasView
  -setElement:originInSectionContent:`).

### `RptqDocumentElementAggregate -updateAggregateFunctionWithFunctionType:…` looks up `aggregateObjectID` in `RptqDocumentElement` instead of `RptqQueryField`
- **Status:** Confirmed (found during the macOS Report Designer implementation)
- **Where:** `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.m:144-162`
- **Behavior:** Line 144 faults the target of `aggregateObjectID` with:
  ```objc
  RptqObject *object = [storeContext objectForEntity:NSStringFromClass([RptqDocumentElement class])
                                          identifier:aggregateObjectID];
  ```
  and then at `:155-156`, when `inputType == MTAggregateFunctionInputTypeField`, casts
  `object` to `(RptqQueryField *)object` and assigns `self.aggregateField = (RptqQueryField *)object`.
  In the portable store (`MADStoreSchema.m`), `RptqQueryField` and `RptqDocumentElement`
  live in separate tables with independent primary-key sequences (`1, 2, 3…`).  Looking
  up `aggregateObjectID` in `RptqDocumentElement` either returns `nil` (when no document
  element has that identifier, leaving `aggregateField` unbound) or returns an unrelated
  `RptqDocumentElement` that happens to share the same integer identifier.
- **Why it matters:** Binding an aggregate element to a query field through
  `-updateAggregateFunctionWithFunctionType:inputType:groupType:aggregateObjectID:groupNumber:`
  silently corrupts or drops `self.aggregateField`.  The macOS Report Designer assigns
  `agg.functionType`, `agg.groupType`, `agg.groupNumber`, and `agg.aggregateField`
  directly instead of calling this helper.  The iOS designer calls this helper on
  aggregate create/edit (`MADDesignerViewController+ElementSaving.m`
  `-didUpdateggregateFunctionWithType:...` and `-saveAggregateLabel:`, also reached from
  `MTDocumentObjectNewAggregateViewController -updateDisplay` on `viewWillAppear`), so
  the same wrong-entity lookup affects iOS field-input aggregate authoring; see `BUG-011`
  for the separate formula-input loss on that path.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADArchiveManager` kept writing archive members after the archive failed to open
- `RptqDocument -storeDatabaseConnectionDefination:forManagedObjectContext:` dropped `credentals.key`, `databaseDriverTypeEnum`, and TDS `host`, and `MADMacDocument` refresh neither supplied server credentials nor surfaced refresh errors
- `MADDesignerLayout` multi-selection undo clobbers per-element previous values with a single scalar
- `MADSQLParser` rejects schema-qualified table names (`schema.table`) in `FROM`, `JOIN`, and three-part column references
- `MADSectionLayout` reads CFNumbers at the wrong widths, corrupting adjacent ivars
- `digit_count_*_int`: `INT_MIN` collapsed onto `INT_MAX`
- `MADSectionGroupLayout` segfaults on a group whose field has no query table
- `MADReportFormatter compares untyped values through id`
- Rendered currency depended on the machine, not on the document
- `MADQueryActiveQueryFields`: the SELECT list's order is set order, and set order is not stable
- The same document does not produce the same `.mad` on Linux and on Apple — and on Linux it cannot be written at all
- `objectsForEntity:` missed every subentity row
- Opening a large report and refreshing spikes memory to ~8 GB and never renders a page
- Page draws run one SQLite transaction per cell, so opening a large report pegs the CPU
- `insertObjectForEntity:` mints identifiers per entity, not per table
- The milestone-(a) model rewrites dropped the schema sort orders
- A NULL read from a source database printed as the text `<null>`, or as the epoch
- `MADSectionLayout` computes no element height, so a report piles onto its first pages
- The store's colour columns have no reader, and the model's colour properties have no column
- `MADocument -managedObjectContext` returns a `RptqStoreContext` under a Core Data type
- `MADReportTextRepresentation` `-characterCount` / `-elementCount` crash on non-empty input
- `RptqDirectionalAsymmetry +keyRight` returns `@"left"`
- `MADDatabaseTypeReuseIds` (10) vs `MADDatabaseTypeNames` (9) mismatch
- `MADDataTableFast -allObjects` was unimplemented (FIXME)
- `MADQueryPredicate` and `MADQueryCacheSelectGroupKeys` quote string literals with double quotes
- `MADocument -paperSize` reads the `_paper` ivar the lazy `-paper` accessor builds
- `MTPaper -initWithType:` returned class objects for Legal and Government papers
- `MADArchiveManager -archive:` deleted its backup before it could restore it
- MADocument calls writeContents: with nil contents
- UIManagedDocument's resetPersistentStore is declared but never implemented
- MADModelQuery can insert a nil table into its dictionary
- The installed accessor blocks re-read a weak store context
- MADDataTableFast returns nil from methods declared non-null
- Image elements do not survive a save
- `MADImageThumbnail` draws page 1, so a one-page document's thumbnail is blank
- `MADPrintPageRenderer` ignores `withTransparentBackground:`
- `MADSectionLayoutAttributes +movePlacedItem:` teleports an isolated item to the origin
- MAD's document fixtures shared one store across test runs
- `RptqStoreContext -setRelationship:value:onObject:` does not unlink old inverse targets when replacing or clearing a relationship


## MADFoundation

### `MADDataTable` supports `NSCoding` but not secure coding
- **Status:** Open -- found while adopting `NSSecureCoding` on `MADDatabase`
  (2026-10-18); deferred as a larger change.
- **Where:** `MADFoundation/Source/MADDataTable.h:90` (`NSCoding`),
  `MADFoundation/Source/MADDataTable.m:73-110` (non-secure `-decodeObjectForKey:`),
  `MADFoundation/Source/MADDataTableVirtual.m:64-88`,
  `MADSqlite3/Source/MADDataTableFast.m:226-260`.
- **Behavior:** The base class declares `NSCoding`, and neither it nor either subclass
  implements `+supportsSecureCoding` or decodes with the class-matching APIs.
  `+[NSKeyedArchiver archivedDataWithRootObject:requiringSecureCoding:YES error:]`
  therefore has no secure codec to run, and
  `+[NSKeyedUnarchiver unarchivedObjectOfClass:fromData:error:]` refuses the result.
  The table's own cache path (`-cacheWithUrl:error:` /
  `-loadFromCacheWithUrl:error:`) uses property lists, not keyed archives; the keyed
  coding is the path `MADDataTableFast` overrides.
- **Why it matters:** A caller that archives a data table through the SDK's
  secure-coding default -- a cache, a document payload, an export -- cannot, and the
  insecure path is the only one that works.
- **Follow-up:** adopt `NSSecureCoding` in the base and both subclasses the way
  `MADDatabase` now does, with decode allowlists for `MADDataColumn`,
  `NSSortDescriptor`, the column keys and the row storage.
- **Test:** none yet; the existing coding tests use the permissive archiver.

### `MADOperation -willEnqueue` advances past `Pending` to `Ready`
- **Status:** Quirk (documented; not a defect)
- **Where:** `MADFoundation/Source/MADOperation.m:163-166`
- **Behavior:** `-willEnqueue` sets `state = Pending`, but because `isReady` is a
  KVO-dependent key of `state` (see `+keyPathsForValuesAffectingValueForKey:`),
  the `didChangeValueForKey:@"state"` notification re-enters `-isReady`, which
  runs `-evaluateConditions` and advances a dependency-free operation straight to
  `Ready`. The operation never observably rests in `Pending`.
- **Why it is not a defect:** That `isReady` → `state` mapping is exactly what
  NSOperation dependency scheduling requires, so removing it is not an option.
  Nothing outside `MADOperation.m` reads `.state`, which makes the skipped
  transition unobservable. Called a defect in an earlier pass; kept here so the
  next reader does not "fix" the mapping and break dependencies.
- **Locked down by:** `MADOperationTests.m` `testWillEnqueueAdvancesPastPendingToReady`
  (comment corrected to record this as intended).

### `MADDataTable`'s caching pair throws an NSError object, not an NSException
- **Status:** Confirmed (left as is -- no changed functionality)
- **Where:** `MADFoundation/Source/MADDataTable.m:139` (`-loadFromCacheWithUrl:error:`,
  code -213) and `:201` (`-cacheWithUrl:error:`, code -22)
- **Behavior:** Both nil-URL guards `@throw` the `NSError` object itself.  The other
  failure paths in the same methods return `NO` with the error handed back through the
  out-parameter.
- **Why it matters:** `@catch (NSException *)` -- the only shape the codebase writes --
  does not catch it, so a caller passing nil (which the signature already forbids: `url`
  is `nonnull`) gets an untyped object thrown past it.  The same shape as the MADAPI
  connection view controllers' `@throw NSInternalInconsistencyException;` (fixed
  2026-10-18).
- **Test:** `MADDataTableBaseTests testCacheWithNilUrlThrowsTheErrorObject` and
  `testLoadFromCacheWithNilUrlThrowsTheErrorObject`, which catch `id` and assert the
  thrown object's class, code and domain.
- **Documented (2026-10-18):** both declarations in `MADDataTable.h` now carry `///`
  comments saying `url` is required and that a nil URL throws the `NSError` object
  rather than filling `error` (commit `e72b1e8df`).  Behaviour is unchanged; the
  convention question is recorded at the bottom of this file.

### `BDHost +ipAddresses` / `+ethernetAddresses` are unchecked walks of `getifaddrs()`
- **Status:** Quirk (dead code -- left as is)
- **Where:** `MADFoundation/Source/BDHost.m:117`, `:140`
- **Behavior:** Both iterate the interface list and read `ifa_addr->sa_family` without
  checking `ifa_addr` for NULL; an interface without an address dereferences NULL.  Both
  methods are also declared in no header and called from nowhere in the tree (checked
  across every framework and the app).
- **Why it matters:** Dead code that crashes on a well-formed input is best wired up or
  deleted; both are changes, so it is recorded instead.
- **Test:** none -- the unchecked walk is exactly why the suite does not call them;
  `BDHostTests`' header records that.

### `MADDataTableVirtual -addRow:error:` lets a short row desynchronize the two views
- **Status:** Quirk (hazard -- documented, not changed)
- **Where:** `MADFoundation/Source/MADDataTableVirtual.m:179-195`
- **Behavior:** The method walks the supplied array positionally and stops when the
  array runs out.  A row shorter than the column list therefore stores the row
  dictionary with only the supplied keys, appends only those values to the column
  objects, and still increments the row counter and appends to the index.  The row
  view and the column view then describe different rows: `-objectAtRow:column:` for
  the missing column indexes an empty `MADDataColumn`, which asserts in Debug
  (`MADDataColumn.m:170`) and reads out of bounds in Release.
- **Why it matters:** Nothing in the app calls `-addRow:error:` with short rows --
  `-addRowWithDataForFieldKeys:`, the path the drivers use, pads missing values with
  `@""` -- so this is latent.  It is the kind of latent that surfaces the first time
  a driver writes a ragged row.
- **Test:** `MADDataTableVirtualTests testShortRowLeavesTheColumnViewDesynchronized`
  pins the stored state; the empty-column read is not exercised because it asserts.

### `MADDataTableVirtual` has undeclared implementation selectors
- **Status:** Quirk (left as is)
- **Where:** `MADFoundation/Source/MADDataTableVirtual.m` (vs `MADDataTableVirtual.h`)
- **Behavior:** `-objectAtIndex:` (`:147`) and `-sortedIndexForIndex:` (`:124`) are
  implemented but declared in no header; the declared surface only carries
  `-objectAtIndexedSubscript:`.  `+keySortIndex` is likewise internal.
- **Why it matters:** Hidden API is easy to break silently; none of it is called from
  outside the class today.  Same shape as `MADFileUtilities`' undeclared helpers and
  `MADQueryCacheIndexCreateTemplate -parameterCount`, both recorded elsewhere in this
  file.
- **Test:** `MADDataTableVirtualTests testObjectAtIndexAndSubscriptAgree`, through the
  test-only category bridge the suite already uses.

### `BDHost +addressesForHostname:`'s synchronous CFHost lookup is an analyzer hang-risk
- **Status:** Investigate -- analyzer finding, left as is (2026-11-28)
- **Where:** `MADFoundation/Source/BDHost.m:66` (`CFHostStartInfoResolution`)
- **Behavior:** The static analyzer's Hang Risk / QoS check reports the synchronous
  CFHost resolution as a User-initiated thread waiting on a lower (Default) QoS resolver
  thread, twice on the same line.  `CFHostStartInfoResolution` blocks the calling thread
  while the name resolves.
- **Call path:** `+addressForHostname:` calls `+addressesForHostname:`.  The only
  production caller is `MADDatabaseSQLServer +IPAddressForServer:`
  (`MADTdsClient/Source/MADDatabaseSQLServer.m:114`), used by
  `-connectWithConnection:` (`:1743`) inside the `MADOperation` connection/refresh paths
  on background operation queues, not the main thread.
- **Why it is not changed:** It is not a crash or a main-thread hang today.  The clean
  fix is an asynchronous resolver (`CFHostSetClient` with a run loop, or a
  completion-based `BDHost` API), which touches the TDS connection path.  A cheaper
  alternative is to use `getaddrinfo` on Apple, as Linux and Windows already do; that
  removes the CFHost internal-QoS inversion but is still a blocking call on the
  operation queue.
- **Reproduction:** Xcode's analyzer reports it; `xcodebuild analyze` on the
  `MADFoundation` and `MAD Designer` schemes did not reproduce it in this environment
  (the IDE checker is stricter than the command-line configuration).

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADURLFactory +newURLForLocalApplicationSupportDirectory` threw `NSInvalidArgumentException` without a bundle identifier, and `+groupRootURLForIdentifier:` targeted `~/Library/Group Containers` on macOS
- `MADDataTable -cacheWithUrl:error:` passed `NSDataWritingFileProtectionCompleteUnlessOpen` on macOS, failing unentitled cache writes
- `MADKeyChain` leaks every `CFDataRef` returned by `SecItemCopyMatching` in existence checks and mutating helpers
- MADDataTable's cache loader dereferenced a null error pointer
- `MADOperationConditionResultTests`: the async-path assertion raced the dispatch_group
- Framework targets dropped `$(inherited)`, so `DEBUG` never reached framework code
- `BDHost +addressForHostname:` crashes when the name resolves to no IPv4 address

## MADCocoaExtensions

### `CGRectAdjustForScale` shrinks regardless of zoom direction
- **Status:** Quirk (load-bearing; do not "fix" one branch)
- **Where:** `MADCocoaExtensions/Source/CGGeometry+Extras.h`
- **Behavior:** For `zoomScale > 1` it multiplies by `1/zoomScale`; for
  `zoomScale < 1` it multiplies by `zoomScale`. Both paths shrink the rect.
- **Why it is intentional:** the two callers split the `zoomScale` domain between
  them. `MADDesignerScrollView.m:30` calls it only on the `zoomScale < 1` path,
  and `:146` only after forcing `zoomScale >= 1` at `:142-144`; the two results are
  then compared with `CGRectContainsRect` at `:150`. Each therefore lands in the
  branch that is correct for its case, and changing one branch without reworking
  both call sites breaks that test — which is exactly what an earlier pass
  suspected. Left as-is, with a comment above the function in the header.
- **Locked down by:** `MADGeometryExtrasTests.m` `testAdjustForScale`.

### `newColorWitColors` misspells "With"
- **Status:** Quirk (deferred)
- **Where:** `MADCocoaExtensions/Source/MADColor.h`
- **Behavior:** The public factory is named `newColorWitColors` (missing the
  "h"). A corrected `newColorWithColorsAlpha` variant already exists.
- **Why it matters:** Cosmetic API typo, consistent with the `TypeCache` typo
  noted under MADAPI. Deferred: the fix is an additive alias
  (`+newColorWithColors:` forwarding to the misspelling) so no caller has to
  change, and that is churn for a cosmetic gain.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADColorEverydayApps` header colors bypass the 8-bit-to-unit conversion

## MADFileManager

### `MADMetaData -initWithURL:` / `-initWithMetadataItem:` are self-replacing factories
- **Status:** Quirk (load-bearing — documented, not changed)
- **Where:** `MADFileManager/Source/MADMetaData.m`
- **Behavior:** `-initWithURL:` never touches `self`; it allocates a fresh
  `MADMetaDataLocal` and returns that. Same for `-initWithMetadataItem:` (returns
  a `MADMetaDataCloud`). The caller's original `MADMetaData` allocation is dropped.
- **Why it matters:** Works as a class-cluster-style factory, but under ARC the
  original `self` is leaked and the `instancetype` signature lies about the
  concrete class. Callers doing `[[MADMetaData alloc] initWithURL:]` get a
  subclass back.
- **Caller analysis (2026-10-01): load-bearing — do not stop the replacement.**
  Every `MADMetaData` producer depends on the concrete subclass coming back:
  `MADFilesController.m` (`:311,318,325,370,381,396,411,428,439,580`) assigns the
  result to `MADMetaData *` and uses it immediately, and
  `+newMetaDatumForMetadataItems:` requires `MADMetaDataCloud`. The base class
  throws `exceptionNotImplemented` from every accessor, so "initialise and return
  `self`" breaks all of them. The genuine faults are only the ARC leak and the
  type-lie; fixing those means a proper `+allocWithZone:` class cluster that keeps
  the return value identical. An inline comment now records this at the source.

### `MADFileUtilities -removeContentsOfDirectory:` removes the directory itself
- **Status:** Quirk (load-bearing — documented, not changed)
- **Where:** `MADFileManager/Source/MADFileUtilities.m:656`
- **Behavior:** The method removes each child and then removes the directory too,
  despite the name promising to remove only the contents.
- **Caller analysis (2026-10-01): load-bearing — do not stop the directory
  removal.** The only production caller is
  `+removeCachedFileForDocumentUrl:groupIdentifier:` (`.m:645`), which tears down a
  document's whole local cache directory; leaving an empty directory behind is
  exactly what it does not want. The method's name is what is wrong, not its
  behaviour. An inline comment now records this at the source, and the test's
  header comment points at it.

### `MADFileUtilities` has several undeclared public-ish helpers
- **Status:** Quirk (left as is)
- **Where:** `MADFileManager/Source/MADFileUtilities.m` (vs `.h`)
- **Behavior:** `+createDirectoryForUrlIfItDoesNotExist:`,
  `+contentsOfDirectory:withPathExtension:`, `+removeContentsOfDirectory:`,
  `+removeCachedFileForDocumentUrl:` etc. are implemented but not declared in the
  public header. The tests surface them via a test-only category.
- **Why it matters:** Hidden API is easy to break silently; these are likely
  intended to be either private or public but are currently neither clearly.
- **Left as is (2026-10-01).** Publishing them would widen the framework's public
  surface for no caller's benefit, and making them formally private is a
  declaration move with no behaviour change. The test-only category is the
  deliberate bridge, and the test file's header comment says so.

### `MADMetaDataLocal` reports 100% uploaded/downloaded for a local file
- **Status:** Quirk (left as is — the impact claim was wrong)
- **Where:** `MADFileManager/Source/MADMetaDataLocal.m:130`
- **Behavior:** `-ubiquitousItemPercentUploaded` / `-ubiquitousItemPercentDownloaded`
  return `100.0` for a non-ubiquitous local file.
- **Why it matters:** The earlier "shows a full bar rather than N/A" claim is not
  true. The only production reader is
  `MADCollectionViewCellDocument.m:387-390`, which pairs each percentage with a
  guard — `isUploading` / `isDownloading`, both `NO` for a local item — and
  `+updateProgressView:active:percent:` hides the view and zeroes its progress
  when `active` is `NO` (`.m:60-64`). The value is never displayed.

### `MADFilesController -setFileCoordinator:` hands URLs where metadata is expected — crash
- **Status:** Open (found by test 2026-10-06; not fixed)
- **Where:** `MADFileManager/Source/MADFilesController.m:193-220` (the offending
  value at `:204`, the hand-over at `:208-212`)
- **Behavior:** Swapping coordinators reads the tracked list as
  `allURLs = [self.fileMetaDatum valueForKey:@"URL"]` — an array of `NSURL` — and
  then passes it straight in as `removedMetaDatum:`. Everything downstream of
  `-processContentChangesWithInsertedMetaDatum:removedMetaDatum:updatedMetaDatum:completion:`
  treats that argument as `MADMetaData`, and the first thing it does is build
  `[NSPredicate predicateWithFormat:@"URL in %@.URL", …]` and filter with it
  (`.m:474-478`). `NSURL` has no `URL` key, so the predicate raises
  `NSUnknownKeyException`.
- **Why it matters:** The raise happens on the delegate operation queue, so it is
  uncaught and takes the process down. It fires on any coordinator swap while at
  least one file is tracked (an empty list filters to nothing and survives).
  `-setFileCoordinator:` is called by the app's file-location manager when the
  storage setting changes; an empty list may be why this has not been seen.
- **Reachability (2026-11-28):** unreachable in the shipping build today.
  `+[MADFilesController isCloudDesired]` returns `NO`
  (`MADFilesController.m:96`), so `+isCloudReadilyAvailable` is always `NO`; every
  in-tree `-configureFilesController:storageOptionChangeHandler:` call passes
  `accountChanged = NO` (`MADFileLocationManager.m`), and the setter is only sent on
  `YES`. The populated-list crash is reached only by a direct caller of the public
  setter. It becomes live again when cloud is re-enabled or a caller swaps
  coordinators. Priority: latent, not P1.
- **Pinned by:** `MADFilesControllerTests`
  `-testSettingANewCoordinatorStopsTheOldOneAndStartsTheNewOne`, which can only
  exercise the empty case — the populated case terminates the test process. The
  test's header comment records it.
- **Fix sketch:** map the URLs to `MADMetaData` first
  (`-fileInfosByMappingURLs:` already exists at `.m:584`), or have the method take
  the tracked objects directly.

### `MADFilesController` accepts and ignores `sortComparator`
- **Status:** Quirk (left as is)
- **Where:** `MADFileManager/Source/MADFilesController.m:154-174`
- **Behavior:** `-initWithFileCoordinator:delegateQueue:sortComparator:` never
  stores or calls the block. Both class factories pass a file-static
  `sortComparator` (`.m:53`), and the controller's own ordering is
  `finderSortWithLocale` by `fileSystemName` (`.m:495-501`).
- **Why it matters:** A caller passing a comparator gets no warning and no effect;
  the parameter is a lie in the initializer's signature. The finder ordering is
  what the browser actually wants, so the block is dead weight rather than a wrong
  result.
- **Pinned by:** `MADFilesControllerTests -testTheSortComparatorArgumentIsIgnored`
  (a comparator that would keep the reverse order makes no difference).

### `+[MADFilesController getFileStorageLocationsForUbiquityIdentifier:…]` crosses its two URLs
- **Status:** Open (latent; found by test 2026-10-06)
- **Where:** `MADFileManager/Source/MADFilesController.m:136-137`
- **Behavior:** The completion block's parameters are `(cloudAvailable,
  documents, data)`, but the non-cloud branch answers
  `documents = [MADURLFactory newURLForLocalDataDirectoryForGroupIdentifier:…]`
  (the **Data** directory) and
  `data = [MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:…]`
  (the **Documents** directory).
- **Why it matters:** Latent today only because the sole caller —
  `MADFileLocationManager -setupFileStorageLocationsForCloud`
  (`MADExplorer/…/MADFileLocationManager.m:223`) — declares both as `__unused`. The
  first caller that trusts the labels gets the wrong directory.
- **Pinned by:** `MADFilesControllerTests
  -testStorageLocationsWithoutCloudAnswerLocalDirectories`.

### `MADLocalFileCoordinator` drops the removal when the last matching file goes away
- **Status:** Quirk (left as is — the guard predates the tests)
- **Where:** `MADFileManager/Source/MADLocalFileCoordinator.m:251`
- **Behavior:** `-processChangeToLocalDocumentsDirectory` wraps the whole
  insert/remove comparison in `if (localListURLs.count > 0)`. With no matching
  files left in the directory, no delegate callback is sent at all — not even for
  the removals that just happened. The coordinator also leaves
  `currentLocalContents` at its old value in that case.
- **Why it matters:** A browser that empties the document store this way is told
  nothing; the next refresh with any file present reports the removals then. It is
  the mirror of the `removeFileAtURL:` swap above: removals are the fragile path.
- **Pinned by:** `MADLocalFileCoordinatorTests
  -testRefreshIsSilentWhenTheLastMatchingFileIsGone`.

### `MADCloudFileCoordinator -init…` writes `_documentsDirectory` through a weak self — SIGSEGV
- **Status:** Open (found by test 2026-10-06; not fixed)
- **Where:** `MADFileManager/Source/MADCloudFileCoordinator.m:74-79`
- **Behavior:** The initializer resolves the iCloud Documents directory
  asynchronously and assigns it with direct ivar access:

  ```objc
  MADCloudFileCoordinator __weak *wself = self;
  dispatch_barrier_async(self.documentsDirectoryQueue, ^{
      MADCloudFileCoordinator *sself = wself;
      sself->_documentsDirectory =            // objc_storeStrong(&nil->_documentsDirectory, …)
          [MADFileUtilities newURLForCloudDocumentsDirectoryForUbiquityID: identifier];
  });
  ```

  There is no nil check, and the assignment is an ARC store through
  `&sself->_documentsDirectory`.
- **Why it matters:** Any `MADCloudFileCoordinator` that is released before the
  queued barrier block runs crashes on that block: `EXC_BAD_ACCESS (SIGSEGV)
  KERN_INVALID_ADDRESS at 0x10` in
  `__80-[MADCloudFileCoordinator initWithPredicate:identifier:firstQueryUpdateHandler:]_block_invoke`.
  Building a cloud coordinator and letting it deallocate promptly — which is what
  the factory does for any short-lived caller — is enough.  The coordinator is
  normally retained by `MADFilesController` for the life of the browser, which
  hides it.
- **Reachability (2026-11-28):** unreachable in the shipping build today.
  `+isCloudDesired` returns `NO`, and `MADFileCoordinator` builds a cloud
  coordinator only for `MADAppStorageCloud` (`MADFileCoordinator.m:54,74`). No
  in-tree path selects cloud storage now: the storage prompt is gated on cloud
  availability, and a persisted Cloud option is demoted to `NotSet` before the
  controller is configured. Only the tests that construct a coordinator directly
  reach the SIGSEGV. Priority: latent, not P1.
- **Fix sketch:** `if (sself == nil) return;`, or capture `self` strongly in the
  init block (the block is a one-shot assignment; there is no cycle to keep).
- **Pinned by:** the crash report above.  `MADCloudFileCoordinatorTests`,
  `MADFileCoordinatorTests`, and `MADFilesControllerTests` all keep every cloud
  coordinator alive and drain `documentsDirectoryQueue` before releasing it
  (`-tearDown`), which is the workaround, not the fix.

### `MADDirectoryMonitor` swallows a failed start, and logs a multi-flag event as untracked
- **Status:** Quirk (left as is — logging and a silent no-op only)
- **Where:** `MADFileManager/Source/MADDirectoryMonitor.m:52`, `:73-96`
- **Behavior:** (1) `-startMonitoring` on a path that cannot be opened
  (`open(2)` fails, `.m:52`) returns without a source or an error — the monitor
  silently never observes anything. (2) The event handler switches on the raw
  `dispatch_source_get_data` bitmask, so an event carrying more than one flag
  (`WRITE|EXTEND`, common) falls through to `default` and logs "Untracked event."
  The delegate is still called.
- **Why it matters:** (1) is a setup error that will look like "the browser does
  not refresh"; (2) only costs a misleading log line.
- **Pinned by:** `MADDirectoryMonitorTests`
  `-testStartMonitoringAMissingDirectoryIsANoOp` and
  `-testObservesAChangeInTheMonitoredDirectory`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADMetaData -fileSystemFileCreationDate` / `-fileSystemContentChangeDate` return `NSData` not `NSDate`
- `MADMetaDataLocal` downloading-status reports "current" but the derived flag says NO
- `MADFileInfo -isEqual:` has no matching `-hash` override
- `MADDirectoryMonitor`'s cancel handler dereferences a nil owner — SIGSEGV on dealloc
- `MADLocalFileCoordinator -removeFileAtURL:` reports the removal as an update
- `MADLocalFileCoordinator -documentsDirectory` has no setter
- `MADFilesController` gates the renaming failure on the removing callback

## MADExplorer

> MADExplorer is almost entirely UI (collection-view cells, data sources, view
> controllers), which a logic test bundle cannot exercise. Its only non-UI logic
> is `MADStandard`, the file-size formatter below.

### `MADStandard -standardStringForFileSize:` uses decimal megabytes
- **Status:** Confirmed (quirk) — **left as is** (decimal MB is the house
  convention; the live tests pin `1.049 MB` for 2^20 bytes)
- **Where:** `MADExplorer/MADExplorerTests/MADStandardTests.m`
- **Behavior:** The scale is `1000000.0` (decimal MB) rather than `1048576.0`
  (binary MiB), so a `2^20`-byte file is reported as `1.049 MB` instead of
  `1.000 MB`.
- **Why it matters:** The number shown next to a file in the explorer won't match
  the binary megabytes that Finder / `NSFileManager` report.

### `MADStandard -standardStringForFileSize:` has no byte/kB fallback
- **Status:** Quirk — **left as is** (a file under ~500 bytes shows `0.000 MB`,
  pinned by `testTinyFileReportsZero`)
- **Where:** `MADExplorer/MADExplorerTests/MADStandardTests.m`
- **Behavior:** Any file under ~500 bytes formats as `0.000 MB`.
- **Why it matters:** Tiny example reports/documents show `0.000 MB` in the
  explorer rather than a byte or kilobyte figure.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The document-browser thumbnail stayed blank after the viewer rewrote it
- `MADStandard -standardStringForFileSize:` has dead code with a latent throw
- `MADStandard` hides `+standardStringForDouble:` / `+standardStringForUnsignedLong:`
- `MADOpenDocumentManager -removeDocumentWithUrl:` removed `self.openUrl` instead of `url`
- `MADThumbnailView` loaded thumbnails at `DISPATCH_QUEUE_PRIORITY_BACKGROUND` and blocked on `dispatch_sync(dispatch_get_main_queue(), …)`

## MADSqlite3

The `MADDataTypeUnknown → String`/`TEXT` coercions in `MADDatabaseSqlite3` are
intentional fallbacks and are covered by tests. One defect in this framework was
found by inspection rather than by a test and is recorded under "Already fixed
(for reference)": eight call sites passed a variable to `sqlite3_mprintf` as the
format string. The first two below were found while writing the write-port test
that proves the driver is decoupled from `MADDataTable`; the third was found by
the ingest benchmark, which is also what measures it. The fourth was found while
inventorying the static-library build for the CLI work, and is the only one here
that changed a file the application writes. The fifth took the application down and
was found from a crash log; it is the one entry here that is a crash rather than a
wrong answer.

### BUG-062 — Exact decimal AVG at the 38-digit limit can lose digits instead of refusing
- **Component:** MADSqlite3 exact-decimal aggregate UDF (`mad_decimal_avg`)
- **Status:** Confirmed (reproduced on base `a28e3afaf` and prior PR head `46cafd059`); fixed on PR branch `fix/3e3b1-aggregates` commit `835967463`, pending review/merge.
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`MADSQLiteDecimalAvgFinal`, `MADSQLiteDecimalRoundedAverage`).
- **Reproducer:** With two rows `9999999999999999999999999999999999.9999` and `0.0000`, the exact half is `4999999999999999999999999999999999.99995` (39 significant digits at scale six), but `mad_decimal_avg` returned `4999999999999999999999999999999999.9999`; the handler divided within the 38-digit NSDecimal precision and the final `MADDecimalCanonicalString` check accepted the already-truncated 38-digit result. The review oracle script (`scripts/decimal_oracle.py`) with the added BUG-062 cases returns the truncated value on the `46cafd059` build and refuses on the corrected build. The accumulator already holds an exact sum and count; AVG now computes the scale-six half-away-from-zero quotient with fixed unsigned decimal limbs from the exact quotient and remainder, round once, and validates the rounded canonical text through the existing contract (no floating-point arithmetic). SUM accumulation and its overflow protections are unchanged.
- **Impact:** A near-limit average could silently differ from the exact rounded at scale six value rather than refusing as unrepresentable. Unrepresentable rounded averages now fail with the existing not-representable error; representable near-limit neighbors, exact 38-digit fractions, carries, ties either side, negative values, repeating values, zeros/NULL/empty sets and intermediate overflow behave per the exact-decimal contract on Apple and GNUstep.
- **Next decision / missing proof:** Fix is on branch `fix/3e3b1-aggregates`, pending review/merge; keep open until merged. Verified with `MADDataTableFastSelectTests` (Apple 35/0, GNUstep Linux 29 tests / 969 checks / 0 failed), `CLI/Tests/run-aggregate-render-tests.py` (MADAGG 116/0 including provider-free rendered refusal and preserved export destination), and the independent 45-case Decimal oracle; Windows GNUstep verification is required at the final candidate.
- **Test:** `MADDataTableFastSelectTests testDecimalAggregateContractBoundaries` (Apple/Linux/Windows copies) — BUG-062 reproducer, negative, representable neighbors, exact 38-digit fractions, carries, ties either side, repeating, zeros/NULL/empty, intermediate overflow; `CLI/Tests/run-aggregate-render-tests.py build_decimal_average_limit` — representable neighbor rendered from cache, unrepresentable export refusal, sentinel destination preserved.

### BUG-063 — GNUstep exact-decimal AVG ignored the declared scale-six NSRoundPlain rounding
- **Component:** MADSqlite3 exact-decimal aggregate UDF (`mad_decimal_avg`) on GNUstep/Linux/Windows
- **Status:** Confirmed on GNUstep with the portable boundary test against incoming-head `MADSQLiteDecimalAvgFinal` (identical code on base/PR head); fixed on PR branch `fix/3e3b1-aggregates` commit `d94970932`, pending review/merge.
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`MADSQLiteDecimalAvgFinal`).
- **Reproducer:** The new portable `MADDataTableFastSelectTests` boundary cases for AVG of `1,0,0`, `2,0,0`, `-1,0,0` and `-2,0,0` passed on Apple (returning `0.333333`, `0.666667`, `-0.333333`, `-0.666667`) but failed in the first GNUstep Linux build: GNUstep's `decimalNumberByDividingBy:withBehavior:` returned the raw repeating quotient `3.3333333333333333333333333333333333E-1` (and corresponding raw values) instead of applying the handler's scale-six rounding. The finalizer now applies `NSDecimalRound(..., 6, NSRoundPlain)` to the quotient explicitly after division; Apple's handler result is already at that scale, and the Linux boundary suite now exercises the same rounded results.
- **Impact:** AVG values on GNUstep/Linux/Windows could carry an unrounded repeating quotient (38-ish significant digits) while Apple and the CLI/rendered contract expected the scale-six rounded value. This is a cross-platform implementation discrepancy, not a new rounding policy; near-limit 38-digit AVG loss was separately recorded in `BUG-062`, now corrected by the exact integer quotient in commit `835967463`.
- **Next decision / missing proof:** Fix is on branch `fix/3e3b1-aggregates`, pending review/merge; keep open until merged. Verify Windows GNUstep portable tests at the final candidate.

* BUG-064 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MADSqlite3).

### `MADDatabaseSqlite3 +databaseResultValueCast:…` frees sqlite's own text pointer
- **Status:** Confirmed (latent -- no callers in-tree)
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m:1288` and `:1313`
  (`free((char *)text)` on the pointer `sqlite3_column_text` returned)
- **Behavior:** The pointer sqlite3 hands back belongs to the statement and stays valid
  only until the next step/reset/finalize; freeing it corrupts the allocator (and
  sqlite's own buffer bookkeeping) rather than doing anything useful.  The untyped
  sibling `+databaseResultValue:columnNumber:` -- the hot path -- does not free.
- **Why it matters:** The method is public but has no callers today, so this is latent;
  the first caller that reads a text column through it gets heap corruption.
- **Test:** none for the text-family branches, deliberately: the failure mode is memory
  corruption.  `MADDatabaseSqlite3ResultValueTests` covers the numeric, blob and
  null/unknown branches, which are safe.

### `MADDatabaseResultValue` is a dead near-copy of MADDatabaseSqlite3's factories
- **Status:** Quirk (dead code -- left as is)
- **Where:** `MADSqlite3/Source/MADDatabaseResultValue.m` (in no target's Sources
  phase), versus `MADDatabaseSqlite3.m:1206-1319`
- **Behavior:** The file implements the same two result-value factories as the live
  MADDatabaseSqlite3 class methods (minus the stray `free`), but it is in no target, so
  the class is in no binary -- a test that imports the header fails at link with
  "Undefined symbol: _OBJC_CLASS_$_MADDatabaseResultValue" (verified).  Its
  `-copyWithZone:` also throws unconditionally while the header advertises
  `<NSCopying>`.
- **Why it matters:** A reader can pick the dead file as the place to fix result
  reading and watch their fix never link; the two copies have already drifted (the
  `free`).  Deleting one and keeping the other is the real fix.
- **Test:** none possible -- the class is not linked.  `MADDatabaseSqlite3ResultValueTests`
  covers the live copies.

### `MADArrayCachingEnumerator` is in no target
- **Status:** Quirk (dead file -- left as is)
- **Where:** `MADSqlite3/Source/MADArrayCachingEnumerator.m` (in no Sources phase; the
  header says so itself)
- **Behavior:** The header is in the project and declares an `NSEnumerator` over a cache
  URL; the implementation is not compiled anywhere, so the class is in no binary and
  cannot be linked against.  The header's comment calls it unfinished and asks for
  investigation.
- **Test:** none possible -- like `MADDatabaseResultValue`, the class does not exist at
  link time.  Verified with `MADArrayCachingEnumerator.m in Sources` == 0.


### BUG-024 — SQLite DATE/DATETIME/TIME/TIMESTAMP columns are imported as Number and truncated
- **Component:** MADSqlite3 schema import and value conversion; shared classic cache binding; Viewer/PDF/CSV presentation
- **Status:** Confirmed (open; UX.2B research 2026-12-18; no production type change)
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`+dataTypeForNativeType:` :591-634, `databaseResultValue` :135-141/2477-2499, `sqlite3NativeType:` :2604-2614), `MADAPI/Source/MADDatabaseDataBinding.m` (:579-594), `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3Tests.m:105-142`, and `MAD/Source/rptq/RptqDocumentElement+Extras.m` (:881-936).
- **Reproducer:** Chinook `Invoice.InvoiceDate` is declared `DATETIME`; native SQLite returns `2013-03-10 00:00:00` for InvoiceId 348. `+dataTypeForNativeType:` falls through to `MADDataTypeNumber` for declared `DATE`/`DATETIME`/`TIME`/`TIMESTAMP`/`BOOLEAN`/`NUMERIC`/unknown types. On the classic query path the driver reads the TEXT value faithfully, then cache binding coerces the string with `doubleValue` to `2013.0`; the NUMERIC cache column stores integer `2013`, and Viewer, PDF and CSV show `2013`. Native read-only SQLite returns the full timestamp. The same loss occurs on a newly imported schema and a previously saved report; the MADQL flat path refuses the unrepresentable text with `E_UNREPRESENTABLE` instead of truncating (control). Typed `MADDataTypeDate`/`Time`/`DateTime`/`TimeStamp` cache bindings store epoch `NSNumber` doubles as TEXT and reopen as epoch text (see `BUG-028`).
- **Evidence:** UX.1 screenshots/PDF/CSV and read-only SQLite verification; UX.2B fixture probes (`grouped-run`, `temporal-out`, native reference) and source anchors. UX.2B probes also confirmed type loss at schema import, cache write/read, and rendering, and that formatting cannot recover discarded source values. Stage 3E.3A synthetic `sales` fixture at base `6002a15e1` confirmed `DATE`/`DATETIME`/`TIME`/`TIMESTAMP` classic results `2024`, `3`, `23`, `0`, `12` in result and Mac Viewer (`out/ordinary_sales.*`, `native/screenshots/mac-viewer-ordinary-sales.png`), while modern MADQL refuses the same column with `E_UNREPRESENTABLE` (`out/modern_sales.*`), and typed temporal literals persist epochs/epoch text while display changes with host `TZ` (`REPORT.md` §3).
- **Impact:** Silent data loss and wrong displayed/exported dates for SQLite temporal columns; ordering/grouping/join/filter semantics inherited from the stored representation are unreliable.
- **Next decision / missing proof:** Owner decision on the versioned temporal/logical-type contract in `DESIGN-008`; no type conversion or cache migration is performed in UX.2A. Preserve existing documents and caches until an approved migration; safe immediate refusal/display work is scoped there. Related: `DESIGN-003`, `BUG-028`, `BUG-031`.

### BUG-031 — SQLite invalid UTF-8 text becomes NULL and typeless/NUMERIC values are reinterpreted
- **Component:** MADSqlite3 untyped result fetch and SQLite affinity handling
- **Status:** Confirmed (fixture and source inspection; open)
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (:135-141 `MADSQLiteResultText`, :608-611 typeless branch, :1543-1557, :2491-2493); `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3DatabaseTests.m:1133-1178`.
- **Reproducer:** A synthetic SQLite fixture row with invalid UTF-8 TEXT (`696E76616C6964FF75746638`) came back as `null` from `mad run` and `mad result` and blank in CSV with no error because `MADSQLiteResultText` returns nil and callers substitute `[NSNull null]`. An empty declared type imports as `MADDataTypeBlob`, so numeric values `5`/`7.5` became binary `"5"`/`"7.5"`; a `NUMERIC`/`DECIMAL` column with a literal larger than binary64 precision was already approximated by SQLite affinity before MAD read it (`1.2345678901234569e+27`). Embedded NUL and empty UTF-8 are preserved by the live SQLite helper; malformed text in a Number column is refused by MADQL flat execution but classic Number binding can coerce non-exact text through `doubleValue`.
- **Evidence:** Stage 3E.3A synthetic fixture at base `6002a15e1` confirmed invalid UTF-8 `a…FF…b` returns historical NULL but embedded NUL and empty text are preserved (`a\0b` distinct from NULL and `""` in SQLite/PG); typeless imports Blob, NUMERIC affinity approximates before MAD, and malformed `12abc` is refused on the modern Decimal path (`E_UNREPRESENTABLE`) while classic Number coercion remains a risk (`out/exact*`, `REPORT.md` §5).
- **Impact:** Invalid UTF-8 is silently lost as SQL NULL; typeless and NUMERIC columns can be mis-typed or approximated; classic and MADQL paths disagree on malformed values.
- **Next decision / missing proof:** Owner chooses refusal versus lossless bytes for invalid UTF-8 and typeless/NUMERIC policy under `DESIGN-003`/`DESIGN-008`; do not infer types from first-row values; add fixture tests before changing behavior. Related: `BUG-024`, `DESIGN-003`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADDatabaseSqlite3` opened source databases with `SQLITE_OPEN_CREATE` and tripped `NSAssert` on a missing directory, or created a 0-byte `.sqlite3` file with no tables
- `MADDatabaseSqlite3` called `-endBulkInsert` unconditionally on zero-row `SELECT`s, raising `cannot commit - no transaction is active`
- `MADArrayCaching` could build a cache URL from an empty identifier
- `MADDataTableFast` passed possibly-nil values into paths that raise
- `MADQueryCacheAddRow` built its placeholder list with `strcat`
- `fieldsForTable:` ran the tables query and returned tables as fields
- `connectWithConnection:credentals:connectionError:` returned nil after connecting
- `MADDataTableFast` stored an absolute cache URL that a container change invalidates
- `MADDataTableFast` left its row counter stale after an in-memory drop or delete
- `MADDataTableFast -deleteAll` built its query with the wrong initializer
- `The cache's ORDER BY ignores column types, so text keys sort binary`
- The bulk-insert row loop held the whole result set in autoreleased memory
- The SQLite engine was compiled with one of the twenty options the build script declared
- `MADArrayCaching -isEmpty` and `-count` were wrong for an empty cache
- `MADDataTableFast`'s read transactions crash without a selects database
- `MADDataTableFast -whereClauseForGroupKeys:` indexes past the sort descriptors

## MADBarcodes

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADBarcode -drawInRect:` doubles `rect.origin` when `self.center` is `YES`
- MADBarcode's type-name dictionary has a duplicate key
- Two symbology classes initialize with another class's type
- `MADBarcodeInternationalStandardBookNumberIsbn +type` calls itself
- `MADBarcode`'s NSCoding round trip loses everything
- `MADBarcode -drawInRect:` copies user input into `primary[128]` unchecked

### `MADBarcodeView` is the framework's one manual-retain-release file
- **Status:** Quirk (left as is)
- **Where:** `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcodeView.m` (compiled with
  `-fno-objc-arc`), `MADBarcodeViewTests`
- **Behavior:** The project is ARC, but this one file keeps a `-dealloc` that releases
  `_barcode` and calls `[super dealloc]`, so it must stay `-fno-objc-arc`.  Its
  `-initWithFrame:` asserts "Don't you dare!", and `UIView -init` forwards there, so the
  view is only constructible from a storyboard (`-initWithCoder:`); a logic test cannot
  build one, which is why `MADBarcodeViewTests` pins the constructor contract and the
  property's declared storage instead of behaviour.
- **Test:** `MADBarcodeViewTests testProgrammaticConstructionIsRefused` and
  `testBarcodePropertyIsAnInstanceOfMADBarcode`.

### BUG-004 — Barcode decimal payloads lose scale and vary with locale
- **Component:** MAD / barcode element payload conversion
- **Status:** Confirmed (canonical mode merged in PR #121, base `36e0b2612`; legacy lossy behavior remains intentionally documented in `DESIGN-001` for existing documents)
- **Where:** `MAD/Source/MADDocumentObjectDataReferenceBarcode.m -formattedStringForValue1:`, `-formattedStringForValue2:`, `MAD/Source/MADPrintPageElementBarcode.m`, `Linux/Tests/MADBarcodeExportTests.m` (legacy characterization plus canonical policy tests), `MAD/MADTests/MADBarcodeExportTests.m`, and `CLI/Tests/run-elements-3e2b-tests.py`.
- **Evidence:** Characterization pins a `DECIMAL(38,2)` `NSDecimalNumber` `10.50` reaching the encoder as `11` because conversion calls `formattedString:forValue:` without the source field's scale and the default `decimalCount` 0 rounds at scale 0. String `10.50` and leading zeros (`000123`) survive; NULL/empty produce blank; enabling numeric formatting with `de_DE` puts `1.234,50 €` in the payload while `en_US` yields `$1,234.50`. On `feat/mad-elements-3e2b`, canonical mode (`MADBarcodePayloadModeCanonical`, default for new barcodes created through authoring/factory paths) encodes exact typed values: declared-scale decimals keep scale (`10.50`, `10.500`), exact integers use plain base ten, strings are verbatim including leading zeros/whitespace/non-ASCII, `10.505` at scale 2 refuses as lossy, missing scale/unsupported types/approximate floats refuse with structured errors, configured SQL NULL suppresses the entire symbol, and human-readable labels remain separately formatted. Unmarked legacy elements keep the historical path; upgrade is explicit per element with a warning that `10.50` previously became `11`, Cancel and undo; documents using canonical barcodes carry capability `barcode-canonical-payload` so older readers refuse rather than silently reinterpret.
- **Impact:** Legacy documents remain byte-compatible and old readers open legacy-only documents; new and explicitly upgraded canonical documents no longer change encoded data with locale or drop declared decimal scale. Legacy mode remains intentionally lossy for existing documents until the user explicitly upgrades.
- **Next decision / missing proof:** Reconciled after the PR #121 merge: new/upgraded canonical documents are fixed and existing legacy documents stay intentionally lossy until explicitly upgraded; `DESIGN-001` records the approved opt-in policy and the implementation is documented in the [Stage 3E.2B implementation record](../design/MAD_ELEMENTS_AND_EXTENSIONS.md#stage-3e2b-implemented-elements-cancellation-and-payload-policy).


## MADMySQL


### BUG-029 — MySQL fetch drops unsigned, BIT-width and temporal semantics
- **Component:** MADMySQL fetch and type conversion
- **Status:** Confirmed (partially fixed on PR head `610e5d31b`; BIT safety corrected; unsigned, temporal and embedded-NUL mapping remain open; separate source-level memory-safety finding remains for private security triage; pending merge)
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m` (:265, 733-790, 812-886, 1123-1130); existing protocol/live tests in `MADMySQL/MADMySQLTests/MADMySQLTests.m`, `MADMySQL/MADMySQLTests/MADMySQLLiveTests.m`.
- **Evidence:** (observed incorrect values, confirmed live at base `6002a15e1`) `is_unsigned` is ignored in result conversion and integer types are read through signed C types, so unsigned values above the signed limit wrap or become negative: unsigned 8/16/32/64 max read `-1` (2^63 `-9223372036854775808`), while `MEDIUMINT` 16,777,215 and 8,388,608 stayed positive. `MYSQL_TYPE_BIT` maps to Boolean and returns incorrect values for multi-byte/bit patterns: `BIT(16)=1`→`False`, `BIT(9)=1`→`True`, `BIT(16)=256`/`BIT(9)=256`→`True` (bitmask/numeric value lost). Blob-ish text decoding uses `initWithUTF8String:` (embedded NUL truncation) and empty TEXT/TINYTEXT/BLOB became NULL. `MYSQL_TYPE_TIME`/`TIME2` ignore `MYSQL_TIME.neg` and `second_part`, and put duration hours above 23 into calendar date components; `DATETIME`/`DATETIME2` ignore microseconds and assume UTC; `TIMESTAMP` ignores fractions and the session zone: `03:04:05.123456`→`03:04:05`, `-01:30:00.500000`→`01:30:00`, `-838:59:58.000001`→`22:59:58`, `838:59:58.123456`→`22:59:58`, DATETIME `…01:30:00.123456`→`2024-03-10T01:30:00Z`; TIMESTAMP(0) `2024-03-10T07:30:00Z` works while TIMESTAMP(6) fractional returns NULL; DECIMAL(38,10)/(18,4) exact, DECIMAL(65,30) explicit `E_SOURCE`; VARCHAR NUL/empty preserved. Earlier live samples also showed `2026-01-02 03:04:05` as epoch text `1767323045.0` rendered in New York. The safe exact Decimal refusals remain intact. Evidence: `out-live/live-results.json`, private `REPORT.md` §3. **Classification/security:** the BIT conversion path also has a source-level memory-safety finding; it is distinct from the observed wrong values and was not validated with runtime memory diagnostics. Report/triage it through the private security process in `SECURITY.md` (private advisory, no public exploit detail); details are retained in the private Stage 3E.3A security note, not here.
- **Impact:** MySQL reports can silently show wrapped/negative integers, wrong Boolean/BIT values, truncated text at NUL, and shifted or duration-incorrect times; schema type loses unsigned information. The separate source-level memory-safety item needs priority private triage and containment.
- **Next decision / missing proof:** Owner decides unsigned/currency and temporal mappings under `DESIGN-008`; immediate next production assignment should route the BIT memory-safety finding through the private security process and prioritize safe containment (bounds/length handling or explicit refusal) before broader BIT typing work; add live adversarial probes for unsigned limits, `BIT(9+)`, fractional TIME/DATETIME, zone variants and embedded NUL before implementing exact/refuse policy. Related: `BUG-024`, `BUG-028`, `BUG-030`, `BUG-031`.
- **Now:** Partially fixed on the PR head: `MADMySQLFetch+DataTable.m` validates each result column's bit width from `MYSQL_FIELD.length` before creating the table or fetching rows, reads `BIT(1)` into a bounded one-byte buffer preserving 0, 1 and SQL NULL, refuses `BIT(M)` for M > 1 before acquisition with `MADMySQLFetch` error 4535 naming the column and width, refuses invalid/truncated `BIT(1)` bytes with error 4536, and leaves the session reusable for retry; neither error echoes raw values or credentials. The wide-BIT buffer uses `ceil(M/8)` bytes with bounds checks. Unsigned integer conversion, temporal semantics and embedded-NUL text mapping remain open under `DESIGN-008`/`DESIGN-003`, and the separate sensitive source finding is not closed here.
- **Test:** `MADMySQL/MADMySQLTests/MADMySQLLiveTests.m` and Linux/Windows ports (`testBitOnePreservesFalseTrueAndNullAndRefusesWiderWidths`); Apple live MADMySQL suite 131 tests passed 0 skipped against a disposable local MySQL container, GNUstep build/tests compile and skip without a server. Source/bounds review and live synthetic checks executed; the corrected BIT live test also passed under AddressSanitizer (`-enableAddressSanitizer YES`, `MADMySQLLiveTests/testBitOnePreservesFalseTrueAndNullAndRefusesWiderWidths`), with no sanitizer report.
- **Commit:** `610e5d31b133f5d9902ddbedab2bbb24b851a9de` (partial; PR head code commit).


*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*
- BUG-018 — Documented flat MADQL source-local ORDER BY is refused on MySQL (fixed on PR head `23d15f2f`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))


Covered by an offline suite (`MADMySQLTests.m`) plus a live suite
(`MADMySQLLiveTests.m`) that runs against the development instance in
`DEVELOPER.md`. The live suite is the only way to reach `MADMySQLConnection`,
`MADMySQLFetch` and `MADMySQLFetch+DataTable`, which are thin wrappers over
libmysqlclient; it skips rather than fails when no server is reachable.

### `MADMySQLInsert -execute` reports `ULONG_MAX` rows for a duplicate it ignored
- **Status:** Quirk (left as is)
- **Where:** `MADMySQL/Source/MADMySQLInsert.m:110-126`
- **Behavior:** With `ignoreDuplicateErrors` set, a failed `mysql_stmt_execute` is
  swallowed and the code goes straight on to read `mysql_affected_rows`, which answers
  `(my_ulonglong)-1` for a statement that did not run.  `affectedRows` therefore comes
  back as 18446744073709551615 rather than 0.
- **Why it matters:** The flag exists so an insert can be "fire and forget"; a caller
  that logs or accumulates `affectedRows` will add a number larger than the row count of
  the universe.  No in-tree caller reads it after an ignored duplicate.
- **Test:** `MADMySQLLiveTests testInsertRejectsADuplicateKeyUnlessToldToIgnoreIt`
  asserts the value exactly, so a future fix to 0 fails the test rather than passing
  silently.

### `MADMySQLTruncate`'s factories skip the nil-connection check the other DML classes make
- **Status:** Quirk (left as is)
- **Where:** `MADMySQL/Source/MADMySQLTruncate.m:30-40` against `MADMySQLInsert.m:44-50`,
  `MADMySQLUpdate.m:43-50`, `MADMySQLDelete.m:28-34`
- **Behavior:** `MADMySQLInsert`, `MADMySQLUpdate` and `MADMySQLDelete` all raise
  `MADMySQLException` from their factories when handed a nil connection; the two truncate
  factories do not, and hand back an object that fails at `-execute` instead.
- **Why it matters:** A caller that checks for a raise (or relies on the factory to
  refuse) gets an object rather than a diagnosis.  Harmless today — nothing in-tree
  passes nil — but the four classes should behave the same way.
- **Test:** `MADMySQLTruncateTests testFactoryAcceptsANilConnection`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADMySQLConnection`'s transaction toggles crashed on a connection with no handle
- `MADMySQLConnection +connectToServer:error:` wrote through a NULL error pointer
- `MADMySQLFetch+DataTable` read an uninitialised `MYSQL_BIND` in its default case
- `MADMySQLFetch+DataTable`: no non-SELECT statement could ever execute
- `MADMySQLFetch+DataTable`: row loop spun forever on a fetch error
- `MADMySQLFetch+DataTable`: `MYSQL_TYPE_INT24` (MEDIUMINT) read 4 bytes as 8
- `MADMySQLFetch+DataTable`: bind and execute failures were never reported
- `MADMySQLFetch+DataTable`: `MYSQL_TYPE_NULL` left its out-parameters uninitialized
- `MADMySQLFetch+DataTable`: bindings and statement leaked on the error paths
- `MADMySQLFetch`: `mySQLTypeForType` returned wrong names for three types
- `MADDataTypeMySQL` mapping is lossy for three types
- `MADMySQLFetch+DataTable` comment claims SMALLINT/MEDIUMINT/BIT are unsupported
- `The fetch corrected a column's type from its first row`
- A backslash in a MySQL literal is an escape character, so ANSI quoting alone is wrong
- `MADMySQLUpdate -execute` raises an out-of-bounds string exception instead of its own error
- `MADDatabaseMySQL -closeConnection:` and `MADMySQLConnection -dealloc` both `mysql_close` the handle

## MADTds

### MADTds publishes FreeTDS's headers as-is, so one quoted include remains
- **Status:** Not ours -- the header is third-party; recorded rather than changed.
- **What:** `sybdb.h`, shipped from `Compressor/library/freetds/include/`, includes
  `tds_sysdep_public.h` with a double-quoted include (`:31`), which
  `-Wquoted-include-in-framework-header` reports because MADTds republishes the header as
  part of its public module.  Every first-party public header was converted to
  angle-bracket includes in the warning sweep; this one was left because the file is
  FreeTDS's, and `THIRD_PARTY_LICENSES.md` already records that the shipped copy is
  modified -- which carries its own LGPL notice obligation.
- **If it should ever go:** patch the copy the Compressor recipe installs for the
  framework, leaving the build copy untouched.  That is a licence-notice change, not a
  warning fix.
- **Where:** `Compressor/library/freetds/include/sybdb.h:31`.

### MADTds's build carries an unsandboxed-script advisory
- **Status:** Intentional -- documented; it cannot be fixed without breaking Compressor.
- **What:** Xcode warns "tasks in 'Copy Headers' are delayed by unsandboxed script
  phases; set ENABLE_USER_SCRIPT_SANDBOXING=YES".  Every project with a Compressor
  "Ensure Libraries" phase carries it.  Sandboxing is off deliberately: the phase runs
  `Compressor/build.sh`, which writes into `Compressor/library/`, outside any script
  sandbox.
- **Note:** the companion warning -- "will be run during every build because it does not
  specify any outputs" -- was cleared by marking those phases `alwaysOutOfDate`.  The
  script is a manifest check that is meant to run every build, and it skips rebuilding
  when the libraries are current, so this documents intent rather than changing it.
- **Where:** the six projects with the phase: MAD, MADBarcodes, MADMySQL, MADSqlite3,
  MADTds, MAD Designer.

### `MADTdsDb` leaks its login record and can execute on a NULL process
- **Status:** Open -- found by inspection during the 2026-10-17 warning pass; recorded, not
  changed.
- **Where:** `MADTds/MADTds/MADTdsDb.m:79` (`dblogin()`), `:94-105` (the `dbopen`/`dbuse`
  failure paths), and `:111-151` (`-executeQuery:`).
- **Behavior:** The `LOGINREC *login` returned at `:79` is never passed to `dbloginfree()`,
  not on the `dbopen` failure, not on the `dbuse` failure, and not after a successful
  connect. Separately, `-executeQuery:` hands `self.dbProcess` to `dbcmd`, `dbsqlexec`,
  `dbresults` and the row accessors without checking it for NULL, and `-connect` can leave
  it NULL.
- **Why it matters:** Each connection attempt leaks a login record. A query issued before a
  successful `-connect`, or after one failed, dereferences NULL inside freetds instead of
  failing cleanly.
- **Test:** none -- MADTds ships no test target; it is exercised through `MADTdsClient`.
  Both paths need a driver-level test before a fix.

## MADTdsClient

Covered by an offline suite (`MADTdsClientTests.m`, 47 tests) plus a live suite
(`MADTdsClientLiveTests.m`, 29 tests) that runs against the local SQL Server 2022
instance in `DEVELOPER.md` (`127.0.0.1`, `sa`, `AdventureWorksLT2022`). The live
suite is the only way to reach `-connect:andPassword:error:`,
`-getTablesFromConnection:error:`, `-fieldsForTable:connection:error:` and
`-runSQL:onDataTable:fieldKeys:process:error:`, which are thin wrappers over freetds;
it skips rather than fails when no server is reachable.

### `-runSQL:onDataTable:fieldKeys:process:error:` closes the connection it was given
- **Status:** Quirk (load-bearing — documented, not changed)
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1648`
- **Behavior:** `dbclose(dbconn)` runs on every exit path, including the success
  path, on a `DBPROCESS` the caller opened. The read paths
  (`-getTablesFromConnection:error:`, `-fieldsForTable:connection:error:`) have
  their `dbclose` calls commented out; this one does not.
- **Why it matters:** Two consequences, both fatal:
  - A caller that closes the connection it opened double-frees inside freetds.
    The live suite reproduced this before it was worked around —
    `dbstring_free → dbclose → -[MADDatabaseSQLServer closeConnection:]`,
    `SIGSEGV`. `-executeQuery:withDataTable:andError:` never closes its
    connection at all, so it leaks rather than crashing; `-getTables:` does
    close, and would crash.
  - Only one statement can ever be run per connection, which defeats the
    `-runSQL:` contract and makes `-getTables:`'s own `dbclose` at line 291
    (legitimate there, because that method opens its own connection) the odd
    one out.
  - Locked down by `testEachStatementNeedsItsOwnConnection`, which pins the
    one-statement-per-connection pattern the defect forces.
- **Caller analysis (2026-10-01): load-bearing — do not remove the `dbclose`.**
  Every caller was written assuming `-runSQL:` consumes the process it is
  handed: `MADOperationRefresh.m:80-122` and
  `-executeQuery:withDataTable:andError:` each open one process, run one
  statement, and never close it themselves. Deleting the `dbclose` because it
  "double-frees" would instead leak a `DBPROCESS` per query. The contract is
  ugly but every caller is correct against it. An inline comment now records
  this at the call site; changing it requires first giving those callers
  explicit ownership and a close of their own.

### `-sqlSampleDataForField:andTable:` bypasses the base class's clause builders
- **Status:** Quirk (load-bearing — documented, not changed)
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1680`
- **Behavior:** The override hardcodes `SELECT DISTINCT TOP 511 ...` instead of
  composing `-selectPart` / `-selectPartWithLimitedResults:` and calling
  `-sqlAggregateFunctionLength` the way the base class does. It works, and it
  is the reason SQL Server sample data does not emit the base class's invalid
  `LIMIT 511;`, but the two paths will drift.
- **Why it matters:** Nothing is broken today; noted so the duplication is not
  mistaken for the base implementation.
- **Caller analysis (2026-10-01): load-bearing — do not "deduplicate".** The base
  implementation in `MADAPI/Source/MADDatabase.m` hardcodes `LIMIT 511;` into its
  format string and never goes through `-sqlLimitClause`, so SQL Server's empty
  limit clause cannot neutralise it. Composing the base implementation would emit
  invalid T-SQL. An inline comment now records this at the source.


### BUG-030 — SQL Server fetch returns NULL for binary/uniqueidentifier and loses MONEY/date-time precision
- **Component:** MADTdsClient SQL Server fetch and type conversion
- **Status:** Confirmed (live probes plus source inspection; open)
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m` (:255-262, 287-321, 792-799, 916-937, 1473-1550, 1633-1737, 1759-1820).
- **Reproducer:** Live read-only queries against `AdventureWorksLT2022` returned non-NULL native `rowguid` (`uniqueidentifier`) values that became `null` through MAD; `TotalDue 972.7850` became `972.785` and `UnitPrice 356.8980` became `356.898` through the Float/double path, while `DECIMAL/NUMERIC` values such as `LineTotal 356.898000` stayed exact. Source walk shows `SYBIMAGE`, `SYBBINARY`, `SYBVARBINARY`, `SYBVOID` and the default result branch return `[NSNull null]`; `uniqueidentifier` is absent from the bind key mapping. `SYBDATETIME` ignores `datemsecond` and calendar/offset details; `SYBMSDATETIME2`, `SYBMSDATETIMEOFFSET`, `SYBMSDATE` and `SYBMSTIME` ignore nanosecond/offset and force GMT; string conversion truncates at embedded NUL and returns nil on invalid UTF-8. Stage 3E.3A synthetic live probes at base `6002a15e1` confirmed: `binary`/`varbinary`/`image`/`uniqueidentifier` all NULL; `MONEY 972.7850`→`972.785`, max `922337203685477.5807`→`922337203685477.6`, `SMALLMONEY` outputs `123.4567`/`214748.3647`; `datetime` `.123` and `datetime2` `.1234567`/`9999-12-31 23:59:59.9999999` drop fractions and append Z; **`datetimeoffset` `01:30:00+02:00` native instant `2024-03-09T23:30:00.1234567Z` is returned as `2024-03-10T01:30:00Z`, and `01:30-05:00` native `2024-11-03T06:30:00Z` as `2024-11-03T01:30:00Z` — offset dropped and wrong instant**; date/time/bit/unicode/empty-vs-NULL preserved; nvarchar `a\0b`/`x\0y` truncates to `a`/`x`; 38/10 and 18/4 decimals exact (`0.0001` padded `0.0001000000`) (`out-live/live-results.json`, `REPORT.md` §3).
- **Impact:** Identifier and binary columns silently read as SQL NULL; currency values are approximate doubles; modern temporal precision and offsets are lost for SQL Server sources, and `datetimeoffset` reports a wrong instant rather than a shifted display.
- **Next decision / missing proof:** Choose exact/refuse handling and temporal mapping under `DESIGN-008`; add live probes for `binary`/`varbinary`/`image`/`uniqueidentifier`, `datetime2`, `datetimeoffset`, `date`, `time` and embedded-NUL text. Related: `BUG-028`, `BUG-029`, `DESIGN-003`.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- dbdatecrack was called with the sybase DBDATETIME under a microsoft DBDATEREC name
- `-runSQL:...`, `-runQuery:...` and `-executeSQL:...withError:` dropped their SQL errors
- `-getTables:` passed the process wrapper to freetds as if it were a `DBPROCESS`
- Every `DECIMAL` / `NUMERIC` value is lost or corrupted
- `-fieldsForTable:connection:error:` feeds sybdb type codes into a table of SQL Server type ids
- `+dataTypeForNativeType:` has no case for several live SQL Server types
- Every SQL `DATETIME` reads back one month late
- `-connectWithConnection:credentals:connectionError:` never reports its error
- `-connect:andPassword:error:` dereferences `*error` without a NULL check
- `-fieldsForTable:connection:error:` has dead error handling that dereferences a known-NULL pointer
- `port` is never passed to freetds
- `+newSafeQueryField:andTable:` does not split a schema-qualified table
- `-executeQuery:withDataTable:andError:` discards its error
- REAL and FLTN result values were narrowed through float before the NSNumber
- `SYBDATETIME4` counts its days from the wrong epoch

## MAD Designer (app)

### BUG-055 — Cleared error status still exposes a whitespace accessibility label on the iOS 26 simulator
- **Component:** MAD Designer (UIKit) Viewer status label accessibility
- **Status:** Confirmed (deterministic pre-existing failure on clean base `0b691ae3c42f97312f5087960ff26214c26c2c8f` and PR candidate; open, not introduced by PR #128)
- **Where:** `MADDesigner/Source/MADLabelStatus.m` (`-clearErrorStatus`, `-updateDisplay`); assertion in `MADDesigner/Targets/MADDesignerUnitTests/MADStatusLabelRefreshTests.m` (`testErrorStatusStaysVisibleUntilClearedAndExposesDetail`, line 1057).
- **Reproducer:** Run `testErrorStatusStaysVisibleUntilClearedAndExposesDetail` on the iPhone 17 Pro iOS 26.0 simulator runtime. Both clean base `0b691ae3c` and candidate `f489a57f6`/review HEAD failed deterministically 3/3 runs at `XCTAssertNil(label.accessibilityLabel)` with actual value `"   "`; `clearErrorStatus` fills `statusMessage1`/`statusMessage2`/`statusMessage3` with spaces and sets `accessibilityLabel = nil`, but UIKit derives an accessibility label from the whitespace attributed text on this runtime. No UIKit source changed on PR #128; the same assertion fails unchanged on the clean base.
- **Impact:** After an error clears, VoiceOver/accessibility still sees a whitespace label instead of an absent/empty status, while the existing suite has one persistent red test. The assertion is valid (cleared error should not expose stale status) and is not weakened.
- **Next decision / missing proof:** Owner decides whether to clear the status text/accessibility presentation without disturbing the intentional placeholder spacing/layout (potential follow-up; no UIKit source change in PR #128). Keep test unchanged until fixed; baseline and candidate repetition logs retained privately.

Covered by the hosted `MADDesignerUnitTests` bundle (96 tests across
`MADDesignerUnitTests.m`, `MADAppLogicTests.m`,
`MADAppOperationConditionTests.m`, `MADOperationValidateSQLTests.m`, and
`MADStatusLabelRefreshTests.m`). The bundle
is hosted by `MAD Designer.app` (TEST_HOST/BUNDLE_LOADER), so it reaches the app's
own source through the running executable; the app's classes are declared locally
in the test files rather than imported, because `MADDesigner/Source` is not on the
bundle's header search path.

- The compiled model cannot be migrated by Core Data's inference (clashing renaming identifiers)
- A fast drag left a static label clipped out of its section (the dragged view kept the designer's frame)

### BUG-038 — UIKit ordinary refresh misidentified its own pending generation map and refused publication
- **Component:** UIKit document publication / shared portable document execution
- **Status:** Confirmed (reproduced red on base `dad077ca5679e20b7bab625152a6b95eb394a21a`; fixed on PR branch `feat/ios-ux3-ordinary-report`, pending review and merge)
- **Where:** `MAD/Source/MADDocument.m`, `MAD/Source/MADHeadlessDocument.m`, `MAD/Source/MADDocumentExecution.{h,m}`, `MAD/Source/MADPublicationReceipt.{h,m}` (`MADPublicationCacheHasRetainedModernGenerationIgnoring`, `MADReceiptOwnPendingMapNames`), `MAD/Source/MADPublication.m`.
- **Reproducer:** On base, an app-created ordinary SQLite report opened and refreshed inside the hosted UIKit test process (`MADOrdinaryReportTests testFirstOrdinaryRefreshPublishesVerifiedGeneration`) failed on its first refresh with `E_GENERATION` code 17 ("This cache belongs to a modern publication receipt; this document type cannot update it. Refresh it with the headless engine."). The commit writes the staged `<UUID>.mdcache` into the cache directory before the retained-modern scan; the scan excludes only the stable `<hash>.mdcache`, and UIKit lacked receipt read/install support, so the transaction's own pending map looked foreign. The private customer log reproduced the same code/message at the refresh step; the report container was v1.0 ordinary with store revision 2 and no cache members in the `.mad` archive.
- **Evidence/Now:** `MADDocumentExecution` now owns table, staging, atomic commit, receipt write/read, pinning, verification and cleanup for both UIKit and headless adapters. The commit computes the exact canonical leaf names of its own pending/node maps and passes only those to `MADPublicationCacheHasRetainedModernGenerationIgnoring`; any other UUID/foreign/corrupt map still counts. UIKit implements the receipt selectors through the execution, reads only receipt-verified generations, stages dirty/unsaved refreshes in an owned private session cache, restamps the definition digest on same-path save, rebinds identity on Save As, refuses external replacement and save-during-refresh conflicts, and verifies before print/export. Red/green hosted logs are in the private UX.3 evidence run.
- **Impact:** Every first ordinary refresh in the UIKit app was refused after staging; users could not materialize a new report result, and the exposed error directed them to the headless engine.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commits `b791f424c`, `5b5d0a20e`, `3dfac0b3a`, `099bbb856`, `8177ecc2f`, `dabecfdc8`, plus final verification follow-up), pending review/merge. Keep `BUG-038` open until the target revision supports the fix; supersession/manifest/progress hardening is recorded in `BUG-041`, `BUG-042`, `BUG-039` and `BUG-046`.
- **Test:** `MADOrdinaryReportTests` (first refresh, offline reopen, same-path save restamp, dirty session refresh, Save As, external replacement, missing/corrupt/legacy caches, save during refresh/Save As refusal, cancellation, layout vs query edit, second document isolation, fresh-process fixture); `MADStatusLabelRefreshTests` (first-use/export refusal, progress/stale callbacks); `MADPublicationIntegrityTests testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount` plus Linux/Windows ports; private live three-process UIKit workflow.

### BUG-039 — Row refresh progress could drop or duplicate the final count and mixed documents' notifications
- **Component:** MAD Designer (UIKit) refresh progress / shared numeric progress delivery
- **Status:** Confirmed (source comparison and deterministic tests; fixed on PR branch `feat/ios-ux3-ordinary-report`, pending review and merge)
- **Where:** `MADDesigner/Source/MADOperationRefreshReload.m` (at reference `617f6a979d402862ed17b8ad892b756e2f57ebf5` and current), `MADDesigner/Source/MADRefreshOperationReload.m`, `MADDesigner/Source/MADViewerController.m`, `MADFoundation/Source/MADProgressTracker.{h,m}`.
- **Evidence:** Comparing `617f6a979` with its parent shows the replacement scheduled a main-queue block per row notification, reset the pending flag before UI delivery, and detached the controller on completion, so a burst could drop/duplicate the final count and plateau the label; the row observer in `MADOperationRefreshReload` registered without filtering to the document's database, so another document's refresh shared the process-wide notification and could contaminate the count. The original private log did not contain a directly observed 98,000-row plateau, so the plateau's exact historical value is not claimed; the delivery/race defects are confirmed by code walk and deterministic stalled-UI/burst/final-partial tests. UX.3 adds `MADProgressTracker` (single pending delivery, newest value, ~30 Hz floor, immediate once-only terminal, cancellation and handler release), filters row notifications by `MADDatabase` identity, guards Viewer callbacks by current operation identity, and cancels on leave/document change. A live workflow phase against the disposable MySQL lab shows bounded row deliveries and final result counts matching materialized rows. The corrective pass serializes terminal row finalization (completion vs finishing operation vs cancellation), removes the duplicate MADQL terminal call, rejects nil/foreign database notifications, and lets the Viewer retain a just-finished operation's queued terminal callback until a newer operation takes ownership (`BUG-046`).
- **Impact:** The status label could stop updating or show a stale/final-inconsistent row count during large refreshes, and a second open document's row notifications could feed the wrong progress display.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commits `b791f424c`, `5b5d0a20e`, `3dfac0b3a`, `099bbb856`, `dabecfdc8`, `361b85650`), pending review/merge; keep open until merged. Residual lifecycle corrections and their tests are cross-linked in `BUG-046`, `BUG-047`, `BUG-048` and `BUG-049`.
- **Test:** `MADStatusLabelRefreshTests testProgressTrackerCoalescesBurstWithStalledUI`, `testProgressTrackerTerminalValueIsImmediateAndOnce`, `testProgressTrackerCancelDropsPendingAndIgnoresLaterUpdates`, `testProgressTrackerRateLimitsSustainedBurstAndKeepsSpacing`, `testOperationRefreshReloadFiltersOtherDatabaseRowsAndDeliversLatestOnce`, `testOperationRefreshReloadConcurrentFinalizationDeliversTerminalOnce`, `testOperationRefreshReloadNilDatabaseNotificationsAreIgnored`, `testViewerIgnoresCallbacksFromAnUnrelatedOperation`, `testViewerTerminalProgressSurvivesCompletionAndRejectsDelayedCallbacks`, existing formatting-coalescing tests; private live phase A/C progress runs.

### BUG-046 — Refresh terminal progress could be overwritten, lost after completion, or fed by nil/foreign databases
- **Component:** MAD Designer (UIKit) refresh progress terminalization / Viewer operation ownership
- **Status:** Confirmed (source inspection and deterministic concurrency/lifecycle tests; fixed on PR branch `feat/ios-ux3-ordinary-report`, pending review and merge)
- **Where:** `MADDesigner/Source/MADOperationRefreshReload.m` (`reportDocumentDidReadRows:`, `claimRowProgressFinalization`, `finishRowProgressWithValue:success:`, `cancel`/`dealloc`), `MADDesigner/Source/MADViewerController.m` (`isCurrentOperation:`, `operationDidFinish`, `refresh.completionBlock`, `cancelActiveRefresh`).
- **Evidence:** In the corrective branch, completion and cancellation could race to finalize the row tracker with different values (and the MADQL refresh block also finalized separately), so a late success could overwrite cancellation or deliver a duplicate terminal count; the notification observer accepted a nil `ownDatabase`/nil notification source by equality (nil == nil) and could consume unrelated notifications; and the Viewer cleared the active operation before queued main-queue terminal callbacks ran, causing the final count/page update to be rejected and dropped. The pass guards terminalization with a lock and once-only claim, cancels the tracker on cancel/dealloc, removes the duplicate terminal call, requires a non-nil own database matching the source, and tracks a just-finished refresh/reload until a newer operation starts so queued terminal callbacks are delivered once while unrelated/delayed callbacks remain ignored. Tests verify concurrent finalization delivers the terminal value once, nil database notifications are ignored, and terminal progress survives completion while delayed callbacks from a replaced operation are rejected. The final acceptance pass adds actual-main-mutation ownership checks, cancellation/document/dismissal invalidation and single-family terminal grace (`BUG-047`, `BUG-048`), and corrects `completedSuccessfully`/reload/cancellation error outcomes (`BUG-049`).
- **Impact:** Users could see a missing final count, a cancelled refresh show a successful terminal count, or one document's refresh progress appear in another document's Viewer.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commits `dabecfdc8`, `361b85650`), pending review/merge. Keep open until merged; cross-links `BUG-039`, `BUG-047`, `BUG-048`, `BUG-049`, `DESIGN-010`.
- **Test:** `MADStatusLabelRefreshTests testOperationRefreshReloadNilDatabaseNotificationsAreIgnored`, `testOperationRefreshReloadConcurrentFinalizationDeliversTerminalOnce`, `testOperationRefreshReloadFiltersOtherDatabaseRowsAndDeliversLatestOnce`, `testViewerTerminalProgressSurvivesCompletionAndRejectsDelayedCallbacks`, `testViewerIgnoresCallbacksFromAnUnrelatedOperation`.

### BUG-047 — Queued Viewer refresh/reload callbacks mutated UI after ownership changed, cancellation, document replacement or dismissal
- **Component:** MAD Designer (UIKit) Viewer operation ownership / queued UI delivery
- **Status:** Confirmed (deterministic red tests on base `40651b3b0`; fixed on PR branch `feat/ios-ux3-ordinary-report` commit `361b85650`, pending review and merge)
- **Where:** `MADDesigner/Source/MADViewerController.m` (`isCurrentOperation:`, `isCurrentDeliveryOperation:`, `operationDidFinish:errors:`, `operation:setDisplayActive:`, `operation:finishReload:`, `finishReload:`, `refresh:` completion block, progress and operation-start callbacks, `cancelActiveRefresh`, `setDocument:`, `willMoveToParentViewController:`, render-failure alert), `MADDesigner/Source/MADRefreshOperationReload.m` (`execute` updateRecordsRead and post-format blocks), `MADDesigner/Source/MADViewerController_Private.h`.
- **Reproducer:** New deterministic interleaving tests were run against base `40651b3b0` in an isolated worktree: 8 of 9 failed (25 assertions plus one unexpected `No documents found` exception); the success-path `completedSuccessfully` test passed. Cases: (A) refresh A finishes on a background thread while main-queue delivery is delayed and refresh B takes ownership first, yet A's queued finish/display-active callback sets slider pages to 0, clears B's `refreshing` state and shows A's error; (B) A queues an error, the Viewer replaces its document, and A's error reaches the replacement's label; (C) A is cancelled/superseded while formatting with queued progress/page updates that still reach the label and modify counts; (E) the Viewer is dismissed/removed or its document replaced before a queued completion, yet superseded `finishReload:` installs a page controller/print renderer and throws `No documents found`. Validation happened before async main dispatch or inside helper methods without re-checking at the actual UI mutation.
- **Evidence/Now:** Ownership state is main-thread confined and revalidated immediately before each actual UI mutation; progress/control/page-install deliveries also reject cancelled operations and their groups. `finishReload:` is main-only after ownership and document-identity validation; cancellation, document replacement and `willMoveToParentViewController:nil` clear ownership and terminal grace. Valid terminal delivery with no newer owner is preserved. Regression tests: `testQueuedFinishAndDisplayActiveRejectedAfterNewOwnership`, `testQueuedRefreshErrorRejectedAfterOwnershipOrDocumentChange`, `testQueuedProgressRejectedAfterCancellationOrSupersession`, `testQueuedFinishReloadRejectedAfterOwnershipChangeOrDismissal`, plus `testTerminalGraceRejectedAcrossOperationFamilies` (`BUG-048`) and live phase A/C assertions.
- **Impact:** Superseded or cancelled operations could replace the page count, overwrite status/error text, clear a replacement's refreshing state, install an obsolete page controller or display an obsolete error; users could see the wrong page, error or control state and active replacement work could appear inactive.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `361b85650`), pending review/merge; keep open until merged. Cross-links `BUG-039`, `BUG-046`, `BUG-048`, `BUG-049`, `DESIGN-010`.
- **Test:** `MADStatusLabelRefreshTests testQueuedFinishAndDisplayActiveRejectedAfterNewOwnership`, `testQueuedRefreshErrorRejectedAfterOwnershipOrDocumentChange`, `testQueuedProgressRejectedAfterCancellationOrSupersession`, `testQueuedFinishReloadRejectedAfterOwnershipChangeOrDismissal`, `testViewerTerminalProgressSurvivesCompletionAndRejectsDelayedCallbacks`; private live phases A/B/C and visible-page interactive benchmark.

### BUG-048 — Terminal grace crossed operation families and let finished work overwrite a new owner
- **Component:** MAD Designer (UIKit) Viewer operation ownership / terminal grace
- **Status:** Confirmed (deterministic red test on base `40651b3b0`; fixed on PR branch `feat/ios-ux3-ordinary-report` commit `361b85650`, pending review and merge)
- **Where:** `MADDesigner/Source/MADViewerController.m` (`isCurrentOperation:`, `isCurrentDeliveryOperation:`, `operationDidFinish:errors:`, `refresh:`), `MADDesigner/Source/MADViewerController_Private.h`.
- **Evidence:** Base accepted a just-finished operation's queued terminal callbacks based only on its own family's last-finished slot, without checking whether the other family had taken ownership. In `testTerminalGraceRejectedAcrossOperationFamilies`, a completed refresh's queued progress and page update landed after a standalone reload became active (slider pages 44 instead of 9; label history 5 instead of 3), and symmetrically a completed standalone reload's progress/formatting callbacks landed after a refresh became active. The Viewer now allows only one owning family at a time: new ownership clears both last-finished slots, finishing a refresh clears last-finished reload and vice versa, and cross-family deliveries are rejected while preserving the valid just-finished terminal delivery when no newer owner exists.
- **Impact:** Terminal progress/page updates from a completed refresh could overwrite the page count, status and formatting progress of a newer reload (and vice versa), presenting stale status for the active operation.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `361b85650`), pending review/merge; keep open until merged. Cross-links `BUG-046`, `BUG-047`, `BUG-039`, `DESIGN-010`.
- **Test:** `MADStatusLabelRefreshTests testTerminalGraceRejectedAcrossOperationFamilies`.

### BUG-049 — `completedSuccessfully` reported success for failed/cancelled refreshes and reload errors were swallowed
- **Component:** MAD Designer (UIKit) refresh/reload operation outcome propagation
- **Status:** Confirmed (deterministic red tests on base `40651b3b0`; fixed on PR branch `feat/ios-ux3-ordinary-report` commit `361b85650`, pending review and merge)
- **Where:** `MADDesigner/Source/MADOperationRefreshReload.{h,m}` (ordinary `finishRowProgressWithValue:success:`/finishing block, MADQL finishing block, `MADRefreshReloadCancelledError()`).
- **Evidence:** On base, the ordinary finishing block set `completedSuccessfully = YES` before checking refresh errors and never replaced it on cancellation or reload failure; reload errors were only logged, so the operation finished with no error (`errors.count == 0`) and success YES. The MADQL path reported error only for refresh errors, not cancellation, and left `completedSuccessfully` YES until failure. Baseline red tests: `testCompletedSuccessfullyIsNoOnRefreshError`, `testCompletedSuccessfullyIsNoOnCancellation`, `testCompletedSuccessfullyIsNoOnReloadError`; the success-path test passed. The header now documents that YES means an error-free, non-cancelled completion. The finishing paths set NO first, then propagate refresh errors, reload errors, then a localized `MADOperationRefreshErrorCancelled` cancellation error, and set YES only on success. No production consumer of `completedSuccessfully` exists outside tests in this repository.
- **Impact:** Callers could treat a failed or cancelled refresh as successful, a reload failure disappeared without an error, and cancellation could finish without a cancellation error; UI/test outcome reporting was unreliable.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `361b85650`), pending review/merge; keep open until merged. Cross-links `BUG-039`, `BUG-046`, `BUG-047`, `DESIGN-010`.
- **Test:** `MADStatusLabelRefreshTests testCompletedSuccessfullyIsYesOnlyAfterSuccessfulRefresh`, `testCompletedSuccessfullyIsNoOnRefreshError`, `testCompletedSuccessfullyIsNoOnCancellation`, `testCompletedSuccessfullyIsNoOnReloadError`; private live phase A/C assertions.

### BUG-050 — Rapid scrub replaced a zoomed page with a default-scale page
- **Component:** MAD Designer (UIKit) Viewer page zoom across scrubbed page replacement
- **Status:** Confirmed (deterministic simulator scenario failed before the fix and passes after; fixed on PR branch `feat/ios-ux3-ordinary-report` commit `361b85650`, pending review and merge)
- **Where:** `MADDesigner/Source/MADViewerController.m` (`-moveToPageAtIndex:`), `MADDesigner/Source/MADDocumentPageController.m` (`-viewDidLoad`).
- **Reproducer:** The `scrubAfterZoom` scenario in `testLiveEmployeesInteractiveNavigationBaselineAndCorrected` sets 2× zoom on the visible page and scrubs 60 frames/moves; before the fix the final page reported `initialZoomScale = 2`, `finalZoomScale = 1`, `zoomPreserved = false` (private logs `visible-interactive-1.log`, `visible-interactive-2.log`). Rapid scrubbing replaces the page controller before its scroll view is loaded/laid out, so reading `documentScroller.zoomScale`/`contentOffset` yields default values and carries them to the replacement.
- **Evidence/Now:** `-moveToPageAtIndex:` carries the visible scroller's zoom/offset when loaded/windowed, otherwise falls back to the previous controller's `pageViewAttributes` initial zoom/offset; `MADDocumentPageController -viewDidLoad` seeds a non-default initial zoom before first layout. Two final passing runs both report `initialZoomScale = finalZoomScale = 2.0` and `zoomPreserved = true` at final index 5950 after 57 moves.
- **Impact:** A user who zoomed in and then scrubbed quickly could land on the right page at default 1× zoom instead of keeping the chosen scale.
- **Next decision / missing proof:** Fix is on PR branch `feat/ios-ux3-ordinary-report` (commit `361b85650`), pending review/merge; keep open until merged. Cross-links `DESIGN-010`, design record §7/§10.2. Physical-device zoom/gesture smoothness remains unverified.
- **Test:** `MADStatusLabelRefreshTests testLiveEmployeesInteractiveNavigationBaselineAndCorrected` scenario `scrubAfterZoom` (private large fixture; two passing runs).

### BUG-011 — iOS aggregate editor discards a formula-linked aggregate input when opened for editing
- **Component:** MAD Designer (iOS) aggregate editor / formula-aggregate relationship preservation
- **Status:** Confirmed (source-level reproducer; not runtime-executed in this research record)
- **Where:** `MADDesigner/Source/MADDesignerViewController+CollectionView.m` (`-editDocumentObjectAggregateWithID:objectID:`), `MADDesigner/Source/MTDocumentObjectNewAggregateViewController.m` (`-setAggregateObjectToEdit:`, `-viewWillAppear:`, `-updateDisplay`), `MADDesigner/Source/MADDesignerViewController+ElementSaving.m` (`-didUpdateggregateFunctionWithType:inputType:inputObject:groupType:groupNumber:`, `-saveAggregateLabel:`), and `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.m` (`-updateAggregateFunctionWithFunctionType:...`).
- **Evidence:** The iOS aggregate editor has one input row and the `MADSegueAggregateFunctionField` segue to `MADQueryChooseFieldController`; there is no input-type cell, formula chooser or display of `aggregateFunction`. `-setAggregateObjectToEdit:` reads only `aggregateDocumentObject.aggregateField.identifier`, so a formula-linked aggregate (`aggregateField == nil`, `aggregateFunction != nil`) opens with `fieldObjectID == 0`. The edit path sets `aggregateDelegate` to the designer, then `-viewWillAppear:` calls `-updateDisplay`, which invokes `didUpdateggregateFunctionWithType:inputType:MTAggregateFunctionInputTypeField inputObject:0`. That delegate marks `inputType` `__unused`, calls `updateAggregateFunctionWithFunctionType:inputType:MTAggregateFunctionInputTypeField ... aggregateObjectID:0` (the helper sets both `aggregateField = nil` and `aggregateFunction = nil` because the lookup for ID 0 returns no row, and calls `[storeContext save:&saveError]`), then calls `[document updateChangeCount:UIDocumentChangeDone]`. The edit popover replaces Save with Done (`actionCancel:`), and `updateDisplay` disables the right button because `fieldObjectID == 0`. `-saveAggregateLabel:` also hardcodes `MTAggregateFunctionInputTypeField` for both creation and edit. The `MADViewTagFieldOrFormulaSelector` / "Formula Selector" branch in `MADDesignerElementPickerViewController.m` is unreachable leftover code: the controller is a `UICollectionViewController`, its `tableView:` methods are not in its declared protocols, no storyboard scene uses tag 2029, `aggregateViewController` is never assigned, and `prepareForSegue:` only forwards `document`.
- **Reproducer (source-level):** Open a document containing an aggregate whose `aggregateFunction` is a formula and whose `aggregateField` is nil; trigger the cell edit path (`MADPrintPageElementTypeAggregate`). Before any user action, `viewWillAppear:` → `updateDisplay` → delegate → helper clears both input relationships and saves the context. No runtime execution was performed for this record.
- **Impact:** Formula-input aggregates cannot be authored or inspected on iOS, and merely opening an existing formula-linked aggregate silently destroys its stored relationship, leaving the aggregate with neither field nor formula input for later rendering. The dormant selector code and localization string can falsely suggest the UI supports formula input.
- **Next decision / missing proof:** Decide whether iOS supports formula aggregate input; if supported, add an input-type/formula chooser, read and preserve `aggregateFunction` in the edit state, remove the side-effecting update from `viewWillAppear:`/`updateDisplay`, honor `inputType` in the delegate/save path, and add an open/edit/save regression test; if unsupported, make the editor preserve or refuse without mutation. Related existing helper lookup defect in this file and `DESIGN-004`.

### The value picker offers `NULL` as a value, and it is not SQL NULL
- **Status:** Still open
- **Where:** `MADDesigner/Source/MADQueryValueFromFieldController.m:269-270`
  (`-pickerView:titleForRow:forComponent:`) and `:283-284`
  (`-pickerView:didSelectRow:inComponent:`)
- **Behavior:** when the sampled row's value object is nil, the picker labels the row
  `@"NULL"`. `-didSelectRow:` then copies that label straight into the text field, and
  the field's contents are what becomes the predicate's right-hand value. From there
  `MADQueryPredicate` quotes a non-numeric value — so the SQL reads `= 'NULL'`, a text
  literal matching only those four characters — and emits a numeric one bare, `= NULL`,
  which is SQL NULL and matches no row at all. Neither is `IS NULL`, which is what the
  label implies to the user.
- **Why it is not a one-line fix:** there is no `IS NULL` in the operator set, so the
  "no value" case has nowhere correct to go. Doing it properly means the comparison
  symbol enum, `MADQueryPredicate` and the predicate-entry UI together, and it is a
  product decision — what should a blank value mean — not a defect to patch.
- **The branch is also aimed at the wrong thing:** it tests `resultObject == nil`, but a
  dictionary read out of the data table cannot hold nil for a value; it holds `NSNull`.
  An actual NULL therefore falls past this branch to the final `else` and displays as
  an empty row, so the label is not reached for the case it is written for.
- **Not fixed:** audited for ROADMAP Track 1.5 and left alone. The string here stands
  in for a NULL, which is what that item is about, but it is a picker's display text
  that the selection handler copies into a value field — changing it changes what the
  user sees and what gets typed, and nothing covers either today.

### `+[MADDateFromTimeFormatter timeIntervalForResolution:]` returns 0.1 seconds for a millisecond
- **Status:** Investigated — left as is
- **Where:** `MADDesigner/Source/NSDate+Extras.m:250`
- **Behavior:** The `MTDateResolutionMillisecond` case returns `0.1`. A millisecond
  is a thousandth of a second (`0.001`), so the value is 100x too large. The caller
  at `MADViewerController.m:870` hands this straight to
  `+[NSTimer scheduledTimerWithTimeInterval:]`, so a viewer refresh armed at
  "millisecond" resolution runs at 10 Hz rather than 1000 Hz.
- **Investigated (2026-10-01): left as is.** The caller is a one-shot timer whose
  handler re-arms itself (`-updateTimeSinceLastRefresh:`), so 0.1 s throttles the
  status label's re-render to ten times a second. "Correcting" the value to 0.001
  would re-arm it a thousand times a second, each pass rebuilding a spelled-out
  elapsed-time string. The constant is a UI refresh throttle that reads as a
  resolution; the name is what is wrong here, not the value.

### `+[MADDateFromTimeFormatter timeIntervalForResolution:]` has no case for year, month, or week
- **Status:** Investigated — left as is
- **Where:** `MADDesigner/Source/NSDate+Extras.m:253`
- **Behavior:** The switch covers only Day, Hour, Minute, Second, and Millisecond.
  Year, Month, and Week fall through to `default:` and return `86400.0` -- one day
  -- so a caller asking for year resolution gets a timer that fires daily.
  `-stringWithTimeIntervalSinceDate:` *does* report `MTDateResolutionYear`,
  `MTDateResolutionMonth`, and `MTDateResolutionWeek`, so the two halves of the
  class disagree about which resolutions exist.
- **Investigated (2026-10-01): left as is.** A month is not a fixed number of
  seconds, so the only resolutions this method could honestly answer for are the
  two it has no sensible constant for anyway; the daily fallthrough is what the
  viewer actually wants here, since the label it drives only ever spells out
  "a day ago" and coarser. The tests pin the fallthrough so a later reader does
  not "correct" it to 2629746 or 604800 by guesswork.

### `MADFeature -initWithDictionary:` yields type 0 for a missing "type" key
- **Status:** Partly fixed
- **Where:** `MADDesigner/Source/MADFeature.m:59`
- **Behavior:** Every key is read by subscripting and cast to `NSNumber` --
  `((NSNumber *)dictionary[@"type"]).shortValue`. A missing or non-numeric entry
  reads as `nil`, and messaging `nil` yields 0. Zero is not one of the two declared
  `MADFeatureType` values (`NonConsumable` = 1, `Subscription` = 2), so a plist typo
  produces a feature that is neither rather than an error. The method is deprecated
  in favour of the designated initialiser, so this may be moot in practice.
- **Now:** the numeric entries are shape-checked with `isKindOfClass:` before
  `-shortValue` is sent, so a wrong-shaped value ("type" as a string) reads as 0
  rather than crashing. The zero-type behaviour itself is left alone, per the
  "deprecated in favour of the designated initialiser" note above; it is now
  documented in a comment at the site.
- **Test:** `testFeatureFromDictionaryWithWrongShapedValuesDoesNotCrash`, plus the
  existing `testFeatureFromIncompleteDictionaryYieldsZeroedType`, which pins the
  zero type as intentional.

### The receipt check uses the deprecated SHA-1 verify API, and leaks its key on failure
- **Status:** Open -- found by the warning sweep; fix in review on `fix/receipt-check`.
- **What:** `MADDesigner/Source/MADVerificationController.m` validates the App Store
  receipt with `SecTrustCopyPublicKey` (`:482`, deprecated in iOS 14) and
  `SecKeyRawVerify` with `kSecPaddingPKCS1SHA1` (`:484`, deprecated in iOS 15), over a
  SHA-1 digest of the receipt (`CC_SHA1_*`, `:475-480`).  Separately, the analyzer's
  `osx.cocoa.RetainCount` check reports that `receipt_signing_key` (`:482`) leaks on the
  failure path: the `__Require` macros jump straight to `outLabel`, and the `CFRelease`
  at `:489` is only reached when verification succeeds.
- **Fix (2026-11-28):** `receipt_signing_key` is declared NULL at the top, assigned from
  `SecTrustCopyKey(trust)` (the modern replacement for `SecTrustCopyPublicKey`), and
  released once at `outLabel`, so every `__Require` failure path releases it.  The
  SHA-1 verification itself is unchanged: the receipt signature is over
  SHA-1(version|purchaseInfo), and switching to SHA-256 would reject the receipts
  Apple signs.
- **Verification:** `xcodebuild build` and `xcodebuild analyze` on the app scheme
  succeed; the `osx.cocoa.RetainCount` finding is gone.  No automated test: the
  check needs a real App Store receipt.
- **Where:** `MADDesigner/Source/MADVerificationController.m:378-510`.
- **Reproduction:** `xcodebuild analyze` no longer reports the leak; the
  `SecKeyRawVerify`/`kSecPaddingPKCS1SHA1` deprecation remains until the receipt
  format changes.

### `MADToolboxStyleViewController -updateDisplay` miscounts distinct box-model and font-size values across a multi-selection
- **Status:** Confirmed (found during the macOS Report Designer audit)
- **Where:** `MADDesigner/Source/MADToolboxStyleViewController.m:460-614`
- **Behavior:** Before looping over `self.userSelectedObjectIDs`, `borderHolder`,
  `marginHolder`, `paddingHolder`, and `sizeHolder` are zero-initialised (`{0, 0, 0, 0}`
  and `0.0`), and each counter (`numberOfBorderTop`, `numberOfMarginLeft`,
  `numberOfPaddingTop`, `numberOfFontSize`, etc.) only increments when
  `documentObject.<prop> != holder.<prop>`.  Consequences:
  1. When a single element (or multiple elements) has a property equal to `0` (e.g.
     `border.width.top == 0`, the default for new elements), `documentObject.border.width.top != borderHolder.top`
     is `NO`, so `numberOfBorderTop` stays `0` rather than `1`.
  2. When the first selected element has a non-zero value (e.g. `2.0`, incrementing the
     counter to `1` and setting `holder = 2.0`), a second selected element with `0.0`
     increments the counter to `2` and sets `holder = 0.0`, and a third selected element
     with `2.0` increments the counter to `3` even though only two distinct values exist;
     conversely, if the first element has `0.0` and the second has `2.0`, the counter is
     `1` instead of `2` (failing to detect the mixed selection).
- **Why it matters:** Multi-element selection in the iOS style inspector misreports
  whether selected elements share a uniform border, margin, or padding value whenever
  any selected element has `0` for that edge.


### BUG-032 — Group sort labels were misspelled and iOS displayed zero-based group numbers as human numbers
- **Component:** MAD group display strings / UIKit aggregate pickers
- **Status:** Confirmed (fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `MAD/Source/rptq/RptqQueryGroup+Extras.m` (`-sortDisplayNice`), `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.{h,m}` (`+displayGroupNumberForStoredLevel:`), `MADDesigner/Source/MTGroupByViewController.m`, `MADDesigner/Source/MTDocumentObjectNewAggregateViewController.m`, `MADDesigner/Source/MADDesignerElementPickerViewController.m`.
- **Reproducer:** UX.1's Groupings popover showed `1. Invoice.BillingCountry (accending)` and the query popover showed the misspelled sort labels `accending`/`decending`. UIKit group-by and aggregate pickers formatted the stored zero-based group level directly as the human number, displaying `Group 0` for the first group while Mac/CLI/aggregate format text used one-based numbering.
- **Evidence/Now:** `-sortDisplayNice` returns `ascending`/`descending`; `+displayGroupNumberForStoredLevel:` maps valid non-negative levels to `level + 1` and leaves invalid negative levels unchanged; the UIKit list and aggregate controllers use it only when displaying, while still storing the raw level. Mac scope conversion and band-owned resolution are covered by `BUG-023`. Existing enum names and stored values are unchanged.
- **Impact:** Misspelled sort labels misled users and iOS showed `Group 0` for the first group, conflicting with human numbering.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (primary commit `06eb8469b929d6a0fe0a58344f0754cd4688af5d`), pending review/merge.
- **Test:** `MADSmokeGroupAggregateSuite` conversion/negative and sort-display assertions; `MADDesignerUnitTests` 120/0; Linux full build; Windows engine build.
- **Commit:** `06eb8469b929d6a0fe0a58344f0754cd4688af5d`

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The barcode delegate's query-field accessors disagree with their declarations
- AppDelegate's retry blocks capture themselves
- An assertion formats an integer with %@
- `MADToolboxFormatViewController` multi-selection decimal-count check never evaluated to `YES`
- MADToolboxStyleViewController passes an uninitialized value to a setter
- The app passes possibly-nil values to non-null parameters
- `MADFontSelectorViewController -setFamilyName:` calls itself recursively
- The Refresh / Formatting / Page status label in the Viewer toolbar was unreadable on Liquid Glass
- `MADTabBarController` recreated all three tab view controllers on every `-viewWillAppear:`
- `MADDesignerViewController`: editing a dynamic label's field looked up the label by the field ID and anchored the popover at `CGRectZero`
- `MADDesignerViewController -sectionForLabelTag:` and `-documentSectionViewWithIdentifier:` looked up the wrong section
- `MADViewerController -showPrintDialog` inverted queue priority and `MADOperationLoadPrintPageRender -main` read an uninitialized `MADocument *` pointer
- Unselected tab bar icons forced `UIImageRenderingModeAlwaysOriginal` on white PNG strokes, making them invisible in Light Mode and over white surfaces on Liquid Glass
- `MADNavigationControllerViewer` and `MADNavigationControllerQueryBuilder` bottom toolbars overlapped the floating `UITabBar` on iOS 26 and squished `MADLabelStatus`
- `MAD Viewer` launched to a black screen with a missing `UIScene` lifecycle manifest, uncompiled app sources, and unbundled storyboards and sample assets
- `MADNavigationController +documentNavigationControllerWithType:document:` threw `NSInternalInconsistencyException` for `MADNavigationControllerTypeViewer` in `MAD Viewer`
- `MADViewerController` set its Refresh button, Done button, and refresh activity indicator on the hidden `self.tabBarController.navigationItem` instead of `self.navigationItem`
- `MADOperationInstallSampleDocument` checked `fileExistsAtPath:` before appending the `.mad` file extension, overwriting existing sample documents
- `MADExplorerController -documentManagerDidChangeContent:removes:updates:completion:` called `performBatchUpdates:` on an unmounted `UICollectionView` (`window == nil`), crashing with `NSInternalInconsistencyException`

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The refresh path reads the shared store context from operation-queue threads
- The page-count updates never fire because the formatter instance is unstable
- The open-time reload operation hides the refresh activity indicator
- The "Formatting page N." status message was set but never shown
- `MADOperationRefresh` reports the connection error in place of the execution error
- `MTTableController` read a stale page count after a failed fetch
- `MADPageViewAttributes` decodes a missing cache date as 2001-01-01
- `MADPageViewAttributes` narrows `zoomScaleInital` and `contentScaleFactor` to float
- `NSData (AES256)` encrypts with a NULL IV, so ciphertext is deterministic
- `NSData (AES256)` silently falls back to an all-zero key when the key is over 32 bytes
- `NSData (Base64) +dataFromBase64String:` writes past its output buffer
- `+[NSDateFormatter RFC_3339]` rejects RFC 3339 timestamps with a numeric offset
- `MADOperationConditionPolarQuestionAffirmative` discards the answer it was given
- `MADOperationConditionSuccess` asserts instead of failing when no dependency matches
- `MADOperationConditionDisplayedAlertConfirm` returns nil when nothing can answer
- The document status signalling is inert at both ends
- Saves run unconditionally now, and each rewrites the whole store
- The explorer lists no documents, and the Query tab lists no tables
- Query group, link, and predicate lists load every row in the store
- The choose-field list used to fetch a single field; it now fetches all of them

## Mac (AppKit application)

### BUG-012 — macOS designer cannot represent formula aggregate input and Duplicate rebinds it to the first query field
- **Component:** macOS designer aggregate inspector, canvas label and duplication
- **Status:** Confirmed (source-level reproducer; not runtime-executed in this research record)
- **Where:** `Mac/Source/MADMacDesignerViewController.m` (`-rebuildQueryFieldAndScopePopups`, `-syncInspectorFromSelection`, `-queryFieldChanged:`, `-addAggregateWithFunction:queryField:inSection:atPoint:`, `-addAggregateAction:`, `-cloneElement:intoSection:atPoint:`), `Mac/Source/MADMacDesignerCanvasView.m` (`-displayTitleForElement:`), and `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.m` (`-designerRepresentationText`).
- **Evidence:** Mac UI code never reads `aggregateFunction`; its only references assign `nil` (`-queryFieldChanged:` and `-addAggregateWithFunction:...`). There is no input-type control or formula list. The field popup contains only "(Unbound)" (tag 0) and query fields. For a formula-linked aggregate (`aggregateField == nil`, `aggregateFunction != nil`), the inspector selects "(Unbound)" with no formula indication, and `-designerRepresentationText` formats the nil `aggregateField` into a `Sum((null))`-style canvas title. `-queryFieldChanged:` assigns `agg.aggregateField = chosen; agg.aggregateFunction = nil`, so choosing a field clears the formula relation (and "(Unbound)" clears both). Aggregate insertion (Insert menu, context menu, canvas drop) always calls `-addAggregateWithFunction:queryField:...`, which binds `queryField ?: [self allQueryFields].firstObject` and sets `aggregateFunction = nil`. `-cloneElement:intoSection:atPoint:` for an aggregate calls `addAggregateWithFunction:srcAgg.functionType queryField:srcAgg.aggregateField` and copies only group type/number; because a formula-linked source has nil `aggregateField`, the duplicate is bound to the first query field and the formula relationship is dropped.
- **Reproducer (source-level):** Select a formula-linked aggregate and invoke Duplicate; `cloneElement:` calls `addAggregateWithFunction:` with nil `queryField`, which selects the first query field as `aggregateField` and sets `aggregateFunction = nil`. Selecting the aggregate shows "(Unbound)" in the inspector and a `Sum((null))`-style title. No runtime execution was performed for this record.
- **Impact:** The macOS designer cannot author or inspect formula-input aggregates; duplicating a preserved formula aggregate silently changes it into a field aggregate over an arbitrary first query field, and any field selection clears the formula relation.
- **Next decision / missing proof:** Decide macOS UI policy for formula aggregate input; if unsupported, preserve and display the formula relation and refuse/disable field edits or duplicate safely without rebinding; if supported, add an input-type/formula picker, preserve the relationship on duplicate, and add UI tests. Related design: `DESIGN-004`.

### `MADDocumentTests` can time out opening a document on the macOS runner (recurred)

- **Status:** Open (recurred 2026-11-29, after the 2026-11-28 fix; 60-second wait
  since 2026-11-29, awaiting a hosted streak)
- **Where:** `MAD/MADTests/MADDocumentTests.m:545`
  (`-testOpenAndCloseMoveThroughTheUIDocumentStateMachine`).
- **Behavior:** the asynchronous wait for the "open" expectation expires on the hosted
  macOS runner, and the MAD suite fails with exit 65. The 2026-11-28 fix (commit
  `21909f839`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md)) closed and released the
  fixture writer before the reader opened the same URL, and passed twenty consecutive
  local runs. It did not eliminate the failure: the post-merge master run `46270899829`
  on 2026-11-29 failed the same test after 37.4 s (791 tests, one failure) with the
  same 20-second timeout, and the rerun passed. The runner was visibly loaded during
  the failure -- `testMainQueryUsesTheUpdatedDatabaseDialect` took 5.65 s against its
  usual 0.46 s, and the suite took 159.5 s. The stat/copyfile lines in the log are the
  normal first-save backup noise.
- **Why it matters:** it is an advisory macOS gate only (the required checks are Linux
  and DCO), but it makes a green master look red.
- **Now:** the open and close waits are 60 seconds (2026-11-29), and the test asserts
  the fixture file exists before opening it. The wait is a liveness check, not a
  latency one: the document opens in well under a second locally. The entry stays open
  until the longer wait survives a streak of hosted runs; a recurrence at 60 seconds
  would mean the completion handler never fires, not merely that the runner is slow.
  **Streak as of 2026-11-29:** two hosted runs of the 60-second build are green -- the
  fix's PR run `46272691946` and master run `46274287896` (791 tests each) -- and no
  run has failed at 60 seconds. That is not yet the ten-run streak this entry asks
  for, so it stays open.
- **Fix/decision:** if it recurs, keep the xcresult and determine whether UIDocument's
  file-coordination callback is lost under load; the next step is a non-coordinated
  read of a copy of the fixture, not a further timeout increase.
- **Test:** the `MAD` scheme's `MADDocumentTests`; the macOS verification workflow's
  "Run the MAD suite" step.

### A composed-refresh smoke step can fail with the previous step's error (recurred)

- **Status:** Open (diagnosed 2026-11-29; fix awaiting a hosted streak)
- **Where:** `Mac/Tests/MADMacSmokeTest.m:102` (`MADSmokeRefreshComposed`), reached from
  the authored-composition block at `:3075` (the source-filtered step, exit 212).
- **Behavior:** macOS verification run `46269662064` (2026-11-29, PR
  `ci/serialize-windows-tests`) failed at "Source-filtered composed refresh did not
  produce 3 rows: (null)". The binary was signed at 14:03:44.5 and exited at
  14:04:05.4, so no 30-second wait in the helper could have expired; the failure was
  immediate and the error was nil. That combination is only reachable through the
  helper's ordering: it took its verdict *before* draining the refresh queue and
  running the operation's main-queue completion, so a late failure from the preceding
  4-row step was still nil when that step passed and was published during the next
  step, which then saw an error, failed at once, and printed the error after the next
  refresh's success completion had cleared it. The archived entry below (the 2026-11-28
  drain fix) addressed the queue overlap; it did not address when the verdict is taken.
- **Why it matters:** it is the remaining flake in the macOS gate, and it can make the
  step that is actually correct look wrong while the step that failed looks green.
- **Now:** `MADSmokeRefreshComposed` registers for
  `MADMacDocumentDidRefreshNotification` before it starts the refresh, waits for that
  completion (30 s), drains the queue, and only then compares the row count and
  `lastRefreshError`, printing the rows, the error, and a drain failure as separate
  diagnostics. Ten consecutive serial local runs pass; the hosted streak is pending.
- **Fix/decision:** if it recurs, the diagnostic line names whether the wait, the
  drain, or the verdict failed, and the error text is the refresh's own. Do not
  lengthen the timeout.
- **Test:** `./Mac/build.sh --smoke-test`, the authored-composition block.


### BUG-023 — Mac group-band aggregates used one-based group scope and failed to render
- **Component:** macOS Designer aggregate scope / MAD report renderer / CLI serve authoring / UIKit group display
- **Status:** Confirmed (fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `Mac/Source/MADMacDesignerViewController.m` (`+aggregateScopeTagForGroupLevel:groupCount:`, `+aggregateGroupLevel:forScopeTag:groupCount:`, `-rebuildQueryFieldAndScopePopups`, `-syncInspectorFromSelection`, `-aggregateScopeChanged:`, `-addAggregateWithFunction:queryField:inSection:atPoint:`), `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.{h,m}` (`+displayGroupNumberForStoredLevel:`), `CLI/Source/MADCLIServe.m` (`MADCLIServeAddElement` aggregate branch), and `MADDesigner/Source/MTGroupByViewController.m`, `MADDesigner/Source/MTDocumentObjectNewAggregateViewController.m`, `MADDesigner/Source/MADDesignerElementPickerViewController.m`.
- **Reproducer:** In a fresh standard report on `Samples/Reports/chinook.sqlite3`, add `Invoice`, group by `Invoice.BillingCountry`, insert an Aggregate into the Group Footer (default SUM, scope Group #1), then refresh. UX.1 saw “Could not render the report.” with “The aggregate's group number is not present in the report.” because the Mac popup stored one-based tag 1 and insertion stored `groupNumber = 1`, while the renderer consumes zero-based group levels (`0 <= groupNumber < groupLevelKeys.count`). Moving the aggregate to Report Footer / Entire Report rendered 4 pages and 64 rows with `$942.32`.
- **Evidence:** Mac popup tags now reserve 0 for Entire Report and -1 for Each Page, with one-based group tags (`level + 1`) converted through the centralized class methods in both directions; inspector load maps stored level to `Group #n`. Aggregate insertion derives the owning group level from the selected band's `inGroup` position in the sorted groups (including inner footers in reverse band order) and rejects an unresolved band with an actionable sheet instead of assuming the first group. Duplicate/undo/redo and save/reopen preserve the stored zero-based level; unresolved stored levels show `Unavailable group level (%d)` with explanatory tooltip and are refused on scope change/renderer rather than silently remapped. `CLI/Source/MADCLIServe.m` resolves the owning band group before creating an aggregate and returns a usage error for an unresolved group band instead of falling back to level 0. UIKit displays one-based group numbers via the shared display helper while storing the original level. Invoice WHERE Total > 10 grouped by BillingCountry rendered 64 detail rows and all 24 country subtotals matching 94,232 exact cents independently computed with read-only SQLite; a nested ledger fixture with unequal inner/outer sums, repeated child names across parents and a page break verified actual rendered PDF currency subtotals and unchanged detail cardinality. Tests: `MADSmokeGroupAggregateSuite` (conversion round-trip/negative, inspector/save/reopen/duplicate/undo-redo, unresolved rejection, 24-country exact-cent subtotals, nested inner/outer sums across a page break) and full `./Mac/build.sh --smoke-test`.
- **Impact:** Default group totals — the main grouped detail-and-total task — failed to render with an internal diagnostic, forcing users to move totals to Entire Report and lose per-group totals.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (shared model/CLI/UIKit fix `06eb8469b929d6a0fe0a58344f0754cd4688af5d`, Mac Designer scope and inspector companion `276aacf4b5e885cc6ad98f88bab3a3df8961cd10`), pending review/merge. Existing valid zero-based documents are unchanged; no bulk renumbering of stored values was performed. Move to `BUGS_FIXED.md` once merged.
- **Now:** Centralized one-based/zero-based conversion at the Mac/inspector/CLI/UIKit boundaries; band-owned default group; unresolved levels refused with diagnostics; verified on the Invoice and nested-ledger fixtures.
- **Test:** `MADSmokeGroupAggregateSuite`; `CLI/Tests/run-grouped-rendering-tests.sh` (89/0 with the rebuilt candidate `mad`); `CLI/Tests/run-element-integrity-tests.py` (65 passed including unresolved group-band refusal with unchanged document state; correction `36c1fbcc3e96e841db07d332de2faa6893eb2faf`); full macOS smoke suite.
- **Commit:** `06eb8469b929d6a0fe0a58344f0754cd4688af5d`

### BUG-025 — Automatic saving/AppKit safe-save adopted an intermediate temporary URL as document identity
- **Component:** macOS document lifecycle (`NSDocument` safe-save, automatic saving, recovery handoff)
- **Status:** Confirmed (root cause proven; fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `Mac/Source/MADMacDocument.m` (`-writeToURL:ofType:forSaveOperation:originalContentsURL:error:`, `-saveToURL:ofType:forSaveOperation:completionHandler:`, `-reconcileSuccessfulSaveToURL:operation:writtenDigest:preservesReviewedResult:`, `-updateWindowRepresentations`), and `Mac/Source/MADMacWindowController.m` (credential-sheet suppression).
- **Reproducer:** With **File ▸ Save Named Documents Automatically** enabled (default is OFF), UX.1 refreshed a composition, entered connection credentials, and the 5-second autosave triggered `saveDocument:`; AppKit safe-save passed an intermediate URL (for example `/var/folders/.../TemporaryItems/NSIRD_.../items.mad`, with `originalContentsURL` equal to the final document URL) into `writeToURL:...`. The old code adopted the passed URL as the headless document/cache/recovery/recent URL, producing a false "file doesn't exist" alert and clearing the rendered Viewer result. A controlled recording document in the smoke suite proved the same safe-save URL ordering; the preference default remains OFF.
- **Evidence:** Save now separates byte writing from identity commit: it captures the final destination, operation, revision and digest before writing; AppKit safe-save writes bytes only to the intermediate URL; after successful completion the final URL is reconciled once. Same-path save preserves a valid durable reviewed result, updating the receipt definition digest under the cache lock only when definition revision/parameters were unchanged; Save As rebinds and clears the reviewed result; Save a Copy leaves active identity alone. Recent-file recording and recovery-session handoff happen only after success and use the final URL; cancelled or failed saves preserve original bytes, active identity, dirty edits, result and recovery; post-write replacement failure is kept distinct from write failure. External changes are refused against the final destination digest. An edit arriving during a write remains dirty and schedules another checkpoint/save, and autosave is skipped while a save/refresh is in flight or closing, suppressed during credential sheets and paused on failure. Window subtitles also preserve the recovery-error/recovered-working-copy state and Standard/Composition Report type instead of clearing them after save or mutation. Save As and untitled saves are refused while a refresh is in flight (the write path also refuses before writing), and a same-path restamp is skipped when a reopened composed document has no loaded node results so node generations cannot be dropped from the receipt.
- **Impact:** Optional automatic saving could rewrite identity/cache/recent with a transient path, silently lose the preview result, and make multi-source refresh fail with a misleading missing-file alert.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (primary commit `b7138133fcfa4065767b9e030eed387e44cfd602`), pending review/merge; preserve the default-OFF preference and pause/resume policy.
- **Now:** Deferred identity reconciliation, temporary session-only cache, result/receipt preservation rules, safe autosave coordination and credential-sheet suppression implemented and verified.
- **Test:** `MADSmokeSaveIdentitySuite` (safe-save intermediate URL proof, same-path preservation, Unicode Save As/rebind/original/recovery, Save a Copy, post-write failure, external change, autosave with edit during write, suppression, Save As panel sheet/cancel, untitled close/quit save panel delegate and save-during-refresh refusal); correction pass adds overlapping-save, refresh-during-save, autosave/credential suppression, save-during-refresh and Save As isolation coverage in `MADSmokeCorrectionSuite` (`dc54110f0609cf00875f74f62751d924b3dbb7ed`); full macOS smoke suite.
- **Commit:** `b7138133fcfa4065767b9e030eed387e44cfd602`

### BUG-026 — Export after a failed refresh of a reopened cached result re-ran refresh instead of exporting the displayed result
- **Component:** macOS Viewer export gating / `MADMacDocument` reviewed result validation
- **Status:** Confirmed (fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `Mac/Source/MADMacViewerViewController.m` (`-exportReportAction:`, `-exportReadinessErrorWithResult:`, `-presentExportRefusalWithError:`, `-presentExportPanel`, `-finishReviewedExportForDocument:...`), and `Mac/Source/MADMacDocument.m` (`-isResultCurrentForQuery:error:`, `-isReviewedResult:currentForQuery:error:`, `-verifyGenerationForResult:query:error:`, refresh paths, `-reconcileSuccessfulSaveToURL:...`).
- **Reproducer:** Refresh `UX1 Analyst Report.mad` (4 pages, 64 rows), close and reopen it (cached status shows the refresh time while `doc.refreshed` is NO), temporarily hide `chinook.sqlite3`, and press Refresh: the previous 4 pages remain with “Showing previous result — refresh failed · Refreshed …”. Dismissing Cancel and clicking **Export…** or pressing ⌘E re-ran Refresh and showed the missing-file alert instead of a save panel. The app also had no verification gate preventing a dirty/unsaved or changed-parameter working result from being exported or relabeled as the saved definition.
- **Evidence:** Export now never refreshes, acquires credentials or substitutes results; it captures the reviewed document/query/result/paper before presenting the panel and revalidates before committing output. Reviewed snapshots distinguish durable receipt-backed generations (including offline reopen) from session-only working results in a private temporary cache; a dirty/untitled/recovered definition never writes a publication receipt claiming the old disk definition. Verification checks the refresh snapshot, query change revision, effective parameter snapshot, on-disk definition digest (durable only), result presence, and per-query generation map; durable generation verification reads the receipt under the publication lock and pins/verifies the generation (with a retained-generation file check when another publisher replaced the receipt, without importing CLI publication results). Clean same-path save may restamp the receipt only for the exact reviewed definition after checking AppKit ownership, the manifest generation, and the previous definition digest (so another publisher's receipt is never overwritten); changed query/layout/paper definitions, Save As, stale parameters, missing generations and receiptless legacy publications are refused with actionable errors and destinations preserved. Selection-time structural provisioning for a source updates a current reviewed revision without masking user layout/paper edits. Reopened parameterized documents can re-verify when runtime `parameterValues` are restored; adopted refreshed documents verify publication markers and set the external-change digest before first save; Export/Print readiness performs deep result verification, and zero-page failure/verification states no longer show the successful zero-row message. Export and Print are disabled during refresh and Export is disabled when no result exists; Print also refuses without an implicit refresh when no rendered pages or layout are available; failure retains a verified prior result and its refresh time for offline export; no result shows explicit Refresh guidance instead of an implicit refresh.
- **Impact:** A customer could not export the verified previous result offline after a source failure following reopen, and Export silently changed semantics to Refresh; stale working results could be misidentified.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (primary commit `b0390267be2a90c4277e889940f07e2b266758a6` / `b7138133fcfa4065767b9e030eed387e44cfd602`), pending review/merge.
- **Now:** Reviewed-result snapshot, generation verification, session-only refresh for unsaved work, explicit refusal/empty-state guidance and no implicit refresh on Export implemented.
- **Test:** `MADSmokeReviewedResultUX2Suite`, existing `MADSmokeReviewedExportIdentitySuite` and `MADSmokeViewerStatusSuite`; full macOS smoke suite. Evidence includes offline reopen CSV/PDF export with the source absent, destination-sentinel preservation on refusal, layout/paper stale invalidation and same-path restamp refusal (smoke `layout-stale`). Correction pass adds parameterized offline reopen/re-verification and reopened-composition save/export coverage in `MADSmokeCorrectionSuite` (`dc54110f0609cf00875f74f62751d924b3dbb7ed`).
- **Commit:** `b0390267be2a90c4277e889940f07e2b266758a6`

### BUG-027 — Designer inspector clipped the Y and height geometry fields
- **Component:** macOS Designer inspector position/size/box-model layout
- **Status:** Confirmed (fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `Mac/Source/MADMacDesignerViewController.m` (`-populateRightInspector:` geometry/padding/margin cards, `-makeNumericInputFieldWithAction:`), `MADDesigner/Resources/Localizable.xcstrings`.
- **Reproducer:** UX.1 selected an element in the Designer at the default window width and saw only X/W: the Y and H fields occupied roughly 2 pt at the right edge (`Y` field `[1850,875 2x24]`, `H` field `[1850,903 2x24]` in a 1240-pt window), making vertical position and height impossible to type or verify without resizing. UX.2A live AX inspection at the minimum 960-pt window width also found the margin field in the old Pad/Margin row collapsed to 2 pt.
- **Evidence:** The geometry card now uses two equal-pair rows, `X:/Y:` and `W:/H:`, with short localized labels, accessible labels/tooltips, a 32-pt minimum field width and the stack pinned to its superview; numeric fields set `translatesAutoresizingMaskIntoConstraints = NO`. The padding/margin row now uses equal `Pad:/Margin:` pairs with localized labels and accessibility/tooltips (new keys translated in de/es/ja/pt-BR/zh-Hans); the border grid remains. Actual-app narrow-window testing verified X/Y/W/H and padding/margin editing and keyboard access; `MADSmokeViewerUXSuite` checks geometry, padding and margin fields at 260-pt and 220-pt inspector widths, editing persistence and undo. A screenshot of the narrow inspector is retained in the private evidence.
- **Impact:** Users could not inspect or edit vertical position or height in the inspector, forcing imprecise canvas dragging or window resizing; the adjacent margin field had the same collapse.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (primary commit `276aacf4b5e885cc6ad98f88bab3a3df8961cd10`), pending review/merge.
- **Now:** Equal-pair geometry and box-model layout with accessible localized fields; verified at default/minimum sizes.
- **Test:** `MADSmokeViewerUXSuite` inspector checks; full macOS smoke suite; live AX and keyboard edit/undo check in the candidate app.
- **Commit:** `276aacf4b5e885cc6ad98f88bab3a3df8961cd10`

### BUG-033 — Query canvas card placement can overlap on Mac, iOS and Windows
- **Component:** Native query canvases: Mac AppKit `MADMacQueryCanvasView`, iOS UIKit `MADQueryVisualizationViewController`, Windows WPF `QueryCanvas`
- **Status:** Confirmed (deterministic source-logic calculations; no UI launch in UX.2B; open)
- **Where:** `Mac/Source/MADMacQueryViewController.m` (:31-34, :101, :451, :776, :800, :845-857, :877-895, :1879, :2227, :2233-2238), `MADDesigner/Source/MADQueryVisualizationViewController.m` (:395-398, :578-637, :706-785, :865-881), `MADDesigner/Source/MADHierarchicalChildViewDefination.h/.m`, `MADDesigner/Source/MADQueryVisualizationCacheManager.m`, `Windows/App/Mad.Designer.Windows/Views/QueryCanvas.cs` (:20-25, :43, :103-118, :148-165, :259, :535-557).
- **Evidence:** UX.2B deterministic calculations (`layout_overlap_probe.py`, `layout-overlap-results.json`) reproduce: (1) Windows removes table 12 from initial tables 11/12/13, retains cards 11/13 and stale `_positions[12]`, then adds table 14; `_cards.Count == 2` assigns `DefaultPosition(2)`, placing table 14 on table 13's exact rectangle (188x208 = 39,104 pt² full overlap), a stale/missing-position default rather than a stored overlap. (2) iOS inserts two root tables into a 600-pt-high content view; `MADPointInsertTable(300, count)` centers them at y=200 and y=225, so 120x140 cards overlap 120x115 = 13,800 pt²; with a cached archive present and a missing table definition, `tableDef.center` on nil sends every new table to `(0,0)`, producing 120x140 = 16,800 pt² overlap partly off-canvas. (3) Mac `autoArrangeCardsWithTopologicalOrder:` preserves a resized card's width/height while using fixed strides 188+96 and 208+52: a card resized to width 320 at column 0 overlaps the next column by 36x208 = 7,488 pt² after an explicit Arrange. Mac/Windows keep positions only in view-session memory; iOS archives centers plus scroll offset/zoom in a local cache file keyed by document filename hash, not in `.mad`, and stores no card size or layout revision.
- **Impact:** Table cards can completely hide each other or land off-canvas, obscuring fields/join controls; manual positions are not preserved consistently across reopen/platform; an explicit Arrange can re-create overlap for resized cards.
- **Next decision / missing proof:** Owner decides deterministic Arrange Tables semantics and position persistence in `DESIGN-009`; no graph engine, physics, new dependency or undocumented layout change is introduced in UX.2A. Capture a live UI overlap and define collision/order tests before implementing. Related: `DESIGN-009`.

### BUG-034 — Save As menu action failed when the app forced local save panels
- **Component:** macOS document saving / save panel dispatch
- **Status:** Confirmed (fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `Mac/Source/MADMacDocumentController.m` (`+initialize`/`-init` registering `NSUseRemoteSavePanel = NO`), `Mac/Source/MADMacDocument.m` (`-saveDocument:`, `-saveDocumentAs:`, `-presentSavePanelForOperation:`).
- **Reproducer:** On macOS 26.7.4, select **File ▸ Save As…** or press ⇧⌘S on an open `.mad` document. The menu item is enabled and target dispatch resolves to `MADMacDocument`; AppKit calls `-[NSDocument saveDocumentAs:]` and `-[NSDocument runModalSavePanelForSaveOperation:delegate:didSaveSelector:contextInfo:]`, but the action raises `NSInvalidArgumentException: -[NSLocalSavePanel _prepareForReuse]: unrecognized selector sent to instance` inside `-[NSDocument(NSDocumentSaving) _preparedSavePanelForOperation:]` and returns without showing a panel (captured with lldb breakpoints; same on baseline and pre-fix candidate). The app registers `NSUseRemoteSavePanel = NO` so its Open panel exposes the custom bottom-left **New Document** button through private local-panel methods; `NSLocalSavePanel` does not implement the reuse selector that AppKit's default document save-panel path calls.
- **Evidence/Now:** `MADMacDocument` now presents its own `NSSavePanel` directly for Save As and for untitled Save (`fileURL == nil`), and overrides `saveDocumentWithDelegate:didSaveSelector:contextInfo:` so the close/quit save prompt for untitled or recovered-untitled documents uses the same direct panel and invokes the caller's `document:didSave:contextInfo:` callback; it uses allowed `.mad` content types, current directory/name, and routes an accepted URL through `saveToURL:ofType:forSaveOperation:completionHandler:` with `NSSaveAsOperation`/`NSSaveOperation`. Cancellation is inert; errors are presented; the Open panel's New Document configuration is preserved. Live app checks: Save As opens as a sheet, Cancel leaves bytes/identity unchanged, saving to a Unicode directory and filename writes the new file while preserving the original bytes, and the window title/subtitle update correctly. A smoke regression asserts the Save As action presents an attached save sheet and cancelling leaves identity, bytes and subtitle intact. `-updateWindowRepresentations` now restores the Standard/Composition Report subtype instead of clearing it after save or recovery updates. Review correction `30e12311979b50dd510981be14b39c5f84ca2af5`: NSDocument marks the saved file's extension hidden and presents `displayName` with or without `.mad` according to the user's Finder show-all-filenames preference; the Save As smoke assertion accepts either canonical form, requires the window title to equal the document's display name, and reports both on failure (CI run 50389577312 failed here with hidden extensions).
- **Impact:** Save As appeared enabled but did nothing on macOS 26, blocking Save As to a new name/location and similarly threatening untitled first saves; no destination or dirty state was damaged.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (primary commit `b7138133fcfa4065767b9e030eed387e44cfd602`), pending review/merge. Main menu Open panel behavior remains intentionally local for the New Document button; no global AppKit default was changed.
- **Test:** `MADSmokeSaveIdentitySuite` Save As sheet/cancel check, full macOS smoke suite; live native-app Save As/Unicode/cancel/external-change checks recorded in private evidence.
- **Commit:** `b7138133fcfa4065767b9e030eed387e44cfd602`, `30e12311979b50dd510981be14b39c5f84ca2af5`


### BUG-035 — AppKit could claim a foreign CLI generation as its own and raced CLI publication commit
- **Component:** macOS AppKit cache ownership / MAD publication commit transaction
- **Status:** Confirmed (branch-only UX.2A defect; fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `Mac/Source/MADMacDocument.m` (`-attachPublicationHooksForDocument:`, `-installPublicationCommitValidatorForDocument:expectation:`, `MADMacValidatePublicationCommit`, `-reconcileSuccessfulSaveToURL:...`), `MAD/Source/MADPublicationReceipt.{h,m}` (`MADPublicationCommitPendingResultWithHooks`), `MAD/Source/MADHeadlessDocument.{h,m}` (`publicationCommitValidator`, `publicationCommitObserver`).
- **Reproducer:** On `30ed6fdf2328febbe2439120ed2f68442679a76e`: (1) AppKit refreshes generation A in shared cache; CLI refreshes distinct data as generation B; an ordinary same-path AppKit save refuses restamping B but old `-recordAppKitOwnershipForDocument:` then read the current manifest B from disk and wrote `appkit-owner.json` with B; the next AppKit refresh treated B as its own instead of isolating. (2) The same claim happened when AppKit had no reviewed snapshot before the CLI publication and then saved. (3) A deterministic pause immediately before the publication lock (test headless override in `writePublishedColumnMapData:toURL:error:`) let CLI B commit first; AppKit's old commit then overwrote B with A. Red logs: correction `red-correction-1.log`, `red-correction-2.log`, `red-correction-3.log`. Legacy shared-cache compatibility (no modern publication markers) remains intact.
- **Evidence/Now:** AppKit installs a commit validator and observer on its headless document. Under the shared publication lock the validator allows a shared-directory commit only when no modern manifest/marker exists or the existing manifest generation is the exact generation already recorded by AppKit; a `mac-designer` namespace or unpublished session cache is app-owned. After a successful commit the observer verifies the newly written manifest generation under the same lock and writes `appkit-owner.json` for that exact root generation. The blind manifest-reading ownership function was removed; restamp keeps its existing ownership/generation/digest checks. Hooks are short, hold no source query, and preserve CLI publication files and legacy layouts. Review correction `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`: the validator checks the document source path against the expectation and reuses the engine's in-lock fingerprint instead of hashing the archive again; receipt validation reuses the same in-lock fingerprint for the commit path so a refresh holds the lock across one SHA-256 pass rather than three.
- **Impact:** AppKit could mark a CLI/serve result as AppKit-owned, then overwrite or prune the CLI's current generation on the next refresh, or concurrently overwrite a CLI publication committed between AppKit's pre-query check and its commit.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (engine hooks `34cf81f0b2778c1063d043f87d2bda8982ebedd1`, AppKit integration `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, review correction `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`), pending merge. Move to `BUGS_FIXED.md` once merged.
- **Test:** `MADSmokeCorrectionSuite` ownership-save, ownership-no-snapshot and deterministic ownership-race cases; existing Reviewed export identity isolation checks; full macOS smoke; Linux, iOS and Windows framework gates.
- **Commit:** `34cf81f0b2778c1063d043f87d2bda8982ebedd1`, `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`

### BUG-036 — Overlapping AppKit saves shared pending-save state and could lose an edit made during a write
- **Component:** macOS AppKit save operation coordination
- **Status:** Confirmed (branch-only UX.2A defect; fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `Mac/Source/MADMacDocument.m` (`-saveToURL:ofType:forSaveOperation:completionHandler:`, `-writeToURL:ofType:forSaveOperation:originalContentsURL:error:`, `-currentSaveContext`, `-saveInProgress`, `MADMacSaveContext`).
- **Reproducer:** A smoke subclass starts a nested save after the outer save's bytes are written and edits the report definition in between. On `30ed6fdf2` both saves wrote distinct files, but the nested save overwrote the single `pendingSave*` fields; the outer completion compared the context revision with the nested write's revision, marked the document clean, and reopened the original path showing only the outer archive (`PROBE save-overlap ... edited=0 diskName=Outer Save`; red probe log `probe-save-overlap-edit.log`). A nested save during an outer save also looked up the outer destination for writing-source checks, allowing pending destination state to be shared across operations.
- **Evidence/Now:** Every `saveToURL:` invocation now has its own `MADMacSaveContext` held in a per-document stack; `writeToURL:` records written digest, revision, preservation decision and destination on the active context. Review correction `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`: every successfully completed save context reconciles the identity, recovery session and snapshot of the destination that actually committed (not only the first context), while automatic-save request completion remains owned by the first context. A nested save that succeeds to a different destination therefore keeps that destination when the outer save fails instead of leaving the document bound to the outer path. The edit-during-write check compares against each context's revision, so a newer edit stays dirty and recovery/save preserve it. Save a Copy and direct `writeToURL:` behavior are unchanged. Assessment of the removed source path in the artificial overlap case: the case passed a different destination URL with `NSSaveOperation`, which AppKit treats as moving the document and removes the source; the app's ordinary Save/Save As/Save a Copy paths use the same path or `NSSaveAsOperation`, preserve the original, and the regression now uses supported `NSSaveAsOperation` and asserts both the original source bytes and the committed inner destination survive (`30e12311979b50dd510981be14b39c5f84ca2af5`).
- **Impact:** A closely sequenced or overlapping save could falsely clear the dirty state while the disk file lacked the edit, and could bind destination and result checks to another in-flight operation.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (`6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`), pending merge.
- **Test:** `MADSmokeCorrectionSuite` save-overlap, overlap-save-destination, save-as-isolation, save-during-refresh, save-refresh-race, autosave-during-refresh and credential-suppression cases; existing save identity suite; full macOS smoke; Linux, iOS and Windows framework gates.
- **Commit:** `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`, `30e12311979b50dd510981be14b39c5f84ca2af5`

### BUG-037 — Refreshing after external definition replacement could publish A's rows under B's receipt
- **Component:** macOS AppKit refresh identity / publication definition fingerprint
- **Status:** Confirmed (pre-existing in the base AppKit refresh path and surfaced in UX.2A review; fixed on branch `feat/mac-ux1`, pending merge)
- **Where:** `Mac/Source/MADMacDocument.m` (`-refreshDataWithPassword:completion:`, `MADMacPublicationCommitExpectation`, `MADMacValidatePublicationCommit`, refresh branch completion digests), `MAD/Source/MADPublicationReceipt.m` (`MADPublicationCommitPendingResultWithHooks` fingerprint computed under the lock).
- **Reproducer:** Open a clean saved items report A (definition pointing at A's source, 2 rows), replace the on-disk `.mad` with distinct definition B built elsewhere (3 rows), then refresh the still-open in-memory document. On `30ed6fdf2` the ordinary, composed and MADQL paths computed the refresh digest from the replaced file B and the engine wrote a receipt whose `definitionSha256` matched B while materializing A's rows; AppKit could then verify/export that result as B. A dirty working copy remains session-only by design and does not publish a durable receipt.
- **Evidence/Now:** `refreshDataWithPassword:` validates the saved source digest against `sourceDigestAtOpen` before querying and refuses replaced/removed definitions with an actionable error. A per-refresh expectation is installed on the headless document; the publication commit validator under the shared lock requires the tested in-lock definition fingerprint to equal the expected digest for the expected source path (allowing only this app's own same-path save during the same refresh to update the expectation when the definition revision is unchanged), while the engine computes the receipt fingerprint inside the same lock. Review correction `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`: refresh completion verifies the published generation against the manifest on disk and records the committed receipt digest rather than a mutable expectation; a same-path save that lands after the background publication commit but before main-thread completion now leaves the result stale (no snapshot, refusal to export) instead of reporting current while verification fails. Ordinary, composed and MADQL replacement tests verify refusal, unchanged external bytes, unchanged prior publication and non-current result; `refresh-commit-before-save` deterministically pauses after commit and proves the stale outcome.
- **Impact:** Rows of definition A could be published, retained or verified under definition B's identity, silently mislabeling report results after an external file replacement.
- **Next decision / missing proof:** Fix is on branch `feat/mac-ux1` (engine lock/fingerprint `34cf81f0b2778c1063d043f87d2bda8982ebedd1`, AppKit guard `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, review correction `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`), pending merge. Long-lived non-AppKit headless clients that want the same protection can install `publicationCommitValidator` with their expected digest; CLI opens documents per operation.
- **Test:** `MADSmokeCorrectionSuite` external-ordinary, external-composed, external-madql, save-during-refresh and refresh-commit-before-save cases; full macOS smoke; Linux, iOS and Windows framework gates.
- **Commit:** `34cf81f0b2778c1063d043f87d2bda8982ebedd1`, `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The macOS smoke suite can overlap a composed refresh with the next one

## CLI

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*
- BUG-010 — `sources apply` formula rewrite lacks brace and dollar-brace reference tokens (fixed on PR head `23d15f2f`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-015 — `mad serve` duplicate and WPF restore drop field-image presentation and binding (fixed in merged PR #123; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-016 — `mad serve` duplicate and WPF restore drop barcode payload mode and second slot (fixed in merged PR #123; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-019 — `mad serve` has no per-handle close; open handles retain working copies, file descriptors and generation pins (fixed on PR head `23d15f2f`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-020 — Same-process serve refresh shows linear RSS growth (~270 kB per 5,000-row cycle) with constant fds/cache/temp state (fixed on PR head `23d15f2f`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-021 — Linux serve retains one deleted `.mdcache` descriptor per cached-open document refresh (fixed on PR head `2a15c1bbe`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))
- BUG-054 — Layout interchange drops element numeric formatting on emit/apply round trip (fixed on PR head `77d4e4cd8`; full text in [`BUGS_FIXED.md`](BUGS_FIXED.md))

### BUG-005 — Generated table layouts overflow the page and clip right-hand columns
- **Component:** CLI layout generator / layout apply / renderer page bounds
- **Status:** Confirmed (open; policy decision in DESIGN-005)
- **Where:** `CLI/Source/Authoring/MADCLILayoutInterchange.m +tableModelForDocument:query:error:` (fixed `totalWidth = 468`, `gap = 4`, minimum width 56, no page-width check), `MAD/Source/MADReportPageBuilder.m` (no horizontal clamp), and `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` ("Bounds and the eleven-column sample").
- **Evidence:** The measured 11-column sample produces stored/reopened frames `x = 8 + 60i, width = 56`; the last element's right edge is 664 pt stored and 665 pt rendered against a 612 pt page / 611 pt printable edge (53-54 pt overflow). `layout verify` reports two `out-of-page` warnings; the PDF MediaBox clips the right-hand columns while CSV remains complete. Manually fitted frames verify with zero diagnostics. This is the recorded reproduction in the design note; policy options/costs are in `DESIGN-005`.
- **Impact:** Automatically generated layouts for wider queries silently clip columns in printed/PDF output unless the user notices warnings; repairing user-authored frames silently is also unacceptable.
- **Next decision / missing proof:** Owner chooses the generator/validation policy in `DESIGN-005` and adds a regression test; `DESIGN-005` is the primary policy entry. Do not silently clamp stored user frames.


### BUG-013 — `mad serve` and WPF layout contract omit formula aggregate input; duplicate and delete-undo lose it
- **Component:** CLI `mad serve` layout contract / Windows WPF designer
- **Status:** Confirmed (source-level reproducer; not runtime-executed in this research record)
- **Where:** `CLI/Source/MADCLIServe.m` (`MADCLIServeElementDict`, `MADCLIServeAddElement` aggregate branch, `MADCLIServeSetElementContent` aggregate branch, `MADCLIServeDuplicateElement`), `Windows/App/Mad.Designer.Windows/Models/LayoutModel.cs` (`LayoutElement`), `ViewModels/DesignerViewModel.cs` (`CaptureContent`, `RestoreElementsAsync`, `DuplicateElementsAsync`, `SetElementContentAsync`), and `Views/DesignerCanvas.cs` (`AggregateDisplay`).
- **Evidence:** `MADCLIServeElementDict` serializes an aggregate's `function`, `scope`, `group` and `aggregateField.identifier` only; it never serializes `aggregateFunction` or an input type (the file contains no `aggregateFunction` reference), and it leaves `column` empty for aggregates. WPF `LayoutElement` has no input-type/formula member, and `AggregateDisplay` formats only `function` plus `element.Column`; the column is empty in the serve snapshot, so every WPF aggregate displays `SUM(...)`/`COUNT(...)` and a formula-linked aggregate is indistinguishable. `MADCLIServeAddElement` for `"aggregate"` binds `MADCLIServeFirstQueryField(query)` and never sets `aggregateFunction`; `MADCLIServeSetElementContent` sets `aggregateField` from `content[@"field"]` but has no formula/input-type member and never clears an existing `aggregateFunction`, so a field update on a formula-linked aggregate can leave both relationships set; `MADCLIServeDuplicateElement` copies `functionType`, `groupType`, `groupNumber` and `aggregateField` but not `aggregateFunction`. WPF `ElementContent` has no formula/input-type member; `DuplicateElementsAsync` calls serve duplicate; delete-undo `RestoreElementsAsync` adds a new aggregate through serve (default first-field binding) and sends `CaptureContent`, whose `Field` is null when `el.Field == 0`, so a deleted formula-linked aggregate is restored as a first-field aggregate without the formula relation.
- **Reproducer (source-level):** Open a document with a formula-linked aggregate through `layout-model`: its aggregate JSON has `field: 0`, empty `column` and no formula data, and WPF draws `SUM(...)`. Duplicate via `duplicate-elements` or delete then undo through WPF: the new aggregate has no `aggregateFunction`, and delete-undo binds the first query field. No runtime execution was performed for this record.
- **Impact:** `mad serve`, the WPF authoring backend, cannot represent aggregate formula input, so WPF and other serve clients cannot display, preserve or author it; duplicate and delete-undo silently drop the formula relationship, and a field update through `set-element-content` can leave stale `aggregateFunction` alongside `aggregateField`. Stage 3E.3 needs an explicit serve/WPF contract decision for aggregate input type and formula identity. The WPF inspector also lacks aggregate content controls generally (`DEBT-008`).
- **Next decision / missing proof:** Decide whether the serve/WPF layout contract includes aggregate input type and formula identity; if yes, extend snapshot, content, duplicate and restore paths and add process/VM tests; if no, preserve unsupported aggregate relationships across serve/WPF operations instead of dropping them, and add coverage for formula-linked aggregates through `layout-model`, duplicate and delete-undo. Related design: `DESIGN-004`; related debt: `DEBT-008`.





### `mad refresh` and `mad export` cannot carry per-source credentials for a composition
- **Status:** Superseded (2026-12-14) — historical legacy-CLI entry; pending archive review. This entry describes the pre-Stage-1 legacy CLI.
  The legacy dispatcher and `--credentials` option were removed in Stage 1.2;
  the registry CLI resolves credentials per source through bindings, profiles,
  the user store, or a service map (`--credential-map`/`--credential-dir`), and
  a one-use credential is refused for a multiple-source composition
  (`CLI/Source/Credentials/MADCLICredentialSupport.m`). The original entry is
  preserved below and is not an active CLI defect.
- **Where:** `CLI/Source/MADCLIRefresh.m:19-29,55` and
  `CLI/Source/MADCLIExport.m:45-59` parse one `--credentials user:pass` and call
  `-refreshWithCredentials:error:`; that overload forwards to the source-map overload
  with `nil` (`CLI/Source/MADCLIDocument.m:119-121`). The engine and `mad serve` do
  support per-source credentials: `MAD/Source/MADOperationRefresh.h:61-71`,
  `MAD/Source/MADOperationRefresh.m:597-601`, and
  `CLI/Source/MADCLIServe.m:293-319,863-870`. The command-line verbs have no option
  that reaches the map.
- **Behavior:** A composed document whose sources need different credentials cannot
  be refreshed or exported by `mad refresh` or `mad export`. The one `--credentials`
  is the fallback for every source, so a source with a different login fails and the
  composition cannot refresh. SQLite sources and sources that share one credential
  work. `mad serve` is not affected: its `refresh` request accepts a
  `sourceCredentials` object keyed by query id.
- **Why it matters:** `docs/developers/cli.md` section 5.4 and the global-options
  table say `mad` resolves each source's credential from the keychain with
  `--credentials` as the fallback. The
  CLI does not read the keychain at all: `MADCLIDocument` only carries
  `--credentials`, `MADCLIExport.m:26-27` records the access-group limitation, and
  Linux excludes `MADKeyChain` (`Linux/cmake/MADSources.cmake:40-42`). The
  `--no-keychain` flag is parsed (`CLI/Source/MADCLI.m:131-132`) but never read. The
  only automated coverage of a two-source composition uses SQLite sources
  (`CLI/serve-protocol.py:415-499`); `Linux/verify-cli.sh` covers single-source live
  drivers, not a live multi-source composition.
- **Now:** The documented `mad refresh`/`mad export` path is suitable for one live
  source, or a composition whose sources share credentials; it is not a general
  multi-database path. The `serve` protocol is the working per-source path today.
- **Fix/decision:** Expose per-source credentials on `refresh` and `export` (a
  repeatable `--source-credentials <query-id>:user:pass`, a credentials file, or a
  documented `serve` workflow), or document the limitation and remove the keychain
  claim. Add a test with two live sources on different credentials; skip when the
  servers are unavailable.
- **Test:** none yet; the missing coverage is part of the defect.

### BUG-022 — serve close reports success when publication-pin marker or session-cache cleanup fails
- **Component:** CLI `mad serve` close cleanup / publication pin release / session-cache removal
- **Status:** Confirmed (fault-injection probe on Linux; open, distinct from `BUG-021`)
- **Where:** `CLI/Source/MADCLIServe.m` (`MADCLIServeClose`), `MAD/Source/MADPublication.m` (`-releasePin`, `MADPublicationWithLock`), `CLI/Source/Commands/MADCLIPublication.m` (`MADCLIRemoveSessionCache`).
- **Evidence:** Non-root Linux probe (uid 65534, writable GNUstep home): (1) after opening and refreshing the 5,000-row fixture, the cache directory held `.mad-serve-pin-<generation>-<pid>-<owner>`. Making the cache directory read-only (`0555`; the existing `.publication.lock` still opened and locked) and sending `close` returned `{"closed":true,"handle":1}` while the pin marker file remained. `MADCLIServeClose` ignores the `MADPublicationWithLock` return value, and `MADPublicationPin -releasePin` ignores the `-removeItemAtPath:error:` error. (2) After opening `Chinook-Standard.mad` and refreshing with `rows: 5`, `/tmp/GNUstepSecure65534/mad-session-<uuid>` held `.mdcache`, `.maddb` and `.telemetry.json`; making that directory `0555` and sending `close` returned `{"closed":true,"handle":2}` while the directory and its files remained. `MADCLIRemoveSessionCache` returns `NO`, but `MADCLIServeClose` ignores the boolean and clears `entry.sessionCacheURL`. If the publication lock cannot be acquired, the close block is skipped and pins are released outside the lock through dictionary teardown/dealloc instead of reported failure.
- **Reproducer:** In the Linux runtime container as a non-root user with writable home, open and refresh `serve-fixture.mad`, chmod the containing cache directory `0555`, then `close`; observe `closed: true` and the surviving pin marker. Separately open `Chinook-Standard.mad`, `refresh` with `rows: 5`, chmod the created `/tmp/.../mad-session-*` directory `0555`, then `close`; observe `closed: true` and the surviving session directory. Evidence: fault-injection probe `close_cleanup_probe.py` and `cleanup_summary.json` in the private Stage 3E.2E BUG-021 evidence run, `diag/close-cleanup/`.
- **Impact:** A client receives `closed: true` and assumes pin and temporary-resource cleanup succeeded when a required pin marker or owned session cache remains on disk. A surviving pin keeps its generation protected from pruning until external cleanup/exit, a surviving session directory leaks private preview files until process cleanup/shutdown, and lock-failure pin release can occur outside the publication lock.
- **Next decision / missing proof:** Distinct finding; not fixed in the focused `BUG-021` pass. Owner must decide the close failure reporting/state contract (e.g., structured close error before success, or explicit partial-cleanup result) and how `releasePin` / `MADCLIRemoveSessionCache` errors propagate; related: fixed `BUG-019`, fixed `BUG-021`.

## Linux build

### GNUstep's `-enumeratorAtURL:…` yields URLs with the containing directory stripped
- **Status:** Quirk (platform; worked around at the one call site that depends on it)
- **Where:** measured in `Linux/Tests/ToolchainProbe.m` (report item
  `directory-enumeration-url-form`) and worked around in
  `CLI/Source/MADCLIContainer.m:192` (`-memberPaths`)
- **Behavior:** On GNUstep 1.31.1, `-enumeratorAtURL:includingPropertiesForKeys:
  options:errorHandler:` yields child URLs *without* the directory that was
  enumerated: enumerating `file:///repo/…/London.dataset` yields
  `file:///Contents.json`, which resolved against the process's working directory
  (`/src/Contents.json` in the image). `-contentsOfDirectoryAtURL:`,
  `-enumeratorAtPath:` and `-subpathsAtPath:` are all correct, and
  `-URLByAppendingPathComponent:` is correct -- it is the URL-form enumerator alone.
  Apple's is correct, so this is a GNUstep defect, not ours.
- **Why it matters:** `mad inspect` listed **0 members** for a document whose files
  were plainly there (the store header and the element counts, which do not enumerate,
  were right). Framework call sites exist too (`MADArchiveManager.m:146`,
  `MADFileUtilities.m:64,448`, `UIDocument+Extras.m:23`) -- their suites pass, because
  none of them depends on the enumerator's URLs carrying the directory, so they were
  left alone rather than churned.
- **Now:** the CLI's member list uses `-subpathsAtPath:` (relative paths are what the
  list is made of anyway), which is correct on both platforms. The probe reports the
  GNUstep behaviour as a NEED, so a GNUstep release that fixes it shows up in
  `--probe` rather than going unnoticed.
- **Test:** the probe's report item (counted, never fatal).

### BUG-007 — Original Linux intermittent MADQLTests failure is unexplained and unresolved
- **Component:** Linux headless CTest suite / `MADQLTests`
- **Status:** Investigate (underlying intermittent failure unresolved; diagnostic visibility is corrected separately in `BUG-008`)
- **Where:** `Linux/Tests/MADQLTests.m` (CTest target `MADQLTests`, CTest #102) and the `Linux/build.sh` CTest failure path; original master run `49985140969`, job `154075311507` attempt 1.
- **Evidence:** `MADQLTests` failed in 4.16 s with 134/135 suites passing and exit 8; the old reporter lost the assertion behind interleaved parallel output (the diagnostic-visibility defect fixed separately in `BUG-008`). Retry job `154086611802` passed; ten baseline attempts (five isolated and five full parallel) using unchanged product passed (`MADQLTests` 33 tests, 1 need, 0 failed; 135/135 parallel). No failing method was reproduced and no cause is established; the new bounded reporter captures future failure assertions but did not explain this historical run.
- **Impact:** The required Linux verification can fail intermittently on unrelated changes, while green retries leave the underlying cause unknown. Scope (test race, harness/environment timing or product bug) is unproven; the failure cannot be claimed resolved.
- **Next decision / missing proof:** If it recurs, use the bounded failure report/`LastTest.log` assertion and isolate reproducibility before any timing, test or product change. Do not treat green retries or `BUG-008`'s reporting fix as resolving this failure; no speculative change is authorized.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `mad refresh` over MySQL aborted: a category is not a symbol, so the linker dropped it
- Three `Rptq…+extras.h` imports were spelled in the wrong case, which only a case-sensitive filesystem can see
- The pinned cross-platform export digests went stale on the Apple side
- BUG-008 — Linux CTest failure diagnostics lost the failing assertion behind interleaved output (fixed in merged PR #117; full text and test in [`BUGS_FIXED.md`](BUGS_FIXED.md))

## Build wiring (Xcode references)

Found while doing ROADMAP §2.1. These are project-file defects, not source defects:
a reference in a `.pbxproj` that names a path which does not exist, or a build
setting that names a platform no target can build for.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The MAD Viewer target has not linked since `09e0e7b8d`
- Three library references named directories that were never created
- Five library search paths named directories that were never created
- The workspace pinned MADTds with an absolute path
- CLI/build.sh named a machine-specific DerivedData directory
- MADMySQL linked every build with a stray `-v`
- The app target defined SQLITE_ENABLE_COLUMN_METADATA for nothing
- A macOS build cannot be wired from search paths alone

## Already fixed (for reference)

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- MADFoundation batch: ten defects, each caller-audited first
- MADCocoaExtensions batch: seven defects, one deliberate non-change
- `MADDataTableFast -objectAtRow:column:` ignored its `column` argument
- `sqlite3_mprintf` was passed the SQL as its format string (8 sites)
- `MADDataTable` base class failed silently instead of trapping
- `MADDataTableFast -addRow:error:` was unprotected while a bulk insert ran
- A reloaded `MADDataTableFast` trusted a row counter that could be stale
- `MADDesignerTestConnection.m` was an empty template that still ran

## Test infrastructure (not product bugs)

### The XCUITest runner sees an empty accessibility tree for the app
- **Status:** Still open
- **Where:** `MADDesigner/Targets/MADDesignerUITests`
- **Behavior:** Every XCUITest query against the running app -- down to
  `app.debugDescription` -- reports no elements at all, so no UI assertion can
  pass in this environment.  The simulator exercise (open a sample, walk the
  three tabs) is instead driven with the app's launch arguments (see
  `AppDelegate.m`: `-UITestOpenSample`, `-UITestSelectTab`) and verified by
  screenshot.  `MADDesignerUITests.m` documents this and is intentionally empty.
- **Found during the store migration; not investigated.**

### `MADDesignerUnitTests` was misconfigured and had not built in some time
- **Where:** `MADDesigner/MAD Designer.xcodeproj/project.pbxproj`,
  `MADDesigner/Targets/MADDesignerUnitTests/MADDesignerUnitTests.m`
- **Behavior:** Four separate pre-existing faults, all now fixed:
  - `IPHONEOS_DEPLOYMENT_TARGET` was `12.0` on both `MADDesignerUnitTests` and
    `MADDesignerUITests`, below the 15.0 floor this toolchain supports.
  - `INFOPLIST_FILE` pointed at `MADDesignerUnitTests/Info.plist`; the file is at
    `Targets/MADDesignerUnitTests/Info.plist`.
  - The unit-test target's Frameworks phase was empty. `BUNDLE_LOADER` resolves
    undefined symbols against the host *executable* only, not against the dylibs
    the app links, so `_OBJC_CLASS_$_MADQueryTest` and the other framework classes
    the tests use had to be linked explicitly.
  - The test file itself was the Xcode template plus a `testExample` that opened a
    live RDS instance in `us-east-1` with hardcoded credentials, against APIs that
    no longer exist. It was rewritten around the app's own helper categories and
    framework consumption.

### XCTest assertion macros split on commas inside square brackets
- **Where:** any test file using `XCTAssert*(...)`
- **Behavior:** The preprocessor separates macro arguments on commas that are not
  inside *parentheses*, so `XCTAssertEqualObjects(a, [Foo bar:baz, qux])` is torn
  into `expression2` and a stray variadic argument and fails to parse, with the
  error reported at the end of the statement rather than at the comma. Wrapping the
  send in parentheses, or hoisting it into a local first, fixes it. Worth knowing
  because the messages the app's conditions take are often two-argument sends.

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- `MADTestReportFormatter` was blocked, and the reason recorded was wrong
- Two parallel Linux suites raced over the same London fixture and sample database

## Conventions (not product bugs)

### Nullability and error reporting are not uniform across the program
- **Status:** Policy decided 2026-11-29 -- the convention is
  [`MAD_ERROR_AND_NULLABILITY.md`](../design/MAD_ERROR_AND_NULLABILITY.md); the tree
  remains non-uniform, and adoption is
  [`TASKS.md` §20.6](TASKS.md#206-nullability-and-error-adoption-at-the-driver-boundary).
- **What:** Three related conventions are applied ad hoc:
  - **Parameter nullability:** some parameters are annotated `nonnull`; many are
    not, so a signature alone does not say whether nil is tolerated.
  - **Nil-argument behaviour:** the program has not decided to throw on nil
    parameters.  Some methods raise an `NSException`, some `@throw` the `NSError`
    object itself (`MADDataTable`'s caching pair), some return `NO` and fill an
    out-parameter, and some tolerate nil silently.
  - **Error format:** there is no uniform error domain, code range or `userInfo`
    contract; `MADDataTable` alone uses two domains
    (`NSStringFromClass([MADDataTable class])` with negative codes, and
    `MADDataTableErrorDomain`), and other classes define their own.
- **Why record it:** a caller cannot tell from a declaration how to handle a nil or
  invalid argument, and the same failure is reported in three different shapes.
  Choosing one convention is a project-wide design decision, not a one-file fix.
- **Mitigation (2026-10-18):** `MADDataTable -cacheWithUrl:error:` and
  `-loadFromCacheWithUrl:error:` now carry `///` comments naming their nil-URL throw.
  The rest of the program still has no convention.
- **Policy (2026-11-29):** the three outcomes, the `error:` parameter rules, boundary
  validation, and the domain/code rule are the target state.  The entry stays open until
  §20.6 completes.
