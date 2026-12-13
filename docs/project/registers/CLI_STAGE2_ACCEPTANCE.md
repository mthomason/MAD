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
| S2.2-1 Windows recovery | Windows | **BLOCKED** | Not executed in this pass | Same second-crash contract on the source-built Windows engine and WPF | Owned by the Windows agent; the store contract is shared | Windows handoff below |
| S2.2-2 atomic claim and discard | Linux headless | **PASS** | `ctest -R MADDocumentRecoveryStoreTests` | Claim after discard refused; discard after claim refused; simultaneous claims have one winner; stale handle cannot lose the winner's checkpoint; unrelated handle usable; injected write failure and untitled restart | All passed in the 15-test suite; eight simultaneous claims gave exactly one claim and one replacement checkpoint; tombstone, sidecar and failed-seed lease-release assertions passed | `Linux/Tests/MADDocumentRecoveryStoreTests.m` |
| S2.2-2 handle ownership in AppKit/serve | macOS | **PASS** | AppKit smoke and serve protocol above; Linux token tests | Distinct handles in one process cannot adopt the same live checkpoint; legitimate retry with the owner token succeeds | AppKit/serve recovery flows passed; the store suite refused a distinct token and accepted the owner-token retry | `MADDocumentRecoveryStore.h/.m`; `Mac/Tests/MADMacSmokeTest.m`; `CLI/Tests/serve-protocol.py` |
| S2.2-2 Windows file sharing | Windows | **BLOCKED** | Not executed in this pass | Discard and replacement while a Windows handle is closing | The design writes the tombstone under the lock and removes afterward; only a Windows run can prove the sharing path | Windows handoff below |
| S2.2-3 Sales offline and trace control | macOS CLI | **PASS** | `CLI/Tests/run-sales-first-report-tests.sh Mac/build/mad-cli/mad` | Move the bound source aside, prove absence, complete offline authoring with zero trace events, restore before export; exact output order | `MADQ 30 passed, 0 failed`; the positive trace control recorded `source-open sales`; offline trace empty; source moved and restored; source digest unchanged; ordered outputs `amount, id, label` | `CLI/Tests/run-sales-first-report-tests.sh` |
| S2.2-3 Sales handoff at the actual path | macOS, ordinary user `michael` (uid 501) | **PASS** | `MAD_SALES_FIXTURE_DIR=/tmp/mad-sales-handoff-clean3 CLI/Tests/run-sales-first-report-tests.sh Mac/build/mad-cli/mad` | Fresh directory, every copy checked, digest match, no missing/unreadable/stale artifacts, refresh, independent bindings, four rows, NULL label, exact amounts and total 1334.50, invalid destination refused | `MADQ 44 passed, 0 failed`; 9 expected artifacts copied; copied source digest matched; `rows=4 total=1334.50`; labels `Café`, empty (NULL), `日本`, `Zürich`; amounts `40.00`, `60.00`, `1234.50`, `0.00`; invalid directory destination exited 5 with no success message | `CLI/Tests/run-sales-first-report-tests.sh`; `/tmp/mad-sales-handoff-clean3` (regenerable) |
| S2.2-3 Windows handoff execution | Windows | **BLOCKED** | Not executed in this pass | Run the verified fixture command with the source-built `mad.exe` | Fixture and expected results below; owned by the Windows agent | Windows handoff below |
| S2.2-4 grouped field rename | macOS CLI | **PASS** | `CLI/Tests/run-authoring-tests.sh Mac/build/mad-cli/mad` | Group by `region`, migrate `region→territory` and `amount→gross` through compare/check/apply, refresh and render; preserve bindings, layout, group membership and totals | `MADAUTHOR 121 passed, 0 failed`; 4 rows; group headers North/South; group totals `42.50` and `1234.50`; report total `1277.00`; emitted group field `s.territory`, header binding `s.territory`, detail `s.gross`, group aggregate `s.gross` scope group index 1, report aggregate `s.gross` | `CLI/Tests/run-authoring-tests.sh`; `CLI/Source/Authoring/MADCLILayoutInterchange.m`; `MAD/Source/MADSectionsLayout.m` |
| S2.2-4 formula and label-link refusal | macOS CLI | **PASS** | Same authoring suite; two fixtures, each with one opaque element | Refuse with location, reason, unchanged inputs and no output | Both applies exited 6 with `E_UNSUPPORTED`, named the element id, stated the expression/link cannot be rewritten, wrote no destination, and left the archive digest unchanged | `CLI/Tests/run-authoring-tests.sh`; `MADCLISourcesCommands.m` |
| S2.2-4 supported formula/link migration | — | **OPEN** | Required v6 migration is not implemented | Rewrite formula dependencies and label-link references by identity | Deliberately open in S2-03; the safe refusal is the implemented behavior, not a claim that migration exists | `docs/developers/cli.md` §3.12; this ledger |
| S2.2-5 regression suites | macOS and Linux | **PASS** | Commands below | The affected native and headless suites stay green | CLI 223/223; authoring 121/121; Sales 30/30 and handoff 44/44; serve 225/225; contracts 63; iOS MAD 836/836; Linux ctest 133/133; runtime verify 49/49; docs checks 0 findings | named suites |
| **Overall** | | **BLOCKED** | Windows and the Linux provider pass are unexecuted | Every platform gate | macOS and the Linux headless contract are verified at `4841c4c4a`; overall acceptance still waits on the Windows agent and the Linux provider pass | this ledger |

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
