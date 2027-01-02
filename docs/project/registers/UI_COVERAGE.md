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
| UI-003 | Open an existing portable document container and standard report | V | V | V | V | V | V |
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
- **BUG-112 safety note (2026-12-31, branch `fix/bug112-sqlite-source-preservation`, in review):** source connection admission and path resolution no longer delete, truncate, recreate or replace any configured SQLite source file (including zero-length files and >2 GiB files on Windows); a zero-length source now reports the new `MADDatabaseSqlite3ErrorFileEmpty` and falls to the generic refresh error alert, while missing/unreachable sources keep the existing macOS Locate File flow (`FileNotFound`/`ConnectFailed`). No new user-facing capability, workflow or platform-parity claim is added; all rows above remain as recorded.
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
| UI-028 | Standalone MADQL authoring (run, check, plan) | I | V | M | M | M | M |
| UI-029 | MADQL document round trip (save, emit, apply) | I | V | M | M | M | M |
| UI-030 | Open and refresh revision-5 MADQL documents in native apps | I | V | V | I | V | I |
| UI-113 | Edit a revision-5 MADQL document's layout/query in native designers | I | V | I | U | U | U |
| UI-031 | Query canvas arrangement and position persistence | I | — | — | P | P | P |
| UI-032 | Schema capture, comparison and reviewed source migration | I | V | — | M | M | M |

