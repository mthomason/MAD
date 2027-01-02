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

**Stage 3E.2B update (2026-12-17):** the Stage 3E.2B assignment implements
cooperative export cancellation with operation-owned staging cleanup, the
canonical barcode payload policy with explicit legacy preservation, field-backed
PNG presentation with pre-decode admission ceilings, the small-object cache
allowance (32 base entries plus up to 128 small entries within a 1 MiB accounted
byte allowance), store revision 6, and independent document capabilities on
branch `feat/mad-elements-3e2b` from base
`1a6fa4f502eff9287ec3b944460acfd0b1f823df`. The earlier prototype and
design-only sections above are historical; the "Stage 3E.2B implemented
elements: cancellation and payload policy" section below records current
behaviour, ownership, compatibility, authoring paths and measured evidence.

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
  the datasource's typed `firstLastAggregateValueForField:...` selector (falling
  back to group/page/report rows for test doubles); SUM/MEAN/COUNT/MIN/MAX read
  the cache through `dataForRows:column:groups:function:groupBy:error:`;
  exact-decimal parse/finite checks produce
  `MADReportRenderErrorAggregateValueUnrepresentable`. Group/page/report scope
  selects row IDs and group keys accordingly. `MADDocumentRenderDataSource`
  caches typed results in a 256-entry render-local LRU keyed by generation,
  query/field/function/scope, typed ancestor group keys and ordered group
  columns, page membership and sort signature; report-scope entries are
  protected from page/group displacement within the same 256 bound. It clears
  on pin change and never stores failures. Invalid functions/scopes and
  nonnumeric SUM/AVG are refused (Enum remains accepted as integer-backed);
  text MIN/MAX use the report LSASC collation. New aggregate functions and
  native UI changes remain owner decisions in `DESIGN-012`; bounded First/Last
  and remaining exact-decimal first-evaluation costs are recorded in
  `DEBT-013`/`DEBT-014`, with near-limit AVG precision in `BUG-062`.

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

## Stage 3E.2B implemented elements: cancellation and payload policy

