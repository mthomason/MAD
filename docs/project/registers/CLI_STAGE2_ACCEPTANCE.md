# CLI Stage 2.1 acceptance ledger — macOS corrective pass

**Status:** working record for `feat/cli-stage2-authoring` and PR #111. Internal; not
published. This file replaces the earlier Stage 2 table whose all-PASS claims were
not supported by per-platform evidence. A gate is PASS only for a subcheck that was
actually executed on the named environment; an unexecuted required subcheck is
BLOCKED, never inherited as a pass.

## Baseline

| Item | Value |
|---|---|
| Pull request | [#111](https://github.com/mthomason/MAD/pull/111) |
| Base | `1d81b399cf27340e656161a54a222d34a046b107` |
| Reviewed starting head | `579917ebfa19b9b007e4a295479abfdb13b7d1ab` |
| Corrective code revision | `2cfdcfc40cc052403f3f45669e82fd1bed9e6b14` |
| Platform ownership | This pass: macOS, AppKit, shared engine/CLI/serve. Windows: separate agent. Linux provider/runtime acceptance: separate pass; the shared headless build was run here. |
| macOS binaries | `Mac/build/mad-cli/mad` and `Mac/build/MAD Designer.app`, source `2cfdcfc4`, `sourceDirty:false`, engine `r5410`, command contract 2, serve protocol 2 |
| Linux image | `mad-cli:latest`, source `2cfdcfc4`, `sourceDirty:false`, engine `r5410` |
| Registry | 39 baseline signatures + 22 authoring signatures = 60 command paths; the six later signatures remain absent |

The working tree was clean at `2cfdcfc40` when the clean binaries and the suites
below were built and run. Commits after that revision are documentation and this
ledger only.

## Gate table

| Gate | Platform / subcheck | Status | Environment, binary, fixture | Expected | Observed | Evidence |
|---|---|---|---|---|---|---|
| S2-01 | macOS baseline | **PASS** | macOS 15.6, `mad` `2cfdcfc4`; `TestDatabase` not needed | 39 baseline paths, contract 2, protocol 2, one dispatcher | 60 paths total; contract 2; protocol 2; baseline CLI suite 223/223 | `CLI/Tests/run-cli-tests.sh`; `mad version --json` |
| S2-01 | Linux baseline | **PASS** | `mad-cli:latest` `2cfdcfc4` | Headless baseline compiles and runs | 133/133 ctest; runtime verify 49/49 | Linux build and runtime verify suites |
| S2-01 | Windows baseline | **BLOCKED** | Not executed in this pass | Source-built Windows engine and WPF baseline | Left to the Windows agent | Windows handoff below |
| S2-02 | macOS first editable report | **PASS** | AppKit app and bundle `mad` `2cfdcfc4`; Sales fixture (SQLite; integer key, nullable Unicode label, exact decimal) | Capture, disconnect, check/save, edit heading, save, reopen, refresh, export, no source read | CLI fixture 26/26; AppKit smoke generated Sales.mad, edited “Sales by Region”, saved/reopened, refreshed 4 rows matching a standalone run, and exported the pinned generation with the database renamed away; CSV has `40.00`, `60.00`, `1234.50`, `0.00` | `CLI/Tests/run-sales-first-report-tests.sh`; `Mac/Tests/MADMacSmokeTest.m` (`PASS: Sales first report`); `Mac/build/smoke-evidence/sales-first-report/` |
| S2-02 | Linux first editable report | **PASS** (offline fixture) | `mad-cli:latest` `2cfdcfc4` | Same offline sequence in the runtime image | Sales fixture 26/26 | `Linux/verify-cli.sh` (“Stage 2 first editable report”) |
| S2-02 | Windows first editable report | **BLOCKED** | Not executed in this pass | Repeat with independent bindings | Fixture and commands in the handoff | Windows handoff below |
| S2-03 | macOS diff and repair | **PASS** | macOS CLI `2cfdcfc4`; authoring SQLite fixtures | Real diff path/value, exit 10 only with `--exit-code`, no-op identity, stale/dangling refusal, renamed-field consumers | Authoring suite 81/81; `diff` reports `layouts.0.elements[0].text`, before `Sales`, after `Sales by Region`; query scope identical; no-op returns 0; migrated layout emits and checks `gross`; migrated HTML exports the rows | `run-authoring-tests.sh`; `run-sales-first-report-tests.sh` |
| S2-03 | Formula/group rename consumers | **BLOCKED** | No grouped/formula fixture was migrated | Reviewed rename through formulas and groups | `sources apply` walks every section and refuses formulas/label links with `E_UNSUPPORTED` rather than guessing; a grouped migration was not executed | `MADCLISourcesCommands.m`; not a silent-loss claim |
| S2-04 | macOS layout and composition | **PASS** | AppKit + bundle `mad` `2cfdcfc4`; grouped composed fixture; two label catalogs | Grouped report, child layouts, node switching, same pinned generation in two locales | Grouped composed report 46 rows, 2 pages, 2 groups, one group crossing a page; en-US and de-DE exports of one CLI-published generation contain translated headings and the same values; CLI compose build/refresh/emit/diff pass | `MADMacSmokeTest.m` (`PASS: Grouped composed report`); `run-authoring-tests.sh` compose checks |
| S2-04 | Windows composition | **BLOCKED** | Not executed in this pass | Node switching and preserved layouts in WPF | Left to the Windows agent | Windows handoff |
| S2-05 | macOS recovery and saving | **PASS** | AppKit app `2cfdcfc4`; isolated `MAD_RECOVERY_DIR`; killed child process | Checkpoint a flushed edit, validate, survive corruption, claim exclusively, refuse external overwrite, Save As, opt-in autosave | Idle timer checkpointed a flushed query rename, did not rewrite an unchanged revision, refused a save after an external edit, an explicit save wrote the file and retired the session, a killed editor with a ten-minute-old lease was recovered once, and autosave ran only with the preference on; 29 PASS in the smoke suite | `MADMacSmokeTest.m` (`PASS: AppKit recovery`); `CLI/serve-protocol.py` 209/209; `Mac/build/smoke-evidence/recovery-ui/01-prompt.png`, `02-recovered-query.png` (actual launch prompt shows name/time/size; Recover restores “Recovered From Crash”) |
| S2-05 | Linux recovery store | **PASS** | `mad-cli:latest` `2cfdcfc4` | Live lease by process, claim, discard guard, validated checkpoints, metadata loss, corruption fallback | `MADDocumentRecoveryStoreTests` 9/9; ctest 133/133; runtime serve 209/209 | Linux build suite; `Linux/Tests/MADDocumentRecoveryStoreTests.m` |
| S2-05 | Windows recovery/WPF | **BLOCKED** | Not executed in this pass | WPF recovery, Save As, conflict choices | Left to the Windows agent; the branch engine's store behavior is shared | Windows handoff |
| S2-06 | Windows designer | **BLOCKED** | Not executed in this pass; do not reuse the earlier workstation result as this revision | Source-built engine, WPF tests, actual windows | Owned by the Windows agent | Windows handoff |
| S2-07 | Linux credential storage | **BLOCKED** | Not executed in this pass | Real Secret Service lifecycle | Owned by the Linux pass; the base CLI still works headless and the runtime image reports `no_session_bus` | Linux handoff note |
| S2-08 | macOS data and trust | **PASS** | macOS CLI `2cfdcfc4`; live disposable MySQL/TDS/PostgreSQL; SQLite scale fixtures | Declared precision/scale, non-finite refusal, timestamps, verified trust, serve policy | Live 31/31; MAD iOS 836/836 including the mixed INTEGER/REAL NUMERIC(12,2) test (`40.00`, `1234.50`, `0.00`, NULL); CSV/text export keeps the scale; serve omission/equal/stronger accepted, weaker/changed server name/changed CA refused on a single source and on every source of a two-source composition; CSV/text/Sales pinned export exact | `CLI/Tests/run-live-tests.sh`; `MADQLTests.testDeclaredDecimalScaleSurvivesSQLiteStorageClass`; `serve-protocol.py`; macOS live suite |
| S2-08 | Linux data and trust | **PASS** (shared tests) | `mad-cli:latest` `2cfdcfc4` | Same shared scale/typing behavior | ctest 133/133, including SQLite and exporter suites; runtime verify 49/49 | Linux build and runtime verify suites |
| S2-08 | Windows data and trust | **BLOCKED** | Not executed in this pass | Native live drivers and trust | Left to the Windows agent | Windows handoff |
| S2-09 | macOS acceptance | **PASS** | macOS `2cfdcfc4` | CLI, app, exporters, contract, six locales | CLI 223, authoring 81, Sales 26, serve 209, contracts 63, localization 7,751 checks/0 failures, iOS MAD 836/836, MADSqlite3 127 (5 skipped), smoke 29 PASS, live 31/31 | named suites |
| S2-09 | Linux container acceptance | **PASS** | `mad-cli:latest` `2cfdcfc4` | Build, suites, runtime image, authoring and Sales | 133/133 ctest; verify 49/49; serve 209/209 | Linux build and runtime verify suites |
| S2-09 | Windows and Linux-provider acceptance | **BLOCKED** | Not executed in this pass | Native Windows, Secret Service | Left to the owning passes | handoff notes |
| **Overall** | | **BLOCKED** | S2-06, S2-07 and the Windows halves of S2-02/03/04/05/08 are unexecuted | All nine gates | The macOS and Linux-headless work is ready for Windows verification; overall acceptance waits on the Windows agent and the Linux provider pass | this ledger |

## Corrections made in this pass

1. **Recovery timer never checkpointed a normal edit.** The AppKit timer used
   `RptqStoreContext.hasChanges`, but `notifyDocumentMutated` flushes the working
   store and clears it. The timer now tracks `changeRevision`, keeps the flush,
   validates the staged archive, skips unchanged revisions and checkpoints on
   sleep/deactivation. Regression: the smoke recovery suite.
2. **A live idle editor became “abandoned” after 300 s.** Liveness now follows the
   process table on the same host; lease age only decides for a remote host. Claim,
   checkpoint and discard are serialized and refuse a live foreign owner. Metadata
   loss is reconstructed from the newest valid checkpoint; a corrupt newest
   checkpoint falls back to the previous valid one. Regressions: the Linux store
   suite and the killed-child UI walkthrough.
3. **A preview was never promoted by save.** An eligible complete preview is now
   published through the receipt transaction with no second source read; capped,
   overridden, edited-after-refresh and relative-SQLite Save As previews are not.
   Regressions: seven serve promotion checks, including an injected failed receipt.
4. **A refresh could weaken the session's transport policy.** The session policy is
   the trusted minimum; changed server name or CA content is refused. Regressions:
   omitted/equal/stronger/weaker/changed-material checks.
5. **SQLite declared decimal scale was lost.** Declared type now outranks the first
   row's storage class; `40`/`1234.5` in `NUMERIC(12,2)` become `40.00`/`1234.50`
   in MADQL results and CSV/text exports. Regressions: the MADQL test, the SQLite
   suite, the exporter suite and the Sales AppKit/CSV comparison.
6. **The recovery store published unvalidated bytes and could not list a session
   whose metadata was lost.** The store now reopens the staged archive, rebuilds a
   session from the newest valid checkpoint, and refuses a foreign live discard.

## Evidence details

- **Recovery UI:** the actual app was launched against an isolated recovery
  directory after a child editor was killed. The prompt named “Sales — Dec 13, 2026
  at 1:17 PM — 6 KB”; Recover opened the working copy with the query renamed
  “Recovered From Crash”. Screenshots are in
  `Mac/build/smoke-evidence/recovery-ui/`. The child used a ten-minute-old lease
  while still alive, proving the process-existence rule; the same session was
  listed abandoned only after its process was killed.
- **Sales first report:** `run-sales-first-report-tests.sh` creates
  `sales.sqlite3` with `(1,'Café',40.00)`, `(2,NULL,60.00)`,
  `(3,'日本',1234.50)`, `(4,'Zürich',0.00)`, captures the schema, chmods the source
  to 000, and runs check/save/inspect/validate/layout/preview/diff with
  `MAD_CLI_TEST_TRACE` set. The trace file is empty; the archive contains no
  credentials, cache table or source rows. The AppKit portion adds “Sales by
  Region”, saves, closes, reopens, refreshes once, compares the four rows with a
  standalone `mad run`, renames the database away and exports HTML and CSV.
- **Two locales:** the grouped composition is published once by the CLI; en-US and
  de-DE exports use separate label catalogs and contain their translated heading
  and the same rows.
- **Clean binaries:** the Mac CLI/app and the Linux runtime both report source
  `2cfdcfc4`, `sourceDirty:false`, `r5410`, contract 2, protocol 2.

## Windows handoff

- **Commit:** `2cfdcfc40cc052403f3f45669e82fd1bed9e6b14` plus the ledger commit.
- **Shared changes:** recovery store liveness/claim/validation; AppKit-only timer
  fix; serve `promoted`/`promotionError`; serve transport minimum; SQLite declared
  type/scale and CSV/text scale.
- **Fixture:** run
  `MAD_SALES_FIXTURE_DIR=/tmp/mad-sales bash CLI/Tests/run-sales-first-report-tests.sh <mad.exe>`
  or create the same SQLite source; expected rows are
  `1 Café 40.00`, `2 NULL 60.00`, `3 日本 1234.50`, `4 Zürich 0.00`.
  The script prints the ordered outputs and writes `Sales.mad`, `Sales-Edited.mad`,
  `Sales.layout.json` and `Sales.rows.json`.
- **Tests to rerun with a matching source-built engine:** `Windows/Engine/build.ps1`
  (especially `MADDocumentRecoveryStoreTests` — its Windows fixture still writes
  arbitrary bytes and must adopt the validated-archive fixture used on Linux),
  `dotnet test Windows/App/Mad.Designer.Windows.Tests`,
  `dotnet test Windows/Client/Mad.Client.Tests`, the authoring and Sales scripts,
  `CLI/serve-protocol.py`, and the native live suite.
- **UI:** verify WPF state badge, recovery/conflict choices, Save As, independent
  bindings and recovery; Credential Manager lifecycle with a synthetic profile;
  native live MySQL/PostgreSQL/SQL Server. The Windows PostgreSQL private-key
  staging and wrong-identity test remain outstanding and are not ported here.
- The CI Windows job's pinned v0.8.0 engine asset is protocol 1 and cannot answer
  the protocol-2 recovery/promotion contract; that is distinct from a branch-engine
  result.

## Linux follow-up

- Secret Service acceptance was not rerun in this pass. The Linux runtime image
  still reports `libsecret` with `no_session_bus` when no bus is present; the base
  CLI, SQLite, one-use input and service maps remain functional. The provider
  failure modes, minimal build and desktop runtime evidence remain owned by the
  Linux pass.
- The Linux headless build, all 133 suites, the runtime verify (49 checks) and the
  serve protocol (209 checks) pass at `2cfdcfc4`.

## Cleanup and limits

- Test database containers were stopped; no container is running. The isolated
  recovery and Sales temporary directories were removed; the screenshots under
  `Mac/build/smoke-evidence/` and this ledger are the durable evidence.
- No Windows host was contacted, no WPF code was edited and the Windows engine pin
  was not changed.
- The AppKit recovery prompt and Save As were exercised with a real window and
  mouse-free accessibility actions; the external-change and failed-publication
  paths are covered by tests rather than a visual walkthrough.
