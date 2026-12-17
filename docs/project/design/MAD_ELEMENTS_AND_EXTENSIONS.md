# Report elements and extension boundaries

Internal engineering record for the Stage 3E.0/3E.1 discovery pass. It records
verified current behaviour at the PR #116 baseline (merge `15d871242`, engine
source unchanged from `2db9bf1f3`); it does not authorize an architecture change.
Design intent and open proposals are labelled separately from verified facts.

**Labels:** **Verified** = checked in source/tests in this tree. **Intent** =
owner's engineering principles (historical draft). **Proposal** = open option,
not adopted.

**Stage 3E.1 update (2026-12-17):** the private value-provider boundary, shared
scoped field-key/row resolution and the two barcode corrections are implemented
on branch `feat/mad-elements-3e1` (commits `eb676d111`, `f284f7554`,
`9e6a4c225`). The PR #116/#117 baseline observations in the earlier sections
remain the historical record; the "Stage 3E.1 implemented value boundary"
section below records the current behaviour, diagrams, tests and measurements.

**Stage 3E.2 update (2026-12-17):** static-image validation, the operation-scoped
private resource owner, Cairo/Apple/validation-only backend reuse, silent
corruption refusal and the corrected benchmark instrumentation are implemented
on branch `feat/mad-images-3e2`. The Stage 3E.0/3E.1 observations above remain
historical; the "Stage 3E.2 implemented image resources" section below records
the current lifecycle, source anchors, errors, backend differences, tests,
measurements, barcode prototype proposal and database-BLOB feasibility work.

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
- **Image (Stage 3E.0 baseline — superseded by Stage 3E.2):**
  `RptqDocumentElementImage` stores PNG bytes in the element Blob. Off Apple the
  model type is `NSData`: reference → `MADPrintPageElementImage.image` →
  `renderedImageData` are the stored bytes. On Apple `-image` decoded
  `UIImage`/`NSImage` from the blob on each access and `-renderedImageData`
  returned nil (the Apple PDF path drew through `drawInRect:` instead). The
  page walk asked for the image once per element placement
  (`MADPrintPageElementImage` init), and `MADReportLineRepresentation` cached
  `imageData` lazily for that line. Page representations retain their lines
  until the page is released; at this baseline there was no shared
  image-resource cache, validation was not performed for headless HTML/PDF,
  and bytes were re-decoded per placement. Barcodes differ: `MADBarcode` caches
  rendered PNG/bitmaps (`MADBarcodeCache.m` on Apple, `MADBarcodePNGCache` in
  `MADBarcode.m` off Apple), bounded at 64 MB by render key. **Stage 3E.2
  changes static images to a validated operation-scoped resource owner on every
  platform and exposes validated original PNG bytes from `renderedImageData`
  on Apple too; see the Stage 3E.2 section below.**
- **Barcode (Stage 3E.0 baseline — read-error/key corrections implemented in
  Stage 3E.1; payload rules still open):** `MADPrintPageElementBarcode` reads one
  row only when an input is field-backed, formats each input, builds `MADBarcode`
  via `+newBarcode:input1:input2:`, joins inputs into `text`, and exposes
  `renderedImageData` (`-renderedPNGData`). At this baseline row read errors
  were only logged and no `renderError` was set; Stage 3E.1 now propagates the
  explicit data error with element/page/operation context before encoding, and
  checks the persisted `outputKey`. Unknown symbology still returns nil from
  the factory, leaving `_drawingObject` nil while the element carries the joined
  input text. The Stage 3E.1 section records the current value resolution and
  the remaining decimal/locale canonical-payload policy boundary; Stage 3E.2
  adds only the private test-target prototype described below.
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

## Images, resources and platform coverage (Stage 3E.0 historical baseline)

The observations in this section describe the pre-Stage-3E.2 baseline. They are
preserved as historical findings; the current validated resource lifecycle and
platform behaviour are in the Stage 3E.2 section below.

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

1. **Image data on Apple formats (resolved in Stage 3E.2 — see below):** `MADPrintPageElementImage -renderedImageData`
   returning nil makes image elements absent from HTML/json-report on Apple.
   Decide whether HTML/json-report should carry the stored PNG on Apple or
   whether those formats intentionally exclude rendered pictures.
2. **Invalid image policy (resolved in Stage 3E.2 — see below):** headless HTML embeds arbitrary bytes and Cairo PDF
   drops undecodable PNGs silently. A validation/error decision (refuse at
   store/layout apply or at render) is needed before adding database image
   support (3E.2).
3. **Resource duplication/caching (operation-scoped reuse implemented in Stage 3E.2; persistent shared document table remains future scope):** image bytes are duplicated per element and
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

## Stage 3E.1 implemented value boundary (2026-12-17)

This section records the limited Option C implementation. The baseline sections
above remain the PR #116/#117 record; where they describe barcode field keys
ignoring `outputKey`, row-read errors being logged, or `fieldKey1/2` being built
independently, those observations are superseded for the items below. The two
barcode corrections and the private text boundary are the complete scope; schema,
persisted identifiers, public headers, factory/initializer signatures, exporters
and pagination were not changed.

### Conceptual direction (labels for roles, not shipped classes)

The first diagram names the owner's mobile-first presentation roles. Only the
existing `MADPrintPageElement` hierarchy and its text, image, aggregate, group-key
and barcode drawing objects exist; the style classes, shape/chart roles and the
provider kinds other than constant/field are future decisions.

```mermaid
classDiagram
    MADReportElement <|-- MADTextElement
    MADReportElement <|-- MADBarcodeElement
    MADReportElement <|-- MADImageElement
    MADReportElement <|-- MADShapeElement
    MADReportElement <|-- MADChartElement
    MADReportElement o-- "0..*" MADValueProvider
    MADReportElement o-- MADElementAppearance
    MADTextElement o-- MADTextStyle
    MADTextElement o-- MADValueFormatter
    MADBarcodeElement o-- MADBarcodeStyle
    MADImageElement o-- MADImageStyle
    class MADValueProvider {
        <<protocol>>
    }
```

The second diagram names the conceptual value sources. Only constant resolution
(a static literal) and field resolution (a selected-column read) are implemented
in this stage; formula, aggregate, system and resource providers are not
scaffolded. The implemented protocol is private (`MADValueProvider`, below), not
a public API.

```mermaid
classDiagram
    class MADValueProvider {
        <<protocol>>
        resolveValueInContext()
    }
    MADValueProvider <|.. MADConstantValue
    MADValueProvider <|.. MADFieldValue
    MADValueProvider <|.. MADFormulaValue
    MADValueProvider <|.. MADAggregateValue
    MADValueProvider <|.. MADSystemValue
    MADValueProvider <|.. MADResourceValue
```

### Implemented types and helpers

Actual classes in the tree after the change:

