# CLI Stage 2.2 acceptance ledger — second-crash recovery, exclusive ownership and verified handoff

**Status:** working record for `feat/cli-stage2-authoring` and PR #111. Internal; not
published. This ledger supersedes the Stage 2.1 table for the checks it covers. A gate
is PASS only for a subcheck actually executed on the named environment. An unexecuted
required subcheck is BLOCKED, never inherited as a pass; a refusal that was proved is
PASS even when the unsupported transformation itself remains open.

> **Status update (2026-12-14):** PR #111 merged to master as `c24a3114e`; the
> narrow Stage 2 authoring profile is implemented on master while the public
> stable release remains 0.8.0. This ledger is preserved as the Stage 2
> acceptance evidence. Later sections supersede earlier outcome tables where
> they cover the same checks (for example, the Linux provider pass marked open
> in the Stage 2.2 outcome table is executed in the Stage 2.4C/2.5 section, and
> the latest limits are in §8.4). The pinned protocol-1 Windows CI statements
> below are historical evidence, not current instructions: Windows CI and its
> engine asset pin were repaired by the 2026-12-14 maintenance update (see
> `.github/workflows/windows.yml` and `docs/project/build/DEVELOPER.md`
> §"The Windows engine asset").

> **CI maintenance update (2026-12-14):** Windows CI was restored with the CI-only
> protocol-2 engine asset `ci-windows-engine-c24a3114`, built from clean commit
> `c24a3114e08192dd17fe9800e45f9c5584ab4607` (engine 9.1 r5487). The new workflow
> compatibility gate rejects the old protocol-1 v0.8.0 asset early with an
> actionable diagnostic; the published package passed isolated `Mad.Client.Tests`
> 25/25 and `Mad.Designer.Windows.Tests` 224/224. That is packaged-client
> verification, not a rerun of the native source acceptance below.

> **CI maintenance update (2026-12-18):** The Windows CI engine pin moved to the
> CI-only prerelease `ci-windows-engine-f645c14d`, built from clean PR #123
> product revision `f645c14d98cd3ec90c9e1bba4ec3facd26c65e9b` (engine 9.1 r5695,
> serve protocol 2; SHA-256
> `8b3db723f38276786260230e850aca7dc5c7be0ce8c6cf05e1cefd691166aa7f`), because
> the 2026-12-14 asset predated the Stage 3E.2C serve layout contract and failed
> the three new element-definition integrity tests. Isolated verification
> against the downloaded asset passed `Mad.Client.Tests` 25/25 and
> `Mad.Designer.Windows.Tests` 228/228 including those three tests. The
> 2026-12-14 note above remains historical evidence.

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

## Stage 2.4A / 2.4B — baseline, archive integrity and refresh/export protection (2026-12-14)

**Status:** working record, internal.  Starting head `ffe9bd0fafed1c780bea9f97e0b31b5860770450`
(Windows product revision `1f6dcbed10ea009e43fd3f7dfa3b83d70dc5f93a`).  Stage 2.4A baseline
measurements and the 2.4B corrections landed during this pass; overall Stage 2 remains
**open** for Windows native verification, the Linux provider pass and the deferred
original-iOS parity work.

### 1. Original iOS provenance and baseline (2.4A)

The baseline reference is the last hand-written App Store release, **`v9.0RC1`**, not the
`v8.0` tag:

| Item | Evidence |
|---|---|
| Tag and commit | Annotated tag `4690a0b91b5cc977b72624577fd7038216cce49f` → `8b91a1dfd1d4499d359ed08676c1d0e760817037` (2025-10-05), tag message "This version is published to the App Store."; master-lineage tree-equivalent commit `d3ed6d7a509f5c1765866da8fdc7232340720989` |
| Metadata | `Reports/MADStack/MADDesigner/Assets/MADMeta.plist`: version 9.0, build 4433, `MADRevision` 4230, build date 2025-10-05T16:26:07Z; `MADGitDescribe v9.0-dirty` |
| Archived build | `~/Library/Developer/Xcode/Archives/2025-10-05/MAD Designer 10-5-25, 2.10 PM.xcarchive` (filename contains a narrow no-break space); arm64 thin, Xcode 16.4/iOS 18.5 SDK, min iOS 13.0, distribution-signed, uploaded 2025-10-05T18:19:47Z; executable 4,985,472 bytes, UUID `12CEC862-1FDC-3787-9C6E-9F36406277B7` |
| Why not `v8.0` | Annotated tag `v8.0` → `9d4bc8b454cb12e3103ddbbcde345ccc2806d9f1` (2015-07-21) still carries plist version 7.0.564; the actual 8.0 line is untagged, ending `286b0997e9` (2020-07-21, 8.0.2063, Core Data). The lingering `v8.0-…` git-describe in the 9.0 metadata is what pointed at "version 8". |
| Architecture | Hand-written UIKit/Core Data (`MADocument : UIManagedDocument`, `MAD.xcdatamodeld` versions 1–3, bzip2 tar `.mad`, MySQL/SQL Server only, no portable store, postgres, CLI, compositions or Windows/Linux). Current HEAD is `MADocument : UIDocument` with the portable SQLite store (revision 2) and composition (container 1.1), keeping only the legacy conversion path in the app target. |
| Closest runnable ancestor | `67007f717` (2026-09-28, parent `bd656e756`) retains the Core Data architecture while already raising deployment to 15.0 and removing iCloud/IAP debug entitlements; still needs workspace/library/test-target/build-only adaptations to build under current Xcode. |
| Build constraints | `v9.0RC1` clean tree has absolute workspace paths (`/Users/michael/Desktop/Reports/...`), deployment 13.0 below Xcode 27.2's floor, missing old prebuilt static libraries, stale `MacOSX15.4.sdk` `.tbd` references and a broken unit-test target; `v8.0`/8.0.2063 predate modern toolchains and SDK/arch. |
| Physical device / simulators | Physical **iPhone 14 Plus** UDID `00008110-000C34A1216A201E`, iOS 26.7.3 (`23H131`), connected, paired, Developer Mode enabled, with local development profiles for `com.everydayapps.mad.designer.local` (expire 2026-12-19). The archived 9.0 build is distribution-signed with an expired profile, no `ProvisionedDevices` and `get-task-allow=false`, so it cannot be installed as-is. Simulator iPhone 17 UDID `D84E064A-5EF8-4880-B97C-A5DD5BA8F49A` (iOS 26.0) is booted. |
| Original-vs-current iOS comparison | **OPEN — not measured.** No identical benchmark driver can be built into the archived 9.0 binary, and the historical source cannot be rebuilt without the old third-party archives and build-only adaptations. Per the plan this evidence stays open rather than substituting a simulator or current build for the original. Current iOS simulator/unit suites were run; simulator numbers are recorded separately and never claim physical-device parity. |

### 2. Repeatable benchmark workload and measurements

The benchmark harness lives in `scripts/bench/` (`generate_fixtures.py`, `run_bench.py`,
`README.md`); raw fixtures/samples remain outside git under `/tmp/mad-bench`. Fixture
identities are pinned in `/tmp/mad-bench/fixtures/fixture_manifest.json`:

| Workload | Rows / content | Compressed or fixture size | Expansion / notes |
|---|---|---|---|
| Sales | 4 rows, 1 NULL label, total 1334.50 | small Sales report, 4-row oracle | `amount,id,label` compiled order vs `id,label,amount` layout order |
| Grouped | 10,000 rows, 7 regions (1,428–1,429 rows each), total 25,008,750.00 | grouped report | group header/footer totals per region |
| Detail | 50,000 rows, 50,000 unique descriptions, total 250,003,462.00 | detail report | large detail-heavy report |
| Composition | 4 node caches: accounts 500, payments 3000, invoices 3000, billing/root 4000 rows | composed document | totals `10000250.00` / `1499000.00`; multi-cache composition |
| Archive | 120 rows, 40 embedded 256×256 PNGs in store | 8,048,136-byte `.mad`, 8,775,680-byte expanded tar, 8,773,632-byte SQLite store | large definition/archive memory workload |

All five workloads cover cold refresh, warm refresh, cached summary/result reads and
CSV/JSON/HTML/PDF exports (plus composition node reads).  Each timed sample uses a fresh
work copy and `CFFIXED_USER_HOME`; outputs are independently validated before accepted.
Paired runs alternate ABBA order with one warm-up per cell and binary, release binaries,
default repeats (sales 5, grouped/composition/archive 4, detail 3).

#### Pair A — incoming head `ffe9bd0f` vs pre-2.3.2 `f7a878eb`

Environment: Apple M4 arm64, macOS 26.7.3; Release `-O2` binaries built from the same driver;
alternating ABBA order, one warm-up per cell and binary, default repeats (Sales 5,
Grouped/Composition/Archive 4, Detail 3).  `head` binary `/tmp/mad-rel-head/mad` SHA-256
`fff919f8f9bfd7b19d0bc52ad46e1486aaa572b0fa53449ae1babb3d4c7a2ae2` (`sourceCommit`
`ffe9bd0fafed1c780bea9f97e0b31b5860770450`, `sourceDirty:false`, engine r5445);
`pre232` binary `/tmp/mad-rel-pre232/mad` SHA-256
`c06d28a24266166fe3ae8999bf259faf09d3177b3dfe2725dbe11876898da705` (built from
`f7a878eb445504f624d6fcec353c666bd929c8f4`, same embedded source metadata because builds
stamp the checkout HEAD).  Fixture manifest SHA-256
`1072548ea79470aa47dbd1dc22a853c4d8bba214c8609a6a4f7047d8ca4d9e57`; raw samples and
summary remain outside git at `/tmp/mad-bench/results/samples.jsonl` (SHA-256
`1f561f0cb1d298e8716f10886e5972fdf73f3740b97800d5402185398226d716`) and
`/tmp/mad-bench/results/summary.json` (SHA-256
`0288e3152b6a2b27635dbfadea14048d48f6bfea268f28b2cea7497a1472cbb9`).  All 520 output
validations passed; 0 failures, 0 skipped, 0 determinism failures, 0 cross-binary
differences.  The only material difference is the whole-archive read in `archive
inspect`/`validate` (+7.5/+7.6 MiB peak RSS on head, matching the ~8.77 MB expanded
payload); all other cells are within measured variation.

