# UI_COVERAGE.md

Authoritative inventory of user-facing product capability coverage across MAD's
engine, CLI, `serve` protocol and native applications. It records where a
capability exists (engine and interface), how far it is supported on each
platform, and where the user-facing workflow is missing, partial, unverified or
intentionally excluded.

This register is a **record**, not a task queue and not authorization to build
anything. Recording a gap does not authorize its implementation. Decide scope
through the approved queue in [`TASKS.md`](TASKS.md) and the owner's direction.

## What this register is not

| Record | Answers |
|---|---|
| [`BUGS.md`](BUGS.md) / [`BUGS_FIXED.md`](BUGS_FIXED.md) | Observed wrong or suspicious behavior with proof, and its fixed history. |
| [`TECHNICAL_DEBT.md`](TECHNICAL_DEBT.md) | Maintainability, resource-cost, duplication and test-divergence costs with a consequence. |
| [`DESIGN_ISSUES.md`](DESIGN_ISSUES.md) | Unanswered design decisions, options, costs and owners. |
| [`UI_COVERAGE.md`](UI_COVERAGE.md) | Which user-facing capabilities each surface exposes (this file). |
| [`TASKS.md`](TASKS.md) | The approved engineering queue. |
| [`TODO.md`](TODO.md) | The owner's wishlist. Never edited by agents. |
| [`ROADMAP.md`](ROADMAP.md) | Engineering sequencing. |

An unimplemented UI capability is **not automatically a defect**. Conversely, an
existing UI that silently changes or loses report meaning is a defect and is
recorded in `BUGS.md`, cross-referenced here. "Absent UI" and "wrong UI" are
different records.

Read [`../ENGINEERING_PRINCIPLES.md`](../ENGINEERING_PRINCIPLES.md) and the
[`mad-ui-coverage`](../../../.claude/skills/mad-ui-coverage/SKILL.md) skill for
the maintenance procedure required when a substantive capability changes.

## Status legend

Compact status codes are used in the matrices. **V** means identified behavioral
evidence exists (a named test or a recorded prior verification). It does not
mean a test was executed during the audit that wrote this entry: the R1.0G
initial inventory (2026-12-21) was a source-and-evidence audit without runtime
execution of application controls.

| Code | Status | Meaning |
|---|---|---|
| `V` | Verified | Supported by identified behavioral evidence (named automated test or recorded verification). |
| `I` | Implemented | Reachable code path confirmed by source inspection; no dedicated behavioral evidence reviewed for this surface. |
| `P` | Partial | A limited subset is available; the limitation is stated in the row or its detailed entry. |
| `M` | Missing | Absence established by targeted investigation in the cited source or test inventory. |
| `X` | Intentional | Documented, deliberate exclusion with a stated rationale. |
| `—` | Not applicable | The capability does not belong on this surface (for example authoring in a Viewer, or a native app on Linux). |
| `U` | Unverified | Insufficient evidence; the specific remaining investigation is named. |
| `Pr` | Proposed | The underlying product capability is not implemented and no surface exposes it; a recorded design or owner direction exists. |

Rules for honest use:

- Do not promote `I` to `V` without pointing at the evidence.
- Do not mark `M` from assumption; explain the search or source absence in the
  row note or detailed entry.
- An intentional lack of authoring in a Viewer is not a gap (`—` or `X`).
- Do not use a symbol that implies a test ran when it was only inspected.

## Surfaces

| Surface | Entry points | Notes |
|---|---|---|
| Shared engine | `MAD`, `MADSqlite3`, `MADFoundation`, `MADAPI`, drivers, exporters | Single canonical semantics; all interfaces call into it. |
| CLI (`mad`) | `CLI/Source` command registry | Runs on macOS, Linux and Windows; authoritative command surface in `docs/developers/cli.md`. |
| `serve` protocol | `CLI/Source/MADCLIServe.m` (newline-delimited JSON over stdio) | The engine boundary the Windows WPF app uses; also an automation surface. |
| iOS/iPadOS Designer | `MADDesigner/` (UIKit) with shared frameworks | Authoring surface; no `serve` dependency. |
| iOS/iPadOS Viewer | `MADDesigner/Source/MADViewerController*.m` | Viewing, refresh, print/export. Authoring is intentionally absent. |
| macOS Designer | `Mac/Source` (AppKit, `NSDocument`) with shared frameworks | Authoring surface; links frameworks directly, no `serve`. |
| macOS Viewer | `Mac/Source/MADMacViewerViewController.m` | Viewing, refresh, print/export. |
| Windows Designer | `Windows/App/Mad.Designer.Windows` (WPF) over `mad serve` | Authoring surface; engine calls go through `EngineService`. |
| Windows Viewer | `ViewerViewModel`/`ViewerView` over `mad serve` | Viewing, refresh, print/export; rendered preview is engine HTML in WebView2. |
| Linux headless | Same engine and CLI source built in the Docker toolchain | **No native Designer or Viewer exists on Linux.** Headless CLI/`serve` behavior is covered in §5.6. |

Matrices split **Designer** (authoring) from **Viewer** (viewing and output).
Rows that are authoring-only are omitted from Viewer tables rather than listed as
gaps; Viewer authoring is intentionally absent. `Engine` and `CLI` columns
appear in both tables so the row states the shared capability too.

All entries were reviewed against source revision
`bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21) unless a newer
"Last reviewed" value is recorded on the entry.

## Maintenance procedure

This is the single maintenance procedure; engineering skills reference it
instead of duplicating it.

1. **When.** Any substantive change that adds, extends, retires or materially
   alters a user-facing capability, an engine capability that could have a
   user-facing path, a platform-specific workflow, or a persistence/round-trip
   contract. Ask the five questions in §"Five questions for substantive changes".
2. **Find or create the capability row.**
   - Update the existing `UI-NNN` matrix row and, if one exists, its detailed
     entry.
   - Create a new row/entry for a new capability, after the collision check.
   - Confirm the existing row is already accurate (and update the reviewed
     revision/date if needed).
   - Or record in the PR/handoff why the operation is intentionally headless or
     internal (for example a script-only diagnostic) and therefore needs no
     row.
3. **Evidence first.** A matrix claim of `V` needs a named test or recorded
   verification; `I` needs a source location; `M` needs the searched source or
   test inventory; `U` must state what remains to investigate.
4. **Cross-link, do not duplicate.** Link the relevant `BUG-`, `DEBT-` and
   `DESIGN-` entries and the design document. If the same gap is described in
   two registers, name one primary record.
5. **Feature retirement.** When a capability, platform or workflow is retired,
   do not delete its row. Change the status to `X` (with rationale) or record
   the resolution in the Resolved coverage section and keep a one-line index, so
   historical references keep landing.
6. **Scope discipline.** A coverage gap does not expand implementation scope.
   Existing gaps are not implemented merely because they appear here.
7. **Verify.** Run `python3 -I scripts/docs/check_registers.py`,
   `python3 -I scripts/docs/check_links.py` and, when skills change,
   `python3 scripts/dev/check_mad_skills.py`. Report additions and updates in the
   handoff as required by `mad-engineering-review` and `mad-pr-workflow`.

### Five questions for substantive changes

1. Does the change introduce or extend user-facing functionality?
2. Which engine, CLI, `serve` and native surfaces expose it?
3. Is the operation usable through a legitimate, discoverable entry point?
4. Can the applicable document be saved and safely reopened with the new state?
5. Does incomplete support create a native UI coverage gap?

### Identifiers and collision check

IDs are `UI-001`, `UI-002`, … stable for the life of the row. Before allocating a
new number, run:

```sh
grep -RhoE '\bUI-[0-9]{3}\b' docs/project/registers docs/project/design .claude | sort -u
```

Assign the next unused number; reuse the existing row for an existing
capability. Never renumber. The current highest ID is listed in §"Provenance".

### Resolved coverage policy

When a gap is fully closed (or a capability intentionally retired), move the
detailed entry verbatim to the `## Resolved coverage` section at the end of this
file, with the evidence/revision that closed it, and leave a one-line index in
the relevant domain table note referencing the resolved entry (for example
`UI-064 — resolved 2026-…: see Resolved coverage`). Keep the matrix row updated
to its new status; do not silently delete history. When this file approaches
about 1,500 lines or the resolved section exceeds 50 entries, split resolved
entries to `UI_COVERAGE_ARCHIVE.md` and leave a one-line index; the current
checker does not validate this file's schema (see §"Proposed validation
extensions").

---

## 5.1 Capability matrix — Document lifecycle and data sources

Authoring surfaces. `—` in Viewer tables means the operation is viewing-only on
that surface.

| ID | Capability | Engine | CLI | serve | iOS Designer | macOS Designer | Windows Designer |
|---|---|---|---|---|---|---|---|
| UI-001 | Create a standard report from a live source connection | I | I | I | P | V | V |
| UI-002 | Create an empty or connectionless document (composition root/workspace) | I | I | I | M | I | V |
| UI-003 | Open an existing document (standard, composition, MADQL-created) | V | V | V | V | V | V |
| UI-004 | Explicit Save and Save As | I | I | I | P | V | V |
| UI-005 | Automatic-save preference | — | — | — | M | V | V |
| UI-006 | Recovery checkpoints and abandoned-session recovery | I | — | I | M | V | V |
| UI-007 | Database provider selection | I | I | I | P | V | V |
| UI-008 | Connection and credential management (per source) | I | V | I | I | V | V |
| UI-009 | Schema discovery (tables and fields) | I | V | V | I | V | V |
| UI-010 | Replace or edit a source endpoint/connection | I | I | I | U | V | V |
| UI-011 | Document information and metadata inspection | I | V | V | I | V | V |
| UI-012 | Refresh a source and publish a result generation | I | V | V | V | V | V |
| UI-013 | Multiple independent sources in one report | I | I | I | M | V | V |
| UI-014 | Document browsing, duplication, rename and deletion | — | — | — | I | — | — |

Notes: UI-001 iOS offers only the three server drivers in the new-document
driver selector (see UI-007); UI-004 iOS uses `UIDocument` autosave to the
opened file without an explicit Save As workflow (see UI-004); UI-006 recovery is
implemented in the engine, exposed by macOS/Windows and `serve`; the CLI exposes
it only through `serve` (there is no standalone CLI recovery command). UI-010
iOS connection editing is unverified (see detailed investigation in UI-010
notes; only the creation flow is confirmed). UI-013 is authored through
compositions (§5.3) and MADQL documents (§5.2).

### Detailed entries for document and source gaps

#### UI-004 — iOS document saving relies on `UIDocument` autosave; no explicit Save As or recovery checkpoints

- **Capability:** Explicit Save and Save As (and recovery protection of unsaved work).
- **User-facing purpose:** Let a user decide when an edited report is persisted, keep the original safe when saving elsewhere, and recover unsaved edits after termination.
- **Underlying engine support:** Engine supports explicit write (`MADHeadlessDocument -writeToURL:reproducible:error:`), safe replacement and durable recovery checkpoints (`MADDocumentRecoveryStore`) with isolated sessions and adopt/discard. CLI authoring writes new files and never edits input in place; `serve` implements the recovery lifecycle (`recovery-list`, `recovery-checkpoint`, `recovery-recover`, `recovery-adopt`, `recovery-discard`, `recovery-close`).
- **Platform coverage:** iOS Designer `P` (edits persist through `MADocument` as a `UIDocument` subclass; `saveToURL:`/`autosaveWithCompletionHandler:` override the file-wrapper model to archive the portable store; many edit paths call `[document autosaveWithCompletionHandler:]`). The file explorer provides Rename, Duplicate, Move, Delete, Share, and a new-document prompt; no Save or Save As command/button was found in the editing UI. macOS `V` (Save, Save As, Rename, Save a Copy, external-change refusal, autosave preference; smoke save-identity/correction suites). Windows `V` (File menu Save/Save As Ctrl+S/Ctrl+Shift+S, explicit save path, autosave preference, recovery offer; `DocumentViewModelTests` `SaveAs_WritesCopy_AndUpdatesFilePath`, `RecoverySessionTests`). `serve` `I` (writes a new document; a dirty in-memory iOS developer document cannot be saved through `serve` and is refused).
- **User-accessible interface (existing entry points):** iOS explorer actions (`MADExplorerController+DocumentActions.m`: Add, Rename, Duplicate, Delete, Move, Share); `MADocument` autosave calls in design/query edit paths. macOS `MADMacAppDelegate` File menu; Windows `MainWindow.xaml` File menu.
- **Persistence and round-trip support:** Engine save/round-trip is covered by archive/repository tests; iOS persistence delegates to the same store archive. Whether iOS autosave keeps a durable pre-commit recovery copy when the app is killed mid-edit is not provided by the engine recovery store (no `MADDocumentRecoveryStore` use in `MADDesigner/Source`).
- **Existing behavioral verification:** macOS smoke save-identity/correction suites (`Mac/Tests/MADMacSmokeTest.m`); iOS `MADOrdinaryReportTests` cover `saveAsRebindsIdentityAndKeepsOriginalVerified` through the shared execution model, not the UIKit explorer UI; iOS `MADDesignerUITests` do not exercise saving.
- **Missing user workflows:** Explicit Save/Save As on iOS; a visible save-state control; iOS recovery checkpoints and an abandoned-session offer; iOS autosave opt-out preference (edits auto-save to the opened file by app code).
- **Remaining limitations:** Engine policy says explicit save and Save As and that automatic saving to the original requires an explicit preference or application policy. The iOS `UIDocument` behaviour is an application policy that predates the recovery store; it is recorded here rather than changed (no implementation is authorized by this entry).
- **Related defects and design decisions:** `docs/project/design/MAD_DOCUMENT_LIFECYCLE.md` (recovery update and limits); `DESIGN-010` (UIKit result trust boundary); BUG-025/034/036 (AppKit save defects, fixed).
- **Source and test references:** `MADDesigner/Source/MADExplorerController+DocumentActions.m` (`actionDuplicate:`, `actionRename:`, `actionMove`/download); `MAD/Source/MADocument.m:1051-1354` (`saveToURL:`, `autosaveWithCompletionHandler:`), `:1463-1464`; `Mac/Source/MADMacAppDelegate.m:188-207`; `Windows/App/Mad.Designer.Windows/MainWindow.xaml:23-63`; `Mac/Tests/MADMacSmokeTest.m` save-identity/correction suites; `Windows/App/Mad.Designer.Windows.Tests/RecoverySessionTests.cs`.
- **Proposed acceptance evidence:** A hosted iOS test showing a saved edit round-trips and an explicit Save As creates a new file while preserving the original; a recovery test that kills/abandons an editing session and offers recovery; a documented decision on whether iOS adopts the shared recovery store and explicit Save/Save As.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-007 — Database provider selection differs between iOS and the desktop apps

