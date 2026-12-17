# TASKS.md

The engineering task queue for _MAD Designer_.

> **Agents: maintain this file, do not act on it.** Add, re-status, and link tasks as
> work proceeds, but do not start work on an entry just because it is listed here.
> Pick up a task only when the user asks for that task by name or number.

## How this relates to the other tracking files

The tracking files are deliberately different things:

* `BUGS.md` — the **defect register**. Observed wrong or suspicious behaviour with
  status (`Confirmed`, `Investigate`, `Quirk`/`Intentional`) and evidence; not a queue.
* `TECHNICAL_DEBT.md` — maintainability, resource-cost, duplication and test-divergence
  findings with a concrete consequence; evidence, not a queue.
* `DESIGN_ISSUES.md` — unanswered decisions with affected contracts, options, costs and
  owner; approved decisions link the authoritative design. Agents never approve them.
* `TODO.md` — the user's **product wishlist** (never edit by agents). Features and ideas,
  written by hand.
* `TASKS.md` — this file, the **approved engineering queue**. What is actively being
  worked, in order, with enough context to start cold. Entries cross-link the registers
  (for example `BUG-004` or `DESIGN-001`) rather than copying findings; recording a
  finding never queues work.

Status key: **Open** · **In progress** · **Blocked** · **Done**.

> **Repository note (2026-11-29):** `Scrimpter` moved to
> <https://github.com/mthomason/Scrimpter>. Its design record stays in this
> repository at `docs/project/design/MAD_SCRIPTING.md`. Nothing in this repo
> builds or tests it any more.

---

## 1. Keychain and credential flow — highest priority

**Status:** Open — the user has asked to return to this.

The user's words: *"It seems like this keychain flow is very important to getting right,
or no one will ever use the software."* Saving a database password is what makes a
document usable, so a broken prompt sequence blocks the whole product.

**What goes wrong today.** On create-document, the app presents **two competing
password prompts**:

1. The app's own `MADOperationPromptPolarQuestion` alert — "Save to Keychain" Yes/No.
2. The **system** Passwords-app sheet — "Update Password?" with *Not Now* / *Update* —
   which appears **on top** of the app's alert.

The user clicked *Update* on the system sheet, then *Yes* on the app's alert, and only
then did the document get created. Saving and deleting a password is otherwise broken.

**Where to look.**
* `MADFoundation/Source/MADKeyChain.m` — the `SecItem*` wrapper. Note it was recently
  fixed: `-deleteSavedPasswordForKey:error:` was swallowing failures and dereferencing a
  `NULL` error out-parameter. Deletion failures now surface, which may be part of the
  user-visible wonkiness.
* `MADDesigner/Source/` — `MADOperationKeyChainPut`, `MADOperationKeyChainGet`,
  `MADOperationKeyChainDeletePassword`, `MADOperationGetCredentials`, and the
  `MADOperationConditionPolarQuestionAffirmative` condition that gates them.

**Design question to settle with the user.** The duplicate prompt is almost certainly
because the app writes its own keychain item *and* iOS offers its own credential storage
for the same host. Decide which system owns the password:

* use the platform's AutoFill/`kSecClassInternetPassword` path and delete the app's own
  prompt, or
* keep the app's private keychain item and suppress the system sheet.

Do not guess which — this is a product decision.

**Evidence:** `MADDesigner/run.log`, the `MADOperationKeyChainPut` / `KeyChainGet` /
`KeyChainDeletePassword` / `GetCredentials` sequences around lines 380–570.

**Also worth checking while here:** the log line

```
MADOperationCreateDocument Keychain keys generated.
  MainKey (connStr):"(TDS)[localhost:localhost:1433]AdventureWorksLT2022"
```

names the host **twice** in one key. Confirm whether the connection-string formatter is
emitting a duplicated host, because every keychain key is derived from that string — a
wrong key means a saved password that can never be found again. Related: the accessor is
spelled `-[MADDatabase credentalsWithConnection:]`.

**Done when:** one prompt, save works, delete works, and the key round-trips identically
between save and lookup. See task 4 for the tests that must cover it.

---

## 2. A SQL Server connection that reports success and failure at the same time

**Status:** Fixed for the reporting half; the live connection itself is still unverified.

**What was wrong.** The SQL Server driver swallowed every failure past the connection
point. `MADDatabaseSQLServer -connectWithConnection:credentals:connectionError:` and
`-connect:andPassword:error:` built an `NSError` and never wrote it to the caller's
out-parameter, and `-executeQuery:withDataTable:andError:` ignored both. So
`MADOperationDatabaseTestConnection` saw `success = NO` with `error = nil`, logged

```
MADOperation <MADOperationDatabaseTestConnection> finish with 0 direct errors.
MADOperation <MADOperationDatabaseTestConnection> finishing with no errors.
...
MADOperationConditionResult: created 'failed' (not satisfied) for condition name:
    "MADOperationConditionTestConnectionSuccess"
```

— the operation reporting no errors while the condition consumed it and reported not
satisfied, which is the disagreement in the log.

**Now:** the three methods write the real error to the caller's `NSError **` (all three
are NULL-tolerant), so `MADOperationDatabaseTestConnection` records the failure and its
message, and `MADOperationConditionTestConnectionSuccess` — which reads `isSuccess` /
`error` through `MADOperationTestResults` — sees the same thing the operation does.
Covered by the `MADTdsClient` offline and live suites; see `BUGS.md`, MADTdsClient
entries for `-connectWithConnection:credentals:connectionError:`,
`-connect:andPassword:error:` and `-executeQuery:withDataTable:andError:`.

**Still open:** whether the connection *succeeds* against the development server is not
something the unit tests can answer — they skip without a server. That is a hand run, and
it now produces a real error message to go on if it fails. The
`[localhost:localhost:1433]` key oddity seen in the same log is a separate problem and
belongs to task 1.

---

## 3. Two fixes that need a human to confirm in the running app

**Status:** Open.

Both are already committed and unit-tested; only a live run can show they are right.

* [ ] **Keychain** — open and create a document, and check that no spurious error alert
      appears. (Overlaps task 1.)
* [ ] **File size** — the document info screen should now read `1.5 MB`, not `1 MB`. The
      `MTMath` conversion used integer division and truncated the fraction
      (`BUGS.md`, Already fixed → MADCocoaExtensions batch).

---

## 4. Unit and UI test coverage for the keychain flow

**Status:** Open — depends on the design decision in task 1.

The keychain is the one part of the flow with **no unit test at all**: the existing
`MADKeyChain` coverage stops at the wrapper, and
`BUGS.md` recorded the delete bug as *"inspection; not covered by a test — keychain
calls"*. That is not good enough for the path the whole product depends on.

Needed:
* Unit coverage for the `MADKeyChain` wrapper: add / read / update / delete, the
  not-found path, and the `NULL` error out-parameter. A test keychain service (a unique
  service string per run, deleted in teardown) keeps these off the developer's real
  credentials.
* Unit coverage for the credential operations — `MADOperationKeyChainPut` / `Get` /
  `DeletePassword`, `MADOperationGetCredentials` — and for
  `MADOperationConditionPolarQuestionAffirmative`.
* **UI test** for the prompt sequence itself, so "two alerts appear" is caught rather
  than discovered by hand. The app already has a `MADDesignerUITests` target.
* A round-trip test that saves a password and reads it back **through the same
  connection-string key** — this is what would have caught the
  `[localhost:localhost:1433]` oddity in task 1.

---

## 5. Caller analysis for the remaining BUGS.md findings

**Status:** Done — every area analysed, every decision recorded in `BUGS.md`.

The second pass covered the 52 findings left after MADFoundation and MADCocoaExtensions.
Each one was caller-analysed before it was touched, because some "confirmed" behaviour is
load-bearing — the `CGRectAdjustForScale` case, where the two callers split the
`zoomScale` domain between them, is the standing example.

The outcome split three ways:

* **43 fixed**, each with the pinning test flipped or added.
* **6 documented and deliberately left alone**, with an in-code comment naming the callers
  that depend on the behaviour: `MADFileManager` self-replacing metadata initialisers,
  `MADDatabaseSQLServer -runSQL:onDataTable:fieldKeys:process:` closing the process it was
  handed, and `-sqlSampleDataForField:andTable:` bypassing the base class's clause builders.
* **3 that needed the user's call**, all three decided: decimal-MB file sizes, the
  year/month/week timer fallthrough, and the modern date/time values — which at the time
  were typed but unfetched. The values were fetched on 2026-10-01 (Track 1.1 of
  `ROADMAP.md`), and getting them uncovered a second defect in the same record: the
  classic `DATETIME` cases had been adding a month that freetds had already added.
  Both are recorded in `BUGS.md`; `SYBDATETIME4`'s base-date arithmetic is newly open.

| Area | Open findings |
|---|---|
| `MADTdsClient` | 1 — `SYBDATETIME4` counts its days from the wrong epoch |
| MAD Designer (app) | 0 |
| `MADMySQL` | 4 — `MysqlUpdate`'s out-of-bounds delete, `MysqlConnection`'s handle-less transaction crash, `MysqlInsert`'s `ULONG_MAX` row count, `MysqlTruncate`'s missing factory guard |
| `MADFileManager` | 8 — two live crashes (`MADCloudFileCoordinator` init, `MADDirectoryMonitor` cancel) plus the `-setFileCoordinator:` URL/metadata mix-up and five lesser records |
| `MAD` | 0 |
| `MADExplorer` | 0 |
| `MADAPI` | 0 |

`MADSqlite3` has none. Each area ended with the same three-part result the first pass
produced: defects fixed, load-bearing behaviour documented instead of changed, and
`BUGS.md` updated in place with the fix, its `Now:` line, and the test that covers it.

**The MySQL half of this caveat is now closed.** `MADMySQL/TestDatabase/mysql-test-db.sh`
builds the live-test server in Docker from a pinned image and a checksum-verified copy of
the standard `employees` dataset, and the scheme starts it for the test action. The
`MADMySQL` suite runs 119 tests, 0 skipped, against that server (verified against the
container on a non-default port — the scheme environment carries the port, because
`xcodebuild` does not forward shell variables to the test process). `MADTdsClient` still
has the old caveat: its live findings were verified offline or by reading the driver.

---

## 6. The macOS library builds and the declarative build system

**Status:** In progress since 2026-10-04 (resumed by the user as the Compressor rework;
was deferred 2026-10-01). Progress:

- [x] Phase 0 — portability micro-fixes: workspace absolute path, `CLI/build.sh`
      DerivedData hash, MADMySQL stray `-v`, inert app `SQLITE_ENABLE_COLUMN_METADATA`.
- [x] Phase 1 — `matrix.conf` + `build.sh` + `lib/recipes/` written and verified
      green for all nine libraries at their baseline versions (sqlite3 3.49.2,
      zlib 1.3.1, openssl 3.5.0 with macosx too, bzip2 1.0.8, libpng 1.6.47,
      libarchive 3.7.8, freetds 1.4.26, mysqlclient 8.0.42, zint 2.4.2).
      mysqlclient took a two-stage design: a native macosx-arm64 build produces
      the host tools and generated files; the cross builds seed those and run
      the tools from the native stage. `build.sh --verify --all` is green.
- [x] Phase 2 — Xcode rewiring to the xcframeworks + ensure phases. All eight
      steps landed one commit per project: MADSqlite3 (links sqlite3.xcframework,
      sqlite3.c no longer a target source, the xcconfig's only consumer is the
      recipe), MAD (libarchive + bzip2 + zlib xcframeworks; the wrong system
      libarchive.2.tbd ref is gone), MADMySQL (mysqlclient + openssl; the
      hardcoded Debug/ search paths are gone with the arms), MADTds (freetds +
      openssl), MADTdsClient (search-path cleanup), MADBarcodes (libpng + zlib,
      then the vendored Zint tree replaced by zint.xcframework with zint.h kept
      Public), and the app (openssl). Every target gained an Ensure Libraries
      phase pinned to ios,simulator. Suites: MADSqlite3 77/0, MAD 238/0,
      MADMySQL 58/0 (live server tests ran and passed), MADTdsClient 75/0;
      MADBarcodes and MADTds build; the app builds for simulator and device.