| Workload | Operation | head median ms (spread) | pre232 median ms (spread) | pre232/head | head peak MB | pre232 peak MB | Outputs |
|---|---|---|---|---|---|---|---|
| sales | refresh_cold | 78.9 (76.2–80.9, MAD 0.2) | 79.1 (76.3–80.5, MAD 1.4) | 1.00 | 23.8 | 23.8 | match ok |
| sales | refresh_warm | 79.8 (78.3–81.5, MAD 1.4) | 79.4 (77.9–84.8, MAD 1.5) | 0.99 | 23.8 | 23.9 | match ok |
| sales | result_summary | 24.0 (22.8–24.8, MAD 0.7) | 22.0 (21.6–22.6, MAD 0.4) | 0.92 | 22.7 | 22.8 | match ok |
| sales | result_json | 22.4 (22.2–23.8, MAD 0.2) | 22.2 (21.9–25.1, MAD 0.1) | 0.99 | 22.8 | 22.8 | match ok |
| sales | result_csv | 22.5 (22.3–22.7, MAD 0.1) | 22.0 (21.4–25.2, MAD 0.7) | 0.98 | 22.8 | 22.8 | match ok |
| sales | export_csv | 25.2 (22.0–43.2, MAD 2.9) | 22.5 (21.9–25.9, MAD 0.6) | 0.89 | 22.8 | 22.8 | match ok |
| sales | export_json | 22.9 (22.2–23.6, MAD 0.6) | 22.6 (21.6–23.1, MAD 0.5) | 0.99 | 22.8 | 22.8 | match ok |
| sales | export_html | 26.2 (25.7–28.5, MAD 0.5) | 25.8 (25.5–28.4, MAD 0.3) | 0.99 | 24.0 | 23.9 | match ok |
| sales | export_pdf | 49.2 (47.7–58.2, MAD 1.2) | 47.1 (46.6–56.3, MAD 0.6) | 0.96 | 34.4 | 34.3 | match ok |
| grouped | refresh_cold | 776.6 (763.7–787.2, MAD 5.6) | 773.6 (757.8–833.0, MAD 9.1) | 1.00 | 27.2 | 27.4 | match ok |
| grouped | refresh_warm | 724.7 (711.3–775.4, MAD 9.0) | 711.6 (700.3–773.6, MAD 7.3) | 0.98 | 27.2 | 27.3 | match ok |
| grouped | result_summary | 40.3 (39.4–42.0, MAD 0.6) | 39.8 (39.1–40.5, MAD 0.4) | 0.99 | 24.5 | 24.4 | match ok |
| grouped | result_json | 55.9 (55.5–56.7, MAD 0.3) | 55.9 (55.3–58.1, MAD 0.6) | 1.00 | 25.3 | 25.3 | match ok |
| grouped | result_csv | 58.7 (58.5–60.9, MAD 0.1) | 58.2 (57.5–59.9, MAD 0.3) | 0.99 | 25.8 | 25.8 | match ok |
| grouped | export_csv | 59.1 (58.6–62.2, MAD 0.4) | 59.5 (58.8–63.7, MAD 0.6) | 1.01 | 24.1 | 24.1 | match ok |
| grouped | export_json | 91.7 (90.2–95.4, MAD 0.8) | 91.3 (89.2–96.0, MAD 1.5) | 1.00 | 26.5 | 26.5 | match ok |
| grouped | export_html | 1049.3 (1037.3–1059.2, MAD 7.4) | 1063.2 (1059.0–1071.7, MAD 4.0) | 1.01 | 52.0 | 52.1 | match ok |
| grouped | export_pdf | 1339.4 (1331.5–1348.2, MAD 4.3) | 1355.3 (1341.5–1370.3, MAD 13.2) | 1.01 | 34.6 | 34.5 | match ok |
| detail | refresh_cold | 5264.7 (5227.3–5294.9, MAD 30.1) | 5327.9 (5263.1–5337.9, MAD 10.0) | 1.01 | 39.6 | 39.7 | match ok |
| detail | refresh_warm | 5309.3 (5228.9–5321.5, MAD 12.2) | 5304.4 (5273.6–5319.4, MAD 15.0) | 1.00 | 43.4 | 43.5 | match ok |
| detail | result_summary | 115.7 (115.6–116.9, MAD 0.1) | 116.4 (115.7–117.4, MAD 0.7) | 1.01 | 37.4 | 37.3 | match ok |
| detail | result_json | 221.4 (217.6–221.6, MAD 0.2) | 223.9 (218.9–230.0, MAD 4.9) | 1.01 | 48.9 | 48.8 | match ok |
| detail | result_csv | 261.3 (255.7–265.5, MAD 4.2) | 250.6 (250.4–268.3, MAD 0.2) | 0.96 | 60.3 | 60.2 | match ok |
| detail | export_csv | 406.6 (406.1–407.8, MAD 0.6) | 402.4 (395.3–402.9, MAD 0.5) | 0.99 | 42.7 | 42.6 | match ok |
| detail | export_json | 558.5 (550.5–559.4, MAD 0.8) | 558.6 (549.6–564.8, MAD 6.2) | 1.00 | 73.2 | 73.2 | match ok |
| detail | export_html | 5225.6 (5211.5–5247.3, MAD 14.2) | 5274.1 (5251.0–5360.6, MAD 23.1) | 1.01 | 255.6 | 255.6 | match ok |
| detail | export_pdf | 8741.0 (8727.4–8754.4, MAD 13.4) | 8787.2 (8775.5–8816.7, MAD 11.7) | 1.01 | 53.2 | 53.2 | match ok |
| composition | refresh_cold | 723.6 (709.9–729.2, MAD 5.5) | 714.7 (713.9–717.1, MAD 0.7) | 0.99 | 31.2 | 31.2 | match ok |
| composition | refresh_warm | 707.7 (694.2–715.2, MAD 4.0) | 703.6 (684.4–715.4, MAD 10.4) | 0.99 | 31.4 | 31.3 | match ok |
| composition | result_summary | 36.7 (35.4–40.3, MAD 0.7) | 35.5 (35.0–40.6, MAD 0.4) | 0.97 | 24.1 | 24.1 | match ok |
| composition | result_json | 56.6 (51.1–65.0, MAD 5.3) | 50.4 (49.9–51.0, MAD 0.2) | 0.89 | 25.0 | 24.9 | match ok |
| composition | result_csv | 54.8 (54.4–55.2, MAD 0.2) | 54.5 (53.8–64.4, MAD 0.4) | 0.99 | 25.9 | 25.9 | match ok |
| composition | node_result_accounts | 24.6 (24.4–40.9, MAD 0.1) | 24.3 (23.7–24.9, MAD 0.3) | 0.99 | 23.3 | 23.4 | match ok |
| composition | node_result_payments | 33.1 (32.6–33.4, MAD 0.2) | 32.7 (32.5–34.3, MAD 0.2) | 0.99 | 24.0 | 24.0 | match ok |
| composition | node_result_invoices | 34.7 (34.6–35.7, MAD 0.1) | 34.3 (34.0–34.6, MAD 0.2) | 0.99 | 24.0 | 24.0 | match ok |
| composition | node_result_billing | 47.9 (46.4–52.1, MAD 1.5) | 46.7 (45.7–47.2, MAD 0.3) | 0.97 | 24.4 | 24.5 | match ok |
| composition | node_result_root | 51.1 (50.8–51.2, MAD 0.1) | 50.8 (50.0–51.5, MAD 0.7) | 1.00 | 25.0 | 24.9 | match ok |
| composition | export_csv | 55.5 (55.2–55.9, MAD 0.1) | 54.7 (54.4–55.5, MAD 0.2) | 0.99 | 24.4 | 24.5 | match ok |
| composition | export_json | 82.4 (81.4–83.2, MAD 0.6) | 84.2 (82.1–86.3, MAD 1.8) | 1.02 | 25.7 | 25.8 | match ok |
| composition | export_html | 68.2 (65.9–71.3, MAD 1.9) | 66.0 (65.4–66.4, MAD 0.2) | 0.97 | 30.2 | 30.4 | match ok |
| composition | export_pdf | 68.5 (66.5–82.4, MAD 1.6) | 68.9 (66.9–72.2, MAD 1.5) | 1.01 | 31.1 | 31.2 | match ok |
| archive | refresh_cold | 393.2 (392.6–399.1, MAD 0.3) | 391.7 (390.3–396.4, MAD 1.0) | 1.00 | 66.2 | 66.3 | match ok |
| archive | refresh_warm | 395.2 (394.2–411.9, MAD 0.7) | 396.0 (389.0–405.5, MAD 6.2) | 1.00 | 66.2 | 66.3 | match ok |
| archive | inspect | 522.9 (521.9–530.2, MAD 0.8) | 522.2 (518.2–536.6, MAD 3.5) | 1.00 | 57.4 | 49.9 | match ok |
| archive | validate | 277.7 (272.9–279.2, MAD 1.0) | 276.3 (270.5–280.3, MAD 2.0) | 1.00 | 47.8 | 40.2 | match ok |
| archive | result_summary | 300.1 (290.9–303.0, MAD 2.9) | 291.3 (287.6–291.5, MAD 0.1) | 0.97 | 49.8 | 49.9 | match ok |
| archive | result_json | 293.5 (291.4–295.6, MAD 2.0) | 289.5 (287.4–299.5, MAD 1.7) | 0.99 | 49.9 | 50.0 | match ok |
| archive | result_csv | 292.4 (291.1–296.3, MAD 0.9) | 292.0 (288.0–295.0, MAD 2.7) | 1.00 | 49.8 | 50.0 | match ok |
| archive | export_csv | 296.0 (290.0–300.5, MAD 3.6) | 302.1 (300.3–309.6, MAD 1.2) | 1.02 | 49.8 | 49.9 | match ok |
| archive | export_json | 298.5 (290.7–313.3, MAD 5.6) | 298.9 (290.4–313.8, MAD 4.6) | 1.00 | 49.9 | 49.9 | match ok |
| archive | export_html | 315.9 (309.7–321.4, MAD 3.1) | 309.3 (307.9–314.4, MAD 1.2) | 0.98 | 53.2 | 53.3 | match ok |
| archive | export_pdf | 468.8 (465.7–474.3, MAD 1.6) | 473.9 (465.9–479.2, MAD 2.9) | 1.01 | 83.9 | 84.0 | match ok |

Validation failures: 0; determinism failures: 0; cross-binary differences: 0; skipped: 0

#### Pair B — incoming head `ffe9bd0f` vs corrected product (this pass)

Environment and driver as Pair A (Apple M4 arm64, macOS 26.7.3, Release `-O2`,
alternating ABBA, warm-up 1, default repeats, same fixture manifest SHA-256
`1072548ea79470aa47dbd1dc22a853c4d8bba214c8609a6a4f7047d8ca4d9e57`).  `head` is the
same `/tmp/mad-rel-head/mad` binary (SHA-256
`fff919f8f9bfd7b19d0bc52ad46e1486aaa572b0fa53449ae1babb3d4c7a2ae2`); `corrected` is
`/tmp/mad-rel-corrected/mad` SHA-256
`fea0ff55b9905f96a429ee6fa68e0d077e3d77c1c2c36bfdbf0f1909ec614655` (`sourceCommit`
`f9b023cacc9b61408bc3e8cbc5275773c7dea9a9`, `sourceDirty:false`, engine r5449).  Raw
samples and summary remain outside git at `/tmp/mad-bench/results-corrected/samples.jsonl`
(SHA-256 `b5c62ca8badeba1a075ec5648aec130b3e7f1c904d2ae578bf279298d23e886c`) and
`/tmp/mad-bench/results-corrected/summary.json` (SHA-256
`15a9c91cca1eae9dda1dd992ab1f9128c583c16afc1b0704e0da09d3c4eae3c9`).  All validations
passed; 0 failures, 0 skipped, 0 determinism failures, 0 cross-binary differences.

The archive workload shows the intended bounded-memory correction: peak RSS falls from
66.2 to 58.7 MB on archive refresh (the full open/extract path), 57.5 to 34.4 MB on
`inspect` (−23.1 MB), 47.7 to 32.4 MB on `validate` (−15.3 MB), and about 7.7 MB on every
retained-cache read/export (49.9 to 42.2 MB; HTML 53.2 to 45.7 MB; PDF 84.1 to 76.5 MB).
Archive wall times are equal or slightly lower (refresh 391.4→386.5 ms, inspect
532.8→518.9 ms, validate 272.9→265.7 ms, PDF 470.1→459.3 ms).  Other workloads are within
measured variation: the largest apparent median deltas are grouped `result_json`
57.5→59.8 ms (+4%, spreads 56.0–60.5 vs 56.6–65.0, MAD 1.3 vs 2.0) and detail
`result_summary` 114.1→119.6 ms (+5%, spreads 113.2–116.0 vs 113.2–122.1, MAD 0.8 vs 2.5),
with overlapping ranges and no consistent direction; no reproducible non-archive wall
regression was observed.

