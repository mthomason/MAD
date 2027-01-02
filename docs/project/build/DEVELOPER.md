# Developer

## Third-Party Libraries (Compressor)

The app's third-party static libraries are built on demand by `Compressor` —
nothing third-party is in revision control. See `LIBRARIES.md` for the design;
here is the day-to-day usage.

**First run on a fresh checkout** (network required, ~30–90 min, most of it
the larger source tarballs):

```
Compressor/build.sh --all --platforms ios,simulator
```

Xcode builds then no-op through their "Ensure Libraries" phases; if a library is
missing or stale, the phase builds it before compiling. To force a rebuild of one
library: `Compressor/build.sh --rebuild <lib>`.

**Verify the artifacts:**

```
Compressor/build.sh --verify --all --platforms ios,simulator
```

**Bump a library version:** edit its row in `Compressor/matrix.conf` (version,
URL, sha256 of the new archive), then `Compressor/build.sh --rebuild <lib>` and
run the consuming framework's test suite plus `--verify`. One library per commit.
The mariadb, freetds, postgres and zint recipes carry per-version knowledge — see the
notes in `LIBRARIES.md` §1 before bumping those.

## Building on Linux (Phases B–D)

The Linux toolchain spike lives in `Linux/` and is driven by one script — see
`Linux/README.md` and `MAD_LINUX.md` §9. It needs Docker; Docker Desktop's CLI is
not on `PATH` by default and the script finds it.

```
./Linux/build.sh              build the build image, run the Linux tests
./Linux/build.sh --test       run the tests in the existing build image
./Linux/build.sh --runtime    build the CLI runtime image (mad-cli:latest)
./Linux/build.sh --verify     build the runtime image, then verify the CLI in it
./Linux/build.sh --probe      the toolchain/Foundation report only
./Linux/build.sh --shell      interactive shell in the build image
./Linux/build.sh --rebuild    cold rebuild (~15-25 minutes)
```

The local build and test images do not ship; the CLI runtime image is also
published to GHCR. On a successful push to `master`, the `publish-image` job in
`.github/workflows/linux.yml` runs only after Linux verification succeeds and
only if the commit is still the master tip, pushing
`ghcr.io/mthomason/mad:latest` and `:<short-sha>` for `linux/amd64`; pull
requests never publish. Manual `workflow_dispatch` of
`.github/workflows/publish-image.yml` publishes the selected commit per its
`require_tip` option (default `false`). The build compiles the twelve headless
frameworks against GNUstep, runs ported versions of their tests plus a toolchain
probe, and builds the `mad` CLI beside them. The CLI's report, Stage 1 and Stage 2
commands run inside the image; PDF export is implemented through the Cairo writer.
The GNUstep divergences it found are listed in `Linux/README.md`, which also
carries the checkpoint's runs and the fixtures they use (`CLI/Fixtures/`).

The iOS regression gate for the platform guards those builds required:

```
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
	-destination 'platform=iOS Simulator,name=iPhone 17 Pro,OS=26.5'
```

(The `OS=` qualifier is needed when several simulator runtimes are installed and
the newest one has no device of that name.)

## The Windows engine asset

`.github/workflows/windows.yml` does not build the engine. The engine needs the
elevated Windows workstation (Visual Studio, MSYS2, Clang, GNUstep from source —
see `docs/developers/build/windows.md`), so the workflow downloads the
`mad-windows-x64.zip` asset from a release and runs the .NET suites against it.
The pinned asset is attached to a **CI-only prerelease** at
`https://github.com/mthomason/MAD/releases/tag/ci-windows-engine-67cd7981`, not
to a product release. It is a Windows verification dependency, not a product
download; the latest stable release remains `v0.8.0`. The asset was built from
clean commit `67cd7981e5b152ce714920d48c7bbcf2cbc5afda` (branch
`feat/fs01-filesystem-ownership`, engine 9.1, revision r6063, serve protocol
2). The earlier `ci-windows-engine-758ad693`, `ci-windows-engine-7ce8b859`,
`ci-windows-engine-b647e394` and `ci-windows-engine-f645c14d` prereleases
remain published intact as superseded CI-only assets. Two values in the
workflow pin that asset:

```yaml
MAD_ENGINE_TAG: ci-windows-engine-67cd7981
MAD_ENGINE_SHA256: 3e6e69b9a3faeacb1053dafcd0ff81eeeb5eace9504b79757d0cc27d9329af74
```

The checksum is verified before extraction, so a replaced, truncated, or
different asset fails the download step with the actual and expected hashes
rather than being used. Before any suite runs, the compatibility gate starts
`mad.exe serve`, sends `engine-info` and `recovery-list`, compares the reported
`protocolVersion` with `serve_protocol_version` in `Versions.yml`, and requires
`query-composition` plus the recovery capabilities (`recovery-list`,
`recovery-checkpoint`, `recovery-recover`, `recovery-adopt`,
`recovery-discard`). It also rejects an asset reporting `sourceDirty=true`. An
older protocol-1 asset fails there with an actionable diagnostic instead of
producing later "unknown method" failures. The gate deliberately does not
require the asset's source commit to equal the PR commit: the job warns on the
run when they differ and verifies the .NET client and WPF app against the pinned
packaged engine, not native Windows sources.

Refresh the pin when the engine contract or packaged engine changes: a change
to `serve`'s protocol or required methods/capabilities, document/cache/query/
layout/export behavior exercised by the Windows client, recovery or composition
semantics, or a runtime/compiler/library change that alters the shipped engine.
A WPF-only or test-only change that does not alter that contract does not need a
new asset; the source-revision warning keeps the distinction visible.

**Workstation checks.** Two complementary checks cover Windows without new CI
infrastructure:

* **Targeted fresh-source check** — for changes touching the engine, CLI,
  `serve`, export/cache/refresh semantics or Windows test expectations, build
  the engine from the exact commit
  (`pwsh -File .\Windows\Engine\build.ps1 -SkipToolchain -NoTest`) and run
  the focused suites
  (`dotnet test Windows\App\Mad.Designer.Windows.Tests\Mad.Designer.Windows.Tests.csproj
  --filter "FullyQualifiedName~CompositionNodeReportsTests|FullyQualifiedName~ViewerOpenResultTests"`).
  With a reusable engine and already-built test assembly this took 13.6 s;
  rebuild the engine only when engine/CLI/Windows Engine source or build inputs
  differ from the last built revision. Use `--no-build` only when the test
  assembly is current; stale `--no-build` output is not proof of changed code.
  Prove source identity with `mad.exe version --json` (`sourceCommit` equals
  HEAD, `sourceDirty` is false); when a build has no `.git`, compare engine
  source hashes against the tested commit instead of claiming identity.
* **Full fresh-source comparison** — at engine milestones (and before relying
  on the pin for a contract change), run both full .NET suites
  (`dotnet test Windows/App/Mad.Designer.Windows.slnx` and
  `dotnet test Windows/Client/Mad.Client.Tests`) against the fresh source build
  and against the pinned/extracted asset, and record divergence, skip counts
  and exact revisions. Do not swap binaries during a test run; use isolated
  source and extraction paths.

This is the checklist:

1. On the elevated workstation, from a clean checkout of the intended commit
   (an isolated clone at the exact SHA with history): if the GNUstep toolchain
   is already built, `pwsh -File .\Windows\Engine\build.ps1 -SkipToolchain`
   (otherwise run it without `-SkipToolchain`), then `pwsh -File
   .\Windows\package.ps1 -OutputDir <distinct-output-dir>`. The second produces
   `mad-windows-x64.zip` and its `.sha256` beside the app's release zip. A clean
   build may reuse third-party `Windows/Engine/build/libs` outputs produced from
   the same pinned libraries; engine sources, the build script and packaging
   inputs must be the clean commit. Record the executable and archive hashes
   separately.
2. Verify the packaged engine's `mad.exe version --json` reports the intended
   `sourceCommit`, `sourceDirty: false`, engine version/revision, protocol and
   capabilities, and run the Windows client and WPF tests against the fresh
   source build and a clean extraction in isolated paths before publishing it.