UI-003 opens the portable container and loads a standard report; composition
container opening is recorded in UI-040 and revision-5 MADQL opening/refresh in
UI-030. UI-030 is split from UI-113: open/refresh of a revision-5 MADQL document
is implemented (macOS smoke-verified; iOS/Windows source-confirmed only), while
native editing of such a document's layout/query is unverified. UI-028/UI-029
have no `serve` method (serve handles documents, not MADQL program text).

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
`query`, `validate`. UI-027 is detailed below. UI-028/UI-029/UI-030/UI-113 detailed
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
- **Platform coverage:** Engine `I`; CLI `V` (`mad run/check/plan/refresh/export` with `--param NAME=JSON`/`--params FILE`; parameterized receipt tests; `serve-parameter-identity.py`); serve `V` (`open`/`refresh`/`node-result`/`export` parameter values; mismatch refusal; `serve-parameter-identity.py`). iOS Designer/Viewer `M`; macOS Designer/Viewer `M` (the engine-facing `MADMacDocument.parameterValues` property and verification plumbing exist, but no UI or caller sets values); Windows Designer/Viewer `M` (`EngineService` has no parameter option on refresh/export calls and the UI offers none).
- **User-accessible interface (existing entry points):** CLI `--param`/`--params`; serve `open`/`refresh`/`export` parameter JSON; no native control, prompt or editor.
- **Persistence and round-trip support:** Declarations persist in revision-5 MADQL documents; values never persist by design. Native apps can open the document but cannot supply values.
- **Existing behavioral verification:** CLI MADQL parameter tests and `CLI/Tests/serve-parameter-identity.py`; macOS smoke correction parameterized reopen/refusal exercises engine verification; no UI test.
- **Missing user workflows:** Parameter authoring/editing in a designer; a value-entry prompt before refresh; visible parameter identity and mismatch error in the apps; choosing parameters for offline cached reads.
- **Remaining limitations:** A parameterized document cannot be refreshed or verified from any native app today; this is a significant cross-platform workflow gap.
- **Related defects and design decisions:** `DESIGN-008` (type fidelity), `docs/project/design/MAD_TYPED_PARAMETERS.md`, `docs/project/design/MADQL_PERSISTENCE.md`; R1.0 receipt v3 decisions in `../design/MAD_RESULT_INTEGRITY.md` keep parameter identity fields.
- **Source and test references:** `MAD/Source/MADQL/MADQLStatement.h:412-425`; `CLI/Source/Commands/MADCLIQueryCommands.m` (`runOptions` `--param`/`--params`), `MADCLIReportCommands.m` (refresh/export options); `CLI/Source/MADCLIServe.m:410-421, 1032-1044, 1938-2010`; `Mac/Source/MADMacDocument.m:1087-1115` (property with no UI caller); `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs` (no parameter fields in `RefreshAsync`/export calls); `CLI/Tests/serve-parameter-identity.py`.
- **Proposed acceptance evidence:** A native parameter-entry workflow using the shared declaration model with validation before credential/connection, exact value-to-receipt binding, mismatch refusal that preserves destinations, and no value persistence; tests on at least one Apple simulator suite and Windows.
- **R1.0C independent-review UX note (2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged):** `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §9.4 records the required future interactive **refresh-time parameter entry** workflow for the applicable native apps (iOS/macOS/Windows Designer/Viewer), using the same typed declaration/validation model as CLI/`serve` and future scheduling/centralized processing, with validation before credentials/connections/publication and no value persistence. It also records the need for displayed results to identify their parameter context clearly without exposing sensitive values unnecessarily, and not to silently relabel old data under changed input values (refresh/new execution required, mismatch refusal preserves destinations). Current native status remains `M` (no GUI/prompt) and no GUI implementation is authorized; this note only records the UX requirement/acceptance direction.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit).

#### UI-028 — Standalone MADQL authoring (run, check, plan) is CLI-only

- **Capability:** Writing, checking, planning and executing standalone MADQL programs against declared sources and typed parameters.
- **User-facing purpose:** Define a report query in the portable MADQL language and run it with a chosen source binding.
- **Underlying engine support:** `MADQL` parser/planner/executor, source descriptors, typed parameter declarations and `MADQLDocumentProvider`; parameters are validated before credentials/connections and never persisted.
- **Platform coverage:** Engine `I`; CLI `V` (`mad run|check|plan`, aliases `madql run|check|plan`, `--bindings`, `--param/--params`, `--format`, `--out`, `--json`; documented in `docs/developers/cli.md` §3.2 and tested by `CLI/Tests/run-madql-select-tests.sh` and related scripts); serve `M` (no method accepts MADQL program text; matrix matches); iOS/macOS/Windows Designer `M` (no MADQL editor). `serve` serves documents, not program text.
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

#### UI-030 — Native apps can open and refresh revision-5 MADQL documents; classic composition refresh is separate

- **Capability:** Opening and refreshing a document saved from a modern MADQL program in the native applications (distinct from native MADQL authoring and from classic composition refresh, UI-052).
- **User-facing purpose:** A modern MADQL-defined report stays portable: it can be opened, refreshed from its declared sources and viewed on iOS, macOS and Windows without re-authoring it.
- **Underlying engine support:** `MADQLDocumentPersistence` reads the stored program; `MADQLDocumentRefresh` executes it and publishes through the shared result contract; `mad serve` refresh/export handlers branch to `MADQLDocumentRefresh` for MADQL stores (`MADCLIServe.m:1526, 1711, 1856`).
- **Platform coverage:** Engine `I`; CLI `V` (refresh/result/export on revision-5 documents; CLI MADQL suites); serve `V` (open/refresh/export via the shared engine; parameterized revision-5 serve tests); macOS Designer `V` (smoke correction `external-madql` performs a successful document refresh on a MADQL document and then verifies refusal after external definition replacement, exercising `MADMacDocument -refreshMADQLDataWithDocument:`; no layout-authoring test); iOS Designer `I` (`MADOperationRefreshReload.m:177-178, 266-370` enters `executeMADQL` for `store.isMADQLStore`, resolves source descriptors/credentials and calls `MADQLDocumentRefresh`; no simulator test exercises this path); Windows Designer `I` (WPF refresh goes through `serve`, which supports MADQL stores via the shared engine; no Windows runtime test of a revision-5 document through WPF).
- **User-accessible interface:** Native Open and Refresh/Viewer; CLI `run`/`refresh`/`result`/`export`; serve `open`/`refresh`/`export`.
- **Persistence and round-trip support:** Revision-5 store and container capabilities; native save preserves the store archive (archive manager records `madql`). Native *editing* of a revision-5 document is classified separately in UI-113.
- **Existing behavioral verification:** CLI MADQL document/refresh/export suites (`run-madql-document-tests.sh`, `run-madql-stage3d*.py`, `run-data-integrity-3e3b-tests.py`); macOS smoke correction `external-madql` (initial refresh and external-replacement refusal) and parameterized reopen checks; Windows `MADQLTests` cover the engine, not the WPF document workflow; no iOS simulator test.
- **Missing user workflows:** Native typed-parameter entry for parameterized documents (UI-027); native MADQL authoring/emit/apply (UI-028/UI-029); verified native layout/query editing (UI-113).
- **Remaining limitations:** iOS `I` is source-confirmed with no runtime test; Windows `I` relies on the shared serve path with no WPF test; classic composition refresh is not this capability (UI-052 Missing on iOS).
- **Related defects and design decisions:** `docs/project/design/MADQL_PERSISTENCE.md`, `MADQL_IMPLEMENTATION_MAP.md`; `DESIGN-008`; `MAD_CLEANUP_RELIABILITY.md`.
- **Source and test references:** `MADDesigner/Source/MADOperationRefreshReload.m:177-370`; `Mac/Source/MADMacDocument.m:2374-2460, 2563-2564`; `Mac/Tests/MADMacSmokeTest.m` correction `external-madql` and parameterized checks; `CLI/Source/MADCLIServe.m:1526, 1711, 1856`; `CLI/Source/Commands/MADCLIReportCommands.m` (`isMADQLStore` refresh branch); `MAD/Source/MADHeadlessDocument.m:390`, `MAD/Source/MADocument.m:1200`.
- **Proposed acceptance evidence:** Fixture revision-5 MADQL documents opened and refreshed on iOS simulator and Windows WPF (or documented limitation), including a source failure and a parameterized refusal; keep the existing CLI/macOS evidence.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit; corrected during R1.0G review).

#### UI-113 — Native editing of a revision-5 MADQL document is unverified

- **Capability:** Editing a revision-5 MADQL document's layout or query definition in the native designers and saving/emitting a faithful result.
- **User-facing purpose:** A user who opens a modern MADQL-saved document in a designer expects layout or query edits to persist and re-emit without corrupting the stored MADQL definition.
- **Underlying engine support:** Revision-5 store persists the MADQL structural definition, canonical text/digest and stable query/field bridge rows alongside layout sections; `MADQLDocumentPersistence`/authoring expose canonical emit and apply for CLI; `serve` layout and query-model mutations edit the shared store.
- **Platform coverage:** Engine `I`; CLI `V` (`madql apply`/`emit`/`layout apply`/`layout check` suites verify lossless or refusal); serve `I` (query-scoped layout/query-model mutations reach the store; no MADQL round-trip test through serve); iOS Designer `U`; macOS Designer `U`; Windows Designer `U` (no test re-emits a revision-5 document after a native Designer/Query edit; the native designers edit the legacy Rptq projection, so how those edits map to the stored MADQL definition is unestablished).
- **User-accessible interface:** Native Open/Save and Designer/Query workspaces on a revision-5 document; CLI authoring commands.
- **Persistence and round-trip support:** Native save preserves the store archive for untouched content; whether layout/query edits keep canonical MADQL text, digest and binding rows coherent is unverified.
- **Existing behavioral verification:** CLI `run-madql-document-tests.sh`, `run-madql-apply-formula-tests.py`, `run-authoring-tests.sh`; `Linux/Tests/MADQLDocumentPersistenceTests.m`; no native UI round-trip test.
- **Missing user workflows/proof:** A documented supported native editing surface for revision-5 documents (or explicit refusal), with fixture tests re-emitting canonical MADQL after a native layout/query edit.
- **Remaining limitations:** Previously bundled into UI-030; split because open/refresh is implemented while native editing is unverified.
- **Related defects and design decisions:** `docs/project/design/MADQL_PERSISTENCE.md`, `MADQL_IMPLEMENTATION_MAP.md`; `DESIGN-008`, `DESIGN-011`; `DESIGN-014`/`DESIGN-015`.
- **Source and test references:** `MAD/Source/MADQL/MADQLDocumentPersistence.m`; `MAD/Source/MADQL/MADQLDocumentAuthoring.m`; `MADDesigner/Source/MADDesignerViewController.m` / `MADQueryViewController.m` (legacy Rptq editing); `Mac/Source/MADMacDesignerViewController.m`; `Windows/App/Mad.Designer.Windows/ViewModels/{DesignerViewModel,QueryViewModel}.cs`.
- **Proposed acceptance evidence:** Revision-5 fixture edited in each native designer (layout and query), saved, re-emitted via `mad madql emit` and compared (or explicitly refused before save); no runtime investigation performed in R1.0G.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit; split during R1.0G review).

#### UI-031 — Query canvas layout is session-local on desktop and device-local on iOS

- **Capability:** Deterministic arrangement and persistence of query-table cards.
- **User-facing purpose:** Keep a query graph readable and stable across reopen, without overlapping cards or losing manual placement.
- **Underlying engine support:** None persists positions; query tables are semantic rows without canvas geometry.
- **Platform coverage:** Engine `I` (no position storage; query tables are semantic rows without canvas geometry). iOS `P` (centers plus scroll offset/zoom archived in a filename-keyed local cache, not in `.mad`; viewport-dependent insert and missing-definition `(0,0)` reproduce overlaps — see `DESIGN-009`). macOS `P` (session-only `cachedFramesByTableID`; Arrange preserves resized widths with fixed strides causing overlap). Windows `P` (session-only `_positions`, stale positions after remove/add). CLI/serve `—` (no canvas).
- **User-accessible interface:** macOS Query > Arrange Tables; Windows Arrange Tables command; iOS query visualization auto-layout/cache.
- **Persistence and round-trip support:** Positions are not stored in the portable document on any platform.
- **Existing behavioral verification:** UX.2B deterministic overlap calculations (private evidence summarized in `DESIGN-009`; see also `BUG-033`); `QueryCanvasTests`, `QueryViewModelTests` (Windows zoom/clamp), iOS `MADQueryVisualizationCacheManager`.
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
| UI-040 | Open an existing composition container | V | V | V | U | V | V |
| UI-041 | Create a composition (new, from existing reports) | I | I | I | M | V | V |
| UI-042 | Convert an ordinary report to a composition | I | — | I | M | V | V |
| UI-043 | Import reports as child nodes | I | I | I | M | V | V |
| UI-044 | Create nodes: root query, new-source query, upstream table | I | P | I | M | V | V |
| UI-045 | Remove a composition node | P | M | M | M | P | P |
| UI-046 | Select and navigate nodes in the workspace | I | P | I | M | V | V |
| UI-047 | Create relationships (joins) between nodes | I | P | I | M | V | V |
| UI-048 | Edit relationships (join type, swap, delete) | I | — | I | M | V | V |
| UI-049 | Select and present the composition root as the default target | I | I | I | U | V | V |
| UI-050 | Edit component queries (visual; SQL restriction) | I | P | P | M | P | P |
| UI-051 | Edit component report layouts | I | P | I | M | V | V |
| UI-052 | Refresh the whole composition graph (root and all components) | I | I | I | M | V | V |
| UI-112 | Refresh an individual composition component independently | X | X | X | M | X | X |
| UI-053 | View, print and export per node | I | I | I | M | V | V |
| UI-054 | Save and reopen compositions with per-node layouts | I | V | I | U | V | V |
| UI-055 | Preserve unsupported content across composition edit/save | P | P | P | P | P | P |
| UI-056 | Cross-platform composition editing parity (demonstrated common workflows) | — | — | — | M | P | P |

Samples and fixtures: `Samples/Reports/Chinook-Composition.mad` and
`Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad` (with the
`Samples/Screenshots/composition-*.png` set and public `docs/composition.md`)
demonstrate desktop composition workflows; they do not establish iOS capability.
The Windows test project carries `Fixtures/invoices.sqlite` and
`Fixtures/payments.sqlite` for its self-contained composition acceptance tests.

Notes: UI-040 is narrowed to opening the composition container; the related
behaviors are classified separately and consistently in the detailed UI-040 table
(container open, root presentation, classic composed refresh, MADQL-created report
refresh, component selection, per-component refresh, composition graph editing and
revision-5 MADQL document editing). iOS container open is `U` (shared archive path,
no composition test); calling classic composed refresh on iOS is `M` (the composed
refresh operation is not invoked by the iOS refresh path); the MADQL-store refresh
path is implemented on iOS (UI-030 `I`). UI-044 CLI `P`: `mad compose
init/check/build` imports and joins saved documents offline with candidate join keys
and outputs, but there is no CLI command to add a new source connection or one
upstream table interactively (those operations are `serve` methods and native UI).
UI-045: no `remove-query`/delete-node command or serve method exists; detaching an
upstream table from the parent removes the relationship/reference (Mac/Windows
Remove Table), but the child query itself is not deleted. UI-047 CLI `P`: joined
roots are built by compose manifests or MADQL composition, not interactive link
editing. UI-050 `P` on macOS/Windows/CLI/serve: visual component-query editing and
view-model/layout mutations work, while SQL text entry for a composed root or
composing node is intentionally refused; iOS has no component query editor (`M`).
UI-051 CLI `P`: `mad layout emit/check/apply` addresses a node via
`--query`/`--root`; no interactive layout authoring. UI-052: refresh is the whole
graph on every surface (`mad refresh` rejects `--rows` on a composed document:
"`--rows` applies to a standard report; a composed document refreshes its whole
graph"); the selected node's result is displayed afterwards. UI-112 `X`
(Intentional): per-component independent refresh is not offered by the documented
whole-graph design (`MAD_COMPOSITION_NODE_VIEW.md` §3.4, "`refresh` stays
whole-document"; `MAD_COMPOSITION_SPEC.md` §3 topologically refreshes every
node). UI-112 iOS `M`: classic composed refresh itself is absent on iOS (UI-052). UI-053: `json-report` is root-only;
node-scoped formats are `json`, `csv`, `text`, `html`, `html-flow` and `pdf`;
macOS/Windows hide `json-report` for a source and `serve` refuses it. UI-054 iOS
`U`: opening is unverified (UI-040); there is no iOS composition authoring to
round-trip. UI-055 `P` on all six surfaces: newer store revisions and unknown
required capabilities are refused with the previous document preserved (verified),
and known content round-trips in tests, but no preservation test exists for
unsupported content within a supported revision and import copies only a fixed
known entity set; known-content round trips alone do not establish
unsupported-content preservation. UI-056 `P` for macOS/Windows: only the
specifically demonstrated common desktop workflows are verified; node removal
(UI-045), unsupported-content preservation (UI-055), per-node json-report (UI-053)
and native revision-5 editing (UI-113) remain partial or unverified, so this row
does not establish complete desktop composition parity.

### Detailed entries for composition gaps

#### UI-040 — Opening a composition container works on desktop and is unverified on iOS; other composition behaviors have distinct classifications

- **Capability:** Opening an existing composition container on each surface (other composition behaviors are classified separately below and in their own rows).
- **User-facing purpose:** A saved composition opens through its portable container so its root and component reports can be read and edited.
- **Underlying engine support:** Shared archive/container and store open (`MADArchiveManager`, `MADDocumentStore`, requirements/capability validation); `MADHeadlessDocument` opens headlessly; composed execution and per-node layouts exist in the engine.
- **Platform coverage:** Engine `V` (archive/store open and requirements/capability refusal tests); CLI `V` (inspect/describe/query/result open); serve `V` (`open` and session use; protocol tests); iOS Designer `U` (the shared archive/document model opens portable containers and has no composition-specific rejection, but `MADDesigner/Source` has no composition references and no simulator test confirms opening/displaying a composition); macOS Designer `V` (smoke open composed fixtures and per-node reports); Windows Designer `V` (`CompositionAcceptanceTests` open/reopen; `CompositionNodeReportsTests`).
- **Composition behavior distinctions (statuses agree with the matrix rows):**

  | Behavior | iOS | macOS | Windows | Record |
  |---|---|---|---|---|
  | Open the document container | U | V | V | UI-040 |
  | Present the correct composition root layout/result | U | V | V | UI-049, UI-040 |
  | Refresh a classic composition (composed graph) | M | V | V | UI-052 |
  | Refresh a MADQL-created multi-source report | I | V | I | UI-030 |
  | Select an individual component | M | V | V | UI-046 |
  | Refresh an individual component only | M | X | X | UI-112 |
  | Edit the composition graph (create, convert, import, nodes, joins, outputs, component queries/layouts) | M | P/V per row | P/V per row | UI-041–UI-051, UI-056 |
  | Edit a revision-5 MADQL document's layout/query | U | U | U | UI-113 |

  Evidence for the iOS distinctions: layout/section/group/sort helpers in
  `RptqDocument+Extras.m` and `MADocument.m` choose
  `rootQuery ?: defaultDatabase.defaultQuery`, while `MADocument.mainQuery`
  (`MADocument.m:1975-1997`) and the classic refresh initialize path
  (`MADOperationRefreshInitialize.m:117-118`) take `defaultDatabase.defaultQuery`
  (`hasQueries.anyObject`). `MADOperationRefreshReload -execute` branches to
  composed execution only when `store.isMADQLStore` (`:177-178`, `executeMADQL`
  `:266-370`); `MADOperationRefreshComposed` has a single caller in
  `Mac/Source/MADMacDocument.m:2576`. iOS has no node picker or composition
  authoring view. No simulator or unit test exercises composition opening, root
  presentation or refresh on iOS.
- **User-accessible interface (existing desktop entry points):** macOS: File > New… (Composition Report), New Composition…, Convert to Composition…; Query workspace Add menu (Add Source Query…, Import Report…, Create Root Query, Add Table to Query), Query actions (Outputs, Filters, Groupings, Rename), per-source connection button; toolbar Report picker; per-node Designer/Viewer. Windows: File > New Composition, Convert to Composition, Import; Composition pane and Component picker; Sources list double-click adds upstream; Designer/Viewer follow selection.
- **Persistence and round-trip support:** Store revision 4 attaches layout sections to queries; desktop save/reopen preserve per-node layouts and receipts; iOS persistence of untouched content follows the shared archive, but opening/editing a composition on iOS is not verified.
- **Existing behavioral verification:** macOS smoke composition/per-node suites; Windows `CompositionAcceptanceTests`, `CompositionNodeReportsTests`, `CompositionPaneTests`, `CompositionSelectionTests`, `CompositionGraphTests`; Linux `MADArchiveManagerTests` requirement/capability refusals; no iOS composition test.
- **Missing user workflows on iOS:** Composition authoring (create, convert, import, add source/root, link editing, outputs); node selection and per-node Designer/Viewer; verified classic composition refresh; per-source credentials UI for a composition.
- **Remaining limitations:** `MAD_COMPOSITION_UX.md` §10 and `MAD_COMPOSITION_NODE_VIEW.md` state "The iOS app does not author compositions yet." Desktop node removal is Partial (UI-045), unsupported-content preservation is Partial/refusal-only (UI-055), and cross-platform parity is Partial (UI-056).
- **Related defects and design decisions:** `MAD_COMPOSITION_SPEC.md` §0/§8, `MAD_COMPOSITION_NODE_VIEW.md` §3.4/§3.6, `MAD_COMPOSITION_UX.md` §10–11; `DEBT-008`; `DESIGN-012`.
- **Source and test references:** `MADDesigner/Source/MADOperationRefreshReload.m:177-178, 266-370`; `MAD/Source/MADOperationRefreshInitialize.m:117-118`; `MAD/Source/MADocument.m:347, 1975-1997, 2055`; `MAD/Source/rptq/RptqDocument+Extras.m:238-368`; `MAD/Source/rptq/RptqDatabase+Extras.m:88`; `MAD/Source/MADOperationRefresh.m:528-529, 940+`; `Mac/Source/MADMacDocument.m:2374-2460, 2563-2576`; `Mac/Source/MADMacWindowController.m:200-267`; `Mac/Source/MADMacAppDelegate.m:195-225, 311-315, 559-645`; `Mac/Source/MADMacQueryViewController.m:1296-1440, 1959-2095, 2153-2300, 2886-3035`; `Windows/App/Mad.Designer.Windows/MainWindow.xaml.cs:170-205`; `CompositionViewModel.cs`; tests listed; `Samples/Reports/Chinook-Composition.mad`, `Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad`, `Samples/Screenshots/composition-*.png`; `Windows/App/Mad.Designer.Windows.Tests/Fixtures/{invoices,payments}.sqlite`.
- **Proposed acceptance evidence:** Desktop tests already pin desktop composition workflows. For iOS: a simulator test that opens a desktop-authored composition, records which root/layout/result is presented, attempts refresh and documents or corrects the outcome; do not claim classic composed refresh without wiring and test. Authoring requires separate scope approval.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit; split during R1.0G review).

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

#### UI-050 — Editing component queries: SQL text entry is intentionally disabled for a composed root and composing nodes

- **Capability:** Editing a composed query's component query definitions, including the SQL statement editor restriction.
- **User-facing purpose:** Compose a query node from child reports and understand why the SQL editor is unavailable for a composed node.
- **Underlying engine support:** A composing node compiles as an ordinary query over attached upstream SQLite tables; `validate-sql`/`apply-sql` reject a composing node with "SQL editing is not supported for a composed node."; visual/query-model and layout editing operate on composed nodes.
- **Platform coverage:** Engine `I`; CLI `P` (compose manifests/MADQL instead of interactive query editing; layout model node-scoped); serve `P` (query-model/layout/describe/edit methods work for composed nodes; validate-sql/apply-sql refuse composed nodes); iOS Designer `M` (no component selection or component query editor; the SQL view targets the single main query and compositions are not authored on iOS); macOS Designer `P` (visual component-query editing works and is smoke-tested; SQL segment disabled with explanatory tooltip when editing a composed root or composing node; leaf nodes allow SQL); Windows Designer `P` (same serve refusal; `CompositionAcceptanceTests.SqlEntry_ActsOnTheSelectedQueryAndRejectsTheRoot`; component query editing via view-model/serve).
- **User-accessible interface:** Query workspace Designer/SQL segmented control (macOS/Windows); CLI `compose`/MADQL; serve query-model/layout methods.
- **Persistence and round-trip support:** Visual component edits persist in the store; leaf SQL entry compiles to typed Rptq rows; composed SQL refusal occurs before mutation.
- **Existing behavioral verification:** Windows `CompositionAcceptanceTests.SqlEntry_ActsOnTheSelectedQueryAndRejectsTheRoot`; macOS smoke "SQL-compiled" and composition authoring checks; `MADOperationValidateSQLTests`, `run-authoring-tests.sh`.
- **Missing user workflows:** No component query editing on iOS (UI-040); composed-root SQL editing excluded by contract.
- **Remaining limitations:** Leaf queries with upstream tables are treated as composing and also refuse SQL entry; error messaging must continue to explain the reason.
- **Related defects and design decisions:** `docs/developers/sql-entry.md`, `MAD_COMPOSITION_NODE_VIEW.md` §3.4b, `MAD_COMPOSITION_SPEC.md`.
- **Source and test references:** `Mac/Source/MADMacQueryViewController.m:1628-1630, 1834-1870`; `CLI/Source/MADCLIServe.m` (`validate-sql`/`apply-sql` refusal); `Windows/App/Mad.Designer.Windows.Tests/CompositionAcceptanceTests.cs:326`.
- **Proposed acceptance evidence:** Keep the existing refusal tests and explanatory UI text; revisit only if the composition contract changes.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit; reconciled during R1.0G review).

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

#### UI-055 — Preservation of unsupported content across composition editing is refusal-based and otherwise unverified

- **Capability:** Preserve content the current build does not understand (elements, fields, layout kinds, future store features) when opening, editing, importing and saving a composition.
- **User-facing purpose:** Editing a composition in one app must never silently drop content authored elsewhere or by a newer build.
- **Underlying engine support:** A store written by a newer build is refused before opening (`MADStore.m:109-123`). Documents declaring unknown, missing or malformed required capabilities are refused by the archive requirements check before modifying anything, preserving the previous document (`MADArchiveManager.m:44-51, 263-308, 799-817`); known content round-trips through store/archive save/reopen tests. Composition import copies a fixed set of known entity classes (`MADStoreImportQueryGraphEntities`, `RptqStoreContext.m:590-620, 702+`) and deliberately drops edges outside the query graph; there is no preservation test for unknown content within a supported revision.
- **Platform coverage:** Engine `P`; CLI `P` (`write` opens through the engine and round-trips known content; authoring commands refuse unrepresentable shapes rather than preserving them); serve `P` (same shared open/write path; no unsupported-content preservation test); iOS Designer `P`, macOS Designer `P`, Windows Designer `P` (open/save/import share the same engine refusal protections; no surface has a test injecting unsupported content and asserting preservation).
- **User-accessible interface:** Native Open/Save/import-child/conversion flows; CLI `write` and authoring commands; serve `open`/`write`.
- **Persistence and round-trip support:** Verified: newer store revision refusal; unknown/missing/malformed requirements refusal with previous-document preservation (`Linux/Tests/MADArchiveManagerTests.m:874-954`); known-content store/archive round trips; desktop save/reopen. Not verified: preservation of unknown content that *opens* (unknown entities/attributes in a supported revision, unhandled layout kinds during import/conversion); import copies only the known entity list.
- **Existing behavioral verification:** `MADArchiveManagerTests` requirements/capability refusal and previous-document preservation; `MADStoreMigrationTests`, `RptqStoreContextTests` known-content round trips; macOS smoke save identity/composition save/reopen; Windows `CompositionAcceptanceTests`; CLI authoring refusal tests. No test injects unsupported content into a composition.
- **Missing user workflows/proof:** A refusal or preservation fixture for unsupported content that a supported reader can open; defined behavior when importing/converting a child containing unrecognized entities; no claim of full preservation based on known-content round trips.
- **Remaining limitations:** `P` means refusal-based protection for newer store revisions and declared required capabilities plus known-content round-trip only; it is not a guarantee for other unsupported content.
- **Related defects and design decisions:** `docs/project/design/MAD_STORE_MIGRATION.md` (store revision refusal), `MAD_FORMAT.md`, `MAD_COMPOSITION_SPEC.md` §0; `DESIGN-014`/`DESIGN-015`.
- **Source and test references:** `MAD/Source/rptq/store/MADStore.m:109-123`; `MAD/Source/MADArchiveManager.m:44-51, 263-308, 799-817`; `MAD/Source/rptq/store/RptqStoreContext.m:590-620, 702+`; `Linux/Tests/MADArchiveManagerTests.m:874-954`; `Linux/Tests/RptqStoreContextTests.m`; `CLI/Source/Commands/MADCLIReportCommands.m` (`MADCLIWriteCommand`); `CLI/Tests/run-authoring-tests.sh`.
- **Proposed acceptance evidence:** Fixtures for: (a) newer store revision refused without modifying the file; (b) unknown required capability refused with previous document preserved; (c) unknown entity/attribute within a supported revision either preserved through open/save or explicitly refused before modification; (d) import/conversion of a child with unrecognized content defined and tested.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit; reconciled during R1.0G review).

#### UI-056 — Cross-platform composition editing parity is partial (demonstrated common workflows only)

- **Capability:** Parity of composition editing across platforms, including complete node lifecycle and preservation of unsupported content.
- **User-facing purpose:** A user expects the same composition editing workflows on each platform and no loss of content authored elsewhere.
- **Underlying engine support:** Shared store revision 4 layouts, compose/import/convert primitives and query-scoped serve methods.
- **Platform coverage:** macOS Designer `P`, Windows Designer `P` — demonstrated common workflows are verified: create composition, convert standard report, import child/children, add source/upstream table, create and edit joins, edit outputs, edit component layouts, refresh, view/print/export per node, save/reopen (macOS smoke composition/per-node suites; Windows `CompositionAcceptanceTests`, `CompositionNodeReportsTests`, `CompositionPaneTests`, `CompositionSelectionTests`, `CompositionGraphTests`). Not established: complete node removal (UI-045 Partial: detach upstream table only), preservation of unsupported content (UI-055 Partial/refusal-only, no preservation fixture), per-node `json-report` (UI-053 root-only contract), native revision-5 MADQL editing (UI-113 Unverified). iOS Designer `M` (no composition editing UI; UI-040). CLI `—`, serve `—` (not editing surfaces for this parity claim; CLI/serve capabilities are recorded in their own rows), Engine `—`.
- **User-accessible interface:** macOS/Windows designers as listed in UI-040–UI-054.
- **Persistence and round-trip support:** Known-content save/reopen verified on desktop; unsupported-content preservation unverified/refusal-only (UI-055).
- **Existing behavioral verification:** Listed macOS smoke and Windows acceptance tests cover the common workflows above; no test asserts full parity including node deletion or unknown-content preservation.
- **Missing user workflows:** iOS composition editing; delete-node operation; preservation proof for unsupported content; native revision-5 MADQL editing.
- **Remaining limitations:** Do not interpret this row as complete desktop composition parity beyond the listed demonstrated workflows.
- **Related defects and design decisions:** `MAD_COMPOSITION_SPEC.md` §0; `MAD_COMPOSITION_NODE_VIEW.md`; `DESIGN-009`, `DESIGN-012`; UI-045, UI-053, UI-055, UI-113.
- **Source and test references:** `Mac/Tests/MADMacSmokeTest.m`; `Windows/App/Mad.Designer.Windows.Tests/CompositionAcceptanceTests.cs`, `CompositionNodeReportsTests.cs`, `CompositionPaneTests.cs`, `CompositionSelectionTests.cs`, `CompositionGraphTests.cs`; `Mac/Source/MADMacQueryViewController.m`; `Windows/App/Mad.Designer.Windows/ViewModels/CompositionViewModel.cs`.
- **Proposed acceptance evidence:** If full parity is desired: delete-node workflow, unsupported-content preservation fixture, and parity tests across macOS and Windows for each listed gap; current classification stays Partial until evidence exists.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit; narrowed during R1.0G review).

#### UI-112 — Refreshing an individual composition component independently is intentionally not offered

- **Capability:** Refresh one selected child/component without refreshing the whole composition graph.
- **User-facing purpose:** A user may wish to refresh only one source.
- **Underlying engine support:** Composition execution materializes every reachable node in topological order because the root depends on all children; a failed node fails the refresh; `mad refresh` rejects `--rows` on a composed document ("a composed document refreshes its whole graph"); `serve refresh` is whole-document.
- **Platform coverage:** Engine `X`, CLI `X`, serve `X`, macOS Designer `X`, Windows Designer `X` — status code X (Intentional) for the design decision documented in `MAD_COMPOSITION_NODE_VIEW.md` §3.4 ("refresh may stay whole-document"; "`refresh` stays whole-document") and `MAD_COMPOSITION_SPEC.md` §3 (topological whole-graph walk); `mad refresh` refuses `--rows` on a composed document, so even a limited refresh is not a per-component refresh. iOS Designer `M`: classic composed refresh itself is absent on iOS (UI-052), so per-component refresh is Missing rather than intentionally excluded there. CLI `refresh DOC [NODE]` selects which node's result is reported but still refreshes the whole graph.
- **User-accessible interface:** None for a single component; the whole document refreshes and the selected node's result is displayed afterwards (UI-046/UI-053).
- **Persistence and round-trip support:** A whole-graph refresh publishes root and node generations together; partial publication is refused or rolled back.
- **Existing behavioral verification:** macOS smoke composed refresh suites and Windows `CompositionAcceptanceTests` exercise whole-document refresh; no per-component refresh exists to test.
- **Missing user workflows:** None by decision; reconsider only with an owner-approved change to the composition refresh contract (a failed node currently fails the refresh and leaves the previous complete results intact).
- **Remaining limitations:** A single slow or failing source blocks the whole refresh; this is a documented trade-off of the whole-graph contract.
- **Related defects and design decisions:** `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.4; `MAD_COMPOSITION_SPEC.md` §3; UI-052.
- **Source and test references:** `CLI/Source/Commands/MADCLIReportCommands.m` (`--rows` composed-document refusal); `CLI/Source/MADCLIServe.m` (`refresh`); `MAD/Source/MADOperationRefresh.m` (topological walk); `Mac/Source/MADMacViewerViewController.m`; `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs`.
- **Proposed acceptance evidence:** If the contract ever changes: a per-component refresh that neither publishes partial root state nor invalidates unrelated node results, with failure/destination tests; current tests should keep asserting whole-graph behaviour.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit; split during R1.0G review).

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
- **Platform coverage:** macOS Designer `I` (inspector Choose Image… → field presentation or Data Field → Show as → Image (PNG); `addFieldImage:`; presentation change/undo; smoke and framework tests); Windows Designer `M` (model and `EngineService` carry `Presentation`/`Field` for image content, but `DesignerView.xaml` exposes only a "Choose Image" button for static bytes; `ElementDefinitionIntegrityTests.FieldImage_DuplicateAndUndoPreservePresentationAndField` covers duplicate/undo through the view-model API, not authoring controls); iOS Designer `M` (no field-image references in `MADDesigner/Source`; element picker only offers a photo-library static image); CLI `I` (layout emit/check/apply accepts `data-field` with `showAs: image-png`; `layout kinds` describes capabilities; `MADCLILayoutInterchange.m:368, 761-768, 1105-1110`).
- **User-accessible interface:** macOS Designer inspector; CLI `layout` model; serve `set-element-content` accepts presentation/field (Windows engine path ready).
- **Persistence and round-trip support:** macOS verifies undo/duplicate presentation and binding; Windows view-model preserves it on duplicate/undo; document capability token refuses old readers safely.
- **Existing behavioral verification:** Framework `MADDocumentObjectDataReferenceImageTests`, field-admission boundary tests; CLI layout authoring tests (`run-authoring-tests.sh`, `layout kinds`); Windows `ElementDefinitionIntegrityTests` duplicate/undo via view-model; macOS designer source confirms binding but no dedicated macOS field-image UI test was reviewed; no Windows/iOS UI authoring test exists.
- **Missing user workflows:** Creating or editing a field-backed PNG image in the Windows and iOS designers; choosing the field and validating binary type in those UIs; showing the image rendering in the Windows preview (the Windows preview is HTML; field-image fidelity through that preview is not verified).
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
- **Platform coverage:** Engine `P`; CLI `I` (`layout init/verify/check/apply`; `run-authoring-tests.sh` covers authoring); serve `—` (no layout generator method); iOS/macOS/Windows Designer `M` (no generated-layout command; designers place elements manually).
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
| UI-099 | Export standard JSON (`mad.report/1`) | I | V | V | M | V | P |
| UI-110 | Export exact-value JSON (`mad.report/2`) | I | V | V | M | M | P |
| UI-100 | Export standard JSON-report (`mad.report/1` with rendered report) | I | V | V | M | V | P |
| UI-111 | Export exact-value JSON-report (`mad.report/2` with rendered report) | I | V | V | M | M | P |
| UI-101 | Export text | I | V | V | M | V | V |
| UI-102 | Cached/offline result reads | V | V | V | V | V | V |
| UI-103 | Refresh progress and in-flight cancellation | V | V | M | P | P | P |
| UI-104 | Publication and verification-state presentation | I | P | P | V | V | P |
| UI-114 | Content-integrity verification state, legacy opt-in and confirmed-corruption recovery | Pr | Pr | Pr | Pr | Pr | Pr |
| UI-115 | Explicit historical report data snapshots: create, open offline, manage, export/share | Pr | Pr | Pr | Pr | Pr | Pr |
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
reviewed; R1.0B source audit (not runtime-exercised) confirms the share-sheet
PDF provider buffers, detects formatter/page failures and removes the partial
PDF, while UIKit direct printing can only report the renderer error after
UIKit has drawn/spooled pages (exact gap below); macOS `V` (PDFView print,
refuses without layout pages and when preview failed; existing smoke viewer
checks; R1.0B changes source-audited only, no new runtime print coverage);
Windows `P` (print is the WebView2 HTML preview through the browser print
dialog — `ViewerView.xaml.cs:150-158`; preview failures clear the HTML and
page count, and print requires `PageCount > 0`; `ViewerViewModelTests Print_*`;
R1.0B changes source-audited only, no new runtime print coverage). The R1.0B
independent-review corrections retain this direct-print limitation and make no
broad native printing redesign or native UI runtime-coverage claim. Exact
UIKit direct-print gap: `UIPrintInteractionController`/`MADPrintPageRenderer`
use a void draw callback that cannot return an error; if a required row/page
read fails while UIKit is drawing, `MADPrintPageRenderer` records `renderError`
and returns NO for the page, but UIKit may already have spooled earlier/blank
pages, and `reportPrintFailureWithError:renderer:` reports the error only in
the print completion handler. No smallest local correction can abort the system
print job after drawing starts without pre-rendering/buffering the whole report
(not implemented; broad UI change not authorized).
UI-096–101 and UI-110/UI-111 detailed notes below: JSON and JSON-report each have a standard (`mad.report/1`) row and an exact-value (`mad.report/2`) row; the exporter supports exact via `supportsExactValues` (JSONReport inherits), CLI opts in with `--exact`, serve with boolean `exact`, macOS passes `MADReportExportOptionsNone` so its `json`/`json-report` exports are standard only, and Windows Viewer exports `json`/`json-report` through `EngineService.ResolveExactAsync(exact omitted)`, which auto-selects exact when the engine advertises `exact-values` (no UI selection or opt-out); see UI-099, UI-100, UI-110 and UI-111. UI-103 Engine `V` (engine cancellation behavior is tested through the engine and platform suites); CLI `V`; serve lacks a cancel method. UI-102 detailed cross-reference: offline
behaviour is verified by iOS `MADOrdinaryReportTests` (verified offline reopen),
macOS smoke reviewed-result/export suites, CLI tests, and R1.0 T-01 (no
provider contact on cached reads); R1.0 also demonstrated silent incorrect
success for modified caches (BUG-073). UI-103 detailed below. UI-104 detailed
below (cross-refs BUG-074, BUG-075, BUG-077, BUG-079 and `MAD_RESULT_INTEGRITY.md`;
R1.0A refuses load-time count/structure inconsistencies; R1.0B adds
schema/scale/storage validation and the additive `verification` object
(`structure`/`rows`/`content:"not-checked"`) on CLI/serve metadata surfaces,
while full-result/legacy labelling, native presentation of the new object and
content binding remain partial). UI-105: macOS includes
Locate File, credential prompts, server unreachable alert, connection settings;
iOS statuses + alerts; Windows status/error text, credential window, recovery
offer. UI-106 detailed below. UI-107 detailed in composition §5.3 (UI-040,
UI-053). UI-108: per-source credential prompts in compositions on macOS/iOS
MADQL refresh/Windows `SourceCredentials`; CLI credential flags. UI-109: iOS
paper menu and rendered paper status; macOS inspector/Report > Page Size and
paper status; Windows Viewer paper combo and status.

