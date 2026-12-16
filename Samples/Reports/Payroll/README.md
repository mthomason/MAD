# Payroll sample reports

Four portable composition reports demonstrating multi-source payroll reporting:
`Payroll Allocation by Region.mad`, `Payroll Control Statement.mad`,
`Payroll Exceptions.mad`, and `Regional Budget Review.mad`.  Each document
refreshes from the four local SQLite files in this folder, so the folder is a
self-contained, redistributable unit with no credentials, no network access and
no dependency on the payroll test lab.

This folder is outside the public `docs/` site tree; see
[`Samples/README.md`](../../README.md) for the other samples and
[`TestDatabase/payroll/README.md`](../../../TestDatabase/payroll/README.md) for
the full lab, variant fixtures and live-server verification.

## Contents

| File | Role |
|---|---|
| `Payroll Allocation by Region.mad` | 7 nodes: 4 leaf sources and 3 composition stages; region and cost-center groups with subtotals and grand total |
| `Payroll Control Statement.mad` | 10 nodes: one shared payroll result consumed by two branches and joined back into posting detail; period total and grand total |
| `Payroll Exceptions.mad` | 7 nodes: two independent employee and assignment/cost-center sides LEFT-joined into one posting view; unmatched rows are retained |
| `Regional Budget Review.mad` | 11 nodes: 6 leaf sources and 5 composition stages; posting detail by region and period with each region-period budget shown once |
| `payroll-postings.sqlite3` | `PayrollPostings`: one row per payroll posting (`PostingId`, `EmployeeId`, `PayPeriod`, `GrossCents`, `GrossAmount`) |
| `payroll-employees.sqlite3` | `EmployeeDirectory`: 1,000 employee records; `FiscalPeriods`: the period code and display name |
| `payroll-assignments.sqlite3` | `EmployeeAssignment`: employee-to-cost-center assignment |
| `payroll-centers.sqlite3` | `CostCenter`: 40 centers in 5 regions; `RegionalBudgets`: region-period budget targets |

The `.mad` files contain definitions and schema metadata, not result rows.
Source bindings are bare filenames (`payroll-postings.sqlite3`, and so on)
resolved relative to the `.mad` file; keep the folder together when copying it
or opening a copy.  Result caches are owned by the application, not stored in
this folder.

## Opening and refreshing

No credentials or database setup are required.  Keep all eight files in the
same folder.

* **MAD Designer (macOS):** choose **File > Open…**, open a `.mad` file, switch
  to **Viewer**, and press **Refresh**.  The full set of workspace tabs, node
  picker and Designer bands is available for the composition graph.
* **Command line:**

  ```sh
  mad refresh "Payroll Allocation by Region.mad"
  mad export "Payroll Allocation by Region.mad" --format pdf --out allocation.pdf
  mad export "Payroll Allocation by Region.mad" --format csv --out allocation.csv
  mad export "Payroll Allocation by Region.mad" --format json --out allocation.json
  mad export "Payroll Allocation by Region.mad" --format html --out allocation.html
  mad result "Payroll Allocation by Region.mad" --format json
  ```

  The commands work from any copy of this folder, including paths with spaces
  and non-ASCII characters.  `mad inspect FILE.mad --json` lists the source
  nodes and shows the resolved local SQLite paths.

## How the sources relate

| Relationship | Key |
|---|---|
| `PayrollPostings` to `EmployeeDirectory` | `EmployeeId` |
| `EmployeeDirectory` to `EmployeeAssignment` | `EmployeeId` |
| `EmployeeAssignment` to `CostCenter` | `CostCenterId` |
| `PayrollPostings` to `FiscalPeriods` | `PayPeriod` = `PeriodCode` |
| `CostCenter` and pay period to `RegionalBudgets` | `CostCenter.RegionId` = `RegionalBudgets.RegionId` and `PayPeriod` = `PeriodCode` |

`PayrollPostings` is the fact source.  `EmployeeDirectory` and
`FiscalPeriods` share one file; `CostCenter` and `RegionalBudgets` share
another.  `RegionalBudgets` is at region-period grain: one target per region
and period, not one per posting or employee.  `GrossCents` and `BudgetCents`
are exact integer cents; `GrossAmount` and `BudgetAmount` are exact decimal
dollars displayed with en_US currency formatting (two decimals, thousands
separators).

## What each report demonstrates

### 1. Payroll Allocation by Region

* **Composition:** 4 leaves → **Staff assignments** (employee directory LEFT
  joined to assignments) → **Regional staff directory** (LEFT joined to cost
  centers) → **Payroll allocation** root (postings LEFT joined to the regional
  staff directory).  7 nodes, 3 composition stages.
