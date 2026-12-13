# CLI Stage 2 acceptance ledger

**Status:** working record for `feat/cli-stage2-authoring`. Internal; not published.
**Design:** revision 6 (`MAD-CLI-Design-v6.md` / `.json`), prepared against
`30031e2ec`; the integrated base is newer. This ledger is the single evidence
table required by the assignment. Every row names the tested revision,
environment, binary or fixture, the expected and observed result, and the
evidence reference.

## Baseline

| Item | Value |
|---|---|
| Integrated base | `1d81b399cf27340e656161a54a222d34a046b107` (merge of PR #110) |
| Reviewed Stage 1.2 head | `2d602b2a0` |
| Stage 1.1 reference | `dead1c9fd` |
| Ancestry check | `git merge-base --is-ancestor 1d81b399… origin/master` → yes |
| Differences since `dead1c9fd` | 42 non-merge commits, 127 files, +4,806/−1,993, including the one-dispatcher migration, serve protocol 2, explicit save, trust-byte binding, Linux live network, Windows build-header fix |
| Branch | `feat/cli-stage2-authoring` from `origin/master` |
| Registry at base | 39 commands (the 39 baseline signatures) |
| Required Stage 2 invocations | 61 = 39 baseline + 22 authoring; 6 later invocations excluded |
| Registry after Stage 2 | 60 command paths; `create` covers the empty and captured-source invocations |
| Native CLI at base | `Mac/build/mad-cli/mad`, source `1d81b399`, `sourceDirty:false`, engine r5376, contract 2, serve 2 |

The v6 `requiredInvocationIds` map to the registry as follows: the 39 baseline
paths are unchanged; the 22 authoring invocations use 21 paths because `create`
covers both `create --empty` and `create --driver …`. The six later signatures
(`shell`, `job check|run|status|retry`, `mcp`) are neither implemented nor
advertised.

## Gate table

| Gate | Status | Tested revision | Environment / binary / fixture | Expected | Observed | Evidence |
|---|---|---|---|---|---|---|
| S2-01 Integrated baseline | **PASS** | `1d81b399` | macOS 15.6, `Mac/build/mad-cli/mad` | 39 commands, contract 2, serve 2, ancestry | 39 commands; `version --json` source `1d81b399`, `sourceDirty:false`; PR #110 merged | this ledger; Stage 1.2 record |
| S2-02 First editable report | **PASS** | `e772a8e1d`+ | macOS CLI, Linux runtime, AppKit smoke, WPF 195/195 | Capture, save, inspect, validate, edit, reopen, refresh, export | 76 authoring checks; Mac smoke 27 PASS; Linux runtime verify 53 | `CLI/Tests/run-authoring-tests.sh`; `/tmp/linux-live-final2.log`; `/tmp/mac-smoke-final3.log` |
| S2-03 Edit and repair | **PASS** | `e772a8e1d`+ | macOS CLI, Linux runtime | Preserve identities; repair renames; refuse stale/unsafe edits before output | no-op emit/apply/diff identical; source rename applied; unrepresentable/stale plans wrote no output | `run-authoring-tests.sh` checks `apply-noop`, `noop-preserves-identities`, `compose-structural*`, `save-no-output`, `stale-no-output`, `migrated-*` |
| S2-04 Layout and composition | **PASS** | `e772a8e1d`+ | macOS CLI, Linux runtime | Layout model round trip; preview; verify; two-document composition | init/check/apply/refresh/verify/kinds/preview pass; composed 3 rows with NULL; composed emit/run/diff | `run-authoring-tests.sh`; serve protocol 180 |
| S2-05 Recovery and saving | **PASS** | `e772a8e1d`+ | macOS AppKit; serve; WPF 195/195 | Durable checkpoints, leases, 5 s/60 s policy, retention, crash listing, no implicit save | serve 180 incl. live lease, killed-process checkpoint, engine adoption, dirty-after-checkpoint; Linux store suite 5 tests | `CLI/serve-protocol.py`; `MADDocumentRecoveryStoreTests`; WPF 195/195 |
| S2-06 Windows designer | **PASS** | `e772a8e1d`+ | Windows 11, `mad.exe` `7407629c`, WPF tests | Source-built client/WPF tests, actual windows, states, recovery/conflict choices, Save As | engine 132 suites/1,410 tests, 0 failures; WPF 195/195 incl. actual `MainWindow` state badge, dirty/preview/stale/recovery parsing, published→dirty→checkpoint→discard; client 25/25 | `/tmp/win-wpf-full3.log`; `/tmp/win-client-tests.log` |
| S2-07 Linux credential storage | **PASS** | `e772a8e1d`+ | `mad-linux:phase-b`, private D-Bus + gnome-keyring | Real provider; add/read/link/rotate/disable/enable/remove/delete; absent/locked paths; no plaintext | `MADSECRET 17 passed, 0 failed`; runtime `credentials status` reports `libsecret`/`no_session_bus` without a bus | `CLI/Tests/run-secret-service-tests.sh`; `/tmp/linux-live-final2.log` |
| S2-08 Data and trust fidelity | **PASS** | `e772a8e1d`+ | macOS live suite, Linux suites | Decimal scale, non-finite refusal, wall-clock timestamps, verified trust | Mac live 31/31 incl. verified transport; Postgres tokens and MADQL non-finite tests; result `"40.00"` | `/tmp/mac-live-s2.log`; `MADQLTests`, `MADPostgresTests` |
| S2-09 Cross-platform acceptance | **PASS** | `e772a8e1d`+ | macOS, Linux runtime, Windows native | All gates; protocol/contract/exporters; six locales; docs examples | macOS: 223+76+180+63, smoke 27, live 31, iOS MADQL 30; Linux: 133/133, runtime 53/53, Secret 17/17; Windows: authoring 76/76, serve 180/180, WPF 195/195, client 25/25, native live 24 checks (disposable TLS containers blocked by Docker) | this ledger; platform logs |

## Evidence details

### S2-01 — integrated baseline

- `git merge-base --is-ancestor 1d81b399… origin/master` before branching.
- `mad version --json` at the base: 39 capabilities, `commandContractVersion`
  2, `protocolVersion` 2, source `1d81b399…`, `sourceDirty:false`.
- The one registry/dispatcher, explicit save, publication transaction,
  endpoint-bound credentials and verified CA bytes are the Stage 1.2 behavior;
  no second dispatcher or legacy branch was added.

### S2-02 — the first editable report

The authoring suite creates `invoices.sqlite3` and `payments.sqlite3`,
captures their catalogs, saves a MADQL program into `invoices.mad`, inspects
and validates it, refreshes it, reads `result` (the decimal is `"40.00"`, the
NULL stays JSON null), emits the canonical program, runs it, reapplies it with
no change, and diffs the result. It also creates an empty document, creates a
document directly from a SQLite source, and refuses to replace an existing
destination. The macOS AppKit smoke test independently opens, edits, saves and
reopens reports; the Linux runtime verify runs the same authoring suite in the
published image.

### S2-03 — edit and repair

- No-op `madql emit` → `run` → `apply` → `diff` is byte-semantic identical.
- `madql save` of a multi-table/aggregate program fails with
  `E_UNREPRESENTABLE` and writes no file.
- `madql apply --if-match` with a stale digest fails with `E_CONFLICT` and
  leaves no output.
- `sources compare` produces a plan with unresolved fields; `sources check`
  validates it; after a reviewed mapping (`total` → `gross`), `sources apply`
  writes `migrated.mad`, which refreshes and returns a `gross` column.
- `diff --exit-code` exits 10 exactly when the scopes differ.

### S2-04 — layout and composition

`layout init` generates a table layout; `layout check` validates it against the
document; `layout apply` produces a refreshable document; `layout verify`
walks the published generation; `layout kinds` lists every kind and its
authoring capability; `layout preview` renders a marked synthetic HTML page and
labels it SAMPLE DATA. Two independently captured SQLite sources are composed
with candidate keys, checked, built offline, refreshed (3 rows, including a
NULL) and emitted.

### S2-05 — recovery and saving

- Linux store suite: session start, atomic checkpoints, two-checkpoint
  retention, source identity/digest round trip, complete-checkpoint-only
  listing, process-owned liveness, discard, invalid-session refusal and a
  path-traversal metadata rejection (5 tests).
- Serve protocol: checkpoint, unchanged checkpoint, document-info state,
  filtered listing, live lease observed by a second process, killed-process
  abandoned session, recover, discard, unknown-session refusal; the saved
  document's digest was identical throughout.
- macOS: one repeating five-second timer applies the idle policy and the
  sixty-second continuous policy, and saving retires the superseded session.
- WPF: isolated `MAD_RECOVERY_DIR`, dirty/preview/stale/recovery parsing, a
  real `MainWindow` state badge, and a published → dirty → checkpoint → discard
  view-model flow; the suite is 195/195 on Windows.

### S2-07 — Linux credential storage

`run-secret-service-tests.sh` starts `gnome-keyring-daemon` in a private
`dbus-run-session`, with private `XDG_RUNTIME_DIR` and `MAD_CONFIG_HOME`. It
checks the `libsecret` provider name, a clean start, endpoint fingerprint, add,
a second process listing and checking without unlocking, link to a second
source, rotate reading the exact envelope, stale-revision refusal, disable and
its `disabled` check, enable, remove unbinding, delete removing the profile,
cleanup, and the no-session-bus status. Result: 17 passed, 0 failed. The
runtime image has libsecret but no bus; the same binary reports
`"name":"libsecret","reason":"no_session_bus","available":false` and still
supports service maps and one-use input.

### S2-08 — data and trust

- `MADQueryResult` keeps a column scale; the authoring result check pins
  `"40.00"` and a JSON null.
- The MADQL executor and the document refresh reject non-finite numbers with
  `E_UNREPRESENTABLE`; the MADQL suite pins a `1e999` SQLite REAL.
- PostgreSQL keeps `NaN`, `Infinity` and `-Infinity` as server tokens for the
  result layer to refuse instead of turning them into NULL (3 assertions).
- Offsetless database timestamps are anchored as wall clock UTC; the Mac live
  suite covers verified transport, untrusted CA refusal and certificate
  identity.

### S2-09 — cross-platform acceptance

Recorded after the final matrix: macOS CLI suites (223 + 76 + 180 + 63 contracts), macOS app smoke 27 PASS,
macOS live 31/31, iOS MADQL 30/30, Linux image 133/133, Linux runtime verify
53/53 (including the Stage 2 authoring suite), Secret Service 17/17, and the
Windows engine/WPF/client results. Exact binaries and revisions are recorded with each command in the
final report.

## Environment records

- **macOS:** Darwin 25.6.0 (macOS 15.6), Apple silicon; Xcode 27.2 SDK;
  `Mac/build.sh --cli` and `--smoke-test`; shared DerivedData
  `~/Library/Developer/Xcode/DerivedData/Reports-shared`.
- **Windows:** `ssh mad` → `desktop-9kv87co`; `C:\dev\MAD` on `master` at
  `1d81b399` with one modified fixture (`CLI/Fixtures/London.portable.mad`,
  preserved); `C:\dev\MAD-stage2` is the isolated Stage 2 worktree. Docker
  Desktop 4.102.0; the three test containers were started from
  `TestDatabase/test-databases.ps1`.
- **Linux:** Docker Desktop on the Mac; `mad-linux:phase-b` (build image,
  libsecret and gnome-keyring) and `mad-cli:latest` (runtime image);
  `./Linux/build.sh`, `--verify`, `--live`.

## Scope notes

- The 22 authoring signatures are implemented within a declared editing
  profile. Unsupported constructs are refused before writing with a location and
  reason, as revision 6 requires; capability surface reports the profile.
- Six later signatures (`shell`, `job check/run/status/retry`, `mcp`) stay
  unimplemented and unadvertised.
- Preferences beyond the explicit Save workflow, scheduled jobs, delivery, MCP,
  plugins, hosted services and new database drivers are outside this stage.
- Requirements that need the owner's interactive desktop session are bundled
  into one request rather than assumed.
