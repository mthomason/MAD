# Payroll composition lab

An opt-in, isolated testing package for MODERN MAD composition reports and
standalone MADQL.  It provisions deterministic payroll data on the three stock
test servers (MySQL, SQL Server, PostgreSQL), adds a second PostgreSQL container
on its own loopback port and volume, and builds four sample report families plus
an all-SQLite copy that travels as a single folder.

The normal build and PR checks do not run this lab.  Start it explicitly:

```sh
bash TestDatabase/payroll/payroll-lab.sh up
bash TestDatabase/payroll/payroll-lab.sh seed --scale small
bash TestDatabase/payroll/payroll-lab.sh verify --scale small
bash TestDatabase/payroll/payroll-lab.sh samples --scale small
```

On Windows (Git Bash required):

```powershell
pwsh -File TestDatabase\payroll\payroll-lab.ps1 up
pwsh -File TestDatabase\payroll\payroll-lab.ps1 seed
```

Actions: `up`, `seed`, `verify`, `status`, `credentials`, `samples`, `madql`,
`tests`, `bench`, `down`, `cleanup`/`reset`, `help`.  Options: `--scale`
(`small|large` for seed/verify; bench also accepts `1k`, `10k`, `100k`, `large`,
`1m`, `all`, `all+1m`), `--state DIR`, `--docker PATH`, `--show-secrets`
(credentials only), `--keep-state` (cleanup: keep `.state/credentials.json`;
generated fixtures/samples under `.state` are always kept), `--pdf-max-rows N`
(bench; default 100000; PDF skipped above and recorded explicitly).

## What it creates

* **Stock servers** (already provided by `TestDatabase/test-databases.sh`):
  `mad-mysql` (`mysql:8.4`, port 13306), `mad-mssql` (SQL Server 2022, port
  1433), `mad-postgres` (`postgres:17`, port 5432).  Existing datasets and
  logins are untouched.
* **Lab PostgreSQL B**: `mad-payroll-pg-b` from the same pinned PostgreSQL
  image, volume `mad-payroll-pg-b-data`, loopback port 15432 (or the next free
  port, recorded in `.state/credentials.json`).  It is labelled
  `mad.lab.owner=mad-payroll-lab` and seeded with the base cost centers and
  budgets.
* **Lab-owned databases and read-only reporting roles**:
  * MySQL: `mad_payroll_people`, `mad_payroll_people_b`,
    `mad_payroll_people_empty`; roles `mad_people_ro`, `mad_period_ro`,
    `mad_people_b_ro`, `mad_people_empty_ro`.
  * SQL Server: `MADPayroll`, `MADPayrollB`, `MADPayrollNegative`; logins
    `mad_payroll_ro`, `mad_payroll_b_ro`, `mad_payroll_neg_ro`.
  * PostgreSQL A: assignments databases plus the collision database
    `madpayroll_collision`; roles `mad_assign_ro`,
    `mad_assign_missing_ro`, `mad_assign_duplicate_ro`,
    `mad_assign_invalid_ro`, `mad_collision_ro`, `mad_alt_assign_ro`,
    `mad_alt_center_ro`, `mad_alt_shared_assign_ro`,
    `mad_alt_shared_center_ro`.
  * PostgreSQL B: `mad_payroll_centers` (roles `mad_center_ro`,
    `mad_budget_ro`), `mad_payroll_centers_empty` (`mad_center_empty_ro`), and
    its `madpayroll_collision` (role `mad_collision_ro` with a different
    password from PostgreSQL A, to exercise same-username/different-secret
    binding isolation).
* Each database carries a `mad_lab_owner` marker table; cleanup drops the lab
  databases, roles and logins (owned container and volume are checked for the
  `mad.lab.owner=mad-payroll-lab` label), removes only the owned container and
  volume, and unlinks `.state/credentials.json` unless `--keep-state` is given.
  Generated SQLite fixtures, samples, expected files and benchmark data under
  `.state` are kept.  Stock sample databases and personal credentials are never
  touched.
* Passwords are generated per `up` into `.state/credentials.json` (mode 0600,
  git-ignored).  They are disposable local-lab secrets; they are never written
  into `.mad` documents, MADQL files, command arguments, logs, reports or
  committed evidence.  `credentials --show-secrets` prints them only on explicit
  request.

## Samples

