# Report elements and extension boundaries

Internal engineering record for the Stage 3E.0/3E.1 discovery pass. It records
verified current behaviour at the PR #116 baseline (merge `15d871242`, engine
source unchanged from `2db9bf1f3`); it does not authorize an architecture change.
Design intent and open proposals are labelled separately from verified facts.

**Labels:** **Verified** = checked in source/tests in this tree. **Intent** =
owner's engineering principles (historical draft). **Proposal** = open option,
not adopted.

## Extension boundaries

| Boundary | Current contract | Extension cost | Evidence |
|---|---|---|---|
| Database driver | **Verified:** `MADDatabaseDriverRegistry` stores connection classes keyed by `MADDatabaseType`; each shipped connection calls `+registerDriverClass:` in `+load`; duplicate types raise. `MADDatabase+Constructor` / `MADDatabaseConnection+Constructor` construct through the registry. | A new provider is a `MADDatabase` + `MADDatabaseConnection` pair and registry registration. Static hosts must keep the archive link-live: Linux/Windows whole-archive the driver archives from `mad`; the Mac app explicitly touches each connection class in `MADMacAppDelegate`; CLI discovery uses `MADCLIDiscoveryCommands`. No change to report loops. | `MADAPI/Source/MADDatabaseDriverRegistry.h` (`registerDriverClass:`, `driverClassForType:`), `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m` (`+load`), `Linux/CMakeLists.txt` (whole-archive driver targets), `Mac/Source/MADMacAppDelegate.m` (`applicationWillFinishLaunching:`), `CLI/Source/Commands/MADCLIDiscoveryCommands.m`. Note: the header comment in `Linux/Tests/MADDatabaseDriverDispatchTests.m` still names a removed `Compat/MADDriverLinkage.m`; the active mechanism is whole-archive linking. |
| Export format | **Verified:** `MADReportExporting` protocol + `MADReportExporterRegistry`; formats register in `+load`, duplicate names raise, lookup is case-insensitive. Shared reads go through `MADReportExportSource` (pinned generation, ordered columns, bounded `MADReportRowReader` with SQLite offset/limit). | A writer is a protocol implementation plus registration and source-list entry if new framework. CLI (`formats`, `export`, `serve`) and the Mac Viewer enumerate the registry; the WPF Viewer instead hardcodes its seven format names (`ViewerViewModel.ExportFormats`), and iOS printing/PDF uses `MADPrintPageRenderer` directly rather than the registry. New formats therefore need explicit client work in those UIs. | `MAD/Source/MADReportExporting.h`, `MADReportExporterRegistry.m`, `MADReportExportSource.h/.m`, `MADReportExporter*.m` (`+load`), `CLI/Source/Commands/MADCLIReportCommands.m`, `Mac/Source/MADMacViewerViewController.m` (`_exporterClasses`), `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs` (`ExportFormats`). |
| Report element | **Verified:** closed enum + store subentities + switch dispatch, not a registry. See below. | Adding a kind touches schema/model, both construction switches, line/export tokens, layout interchange/serve, designer palettes and tests. | `MAD/Source/MADDocumentObjectType.h`, `MAD/Source/rptq/store/MADStoreSchema.m`, `MADDocumentObjectDataReference.m`, `MADPrintPageElement+Constructor.m`. |
| Result view | **Verified:** no non-paginated result-view protocol or window exists. The foundation is `MADReportExportSource` + `MADReportRowReader` (forward-only, bounded SQLite slices) and generation pinning. macOS/WPF Viewer show layout-less nodes as row grids by materialising all rows; iOS Viewer is paginated. | **Proposal:** a bounded view can hold a selected source/pin and request pages. Before a public interface is added, a second native consumer and the shared state/refresh identity need a concrete prototype. | `MAD/Source/MADReportExportSource.h` (`rowReaderFromRow:limit:error:`), `Mac/Source/MADMacViewerViewController.m` (`showRowGridForResult:`), `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs` (`SetNodeRows`, `MadReport.ToDataTable`). |