- [x] Phase 3 — full verification. All twelve suites green (MADSqlite3 77/0,
      MAD 238/0, MADMySQL 58/0 live, MADTdsClient 75/0, MADFoundation 118/0,
      MADAPI 78/0, MADDataStructures 72/0, MADCocoaExtensions 76/0, MADExplorer
      9/0, MADFileManager 31/0; MADBarcodes/MADTds build), the app builds for
      simulator and device, `--verify --all` is green, and the **fresh-clone
      simulation passes**: `git archive HEAD` to a new path, workspace loads,
      `Compressor/build.sh --all` bootstraps all nine libraries from downloads,
      and `MAD Designer` builds for device from the bootstrapped artifacts.
      The simulation caught two real bugs, both fixed: the mysqlclient native
      stage needs the openssl macosx slice, which an ios+simulator bootstrap
      never built (the recipe now builds it inline from the matrix row), and
      per-platform rebuilds dropped the other platforms' slices (finish_library
      now preserves them, creating into a temp xcframework and swapping).
- [x] Phase 4 — macOS slices for every library (the matrix builds all three
      platforms; `--verify --all` across ios+simulator+macosx).
- [x] Phase 5 — version updates, one library per commit: zlib 1.3.2, libpng
      1.6.59, freetds 1.4.27 (75 tests), sqlite3 3.53.3 (D1 gate + 77 tests;
      the bump forced dropping --disable-tcl and touching vdbe.c/parse.y so
      the stale checked-in opcodes regenerate), openssl 3.5.9 LTS,
      mysqlclient 8.4.10 LTS (live server tests pass on the 8.4 client; 8.4
      bundles boost in-tree and dropped libevent, so the recipe's boost
      flags and libevent seeds retired), libarchive 3.8.9, zint 2.16.0
      (cmake recipe; the wrapper needed exactly the ZINT_ error-code
      renames; MADBarcodes builds, MAD 238 tests). bzip2 stays 1.0.8 --
      still the newest release.
- [x] Phase 6 — prune complete: the eleven old scripts and their navigator
      references, and all 1,797 tracked legacy artifact files (`.a` binaries,
      per-platform trees, per-platform include dirs, the tracked sqlite3
      amalgamation). Compressor/AGENTS.md is rewritten for the new system.
      Post-prune, the app builds and MADMySQL's 58 tests pass.
- [x] Phase 7 — untracked: zero files remain tracked under
      Compressor/library. The fresh-clone simulation re-run is the proof of
      this state (in flight at the time of writing).

The user's earlier words, for context:

> *"let's skip section 2.2, The two real builds; we will build for MacOS later. We will also
> put off the declarative build system, though I believe it's important. This info should be
> stored in a plist or something, IDK. We need to keep track of them on some TODO list,
> which previous ones probably haven't been maintained."*

**What this covers.**

*   **`ROADMAP.md` §2.2 — the two remaining macOS builds.** zlib/macOS and
    mysqlclient/macOS. Five of the eight library rows are already built; these two are not.
    `LIBRARIES.md` §3 has the matrix.
*   **`ROADMAP.md` §2.3 — the declarative build system.** `Compressor/matrix.conf`,
    `Compressor/build.sh`, a per-library `manifest.json`, and an XCFramework as the single
    artifact Xcode links. `LIBRARIES.md` §7.3 has the design.

**Why deferring is safe right now.** Neither is on the path to anything the user is doing
next. The `mad` CLI builds for the **iOS Simulator** and runs on the Mac through
`xcrun simctl spawn`, so it links the existing iOS artifacts unchanged — the CLI track needs
no macOS slice at all. And a *native* macOS binary is blocked by the UIKit imports in
`MADFoundation` (`ROADMAP.md` §4.2), which is upstream of the build wiring: even a perfect
matrix would not let a target compile for macOS today.

**What must not be lost.**

*   The user's "store it in a plist or something" is exactly what the `manifest.json` in
    §2.3 is. The design already answers the concern that prompted the deferral, so it should
    be read as confirming §2.3's shape rather than asking for a new one.
*   `ROADMAP.md` §2.1's third bullet is **not** cancelled by this. Adding `[sdk=macosx*]`
    search paths cannot work, because `PBXFileReference.path` names an iOS slice directly and
    is not SDK-conditional. The XCFramework in §2.3 remains the answer, whenever macOS work
    resumes.
*   The standing constraint still holds: nothing in `Compressor/library` is deleted until a
    replacement builds every combination. A deferral is not permission to prune.

---

## 7. The `mad` CLI — the headless path

**Status:** Phases 1–3 done 2026-10-01; the §3.4 housekeeping landed
2026-10-16 with the driver registry (`e0741a187`, `61991e85f`). The Linux
runtime image and its repeatable CLI check landed 2026-10-17
(`Linux/Dockerfile`'s `runtime` stage, `Linux/verify-cli.sh`,
`./Linux/build.sh --runtime|--verify`; `Linux/README.md`). No CI and no
publication — the user's decision that day: the Linux port is a proof of
concept and a regression harness, not a release. See `ROADMAP.md` Track 3.