`payroll_samples.py build-distribution` writes the curated portable folder
shipped at `Samples/Reports/Payroll/`: four `.mad` files and four local SQLite
source files (`payroll-postings.sqlite3`, `payroll-employees.sqlite3`,
`payroll-assignments.sqlite3`, `payroll-centers.sqlite3`), with bare-filename
source bindings, no credentials, no `reference.sqlite3`, no variants and no
large data.  These distributable samples use deterministic synthetic employee
records (`payroll_recipe.synthetic_employees()`, generated in-module with the
same employee ids and every total and digest over ids unchanged), so the
folders contain no third-party data.  `verify-distribution` refreshes them
offline, checks the rows against the independent oracle, checks the rendered
headers/footers/totals, and checks the stored bindings and file inventory:

```sh
python3 TestDatabase/payroll/lib/payroll_samples.py build-distribution \
    --out Samples/Reports/Payroll
python3 TestDatabase/payroll/lib/payroll_samples.py verify-distribution \
    --out Samples/Reports/Payroll --cli Mac/build/mad-cli/mad
```

See `Samples/Reports/Payroll/README.md` for the report guide, expected totals,
composition details, MADQL links and provenance.

Stage 3C adds a portable revision-5 document acceptance pass over the same
distribution sources and `madql/` programs:

```sh
python3 -I CLI/Tests/run-modern-payroll-tests.py --mad Mac/build/mad-cli/mad
```

It saves, refreshes, compares against standalone execution, group-renders,
emits/re-applies and relocates modern documents for all four report families
and the six-source ledger, and refreshes the distributed legacy samples from a
relocated folder with spaces and Unicode.

`payroll_samples.py build` writes the lab families through the production
engine APIs (`Tools/MADPayrollSampleMaker.m`):

1. **Payroll Allocation by Region** — 4 leaves, 3 composition stages, 7 nodes;
   region + cost-center groups, subtotals and grand total.  Variants:
   `missing_assignment`, `duplicate_assignment`, `collision_b` (a second
   document over overlapping node IDs with different bindings and totals),
   `swapped_bindings` (same username, different secret across PostgreSQL A/B).
2. **Payroll Control Statement** — shared payroll node consumed by two branches
   joined back to detail; period totals printed once as report-group aggregates.
3. **Payroll Exceptions** — employee payroll side and assignment/cost-center
   side LEFT-joined by employee; preserves unmatched postings.  Variants:
   `missing_assignment`, `duplicate_assignment`, `invalid_center`,
   `negative_adjustment`, `empty_centers`, `empty_employees`.
4. **Regional Budget Review** — 5 composition stages, 6 leaves; budget joined at
   region-period grain and displayed once per period footer, never summed over
   detail rows; missing and zero targets preserved and blank/$0.00 targets
   labelled explicitly.

The all-SQLite folder under `.state/samples/sqlite/` (four `.mad` files and
four `.sqlite3` files; no credentials) is the lab deliverable used by
`verify-sqlite` and the native checks.  Live sample definitions are built under
`.state/samples/live/` with non-secret endpoints and usernames only; passwords
must be supplied per run through the native app, the CLI credential map or the
test harness.

### Data provenance and licensing

The lab's small employee fixture `fixtures/employees-1000.tsv` is a 1,000-row
subset of the standard MySQL `employees` sample database from
`datacharmer/test_db` commit `e324b56193ca506ab7cc1ab143a9153d8c4535d7`, which
is licensed **CC BY-SA 3.0** (original data: Fusheng Wang and Carlo Zaniolo;
schema: Giuseppe Maxia; XML-to-relational export: Patrick Crews; copyright
MySQL AB).  The full attribution, licence notice and changes are in
`fixtures/README.md`.  Do not redistribute that fixture without its notice;
the curated `Samples/Reports/Payroll/` folder does not include it and uses
synthetic employees instead.

