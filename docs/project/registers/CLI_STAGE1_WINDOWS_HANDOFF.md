# Stage 1 Windows handoff

**Status:** native Windows verification pending; no Windows build was executed in
this engagement.  Hosted `Windows verification` still tests the pinned release
asset, which is not the revision under test.  This record is the focused handoff
for the Windows workstation.

**Branch:** `feat/cli-query-platform`
**Integration point:** the head commit of the Stage 1 pull request (the pull
request description carries the final SHA).
**Source of truth:** the branch's `CLI/Source`, `MAD/Source/MADQL`,
`MADFoundation/Source/MADCredential*`, `Windows/Engine/build.ps1`, and the two
`MADQLTests.m` copies.

---

## 1. What is already done

- The command core, MADQL engine, report operations, credential engine, row
  output and localization catalogs are all portable Objective-C/C and are
  compiled by the Linux build (132/132 suites, 17 MADQL tests, the Stage 1
  process suite).
- `Windows/Engine/build.ps1` now compiles every `CLI/Source/*.m` recursively
  (`Source/Core`, `Source/Commands`, `Source/Output`, `Source/Credentials`),
  adds the MADQL include path, and copies `CLI/Resources/Messages.json` to
  `Windows/Engine/build/Resources/Messages.json` beside `mad.exe`.