```mermaid
classDiagram
    class MADDocumentObjectDataReference
    class MADDocumentObjectDataReferenceLabelStatic
    class MADDocumentObjectDataReferenceLabelDynamic
    class MADDocumentObjectDataReferenceBarcode
    class MADPrintPageElement
    class MADPrintPageElementText
    class MADPrintPageElementTextStatic
    class MADPrintPageElementTextDynamic
    class MADPrintPageElementBarcode
    class MADPrintPageElementAggregate
    class MADPrintPageElementTextGroupKey
    class MADPrintPageElementImage
    class MADValueProvider {
        <<private protocol>>
        +resolveValueWithError(error, value) MADValueResolutionStatus
        +formattedStringForValue(value) NSString
        +valueFieldKey() NSString
    }
    class MADValueResolutionStatus {
        <<enumeration>>
        Value
        Null
        Absent
        Failure
    }
    class MADBarcode
    class MADBarcodeProtocol {
        <<protocol>>
    }
    class MADResolutionHelpers {
        <<private helpers>>
    }
    MADDocumentObjectDataReference <|-- MADDocumentObjectDataReferenceLabelStatic
    MADDocumentObjectDataReference <|-- MADDocumentObjectDataReferenceLabelDynamic
    MADDocumentObjectDataReference <|-- MADDocumentObjectDataReferenceBarcode
    MADValueProvider <|.. MADDocumentObjectDataReferenceLabelStatic : category conformance
    MADValueProvider <|.. MADDocumentObjectDataReferenceLabelDynamic : category conformance
    MADPrintPageElement <|-- MADPrintPageElementText
    MADPrintPageElement <|-- MADPrintPageElementImage
    MADPrintPageElementText <|-- MADPrintPageElementTextStatic
    MADPrintPageElementText <|-- MADPrintPageElementTextDynamic
    MADPrintPageElementText <|-- MADPrintPageElementBarcode
    MADPrintPageElementText <|-- MADPrintPageElementAggregate
    MADPrintPageElementText <|-- MADPrintPageElementTextGroupKey
    MADPrintPageElementText o-- MADDocumentObjectDataReference : weak definition
    MADPrintPageElementBarcode ..> MADDocumentObjectDataReferenceBarcode : init reads fieldKey1/2 and inputs (not retained)
    MADPrintPageElementBarcode o-- MADBarcode : encoded drawing object
    MADPrintPageElementBarcode ..> MADResolutionHelpers : one row lookup and error helper
    MADDocumentObjectDataReferenceBarcode ..> MADResolutionHelpers : shared key resolution
```

`MADResolutionHelpers` in the diagram denotes the private declarations in
`MADValueProvider.h` implemented by `MADDocumentObjectDataReference`:
`-valueFieldKeyForQueryField:`, the C function `MADResolveRowValue(...)`,
`MADPrintPageElementDataError(...)`, and the private `setRenderError:` category.
The barcode reference is not a `MADValueProvider`; it resolves its two independent
slot keys through the shared key resolver and keeps the existing static flags,
legacy fallback and optional second input. The barcode element reads the row
itself (not the reference) through `MADResolveRowValue`, using one per-row
dictionary for both slots, and retains only the encoded `MADBarcode` drawing object
and the finished string — its initializer does not store the definition reference.
Aggregate and group-key elements retain their own pre-existing resolution and
error branches, including their group/aggregate context; they are outside the
constant/field provider scope of this change.

### Source-to-role map

| Source | Role in this implementation |
|---|---|
| `MAD/Source/MADValueProvider.h` | New **private** header (project header, not imported by `MAD.h` or the Public Headers phase): `MADValueResolutionStatus`, the `MADValueProvider` protocol, private conformance categories for the two label references, shared key/row/error helper declarations and the private `setRenderError:` category. |
| `MAD/Source/MADDocumentObjectDataReference.m` | `-valueFieldKeyForQueryField:` prefers a nonempty explicit `outputKey`, otherwise the field's owning database `queryKey:table:` for the query alias and schema field name; nil when unavailable, never another node/alias/caption. `MADResolveRowValue` returns `Value`/`Null` (`[NSNull null]`)/`Absent`; no nil dictionary key. Static and dynamic providers implement resolution/formatting in category implementations on the existing references (no wrapper instance). Dynamic resolution keeps the selected-column read and preserves copy/error semantics. |
| `MAD/Source/MADPrintPageElement.m` | One shared `MADPrintPageElementResolveText` path calls the provider's raw resolution, then its separate formatting operation; both static and dynamic text initializers use it. Static formatting returns the literal verbatim; dynamic formatting keeps `formattedString:forValue:decimals:` with schema type/scale/locale. `MADPrintPageElementDataError` is shared with barcode and wraps foreign errors into `MADReportRenderErrorDomain`/`MADReportRenderErrorPageBuildFailed` with element ID, page, field and `operation=data`. |
| `MAD/Source/MADDocumentObjectDataReferenceBarcode.m` | `fieldKey1`/`fieldKey2` delegate to the shared scoped resolver; existing barcode formatting (`formattedStringForValue1/2:`) is unchanged. |
| `MAD/Source/MADPrintPageElementBarcode.m` | Computes both keys, reads the row once only when a slot is live, resolves each slot through the shared row helper, propagates a read error through `MADPrintPageElementDataError` before constructing `MADBarcode`, and otherwise keeps the existing input joining, optional second input, symbology and drawing object. |
| `MAD/Source/MADReportPageBuilder.m` | Unchanged page walk: builds each `MADDocumentObjectDataReference`, then `MADPrintPageElement`; checks `renderError`; records frame/style; no provider-kind branch. |
| `MAD/Source/MADReportLineRepresentation.m`, exporters, `RptqDocumentElement+Extras.m` | Unchanged consumers of the finished text/image and the existing element formatter. The formatter switch on `MADDataType` stays presentation-owned conversion, separate from resolution. |

### Ownership, dispatch and error boundaries

- **Loading discriminator kept:** `MADDocumentObjectDataReference +newDocumentObjectDataReference:...`
  still switches on the persisted element type, and
  `MADPrintPageElement +newDocumentObject:` still switches on the reference type.
  Those switches map persisted definitions to the existing classes; the page loop
  itself has no provider-kind switch. `MADDocumentObjectDataReferenceLabelDynamic -fieldKey`
  now delegates to the shared resolver; `MADDocumentObjectDataReferenceBarcode`
  uses the same resolver for both slots.
- **No wrapper per placement:** the reference object is the provider; tests assert
  `(id)provider == (id)reference`, runtime conformance on the existing classes,
  and only two classes directly conforming to `MADValueProvider`. No provider
  global state exists.
- **Resolution context and lifetime:** the reference already holds the weak
  datasource/query context (`datasource`, `item`, `pageIndex`, `detailRowId`).
  Resolution happens during element construction inside the page's read
  transaction. Static literals make zero reads; dynamic labels make one
  selected-column read per placement; barcode makes one whole-row read for one
  or two dynamic slots and zero for two constants. The drawing element copies the
  finished string (existing `copy` semantics); no raw value is added to a public
  line, no row is retained, and drawing/exporting a constructed line performs no
  query. A new render builds new lines/values.
- **Null/absent/failure boundary:** the existing datasource represents SQL NULL
  as `[NSNull null]` in a non-nil row dictionary; a nil row/dictionary, absent key
  or absent datasource is `Absent`; a datasource error is `Failure` with the
  underlying `NSError`. The API cannot distinguish a missing row from a missing
  column value when the datasource returns no dictionary/key; documented here
  rather than changing the database API. Text renders both `Null` and `Absent`
  as empty text (preserving historical blanks); a real read failure is never
  silently blanked.
- **Errors:** `renderError` is set before drawing/publishing; the page builder
  stops and returns the error; rendered formats reject the export, keep a
  pre-existing destination byte-for-byte and remove staging files. Barcode
  failures name the first live field key (`fieldKey1`, else `fieldKey2`), element
  identifier, page and operation; no `MADBarcode` is constructed/encoded. The
  provider contract requires `Failure` to supply a non-nil `NSError`; both current
  conformers pass the datasource read error, which `MADPrintPageElementDataError`
  wraps into the render domain.