### Detailed entries for viewing and output gaps

#### UI-097 — iOS export is limited to PDF through the share sheet; native JSON/JSON-report exact selection differs

- **Capability:** Exporting the reviewed result in the registered formats (HTML, HTML-flow, CSV, standard/exact JSON, standard/exact JSON-report, text, PDF).
- **User-facing purpose:** Get report data or a rendered artifact in the format needed for downstream use from any platform.
- **Underlying engine support:** `MADReportExporterRegistry` registers `csv`, `json`, `json-report`, `text`, `html`, `html-flow`, `pdf` (Apple Core Graphics; Cairo+FreeType headless). JSON (`MADReportExporterJSON`) declares `supportsExactValues` and writes `mad.report/2` only when `MADReportExportOptionsExactValues` is set; without it the legacy `mad.report/1` bytes are unchanged. `MADReportExporterJSONReport` subclasses the JSON exporter and inherits exact support; it remains root-only.
- **Platform coverage:** Engine `I`; CLI `V` (all seven formats; `--exact` opt-in for `json` and `json-report`; `--deterministic`; `--generation`; `--max-age-seconds`; `--no-clobber`; `--report-locale/--labels/--time-zone`); serve `V` (`export` formats; optional boolean `exact` gated by `supportsExactValues`; engine advertises `exact-values`; node scoping); iOS Viewer `M` except PDF `I` (`MADViewerController+PrintingAndExport.m` presents a `UIActivityViewController` with one PDF item provider `MADActivityItemProviderPdf` plus a Print Preview activity; no format selector or other exporter); macOS Viewer `V` (format popup built from `MADReportExporterRegistry registeredExporterClasses`, preferred order PDF, HTML, HTML-flow, CSV, JSON, JSON-report, text; `json-report` hidden for sources; reviewed-export identity gate; `exportQuery:` passes `MADReportExportOptionsNone`, so `json`/`json-report` are standard `mad.report/1` only and there is no exact-value option); Windows Viewer `V` (same seven formats; `ViewerAcceptanceTests Export_WritesEveryFormat_WithItsExtension`, `PdfExport_*`, `CsvExport_IsByteIdenticalToTheOneShotCli`, format/selected-node/generation captured at start; `json`/`json-report` go through `EngineService.ExportAsync` with `exact` omitted, whose `ResolveExactAsync` auto-requests `exact` when the running engine advertises `exact-values` and validates `mad.report/2` output, falling back to legacy only for older engines without the capability; no user-facing exact/legacy selector or opt-out in the Viewer, though the service API supports explicit `exact:false`).
- **User-accessible interface:** iOS share sheet/print preview (PDF only); macOS Export… save panel with format popup; Windows Viewer Export save dialog with format selector; CLI `export`; serve `export`.
- **Persistence and round-trip support:** Exports are derived artifacts; destination preserved on pre-commit failure (reviewed exports refuse changes during the panel; Windows stages beside target; CLI stages `.part`).
- **Existing behavioral verification:** macOS smoke reviewed-export identity and "Exported London.mad as … (bytes)" across all formats with options None; Windows `ViewerAcceptanceTests` all formats + CSV byte-identity with CLI, `SmokeTests` exact/legacy byte pins selected by engine capability (`LondonExactPins`/`LondonLegacyPins`), `ExactEngineTests` exact negotiation/default/opt-out/refusal; CLI export tests incl. exact JSON/JSON-report (`run-data-integrity-3e3b-tests.py:958-960`), `run-cli-tests.sh`, signal/export interrupt tests; R1.0 D-01 baseline verified all CLI/serve formats.
- **Missing user workflows:** HTML, HTML-flow, CSV, JSON, JSON-report and text export from iOS; a user-facing exact-value/legacy format choice on macOS and Windows (macOS has only standard; Windows implicitly defaults JSON/JSON-report to exact when supported); deterministic/no-clobber/generation/max-age options in native exports.
- **Remaining limitations:** iOS exports only a rendered PDF (subject to the verified-result refusal before print/export). Headless HTML omits colors and images on Linux/Windows; the exact contract is additive and `mad.report/1` remains unchanged without exact. See UI-099, UI-100, UI-110 and UI-111 for the split transport rows.
- **Related defects and design decisions:** `docs/project/design/MAD_UX3_ORDINARY_REPORT_EXECUTION.md`; `BUG-076` (HTML incomplete success, corrected in R1.0A/B within the current contract; UIKit direct-print spooling limitation remains UI-095); other R1.0 findings in `BUGS.md`; `DESIGN-014` (verification boundary before export); `DEBT-002` (HTML base64 per placement); `DESIGN-008` (exact type contract).
- **Source and test references:** `MADDesigner/Source/MADViewerController+PrintingAndExport.m:98-178`; `MAD/Source/MADReportExporterRegistry.m`; `MAD/Source/MADReportExporter*.m`; `Mac/Source/MADMacViewerViewController.m:1971-2005, 2142-2228`; `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs:25-70, 496-610`; `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs:545-681`; `Windows/App/Mad.Designer.Windows.Tests/ViewerAcceptanceTests.cs`, `SmokeTests.cs:33-62`, `ExactEngineTests.cs`; `CLI/Source/Commands/MADCLIReportCommands.m` (`exportOptions`); `CLI/Source/MADCLIServe.m` (`export`, exact flag); `CLI/Tests/run-cli-tests.sh`, `run-data-integrity-3e3b-tests.py`.
- **Proposed acceptance evidence:** If approved: an iOS export sheet presenting the registered formats with the same verified-identity gate, destination preservation and format bytes matching the CLI for the same generation, plus UI tests; a native exact/legacy selector documented consistently on macOS and Windows.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 source audit; corrected during R1.0G review).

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
- **Underlying engine support:** Receipt validation establishes identity, definition/parameter binding, map agreement and row-file existence; it does not verify row content (R1.0 finding BUG-073). `MADDocumentExecution` exposes Verified/Legacy/Invalid/Missing states. UIKit (`MADocument`) reads only Verified and refuses Legacy; macOS tracks a reviewed snapshot and refuses exports when publication verification fails; the headless path (`MADHeadlessDocument` used by CLI, `serve` and therefore Windows) keeps a legacy compatibility reload when only a stable map exists. R1.0A (merged in PR #140 at `906a225be`; implementation commits `e1e231e`/`83e382a`, review correction `28428bc7b`, refinement `0696214cc`) adds load-time physical row-file consistency (regular file; SQLite page size/page count/file size agreement) and observed row-count enforcement against the recorded receipt/map count, validates originally recorded row-count representations strictly, uses the error-aware SQLite cell decoder in source acquisition so invalid source text fails refresh and preserves the previous healthy publication, propagates SQLite open/prepare/step/finalize/cell-conversion failures through the shared loader, error-aware enumerators (retaining the first error across reads, fast enumeration and close), formatter and CLI/`serve`, and reports a failed render walk as `MADReportRenderErrorRowReadFailed` without committing a partial report. R1.0B (merged in PR #141 at `bef96a590`; implemented at `6194f8655`, the same production/test tree) adds logical column-map validation, physical ordinary-rowid result-table identity/column/declared-type and cell storage-class validation (rejecting views, virtual/shadow/`WITHOUT ROWID`, generated/hidden columns and explicit rowid aliases), query-scoped document schema type/scale cross-checks for root/node results with identical composition aliases, and the additive `verification` object (`structure`: `verified`/`legacy`/`session`/`invalid`/`unavailable`/`none`; `rows`: `read`/`not-read`; `content`: `not-checked`) on `inspect`, `result --summary` and `serve node-result`. Serve labels now reflect generations actually verified through receipt/retained map or committed publication; reviewed manifests/pins survive competing publications, session previews stay `session`, legacy results stay `legacy`, and unverified modern results fail closed instead of returning successful `invalid` data. It still does not bind row content; `content` is always `not-checked`. Native UI error/printing paths were source-audited only, not runtime-exercised in R1.0B.
- **Platform coverage:** iOS Viewer `V` (strict verified reads; status strings for missing result, older cache format, unverified/could-not-verify, design preview, stale query; export/print verifies first; `MADOrdinaryReportTests testMissingCorruptAndLegacyCachesAreRefusedAndRefreshRecovers`, `MADStatusLabelRefreshTests`). macOS Viewer `V` (reviewed-result verification before export; receiptless cache refused with actionable reason in smoke reviewed-result suite; preview/render failures clear the PDF, disable print and show the error; status line shows previous result with refresh date on failure/cancellation). Windows Viewer `P` (status/badge shows document type, result state, generation published time; over `serve` it inherits the headless legacy compatibility path where a stripped modern cache can be accepted and is not shown as unverified in the Viewer even though `serve node-result` now exposes `verification.structure:"legacy"`; R1.0A/R1.0B load refusals propagate from `serve`; native withdrawal of a displayed invalid result was not runtime-exercised). CLI `P` and serve `P` for full presentation: R1.0B metadata surfaces (`inspect`, `result --summary`, `serve node-result` including full reads) now carry the additive `verification` object and label stripped-modern legacy reads `structure:"legacy"`, while schema/scale failures refuse before availability (`inspect` exits 0 with `available:false`, `structure:"invalid"` and actionable detail; `result --summary` exits 4 `E_GENERATION`); lazy cell-conversion failures are reported as `structure:"verified"`, `rows:"not-read"`, `content:"not-checked"` with row reads refusing `E_OUTPUT`. Still partial: CLI full `result`/`export` outputs do not include a verification label/refusal for legacy reads (R1.0 C4-04c/D-10, BUG-079), and native UI does not surface the new metadata object or a content verification state. Engine `I` (receipt validation and result-load validation; no content digest).
- **User-accessible interface:** iOS status label + refusal alerts; macOS status line/refusal alerts; Windows status/badge/error text; CLI `inspect`/`result --summary`; serve `document-info`/`node-result`.
- **Persistence and round-trip support:** Legacy compatibility exists for pre-receipt caches; stripping all modern artifacts is indistinguishable from a genuine legacy cache. R1.0A refusals leave receipt, map, row database and export destinations unchanged; no persistent format changed.
- **Existing behavioral verification:** iOS `MADOrdinaryReportTests`; macOS smoke reviewed-result/reviewed-export suites; R1.0 experiments C4-04a–d, D-10, and surface matrix (legacy accepted without label). R1.0A (merged PR #140): `MADDataTableFastSelectTests` truncated/count/missing-table/read-failure/metadata/enumerator cases, `MADDatabaseSqlite3DatabaseTests` source-acquisition failure and preservation cases, `MADDatabaseSqlite3ResultValueTests` error-aware decoding, `MADDataTableRegressionTests testFastTableReloadRefusesMismatchedRowCounter`, `MADReportExporterTests testFormatterEnumerationErrorAfterGoodRowsPreservesDestination`, and CLI `run-result-integrity-r10a-tests.py` cases A–O on the compiled CLI. R1.0B (merged in PR #141 at `bef96a590`; implemented at `6194f8655`): CLI `run-result-integrity-r10b-tests.py` (457 checks including physical row-identity/generated/virtual/explicit-alias controls, query-scoped same-alias composition mutations, deterministic serve verification-state races and destination preservation), Apple/Linux/Windows `MADDataTableRegressionTests`, `MADDatabaseSqlite3ResultValueTests`, `MADDataTableFastSelectTests` and `MADQueryCacheAggregateFunctionTests` copies; native app UI paths remain source-audited only and were not runtime-exercised for R1.0B, including native print/viewer error propagation; final platform suite counts are recorded in the private R1.0B engineering review and PR evidence.
- **Missing user workflows:** An explicit unverified/legacy indication or refusal on every machine/human surface, including CLI full `result`/`export` and Windows Viewer presentation of the metadata `verification` object; a visible integrity/verification state for confirmed-invalid data once discovered (owner direction D1 in `../design/MAD_RESULT_INTEGRITY.md`), including withdrawing an already-displayed result and offering refresh/return-to-design/close in the native UI after a storage-read failure; a content verification state (receipt v3 pending).
- **Remaining limitations:** Same-count content damage is undetectable by any surface (BUG-073); `content` is always `not-checked`; legacy/unverified policy on full outputs and capability negotiation is pending owner decision D5/`DESIGN-014` (BUG-079); derived-layout content identity remains BUG-080; native app UI paths for confirmed-invalid-result withdrawal were not runtime-tested in R1.0A/B. A metadata `structure:"verified"` result does not claim row content or future disk immutability (TOCTOU remains R1.0D/E); receipt v1/v2 carries no scale/precision/nullability or content digest (`DESIGN-008`/`DESIGN-014`).
- **R1.0D2B internal implementation note (2026-12-28, branch `feat/r10d2b-verified-result-ownership`, commit `8cbe0f9f1`, in review):** verified-result ownership and content verification exist only in the internal engine handle used by tests; no CLI, `serve`, native app or export delivery surface calls it, so verification-state presentation remains as described here and UI-114 remains proposed. Disposition: intentionally internal/headless; no new user-facing capability, workflow or platform-parity claim. Correction `8b425f033` strengthens internal ownership/admission/error/snapshot/budget invariants only; no UI coverage disposition changes. Correction `2674c5029` (2026-12-28, tested source, in review) confirms the Engineering Director SQLite open-binding finding on MAD's linked SQLite 3.53.3: the test-only forwarding VFS proves Linux unix VFS `xFullPathname` resolves `/dev/fd/N` and `/proc/self/fd/N` to ordinary pathnames before `xOpen`, so raw and new MAD verified connections/enumerators read swapped B after rename exchange, while Apple `/dev/fd` preserves descriptor binding and reads A. Linux explicit descriptor now fails closed (`adapter_unavailable`/`descriptor_path_unavailable`) and automatic mode uses the existing owner-private verified snapshot (original-source replacement after snapshot reads A; snapshot-object substitution refused before SQLite with `content_digest_mismatch`/`snapshot_path_changed` and zero B); Windows share-protected snapshot plus expected Win32 32/5 denial and unlocked controls are preserved. It also distinguishes short leaf `lease.isValid`/`failureError` `_leaseLock` checks under reader locks from full revalidation outside them. Cost/functionality change for owner: Linux automatic loses descriptor path and pays snapshot copy, finalized-snapshot 2× row-byte hash and small reuse overhead versus descriptor (paired Release measurements in PR); `DESIGN-014` automatic adapter policy and snapshot cost acceptance remain with Michael, and no new production VFS, dependency, architecture or owner policy is adopted. Disposition remains intentionally internal/headless; no UI coverage row or parity claim changes.
- **R1.0D3A internal implementation note (2026-12-28, branch `feat/r10d3a-result-availability`, implementation/test commit `781f0d837`, base `6412be583`, merged in PR #151 at `bfae2a299`; tested source `74bbd9308`):** the shared engine now has an internal immutable availability observation (metadata validated, structural availability with declared versus observed count, internal digest facts, content verification and row-consumption readiness) and per-entry verified consumption through actual tables/enumerators/export sources, with entry invalidation on confirmed structure/binding failure and retryable non-damaging cancellation/contention/resource failures. No CLI, `serve`, native app, export delivery or document read/write surface calls it; existing public v3 refusal and UI-104/UI-114 presentation gaps are unchanged. Disposition: intentionally internal/headless; no coverage row, capability, workflow, save/reopen contract or platform-parity claim changes, and `BUG-073`/`BUG-079`/`BUG-080` remain open. PR #151 correction (tested source `74bbd9308`) keeps this internal/headless disposition unchanged.
- **R1.0D3B internal implementation note (2026-12-29, branch `feat/r10d3b-verified-result-delivery`, base `0c090a379`, review-ready; PR #154 open, not merged):** the shared CLI and `serve` verified-result delivery handoff binds document/query/parameter/evidence/publication/generation identity, projects D3A declared-only metadata versus structure/consume observations, preserves pins/leases through boundary revalidation, reuses existing row and data-export writers with atomic file staging, and reports non-retractable streaming failures accurately. Synthetic v3 publications and independent evidence are provisioned only by the test-only compiled `mad-verified-delivery-harness` that invokes the real production handlers/writers; the shipping `mad` binary has no v3 option, environment switch or provisioning path, still refuses v3, and preserves ordinary v1/v2/legacy verification labels and session behavior. Disposition: intentionally internal/test-only; no public verification-state presentation, native UI workflow or platform-parity claim changes, UI-104/UI-114 remain open/proposed, and `BUG-073`/`BUG-079`/`BUG-080` remain open.
- **R1.0D3C internal implementation note (2026-12-29, branch `feat/r10d3c-result-compatibility`, base PR #154 merge `d6867762b`, review-ready; not merged):** adds shared `MAD-EXECUTION-DEFINITION-V1` / `MAD-EXECUTION-SOURCE-CONTEXT-V1` projections and compatibility outcomes, preview-promotion eligibility without a writer, guarded UIKit legacy restamp with complete candidate validation before write, and internal v3 age checks using `executedAt`; no public v3 option, writer, native UI, layout identity or save/reopen user workflow is activated. Ordinary v1/v2 behavior and public v3 refusal remain unchanged. Disposition: intentionally internal/test-only; UI-104/UI-114 remain open/proposed and `BUG-073`/`BUG-079`/`BUG-080` remain open.
- **R1.0D3D internal implementation note (2026-12-29, branch `feat/r10d3d-native-selection-export`, base PR #155 merge `02ac9a19b`, merged in PR #156 at `4d6bb8bc1`):** connects the macOS AppKit document/Viewer export path to the shared engine-owned verified-result delivery extracted from CLI (`MADVerifiedResultDelivery`) behind a test-only provider, preserving the selected query/node/publication/generation/parameter/document binding through fresh content verification and final staged destination replacement; data exporters consume the engine verified source and rendered formats refuse without fallback. The shipping macOS app has no provider/switch/path; ordinary v1/v2 export and node selection now pass the selected query and declared schema scale. The UIKit `MADocument` export eligibility path and `MADViewerController+PrintingAndExport` handoff refuse unsupported/corrupt publications before PDF sharing or print without changing ordinary workflows or adding iOS CSV UI; Windows keeps the existing `serve` reviewed-generation boundary and WPF is unchanged. Disposition: intentionally internal/test-only; public v3 activation, native verification presentation and recovery remain inactive, UI-104/UI-114 remain open/proposed, and `BUG-073`/`BUG-079`/`BUG-080` remain open.
- **R1.0C design note (2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged):** `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` proposes the required future verification-state contract (content `verified|not-checked` with refusal errors carrying categories, no success with `structure:"invalid"`, legacy labelling/opt-in per D5, withdrawal of affected displayed results and recovery actions, progress/cancellation, and native UI wiring). It records the remaining native presentation work as **proposed** in UI-114; no production implementation is authorized. R1.0B is merged in PR #141 at `bef96a590` (native paths remain source-audited only).
- **Related defects and design decisions:** `BUG-073`, `BUG-079`, `BUG-080` (open); `BUG-074`, `BUG-075` (fixed R1.0A, PR #140); `BUG-076`, `BUG-077`, `BUG-078` (fixed R1.0B, merged in PR #141 at `bef96a590`); `DESIGN-010` (UIKit trust boundary), `DESIGN-014`/`DESIGN-008` (pending); `../design/MAD_RESULT_INTEGRITY.md` D1/D3; `ENGINEERING_PRINCIPLES.md` "Report Integrity".
- **Source and test references:** `MAD/Source/MADDocumentExecution.h:42-50, 171-179`, `.m:327-329, 777-980`; `MAD/Source/MADocument.m:296-315, 523-566, 1556`; `Mac/Source/MADMacDocument.m:1173-1240`; `MAD/Source/MADPublicationReceipt.m`; `MADFoundation/Source/MADDataTable.m`, `MADDataType.h/.m`; `MADSqlite3/Source/MADDataTableFast.m`, `MADDatabaseSqlite3.m`, `MADDataTableObjectEnumerator.m`, `MADDataTableSingleColumnEnumerator.m`; `MAD/Source/MADReportFormatter.m`, `MADReportExportSource.h`; `CLI/Source/Commands/MADCLIReportCommands.m` (`inspect`, `result --summary`); `CLI/Source/MADCLIServe.m` (`MADCLIServeLoadPublicationIfNeeded`, `node-result`); iOS `MADOrdinaryReportTests`, `MADStatusLabelRefreshTests`; `CLI/Tests/run-result-integrity-r10a-tests.py`. R1.0 evidence C4-04c/d, D-09/D-10 (private assessment).
- **Proposed acceptance evidence:** Surface tests for every interface proving a legacy/stripped-modern cache is either refused or explicitly labelled unverified, with capability negotiation and negative tests; `inspect`/`summary` report verification state accurately, including schema/lazy failures; native UI tests showing a confirmed-invalid result is withdrawn and actionable recovery is offered; cross-reference acceptance tests in R1.0 §14 C.
- **R1.0C independent-review revision 2 note (2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged):** The design specification now separates explicit verification states (`discovered`, metadata validated, structure validated, content unchecked, verifying, content verified, content invalid, unsupported, context-incompatible, cancelled, unverified historical), declares `available` only after structure validation with declared-vs-observed `rowCount`, requires no data output before initial content verification, distinguishes atomic file destinations from non-retractable streaming stdout (with optional staged output), and separates private context-binding failures/historical snapshot labels from confirmed invalidity. These are **proposed** state/delivery contracts pending implementation/approval; current implemented behavior remains as described above (`content: not-checked`, UI-114 proposed). New related records: `BUG-083`/`BUG-084` (open/investigate), `DESIGN-017`, UI-115.
- **BUG-083 private-storage note (2026-12-27, branch `fix/bug083-private-result-storage`, implementation/tests commits `54537b0f6`, `daf936e4b` for the independent-review correction and `261b3829d` for the final targeted reconciliation, in review):** Owner-private managed result storage is enforced at the shared engine/CLI/`serve`/native loader boundaries (POSIX/Apple owner-only modes and ACL checks, Windows protected per-user DACLs, safe tightening of recognizable existing MAD namespaces, refusal of unsafe/shared locations). Privacy refusals surface actionable localized errors without exposing row data or parameter values and preserve definitions/previous healthy generations; the correction strengthens failed-reopen/ArrayCaching failure reporting, untrusted parameter-key refusal with deliberate recovery, active-SQLite lock protection and child-first partial repair without adding user-facing capability; the final targeted reconciliation makes active registration follow actual SQLite connection destruction (outstanding statements/BLOBs/backups), hardens owned-handle cleanup and makes failed `MADDataTableFast` enumerators carry their error instead of reopening a prior cache URL, again without adding a user-facing capability. No new user-facing capability or coverage row is added. UI-104/UI-114 verification-state and cross-platform presentation gaps, execution-context binding (`DESIGN-017`) and historical snapshots remain open/proposed.
- **Last reviewed:** 2026-12-27 R1.0C design note at base `bef96a590` (R1.0B merged in PR #141; tested production commit `6194f8655`; native UI paths source-audited only); BUG-083 private-storage note on branch `fix/bug083-private-result-storage` (in review; no new UI capability, correction commits `daf936e4b`, `261b3829d`). R1.0B independent-review corrections and exact test outcomes are recorded in PR #141 artifacts and the private engineering review.

- **R1.0D3E open the last successful local result note (2026-12-30, branch `feat/r10d3e-open-last-successful`, base merged master `250eb7e92`, review-ready; not merged):** the existing open-viewing capability (`UI-090`) is extended on Windows WPF to read the selected node's last verified local publication through existing `serve` `node-result`/`export`, show its generation/publication time with a neutral cached status, keep first-use localized Refresh guidance when no result exists, and refuse a damaged/incompatible publication with a localized error instead of presenting first-use state; while invalid, Export/Print commands are unavailable and their direct operation paths refuse without provider access, output replacement, printing or publication until a successful explicit Refresh. Supplied verification metadata is validated strictly (entirely absent member only as the supported pinned-engine UUID compatibility path; malformed/incomplete/unsupported metadata and verified results without a usable generation become invalid refusals), while ordinary first-use Export/Print behavior and valid cached generation-bound Export are preserved. AppKit preserves verified offline reopen and keeps a damaged app-owned cache namespace on the established verification warning/refusal path (`BUG-099`); UIKit behavior is unchanged with added regression coverage for verified empty reopen, first-use Viewer guidance and definition-only Save. Legacy/unverified presentation is not newly surfaced on Windows (legacy results stay on the established non-displayed/first-use path), content remains `not-checked`, and no v3 consumption/writing or public protocol/format change is activated. UI-090 remains `V` across surfaces (Windows runtime-tested for verified cached open); UI-104 remains partial, `UI-114` remains proposed, and no parity claim expands to content verification or legacy opt-in.

**Export eligibility contract note (2026-12-30, branch `fix/export-correctness-contract`, base merged master `db55984a4`, review-ready; not merged):** direct result exports now require positive evidence of an eligible execution across every registered format on the shared engine, CLI `export --cached`/`--generation` and `result`, `serve export` and native viewer paths: a report that has never successfully executed refuses with the stable `not_refreshed` reason (CLI `E_NO_RESULT`; `serve` code 5 with structured `reason`; `MadEngineException.Reason`) and localized Refresh guidance before producing a payload or replacing a destination; a successful zero-row execution exports normally with its projected schema, headers, empty representation and layout; populated results, reviewed generations, legacy caches, session-only previews and verified delivery are unchanged; a non-root node without a retained result refuses `node_not_refreshed`, and `json-report` on a non-root node keeps `node_unsupported` before missing-result checks. Direct exports and refusals never open a source or request credentials. Disposition: existing coverage confirmed, no new capability row or parity claim — UI-090 remains `V`, UI-096/097/098/099/100/101/110/111 remain `Engine I`, `CLI V`, `serve V`, `macOS V` (Windows Viewer `P` as documented; Windows implicit exact behavior unchanged), UI-053 remains `I/I/V` per platform with the root-only `json-report` restriction preserved, and UI-104 partial / UI-114 proposed are unchanged. Related defect: `BUG-101`.

- **R1.0D4 internal receipt-v3 writer note (2026-12-31, branch `feat/r10d4-receipt-v3-writer`, base merged master `82eb191ad` with PR #163 merged, implementation commit `8dca369d4`, PR #164 corrective pass `ed9171e4a`, review-ready; not merged):** the shared engine now has an internal receipt-v3 writer and publication commit lifecycle (outside-lock private staging and streaming digests, short-lock revalidation/finalization/atomic receipt replacement, separate failed/unconfirmed/committed outcomes, identity-revalidated maintenance, restart reconciliation/inspection and preview promotion) reached only through the test-only compiled `mad-verified-delivery-harness` provider. The shipping `mad` binary and ordinary CLI/serve/app paths still write/read v1/v2, refuse v3 without fallback and expose no selector, environment variable, preference or command option that could enable v3 writing. No native viewer capability, verification-state presentation, legacy opt-in, recovery UI or platform-parity claim changes; UI-104 remains partial, UI-114 remains proposed and `BUG-073`/`BUG-079`/`BUG-080` remain open. The corrective pass at `ed9171e4a` further removes writer/fault-hook compilation from shipping builds (shipping binaries/frameworks/headers contain no writer symbols or test headers; CLI/serve negative controls preserved), tightens recovery/uncertain-commit/live-result handling, and corrects mount-boundary case probing; no user-facing coverage or platform parity changed. Disposition: intentionally internal/test-only; related defects `BUG-104`/`BUG-105`/`BUG-106`/`BUG-108` are branch fixes pending merge; `BUG-107` records an open pre-existing Windows private-storage DACL finding (confirmed identical on unchanged base and candidate with permissions unchanged).

#### UI-114 — Content-integrity verification state, legacy opt-in and confirmed-corruption recovery (proposed)

- **Capability:** Showing verified content integrity for a displayed result, distinguishing unverified/legacy data, requiring explicit opt-in before consuming unverified rows, and withdrawing confirmed-invalid results with actionable recovery while preserving work and destinations.
- **User-facing purpose:** Users and automation must know whether rows matched the published receipt's content binding before trusting, printing or exporting them; after confirmed corruption the application must remain usable, never show known-invalid rows as trusted values and never silently substitute a refresh or another generation.
- **Underlying engine support:** R1.0A/R1.0B (merged PR #140 at `906a225be`, PR #141 at `bef96a590`) establish metadata/structure/schema/count/cell validation and the additive `verification` object (`structure`, `rows`, `content: not-checked`); no content binding exists and `content` is always `not-checked`. R1.0C (design branch `design/r10c-result-publication-integrity`, proposals not approved) specifies receipt v3 whole-file SHA-256 content binding, the shared verified-reader contract, verification states, per-operation timing/reuse, legacy opt-in/refusal policy (D5 pending), derived-layout content identity, and graceful failure requirements (D1). Engine support is **Proposed**; no public consumption is implemented. **R1.0D2B note (2026-12-28, branch `feat/r10d2b-verified-result-ownership`, commit `8cbe0f9f1`, in review):** an internal engine verified-result ownership/content-verification path exists (descriptor/snapshot-bound SQLite connections, verified map/row bytes, cancellation/invalidation), with permanent Apple/Linux/Windows tests; it is intentionally headless/internal, adds no CLI/`serve`/native user-facing entry point, cannot save/reopen a new document capability, and leaves UI-104/UI-114 coverage and all proposed native presentation/recovery work unchanged. No UI coverage gap is closed by this internal capability.
**R1.0D3A note (2026-12-28, branch `feat/r10d3a-result-availability`, commit `781f0d837`, merged in PR #151 at `bfae2a299`; tested source `74bbd9308`):** the internal engine availability observation/consumption boundary separates metadata validation, structural observation (declared versus observed counts), internal digest facts and row-consumption readiness, with permanent Apple/Linux/Windows tests. It remains intentionally internal/headless with no CLI/`serve`/native entry point or presentation/recovery workflow; UI-114 stays proposed and no coverage gap is closed. PR #151 correction (tested source `74bbd9308`) keeps this internal/headless disposition unchanged.
**R1.0D3B note (2026-12-29, branch `feat/r10d3b-verified-result-delivery`, base `0c090a379`, review-ready; PR #154 open, not merged):** the shared CLI/`serve` integration reaches D3A verified observations only through a trusted provider attached by the test-only compiled harness; public receipt v3 consumption/writing remains inactive, ordinary v1/v2/legacy verification presentation (`content: not-checked`) is unchanged, and no native entry point or save/reopen workflow exposes content verification. UI-114 remains proposed; no UI coverage row or platform-parity claim changes, and `BUG-073`/`BUG-079`/`BUG-080` remain open.
**R1.0D3C note (2026-12-29, branch `feat/r10d3c-result-compatibility`, base `d6867762b`, review-ready; not merged):** adds internal execution-definition/source-context compatibility and guarded save/restamp behavior through the shared engine and test-only harness; public receipt v3 consumption/writing and native verification presentation remain inactive, ordinary v1/v2 labels are unchanged, and no coverage row or platform-parity claim changes. UI-114 remains proposed and `BUG-073`/`BUG-079`/`BUG-080` remain open. PR #155 review corrections (tested source `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`) keep this internal/headless disposition unchanged: owning-database identity in the internal projection, coherent preview evidence/session-override refusal and non-string legacy receipt fields validated before restamp are internal/test-only; no public v3 consumption/writing or native verification presentation is activated, and no coverage row or platform-parity claim changes.
**R1.0D3D note (2026-12-29, branch `feat/r10d3d-native-selection-export`, base merged PR #155 `02ac9a19b`, merged in PR #156 at `4d6bb8bc1`):** verified-data export reaches the macOS AppKit document/Viewer exporter/writer through the shared engine verified-result source only under a test-only provider; the UIKit export-eligibility/PDF-share/print boundary refuses unsupported or corrupt publications without adding iOS CSV UI, and ordinary v1/v2 workflows remain unchanged. Public receipt v3 consumption/writing, user-facing verification state, legacy opt-in and recovery presentation remain inactive; UI-114 remains proposed and no coverage row or parity claim changes. Related defects recorded: `BUG-089` (D3C definition-digest/design-preview classification; fixed on branch `1e940f149`), `BUG-090` (app fixture metadata; fixed on branch `63d6ddbc3`), `BUG-091` (Mac document-helper selected-node root fallback), `BUG-092` (ordinary node export decimal scale), `BUG-093` (pre-existing actual-resolver missing-driverID SQLite fallback), and PR #156 correction `BUG-094` (reviewed-identity binding), `BUG-095` (session-source compatibility at use/commit) and `BUG-096` (operation-scoped in-flight verification cancellation), fixed on the merged branch at `fe239b5ac`/`517b7ffcd`. Disposition remains intentionally internal/test-only; no UI row or parity claim changes. Second review correction at `baa894b58` makes verified selection explicit and engine-metadata-backed (never inferred from provider availability or delivery existence; unselected verified results refuse `reviewed_selection_missing`, ordinary display and existing BUG-095 source-override controls preserved) and threads operation cancellation through warm repeated hashes without changing prior observations; this remains internal/test-only with no UI row or parity claim changes.
**R1.0D4 note (2026-12-31, branch `feat/r10d4-receipt-v3-writer`, base merged master `82eb191ad`, implementation commit `8dca369d4`, PR #164 corrective pass `ed9171e4a`, review-ready; not merged):** internal receipt-v3 writer/publication lifecycle, restart reconciliation and preview promotion are implemented and exercised only through the test-only harness; public v3 consumption/writing, user-facing verification state, legacy opt-in and recovery presentation remain inactive, the shipping CLI/apps still refuse v3, and no UI coverage row or platform-parity claim changes. `BUG-104` (case-probe namespace drift and mount boundary), `BUG-105` (GNUstep integral JSON marker/receipt parsing), `BUG-106` (Windows local source path normalization) and `BUG-108` (internal temporary-name cleanup) are fixed on the branch pending merge; `BUG-107` remains pre-existing and open; UI-104 remains partial, UI-114 remains proposed and `BUG-073`/`BUG-079`/`BUG-080` remain open.
**R1.0D5 note (2026-12-31, branch `feat/r10d5-verified-rendering`, initial base master `d83d45b382266a863db311011884bd71691fea9e`, integrated with merged master `abcea462891bbc6308b2502c2f2646129f23fe01` including PR #166, in review; not merged):** internal verified rendering and `MAD-LAYOUT-DEPENDENCY-V2` are implemented only through the existing test-only trusted provider/harness; shipping CLI/`serve`/apps still expose only v1/v2 behavior and refuse v3 without fallback, and no selector, preference, public option or native UI is added. The D5 suite exercises internal formatter/page/print and CLI/`serve` rendered routes (`json-report`, HTML, HTML-flow, PDF) with exact generation selection, refusal/preserved destinations, print sticky failure, offline reopen and zero-row export through the test harness on Apple and Linux (and Windows where applicable). Disposition: intentionally internal/headless for this stage; no user-facing workflow, platform-parity claim or matrix status changes (UI-114 remains Proposed; UI-104 details remain the current shipping presentation), no derived layout/user-facing capability is promoted, and public verification-state presentation/withdrawal/native UI remain future owner-approved work.
- **Platform coverage:** Engine `Pr`, CLI `Pr`, `serve` `Pr`, iOS Viewer `Pr`, macOS Viewer `Pr`, Windows Viewer `Pr` (through `serve`). Existing partial presentation remains as in UI-104; this row records the missing future capability and interface work, not current support.
- **User-accessible interface (required future work):** CLI metadata/data/export refusal and verification labels (capability-negotiated); `serve` structured errors and verification object; native Viewer status/banner/dialog with explicit Refresh (user-initiated), return to design, select another healthy generation/node where available, close affected report, and legacy opt-in confirmation; progress/cancel for verification; export/print disabled for failed results with partial artifacts removed; no automatic refresh/reconnect.
- **Persistence and round-trip support:** Receipt v3 (proposed) and verification state are publication/cache contracts; saving/reopening documents is unchanged; failed verification preserves document definition, unsaved edits, previous healthy generations and export destinations; no automatic deletion of historical/legacy results.
- **Existing behavioral verification:** Proposed acceptance cases in `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §10.2; current R1.0A/R1.0B tests in UI-104. No new runtime UI or content-verification test was added by R1.0C.
- **Missing user workflows:** Content-verified state on metadata/data surfaces once receipt v3 exists; explicit unverified/legacy opt-in on every data/export/print surface; native withdrawal of an already-displayed invalid result and recovery actions; UI progress/cancellation for long verification; verification-state presentation in native apps; platform runtime tests for confirmed-invalid data.
- **Remaining limitations:** No content binding exists today (`BUG-073`, `BUG-079`, `BUG-080` open); verification cannot prove authenticity against coherent data+receipt rewriting or detect same-identity in-place changes after the verification boundary (TOCTOU); stripped modern metadata may be indistinguishable from genuine legacy storage; existing native UI paths remain source-audited only; receipt v3/verification policy/legacy policy/layout identity remain owner decisions (`DESIGN-014`, `DESIGN-008`).
- **Related defects and design decisions:** `BUG-073`, `BUG-079`, `BUG-080` (open); `DESIGN-014`, `DESIGN-008`, `DESIGN-015`, `DESIGN-016`; `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`; `MAD_RESULT_INTEGRITY.md` D1/D3.
- **Source and test references:** `MAD/Source/MADDocumentExecution.m`, `MADPublicationReceipt.m`, `MADReportExportSource.m`, `MADReportFormatter.m`, `MADSqlite3/Source/MADDataTableFast.m`, `MADDatabaseSqlite3.m`, `CLI/Source/Commands/MADCLIReportCommands.m`, `CLI/Source/MADCLIServe.m`, `MAD/Source/MADocument.m`, `Mac/Source/MADMacDocument.m`, `Windows/App/...`; existing tests listed in UI-104.
- **Proposed acceptance evidence:** Objective acceptance matrix design §10.2 plus native runtime tests showing withdrawal/refusal, preserved document/edits/destination, explicit legacy opt-in labelling, verification progress/cancellation and offline zero-provider behavior on iOS Simulator, macOS and Windows.
- **R1.0C independent-review revision 2 note (2026-12-27, design branch `design/r10c-result-publication-integrity`, not merged):** Revised verification states and metadata-only/availability honesty (§6.1), initial-verification-before-output and atomic-vs-streaming delivery guarantees (§6.5), engine-owned verified-result/pathname-ownership failures (§3), context-incompatible refusal (§2), immutable receipt/save-edit/no-restamp presentation (§7) and three-category historical policy (§8.2) expand the required future UI/CLI/`serve` behavior for this proposed row. Still no implementation or runtime UI test; `BUG-083` private cache permissions and `DESIGN-017` context policy are related pending decisions.
- **Last reviewed:** 2026-12-27 R1.0C design branch at base `bef96a590` (proposed; no implementation authorized).

#### UI-115 — Explicit historical report data snapshots: create, open offline, manage and share (proposed)

- **Capability:** Explicitly preserve a report execution as a user-managed historical snapshot independent of disposable caches, reopen it read-only offline with provenance and optional frozen rendered output, manage retention/deletion, clear disposable caches separately and share/export intentionally.
- **User-facing purpose:** Preserve historical runs (for example quarterly closings) together with their definition/layout, execution provenance and data so they can be reviewed offline later without depending on cache retention, the current report definition, provider availability or current credentials; clearly distinguish historical data from a current verified result and from a working preview.
- **Underlying engine support:** None; future product proposal recorded in `DESIGN_ISSUES.md` DESIGN-016 (owner direction D4) with requirements in `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §8.4. Receipt v3 content identity/metadata associations (proposed) would provide the source integrity claims for a snapshot created from a verified publication; the snapshot manifest, portability across machine-local parameter/context keys, confidentiality/redaction policy and format/version are not designed and no engine support exists.
- **Platform coverage:** Engine `Pr`, CLI `Pr`, `serve` `Pr`, iOS Viewer `Pr`, macOS Viewer `Pr`, Windows Viewer `Pr` — all proposed future work; no platform currently supports snapshot creation, opening, management or offline historical presentation. Existing derived layout/export destinations are not snapshots.
- **User-accessible interface (required future work):** Create snapshot from an explicitly selected verified result/report revision with consent/confidentiality review; open snapshot read-only offline showing original definition/layout revision, execution time, provenance, verification/historical label and optional preserved rendered artifact; manage snapshots (location/size/retention, user-controlled deletion); clear eligible disposable cache separately from snapshots; explicitly export/share/email with imported/historical labelling and no implicit cache copy; progress for large snapshot creation; refusal when unsupported versions/fields/capabilities are encountered.
- **Persistence and round-trip support:** Future snapshot manifest/bundle with its own version, independent of cache pruning and machine-local parameter/context keys; embeds or losslessly captures definition/layout revision, execution provenance/time, root/node result entries and content identity, logical field/storage contract versions, confidentiality-scoped metadata and optional rendered artifact. Must never include credentials, local parameter/context keys, session tokens or raw secrets; must not be implemented as a copy of the machine-local cache directory. No new extension/format/save default is authorized by this row.
- **Existing behavioral verification:** None; proposed requirements/acceptance cases are in design §8.4/§10.2 and DESIGN-016. No runtime or repository test exists.
- **Missing user workflows:** Snapshot creation/consent/confidentiality flow; offline read-only historical viewer with provenance and frozen artifact; snapshot library/management and user deletion; separate disposable-cache clearing; explicit sharing/export with historical/imported label; unsupported snapshot version/capability refusal; native offline zero-provider behavior.
- **Remaining limitations:** Snapshot format, portability of local-keyed parameter/context bindings, encryption/access-control policy, field-type compatibility, rendered artifact fidelity across engines and compatibility baseline are undecided (`DESIGN-016`, `DESIGN-015`, `DESIGN-008`); snapshots must not be confused with current verified results or managed caches; no implementation is authorized.
- **Related defects and design decisions:** `DESIGN-016` (future proposal/open), `DESIGN-015` (compatibility baseline), `DESIGN-014` (result integrity/verified consumption), `DESIGN-008` (field-type contract), `DESIGN-017` (private context); `BUG-073`, `BUG-079`, `BUG-080` (open); `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §8.2–§8.4/§9.2; `MAD_RESULT_INTEGRITY.md` D4.
- **Source and test references:** `docs/project/design/MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §8.4; `docs/project/registers/DESIGN_ISSUES.md` DESIGN-016; `MAD/Source/MADDocumentStore.m`, `MAD/Source/MADPublicationReceipt.m` (future snapshot boundary only); no snapshot code/tests exist.
- **Proposed acceptance evidence:** Future owner-approved DESIGN-016 design plus runtime tests for snapshot create/open offline/read-only validation, zero provider/credential events, preserved definition/provenance/content/optional rendered artifact, unsupported version/field refusal, confinement of secrets/local keys, user-controlled deletion separate from cache prune, explicit share/export labelling and confidentiality consent across at least Apple simulator/desktop and Windows/CLI/`serve`.
- **Last reviewed:** 2026-12-27 R1.0C independent-review design branch at base `bef96a590` (proposed; no implementation or format authorized).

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

#### UI-110 — Exact-value JSON export (`mad.report/2`): exporter and CLI/serve support; implicit on Windows JSON, absent on macOS/iOS

- **Capability:** Exporting JSON in the additive exact typed contract `mad.report/2` (typed column encodings, canonical decimal strings, safe/unsafe integer handling, base64 binary).
- **User-facing purpose:** Exchange JSON without losing decimal digits, large integers or binary/NULL distinctions.
- **Underlying engine support:** `MADReportExporterJSON +supportsExactValues` honours `MADReportExportOptionsExactValues`; without the option it emits legacy `mad.report/1` bytes unchanged; unsupported formats refuse exact requests.
- **Platform coverage:** Engine `I` (exporter support; tests); CLI `V` (`mad export --format json --exact`; exact refused for formats without support; `run-data-integrity-3e3b-tests.py`); serve `V` (`export` accepts optional boolean `exact`; `exact:true` requires `supportsExactValues`; engine-info advertises `exact-values`); iOS Viewer `M` (no JSON export at all, UI-097); macOS Viewer `M` for exact-value *selection* (export popup offers `json`, but `MADMacViewerViewController exportQuery:...` passes `MADReportExportOptionsNone`, so no exact-value path or option exists; standard JSON export is UI-099); Windows Viewer `P` (format `json` is offered; `ViewerViewModel.ExportAsync` calls `EngineService.ExportAsync` with `exact` omitted, and `ResolveExactAsync` auto-requests exact when the running engine advertises `exact-values`, validating the `mad.report/2` output; there is no user-facing exact/legacy selector or opt-out in the Viewer — `exact:false` is reachable only through the service API and is tested in `ExactEngineTests`; older engines without the capability fall back to legacy `mad.report/1`).
- **User-accessible interface:** CLI `--exact`; serve `exact` parameter; Windows JSON export (implicit when engine advertises `exact-values`); no macOS/iOS exact selection.
- **Persistence and round-trip support:** Export is a derived artifact; exact schema is additive and legacy bytes remain unchanged when exact is not requested.
- **Existing behavioral verification:** CLI `run-data-integrity-3e3b-tests.py` exact JSON checks; Windows `SmokeTests` pins exact vs legacy bytes by engine capability (`LondonExactPins`/`LondonLegacyPins`), `ExactEngineTests` negotiates capability, explicit true/false, refusals and validates exact files; framework exporter tests (`MADReportExporterTests` supportsExactValues/exact matrix); macOS smoke exports `json` only via `MADReportExportOptionsNone` (standard path).
- **Missing user workflows:** A visible exact-value/legacy choice in macOS and Windows exports; exact-value JSON export on iOS (as part of any non-PDF export work, UI-097); documenting the Windows implicit default in user-facing export help.
- **Remaining limitations:** Windows JSON export output changes from `mad.report/1` to `mad.report/2` based on engine capability without a UI opt-out; macOS exports only standard JSON; exact-value encoding is bound to the pending `DESIGN-008` type contract for future canonical changes.
- **Related defects and design decisions:** `DESIGN-008`; `docs/project/design/STAGE3E3B_DATA_INTEGRITY.md`; `docs/developers/cli.md` §3.7; UI-097, UI-099, UI-100, UI-111.
- **Source and test references:** `MAD/Source/MADReportExporterJSON.m:150, 164-187, 216`; `CLI/Source/Commands/MADCLIReportCommands.m:3560-3568, 3738`; `CLI/Source/MADCLIServe.m:2161-2185, 2410-2420, 2661`; `CLI/Source/MADCLI.m:69`; `Mac/Source/MADMacViewerViewController.m:1971-2005`; `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs:545-634, 629-681`; `Windows/App/Mad.Designer.Windows/ViewModels/ViewerViewModel.cs:566-586`; `Windows/App/Mad.Designer.Windows.Tests/SmokeTests.cs:33-42, 56-62`; `ExactEngineTests.cs:94-240`; `CLI/Tests/run-data-integrity-3e3b-tests.py`.
- **Proposed acceptance evidence:** Native export UI exposing standard vs exact selection consistently on macOS/Windows (or an explicit documented default), with destination preservation and bytes matching CLI `--format json [--exact]`; keep smoke/exact service tests.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 targeted source inspection during R1.0G review corrections).

#### UI-111 — Exact-value JSON-report export (`mad.report/2` with rendered report): exporter and CLI/serve support; implicit on Windows, absent on macOS/iOS

- **Capability:** Exporting JSON-report with exact typed JSON data (`mad.report/2`) plus the rendered report structure.
- **User-facing purpose:** Exchange the rendered report structure together with exact typed values.
- **Underlying engine support:** `MADReportExporterJSONReport` subclasses `MADReportExporterJSON` and inherits exact-value support; it remains root-only (non-root export refused); `MADReportExportOptionsExactValues` yields `mad.report/2` data half while retaining rendered pages.
- **Platform coverage:** Engine `I`; CLI `V` (`mad export --format json-report --exact`; `run-data-integrity-3e3b-tests.py` checks `mad.report/2` data half with rendered pages present); serve `V` (exporter supports exact; root only; exact parameter rules as UI-110); iOS Viewer `M` (no JSON-report export); macOS Viewer `M` for exact selection (export popup offers `json-report` for root; `MADReportExportOptionsNone` yields standard `mad.report/1`; no exact option; standard JSON-report export is UI-100); Windows Viewer `P` (`json-report` offered for root only; `EngineService.ExportAsync` auto-requests exact for `json-report` when engine advertises `exact-values`, matching `SmokeTests` exact pins; no UI selection/opt-out; service API `exact:false` tested; older engines yield standard `mad.report/1`).
- **User-accessible interface:** CLI `--exact`; serve `exact`; Windows implicit exact JSON-report export; no macOS/iOS exact selection.
- **Persistence and round-trip support:** Export artifact; standard `mad.report/1` unchanged without exact.
- **Existing behavioral verification:** CLI `run-data-integrity-3e3b-tests.py:958-960`; `MADReportExporterTests` subclass/exact support; Windows `SmokeTests` exact pins for `json-report`; `ExactEngineTests`; `ViewerAcceptanceTests` formats; macOS smoke exports `json-report` with options None and verifies root-only offering.
- **Missing user workflows:** Exact/legacy selection in native UI; exact JSON-report export on iOS; node-scoped json-report remains unavailable by contract (root only).
- **Remaining limitations:** Same implicit-default and type-contract qualifications as UI-110; root-only refusal for non-root nodes.
- **Related defects and design decisions:** `DESIGN-008`; `docs/project/design/STAGE3E3B_DATA_INTEGRITY.md`; UI-100, UI-110.
- **Source and test references:** `MAD/Source/MADReportExporterJSONReport.h/.m` (subclass and exports); `MAD/Source/MADReportExporterJSON.m`; `CLI/Source/Commands/MADCLIReportCommands.m`; `CLI/Tests/run-data-integrity-3e3b-tests.py`; `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs`; `Windows/App/Mad.Designer.Windows.Tests/SmokeTests.cs`, `ExactEngineTests.cs`; `Mac/Source/MADMacViewerViewController.m`.
- **Proposed acceptance evidence:** Same native selection/bytes parity as UI-110 with json-report root-only enforcement and rendered-page integrity.
- **Last reviewed:** `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (2026-12-21 targeted source inspection during R1.0G review corrections).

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
| UI-132 | Windows long Unicode document/export paths (open, refresh, save/reopen, data/rendered/PDF exports, `serve`, deep private roots) | V | V | V | — | Isolated Windows branch and packaged matrices 261/261 each; Windows engine 141/141; .NET client deep paths; `mad-filesystem`; `BUG-114`; interactive WPF UI not headlessly exercised; no real UNC share contacted |

UI-132 FS01 filesystem note: the shared engine, `mad` CLI, `serve`, packaged engine and .NET client were exercised under isolated Windows environments with deep Unicode documents (up to 400 UTF-16 units), destinations and private roots, including failure preservation, concurrency, Save As and PDF with embedded fonts; Linux/Apple suites cover the same shared policy. `MadStoragePaths.cs` centralizes WPF app-owned storage and the packaged app was inspected, but interactive WPF UI controls, WebView2 data paths and a real UNC/network share were not exercised headlessly; those remain unverified rather than claimed parity. No new UI workflow or capability was added beyond the existing open/refresh/save/export/serve operations on deep paths.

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
  revision `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`; review corrections
  (classification reconciliation) 2026-12-21 after independent review of
  PR #139 at `cbbbf92bdd57d36b6bdd4273b73fc2679a933dc1`.
- **Method:** source inspection of the shared engine, CLI registry, `serve`
  dispatch table, exporter registry, native application sources, menus,
  view-models/controllers and the existing test inventories; cross-checked with
  `docs/developers/cli.md`, `docs/developers/madql-spec.md`,
  `docs/composition.md`, the composition design documents and register entries.
- **Not performed:** no application controls were exercised at runtime during
  this assignment; no simulator/build/test suite was rerun for this register.
  `V` entries therefore rest on existing repository tests/recorded evidence, not
  on new execution. Entries marked `U` name the specific investigation needed.
- **ID range:** UI-001 through UI-113 across the document/source,
  composition/MADQL, viewing/output and domain tables, plus UI-120 through
  UI-131 in the automation/`serve`/headless matrix. UI-114 and UI-115 were
  allocated on 2026-12-27 by the R1.0C design notes: UI-114 for proposed
  content-integrity verification state, legacy opt-in and confirmed-corruption
  recovery; UI-115 for proposed explicit historical report data snapshots
  (matrix rows and detailed entries). UI-131 remains the highest assigned and
  UI-116 is the lowest unused ID; verify with the collision check above. Detailed entries share the same IDs:
  UI-004, UI-007, UI-010, UI-024, UI-027, UI-028, UI-029, UI-030, UI-031,
  UI-040, UI-045, UI-050, UI-053, UI-055, UI-056, UI-064, UI-066, UI-068,
  UI-069, UI-070, UI-071, UI-075, UI-076, UI-077, UI-097, UI-103, UI-104,
  UI-106, UI-110, UI-111, UI-112, UI-113, UI-114, UI-115 (34 detailed entries). New IDs
  allocated during the R1.0G review corrections: UI-110 (exact-value JSON),
  UI-111 (exact-value JSON-report), UI-112 (per-component refresh,
  intentional), UI-113 (native revision-5 MADQL editing); UI-056 gained a
  detailed entry.
- **Known limits of this inventory:** iOS runtime behaviour for compositions and
  revision-5 MADQL documents; Windows/iOS field-image handling; preservation of
  unsupported content (refusal-based only); native exact/legacy export selection
  (macOS standard only; Windows implicit exact when supported); exact native
  export fidelity for field images; and live provider flows on iOS/Windows are
  explicitly `U`, `I` or `P` rather than `V`.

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
