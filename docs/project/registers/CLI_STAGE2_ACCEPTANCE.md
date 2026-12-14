# CLI Stage 2.2 acceptance ledger — second-crash recovery, exclusive ownership and verified handoff

**Status:** working record for `feat/cli-stage2-authoring` and PR #111. Internal; not
published. This ledger supersedes the Stage 2.1 table for the checks it covers. A gate
is PASS only for a subcheck actually executed on the named environment. An unexecuted
required subcheck is BLOCKED, never inherited as a pass; a refusal that was proved is
PASS even when the unsupported transformation itself remains open.

## Baseline

| Item | Value |
|---|---|
| Pull request | [#111](https://github.com/mthomason/MAD/pull/111) |
| Base | `1d81b399cf27340e656161a54a222d34a046b107` |
| Reviewed starting head | `7405022754afc894d20f028238dbe6393a4dd758` |
| Product revision | `4841c4c4a503b0addc79547773aaec20fce5cddc` |
| Platform ownership | This pass: macOS, AppKit, shared engine/CLI/serve. Windows: separate agent. Linux provider/runtime acceptance: separate pass; the shared headless build and runtime verify were run here. |
| macOS binaries | `Mac/build/mad-cli/mad` and `Mac/build/MAD Designer.app`, source `4841c4c4a`, `sourceDirty:false`, engine 9.1 `r5423`, command contract 2, serve protocol 2 |
| Linux headless build | The shared sources of `4841c4c4a`; the local build is container-compiled and CI proves the same sources at the final head |
| Registry | 39 baseline signatures + 22 authoring signatures = 60 command paths; no registry change in this pass |

The product revision above contains the code, tests, scripts and public-documentation
translations. This ledger and final comment-only test cleanup follow it.

## Outcome table

| Requirement | Platform | Status | Environment, command, fixture | Expected | Observed | Evidence |
|---|---|---|---|---|---|---|
| S2.2-1 durable ordering and a second crash | macOS AppKit | **PASS** | `./Mac/build.sh --smoke-test`; isolated `MAD_RECOVERY_DIR`; two killed child processes | Recover old checkpoints, edit under a distinct working session, checkpoint, kill without saving, relaunch and recover the second edit; original bytes unchanged | `PASS: AppKit recovery … two killed editors recovered in sequence without losing the second edit (lease age ignored while the process lived), original bytes unchanged`; smoke suite 29 PASS | `Mac/Tests/MADMacSmokeTest.m`; `Mac/build/smoke-evidence/` |
| S2.2-1 serve second crash | macOS `serve` | **PASS** | `MAD_BIN=Mac/build/mad-cli/mad MAD_FIXTURES=CLI/Fixtures python3 -I CLI/serve-protocol.py` | Seed sequence 1, edit to sequence 2, kill the editor, list only the replacement, relaunch, see the second edit, discard | `MADSERVE 225 passed, 0 failed`; adoption reported a distinct `session`, `recoveredFrom`, `sequence: 1`; checkpoint `checkpoint-2.mad`; second edit `SECOND CRASH EDIT` survived; source session not offered again | `CLI/Tests/serve-protocol.py` |
| S2.2-1 store ordering, collisions, corruption | Linux headless | **PASS** | `ctest -R MADDocumentRecoveryStoreTests` in the Linux image | Legacy `checkpoint-99.mad`/`checkpoint-100.mad`, recover, low revisions write sequence 2; second crash preserves it; corrupt newest falls back and pruning keeps the last valid edit | `MADTEST MADDocumentRecoveryStoreTests tests=15 needs=0 skips=0 failed=0`; `checkpoint-1.mad` seed, `checkpoint-2.mad` edit; corrupt `checkpoint-2` fallback to revision 1; pruning retained the valid edit | `Linux/Tests/MADDocumentRecoveryStoreTests.m` |
| S2.2-1 Windows recovery | Windows | **PASS** | Source-built `mad.exe`; two real terminations in WPF; `CLI/serve-protocol.py`; `MADDocumentRecoveryStoreTests` | Same second-crash contract on the source-built Windows engine and WPF | `Crash One` checkpoint recovered, second edit `Crash Two`, second termination and recovery kept the newest edit; serve 240/240; native store 17/17 | Stage 2.3.1 section below |
| S2.2-2 atomic claim and discard | Linux headless | **PASS** | `ctest -R MADDocumentRecoveryStoreTests` | Claim after discard refused; discard after claim refused; simultaneous claims have one winner; stale handle cannot lose the winner's checkpoint; unrelated handle usable; injected write failure and untitled restart | All passed in the 15-test suite; eight simultaneous claims gave exactly one claim and one replacement checkpoint; tombstone, sidecar and failed-seed lease-release assertions passed | `Linux/Tests/MADDocumentRecoveryStoreTests.m` |
| S2.2-2 handle ownership in AppKit/serve | macOS | **PASS** | AppKit smoke and serve protocol above; Linux token tests | Distinct handles in one process cannot adopt the same live checkpoint; legitimate retry with the owner token succeeds | AppKit/serve recovery flows passed; the store suite refused a distinct token and accepted the owner-token retry | `MADDocumentRecoveryStore.h/.m`; `Mac/Tests/MADMacSmokeTest.m`; `CLI/Tests/serve-protocol.py` |
| S2.2-2 Windows file sharing | Windows | **PASS** | `MADDocumentRecoveryStoreTests` with an open checkpoint handle; two-session recovery | Discard and replacement while a Windows handle is closing | Ordered removal keeps the tombstone until every held file is gone; 17/17 store tests, including the sharing case, passed | Stage 2.3.1 section below |
| S2.2-3 Sales offline and trace control | macOS CLI | **PASS** | `CLI/Tests/run-sales-first-report-tests.sh Mac/build/mad-cli/mad` | Move the bound source aside, prove absence, complete offline authoring with zero trace events, restore before export; exact output order | `MADQ 30 passed, 0 failed`; the positive trace control recorded `source-open sales`; offline trace empty; source moved and restored; source digest unchanged; ordered outputs `amount, id, label` | `CLI/Tests/run-sales-first-report-tests.sh` |
| S2.2-3 Sales handoff at the actual path | macOS, ordinary user `michael` (uid 501) | **PASS** | `MAD_SALES_FIXTURE_DIR=/tmp/mad-sales-handoff-clean3 CLI/Tests/run-sales-first-report-tests.sh Mac/build/mad-cli/mad` | Fresh directory, every copy checked, digest match, no missing/unreadable/stale artifacts, refresh, independent bindings, four rows, NULL label, exact amounts and total 1334.50, invalid destination refused | `MADQ 44 passed, 0 failed`; 9 expected artifacts copied; copied source digest matched; `rows=4 total=1334.50`; labels `Café`, empty (NULL), `日本`, `Zürich`; amounts `40.00`, `60.00`, `1234.50`, `0.00`; invalid directory destination exited 5 with no success message | `CLI/Tests/run-sales-first-report-tests.sh`; `/tmp/mad-sales-handoff-clean3` (regenerable) |
| S2.2-3 Windows handoff execution | Windows | **PASS** | WPF Sales walkthrough at a spaced path; pinned generation export after the source was made unreadable | Run the verified fixture command with the source-built `mad.exe` | Heading edited, saved and reopened; 4 rows, NULL label, amounts 40/60/1234.50/0, total 1334.50, one 612×792 pt page; a competing publication did not replace the reviewed generation | Stage 2.3.1 section below |
| S2.2-4 grouped field rename | macOS CLI | **PASS** | `CLI/Tests/run-authoring-tests.sh Mac/build/mad-cli/mad` | Group by `region`, migrate `region→territory` and `amount→gross` through compare/check/apply, refresh and render; preserve bindings, layout, group membership and totals | `MADAUTHOR 121 passed, 0 failed`; 4 rows; group headers North/South; group totals `42.50` and `1234.50`; report total `1277.00`; emitted group field `s.territory`, header binding `s.territory`, detail `s.gross`, group aggregate `s.gross` scope group index 1, report aggregate `s.gross` | `CLI/Tests/run-authoring-tests.sh`; `CLI/Source/Authoring/MADCLILayoutInterchange.m`; `MAD/Source/MADSectionsLayout.m` |
| S2.2-4 formula and label-link refusal | macOS CLI | **PASS** | Same authoring suite; two fixtures, each with one opaque element | Refuse with location, reason, unchanged inputs and no output | Both applies exited 6 with `E_UNSUPPORTED`, named the element id, stated the expression/link cannot be rewritten, wrote no destination, and left the archive digest unchanged | `CLI/Tests/run-authoring-tests.sh`; `MADCLISourcesCommands.m` |
| S2.2-4 supported formula/link migration | — | **OPEN** | Required v6 migration is not implemented | Rewrite formula dependencies and label-link references by identity | Deliberately open in S2-03; the safe refusal is the implemented behavior, not a claim that migration exists | `docs/developers/cli.md` §3.12; this ledger |
| S2.2-5 regression suites | macOS and Linux | **PASS** | Commands below | The affected native and headless suites stay green | CLI 223/223; authoring 121/121; Sales 30/30 and handoff 44/44; serve 225/225; contracts 63; iOS MAD 836/836; Linux ctest 133/133; runtime verify 49/49; docs checks 0 findings | named suites |
| **Overall** | | **BLOCKED** | Windows gates pass; the Linux Secret Service/provider pass is unexecuted | Every platform gate | macOS, the Linux headless contract and the Windows Stage 2.3.1 gates are verified; overall acceptance still waits on the Linux provider pass and the macOS-owned gaps | this ledger |

## Corrections made in this pass

1. **A recovered context could hide its own later edit.** Checkpoint filenames were the
   process-local `changeRevision`, so a recovery starting below 99/100 wrote
   `checkpoint-1.mad` beneath the retained old files, and selection/pruning sorted the
   recovered work below them. The store now allocates a durable sequence per checkpoint
   (`checkpoint-<sequence>.mad`), records the caller's revision in a
   `checkpoint-<sequence>.revision` sidecar before committing the archive, and selects by
   the parsed sequence. Recovery creates a separate working session with a new identity,
   token and sequence; the old session is retained until the seed is durable and is then
   tombstoned. A `recoveredFrom` lineage hides the source if removal is delayed.
2. **Pruning could remove the only valid checkpoint after corruption.** Pruning now
   validates every retained checkpoint, always keeps the newest valid one, removes a
   corrupt file only when a valid checkpoint remains, and applies the count and byte
   budgets to valid files only. The corruption fallback test also writes a new checkpoint
   after corruption and proves pruning retains the last valid edit.
3. **Claim and discard were not mutually exclusive.** Discard checked the lease, unlocked,
   and then deleted. Ownership is now a per-handle token in `owner.json`; the claim,
   checkpoint, touch and discard paths verify that token under the session lock. Discard
   writes a `.discard` tombstone under the lock before removing the directory, so a
   waiting claimant sees the tombstone and is refused. A live session owned by another
   handle in the same process is a competing claim, while an owner-token retry succeeds.
4. **Serve compared the new context's revision with the old session's revision.** The
   checkpoint skip decision now uses the local revision covered by the last successful
   checkpoint, not the recovered session's stored revision. Adoption calls the seeded
   recovery API and reports the new working session, `recoveredFrom` and the durable
   `sequence`.
5. **The Sales handoff could report success with no usable database.** The script now
   disconnects portably by moving the source aside and checking its absence, validates
   the trace hook against the live capture, restores before export, checks the exact
   output field order, requires a fresh destination, checks every copy and digest, runs
   refresh and an independent-bindings run from the copied directory, compares the four
   rows, NULL label, exact amounts and total 1334.50, and proves an invalid destination
   exits nonzero without a success message.
6. **Grouped layout authoring was broken in three places.** `layout apply` set the
   composition-only `ownerQuery` on group sections, which a revision-2 ordinary report
   cannot store; group sections now stay on their query group. The group key used the
   MADQL input alias while result columns use the database-safe alias; it now uses the
   schema table name and drop index. The layout model's group index is 1-based while the
   renderer addresses levels from 0; apply and emit now translate, and the serve default
   aggregate uses the section's group level. The authoring suite proves the migration and
   totals.

## Evidence details

- **Clean binaries.** `Mac/build/mad-cli/mad version --json` reports
  `sourceCommit=4841c4c4a503b0addc79547773aaec20fce5cddc`, `sourceDirty=false`,
  `engineVersion=9.1`, `engineRevision=r5423`, `commandContractVersion=2`,
  `protocolVersion=2`. The app-bundle engine reports the same commit and revision.
- **macOS smoke.** `./Mac/build.sh --smoke-test` completed with 29 PASS. The recovery
  line is quoted in the outcome table; the Sales line is `PASS: Sales first report:
  CLI-generated Sales.mad, AppKit heading edit, explicit save/reopen, one refresh,
  4 rows matching the standalone run, pinned export without the source`. The grouped
  composed report still renders 2 groups and 2 pages across the layout changes.
- **Serve.** `MADSERVE 225 passed, 0 failed`. The two-crash block adopted the first
  crash, checkpointed `checkpoint-2.mad` at sequence 2, killed the editor, listed only
  the replacement, adopted it after relaunch, found `SECOND CRASH EDIT`, and discarded
  the resumed session.
- **Authoring.** `MADAUTHOR 121 passed, 0 failed`. The grouped block creates
  `sales(id, region, amount)` with `(1,North,40.00)`, `(2,North,2.50)`,
  `(3,South,1234.50)`, `(4,South,0.00)`, renames both `region` and `amount`, and checks
  the rendered HTML counts (`North`/`South` three times each, group totals `42.50` and
  `1234.50`, report total `1277.00`). The formula and label-link blocks each insert one
  opaque element into a detail row, confirm `E_UNSUPPORTED`, the element id, no output
  file and an unchanged input digest.
- **Sales.** Normal run: `MADQ 30 passed, 0 failed`. Handoff run:
  `MADQ 44 passed, 0 failed`, `rows=4 total=1334.50`. The copied artifacts are
  `sales.sqlite3`, `sales-bindings.json`, `sales.madql`, `sales.schema.json`,
  `Sales.mad`, `Sales-Edited.mad`, `Sales.layout.json`, `sales.rows.json`,
  `Sales-expected.json`, plus the generated `handoff-bindings.json`,
  `handoff-rows.csv` and `handoff-baseline.csv`.
- **Other suites.** `CLI/Tests/run-cli-tests.sh` 223/223; contract conformance 63/63;
  iOS `MAD` 836/836 on iPhone 17; Linux `./Linux/build.sh` 133/133 ctest including
  `MADDocumentRecoveryStoreTests` 15/15; `./Linux/build.sh --verify` 49/49; docs
  checker unit tests, links, translation parity, site facts and version manifest all
  report zero findings.

## Remaining macOS gaps

- `layout apply` can emit and check a `group-key` element, but the headless renderer has
  no group-key constructor case, so that element renders blank. The verified grouped
  fixture uses a data-field bound to the group field in the group header instead. This
  remains a renderer gap; it is not presented as a passing group-key render.
- Formula and label-link elements are preserved and refused on a crossing migration;
  migrating them is still required work for S2-03 and is not claimed here.
- The grouped evidence exercises one grouping level. Nested groups, conditional
  formatting and localized group captions were not added to this fixture.
- The two-crash AppKit path is a programmatic smoke test. The launch-time recovery prompt
  screenshots remain the Stage 2.1 evidence; the two-crash prompt was not re-walked by
  hand this pass.
- Windows and the Linux Secret Service/provider path remain unexecuted here.

## Windows handoff

- **Product commit:** `4841c4c4a503b0addc79547773aaec20fce5cddc`, plus this ledger and
  final test-cleanup commit.
- **Shared changes:** store-allocated checkpoint sequences with revision sidecars; a
  distinct seeded recovery session and `recoveredFrom` lineage; per-handle owner tokens;
  tombstone-before-removal discard; serve `sequence`/`recoveredFrom`; grouped-layout
  binding and level fixes; the verified Sales handoff script.
- **Fixture command (run in bash with python3 and a fresh destination):**
  ```sh
  rm -rf /tmp/mad-sales-handoff
  MAD_SALES_FIXTURE_DIR=/tmp/mad-sales-handoff \
    bash CLI/Tests/run-sales-first-report-tests.sh C:/dev/MAD/<path>/mad.exe
  ```
  The script must end with `MADQ 44 passed, 0 failed` when the destination is fresh.
  Expected rows in order: `1 Café 40.00`, `2 NULL 60.00`, `3 日本 1234.50`,
  `4 Zürich 0.00`; total `1334.50`. The independent copy uses
  `handoff-bindings.json` and runs refresh plus `mad run` from the copied directory.
- **Tests to rerun with a matching source-built engine:** `Windows/Engine/build.ps1`
  (especially `MADDocumentRecoveryStoreTests` — its Windows fixture still writes
  arbitrary bytes and must adopt the validated real MAD archive fixture used on Linux),
  `dotnet test Windows/App/Mad.Designer.Windows.Tests`,
  `dotnet test Windows/Client/Mad.Client.Tests`, the authoring and Sales scripts,
  `CLI/serve-protocol.py`, and the native live suite.
- **UI/protocol checks:** WPF state badge, recovery/conflict choices, Save As, the
  two-crash flow, independent bindings, and the new `sequence`/`recoveredFrom` fields;
  Credential Manager lifecycle with a synthetic profile; native live MySQL, PostgreSQL
  and SQL Server. Windows file-sharing behavior for discard/replacement is not proven by
  the shared tests.
- The CI Windows job's pinned v0.8.0 engine asset is protocol 1 and cannot answer the
  protocol-2 recovery/promotion contract; that is distinct from a branch-engine result.
  Do not treat the pinned-asset failures as branch evidence.

## Windows verification (Stage 2.3)

**Status:** native Windows verification, executed 2026-12-13 on the Windows 11
workstation from a clean worktree at `753f82fa7` (nine commits on the PR branch).
Engine `Windows/Engine/build/mad.exe` SHA-256 `9c16bdde288932f1a63736c90e5654b4a61f7fb69d36269a57863a1143b17d5f`;
`version --json` reports `sourceCommit=753f82fa7...`, `sourceDirty=false`,
engine 9.1 `r5433`, command contract 2, serve protocol 2, app 0.8.0.
Clang 20.1.8 with the pinned GNUstep recipe. The desktop session was
**disconnected** during the pass; UIA inspection worked, pointer/keyboard input
did not (see S2-06 below).

### Windows baseline and shared suites

| Check | Result | Command and observation |
|---|---|---|
| Native engine build | **PASS** | `pwsh -File Windows/Engine/build.ps1 -SkipToolchain`: `### BUILD OK — 133 executable(s), 0 failures`; 132 suites, **1,422 tests, 12 needs, 48 skips, 0 failures**; smoke `SMOKE RESULT: 0 failure(s)` |
| WPF tests | **PASS** | `dotnet test Windows/App/Mad.Designer.Windows.Tests`: **204 passed, 0 failed** |
| .NET client | **PASS** | `dotnet test Windows/Client/Mad.Client.Tests`: **25 passed, 0 failed** |
| CLI | **PASS** | `bash CLI/Tests/run-cli-tests.sh <mad.exe>`: **223 passed, 0 failed** |
| Authoring | **PASS** | `bash CLI/Tests/run-authoring-tests.sh <mad.exe>`: **121 passed, 0 failed** |
| Serve protocol 2 | **PASS** | `python3 -I CLI/serve-protocol.py`: **228 passed, 0 failed** |
| Contracts | **PASS** | `python3 -I CLI/Tests/contract-conformance.py <mad.exe>`: **63 contracts**; positive and negative conformance |
| Sales ordinary | **PASS** | `bash CLI/Tests/run-sales-first-report-tests.sh <mad.exe>`: **30 passed, 0 failed** |
| Sales handoff | **PASS** | Fresh `MAD_SALES_FIXTURE_DIR`: **44 passed, 0 failed**; four rows, NULL label, amounts `40.00`, `60.00`, `1234.50`, `0.00`, total **1334.50** |
| Live providers | **PASS** | `bash CLI/Tests/run-live-tests.sh <mad.exe>`: **31 passed, 0 failed, 0 skipped**; MySQL 300,024 employees, PostgreSQL 275 artists, SQL Server 295 products; PostgreSQL verify-full, untrusted CA and a trusted-but-wrong certificate identity refused |
| Credential Manager | **PASS** | Interactively: `windows-credential` provider; add, list, second-process check, link, endpoint-mismatch refusal, rotate/protected read, stale-rotation refusal with the prior secret intact, disable, enable, unlink, delete, `profiles:0` |

The 48 native skips are the recorded platform/benchmark gaps (`MADDataTableFastBenchmarkTests`
at its default scale and the suites that skip an unavailable optional service); the
12 needs are the platform gaps recorded in `Windows/README.md`. No Windows suite
failed and none was weakened.

### Windows subchecks

| Requirement | Status | Evidence |
|---|---|---|
| S2-01 baseline | **PASS** | Build, both .NET suites, CLI, authoring, serve, contracts and the smoke test above |
| S2-02 Sales first editable report | **PASS** | Ordinary and handoff runs above; exact rows, scale, NULL and total |
| S2-03 source repair | **PASS** (supported checks) | Authoring 121/121 includes the grouped rename and the formula/label-link refusals; formula/link migration itself remains **OPEN** |
| S2-04 composition | **PASS** (suite) | Authoring composition checks and the WPF composition acceptance tests in 204/204; no separate manual composition walkthrough was performed |
| S2-05 lifecycle | **PASS** | Windows store suite **17/17** (second crash, claims, corruption fallback, Windows sharing, Unicode/spaced paths); WPF recovery tests 9/9; serve 228/228; auto-save tests |
| S2-06 WPF | **PARTIAL** | 204/204 suite pass and the real-window recovery prompt below were verified. The Sales heading edit in a real window is **BLOCKED**: the user session was disconnected (`OpenInputDesktop` error 5) and injected pointer/keyboard input was ignored; UIA could inspect the heading and inspector but could not click them |
| S2-08 fidelity and trust | **PASS** | Live suite exact scale, NULL, ordering, transport and trust refusals; CLI/authoring checks |
| S2-09 cross-platform evidence | **BLOCKED overall** | Windows evidence is recorded here; Linux and macOS reruns are required for the shared changes listed under limits, and overall Stage 2 is not complete |

### Windows recovery and WPF observations

- **Real recovery prompt.** Three abandoned sessions were offered in a real
  `RecoveryWindow`, each row showing its name, local time and size (16.2 KB) and
  source path. The first two were marked Recover and the third Discard, then the
  dialog closed with Decide Later. Two recovered documents opened in two windows
  (`recovery-demo-2.mad` and `recovery-demo-3.mad`); a fresh listing then showed
  exactly those two **live working sessions**, with the discarded session and both
  adopted source sessions gone. No dirty report was replaced.
- **Adoption identity.** `recovery-adopt` now binds the engine's distinct working
  session immediately; the source is lineage only. A failed poll kept the adopted
  identity; a second crash offered exactly one recovery carrying the newer edit;
  discard acted on the working session, not the source; the saved source bytes
  were unchanged.
- **Automatic save.** The opt-in preference is off by default and localized in all
  six dictionaries. A named, writable, conflict-free document is saved; recovered
  and untitled work is left to the user; an external change pauses the preference
  while the recovery checkpoint keeps the dirty work.
- **Unicode and spaced paths.** A recovery root and source name containing `ü`,
  `日本` and spaces wrote a checkpoint, listed it, validated it by reopening the
  archive and discarded it. `mad write` produced and `mad inspect`/`validate`
  reopened an archive under the same directory.
- **Blocked Sales edit.** The app opened a fresh `Sales.mad` copy; the Designer
  exposed the heading (`Sales`) and the inspector controls, but the disconnected
  desktop accepted no click or key input, so the heading edit, save, close/reopen,
  refresh and pinned export were not performed. No file was substituted.

### Corrections made in this pass

1. **Adoption bound the source session.** The WPF facade discarded the
   `recovery-adopt` response and set the pre-adoption identity. It now parses and
   binds the new working session, keeps `recoveredFrom` as lineage, parses the
   durable `sequence`, and uses a recovery epoch so a stale poll or checkpoint
   cannot overwrite a newer session.
2. **A second recovery could replace the first.** The single prompt looped over
   sessions in one document view model. Each abandoned session now has its own
   Recover / Discard / Decide Later choice, and each recovered report opens in its
   own window; a Discard removes only the chosen session.
3. **A failed Windows discard could resurrect the session.** A recursive
   directory removal could delete the `.discard` marker before a checkpoint still
   held open, so the next listing offered the checkpoint again. Listing, adoption
   and discard now remove every other file first and the marker last, and report a
   partial removal. Pinned by the Windows open-file sharing case.
4. **A Unicode document path could not be written or reopened.** libarchive's
   narrow open converts through the ANSI code page on Windows. The archive writer
   now uses the wide open, extraction reads the archive bytes through Foundation,
   and backup/remove/restore use Foundation's Unicode-aware paths. Pinned by the
   recovery store's Unicode/spaced case and a `mad write` round trip.
5. **The trace hook did not compile on Windows.** Clang 20.1.8 crashes in IR
   generation for the `@try/@catch/@finally` shape (a minimal reproducer fails
   identically); the hook closes the file after the handler instead, with the
   build record updated.
6. **The serve promotion proof could not run on Windows.** Windows refuses to
   rename a SQLite file the server holds. The check now uses the engine's test
   trace to prove a promoted Save and Save As record no source open or secret
   acquisition, on every platform.
7. **The disposable PostgreSQL key was exposed as 0644.** The live script keeps
   `/certs` read-only and stages the key on private tmpfs (`umask 077`,
   `postgres:postgres`, `0600`) before the normal entrypoint; the wrong-identity
   and untrusted-CA cases still fail for the intended transport reason.
8. **The native credential lifecycle was under-tested.** The script now covers
   link, endpoint mismatch, rotation/protected read, stale rotation, disable,
   enable, unlink and delete against the synthetic profile.
9. **Two test runs could share a recovery root.** Each .NET suite now uses a
   unique per-run recovery directory and removes it on exit.

### Windows limits and required reruns

- The Sales heading edit, its save/close/reopen, Viewer refresh and the pinned
  no-source-read export in a real WPF window remain **BLOCKED** by the disconnected
  desktop. A user reconnect to the interactive session is required; the
  instructions and the prepared copy are recorded in the final report.
- The shared changes need macOS and Linux reruns: the recovery store's ordered
  removal, the archive manager's Unicode paths, the CLI trace-hook rewrite, the
  serve promotion trace proof, the credential script extension and the PostgreSQL
  staging. The Linux CI/DCO/docs checks are the required gates on push.
- The Windows CI job still downloads the pinned v0.8.0 engine asset, which is
  protocol 1 and cannot answer this branch's protocol-2 recovery/promotion
  contract. A failure there is an asset mismatch, not a branch result. The pin
  was not changed.
- No overall Stage 2 completion is claimed; the Linux Secret Service/provider
  pass and the macOS-owned gaps remain open.

## Windows corrective acceptance (Stage 2.3.1)

**Status:** native Windows corrective pass executed 2026-12-13 on the Windows 11
workstation, starting from verified head `badf5b038631cdafa3373b907c26802d8af5bce1`
and committing `4f184c9b1` and `75cd085a2`. Clean product build at `75cd085a2ccf6c0fb827c761853e1ed1644b7774`;
`mad.exe` SHA-256 `c2405ec1ae16f019199bf9830db0817c29451ef374918ebd081f538908a1ed16`; `sourceDirty: false`.

### Changes

1. **Unicode archive paths, read and write.** Extraction creates its root through
   Foundation, enters it with `_wchdir`, writes relative member paths, and restores
   the previous directory. Document writing reads member metadata and bytes through
   Foundation instead of narrow `stat`/`open`, which was the actual failure behind a
   WPF save to `...\Unicode ü 日本\...` ("Could not write ..."). The archive manager
   also restores the directory it changes.
2. **One cache namespace per Windows file.** `MADDocumentStore` normalizes `/` to `\`
   and lowercases the document path on Windows, so a refresh through one spelling
   and a read through another share a publication.
3. **Recovery cadence and visibility.** Five seconds without an edit, or at most
   sixty seconds while edits continue; a revision already checkpointed is skipped.
   Recovery stays on independently of automatic saving.
4. **Automatic saving.** Localized Off/On/Paused badge, reason tooltip and Resume.
   It runs on the same checkpoint signal as the AppKit document (five seconds idle,
   or sixty seconds of continuous edits), so it does not write every five seconds
   while the user is still typing. It pauses without retrying on an external
   modification, a missing/read-only destination, or a write failure, and pauses
   with an explanation for a recovered or untitled document. A failed discard keeps
   the window open.
5. **Generation identity.** `refresh` and `node-result` return the result's
   generation; `node-result` returns `publishedAt` only when the receipt names that
   node's generation. `export` accepts the reviewed `generation`: an in-memory
   result is exported unchanged after another session publishes; a retained result
   is verified against the receipt before installation; a token for another node or
   one that cannot be verified fails with no data. The Viewer displays and exports
   the selected node's generation and publication time.
6. **Paper renders are clean.** `set-paper-size` assigns only on a real change, and
   selecting US Letter for a stored 0 (unset, rendered as Letter) is not a change.
   A Viewer refresh of a saved paper-0 report no longer shows `Modified · Out of
   date`.
7. **Recovery dialog close action** reads "Open selected report" when rows are
   marked Recover (otherwise "Decide Later"), so closing does not appear to discard
   the choice.
8. **Opening another report** now asks to save or discard unsaved work before the
   current document is replaced (File ▸ Open, Recent, New Document, New
   Composition). Cancel, a failed save, or a failed discard leaves the current
   document open.

### Evidence

- Clean native build: `### BUILD OK — 133 executable(s), 0 failures`; 132 suites, **1,424 tests, 12 needs, 91 skips, 0 failures**; smoke 0 failures.
- Affected native suites on the final engine: `MADArchiveManagerTests` 8/8
  (including the Unicode write/read round trip), `MADHeadlessDocumentTests` 7/7
  with 6 fixture needs, `MADDocumentRecoveryStoreTests` 17/17.
- WPF suite: 211 passed, 0 failed, including a run with a Unicode `TEMP`/`TMP`
  root; .NET client suite 25 passed.
- `CLI/serve-protocol.py`: 240 passed, 0 failed, including paper idempotence,
  competing publications, pinned export, and an unavailable pin refused with no
  data.
- Interactive WPF:
  - Sales heading edited, saved, closed and reopened; Refresh published generation
    `0F55F521-D16C-EF0F-5EBE-F91A9CAFDE16` at `2026-12-13T23:22:49Z`, 4 rows/1 page.
  - A competing session published `21FB5965-1A45-D606-6C74-A566946376FA` with a
    changed amount; the source database was then made unreadable. The first window
    exported its reviewed CSV (4 rows, columns amount/id/label, NULL label for row 2,
    40/60/1234.50/0 = 1334.50) and HTML (heading, id/label/amount, one 612×792 pt
    page) without another source read.
  - Automatic saving: default Off; menu On; an unsaved edit was written after the
    checkpoint cadence began; an external document replacement plus a later edit
    showed `Autosave paused`, Resume, and the "changed on disk" reason while the
    external bytes stayed intact; Resume after restoring wrote the edit; close/reopen
    persisted it. Screenshot captured. A post-cadence retest saved an edit within
    ten seconds.
  - Two crashes: checkpoint after `Crash One`, recover, second edit `Crash Two`,
    checkpoint-2, second termination, recover; the newest edit survived.
  - Two abandoned sessions recovered together opened two independent windows, each
    with its own heading, then both were discarded.
  - Unicode lifecycle with `ü 日本` in the document, SQLite source, recovery root,
    extraction temp root and export path: open, edit, explicit save, reopen,
    checkpoint into the Unicode recovery store, refresh, CSV export, clean close.
  - Composition: an unsaved root heading survived switching to the leaf and back,
    then saved and reopened.
  - Accessibility: 19 interactive controls all carried names; a 14-step Tab tour
    moved through menus, workspace items, design controls and scrollbars; 100% DPI,
    window resized to 1024×700 with every button inside the window. Display scaling
    above 100% and manual Save As were not changed/exercised interactively (Save As
    is covered by `SaveAs_WritesCopy_AndUpdatesFilePath`; export save dialogs were
    exercised with Unicode paths).

### Limits

- Paths whose full recovery filename exceeds the Windows 260-character `MAX_PATH`
  are not supported. A deliberately deep Unicode `TEMP`
  (`...\stage231\interactive\Unicode ü 日本\Temp Root ü 日本`) pushed
  `checkpoint-1.revision.tmp-<uuid>` over the limit and the checkpoint failed with
  "The checkpoint revision could not be recorded." A shorter Unicode temp root
  passes the whole suite. A `\\?\` long-path prefix (or a shorter session-sidecar
  name) is the follow-up.
- Display scaling above 100% was not changed (machine-wide setting); only 100% DPI
  and window resizing were exercised.
- The Windows CI job still downloads the pinned v0.8.0 protocol-1 engine asset, so
  its advisory failure is an asset mismatch against this branch's protocol-2
  contract; the pin was not changed.
- macOS/Linux must rerun the shared serve and archive suites (Linux CI is the gate;
  macOS is advisory).

## Windows final correctness and hardening (Stage 2.3.2)

**Status:** native Windows corrective pass executed 2026-12-14, starting from
`f7a878eb445504f624d6fcec353c666bd929c8f4` and committing `b7dc2eb03`,
`666098486`, `1b299bd8b`, `6432f031f` and `1f6dcbed1`. Clean product build at
`1f6dcbed10ea009e43fd3f7dfa3b83d70dc5f93a`; `mad.exe` SHA-256
`c98915e117528a1469395b0b6cf03c612a194301128cadd293d0319742ac0169`;
`sourceDirty: false`.

### Corrections

1. **Extraction no longer changes the process working directory.** Windows now
   writes members through Foundation at validated absolute Unicode destinations;
   no `_wgetcwd`/`_wchdir` and no directory change in `MADArchiveManager`.
   Components that escape the root, traverse a symlink, or use drive/UNC forms
   are refused; hard links and unknown member types fail explicitly; a failure
   removes only what that extraction created. Relative and absolute source and
   destination paths work. Tests cover Unicode creation/extraction, relative
   paths, truncated-archive failure with a preserved sentinel, unchanged CWD,
   concurrent extractions with continuous relative file activity, and the
   existing round trips.  The first Linux CI run after the CWD change showed
   `archive_write_disk` resolving its relative member names against the process
   directory; extraction now uses the same absolute Foundation member writer on
   every platform.  A local Linux image run then passed **133/133 ctest suites**,
   including the composed round trips and the failed-composition preservation
   case.
2. **Strict reviewed-generation export.** A supplied generation must be a
   non-empty string; null/numbers/booleans/arrays/objects and blank strings are
   refused before path handling. The token is matched to the requested query
   before any install; an in-memory result is exported as reviewed, a retained
   result is receipt-verified and installed only after the query identity
   matches. Wrong-node, unavailable or changed tokens return no data and leave
   reviewed results/publications untouched. Every file format is staged beside
   the destination and published only on success, preserving an existing file
   on failure. Serve tests compare CSV bytes, cover inline and file forms,
   malformed values, wrong-node, competing changed data, fresh receipt-backed
   export and a composed leaf.
3. **Viewer/export identity.** Render and export capture the document handle,
   query, render epoch, generation, paper and format before awaiting; every
   post-await path re-checks the identity. Stale renders cannot repaint a newly
   selected node; stale exports are cancelled explicitly without touching the
   target. A reviewed generation never takes the refresh-first path. All text
   formats stage and replace; only successful exports replace the destination.
   Document refreshes abort their tail after a document switch; replacement is
   blocked while a refresh/export owns the view model. Save As updates both
   `FilePath` and `FileName`, so the title and subsequent saves follow the copy.
   Tests use delayed delegates/hooks, a real-engine stale read, a preserved
   non-PDF target, reviewed-no-preview no-refresh, and Save As identity.
4. **Deep recovery roots.** The revision sidecar's full-UUID atomic temp was the
   longest generated name and could exceed MAX_PATH. A short unique temp keeps
   the durable sequence writable under deep Unicode roots, with checked wide
   conversions. A deep-root test writes two checkpoints and sidecars, advances a
   repeated checkpoint, seeds an abandoned session and cleans up. Interactive
   WPF then performed two crashes/recoveries and a Save As under a 158-character
   Unicode recovery root.
5. **Skips reconciled.** Stage 2.3's 48 = 43 `MADMySQLLiveTests` (no live
   container) + 5 `MADDataTableFastBenchmarkTests` (requires `MAD_BENCH_ROWS`).
   Stage 2.3.1's 91 added 29 TDS + 14 PostgreSQL live tests when those
   containers were stopped; no test or expectation changed. With all three
   containers and the documented environment, those suites pass 44/44, 29/29
   and 14/14, restoring the 43 missing executions. The only expected remaining
   skips are the five optional benchmark tests; the clean build reports exactly those five, with 0 failures.
6. **Sales order contract.** `amount,id,label` is the compiled column-alias
   order of the data result/cache/CSV/JSON, while `id,label,amount` is the
   layout element order of the rendered report. The existing
   `run-sales-first-report-tests.sh` asserts both; the CLI reference now states
   the distinction; a future explicit MADQL projection is the place to change a
   saved leaf's public order, not an export-only reorder.
7. **Interactive Save As.** Edited and recovered reports were saved to Unicode
   destinations; the copies reopened, the originals' hashes stayed unchanged,
   subsequent Ctrl+S wrote the copy, the window title followed the new name,
   external replacement of the copy refused the save and preserved the external
   bytes, and the recovery store was empty after close. See the interactive section below.

### Commands

- Clean engine: `pwsh -File Windows/Engine/build.ps1 -SkipToolchain` with the
  MySQL/TDS/PostgreSQL environment from `docs/project/build/DEVELOPER.md`.
- WPF: `dotnet test Windows/App/Mad.Designer.Windows.Tests`.
- Client: `dotnet test Windows/Client/Mad.Client.Tests`.
- Serve: `MAD_BIN=<mad.exe> python -I CLI/serve-protocol.py`.
- Live suites: the three `*LiveTests.exe` binaries with the same environment.

### Evidence

- Clean native build: `### BUILD OK — 133 executable(s), 0 failures`; 132 suites, **1,427 tests, 12 needs, 5 skips, 0 failures**; smoke 0 failures. `mad.exe` SHA-256
  `c98915e117528a1469395b0b6cf03c612a194301128cadd293d0319742ac0169`, engine
  9.1 r5444, `sourceDirty:false`.
- Live suites on the clean build: MySQL 44/44, TDS 29/29, PostgreSQL 14/14.
- WPF suite: 215 passed, 0 failed; client suite: 25 passed, 0 failed; serve protocol: 279 passed, 0 failed.
- Affected native suites: archive 10/10 (55 checks), recovery 18/18 (170 checks), headless
  7/7 with 6 fixture needs.
- Interactive evidence under
  `%TEMP%\mad-s23-evidence\stage232\interactive\` (screenshots/logs) and the
  Stage 2.3.1 evidence for the earlier walkthroughs.

### Limits

- The shortened temp makes the deep-root failure path work; a recovery root
  whose longest durable path still exceeds 260 characters remains unsupported
  without a `\\?\` long-path prefix (Foundation reads and Win32 calls would both
  need it). The tested root is documented above.
- Display scaling above 100% was not changed (machine-wide setting); the
  earlier 100% DPI and 1024×700 resize evidence stands as an unverified visual
  check at higher scaling.
- The Windows CI job still downloads the pinned protocol-1 engine asset, so its
  advisory failure is an asset mismatch, not a branch defect; the pin was not
  changed.

### Interactive acceptance details

- Existing report: a heading edit was saved with Save As to
  `...\Exports ü 日本\Save As ü 日本.mad`; the copy reopened with the edit, the
  original hash stayed `a0a3533e…`, a later Ctrl+S changed only the copy, and an
  external replacement of the copy made Ctrl+S fail with “The document changed
  on disk…” while leaving the external bytes intact. Closing discarded the
  working session and left the recovery store empty.
- Recovered report: an abandoned checkpoint was recovered, its title and
  content verified, and Save As created `Second Copy ü 日本.mad`. The window
  title changed to the copy, the source hash stayed unchanged, a subsequent
  Ctrl+S wrote the copy, and the recovery store was empty after close.
- Deep recovery: with a 158-character Unicode recovery root (the shape that
  previously failed at the revision temp), a first checkpoint, real
  termination, recovery of `Deep Crash One`, a second checkpoint, a second
  termination, and recovery of `Deep Crash Two` all succeeded. Save As produced
  `Deep Copy ü 日本.mad`, the window identity followed it, and the deep recovery
  root was empty after close.
- Display scaling above 100% was not changed; 100% DPI and the earlier
  1024×700 resize are the retained visual checks.

## Linux follow-up

- The shared headless build is green at the product revision: 133/133 ctest and 49/49
  runtime verify. Recovery is 15/15.
- Secret Service acceptance was not rerun in this pass. The runtime image still reports
  `libsecret` with `no_session_bus` when no bus is present; the provider failure modes,
  minimal build and desktop runtime evidence remain owned by the Linux pass.

## Cleanup and limits

- Test database containers were not started by this pass; the Docker builds exited and
  their containers were removed. The isolated Sales handoff directories were temporary;
  `Mac/build/smoke-evidence/` and this ledger are the durable evidence.
- No Windows host was contacted, no WPF code was edited, and the Windows engine pin was
  not changed. No merge, tag or release was performed.
- Overall acceptance is **not** claimed. The macOS and Linux headless work is ready for
  Windows verification; S2-03 formula/link migration and the Windows and provider gates
  remain open.