3. Publish a dedicated GitHub **prerelease** for a CI dependency (non-version
   tag, `--prerelease --latest=false`, clear CI-only title/notes); do not tag a
   stable release or overwrite an existing tag or asset. Upload only
   `mad-windows-x64.zip` and `mad-windows-x64.zip.sha256` (for example with
   `gh release upload <tag> mad-windows-x64.zip mad-windows-x64.zip.sha256`),
   then re-download and verify the published bytes. No current workflow triggers
   on tag/release events; inspect the workflows before creating a release if
   that changes.
4. Record the hash: `(Get-FileHash -Algorithm SHA256 .\mad-windows-x64.zip).Hash`.
   It must equal the contents of the `.sha256` sidecar.
5. Update `MAD_ENGINE_TAG` and `MAD_ENGINE_SHA256` in
   `.github/workflows/windows.yml` in one commit, with any workflow/doc updates.
6. Open the PR. Windows verification downloads the asset, verifies the hash,
   passes the protocol/composition/recovery compatibility gate, and runs both
   .NET suites.

Do not copy the hashes from the preview of a replaced asset or reuse the
previous release's values: the step's error names this section when they drift.
Do not present a CI prerelease as the public product or change site/project
release metadata to point at it; product downloads stay on the stable release.

**Follow-up option (source-built Windows CI).** The hosted job currently tests
a packaged engine; native source verification remains the workstation source
build (`Windows/Engine/build.ps1`). A future source-built Windows CI would need a reproducible Windows
runner recipe (or a dedicated disposable build runner) for the pinned Clang/
GNUstep/C-library toolchain. Do not configure a persistent self-hosted runner
on a developer workstation; record any future runner choice separately.

## Test Databases (Docker)

The live suites and the CLI fixtures use three containers, each created and
maintained by a script beside its framework. All three scripts are idempotent:
`up` creates the container when it is missing, starts it when it is stopped,
and leaves it alone when the pinned image, port and data all match.

|  | MySQL | SQL Server | PostgreSQL |
|---|---|---|---|
| container | `mad-mysql` | `mad-mssql` | `mad-postgres` |
| image | `mysql:8.4` (tag + digest) | `mcr.microsoft.com/mssql/server:2022-latest` (tag + digest) | `postgres:17-bookworm` (tag + digest) |
| host port | `13306` (all interfaces) | `1433` (all interfaces) | `5432` (all interfaces) |
| login | `root` / `root` | `sa` / `Root1@Root2` | `mad` / `mad_test_pw` |
| database | `employees` (300,024 employees) | `AdventureWorksLT2022` (295 products) | `chinook` (275 artists, 3,503 tracks) |
| volume | `mad-mysql-test-data` | `mad-mssql-data` | `mad-postgres-test-data` |
| script | `MADMySQL/TestDatabase/mysql-test-db.sh` | `MADTdsClient/TestDatabase/sqlserver-test-db.sh` | `MADPostgres/TestDatabase/postgres-test-db.sh` |
| pins | `db.conf`: image tag + digest, dataset commit + sha256 | `db.conf`: image tag + digest, backup URL + sha256 | `db.conf`: image tag + digest, SQL URL + sha256 |

All three scripts take the same verbs:

```
<the framework's script> up       # create/start; load the data if missing (default)
<the framework's script> download # fetch + checksum-verify the dataset into the cache (no Docker)
<the framework's script> wait     # block until the server answers
<the framework's script> verify   # re-check the pinned dataset
<the framework's script> status   # container, port, volume, what is loaded
<the framework's script> logs     # tail the server log
<the framework's script> down     # stop (the volume keeps the data)
<the framework's script> reset    # remove the container and its volume
```

The iOS schemes call `up` from the Test action's pre-action and `down` from
the post-action, so each server runs only while its suite does. `up` is also
what to run before the Linux suite or the CLI's `--verify --live`; all three
containers publish on every interface because the Linux image and the CLI
fixtures reach the Mac by name (`mac`), not by loopback.