- **Capability:** Database provider selection when creating a report.
- **User-facing purpose:** Let a user pick SQLite or a server provider and enter its connection details.
- **Underlying engine support:** `MADDatabaseConnection` constructors and drivers exist for SQLite, MySQL, SQL Server (TDS) and PostgreSQL across the headless builds; driver selection in `MADDatabaseDriverRegistry`.
- **Platform coverage:** iOS Designer `P`: `MADDriverSelectorController` has exactly three rows — MySQL, SQL Server/TDS, PostgreSQL — and instantiates the generic connection controller; no SQLite file picker or empty-document option is offered in the new-document flow. macOS `V`: connection window offers SQLite, MySQL, Microsoft SQL Server, PostgreSQL (`MADMacConnectionWindowController.m:199-204`); smoke Data Source & Connection UX verifies driver-specific forms and SQLite sibling resolution. Windows `V`: `ConnectionWindow.xaml` offers SQLite, MySQL, SQL Server, PostgreSQL; `ConnectionWindowViewModelTests`/`SmokeTests` exercise SQLite creation; `ConnectionWindowViewModel` defaults ports per driver. CLI `I`: `mad create NEW --driver sqlite3|mysql|postgres|sqlserver` (also `--empty`); `serve` `I`: `create`/`test-connection`/`connection`.
- **User-accessible interface:** iOS New Document (explorer + driver selector); macOS File > New… chooser and connection window; Windows File > New Document + connection window; CLI `create`.
- **Persistence and round-trip support:** Connection rows are stored in the document store and re-created on reopen; credentials live outside the document (Keychain / Windows credential store / CLI credential commands).
- **Existing behavioral verification:** Windows `SmokeTests NewDocument_FromSqlite_AppliesSqlDesignsRefreshesAndExports`, `ConnectionWindowViewModelTests`; macOS smoke Data Source & Connection UX suite; CLI `run-cli-tests.sh`/`run-live-tests.sh` (live suites skip without servers); iOS create-document operation tests are shared framework tests (`MADOperationCreateDocument*Tests`) not simulator UI tests.
- **Missing user workflows:** iOS cannot create a report from a local SQLite file (the common offline/sample path) or create an empty document, even though the engine supports both.
- **Remaining limitations:** Server connectivity on iOS depends on the bundled MySQL/FreeTDS/Postgres libraries; live provider verification on iOS was not reviewed here.
- **Related defects and design decisions:** `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` (iOS does not author compositions); `MAD_FORMAT.md` for drivers; no open design issue dedicated to the iOS provider list.
- **Source and test references:** `MADDesigner/Source/MADDriverSelectorController.m:67-95` (`numberOfRowsInSection` returns 3), `:123-139`; `Mac/Source/MADMacConnectionWindowController.m:199-209`; `Windows/App/Mad.Designer.Windows/Views/ConnectionWindow.xaml:39-45`; `CLI/Source/Commands/MADCLIAuthoringCommands.m` (`create` options).
- **Proposed acceptance evidence:** A product decision on whether iOS should expose SQLite/empty creation; if yes, a simulator test creating a SQLite-backed report from an imported file and reopening it.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-010 — Editing an existing source's connection is verified on desktop, unverified on iOS

- **Capability:** Replace or edit a source endpoint/connection.
- **User-facing purpose:** Correct a moved/missing database or change host/database/credentials without rebuilding the report; preserve offline results of unchanged sources.
- **Underlying engine support:** `MADDatabaseConnection` editing writes the store row; session overrides stay transient; `apply-connection` (serve/CLI) edits a persisted connection and reports `published: false` for session-only rows; macOS Locate File/recovery flow.
- **Platform coverage:** macOS `V` (Database Connection… menu, per-source connection button, Locate File for missing SQLite, completion prompts; smoke Data Source UX and composition sections). Windows `V` (`EditConnectionCommand`, `ApplyConnectionAsync`, per-source connection edit; `DocumentViewModelTests GetConnection_ReturnsSqliteSpec`, `ConnectionWindowViewModelTests`). CLI `I` (`refresh --host/--port/--database/--source` session override; `apply-connection` via `serve`). iOS `U`: only the creation flow (`MADDriverSelectorController`) and the query-builder credential prompt (`MADQueryViewController` sample-data request) were confirmed; no query-workspace or document-information connection editor was found in `MADDesigner/Source`.
- **User-accessible interface:** macOS Query/Report > Database Connection…, Viewer connection button, missing-SQLite Locate File alert; Windows File/toolbar Database Connection…, composition source connection; CLI refresh endpoint overrides; serve `apply-connection`.
- **Persistence and round-trip support:** Persisted connection edits dirty the document and save with it; transient overrides are not saved and do not publish verified results.
- **Existing behavioral verification:** macOS smoke Data Source & Connection UX and correction suites; Windows `ConnectionWindowViewModelTests`, `DocumentViewModelTests`; CLI credential/transport tests.
- **Missing user workflows:** iOS connection edit workflow for an existing source; confirm whether any edit path exists (for example through the document information screen).
- **Remaining limitations:** Session-only override behavior must remain transient; a session preview must not be presented as the saved definition's verified result.
- **Related defects and design decisions:** `docs/project/design/MAD_DOCUMENT_LIFECYCLE.md` §3; fixed BUG-035/BUG-037 (AppKit publication ownership).
- **Source and test references:** `Mac/Source/MADMacQueryViewController.m:1432-1456`; `Windows/App/Mad.Designer.Windows/ViewModels/DocumentViewModel.cs:1307-1403`; `CLI/Source/MADCLIServe.m` (`apply-connection`); `MADDesigner/Source/MADDocumentInformationTableViewController.m` (information only); search for `DatabaseConnection` in `MADDesigner/Source/MADQueryViewController.m` found only credential prompting/sample data.
- **Proposed acceptance evidence:** Confirm by simulator inspection whether iOS exposes any connection edit; document or implement a workflow consistent with the shared lifecycle rules, with an offline-result preservation test.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

---

## 5.2 Capability matrix — Query authoring and MADQL

Authoring surfaces.

| ID | Capability | Engine | CLI | serve | iOS Designer | macOS Designer | Windows Designer |
|---|---|---|---|---|---|---|---|
| UI-020 | Visual query design: add tables, choose active fields and outputs | I | — | I | I | V | V |
| UI-021 | Join creation and editing (add, type, swap, delete) | I | — | I | I | V | V |
| UI-022 | Filtering (WHERE predicates) | I | — | I | I | I | I |
| UI-023 | Grouping and group sort (report groups, nested bands) | I | P | I | I | V | I |
| UI-024 | Explicit detail ordering / standalone query sort | I | P | M | M | M | M |
| UI-025 | SQL statement entry (parse, validate, apply) | I | I | I | I | V | V |
| UI-026 | Query inspection and document validation | I | V | V | I | I | I |
| UI-027 | Typed declared parameters: declaration, entry and verification | I | V | V | M | M | M |
| UI-028 | Standalone MADQL authoring (run, check, plan) | I | V | — | M | M | M |
| UI-029 | MADQL document round trip (save, emit, apply) | I | V | — | M | M | M |
| UI-030 | Open, refresh and edit revision-5 MADQL documents in native apps | I | V | V | U | P | U |
| UI-031 | Query canvas arrangement and position persistence | I | — | — | P | P | P |
| UI-032 | Schema capture, comparison and reviewed source migration | I | V | — | M | M | M |

Notes: UI-021: Windows `QueryViewModelTests` exercises view-model field
connection; link-type/swap/delete are covered at the engine-service level
(`QueryModelTests SetLinkTypeAsync`), not by a UI-control test. UI-022: the macOS
and Windows predicate controls are source-confirmed (`I`); filter behavior is
exercised at the model/service level (`MADMacSmokeTest.m` fixture predicates,
`QueryModelTests AddPredicateAsync`), not through a UI-editing test. UI-023:
all three designers create group headers/footers and sort order per group; no UI
reorders group levels (weight is creation order, remove renumbers); Windows
group coverage is service-level (`QueryModelTests AddGroupAsync`). CLI exposes report groups through layout models and MADQL, not a
separate group command. UI-024 is an owner decision (`DESIGN-011`); the
underlying `RptqQuerySort` exists in the store but no native UI or serve method
edits it, and GROUP BY/ordering through MADQL is CLI-only. UI-025: the SQL editor
is disabled for a composed root or composing node by design (documented in
`docs/developers/sql-entry.md` and `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md`);
Mac `validateSQLAction:`/`compileAndApplySQL:`, Windows `ValidateSqlAsync`/
`CompileAndApplySqlAsync`, iOS `MADViewControllerSQL` validate/apply; the CLI has
no SQL-text command (it has `madql check/plan/run`). UI-026 CLI: `describe`,
`query`, `validate`. UI-027 is detailed below. UI-028/UI-029/UI-030 detailed
below. UI-031: macOS and Windows keep card positions in view-session memory;
iOS archives center positions and scroll/zoom in a local per-device cache keyed
by filename hash (`DESIGN-009`). UI-032: `sources capture/compare/check/apply`;
no native UI.

### Detailed entries for query and MADQL gaps

#### UI-024 — Explicit detail ordering and standalone query sort are not exposed

- **Capability:** Explicit detail ordering and sort descriptors for a query.
- **User-facing purpose:** Let a user choose the order of detail rows within a group or a report without relying on acquisition/rowid order.
- **Underlying engine support:** `RptqQuerySort`/`hasQuerySort` are persisted and included in semantic fingerprints, but `sortDescriptorsForDatabase:` and classic provider SQL do not read them; ordering today comes from report groups (`RptqQueryGroup`) and MADQL `ORDER BY` (CLI documents). The proposed ordering contract is `DESIGN-011`.
- **Platform coverage:** Engine `I` (partial semantics; group-driven order only). CLI `P` (MADQL `ORDER BY` and report group keys; no standalone query-sort editing command). serve `M` (no sort mutation method). iOS/macOS/Windows Designer `M` (no sort-descriptor editor; group order only).
- **User-accessible interface:** Group by Asc/Desc (iOS query builder context; macOS Groupings popover/context menu; Windows Groups panel). No detail-sort control anywhere.
- **Persistence and round-trip support:** Group sort persists in the store; explicit detail sort is not contractually represented in the report model.
- **Existing behavioral verification:** `MADQL` ordering tests; `MADQL`/group tests; no UI test for detail sort (none exists).
- **Missing user workflows:** Selecting/ordering detail fields; editing/removing sort levels independently of grouping; `REPORT GROUP BY` creating report bands (also `DESIGN-011`).
- **Remaining limitations:** Detail order currently depends on acquisition order/rowid tie-breaking; any contract change affects group totals, cache indexes and publication verification.
- **Related defects and design decisions:** `DESIGN-011` (pending owner decision), `BUG-053` (fixed; group-key equality), `DEBT-012` (duplicate cache indexes).
- **Source and test references:** `MAD/Source/rptq/RptqQuery+Extras.m` (`-sortedQueryGroups`, `-sortDescriptorsForDatabase:`); `CLI/Source/MADCLILayoutInterchange.m` (groups); `Mac/Source/MADMacQueryViewController.m` (Groupings), `Windows/App/Mad.Designer.Windows/ViewModels/QueryViewModel.cs` (`AddGroupAsync`).
- **Proposed acceptance evidence:** Owner-approved ordering contract and tests across Apple/GNUstep/Windows for NULL placement, collation, nested groups, explicit detail order and same-values stability.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-027 — Typed declared parameters have engine, CLI and serve support but no native user interface

- **Capability:** Declaring, entering, validating and reviewing typed parameter values that drive refresh and offline reads.
- **User-facing purpose:** Run a parameterized report (for example `minimum = 1000`) with a chosen value, verify the result belongs to that value, and be refused on a mismatch rather than silently reusing another value's result.
- **Underlying engine support:** `MADQLParameterDeclaration` and receipt version 2 (declaration digest and keyed value fingerprint) bind typed values (integer, decimal, text, boolean, date/time/timestamp/timestamptz) to a publication; values are validated before credentials/connections/publication and are never stored in `.mad`, caches, receipts or logs.
- **Platform coverage:** Engine `I`; CLI `V` (`mad run/check/plan/refresh/export` with `--param NAME=JSON`/`--params FILE`; parameterized receipt tests; `serve-parameter-identity.py`); serve `I` (`open`/`refresh`/`node-result`/`export` parameter values; mismatch refusal). iOS Designer/Viewer `M`; macOS Designer/Viewer `M` (the engine-facing `MADMacDocument.parameterValues` property and verification plumbing exist, but no UI or caller sets values); Windows Designer/Viewer `M` (`EngineService` has no parameter option on refresh/export calls and the UI offers none).
- **User-accessible interface (existing entry points):** CLI `--param`/`--params`; serve `open`/`refresh`/`export` parameter JSON; no native control, prompt or editor.
- **Persistence and round-trip support:** Declarations persist in revision-5 MADQL documents; values never persist by design. Native apps can open the document but cannot supply values.
- **Existing behavioral verification:** CLI MADQL parameter tests and `CLI/Tests/serve-parameter-identity.py`; macOS smoke correction parameterized reopen/refusal exercises engine verification; no UI test.
- **Missing user workflows:** Parameter authoring/editing in a designer; a value-entry prompt before refresh; visible parameter identity and mismatch error in the apps; choosing parameters for offline cached reads.
- **Remaining limitations:** A parameterized document cannot be refreshed or verified from any native app today; this is a significant cross-platform workflow gap.
- **Related defects and design decisions:** `DESIGN-008` (type fidelity), `docs/project/design/MAD_TYPED_PARAMETERS.md`, `docs/project/design/MADQL_PERSISTENCE.md`; R1.0 receipt v3 decisions in `../design/MAD_RESULT_INTEGRITY.md` keep parameter identity fields.
- **Source and test references:** `MAD/Source/MADQL/MADQLStatement.h:412-425`; `CLI/Source/Commands/MADCLIQueryCommands.m` (`runOptions` `--param`/`--params`), `MADCLIReportCommands.m` (refresh/export options); `CLI/Source/MADCLIServe.m:410-421, 1032-1044, 1938-2010`; `Mac/Source/MADMacDocument.m:1087-1115` (property with no UI caller); `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs` (no parameter fields in `RefreshAsync`/export calls); `CLI/Tests/serve-parameter-identity.py`.
- **Proposed acceptance evidence:** A native parameter-entry workflow using the shared declaration model with validation before credential/connection, exact value-to-receipt binding, mismatch refusal that preserves destinations, and no value persistence; tests on at least one Apple simulator suite and Windows.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-028 — Standalone MADQL authoring (run, check, plan) is CLI-only