`verify-sqlite` refreshes every SQLite document, compares complete typed rows
to the independent Python oracle digest, and checks rendered group headers,
subtotals and totals from the JSON report.  `verify-live` uses the native
harness to refresh each live document with four/six independent live logins,
checks the server principal/database/session observed on each leaf connection,
and compares complete rows to the oracle.  `madql` runs the nested SELECT / named
WITH acceptance suites (SQLite and live), the Stage 3D direct cross-source forms
(`flagship-direct.madql`, `budget-aggregated-direct.madql`), canonical reprint round-trips,
failure controls and shared-dependency evidence.  `madql` also runs the
six-source nested/WITH ledger acceptance family (`ledger-nested.madql` /
`ledger-with.madql`), which joins payroll, employees, assignments, centers,
periods and budgets through four levels and reuses one shared upstream node in a
WITH form versus repeated nested definitions.  The verifier checks ordered
columns and types, row identity/multiplicity, join and NULL semantics,
exact-decimal aggregates, forbidden/duplicate/missing matches, explicit
ordering, canonical re-emission round-trips, and shared node source-access
counts.  A deterministic synthetic edge fixture (`edge-semantics-*` and
`edge-joins-*`) additionally covers inner/left/right/full joins, filters
before/after composition, alias shadowing, hidden order keys, unsafe integers
and a runtime single-read proof for shared WITH nodes.  Live small runs use all
six live source credentials and the native harness verifies each source's
principal, database and session identity.

## Credential, timing and publication harness

`tests` drives `Tools/MADPayrollLabHarness.m`, an in-process tool that loads the
real documents through `MADHeadlessDocument` and runs
`MADOperationRefreshComposed` against the live lab servers.  Only the tool wraps
drivers to run an identity SELECT on the same session immediately before each
source statement; nothing is compiled into the engine or app.  It provides
deterministic wait/cancel/publication-failure controls and reports the matrix in
`.state/harness-report-<scale>.json`:

* A — four independent live principals, node/request correlation, row digest.
* B — timing reversal: hold payroll fetch, complete tiny SQLite lookup first.
* C — two documents overlapping in process; distinct generations, identities
  and rows; same endpoint multiple users.
* D — swapped-bindings positive control: successful auth with equal row count
  but distinguishable region allocation; swapped same-username secrets fail
  closed and name the source.
* E — same endpoint, multiple databases/users across base and collision-B
  documents.
* F — cancelled credential wait, missing credential, wrong password, retry,
  mid-fetch cancel, retry, and injected publication failure; every failed or
  cancelled refresh preserves the prior publication and node results.
* G — deterministic export race: G1 pinned CSV/JSON-report/read while G2 is
  building a changed publication; G2 then publishes a new generation; pinned G1
  is retained or refuses explicitly (never silently substituted).
* H — composed publication race: cancellation before and inside the commit,
  injected publish/commit failures, early leaf cancel cleanup ordering, no prior
  generation, and stale same-document completion.
* I — ordinary `MADOperationRefresh` publication race with the same commit,
  failure, cleanup and stale-completion guarantees.
* J — live overlap of a slow PostgreSQL view and the live flagship document,
  forcing both completion orders while observing identities and exports.
* K — late credential/document switch across distinct live documents, proving
  the cancelled operation never touches the new visible document.
* L — in-flight PostgreSQL/MySQL/SQL Server driver cancellation, retry health,
  previous publication preservation, and classification of the driver behavior.

`large-live` (`lib/payroll_large.py`) runs the opt-in large-scale live workload:
the seven-node live flagship document, standalone nested-SELECT and WITH MADQL
programs, stream verification of every posting against the independent
generator, and large live overlap.  Product-default budget refusals are recorded
separately from an explicitly budgeted diagnostic run.

`lib/payroll_surfaces.py` records the one-shot CLI and `mad serve` surfaces
(preview semantics, pinned exports, concurrent live refreshes, and unsupported
cancellation methods).  `lib/payroll_appcheck.py` drives `MADPayrollAppCheck`
over the SQLite samples and live slow-view/flagship documents for native viewer
cancellation and pinned-export evidence.

## Benchmarks

`bench` writes `bench-report-<scale>.json` baselines for composed and ordinary
reports at `1k`, `10k`, `100k`, `large` (300,024 employees / 500,000 postings)
and `1m`, covering cold/warm refresh, ordinary single-query refresh,
first/middle/last paged reads, CSV/PDF exports, standalone MADQL nested/WITH
programs, peak RSS (`/usr/bin/time -l` macOS, `-v` Linux), temporary storage,
output hashes and correctness checks against direct SQLite fixture values.
Reports also record source revision, binary SHA-256 and `mad version --json`,
build configuration, hardware, and a top-level `provenance` object covering
the expected/repository commit, repository cleanliness (`git status
--porcelain`), resolved executable SHA-256/size, embedded identity agreement
between `mad version --json` and the adjacent `MADBuildInfo.plist`, build
configuration, and the identity (path, SHA-256, mtime) of all 12 MAD frameworks
in `Frameworks/`.  Strict provenance requires `MADBuildInfo.plist` to carry
`MADFrameworkDigests` recorded by `scripts/dev/build-info.sh --frameworks-dir
<Frameworks>`; `Mac/build.sh` passes `--frameworks-dir` for both the CLI and
app bundle identities and checks every framework binary against its recorded
digest.  `Mac/build.sh` also runs `scripts/dev/check_framework_freshness.py`
after building frameworks and before assembling the app or CLI (including
`--no-frameworks`), failing if any framework product binary is older than the
newest relevant source/header/resource/project file of that framework (tests,
build outputs and DerivedData excluded).

