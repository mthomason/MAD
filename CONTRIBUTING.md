**English** | [简体中文](translations/CONTRIBUTING_zh.md) | [日本語](translations/CONTRIBUTING_ja.md) | [Português (Brasil)](translations/CONTRIBUTING_pt-BR.md) | [Deutsch](translations/CONTRIBUTING_de.md) | [Español](translations/CONTRIBUTING_es.md)

# Contributing to MAD

Thanks for being here. MAD (Mobile Analytics Document) is an open format and
embeddable engine for relational reporting: the `.mad` document, the engine that
refreshes and renders it, the MAD Designer and MAD Viewer apps, and the `mad` CLI.
The apps run on macOS, Windows, and iOS (iOS is between releases and returns in early
2027); the headless engine and CLI run on Linux and Windows, and on macOS
`./Mac/build.sh --cli` builds a native `mad` (the older iOS Simulator build `CLI/build.sh`
remains for dependency testing). Thirteen frameworks
make up the repository — twelve build for macOS as well as iOS, and twelve compile
headlessly on Linux and Windows.

It is one maintainer and an open development process; contributions of every size are
welcome, review is exact, and the best first change is small. This page is the on-ramp,
and [`AGENTS.md`](AGENTS.md) is the map for AI agents.

## Before your first change

Fork the repository, clone your fork, and build and test before you change anything so
you know what green looks like. The shared DerivedData path is not optional: the
frameworks reference each other through `BUILT_PRODUCTS_DIR`.

| Need | Use it for | Notes |
| --- | --- | --- |
| macOS with Xcode | the macOS and iOS apps, and the Apple frameworks | iOS 15+ and native macOS 12.0+; Objective-C |
| Docker | the headless Linux build | the first run source-builds the libobjc2/GNUstep toolchain |
| Optional: MySQL, SQL Server, PostgreSQL | the live driver suites | the suites skip when no server is reachable; [`DEVELOPER.md`](docs/project/build/DEVELOPER.md) has containers |

```sh
# iOS — any framework's suite; pick a simulator by id from the list
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
    -destination 'platform=iOS Simulator,id=<device-udid>' \
    -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared

# macOS — the app and its end-to-end smoke suite
./Mac/build.sh --smoke-test

# Linux — the headless engine: 132 suites, 1,414 tests
./Linux/build.sh
```

[`docs/project/build/DEVELOPER.md`](docs/project/build/DEVELOPER.md) has the full command
matrix, the library build, and the test-database setup.

## Choose a first task

Everything here starts from a green baseline and a bounded change. These lanes are
sized for a first pull request:

* **A docs correction.** A wrong command, a stale fact, a broken link, or a clearer
  example. A correction does not add a public page: the documentation is six languages
  and 45 public documents — 35 site pages, 10 root and folder documents (4 at the
  repository root) — and a new page must be translated into all five other languages
  at once.
* **A test that pins a known bug.** An open issue that names a defect is a witness
  waiting to be written: make the failure reproducible, then fix it.
* **A small exporter.** A new output format through `MADReportExporterRegistry`; the
  registry takes a subclass, not a fork.
* **A scoped existing-driver fix.** A correction or small improvement in the MySQL,
  SQL Server, PostgreSQL, or SQLite driver.

A brand-new database driver is an advanced contribution, not the intended first one:
each driver is a framework of its own, with its own C client library, live test server,
and headless source inventory. The
[driver-authoring tutorial](docs/tutorials/driver-authoring.md) walks it through when
you are ready.