- **Barcode intentional fixes:** an explicit composed `outputKey` now resolves
  and no alias fallback occurs when it misses (previously a composed root barcode
  produced a blank/alias-keyed payload); an actual datasource row-read error now
  fails the render before encoding (previously it was logged and the element still
  built/encoded with nil inputs). Already valid payloads, static flags, legacy
  static fallback, conversion and the optional second input are preserved.
- **Barcode payload characterization (decision pending):** a `DECIMAL(38,2)`
  `NSDecimalNumber` `10.50` currently reaches the encoder as `11` (expected
  `10.50`) because barcode conversion calls `formattedString:forValue:` without
  the source field's scale, so the default numeric `decimalCount` 0 applies
  `MADDecimalStringAtScale` at scale 0. String columns keep `10.50` and leading
  zeros (`000123`) exactly. With the element's numeric format enabled, locale
  formatting is part of the payload (observed `de_DE` → `1.234,50 €`, `en_US` →
  `$1,234.50`). These behaviours are unchanged and pinned by characterization
  tests; changing decimal payload rules (for example passing the schema decimals
  or restricting identifiers to string columns) requires a separate decision.
  NULL and empty inputs remain blank outputs without a render error.

### Adding an element without changing pagination

The page layout, measurement, grouping, page breaks and row loops in
`MADReportFormatter`/`MADReportPageBuilder` never know which provider a
presentation used. A text presentation consumes any `MADValueProvider` through
the single resolution → format path and keeps its finished string; a future image
or barcode can consume field resolution/typed values without becoming a text
label. Adding a genuinely new persisted element kind still needs the model/store
and the two loading-discriminator switches (`newDocumentObjectDataReference:` and
`newDocumentObject:`), its drawing object, line/export token spelling and
client palette/inspector work, but no branch in section paging or the page loop:
the element resolves in its initializer and exposes the existing line
representation seam (`text`, `renderedImageData`, frame/style). Formula, chart,
new aggregate/system/resource providers and database images remain future
decisions and were not scaffolded.

### Tests added (Apple XCTest + headless GNUstep)

- `MADDocumentObjectDataReferenceLabelStaticTests` (Apple/Linux): static literals
  including Unicode, empty, numeric-looking and spaced text resolve verbatim with
  zero datasource reads; literal never formatted as a number/field; provider is
  the existing reference; immutable copy and repeated draw with no requery; Apple
  `NSImage`/UIKit drawing context exercises the draw path.
- `MADDocumentObjectDataReferenceLabelDynamicTests` (Apple/Linux): raw typed
  `NSDecimalNumber` exact object (no double rounding), scaled `0.10`/high
  precision formatting, zero/empty/NULL/absent-row/absent-key/read-error statuses,
  exact selected row/column and no whole-row read, explicit `outputKey` without
  alias fallback, Unicode/date/locale formatting through the existing element
  settings, per-render snapshots, concurrent independent contexts and full
  render-error context; Apple draws repeated times into a real image context.
- `MADDocumentObjectDataReferenceBarcodeTests`, `MADPrintPageElementBarcodeTests`
  and Linux `MADBarcodeExportTests` element/export cases: both slots'
  explicit/ordinary keys, nil field safety, field/field one row read,
  static/static zero reads, static/field and field/static, optional second input,
  encoder inputs via `_drawingObject input/primaryData`, independent PNG equality,
  explicit-key miss with no alias fallback, read-error propagation with no
  `_drawingObject`/image, leading-zero/NULL/empty/decimal/locale payload
  characterization, and red-before/green-after evidence for the two authorized
  fixes (baseline failures captured privately: alias values read instead of
  composed output keys; error read still encoded and set no `renderError`).
- `MADReportExporterTests` (Apple/Linux): composed duplicate-alias document whose
  barcode slots use explicit output keys, checking JSON-report line text,
  HTML data-URI/alt text, PDF signature/image XObject and save/reopen re-export
  of the reviewed values; bounded mixed static/dynamic page-builder report at 12
  rows verifying 72 lines, 48 selected-column reads, zero whole-row reads, exact
  repeated literal/decimal placement counts and exactly two provider-conforming
  classes; real datasource read failures injected after good rows for labels and
  barcodes across `json-report`, `html`, `html-flow` and `pdf`, verifying exact
  error context, underlying error, unchanged destination sentinels and no staging
  files.
- Baseline element/export suites were re-run on both platforms. One obsolete
  Apple barcode test that pinned the old encode-after-error behavior
  (`testBarcodeElementStillBuildsWhenTheDataSourceReportsAnError`) was replaced
  by the new error-propagation tests
  (`testBarcodeElementReadErrorSetsRenderErrorBeforeEncoding` and
  `testBarcodeElementReportsTheDataSourceErrorForALiveSecondSlot`); the Linux
  suites and all other baseline element/export tests were preserved. Linux
  affected suites: `MADReportExporterTests` 66 tests/1346 checks,
  `MADBarcodeExportTests` 7/83, label reference suites 5+9, reference/aggregate/
  image/barcode suites green; Apple focused/full suites green as recorded in the
  private evidence.
- The element-level `testBarcodeElementExplicitKeyMissDoesNotFallBackToTheAliasSlot`
  check feeds resolved keys directly through its definition double, so by itself
  it is insensitive to the old key resolver; the sensitive coverage is the real
  reference check `testEachFieldKeyUsesItsExplicitComposedOutputKey` and the
  composed duplicate-alias export tests, which failed on the pre-fix code.

### Measurements (private Stage 3E.1 evidence)

Clean Release Linux CLI binaries built from the same Docker toolchain image on
the same host (`aarch64`, Linux, default US Letter paper, `en` locale): baseline
`a18496eea` SHA-256 `2a7bd923931d33b8ce857903b25be46bc066dbd1673fd2414c7bec9221d2a779`;
candidate `9e6a4c225` SHA-256 `6d21603787ec8a3f269a77bd763d8c83049ac52abb675103983cd105ccad578b`.
The bounded mixed report has 2 static + 4 dynamic placements per row (formatted
`MAD_DECIMAL(38,2)` amount repeated twice), 2 header static placements per page,
and scales 100/1000 rows (3 pages/21 pages). Each operation was warmed once per
side and measured three interleaved runs per side; JSON-report, HTML, PDF and
text output digests matched byte-for-byte between baseline and candidate and
across repeats.

| Rows | Operation | Baseline wall ms median [min–max] | Candidate wall ms median [min–max] | RSS MB base/cand | Output bytes | Pages |
|---:|---|---:|---:|---:|---:|---:|
| 100 | refresh | 52.1 [50.8–53.2] | 52.2 [51.6–53.4] | 48.9/48.9 | 0 | 3 |
| 100 | export json-report | 124.9 [123.6–125.4] | 125.0 [120.8–125.6] | 50.2/50.4 | 63,525 | 3 |
| 100 | export html | 122.5 [121.8–124.0] | 122.3 [121.2–123.6] | 50.2/50.2 | 114,056 | 3 |
| 100 | export pdf | 134.4 [134.2–136.1] | 131.5 [130.0–131.6] | 55.6/55.6 | 12,449 | 3 |
| 100 | export text (control) | 41.2 [41.2–41.2] | 41.3 [41.3–41.4] | 48.2/48.4 | 3,067 | 3 |
| 1000 | refresh | 60.4 [54.1–61.5] | 60.2 [56.4–60.5] | 49.1/48.9 | 0 | 21 |
| 1000 | export json-report | 770.3 [758.2–787.4] | 765.2 [758.1–777.7] | 51.7/51.6 | 625,305 | 21 |
| 1000 | export html | 761.6 [759.9–762.4] | 754.2 [753.1–766.9] | 51.2/51.0 | 1,132,081 | 21 |
| 1000 | export pdf | 781.5 [777.5–782.9] | 783.9 [782.2–794.2] | 56.1/56.0 | 36,186 | 21 |
| 1000 | export text (control) | 56.1 [55.9–76.9] | 55.5 [55.4–56.3] | 48.5/48.4 | 30,068 | 21 |