`--provenance strict` is the default and refuses mismatched, dirty,
mismatched-embedded or stale/missing-framework builds before benchmarking,
exits non-zero, and writes no report file.  Use `--provenance dev` (or
`--allow-dirty-build`) only for intentionally benchmarking uncommitted work:
the report is labelled `development-build` (or `provenance-mismatch` if
identities disagree), `releaseEligible` is false, and the provenance banner is
printed prominently before and after the run.  `--expected-commit SHA` sets the
intended revision (default repository HEAD); `--build-config` (or
`MAD_PAYROLL_BUILD_CONFIG`) records the build configuration hint.  Use the
`madql` subcommand for a
standalone MADQL-only report (`bench-madql-report-<scale>.json`) with
configurable budgets: `--madql-budget-mode default|explicit|both` and
`--madql-timeout-ms`, `--madql-max-rows`, `--madql-max-bytes`,
`--madql-max-temp-bytes`.  Standalone MADQL has no result cache, so its runs
are recorded as cold-only.  `selfcheck` runs a fast deterministic 1k
correctness/schema check in development provenance mode; `selftest` runs the
provenance unit tests without Docker or live databases.  Neither they nor the
benchmarks are part of ordinary PR CI.  Large fixtures live under
`.state/bench/` and are never committed; PDF export is skipped above
`--pdf-max-rows` (default 100000) and the skip is recorded explicitly.

## Layout

* `payroll-lab.sh`, `payroll-lab.ps1` — single opt-in entry point.
* `lib/payroll_recipe.py` — deterministic recipe constants and row generators,
  including the synthetic employee directory for distributable samples.
* `lib/payroll_generate.py` — SQLite fixtures, distribution source writer and
  unified reference database.
* `lib/payroll_oracle.py` — independent Python expected results and digests.
* `lib/payroll_live.py` — provisioning, seeding, verification and cleanup.
* `lib/payroll_samples.py` — builds and verifies the `.mad` sample families
  and the curated `Samples/Reports/Payroll/` distribution folder.
* `lib/payroll_madql.py`, `madql/` — nested/WITH MADQL programs (flagship, six-source four-level ledger, edge semantics and edge joins), verifier and direct SQLite ledger reference.
* `lib/payroll_harness.py` — credential/timing/publication acceptance matrix.
* `lib/payroll_large.py` — opt-in large-scale live document/MADQL/overlap verifier.
* `lib/payroll_surfaces.py` — CLI and `mad serve` surface evidence.
* `lib/payroll_appcheck.py` — native AppKit live/SQLite check orchestrator.
* `lib/payroll_bench.py` — performance/resource baselines.
* `lib/payroll_provenance.py` — provenance collection, mismatch detection and
  strict/dev policy for benchmarks.
* `lib/test_payroll_bench_provenance.py` — synthetic provenance regression
  tests (no Docker or live databases).
* `lib/test_payroll_harness_events.py` — deterministic unit tests for the K
  late-credential gate event/order detector; run without Docker or live
  databases with
  `python3 -I TestDatabase/payroll/lib/test_payroll_harness_events.py`.
* `Tools/MADPayrollSampleMaker.m` — production-API document authoring tool.
* `Tools/MADPayrollLabHarness.m` — in-process credential/timing harness.
* `fixtures/employees-1000.tsv` — pinned 1000-employee lab subset (34.5 KB);
  attribution and CC BY-SA 3.0 notice in `fixtures/README.md`.
* `Tools/MADPayrollAppCheck.m` — AppKit Designer/Viewer/save/reopen check.
* `build-tools.sh` — builds all three native tools (sample maker, credential
  harness, AppKit check) against `Mac/build` frameworks.

The lab is intentionally not wired into routine PR CI.  Live database checks,
races, benchmarks and interactive desktop verification are opt-in because they
require Docker, pinned servers and a graphical session.
