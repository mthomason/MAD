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

## Source anchors

- `MAD/Source/MADReportFormatter.m` — `layoutForPage:`
- `MAD/Source/MADDocumentRenderDataSource.m` — `groupLevelKeys:`
- `MAD/Source/MADReportPageBuilder.m` — `buildPageAtIndex:`
- `MAD/Source/MADQL/MADQLDocumentAuthoring.m` — `MADQLFormulaTokenize`
- `MAD/MADTests/MADQueryCacheAggregateFunctionTests.m` — `testAggregateSqlWithPageGroupingUsesRowIds`
- `MAD/MADTests/MADReportExporterTests.m` — `testNodeScopedHTMLRendersTheNodeLayout`