All median wall/CPU/RSS changes are within measurement noise (max absolute
change: wall 2.2%, CPU 0.9%, RSS 0.45%); raw samples, CPU user/sys, preparation
times and fixture/template/source SHA-256s are retained privately. The text
export control bypasses the page builder (data-half row export) and is reported
separately from the rendered paths. A whole-process malloc interposer run on the
same refresh-then-json-report workload at 100/1000 rows recorded baseline
`161401/161041` and `729708/729358`, candidate `161439/161071` and `729726/729376`
mallocs; the candidate delta (+18 to +38 calls) is within run-to-run variation
(~360 calls) and does not scale with placement count (about 606 and 6,042
placements at 100 and 1,000 rows: six per row plus two per page on the 3 and 21
pages), so there is no new wrapper allocation per cell. The separate 12-row
bounded page-builder test produces 72 lines. Apple drawing is exercised by
the simulator tests (static and dynamic repeated draws into image contexts,
composed exports), not by this headless CLI benchmark; no physical device
measurement was made.

Platform and payroll verification on the candidate head:

- macOS clean CLI build (`./Mac/build.sh --cli --no-frameworks`) and app smoke
  (`./Mac/build.sh --smoke-test --no-frameworks`) passed; `mad version --json`
  reported the candidate commit with `sourceDirty=false`.
- Apple iOS simulator `MAD` suite: 948 tests, 0 failures; Linux full build:
  135/135 test executables passed, runtime `./Linux/build.sh --verify` reported
  `MADSERVE 399 passed, 0 failed` and `MADVERIFY 53 passed, 0 failed`.
- The deterministic payroll bench on macOS clean dev provenance (candidate
  head, `--skip-madql`) at 500,000 and 1,000,000 rows matched the canonical
  `GrossCents` totals **149,998,513,733** and **299,998,064,842** in expected,
  composed, ordinary and CSV results; CSV exports were 43,781,252 and
  87,673,563 bytes. The bench's 100k-row cap skipped PDF export. Cached text
  control exports (data-half row export; bypasses the page builder) took
  17.606 s / 78,500,197 bytes / 500,003 lines and 33.680 s / 157,000,198 bytes /
  1,000,003 lines.
- Windows native engine verification from the isolated exact candidate archive
  (`f6d93d73c`; `Windows/Engine/build.ps1 -SkipToolchain` via `ssh mad`) exited
  0 with `BUILD OK - 135 executable(s), 0 failures`: 134 `MADTEST` suites,
  1,566 tests, 13 needs, 118 skips (no live provider servers), 0 failures. The
  existing ported Windows suites are older copies (for example 56 exporter and 2
  barcode-export tests); new Stage 3E.1 tests were not duplicated under
  `Windows/Engine/Tests`, and the Apple simulator and Linux suites remain the
  behavioral arbiters for them.

### Next-stage notes and open findings reconciled

- Stage 3E.1 addresses the `outputKey`/error-propagation parts of finding 5;
  decimal-scale/locale barcode payload rules remain open per the characterization
  above and need a separate owner decision.
- **Next stage:** every PDF placement and embedded resource must be counted
  independently (one placement per page walk line; resource bytes/objects are not
  the same measure as element definitions or placements). Do not compare this text
  report's CLI numbers directly with graphical/image workloads.
- Image benchmarks, image caching/optimization, new element providers, formula
  runtime, stored schema changes, UI, MCP and public command changes remain
  outside this change.

## Stage 3E.2 implemented image resources (2026-12-17)

**Scope.** Static image correctness, an operation-scoped private resource owner,
Cairo/Apple/validation-only backend reuse, explicit failure for malformed
present PNG data, the corrected benchmark and raster oracle, the focused
nullable-field/Windows/barcode-prototype work, and database-BLOB feasibility.
No public API, document format, schema, workflow, dependency, merge, tag or
release change is part of this pass.

**Review correction pass (2026-12-17).** Removed the source-identity alias memo
so a resource retains only its canonical immutable payload (identity fast path
and digest plus byte equality cover repeated/equal buffers); removed the
production `dealloc` environment diagnostics writer so normal builds ignore
`MAD_IMAGE_RESOURCE_STATS` and only an explicit Linux CMake benchmark build
(`MAD_BENCHMARK_IMAGE_RESOURCE_DIAGNOSTICS=ON`, default OFF) writes counters;
made a missing Cairo surface for a present static resource a structured
page-build failure rather than a silent blank; corrected the shared
contain-fit helper and pinned real barcode/picture matrices; added ownership,
diagnostics, missing-surface, rotating-boundary and geometry regressions. The
production timing binary and the separate benchmark-instrumented binary are
reported with distinct SHA-256 identities and matching deterministic outputs.

### Lifecycle

```mermaid
flowchart TB
    A["Stored PNG (RptqDocumentElementImage.pngData)"] --> B["Image reference -> page-builder element init"]
    B --> C{"Store lookup: canonical retained payload identity, else SHA-256 + byte equality"}
    C -- hit --> S["Existing immutable MADStaticImageResource"]
    C -- miss / placeholder / bad --> V["nil or zero length => blank placeholder; else structural PNG inspector + platform decoder"]
    V -- malformed / truncated / unsupported / unsafe --> E["MADImageResourceErrorDomain wrapped as MADReportRenderErrorPageBuildFailed"]
    V -- valid --> R["MADStaticImageResource: immutable encoded bytes, digest, pixel dimensions, decoder resource"]
    R --> L{"Bounded LRU: decoded <= 8 MiB, encoded <= 8 MiB, entries <= 32 (metadata accounted separately)"}
    L -- fits --> S
    L -- oversized for cache --> X["Uncached bypass; caller holds the resource while in use"]
    S --> D{"Backend of this operation"}
    D -- Cairo --> P["Shared cairo_image_surface_t painted per placement; Cairo embeds one XObject per surface/content (transparent PNG keeps primary + /SMask)"]
    D -- Apple --> N["One decoded UIImage/NSImage retained for native drawing; renderedImageData exposes the validated original PNG bytes"]
    D -- ValidationOnly --> H["HTML / html-flow / json-report validate with the platform decoder and retain only encoded bytes; decoded pixels released immediately"]
    E --> F["Fail page building before publication; preserve destination, reviewed generation and no staging files"]
    S --> T["Operation teardown (success, error, cancellation or document change): store released"]
    R --> T
    P --> T
    N --> T
    H --> T
```

### Source anchors

