# DESIGN_ISSUES.md

Unanswered decisions with their affected contracts, options, costs and owner. This is a
record, not a task queue. Approved decisions are recorded only with a rationale and a
link to the authoritative design; an agent never declares a preference approved, and the
owner retains the decision.

**Status key:** **Open** · **Pending owner decision** · **Resolved** · **Closed**.
Completed entries stay in a concise `## Resolved` section with links; follow
`mad-engineering-review` when the file or resolved section needs archiving
(`DESIGN_ISSUES_ARCHIVE.md` with a one-line index left here). New structured entries
use `DESIGN-NNN` IDs and the fields below; legacy text without an ID is valid legacy
material. Search existing IDs and run `python3 -I scripts/docs/check_registers.py`.

## Open

### DESIGN-001 — Barcode payload mode for existing and new documents
- **Component:** MAD barcode element / payload conversion and compatibility policy
- **Status:** Pending owner decision
- **Where:** `MAD/Source/MADDocumentObjectDataReferenceBarcode.m -formattedStringForValue1/2:`, `MAD/Source/MADPrintPageElementBarcode.m`, `Linux/Tests/MADBarcodeExportTests.m testBarcodePayloadCharacterization`, and `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` ("Barcode payload characterization (decision pending)" and [Stage 3E.2 barcode prototype and policy proposal](../design/MAD_ELEMENTS_AND_EXTENSIONS.md#barcode-canonical-payload-prototype-private-test-target-only)).
- **Evidence:** `BUG-004` records the confirmed behavior: `DECIMAL(38,2)` value `10.50` reaches the encoder as `11`; string `10.50` and leading zeros survive; enabling numeric formatting makes locale symbols part of the payload. Merged PR #119 (`6ba0385f5`) added the private `MADBarcodePrototypeFormat` test-target prototype and its [policy proposal](../design/MAD_ELEMENTS_AND_EXTENSIONS.md#barcode-canonical-payload-prototype-private-test-target-only), exercising canonical decimal text and refusal cases; it ships nothing and leaves production barcode formatting unchanged.
- **Impact:** Choosing a mode affects every encoded barcode: existing documents must not silently change payloads, machine identifiers need declared-scale exact decimals and locale independence, and unsupported/lossy values need explicit policies rather than rounding or blanking.
- **Next decision / missing proof:** Owner selects among: keep current formatting (A0); add an explicitly selected canonical machine-payload contract for new/selected elements (A1); change the global formatter (A2, breaking unless migrated); or version per-document legacy migration (A3). A1 requires declared scale, typed exact conversion, NULL/absent policy, capacity validation and refusal tests; A2/A3 need migration and compatibility costs. No preference is approved; primary behavior evidence is `BUG-004`.

### DESIGN-002 — Database BLOB interpretation and presentation boundary
- **Component:** Database drivers, query/cache value resolution, future binary presentation
- **Status:** Pending owner decision
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m`, `MAD/Source/MADDatabaseResultValue.m`, `MAD/Source/MADReportExportSource.m`, `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3ResultValueTests.m`, and `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` ([Stage 3E.2 database BLOB feasibility](../design/MAD_ELEMENTS_AND_EXTENSIONS.md#database-blob-image-feasibility-design-only-no-implementation)).
- **Evidence:** Existing tests preserve exact BLOB bytes, NULL versus zero-length BLOB and embedded NULs (`testUntypedAndCastFactoriesPreserveEmbeddedNulTextEmptyBlobAndZeroBytes`, `testUntypedFactoryKeepsNullDistinctFromEmptyTextAndBlob`); there is no automatic image/BLOB interpreter in drivers, query execution, cache or value resolution. Merged PR #119 (`6ba0385f5`) includes the [design-only feasibility notes](../design/MAD_ELEMENTS_AND_EXTENSIONS.md#database-blob-image-feasibility-design-only-no-implementation) and synthetic trace; no database-backed image runtime is implemented and BLOBs remain opaque.
- **Impact:** Treating a BLOB as an image by default would silently reinterpret opaque data, couple storage to presentation and add validation/allocation costs; leaving it opaque preserves data fidelity but means image/GIS/document presentation needs an explicit future contract and cannot infer intent.
- **Next decision / missing proof:** Decide whether future database-backed images use an explicit fixed declaration (B1), a companion MIME selector field (B2) or automatic format detection only inside an explicitly selected image presentation (B3), while keeping storage/query/cache opaque and preserving NULL versus empty semantics; decide how future GIS/raster/document interpreters plug into presentation without per-row wrappers. Add explicit tests for NULL/empty, mismatched MIME/bytes, unselected-column pruning and refusal paths before implementation; owner approval required for any feature.

### DESIGN-003 — Financial decimal legacy mappings and open migration decisions
- **Component:** MADAPI decimal binding, SQLite/SQL Server/PostgreSQL drivers, cache/documents
- **Status:** Pending owner decision
- **Where:** `MADAPI/Source/MADDatabaseDataBinding.m`, `MADSqlite3/Source/MADDatabaseSqlite3.m`, `MADTdsClient/Source/MADDatabaseSQLServer.m`, `MADPostgres/Source/MADDatabasePostgres.m`, and `docs/project/design/MAD_FINANCIAL_DECIMALS.md` §4; related fixed entry in `docs/project/registers/BUGS_FIXED.md`.
- **Evidence:** `MAD_FINANCIAL_DECIMALS.md` records the exact-decimal contract and the legacy mappings still in use (SQLite declared `NUMERIC`/`DECIMAL` and typeless columns, SQL Server `MONEY`/`SMALLMONEY`, PostgreSQL `money` remain approximate `Number`/`Float`/`Blob` mappings). Its §4 lists eight open product/migration decisions: SQLite source-local exact pushdown versus local lowering, currency rounding policy, JSON exact-decimal number tokens, SQLite REAL migration, typeless inference, legacy-publication labelling, MySQL/SQL Server non-finite float coverage and provider precision metadata. Malformed/empty/out-of-range Decimal binding now fails explicitly (existing BUGS_FIXED entry), but changing legacy mappings in place would change existing reports and caches.
- **Impact:** Existing reports keep approximate legacy semantics; any migration must be versioned, generation-aware and offline-readable without silently promoting old approximate cache values to exact Decimals. Currency formatting and JSON numeric tokens also expose cross-platform precision/consumer decisions.
- **Next decision / missing proof:** Owner decides each §4 item and approves or rejects the versioned migration proposal and format/schema change; write the acceptance tests from §3.6 before implementation. Until approved, legacy mappings stay legacy and exact operations must refuse rather than approximate.

### DESIGN-004 — Formula element print-time evaluation and legacy formula migration
- **Component:** Report layout formula elements / MADQL authoring / future print engine
- **Status:** Pending owner decision
- **Where:** `MAD/Source/rptq/autogen/RptqDocumentElementFormula.h`, `MAD/Source/MADPrintPageElement+Constructor.m` (formula case disabled), `MAD/Source/MADQL/MADQLDocumentAuthoring.m` (token-aware rewrite only), and `docs/project/design/MADQL_STAGE3D.md` §4.
- **Evidence:** Stored formula text, captions, metadata and identity are preserved across open/save/refresh/emit and compatible apply; no formula expression evaluator exists and formulas render as plain labels. Stage 3D keeps formula evaluation, print-time context and visual authoring out of scope and lists compatibility risks: token spelling, locale formatting, rounding modes and NULL display policy. The Python formula/apply suite verifies token preservation and arithmetic independently, not through a formula evaluator.
- **Impact:** Users cannot evaluate stored formulas at print time; a future evaluator must decide semantics for group state, previous-row values, page numbers, running totals, rounding/NULL display and locale without altering stored documents or silently converting report grouping to relational grouping.
- **Next decision / missing proof:** Owner decides whether to implement print-time evaluation using factored pure typed value operations (separate from SQLite execution), keep formulas emit-only, or version a migration; define test oracle and compatibility contract before implementation. No evaluator or format change is approved.

### DESIGN-005 — Generated layout overflow policy
- **Component:** CLI table layout generator / layout apply / renderer page bounds
- **Status:** Pending owner decision
- **Where:** `CLI/Source/Authoring/MADCLILayoutInterchange.m +tableModelForDocument:query:error:`, `MAD/Source/MADReportPageBuilder.m` (no horizontal clamping), and `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` ("Bounds and the eleven-column sample").
- **Evidence:** `BUG-005` records the confirmed 11-column reproduction: fixed `totalWidth = 468`, `gap = 4`, minimum width 56 pt and no page-width check produce element right edges at 664 stored / 665 rendered on a 612 pt page / 611 pt printable edge; `layout verify` reports two out-of-page warnings while the PDF clips; manually fitted frames verify cleanly. User-authored frames must never be repaired silently.
- **Impact:** Automatic layouts for wider queries can silently clip right-hand columns in printed/PDF output while CSV still contains the data; changing generator or verification behavior affects authored layouts, `layout apply`/`emit` round trips and existing documents.
- **Next decision / missing proof:** Owner chooses the generator/validation policy: fit generated tables to the page with documented geometry (for example narrower columns or page-width-aware wrapping), require/refuse explicit overflow with actionable diagnostics, or preserve current frames and make overflow a blocking error. Preserve user-authored frames verbatim. Add a regression test for the chosen policy before changing production code; primary reproducer is `BUG-005`.

### DESIGN-006 — Bounded selected-result view and live versus fixed result browsing
- **Component:** Native viewers / shared result view / export row reader
- **Status:** Pending owner decision
- **Where:** `Mac/Source/MADMacViewerViewController.m -showRowGridForResult:`, `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs SetNodeRows`, `MAD/Source/MADReportExportSource.h -rowReaderFromRow:limit:error:`, `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` ("Result view"), and `docs/project/registers/FUTURE_FEATURES.md` §6.
- **Evidence:** Source walk shows both native layout-less result grids materialize every row into memory from the current result (macOS builds an array of row dictionaries; WPF calls `ToDataTable()`), with no shared result-view protocol or explicit selected result pin; iOS is paginated and sample-table preview caps around 512 rows. Report rendering pins a generation through `MADDocumentRenderDataSource`, but row-grid browsing has no equivalent shared selected/fixed-result contract.
- **Impact:** Large results can consume memory/time proportional to row count and can change under the user when a refresh publishes a new generation; a shared bounded view would need a stable selected-result identity (live current versus fixed/pinned generation), page reads and refresh semantics.
- **Next decision / missing proof:** Owner decides whether a shared result-view protocol is warranted, whether browsing follows a fixed selected generation or the live result, and which consumer is the second native consumer required before public API; prototype bounded paging and refresh identity, then add tests. No new public API or UI is authorized by this entry.

## Resolved

_None yet._