## Persisted element inventory

`MADPrintPageElementType` (`MAD/Source/MADDocumentObjectType.h`) is the
persisted discriminator (stored in `RptqDocumentElement.type`, printed through
`RptqDocumentElement+Extras -documentObjectType`). Subentities live in
`MADStoreSchema.m` under the shared `RptqDocumentElement` table; the import
entity list is in `RptqStoreContext.m` (`MADStoreImportQueryGraphEntities`).
Unknown numeric values survive as the base row where the store permits them;
there is no registry lookup.

| Type | Persisted entity / model | Data reference (`MADDocumentObjectDataReference.m`) | Drawing object (`MADPrintPageElement.m`) | Status by platform |
|---|---|---|---|---|
| 0 LabelDynamic | `RptqDocumentElementLabelDataField` | `MADDocumentObjectDataReferenceLabelDynamic` | `MADPrintPageElementTextDynamic` | Rendered/editable/tested Apple + headless; CLI layout `data-field`. |
| 1 LabelStatic | `RptqDocumentElementLabel` (`text`) | `MADDocumentObjectDataReferenceLabelStatic` | `MADPrintPageElementTextStatic` | Rendered/editable/tested; CLI `static-label` (empty text + border is the designer/CLI `line` kind, same entity). |
| 2 Image | `RptqDocumentElementImage` (PNG Blob) | `MADDocumentObjectDataReferenceImage` | `MADPrintPageElementImage` | Rendered/editable/tested; see platform image gaps below. |
| 3 Chart | `RptqDocumentElementChart` (no attributes) | base reference (default switch case) | none (`+newDocumentObject:` returns nil) | Preserved only; CLI layout `chart` create/edit/render NO. |
| 4 Formula | `RptqDocumentElementFormula` (`source`, `name`, `resultType`, `functionScope`, `functionType`, `inputType`, optional aggregate link) | base reference | none (constructor case commented out) | Preserved only; no evaluator in this repository; CLI `formula` create/edit/render NO. |
| 5 Aggregate | `RptqDocumentElementAggregate` (`aggregateField`, `groupNumber`, `groupType`, `functionType`, optional `aggregateFunction` formula relation) | `MADDocumentObjectDataReferenceAggregate` | `MADPrintPageElementAggregate` | Rendered/editable/tested; SUM/AVG/COUNT/MIN/MAX/FIRST/LAST, scopes report/page/group. Exact-decimal validation in `formattedStringForValue:error:`. |
| 6 GroupKey | `RptqDocumentElementGroupKey` (`groupNumber`) | `MADDocumentObjectDataReferenceGroupKey` | `MADPrintPageElementTextGroupKey` | Rendered/editable/tested; binds weight-sorted group level. |
| 7 AggregateFunctionList | no subentity/model class | base reference if present | none | Unmapped; not in CLI interchange or tests. |
| 8 Whtiespace (sic) | base `RptqDocumentElement` row (`addDocumentObject` creates base row) | base reference | none | iOS Designer palette can create it; CLI layout mapping does not model it; no content/rendering. |
| 9 Barcode | `RptqDocumentElementBarcode` (symbology and options, static/field inputs 1 & 2) | `MADDocumentObjectDataReferenceBarcode` | `MADPrintPageElementBarcode` | Rendered/editable/tested; zint encode; CLI `barcode`. |
| 10 LabelLink | `RptqDocumentElementLabelLink` (`text`, `url`) | base reference | none | Preserved only; CLI `label-link` create/edit/render NO. |

### Where dispatch is duplicated

**Verified switch or kind-map sites** that must change when a presentation kind is added:

- **Persistence/model:** `MAD/Source/rptq/store/MADStoreSchema.m` (subentities),
  `MAD/Source/rptq/store/RptqStoreContext.m` (`MADStoreImportQueryGraphEntities`),
  `MAD/Source/rptq/autogen/RptqDocumentElement*.h/.m`,
  `MAD/Source/rptq/RptqDocumentElement+Extras.m` and subclass `+Extras` files,
  `MAD/Source/rptq/RptqDocument+Extras.m` (`addDocumentObject:` factory).
- **Reference construction:** `MAD/Source/MADDocumentObjectDataReference.m`
  (`+newDocumentObjectDataReference:…`, lines ~80-135).
- **Drawing construction:** `MAD/Source/MADPrintPageElement+Constructor.m`
  (`+newDocumentObject:`); unknown kinds return nil and the page walk still
  builds an empty `MADReportLineRepresentation` of that kind.
- **Page walk/style/error:** `MAD/Source/MADReportPageBuilder.m`
  (`-buildSection:…`, `ElementBounds(item.frame, rect.origin)`,
  `drawingObject.renderError`), `MADReportLineRepresentation.m`,
  `MADReportLineStyle.m`.
- **Format spelling / accessibility:** `MADReportExporterJSONReport.m`,
  `MADReportExporterHTML.m`, `MADReportExporterHTMLFlow.m`,
  `MADReportExporterPDFCairo.m` (image/text dispatch), `MADAccessibilityLine.m`.
- **CLI interchange/serve:** `CLI/Source/Authoring/MADCLILayoutInterchange.m`
  (`MADCLIElementKind`, `checkModel:`, `applyModel:`, `kindCapabilities`,
  `tableModelForDocument:`), `CLI/Source/MADCLIServe.m`,
  `CLI/Source/Commands/MADCLILabelsCommands.m`, `MADCLIEditingProfile.m`.
- **Native designers:** iOS `MADDesignerElementPickerViewController.m`,
  `MADDocumentObjectCollectionViewCell.m`,
  `MADDesignerViewController+CollectionView.m`, `+ElementSaving.m`; Mac
  `MADMacDesignerViewController.h/.m` (`MADMacPaletteElementKind`, Insert menu,
  inspector); WPF `Models/LayoutModel.cs` (`ElementType`),
  `DesignerViewModel.cs`, `Views/DesignerView.xaml`. The iOS palette offers
  dynamic/static labels, aggregate, image, whitespace and barcode; Mac offers
  static label, data field, aggregate, image, barcode and line rule; WPF offers
  label, data field, aggregate, image, line rule and barcode through
  `mad serve`'s `add-element`.

**Intent:** keep section flow, paging, row context and error propagation shared;
a new presentation should not add a branch per format or per row loop.
**Proposal:** an inheritance/value-provider cleanup is compared in the private
decision package; no shared descriptor or registry is adopted here.

## Value resolution and page walk traces

### Static label, bound field, image

- **Static:** `MADPrintPageElementTextStatic` copies
  `MADDocumentObjectDataReferenceLabelStatic.text` (`item.text ?: @""`) into
  `text`; drawing and line representation read that string.
- **Bound field:** `MADPrintPageElementTextDynamic` reads
  `[datasource dataForRow:detailRowId column:fieldKey error:&error]` — one
  column value, not the whole row — then calls
  `[definition formattedStringForValue:value]` →
  `RptqDocumentElement formattedString:dataType:forValue:decimals:`; the result
  is the only value retained on the drawing object/line. `fieldKey` prefers a
  persisted `outputKey` (composed roots), otherwise `<queryAlias>.<field>` via
  `MADDatabase queryKey:table:`. Data errors become
  `MADReportRenderErrorDomain` via `MADPrintPageElementDataError` and reach the
  page builder (`renderError`), which fails the page build.