- `MAD/Source/MADImageResource.h` / `.m`: private classes and category seams;
  `MADImageResourceBackend` (`Cairo`, `Apple`, `ValidationOnly`),
  `MADInspectPNGData` (signature, chunk bounds, CRC-32, IHDR rules, dimension
  and stride overflow guards, IDAT/IEND/no-trailing check), `MADDecodeCairoResource`
  (Cairo PNG stream + expected dimensions + pixel-buffer check),
  `MADDecodeAppleResource` (ImageIO `public.png` + CGImage dimensions +
  complete copied pixel data + native wrapper), `MADStaticImageResource`
  (canonical immutable encoded payload, digest, dimensions, backend handle),
  `MADImageResourceStore -resourceForPNGData:error:` (fast identity only
  against each live resource's retained canonical payload, SHA-256 lookup
  verified byte-for-byte for distinct equal buffers, LRU
  accounting/eviction/bypass, validation-only release), and
  `-removeAllResources`. `-writeDiagnosticsIfRequested` is compiled only when
  the explicit benchmark-only `MAD_IMAGE_RESOURCE_BENCHMARK_DIAGNOSTICS`
  macro is set (Linux CMake option default OFF); normal and production builds
  contain no `MAD_IMAGE_RESOURCE_STATS` file writer and ignore that variable.
- `MAD/Source/MADReportPageBuilder.m` (`-initWithDataSource:`,
  `-imageResourceStore`, `-setImageResourceBackend:`,
  `-setImageResourceDecodedByteLimit:encodedByteLimit:entryLimit:`,
  `-buildSection:...` passes the store in the definition reference).
- `MAD/Source/MADDocumentObjectDataReference.m` (private `imageResourceStore`
  property/category; nil/empty dynamic field key returns `Absent` before
  touching the datasource — commit `7b702308a`).
- `MAD/Source/MADPrintPageElement.m` (`MADPrintPageElementImageError`,
  `-initWithDefinition:` resolves/validates once per element placement,
  `-renderedImageData` returns `staticImageResource.encodedData` on every
  platform) and `MAD/Source/MADPrintPageElement.h` (documented property).
- `MAD/Source/MADReportLineRepresentation.m` (`-staticImageResource` and
  `-staticImageElementIdentifier` seams);
  `MAD/Source/MADReportExporterPDFCairo.m` (`-drawImageSurface:pixelWidth:pixelHeight:frame:cr:`
  with uniform contain-fit `cairo_scale(cr, scale, scale)`,
  `-drawStaticImageResource:frame:pageIndex:line:cr:error:` shared surface with
  a structured missing-surface error instead of a silent blank,
  `-drawImageData:frame:cr:` isolated barcode path (also using the corrected
  contain-fit helper), `-drawPage:trim:pageIndex:cr:error:` dispatch).
- `MAD/Source/MADReportExporterHTML.m`, `MADReportExporterHTMLFlow.m`,
  `MADReportExporterJSONReport.m` (set `ValidationOnly` on the builder);
  existing HTML data-URI and json-report `"image": true` representations are
  unchanged, and raw JSON/CSV/text outputs are untouched.
- `CLI/Source/Authoring/MADCLILayoutInterchange.m` (layout emit reads
  `RptqDocumentElementImage.pngData` directly instead of casting `.image`).
- Source inventories and project membership: `Linux/cmake/MADSources.cmake`,
  `Windows/Engine/cmake/MADSources.cmake`, `MAD/MAD.xcodeproj/project.pbxproj`.
- Tests: `Linux/Tests/MADImageElementTests.m`,
  `Linux/Tests/MADReportExporterTests.m`, `Windows/Engine/Tests/MADImageElementTests.m`,
  `Windows/Engine/Tests/MADReportExporterTests.m`,
  `MAD/MADTests/MADDocumentObjectDataReferenceImageTests.m`,
  `MAD/MADTests/MADReportExporterTests.m`, `Linux/Tests/MADBarcodeExportTests.m`
  (private prototype), `scripts/bench/test_bench_pdf.py`.

### Errors, validation and backend differences

- **Private error domain** `com.everydayapps.mad.imageresource` with codes
  `UnsupportedFormat=1`, `MalformedData=2`, `TruncatedData=3`,
  `DecodeFailed=4`, `UnsafeDimensions=5`, `ResourceUnavailable=6` and
  localized descriptions/failure reasons. `MADPrintPageElementImage` wraps a validation/decoder error into
  `MADReportRenderErrorDomain` / `MADReportRenderErrorPageBuildFailed` with
  operation `"image"`, element identifier, page index, reason and
  `NSUnderlyingErrorKey`; exporters publish only after page building succeeds.
- **Placeholder vs malformed:** nil or zero-length stored bytes return nil with
  no error and remain intentional blank placeholders (no line token, no HTML
  `<img>`, no PDF draw). Present non-PNG, malformed header/chunk/CRC, truncated
  PNG (including signature-only or missing IEND), decoder failure and unsafe
  dimensions fail the affected rendered output. No error logs raw image bytes.
- **Identity and accounting:** equal bytes in independent elements share one
  resource. The fast path compares against only each live resource's retained
  canonical immutable payload; no caller-supplied alias is retained, so equal
  bytes in independently allocated buffers take the SHA-256 lookup verified
  byte-for-byte, and mutable data is snapshotted before use and never becomes
  an identity hit. Eviction removes the entry from the LRU, so an evicted
  payload is never served from identity. Every retained resource accounts
  canonical encoded bytes once, decoded stride × height bytes and fixed
  256-byte metadata; default ceilings are 8 MiB retained decoded, 8 MiB
  retained encoded and 32 entries per operation, with private initializer/test
  overrides. Content that cannot fit is decoded for the caller but bypasses
  retention (`bypassCount`), never rejected or truncated; page lines that hold
  a returned resource keep it alive until that page's teardown even if the LRU
  evicts it or it bypassed admission. The 8 MiB ceiling bounds retained cache,
  not total process memory or transient decoder allocations.
- **Cairo (Linux/Windows PDF):** retains one immutable `cairo_image_surface_t`
  (ARGB32) per unique content; equal bytes reuse the surface so Cairo's PDF
  writer emits one primary image XObject per content across pages/draws.
  Transparent images produce a primary image plus a `/SMask` mask object.
  All image drawings use the shared contain-fit helper, which computes the
  uniform fit scale and applies it to both axes and the centered translation;
  the corrected geometry is pinned against real barcode and picture frames.
  Validation-only uses the same Cairo PNG decoder, then destroys the surface.
  A present static resource whose Cairo surface is NULL fails the page with a
  structured `MADReportRenderErrorDomain` error (underlying
  `MADImageResourceErrorResourceUnavailable`) carrying element identifier,
  page index and operation `image`; a real blank placeholder stays blank.
- **Apple (UIKit/AppKit):** ImageIO decodes one `CGImage` and wraps one
  `UIImage`/`NSImage` per resource; native drawing is preserved and
  `renderedImageData` now returns the validated original PNG bytes for
  byte-consuming formats on Apple too. Validation-only decodes with ImageIO
  and releases the native wrapper immediately. The headless backend rejects an
  Apple backend request and Apple rejects a Cairo request with
  `UnsupportedFormat`.
- **Barcodes:** dynamic barcode PNGs keep their own per-placement Cairo decode
  and `MADBarcode` cache path; they are not placed in the static resource
  store, so different payloads at the same element position stay distinct.
- **Failure, concurrency and lifecycle:** the store belongs to one page builder
  / export operation and is never a singleton, persisted element field or
  global cache. Separate exports own separate stores and decoded handles.
  Failed page building or a missing required PDF surface preserves an existing
  destination and the reviewed generation, leaves no
  `.mad-export-`/`.mad-pdf-` staging file, and a corrected subsequent export
  succeeds. Store teardown (`removeAllResources` or dealloc) releases retained
  accounting/resources; caller/page-held resources stay valid until released.
  Normal builds write no environment diagnostics file; only an explicit
  separate benchmark build has the compile-time diagnostics channel.