The cross-database composition sample needs one extra table,
`composition_demo`, in each server. `Samples/setup-databases.sh up` (or
`Samples/setup-databases.ps1 -Action up` on Windows) runs the `up` above and
seeds it; `./Samples/setup-databases.sh status` reports the row counts. See
[`Samples/README.md`](../../../Samples/README.md).

The first `up` is the slow one: MySQL pulls ~600 MB and imports ~168 MB of SQL
(a few minutes); SQL Server pulls ~1.5 GB, starts, and restores the 8 MB
AdventureWorks backup (a minute or two); PostgreSQL pulls ~160 MB and loads the
Chinook SQL in a few seconds. Every later `up` takes seconds. If a
container or volume is deleted, the next `up` rebuilds it from the pins in
`db.conf`; nothing needs to be created by hand. The SQL Server image is
`linux/amd64` only, so on Apple silicon Docker Desktop emulates it and prints a
platform warning — expected, and why the first start is slower than MySQL's.

### Windows and the cross-platform orchestrator

The same three scripts run unchanged on Windows Git Bash; a cross-platform
orchestrator and a PowerShell wrapper sit at the repository root
(`TestDatabase/README.md` is the one place to look):

```powershell
.\TestDatabase\test-databases.ps1 -Action download   # fetch datasets, no Docker
.\TestDatabase\test-databases.ps1 -Action up         # create/start all three
.\TestDatabase\test-databases.ps1 -Action status     # or -Service mysql|tds|postgres
.\TestDatabase\test-databases.ps1 -Action verify
.\TestDatabase\test-databases.ps1 -Action env        # prints the env block below
```

or from Git Bash: `TestDatabase/test-databases.sh up|download|wait|verify|status|logs|down|reset|env [all|mysql|tds|postgres]`.

The download cache is per-platform: `$HOME/Library/Caches/MADTestDatabase`
(macOS), `${XDG_CACHE_HOME:-$HOME/.cache}/MADTestDatabase` (Linux), and
`${LOCALAPPDATA}\MADTestDatabase` (Windows), overridable with `MAD_TESTDB_CACHE`.

Windows uses **local containers** reached at `127.0.0.1` and, unlike the Mac,
**binds the published ports to loopback by default** so the test servers are not
exposed on the LAN (the Mac keeps all-interface publishing because the Linux
image and the CLI fixtures reach its containers by name, `mac`). Override the
bind with `MAD_TESTDB_BIND` only when you have a reason.

The live suites read this environment (apply it in the same session as
`Windows/Engine/build.ps1` before running the Phase 3b live suites):

```
MAD_MYSQL_TEST_HOST=127.0.0.1   MAD_MYSQL_TEST_PORT=13306
MAD_MYSQL_TEST_USER=root        MAD_MYSQL_TEST_PASSWORD=root
MAD_MYSQL_TEST_SCHEMA=employees
MAD_TDS_TEST_HOST=127.0.0.1     MAD_TDS_TEST_USER=sa
MAD_TDS_TEST_PASSWORD=Root1@Root2  MAD_TDS_TEST_DATABASE=AdventureWorksLT2022
MAD_PG_TEST_HOST=127.0.0.1      MAD_PG_TEST_PORT=5432
MAD_PG_TEST_USER=mad            MAD_PG_TEST_PASSWORD=mad_test_pw
MAD_PG_TEST_DATABASE=chinook
```

There is deliberately **no `MAD_TDS_TEST_PORT`**: the TDS live suite hardcodes
1433, so the SQL Server container stays on 1433.

On Windows, the local CLI fixtures are refreshed with `--host 127.0.0.1` (the
documents store `mac`; the flag overrides it for one run without rewriting the
document). Credentials use the current registry CLI flow: the legacy
`--credentials` and `--no-keychain` options were removed in Stage 1.2. Use
`--store user` after provisioning with `mad credentials add`, a read-only
`--credential-map`/`--credential-dir` service map, or a one-use
`--password-stdin`/`--credentials-stdin` with `--expect-endpoint` (see
`docs/developers/cli.md` §3.4). For example, a service map and `--store user`
work without a plaintext password in argv; `--rows` makes the refresh a session
preview that does not replace the saved generation.