* **Layout:** two query groups (region, then cost center), a cost-center
  subtotal per group, a region subtotal per region, and a grand total with
  posting count.  Unmatched postings would appear in a blank region/cost-center
  group.
* **Useful checks:** the node picker shows all seven nodes; selecting
  **Staff assignments** or **Regional staff directory** shows that node's own
  layout; changing a cost center's region in `payroll-centers.sqlite3` changes
  both the grouping and the subtotals after refresh.

### 2. Payroll Control Statement

* **Composition:** the payroll allocation node is shared by **Payroll detail
  branch** and **Payroll control branch**, then the two branches are INNER
  joined back on `PostingId` into the root **Payroll control statement** node.
  This is a diamond-shaped graph (10 nodes), so the shared payroll result is
  materialized once and consumed twice.
* **Layout:** grouped by pay period, with a period total (posting count,
  cents, USD) printed once per period and a grand total.
* **Useful checks:** inspect the graph and node picker; the small sample has
  one pay period, so the single period total equals the grand total of
  `299,450,090` cents (`$2,994,500.90`).  Add a second period to a copy of the
  postings to see separate period totals while the grand total remains the sum
  of postings.

### 3. Payroll Exceptions

* **Composition:** two sides are built independently — **Employee payroll**
  (postings LEFT joined to employee directory) and **Assignment centers**
  (assignments LEFT joined to cost centers) — and are LEFT joined on employee
  id by the root **Payroll exceptions** node (7 nodes).  Unmatched postings and
  missing employee/assignment/center lookups are preserved rather than dropped.
* **Layout:** posting detail grouped by region.  The group header labels a
  blank region as unassigned, and the footer shows region subtotals followed by
  the grand total.
* **Useful checks:** in this base dataset every employee has one valid
  assignment, so all 1,000 postings appear and no blank region group is shown.
  The lab's variant fixtures exercise missing assignments, duplicate
  assignments, an invalid cost center, a negative adjustment and empty
  tables; see `../../../TestDatabase/payroll/README.md`.

### 4. Regional Budget Review

* **Composition:** 6 leaves (postings, employees, assignments, centers, fiscal
  periods, regional budgets) build **Staff assignments** → **Regional staff
  directory** → **Payroll allocation** → **Period-labelled allocation** →
  **Regional budget review** root (11 nodes, 5 composition stages).  The root
  LEFT joins `RegionalBudgets` on both region and pay period.
* **Posting detail vs. budget:** detail rows show one posting each: posting
  number, employee, cost center, period name, gross cents and gross USD.  The
  repeated budget value is **not** a detail column.
* **Region-period budget:** each region-period group footer shows the period
  actual total and, once for that region and period, the budget target (USD).
  The target comes from the single region-period budget row; it is never
  summed once per posting.  A blank target means there is no budget row for
  that region and period; `$0.00` is an explicit zero target.
* **Totals:** the region footer shows actual payroll only and states that
  budgets are shown per period; the report footer shows the grand total actual.
  Budgets are not added across postings or across periods.
* **Useful checks:** the small fixture has one period and five region-period
  cells; region 3 has no budget row (blank target) and region 5 has a zero
  target (`$0.00`).  Inspect the period footers on the last page of each
  region and the region headers that repeat the period-budget note.

## Expected values

The deterministic base dataset contains 1,000 postings for 1,000 employees,
40 cost centers in 5 regions, one pay period `2026-01` (January 2026), and 4
budget rows.

| Region | Postings | Actual cents | Actual USD | Budget target | Budget state |
|---|---:|---:|---:|---:|---|
| 1 | 200 | 59,922,426 | $599,224.26 | $610,250.00 | Under budget |
| 2 | 200 | 59,906,222 | $599,062.22 | $620,500.00 | Under budget |
| 3 | 200 | 59,890,018 | $598,900.18 | *(blank — no row)* | Missing target |
| 4 | 200 | 59,873,814 | $598,738.14 | $641,000.00 | Under budget |
| 5 | 200 | 59,857,610 | $598,576.10 | $0.00 | Zero target |
| **Grand total** | **1,000** | **299,450,090** | **$2,994,500.90** | | |

* **Payroll Allocation by Region:** 1,000 rows, 5 region groups, 40
  cost-center groups (25 postings each), grand total `299,450,090` cents /
  `$2,994,500.90`.
* **Payroll Control Statement:** 1,000 rows; one pay period `2026-01`; period
  total and grand total are both 1,000 postings / `299,450,090` cents /
  `$2,994,500.90`.