- **Capability:** Writing, checking, planning and executing standalone MADQL programs against declared sources and typed parameters.
- **User-facing purpose:** Define a report query in the portable MADQL language and run it with a chosen source binding.
- **Underlying engine support:** `MADQL` parser/planner/executor, source descriptors, typed parameter declarations and `MADQLDocumentProvider`; parameters are validated before credentials/connections and never persisted.
- **Platform coverage:** Engine `I`; CLI `V` (`mad run|check|plan`, aliases `madql run|check|plan`, `--bindings`, `--param/--params`, `--format`, `--out`, `--json`; documented in `docs/developers/cli.md` §3.2 and tested by `CLI/Tests/run-madql-select-tests.sh` and related scripts); serve `M` (no method accepts MADQL program text); iOS/macOS/Windows Designer `M` (no MADQL editor). `serve` serves documents, not program text.
- **User-accessible interface:** CLI commands and `mad demo`; no native surface.
- **Persistence and round-trip support:** Programs are files or stdin; `madql save` persists a checked program to a document (UI-029).
- **Existing behavioral verification:** `run-madql-select-tests.sh`, `run-madql-document-tests.sh`, `run-madql-stage3d*.py`, `run-modern-payroll-tests.py`, latest test runs across Apple/Linux/Windows recorded for PR #137/#138.
- **Missing user workflows:** Native editing/execution of MADQL text; user-controlled MADQL exchange (`3G` roadmap direction).
- **Remaining limitations:** Legacy `MADQL 1;` has a narrow editing profile; unsupported shapes are refused with coded diagnostics; the reported `REPORT GROUP BY` bridge is pending `DESIGN-011`.
- **Related defects and design decisions:** `docs/project/design/MADQL_IMPLEMENTATION_MAP.md`, `MADQL_PERSISTENCE.md`, `MADQL_STAGE3D.md`; `DESIGN-008`, `DESIGN-011`; fixed BUG-069/070/072.
- **Source and test references:** `CLI/Source/Commands/MADCLIQueryCommands.m` (`MADCLIRegisterQueryCommands`); `MAD/Source/MADQL/MADQLExecutor.h`; `docs/developers/madql-spec.md`; `CLI/Tests/run-madql-*`.
- **Proposed acceptance evidence:** Existing CLI suites pin standalone execution; if native authoring is approved under `3G`, add an editor with parse diagnostics, parameter entry (UI-027) and the same execution contract; no native work is authorized by this entry.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-029 — MADQL document persistence (save, emit, apply) is CLI-only

- **Capability:** Saving a MADQL program into a portable revision-5 document and applying/emitting canonical text while preserving layout and stable bindings.
- **User-facing purpose:** Keep a portable, lossless definition of a modern report that can be re-emitted, edited and re-applied without losing layout bindings.
- **Underlying engine support:** `MADQLDocumentPersistence` (revision-5 store, canonical text/digest, query/field bridge rows, container capabilities `madql-definition` and `query-composition`), `MADQLDocumentAuthoring` (authoring stable-ID adoption, formula token rewriting), `MADQLDocumentRefresh`.
- **Platform coverage:** Engine `I`; CLI `V` (`mad madql save|emit|apply`, `--against`, `--out`, `--if-match`, `check --for-save`, `write`; documented in `docs/developers/cli.md` §3.10/§3.12; tests `run-madql-document-tests.sh`, `run-madql-apply-formula-tests.py`, `run-authoring-tests.sh`); serve `M` for program text/functions (opens/writes the resulting documents); iOS/macOS/Windows Designer `M` (no save/emit/apply UI).
- **User-accessible interface:** CLI only; native apps can open and refresh the resulting document (UI-030).
- **Persistence and round-trip support:** Lossless or refuse: supported candidate-2 shapes persist; unsupported shapes refuse with `E_UNREPRESENTABLE`/`E_UNSUPPORTED` before writing; legacy `MADQL 1;` keeps its narrow profile; `apply` refuses source-symbol/structural changes and removes/retypes references with identifiers; `--if-match` guards stale inputs.
- **Existing behavioral verification:** CLI authoring/MADQL document suites; cross-platform MADQL document persistence tests (`Linux/Tests/MADQLDocumentPersistenceTests.m`, Apple counterpart); PR #137 immutability tests.
- **Missing user workflows:** Native save/apply/emit; a native view of MADQL bindings and revision-5 fields.
- **Remaining limitations:** Formula elements remain emit-only (UI-066); chart/label-link structure not edited (`cli.md` §3.12).
- **Related defects and design decisions:** `docs/developers/cli.md` §3.10/§3.12; `DESIGN-004`, `DESIGN-008`, `DESIGN-011`; `MADQL_PERSISTENCE.md`.
- **Source and test references:** `MAD/Source/MADQL/MADQLDocumentPersistence.{h,m}`; `MAD/Source/MADQL/MADQLDocumentAuthoring.m`; `CLI/Source/Commands/MADCLIAuthoringCommands.m` (`madql save/emit/apply`); `CLI/Tests/run-madql-document-tests.sh`, `run-authoring-tests.sh`, `run-madql-apply-formula-tests.py`.
- **Proposed acceptance evidence:** Existing CLI suites; native round-trip tests only if a native MADQL authoring surface is approved.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-030 — Native handling of revision-5 MADQL documents is partial and partly unverified

- **Capability:** Opening, refreshing, viewing and editing a document created from a modern MADQL program in the native applications.
- **User-facing purpose:** Saved modern reports remain viewable and refreshable on iOS, macOS and Windows.
- **Underlying engine support:** `MADQLDocumentRefresh` executes the stored definition and publishes through the shared result contract; layout sections and generated table layouts are persisted in the document store; `serve` open/refresh/export operate on the document.
- **Platform coverage:** Engine `I`; CLI `V`; serve `I` (open/refresh/export/write on revision-5 documents); macOS `P` (refresh path branches on `store.isMADQLStore`: `MADMacDocument.m:2563-2564` calls `refreshMADQLDataWithDocument:` at `:2374-2460`; smoke correction MADQL refresh and parameterized verification cover refresh/offline verification; layout editing UI for a MADQL store is not separately verified); iOS `P`/`U` (same branch in `MADOperationRefreshReload.m:177-178, 266-370`; renders `rootQuery` layout; no dedicated simulator test for a revision-5 document's open/refresh/Designer edit; `MADDesignerUnitTests` do not reference `isMADQLStore`); Windows `U` (refresh/export through serve/shared engine; Designer/Query round-trip of a revision-5 document's layout and bindings unverified; `EngineService` has no MADQL-specific UI).
- **User-accessible interface:** Native Open/Refresh/Viewer; CLI `run`/`result`/`export`/`inspect`; serve methods.
- **Persistence and round-trip support:** Revision-5 store and container capabilities; native save preserves the store and archive (archive manager records `madql`). Native authoring edits to a MADQL document's legacy Rptq projection and their effect on the stored MADQL definition require investigation.
- **Existing behavioral verification:** CLI MADQL document suites; macOS smoke correction MADQL refresh/parameterized reopen; Windows `MADQLTests` cover the engine but not the WPF document workflow.
- **Missing user workflows:** Verified native edit/save round-trip of a revision-5 document's layout and query definition; native parameter entry (UI-027); MADQL text authoring (UI-028/029).
- **Remaining limitations:** A native designer edit on a MADQL store may not map to the persisted MADQL structural definition; this must be established before claiming parity.
- **Related defects and design decisions:** `docs/project/design/MADQL_PERSISTENCE.md`, `MADQL_IMPLEMENTATION_MAP.md`; `DESIGN-008`; `MAD_CLEANUP_RELIABILITY.md` (CANONICAL binding).
- **Source and test references:** `MADDesigner/Source/MADOperationRefreshReload.m:177-370`; `Mac/Source/MADMacDocument.m:2374-2460, 2563-2564`; `MAD/Source/MADHeadlessDocument.m:390`; `MAD/Source/MADocument.m:1200`; `MAD/Source/MADQL/MADQLDocumentPersistence.m`; `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs`.
- **Proposed acceptance evidence:** Fixture revision-5 MADQL documents opened, refreshed, layout-edited, saved and re-emitted identically (or explicitly refused) on iOS simulator, macOS and Windows; document the supported native editing surface first.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-031 — Query canvas layout is session-local on desktop and device-local on iOS

- **Capability:** Deterministic arrangement and persistence of query-table cards.
- **User-facing purpose:** Keep a query graph readable and stable across reopen, without overlapping cards or losing manual placement.
- **Underlying engine support:** None persists positions; query tables are semantic rows without canvas geometry.
- **Platform coverage:** iOS `P` (centers plus scroll offset/zoom archived in a filename-keyed local cache, not in `.mad`; viewport-dependent insert and missing-definition `(0,0)` reproduce overlaps — see `DESIGN-009`). macOS `P` (session-only `cachedFramesByTableID`; Arrange preserves resized widths with fixed strides causing overlap). Windows `P` (session-only `_positions`, stale positions after remove/add). CLI/serve `—` (no canvas).
- **User-accessible interface:** macOS Query > Arrange Tables; Windows Arrange Tables command; iOS query visualization auto-layout/cache.
- **Persistence and round-trip support:** Positions are not stored in the portable document on any platform.
- **Existing behavioral verification:** UX.2B deterministic overlap calculations (private evidence referenced by `BUG-033`/`DESIGN-013`? see `DESIGN-009`); `QueryCanvasTests`, `QueryViewModelTests` (Windows zoom/clamp), iOS `MADQueryVisualizationCacheManager`.
- **Missing user workflows:** Portable/session-independent arrangement; deterministic non-overlapping placement for new/resized cards.
- **Remaining limitations:** Overlap is possible after Remove/Add, resize+Arrange, or iOS insert with different viewport sizes.
- **Related defects and design decisions:** `DESIGN-009` (pending owner decision), `BUG-033`.
- **Source and test references:** `Mac/Source/MADMacQueryViewController.m:878-898`; `MADDesigner/Source/MADQueryVisualizationCacheManager.m`; `Windows/App/Mad.Designer.Windows/Views/QueryCanvas.cs`, `ViewModels/QueryViewModel.cs`; `docs/project/design/MAD_COMPOSITION_UX.md`.
- **Proposed acceptance evidence:** Owner-approved arrangement contract with deterministic pairwise non-overlap assertions, stable table identity and explicit decision whether positions are per-device/session or a versioned document record.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

---

## 5.3 Capability matrix — Composition reporting

Composition authoring is implemented on macOS and Windows (PR #53 and follow-ups,
including macOS creation/import/conversion in commit `56a7461c2`, Windows
authoring in `25de40500`, Windows creation/import commands in `4d8ba1351`, and the
Windows composition pane/selection in `ebf5ef12d`). It is absent from the iOS
app. This section records each capability independently so partial workflows are
visible.

Authoring/management surfaces (the Viewer table below covers viewing):

| ID | Capability | Engine | CLI | serve | iOS Designer | macOS Designer | Windows Designer |
|---|---|---|---|---|---|---|---|
| UI-040 | Open an existing composition and see its nodes | V | V | V | U | V | V |
| UI-041 | Create a composition (new, from existing reports) | I | I | I | M | V | V |
| UI-042 | Convert an ordinary report to a composition | I | — | I | M | V | V |
| UI-043 | Import reports as child nodes | I | I | I | M | V | V |
| UI-044 | Create nodes: root query, new-source query, upstream table | I | P | I | M | V | V |
| UI-045 | Remove a composition node | P | M | M | M | P | P |
| UI-046 | Select and navigate nodes in the workspace | I | P | I | M | V | V |
| UI-047 | Create relationships (joins) between nodes | I | P | I | M | V | V |
| UI-048 | Edit relationships (join type, swap, delete) | I | — | I | M | V | V |
| UI-049 | Select the root report as the default target | I | I | I | U | V | V |
| UI-050 | Edit component queries (visual; SQL restriction) | I | P | I | M | V | V |
| UI-051 | Edit component report layouts | I | P | I | M | V | V |
| UI-052 | Refresh component and root results | I | I | I | M | V | V |
| UI-053 | View, print and export per node | I | I | I | M | V | V |
| UI-054 | Save and reopen compositions with per-node layouts | I | V | I | U | V | V |
| UI-055 | Preserve unsupported content across composition edit/save | I | — | — | U | U | U |
| UI-056 | Cross-platform composition editing parity | — | — | — | M | V | V |

Samples and fixtures: `Samples/Reports/Chinook-Composition.mad` and
`Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad` (with the
`Samples/Screenshots/composition-*.png` set and public `docs/composition.md`)
demonstrate desktop composition workflows; they do not establish iOS capability.
The Windows test project carries `Fixtures/invoices.sqlite` and
`Fixtures/payments.sqlite` for its self-contained composition acceptance tests.

