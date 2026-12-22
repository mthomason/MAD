---
name: mad-reporting
description: "Use for report bands, group totals, formula bindings, pagination, rendering, paper selection or data versus rendered export discrepancies."
---

# Report design, rendering and export

Start with a known query node, generation, paper selection and fixture. Compare the typed result with the observed page and the exported file. A data export follows the result schema. A rendered export follows the layout, which can present fields in a different order.

## Locate the first divergence

1. **Rows.** Check join multiplicity, aliases, NULLs and ordering before changing a total. SQL GROUP BY reduces rows. Report groups preserve detail records and organize presentation. A one-to-many join can repeat a monetary amount. Verify the intended business grain independently before applying SUM or DISTINCT.
2. **Bindings.** Inspect the selected node's own sections and stable field identities. A layoutless child must never borrow root bands. Separate public outputs from internal keys. For a rename, check formula references in their owning scope, quoted literals, comments, swapped names, label links and relationship order after reopening. Preserving expression text alone establishes no render-time evaluation.
3. **Formatting.** Trace group keys and transitions into headers, detail, footers and page breaks. Inspect the formatter's page indexes and section layout. MADArrayCaching supports those disk-backed rendering structures. A query result can be correct while an old layout or paper selection remains visible.
4. **Values.** Check the render data source for row IDs and group scope. Verify page totals against the rows on that page, group totals across a page break and the report total independently. Include empty, all-NULL, exact zero and rounding cases. Preserve aggregate errors through rendering and export.
5. **Delivery.** Follow the page builder for rendered content and the export source for result lifetime. Use mad-cache for generation changes. Keep the reviewed node and paper coherent through asynchronous work. Verify failure leaves the destination intact. For large output, inspect whole-result buffering with mad-performance.

## Verify

Use mad-verify for the relevant suite. Include first, boundary and final pages, a group spanning pages, a child without layout and a competing refresh. Compare actual page content and totals. Distinguish a UI screenshot from a headless render.

## Integrity and capability records

Before changing print/export failure behavior, verification-state presentation or
platform parity, read `docs/project/design/MAD_RESULT_INTEGRITY.md` (approved D1
graceful-failure requirements and pending verification decisions) and
`docs/project/registers/UI_COVERAGE.md` (Viewing and output matrix, UI-095–UI-107).
Confirmed R1.0 rendering/export findings include BUG-076 (HTML incomplete success)
and BUG-080 (derived layout reuse against damaged rows); follow `mad-ui-coverage`
for the coverage disposition.

## Ordering, formatting and interchange pitfalls (Stage 3E.3A)

- Report grouping is intentional local presentation: Query Designer creates `RptqQueryGroup` rows
  (field, direction, weight, header/footer sections) over materialized detail rows; legacy
  provider SQL `MADQueryFull` emits no `GROUP BY`/`ORDER BY`; `RptqQuery -sortDescriptorsForDatabase:`
  maps groups sorted by weight to cache sort descriptors; `MADDataTableFast` indexes/orders the
  cache and `MADReportFormatter` walks rows comparing per-level keys with the same
  `MADStringOrderedCompareUTF8`/typed comparators. Relational `GROUP BY`, relational `ORDER BY`,
  report hierarchy, detail ordering, group-boundary equality, joins and formatting are independent.
  A difference between query result order and report traversal order is **not** a defect
  (`DESIGN-011`). NULL and empty are distinct groups that both render blank; case/accent-folded
  keys stay contiguous (no reopened groups within a parent). `RptqQuerySort`/`hasQuerySort` is
  persisted/hashed but unused by sorting; explicit detail order relies on acquisition rowid/index
  tie order today (proposed default: outer groups, nested groups, explicit detail order, stable
  rowid tie-break — see `docs/project/design/STAGE3E3A_OWNER_DECISIONS.md`).
- **Confirmed grouping defect (`BUG-053`):** group-scoped aggregate/lookup predicates built by
  `MADDataTableFast -whereClauseForGroupKeys:` / `MADQueryCacheAggregateFunction` use `column = ?`
  with SQLite default BINARY equality and the last row's exact key bytes, while the formatter
  groups by `LSASC`/`MAD_DECIMAL`. Case/accent variants masked as one group are omitted from
  SUM/AVG/MIN/MAX/COUNT/FIRST/LAST and group-key reads (`A/a` sum 22 vs 24; `B/b` 22 vs 42; `Á/á`
  10 vs 21 in the nested probe). Test case/accent/NULL/empty/duplicate keys and compare group
  totals with the displayed rows. `MADQL REPORT GROUP BY` metadata is persisted/emitted but not
  bridged to `RptqQueryGroup` bands today; `MADPublicationRowSemanticsFingerprint` includes groups
  and `hasQuerySort`, so group edits currently require refresh/revalidation even though rows are
  local — decide local-ordering semantics in `DESIGN-011`.
- Trace document schema type separately from cache receipt/source type. A revision-5 document
  schema `Number` field makes rendered detail/aggregates lose exact Decimal digits even though
  `mad result`/CSV are exact (`BUG-051`); test detail, group and report totals against an exact
  oracle on both ordinary and saved revision-5 documents.
- Presentation persists in `.mad` (`numericFormat`) across native save/reopen, but
  `layout emit`/`apply` currently drops it (`BUG-054`); the existing boolean Numeric checkbox
  selects currency style and `decimalCount` clamps to 0–6. Display must never alter stored values,
  ordering, grouping or canonical export. Zone-dependent date display uses process `TZ`; the
  renderer ignores `--time-zone UTC`, and CSV stays host-zone independent.
- When changing presentation, verify AppKit, UIKit and WPF share field default/override/reset and
  that older clients refuse unsupported capabilities before writing (see
  `docs/project/design/STAGE3E3A_OWNER_DECISIONS.md`; no approval implied).

## Source anchors

- `MAD/Source/MADReportFormatter.m` — `layoutForPage:`
- `MAD/Source/MADDocumentRenderDataSource.m` — `groupLevelKeys:`
- `MAD/Source/MADReportPageBuilder.m` — `buildPageAtIndex:`
- `MAD/Source/MADQL/MADQLDocumentAuthoring.m` — `MADQLFormulaTokenize`
- `MAD/MADTests/MADQueryCacheAggregateFunctionTests.m` — `testAggregateSqlWithPageGroupingUsesRowIds`
- `MAD/MADTests/MADReportExporterTests.m` — `testNodeScopedHTMLRendersTheNodeLayout`