**The CLI does not ship.** The user's decision, 2026-10-01: *"the CLI isn't going to be shipped
(least not now, it's only for our understanding of how the software works, and testing)."* It
is a developer instrument. That removes signing, notarisation and an installer from scope, and
it means `--credentials user:pass` may take a plaintext argument.

> **Update (2026-12-14) — superseded status.** Stage 1 and 1.2 landed after this
> entry; the CLI is part of the 0.8.0 release and current master, and the narrow
> Stage 2 authoring profile (`check --for-save`, `madql save|emit|apply`,
> `layout`, `compose`, `sources`, `labels`, `diff`) is implemented on master
> (PR #111; public stable release remains 0.8.0). Plaintext `--credentials
> user:pass` was removed in Stage 1.2; passwords are never accepted in argv. The
> Linux runtime image is published automatically by CI: on a successful `master`
> push, the `publish-image` job in `.github/workflows/linux.yml` runs only after
> Linux verification succeeds and only if the commit is still the master tip,
> pushing `ghcr.io/mthomason/mad:latest` and `:<short-sha>` for `linux/amd64`;
> manual `workflow_dispatch` of `.github/workflows/publish-image.yml` publishes
> per its `require_tip` option (default false; §21.1).
> `refresh --rows N` became a session preview that does not replace the
> published cache (Stage 1.2). See [public CLI documentation](../../developers/cli.md),
> [CLI Stage 1 architecture](../design/MAD_CLI_STAGE1.md),
> [Stage 1.2 record](../design/MAD_CLI_STAGE1_2.md), and
> [Stage 2 acceptance ledger](CLI_STAGE2_ACCEPTANCE.md).
>
> **Update (2026-12-16) — Stage 3C status.** Modern candidate-2 MADQL documents
> now persist at store revision 5 with container capability `madql-definition`
> alongside `query-composition`; `madql save|emit|apply` and `check --for-save`
> use the revision-5 structure, document `refresh`/`export` accept declared typed
> parameters and publish strict parameter-identity receipts, and the legacy
> `MADQL 1;` editing profile remains the narrow boundary. Covered by
> `MADQLDocumentPersistenceTests` (Apple/Linux/Windows), `run-madql-document-tests.sh`
> and `run-modern-payroll-tests.py`; implemented on branch `feat/madql-stage3c`
> and still unreleased relative to v0.8.0. Details in `MADQL_PERSISTENCE.md` §7–9
> and `MADQL_IMPLEMENTATION_MAP.md`.

**Why it is the next thing.** It is the only way to read the document with the app out of the
way. `mad inspect` reads the container and the store as raw SQLite — no Core Data, no UI — which
is the reader `MAD_FORMAT.md` §7 asks a second platform to be able to write.

**Phase 1 — the four runs — done 2026-10-01, no code changed.** All four passed on both
samples first time. `mad refresh` did **76 rows (London)** and **3503 rows (Music)**, and
`mad export` wrote a 5-page and a 77-page PDF whose content was read back and checked. The
headless path had never been exercised end to end before this.

| # | Run | What it proved |
|---|---|---|
| 1 | `mad inspect` on London and Music | the container and store read without Core Data |
| 2 | `mad query` on both | the query model loads headlessly |
| 3 | `mad refresh` on London, then Music | the data path, end to end |
| 4 | `mad export --out` | a PDF produced from a headless run |

London went first in run 3: its driver is **Sqlite 3** over a local `chinook.sqlite3`, so no
server sat in the path and a failure would have been the code's rather than the network's.

**Found while doing it:** a refresh rewrites only the cache files it needs and does not clear
the cache directory, so the `{0, 0}` render-cache entries survived a refresh that rebuilt
everything else. Whether that is a measurement cache behaving correctly or stale content is
open — recorded as evidence in `MAD_FORMAT.md` §5.3 and §8.4, not resolved.

Run with `CLI/build.sh --run <command> <document.mad>`; it wants a booted simulator, because it
runs the tool through `xcrun simctl spawn booted`.

**Phase 2 — the surface — done 2026-10-01.** `mad schema` landed (the last stub verb;
`MADCLIUnimplemented.m` is deleted) and prints the stored snapshot: driver, tables sorted by
name, fields with type and a `pk` marker, no credentials needed. `refresh --rows N` landed and
caps the query with a real SQL `LIMIT` rather than fetching everything and discarding: `--rows 7`
returns 7 rows, no flag returns the full set. The cache afterwards holds the capped rows — a
refresh replaces the cache, it does not preview beside it.

**Phase 3 — `inspect` reports the companion files — done 2026-10-01.** `inspect` now lists the
cache directory's files grouped by extension (`.maddb` row data, `.mdcache` index, `.madac`
render cache) with sizes, and per-file under `--verbose`. The directory is found with the app's
own `MADURLFactory` rule, so it cannot drift. Music's cache reads 15.0 MB and is entirely
`.madac`; London's is 402.7 KB and 79% `.madac`. The two render-cache layout identifiers are
now visible side by side — the `{0, 0}` vs `{612, 792}` question in `MAD_FORMAT.md` §5.3 is
reportable instead of hand-measured.

**Done 2026-10-16, with the driver registry.** `MADOperationRefresh`,
`MADOperationRefreshInitialize` and `MADOperationRefreshInitalizeMainDataTable` moved from
the application target into `MAD` (`e0741a187`), in one change with
`MADDatabaseDriverRegistry`: the constructor looks a driver up by `MADDatabaseType`
(`61991e85f`) instead of importing MySQL and TDS, so the refresh chain no longer re-asserts
the cycle. `CLI/build.sh`'s `REFRESH_SOURCES` is gone; the CLI takes the chain from
`-framework MAD`.

---

## 8. Export formats — the third extensibility seam

**Status:** Done 2026-10-16, both halves — the seam and the Foundation formats
(`2c0e6df6c`, `c97ded85c`, `55e386700`), and the byte-identical `.mad` writer
(`mad write`, the reproducible mode, the cross-platform comparison).  The one piece
left in this section is a Linux writer that creates a *store* rather than re-archiving
one: the comparison covers the container today.  It needed two decisions
from the user before code — **the JSON export shape** (`MAD_CLI.md` §8.3,
`MAD_LINUX.md` §10.1) and **the renderer staging** (§10.2, HTML/SVG before PDF) — plus
two more the work raised: how `json-report` reaches the rendered report, and whether
`pdf` moves onto the seam now.  All four were put as options with a recommendation and
answered 2026-10-16: both JSON shapes with the report half as its own format (`json` +
`json-report`); the SELECT list's order defined as the column alias; HTML/SVG next and
PDF last; `pdf` stays the CLI's arm until the HTML step; and, for the byte-identity
work, an opt-in reproducible mode on `-archive:` landing after the formats.

**What landed** (`ROADMAP.md` §5.2, `MAD_LINUX.md` §9 Phase E): `<MADReportExporting>`
and `MADReportExporterRegistry` in the driver registry's shape; `MADReportExportSource`
and `MADReportExportWriter` as the one read and the one write; `text`, `csv`, `json`
(both platforms, byte-identical output on both — digests in `Linux/README.md`) and
`json-report` (Apple; built from the page renderer's walk, now split from its draw).
**Landed since, 2026-10-16 (the HTML step):** the render half's move to Linux — one
formatter (`MADReportFormatter` on `MADDocumentRenderProtocol`), one page walk
(`MADReportPageBuilder`), one set of render reads (`MADDocumentRenderDataSource`) —
so `json-report` runs on both platforms; the two HTML formats the user chose (`html`,
the page-box facsimile, and `html-flow`, the reflowable reading view); and `pdf` on
the seam (`MADReportExporterPDF`, Apple's body, registered everywhere, byte-identical
output).  **Done 2026-11-20 (the PDF closure):** the Linux and Windows PDF writer is
`MADReportExporterPDFCairo` -- the same walk drawn into a Cairo PDF surface with
FreeType glyphs from bundled Liberation faces -- and `MAD_PDF_LINUX.md` records the
stack, the font policy, the determinism and the acceptance test.  The currency-formatting divergence found on the way
was closed on 2026-10-17 (the report's money is formatted from the document's locale
and precision, so the render-side exports are byte-identical across platforms;
`BUGS.md`'s archive).

Two things landed since this entry was written and belong to it: the driver registry
(`ROADMAP.md` §5.1, `61991e85f`) — the seam shape this task mirrors — and the CLI
running on Linux (`040d162c9`), which is where the first new formats should be proved,
since `--format json`/`csv` are pure Foundation and PDF is not.

**The byte-identical `.mad`** (the user's requirement, 2026-10-16) is the other half of
this work as the queue now stands: `BUGS.md` records that the archive is not
reproducible and that the Linux writer cannot even terminate. Its fix is a
reproducible-writer mode plus the round-trip fixture, which is also the acceptance layer
`MAD_CLI.md` §6 asks for — decide its shape with the user, since it defines `.mad` v1
(`MAD_FORMAT.md` §7).

The project's synopsis promises that a developer can add an **export format** without editing
the core, alongside new database types and new document element types. That promise has no
seam yet: `mad export` has one arm, PDF, behind a string comparison in `MADCLIExport.m`.

The user's framing, 2026-10-01:

> *"You can also create a new export format if you want... put that in the task... export to
> text or email or markdown or any of a hundred things. That's part of the app that is supposed
> to be expandable. But, only do that now if it's quick and it aids the core task."*

**The work.** `MAD_CLI.md` §5.3 asks for a `<MADReportExporting>` protocol, so a new format is a
new class rather than a new branch of a switch. That is the same shape as the driver registry
`ROADMAP.md` §5.1 wants, which is why the two belong together.

**Build text first, when this is picked up.** Not because text is wanted, but because it is the
cheapest proof the seam is real: pure Foundation, no Core Graphics, and it puts the report's
content in front of you in a terminal without a PDF viewer. If the seam is right, text is an
afternoon. If it is not, text is where that shows — before JSON or CSV have been written
against a shape that cannot hold them.

**Why it waits.** An exporter that renders nothing because refresh is broken proves nothing
about the seam, and today nobody has run refresh headlessly at all. Task 7 Phase 1 changes
that. After it, this is quick and it does aid the core task, which is the user's own test for
whether to do it now — so it is queued directly behind Phase 1 rather than at the back.

---

## 9. The portable store migration

**Status:** Phases A, B and C landed on `portable-store-phase-a` (2026-10-03) — the store, the
legacy converter, and the app integration, with the document path, undo and dirty-tracking
proven. Phase D is most of the way in: `MADocument` is a `UIDocument`, the legacy converter
lives in the application target behind `MADLegacyStoreConversion`, the compiled `.momd` is out
of the MAD framework, a converted document prunes its Core Data files before saving, and the
framework/MADDesigner sweep removed the remaining Core Data imports, types and dead code
(`2bf9af919` and its follow-up). Kept by decision: the value transformers, the explorer's
cloud pane, the iCloud entitlements/`Info.plist` container, and `MADocumentState` (reserved for
a future cloud-status feature). `MAD_STORE_PHASE_C.md` §9 holds the review findings;
`MAD_LINUX.md` Phase A is the tracker for the remainder — nothing blocks Linux on Core Data
now, so what is left there is the iCloud/entitlement cleanup the user has deferred.

The `.mad` store moves from Core Data to a portable SQLite format of our own — this is the
decision in `MAD_FORMAT.md` §8.1 and `ROADMAP.md` §4.2, and it is what removes the last Apple
dependency (hazard H3) so a reader on another platform can open a document.

The user's direction on how, verbatim in substance:

> *"we are moving the store to a portable Sqlite3 file format. But, I thought we would continue
> to use the auto generated headers... not auto gen them anymore, but just use them, and write
> the code to insert and update the tables most ourselves for the Rptq stuff. Anyway, that's a
> big project, and it's going to take some planning, because it has to convert reports, etc."*

So: keep the generated `Rptq` headers as a fixed, hand-maintained contract (stop regenerating),
and write the CRUD against a SQLite schema by hand. The hard part is not the schema — it is
**converting existing documents**: every shipping `.mad` carries a Core Data store, and the
migration must read one and write the other without losing a report.

**A simplification that comes with it.** `MADocument` is a `UIManagedDocument`, so dropping
Core Data drops the iCloud document machinery along with it. The user's note, 2026-10-01:
*"with getting rid of Core Data we are also getting rid of iCloud stuff. That should simplify
the application."* Fold that into the plan — the migration is also a de-iCloud-ing, and the
document-open/save path gets simpler, not just more portable.

This is independent of v1 (`ROADMAP.md` §4.3, the magic header + checkpointed store): v1 is
identification and a checkpoint, and neither cares what the store's schema is. Do not couple
the two.

Not to be started without the user asking for it by name, and only after a written plan that
covers the conversion of the two shipping samples and the existing user reports.

---

## 10. Third-party licence compliance

**Status:** Open — prompt 2 of the open-source launch (MariaDB Connector/C swap)
landed 2026-10-24, the GHCR-publish prompt closed the container-image flag
2026-10-26 (below), and the in-app Acknowledgements surface + bundled licence
texts (plan C2, C3) landed 2026-10-28; what remains is the relink-kit script
(plan §9.3, deferred by owner decision). The register is
`THIRD_PARTY_LICENSES.md` and the plan is `LICENSE_COMPLIANCE_PLAN.md`; read
those first, this entry is only the queue. Done: the miniz copyright headers
were corrected (2026-10-04); prompt 1 landed 2026-10-24 (the two unlicensed
rewrites — `NSOperation+CompletionBlock` and `NSData+AES256` with
golden-vector-pinned ciphertext — the FreeTDS LGPL obligations with LGPL-3.0
elected, the MIT relicensing, and `ThirdParty/Licenses/`); prompt 2 landed
2026-10-24 (below); C2/C3 landed 2026-10-28.

The review found one blocker, three components with no licence grant at all, and a set of
notice obligations the app does not currently meet (it ships no attributions).

**D1 — decided 2026-10-24, landed the same day.** The owner chose MariaDB
Connector/C for the mysqlclient replacement. The swap: Compressor builds
3.4.11 (recipe `lib/recipes/mariadb.sh`, verified by `lib/verify/mariadb.sh`
gating the static `caching_sha2_password` plugin), `MADMySQL` links
`mariadb.xcframework` + `zlib.xcframework` and no longer re-exports the
library header trees, the Karl Kraft layer was rewritten as first-party code
(plan §3 A3), and the Linux image build swapped
`Linux/libraries.conf`/`lib/libraries.sh`/`CMakeLists.txt` to the same
library. The MySQL suite stays green through the MariaDB client — 122 tests
including the live suite against the Docker MySQL 8.4 server — and the
mysqlclient matrix row and recipe were deleted after every gate. The old
GPLv2 analysis remains as `THIRD_PARTY_LICENSES.md` §3.2, marked historical.
The 2026-10-24 MIT relicensing and its effect on the FOSS-exception analysis
are recorded there as facts the decision weighed.

**Blocker — historical, resolved 2026-10-24.** `libmysqlclient` 8.4.10 is GPLv2,
and the Universal FOSS Exception covers only software that is itself FOSS. _MAD Designer_
is proprietary, so shipping the MySQL client library as configured obliges us to release
the app's source under the GPLv2. The options were: buy an Oracle commercial licence,
replace the client with MariaDB Connector/C (LGPL-2.0-or-later, same C API — all 27
`mysql_*` entry points `MADMySQL` uses are in its surface), or drop MySQL support.
Linking it dynamically does **not** help; GPL copyleft is indifferent to the link mode.
D1 chose MariaDB and the swap landed; the mysqlclient matrix row, recipe and link are
gone, and GPLv2 has left the product.

**Unlicensed code that must be resolved.** Three committed components carried "all rights
reserved" and no grant: the Karl Kraft MySQL connector (`MADMySQL/Source/`, 30 files),
`NSData+AES256` (`MADDesigner/Source/`, a pastie snippet with no author), and
`NSOperation+Advanced`, now `NSOperation+CompletionBlock` (`MADFoundation/Source/`,
two small methods, upstream `kas-kad/AdvancedNSOperations` has no LICENSE file). All three were rewrites rather than
negotiations. **All three landed:** `NSOperation+Advanced` (renamed
`NSOperation+CompletionBlock`) and `NSData+AES256` in prompt 1 (2026-10-24), and
the Karl Kraft connector in prompt 2's redo (2026-10-25, `c46201465`) — the 28
`Mysql*` files deleted and replaced by `MADMySQL*` classes written from the
MySQL C API with the class structure and `MADMySQL`-facing API kept, behaviour
pinned by the 122-test MySQL suite (live tests included) before and after. The
first pass of 2026-10-24 (`68d885440`) kept the old file names and read as a
header edit rather than a rewrite; it is replaced in history. On the connector
specifically: the original distribution (examined 2026-10-04, then deleted)
carries no grant either — a public blog post is not a dedication to the public
domain — and since the MariaDB swap means touching that layer anyway, the plan
rewrote it as first-party code (plan §3 A3).

**Mechanical compliance work, once the above is decided.** The licence texts are
committed (`ThirdParty/Licenses/`), and the FreeTDS LGPL items landed 2026-10-24:
LGPL-3.0 elected and recorded (it links OpenSSL 3, and Apache-2.0 is not compatible
with the v2 terms), the modified `sybdb.h` now carries its notice from the recipe,
and the written relink offer is in `ThirdParty/Licenses/README.md` (the kit script
is deferred by the owner's decision, plan §9.3). The OFL text for FontAwesome and
the Larabie readme for CarbonBlock are committed. The in-app Acknowledgements
surface and bundled `ThirdParty/Licenses/` resource directory (plan C2, C3)
landed 2026-10-28 in `MADAboutTableViewController`. Still open: the relink-kit
script. The miniz headers were corrected on 2026-10-04.

**Linux toolchain, flagged 2026-10-06 (see §11) — resolved 2026-10-26.** The
Phase B image builds on
libobjc2 (MIT), libdispatch (Apache-2.0 with the Swift runtime exception), GNUstep
Make (GPL-3.0-or-later) and GNUstep Base (LGPL-2.1-or-later), and compiles
gnustep-make's GPL-3.0 `Testing.h` into its test binaries. Nothing is linked into
the app. The runtime image (Phase F, `Linux/Dockerfile`'s `runtime` stage) was
built and run locally and not published (user decision, 2026-10-17); the GHCR
publish prompt reversed that decision, and the image is published as
`ghcr.io/mthomason/mad` (CI-built amd64, `.github/workflows/publish-image.yml`).
Since 2026-11-29 the publish job runs inside `.github/workflows/linux.yml` only
after Linux verification succeeds on a `master` push and only if the commit is
still the master tip; it pushes `:latest` and `:<short-sha>` for `linux/amd64`,
and manual `workflow_dispatch` of `.github/workflows/publish-image.yml`
publishes per its `require_tip` option (§21.1).
The obligation the flag named is now discharged: the relink offer in
`ThirdParty/Licenses/README.md` names the image (GNUstep Base and the two
statically linked LGPL libraries — mariadb and freetds — with the public pins
and the rebuild path), gnustep-make stays build tooling and is not in the
image, and the register entry is `THIRD_PARTY_LICENSES.md` §9.
`Linux/README.md` §Licences carries the detail.

Do not start any of this without the user asking for it by name — the blocker in
particular is a business decision, not an engineering task.

---

## 11. The Linux toolchain (docs/developers/build/linux.md Phase B)

**Status:** Done 2026-10-06 on `linux-port` (renamed from `linux-phase-b`; merged to `master` 2026-10-16, `524e0d86e`) — the spike is green, and
Phase C is the next step. Two of Phase C's inputs come from this work: the GNUstep
divergences recorded in `Linux/README.md`, and the shim list being that much shorter.

**What landed.** `Linux/` builds one Docker image — Ubuntu 24.04, distro clang 18,
source-built libobjc2 2.3, libdispatch 6.1.3, gnustep-make 2.9.3 and gnustep-base
1.31.1, all pinned in `Linux/toolchain.conf` — compiles 23 of the 27 MADFoundation
implementation files plus `madlib.c` against GNUstep, and runs 15 test executables
(14 ported suites and the toolchain probe) inside the container: all pass, with 5
recorded needs and the probe's 10 report items. `./Linux/build.sh` is the entry
point; the iOS suite (118 tests, 0 failures) is the regression gate for the six
small platform guards the build required. The amd64 cross-check ran end to end on
an arm64 machine (2026-10-06): the toolchain builds under emulation and the run is
15/15 with the same 3 needs and 10 report items.

**The finding that mattered — settled 2026-10-06.** GNUstep's `NSOperationQueue`
removes its `isReady` KVO observation on every notification, and MADOperation's
state machine used to notify `isReady` more than once per enqueue (`Pending` →
`EvaluatingConditions` → `Ready`) where Apple's notifies once; the second removal
raised `NSInvalidArgumentException` and the operation never ran, which put the
Phase D refresh path at risk. MADOperation now drives the advance explicitly from
`-willEnqueue` and sends `isReady`/`isExecuting`/`isFinished` KVO only on real
value changes, so the queue sees one notification, as Apple's does. The Linux
tests assert the queue paths plainly on both platforms and the counted needs
dropped from 5 to 3 (the probe's archiving/app-group items and the credential
secure-coding item remain). The mechanism is written up in `Linux/README.md`.

**Not proved by this phase, deliberately:** the four excluded files (`BDHost`,
`MADApplication`, `MADKeyChain`, `MADURLFactory`), the CLI, the other frameworks and
drivers, export formats, CI and shipping. Phase D's data-path checkpoint remains the
go/no-go.

**Follow-ups this created:**
* ~~the eight other `madlog.h` copies each need the same platform branch when their
  frameworks reach Linux~~ — done 2026-10-06: all nine copies are consolidated
  into MADFoundation's single `madlog.h`/`madlog.m`, with per-target
  `MADLOG_ACCESSOR` routing; the other frameworks' remaining Phase C work is
  their direct `os_log_*(Get*Log(), ...)` call sites (§12);
* ~~MADFoundation's headers are not self-contained — the Linux build paper over
  that with `Compat/MADCompat.h`~~ — done 2026-10-06: every header and source in
  the Linux build imports what it uses (verified by compiling each as a
  one-line translation unit with only the `NSOperation name` shim as prelude),
  and `MADCompat.h` is that shim alone;
* the licence-register entries for the toolchain components (§10 above).

Not to be started without the user asking for it by name.

---

## 12. Linux Phase C — the §4 shim list

**Status:** Done 2026-10-06 on `linux-port`, merged to `master` 2026-10-16
(`524e0d86e`). All ten headless
frameworks compile and link inside the Linux image, their suites run under
ctest, and the remaining exclusions are named with reasons in each
`Linux/cmake/<Name>Sources.cmake`. Phase D — the CLI/data-path checkpoint —
landed 2026-10-16 and is written up in `Linux/README.md` and `MAD_LINUX.md` §9:
`mad` builds and runs in the image, `inspect`/`schema`/`query`/`refresh` are
green against the fixtures in `CLI/Fixtures/` and against live MySQL and SQL
Server, 117 executables (1153 tests) pass under ctest, and the document
question is settled with `MADDocumentDataProtocol` + `MADHeadlessDocument`
(user's choice, 2026-10-16).

**The audit, re-run 2026-10-06 before the work and again at the end** (files
matching the pattern, `*.m`/`*.h`/`*.c`, `.xcodeproj` excluded). Before:
`asl.h` MAD 2; `copyfile.h` MAD 2; `vm_param` MAD 1; `CFNetwork`/`CFHost`
MADFoundation 1; `os/log.h` MADFoundation 1 (the intended Apple branch);
`CoreFoundation` MADFoundation 2, MAD 18, MADSqlite3 1; `UIKit` MADFoundation
4, MADCocoaExtensions 12, MADAPI 3, MAD 29; `CoreGraphics` MADCocoaExtensions
3, MAD 14; `AppKit` MADFoundation 1. The app side (MADDesigner/MADExplorer) is
out of scope by §3's table; the stand-alone MAD Viewer target's
`MADNavigationController.m` keeps its own `<os/log.h>` — it links no MAD
frameworks.

**What landed, framework by framework** (all on `linux-port`, now `master`):

* **The logging layer.** `madlog.h`'s non-Apple branch supplies `os_log_t`,
  `OS_LOG_DEFAULT`, `os_log_create` and the five `os_log_*` functions as
  macros over `MADLogEmit`, so every framework's Apple-spelled call site
  compiles unchanged; the accessors exist as no-op handles, and
  `MADLogFormat` strips the `%{public}` annotations GNUstep would print
  literally. Swept for `os_log_*` outside the header: none remain.
* **MADFoundation.** `BDHost` (`getaddrinfo`/`getnameinfo` behind `__APPLE__`,
  AF_PACKET for the ethernet walk), `MADApplication` (nil `AppDelegate`
  headless; the header forward-declares `UIApplicationDelegate`),
  `MADURLFactory` (no screen; the app-group path falls back to the per-user
  directories). `MADKeyChain` stays out (§4) and the umbrella with it. 26 of
  27 files.
* **MADDataStructures** (all 17), **MADFileManager** (10 of 11; the cloud
  coordinator out per §4, the directory monitor ported over inotify),
  **MADCocoaExtensions** (7 of 17: the ten UI files out), **MADAPI** (8 of 11:
  the connection view controllers out), **MADSqlite3** (all 26),
  **MADTds** (1), **MADTdsClient** (4 of 5), **MADMySQL** (18 of 19).
* **MAD** (150 of 181). The §4 items: the `asl.h` and `vm_param.h` imports
  were vestigial and went; `copyfile(3)` is answered in POSIX
  (`Compat/MADCompatFileCopy.h`); the CoreFoundation sites are the
  `CFNumberGetValue` extraction calls, answered by a compat
  `CoreFoundation/CFNumber.h`. The 31 exclusions group as: the UI tail
  (§5.2), `MADocument` + the operations that build/close one (Phase D's),
  the keychain operations (§4), and the MADBarcodes-backed element files
  (§3: unused; the element *type* stays in the model and the two creation
  paths log-and-skip it off Apple).
  *Updated 2026-11-20:* the barcode-closure increment moved the three
  MADBarcodes-backed element files into this build and added libpng and zint
  to the libraries layer; the paragraph above is the Phase C record.
  *Also 2026-11-20:* the image closure made the picture headless — off Apple
  `MADElementImage`/`MADReferenceImage` are the store's PNG `NSData`, and
  `MADPrintPageElementImage` answers `-renderedImageData`, so the HTML and
  JSON-report formats carry the picture with no new source file or library.
* **The libraries layer.** `Linux/libraries.conf` + `lib/libraries.sh` build
  sqlite3 3.53.3 (the released amalgamation, compiled with the option list in
  `Compressor/sqlite3.xcconfig`), openssl 3.5.9, freetds 1.4.27, zlib 1.3.2,
  bzip2 1.0.8, libarchive 3.8.9 and mysqlclient 8.4.10 into the image's
  `/usr/local`. Nothing ships; the GPL question is
  `LICENSE_COMPLIANCE_PLAN.md`'s (§10).

**The tests.** Every ported suite is one ctest executable under
`Linux/Tests/`, written to the `Testing.h` conventions in `Linux/AGENTS.md`.
114 executables (1098 tests) run under ctest, all passing, with 6 recorded
needs — the counter and each need are argued in `Linux/README.md`. The
coverage master merged on 2026-10-10 (~100 Xcode test files across MAD,
MADFoundation, MADAPI, MADCocoaExtensions, MADFileManager, MADSqlite3 and
MADMySQL, plus the MySQL test-database Docker infra) is ported in full: 55
new executables, suite for suite. The suites that need a live database skip
(never fail) when none is reachable; `MADTdsClientLiveTests` was run against
the SQL Server 2022 container from inside the Linux image — 29/29, 169 checks
— and `MADMySQLLiveTests` against the host's MySQL (44/44, 309 checks), so
the wire paths are exercised, not just compiled.
MAD's eight suites are ported too (186 tests over the data table, the portable
store, the rptq object layer, the query and the document section), and running
them found three more GNUstep divergences, all fixed or shimmed and written
down in `Linux/README.md`: BOOL's runtime encoding (`'C'` here, `'c'` on
Apple — registered per-platform in `RptqObject`), `class_getProperty()` not
walking superclasses (an explicit walk in `RptqObject`), and the stub
`+propertyListWithStream:options:format:error:` (a Compat category, which lets
MADDataTable's `-loadFromCacheWithUrl:` be asserted instead of parked as a
need). The merge-and-port round added more: the framework targets' dropped
`$(inherited)` (DEBUG was dead in every Apple framework target — fixed in the
ten projects) and MAD's non-hermetic document fixtures (both recorded in
`BUGS.md`); on the Linux side `NSOperation.asynchronous`/`-isConcurrent` (a
Compat category — without it a finishing async operation raised out of
`-dealloc`), the faulting `-coordinateAccessWithIntents:` (a Compat category),
scheme-less URLs from `MADURLFactory` (now `+fileURLWithPath:`), and
MADQuery+Sqlite3's category being dropped by the linker (compiled into
`libmad.a` via `target_sources`). Six needs remain for Apple-only machinery —
Core Data, the compiled model, `MADocument`, the converter — recorded in the
tests that cannot run.
One divergence stays pinned rather than fixed:
`-localizedCaseInsensitiveCompare:` is case-sensitive on GNUstep, so the
SQLite collation MADSqlite3 registers orders differently (asserted per-platform
in `MADDatabaseSqlite3Tests`).

**Exclusions that remain, and where they are recorded:** `MADKeyChain` and
the umbrella (MADFoundation), the cloud coordinator (MADFileManager), the ten
UI files (MADCocoaExtensions), three view controllers (MADAPI), one
(MADTdsClient), one (MADMySQL), and MAD's 31 — each named with its reason in
the framework's `cmake/<Name>Sources.cmake`. `MADExplorer` and `MADBarcodes`
are not built at all (§3's table).

**Follow-ups carried forward:**
* ~~the driver registry (`ROADMAP.md` §5.1)~~ — done 2026-10-16 (`61991e85f`):
  `MADDatabaseDriverRegistry` registers the drivers, the constructor looks them
  up, and the Linux build whole-archives the driver archives so their categories
  and `+load`s survive the static link;
* ~~`MADocument` and `MADReportFormatter`~~ — settled 2026-10-16 by the user's
  choice of a headless document path: `MADDocumentDataProtocol` is the data
  half, `MADHeadlessDocument` implements it, `MADocument` conforms unchanged, and
  the refresh chain runs against either. `MADReportFormatter` stays Apple-only
  and so does `mad export` (§8);
* the toolchain and library components' licence-register entries (§10) — Phase
  F work, at the moment an image ships.

---

## 13. Compiler-warning and analyzer cleanup

**Status:** In progress — five frameworks done 2026-10-17 and MADBarcodes cleared
2026-10-20; the app and MAD remain.

The 2026-10-17 clean Analyze of `MAD Designer` reported 128 raw / 124 unique
compiler warnings and 98 analyzer issues. The five requested frameworks were
cleared first, each analyzed in isolation with a private derived-data path and
each committed with its suite green:

* **MADTds** — no first-party diagnostics; the vendored `sybdb.h` quote and the
  Compressor sandbox note stay documented. Commit `c55cef2bc`.
* **MADTdsClient** — 8 cleared; `-runSQL:` now logs and propagates its SQL
  errors. Suite 76/76 against SQL Server 2022. Commit `93c2e1d57`.
* **MADMySQL** — 3 cleared; NULL `error` guarded, `MYSQL_BIND` zero-initialised.
  Suite 121/121 against MySQL. Commit `598cadd03`.
* **MADAPI** — 3 source and 12 test-bundle `-Wnonnull` cleared. Suite 105/105.
  Commit `cd814227d`.
* **MADSqlite3** — 11 source and 5 test-bundle warnings cleared; the
  `MADArrayCaching` initializer contract and the `MADDataTableFast` nil paths
  were settled with the user. Suite 89/89 (5 benchmarks skipped). Commit
  `daff35986`.
* **MADBarcodes** — 20 compiler warnings and one analyzer issue cleared in an
  isolated clean build and Analyze. The `CGImageCreate` alpha is cast to
  `CGBitmapInfo`, the `height` assignment casts to `float`, the out-parameter is
  explicitly `__autoreleasing`, and the already-bounded copy into zint's
  `primary[128]` uses `memcpy` instead of `strcpy`; seventeen
  `NSInteger`/enum option assignments took explicit `int16_t` casts, behaviour
  unchanged. Suite 29/29; app build green. The project's Copy Headers sandbox
  note is a build-setting warning, not source. Commit `2be05d692`.

`./Linux/build.sh` passes 120/120. The full-project analyzer count stood at 86
after the five frameworks (was 98); MADBarcodes' one isolated issue is cleared
here, and all remaining analyzer results and compiler warnings are in the app
and MAD. The test bundles also carry a deployment-target linker
warning (XCTest built for 17.0, bundle floor 15.0) that belongs to §6/the
project-settings pass.

---

## 14. Report formatter end-to-end performance

**Status:** Open — the group-boundary comparison phase is done (`327cccc1b`);
the per-row work below is what remains.

The 2026-10-20 performance pass resolved one comparator per group level once
per format and computed one changed flag per level per row, shared by the
header and footer walks. On the synthetic 200k-row, 3-level format used to
measure it, the boundary phase fell from ~0.20 s to ~0.03 s (5–6×), and the
London and Music `json-report` exports stayed byte-identical. That phase is
now ~0.1% of a ~38 s Debug/simulator format; the rest is the per-row work
below. The design and the measurements are in commit `327cccc1b`; the
correctness contract it builds on is `483a77259` and the archived entries in
`BUGS_FIXED.md` (“MADReportFormatter compares untyped values through id” and
“The cache's ORDER BY ignores column types, so text keys sort binary”).

**Hot spots, in expected-impact order.**

1. **The page index array is copied per row.** `MADReportFormatter.m:756`:
   `self.pageIndexesTemporary = [self.pageIndexesTemporary arrayByAddingObject:rowIDObject]`
   is an O(page) copy for every detail row, O(rows²/page) over a page. The
   loop's own comment (`:687-692`) already suspects it in the memory-spike
   story. Replace it with one mutable page buffer reset per page, flushing a
   copy into the report caches at the page break and at the end; keep the
   arrays the caches receive unchanged. Likely the largest wall-clock win.
2. **A fresh key-value array per row.** `-newObjectArrayKeyValuesForResultRow:`
   (`:491`, called at `:708`) allocates an `NSMutableArray` and does one
   dictionary lookup per group per row. A reusable per-formatter buffer (or
   an enumerator that hands the keys back) removes the allocation. Do not
   change the method's public result: `MADDocumentRenderDataSource
   -groupLevelKeys:` uses it for the aggregate WHERE clauses
   (`MADDocumentRenderDataSource.m:87`), so a reused buffer must stay internal
   to the formatter.
3. **Per-row `@autoreleasepool`.** `:687-693`. It is deliberate and prevents
   the 8k-page memory spike; do not remove it. Measure it only after 1 and 2,
   and only if the remaining per-row work warrants it.
4. **Per-detail-row section objects and cache inserts.** Every body row
   allocates a `MADSectionRepresentation` (`:752`), and each page's layout and
   index arrays are inserted into `MADArrayCaching` (`:638-641`, `:861-867`).
   A representation pool or a different page-layout carrier is a larger design
   change; measure before designing.
5. **The public comparator's per-call path.** `+compareValue:withValue:forDataType:`
   (`:335-352`) resolves the family per call (`MADComparisonFunctionForDataType`,
   `:329`) and measured ~16 ns slower than the pre-pass implementation. It is
   the test-facing and rare path, not the row loop; leave it unless an
   external caller ever makes it hot.

**How to measure and prove a win.** Reproduce the baseline on the same machine
and configuration:

* a `MADDataTableVirtual`-backed document with 200,000 rows and 3 group levels
  (a ten-value repeating pattern so ~1,110 boundaries fire), timing `format:`
  as the median of three runs, with a 0-group control;
* report the boundary phase and the end-to-end time separately: the end-to-end
  is noisy (±1.5 s on this machine), so a change that only moves a small phase
  may not show there;
* build the CLI (`CLI/build.sh --no-frameworks`), refresh and export London
  and Music with `--deterministic`, and compare the `json-report` bytes; they
  must be identical before and after;
* run the MAD suite and `./Linux/build.sh` (plain, Docker up);
  `MADReportFormatter.m` is in the Linux build.

**Done when:** at least one hot spot shows a measured end-to-end improvement
above the noise floor, the exports are byte-identical, and the MAD and Linux
suites are green. Do not change the comparison contract, the header/footer
walk order, or the page arrays the caches receive as part of a speed change.

**Follow-ups without a queue entry yet:** Enum storage (`"red"` parses to 0)
and the cache `user_version` stamp that would let the pre-contract cold
fallback retire. Both currently live only in the archived `BUGS_FIXED.md`
entry; give each its own task or `BUGS.md` entry when it is picked up.

---

## 15. Barcode element: modernize MADBarcodes and re-integrate the element

**Status:** Done 2026-10-21 -- Tasks 0-7 landed. Task 8 (umbrella header) was
optional and is not taken.

The barcode element is **always available**: the designer picker adds
`MADPrintPageElementTypeBarcode` with the other element types
(`MADDesignerElementPickerViewController.m`), and the `barcodeDesignerEnabled`
flag stays defined for the separate licensing cleanup. The `MADBarcodes`
framework wraps zint 2.16.0 (Compressor recipe) behind 67 `MADBarcode*`
symbology subclasses; it is Apple-only and excluded from the Linux build, where
the element type stays model-only (the `#if __APPLE__` creation paths
log-and-skip).

The commits, one per task:

* `bd37d0ec4` -- Task 1: framework rename `MTBarcode*` -> `MADBarcode*`.
* `db5087c61` -- Task 2: the pinned framework defects fixed, dead code deleted.
* `2b71079af` -- Task 3: one-`CGImage`-draw render path plus `MADBarcodeCache`.
* `2be05d692` (recorded in `78b21621f`) -- Task 4: the warning sweep.
* `b762d1ded` -- Task 5: element-layer fixes (base-`type` clobber, the store
  colour mapping, `-text`, Edit menu).
* `e4c29cbc6` -- Task 6: export and accessibility coverage.
* Task 7 (this commit): the picker gate removed, the documentation corrected,
  end-to-end verification.

Gates: `MADBarcodes` 29/29 and `MAD` 608/608; the app builds for the simulator
and, with signing disabled, for a generic device (this machine has no `iOS
Distribution` certificate); `./Linux/build.sh` passes 120/120. The design
record and the per-task prompts stay in `docs/archive/MAD_BARCODES.md` (archived
2026-10-22).

**Remains** (documented in `docs/archive/MAD_BARCODES.md` §5, deliberately not built):
headless barcode rendering (zint in `Linux/libraries.conf` plus a UIKit-free
render core), GS1/Data input modes, `detailsSegueIdentifer` on the model,
barcode images inside the HTML exporter, and the app-wide third-party notices
gap (the zint BSD-3-Clause notice rides the licence-register track).

---

## 16. SQL entry — paste a SQL statement into the query designer

**Status:** Done 2026-10-22 — Phases A–D landed on `sql-entry` and merged into
master as `c48a39fb7` (unpushed). Phase E deferred (its own decisions). Gates at
merge: app scheme 79/79, MAD 696/696, `./Linux/build.sh` 123/123 — re-run by the
reviewer, not just the builder. See `MAD_SQL_ENTRY.md` for the full design; this
entry is the pointer, not a restatement.

The feature: a View/Edit mode on the existing read-only SQL popover
(`MADViewControllerSQL`, presented by `barButtonItemSQL` in
`MADQueryBuilderSplitViewController`) where the user pastes one SELECT statement; on
Apply it is parsed, resolved against the document schema, validated (optionally by a
zero-row server probe), and compiled into the `Rptq` query graph through the same
factories the visual designer uses — tables, links, predicates, groups — so the visual
query designer, the visualization canvas, and the report designer all continue to work
on the imported query. The exact pasted text is persisted as `sqlSourceText` on
`RptqQuery` (a new store attribute and the portable store's first versioning step);
the popover's View shows it as **As entered** beside the **Generated** form.

The design's phases, each with its acceptance criteria and its tests:

* **Phase A (MAD only; Linux green)** — the persisted source text: `sqlSourceText`
  on `RptqQuery` (compiled model + `MADStoreSchema` descriptors + autogen property in
  one change), plus the store's first versioning mechanism (`PRAGMA user_version`,
  a migration list with one entry — v1 → v2 adds the column — applied on open;
  fresh stores at the current version). Migration tests in MAD and in the Linux
  image. Self-contained; lands before the parser.
  **Done on `sql-entry` (2026-10-22, merged `c48a39fb7`).** Two deviations from the design,
  both forced by Core Data's mechanics: the model change is a new `MAD 4` version
  (an in-place `MAD 3` edit changes its version hash and orphans every in-the-wild
  document's metadata), and the legacy converter now opens each store with the momd
  version matching its metadata — automatic migration can never work for this model
  family (barcode `elementID` clash, BUGS.md).
* **Phase B (MAD only; Linux green)** — golden SQL tests pinning `MADQueryFull`'s
  per-driver output, then `MADSQLTokenizer`/`MADSQLParser`/`MADSQLStatement`
  (`MAD/Source/sql/`) and `MADSQLParserTests`. The supported subset is exactly what
  the model can hold (`MAD_SQL_ENTRY.md` §5); rejections carry coded errors with
  line:column.
  **Done on `sql-entry` (2026-10-22, merged `c48a39fb7`).** Ten golden tests (exact
  statements, MySQL and TDS dialects, all seven link types, the drop-index alias,
  all six predicate operators with literal quoting, the alias-ordered active
  select list) in `MADQueryFullTests` on both platforms; the parser suite (64
  tests) covers the §5 accept matrix and the §10.3 rejection table with codes and
  line:column on both platforms. `+identifierQuoteCharacters` on `MADDatabase` /
  `MADDatabaseMySQL` / `MADDatabaseSQLServer` feeds the lexer its quote pair.
  Note for Phase C: the parser takes the schema (table → field names) and does
  the §5 name checks itself — unknown table/column, ambiguity, alias forms, one
  join per pair, ORDER BY ⊆ GROUP BY — so the resolver's job is binding the
  validated names to Rptq rows.
* **Phase C (MAD only; Linux green)** — `MADSQLStatementResolver` +
  `MADSQLQueryCompiler` (atomic replace; conflict check against designer-element
  references; writes `sqlSourceText` verbatim on success), plus
  `MADSQLQueryCompilerTests` and the fixpoint round-trip test
  (model → SQL → parse → compile → same SQL).
  **Done on `sql-entry` (2026-10-22, merged `c48a39fb7`).** The compiler talks to the
  document through a new `MADSQLQueryDocument` protocol: `MADocument` implements
  it with the designer's layout managers (plus the two new clear helpers for
  links and predicates), `MADHeadlessDocument` with the definition rows alone.
  The conflict check covers the three element shapes (label-data, aggregate,
  barcode) plus group sections; the fixpoint test keeps the WHERE clause to one
  predicate, because the generator iterates the predicate set and GNUstep's set
  order differs from Apple's (the order is deliberately unpinned in the golden
  tests too).