This section records the Stage 3E.2B implementation on branch
`feat/mad-elements-3e2b` from base `1a6fa4f502eff9287ec3b944460acfd0b1f823df`
(PR #120 merged; PR #119 `6ba0385f5583fa0176f0e854cfdf82a75b75e93b` included).
**Verified** notes below describe this branch; until the PR is merged they are
not shipped behaviour. Earlier Stage 3E.0–3E.2 sections remain the historical
record.

### Five engineering questions

1. **What problem is being solved?** Interrupted long exports could leave an
   operation's `.mad-pdf-*.part` staging file behind; legacy barcode formatting
   silently rounded declared-scale decimals (`10.50` → `11`) and varied with
   locale; database BLOBs had no explicit bounded presentation; cyclic working
   sets just above 32 small images re-decoded per placement while byte ceilings
   sat far below their limits; and large field-supplied PNGs could allocate
   full pixels before admission.
2. **Why is the boundary where it is?** Cancellation is a process/operation
   concern implemented by a scoped token checked by exporters and the shared
   writer immediately before atomic replacement; the CLI captures SIGINT/SIGTERM
   in an async-signal-safe self-pipe handler whose serial-queue reader records
   the delivered signal and cancels that token, and teardown re-raises the
   original signal. Barcode conversion is a
   presentation policy of the barcode element, not a provider or exporter
   concern. BLOB interpretation is opt-in on an image element's explicit
   `presentation = FieldPNG` and `referencesField` binding; drivers, query
   execution, caches and composition keep BLOBs opaque. Image admission lives in
   the operation-scoped `MADImageResourceStore`, before decode, using the same
   resource owner all image presentations share.
3. **What changes?** Shared export writer/exporters gain cooperative
   cancellation; the CLI handles SIGINT/SIGTERM with an async-signal-safe
   self-pipe capture handler whose serial-queue reader does no signal-context
   work and never polls `dispatch_source_get_data`; the handlers are installed
   before the operation creates any staging object;
   `MADImageResourceStore` gains pre-decode field admission and a
   byte-accounted small-object allowance; `RptqDocumentElementBarcode` gains
   `payloadMode`; `RptqDocumentElementImage` gains `presentation` and
   `referencesField`; the archive records independent capabilities
   `barcode-canonical-payload` and `field-image-png`; layout CLI, Mac designer,
   barcode/image renderers and store revision 6 support them.
4. **What invariants must hold?** Destination bytes are preserved until the
   atomic rename boundary; only this operation's owned staging path is removed;
   signal death semantics are preserved; old documents open/read unchanged and
   old elements stay on the legacy adapter until explicitly upgraded; canonical
   values are exact, locale-independent and refuse lossy/unsupported input
   rather than rounding or partially drawing; SQL NULL in a configured field
   suppresses the whole barcode; SQL NULL for a field image is blank geometry
   while zero-length/corrupt/unsupported/wrong-type/read failures are distinct
   errors; static embedded photos keep their existing oversized bypass; the
   resource cache remains bounded and operation-local; no total process memory
   cap is claimed.
5. **What evidence supports it?** Linux unit suites, CLI process scripts
   including an unmodified base reader (`1a6fa4f50`) for old-reader refusal and a
   base-binary SIGINT reproduction, paired clean Release benchmarks with
   interleaved samples and diagnostics counters, Apple simulator tests, and
   isolated Windows core tests. Exact commands, raw measurements and
   limitations are retained in the private Stage 3E.2B evidence directory;
   section "Tests and evidence (Stage 3E.2B)" below summarizes them and marks
   skipped or partial checks.

### Data Field examples

The layout interchange kind remains `data-field`; `showAs` selects presentation.
Text insertion/formatting is unchanged and is the default when `showAs` is
omitted.

| Goal | Layout element example | Result |
|---|---|---|
| Ordinary text data field | `{"kind":"data-field", "field":"i.name", "text":"[i.name]"}` or `showAs: "text"` | Existing text formatting and raw exports unchanged; a BLOB field is not reinterpreted. |
| Field-backed PNG | `{"kind":"data-field", "showAs":"image-png", "field":"i.photo", "frame":{"x":8,"y":30,"width":48,"height":48}}` | Selected binary column bytes are validated as PNG and drawn as an image per row; SQL NULL is blank; unselected BLOB columns stay unselected/pruned. |
| Static embedded image | `{"kind":"image", "data":"<base64 PNG>", ...}` | Existing static path; never subject to field admission ceilings or field lookup; `chooseImage` is hidden for field-backed images. |
| Legacy barcode | `{"kind":"barcode", "barcode":{"type":20, "field":"i.amount", "payloadMode":"legacy"}}` | Historical formatter adapter; `10.50` at scale 2 can reach the encoder as `11`; old readers open it. |
| Canonical barcode | `{"kind":"barcode", "barcode":{"type":20, "field":"i.amount", "payloadMode":"canonical"}}` | Exact typed input (`10.50` stays `10.50`); lossy/missing-scale values refuse; document requires `barcode-canonical-payload`. New barcodes default to canonical when creation omits `payloadMode`. |

Machine-payload examples verified in tests: decimal field scale 2 `10.50` →
`10.50`; scale 3 → `10.500`; exact integer `9007199254740993` → plain base ten;
string `"  A B  "`, `"000123"`, `"-10.50"`, `"Café"` stay verbatim; `10.505`
at scale 2 → `LossyConversion`; missing scale → `MissingScale`; binary float →
`UnsupportedType`; configured SQL NULL → whole symbol suppressed (no drawing
object, no error); unconfigured optional slot contributes nothing; empty total
payload → `EmptyPayload`; encoder refusal → `EncodingFailed` with the existing
`MADReportRenderOperationErrorKey = "barcode"`, element id, page index, field
key (`MADReportRenderFieldKey`) and underlying payload error. Human-readable
labels continue to use the existing formatting path independently.

### Target and implemented data flow diagrams

Target element/presentation boundary (intended architecture; presentation is
declared, never inferred from bytes):

```mermaid
flowchart LR
  DB[(SQLite / provider)] -->|selected typed column only| Row[Pinned generation row reader]
  Row --> Val[Typed value resolution / NULL preservation]
  Val --> Presenter{Element presentation}
  Presenter -->|image + embedded| Static[Static image resource owner]
  Presenter -->|image + FieldPNG + referencesField| Field[Field image resolver]
  Field -->|selected-column read| Admission[Pre-decode admission: 8 MiB encoded / 16 MiB planned pixels]
  Admission --> Store[Operation-scoped MADImageResourceStore]
  Static --> Store
  Store --> Page[Page builder / line representation]
  Page --> Exporter[PDF / HTML / JSON / accessibility]
```

Implemented Stage 3E.2B flow (actual classes and enforcement points):

```mermaid
flowchart TD
  Doc[RptqDocumentElementImage / Barcode] --> StoreR6[Store revision 6 only when a feature value is persisted]
  Doc --> Caps[ArchiveManager capabilities: field-image-png / barcode-canonical-payload]
  Caps --> Reader[Old reader prerequisites check before unpack/output]
  Doc --> Layout[CLI layout emit/apply/check + Mac inspector]
  Layout --> DataRef[MADDocumentObjectDataReference + valueFieldKeyForQueryField]
  DataRef --> PageElem[MADPrintPageElementImage / MADPrintPageElementBarcode]
  PageElem -->|FieldPNG| Read[datasource dataForRow:column:error: one read]
  Read --> Resolve[MADResolveRowValue: NULL blank; absent/wrong type/read error structured refusal]
  Resolve --> FieldStore[resourceForFieldPNGData:error:]
  FieldStore --> Inspect[MADInspectPNGData + checked stride/pixel planning before decode]
  Inspect --> Pool[MADImageResourceStore: 32 base + <=128 small entries within 1 MiB accounted bytes]
  PageElem -->|canonical| Canon[MADBarcodeCanonicalFormatValue typed exact text]
  Canon --> Encoder[MADBarcode newBarcode:input1:input2 + renderedPNGData validation]
  Canon -->|SQL NULL in configured slot| Suppress[Suppress entire symbol]
  Encoder --> Line[MADReportLineRepresentation / exporters]
  Pool --> Line
  Line --> Atomic[Export staging write -> cancellation poll -> atomic replacement]
```

### Ownership and lifetime map

| State / resource | Owner | Lifetime | Cleanup / failure behaviour |
|---|---|---|---|
| Cancellation token (`MADReportExportCancellation`) | Export/publish operation, scoped on the calling thread via `NSThread.threadDictionary` stack | Push at export start, pop on all return paths | CLI SIGINT/SIGTERM capture handler writes one byte to a self-pipe (async-signal-safe); a serial-queue reader records the first signal and calls `-cancel` (no Objective-C work in raw-signal context); writer/exporters poll; errors return `MADReportExportErrorCancelled` before rename. |
| Outer export staging path | `MADCLIReportCommands` / exporter writing to operation staging | Created for the operation, renamed into destination at commit | Cancellation/failure unlinks only the operation's owned path; no wildcard deletion; unrelated similarly named files untouched. |
| PDF exporter inner staging `.mad-pdf-<uuid>.part` | Backend exporter (`MADReportExporterPDFCairo` / Apple PDF) | Staging write until atomic replace | Unwound through normal failure path on cancellation; destination untouched before rename boundary; `SIGKILL`/power loss outside guarantee. |
| Field image bytes (`NSData`) | Datasource row read / resolved row dictionary | Autoreleased per row/column read; snapshotted by resource store on admission | No per-placement blob history; unselected BLOBs are not selected into cache/exports; no network on paging/export. |
| Validated image resource (`MADStaticImageResource`) | Operation-scoped `MADImageResourceStore` attached to the page builder / export operation | Retained LRU entry or bypassed resource while page lines live, then released with operation store | Evicted entries stay valid for existing callers until released; store `removeAllResources`/teardown releases accounting; metadata 256 B/entry + 64 B index bytes counted. |
| Page elements / line representations | Page builder and page pool | One render operation | Holds resources per placement only for that operation; does not persist decoded pixels into document or cache. |
| Store revision-6 feature columns | Document store transaction | Written when a canonical barcode/field image is saved; legacy-only writes stay revision ≤5 and skip absent columns | Failed transaction rolls back schema migration and row writes; legacy-only documents remain readable by older readers. |
| Capability prerequisites (`requirements.plist`) | 1.1 archive container (`MADArchiveManager`) | Persisted with document | Independent strings `field-image-png` and `barcode-canonical-payload`; absent/legacy documents carry no new requirement; old reader refuses required unsupported capability before extraction/output. |
| Signal disposition | CLI process | Saved when installing the capture handlers, restored before re-raise | Re-raises original `SIGINT`/`SIGTERM` with default disposition; Python/server observes signal death (`-signal`), not a fake success. |

### Adding another presenter without changing pagination

Pagination and row iteration stay in `MADReportExportSource`,
`MADDocumentRenderDataSource`, `MADReportPageBuilder` and the barcode/page
elements. A new presenter (for example a future GIS geometry or document
preview) follows the existing extension seam:

1. Persist an explicit presentation selector and any binding/identity on the
   element model; add store schema attributes only through a revision-gated,
   presence-guarded migration and keep the selector opt-in.
2. Resolve selected values through the shared field-key/row path
   (`valueFieldKeyForQueryField:`, `MADResolveRowValue`) without adding a
   per-row wrapper or changing row selection, pagination, grouping or cache
   schema.
3. Implement a `MADPrintPageElement` subclass or presentation branch that
   validates/normalizes the value before drawing, uses the operation-scoped
   resource owner for reusable content, and returns structured render errors
   with element/page/field/operation context.
4. Extend capability recording and layout interchange/CLI validation
   (`showAs`-style selector, `kind-capability` checks) plus the authoring
   inspector(s). Old readers then refuse via container requirements.
5. Exporters continue to read `MADReportLineRepresentation`; add format-specific
   rendering only where the existing protocol needs a new token (as HTML/JSON
   already do for image/barcode) rather than branching the pagination loop.

### Cooperative export cancellation (BUG-006)

`MADReportExportCancellation` and thread-local scoping live in
`MADReportExporting.h` / `MADReportExportWriter.m`. `MADReportExportErrorCancelled`
(code 11) is returned by writers/exporters when cancelled before commit. The
shared writer checks before each write/finish; Cairo and Apple PDF exporters
check before staging creation, per page, and immediately before the atomic
replace; HTML, HTML-flow, JSON, JSON-report, CSV and text exporters poll in their
row/page/finish loops. Operation-owned `MADCLIExportSignalMonitor` and
`MADCLIExportSignalState` (not a stack pointer) install `SIGINT`/`SIGTERM`
handlers with `sigaction`: the async-signal-safe capture handler only records
the delivered signal number and writes one byte to a non-blocking CLOEXEC
self-pipe; a `DISPATCH_SOURCE_TYPE_READ` serial-queue reader drains the pipe
and invokes the Objective-C state handler, which writes any test marker/delay
and records the first signal and cancels the scoped token. Installation uses
a real handler rather than `SIG_IGN` and completes synchronously before the
export reserves or creates any staging object, so a signal delivered once the
operation's staging file is visible is never discarded by an ignored
disposition or lost in a libdispatch signal-source registration window; the
reader never calls `dispatch_source_get_data`. Pipe setup checks every
CLOEXEC/non-blocking `fcntl` result; a failure closes the pipe descriptors and
leaves the monitor inactive, and a failed `sigaction` installation (or the
opt-in failure hook) restores any already-installed dispositions, cancels the
reader source, closes the pipe and leaves the original dispositions so
`SIGINT`/`SIGTERM` are never swallowed or half-installed. Teardown (`finish`)
has a single, explicit ownership transition: it waits for an in-flight reader
handler on the serial queue, masks `SIGINT`/`SIGTERM` on the calling thread
(`pthread_sigmask` is not process-wide), restores the previous dispositions
process-wide so signals arriving from then on take their normal disposition
(default signal death for the CLI, or a caller handler), atomically closes
capture and waits for capture handlers invoked on any thread to finish writing
their pipe byte before draining captured bytes (and any reader work merged
around the transition) on the serial queue, cancels the reader source and
waits on its completion group off the signal queue (guarded so `finish` never
synchronously waits on its own queue), releases the pipe descriptors only after
active handlers are quiescent, and records any signal left pending on the
calling thread across the masked transition before unblocking. A late handler
invocation that observes the closed capture state re-raises under the default
disposition without touching the pipe. The reader block retains the operation
state, so no handler work can touch expired storage. A signal delivered while
the capture handlers are active is recorded and re-raised after teardown; a
signal delivered after the disposition restoration terminates directly under
the restored disposition; either way the process observes signal death and
never reports a fake success.
Test-build-only hooks (`-DMAD_TEST_HOOKS`; never compiled into Debug/Release
production builds) can delay monitor start, handlers or teardown, inject
handler-installation or pipe `fcntl` setup failure, or write an
exclusive-create marker inside the test-owned temporary directory; the standard verification lane runs hook-free
production tests (including teardown stress and hook-inertness/strings checks)
and the opt-in instrumented build runs the injection suite through
`CLI/Tests/run-instrumented-hook-tests.sh` (lifecycle and scratch-failure
injections). The CLI removes only the operation-owned outer staging path and
re-raises the observed signal (`MADCLIReraiseExportInterrupt`, preserving
signal death status). If the publish rename already committed, the complete
destination remains and the signal is still re-raised; a post-commit signal is
never treated as a rollback; before the rename, staging is removed and the
destination stays untouched.

Atomic replacement boundary: destination is untouched until the final rename
inside `MADReportPDFReplaceFile` (or equivalent writer finish). Everything before
that point is removable staging; if cancellation is observed after staging was
created and before rename, staging is unlinked and the destination remains
byte-identical or absent. On ordinary failure the same ownership rule applies;
a retry succeeds; concurrent exports keep separate owned paths. `SIGKILL` and
other failure modes that bypass the process (power loss, external deletion)
cannot be cleaned by cooperative code and are not claimed. Backends that write
through `MADReportExportWriter` share the writer boundary; tests cover Cairo PDF,
Apple PDF writer boundary, HTML/JSON/CSV/text writer paths.

### Concurrent exports and formatter scratch isolation (BUG-009)

`MADReportPageBuilder` refreshes layout/pagination for every render, and
`MADReportFormatter` previously wrote its page-layout/page-index SQLite cache
(`*.madac`) into the document's shared `cachedFilesDirectory`. Concurrent
exports of one report therefore opened and bulk-rewrote the same SQLite cache
files from separate processes, producing SQLite lock/assertion failures and
crashes. The published result cache and generation publication are separate
and unchanged.

Formatters with an `overrideIdentifier` (preview/page-builder/printer paths)
require a private, operation-scoped `MADReportFormatterScratchCache` delegate
storing layout/index scratch under a `0700` `NSTemporaryDirectory()/mad-report-<UUID>`
directory. If that scratch cannot be created (including a previous operation's
deferred removal still unresolved), or if either the page-index or page-layout
`MADArrayCaching` database fails to initialize (`initializeDatabaseWithError:`),
the formatter records a structured `renderError`
(`MADReportRenderErrorScratchUnavailable` / `MADReportRenderErrorCacheInitializationFailed`),
leaves the page arrays empty, cleans its own scratch/deferred registry ownership,
and never initializes a cache through the shared delegate. `MADReportPageBuilder`
offers error-reporting preparation/builder forms; PDF/HTML/html-flow/json-report
exporters, `mad serve`, the UIKit preview provider and `MADCLIServe` paper
reformat propagate the failure instead of succeeding with zero pages. Normal
non-override formatting keeps the shared delegate. `MADReportPageBuilder
prepareDocumentForRender` discards the previous render's scratch, starts a fresh
scratch for the new layout, and restores the caller's `overrideIdentifier` after
`[document format]` (also on exception); CLI export and `mad serve` export
discard scratch at operation end, and formatter `dealloc` plus a thread-safe
`atexit` registry retry cleanup (a deferred removal stays registered until the
directory is gone). Persistent result cache reads, generation pins and atomic
publication still use the shared store; readers still consume only exact
reviewed generations. Verified by `run-concurrent-export-tests.py` (90/90
concurrent same-document HTML exports match the serial oracle; active scratch
directories are `0700`; synchronized cancellation leaves the survivor intact;
concurrent PDFs and pinned readers return exact generation bytes or explicit
`E_GENERATION` refusal; no staging or scratch leftovers), by
`run-scratch-failure-tests.py` (missing/unusable `TMPDIR`, opt-in injected
scratch-directory/index/layout/both/exception failures, concurrent healthy
sibling, pinned generation, interruption, serve failure/retry, deferred removal;
shared `.madac`/document/destination/unrelated files unchanged, no staging or
scratch leak, clean retry), by the separate-document control (90/90 on the
pre-fix binary and final binary; overlap peak 6 every round) and by the pre-fix
reproduction (82/90 succeeded, 6 SIGSEGV, 2 SQLite lock/assert failures on the
original binary).

### Canonical barcode payload policy (BUG-004 / DESIGN-001)

Implemented in `MADPrintPageElementBarcode.m` (`MADBarcodeCanonicalFormatValue`)
with `MADBarcodePayloadErrorDomain` codes `MissingField`, `ReadFailed`,
`MissingScale`, `UnsupportedType`, `InvalidNumber`, `LossyConversion`,
`EmptyPayload`, `EncodingFailed`. `MADDocumentObjectDataReferenceBarcode` exposes
`payloadMode`, `inputIsConfigured:`, `inputUsesStaticValue:`, `inputDataType:`
and `inputDeclaredScale:`; it has no provider authority. `MADBarcodePayloadMode`
is persisted as `payloadMode` on `RptqDocumentElementBarcode` (0 legacy, 1
canonical); missing/0 keeps the narrow legacy adapter unchanged.

Rules verified by tests:

- Strings are preserved verbatim including leading zeros, whitespace, signs
  and non-ASCII characters; no trimming or locale normalization.
- Exact integers encode in plain base ten; exact decimals use the field's
  declared scale with `0`–`9` ASCII digits, an optional leading `-`, and a `.`
  decimal point only when scale > 0 (scale 2 `10.50`; scale 3 `10.500`); no
  grouping, currency, exponent, rounding or binary-float conversion.
  `NSDecimalNumber`, exact decimal text, and non-floating exact `NSNumber`
  integers are accepted for decimal/number fields; binary floats are refused.
  Values with more fractional digits than the declared scale (for example
  `10.505` at scale 2) refuse as `LossyConversion`; negative/absent scale
  refuses as `MissingScale`.
- Unsupported types (BLOB, boolean in string, date/time, geometry, etc.) refuse
  as `UnsupportedType`; missing row column refuses `MissingField`; read/no
  datasource failure refuses `ReadFailed`; empty configured payload refuses
  `EmptyPayload`.
- Two configured slots join using the existing conventions; an unconfigured
  optional slot contributes nothing; configured SQL NULL in either slot
  suppresses the entire symbol (text `@""`, no drawing object, no error).
- The encoder result is validated by constructing the real `MADBarcode` and
  calling `renderedPNGData`; zint warnings/refusals (for example QR ECI warning
  for Japanese text under the existing wrapper) become `EncodingFailed` rather
  than a partial/misleading symbol. Symbology/capacity constraints are checked
  by the existing encoder.
- Human-readable labels remain independently formatted; scanned payload/format
  changes never flow back into text labels or raw CSV/JSON column values.

Legacy compatibility and migration: unmarked old barcodes keep the legacy
adapter (`formattedString:...` path; `10.50` → `11` observed baseline remains
pinned for explicit legacy/old documents); no new legacy formatter is added.
New barcode creation through `RptqDocumentElementBarcode+Extras` (used by Mac and
iOS authoring paths) defaults to canonical unless the layout interchange
explicitly says `payloadMode: "legacy"`. Opening/editing unrelated fields/Save
As does not silently upgrade a legacy element; `layout emit` preserves legacy
and `layout apply/check` warns (`barcode-payload-upgrade`) when an existing
legacy element id changes to canonical, including the `10.50`/`11` example.
Mac inspector offers a Payload popup (Legacy/Canonical), shows an `NSAlert`
warning with Cancel for upgrade/downgrade, and registers undo actions. The
canonical capability is independent of field-image; old readers refuse
canonical-marked documents through container prerequisites before unpacking or
writing output, while legacy-only documents remain readable by the unmodified
base binary.

XML/JSON raw exports, scanner/type mapping and ordinary text labels are
unchanged.

### Field-backed PNG presentation (DESIGN-002)

`RptqDocumentElementImage` carries `presentation` (`MADImageElementPresentation`
Embedded=0, FieldPNG=1) and `referencesField` (to-one `RptqQueryField`, inverse
`inFieldImage`). Field identity follows the shared query field binding (stable
identity; schema rename mapping updates the field and rebinding through
`RptqDocument+Extras` composition rebind). `MADQueryActiveQueryFields` includes
the image's `referencesField` for projection; table deletion/conflict checks in
`MADocument`, `MADHeadlessDocument` and `MADSQLQueryCompiler` include field-image
references; MADQL authoring/persistence reference scans/validation gate the new
column by store version/PRAGMA so legacy MADQL stores are untouched.

Rendering in `MADPrintPageElement.m`:

- Resolves field key via `valueFieldKeyForQueryField:`; resolves row value via
  `MADResolveRowValue`; performs one selected-column datasource read
  (`dataForRow:column:error:`) per placement.
- SQL NULL in the field is blank geometry, no error, no resource.
- Distinct refusals with structured `MADFieldImageErrorDomain` / underlying
  errors and render context (element identifier, page index, operation `"image"`,
  field key where available; `MADReportRenderFieldKeyErrorKey`):
  `MissingBinding` (no field binding/unresolved key), `ReadFailed` (no
  datasource or read error; preserves underlying error), `ValueAbsent`
  (configured column missing from row), `WrongType` (non-`NSData`), zero-length
  data (`MADImageResourceErrorEmptyData`), corrupt/unsupported/wrong-format PNG
  (`UnsupportedFormat`/`MalformedData`), and `UnsupportedPresentation` for
  unknown persisted values. Nothing is silently omitted; failure prevents the
  page/export from claiming success and preserves destination on export.
- Valid bytes reuse the operation-scoped `MADImageResourceStore` via
  `resourceForFieldPNGData:error:`; content dedup/validation runs once per
  distinct byte digest; Apple exposes the decoded native image and original
  bytes, Cairo/validation-only keep the validated original bytes; field images
  use the same resource store as static embedded images, and repeated field
  placements hit the validated resource without re-decoding.
- No MIME inference, URL fetch, GIS parsing, sample-row detection or arbitrary
  binary interpretation is added. Store/cache/composition/driver semantics stay
  opaque; unselected BLOBs stay unselected and absent from cache/exports; raw
  exports and text labels are unchanged; no per-placement blob history exists
  and paging/export requires no network access (cached generation reads).

DEBT-003 admission ceilings for field PNGs (engineering defaults, not measured
capacity): encoded limit `MADImageResourceFieldEncodedByteLimit = 8 MiB` checked
before PNG inspection/decode; planned combined pixel-buffer limit
`MADImageResourceFieldPixelBufferByteLimit = 16 MiB` checked after header
inspection and checked stride/pixel multiplication (`MADPlanPixelBuffers`:
Cairo stride=width*bytesPerPixel, single=stride*height, combined=single; Apple conservative
64-byte row alignment, combined=2×single for decoded buffer plus complete-pixel
validation copy; bytesPerPixel is 4 for 8-bit/lower PNGs and a conservative 8
for 16-bit PNGs (covering ImageIO 16-bit RGB/RGBA 6–8 bytes/pixel)) and before any full decode. Boundary tests cover just
below/at/above with synthetic headers and real payloads (`2048x2049` refused
before decode; `2048x2048` real solid PNG exactly 16 MiB planned admitted on
Cairo; Apple `2048x1024` real RGBA exactly 16 MiB planned (two buffers)
admitted, `2048x1023` admitted and `2048x1025` refused before decode; 16-bit
RGBA `1024x1025` refused under the conservative 8-byte/pixel plan; 1025-wide
RGBA at height 2017 refused by 64-byte Apple row alignment; Apple cached-hit
admission enforced; `8 MiB+1` encoded refused before inspection; zero-length
vs SQL NULL distinct). The same saved `2048x2048` 8-bit RGBA field report is
admitted on Cairo (one 16,777,216-byte planned buffer) and refused on Apple
(two-buffer plan 33,554,432 bytes > 16 MiB); this explicit cross-platform
acceptance difference uses the same 16 MiB threshold and changes no limit. Static embedded assets are not
subjected to field ceilings and preserve the existing oversized bypass (static
1600×1400 decodes once/8,960,000 B high-water, `bypasses=1`, retained decoded 0,
unchanged before/after); no new static-image policy is imposed. Proposed static
ceilings (documented, not imposed) remain the DEBT-003 options: 8 MiB encoded,
16 MiB planned/transient combined pixels, or an explicit owner-selected policy
with paired measurements. Driver result buffering and per-row copies remain
bounded by existing row/output safety layers; this is not a total process
memory cap.

### Store revision 6 and independent document capabilities

`MADStoreFeatureVersion = 6` adds three guarded columns on the shared
`RptqDocumentElement` table: `payloadMode`, `presentation`,
`referencesField_identifier` (plus any missing composition columns on a
lower-revision store). Migration applies only when a saved object carries a
non-default feature value or field reference; a legacy-only save never advances
revision or adds columns, and row writes skip absent revision-gated columns so
ordinary legacy edits/Save As stay old-reader readable. Open validation treats a
revision-6 store as MADQL only when `RptqMADQLProgram` exists. `MADStore`
maximum readable version is 6; unknown future versions (tested with 7) are
refused.

`MADArchiveManager` records capabilities in the 1.1 container
`requirements.plist`: existing `query-composition`, `madql-definition`,
`madql-extended`, plus independent `field-image-png`
(`MADDocumentCapabilityFieldImagePNG`) and `barcode-canonical-payload`
(`MADDocumentCapabilityCanonicalBarcode`). A document containing either/both
upgrades archive minor version to 1 and lists required capabilities (both
present independently); legacy-only documents carry no new capability. Old
readers check prerequisites before extraction/output and refuse with an
actionable capability message. `MADEngineSupportsCapability` includes both.

### Authoring paths, interaction design and parity targets

- **Mac (implemented, verified build):** `Mac/Source/MADMacDesignerViewController.m`
  adds inspector rows **Show as** (Embedded Image / Field (PNG)) and **Format:
  PNG required** for field-backed images, a **Payload** popup (Legacy (existing
  documents) / Canonical (machine payload)) with warning `NSAlert`, Cancel and
  undo; Data Field insertion for a binary field prompts **“Choose a
  presentation for this field”** with **Image (PNG)**, **Text**, **Cancel**;
  text Data Field insertion/formatting is unchanged; `chooseImage` is hidden for
  field images; non-binary selection for Image (PNG) is refused with an alert;
  controls use localized strings, tooltips and accessibility labels; duplicate
  preserves payload mode/slots/presentation/reference. Tests cover shared Mac
  model/store paths; native interaction is covered by build + smoke scripts
  (no UI automation suite for this inspector is added).
- **iOS parity target (not edited in Stage 3E.2B):** long-press/selection
  inspector in `MADDesigner/Source/MADDesignerViewController.m`
  (`selectedElementIDs`, `selectedElementViews`, toolbox presentation around
  lines 805–869 and 1019–1062) plus element insertion/picker
  `MADDesigner/Source/MADDesignerElementPickerViewController.m` (image/barcode
  cases lines 110–170 with `MTIdentifierSeguePushBarcodeLabelNew`). Target
  interaction: long-press a Data Field bound to a binary schema field →
  context action **Show as → Image (PNG)** with a localizable confirmation
  showing the existing text presentation's behavior; barcode selection shows
  **Payload → Canonical** with the same `10.50`/`11` warning sheet and Cancel;
  picking a non-binary field for Image (PNG) is disabled with explanatory
  footer; new barcode insertion creates canonical mode. Uses the shared
  `RptqDocumentElementImage.presentation/referencesField` and
  `RptqDocumentElementBarcode.payloadMode` APIs already exercised by shared
  tests, so no engine change is needed for parity.
- **WPF parity target (not edited in Stage 3E.2B):** Designer palette/commands
  in `Windows/App/Mad.Designer.Windows/ViewModels/DesignerViewModel.cs`
  (`AddDataFieldCommand`/`AddImageCommand`/`AddBarcodeCommand` around lines
  46–52, `InsertDataFieldAsync` around line 715, barcode properties around
  lines 580–630) and layout model in
  `Windows/App/Mad.Designer.Windows/Models/LayoutModel.cs`
  (`ImageContent`, `BarcodeContent`, element fields around lines 133–246).
  Target interaction: double-clicking/dragging a binary field opens the same
  **Show as → Image (PNG) / Text / Cancel** choice; selected field image shows
  **Show as** and **Format: PNG required** in the property grid; barcode
  properties add **Payload** (Legacy/Canonical) with confirmation dialog and
  undo; layout JSON must round-trip `showAs: "image-png"` and `payloadMode`
  with explicit legacy default only for old elements. Existing WPF layout
  interchange already accepts the new JSON keys through the CLI adapter; UI
  controls and localization remain future work.
- **Not changed:** database toolbox commands, scanner output interpretation,
  WPF/iOS XAML/storyboards, unrelated document revision/schema, runtime plugin
  discovery or general Designer UI rewrite.

### Tests and evidence (Stage 3E.2B)

- Linux unit suites/gates (final integrated source): `./Linux/build.sh` passed
  **135/135 test executables (0 failed, 9 needs)** on the clean rerun and
  `./Linux/build.sh --verify` passed **MADSERVE 399 passed, 0 failed** and
  **MADVERIFY 53 passed, 0 failed** in the pinned toolchain/runtime images. One
  preceding full-build attempt hit the known GNUstep parallel secure-temp-dir
  race in `MADDataTableBaseTests` (`/tmp/GNUstepSecure0`), an environment
  flake unrelated to the change that passed on rerun; both logs are retained
  privately. Affected suites
  `MADImageElementTests` (17 tests), `MADBarcodeExportTests` (10),
  `MADPDFExportTests` (10), `MADArchiveManagerTests` (19),
  `MADStoreMigrationTests` (7), `MADQLDocumentPersistenceTests` (12).
- CLI process scripts in the Linux image: `CLI/Tests/run-elements-3e2b-tests.py`
  **181 passed, 0 failed** with `--mad` candidate Release and `--old-mad`
  unmodified base `1a6fa4f50` binary (legacy-only opens/renders in old reader;
  canonical-only, field-image-only and combined documents carry independent
  capabilities and are refused by old reader before output; field image
  rendering/NULL/refusals/4 MiB/pathological/cache selected/unselected/rename/
  removal; canonical/legacy barcode via layout/CLI/export; recovery/round-trip).
  `CLI/Tests/run-export-interrupt-tests.py` against base **23 passed, 6 failed**
  (reproduces leftover `.mad-pdf-*.part` on SIGINT for existing/absent
  destination, concurrent and HTML; destination bytes unchanged), against
  candidate **29 passed, 0 failed** (ordinary failure, retry, cancellation
  after staging before commit, concurrent exports, unrelated similarly named
  files, signal-death status).
- Apple: final iOS Simulator `MADTests.xctest` **958 tests, 0 failures** at the
  updated suites (including new canonical barcode and Apple field-image tests);
  final native Mac app/framework build and smoke suite (all PASS, exit 0) and
  native `mad` CLI rebuild (`./Mac/build.sh --cli --no-frameworks`, exit 0)
  passed in isolated derived data; native macOS CLI scripts passed elements
  **155 passed, 0 failed** (old-reader checks skipped: no macOS base binary)
  and interrupt **29 passed, 0 failed**. Physical devices and Core Graphics
  raster memory are not measured.
- Windows: isolated source-built checkout `C:\dev\MAD-3e2b-cand` (initial
  archive plus final review-fix patch; `C:\dev\MAD` untouched) built with
  `Windows/Engine/build.ps1 -SkipToolchain` against cached pinned dependency
  libraries: **BUILD OK — 135 executable(s), 0 failures**; **134 `MADTEST`
  suites, 1,574 tests, 13 needs, 118 skips (no live servers), 0 failures**
  (the new compact Windows canonical barcode static/refusal test and field
  image admission/refusal test are included; `MADImageElementTests` 8 tests,
  `MADBarcodeExportTests` 3 tests, `MADQLDocumentPersistenceTests` 12 tests).
  Windows ported suites retain older coverage (DEBT-001), so Windows core
  checks are partial and reported as such. The first pre-fix Windows build
  exposed the Windows copy of the revision-6 future-version test; updated to
  revision 7 and the final build passed.
- Benchmarks: see "Measurement summary (Stage 3E.2B)" below; clean Release
  binaries, binary SHA-256 identities, warm-up plus interleaved samples and raw
  per-sample data are in the private evidence directory.

### Measurement summary (Stage 3E.2B)

Evidence binaries (clean Release builds, Linux toolchain image
`mad-linux:phase-b`): baseline `mad` at `1a6fa4f50` SHA-256
`cf63b034ea216dc76daa55db96f7af26ca664b1028e9d50adb8e7d2be082b295`; review-fixed
candidate `mad` at this branch SHA-256
`997ca89a4d03893a7cbb682bb954059813456830503168933e6c4d8a237c85cc`;
instrumented candidate (same source + `MAD_BENCHMARK_IMAGE_RESOURCE_DIAGNOSTICS=ON`,
never a production/default build) SHA-256 `55310940dda7edd3eee294a3dd550bd1795a104e79e7f3ab465c29b233dac27e`
(stored in the private evidence manifest). Production and instrumented
outputs matched byte-for-byte for every boundary cell/operation (48 output
digests across eight rotating boundary cases, `output_sha256` equal, bytes
equal); the production binary ignored `MAD_IMAGE_RESOURCE_STATS` in sentinel
tests (missing path absent, existing sentinel byte-identical).

**Small-object allowance boundaries (DEBT-004), instrumented rotating workload**
(rows 2 and 10, export_pdf; 16×16 distinct PNGs except over-budget 64×64;
counter sample for `rotating-10` export; PDF structure from `pdf-artifact`):

| Unique entries / case | Retained entries | PDF decodes | Evictions | Hits | Retained bytes high-water | Retained decoded high-water | PDF placements / primary objects / masks |
|---|---:|---:|---:|---:|---:|---:|---|
| 31 | 31 | 31 | 0 | 280 | 44,629 | 31,744 | 327 / 31 / 0 |
| 32 | 32 | 32 | 0 | 289 | 46,069 | 32,768 | 337 / 32 / 0 |
| 33 | 33 | 33 | 0 | 298 | 47,508 | 33,792 | 347 / 33 / 0 |
| 40 | 40 | 40 | 0 | 361 | 57,586 | 40,960 | 407 / 40 / 0 |
| 127 | 127 | 127 | 0 | 1,144 | 182,829 | 130,048 | 1,277 / 127 / 0 |
| 128 | 128 | 128 | 0 | 1,153 | 184,269 | 131,072 | 1,287 / 128 / 0 |
| 129 | 128 | 1,290 | 1,162 | 1 | 184,270 | 131,072 | fallback/cyclic re-decode; 128 retained |
| 128 × 64×64 (over 1 MiB accounted) | 50 (grows until budget, then LRU) | 1,280 | 1,230 | 1 | 1,044,720 (≤1,048,576 budget) | 999,424 | bounded eviction within byte allowance |

The 129-entry case falls back to the 128-entry cap and cycles every row
(1,162 evictions over the sampled rows); the over-budget 128×64×64 case stays
within **both** the 128-entry cap and the 1 MiB accounted allowance (decoded
999,424 B high-water, total retained 1,044,720 B high-water), preserving both
8 MiB retained-decoded/encoded ceilings (8,388,608 B each). 33/40 entries now
retain instead of evicting at the old 32 cap.

**Paired production Release comparison** (base `cf63b034` vs candidate
`fd4d08df`, interleaved 3 measured runs per side after 1 warm-up per cell;
rows 20 and 200; medians; outputs unchanged and byte-identical unless noted):

| Mode (200 rows) | Operation | Wall ms base → cand | CPU user ms base → cand | Peak RSS MB base → cand | Output bytes base → cand | Digest equal | PDF placements / primary / masks (candidate) |
|---|---|---:|---:|---:|---:|---|---|
| none | export_pdf | 192.9 → 195.0 | 137.4 → 140.4 | 55.4 → 55.3 | 21,801 → 21,801 | yes | 0/0/0 |
| none | export_html | 182.0 → 182.6 | 140.8 → 143.5 | 50.0 → 50.0 | 154,896 → 154,896 | yes | — |
| none | export_json_report | 182.2 → 184.9 | 142.0 → 141.5 | 50.4 → 50.6 | 109,317 → 109,317 | yes | — |
| repeated | export_pdf | 299.8 → 309.6 | 202.2 → 205.5 | 55.7 → 55.8 | 34,205 → 34,205 | yes | 806/1/0 |
| distinct | export_pdf | 299.3 → 308.8 | 199.5 → 205.2 | 55.8 → 55.9 | 37,388 → 37,388 | yes | 806/5/0 |
| photo | export_pdf | 301.7 → 309.1 | 197.2 → 204.6 | 55.8 → 55.8 | 38,550 → 38,550 | yes | 806/5/0 |
| transparent | export_pdf | 304.6 → 312.0 | 205.5 → 208.0 | 55.7 → 55.9 | 34,594 → 34,594 | yes | 806/1/1 |
| sizes | export_pdf | 309.2 → 319.4 | 200.4 → 208.0 | 55.6 → 55.8 | 43,116 → 43,116 | yes | 814/1/0 |
| rotating (40) | export_pdf | **3,674.3 → 1,264.0** | **879.6 → 768.3** | **61.4 → 57.6** | **2,750,565 → 158,874** | expected difference | **8,008 / 40 / 0** (base 8,000 primary) |
| rotating (40) | export_html | 890.5 → 910.0 | 811.0 → 824.6 | 52.7 → 52.7 | 3,269,318 → 3,269,318 | yes | — |
| rotating (40) | export_json_report | 823.5 → 833.7 | 739.6 → 759.2 | 53.6 → 53.5 | 596,425 → 596,425 | yes | — |
| oversized (1600×1400) | export_pdf | 220.0 → 220.9 | 161.3 → 156.8 | 68.3 → 68.3 | 45,755 → 45,755 | yes | 1/1/0 (static bypass preserved) |
| oversized (1600×1400) | export_html | 190.7 → 193.6 | 148.2 → 148.4 | 56.6 → 56.8 | 184,958 → 184,958 | yes | — |
| oversized (1600×1400) | export_json_report | 190.0 → 193.3 | 148.8 → 156.3 | 57.1 → 57.2 | 109,918 → 109,918 | yes | — |

(The same table for 20 rows is in `perf/paired/run/summary.json`; CSV and
refresh remained parity/byte-identical; all non-rotating PDFs kept exact
geometry and content validation. Rotating PDF is the expected corrected path:
40 unique primary image objects instead of 8,000 embedded copies per placement;
8008 placements and page count 8 are unchanged. Exact bytes, CPU system time,
workdir/tmp peaks and per-sample raw data are in the evidence directory.)

**Field-backed PNG photos (many distinct realistic photos, candidate Release +
instrumented counters):** 128 distinct 32×32 photo-like PNGs (gradient/mosaic/
noise; encoded ~3.15 KB each) in 128 rows and 1,024 rows cycling the 128
photos; detail field image one per row; cached exports:

| Rows | Operation | Wall ms | CPU user ms | Peak RSS MB | Output bytes | Field-store stats |
|---:|---|---:|---:|---:|---:|---|
| 128 | export_json_report (page build proxy) | 178.8 | 149.9 | 52.3 | 608,121 | — |
| 128 | export_html | 131.6 | 106.7 | 52.1 | 651,850 | — |
| 128 | export_pdf | 191.9 | 110.7 | 57.6 | 452,682 | 128 decodes, 0 hits/evictions, 128 entries, 968,647 B retained high-water (decoded 524,288, encoded 403,399, metadata 32,768, index 8,192); 128 PDF primary, 0 masks |
| 1024 | export_json_report (page build proxy) | 1,022.0 | 988.3 | 58.8 | 4,861,983 | — |
| 1024 | export_html | 648.9 | 610.4 | 57.9 | 5,212,637 | — |
| 1024 | export_pdf | 789.4 | 592.1 | 61.4 | 537,812 | 128 decodes, **896 hits**, 0 evictions, 128 entries, same 968,647 B retained high-water; 1,024 placements / 128 primary / 0 masks |

The 1,024-row case decodes each distinct field photo once and hits the
validated content for the remaining 896 placements; retained accounted bytes
stay under the 1 MiB small-object allowance and both 8 MiB store ceilings.
No WPF/iOS native UI benchmark was run; native UI authoring automation is
reported as pending/skipped rather than claimed. Static oversized
reference traces remain the earlier DEBT-003 1600×1400 result
(`decodedAllocationHighWaterBytes` 8,960,000 B, `bypasses=1`, retained 0) and
the paired oversized rows above confirm unchanged output/RSS.

**Correction acceptance measurements (final review-fixed binaries):**
interleaved clean-Release payroll controls at 500k/1m composed and ordinary
(`1a6fa4f50` base `cf63b034…` vs final `3321d143…`, 3 repeats after warm-up):
all runs matched expected totals (149998513733 / 299998064842 cents), row
counts and identical CSV SHA-256 across base/candidate; peak RSS matched (see
DEBT-004). Candidate CSV medians were 1.7–3.1% higher wall/CPU than base in
this small sample while refresh medians were equal/slightly faster; reported
as measured rather than claiming parity. Final instrumented field-photo runs
(128 distinct 32×32 photos across 128/512/1024 rows = 10/40/79 pages):
128 decodes each, 0/384/896 hits, 0 evictions, 128 entries; retained accounted
high-water 968,647 B PDF (decoded 524,288 B) and 444,359 B validation-only
HTML/JSON; separate process peak RSS PDF 58.0/59.7/62.0 MB, HTML
52.6/54.9/58.3 MB, JSON-report 52.6/55.5/59.3 MB. Selected vs unselected
9 MiB BLOB on final Release: selected refresh materialized the blob into the
`.maddb` (9,453,568 B, marker present; RSS 85.1–85.5 MB); cached export refused
`E_OUTPUT` encoded-limit (64.9–65.1 MB RSS, sentinel preserved, no staging);
unselected cache stayed 16,384 B without blob (RSS 48.5–49.2 MB), exported
1,968 B. Independent Apple Vision decoding of upscaled rendered barcode PNGs
read canonical `10.50` as `["10.50"]` and legacy `10.50` as `["11"]`
(no decoder dependency installed). Apple simulator suite: 959 tests, 0
failures including the field PNG boundary test.

**Admission boundaries (DEBT-003):** synthetic/real PNG tests refuse `8 MiB+1`
encoded before inspection/decode, `2048×2049` header (16,785,408 planned B)
before decode, and a real one-row-over `2048×2049` solid PNG before decode;
exactly `2048×2048` real solid PNG (16,777,216 planned B) on Cairo is admitted
at the 16 MiB ceiling; static embedded images bypass field ceilings unchanged.
Apple simulator tests (`testAppleFieldPNGAdmissionBoundariesAlignmentAndCachedHits`)
verify the real Apple path: 2048-wide RGBA 2048×1023 admitted (high-water
`2×8192×1023`), 2048×1024 exactly 16 MiB admitted (two planned buffers),
2048×1025 refused before decode with `decodeCount` 0, 16-bit RGBA 1024×1025
refused under the 8-byte/pixel plan, 1025-wide height-2017 refused by 64-byte
row alignment, and Apple cache-hit admission enforced; the same saved
2048×2048 RGBA report that Cairo admits at 16 MiB is refused on Apple
(33,554,432 combined bytes) with the identical threshold — a documented
cross-platform refusal difference, not a silent threshold change. No total
process memory cap is claimed.

### Decisions, limits and next steps

- **Approved within assignment:** canonical opt-in/default-for-new barcode
  policy with legacy adapter/upgrade warning (`DESIGN-001`/`BUG-004`);
  explicit field-backed PNG declaration B1 with independent capability
  (`DESIGN-002`); cooperative cancellation cleanup for BUG-006; 8 MiB/16 MiB
  field admission defaults; small-object allowance up to 128 entries/1 MiB
  accounted bytes (ship only if paired measurements show benefit; revert to 32
  if weak — final decision recorded after measurements).
- **Not shipped / prototype only:** none of the three Stage 3E.2B features is
  test-only; earlier Stage 3E.2 barcode prototype was removed from
  `Linux/Tests/MADBarcodeExportTests.m` and promoted into production. iOS/WPF
  authoring UI parity remains a documented target with source anchors; static
  oversized image ceiling remains documented but not imposed pending owner
  decision; private `Compressor/library` copied only in local build worktree
  (gitignored, not tracked).
- **Known limits:** `SIGKILL`/power-loss staging cannot be cleaned by the
  process; signal cleanup is claimed only for backends sharing the changed
  writer/exporter paths; legacy barcodes remain intentionally lossy until
  upgraded; canonical encoding depends on existing zint wrapper limits
  (non-ASCII ECI warning refusal); field image presentation is PNG-only with no
  MIME/GIS/URL inference and no total memory cap; Apple has transient
  complete-pixel validation copy and physical-device memory was not measured;
  Windows ported test coverage lags (DEBT-001); real macOS Data Field manual
  UI insert/cancel/save/reopen/barcode-upgrade interaction was not automated in
  this pass (CLI-generated visuals and simulator/unit/Mac smoke coverage are
  distinct evidence and not claimed as manual UI verification). `BUG-009`
  concurrent same-document cached export crash/lock failure was reproduced on
  the original binary (shared transient `.madac` layout cache) and fixed on
  this branch with operation-scoped formatter scratch isolation pending merge;
  the signal monitor lifetime was likewise corrected pending merge; neither
  fix is claimed on the unmerged base.
- **Next smallest actions:** review/merge PR after final head gates; if desired,
  owner decides static-image pre-decode ceilings from paired measurements; port
  iOS long-press inspector and WPF designer controls per anchors above; extend
  Windows ported tests toward shared coverage.
