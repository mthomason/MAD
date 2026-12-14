# Stage 1 Windows handoff

**Status:** native Windows verification executed on the authorized workstation
(`desktop-9kv87co`; Windows 11 Enterprise Evaluation 10.0.26300, AMD64; Visual
Studio 18.0; Clang 20.1.8; the GNUstep revisions in
`C:\GNUstep\x64\Release\build.txt`) against the PR revision.  The source build
compiled 132 executables with 0 failures (131 suites, 1,400 tests, plus the smoke
test); the CLI process suite, the .NET client and the WPF suites passed.  One item is
blocked: the Windows Credential Manager synthetic lifecycle, because the only
available logon is an SSH network logon and `CredWriteW` answers
`ERROR_NO_SUCH_LOGON_SESSION` (1312).  The staged wrapper
`C:\Users\Michael\win-cred-lifecycle.sh` completes that lifecycle from an
interactive console session.  Hosted `Windows verification` still tests the
pinned release asset, not this source revision.

> **Historical record (2026-12-14):** Stage 1/1.2 have merged; this handoff is
> preserved as evidence. Hosted `Windows verification` and its pinned engine
> asset were repaired by the 2026-12-14 maintenance update (see
> `.github/workflows/windows.yml` and `docs/project/build/DEVELOPER.md`
> §"The Windows engine asset");
> §7 below describes the Stage 1 hosted workflow and is not current
> instructions. The Credential Manager lifecycle blocked in §4 was later
> completed interactively in Stage 2 — see [the Stage 2 acceptance
> ledger](CLI_STAGE2_ACCEPTANCE.md).

**Branch:** `feat/cli-query-platform`
**Integration point:** the final code and test revision tested here is
`3b2bcc051` (the binary is `5c8b5bca7` plus the fixture-independent test
script); the commits after it are documentation records.
**Source of truth:** the branch's `CLI/Source`, `MAD/Source/MADQL`,
`MADFoundation/Source/MADCredential*`, `MADAPI/Source/MADDatabaseDataBinding.m`,
the three network drivers, `Windows/Engine/build.ps1`, and the ported
`Windows/Engine/Tests`.

---

## 1. What was verified

- The native engine build is the source revision under test, not the pinned
  release asset: `Windows\Engine\build\mad.exe` reports the `5c8b5bc` source
  commit and the Stage 1 capabilities.
- All 131 native suites pass, including `MADLocalFileCoordinatorTests` and
  `MADModelQueryTableTests` (the two suites that failed before the corrective
  pass; their stale assertions were updated to the current setter, remove,
  missing-file and main-thread notification behavior).
- `MADQLTests` passes with the strict decimal, integer, AVG and ENUM/SET cases;
  `MADDatabaseDataBindingTests` passes the negative-offset time case.
- The CLI process suite passes every discovery, demo, run, report, publication,
  transport-refusal, export, credential-status and localization check; the
  source build also passes the Unicode/spaced-path and closed-stdin probes and
  a repeated two-writer stress run.
- `Mad.Client.Tests` passes against the source-built `mad.exe` (the `serve`
  consumer), and `Mad.Designer.Windows.Tests` passes, including the WPF smoke
  test pinned to the London export bytes.
- Ordinary and composed report workflows, offline generation reads/exports and
  machine-readable output are exercised by the process suite and the client.
- The two previously failing suites were investigated: both were stale tests
  against behavior the branch had already corrected, not engine regressions.

## 2. Required environment

The documented Windows engine recipe (`Windows/Engine/toolchain.conf`,
`Windows/Engine/toolchain/bootstrap.ps1`):

- Windows 10/11 with an elevated PowerShell 7 session
- Visual Studio 2026 at `C:\Program Files\Microsoft Visual Studio\18\Community`
- Windows SDK 10.0.26100, Clang/lld 20.1.8, CMake, Ninja, NASM, Meson,
  Strawberry Perl 5.42
- MSYS2 at `C:\msys64`; GNUstep prefix `C:\GNUstep` (the bootstrap builds it)
- Git, curl, tar, Python at the path `build.ps1` expects
- For the live checks, Docker Desktop with the three TestDatabase containers;
  otherwise those tests skip

At run time the GNUstep DLL directory must be on `PATH`:
`C:\GNUstep\x64\Release\bin` and the build directory holding `mad.exe`.

## 3. Build and test: actual results

From `C:\dev\MAD` on the branch, elevated:

```powershell
pwsh -File .\Windows\Engine\build.ps1
```

Result: `### BUILD OK - 132 executable(s), 0 failures`.  The run includes the
smoke test and all 131 suites; `MADTEST MADQLTests tests=24 needs=0 skips=0
failed=0` and `MADTEST MADDatabaseDataBindingTests tests=22 needs=0 skips=0
failed=0` in the final revision.

From Git Bash:

```bash
export PATH="/c/GNUstep/x64/Release/bin:/c/dev/MAD/Windows/Engine/build:$PATH"
MAD_BIN="$(pwd)/Windows/Engine/build/mad.exe" CLI/Tests/run-cli-tests.sh
```