* **Phase D (MADDesigner)** — the View/Edit popover (Generated and As entered tabs,
  Edit seeded from the stored text), `MADOperationValidateSQL` (probe
  `SELECT * FROM (<sql>) AS _mad_probe WHERE 1=0` through the `MADOperationRefresh`
  pattern), UI tests on a sample sqlite3 document, including close-and-reopen
  persistence.
  **Done on `sql-entry` (2026-10-22, merged `c48a39fb7`), with one recorded gap.** The
  popover's View/Edit modes are built in code over the storyboard scene;
  `MADOperationValidateSQL` and its five construction tests are in the app
  target (app scheme 79/79; one pre-existing `MADStatusLabelRefreshTests`
  method never executes). **§10.6's UI assertions are not run:** the XCUITest
  environment sees an empty accessibility tree (docs/project/registers/BUGS.md, "Test infrastructure"),
  so the tables-list/canvas/designer assertions cannot be made, and the UI-test
  refresh assertion is recorded here rather than faked. The §9 close-and-reopen
  persistence the UI test would show is covered at the store level by the
  Phase A migration suite and Phase C's compiler suite (`sqlSourceText` verbatim,
  one save, reopen), which run on both platforms.
* **Phase E (deferred; its own decisions)** — SELECT-list element synthesis, and a
  history of applied statements if ever wanted (an ordered to-many backfilled from
  the current `sqlSourceText`).