| Workload | Operation | head median ms (spread) | corrected median ms (spread) | corrected/head | head peak MB | corrected peak MB | Outputs |
|---|---|---|---|---|---|---|---|
| sales | refresh_cold | 82.8 (79.1–84.6, MAD 1.8) | 83.8 (80.8–85.0, MAD 1.2) | 1.01 | 23.8 | 24.0 | match ok |
| sales | refresh_warm | 82.8 (82.4–85.3, MAD 0.3) | 82.2 (80.3–83.7, MAD 0.4) | 0.99 | 23.8 | 23.9 | match ok |
| sales | result_summary | 22.0 (21.7–23.2, MAD 0.3) | 22.1 (21.2–23.1, MAD 0.0) | 1.00 | 22.8 | 22.9 | match ok |
| sales | result_json | 22.3 (21.7–22.4, MAD 0.1) | 22.4 (22.1–23.8, MAD 0.2) | 1.01 | 22.8 | 22.8 | match ok |
| sales | result_csv | 22.4 (21.8–22.9, MAD 0.3) | 22.5 (21.9–22.9, MAD 0.1) | 1.01 | 22.7 | 22.8 | match ok |
| sales | export_csv | 23.0 (21.5–23.2, MAD 0.2) | 22.2 (21.7–23.1, MAD 0.5) | 0.96 | 22.7 | 22.8 | match ok |
| sales | export_json | 22.6 (22.4–22.8, MAD 0.2) | 22.9 (22.3–23.1, MAD 0.2) | 1.01 | 22.7 | 22.9 | match ok |
| sales | export_html | 25.6 (25.3–26.8, MAD 0.2) | 25.7 (25.6–25.7, MAD 0.0) | 1.00 | 24.0 | 24.0 | match ok |
| sales | export_pdf | 47.6 (44.7–49.2, MAD 1.6) | 46.0 (45.2–49.2, MAD 0.3) | 0.97 | 34.3 | 34.6 | match ok |
| grouped | refresh_cold | 725.7 (724.8–726.7, MAD 0.9) | 729.5 (724.5–734.0, MAD 3.0) | 1.01 | 27.1 | 27.4 | match ok |
| grouped | refresh_warm | 725.1 (723.3–784.2, MAD 1.6) | 723.5 (722.9–726.3, MAD 0.3) | 1.00 | 27.2 | 27.5 | match ok |
| grouped | result_summary | 46.5 (41.7–70.0, MAD 2.9) | 40.9 (39.6–46.2, MAD 1.3) | 0.88 | 24.4 | 24.6 | match ok |
| grouped | result_json | 57.5 (56.0–60.5, MAD 1.3) | 59.8 (56.6–65.0, MAD 2.0) | 1.04 | 25.3 | 25.6 | match ok |
| grouped | result_csv | 58.2 (58.1–63.0, MAD 0.1) | 58.1 (56.7–59.8, MAD 1.3) | 1.00 | 25.9 | 25.9 | match ok |
| grouped | export_csv | 59.1 (57.9–77.7, MAD 0.8) | 59.3 (58.0–63.7, MAD 0.7) | 1.00 | 24.0 | 24.1 | match ok |
| grouped | export_json | 89.1 (88.7–91.9, MAD 0.3) | 94.8 (90.4–99.0, MAD 3.8) | 1.06 | 26.5 | 26.6 | match ok |
| grouped | export_html | 1041.0 (1039.6–1051.9, MAD 0.8) | 1053.2 (1042.7–1064.1, MAD 5.5) | 1.01 | 52.0 | 52.2 | match ok |
| grouped | export_pdf | 1348.3 (1337.7–1354.2, MAD 3.9) | 1343.0 (1329.1–1360.7, MAD 7.3) | 1.00 | 34.7 | 34.7 | match ok |
| detail | refresh_cold | 5236.9 (5223.4–5247.8, MAD 10.9) | 5227.2 (5185.8–5275.7, MAD 41.4) | 1.00 | 39.5 | 39.6 | match ok |
| detail | refresh_warm | 5224.4 (5208.5–5228.3, MAD 3.9) | 5225.0 (5193.5–5361.2, MAD 31.5) | 1.00 | 43.2 | 43.3 | match ok |
| detail | result_summary | 114.1 (113.2–116.0, MAD 0.8) | 119.6 (113.2–122.1, MAD 2.5) | 1.05 | 37.3 | 37.3 | match ok |
| detail | result_json | 215.3 (210.9–215.6, MAD 0.3) | 221.0 (214.6–225.9, MAD 4.9) | 1.03 | 48.9 | 48.9 | match ok |
| detail | result_csv | 254.5 (251.4–259.3, MAD 3.1) | 250.5 (245.5–260.6, MAD 5.0) | 0.98 | 60.3 | 60.4 | match ok |
| detail | export_csv | 405.0 (403.7–408.5, MAD 1.3) | 401.6 (401.2–403.2, MAD 0.4) | 0.99 | 42.7 | 42.7 | match ok |
| detail | export_json | 548.2 (544.6–568.5, MAD 3.6) | 552.7 (543.5–582.2, MAD 9.2) | 1.01 | 73.2 | 73.2 | match ok |
| detail | export_html | 5180.3 (5163.0–5244.4, MAD 17.3) | 5218.2 (5211.0–5250.6, MAD 7.2) | 1.01 | 255.6 | 255.7 | match ok |
| detail | export_pdf | 8658.0 (8616.0–8680.9, MAD 22.8) | 8704.6 (8674.9–8745.0, MAD 29.8) | 1.01 | 53.1 | 53.2 | match ok |
| composition | refresh_cold | 687.5 (680.5–689.7, MAD 1.3) | 682.2 (677.7–691.3, MAD 2.6) | 0.99 | 31.1 | 31.4 | match ok |
| composition | refresh_warm | 679.9 (679.1–686.8, MAD 0.8) | 686.5 (685.0–687.9, MAD 1.2) | 1.01 | 31.3 | 31.6 | match ok |
| composition | result_summary | 35.2 (35.1–36.6, MAD 0.1) | 34.8 (34.7–35.1, MAD 0.1) | 0.99 | 24.1 | 24.2 | match ok |
| composition | result_json | 50.3 (49.9–50.4, MAD 0.1) | 50.0 (49.8–53.0, MAD 0.2) | 0.99 | 25.0 | 25.0 | match ok |
| composition | result_csv | 53.9 (53.6–55.2, MAD 0.1) | 53.3 (52.6–55.8, MAD 0.4) | 0.99 | 25.9 | 25.9 | match ok |
| composition | node_result_accounts | 23.7 (23.6–23.8, MAD 0.1) | 23.1 (23.0–23.6, MAD 0.1) | 0.98 | 23.3 | 23.5 | match ok |
| composition | node_result_payments | 32.3 (32.1–32.8, MAD 0.1) | 32.1 (31.9–32.6, MAD 0.1) | 0.99 | 24.0 | 24.1 | match ok |
| composition | node_result_invoices | 34.0 (34.0–34.0, MAD 0.0) | 33.8 (33.4–34.0, MAD 0.2) | 0.99 | 24.0 | 24.1 | match ok |
| composition | node_result_billing | 45.8 (45.7–45.9, MAD 0.1) | 45.5 (45.2–45.9, MAD 0.2) | 0.99 | 24.4 | 24.6 | match ok |
| composition | node_result_root | 50.6 (49.8–51.6, MAD 0.4) | 49.6 (49.3–49.9, MAD 0.2) | 0.98 | 25.0 | 25.0 | match ok |
| composition | export_csv | 53.8 (53.8–54.6, MAD 0.0) | 53.9 (53.3–54.1, MAD 0.2) | 1.00 | 24.5 | 24.6 | match ok |
| composition | export_json | 82.5 (81.6–84.3, MAD 0.6) | 82.6 (81.6–84.0, MAD 0.8) | 1.00 | 25.8 | 25.9 | match ok |
| composition | export_html | 64.6 (64.1–65.4, MAD 0.4) | 64.3 (63.8–74.1, MAD 0.4) | 1.00 | 30.2 | 30.3 | match ok |
| composition | export_pdf | 65.9 (65.3–66.1, MAD 0.2) | 66.6 (65.1–67.9, MAD 1.1) | 1.01 | 31.1 | 31.1 | match ok |
| archive | refresh_cold | 391.4 (385.9–391.7, MAD 0.3) | 386.5 (382.6–388.8, MAD 1.6) | 0.99 | 66.2 | 58.7 | match ok |
| archive | refresh_warm | 389.8 (382.7–399.9, MAD 4.2) | 389.4 (385.1–396.2, MAD 3.6) | 1.00 | 66.2 | 58.7 | match ok |
| archive | inspect | 532.8 (526.2–552.9, MAD 3.8) | 518.9 (514.2–527.4, MAD 4.4) | 0.97 | 57.5 | 34.4 | match ok |
| archive | validate | 272.9 (263.1–274.6, MAD 0.9) | 265.7 (261.9–272.7, MAD 3.3) | 0.97 | 47.7 | 32.4 | match ok |
| archive | result_summary | 292.2 (286.5–313.3, MAD 5.4) | 293.9 (284.5–296.3, MAD 1.3) | 1.01 | 49.9 | 42.2 | match ok |
| archive | result_json | 293.7 (287.7–303.4, MAD 5.3) | 285.8 (283.4–298.2, MAD 1.4) | 0.97 | 49.9 | 42.2 | match ok |
| archive | result_csv | 296.6 (296.3–298.3, MAD 0.2) | 290.0 (285.4–298.4, MAD 4.5) | 0.98 | 49.9 | 42.2 | match ok |
| archive | export_csv | 295.1 (288.5–297.8, MAD 2.2) | 290.1 (282.8–297.9, MAD 5.6) | 0.98 | 49.8 | 42.1 | match ok |
| archive | export_json | 296.0 (286.3–301.9, MAD 4.2) | 288.8 (284.6–296.7, MAD 2.2) | 0.98 | 49.9 | 42.2 | match ok |
| archive | export_html | 315.1 (314.1–315.2, MAD 0.1) | 309.9 (305.3–315.6, MAD 4.2) | 0.98 | 53.2 | 45.7 | match ok |
| archive | export_pdf | 470.1 (465.2–474.5, MAD 3.3) | 459.3 (456.2–471.4, MAD 1.8) | 0.98 | 84.1 | 76.5 | match ok |

Validation failures: 0; determinism failures: 0; cross-binary differences: 0; skipped: 0

### 3. Investigations and corrections

#### 3.1 Archive integrity, memory and cross-platform compatibility

* The incoming Windows-integrated `madtar.m` read the **entire archive into one NSData**
  before extraction, stripped v1 headers into a second whole-file temporary copy, made the
  CLI create another stripped copy, deleted the destination's Core Data files *before*
  parsing, and used backup/temp names in the process working directory with `chdir`.
  The rewritten extractor streams through a file descriptor and `archive_read_open2`
  with a 64 KiB buffer, accepts a header offset, and never loads the whole archive.
* `MADArchiveManager` now extracts into a private sibling staging directory, validates
  the optional requirements record against the **staged** wrapper before any
  replacement, and installs by a same-parent rename swap that preserves and restores
  the previous destination if installation fails.  No destination content is deleted
  before the new wrapper is complete.  Failure cleans only operation-owned staging and
  backup paths.
* Archive extraction rejects duplicate members, absolute paths, traversal, Windows
  drive/colon spellings, symlink/hardlink/unknown member types, file-over-directory and
  duplicate path collisions, and unsupported legacy entry kinds.  The legacy
  NSFileWrapper fallback is attempted only for a headerless v0 archive, validates every
  member name and kind, refuses duplicates/links, no longer asserts on failure, and is
  staged before commit.
* `mad_write_archive_file` streams header+body into an exclusive sibling staging file,
  fsyncs and atomically replaces the destination; manager saves use unique short
  sibling names (`.madb-`/`.mads-`), clean both temp files on failure, remove a stale
  `requirements.plist` from ordinary saves, and propagate `NSError` through the new
  `-archive:error:` API.  The writer streams member data on Windows as well, rejects
  symlinks/reparse points and non-regular/directory members, and checks read/write/close
  errors.  `MADFileFormatReadHeaderAtURL` is the single bounded 16-byte header read shared
  by manager and CLI (wide-path Unicode on Windows, `_wopen`, raw file APIs).