**MySQL is on 13306, not 3306.** The Oracle MySQL installer's launchd service
(`com.oracle.oss.mysql.mysqld`) may own 3306 on this Mac, as it did on
2026-10-17. The test container deliberately leaves 3306 alone; the MADMySQL
scheme's Test action sets `MAD_MYSQL_TEST_PORT=13306`, which is what points the
live tests at the container. The CLI fixtures already store `mac:13306`.

**`xcodebuild` cannot pass these through the shell.** A shell environment
variable does not reach the test process, and neither does a `SIMCTL_CHILD_`
prefix — both were measured, not assumed, so `MAD_MYSQL_TEST_PORT=13306
xcodebuild test …` silently runs against 3306 instead. The scheme's
environment is the only way in; the MADMySQL scheme sets
`shouldUseLaunchSchemeArgsEnv = NO` so that its Test action's environment is
the one the test process gets. (The same rule applies to the `MAD_TDS_TEST_*`
and `MAD_PG_TEST_*` variables in the `MADTdsClient` and `MADPostgres` suites;
their schemes set `up`/`down` too.)

For a different server, either override the environment (`MAD_MYSQL_TEST_*`,
`MAD_TDS_TEST_*`, `MAD_PG_TEST_*`) or change the defaults in the test file; the
scripts are the zero-configuration path. When no database can be provisioned,
the live tests skip rather than fail.

## Docker: what runs, and what persists

Only the three test servers are containers. The Linux build has no persistent
container: `./Linux/build.sh` runs `docker run --rm` for every test run, so
nothing from it survives except the images it builds:

* `mad-linux-toolchain:1` — the toolchain cache base (1.15 GB);
* `mad-linux:phase-b` — the build/test image (6.69 GB), whose default command
  runs ctest;
* `mad-cli:latest` — the CLI runtime image (283 MB; `Linux/README.md`). The
  published image is `ghcr.io/mthomason/mad:latest` and `:<short-sha>`
  (`linux/amd64`), published automatically by the `publish-image` job after
  Linux verification succeeds on a `master` push and only if the commit is still
  the master tip; manual `workflow_dispatch` publishes per its `require_tip`
  option, and pull requests never publish.

`docker ps -a` should therefore show `mad-mysql`, `mad-mssql`, and
`mad-postgres` (running or stopped), and nothing else from this project.
`./Linux/build.sh --clean` removes the three Linux images; the three scripts'
`down`/`reset` manage the servers.

## Common Commands

The following command was used to create the app preview for iOS.

`ffmpeg -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=44100 -i AppPreview-iPhone-6_3.mov -vf "scale=886:1920" -c:v libx264 -r 30 -c:a aac -shortest AppPreview-Final.mp4`

## Set the Simulator Time

`xcrun simctl status_bar booted override --time "9:41" `


## PrivacyInfo.xcprivacy Justification

Here is the simple breakdown of why they are correct:

The rejection is because of `BoringSSL`, which is a library that creates a secure, encrypted connection to your database. To do its job, it needs to perform two critical security tasks:

1.  **Generate Randomness:** To make the encryption strong, the library needs to generate truly random numbers. A common and secure way to do this is by using the system's boot time as a starting point.
    * This is what **`NSPrivacyAccessedAPICategorySystemBootTime`** with reason **`35F9.1`** is for. Apple's reason `35F9.1` is specifically "to provide randomness for security purposes."

2.  **Validate Certificates:** To make sure it's connecting to the *real* database server and not an imposter, the library has to check the server's security certificate. Part of that check involves looking at the creation and modification dates of files.
    * This is what **`NSPrivacyAccessedAPICategoryFileTimestamp`** with reason **`C617.1`** is for. Apple's reason `C617.1` is "to access metadata...to validate the integrity and security of files."

In short, you are telling Apple: "My framework uses APIs that access boot time and file timestamps, but it does so for standard, legitimate security reasons required to make a database connection safe."

These are the exact reasons used by thousands of other apps that include `OpenSSL`, `BoringSSL`, or similar cryptographic libraries for secure networking. You are on the right track.
