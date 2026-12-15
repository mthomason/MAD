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

`payroll_samples.py build` writes four families through the production engine
APIs (`Tools/MADPayrollSampleMaker.m`):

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
   region-period grain and displayed once per period (MAX in a period footer),
   never summed over detail rows; missing and zero targets preserved.

The all-SQLite folder under `.state/samples/sqlite/` (four `.mad` files and
four `.sqlite3` files; no credentials) is the portable deliverable intended for
opening in MAD Designer.  Live sample definitions are built under
`.state/samples/live/` with non-secret endpoints and usernames only; passwords
must be supplied per run through the native app, the CLI credential map or the
test harness.

`verify-sqlite` refreshes every SQLite document, compares complete typed rows
to the independent Python oracle digest, and checks rendered group headers,
subtotals and totals from the JSON report.  `verify-live` uses the native
harness to refresh each live document with four/six independent live logins,
checks the server principal/database/session observed on each leaf connection,
and compares complete rows to the oracle.  `madql` runs the nested SELECT / named
WITH acceptance suites (SQLite and live), canonical reprint round-trips,
failure controls and shared-dependency evidence.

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

`bench` runs `.state/bench-report-*.json` baselines with `/usr/bin/time -l` for
peak RSS: cold/warm refresh, per-leaf fetch and composition/publish stage times
from the native harness, cache disk and scratch cleanliness, pagination reads,
CSV and PDF export (PDF is skipped above `--pdf-max-rows`, default 100000, and
the skip is recorded explicitly).  Scales: `1k`, `10k`, `100k` (employees and
postings), `large` (300,024 employees / 500,000 postings), and `1m` stretch.
Large fixtures live under `.state/bench/` and are never committed.

## Layout

* `payroll-lab.sh`, `payroll-lab.ps1` — single opt-in entry point.
* `lib/payroll_recipe.py` — deterministic recipe constants and row generators.
* `lib/payroll_generate.py` — SQLite fixtures and unified reference database.
* `lib/payroll_oracle.py` — independent Python expected results and digests.
* `lib/payroll_live.py` — provisioning, seeding, verification and cleanup.
* `lib/payroll_samples.py` — builds and verifies the `.mad` sample families.
* `lib/payroll_madql.py`, `madql/` — nested/WITH MADQL programs and verifier.
* `lib/payroll_harness.py` — credential/timing/publication acceptance matrix.
* `lib/payroll_large.py` — opt-in large-scale live document/MADQL/overlap verifier.
* `lib/payroll_surfaces.py` — CLI and `mad serve` surface evidence.
* `lib/payroll_appcheck.py` — native AppKit live/SQLite check orchestrator.
* `lib/payroll_bench.py` — performance/resource baselines.
* `Tools/MADPayrollSampleMaker.m` — production-API document authoring tool.
* `Tools/MADPayrollLabHarness.m` — in-process credential/timing harness.
* `fixtures/employees-1000.tsv` — pinned 1000-employee subset (34.5 KB).
* `Tools/MADPayrollAppCheck.m` — AppKit Designer/Viewer/save/reopen check.
* `build-tools.sh` — builds all three native tools (sample maker, credential
  harness, AppKit check) against `Mac/build` frameworks.

The lab is intentionally not wired into routine PR CI.  Live database checks,
races, benchmarks and interactive desktop verification are opt-in because they
require Docker, pinned servers and a graphical session.