Product decisions, resolved 2026-10-22 (`MAD_SQL_ENTRY.md` §11): strict subset,
replace-not-append atomic apply, GROUP BY auto-creating report group sections, the
SELECT list validated-but-not-stored until Phase E, and the pasted text persisted as
a single `sqlSourceText` property.

## 17. The open-source launch — prompts 1–7

**Status:** In progress — prompt 4 landed 2026-10-25 (drafts only, nothing
published); prompt 5's report refreshed the same day; prompt 6 (the
libmysqlclient history pass) landed 2026-10-25, including the first push of
`master` to the private remote; the salesforce/RestKit/Azure, Karl
Kraft/zlib, and zint follow-up passes landed the same day.  The name gate
is still open (asked; the user leans "Madfile").

The MIT launch is a six-prompt operation driven from
`~/Desktop/MADOpenSource/` (prompt files `0[1-6]-*.md`), run on the
`open-source-prep` branch; nothing is published until the user flips the
switch. The strategy is `MAD_STRATEGY.md` Appendix A; the
licence work the launch depends on is §10 (prompts 1–2). The git history
scrub completed 2026-10-23 (backups `~/Desktop/Reports-prescrub/` and
`.git.prescrub-2026-10-23`); the second scrub — the libmysqlclient pass —
completed 2026-10-25 (backup `~/Desktop/Reports-prescrub-libmysql-20261025.bundle`).