### Tests and verification commands

- Linux focused (persistent Debug build `/tmp/mad-3e2-build`):
  `MADImageElementTests` 14 tests/447 checks, `MADReportExporterTests` 70
  tests/1468 checks, `MADPDFExportTests` 6 tests/1480 checks,
  `MADBarcodeExportTests` 8 tests/106 checks; all passed after the Stage 3E.2
  additions and review corrections (`MADImageElementTests.m` tests include
  placeholders, malformed/truncated/corrupt CRC cases, store dedup, canonical
  identity, equal-alias release, mutable snapshots, rotating 31/32/33/40
  boundaries, entry/decoded/encoded limits, eviction/accounting/high-water/
  removeAll/bypass/validation-only and environment-diagnostics isolation;
  exporter tests add missing-surface structured failure, mixed sections,
  overlap/transparency, multi-page, save/reopen, failure preservation,
  concurrency and public key/error contexts; PDF tests pin barcode/picture
  contain-fit geometry). The full
  `./Linux/build.sh` gate and runtime `./Linux/build.sh --verify` are recorded
  in the private evidence.
- Apple: `xcodebuild test -workspace Reports.xcworkspace -scheme MAD
  -destination "platform=iOS Simulator,id=<available UDID>"
  -derivedDataPath /tmp/mad-3e2-dd` — full `MADTests.xctest`: **956 tests, 0
  failures** (log `logs/apple-full-simulator-corrected.log`). Focused macOS
  native `-destination 'platform=macOS,arch=arm64'` image tests (13 image
  tests plus exporter placement = 14 tests, 0 failures) are recorded in
  `logs/apple-native-macos-focused-corrected.log`. Apple coverage includes
  validated original bytes, placeholders/malformed codes, native image reuse,
  low-limit eviction/teardown, equal-alias ownership/supported-path tests,
  environment-diagnostics isolation, HTML data URIs/json-report tokens, and
  mixed exports. Native macOS app build and `./Mac/build.sh --smoke-test`
  passed 31 checks/0 failures (`logs/mac-smoke-test-corrected.log`).
- Windows native engine (isolated archive on `ssh mad`: source archive SHA-256
  `82184c2c05161478d6903ef71ce5cc76db5540b345c35d20c8e86b50edc03701`;
  `Windows/Engine/build.ps1 -SkipToolchain`): see `logs/windows-build-2.log`
  and the platform summary below; focused tests add dynamic value/error/key
  coverage, composed barcode explicit output keys, image failure preservation
  and resource reuse/LRU/validation-only.
- Benchmark/harness: `python3 -I scripts/bench/test_bench_pdf.py` (13 tests;
  structural parser, duplicate-resource separation, fail-closed structures,
  removed/swapped/misplaced/overflow controls); image workload commands use
  clean Release baseline/candidate binaries, `--baseline-mad`, `--modes`,
  `--runs 3 --warmup 1`, `--check-efficiency`, `--keep-pdf`; PDFKit raster
  oracle compiled on demand (`scripts/bench/pdf_raster.swift`) and isolated
  RSS helper (`scripts/bench/rss_exec.c`).

### Measurements and failing-before controls

Private evidence: `perf/performance-report.md` (full 160-row paired table,
individual wall samples, CPU, RSS, output bytes, pages, placements, resource
counters; raw `samples.jsonl` for core and extended runs). Release Linux
binaries built with the same Docker toolchain image on the same aarch64 host:
baseline clean base `786b3f4076ef5631f35325a6833f95db2bbfef50` SHA-256
`6d21603787ec8a3f269a77bd763d8c83049ac52abb675103983cd105ccad578b`; corrected
production candidate Release SHA-256
`1831d63c86504fed0d39662178056b4f5b6c6490abbe3aef7ddaa1a18409e126`; separate
explicit benchmark Instrumentation Release SHA-256
`d53b867ea81b3f668807137493fca6a8fb5b01a7d229c9930a3eb984f54906cd`
(`-DMAD_BENCHMARK_IMAGE_RESOURCE_DIAGNOSTICS=ON`, used only for counters).
Production timing never sets `MAD_IMAGE_RESOURCE_STATS`; all 64 deterministic
artifact cells/ops match byte-for-byte between production and instrumented
candidates. This correction run supersedes the earlier candidate binary, whose
local evidence is retained separately.
Baseline/candidate measurements interleaved in ABBA order per cell/operation;
wall and CPU from the tiny fork/wait4 helper (`rss_exec.c`) with true child
peak RSS (a first harness run inherited the Python parent's `ru_maxrss` across
`fork`/`exec`; those initial records are retained under
`perf/initial-rss-inherited/` and were replaced after the measurement fix, not
reported as results). All reported candidate outputs passed strict structural
correctness, contain-fit geometry, content identity and resource-efficiency
assertions; baseline validation checked data/page/placement/content identity
and recorded baseline geometry as failed (baseline PDF has a real contain-fit
sizing defect and one embedded resource per placement). `none` outputs are
byte-identical between sides (refresh, json-report, html, pdf, csv).

Key paired medians (wall ms baseline → candidate [range only where useful],
RSS MB base/cand, output bytes base/cand, pages, placements, PDF primary
resources base/cand):

| Cell | Op | Wall ms base → cand | RSS MB | Bytes base → cand | Pages | Placements | PDF primary cand/base |
|---|---|---:|---:|---:|---:|---:|---:|
| none-100 | export_pdf | 129.9 → 129.8 | 55.3/55.2 | 18,253 → 18,253 | 3 | 0 | 0/0 |
| repeated-100 | export_pdf | 328.7 → 185.9 | 58.2/55.6 | 191,735 → 24,682 | 3 | 403 | 1/403 |
| distinct-100 | export_pdf | 340.1 → 186.4 | 58.2/55.7 | 192,535 → 27,094 | 3 | 403 | 5/403 |
| none-1000 | export_pdf | 716.5 → 715.0 | 55.7/55.5 | 50,227 → 50,227 | 30 | 0 | 0/0 |
| repeated-1000 | export_pdf | 2722.7 → 1247.6 | 59.3/56.2 | 1,805,833 → 110,560 | 30 | 4030 | 1/4030 |
| distinct-1000 | export_pdf | 2699.8 → 1236.9 | 59.3/56.2 | 1,813,833 → 119,953 | 30 | 4030 | 5/4030 |
| photo-1000 | export_pdf | 2727.1 → 1236.0 | 59.1/56.1 | 2,740,123 → 121,115 | 30 | 4030 | 5/4030 |
| transparent-1000 | export_pdf | 3980.9 → 1263.1 | 59.3/56.2 | 3,420,111 → 110,953 | 30 | 4030 | 1/4030 (+1 mask) |
| sizes-1000 | export_pdf | 3344.4 → 1285.9 | 60.8/56.0 | 6,614,861 → 148,119 | 67 | 4067 | 1/4067 |
| rotating-1000 | export_pdf | 18382.0 → 18912.8 | 69.0/69.1 | 13,821,866 → 13,805,039 | 38 | 40038 | 40000/40038 |
| oversized-1000 | export_pdf | 734.9 → 732.0 | 68.5/68.6 | 73,481 → 73,474 | 30 | 1 | 1/1 |