* Platform correctness kept: no process-wide `chdir` anywhere in the archive path
  (`MADStoreConverter`'s old cwd save/restore was removed); UTF-8/wide paths for Unicode;
  relative and absolute inputs resolved once against the current directory without
  changing it; root paths normalized through NSURL before containment checks; explicit
  directory/file metadata restored after extraction; reproducible byte checksum and
  container 1.1 requirements behavior preserved; legacy Core Data conversion path intact.
* Tests added in `Linux/Tests/MADArchiveManagerTests.m` and mirrored in
  `Windows/Engine/Tests/MADArchiveManagerTests.m`: duplicate member collision preserving
  previous document + unrelated content + no leftover staging; successful replacement
  removing stale members while leaving a sibling untouched; low-level file-over-
  nonempty-directory collision rollback; symlink traversal refusal; truncated archive
  preserving destination/no destination creation/no temp files; garbage input no assert;
  empty-archive refusal; missing/unknown/malformed requirements refusal preserving
  destination; writer failure preserving previous archive bytes and cleaning temporaries;
  Unicode paths with unchanged CWD; directory-source refusal.  Linux additionally covers
  existing archive permission preservation and symbolic-link destination refusal without
  breaking the link or target.  Apple `MADDocumentTests` gains Save As destination
  preservation, autosave/overwrite redirection to the saved-as target, and headerless
  legacy wrapper fallback coverage.  `MADPDFExportTests` (Linux and Windows) gains
  destination preservation on refusal and staging cleanup coverage.

#### 3.2 Refresh, review and export correctness

* **Serve stale results.** `MADCLIServeResultIsCurrent` now refuses a session result
  marked stale, a working definition edited after the refresh, or a saved archive whose
  fingerprint changed, and the same gate backs `document-info.resultStale`.  Previously a
  session-cache preview ignored `sessionResultStale` and edits made after refresh until a
  save.  `serve-protocol.py` adds unsaved-edit/second-edit/save-invalidation cases.
* **Serve request validation and validation-before-side-effects.** Malformed `query`
  values (0, negative, fractional, boolean, string, array, object, null) are refused
  instead of silently falling back to the root.  Export validates format and destination
  preflight before loading/installing a reviewed generation; `pdf` without a path is
  refused instead of returning empty/garbled inline data; inline text output requires
  readable UTF-8; PDF files must be written to an explicit destination and replace only
  after a complete file is produced.  Added tests cover missing-pin destination
  validation order, PDF inline refusal, PDF file replacement, failed PDF destination
  preservation and no staging residue.
* **CLI export presentation and staging.** `--time-zone`, `--labels`/`--report-locale`
  parsing and catalog validation/application now occur before any live refresh or
  credential acquisition; the label catalog is reapplied after the result is ready and
  never saved.  File exports write a sibling `.mad-export-*.part` staging file and
  atomically replace the destination only on success (preserving existing files on
  injection/export failure); the report-refresh source-open trace hook is now exercised
  as a positive control.  Preflight verifies a writable existing ancestor without
  creating directories; directories are created only when the export is ready to write.
* **PDF exporter destination safety.** Apple Core Graphics/iOS PDF exports write to a
  private sibling `.mad-pdf-*.part`, validate `%PDF-` and non-zero size, then rename
  atomically; a failed context no longer reports success when an old file exists.  The
  Cairo headless exporter uses the same staged replacement (Windows `MoveFileExW` with
  replace/write-through, POSIX `rename`), no longer deletes the destination before
  writing, and removes only its staging file on failure.
* **iOS Save As and archive errors.** `MADocument` write paths now archive to the
  Save As destination instead of `self.fileURL`, track the latest save target for later
  saves/close, and propagate archive write errors instead of returning a bare success.
  Added iOS test proves Save As does not modify the original and the copy reopens with
  the edited paper size.  `MADHeadlessDocument` propagates manager archive errors.
* **AppKit freshness and Save As.** `MADMacDocument` records the query-definition
  revision and file digest at each successful refresh (and on adopted results); layout-only
  relationship edits do not advance the query revision, while query/database/root-query
  edits do.  `exportToURL:format:error:` and the Viewer node export refuse when the working
  definition changed, the document on disk changed/removed, no reviewed snapshot exists,
  or the selected node has no result, leaving destination files untouched.  Failed
  refreshes retain the prior snapshot so the previous usable result remains exportable.
  Save As updates the headless document's source URL and digest, rebinds the document store
  cache/publication namespace to the destination, drops the old in-memory result and
  suppresses reloading an old cache at the destination until a fresh refresh publishes
  (skeleton also applied to iOS `MADocument`); relative SQLite sources resolve against the
  copy.  The macOS smoke walkthrough now exercises a real stale AppKit export refusal
  preserving the destination and a Save As that preserves the original, reopens with the
  edited heading, and does not lose the original bytes.

#### 3.3 Independent review follow-up

A fresh read-only review of the working diff found ten concrete defects; all were addressed in
`f9b023cac` with regression coverage where practical:

* **Headless Save As source binding.** `MADHeadlessDocument -adoptWorkingSourceURL:` now clears
  the cached database connection, compiled query and active model, and resets `refreshed` when
  it rebinds the identity, so a later refresh resolves relative SQLite sources against the
  saved-as directory rather than the old connection.
* **iOS Save As distinction.** Explicit `saveToURL:` always honors the requested destination
  (including Save As back to the original URL); autosave is handled directly against the saved
  target and internal overwrite writes naming the stale original are redirected. Pending refresh
  results are discarded rather than orphaned on namespace rebind.
* **Serve freshness before first load and missing source.** Serve captures the definition
  fingerprint and query revision when a session opens, keeps that baseline through publication
  load instead of adopting post-edit state, refuses pre-load edits before installing rows, and
  treats a missing/unreadable document fingerprint as stale; `document-info` reports stale when
  a published cache exists or rows are loaded. Added pre-load-edit and deleted-source tests.
* **AppKit refresh snapshot race.** Query revision and source digest are captured on the main
  thread before the refresh operations are enqueued, so edits made while a refresh is running
  make that result stale instead of being recorded as its identity.
* **Archive edge cases.** Requirements/install-failure cleanup restores owner access through
  restrictive extracted directories before removing the private staging tree; pre-existing
  directories in an existing extraction root keep their mode and modification date; legacy
  wrapper links are rejected explicitly as unsupported content (covered by new Linux tests).
* **Query revision edges.** `RptqDocument.rootQuery` and `hasDatabaseSchemas` now advance the
  query revision from the document side as well as the inverse side; layout-only relationships
  still do not. Added store-context regression coverage.

### 4. Verification results

Product commit: `f9b023cacc9b61408bc3e8cbc5275773c7dea9a9` (engine `r5449`, `sourceDirty:false`),
built and tested on the Mac mini (Apple M4, arm64, macOS 26.7.3).

| Suite / command | Result | Evidence |
|---|---|---|
| `./Linux/build.sh` | **PASS** — 133/133 ctest targets; 1,454 tests, 7 needs (4 distinct messages: GNUstep secure-coding, converted-sample fixture, document path, Core Data model fidelity), 91 skips (86 live-database provider skips — MySQL 43, PostgreSQL 14, TDS 29 — and 5 optional benchmark default-scale skips), 0 failures | `/tmp/mad-2.4-evidence/linux-build.log` |
| `./Linux/build.sh --verify` | **PASS** — runtime image rebuilt; `MADSERVE 349 passed, 0 failed`, `MADVERIFY 49 passed, 0 failed`, Stage 1 command surface, Stage 2 authoring and first editable report green | `/tmp/mad-2.4-evidence/linux-verify.log` |
| Native macOS CLI: `CLI/serve-protocol.py` | **PASS** — `MADSERVE 349 passed, 0 failed` (includes malformed rows `1e20`/overflow, PDF inline/path/staging, stale-preview, pre-load stale and missing-source cases) | `/tmp/mad-2.4-evidence/serve-protocol.log` |
| `CLI/Tests/run-cli-tests.sh` | **PASS** — `232 passed, 0 failed` (includes long-component preflight refusal, generation preservation, failed-export destination preservation and no staging residue) | `/tmp/mad-2.4-evidence/run-cli-tests.log` |
| `CLI/Tests/run-sales-first-report-tests.sh` (normal) | **PASS** — `MADQ 38 passed, 0 failed`; Sales oracle 1 Café 40.00, 2 NULL 60.00, 3 日本 1234.50, 4 Zürich 0.00, total 1334.50; positive source-open trace control and no live source access on invalid presentation requests | `/tmp/mad-2.4-evidence/sales.log` |
| `MAD_SALES_FIXTURE_DIR=/tmp/mad-sales-handoff-24-final CLI/Tests/run-sales-first-report-tests.sh` | **PASS** — `MADQ 52 passed, 0 failed`; fresh isolated handoff directory regenerated; `handoff-rows.csv` preserves compiled `amount,id,label` order while layout uses `id,label,amount` | `/tmp/mad-2.4-evidence/sales-handoff.log`, `/tmp/mad-sales-handoff-24-final` |
| `CLI/Tests/run-authoring-tests.sh` | **PASS** — `MADAUTHOR 121 passed, 0 failed`; grouped fixture values 42.50/1234.50 total 1277.00 | `/tmp/mad-2.4-evidence/authoring.log` |
| `CLI/Tests/run-output-tests.sh` and `CLI/Tests/contract-conformance.py` | **PASS** — output writer tests passed; `ok 63 contracts; positive and negative conformance` | `/tmp/mad-2.4-evidence/output.log`, `/tmp/mad-2.4-evidence/contract.log` |
| `./Mac/build.sh --smoke-test` | **PASS** — 29/29 PASS, 0 FAIL; real AppKit walkthrough covers London exports, composition, authored composition, per-node reports, UI audit, two-crash recovery with autosave off, Sales first report (4 rows matching CLI, pinned offline export, stale-export refusal preserving destination, Save As preserving original and reopening with edit) | `/tmp/mad-2.4-evidence/mac-smoke.log`, `Mac/build/smoke-evidence/` |
| iOS Simulator `xcodebuild test -scheme MAD` (iPhone 17, iOS 26.0, id `D84E064A-5EF8-4880-B97C-A5DD5BA8F49A`) | **PASS** — `Executed 840 tests, with 0 failures`; includes headerless legacy wrapper fallback, iOS Save As preserving original, autosave redirected to the saved-as destination, explicit Save As back to the original URL, and query-revision edge coverage | `/tmp/mad-2.4-evidence/ios-mad-tests.log` |
| Tier 0 static checks | **PASS** — source lists agree (12 frameworks, 386 files), docs links/site facts clean, localization audit no new findings, translations clean, `git diff --check` clean | `/tmp/mad-2.4-evidence/static.log`, `/tmp/mad-2.4-evidence/loc-audit.log` |

Live MySQL/TDS/PostgreSQL suites were not run against live servers in this pass; their Linux
suites report the expected provider skips.  The archived original iOS release and a
physical-device original-vs-current comparison remain unmeasured as stated above.  Native
Windows execution and WPF/client suites are the workstation handoff in §6.

### 4.1 Reviewed-generation scenario (Sales, distinct A/B, source disconnected)

The disconnected Sales generation scenario was run against the final native CLI
(`Mac/build/mad-cli/mad`) on a fresh `/tmp/mad-2.4-scenario` copy; full transcript in
`/tmp/mad-2.4-evidence/scenario.log`.

* **A reviewed live.** `export Sales.mad --format json --out A.json` produced generation A
  (`6BD96A90-027E-42D1-BCED-17FC6B606EC6`); `MAD_CLI_TEST_TRACE` positively recorded the
  live `source-open` event.  The seed SQLite source was then changed from 60.00 to 600.00
  for row 2 and `refresh` published distinct generation B
  (`DFA0D58D-D8A3-4F56-9FF8-10372E043016`, 4 rows).
* **Source disconnected.** `sales.sqlite3` was moved aside and verified absent before every
  offline export; the trace stayed empty for all offline operations.
* **Superseded A explicitly refused.** The single-process CLI retains only the current
  publication; exporting pinned generation A after B was refused with exit 4
  `E_GENERATION`, wrote no `A.csv`, and left the trace empty (the required explicit refusal
  when the reviewed generation is unavailable).  In-session retention of A across a
  competing B publication, and a receipt-backed B export after reopening, are exercised by
  the `serve-protocol.py` competing-generation tests (`349` checks).
* **Retained B offline.** Pinned generation B exported offline to CSV, JSON, HTML and PDF
  with an empty source-open trace: CSV `40.00,1,Café`, `600.00,2,<NULL>`, `1234.50,3,日本`,
  `0.00,4,Zürich` (compiled `amount,id,label` order); JSON rows
  `40/600/1234.5/0` with `null` for row 2; HTML retained heading `Sales by Region` and the
  Unicode/exact values; PDF had `%PDF-` header and 15,654 bytes.  A new process exported
  pinned B from the receipt with an empty trace and byte-identical CSV.
* **Unavailable pin and failed live access.** A fabricated generation token exited 4
  `E_GENERATION` and preserved a sentinel destination file.  A live refresh and live export
  with the source gone exited 4; `mad result` still returned generation B's four rows
  (600.00 for row 2), and the failed live export preserved its existing destination.

### 5. Remaining limits and unverified requirements

- **Original iOS parity stays open.** The archived `v9.0RC1` app cannot be installed as-is
  (expired distribution profile, no device UDID, `get-task-allow=false`), and the historical
  source cannot be rebuilt without the missing old third-party static archives and
  build-only project adaptations; no identical benchmark driver can be attached to the
  archived binary.  Physical iPhone 14 Plus `00008110-000C34A1216A201E` (iOS 26.7.3) is
  available with local development profiles.  Remaining procedure: rebuild `v9.0RC1`
  (or the closest adapted `67007f717` proxy, clearly labelled) under a compatible Xcode
  with its original libraries, sign/install both reference and current builds on the same
  device, and run the same on-device scripted fixture refresh/export/memory workload;
  otherwise record on-device current-only measurements separately.  Simulator results are
  never presented as physical-device parity.
- **Windows native verification not executed from this Mac.** Shared archive/CLI/serve/PDF
  changes compile on Apple and were not compiled/run natively on Windows in this pass.
  The Windows CI job remains the advisory pinned protocol-1 asset mismatch; native
  Windows engine/WPF/client/serve/live verification is required from the Windows
  workstation at the corrected product revision `f9b023cacc9b61408bc3e8cbc5275773c7dea9a9`.

- **Save As identity reset.** An explicit Save As rebinds the document's cache/publication
  namespace to the destination and drops the prior in-memory result so a result from the
  old identity cannot be published under the new identity or loaded from an old cache at
  the destination; the user refreshes and reviews again after Save As.  The destination
  path's old derived cache is left alone (not deleted) and is ignored until a new refresh
  publishes a fresh stable map; an explicit refresh then writes rows in the new namespace.
  A result reviewed before Save As is therefore not retained as a verified result of the
  copy.  iOS physical-device UI exercise was not available; iOS verification here is the
  simulator unit suite.
- **Archive destination link and metadata policy.** Archive replacement now refuses a
  symbolic-link/reparse-point destination rather than replacing the link, preserves an
  existing regular archive's permission bits, and lets a new archive respect the process
  umask.  Atomic rename still replaces a hard-linked destination inode (aliases do not
  follow the save), and ownership, ACLs, extended attributes and Windows NTFS metadata
  beyond permission bits are not preserved.
- **Cross-client publication identity is not unified.** CLI and `serve` use the generation
  receipt/publication lock/format marker; AppKit and iOS still read/write their own cache
  and column-map files without the receipt lock.  AppKit refuses stale/mismatched exports
  relative to its refreshed definition, and Save As/recovery rebinds the document store
  cache namespace and drops the prior result until refresh; iOS Save As writes the requested
  destination and redirects later overwrite/autosave requests to it, with the same namespace
  reset.  Neither Apple UI publishes or verifies the CLI/serve receipt contract, so a
  retained-generation review/export across competing Apple UI/client publishers remains
  unverified until the publication layer is shared.
- **Archive metadata limits.** Extraction restores regular file/directory modification time
  and POSIX permission bits; ACLs, extended attributes and other platform metadata are not
  preserved, and the `.mad` writer does not store them.  The headerless legacy
  NSFileWrapper fallback still uses Foundation's whole-file serialized representation API;
  modern v0/v1 tar+bzip2 archives stream in bounded memory.  Non-UTF-8 POSIX path bytes are
  not a supported source/path spelling.
- **iOS share-sheet PDF path and print formatting.** The activity-provider PDF path still
  uses a fixed temporary `preview.pdf` name outside the main document exporter; concurrent
  share/print activity collisions and formatter parity are not certified in this pass.
- **Not rerun here.** Linux Secret Service/provider acceptance remains the separate 2.4C
  pass; live MySQL/TDS/PostgreSQL suites were not rerun on this Mac.  WPF issues W02/W03
  and display scaling above 100% remain for the Windows agent, and long Windows paths
  beyond MAX_PATH remain unsupported without a wide/`\\?\` path policy.  Two known
  macOS test-flake entries in `BUGS.md` remain recorded unless the full run passes cleanly.

### 6. Windows rebuild and WPF verification handoff

1. **Rebuild the native engine** from the final product commit listed above, elevated:
   `pwsh -File .\Windows\Engine\build.ps1` (use the documented toolchain; a clean
   `Windows/Engine/build` is the proof for new shared sources).  Record `mad.exe` SHA-256
   and `mad version --json` (`sourceCommit`, `sourceDirty:false`, engine 9.1).
2. **Run the native suites** (expected to include the seven new Windows archive regression
   cases — duplicate/nonempty collision, successful replacement, truncation, malformed/
   missing/unknown requirements, failed save cleanup, Unicode/CWD, directory source — plus
   the new PDF destination test; confirm actual counts):
   - `MADArchiveManagerTests`: all existing Windows Unicode/CWD/relative tests plus new
     duplicate/nonempty-directory collision, truncated, requirements-refusal, failed-save
     preservation, Unicode/CWD and directory-source tests.
   - `MADPDFExportTests`: destination replacement/refusal and no staging residue.
   - `MADDocumentRecoveryStoreTests`, `MADHeadlessDocumentTests`, `MADStore*`,
     `RptqStoreContextTests`, and the full `build.ps1` run (all 132+ suites, with the
     documented needs/skips; classify any remaining needs).
3. **Rebuild WPF/client acceptance** against the new `mad.exe`:
   `dotnet test Windows/Client/Mad.Client.Tests` and
   `dotnet test Windows/App/Mad.Designer.Windows.Tests`; then
   `MAD_BIN=<mad.exe> python -I CLI/serve-protocol.py` (includes the new stale-preview,
   malformed-query, PDF-inline/destination and preflight-order checks),
   `bash CLI/Tests/run-cli-tests.sh <mad.exe>`,
   `bash CLI/Tests/run-authoring-tests.sh <mad.exe>`,
   `bash CLI/Tests/run-sales-first-report-tests.sh <mad.exe>` (plus
   `MAD_SALES_FIXTURE_DIR` fresh-directory handoff), and live suites as configured.
4. **Keyed WPF/W01–W06 verification at the final product SHA:**
   - **W01** — rerun the delayed refresh/export, node/document/paper change, competing
     publication and reviewed-generation tests in WPF; inspect actual exported CSV/JSON/
     HTML/PDF content and preserve existing outputs on failure.
   - **W02/W03** — Windows agent owns the document-badge visibility fix and notice
     layout/design cleanup; verify empty/fresh/refreshed/stale/paused/failed states,
     light/dark, keyboard, localization and high DPI screenshots after the shared engine
     revision is adopted.  No WPF files were edited by this pass.
   - **W04** — rerun two-crash recovery with autosave off, Unicode/deep recovery roots,
     Save As and explicit failure reporting at the new engine; checkpoint archives now use
     the streamed/staged manager path.  Longer-than-MAX_PATH paths remain a separate limit.
   - **W05** — native Windows archive verification is the exit condition for this item:
     run source-built `MADArchiveManagerTests`, exercise a large report on native Windows
     and iOS, and report memory/Unicode/no-chdir/collision/link results.  Shared changes are
     implemented and verified on macOS/Linux only until this run.
   - **W06** — retest scaling above 100% with isolated settings, classify the 12 native
     needs, and keep the pinned protocol-1 CI failure separate from protocol-2 workstation
     results.  Do not change the release-asset pin or weaken tests.

## Stage 2.4C / 2.5 — Linux provider acceptance, source migration, grouped rendering and focused follow-up (2026-12-14)

**Status:** working record, internal. The Windows WPF handoff commit is integrated and the
shared recovery/layout corrections are in place; final integrated verification is recorded
in §8.  Remaining open states are W05 large-report Windows memory profiling, W06 >100%
display scaling, the original-iOS physical comparison, and real non-interactive credential
denial/user-prompt cancellation (the provider deadline is exercised against a suspended
real gnome-keyring daemon for check, rotate, store and delete).  All automated native
protocol-2, WPF, client, serve, authoring, grouped, Sales and recovery checks pass at the
integrated product tree; the pinned protocol-1 Windows CI job remains a separate
release-asset mismatch.

### Baseline and commits

| Item | Value |
|---|---|
| Pull request | [#111](https://github.com/mthomason/MAD/pull/111) — open, unmerged |
| Starting head | `19b2f35cfdc3ca2b6c15b1bbfa2a7a53d9f36de7` |
| Functional commits | `8b7770e0b` typed-field/formula/composed migration; `646c454d9` migration tests; `e5804dd40` PDFKit content oracle; `4b94a0e75` archive two-rename semantics; `b16070a8f` reviewed export/cache isolation; `d9a0990d4` Linux Secret Service acceptance; `b188a6269` Linux credential docs; `4ed7c02c9` grouped rendering fixes; `82462de0a` grouped/pagination/localization tests; `0ab8a0db281c5d9429112f748a2949592fec8f70` integrated review fixes |
| Documentation/identity commits | `d5943670a3f0a7271a1644c8a584bed1cd179b45` translations; `754525cebb6a607916f457ba348b7867f4ff8031` catalog translations; `4876a5ff0fb3b3807e08f86183068c6b03c1759c` London export pins |
| Focused corrective, WPF and recovery commits | `67aadd3ca` label-status; `8fd0dfcd9` export identity; `34f1f0774` archive seam; `202c704aa` negative query ids; `8f13c294e` CLI tests; `a517518be` London asset; `dbf25d0ab` interim ledger; `3ef9b9d36` export hardening; `d1da0bb61` archive seam guards; `404668915` required child query ids; `31bb6c20b` deadline/coverage; `6f678220b16ae0cb25de00eaf6c24a083e08f916` integrated WPF handoff; `029571976` recovery error clearing; `30c873c83`/`a7e41f658` Sales order coverage; `181de57a0` PR-review corrections; `b426eda30` deterministic canonical layout order; `2a34cf31d0a553b8b086cbac20b36e2c48c0c34a` WPF test call-site fix |
| Clean macOS test binary | Current final source built and smoke-tested (engine 9.1 `r5484`, contract 2, protocol 2, source commit at product tree `b426eda30`/final `2a34cf31d`; logs in `integration/final/`) |
| Linux functional image | Final source built as `mad-linux:integration-final3`; runtime `mad-cli:integration-final3` verified `MADVERIFY 50/0`; source inventories agree (12 frameworks, 386 files) |
| Local evidence | `/Users/michael/Projects/Reports-Evidence/stage24c-2.5/integration/final/` (final logs), `/Users/michael/Projects/Reports-Evidence/windows-handoff-8f974cc6/Evidence/` (Windows WPF report, screenshots, logs), plus prior `/tmp/mad-2.4c-evidence-final/` and `stage24c-2.5/{final,windows-clean}/` |

### Outcome table — S2-01 to S2-09

| Requirement | Status | Environment, command, fixture | Expected | Observed |
|---|---|---|---|---|
| S2-01 baseline, build and command surface | **PASS** (macOS, Linux and Windows final) | Clean Mac build + smoke; Linux image rebuild/verify; Windows final native build; focused iOS simulator suite; static checks | Applicable surfaces stay green at the integrated revision | Mac smoke 30/30; Linux ctest 133/133 and runtime verify 50/0; CLI 232/0 on macOS and Windows; authoring **250/0** on macOS and Windows; grouped 89/0; Sales normal 39/0 and handoff 53/0; serve 398/0 macOS, 396/0 Windows; contract 63; `MADStatusLabelRefreshTests` 4/4 (CI pending); iOS MAD 851/0 baseline; static checks clean (1,027 literal keys) |
| S2-02 first editable Sales report and handoff | **PASS** (macOS, Linux and Windows final) | `run-sales-first-report-tests.sh` normal and `MAD_SALES_FIXTURE_DIR` fresh handoff; Mac smoke; Windows final suite | Exact rows, NULL, Unicode, totals; offline authoring; fresh handoff; layout vs compiled order | Normal `MADQ 39/0`; handoff `MADQ 53/0` on macOS and Windows; rows 40.00 / 60.00 / 1234.50 / 0.00, total 1334.50, NULL row 2; canonical emitted fields/compiled describe/result CSV `amount,id,label` vs canonical layout elements `id,label,amount`; table-style leaf init alphabetical `amount,id,label`; deterministic canonical layout field ordering fixed (`b426eda30`) |
| S2-03 source repair, formula and label-link migration | **PASS supported; limits/open states recorded** | `run-authoring-tests.sh` (250/0 macOS and Windows) | typed-field identity migration through occurrences, joins, predicates, sort, groups, aggregates, formulas, labels, links, parent projections; no global replacement; refusal on unsupported/dangling/stale/ambiguous; no partial output | Typed fields, formulas and composed projections migrate by identity; aliases/repeated names/label text matching a field name do not substitute; label-link opaque text/URL is preserved with a warning; root formulas preserved; unsupported render paths and refusals are named per element with inputs/destinations intact. Formula/label-link **rendering** remains unsupported, and conditional formatting has no current model representation (**OPEN** / documented limit) |
| S2-04 composition, grouped rendering and localized reports | **PASS** (macOS, Linux and Windows final) | `run-grouped-rendering-tests.sh` (89/0 macOS and Windows); Mac smoke grouped composed; authoring; serve 398/0 macOS, 396/0 Windows | Group keys bind to values and levels (0-based model vs 1-based layout); nested boundaries and footers; NULL keys; detail retention; pagination; totals; two locales on one reviewed result, including composed root/child; existing fixture remains 42.50 / 1234.50 / total 1277.00 | Grouped rendering 89/0; existing grouped authoring fixture preserved; nested groups, NULLs, detail retention, page breaks, totals and localized captions pass; composed grouped smoke renders 46 rows, 2 groups, 2 pages and en-US/de-DE export differences without changing shared values; per-query dialect quoting, node result isolation and report-header page-break fixes pass (MAD iOS 851/0) |
| S2-05 lifecycle, Save As, recovery and export identity | **PASS** (automated + inspected Windows interactive evidence; prior-product interactive kept distinct) | Mac smoke; Windows final WPF/Recovery suites; `/Users/michael/Projects/Reports-Evidence/stage24c-2.5/interactive-recovery/`; `/Users/michael/Projects/Reports-Evidence/windows-handoff-8f974cc6/Evidence/` | Reviewed result exported or explicitly refused; A→B race, refresh-in-flight, node/document/paper changes, unavailable source; Save As preserves original; two crashes with autosave off recover second edit; conflict refused; rejection/cancellation has no target, paper, dirty-state or preview side effects | Focused smoke: reviewed export identity validates before mutation; changed active paper, changed rendered paper, changed document and replaced headless document refuse with viewer codes 5/4 without touching destination, active paper, dirty state or preview; accepted nil destination refuses code 6; unknown format refuses code 2 with the identifier; cancellation is inert; changed unrendered paper selection and changed node selection export captured snapshots without persistent paper mutation; fresh B exports, CLI/AppKit publications isolated, offline prior result preserved. AppKit recovery with autosave off recovers two killed editors in sequence, refuses external edit, retires on explicit save, original bytes unchanged; Sales Save As preserves original. Windows final WPF **224/224** (including recovery alert clearing, recovery epoch/discard fix, W01 reviewed-generation and W04 Unicode two-crash/Save As/conflict coverage) and native `MADDocumentRecoveryStoreTests` **18/18**, `MADArchiveManagerTests` **19/19**; Windows-agent W01/W04 before/after screenshots and report inspected. Interactive launch-selection evidence (Recover / Discard / Decide Later, test-owned document, prior product `f9b023ca/r5449`) is retained separately; it is not presented as a final-binary manual rerun |
| S2-06 Windows native/WPF/W01–W06 | **PASS** automated native protocol-2 + integrated WPF/W01–W04; **PARTIAL/OPEN** W05 large-report Windows memory profiling and W06 >100% display scaling | Final isolated worktree `C:\dev\MAD-wt-final-30c873c` at product commit `2a34cf31d`; `build.ps1 -SkipToolchain`; WPF/client dotnet tests; Git Bash CLI/authoring/grouped/Sales/serve; logs in `Reports-Evidence/stage24c-2.5/integration/final/windows-*` | Native source-built protocol-2 engine, WPF/client suites, authoring/grouped/Sales/serve and W01–W04 evidence at the final revision | Clean native build **BUILD OK — 133 executable(s), 0 failures**; `mad.exe` SHA-256 `B4B249D903B2BA33172ECF461A50F8A704D37331DC9BE877EE08E0009978BA12`, `sourceCommit=b426eda30…`, `sourceDirty=false`, engine 9.1 `r5484`, protocol 2 (final `2a34cf31d` differs only in the WPF test source file); **132 suites / 1,438 tests / 12 needs / 91 skips / 0 failures** (43 MySQL/29 TDS/14 PostgreSQL live-provider skips because test DB servers were not running in this final run, plus 5 benchmark; prior unchanged live-provider baseline at `adecafb3c` was 44/44, 29/29, 14/14); Archive **19/19**, RecoveryStore **18/18**, PDF **6/6**, SQLite 50/50, ReportExporter 30/30; WPF **224/224**, client **25/25**; Windows CLI 232/0, authoring 250/0, grouped 89/0, Sales 39/0 + fresh handoff 53/0, serve 396/0 (2 OS-skipped missing-source checks vs macOS 398/0), contract 63; Windows-agent W01/W02/W03/W04 screenshots/report inspected; W05 large-report memory profiling and W06 >100% DPI scaling remain open; `run-credential-tests.sh` not run and Credential Manager untouched |
| S2-07 Linux credential provider acceptance (2.4C) | **PASS** for implemented real states (including real locked collection and real suspended-provider deadline); **OPEN** for real denial/user-prompt cancellation | Isolated `HOME`/XDG, private D-Bus, disposable gnome-keyring collection, synthetic data; `run-secret-service-tests.sh`, `run-credential-offline-tests.sh`, no-libsecret build | Add/lookup through protected operation/link/rotate/disable/enable/remove/delete across processes; old credentials stop working; unrelated items survive; endpoint/query/document binding; changed endpoint; ambiguity; serve isolation; SQLite/offline output/one-use/service-map without bus; distinguish no-bus, absent provider on live bus, locked collection, denial, cancellation, ambiguity and deadlines; no prompt/unlock/hang; no keyring bootstrap; no leaked secrets; actionable status; teardown | `MADSECRET 231 passed, 0 failed` local with the extended real suspended-gnome-keyring deadline section (no live vars; 1 expected live skip): `credentials check`, `rotate`, `add`/store and unbound-profile `delete` each return bounded `timeout` (3,000–7,500 ms assertion) against the suspended real daemon; resume is confirmed by a successful real `check`, `provider.available`, store revision unchanged after all failed mutations, and same-revision delete succeeding; synthetic timeout secrets absent from logs/artifacts/config/tmp; `SIGSTOP` cleanup guarded and owner PID verified; prior live synthetic MySQL protected operation + serve isolation run remains `MADSECRET 235 passed, 0 failed` with the prior script (provider code unchanged); `MADOFFLINE 30/0` (`no_session_bus`) and `MADOFFLINE 30/0` (`MAD_WITH_LIBSECRET=OFF` `libsecret_absent`) unchanged; fake-D-Bus denial/cancellation/timeout remain explicitly simulated; real gnome-keyring access denial and user-prompt cancellation remain unverified/not reachable in the non-interactive contract and are not claimed |
| S2-08 fidelity, trust, PDF content and archive semantics | **PASS** (macOS/Linux/Windows final; live-provider baseline reused) | `run-live-tests.sh` 31/0/0 baseline; `test_bench_pdf.py` 7 OK; `verify_fixture_outputs.py` evidence; archive suites Linux/Windows final; smoke | Exact numeric scale, NULL, ordering, transport/trust refusals; PDF content oracle outside timed measurements; wrong report rejected; Sales A/B row 2 60→600 totals 1334.50/1874.50; NULL/Unicode; CSV/layout order; two-rename archive documentation and interruption coverage; no atomic-exchange overclaim; fault injection unreachable from environment | Baseline live 31/0/0 and unchanged provider live suites retained (final Windows live script skipped 4 with no DB servers); PDF oracle validates page count/headings/captions/rows/totals/NULL/Unicode and rejects wrong report/cross-workload PDF (Sales A 1334.50, B 1874.50); bench README distinguishes observations from thresholds; Linux final archive **18/0** Debug and Windows final **19/0** (includes env-immunity test); environment never arms the fault; explicit debug-compiled setter `MADArchiveManagerSetTestReplacementFault` is present in repository Linux/Windows Debug developer builds (which define `DEBUG=1`) and omitted from Release builds; replacement documented as two renames with backup/rollback |
| S2-09 cross-platform evidence and overall acceptance | **BLOCKED / OPEN** for W05/W06, original-iOS comparison and real denial/prompt-cancellation; automated integration PASS | Final macOS/Linux/Windows verification recorded in §8.3 | Every platform gate and remote Windows requirement | Automated protocol-2 native validation passes at the integrated product tree on macOS/Linux/Windows, including WPF 224/224, client 25/25, archive 19/19, serve 398/396, authoring 250, grouped 89 and Sales 39/53; real locked collection and real suspended-provider deadline for check/rotate/store/delete pass; open: W05 large-report Windows memory profiling, W06 >100% display scaling, real non-interactive credential denial/prompt-cancellation, conditional formatting absence, formula/label-link rendering, and original `v9.0RC1` build 4433 physical comparison. Pinned protocol-1 Windows CI failure remains separate. No historic reconstruction was attempted |

### 1. Stage 2.4C Linux provider acceptance detail

The isolated Secret Service harness runs under `dbus-run-session` with private `HOME`,
`XDG_*`, `MAD_CONFIG_HOME` and temporary directories; only random IDs, namespace and schema
version are in lookup attributes and item labels are generic `MAD credential`.  Real
gnome-keyring lifecycle checks cover add, list/check across processes, metadata redaction,
protected read and rotate, revision conflicts, disable/enable, remove and delete, endpoint
and document bindings, changed endpoint, ambiguous matches, locked collection behaviour,
unrelated-item survival, keyring restart persistence and teardown with no stray daemon or
temp directory.  SQLite/demo/offline HTML/CSV, service-map and one-use credential paths run
without a bus and assert no keyring bootstrap, no secret in logs/artifacts/cache and no
activation of a desktop keyring.  The fake D-Bus helper's denial, cancellation and timeout
states are explicitly simulated and are not claimed as real desktop-provider states;
real denial and user-prompt cancellation remain open.  The provider deadline is now
exercised against a deliberately suspended disposable gnome-keyring daemon for the real
exists/search, read/rotate, store/add and delete paths (§7); each returns bounded `timeout`,
the daemon resumes to a responsive verified `check`, and failed mutations leave the store
revision unchanged.  `credentials status`,
`doctor` and `capabilities` report stable provider reasons (`no_session_bus`,
`provider_absent`, `store_locked`, `access_denied`, `cancelled`, `timeout`, `ambiguous_item`,
`invalid_envelope`, `secret_too_large`, `provider_failure`, `provider_unavailable`,
`libsecret_absent`).  The CMake option `MAD_WITH_LIBSECRET=OFF` builds the unavailable
provider shape and was checked with no session bus; no libsecret build run was confused
with the libsecret-present build.  The package/runtime documentation and six translations
reflect the optional dependency and the runtime image's headless provider-absent state.

### 2. Formula, label-link, source repair and rendering detail

Migration operates on current typed field identities, not text search-and-replace: it tracks
occurrences through joins, predicates, sort descriptors, groups, aggregates, formula tokens
(outside string literals and comments), data-label bindings, label-link references, parent
projections and output keys, child layouts and formatting/locales.  It preserves unrelated
references, aliases, repeated names, label text that coincides with field names and source
digests; compare/check/apply keep a reviewed plan and refuse stale, ambiguous, dangling or
unsupported transformations with per-elementary diagnostics and no partial destination.
Label-link text/URL remains opaque with a warning; formulas in a composed root are preserved
rather than guessed.  Formula and label-link **rendering** remains unsupported and
conditional formatting has no current model representation; both are stated limitations, not
silently approximated.  Grouped rendering fixes address the blank headless group-key binding
and 0/1-based level mapping, nested group boundaries, parent-to-inner propagation, NULL key
comparison, detail retention, pagination, totals, localized captions and composed
root/child rendering.  The review pass also fixed per-query dialect quoting for mixed-driver
compositions, prevented non-root nodes from borrowing root rows, guarded unresolved group
keys, and preserved report-header page breaks (clearing cached pages before report header
layout).  The existing grouped fixture remains 42.50 / 1234.50 / total 1277.00; new fixtures
have separate expectations.

### 3. Focused follow-up detail

* **Reviewed export and cache isolation (Mac).** AppKit captures the open document,
  headless document, selected query, reviewed result and paper at panel open.  Completion
  now validates document, paper and result identity before touching paper state or the
  destination: changed paper, changed document, in-flight/superseded refresh and stale
  query definitions refuse with destination, active paper, dirty state and preview intact;
  cancellation is inert; the reviewed node/paper selection can still export an earlier
  snapshot without persistently mutating active paper.  When a CLI/serve modern publication
  marker (`generation.json` or `publication-format.json`) is present in the document cache
  namespace, AppKit uses a private `mac-designer` directory (falling back to a per-document
  temporary namespace on creation failure); bare `.mdcache` files from AppKit's own
  composed node maps no longer trigger false isolation.  Save As resets the headless
  document's isolated cache path and rebinds the store cache namespace, preserving original
  bytes.  Smoke walkthrough proves the above plus CLI/AppKit publication isolation and
  future-B export.
* **PDF content oracle and benchmark validation.** `scripts/bench/pdf_oracle.swift` and
  `bench_pdf.py` validate rendered PDFs (page count, headings, group captions, rows, totals,
  NULL, Unicode, forbidden wrong-report patterns) outside timed measurements; a structurally
  valid wrong-report PDF is rejected.  `test_bench_pdf.py` 7 tests pass; fixture validation
  evidence is preserved under `/Users/michael/Projects/Reports-Evidence/`.  Sales A/B
  totals 1334.50/1874.50 are checked; CSV `amount,id,label` and layout `id,label,amount`
  remain distinct.  No heavyweight runtime dependency was added.
* **Archive replacement semantics.** `MADArchiveManager.m` and its documentation describe
  staging→destination via two ordinary renames with a `.mbk-*` backup and rollback, not an
  atomic directory exchange; extracted working-copy state is disposable and distinct from
  the durable archive.  Fault injection is now a debug/test-only seam
  (`MADArchiveManagerSetTestReplacementFault`) compiled under `DEBUG`; the environment is
  never read, and a regression test sets `MAD_ARCHIVE_TEST_REPLACE_FAULT` and proves normal
  replacement still succeeds.  Interruption/failed-install behavior is tested on Linux and
  Windows (18/18 each).  Atomic file save, streaming extraction and Unicode/no-chdir
  behavior are preserved.
* **Integrated review findings resolved.** Fixed migration field-decision validation for
  compare-generated add decisions, strict integral/boolean rejection for IDs and rows,
  binding digest/target/endpoint validation, multi-target descriptors, vendor-before-apply
  ordering, all-occurrence retired table tracking, keyword-safe formula replacement,
  tokenizer quote/backslash handling, context identity and delete error propagation;
  layout `preview`/`designer`/`render` capability flags now reflect non-renderable kinds;
  credential provider now probes availability live and maps invalid envelopes to its
  stable error code; credential CLI accepts provider failure reasons; PDF oracle handles
  nil pages and subprocess timeouts; Linux verification now runs the grouped rendering
  suite.  The catalog gained 3 new AppKit error keys and the 25 previously incomplete
  translation entries were completed in de/es/ja/pt-BR/zh-Hans.  No review finding was left
  as a known silent failure; test gaps that remain are noted below.

### 4. Commands and observed results (historical prior-pass run at `754525ceb`; focused corrective results in §7)

```sh
./Mac/build.sh --cli --smoke-test                         # 30 PASS final (clean binary r5463 at 754525ceb)
MAD_LINUX_IMAGE=... ./Linux/build.sh                      # 133/133 ctest, 7 needs, 91 skips
MAD_LINUX_RUNTIME_IMAGE=... ./Linux/build.sh --verify     # after pin update: MADVERIFY 50/50, grouped suite pass
CLI/Tests/run-cli-tests.sh Mac/build/mad-cli/mad           # 232 passed, 0 failed
CLI/Tests/run-authoring-tests.sh Mac/build/mad-cli/mad     # MADAUTHOR 231 passed, 0 failed
CLI/Tests/run-grouped-rendering-tests.sh Mac/build/mad-cli/mad # MADGROUPED 89 passed, 0 failed
CLI/Tests/run-sales-first-report-tests.sh Mac/build/mad-cli/mad # MADQ 38 passed, 0 failed
MAD_SALES_FIXTURE_DIR=/tmp/mad-sales-handoff-24d-final CLI/Tests/run-sales-first-report-tests.sh Mac/build/mad-cli/mad # MADQ 52 passed, 0 failed
CLI/Tests/run-live-tests.sh Mac/build/mad-cli/mad           # 31 passed, 0 failed, 0 skipped
CLI/Tests/run-output-tests.sh Mac/build/mad-cli/mad         # output writer tests passed
python3 -I CLI/Tests/contract-conformance.py Mac/build/mad-cli/mad # 63 contracts
MAD_BIN=$PWD/Mac/build/mad-cli/mad python3 -I CLI/serve-protocol.py # MADSERVE 349 passed, 0 failed
xcodebuild test ... -scheme MAD ...                         # iOS simulator 851 tests, 0 failures (includes report-header break test)
docker run ... dbus-run-session -- bash /src/CLI/Tests/run-secret-service-tests.sh /usr/local/bin/mad # MADSECRET 203/0 (1 live skip); live synthetic MySQL 235/0
run-credential-offline-tests.sh /usr/local/bin/mad no_session_bus # MADOFFLINE 30/0
cmake ... -DMAD_WITH_LIBSECRET=OFF; run-credential-offline-tests.sh ... libsecret_absent # MADOFFLINE 30/0
python3 -I -m unittest discover -s scripts/bench -p 'test_bench_pdf.py' # 7 OK
python3 -I scripts/docs/check_links.py; check_site_facts.py ...; localization checks # clean
```

* Linux runtime verification note: the grouped rendering fix deliberately changed the
  London HTML/html-flow/json-report layout bytes (the pinned group-key/caption content is
  now emitted); CSV/JSON/text/PDF page counts stayed unchanged.  The updated pins are
  recorded in `Linux/verify-cli.sh`, `Linux/README*.md`, Windows docs and
  `Windows/App/Mad.Designer.Windows.Tests/SmokeTests.cs`; the final runtime script run
  reports `MADVERIFY 50 passed, 0 failed` and `PASS Stage 2 grouped rendering`.
* Local final evidence logs are under `/tmp/mad-2.4c-evidence-final/`; sanitized copies and
  baseline benchmark evidence are preserved under
  `/Users/michael/Projects/Reports-Evidence/stage24c-2.5/`.  Test database containers were
  started only for this pass and stopped during cleanup; no personal keyring or credential
  was read or modified.

### 5. Remaining limits and Windows handoff

- **Windows final integrated native verification passed; W05/W06 remain open.**  See
  §8.3 for the final product-tree run (`b426eda30` native build, WPF compiled/tested at
  `2a34cf31d` with only a WPF test-file difference; `BUILD OK 133 executable(s), 0
  failures`; 132 suites/1,438 tests/0 failures; WPF 224/224; client 25/25; serve 396/0;
  authoring 250/0; grouped 89/0; Sales 39/0 and fresh handoff 53/0).  The historical
  baseline at `adecafb3c` remains recorded below for unchanged
  live-provider evidence and provenance.  Baseline clean `mad.exe` (SHA-256 `F18E5F1572F292FAF7523F6D86B90F832AD1455A034F73305772CAFD7F7FDB12`,
  `sourceCommit=adecafb3c…`, `sourceDirty=false`, r5466, protocol 2) built without junction
  or object overrides; BUILD OK 133 executables, native 132 suites/1,437 tests/12 needs/
  5 skips/0 failures, CLI 232/0, authoring 231/0, grouped 89/0, Sales 38/52, serve 347/0,
  contract 63, live 31/0/0, .NET client 25/25, WPF 215/215.  W02/W03 visual/document-badge
  and light/dark/keyboard/localization/high-DPI work remains Windows UI-agent ownership;
  W04 desktop interactive two-crash/Save As, W05 large-report native Windows memory
  profiling, and W06 >100% display scaling remain open.  The pinned protocol-1 CI Windows
  job still fails separately on its stale release asset and was not repinned.
- **Unverified real provider states.** Fake-service denial/cancellation/timeout remain
  simulated; real gnome-keyring access denial and user-prompt cancellation remain
  unexecuted and are not reachable under the non-interactive contract without forcing
  prompts.  Real suspended-provider deadline now passes in the disposable harness
  (`MADSECRET 213/0`, bounded 1–10 s, service resumes); locked collection and live
  synthetic MySQL protected operation passed previously.  The focused suspended-daemon
  section now exercises check, rotate, store/add and delete (`MADSECRET 231/0`, bounded
  3–7.5 s assertion, state revision unchanged and responsive resume); the simulated
  fake-D-Bus denial/cancel/timeout cases remain labelled simulated.
- **Known absent/unsupported features.** Conditional formatting has no representation in
  the current model and was not invented; formula/label-link **rendering** remains
  unsupported; **migration/source repair** of typed fields, formulas and composed
  projections is implemented and tested (formula tokens rewritten by typed identity;
  label-link text/URL preserved with warning; root formulas preserved).  The new
  Apple-only formatter regression test is not mirrored in Linux/Windows suites; grouped
  CLI tests run on macOS, Linux runtime verify and Windows.
- **Historic artifacts and remaining limits.** The original iOS `v9.0RC1` build 4433
  physical comparison remains open; no historic rebuild was attempted.
  `docs/assets/london.html` was regenerated through the CLI export of `London.portable.mad`
  and now matches the approved grouped output (73,544 bytes, SHA-256
  `02162afe9c16ee9c298cec4ad2dc3d9e2ec8dcc414a46df34265b17d8fd34f03`).  Archive
  ownership/ACL/extended-attribute metadata limits and the legacy whole-file fallback
  remain as previously recorded.  WPF W06 display scaling above 100% and >MAX_PATH Windows
  paths remain separate limits.

### 6. Windows workstation diagnostic follow-up (2026-12-14, baseline clean recheck passed at `adecafb3c`)

The remote Windows diagnostic at `6c4f15771` found defects that required source
corrections before a clean native verification could be claimed; the fixes are in the
follow-up commit immediately after this ledger:

- **Clang 20.1.8 Windows codegen crash in `MADReportPDFIsCompleteFile`.**  Removing the
  `@finally` (closing the handle after `@catch`) avoids the static-C-function exception
  tripwire and keeps the close on both success and failure paths.
- **`@encode(BOOL)` is `"i"` on Windows GNUstep**, colliding with integer `NSNumber`.
  Added shared `MADNumberIsBoolean` in `MADFoundation/MADDataType` (type plus
  `NSBoolNumber`/`__NSCFBoolean` class check when the encoding collides) and used it in
  archive requirements, CLI source-plan/migration integer validation, serve `rows`/`query`
  validation and MADQL port validation.  This fixes archive/Rptq/exporter and plan-leaf
  failures without weakening boolean rejection.
- **Windows destination preflight** now recognizes GNUstep's three-character drive-root
  `pathComponents` entry (`C:/`) instead of rejecting every absolute export path.
- **WPF query `0`** is omitted by `EngineService` when sending layout/describe/result
  requests, matching the serve contract's refusal of explicit `0` and defaulting to the
  report query.  **Document-info `resultStale`** now also reports a layout/paper definition
  change relative to the last refresh (`changeRevision` vs the refresh baseline), while
  query-result reads/exports retain query-revision/materialized-result semantics; this
  preserves the serve-protocol layout-authoring export contract and WPF's dirty/stale
  state contract.
- **Windows test/smoke links** now use clang response files (the documented long-worktree
  command-line limit).

Clean recheck at `adecafb3c` (temporary object workarounds discarded; no junction):
`BUILD OK — 133 executable(s), 0 failures` (19m16s); native 132 suites/1,437 tests/12
needs/5 skips/0 failures; `MADArchiveManagerTests` 18/18, `MADPDFExportTests` 6/6,
`MADDocumentRecoveryStoreTests` 18/18, `MADHeadlessDocumentTests` 7 tests/6 needs,
`MADDatabaseSqlite3Tests` 50/50, `MADReportExporterTests` 30/30, live MySQL 44/44, TDS
29/29, PostgreSQL 14/14; CLI 232/0, authoring 231/0, grouped 89/0, Sales 38/0 + fresh
handoff 52/0, serve 347/0, contract 63, live 31/0/0; .NET client 25/25, WPF 215/215
(including both smoke scenarios and updated grouped London pins).  Needs are classified as
DirectoryMonitor 3, Store 1, RptqStoreContext 2, HeadlessDocument 6; 5 benchmark default
scale skips.  Clean logs are copied under
`/Users/michael/Projects/Reports-Evidence/stage24c-2.5/windows-clean/` and remain remotely
under `C:\dev\MAD-wt-stage25-evidence\`; `C:\dev\MAD` was untouched and test DB
containers were stopped.  Automated native protocol-2 verification at `adecafb3c` is therefore PASS;
desktop-only W02/W03/W04/W05/W06 items remain open as listed above.  This baseline
predates the focused corrective commits in §7, whose native Windows rerun is pending.

### 7. Focused corrective and integration pass (2026-12-14, post-`adecafb3c`)

This pass addressed the Stage 2.4C/2.5 review findings and the PR-review findings on the
resulting integration while the Windows UI agent worked on its isolated branch.  Local
commits on `feat/cli-stage2-authoring` (all signed off) are: `67aadd3ca` label-status main
thread; `8fd0dfcd9` reviewed-export identity validation; `34f1f0774` archive fault seam;
`202c704aa` Windows transport query-id validation; `8f13c294e` authoring/credential tests;
`a517518be` London asset refresh; `dbf25d0ab` interim ledger reconciliation; `3ef9b9d36`
viewer refusal/error hardening; `d1da0bb61` archive seam prototype/non-DEBUG guards;
`404668915` required child query-id validation; `31bb6c20b` review test strengthening; and
the ledger update commit containing this section.

#### 7.1 macOS status-label CI investigation

Actions run `49353961375`, attempt 1 job `151882558040`, failed in `Run the app's unit
tests` at `MADStatusLabelRefreshTests.m:313` (`the label never displayed the refresh
phase`); attempt 2 was cancelled and establishes nothing.  The test called
`updateRefreshStarted`, waited only a fixed 0.25 s by running the main run loop, and then
asserted the label history; the configured product path unconditionally queued every
status update to the main queue even when already on the main thread.  The CI transcript
showed the refresh and formatting states ultimately present in history; the test ran on
the main thread.  A local pre-fix focused repetition (20 iterations) did not reproduce the
CI load/timing failure, so the race is recorded as investigated but locally unreproduced.
The product now updates synchronously when called on the main thread and still marshals
background callers; the test waits on the observable history with a bounded run loop and
also asserts immediate main-thread delivery (no fixed sleeps, retries or weakened
assertions).  Focused simulator run: `MADStatusLabelRefreshTests` 4/4, target test 0.002 s
(`integration/status-label-tests.log`).  Confirmation still requires the next integrated
macOS CI run.

#### 7.2 Reviewed export identity and paper state

`MADMacViewerViewController` now captures document, headless document, query, reviewed
result and paper at panel open and validates identity before touching destination or paper
state: changed document/headless identity refuses with viewer code 4, changed active or
rendered paper with code 5, accepted nil destination with code 6, unknown format with
code 2 naming the identifier, and an exporter returning failure without an error fills
code 7.  Errors use the named `MADMacViewerErrorDomain` (`com.everydayapps.mad.viewer`)
and `NS_ENUM` codes; cancellation is a no-op; changed unrendered paper selection and
changed node selection export the captured snapshot without persistent paper mutation;
the offline prior result remains exportable.  The unreachable paper-switch/restore block
was removed.  The Mac smoke suite passes all 30 checks including independent active-paper
and rendered-paper guards, changed document, replaced headless document, nil destination,
unknown format, cancellation, and captured node/paper-selection exports
(`integration/mac-smoke.log`).

#### 7.3 Archive replacement fault seam

`MADArchiveManager.m` no longer reads `MAD_ARCHIVE_TEST_REPLACE_FAULT` from the
environment.  The fault setter `MADArchiveManagerSetTestReplacementFault` is declared
before its definition and compiled under `DEBUG`; tests call the explicit setter, and an
env-immunity regression sets the old environment variable and proves normal replacement
installs the archive bytes with no leftover siblings.  Repository Linux/Windows developer
builds define `DEBUG=1`, so their Debug-configuration engine binaries contain the
explicitly callable test setter; Release configurations omit it.  The seam-using rollback/
interruption tests are guarded for non-DEBUG test configurations (reporting NEED rather
than failing to link), while the env-immunity test runs in both configurations.  Linux
Debug suite: `MADArchiveManagerTests tests=18 needs=0 skips=0 failed=0`
(`integration/linux-build.log`).  Windows baseline at `adecafb3c` ran 18 pre-seam tests;
HEAD registers 19 tests and awaits the final native Windows run.

#### 7.4 Windows transport query identities

In `EngineService`, query id 0 remains the WPF root/default sentinel and is omitted from
optional-scope requests; negative optional query ids throw `ArgumentOutOfRangeException`
locally before starting or calling the engine; required child query ids in
`AddUpstreamAsync` must be positive.  Focused tests exercise the helper and public methods
across query, layout, export, node-result and connection APIs, plus zero/negative child
ids, asserting the engine never starts.  These C# changes were not compiled or run on
macOS; they await the final native Windows build and test run.

#### 7.5 London asset, ledger and localization reconciliation

`docs/assets/london.html` was regenerated through the documented deterministic CLI export
and byte-compared with a fresh build: 73,544 bytes, SHA-256
`02162afe9c16ee9c298cec4ad2dc3d9e2ec8dcc414a46df34265b17d8fd34f03`.  The ledger
distinguishes the pre-corrective Windows baseline `adecafb3c` from post-base work still
awaiting native Windows verification, separates automated from interactive evidence, and
records formula/label-link migration separately from unsupported rendering and absent
conditional formatting.  The catalog now has 1,027 literal keys with all new export
refusal/fallback messages translated in de/es/ja/pt-BR/zh-Hans; static docs/localization/
source-list checks pass (`integration/static-checks.log`).

#### 7.6 Linux provider deadline and migration refusal coverage

`run-secret-service-tests.sh` passes `MADSECRET 231 passed, 0 failed` locally with the
disposable gnome-keyring daemon suspended to exercise the real bounded deadline across
`credentials check` (exists), `rotate` (read), `add`/store (store) and unbound-profile
`delete` (delete): each reports `timeout` within a 3,000–7,500 ms assertion; a verified
same-PID `SIGCONT` resumes it; a real `check` returns bound, provider reports available,
store revision is unchanged after the failed mutations, and same-revision delete succeeds;
synthetic timeout secrets are absent from logs/artifacts/config/tmp; cleanup tracks and
resumes a suspended daemon on all exit paths and verifies the daemon executable before
stopping it.  The prior live synthetic MySQL protected-operation run remains 235/0 with
the earlier script; fake-service denial/cancel/timeout remain labelled simulated and real
denial/user-prompt cancellation remain unverified.  Authoring tests pass `MADAUTHOR 250
passed, 0 failed` with separated boolean leaf (`unknown-leaf`) and boolean occurrence
(`unknown-occurrence`) refusals, top-level and per-change stale bindings,
target-without-bindings, and input/output-unchanged assertions.  Linux rebuild/ctest
result: 133/133 tests passed (7 needs, 91 skips), `MADArchiveManagerTests tests=18 needs=0
skips=0 failed=0` (`integration/linux-build.log`).  Local test/static logs are copied
under `/Users/michael/Projects/Reports-Evidence/stage24c-2.5/integration/`.

#### 7.7 Review and integration state

The PR-review toolkit agents (code, tests, silent failures, comments) reviewed the
corrective commits; their material findings were addressed in the follow-up commits above
(error-code fallback, independent paper guards, nil destination, dead code removal,
non-DEBUG seam guard, required query-id validation, stale-binding/boolean test separation,
deadline coverage and cleanup, and ledger overclaim corrections).  The Windows agent's
bundle and evidence were not present at `C:\dev\MAD-Intake\WPF-adecafb3.bundle` /
`C:\dev\MAD-Intake\Evidence` when the local work completed, so no Windows WPF commits
were integrated and no push was made separately; the branch remains local with signed
commits ready for bundle verification/cherry-pick and final native Windows verification.

### 8. Windows WPF integration, recovery lifecycle correction and final integrated verification (2026-12-14)

#### 8.1 Windows handoff verification and integration

The Windows handoff bundle was retrieved with `scp` into the private local directory
`/Users/michael/Projects/Reports-Evidence/windows-handoff-8f974cc6/`; its local SHA-256
matched the fresh remote `Get-FileHash`:
`A277D3A167D0A60E5409C6E235B13B77D16BFE629681C6FE7202FD3A5565B552`.
`git bundle verify` passed, the bundle declared prerequisite/base
`adecafb3c62648191f2ec15de5380b2444e5dfcb` and contained HEAD
`8f974cc65c5bc8e2e37c0b0f376640a55070028a` — one linear commit, authored and committed
by Michael Thomason with a `Signed-off-by` trailer.  Its six files are WPF presentation
and associated tests only: `MainWindow.xaml`, `Theme.xaml`, `DocumentViewModel.cs`,
`MainWindowViewModel.cs`, `DocumentStatusPresentationTests.cs`, `ShellSurfaceTests.cs`;
it does not overlap the local `EngineService` transport changes.

The commit was cherry-picked onto the integration branch in order with sign-off as
`6f678220b16ae0cb25de00eaf6c24a083e08f916`, preserving authorship and message.  The
evidence report, logs, before/after screenshots and `w01`/`w04` artifacts are preserved
outside git under
`/Users/michael/Projects/Reports-Evidence/windows-handoff-8f974cc6/Evidence/`; the
before/after screenshots were inspected.  They show the removed persistent result/autosave
pills, the retained document-type badge, quiet contextual result text, the File-menu
autosave preference, full paused-save conflict and recovery-failure alert bars, light/dark
presentation, German narrow 1024x700 layout, the Sales reviewed-generation export, the
two-crash Unicode recovery and the conflict refusal.  No raw machine evidence or
screenshots were committed.

Windows-agent-reported automated runs at the handoff tip: WPF 221/221 (six new tests),
client 25/25, Sales fresh handoff 52/52, plus the interactive W01/W04 scenarios and
restored settings recorded in `report.md`.  The newly integrated WPF test suite adds one
more recovery-alert regression test and review-driven error-visibility/failed-open/preview
assertions; final counts are in §8.3.  W05 large-report Windows memory profiling and W06
>100% display scaling remain unexecuted; 100% DPI and the 1024x700 narrow layout were
verified.

#### 8.2 Shared recovery error lifecycle correction and field-order verification

`MADCLIServeRecoveryCheckpoint` now clears `entry.recoveryError` after a successful
checkpoint.  The unchanged-revision branch propagates and records `touchSession` failures
(a successful refresh clears the error), and when the recovery store commits the
checkpoint/revision sidecar but returns failure because metadata or lease publication
failed, the handler reports the committed checkpoint explicitly, updates the covered
revision, and a retry takes the unchanged-refresh path instead of writing a duplicate
checkpoint.  Successful discard clears the owned session's recovery error, covered
revision and recovered-from lineage.  In WPF, `DocumentViewModel` keeps `document-info`
authoritative for recovery errors, clears its error on successful discard, advances the
recovery epoch on discard so an in-flight checkpoint cannot restore a deleted session,
and only suppresses a toolbar error when it exactly duplicates the autosave pause reason
already shown in the alert bar.

Deterministic regression coverage (`CLI/serve-protocol.py`, run on macOS/Linux/Windows
where available) establishes: a failed checkpoint exposes its error while preserving the
last valid durable checkpoint and its recoverable identity; a subsequent successful
checkpoint clears the obsolete document-info error, advances the durable sequence and
produces a new checkpoint recoverable in a fresh process with both edits; repeated
failures cannot clear an unresolved error; blocking `session.json` makes the unchanged
revision `touchSession` refresh fail while preserving checkpoint identity and clears on
successful refresh; blocking metadata publication after checkpoint commit reports the
committed state, and retry refreshes without a duplicate checkpoint; successful discard
clears the unresolved recovery error and session state; the saved source bytes remain
unchanged throughout.  WPF `DocumentStatusPresentationTests` adds a real-window STA test
showing the recovery alert, repeated failure, engine document-info clear after success,
fresh recoverable checkpoint and alert hide; it also covers unrelated toolbar errors
while autosave is paused, preference toggle visibility, failed open while a document is
open, and stale-preview clearing.

Sales field-order contract verified without changing projection ordering: the canonical
`Sales.mad` emitted `fields` array and compiled `describe`/result/CSV order are
`amount,id,label`, while its rendered data-field elements are `id,label,amount`; the
`layout init --style table` leaf initializer sorts fields, page-header labels and
data-field elements alphabetically to `amount,id,label`.  `run-sales-first-report-tests.sh`
now pins all of these distinctions.  The new assertion also exposed a cross-platform
determinism defect: default layout generation ordered fields through the
`fieldsByOutputKey.allValues` dictionary, whose equal zero `outputIndex` values left
single-leaf reports in hash order (`label,id,amount` on Linux versus
`id,label,amount` on macOS/Windows).  `b426eda30` derives the layout field list from the
program's explicit output order; compiled result ordering is unchanged.

#### 8.3 Final integrated verification

The final product source tree before this ledger-only commit is
`2a34cf31d0a553b8b086cbac20b36e2c48c0c34a` (previous local commits preserved above plus
`6f678220b` WPF, `029571976` recovery clearing, `30c873c83`/`a7e41f658` Sales order
coverage, `181de57a0` review corrections, `b426eda30` deterministic canonical layout
field ordering and `2a34cf31d` WPF test call-site correction).  The native Windows engine
was built at `b426eda30`; the only source difference to `2a34cf31d` is that WPF test file.

- **macOS (final product tree):** Mac smoke **30/30 PASS**; focused
  `MADStatusLabelRefreshTests` **4/4** (target test 0.002 s); `CLI/serve-protocol.py`
  **MADSERVE 398 passed, 0 failed**; authoring **MADAUTHOR 250/0**; grouped
  **MADGROUPED 89/0**; Sales normal **MADQ 39/0** and fresh handoff **MADQ 53/0**; CLI
  **232/0**; contract **63**; static docs/site/localization/source-list checks clean.
  `docs/assets/london.html` remains the regenerated 73,544-byte grouped output with
  SHA-256 `02162afe9c16ee9c298cec4ad2dc3d9e2ec8dcc414a46df34265b17d8fd34f03`.
- **Linux (final product tree):** rebuild/ctest **133/133** passed (7 needs, 91 skips),
  archive **18/18** Debug; runtime verify **MADVERIFY 50 passed, 0 failed**, including
  `serve protocol`, `Stage 2 authoring surface`, `Stage 2 grouped rendering` and
  `Stage 2 first editable report` (`integration/final/linux-verify.log`).
- **Windows native (final product tree):** clean build in `C:\dev\MAD-wt-final-30c873c`
  with pinned C libraries reused unchanged: **BUILD OK — 133 executable(s), 0 failures**;
  `mad.exe` SHA-256
  `B4B249D903B2BA33172ECF461A50F8A704D37331DC9BE877EE08E0009978BA12`,
  `sourceCommit=b426eda30b4715045f84f33287ba055e4bc597d9`, `sourceDirty=false`, engine
  9.1 `r5484`, protocol 2; native **132 suites / 1,438 tests / 12 needs / 91 skips / 0
  failures** (43 MySQL + 29 TDS + 14 PostgreSQL provider-live skips because test DB
  servers were not running, plus 5 benchmark; unchanged provider-live evidence retained
  from baseline `adecafb3c` 44/44, 29/29, 14/14); `MADArchiveManagerTests` **19/19**,
  `MADDocumentRecoveryStoreTests` **18/18**, `MADPDFExportTests` 6/6,
  `MADDatabaseSqlite3Tests` 50/50, `MADReportExporterTests` 30/30
  (`windows-native-build-utf8.log`).
- **Windows .NET (final product tree):** compiled and run at `2a34cf31d`; WPF **224/224
  passed, 0 failed** (215 baseline + 6 WPF presentation + 2 transport + 1 recovery alert;
  filtered new recovery test passed), client **25/25** (`windows-dotnet-wpf.log`,
  `windows-dotnet-client.log`).
- **Windows CLI/protocol (final product tree):** `MADSERVE 396 passed, 0 failed` (2
  OS-skipped missing-source checks compared to macOS 398); `MADAUTHOR 250/0`;
  `MADGROUPED 89/0`; Sales normal `MADQ 39/0` and fresh handoff `MADQ 53/0`; CLI
  `232/0`; contract `63`; `run-live-tests.sh` skipped 4 with no database servers running
  (baseline 31/0/0 retained for unchanged components).
- **Windows cleanup:** inspected `%APPDATA%\MAD\preferences.json`: test-created
  `{"AutomaticSave":false}`, SHA-256
  `594E47510017758CF448A789B5ABFAA7E1A0D3B21DF3797767E4C8899117E9B7`, creation
  15:10:36, last write 15:31:34 unchanged across final verification, no MAD processes;
  restored original absence by removing only that file.  `recent.json` (297 bytes,
  user's three entries) preserved untouched.
- **PR review:** four PR-review-toolkit aspects reviewed the integrated WPF/recovery
  diff; substantive findings were corrected in `181de57a0`/`a7e41f658` and the Linux
  layout-order verification defect in `b426eda30`: unrelated errors
  hidden while autosave paused, stale recovery error after discard, post-commit
  checkpoint state/duplicate retry, client-side clearing of unrelated recovery errors,
  blocker cleanup on exception paths, exact error assertions, failed-open and preview
  state coverage, and Sales field/header order assertions.  Remaining lower-priority
  items are recorded under limits below.

#### 8.4 Remaining limits and recommendation

- **Actual product limits (not failures of this pass):** W05 large-report Windows memory
  profiling remains unmeasured; W06 >100% DPI/window scaling was not exercised (100% DPI
  and 1024x700 narrow layout were); real non-interactive gnome-keyring denial and user
  prompt cancellation remain unverified (fake-service states remain labelled simulated);
  the original iOS `v9.0RC1` physical comparison remains unexecuted; conditional
  formatting has no model representation and formula/label-link rendering remains
  unsupported (migration is implemented); archive ownership/ACL/extended-attribute limits
  and WPF >MAX_PATH paths remain as previously recorded; WPF live-region announcements
  are configured with `LiveSetting`/automation names but were not verified with a real
  screen reader, and two obsolete string keys remain in the Windows dictionaries.
- **Environmental/optional gaps:** the pinned protocol-1 Windows CI job still fails on
  its stale v0.8.0 release asset and was not repinned; native protocol-2 Windows
  verification is source-built and separate.  The repository Linux/Windows developer
  builds define `DEBUG=1`, so Debug-config engine binaries contain the explicitly callable
  archive test setter (never environment-triggered); Release builds omit it.
- **Recommendation:** keep PR #111 open through final CI; merge after required checks are
  green and this verification is accepted.  Do not begin MADQL implementation in this
  engagement.