* **Prompt 1 (licence hygiene) — done 2026-10-24.** The unlicensed rewrites
  (`NSOperation+CompletionBlock`, `NSData+AES256`), the FreeTDS LGPL
  obligations, `LICENSE`/`NOTICE`, `ThirdParty/Licenses/`.
* **Prompt 2 (MariaDB swap) — done 2026-10-24.** Connector/C replaces
  mysqlclient; the Karl Kraft layer rewritten as `MADMySQL*` classes
  (redo landed 2026-10-25, `c46201465`); live suites green.
* **Prompt 3 (headers and the public surface) — done 2026-10-25.** The SPDX
  sweep (`3d685d220`): the confirmed one-line header on 1,913 first-party
  files (old `All rights reserved` lines converted in place; headerless files
  gained the line; third-party untouched). The public surface: `README.md`
  rewritten around "a report is a file", `CONTRIBUTING.md` (test-first,
  DCO), `SECURITY.md`, `CODE_OF_CONDUCT.md`, issue/PR templates, the
  `.github/workflows/linux.yml` CI (buildx layer cache, master-triggered),
  the spec restructured into `docs/` (normative content moved verbatim;
  `MAD_FORMAT.md` is now a pointer), and the stale `opt/` mysqlclient
  patterns dropped from `.gitignore`. Gates: `./Linux/build.sh` green
  (123 executables, 1,262 tests, 8 needs), `--verify` green (MADVERIFY
  30 passed), and the iOS MADFoundation (191) + app (87) suites green.
  `--verify` also surfaced a swap-leftover: the Dockerfile's runtime stage
  still copied the retired mysqlclient's shared object, error messages and
  charset tables, so the runtime image build had been broken since prompt 2;
  the three COPYs and the soname symlink are removed (static mariadb needs
  none of it) and the stage comment now records the publication-licence
  position (`4615e9266`).
* **Prompt 4 (marketing deliverables) — done 2026-10-25.** Drafts only,
  under `~/Desktop/MADOpenSource/drafts/` (outside the repo): the launch
  announcement (`01`, Show HN title + body, `[NAME]` placeholders), the
  demo script (`02`, every command run and its output captured — Docker
  one-liner, `inspect`, `refresh --verbose` (76 rows in 0.05 s), `export
  --format html` (62,007 bytes), digest match against the pinned table,
  browser open; the two-platform beat is documented as *not* demonstrable
  until the BUGS.md export-order entry is closed), the name memo (`03`,
  candidates checked by web search; ends with the question — asked, the
  user leans "Madfile" on "MAD = mobile analytics document"), and the
  driver-authoring tutorial (`04`; the forward link is
  `docs/tutorials/driver-authoring.md`, referenced from `README.md`,
  `CONTRIBUTING.md`, and the driver-proposal template — the draft's
  published home once the name is picked).  The demo verification found
  the LSASC export-order divergence recorded in BUGS.md (the pinned
  cross-platform digests are stale on the Apple side since `c27cd4188`).
* **Prompt 7 (export-order divergence fix) — done 2026-10-25,
  `b07b51f43`.** The BUGS.md entry prompt 4's verification found is closed
  with its option (a): the export's group order is now a defined order --
  case-fold (a checked-in Unicode 17.0.0 simple-fold table), then UTF-8
  code-point order -- with one comparator (`NSString+Comparison` in
  MADFoundation) driving the LSASC collation, the sort descriptors and the
  formatter. All pins re-measured from both platforms and identical; the
  Mac-side digest gate now exists (`MAD/MADTests/MADReportExporterTests.m`).
  Gates: `./Linux/build.sh` green (124 suites) + `--verify` 30/30, and the
  iOS MADFoundation/MAD/MADSqlite3/MADAPI suites green. The launch drafts
  (`~/Desktop/MADOpenSource/drafts/01` and `02`) carry the new digests and
  the demo's two-platform beat is now demonstrable; FINAL-REPORT.md §2 item
  10 can be marked resolved.
* **Prompt 5 (launch decisions) — the report was written 2026-10-25
  (outside the repo, `~/Desktop/MADOpenSource/FINAL-REPORT.md`) and
  refreshed the same day with prompt 4's outcome; the publication
  commands in it remain unexecuted except §3.2–3.3, run by prompt 6.**
* **Prompt 6 (libmysqlclient history pass) — done 2026-10-25.** The
  second `git filter-repo` pass (FINAL-REPORT §4 item 7, option (b)): the
  unlicensed upstream MySQL client distribution and the GPL
  `libmysqlclient` binaries are gone from the entire published history —
  the prompt's five families (`libMySqlClient*`, `Reports/libMysqlClient*`,
  `Reports/libmysqlclient*`, `Reports/TheReportViewer/APIs/libmysqlclient*`,
  `README-libmysqlclient.txt`) plus the same-family paths the pass's
  verification gate demanded (both `mysql-connector-c-6.0.2` distributions,
  the `TheReportViewer/libmysqlclient.a` and framework copies, and the
  `Objc_Mysql_iPhone_OSX` vendored dirs in both layouts).  filter-repo
  parsed 9,216 commits; `7120a3b02` did not survive (its ancestors were
  rewritten) — the new tip is `9ef855d1d`, tree byte-identical to
  `94aa729ae`; the 13 earliest commits kept their hashes.  The 18 stale
  pre-scrub branches and 11 tags were deleted from the remote and the
  rewritten `master` force-pushed (lease-protected) while the repo is
  private.  The local pre-scrub branches and the updated safety refs
  `kk-rewrite`/`open-source-prep-backup-kk` stay local-only.  GitHub GC
  caveat: deleted refs stop being browsable, but GitHub purges on its own
  schedule; a brand-new repository is the only absolute-certainty option.
* **Prompt 6 follow-up (the salesforce/RestKit/SBJson/Azure pass) — done
  2026-10-25, by the user's direct instruction.**  A third
  `git filter-repo` pass removed the remaining third-party shelf from the
  entire history, in both legacy layouts (`Reports/TheReportViewer/…` and
  the 2012-era `TheReportViewer/…`): RestKit (compiled `.a` libs and
  headers, incl. the bundled YAJL/JSONKit headers), SBJson
  (`libsbjson-ios.a` and headers), the Salesforce Mobile SDK
  (`SalesforceOAuth`, `SalesforceSDK`, `APIs/salesforce`, `native/` with
  the SampleApps and the Force.com xctemplate) and the Windows-Azure
  watoolkit (`libwatoolkitios.a` and headers).  The first-party salesforce
  driver code (`MTDatabaseSalesForce`, `NSDatabaseSalesForce`, the
  selector/setup view controllers) and the `UIImageExportTypeSalesforce`
  icons were untouched — they are the project's own work.  filter-repo
  parsed 13,910 commits; the tip `cf74dd2a2` did not survive — the new tip
  is `d670b968d`, tree byte-identical to `86b5d0630`; no commits became
  empty.  Backup: `~/Desktop/Reports-prescrub-apis-20261025.bundle`
  (verified).  The rewritten `master` was force-pushed (lease-protected)
  while the repo is private; the local tags and safety refs were moved to
  their rewritten counterparts (trees byte-identical).
* **Karl Kraft/zlib follow-up pass — done 2026-10-25, by the user's direct
  instruction.**  A fourth `git filter-repo` pass removed the last
  third-party families from the entire history: the Karl Kraft wrapper
  copies inside first-party source trees (`MAD/MAD/MAD/MySQL/`,
  `Reports/MySQL/`, and the stray 2012-era `MySQL/MySQL-Prefix.pch`) and
  the vendored zlib (`Reports/Barcodes/libz.1.2.8.a` and
  `Reports/Barcodes/zlib.h`).  The first-party `MTDatabaseMySql`/
  `MysqlFetch+DataTable`/`MTQueryMySql` code, the `MySQLClientObjC` and
  `libdbmysql` scaffolds, and the `ThirdParty/Licenses/zlib-LICENSE.txt`
  licence record were untouched.  filter-repo parsed 18,156 commits; the
  tip `ab3f1f47f` did not survive — the new tip is `6ef6d3664`, tree
  byte-identical to `7b4feeb79`; one commit became empty.  Backup:
  `~/Desktop/Reports-prescrub-kk-zlib-20261025.bundle` (verified).  The
  rewritten `master` was force-pushed (lease-protected) while the repo is
  private; the local tags and safety refs were moved to their rewritten
  counterparts (trees byte-identical).