Extended-mode wall changes are mostly parity or improvement: repeated,
distinct, photo, transparent and sizes PDFs drop ~54–68% and bytes drop
~92–98%; rotating exceeds the 32-entry budget (4000/4000 or 40000/40000
placements decode/evict, 32 retained entries, retained decoded high-water
32,768 bytes, bounded 4004/40038 primary resources, 18.4 s → 18.9 s at 1000
rows) and is reported as bounded-only efficiency; oversized 1600×1400 PNG
decodes once (8,960,000 allocation high-water), bypasses retention
(`bypassCount=1`, retained decoded 0) and has PDF RSS/time parity. Controlled
31/32/33/40-entry boundary runs show zero evictions at or below 32 entries and
cyclic one-decode/one-eviction churn above it with 32,768 B retained decoded
high-water. HTML/json-report/refresh/CSV outputs remain byte-identical between
sides; HTML `ValidationOnly` adds ~0.5–1.5 MB RSS and ~0–2% time on normal
fixtures, ~6% on the 40-unique rotating HTML (validation work where the old
path performed none), and a transient decoded allocation high-water of
8,960,000 B with ~6–7 MB extra RSS on the oversized 1600×1400 HTML/JSON
validation path; that cost is the explicit validation requirement, not
hidden in resource counts. Exact individual samples and CPU user/sys medians
are in the private report.

Text-only control: the `none` mode exercises the page builder with labels and no
images; refresh, json-report, HTML, PDF and CSV outputs are byte-identical to
the baseline with unchanged timings (see table).  Exact payroll control on the
four checked-in `Samples/Reports/Payroll` portable composition documents with
their bundled SQLite sources (private `perf/payroll/result/payroll-control.json`):
refresh plus cached `json-report`, `html`, `pdf`, `csv`, `json` and `text`
exports, 3 interleaved measured runs per side after warm-up, all 24 export
SHA-256 digests match baseline and candidate (4/4 reports, 28 cells including
refresh; wall medians within noise, e.g. Payroll Exceptions HTML
1043.6 → 1074.6 ms, PDF 1064.0 → 1054.7 ms, Regional Budget Review PDF
970.9 → 966.9 ms). Cached exports are distinguished from the refresh
materialization above; this is the exact local fixture set, not the separate
massive payroll lab scale.

Failing-before controls retained in `raster/negative-controls/results.json`:
mutating a real candidate distinct PDF while keeping 5 embedded primary
resources/5 unique decoded contents/5 placements (or 5 embedded for removed)
shows the structural validator and PDFKit raster oracle reject removed
placement (4 placements; missing sample), swapped logos (content identity
mismatch; raster color mismatch) and misplaced image (geometry mismatch; raster
missing), while the good control passes. Baseline 64×64-in-20×20 output renders
at 1280×1280 (silent corruption caught by the corrected harness; candidate
renders correct 20×20 at the expected frame; baseline raster pages differ from
candidate image pages while `none` pages hash-identically). Parser limitations
(inline images, unsupported filters/colour spaces/rotation, xref streams) fail
closed rather than being reported as support.

### Barcode canonical payload prototype (private test target only)

`Linux/Tests/MADBarcodeExportTests.m` contains an isolated experimental
prototype (`MADBarcodePrototypeFormat`, `MADBarcodePrototypeFormatScaled`,
`MADBarcodePrototypeFormatSlots`) with explicit statuses `Value`, `Null`,
`Absent`, `UnsupportedType`, `InvalidNumber`, `LossyConversion`. It uses typed
values and `NSDecimalNumber` exact text, declared scale, ASCII `.` with no
grouping/currency and no implicit rounding; strings stay verbatim including
leading zeros; binary floats, booleans, dates and blobs are refused; NULL and
absent are distinct blank statuses; two slots combine independently and a
lossy/unsupported slot refuses the whole payload; locale is ignored. Tests
cover `10.50`, `0.00`, `-10.50`, high precision, 38-digit and 64-bit integers,
leading-zero strings, empty string, absent/NULL, `10.505` refusal, `10.500`
exact, unsupported types, two slots, `en_US`/`de_DE` and plural error text.

**Policy proposal (owner decision; not shipped):** keep production barcode
payloads unchanged until an explicit opt-in contract exists; canonical machine
payloads would apply only to declared data-bearing use, require typed exact
decimal conversion with declared scale and refuse lossy/unsupported types,
restrict admissible symbologies/capacity at configuration time, define
precision-conflict errors rather than rounding, document NULL/absent as blank
or error per symbology, and never silently change old documents. Existing
characterization pins the compatibility risk: production `10.50` yields `11`
and locale changes the payload; these remain unchanged and recorded as risks
pending owner policy.

### Database BLOB image feasibility (design only, no implementation)

**Constraints.** A database BLOB is an opaque binary value. Drivers, query
execution, projection, cache, composition and value resolution must not
automatically treat it as an image or decode it; no binary interpreter, GIS,
database-backed image rendering, new acquisition strategy or document-format
change is implemented in this pass.

**Storage type, semantic interpretation and presentation are separate.**
Storage is the SQLite BLOB storage class / `MADDataTypeBlob` (and legacy
`MADDataTypeImage`, which is currently read identically as opaque bytes):
`MADDatabaseResultValue.m` / `MADDatabaseSqlite3.m` (`MADSQLiteResultData`)
return `NSData` preserving exact bytes, `NSNull` for SQL NULL, and an empty
`NSData` for a zero-length BLOB (`MADDatabaseSqlite3ResultValueTests.m` pins
this). The legacy typed `databaseResultValueCast:` path requesting a SQL NULL as
Blob/Image returns an empty `NSData` through `MADSQLiteResultData` instead of
`NSNull`; the untyped row/cache path keeps storage classes distinct, while
`MADStoreReadColumn` maps a zero-length blob to nil. Any future field-backed
binary/document feature must therefore normalize and test NULL versus empty
explicitly rather than inheriting one path's ambiguity. Semantic
interpretation is explicit policy owned by a future
presentation: none/opaque, image (with fixed MIME or a MIME supplied by a
companion database field, validated as a selector rather than guessed), raster,
WKB/EWKB GIS geometry, document/archive or arbitrary binary. Automatic image
format detection would run only inside an explicitly selected image
presentation, after bounded structural/decoder validation; it must never alter
storage, cache or resolution. Presentation is a future element/provider
decision; a dynamic label bound to a BLOB currently formats `NSData` via its
description (an enormous hex string), which is unsuitable binary presentation
and must not be misconstrued as image support.

**Existing architecture fit.** The distinction fits without a generic per-row
wrapper: the SQLite reader already yields one `NSData` per selected BLOB;
`MADReportExportSource` selects only active fields (`MADQueryActiveQueryFields`)
and streams rows through `MADDataTableObjectEnumerator`
(`MADDataTableObjectEnumerator.m -currentObject` creates an `NSData` per
selected column per row, autoreleased per column), while `MADStoreReadColumn`
in the document store maps zero-length blob to nil (a NULL/empty ambiguity to
resolve before any future document-level binary property). Composition
(`MADOperationRefresh -refreshComposingNode:`) attaches child row databases
read-only and executes SQL into the parent cache: selected child blobs are
copied by SQLite, unselected blobs are neither selected nor copied; no
Objective-C row dictionary is created. Value resolution
(`MADDocumentObjectDataReference.m`, `MADReportExportSource -stringForValue:`)
treats `NSData` as opaque bytes (base64 for raw CSV/JSON/text, description for
label formatting). A future presentation element could consume the already
resolved `NSData` plus an explicit interpretation/MIME selector, using the
existing operation-scoped `MADImageResourceStore` for decoded image resources
and keeping GIS/document/arbitrary-binary interpreters out of drivers/cache;
companion MIME fields would be selected as ordinary text columns only when the
presentation declares them. No per-row abstraction or driver/cache allocation
is required beyond the value the selected column already returns.

