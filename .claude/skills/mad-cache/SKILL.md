---
name: mad-cache
description: "Use for SQLite materialization, stale results, generation receipts, publication locks, pruning, offline reads or reviewed export races."
---

# Result ownership and publication

A user reviewing generation A must receive A on an explicit reviewed export or an actionable failure. A newer B cannot substitute for A. Preserve the target on refusal. Cached-only access must stay offline.

## Identify the storage first

- Use mad-document for saved definitions, editable copies and recovery checkpoints.
- A query's SQLite row file and column metadata describe a materialized result. Composition can consume upstream tables locally. Check the selected query and its actual result before diagnosing missing fields.
- The MADQL executor has a private workspace. A lazy reader may still depend on that storage after query execution returns. Inspect handle ownership before cleanup.
- Publication metadata identifies committed results. Inspect the applicable receipt, namespace, query, generation and binding identity. Modern integrity failures must not trigger a legacy fallback. Avoid printing credentials or parameter values.
- Formatter page indexes and layouts belong to the render cache. Use mad-reporting for stale page layout. Export staging is a separate temporary output with its own delivery boundary.
- Approved result-integrity directions and pending verification decisions (receipt content binding, verification timing, legacy/unverified policy, derived-layout reuse) are in `docs/project/design/MAD_RESULT_INTEGRITY.md` (see §1 D1) and `DESIGN_ISSUES.md` DESIGN-014; capability coverage of verification-state surfaces is in `docs/project/registers/UI_COVERAGE.md` (UI-104). Current receipts validate identity/metadata/existence, not row content: do not describe them as proving content integrity before the approved verification work lands.

## Trace refresh and review

1. Follow staging through the commit decision. Determine whether cancellation or failure occurred before or after publication. Preserve the previous valid result on pre-commit failure. Report committed effects accurately.
2. Inspect lock scope, metadata validation and lifetime protection together. Check how the selected result is acquired, protected and released. Shared generations can require durable pins across processes. Session and legacy results can follow different lifetime paths. A retained object alone does not prove another process cannot prune its files.
3. Check both engine and CLI callers. For a race, hold A open in one client, publish changed B and further generations beyond the grace window in another, then export A with the source unavailable. Compare content, node and generation. Repeat after releasing the protection and making A unavailable. Require explicit refusal and an unchanged sentinel destination.
4. Force a late upstream failure and test corrupt metadata separately. Verify prior node results, no partial publication and bounded cleanup that leaves unrelated files intact. Use mad-performance for disk and resident memory measurements across repeated refreshes. Use mad-verify for test routing.

## Source anchors

- `MAD/Source/MADOperationRefresh.m` — `publishPendingResult:`
- `MAD/Source/MADQL/MADQLExecutor.m` — `MADQLCloseWorkspaceHandle`
- `MAD/Source/MADPublicationReceipt.m` — `MADPublicationWriteReceiptForResult`
- `CLI/Source/Commands/MADCLIPublication.m` — `MADCLIPublishExistingResultWithReceiptWithParameters`
- `MAD/Source/MADReportExportSource.m` — `registerProtectedResultWithError:`
- `MAD/MADTests/MADReportExporterTests.m` — `testSupersededPublicationsPruneGenerationsAndKeepPinnedResult`
- `docs/project/design/MAD_RESULT_INTEGRITY.md` — `## 1. D1`