- `Windows/Engine/cmake/MADFoundationSources.cmake` and `MADSources.cmake`
  carry the new cross-platform credential and MADQL sources.  Linux excludes
  both native providers; the Windows list includes
  `MADWindowsCredentialProvider.m` (the CLI's `--store user` branch needs it),
  and `advapi32` is already on the link line.
- `Windows/Engine/Tests/MADQLTests.m` is a byte-identical copy of the Linux
  suite and `MADQLTests` is registered in `$testNames`.
- `MADFoundation/Source/MADWindowsCredentialProvider.{h,m}` implements
  `CredReadW`/`CredWriteW`/`CredDeleteW` with `MAD/v2/<profile>/<version>`
  targets, `CRED_TYPE_GENERIC`, `CRED_PERSIST_LOCAL_MACHINE`, a pre-write
  2,560-byte envelope check, distinct not-found/access-denied errors and
  freed/zeroed buffers.

## 2. Required environment

The documented Windows engine recipe (`Windows/Engine/toolchain.conf`,
`Windows/Engine/toolchain/bootstrap.ps1`):

- Windows 10/11 with an elevated PowerShell 7 session
- Visual Studio 2026 at `C:\Program Files\Microsoft Visual Studio\18\Community`
- Windows SDK 10.0.26100, Clang/lld 20.1.8, CMake, Ninja, NASM, Meson,
  Strawberry Perl 5.42
- MSYS2 at `C:\msys64`; GNUstep prefix `C:\GNUstep` (the bootstrap builds it)
- Git, curl, tar, Python at the path `build.ps1` expects (or edit the local
  untracked path)
- For the live checks, Docker Desktop with the three TestDatabase containers;
  otherwise those tests skip.

## 3. Build and test

From `C:\dev\MAD` on the branch, elevated:

```powershell
pwsh -File .\Windows\Engine\build.ps1 -Clean
```

Expected: the framework build, `mad.exe`, the 130+ test executables, and the
run.  The MADQL suite must print:

```text
MADTEST MADQLTests tests=17 needs=0 skips=0 failed=0
```

Then:

```powershell
.\Windows\Engine\build\mad.exe version --json
.\Windows\Engine\build\mad.exe help
.\Windows\Engine\build\mad.exe demo
.\Windows\Engine\build\mad.exe help --locale ja
```

`version --json` must include `commandContractVersion`, `madqlVersions`, the
`madql-standalone-1` capability, and a real source commit/revision.
`demo` must print the three-row balance table with a NULL amount.

From Git Bash (the process suite is POSIX shell):

```bash
MAD_BIN="$(pwd)/Windows/Engine/build/mad.exe" \
  ./CLI/Tests/run-cli-tests.sh
```

The suite uses `mktemp`, `grep`, `find` and Python; Git Bash provides them.  It
does not touch Credential Manager.  The installed message catalog is found at
`<exe dir>/Resources/Messages.json`.

For live standalone checks (Docker containers up):

```bash
MAD_BIN="$(pwd)/Windows/Engine/build/mad.exe" \
  ./CLI/Tests/run-live-tests.sh
```

The cross-database section uses `docker exec mad-postgres` for a tiny probe
table; supply `MAD_*_TEST_*` overrides for a different server.

Finally:

```powershell
dotnet test Windows\Client\Mad.Client.Tests\Mad.Client.Tests.csproj
dotnet test Windows\App\Mad.Designer.Windows.Tests\Mad.Designer.Windows.Tests.csproj
```

with `MAD_EXE` pointing at the freshly built `mad.exe` (not the release asset).

## 4. Remaining Windows-specific work

1. **Compile and fix.**  No Windows toolchain ran here.  Expect possible
   GNUstep/Windows gaps in the new files: `_WIN32` guards, `<wincred.h>`,
   `advapi32` in the link line, `strcasecmp`/`strdup` spellings, and dispatch
   signal sources (the CLI installs a `DISPATCH_SOURCE_TYPE_SIGNAL` handler;
   Windows has no SIGINT through that API — if it does not compile, guard the
   cancellation block to POSIX and let Ctrl-C terminate the process on Windows,
   documenting the difference).
2. **Credential Manager.**  The provider is excluded from the Apple target and
   included in the Windows engine sources, but has never been executed.  Test:
   `credentials status`, `credentials template`, a service-map run, and a user
   store add/read/rotate/delete with a synthetic account.  Verify the 2,560-byte
   envelope boundary and UTF-8 cross-read with the Objective-C engine.
3. **Messages.**  Confirm `build.ps1` copies `Messages.json` into
   `build/Resources`; if the packaging step relocates `mad.exe`, the catalog must
   travel with it (the search is `<exe>/Resources`, then
   `<exe>/../share/mad/messages`).
4. **CLI tests.**  The process suite expects a POSIX shell.  If Git Bash is not
   acceptable, port the checks to PowerShell; do not weaken them.
5. **Hot path.**  Confirm `mad serve` still powers WPF unchanged and the client
   acceptance suites pass against the source-built engine.
6. **TDS ownership.**  The executor no longer closes a SQL Server connection
   after `executeSQL:` (the driver owns it); verify a program with two SQL
   Server reads and a metadata `sources test` leaves no crash or leaked
   process.

## 5. Acceptance criteria

- `build.ps1 -Clean` exits 0; all suites pass; `MADQLTests` reports 17/0.
- `mad.exe version --json` is the revision under test (full SHA) and advertises
  the Stage 1 capabilities.
- `mad demo` and the offline Stage 1 process suite pass from a clean build.
- `mad.exe help --locale ja|zh-Hans|pt-BR|de|es` shows translated headings.
- A service-map run reaches MySQL, PostgreSQL and SQL Server; a changed endpoint
  fails before release; two accounts on one endpoint resolve independently.
- The WPF client and its acceptance suites pass against the source-built
  `mad.exe`.
- Record the OS version, compiler and GNUstep revisions, the exact commands and
  the results in this file or the pull request.

## 6. Integrating corrections

Commit fixes on `feat/cli-query-platform` (or a branch from it) with a DCO
sign-off, push, and update the Stage 1 pull request.  Do not rebuild or replace
the release asset as part of this engagement; the native source build is the
verification.  If a fix changes shared code, re-run `./Linux/build.sh` and the
macOS CLI checks before pushing.

## 7. Hosted workflow today

`.github/workflows/windows.yml` downloads `mad-windows-x64.zip` from the pinned
`v0.8.0` release and tests the WPF client against it.  That is compatibility
verification of the shipped asset, not verification of the revision under test.
The workflow now prints the asset's `sourceCommit` and warns when it differs
from the checkout; it does not silently present the asset as native
verification.  A real native job needs the elevated toolchain and is therefore
the workstation task above.