**Empirical synthetic trace** (`blob/trace/trace.json`; candidate CLI against
a SQLite table with rows NULL, zero-length BLOB, tiny PNG, 5-byte binary with
NUL and a 4 MiB opaque BLOB, with `mime` companion field). Projection pruned
the `payload` column from all formats and cache when the layout removed its
`data-field` element: selected cache `.maddb` was 4,210,688 bytes with four
columns including `c182283682` (SQLite storage classes: NULL row1, blob length
0 row2, blob 69 row3, blob 5 row4, blob 4,194,304 row5); unselected cache
`.maddb` was 16,384 bytes with three columns and no payload column. Selected
CSV/JSON carried the full base64 bytes (5.59 MB each); text 911 bytes; HTML
9.44 MB (hex `NSData` description from the label binding, not an image);
json-report 15.03 MB (raw rows plus formatted label); PDF 16 KB. Unselected
exports were 197/1,162/324/4,003/3,448/14,136 bytes (csv/json/text/html/
json-report/pdf) with no payload bytes. Peak RSS for 4 MiB selected refresh
was 65.64 MB vs 48.77 MB unselected (+16.9 MB across the driver read, SQLite
cache bind, row projection/format/export copies; `rss_exec.c` isolated child
measurement, three runs). Composition's SQL path copies selected BLOB bytes
via SQLite into the parent scratch/result without an Objective-C row copy and
skips unselected fields; cancellation between rows in a composing node checks
the existing refresh cancellation gate, and failed/cancelled refresh leaves the
previous generation published. Bounded-memory implications: copies are at
least driver `NSData` + SQLite bind/cache bytes + per-row read `NSData` +
optional base64/description output (and decoded pixels if a future image
presentation decodes); memory must be bounded by streaming rows and the
operation resource owner rather than accumulating blobs, and huge values need
existing row/output safety limits and presentation-side decode checks.
Snapshot/offline: rows live in a pinned generation's `.maddb`; exports read
that generation offline without provider access; publication protects the
previous coherent generation on failure/cancel. Likely future document changes
for field-backed images would add an explicit field reference and
interpretation selector (fixed MIME and/or companion field) to the image
element or a new presentation element, plus query active-field propagation,
layout interchange/CLI/designer support and cache/generation schema coverage;
storage itself stays opaque SQLite BLOB and no such change is made here.

### Platform summary and remaining risks

- Linux: `./Linux/build.sh` on clean corrected head `8c8c90689` passed
  135/135 test executables (9 existing needs, 0 failures; affected suites
  `MADImageElementTests` 14 tests/447 checks, `MADReportExporterTests`
  70/1468, `MADPDFExportTests` 6/1480, `MADBarcodeExportTests` 8/106);
  `./Linux/build.sh --verify` passed `MADSERVE 399 passed, 0 failed` and
  `MADVERIFY 53 passed, 0 failed` (`logs/linux-full-build-corrected.log`,
  `logs/linux-verify-corrected.log`). Final code commit `e45579e2a` also
  passed full `./Linux/build.sh` (135/135, 9 needs, 0 failures) and
  `./Linux/build.sh --verify` (`MADSERVE 399/0`, `MADVERIFY 53/0`), plus the
  focused image/PDF/exporter suites
  (`logs/linux-full-build-final-commit.log`,
  `logs/linux-verify-final-commit.log`,
  `logs/linux-focused-final-commit.log`).
- Apple: final code commit `e45579e2a` full iOS Simulator `MADTests.xctest`
  passed 956 tests, 0 failures (`logs/apple-full-simulator-final-commit.log`;
  same result at `8c8c90689` in `logs/apple-full-simulator-corrected.log`).
  Focused native macOS image tests (13 image tests plus exporter placement =
  14 tests, 0 failures) passed at `8c8c90689`
  (`logs/apple-native-macos-focused-corrected.log`) and at final code commit
  `e45579e2a` (`logs/apple-native-macos-focused-final-commit.log`). Native
  macOS app build and `./Mac/build.sh --smoke-test` passed 31 checks/0 failures
  (`logs/mac-smoke-test-corrected.log`; final-commit rerun in
  `logs/mac-smoke-test-final-commit.log`). Physical-device memory and UI were
  not measured; SIMD/GPU backend differences are not claimed.
- Windows: isolated clean archive of `8c8c90689` (SHA-256
  `e0c3eb6368a137d1b7d67381b918359e04f5fa02b67bacc8001c1780a2ecbc2b`) on
  `ssh mad` built with cached pinned dependency libraries and
  `Windows/Engine/build.ps1 -SkipToolchain`, exiting 0 with
  `BUILD OK — 135 executable(s), 0 failures`: 134 `MADTEST` suites, 1,572
  tests, 13 needs, 118 skips (no live servers), 0 failures
  (`windows/build-8c8c90689.log`, `windows/test-summary-8c8c90689.json`).
  Final code commit `e45579e2a` (archive SHA-256
  `1dba3e4abf24f49015268022f989e5310cd992cb82878d2187de67e8128e30e9`, internal
  declaration warning fix only) also built with cached pinned dependency
  libraries via `Windows/Engine/build.ps1 -SkipToolchain`, exiting 0 with
  `BUILD OK — 135 executable(s), 0 failures`: 134 `MADTEST` suites, 1,572
  tests, 13 needs, 118 skips, 0 failures (`windows/build.log`,
  `windows/test-summary.json`); affected suites `MADReportExporterTests`
  58/0, `MADImageElementTests` 7/0, `MADPDFExportTests` 6/0,
  `MADBarcodeExportTests` 2/0,
  `MADDocumentObjectDataReferenceLabelDynamicTests` 6/0. Built `mad.exe`
  SHA-256 `52ce83c61ad96a219126e893bfdc8b388fa54d1cef17ababa37a8b6703ea5bd9`;
  affected test executable hashes are in `windows/binary-hashes.txt`.
  `C:\dev\MAD` was not modified.
- Known limits/risks: the 8 MiB/32-entry/256-byte-metadata limits bound the
  retained operation cache, not process memory; oversized/bypassed and evicted
  resources can remain alive through page-line references until the page pool
  drains, and Apple performs a transient complete-pixel validation copy separate
  from retained accounting (documented privately). Rotating content above the
  retention budget re-decodes and embeds per placement (bounded, eviction is
  efficiency-only; 32 entries/32,768 B retained decoded high-water); validation
  adds transient decode cost to HTML/json-report/html-flow (including ~6–7 MB
  RSS on the 1600×1400 oversized fixture); baseline PDF sizing defect is fixed
  and baseline/candidate PDF image pages are therefore not byte-identical.
  SIGINT termination leaves a `.mad-pdf-*.part` staging file because native
  process termination bypasses cleanup (in-process cancellation tests remain
  green; sentinel/diagnostics behavior unaffected). Production barcode payload
  canonicalization remains an owner decision; database BLOBs remain opaque with
  no field-backed image feature.