Look for the [`good first issue`](https://github.com/mthomason/MAD/labels/good%20first%20issue)
label, and ask in [Discussions](https://github.com/mthomason/MAD/discussions) if the
scope is unclear. To claim an issue, comment on it saying you are taking it; that
comment is the claim, and there is no separate assignment step.

## The test-first rule

**Write the failing test first.** This is the project's culture, not a suggestion: the
test pins the behaviour before the code exists, and the fix is the change that turns it
green. For format or data work, snapshot the pre-change fixture rather than generating
the expected value with new code — the fixture is the witness that the behaviour was
real.

The loop, in order:

1. Add a failing test that states the behaviour you intend.
2. Run it; watch it fail for the right reason.
3. Implement, then make it green.
4. Run the whole suite for what you touched — the affected framework's iOS and macOS
   targets, the macOS smoke suite for app changes, and `./Linux/build.sh` when the
   headless build compiles the file (`Linux/cmake/*Sources.cmake`,
   `Windows/Engine/cmake/*Sources.cmake`). Every commit must leave every suite green.

The Linux suites record known platform divergences as `NEED` lines rather than silently
skipping them — a new `NEED` must carry a reason, and a divergence that is neither fixed
nor recorded is a failing change.

## Style and DCO

* Tabs, not spaces. Comments where they earn their place, not everywhere.
* New files carry the one-line header, `Copyright © 2012-2026 Michael Thomason.
  SPDX-License-Identifier: MIT` (`//` for source, `#` for scripts).
* Deliberately-unused code is marked with the clang `unused` attribute at the
  declaration — an unmarked unused warning means the code is dead.

Contributions are under the MIT licence (see [`LICENSE`](LICENSE)) and require a DCO
sign-off instead of a CLA. Every commit must end with:

    Signed-off-by: Name <email>

`git commit -s` adds it. By adding the line you certify, under
[developercertificate.org](https://developercertificate.org), that you wrote the change
or have the right to contribute it. The DCO check runs on every pull request.

## Pull requests

Work on a branch off `master` and open the pull request against `master`.

* One concern per PR. Keep the commits reviewable; the project's history is a record,
  not a scratchpad.
* Fill in the [PR template](.github/PULL_REQUEST_TEMPLATE.md) — the test-first checklist
  is there for the reviewer, and "not applicable" answers are fine where they are true.
* Show the test evidence: name the failing test, say what it demonstrated, and report
  the whole suite green. A PR that touches the headless build must show
  `./Linux/build.sh` green on its own branch.
* Review is exact, and the maintainer reviews every PR. Small, focused diffs land
  fastest; expect questions about the failing test and the scope.

**Merging publishes.** After a PR merges to `master`, a successful `Linux verification`
run automatically publishes the runtime image publicly to `ghcr.io/mthomason/mad` as
`latest` and the first 8 characters of the commit's SHA, built for `linux/amd64`;
publication is skipped if `Linux verification` fails or `master` has moved past that
commit, and pull requests never publish. The repository is public, so the merge decision
covers that publication. See [`docs/developers/cli.md`](docs/developers/cli.md) §5.5 and
[`.github/workflows/linux.yml`](.github/workflows/linux.yml).

## If you are an agent

Start with [`AGENTS.md`](AGENTS.md). Before claiming a change is complete, use the
[`mad-verify`](.claude/skills/mad-verify/SKILL.md) skill to route it to the cheapest
verification that can actually fail; when adding, moving, or deleting a source file in
one of the twelve headless frameworks, use
[`mad-headless-port`](.claude/skills/mad-headless-port/SKILL.md).
For performance-sensitive work use [`mad-performance`](.claude/skills/mad-performance/SKILL.md); for commits, pushes and PRs use [`mad-pr-workflow`](.claude/skills/mad-pr-workflow/SKILL.md); and for documentation, localization and registers use [`mad-docs`](.claude/skills/mad-docs/SKILL.md).

The approval gate applies: design or architecture changes, the public API, the document
or store formats, new or removed features and dependencies, and rewrites, renames, and
deletions are described to the maintainer and approved in chat before a branch is
pushed. The repository is public; a pushed branch is visible to everyone.

## Help

[Discussions](https://github.com/mthomason/MAD/discussions) is the place for questions,
ideas, and "is this in scope?" before you invest time. Bugs and driver proposals belong
in issues, with the templates under
[`.github/ISSUE_TEMPLATE/`](.github/ISSUE_TEMPLATE/). Security reports go through the
private path in [`SECURITY.md`](SECURITY.md), never a public issue.

**Maintainer note.** The release identity ([`Versions.yml`](Versions.yml); currently app
0.8.0 / engine 9.1 (r5164)), the bug and fixed registers under `docs/project/registers/`,
and the `good first issue` list are maintained by the maintainer; contributors file
issues and send pull requests.