Result: `178 passed, 0 failed` at `3b2bcc051`.  The run before the last two
test-only commits was 167/168, the one failure being a stale headless backtick
expectation that the corrective commit updates.

Unicode and spaced paths, with redirected/closed stdin:

```bash
mad demo --out "C:/Users/Michael/AppData/Local/Temp/mäd 路径 with spaces"
mad run "<that path>/balance.madql" --bindings "<that path>/sources.json" --json
mad run - --bindings "<that path>/sources.json" --json </dev/null
```

The first two succeed (all seven accent/CJK/space variants exit 0) and the
third fails promptly as `E_SYNTAX` with exit 6; the wide-argument entry point
is what makes the Unicode path work.

The .NET suites:

```powershell
$env:MAD_EXE = 'C:\dev\MAD\Windows\Engine\build\mad.exe'
dotnet test Windows\Client\Mad.Client.Tests\Mad.Client.Tests.csproj
dotnet test Windows\App\Mad.Designer.Windows.Tests\Mad.Designer.Windows.Tests.csproj
```

`Mad.Client.Tests` 25/25 and `Mad.Designer.Windows.Tests` 191/191, both against
the source-built engine.

## 4. Blocked: Credential Manager synthetic lifecycle

The native Windows provider is compiled and its error paths are exercised, but
the lifecycle script cannot write a synthetic credential over the SSH
connection: a network logon has no interactive token, so `CredWriteW` (and
`cmdkey`) return `ERROR_NO_SUCH_LOGON_SESSION` (1312).  The provider reports the
failure as `E_CREDENTIAL`/`store_denied`:

```json
{"error":{"code":"E_CREDENTIAL","reason":"store_denied","message":"The secret could not be stored: The Windows credential store could not complete the credential write (error 1312)."}}
```

`credentials status` then reports `"profiles":0`, so no synthetic entry was
left behind.  The provider does not fall back or write a plaintext copy.
Nothing else about the Windows CLI is blocked by this.

To complete the verification, run the staged wrapper from an interactive
console session on the workstation.  The Stage 1.2 wrapper
(`C:\Users\Michael\win-cred-lifecycle-stage12.sh`) runs the final revision's
test against its source-built `mad.exe`; the test creates one synthetic
profile in an isolated `MAD_CONFIG_HOME`, exercises add/list/check/remove/delete
and cleans up:

```text
C:\Program Files\Git\bin\bash.exe -lc "/c/Users/Michael/win-cred-lifecycle-stage12.sh"
type C:\Users\Michael\cred-lifecycle.out
```

The expected last line is `ok: windows-credential stored, read, checked and
deleted one synthetic profile`.  Do not run it as a scheduled or unattended
task; it needs the interactive user's Credential Manager.

The wrapper was re-validated over SSH at the final revision: it reached
`credentials add`, failed with `store_denied`/1312 exactly as above, wrote
`EXIT=1`, and left the isolated index at `"profiles":0`.  Its syntax, its use
of a temporary `MAD_CONFIG_HOME`, the single synthetic profile and the cleanup
trap were inspected; the only missing step is the interactive token.

## 5. Acceptance criteria

- `build.ps1` exits 0 and `### BUILD OK - 132 executable(s), 0 failures`:
  **pass**.
- `mad.exe version --json` is the revision under test and advertises the Stage
  1 capabilities: **pass** (`5c8b5bc`).
- `mad demo`, the offline Stage 1 process suite, Unicode/spaced paths and
  closed stdin: **pass**.
- `mad help --locale ja|zh-Hans|pt-BR|de|es` shows translated headings:
  **pass**.
- Managed transport defaults and pre-connection refusals: **pass** in the
  process suite (MySQL loopback and SQL Server verify-full return
  `E_UNSUPPORTED` without a server).
- The WPF client and its acceptance suites against the source-built `mad.exe`:
  **pass**.
- Native Credential Manager lifecycle: **blocked** by the network logon, with
  the exact error and the interactive command above.

## 6. Integrating corrections

Commit fixes on `feat/cli-query-platform` (or a branch from it) with a DCO
sign-off, push, and update the Stage 1 pull request.  Do not rebuild or replace
the release asset as part of this engagement; the native source build is the
verification.  If a fix changes shared code, re-run `./Linux/build.sh` and the
macOS CLI checks before pushing.

## 7. Hosted workflow today

> **Historical (2026-12-14):** The hosted workflow and asset pin described in
> this section were updated by the 2026-12-14 maintenance change; see the
> update note at the top. Preserved
> below as Stage 1 evidence.

`.github/workflows/windows.yml` downloads `mad-windows-x64.zip` from the pinned
`v0.8.0` release and tests the WPF client against it.  That is compatibility
verification of the shipped asset, not verification of the revision under test.
The workflow prints the asset's `sourceCommit` and warns when it differs from
the checkout; it does not present the asset as native verification.  A real
native job needs the elevated toolchain and is therefore the workstation task
above.