Notes: UI-040 iOS `U`: the composition document opens through the shared archive
model, and `MADocument` renders `model.rootQuery ?: defaultQuery`; however the
iOS Query workspace has no query selector, the classic composed refresh
(`MADOperationRefreshComposed`) is called only from `MADMacDocument`, and iOS's
own refresh code takes the composed path only for MADQL stores
(`store.isMADQLStore`). The exact iOS presentation and any refresh outcome for a
classic composition need simulator verification (detailed in UI-040 below).
UI-044 CLI `P`: `mad compose init/check/build` imports and joins saved documents
offline with candidate join keys and outputs, but there is no CLI command to add
a new source connection or one upstream table interactively (those operations are
`serve` methods and native UI). UI-045: no `remove-query`/delete-node command or
serve method exists; detaching an upstream table from the parent removes the
relationship/reference (Mac/Windows Remove Table), but the child query itself is
not deleted. UI-047 CLI `P`: joined roots are built by compose manifests or MADQL
composition, not interactive link editing. UI-051 CLI `P`: `mad layout
emit/check/apply` addresses a node via `--query`/`--root`; no interactive layout
authoring. UI-052: refresh is whole-document on every surface (`mad refresh`
rejects `--rows` on a composed document: "`--rows` applies to a standard report;
a composed document refreshes its whole graph"); the selected node's result is
displayed afterwards. UI-053: `json-report` is root-only; node-scoped formats are
`json`, `csv`, `text`, `html`, `html-flow` and `pdf`; macOS/Windows hide
`json-report` for a source and `serve` refuses it. UI-054 iOS `U`: opening is
unverified (UI-040); there is no iOS composition authoring to round-trip.
UI-055 `U`: preservation of unsupported/unknown content during import/save is
not established by tests.

### Detailed entries for composition gaps

#### UI-040 — iOS/iPadOS cannot author compositions and its composition viewing/refresh behaviour is unverified

- **Capability:** Opening, selecting, editing, refreshing and viewing composition reports on iOS/iPadOS; creation, conversion and import.
- **User-facing purpose:** Let a user build a report from other saved reports on iPad/iPhone, and open and use a composition authored on desktop, selecting its Result or a source.
- **Underlying engine support:** Composed refresh (`MADOperationRefreshComposed`), per-node materialized tables, store revision 4 per-node layouts (`hasLayoutSections`/`ownerQuery`), layout/describe/refresh/export/result selection by node, `serve` node-scoped methods and CLI node selection.
- **Platform coverage:** iOS Designer/Viewer `M` for all authoring and node navigation: `MADDesigner/Source` contains no composition references (`rootQuery`, `nodeResults`, `isComposing`, `composed`, `MADOperationRefreshComposed`, `LayoutModel`, query selector); the driver/new-document flow cannot create a composition; the View contains only the root query's layout. Opening a classic composition is `U` for presentation/refresh: `MADocument` uses `model.rootQuery ?: defaultQuery` for rendering, but `MADOperationRefreshReload` branches to composed refresh only when `store.isMADQLStore` (MADQL documents), and `MADOperationRefreshComposed` has a single caller in `Mac/Source/MADMacDocument.m:2576`. macOS Designer `V` (Report picker in the toolbar drives all three workspaces; New Composition picks .mad files; Convert to Composition; Import Report; Add Source Query; Create Root Query; Outputs; composed refresh; per-node layouts; layout-less source row grid; per-source credential prompts; smoke suites "Authored composed report from scratch", "Converted a standard report", "Created a composition by importing two standard reports", "Per-node reports", "Composed document refreshed", "unavailable source reported by name"). Windows Designer `V` (`CompositionAcceptanceTests` create/author/save/reopen/refresh/view/export, convert, import child, import two reports/join/outputs; `CompositionNodeReportsTests` leaf layout/html, layout-less row grid, standard report, json-report root-only; `CompositionPaneTests`, `CompositionSelectionTests`, `CompositionGraphTests`). CLI `I` (`compose init/check/build`, `inspect/describe/query`, node selection on `result`/`export`, composed `refresh`); serve `I` (`add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs`, `query-model` with `isComposing`, query-scoped `layout-model`/`describe`/`export`, `node-result`, `refresh` with `sourceCredentials`).
- **User-accessible interface (existing entry points):** macOS: File > New… (Composition Report), New Composition…, Convert to Composition…; Query workspace Add menu (Add Source Query…, Import Report…, Create Root Query, Add Table to Query), Query actions (Outputs, Filters, Groupings, Rename), connection button per source; toolbar Report picker; per-node Designer/Viewer. Windows: File > New Composition, Convert to Composition, Import; Query workspace Component picker/Composition pane; Sources list double-click adds upstream; Designer/Viewer follow selection.
- **Persistence and round-trip support:** Store revision 4 attaches layout sections to queries (`ownerQuery`); import carries the source's layout; macOS/Windows save/reopen preserve per-node layouts and receipts (smoke "reopened composition … save preserves node receipt generations").
- **Existing behavioral verification:** Listed macOS smoke suites and Windows tests. iOS: `MADOrdinaryReportTests` cover single-document verification; no composition test or UI automation in `MADDesigner/Targets/MADDesignerUnitTests` or `MADDesignerUITests`.
- **Missing user workflows on iOS:** Any composition authoring (create, convert, import, add source/root, link editing, outputs); node picker/selection and per-node Designer/Viewer; verified viewing/refresh of a classic composition; per-source credentials UI for a composition.
- **Remaining limitations:** `docs/project/design/MAD_COMPOSITION_UX.md` §10 and `MAD_COMPOSITION_NODE_VIEW.md` state "The iOS app does not author compositions yet." Desktop node removal is also partial (UI-045), and per-node `json-report` is unavailable by contract (UI-053).
- **Related defects and design decisions:** `docs/project/design/MAD_COMPOSITION_SPEC.md` §0/§8 (node-as-report decision), `MAD_COMPOSITION_NODE_VIEW.md` §3.6 (macOS/iOS follow-up: layout ownership, node selection in all workspaces, per-node Designer/Viewer), `MAD_COMPOSITION_UX.md` §11 ("The iOS follow-up remains"); `DEBT-008` (Windows aggregate inspector); `DESIGN-012`.
- **Source and test references:** `MADDesigner/Source/MADOperationRefreshReload.m:177-178, 266-370`; `MAD/Source/MADocument.m:347, 2055` (`rootQuery ?: defaultQuery` rendering/grouping); `MAD/Source/MADOperationRefresh.m:528-529, 940+`; `Mac/Source/MADMacWindowController.m:200-267`; `Mac/Source/MADMacAppDelegate.m:195-225, 311-315, 559-645`; `Mac/Source/MADMacQueryViewController.m:1296-1440, 1959-2095, 2153-2300, 2886-3035`; `Windows/App/Mad.Designer.Windows/MainWindow.xaml.cs:170-205`; `Windows/App/Mad.Designer.Windows/ViewModels/CompositionViewModel.cs`; `Windows/App/Mad.Designer.Windows.Tests/CompositionAcceptanceTests.cs`; `Windows/App/Mad.Designer.Windows.Tests/CompositionNodeReportsTests.cs`; `Mac/Tests/MADMacSmokeTest.m` (composition and per-node suites); `Samples/Reports/Chinook-Composition.mad`, `Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad`, `Samples/Screenshots/composition-*.png` (desktop sample workflows); `Windows/App/Mad.Designer.Windows.Tests/Fixtures/{invoices,payments}.sqlite`; `CLI/Source/MADCLIServe.m` (query-scoped methods and `node-result`); `CLI/Source/Commands/MADCLICompositionCommands.m`.
- **Proposed acceptance evidence:** Existing desktop tests already pin the desktop workflows. For iOS: a simulator suite that opens a desktop-authored composition, selects Result and each source (demonstrating whether a picker exists or adding one), refreshes the document and renders the selected node; authoring acceptance requires owner scope approval for the iOS follow-up.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-045 — Removing a composition node is not supported as a dedicated operation

- **Capability:** Delete a child/source query node from a composition.
- **User-facing purpose:** Remove a report combined by mistake without leaving an orphan query node or losing unrelated nodes/layouts.
- **Underlying engine support:** Query tables reference upstream queries; `removeQueryTable:`/`remove-table` detaches a table from the editing query and cleans dependent fields, groups, links and predicates; no engine or serve operation deletes an `RptqQuery` node itself, and no CLI command exists.
- **Platform coverage:** macOS `P` (context menu/remove button on a table card detaches the upstream reference; the child query remains selectable/listed in the query selector). Windows `P` (`RemoveTableCommand` detaches an upstream table; no delete-node command; composition pane remains). iOS `M`. CLI `M`. serve `M` (no `remove-query`/delete-node method).
- **User-accessible interface:** macOS table card remove button/context menu "Remove Table"; Windows `RemoveTableCommand`.
- **Persistence and round-trip support:** The detached table and its links/groups/predicates are removed from the parent query; the child query and its layout remain in the document.
- **Existing behavioral verification:** Windows `QueryViewModelTests`/`CompositionSelectionTests` cover selection and model reload; no test asserts deletion of a node (not implemented).
- **Missing user workflows:** Deleting a node and its layout/result cleanly; undoable node deletion; CLI/serve node removal for automation.
- **Remaining limitations:** An orphan node can remain in the query selector/pane; dependency cleanup across parents/children is not defined.
- **Related defects and design decisions:** `MAD_COMPOSITION_SPEC.md` §0 (a node is a report) and `MAD_COMPOSITION_NODE_VIEW.md` §4 (field/layout binding policy); no dedicated design issue exists — raise one if node deletion semantics are pursued.
- **Source and test references:** `Mac/Source/MADMacQueryViewController.m:2212-2252` (`removeQueryTable:`); `Windows/App/Mad.Designer.Windows/ViewModels/QueryViewModel.cs` (`RemoveTableAsync`); `Windows/App/Mad.Designer.Windows/ViewModels/DesignerViewModel.cs` (`RemoveElementsAsync` for elements only); `CLI/Source/MADCLIServe.m` method list (no query deletion).
- **Proposed acceptance evidence:** If approved: an undoable node deletion that removes/rejects references, preserves other node layouts/results, and is exposed consistently across macOS, Windows, `serve`/CLI; tests for a parent with a shared child.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-050 — SQL text entry is disabled for a composed root and composing nodes (documented restriction)

- **Capability:** Editing a composed query through the SQL statement editor.
- **User-facing purpose:** Power users may expect the SQL editor to work for any query node.
- **Underlying engine support:** A composing node compiles as an ordinary query over attached upstream SQLite tables; `validate-sql`/`apply-sql` (serve) reject a composing node with "SQL editing is not supported for a composed node."; `madql` composition uses MADQL text instead.
- **Platform coverage:** macOS `X`/`P` (SQL segment disabled with explanatory tooltip when editing a composed root or composing node; leaf nodes allow SQL). Windows `X`/`P` (same serve refusal; `CompositionAcceptanceTests.SqlEntry_ActsOnTheSelectedQueryAndRejectsTheRoot` pins it). iOS `P` (SQL view targets `mainQuery` only; compositions are not authored on iOS). CLI `X` (composition via `compose`/MADQL, not SQL entry).
- **User-accessible interface:** Query workspace Designer/SQL segmented control (macOS/Windows); iOS SQL view.
- **Persistence and round-trip support:** Leaf SQL entry compiles to typed Rptq rows; composed SQL refusal occurs before mutation.
- **Existing behavioral verification:** Windows `CompositionAcceptanceTests.SqlEntry_ActsOnTheSelectedQueryAndRejectsTheRoot`; macOS smoke "SQL-compiled" and "Visual Query Designer" checks; `MADOperationValidateSQLTests`, `run-authoring-tests.sh`.
- **Missing user workflows:** None by decision; deliberately excluded because a composing node is assembled from child references and outputs.
- **Remaining limitations:** Leaf queries with upstream tables are treated as composing and also refuse SQL entry; error messaging must continue to explain the reason.
- **Related defects and design decisions:** `docs/developers/sql-entry.md` (§ query-scope decisions), `MAD_COMPOSITION_NODE_VIEW.md` §3.4b, `MAD_COMPOSITION_SPEC.md`.
- **Source and test references:** `Mac/Source/MADMacQueryViewController.m:1628-1630, 1834-1870`; `CLI/Source/MADCLIServe.m` (`validate-sql`/`apply-sql` refusal); `Windows/App/Mad.Designer.Windows.Tests/CompositionAcceptanceTests.cs:326`.
- **Proposed acceptance evidence:** Keep the existing refusal tests and explanatory UI text; revisit only if the composition contract changes.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-053 — Per-node export and printing parity (node-scoped formats; root-only json-report)

- **Capability:** Viewing, printing and exporting the selected composition node.
- **User-facing purpose:** Select a source report and print or export it as its own report, without returning to the Result.
- **Underlying engine support:** Node result generation and per-node layouts; export accepts an optional `query`; `json-report` is root-only by contract; `serve export?query=<non-root>&format=json-report` refuses.
- **Platform coverage:** macOS `V` (Viewer renders the selected node's layout or a layout-less row grid; print/export use the selected node; export popup hides `json-report` for a source; smoke per-node reports and reviewed export identity). Windows `V` (`CompositionNodeReportsTests` leaf layout HTML, layout-less row grid, json-report unavailable for a source; `ViewerViewModelTests AvailableExportFormats_DropsJsonReportOnlyForANonRootSource`; `ViewerAcceptanceTests` formats). CLI `I` (`export DOC [NODE] --format`; node result reading; `result`/`export` node selection). serve `I` (`export` with `query`, `node-result`; exact flag).
- **User-accessible interface:** macOS Report picker + Viewer Print/Export; Windows Component picker/Composition pane + Viewer Print/Export; CLI node operands/`--query`/`--root`; serve `query` parameter.
- **Persistence and round-trip support:** Per-node layouts persist (store revision 4); per-node generation receipts are written and validated.
- **Existing behavioral verification:** Listed macOS smoke and Windows acceptance/node tests; CLI composition tests.
- **Missing user workflows:** `json-report` for non-root nodes remains unavailable (documented contract gap, not a defect); iOS has no node selection (UI-040).
- **Remaining limitations:** A layout-less source exports rows/formats; print refuses when no layout pages exist (macOS message "This source has no report layout to print.").
- **Related defects and design decisions:** `MAD_COMPOSITION_NODE_VIEW.md` §3.4/§3.4b; `MAD_COMPOSITION_SPEC.md` §0.
- **Source and test references:** `Mac/Source/MADMacViewerViewController.m:1455-1544, 2015-2168, 2349-2385`; `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs:227-255, 496-610`; `CLI/Source/MADCLIServe.m` (export/node-result); `Windows/App/Mad.Designer.Windows.Tests/CompositionNodeReportsTests.cs:244-284`.
- **Proposed acceptance evidence:** Keep tests per surface; add `json-report` for non-root only under an explicit contract change (with exact values and refusal tests updated).
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-055 — Preservation of unsupported content across composition editing is unverified

- **Capability:** Preserve content the current build does not understand (elements, fields, layout kinds, future store features) when opening, editing and saving a composition.
- **User-facing purpose:** Editing a composition in one app must never silently drop content authored elsewhere or by a newer build.
- **Underlying engine support:** The portable store retains rows it knows; compatibility capability tokens guard features (for example `barcode-canonical-payload`, `field-image-png`); ordinary open/save round-trips the store archive unchanged for untouched objects.
- **Platform coverage:** iOS/macOS/Windows `U`; CLI `I` (writes a round-trip copy; authoring refuses unsupported shapes rather than approximating); `serve` `I` (writes through the same store).
- **User-accessible interface:** Native Open/Save and import-child/conversion flows; CLI `write` and authoring commands.
- **Persistence and round-trip support:** Known objects round-trip through save/reopen tests; unknown future elements/relationships in a composition have no explicit preservation test.
- **Existing behavioral verification:** macOS smoke save identity and composition save/reopen; Windows `CompositionAcceptanceTests`; CLI authoring refusal tests. No test injects an unsupported element/field into a composition and saves.
- **Missing user workflows:** An explicit capability-aware refusal when an older reader cannot preserve an imported child's content during conversion/import.
- **Remaining limitations:** Import and conversion rebuild query/layout rows; risk of dropping unrecognized parts is unstudied.
- **Related defects and design decisions:** `docs/project/design/MAD_STORE_MIGRATION.md` (store revisions and refusal), `MAD_COMPOSITION_SPEC.md` §0; `DESIGN-014`/`DESIGN-015` (compatibility baseline and integrity directions).
- **Source and test references:** `MAD/Source/rptq/store/RptqStoreContext.m` (`importQueryGraphFromContext:`); `MAD/Source/MADConstants.*` (capability tokens); `MAD/Source/rptq/store/MADStoreSchema.m` (revision 4/6 feature fields); `CLI/Tests/run-authoring-tests.sh`.
- **Proposed acceptance evidence:** A fixture composition containing a feature-flagged element/field opened, edited elsewhere, saved and compared for preservation or explicit refusal; cross-version refusal test for a newer store revision.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

---

## 5.4 Capability matrix — Report design

Authoring surfaces.

| ID | Capability | Engine | CLI | serve | iOS Designer | macOS Designer | Windows Designer |
|---|---|---|---|---|---|---|---|
| UI-060 | Report sections/bands: height, visibility, page break, rows | I | I | I | I | I | I |
| UI-061 | Nested group header/footer bands | I | P | I | I | V | V |
| UI-062 | Field and static text elements | I | V | I | I | V | V |
| UI-063 | Static image elements | I | I | I | I | I | V |
| UI-064 | Field-backed PNG image elements | I | I | I | M | I | M |
| UI-065 | Barcode elements (symbology, options, payload mode) | I | I | I | I | I | V |
| UI-066 | Formula elements: authoring, storage, evaluation | P | P | P | M | M | M |
| UI-067 | Aggregate elements (function, field/formula input, scope/group) | I | V | I | I | V | P |
| UI-068 | Aggregate function set: row count, non-NULL count, distinct count | Pr | Pr | Pr | Pr | Pr | Pr |
| UI-069 | Conditional appearance (font/color/visibility rules) | Pr | Pr | Pr | Pr | Pr | Pr |
| UI-070 | Numeric, decimal and currency formatting | I | V | I | I | I | P |
| UI-071 | Date and time formatting | P | P | P | M | M | M |
| UI-072 | Fonts, typography, alignment and stored colors | I | I | I | I | I | I |
| UI-073 | Object positioning, sizing and alignment | I | I | I | V | V | V |
| UI-074 | Page setup and paper size | I | P | I | I | V | V |
| UI-075 | Printable bounds and generated layouts | P | I | — | M | M | M |
| UI-076 | Undo, redo, duplicate, copy and paste | — | — | — | P | V | P |
| UI-077 | Report label catalogs and presentation localization | I | V | M | M | M | M |
| UI-078 | Layout interchange, verification and synthetic preview | I | V | — | M | M | M |
| UI-079 | Canvas aids: grid, snap, rulers, minimap, zoom | — | — | — | P | I | I |

Notes: UI-060 engine supports section types report/page/group/detail headers and
footers, height, visibility, page break (`producesFormFeed`) and rows. iOS
section settings expose visibility, page break and row count; explicit section
height is a FIXME/unused delegate (`MADDesignerSectionLayoutController.m:74-98`)
and height follows content. macOS inspector exposes height, Fit Height, visible,
page break. Windows inspector exposes height, visible, page break. CLI layout
model/apply edits sections; serve `set-section`. UI-061: group creation
automatically creates group header/footer sections; nested levels are ordered by
group weight; all three designers create groups, no UI reorders levels
(`DESIGN-011`). UI-062 engine label element types; CLI `layout emit/apply`
(static label/data field); macOS smoke insert/edit/duplicate; Windows
`DesignerAcceptanceTests`. UI-063/065: see detailed entries/notes below. UI-064
detailed below. UI-066 detailed below. UI-067: iOS aggregate editor supports
function, field or formula input, scope and group (`MTDocumentObjectNewAggregateViewController`);
macOS inspector supports function/scope/field plus nested group totals (smoke
"Group aggregates"); Windows Insert > Aggregate adds a default SUM bound to the
first field with no inspector controls (`DEBT-008`), though `ElementDefinitionIntegrityTests`
covers duplicate/undo for formula-linked aggregates through the view-model API.
UI-070 detailed below. UI-071 detailed below. UI-072: all three designers source-confirm
typography/alignment editors (`I`; the Windows typography test calls the engine
service directly and the macOS smoke fixture sets numeric format programmatically,
which does not establish UI-control behavior); stored background/foreground
colors are read by the Mac designer canvas/inspector (`DESIGN-007` evidence) but
are not part of `MADReportLineStyle` used by HTML/HTML-flow/JSON-report/PDF
renderers (`docs/developers/cli.md` §3.7: "Neither carries colours (the store's
colour columns have no reader on any platform today)"). UI-060: section
properties are source-confirmed in the three designers; macOS smoke exercises
section/element placement and Windows tests cover element movement rather than a
dedicated section-property control test. UI-063/UI-065: Windows static image and
barcode authoring are covered by `ImageElementTests` and
`DesignerAcceptanceTests`; macOS/iOS are source-confirmed (`I`) with framework
rendering tests elsewhere. UI-079: iOS/Windows canvas aids are source-confirmed;
Windows `DesignerCanvasTests` covers snap-to-grid and `QueryCanvasTests` query
zoom; macOS smoke verifies the minimap but not every aid. UI-074: engine paper types are Letter, Legal, Government
Letter, A4, A3, A5, B4, B5 (`MTPaper standardPaperTypes`); iOS Viewer menu and
macOS Report > Page Size list all standard types, while the macOS inspector and
Windows paper combo list Letter/Legal/A4 only (`ViewerViewModelTests PaperOptions_AreLetterLegalA4`);
CLI has no `--paper` export option (uses the document paper; paper selection is
over `serve set-paper-size`); open BUG entry "PDF exports and thumbnails have no
paper margin" in `BUGS.md`. UI-075: `layout init/verify/check/apply` generate
and check table layouts; no native generator; overflow policy pending
`DESIGN-005`. UI-076: iOS has one Undo bar button (`document.undoManager`) with
no Redo/cut/copy/paste element UI; Windows has Undo/Redo/Duplicate and
cross-section undo but no element copy/paste; macOS Edit menu has
Undo/Redo/Cut/Copy/Paste/Duplicate/Delete (smoke undo/redo, duplicate). UI-077
detailed below. UI-078: CLI layout model v1/v2, `layout emit/init/check/apply/verify/preview/kinds`;
no native interchange UI. UI-079: macOS grid/snap/rulers/minimap/zoom; Windows
grid/snap/rulers/zoom; iOS pinch zoom/scroll only.

### Detailed entries for report design gaps

#### UI-064 — Field-backed PNG image authoring is available only in the macOS designer

- **Capability:** Bind an image element to a binary query field and render its PNG bytes (`presentation = FieldPNG`).
- **User-facing purpose:** Show a database-stored photo/logo per row with explicit binding, bounded admission checks and clear refusal for bad data.
- **Underlying engine support:** `MADDocumentObjectDataReferenceImage` + `MADImageResource` field PNG presentation; capability `field-image-png`; refusal errors for missing binding/read failure/wrong type/zero-length/corrupt/over-ceiling data; admission ceilings 8 MiB encoded / 16 MiB planned pixel buffers. CLI layout model authoring exposes `kind: data-field, showAs: image-png`.
- **Platform coverage:** macOS Designer `I` (inspector Choose Image… → field presentation or Data Field → Show as → Image (PNG); `addFieldImage:`; presentation change/undo; smoke and framework tests); Windows Designer `M` (model and `EngineService` carry `Presentation`/`Field` for image content, but `DesignerView.xaml` exposes only a "Choose Image" button for static bytes; `ElementDefinitionIntegrityTests.FieldImage_DuplicateAndUndoPreservePresentationAndField` covers duplicate/undo through the view-model API, not authoring controls); iOS Designer `M` (no field-image references in `MADDesigner/Source`; element picker only offers a photo-library static image); CLI `P` (layout emit/check/apply accepts field image; `layout kinds` describes capabilities).
- **User-accessible interface:** macOS Designer inspector; CLI `layout` model; serve `set-element-content` accepts presentation/field (Windows engine path ready).
- **Persistence and round-trip support:** macOS verifies undo/duplicate presentation and binding; Windows view-model preserves it on duplicate/undo; document capability token refuses old readers safely.
- **Existing behavioral verification:** Framework `MADDocumentObjectDataReferenceImageTests`, field-admission boundary tests; macOS smoke insert/design checks; Windows `ElementDefinitionIntegrityTests`; no Windows/iOS UI authoring test exists.
- **Missing user workflows:** Creating or editing a field-backed PNG image in the Windows and iOS designers; choosing the field and validating binary type in those UIs; showing the image rendering in the Windows preview (HTML export of field images? Rendered HTML/JSON-report carry text/image lines; Windows preview is HTML, verify field image fidelity).
- **Remaining limitations:** Static images keep their existing oversized bypass; total process memory is not capped (`DEBT-003`/`DEBT-005`). Headless HTML on Linux/Windows places an empty box for images (`docs/developers/cli.md` §3.7).
- **Related defects and design decisions:** `DESIGN-002` (resolved BLOB interpretation boundary); `DEBT-002`–`DEBT-005`; `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` (Stage 3E.2B).
- **Source and test references:** `Mac/Source/MADMacDesignerViewController.m:2056-2077, 2608-2760`; `Windows/App/Mad.Designer.Windows/Views/DesignerView.xaml:364-380`; `Windows/App/Mad.Designer.Windows/Models/LayoutModel.cs:252`; `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs:367`; `Windows/App/Mad.Designer.Windows.Tests/ElementDefinitionIntegrityTests.cs:20-72`; `MAD/Source/MADPrintPageElement.m`; `MAD/Source/MADImageResource.m`.
- **Proposed acceptance evidence:** Windows and iOS UI authoring/refusal tests mirroring the Mac path (choose field, reject non-binary, render exact PNG in Viewer/export, undo/duplicate); parity with CLI layout model.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-066 — Formula elements are stored and emitted but not evaluated, and native designers cannot author them

- **Capability:** Formula report elements (stored expression text) and formula-linked aggregate input.
- **User-facing purpose:** Compute report values from expressions in a defined row/group/page context.
- **Underlying engine support:** `RptqDocumentElementFormula` stores name/source/function scope/type metadata; `MADQLDocumentAuthoring` rewrites formula references on output rename (token-aware, refusing unsafe rewrites); the formula case in `MADPrintPageElement+Constructor` is disabled; no expression evaluator exists. Formula-linked aggregate input can be persisted (iOS aggregate editor offers formula input; Windows model carries `FormulaContent`).
- **Platform coverage:** Engine `P` (storage/round-trip/token rewrite; evaluate/render unavailable). CLI `P` (`layout emit/check/apply` emit/check formula structure and rewrite source tokens via `madql apply`/`sources apply`; `layout kinds` lists formula as emitted/checked but not edited; `docs/developers/cli.md` §3.12 states "formulas remain emit-only without evaluation or rendering"). serve `P` (layout/content can carry formula metadata; no evaluation). iOS Designer `M` for inserting a formula element (aggregate input can reference an existing stored formula; element picker list is dynamic label, static label, aggregate, image, whitespace, barcode). macOS Designer `M` (no formula insert; synthetic "Formula: …" display-only aggregate input item). Windows Designer `M` (no formula insert; stored formula on an aggregate is preserved on duplicate/undo). Viewers `M` (evaluated formula output absent).
- **User-accessible interface:** Aggregate input selector can display/link a stored formula on iOS; CLI layout/model commands; otherwise none.
- **Persistence and round-trip support:** Formula text/captions/metadata survive open/save/refresh/emit/apply; rename rewrites references or refuses.
- **Existing behavioral verification:** `run-madql-apply-formula-tests.py`, `run-authoring-tests.sh` formula section, `DEBT-006` evidence; iOS `testAggregateEditorOpeningFormulaInputDoesNotMutateOrNotify`; Windows `FormulaAggregate_DuplicateAndUndoPreserveFormulaInput`; `STAGE3E3_FORMULA_RENDER_INVENTORY.md`.
- **Missing user workflows:** Creating/editing formula elements in any designer; evaluating/rendering formulas; defining formula context/rounding/NULL semantics; authoring a formula in the CLI layout model (currently emitted/checked only).
- **Remaining limitations:** Formula semantics and print-time evaluation are an owner decision (`DESIGN-004`, `DESIGN-007`); storing an unevaluated formula renders as a plain label today. `DEBT-006` records duplicated formula-reference tokenizers/resolvers.
- **Related defects and design decisions:** `DESIGN-004` (pending), `DESIGN-007`, `DEBT-006`, BUG-013 (serve/WPF duplicate/delete-undo formula input — open fixed? BUG-013 is open in `BUGS.md`; cross-reference), `BUG-011`, `BUG-012`.
- **Source and test references:** `MAD/Source/MADPrintPageElement+Constructor.m` (formula case disabled); `MAD/Source/MADQL/MADQLDocumentAuthoring.m`; `MADDesigner/Source/MADDesignerElementPickerViewController.m:105-160`; `Windows/App/Mad.Designer.Windows/Models/LayoutModel.cs:181-275`; `CLI/Source/Authoring/MADCLILayoutInterchange.m`; `docs/project/design/STAGE3E3_FORMULA_RENDER_INVENTORY.md`.
- **Proposed acceptance evidence:** Owner-approved expression contract and evaluator (if approved) with typed evaluation-context tests, exact decimal/NULL rules, locale/rounding policy and authoring UI; until then, pin emit/check/refusal and preserve stored formulas on every round-trip surface.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-068 — Aggregate function set lacks row count and distinct count (proposed)

- **Capability:** Aggregate functions beyond the current seven (row count, non-NULL count clarity, COUNT DISTINCT, running scope).
- **User-facing purpose:** Count rows, count non-NULL values distinctly, and count distinct values in report bands.
- **Underlying engine support:** Report aggregate elements support SUM, AVG, COUNT, MIN, MAX, FIRST, LAST over a field with Report/Page/Section scopes; COUNT(field) counts non-NULL SQL values and inherits field scale. MADQL query aggregates already support COUNT(*), COUNT(DISTINCT expr) and SUM/AVG/MIN/MAX but are not wired to report layout elements.
- **Platform coverage:** Engine `Pr`; CLI `Pr` (layout kinds lists the seven functions/scopes; MADQL query aggregates exist); serve `Pr`; iOS/macOS/Windows Designer `Pr` (all expose only the seven functions).
- **User-accessible interface:** Aggregate editors/inserts across platforms; CLI layout/kinds and MADQL query expressions.
- **Persistence and round-trip support:** Adding functions would change the stored enum/schema meaning and layout interchange; existing seven must continue to render identically.
- **Existing behavioral verification:** Exact aggregate tests for SUM/AVG/MIN/MAX/NULL/scale across Apple/GNUstep (BUG-057/058/061/062/063 fixes); `DESIGN-012` inventory.
- **Missing user workflows:** Expressing row counts and distinct counts in report bands; consistent count formatting independent of field scale.
- **Remaining limitations:** `DESIGN-012` records options A–D (add functions, repurpose COUNT, document-only, engine/CLI only); no option is approved.
- **Related defects and design decisions:** `DESIGN-012` (pending owner decision), `DEBT-007`, `DEBT-008`.
- **Source and test references:** `MAD/Source/rptq/MADAggregateFunctionType.h`; `MAD/Source/MADQueryCacheAggregateFunction.m`; `CLI/Source/Authoring/MADCLILayoutInterchange.m`; `MADDesigner/Source/MTDocumentObjectNewAggregateViewController.m`; `Windows/App/Mad.Designer.Windows/ViewModels/DesignerViewModel.cs:47`.
- **Proposed acceptance evidence:** Owner-selected function set and semantics with cross-surface authoring/rendering tests, stored-doc compatibility and refusal for unsupported field types.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-069 — Conditional appearance is not represented or implemented (proposed)

- **Capability:** Value-dependent font, color, visibility or formatting rules on report elements.
- **User-facing purpose:** Highlight exceptions (for example negative amounts in red or hidden rows).
- **Underlying engine support:** No condition/rule type, stored attribute, schema column, capability or element contract exists; stored element style is static (`fontname`, `fontsize`, `backgroundColor`, `foregroundColor`, `border`, `textStyle`, `alignment`, `numericFormat`); the page walk uses a value-independent `MADReportLineStyle`.
- **Platform coverage:** Engine `Pr`; CLI `Pr`; serve `Pr`; iOS/macOS/Windows Designer `Pr`; all Viewers `Pr`.
- **User-accessible interface:** None; static typography/color controls exist only.
- **Persistence and round-trip support:** A future representation must keep existing documents readable and render unchanged without rules.
- **Existing behavioral verification:** None (no implementation); `DESIGN-007` source walk.
- **Missing user workflows:** Defining conditions and effects; previewing/evaluating them consistently across renderers and exports; failure/NULL policy.
- **Remaining limitations:** Color columns are stored but are not part of the shared render line style (UI-072); `DESIGN-007` lists the contract decisions.
- **Related defects and design decisions:** `DESIGN-007` (pending owner decision); `DEBT-007` (evaluation context).
- **Source and test references:** `MAD/Source/MADReportLineStyle.h/.m`; `MAD/Source/MADReportPageBuilder.m`; `MAD/Source/rptq/store/MADStoreSchema.m`; `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` (conceptual appearance diagram only).
- **Proposed acceptance evidence:** Owner-approved conditional-appearance contract (attributes allowed, evaluation context, layout-affecting rules, exporter behavior) with stored-doc compatibility and cross-platform rendering tests.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-070 — Numeric format authoring is partial: Windows is read-only and native UI does not author locale

- **Capability:** Per-element numeric/decimal/currency formatting.
- **User-facing purpose:** Present numbers with explicit decimal places, grouping and currency/locale semantics without changing raw values.
- **Underlying engine support:** `RptqNumericFormat` (`enabled`, `decimalCount`, optional `locale`) stored per element; layout model version 2 carries `numericFormat` object with `decimalCount` 0–38 and optional `locale`; rendering applies presentation only (raw result/CSV/sorting/grouping unchanged).
- **Platform coverage:** Engine `I`; CLI `V` (`layout emit/check/apply` version 2, `numericFormat` object with optional `locale`, legacy v1 omission preserved; `CLI/Tests/run-data-integrity-3e3b-tests.py` checks "layout emit is version 2 and carries numericFormat"; documented in `cli.md`); serve `I` (`set-element-numeric-format`); iOS Designer `I` (Toolbox format: numeric/currency toggle and decimal stepper — `MADToolboxFormatViewController.m`; no locale selector); macOS Designer `I` (inspector Numeric checkbox + decimals field; no currency/locale control); Windows Designer `P` (`Designer.NumericFormat.ReadOnly`: stored format is displayed read-only and preserved by mutation; no editor).
- **User-accessible interface:** iOS format toolbox; macOS inspector Format row; Windows read-only summary; CLI layout model; serve mutation.
- **Persistence and round-trip support:** Stored per element, preserved on duplicate/undo (Windows `ElementDefinitionIntegrityTests` numeric formatting preservation evidence), layout interchange v1/v2; exact JSON/CSV raw values unaffected.
- **Existing behavioral verification:** `CLI/Tests/run-data-integrity-3e3b-tests.py` (layout model v2 numeric format round trip), iOS format toolbox code, macOS inspector code; no Windows inspector editing test (not implemented).
- **Missing user workflows:** Editing numeric format on Windows; choosing currency symbol/locale in any native UI (Mac/iOS toggle only the stored `enabled`/`decimalCount`; the locale member exists in the shared layout model).
- **Remaining limitations:** `DESIGN-003`/`DESIGN-008` cover exact decimal display/migration and JSON token policy; `BUG-054` (layout interchange dropping numeric formatting) fixed in PR #128.
- **Related defects and design decisions:** `DESIGN-003`, `DESIGN-008`, `BUG-051/052/054` (fixed), `DEBT-008`.
- **Source and test references:** `MADDesigner/Source/MADToolboxFormatViewController.m:130-240`; `Mac/Source/MADMacDesignerViewController.m:964-980, 1709, 1754-1755, 2845-2858`; `Windows/App/Mad.Designer.Windows/Views/DesignerView.xaml:460-464`; `CLI/Source/Authoring/MADCLILayoutInterchange.m`; `CLI/Tests/run-data-integrity-3e3b-tests.py`.
- **Proposed acceptance evidence:** Windows inspector numeric format editor mirroring the shared layout model; documented currency/locale authoring policy and round-trip tests; rendering parity tests for all exporters.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-071 — No per-element date/time formatting; temporal rendering/export is incomplete

- **Capability:** Authoring and rendering date, time and timestamp formats independent of host zone.
- **User-facing purpose:** Present temporal values with the intended field, zone and precision in any report and locale.
- **Underlying engine support:** `MADDataTypeDate/Time/DateTime/TimeStamp` exist, but SQLite declared temporal columns import as Number and the cache stores epoch text without a logical temporal kind; rendering applies a host-zone short formatter; CLI `--time-zone` accepts UTC only; `BUG-028` records temporal type/precision/zone loss. No per-element date format exists in the layout model or store.
- **Platform coverage:** Engine `P`; CLI `P` (`--time-zone UTC` on export; CSV host-zone independent; temporal loss persists); serve `P`; iOS/macOS/Windows Designer `M` (no date/time format control); Viewers `M` (host-zone short rendering only).
- **User-accessible interface:** None for date/time format; only numeric formatting exists.
- **Persistence and round-trip support:** No temporal presentation attribute exists; a versioned contract is pending (`DESIGN-008`).
- **Existing behavioral verification:** `BUG-028`/`BUG-024`/`BUG-029`/`BUG-030` probes and evidence; `MADDataTypeTests`; no per-element format implementation.
- **Missing user workflows:** Choosing date/time format patterns; selecting display zone; preserving source offsets/precision; round-tripping temporal presentation in the document.
- **Remaining limitations:** All temporal policy decisions (logical kinds, ambiguous declared types, export token contract, zone inheritance) are pending under `DESIGN-008`.
- **Related defects and design decisions:** `DESIGN-008` (pending owner decision), `BUG-024`, `BUG-028`, `BUG-029`, `BUG-030`, `BUG-031`.
- **Source and test references:** `MADSqlite3/Source/MADDatabaseSqlite3.m`; `MADAPI/Source/MADDatabaseDataBinding.m`; `MAD/Source/MADDocumentObjectDataReference.m`; CLI export options (`--time-zone` "UTC only in this build").
- **Proposed acceptance evidence:** Owner-approved temporal contract with per-type conversion/display tests across providers, cache encoding, grouping/sorting and exports; per-element format UI and round-trip tests if approved.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-075 — Generated layouts and printable-bound checks are CLI-only; overflow policy pending

- **Capability:** Generating a report layout from query outputs and validating it against printable bounds.
- **User-facing purpose:** Start a table layout quickly and catch columns that will clip on the page before printing.
- **Underlying engine support:** `mad layout init --style table` generates a table model from output keys; `layout check/apply/verify` validate/apply/walk; `layout verify` reports out-of-page or empty elements; the renderer does not clamp horizontally. The confirmed 11-column reproduction (`BUG-005`) overflows a 612 pt page by 53–54 pt and the PDF clips while CSV stays complete.
- **Platform coverage:** Engine `P`; CLI `I` (V for authoring tests: `run-authoring-tests.sh`); serve `—` (no layout generator method); iOS/macOS/Windows Designer `M` (no generated-layout command; designers place elements manually).
- **User-accessible interface:** CLI `layout init/emit/check/apply/verify/preview/kinds`; native canvas/manual placement only.
- **Persistence and round-trip support:** Layout model v1/v2 interchange; `layout apply` writes a new document; user-authored frames must never be silently repaired.
- **Existing behavioral verification:** `BUG-005` measured reproduction; `run-authoring-tests.sh`; `layout verify` diagnostics.
- **Missing user workflows:** "Generate layout" in native designers; page-width-aware generation; blocking out-of-page validation before print/export.
- **Remaining limitations:** Overflow policy (fit, refuse, or warn) is an owner decision; `DESIGN-005` records options/costs.
- **Related defects and design decisions:** `DESIGN-005` (pending owner decision), `BUG-005`.
- **Source and test references:** `CLI/Source/Authoring/MADCLILayoutInterchange.m`; `MAD/Source/MADReportPageBuilder.m` (no clamping); `CLI/Tests/run-authoring-tests.sh`; `docs/project/design/MAD_ELEMENTS_AND_EXTENSIONS.md` ("Bounds and the eleven-column sample").
- **Proposed acceptance evidence:** Owner-selected overflow policy with a regression test for the 11-column reproducer; if a native generator is approved, simulator/WPF layout generation tests matching CLI output.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-076 — Undo, redo and clipboard coverage differs across designers

- **Capability:** Undo/redo, duplicate, cut/copy/paste of layout elements.
- **User-facing purpose:** Edit layouts safely and reuse elements without recreating them.
- **Underlying engine support:** Undo is app-level; the store supports element copy/duplicate via app logic; engine mutations are individual layout operations.
- **Platform coverage:** macOS `V` (Edit menu Undo/Redo/Cut/Copy/Paste/Duplicate/Delete; element clipboard; smoke undo/redo and duplicate checks; `MADMacDocument` undo registration for insert/remove). Windows `P` (Undo/Redo stack with element add/remove/geometry/typography/box-model/content; Duplicate; `UndoRedoTests`, `DesignerAcceptanceTests`; no element cut/copy/paste). iOS `P` (single Undo toolbar button backed by `document.undoManager`; no Redo button, no element copy/paste UI; explorer has file-level copy/move/duplicate). CLI/serve `—` (document-level authoring commands are immutable/new-file based).
- **User-accessible interface:** macOS Edit/context menus and toolbar; Windows Edit commands; iOS toolbar Undo.
- **Persistence and round-trip support:** Undo/duplicate preserve element definitions on all three (including field image, barcode payload mode, formula aggregate — `ElementDefinitionIntegrityTests`).
- **Existing behavioral verification:** macOS smoke "undo-verified"/"duplicate/undo-redo" (group aggregates), `MADMacSmokeTest` designer checks; Windows `UndoRedoTests`, `DesignerAcceptanceTests`, `ElementDefinitionIntegrityTests`; iOS Undo button update code, no dedicated simulator test for redo/copy/paste (absent).
- **Missing user workflows:** Redo and element clipboard on iOS; element copy/paste on Windows; cross-document element paste anywhere.
- **Remaining limitations:** Undo depth/history behavior differs by platform; document-level changes are explicit-save.
- **Related defects and design decisions:** Fixed BUG-027/BUG-056–060 (Mac/iOS undo and aggregate defects); `DESIGN-012`; `DEBT-008`.
- **Source and test references:** `MADDesigner/Source/MADDesignerViewController.m:322-335, 699-703`; `Mac/Source/MADMacDesignerViewController.m:2294-2500, 3143-3218`; `Windows/App/Mad.Designer.Windows/ViewModels/UndoRedoStack.cs`; `Windows/App/Mad.Designer.Windows/ViewModels/DesignerViewModel.cs:87-89, 266-410`; tests listed.
- **Proposed acceptance evidence:** If parity is desired: iOS Redo+element clipboard and Windows element copy/paste with undo, definition-integrity round trips and localization.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-077 — Report label catalogs and presentation localization are CLI-only

- **Capability:** Extracting translatable report labels, checking a catalog and rendering a report in a chosen language/label catalog.
- **User-facing purpose:** Produce a localized version of one report (static labels and label-link text) without changing values or layout.
- **Underlying engine support:** Stable element identities for eligible label text; `mad labels extract/check`; export options `--report-locale`/`--labels` apply a checked catalog at render time; `--time-zone UTC` only; native app UI localization is separate (six languages on Windows; `Localizable.xcstrings` on iOS; Mac/CLI catalogs).
- **Platform coverage:** Engine `I`; CLI `V` (`labels extract/check`; export `--report-locale`/`--labels`; `layout preview` accepts them; `run-authoring-tests.sh`/localization tests); serve `M`: export/layout methods accept no report-locale/labels parameter; iOS/macOS/Windows apps `M` (no per-report language/catalog selection for rendering or export).
- **User-accessible interface:** CLI commands/options only; native apps localize their own UI chrome but not report content.
- **Persistence and round-trip support:** Label catalog is a checked external file applied at render time; document text is unchanged.
- **Existing behavioral verification:** CLI authoring tests and localization test scripts (`run-localization-tests.sh`); no native UI tests (absent).
- **Missing user workflows:** Selecting a report language/catalog in a native Viewer/Designer for preview, print or export; applying catalog to `serve` export for the Windows app.
- **Remaining limitations:** A label catalog must be the one checked against the document; missing/strict translation handling is CLI-only; `serve` protocol would need an additive parameter and capability negotiation if exposed.
- **Related defects and design decisions:** `docs/developers/cli.md` §3.8/§3.10; `docs/project/localization/LOCALIZATION.md` (documentation contract, distinct from report labels); no dedicated design issue.
- **Source and test references:** `CLI/Source/Commands/MADCLILabelsCommands.m`; `CLI/Source/Commands/MADCLIReportCommands.m:3612-3632, 3718-3721`; `CLI/Source/Commands/MADCLIAuthoringCommands.m:1755-1788, 1855-1866`; `CLI/Source/MADCLIServe.m` (no reportLocale/labels handling).
- **Proposed acceptance evidence:** If approved for native apps: a document + checked catalog fixture rendered identically by CLI and each app (HTML/PDF/JSON-report) with strict missing-translation behavior, and a `serve` contract addition with validation and tests.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

---

## 5.5 Capability matrix — Viewing and output

Viewer surfaces. Authoring-only capabilities are intentionally omitted from this
table rather than marked as gaps.

| ID | Capability | Engine | CLI | serve | iOS Viewer | macOS Viewer | Windows Viewer |
|---|---|---|---|---|---|---|---|
| UI-090 | Open a report for viewing and empty/no-result states | V | V | V | V | V | V |
| UI-091 | Pagination and page navigation | I | V | I | V | V | V |
| UI-092 | Zoom and scrolling | — | — | — | V | V | V |
| UI-093 | Rendered preview | I | I | I | V | V | V |
| UI-094 | Persistent or docked live preview | Pr | — | — | — | Pr | Pr |
| UI-095 | Printing | I | — | — | I | V | P |
| UI-096 | Export PDF | I | V | V | I | V | V |
| UI-097 | Export HTML and HTML-flow | I | V | V | M | V | V |
| UI-098 | Export CSV | I | V | V | M | V | V |
| UI-099 | Export JSON (legacy `mad.report/1` and exact `mad.report/2`) | I | V | V | M | V | V |
| UI-100 | Export JSON-report | I | V | V | M | V | V |
| UI-101 | Export text | I | V | V | M | V | V |
| UI-102 | Cached/offline result reads | V | V | V | V | V | V |
| UI-103 | Refresh progress and in-flight cancellation | I | V | M | P | P | P |
| UI-104 | Publication and verification-state presentation | I | P | P | V | V | P |
| UI-105 | Error presentation and recovery actions | I | V | V | V | V | V |
| UI-106 | Selected-result data grid | I | V | V | P | P | P |
| UI-107 | Node-scoped result viewing (selected component) | I | I | I | M | V | V |
| UI-108 | Source-unavailable and credential prompts at refresh | I | V | I | V | V | V |
| UI-109 | Paper-size status and preview | I | — | I | V | V | V |

Notes: UI-091 CLI `result --limit/--offset/--columns` and `export`; serve
`node-result` reads; iOS page slider, status-label "Go to Page", scrubber; macOS
PDF page controls; Windows page commands (`Navigation_StepsWithinBounds`). UI-093
iOS renders page controllers; macOS renders PDF preview in `PDFView`; Windows
renders engine HTML in WebView2 (`ViewerAcceptanceTests Refresh_RendersTheLondonReport`).
UI-094 is the `3E.3D.3` candidate (AppKit/WPF persistent preview) — no
implementation. UI-095 iOS `I`: `UIPrintInteractionController` + print
preview activity, print failure surfaced through the status/alert tests
(`MADStatusLabelRefreshTests`), but no dedicated simulator print-job test was
reviewed; macOS `V` (PDFView print, refuses without layout pages; smoke viewer
checks); Windows `P` (print is the WebView2 HTML preview through the browser
print dialog — `ViewerView.xaml.cs:150-158`; `ViewerViewModelTests Print_*`).
UI-096–101 detailed notes below. UI-102 detailed cross-reference: offline
behaviour is verified by iOS `MADOrdinaryReportTests` (verified offline reopen),
macOS smoke reviewed-result/export suites, CLI tests, and R1.0 T-01 (no
provider contact on cached reads); R1.0 also demonstrated silent incorrect
success for modified caches (BUG-073). UI-103 detailed below. UI-104 detailed
below (cross-refs BUG-079 and `MAD_RESULT_INTEGRITY.md`). UI-105: macOS includes
Locate File, credential prompts, server unreachable alert, connection settings;
iOS statuses + alerts; Windows status/error text, credential window, recovery
offer. UI-106 detailed below. UI-107 detailed in composition §5.3 (UI-040,
UI-053). UI-108: per-source credential prompts in compositions on macOS/iOS
MADQL refresh/Windows `SourceCredentials`; CLI credential flags. UI-109: iOS
paper menu and rendered paper status; macOS inspector/Report > Page Size and
paper status; Windows Viewer paper combo and status.

### Detailed entries for viewing and output gaps

#### UI-097 — iOS export is limited to PDF through the share sheet

- **Capability:** Exporting the reviewed result in the registered formats (HTML, HTML-flow, CSV, JSON legacy/exact, JSON-report, text, PDF).
- **User-facing purpose:** Get report data or a rendered artifact in the format needed for downstream use from any platform.
- **Underlying engine support:** `MADReportExporterRegistry` registers `csv`, `json`, `json-report`, `text`, `html`, `html-flow`, `pdf` (Apple Core Graphics; Cairo+FreeType headless). Exact values (`mad.report/2`) are opt-in through `MADReportExportOptionsExactValues`.
- **Platform coverage:** Engine `I`; CLI `V` (all seven formats; `--exact` for json/json-report; `--deterministic`; `--generation`; `--max-age-seconds`; `--no-clobber`; `--report-locale/--labels/--time-zone`); serve `V` (`export` formats; exact negotiation; node scoping); iOS Viewer `M` except PDF `I` (`MADViewerController+PrintingAndExport.m` presents a `UIActivityViewController` with one PDF item provider `MADActivityItemProviderPdf` plus a Print Preview activity; no format selector or other exporter); macOS Viewer `V` (format popup built from `MADReportExporterRegistry registeredExporterClasses`, preferred order PDF, HTML, HTML-flow, CSV, JSON, JSON-report, text; `json-report` hidden for sources; reviewed-export identity gate; exact values are CLI-only); Windows Viewer `V` (same seven formats; `ViewerAcceptanceTests Export_WritesEveryFormat_WithItsExtension`, `PdfExport_*`, `CsvExport_IsByteIdenticalToTheOneShotCli`, format/selected-node/generation captured at start; exact values not exposed in the UI).
- **User-accessible interface:** iOS share sheet/print preview (PDF only); macOS Export… save panel with format popup; Windows Viewer Export save dialog with format selector; CLI `export`; serve `export`.
- **Persistence and round-trip support:** Exports are derived artifacts; destination preserved on pre-commit failure (reviewed exports refuse changes during the panel; Windows stages beside target; CLI stages `.part`).
- **Existing behavioral verification:** macOS smoke reviewed-export identity and "Exported London.mad as … (bytes)" across formats; Windows `ViewerAcceptanceTests` all formats + CSV byte-identity with CLI; CLI export tests (`run-cli-tests.sh`, signal/export interrupt tests); R1.0 D-01 baseline verified all CLI/serve formats.
- **Missing user workflows:** HTML, HTML-flow, CSV, JSON, JSON-report and text export from iOS; exact-value export in native apps (no UI option; only CLI `--exact` and serve `exact`); deterministic/no-clobber/generation/max-age options in native exports.
- **Remaining limitations:** iOS exports only a rendered PDF (still subject to the verified-result refusal before print/export). Headless HTML omits colors and images on Linux/Windows; JSON report exact contract is additive.
- **Related defects and design decisions:** `docs/project/design/MAD_UX3_ORDINARY_REPORT_EXECUTION.md`; `BUG-076` (HTML incomplete success, R1.0 intake); other R1.0 findings in `BUGS.md`; `DESIGN-014` (verification boundary before export); `DEBT-002` (HTML base64 per placement).
- **Source and test references:** `MADDesigner/Source/MADViewerController+PrintingAndExport.m:98-178`; `MAD/Source/MADReportExporterRegistry.m`; `MAD/Source/MADReportExporter*.m`; `Mac/Source/MADMacViewerViewController.m:2142-2228`; `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs:25-70, 496-610`; `Windows/App/Mad.Designer.Windows.Tests/ViewerAcceptanceTests.cs`; `CLI/Source/Commands/MADCLIReportCommands.m` (`exportOptions`); `CLI/Source/MADCLIServe.m` (`export`, exact flag); `CLI/Tests/run-cli-tests.sh`.
- **Proposed acceptance evidence:** If approved: an iOS export sheet presenting the registered formats with the same verified-identity gate, destination preservation and format bytes matching the CLI for the same generation, plus UI tests.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-103 — In-flight refresh cancellation lacks a user-facing control on every native platform

- **Capability:** Cancelling an in-progress refresh cooperatively while preserving the previous verified publication and staging cleanup.
- **User-facing purpose:** Stop a slow or wrong query without waiting for it to finish, leaving the previous report intact.
- **Underlying engine support:** `MADOperationRefresh`/`MADOperationRefreshComposed`/`MADQLDocumentRefresh` support cooperative cancellation before commit; a late cancellation after publication is ignored (committed effect reported); CLI installs `SIGINT` handlers for cooperative cancellation (`run` cancels the executor; `export` stages `.part` and preserves destination); `serve` has no cancel method.
- **Platform coverage:** Engine `V` (cancellation tests in engine/CLI/Windows suites); CLI `V` (`run` SIGINT test coverage; `run-signal-*.py`, `run-export-interrupt-tests.py`); serve `M` (no request cancels an in-flight `refresh`; process-level shutdown/close is not a refresh cancellation contract); iOS Viewer `P` (no Cancel button; `cancelActiveRefresh` cancels when the controller deallocates, disappears, leaves the parent or the document changes; status strings distinguish cancellation and preserve the previous result; `testCancelledRefreshKeepsPriorVerifiedPublicationAndCleansStaging`, status label tests); macOS Viewer `P` (`MADMacDocument -cancelRefresh` exists and is called programmatically by the smoke test (`MADMacSmokeTest.m:3536, 3575`) and a payroll tool, but no user-facing control or menu item invoking it was found in `Mac/Source`; `invalidateRefreshForDocumentChange` cancels on document change; refresh button disabled while refreshing; status messages distinguish cancellation; smoke viewer-status suite); Windows Viewer `P` (indeterminate progress bar and `IsBusy`; `RefreshCommand` awaits a synchronous `serve refresh` call in `EngineService`; no cancel command or request; "user cancelled" only dismisses credential dialogs; no in-flight cancellation).
- **User-accessible interface:** CLI Ctrl-C/SIGINT; iOS refresh lifecycle cancellation; macOS document-change invalidation (programmatic `cancelRefresh` only); Windows none.
- **Persistence and round-trip support:** Cancellation before publication leaves the previous generation intact; cancellation after commit is reported as committed (no rollback).
- **Existing behavioral verification:** iOS `MADOrdinaryReportTests testCancelledRefreshKeepsPriorVerifiedPublicationAndCleansStaging`, `MADStatusLabelRefreshTests` cancellation status; macOS smoke viewer-status and reviewed-result cancellation checks; CLI signal-production/signal-lifetime/export-interrupt tests; Windows `DocumentViewModelTests` busy-state tests (no cancellation).
- **Missing user workflows:** A Cancel action during a long refresh in any native app (and a `serve` cancel method if the Windows app is to offer one); cancellation must never leave a partial publication or destination change.
- **Remaining limitations:** Cancellation is cooperative at defined points; a cancellation request arriving after commit must report the committed generation; the visible-page aggregate scheduler has its own `DEBT-015` in-flight cancellation limitation.
- **Related defects and design decisions:** `DEBT-015` (scheduler cancellation); fixed BUG-041 (superseded refresh), BUG-049 (reload/cancellation error propagation); `docs/project/design/MAD_UX3_ORDINARY_REPORT_EXECUTION.md`; `MAD_DOCUMENT_LIFECYCLE.md` §5.
- **Source and test references:** `MADDesigner/Source/MADViewerController.m:1263-1285, 1460-1475`; `Mac/Source/MADMacDocument.m:2335-2350`; `Mac/Source/MADMacViewerViewController.m:291-447, 1188-1220`; `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs:121, 500-620`; `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs:508-537`; `CLI/Source/Commands/MADCLIQueryCommands.m:1099-1121`; `CLI/Source/Commands/MADCLIReportCommands.m` (export signal state); `CLI/Tests/run-signal-production-tests.py`, `run-export-interrupt-tests.py`.
- **Proposed acceptance evidence:** A native Cancel control wired to the existing cooperative cancellation (on Windows through an additive `serve` cancellation contract with capability negotiation), with tests proving prior publication/destination preservation, committed-effect reporting and staging cleanup on all platforms.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-104 — Verification state is not fully presented: legacy compatibility reads are unlabeled on CLI/serve/Windows

- **Capability:** Showing whether a displayed result is verified against its publication receipt, legacy/unverified, stale, invalid or missing.
- **User-facing purpose:** Users and automation must be able to tell a verified result from an unverified compatibility read before trusting or exporting it.
- **Underlying engine support:** Receipt validation establishes identity, definition/parameter binding, map agreement and row-file existence; it does not verify row content (R1.0 finding BUG-073). `MADDocumentExecution` exposes Verified/Legacy/Invalid/Missing states. UIKit (`MADocument`) reads only Verified and refuses Legacy; macOS tracks a reviewed snapshot and refuses exports when publication verification fails; the headless path (`MADHeadlessDocument` used by CLI, `serve` and therefore Windows) keeps a legacy compatibility reload when only a stable map exists.
- **Platform coverage:** iOS Viewer `V` (strict verified reads; status strings for missing result, older cache format, unverified/could-not-verify, design preview, stale query; export/print verifies first; `MADOrdinaryReportTests testMissingCorruptAndLegacyCachesAreRefusedAndRefreshRecovers`, `MADStatusLabelRefreshTests`). macOS Viewer `V` (reviewed-result verification before export; receiptless cache refused with actionable reason in smoke reviewed-result suite; status line shows previous result with refresh date on failure/cancellation). Windows Viewer `P` (status/badge shows document type, result state, generation published time; over `serve` it inherits the headless legacy compatibility path where a stripped modern cache can be accepted with no unverified label — R1.0 C4-04c/D-10, BUG-079). CLI `P` and serve `P` (`inspect` reports `available`/`rowCount`; `result --summary`; legacy compatibility reads return rows with no unverified label; R1.0 C4-04c/D-10, BUG-079; `inspect` can also report available when rows are unreadable — BUG-077). Engine `I`.
- **User-accessible interface:** iOS status label + refusal alerts; macOS status line/refusal alerts; Windows status/badge/error text; CLI `inspect`/`result --summary`; serve `document-info`/`node-result`.
- **Persistence and round-trip support:** Legacy compatibility exists for pre-receipt caches; stripping all modern artifacts is indistinguishable from a genuine legacy cache.
- **Existing behavioral verification:** iOS `MADOrdinaryReportTests`; macOS smoke reviewed-result/reviewed-export suites; R1.0 experiments C4-04a–d, D-10, and surface matrix (legacy accepted without label).
- **Missing user workflows:** An explicit unverified/legacy indication (capability-negotiated field/code) on CLI/serve/Windows machine and human surfaces, or refusal in verified contexts; a visible integrity/verification state for confirmed-invalid data once discovered (owner direction D1 in `../design/MAD_RESULT_INTEGRITY.md`).
- **Remaining limitations:** Content damage is currently undetectable by any surface (BUG-073); legacy policy and machine-contract additions are pending owner decisions (`DESIGN-014`).
- **Related defects and design decisions:** `BUG-073`, `BUG-077`, `BUG-079` (this audit); `DESIGN-010` (UIKit trust boundary), `DESIGN-014` (pending); `../design/MAD_RESULT_INTEGRITY.md` D1/D3; `ENGINEERING_PRINCIPLES.md` "Report Integrity".
- **Source and test references:** `MAD/Source/MADDocumentExecution.h:42-50, 171-179`, `.m:327-329, 777-980`; `MAD/Source/MADocument.m:296-315, 523-566, 1556`; `Mac/Source/MADMacDocument.m:1173-1240`; `MAD/Source/MADPublicationReceipt.m`; `CLI/Source/Commands/MADCLIReportCommands.m` (`inspect`, `result --summary`); `CLI/Source/MADCLIServe.m` (`MADCLIServeLoadPublicationIfNeeded`); iOS `MADOrdinaryReportTests`, `MADStatusLabelRefreshTests`. R1.0 evidence C4-04c/d, D-09/D-10 (private assessment).
- **Proposed acceptance evidence:** Surface tests for every interface proving a legacy/stripped-modern cache is either refused or explicitly labelled unverified, with capability negotiation and negative tests; `inspect`/`summary` report verification state accurately; cross-reference acceptance tests in R1.0 §14 C.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-106 — Selected-result data grid is unbounded on desktop and partial on iOS

- **Capability:** Browsing materialized rows of a selected result in a bounded, identity-aware grid.
- **User-facing purpose:** Inspect the actual cached rows without rendering paginated report pages, on large results without exhausting memory.
- **Underlying engine support:** `MADReportExportSource` streams rows with offset/limit; no shared bounded result-view protocol exists; report rendering pins a generation, but the row grids have no equivalent selected/fixed-result contract.
- **Platform coverage:** iOS `P` (no result-row grid in the Viewer; the query builder's sample-table preview requests a 255-row range when no range is set — `MADQuerySampleDataTableRange.m:141` — and is a design-time sample, not a selected-result view). macOS `P` (Viewer row grid for a layout-less source builds an in-memory array of row dictionaries; smoke per-node reports "a layout-less source grids"; all rows materialized). Windows `P` (`ViewerViewModel.SetNodeRows` displays a WPF DataGrid fed by `NodeResult` rows; `ToDataTable()` materializes the result; `ViewerViewModelTests SetNodeRows_ShowsTheGridAndReportsTheRowCount`, `CompositionNodeReportsTests ALayoutlessSource_ShowsARowGrid_NotAnError`). CLI `V` (`result --limit/--offset/--columns/--format`, NDJSON streaming; bounded slices). serve `V` (`node-result` with paging/summary/exact; protocol tests).
- **User-accessible interface:** macOS/Windows Viewer row grid for layout-less sources; iOS no result grid; CLI `result`.
- **Persistence and round-trip support:** Grid reads a pinned result generation; desktop rows can change under the user when a refresh publishes (no selected-generation pin contract for the grid).
- **Existing behavioral verification:** Windows `ViewerViewModelTests` row grid tests, `CompositionNodeReportsTests`; macOS per-node smoke row grid; CLI result tests; no large-grid memory measurement reviewed for the desktop grids.
- **Missing user workflows:** A shared bounded/paged result view protocol for large results; fixed-versus-live generation semantics; an iOS result grid.
- **Remaining limitations:** `DESIGN-006` records options: shared paged result view, live vs fixed browsing, iOS sample-table cap; no public API/UI is authorized until the owner decides.
- **Related defects and design decisions:** `DESIGN-006` (pending owner decision); `FUTURE_FEATURES.md` §6 (preview paging); `DESIGN-010` (selected result pin).
- **Source and test references:** `Mac/Source/MADMacViewerViewController.m:1488-1544, 2110-2140`; `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs:371-420`; `MADDesigner/Source/MADQueryViewController.m:446-520`; `MAD/Source/MADQuerySampleDataTableRange.m:141`; `MAD/Source/MADReportExportSource.h` (`rowReaderFromRow:limit:error:`).
- **Proposed acceptance evidence:** Owner-approved bounded result-view contract with generation identity, paging/memory measurements on a large fixture, and platform tests showing identical row slices and refusal/key behavior on stale or invalid results.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

---

## 5.6 Capability matrix — Automation, `serve`, and headless surfaces

Includes Linux headless explicitly. Linux compiles the same engine and CLI source
in the pinned Docker toolchain; it has **no native Designer or Viewer**.

| ID | Capability | Engine | CLI | serve | Linux headless | Notes |
|---|---|---|---|---|---|---|
| UI-120 | CLI discovery and machine contracts: `help`, `version`, `capabilities`, `contract`, `completion`, `doctor`, `formats`, `locales`, `demo` | I | V | — | V | `docs/developers/cli.md` §3.1; `contract-conformance.py`; Linux CLI suites |
| UI-121 | CLI report execution: `inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`, `export`, `write` | V | V | — | V | Seven shipped report verbs plus `serve`; `run-cli-tests.sh`, `run-sales-first-report-tests.sh` |
| UI-122 | CLI authoring: `create`, `madql save/emit/apply`, `layout emit/init/check/apply/verify/preview/kinds`, `labels extract/check`, `sources capture/compare/check/apply`, `diff`, `compose init/check/build` | I | V | — | V | `run-authoring-tests.sh`, `run-madql-*`; every write is a new file, inputs never edited in place |
| UI-123 | CLI credentials: `status`, `add`, `list`, `check`, `remove`, `link`, `uses`, `rotate`, `enable`, `disable`, `delete`, `template` | I | V | — | V | `run-credential-tests.sh`/`run-credential-offline-tests.sh`; no plaintext password arguments |
| UI-124 | `serve` protocol methods: `engine-info`, `open`, `create`, `create-empty`, `test-connection`, `connection`, `apply-connection`, `describe`, `query`, `query-model`, `document-info`, `add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs`, `add-table`, `remove-table`, `add-link`, `set-link-type`, `swap-link`, `delete-link`, `add-predicate`, `remove-predicate`, `add-group`, `remove-group`, `validate-sql`, `apply-sql`, `barcode-types`, `layout-model`, `add-element`, `remove-elements`, `duplicate-elements`, `move-elements`, `set-element-geometry`, `set-element-content`, `set-element-typography`, `set-element-box-model`, `set-element-numeric-format`, `set-section`, `set-paper-size`, `refresh`, `export`, `node-result`, `write`, `close`, `shutdown` | I | I | V | V | `CLI/Source/MADCLIServe.m`; Windows `EngineService` is the main client; protocol/registry tests; `serve-parameter-identity.py` |
| UI-125 | Recovery lifecycle over `serve`: `recovery-list`, `recovery-checkpoint`, `recovery-recover`, `recovery-adopt`, `recovery-discard`, `recovery-close` | I | — | I | I | `docs/developers/cli.md` §3.11; no standalone CLI recovery command (headless automation uses `serve`) |
| UI-126 | Windows WPF app as a `serve` client (no direct framework link) | — | — | — | — | Architecture fact: `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs` spawns `mad.exe serve`; UI coverage is bounded by serve methods plus client logic |
| UI-127 | Linux headless engine/CLI/`serve` (no native Designer/Viewer) | V | V | V | V | Linux suites govern headless behavior; Docker toolchain; native apps intentionally absent (`—`) |
| UI-128 | Reproducible document write (`mad write --reproducible`) | I | V | I | V | `docs/developers/cli.md` §3.7.1; `Linux/Tests/MADArchiveManagerTests.m` pins byte identity |
| UI-129 | Headless PDF export (Cairo + FreeType) vs Apple Core Graphics | I | V | V | V | `MADReportExporterPDFCairo`; `docs/developers/build/pdf.md`; Linux/Windows HTML/JSON-report run headless |
| UI-130 | CLI live cancellation (`SIGINT`) for `run` and interrupted export | I | V | — | V | Cooperative cancellation; late cancellation after commit ignored; signal tests |
| UI-131 | Localized CLI messages (six languages) and machine-invariant contracts | I | V | — | V | `CLI/Resources/Messages.json`; `docs/developers/cli.md` §3.8; `run-localization-tests.sh` |

Notes: UI-124 serve lacks a cancel method (UI-103), report presentation
localization parameters (UI-077), MADQL-text methods (UI-028/029), a node-removal
method (UI-045), and a standalone query-sort method (UI-024); each is recorded in
its domain entry rather than duplicated here. UI-125 recovery commands are
documented and exercised by macOS/Windows clients; CLI itself has no recovery
subcommand (recorded as `—`). UI-127 Linux CI builds and tests the engine and CLI;
this assignment did not rebuild or rerun them.

---

## Resolved coverage

No rows have been resolved yet. When a gap closes, move its detailed entry here
verbatim with the closing evidence and revision, and leave the matrix row with
its new status and a "resolved" pointer under the domain table.

---

## Provenance and limitations

- **Audit:** Stage R1.0G initial capability inventory, 2026-12-21, source
  revision `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`.
- **Method:** source inspection of the shared engine, CLI registry, `serve`
  dispatch table, exporter registry, native application sources, menus,
  view-models/controllers and the existing test inventories; cross-checked with
  `docs/developers/cli.md`, `docs/developers/madql-spec.md`,
  `docs/composition.md`, the composition design documents and register entries.
- **Not performed:** no application controls were exercised at runtime during
  this assignment; no simulator/build/test suite was rerun for this register.
  `V` entries therefore rest on existing repository tests/recorded evidence, not
  on new execution. Entries marked `U` name the specific investigation needed.
- **ID range:** UI-001 through UI-109 (plus detailed entries with the same IDs,
  including UI-040, UI-045, UI-050, UI-053, UI-055, UI-064, UI-066, UI-068,
  UI-069, UI-070, UI-071, UI-075, UI-076, UI-077, UI-097, UI-103, UI-104,
  UI-106). The next free number is UI-110; verify with the collision check above.
- **Known limits of this inventory:** iOS runtime behaviour for compositions and
  revision-5 MADQL documents; Windows/iOS field-image handling; preservation of
  unsupported content; exact native export fidelity for field images; and live
  provider flows on iOS/Windows are explicitly `U` or `I` rather than `V`.

### Proposed validation extensions (not implemented; require approval)

1. Extend `scripts/docs/check_registers.py` (or a sibling checker) to validate
   `UI_COVERAGE.md`: stable unique `UI-NNN` headings with the required fields,
   duplicate-ID detection against the other registers, and matrix ID
   cross-references. The current script only parses `BUGS*`, `TECHNICAL_DEBT*`
   and `DESIGN_ISSUES*` files and checks links in a fixed file list.
2. Add `mad-ui-coverage` to the guide list in
   `scripts/dev/check_mad_skills.py` so its header, description and anchors are
   validated automatically.
3. Optionally check that every detailed gap entry carries the five distinction
   fields and a reviewed revision.

No script was changed in R1.0G; these are recorded as proposals for later
approval.