* **zint follow-up pass — done 2026-10-25, by the user's direct
  instruction.**  A fifth `git filter-repo` pass removed the vendored
  zint barcode sources from the entire history — the full zint 2.x source
  set (`2of5.c` … `zint.h` plus the bundled `DEVELOPER`, `ms_stdint.h`,
  `sjis.h`, `maxipng.h` shims; 52 files) in each of the three layouts
  (`Barcodes/Barcodes/`, `Reports/Barcodes/Barcodes/`,
  `MADBarcodes/MADBarcodes/MADBarcodes/`).  The first-party
  `MTBarcode*`/`MADBarcode*` classes, the `Barcodes-Prefix.pch` template
  header, and the `Compressor` zint recipe/patch were untouched (the
  current tree has no zint sources; MADBarcodes links the Compressor-built
  zint).  filter-repo parsed 18,239 commits; the tip `eb94fa6b5` did not
  survive — the new tip is `d3681c0ac`, tree byte-identical to
  `49fc2ed6`; no commits became empty.  Backup:
  `~/Desktop/Reports-prescrub-zint-20261025.bundle` (verified).  The
  rewritten `master` was force-pushed (lease-protected) while the repo is
  private; the local tags and safety refs were moved to their rewritten
  counterparts (trees byte-identical).  Still report-only, unfiltered (the
  user's call for a later pass): the third-party `UIColor+Expanded`
  category files beside the first-party barcode classes.
* **Prompt 8 (open-source documentation pass) — done 2026-10-25.**  The
  user's one-pass cleanup of the documents for publication.  The name is
  decided: the project is published as **MAD (Mobile Analytics Document)**
  (repo `MAD`; the app names stay MAD Designer / MAD Viewer), closing the
  name memo's open question.  The working documents moved under `docs/` — the records and
  design documents in `docs/project/`, the archived barcode design in
  `docs/archive/` — and only the GitHub-facing set stays at the root
  (`README.md`, `LICENSE`, `NOTICE`, `CONTRIBUTING.md`, `SECURITY.md`,
  `CODE_OF_CONDUCT.md`, `AGENTS.md`).  The driver-authoring tutorial was
  published from `~/Desktop/MADOpenSource/drafts/04` to `docs/tutorials/`,
  the TODO wishlist was cleaned, the README badge now points at
  `mthomason/MAD`'s `linux.yml` workflow, `.github/FUNDING.yml` and the
  Support sections were added, and the workspace's Documents group now
  shows the root documents plus the `docs/` tree.  Every stale reference —
  links, citations and code comments — was re-pointed, and the Linux
  counts were re-measured green at 124 executables / 1,270 tests / 7 needs
  (2026-10-25).

Open items carried out of prompt 3: the CI badge placeholder in `README.md`
(owner/repo to be filled at publication), the workflow's `master` triggers
to update if the default branch is renamed, and the runtime image's registry
publication (README says it is built locally for now).

> **Update (2026-12-14):** The registry-publication item is closed: on a
> successful `master` push, the Linux verification workflow's `publish-image`
> job automatically publishes `ghcr.io/mthomason/mad:latest` and `:<short-sha>`
> (`linux/amd64`) only after Linux verification succeeds and only if the commit
> is still the master tip; manual `workflow_dispatch` of
> `.github/workflows/publish-image.yml` publishes per its `require_tip` option
> (default false). The badge and branch-name items stand as recorded.

---

## 18. The post-launch steps — prompts 01–04

**Status:** 01, 02 and 04 done; 03 is PR #7. The
prompts are in `~/Desktop/MADOpenSource-PostSteps/`.

* **01 — publish the CLI image.** `.github/workflows/publish-image.yml`
  pushes `ghcr.io/mthomason/mad:latest` and `:<short-sha>` on every push to
  `master`; the package is public (2026-10-26). The licence position is
  `Linux/README.md` "Licences" and `THIRD_PARTY_LICENSES.md` §9.
  **Update (2026-12-14):** the "on every push to master" wording above is
  superseded by §21.1: publication is automatic only from the `publish-image`
  job in `.github/workflows/linux.yml` after Linux verification succeeds on a
  `master` push and only if the commit is still the master tip; it pushes
  `:latest` and `:<short-sha>` for `linux/amd64`, and manual `workflow_dispatch`
  of `.github/workflows/publish-image.yml` publishes per its `require_tip`
  option (default false). Pull requests never publish.
* **02 — the terminal demo.** The CLI demo GIF, the app preview, and the
  exported London report are in `docs/assets/` and on
  `docs.everydayapps.com` (PR #5, `db57127b1`).
* **03 — the `mad-action` GitHub Action (PR #7).** The action's source lives
  in `satellites/mad-action/`; `.github/workflows/publish-mad-action.yml`
  publishes it to `mthomason/mad-action` and moves `v1`. The policy and the
  release checklist are `docs/developers/satellites.md`. The `mad` CLI
  gained `--host`, `--port` and `--database` so a checked-in document can
  point at a CI database without being rewritten (`MAD_CLI.md` §3).
* **04 — the PostgreSQL driver (`MADPostgres`) — done 2026-10-28 on `postgres-driver`.**
  * **Phase A (the C client library, both platforms):** pinned PostgreSQL 17.11
    (`libpq` + `libpgcommon`/`libpgport`, linked against OpenSSL) in
    `Compressor/matrix.conf` (`Compressor/lib/recipes/postgres.sh` + verify) and
    `Linux/libraries.conf` (`build_postgres` in `Linux/lib/libraries.sh`).
    Permissive PostgreSQL Licence recorded in `ThirdParty/Licenses/postgres-LICENSE.txt`
    and `docs/project/THIRD_PARTY_LICENSES.md`.
  * **Phase B (`MADPostgres` framework on Apple):** `MADDatabaseTypePostgres = 12`
    (`MADAPI`), `+Identifier` = `@"PostgreSQL"`, `MADDatabasePostgres`,
    `MADDatabaseConnectionPostgres` (`+load` registration with
    `MADDatabaseDriverRegistry`), `MADPostgresConnection` (thin `libpq` wrapper),
    `MADDataTypePostgres` (PostgreSQL OID and type-name mapping to `MADDataType`),
    and `MADPostgresConnectionViewController` (port 5432 default). Tables in
    `public` are imported unqualified; tables in other non-system schemas are
    qualified as `schema.table`, and identifier helpers quote each dot-separated
    component with `"..."` (escaping embedded `"` as `""`). Offline unit suite:
    21 tests in `MADPostgresTests.m`.
  * **Phase C (Linux port + `MAD` Rptq dispatch):** `Linux/cmake/MADPostgresSources.cmake`,
    `<MADPostgres/libpq-fe.h>` shim, whole-archive link entry on `mad` in
    `Linux/CMakeLists.txt`, `RptqDatabaseCredentals+Postgres` in `MAD`, and the
    ported MRC suite `Linux/Tests/MADPostgresTests.m` (17 tests).
  * **Phase D (live tests + Chinook test container):** `MADPostgres/TestDatabase/postgres-test-db.sh`
    (`postgres:17.4-bookworm`, checksum-verified Chinook PostgreSQL dataset on
    `127.0.0.1:5432`, user `mad`, password `mad_test_pw`, database `chinook`),
    `MADPostgresLiveTests.m` (14 live tests on Apple and Linux; skips cleanly
    when unreachable), and credentials documented in `docs/project/build/DEVELOPER.md`.
  * **Phase E (app integration + CLI):** `MADDriverSelectorController` (row 2:
    `PostgreSQL Native Driver`, `UIImageExportTypePostgres`),
    `MADQueryAddLinkJoinTypeController` (all join types enabled for
    `MADDatabaseTypePostgres`), `MADOperationValidateSQL` semicolon-stripping for
    `MADDatabaseTypePostgres`, `MADQueryFullTests` + `MADSQLParserTests` double-quote
    coverage on Apple and Linux, and `MADPostgres` linked into `MAD Designer` and
    `CLI/build.sh`.
  * **Phase F (docs and fixtures):** `CLI/Fixtures/Postgres.chinook.mad` generated
    via `MADFixtureMaker`, `Linux/verify-cli.sh --live` extended with the 25-row
    PostgreSQL refresh check, and `Linux/README.md`, `CLI/Fixtures/README.md`,
    `docs/tutorials/driver-authoring.md`, `docs/developers/build/libraries.md`,
    `docs/project/THIRD_PARTY_LICENSES.md`, `docs/project/registers/BUGS.md`, and `AGENTS.md`
    updated.

## 19. Application localization — Phase 0 and Phase 1 foundation

**Status:** In progress on `feature/app-localization-foundation` (started 2026-11-04).

The plan, inventory, decisions, and phases are in
[`MAD_APP_LOCALIZATION.md`](../localization/MAD_APP_LOCALIZATION.md). The user has confirmed the
language set (`de`, `es`, `ja`, `pt-BR`, `zh-Hans`), `es` as the Spanish bundle
code, AI-drafted translations reviewed by the user, iOS first with macOS
infrastructure in parallel, keeping the per-driver storyboards, and consolidating
the barcode names before translating.

Phase 0 and Phase 1 are complete:

* `scripts/localization/audit.py`, its unittest suite, and
  `scripts/localization/baseline.json` — the text-based audit, runnable without
  Xcode and wired into the Linux workflow. It covers UIKit, NSAlert, and the
  AppKit constructors/properties the Mac app uses; baseline entries carry
  occurrence counts.
* One `Localizable.xcstrings` in both iOS app targets, with
  `LOCALIZATION_PREFERS_STRING_CATALOGS = YES`, proved by a German key reaching
  the built app.
* All 18 app storyboards and 3 xibs in `Base.lproj`; `MADQuery.storyboard`
  carries German `.strings`. The three live driver storyboards are
  `Base.lproj` in their own framework projects.
* `Settings.bundle/de.lproj/Root.strings`, `CFBundleLocalizations` on both iOS
  and Mac bundles, and the Mac catalog compile in `Mac/build.sh`.
* Shared `MAD Designer German`, Pseudo Accented, and Pseudo Double-Length
  schemes, with tests that assert the German catalog value, the loaded
  storyboard title, and both pseudo modes.

Phase 2 has started: the 20 runtime-value keys and the two format strings are
fixed, the audit baseline was regenerated, and `sync_catalog.py` seeded the
439 literal keys plus the 36 resolved constants (469 entries) into the catalog.
Every iOS-side raw UI literal is wrapped: the app target, the MAD framework
(including the SQL parser messages, D12), MADFoundation, and the MySQL and
PostgreSQL wrappers. The delete alert, status line, applied-SQL counts, page
status, date formatter, and locale number/file-size formatters are done.

Continuation (2026-11-04): the Mac app's 204 raw literals are wrapped too, so
the audit reports zero raw UI literals; `./Mac/build.sh` and its smoke suite
pass, and the bundle carries `en.lproj` and `de.lproj`. The VoiceOver page
content and the icon-only toolbar controls have labels and hints. Every app and
live-driver storyboard and xib is exported to
`scripts/localization/storyboard_strings/` with do-not-translate markers (no
translations yet). The barcode display names are consolidated into the table in
`MADBarcode.m` (D11), and `-name` is computed from it. The two unresolved keys
are gone. The catalog held 783 entries at that point.

Continuation (2026-11-04): the translation pass landed on the same branch. The
catalog now holds 787 entries, fully translated into `de`, `es`, `ja`, `pt-BR`,
and `zh-Hans` (62 brand/technical entries marked `shouldTranslate: false`; the
11 plural entries carry the categories their language requires). Every app,
xib, and live-driver storyboard has `<lang>.lproj` files for the entries it
needs, added to the owning project's variant group; `Settings.bundle` carries
all five languages; `CFBundleLocalizations` names all six languages on iOS and
macOS. `scripts/localization/check_translations.py` and its tests enforce
format-specifier preservation, plural categories, no empty values, and the
language set in CI. The translations are machine-assisted and unreviewed (D14):
the iOS and Mac About screens carry a notice and point at the issue tracker. No
screenshot, VoiceOver, Dynamic Type, or truncation pass was run, and the
PDF/document page-count plurals remain. See the plan's Phase 3 and 4 status.

---

## 20. The 2026-11-28 backlog review

**Status:** Open — queued by the documentation pass of 2026-11-28. **Not started until the
user asks for an item by number.** The order is by value.

The pass recorded two policies that the items below apply:
[`MAD_LAYERING_AND_DEAD_CODE.md`](../design/MAD_LAYERING_AND_DEAD_CODE.md) (item 5) and
[`MAD_ERROR_AND_NULLABILITY.md`](../design/MAD_ERROR_AND_NULLABILITY.md) (item 6). The
register entries are linked, not restated.

### 20.1 CI determinism

Two intermittent failures make a green `master` look red: the macOS advisory gate's
`MAD/MADTests/MADDocumentTests.m:545`
(`-testOpenAndCloseMoveThroughTheUIDocumentStateMachine`) times out its open
expectation while the fixture's `writer` and its `RptqStoreContext` are still alive, and the
macOS smoke suite's `MADSmokeRefreshComposed` (`Mac/Tests/MADMacSmokeTest.m:102`) waits on a
row count rather than refresh completion, so it can overlap a composed refresh with the next
one. Close and release the fixture's writer and context before the second document opens the
same URL; make the smoke helper wait for the refresh to finish. Then loop the test and the
authored-composition block rather than trusting one rerun.

**2026-11-29:** the document test's open and close waits are 60 s and it asserts the fixture
exists before opening; two hosted runs of that build are green, and it stays open until ten.
Run `46269662064` recurred in the smoke block at once and with a nil error, which localised
the remaining fault to the helper's ordering rather than the timeout: it judged the result
before draining the refresh queue and running the refresh completion, so one step's late
error was reported by the next. The helper now waits for
`MADMacDocumentDidRefreshNotification` and judges after the drain; see `BUGS.md`, "A
composed-refresh smoke step can fail with the previous step's error". Ten serial local runs
pass; the hosted streak is pending.

**Files:** `MAD/MADTests/MADDocumentTests.m`, `Mac/Tests/MADMacSmokeTest.m`; the Viewer's
in-flight refresh state (`Mac/Source/MADMacViewerViewController.m`) only if the button is to
be disabled, which is a separate, tested change.

**Acceptance:** the `MADDocumentTests` open test passes in a loop of at least 20 runs on the
hosted macOS runner, and the smoke suite's composed-refresh block passes in a loop. The
test-side waits change; production refresh behaviour does not.

**Register:** [`BUGS.md` — `MADDocumentTests` can time out opening a document on the macOS
runner](BUGS.md#maddocumenttests-can-time-out-opening-a-document-on-the-macos-runner) ·
[`BUGS.md` — a composed-refresh smoke step can fail with the previous step's
error](BUGS.md#a-composed-refresh-smoke-step-can-fail-with-the-previous-steps-error-recurred) ·
[`BUGS.md` — the macOS smoke suite can overlap a composed refresh with the next
one](BUGS.md#the-macos-smoke-suite-can-overlap-a-composed-refresh-with-the-next-one).

### 20.2 MySQL double close

`-closeConnection:` and `-dealloc` both call `mysql_close` on the same handle; the second
call is a double free. Make the close idempotent: NULL the connection's handle after
`mysql_close`, and guard both `-closeConnection:` and `-dealloc` on a non-NULL handle. This
is Objective-C ownership bookkeeping at two sites; it needs no rebuild of the MySQL client.

**Files:** `MADMySQL/Source/MADDatabaseMySQL.m:397-403`,
`MADMySQL/Source/MADMySQLConnection.m:79-85`.

**Acceptance:** a live test closes the connection, then releases it, with no double free
(and the import path's explicit close still works); the `MADMySQL` live suite stays green.

**Register:** [`BUGS.md` — `MADDatabaseMySQL -closeConnection:` and `MADMySQLConnection
-dealloc` both `mysql_close` the
handle](BUGS.md#maddatabasemysql--closeconnection-and-madmysqlconnection--dealloc-both-mysql_close-the-handle)
(the fix sketch is in that entry).

### 20.3 `BDHost +addressForHostname:` IPv6-only guard

The guard is `addresses.class > 0`, which is always true, so an IPv6-only hostname
subscripts an empty array and throws instead of reporting a failed lookup. Test
`addresses.count > 0` and answer nil when the name resolves to no IPv4 address.

**Files:** `MADFoundation/Source/BDHost.m:27`.

**Acceptance:** an empty resolution answers nil; `BDHostTests testLocalhostResolvesToLoopback`
stays green; a test covers the empty path through a testable seam (the offline fixture
cannot resolve IPv6-only deterministically).

**Register:** [`BUGS.md` — `BDHost +addressForHostname:` crashes when the name resolves to
no IPv4
address](BUGS.md#bdhost-addressforhostname-crashes-when-the-name-resolves-to-no-ipv4-address).

### 20.4 `RptqStoreContext -setRelationship:value:onObject:` inverse maintenance

Unlink the old target on a to-one replace and clear, and on a to-many replace: remove the
object from the previous target's inverse collection, clear the previous inverse reference,
and mark the previous target dirty. Add four characterization tests — to-one replace, to-one
clear, to-many replace, to-many removal. The drag-and-drop "an element must live somewhere"
policy stays in the UI and is not changed.

**Files:** `MAD/Source/rptq/store/RptqStoreContext.m:324-363`.

**Acceptance:** the four tests pass, each asserting the old target no longer lists the moved
or cleared object; the `MAD` suite stays green.

**Register:** [`BUGS.md` — `RptqStoreContext -setRelationship:value:onObject:` does not
unlink old inverse targets when replacing or clearing a
relationship](BUGS.md#rptqstorecontext--setrelationshipvalueonobject-does-not-unlink-old-inverse-targets-when-replacing-or-clearing-a-relationship).

### 20.5 Dead-code pass

Apply the rule and the inventory in
[`MAD_LAYERING_AND_DEAD_CODE.md`](../design/MAD_LAYERING_AND_DEAD_CODE.md) §4: each item is
wired with a test that fails until it is wired, or deleted in a dedicated, behaviour-free
commit. The inventory is `MADQueryFullTableEnumerator`, `MADDatabaseResultValue`,
`MADReportFormatterCache`, `MADArrayCachingEnumerator`, and the vestigial `MADModel*`
surface in `model-layer.md` §7B.

**Files:** those named in the record's §4.1 table, plus the owning project file only when a
deletion requires removing the file reference from a target.

**Acceptance:** no inventory item remains in no target with no caller; every deletion is
its own behaviour-free commit; the MAD and MADSqlite3 suites and `./Linux/build.sh` stay
green.

**Register:** the per-item `BUGS.md` entries linked from the record.

### 20.6 Nullability and error adoption at the driver boundary

Apply
[`MAD_ERROR_AND_NULLABILITY.md`](../design/MAD_ERROR_AND_NULLABILITY.md) §1 to the public
headers, in its §4 order: `MADDatabase` and the three drivers at the wire boundary, then
`MADFoundation`, then `MADFileManager`, then the application targets. Fix the known
violations when the owning code is next touched; do not sweep implementation files or
private methods.

The policy is stated in
[`MAD_ERROR_AND_NULLABILITY.md`](../design/MAD_ERROR_AND_NULLABILITY.md) §1. Before the
rest, wrap the eighteen headers that carry annotations without an `NS_ASSUME_NONNULL`
region (the list is in the record's §5.1); each is a one-line fix.

**Files:** the public headers of `MADAPI` (`MADDatabase`), `MAD` (`MADQueryFull`,
`MADElementStylizedText`), `MADFoundation` (`MADDataTable`), `MADMySQL`, `MADTdsClient`,
`MADPostgres`, and `MADFileManager`.

**Acceptance:** every public entry point in the adopted layer declares one of the three
outcomes and matches it; the fourteen analyzer sites and the ~110
`-Wnullable-to-nonnull-conversion`/analyzer warnings each resolve to one of the four rows
in the record's §1.7; the eighteen unwrapped headers are wrapped; each changed contract
has a test; the Apple suites and `./Linux/build.sh` stay green.

**Register:** the four violation entries linked from the record's §5, under
[`BUGS.md` — nullability and error reporting are not uniform across the
program](BUGS.md#nullability-and-error-reporting-are-not-uniform-across-the-program).

### 20.7 Repository map

Added to `README.md` and the five translations in this pass (2026-11-28): one **Repository
layout** section grouping the top-level entries. Done — kept here for the record, not a
follow-up.

## 21. CI trust (2026-11-29)

The 2026-11-29 audit of the hosted gates, recorded here with its evidence. The macOS and
Windows gates were advisory; the work below makes them trustworthy before they are made
required.

### 21.1 `latest` publishes before Linux verification finishes

Measured: master run `46274287848` (Linux) ended at 14:51:38 while publish run
`46274287799` for the same commit `67937d71` ended at 14:45:17. Every recent publish
correlated with a commit whose Linux run eventually passed, but publication has no
dependency on it, so a failing Linux gate still moves `ghcr.io/mthomason/mad:latest`,
and two quick pushes can publish out of order. **Approved and implemented 2026-11-29:**
`publish-image.yml` is now a reusable workflow called by a `publish-image` job in
`linux.yml` that `needs: linux` and runs only for master pushes; it keeps manual
dispatch, has a serialized `publish-image` concurrency group, and skips when the commit
is no longer the master tip. `linux.yml` gained `concurrency: linux-${{ github.ref }}`
with `cancel-in-progress: true`. The published tags are
`ghcr.io/mthomason/mad:latest` and `:<short-sha>` for `linux/amd64`. Manual
`workflow_dispatch` of `.github/workflows/publish-image.yml` publishes the
selected commit according to its `require_tip` input (default `false`; set `true`
to skip unless the commit is still the master tip). Pull requests never publish.

**Files:** `.github/workflows/publish-image.yml`, `.github/workflows/linux.yml`.

### 21.2 Required checks

`Protect master` (`25908611`) required only **Linux verification** and **DCO**, and
contained deletion, non-fast-forward, and required-status-check rules but no explicit
pull-request rule. **Approved and applied 2026-11-29:** the ruleset now has a
`pull_request` rule (zero required approvals; merge, squash, and rebase allowed) and
requires **docs checks** alongside Linux and DCO. `macOS verification` and
`Windows verification` stay advisory until each has ~10 consecutive green PR/master
runs: Windows has four green runs since the serialization fix (`4fb912695`), and macOS
has two green runs of the 60-second document-test build plus the open smoke entry
above. Making a flaky gate required is the failure mode this record exists to prevent;
when the streak is met, add the two exact job-name contexts to the same ruleset.

**Files:** `.github/workflows/macos.yml`, `.github/workflows/windows.yml`,
`AGENTS.md`, `.claude/skills/mad-verify/SKILL.md`.

### 21.3 App and framework test coverage on Apple

`MADDesignerUnitTests` (111 tests) is green locally and now runs in macOS
verification; `MADDesignerUITests` is intentionally empty and stays out;
`MADExplorer` (the one UIKit-only framework) is now in the workflow. The other
framework suites are documented as covered by the Linux gate and the app build in
`docs/developers/build/macos.md`.

### 21.4 Windows engine pin

`windows.yml` now verifies the SHA-256 of `mad-windows-x64.zip` before extracting it,
and the refresh procedure (rebuild on the workstation, attach the asset, update the tag
and hash) is written down as "The Windows engine asset" in
[`DEVELOPER.md`](../build/DEVELOPER.md).

> **Update (2026-12-14):** Windows CI and its pinned engine asset were repaired
> by the maintenance update; the asset packaging/pin and the
> `DEVELOPER.md` "The Windows engine asset" section were updated there. The
> paragraph above describes the 2026-11-29
> state; current pin values live in `.github/workflows/windows.yml` and
> `DEVELOPER.md`.

### 21.5 Smaller hardening

The Compressor cache key now includes the runner's Xcode version (and no longer has an
OS-wide restore key); `docs checks` builds the Jekyll site so a Liquid or template error
fails the PR rather than the post-merge Pages build; the `linux.yml` concurrency group
landed with 21.1. Runner images stay on `macos-latest`/`windows-latest`; the
Xcode-keyed cache makes an image change rebuild rather than silently reuse, and the
Windows asset is pinned by tag and hash (see the 2026-12-14 update in §21.4; the pin was
updated by that maintenance change). The cadence is event-driven: each job log
names its image (`Image: ...`), so a `-latest` move is identified from the log when a
gate changes behaviour, and the gate is re-run with the new toolchain rather than
pinned to an image GitHub will retire.

## 22. A project logging standard

**Status:** Open — queued 2026-11-30. Not started until the user asks for it.

There is no documented logging standard.  The de facto pattern is `os_log_*` through the
subsystem loggers `GetMadLog()` and `GetDesignerLog()`
(`MADFoundation/Source/madlog.h`, shimmed on Linux and Windows), but framework code also
uses `OS_LOG_DEFAULT`, messages carry raw object addresses (`%p`) and page/row detail ad
hoc, and nothing states which events are `error`, `info`, or `debug`, what may appear in a
public log, or when a failure should be an `NSError` instead of a log line.
`MADDocumentObjectDataReferenceAggregate -fieldKey` is a recent example: six `return nil`
paths each log at a different level, and the code still reads like a review note.

**Decide, then write it down:**

* **Logger ownership.** One `os_log_t` per framework or subsystem, with a stable
  accessor; no `OS_LOG_DEFAULT` in framework code.  The CLI and tests may keep their own.
* **Levels.** `error` for an operation that failed and is reported; `info` for lifecycle;
  `debug` for state that helps a repro.  Recoverable absence is not an error.
* **Message contract.** A stable prefix naming the class and method; identifiers
  (element/query/page/row) instead of pointers; no credentials, connection strings, or
  user data; `%{public}` only for values that are safe to persist.
* **Error versus log.** A recoverable failure returns `NSError` and is logged once at the
  boundary that reports it.  Do not log-and-swallow, and do not use a log for a programmer
  error — that is the assertion/exception outcome in
  [`MAD_ERROR_AND_NULLABILITY.md`](../design/MAD_ERROR_AND_NULLABILITY.md).
* **Migration.** Sweep the `os_log_*` sites for `OS_LOG_DEFAULT` and per-file loggers,
  then make the rule checkable (a `scripts/dev` check for `OS_LOG_DEFAULT` in framework
  sources, or the existing warning/analyzer pass).

**Acceptance:** a written standard (a design record, or a public developer page if it is
meant for embedders), every framework and app source using its subsystem logger, no
`OS_LOG_DEFAULT` outside the CLI and tests, the privacy audit recorded, and the
Linux/Windows shim still compiling.

**Files:** `MADFoundation/Source/madlog.h`, `MADFoundation/Source/madlog.m`, the
`os_log_*` call sites across the frameworks and apps, and the design record under
`docs/project/design/`.

## 23. The print page renderer's accessibility walk

**Status:** Open — queued 2026-11-30. Not started until the user asks for it.

`MADPrintPageRenderer` has no live accessibility walk.  A node-scoped version of
`-accessibilityDrawingObjectsOnPageAtIndex:inPageRect:` was written but lived only
inside block comments, together with a `-updateAccessibilityItems` stub and
`+displayDrawingObject:forItem:inSectionRect:` (the last built text attributes from a
`UIFontDescriptor`).  The commented code was removed on 2026-11-30 and the requirement
is recorded here.  It would not have built as written: the walk read
`self.backgroundColorForDocumentSection:...];` with the opening `[` missing, and sent
`+[MADDatabaseConnection newDatabaseConnectionForUserCredentals:]`, which is declared
nowhere (the real factory is `+[... newDatabaseConnection:]`, and
`RptqDatabaseCredentals` adopts `MADConnectionsPropertiesProtocol`).

**What to build:** a live walk that reports each page's elements in reading order,
with text, type, and frame, scoped to the selected node when the walk is node-scoped
(the substitution added in `089f8c12a`).  Decide whether the iOS print/accessibility
path needs it; the Mac Viewer prints the rendered PDF, not this renderer.

**Acceptance:** the walk compiles and is called from the print/accessibility path; a
test (or the iOS accessibility inspector) shows the page's elements in reading order;
the node-scoped walk uses the node's own bands; the Apple suites and
`./Linux/build.sh` stay green.

**Files:** `MAD/Source/MADPrintPageRenderer.m`, `MAD/Source/MADReportPageBuilder.m`,
`MAD/Source/MADReportTextRepresentation.m`.

**Register:** [`BUGS_FIXED.md`](BUGS_FIXED.md) — the archived block-comment entry.