- **Formatting:** `RptqDocumentElement+Extras -formattedString:forValue:decimals:`
  maps NULL/`NSNull` to `""`; numbers use the element's
  `RptqNumericFormat` (locale defaults to `en_US` for legacy documents, currency
  formatter cached per locale/precision, `decimalCount` 0 falls back to the
  source field's declared scale); exact decimals use
  `MADDecimalStringAtScale` and integral values avoid double conversion.
- **Image:** `RptqDocumentElementImage` stores PNG bytes in the element Blob.
  Off Apple the model type is `NSData`: reference → `MADPrintPageElementImage.image`
  → `renderedImageData` are the stored bytes. On Apple `-image` decodes
  `UIImage`/`NSImage` from the blob on each access; `-renderedImageData`
  returns nil (the Apple PDF path draws through `drawInRect:` instead). The page
  walk asks for the image once per element placement (`MADPrintPageElementImage`
  init), and `MADReportLineRepresentation` caches `imageData` lazily for that
  line. Page representations retain their lines until the page is released;
  there is no shared image-resource cache. Barcodes differ: `MADBarcode` caches
  rendered PNG/bitmaps (`MADBarcodeCache.m` on Apple, `MADBarcodePNGCache` in
  `MADBarcode.m` off Apple), bounded at 64 MB by render key.
- **Barcode:** `MADPrintPageElementBarcode` reads one row only when an input is
  field-backed, formats each input, builds `MADBarcode` via
  `+newBarcode:input1:input2:`, joins inputs into `text`, and exposes
  `renderedImageData` (`-renderedPNGData`). Row read errors are only logged; no
  `renderError` is set. Unknown symbology returns nil from the factory, leaving
  `_drawingObject` nil; the element still carries the joined input text.
  `MADPrintPageElementBarcode` does not call the decimal-scale formatting
  overload and `MADDocumentObjectDataReferenceBarcode.fieldKey1/2` do not check
  `outputKey`; those are current boundaries, not desired contract.
- **Formula source vs evaluation:** the persisted `source`/name/type fields and
  the optional `includedInAggregateObject` relation are preserved by the store;
  layout emit writes only `formula.name` and `formula.source` (not the result/
  function/input types or the aggregate relation). Formula field-reference
  tokenization and replacement live in `MAD/Source/MADQL/MADQLDocumentAuthoring.m`
  (`MADQLFormulaTokenize`, `MADQLFormulaReplacementForNewKey`, apply-path
  reconciliation), and `CLI/Source/Commands/MADCLISourceMigration.m` has a
  `rewriteSource:errorCode:errorDetail:` resolver; `MADCLIEditingProfile` only
  imports the formula header and has no formula-token logic. No formula
  evaluator is linked into this tree; formula/chart/label-link have no drawing
  object and are refused for creation/editing by `layout kinds`/`layout apply`
  (`unsupported-element`), while their definitions stay in the document and
  emit. `MADDocumentObjectDataReference.m` falls through to the base reference
  for them; the page walk emits a text-less line of that kind.

### Grouping, paging and totals

- **SQL grouping vs report bands:** MADQL `GROUP BY` is relational and changes
  row grain (`MADQLBinding.m`; `MADQLExecutor.m` emits SQL `GROUP BY`).
  `REPORT GROUP BY` is validated and stored as presentation intent and is never
  applied relationally (`MADQLBinding.m` “REPORT GROUP BY is validated and
  annotated, never applied relationally”). Classic query groups persist as
  `RptqQueryGroup`; `RptqQuery -sortDescriptorsForDatabase:` turns them into
  sort descriptors, and `MADReportFormatter` opens/closes group bands by
  comparing raw key values per row, retaining every detail row (confirmed by
  the new grouped pagination test: 45 rows retained while group/report totals
  are computed over them).
- **Page walk:** `MADReportFormatter` sorts the pinned result table, lays out
  sections per page and records row IDs/page layout; `MADReportPageBuilder`
  walks `layoutEnumerator:pageIndex`, computes section rects (page rect with
  footer placement rules, `SectionBounds`), builds each element reference and
  drawing object, converts frames with `ElementBounds(item.frame, rect.origin)`,
  optionally draws, and wraps the element in `MADReportLineRepresentation` with
  `MADReportLineStyle`. One read transaction wraps a page. A node-scoped render
  pins the node result and refuses to borrow the root table when absent; a root
  render pins one generation for the pass.
- **Aggregates:** `MADPrintPageElementAggregate` handles FIRST/LAST in memory via
  datasource group/page/report rows; SUM/MEAN/COUNT/MIN/MAX read the cache
  through `dataForRows:column:groups:function:groupBy:error:`; exact-decimal
  parse/finite checks produce `MADReportRenderErrorAggregateValueUnrepresentable`.
  Group/page/report scope selects row IDs and group keys accordingly.

### Bounds and the eleven-column sample

- **Verified geometry:** page bounds come from `MADReportPageBuilder
  +pageBoundsForDocument:` (letter `MTPaper` default = 612×792 pt); the export
  trim box is inset 1 pt (610×790 at origin 1,1). `prepareDocumentForRender:`
  sets `reportFormatter.layoutSize` to page bounds and
  `setMarginUsingPrintableRect:trimBox`, so the export page walk's printable
  area is the 1 pt-inset trim box; section frames are
  `stored element frame + section origin`. `MADReportPageBuilder` has no
  horizontal clamping.
- **Generator:** `MADCLILayoutInterchange +tableModelForDocument:query:error:`
  uses fixed `totalWidth = 468`, `gap = 4`, `width = clamp(floor((468 - gap*(n-1))/n),
  56, 160)`, starting `x = 8`, stepping `x += width + gap`; it never checks the
  page width. `layout apply` stores supplied frames verbatim (only grows
  section height downward); `layout emit` returns the same frames.
- **Measured reproduction (11 columns):** widths clamp to 56 pt; stored/reopened
  header and detail frames are `x = 8 + 60i` for `i = 0…10`; last element is
  `x=608, width=56` (right edge 664). Rendered json-report frames add the 1 pt
  trim origin: last header frame `[609,3,56,22]`, last detail frame
  `[609,27,56,20]` (right edge 665) — 53 pt past the 612 pt page width and
  54 pt past the 611 pt trim/printable right edge. `layout verify` reports two
  `out-of-page` warnings for those last lines (and does not check margins or
  height); PDF MediaBox is `[0 0 612 792]` (one page). Applying the identical
  frames manually yields identical stored/section frames and rendered frames.
  A manually fitted layout (width 48.73, gap 4, `x = 18 + 52.73i`, right edge
  ~594 stored / 595 rendered) applies and emits with float32 rounding and
  produces zero verify diagnostics. **Conclusion:** the clipping is explained
  by the automatic table generator's fixed width/minimum-width policy combined
  with the absence of a page-fit/clamping step in generator and `layout apply`;
  the renderer faithfully draws stored frames and the PDF page box clips. It is
  not caused by the fixture data or a renderer frame transform. No correction
  was made in this pass.
- **Intent:** generated layouts should fit or report overflow explicitly;
  user-authored frames must never be repaired silently.

## Images, resources and platform coverage

- Reusing the same PNG in a page header and a detail band is represented as two
  image elements (each stores its own Blob); the detail element is rebuilt and
  its picture re-resolved per detail row. Headless output verifies the actual
  bytes: HTML embeds `data:image/png;base64,…` once per header page and per
  present detail placement; PDF Cairo embeds an image XObject; JSON-report
  emits `"image": true` (a token, not bytes). A missing image (nil) produces a
  line with no text and no image token, no HTML `<img>` and no PDF image
  without failing.
- **Platform differences found:** on Apple `MADPrintPageElementImage
  -renderedImageData` returns nil, so the HTML facsimile and json-report do not
  carry image element bytes on Apple (only the Core Graphics PDF/preview draws
  them via `drawInRect:`); headless HTML/PDF do carry them. `MADBarcode` has a
  render cache; image elements have none. Invalid/undecodable PNG bytes are
  absent on Apple (`UIImage`/`NSImage` returns nil — covered by the Apple
  invalid-image test) while headless stores the bytes verbatim: HTML embeds
  them as a data URI and PDF Cairo silently skips the failed PNG surface with
  no error. This invalid-resource refusal gap is recorded as a finding, not
  tested as desired output. JSON-report refuses non-root node export
  (`MADReportExporterJSONReport`), and HTML-flow has no image element output.
- **Uncovered in this pass:** physical iOS memory/device verification, native
  AppKit/UIKit drawing and Apple PDF rasterisation beyond the focused simulator
  tests, Windows app/engine execution (not touched; registration unchanged),
  and live provider suites (not relevant to images).

## Schema/result data flow for images and binaries

- **Unselected binary columns:** classic report SQL uses
  `MADQueryFull -SQLOnlyActiveFields:YES` → `MADQuerySelectExpressionActiveFields`
  → `MADQueryActiveQueryFields` (layout-referenced fields, aggregates, barcode
  inputs, query links, groups, plus `requiredQueryFields` propagated from a
  composing parent's outputs/links/predicates). The generated SQL therefore
  excludes unreferenced BLOB columns. A stored MADQL leaf must declare all
  schema fields as outputs (`MADCLIEditingProfile` refuses a missing field:
  `E_UNREPRESENTABLE` “A stored leaf projects all fields”), but at execution
  the same active-field projection applies: pruning the layout to `id`/`name`
  produced `SELECT "items0"."id", "items0"."name"` and refreshed two columns;
  the `payload`/`photo` BLOBs were not selected. (The all-fields path,
  `MADQuerySelectExpressionAllFields`, is used for table preview/designer
  browsing.)
- **Composition copies:** `MADOperationRefresh -refreshComposingNode:…` compiles
  the parent query against a scratch SQLite connection with each child result
  row database attached read-only (`attachReadOnlyDatabaseAtURL:asName:error:`
  under aliases `att0…`), executes the compiled SQL into the parent's result
  table, restores declared column types/scales, validates finite values and
  removes the `-composer.maddb` scratch. Only fields required by child layout or
  parent outputs/links/predicates are projected; selected binary payloads are
  copied by SQLite while non-selected ones are neither fetched nor copied. No
  Objective-C row dictionary duplicate is made.
- **Decoded image memory:** headless image objects reference the stored
  `NSData`; page/line representations are scoped to a page walk (exports wrap
  page generation in `@autoreleasepool`), and the benchmark shows bounded RSS
  as rows grow. Apple decodes per access and has no image cache; decoded page
  images stay alive with the page representation until released. Source-level
  findings are separated from the headless measurements; Apple memory was not
  measured on device.

## Query table preview (brief)

- **iOS:** tapping a query table in `MADQueryViewController` requests
  credentials (`MADOperationGetCredentials`) and opens `MADTableController`
  (`MADDesigner/Source/MTTableController.m`) with
  `MADQueryTypeSampleDataTableRange` over the single schema table (all its
  fields; not the report query joins). Page size is 255 rows (`fetchMoreRows`,
  `fetchRowAtIndex` aligned 255-row pages); `MADQuerySampleDataTableRange`
  `-getSql:` caps the non-range query at `sqlLimitClause:255`. Initial
  `viewWillAppear` fetches the first page once; rows are fetched on cell display
  when missing; the infinite-scroll `scrollViewDidScroll` fetch is commented
  out, so `hasMoreData` does not automatically load subsequent pages. The
  wishlist/doc note “~512 rows” in `docs/developers/multi-source.md` and
  `FUTURE_FEATURES.md` does not match this source (255/page).
- **macOS/WPF:** no query-builder sample-data row preview was found in
  `Mac/Source` or `Windows/App/Mad.Designer.Windows`. Their Viewer row grids for
  layout-less nodes load all rows (Mac `showRowGridForResult:` populates
  `_gridRows` from `MADDataTableFast`; WPF `SetNodeRows`/`MadReport.ToDataTable`
  materialises JSON export rows into a `DataView`). These are result views, not
  the iOS schema-table preview.

## Test baseline added in this pass

- Headless (`Linux/Tests/MADReportExporterTests.m`): element baseline text
  values/formatting/style/repeat stability, save/reopen + unsupported
  formula/label-link preservation, grouped pagination/totals/FIRST/LAST, node
  scoped duplicate aliases, image reuse/placement/missing control; existing
  `MADBarcodesTests` now compares decoded PNG pixels with an independent zint
  encode of `MAD-2026`.
- Apple (`MAD/MADTests/MADReportExporterTests.m`,
  `MADDocumentObjectDataReferenceImageTests.m`): matching text/values/save
  reopen/grouping/duplicate-alias/image-draw-placement tests and invalid image
  bytes → absent image. Apple tests do not assert HTML image embedding because
  the Apple path intentionally returns nil from `renderedImageData`.
- Opt-in benchmark harness: `scripts/bench/image_workload.py`. On the clean
  Release Linux CLI at `78393a146` (100→1000 rows, 3 measured repeats + 1
  warm-up, fresh work/home per sample, identical layout/paper): page counts
  3→30; HTML export median 125→683 ms (no image), 154→1020 ms (repeated logo),
  154→1003 ms (five distinct PNGs); PDF 132→701 ms, 330→2677 ms, 331→2694 ms;
  json-report render 122→672 ms, 152→974 ms, 152→973 ms; CSV control 45→55 ms;
  peak RSS ~49 MB refresh, ~50–51 MB HTML, ~59 MB PDF; sampled TMPDIR peak
  ~0.63 MB refresh / ~1.27 MB export; output bytes grow ~10× for HTML/PDF with
  images (e.g. repeated HTML 275,478→2,750,980; PDF 191,735→1,805,833).
  The five synthetic PNGs are small (64×64, 173 bytes each), so this measures
  placement/encode scaling rather than large distinct payload cost; fixed
  CLI/startup cost dominates the small scale, and no unsafe scale was reached
  (safety timeout/128 MB output cap not triggered). Raw samples are held in
  the private Stage 3E evidence directory.

## Open findings and proposals (not adopted)

1. **Image data on Apple formats:** `MADPrintPageElementImage -renderedImageData`
   returning nil makes image elements absent from HTML/json-report on Apple.
   Decide whether HTML/json-report should carry the stored PNG on Apple or
   whether those formats intentionally exclude rendered pictures.
2. **Invalid image policy:** headless HTML embeds arbitrary bytes and Cairo PDF
   drops undecodable PNGs silently. A validation/error decision (refuse at
   store/layout apply or at render) is needed before adding database image
   support (3E.2).
3. **Resource duplication/caching:** image bytes are duplicated per element and
   decoded/encoded per placement; barcode has a bounded cache, images do not.
   A shared resource table/cache and field-backed images are future scope.
4. **Unsupported element path:** formula/chart/label-link/whitespace return no
   drawing object yet still emit empty lines in the page walk. Decide whether
   the walk should refuse or skip them while preserving definitions.
5. **Barcode gaps:** field formatting omits declared decimal scale and
   `fieldKey1/2` ignore explicit output keys; row read errors are logged, not
   propagated as `renderError`.
6. **Eleven-column generator:** automatic table layout can exceed page bounds;
   `layout verify` warns only against page width/height with 1 pt tolerance.
   No correction was made.
7. **Client discovery drift:** WPF hardcodes export formats; iOS designer has
   whitespace but CLI interchange does not; old driver-linkage comment stale.
8. **Proposal for first vertical change:** a small static + bound text pair
   through a single value-provider/measure/draw seam (without changing schema
   or persistence), with the new characterization tests as the safety net and
   a reversible feature toggle/rollback; detailed file list, risks and
   decision comparison are in the private owner decision package.