* **Payroll Exceptions:** 1,000 rows in the base dataset, 5 region groups, no
  unmatched rows; grand total `299,450,090` cents / `$2,994,500.90`.
* **Regional Budget Review:** 1,000 detail rows, 5 region-period cells, 5
  region footers; grand total actual `299,450,090` cents / `$2,994,500.90`.
  The reported period budgets are `$610,250.00`, `$620,500.00`, blank (region
  3), `$641,000.00` and `$0.00`; they are never totaled into a grand total.

## Readable MADQL examples

The payroll lab keeps standalone MADQL programs for the same relational logic.
They are readable query examples, not generated from these documents and not
imported by them; the `.mad` files carry their own layouts, groups and editable
composition graph, and these samples do not claim a lossless `.mad` ↔ MADQL
round trip.

| Report | MADQL examples |
|---|---|
| Payroll Allocation by Region | [`flagship-nested.madql`](../../../TestDatabase/payroll/madql/flagship-nested.madql), [`flagship-with.madql`](../../../TestDatabase/payroll/madql/flagship-with.madql), and the shorter [`flagship-nested-short.madql`](../../../TestDatabase/payroll/madql/flagship-nested-short.madql) / [`flagship-with-short.madql`](../../../TestDatabase/payroll/madql/flagship-with-short.madql) |
| Payroll Control Statement | [`control-nested.madql`](../../../TestDatabase/payroll/madql/control-nested.madql), [`control-with.madql`](../../../TestDatabase/payroll/madql/control-with.madql) |
| Payroll Exceptions | [`exceptions-full-nested.madql`](../../../TestDatabase/payroll/madql/exceptions-full-nested.madql), [`exceptions-full-with.madql`](../../../TestDatabase/payroll/madql/exceptions-full-with.madql), and the exception-only [`exceptions-only-nested.madql`](../../../TestDatabase/payroll/madql/exceptions-only-nested.madql) / [`exceptions-only-with.madql`](../../../TestDatabase/payroll/madql/exceptions-only-with.madql) |
| Regional Budget Review | [`budget-detail-nested.madql`](../../../TestDatabase/payroll/madql/budget-detail-nested.madql), [`budget-detail-with.madql`](../../../TestDatabase/payroll/madql/budget-detail-with.madql), [`budget-aggregated-nested.madql`](../../../TestDatabase/payroll/madql/budget-aggregated-nested.madql), [`budget-aggregated-with.madql`](../../../TestDatabase/payroll/madql/budget-aggregated-with.madql) |

The lab verifies these programs against bound SQLite/live sources; see
`TestDatabase/payroll/README.md` and `docs/developers/madql-spec.md`.

## Data provenance

Every row in the four SQLite files is generated deterministically by
`TestDatabase/payroll/lib/payroll_recipe.py`.  The 1,000 employee names,
gender labels and hire dates are synthetic records generated by that module
(employee ids `10001`–`11000`); postings, assignments, centers and budgets are
computed from the same recipe.  No third-party data, credentials, unified
`reference.sqlite3`, variant database or large dataset is included in this
folder, and no developer-machine paths or result caches are stored in the
`.mad` documents.

The opt-in payroll lab separately uses a pinned third-party employee fixture
for its own tests; its attribution and CC BY-SA 3.0 licence notice are recorded
in `TestDatabase/payroll/fixtures/README.md`.  These distributed samples do not
use that fixture.

## Regenerating and verifying

Build the engine/app frameworks first (`./Mac/build.sh`), then rebuild the
sample maker tool and regenerate this folder with the deterministic synthetic
data:

```sh
TestDatabase/payroll/build-tools.sh maker
python3 TestDatabase/payroll/lib/payroll_samples.py build-distribution \
    --out Samples/Reports/Payroll
python3 TestDatabase/payroll/lib/payroll_samples.py verify-distribution \
    --out Samples/Reports/Payroll --cli Mac/build/mad-cli/mad
```

`./Samples/build.sh --payroll` runs the same sequence.  The verification
refreshes each document offline, compares complete typed rows with the
independent Python oracle, checks rendered group headers, subtotals and totals,
and confirms that each `.mad` stores only relative SQLite filenames, has no
extra data files or temporary leaves, and contains no absolute paths or
password material.  The generator is the only supported way to regenerate this
folder; it preserves this README.

## Compatibility

Generated with MAD app `0.8.0` / engine `9.1` (portable container `1.1`, store
revision `4`) and the repository's production document writers.  Opening,
refreshing and exporting require a MAD build that reads portable-store
composition documents and includes the SQLite driver.  Keep the four `.mad`
files and four `.sqlite3` files together; the `.mad` files are portable across
copies and directories with spaces or Unicode characters.
