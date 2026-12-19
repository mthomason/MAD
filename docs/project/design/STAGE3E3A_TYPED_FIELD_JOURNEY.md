# Stage 3E.3A — Follow a field from database to screen (source-verified record)

**Base:** `6002a15e1739acff14deaf0bc1393850df527c65`. This is a characterization record, not an
approved design or remediation task. Decisions and sequencing are in
[STAGE3E3A_OWNER_DECISIONS.md](STAGE3E3A_OWNER_DECISIONS.md); related pending decisions
`DESIGN-003`, `004`, `007`, `008`, `011`, and confirmed findings `BUG-024`, `BUG-028`–`BUG-031`,
`BUG-051`–`BUG-054`, `DEBT-012`. Raw measurements, sanitized reusable probes, synthetic fixtures
and annotated UI sketches are in the private Stage 3E.3A evidence package and review ZIP; only
sanitized results are recorded here.

## What was exercised

A shared synthetic SQLite fixture (`sales`, `ledger`, `paged`, `dmy_cases`, `epochs`,
`exact_values`, `collation_cases`, `types_affinity`), a nested report-grouping fixture (`nested`),
and an independent Python `decimal`/`datetime`/integer-tick oracle were followed through: the
clean base CLI (ordinary classic queries, revision-5 MADQL `mad run`/save/refresh/result/export,
composition), live MySQL/PostgreSQL/SQL Server scratch probes, a 331,603-row synthetic large
report (refresh/result/export/cache/EXPLAIN/index), disposable scratch encodings for temporal,
decimal and grouping-order candidates, base-owned SQLite binding tests on Apple (32 tests) and
GNUstep (26 select + 31 data-binding), Windows .NET client (25) and WPF (229) tests plus a C#
parse probe against a packaged engine asset whose source revision **`f645c14d` predates and is not
built from base `6002a15e1`**, and actual AppKit and UIKit control interactions (iOS simulator,
synthetic documents). Windows WPF GUI interaction was blocked (no interactive desktop over SSH);
source and tests only. No production file was changed.

## Field journey and first divergence

1. **Schema/import.** SQLite declared `DATE`/`DATETIME`/`TIME`/`TIMESTAMP` fall through to
   `MADDataTypeNumber` (`+dataTypeForNativeType:` in `MADDatabaseSqlite3.m`). Classic binding
   coerces the text via `doubleValue` (`MADDatabaseDataBinding.m`), so `2024-03-10` becomes
   `2024`, `03:04:05` becomes `3`, `23:59:59.999999` becomes `23`, `00:00:00` becomes `0`.
   The modern MADQL path refuses the same column with `E_UNREPRESENTABLE · numeric_loss` rather
   than truncating (`BUG-024`, `BUG-028`).
2. **Explicit temporal semantics.** Typed MADQL literals preserve logical text in `mad run`;
   saved/refreshed results store epoch text (`1710028800.0`, time anchored 2000-01-01
   `946695845.0`, same instant with two offsets collapsing to one epoch, fractional instant
   `1710055800.123456`, DST fall-back `1730597400.0`). Cache columns are TEXT holding epoch
   numbers with no logical kind/zone/precision in the generation receipt (`BUG-028`).
3. **Exact decimals.** `TEXT MAD_DECIMAL` source/cache/result/CSV/detail stay exact; ordinary
   classic document schema `Decimal` renders and totals exact (`…9478`, report `…2483`).
   A revision-5 MADQL document whose source column is `TEXT MAD_DECIMAL(18,4)` writes its
   **document schema field as Number**, while the cache receipt records `MADDataTypeDecimal`.
   The renderer and aggregate SQL select their path from the document schema field, producing
   detail `12345678901234.5664` and totals `…9473`/`…2461` (`BUG-051`).
4. **Presentation.** `RptqDocumentElement +formattedString:` uses `NSDateFormatterShortStyle` in
   the process zone for Date/DateTime/Time, a date-only formatter for TimeStamp, and
   `longLongValue` truncation of fractional epoch text. `--time-zone` accepts only UTC and is
   not passed to the renderer; setting `TZ=America/New_York` changes rendered values
   (`3/10/24`→`3/9/24`, `3:04 AM`→`10:04 PM`, `11/3/24`→`11/2/24`) while machine CSV stays
   host-zone independent. Only `numericFormat` (locale/enabled/decimalCount) persists; there is
   no logical kind, date/time format, preset, zone, field default or reset in any app.
   `layout emit` contains no `numericFormat`/`decimalCount` and `layout apply` silently drops
   element number formatting (`BUG-054`).
5. **Native UI.** AppKit Designer actual interaction: inserting a Data Field, toggling Numeric
   and setting Dec 3 persists and renders `$25.000` (currency style selected by the existing
   boolean) on that placement while another placement stays `25.0000`. UIKit actual interaction:
   the Format tab shows Numeric/Decimals/Currency for the Mac-saved state; tapping minus to 2 and
   turning Currency off autosaves and Viewer renders `25.00`/`…57` while untouched placements
   stay exact. WPF source has no formatting model/inspector; its parse path mirrors the JSON
   losses below. Proposals use one shared field-default/override/reset + explicit Interpret-as
   contract across all three apps, with sample/invalid preview and Refresh-required state.

## Driver fidelity (observed live probes; see private matrix for all rows)

| Provider | Observed loss / classification | Observed safe behavior |
|---|---|---|
| SQLite | Declared temporal text → Number/truncated or refused; invalid UTF-8 → NULL; modern Decimal render bug (`BUG-051`) | 38/10 and 18/4 decimals exact; i64 boundaries/NUL/empty/blob preserved; malformed Decimal and negative zero refused |
| MySQL | Unsigned 8/16/32/64 wrap negative; BIT mapped Boolean with wrong observed values (`BIT(16)=1`→False, `BIT(9)=1`→True, `256`→True; bitmask lost); separate **source-level memory-safety finding** in BIT handling requires private `SECURITY.md` triage and is not runtime-confirmed here (details withheld from public docs); TIME loses sign/fraction and wraps >23h; DATETIME fraction dropped; TIMESTAMP(6) returns NULL; TEXT/TINYTEXT truncate at NUL; empty text/blob → NULL | DECIMAL(38,10)/(18,4) exact; VARCHAR NUL/empty preserved; DECIMAL(65,30) explicit E_SOURCE refusal; TIMESTAMP(0) works |
| PostgreSQL | `money` via double loses precision (max `…58.07` → `9.223372036854776e+16`); numeric/interval kinds mapping; `-0.0`→`-0` | numeric(38/18) exact; microsecond date/time/timestamp/timestamptz and interval text preserved; numeric >38 or NaN explicit refusals; bytea/empty exact |
| SQL Server | `binary`/`varbinary`/`image`/`uniqueidentifier`→NULL; `datetime`/`datetime2` fraction dropped + Z; **`datetimeoffset` drops offset and labels wall clock Z** (wrong instant); `MONEY` double loses trailing zero/max precision; nvarchar truncates at NUL | DECIMAL/NUMERIC exact (scale padded), bit/date/time/unicode/empty vs NULL preserved; SMALLMONEY sampled exact text |

SQL Server `binary`/`guid` and MySQL BIT/TIME/temporal losses are provider-vs-MAD distinctions:
e.g. SQL Server datetime/datetime2 source precision is finite, but MAD discards all fractions;
SQLite's declared temporal type is a convention while MAD discards valid ISO text. Finding
classification for BUG-029: **observed wrong values** (confirmed live), **source-level
memory-safety finding** (not runtime-confirmed with memory diagnostics; handle privately), and
runtime-confirmed diagnostics (none claimed) are distinct.

## Report grouping and ordering architecture

Owner clarification: Query Designer report grouping establishes a logical local report group over
materialized detail rows; it does not request relational `GROUP BY` from the provider. Source trace
at base `6002a15e1` confirms:

* **Creation/persistence.** Mac `MADMacQueryViewController` context menu/popover, iOS
  `MADQueryViewController+BuilderDelegates`, and WPF `QueryViewModel.AddGroupAsync` (serve
  `add-group` mirroring `MADHeadlessDocument`) call `addQueryGroupWithQueryField:andSortOrder:`.
  `MADocument`/`MADHeadlessDocument` create `RptqQueryGroup` rows with `hasField`, `sort`, and
  `weight = lastWeight + 1`, plus group header/footer sections; `MADQueryActiveQueryFields`
  includes `RptqQueryGroup.hasField`, so group keys are projected.
* **Provider SQL.** Legacy `MADQueryFull` emits SELECT/FROM/JOIN/WHERE/LIMIT only — no `GROUP BY`
  or `ORDER BY`. `RptqQuerySort`/`hasQuerySort` is persisted and hashed but is not read by
  `RptqQuery -sortDescriptorsForDatabase:` or `MADQueryFull`. Materialization inserts rows into
  the SQLite cache in provider/query acquisition order.
* **Descriptors/traversal.** `-sortDescriptorsForDatabase:` maps groups sorted by weight to typed
  sort descriptors; `MADDataTableFast -sortUsingDescriptors:` stores them and `-createIndex` builds
  cache indexes; `MADReportFormatter` walks `enumeratorForKeyObjectsSorted` whose ORDER BY uses
  per-column `LSASC`/`MAD_DECIMAL`/numeric collations (SQLite NULL first ASC / last DESC). The
  formatter compares per-level keys via the same `MADStringOrderedCompareUTF8`/typed comparators
  (so cache collation and group-boundary equality agree) and emits headers/footers while retaining
  every detail row. Group aggregates/lookups use `whereClauseForGroupKeys:` and
  `MADQueryCacheAggregateFunction` predicates. Classic refresh (`MADOperationRefreshInitialize`)
  calls `dataTableSort:` before fetch, so cache sort descriptors/indexes are created and classic
  `mad result` reads cache group order; revision-5 `MADQLDocumentRefresh` executes `MADQLExecutor`
  (source-local ORDER BY), writes rows in its result order into a fresh table without calling
  `sortUsingDescriptors:`/`createIndex` (modern cache observed with table only), so `mad result`
  shows MADQL result order while `MADReportPageBuilder` sorts the render table in memory by report
  group descriptors before `MADReportFormatter` formats.
* **MADQL distinctions.** Relational `GROUP BY` reduces rows in SQL with byte-distinct grouping;
  `ORDER BY` controls persisted result order (e.g. `mad result`). `REPORT GROUP BY` persists as
  `RptqMADQLOrderKey.kind=1`, validates/binds/emits/round-trips, but does not create
  `RptqQueryGroup` rows or report bands today (`layout emit` for `report_meta.mad` shows
  `groups: []`). Report bands come from classic `RptqQueryGroup`/layout groups.
* **Nested probe (18 rows, two levels `outer_key`/`inner_key`, duplicate keys, NULL, empty, case
  and accented text, independent `ORDER BY seq DESC`).** All 18 detail rows appeared once; outer
  groups were `NULL(blank)`, `''(blank)`, `A/a`, `B/b`, `C`, `Á/á`, `Å/å`; inner groups stayed
  within each parent with no reopened group; NULL and empty-string groups are distinct though both
  render blank; headers show the first row's spelling; `mad result` retained the explicit
  `ORDER BY seq DESC` order (`[7,2,11,15,4,17,9,13,18,5,16,8,12,1,14,3,10,6]`) while report
  traversal ordered by hierarchy and then preserved `seq DESC` within each innermost group because
  cache rowids follow acquisition order and the full composite index tie-breaks equal keys by
  rowid. Classic provider SQL has no explicit detail sort and `RptqQuerySort` is unused, so explicit
  detail ordering is not represented as a report descriptor; it currently relies on acquisition
  order/rowid.
* **Confirmed defect retained as `BUG-053`.** Cache/formatter group equality agrees; no separated or
  repeated groups occurred. Yet group-scoped aggregate/lookup predicates append `column = ?`/`=`
  without `COLLATE` using the last row's exact key bytes: binary SQLite equality excludes rows that
  the formatter folded into the same group. Observed: `A/a` outer sum `22` vs exact `24`; `x/X`
  inner sum `4` vs `6`; `B/b` group `22` vs `42`; `Á/á` group `10` vs `21`; `Z/z` inner `6` vs `13`.
  The previous BUG-053 claim that query-vs-report order difference was itself a defect is withdrawn;
  that difference is intentional architecture.
* **Proposed future default (`DESIGN-011`, not approved):** (1) outermost group ordering, (2)
  successive nested group ordering, (3) explicit detail ordering, (4) stable cached row ordinal as
  final tie-breaker; define typed comparator/NULL placement and explicit detail descriptors.
  Changes to group levels/direction/header/footer/aggregates or detail ordering over already
  materialized fields can be computed locally from the cache without a provider request, but
  current `MADPublicationRowSemanticsFingerprint` hashes `RptqQueryGroup` and `RptqQuerySort`, and
  query/group edits alter definition/query revision and require refresh/revalidation; changes to
  non-materialized fields, relational GROUP BY/HAVING, or provider/MADQL ORDER BY text need refresh.
  Decide whether local order transformations are presentation-only while preserving verified
  generation/offline rules.
* **Other ordering evidence.** Raw `DDMMYYYY` integers sort numerically `[1012026, 15062025,
  31122024]`, not chronologically; MADQL `ORDER BY dmy` returned `[7,11,3,9,2,8,5,6,4,1,10]`;
  typed chronological oracle `[5,1,7,11,2,8,3,9]`; `1012026` zero-pads to `01012026`; invalid
  `31022026`/`29022025` have no date semantics; month-of-year differs from year-month; Unix
  seconds/milliseconds are never inferred. The 17-row paged fixture produced 3 pages, 17 details
  once, A footer page 2, B header page 2/continuation page 3 without repeated header, report total
  page 3. The 331,603-row report exported 11,848 pages with 331,603 rows, 64 group headers/footers
  and total `83728901.1800`.

## Exact values, JSON, serve and .NET

`mad run` and `mad result --format json` preserve exact decimals and integers over 2^53 as
strings; binary is base64; NULL/empty/NUL distinct. Report `export --format json` writes exact
digits as bare JSON numbers; `mad serve node-result` converts exact decimals through `double`
(`1.2345678901234569e+27`, `12345678901234.568`) and fails the whole response for binary
(`Invalid type in JSON write (_NSInlineData)`, `BUG-052`). JavaScript `JSON.parse` loses i64
max/9007199254740993/decimals; WPF `ConvertValue` `GetDecimal()` parses the 38-digit report
token as `1234567890123456789012345678.1` and serve doubles as `1234567890123456900000000000`
and `12345678901234.568`. Negative zero is refused in numeric caches, returned as `"-0"` by
`mad run`, and seen as `0`/`-0` per provider. Embedded NUL is preserved in SQLite/PG and
MySQL VARCHAR, truncated in MySQL TEXT/TINYTEXT and SQL Server nvarchar.

## Cache and index baseline

`MADReportFormatter`/`MADArrayCaching` page layout/index cache stores archived page sections and
row-ID arrays keyed by layout hash and generation in SQLite table `ac(ci INTEGER PRIMARY KEY,
ck BLOB)`; headless uses private scratch, apps document cache; prior UX.3 historical iOS numbers:
331,603 rows/9,212 pages ~63.6 MB cache, random layout p50 0.22 ms; 331,604-page variant
~270.6 MiB cache, p50 0.03 ms (historical, not rerun). MADQL uses a temporary SQLite workspace
(journal OFF, temp_store FILE, cache_size -8000, lazy row source, operation-owned cleanup).

Large fixture `.maddb` (29,605,888 B, two generations retained): table 20,422,656 B / 2,493
pages; `i0` and `i1` are identical 4,587,520 B single-column `region` indexes from
`sortDescriptorIndexGroupsForSortDescriptors:` (`DEBT-012`). Correct arithmetic: each index is
15.50% of the file; both are 30.99% combined (9,175,040 B, 1,120 pages); one potentially
redundant copy is 15.50% (4.59 MB, 560 pages). Potential savings are not realized savings.
Source structure: the helper returns the full sort descriptor array plus one single-key array per
descriptor, so with one descriptor both entries are identical; history/comments document no
different rationale, no consumer names the indexes, and `EXPLAIN` uses `i1` for `region = ?
COLLATE LSASC`. `rowid=?` uses INTEGER PRIMARY KEY (warm p50 5.5 µs, p95 6.5 µs); region
equality indexed p50 8.1 ms for ~5k rows; region+id ordering adds a temp B-tree (p50 2.13 s);
unindexed day ordering 10.7–133.1 ms at several offsets; CLI result offset seeks p50 26–30 ms
(startup dominated). Timings: cold refresh 2.54 s / 37.6 MB RSS, warm 2.61 s / 43.5 MB; result
CSV 3.94 s; export CSV 4.64 s; json-report 118.03 s / 165.5 MB RSS / 343 MB output (verified then
removed); composed parent refresh 3.56 s / 74.7 MB, three 20.43 MB row files, exact totals, no
root indexes until sort.

## Temporal representation assessment (corrected)

The earlier fixed-6 proposal is lossy for SQL Server `datetime2(7)`/`datetimeoffset(7)`. Bounded
scratch probe (`probes/temporal_precision_probe.py`, 100,000 values at 100 ns, independent integer
oracle; full data in `measurements/temporal-precision.json`):

* **Fixed6 UTC text** preserved only 9,937/100,000 values (90,063 lost seventh digits); reject.
* **Fixed7 UTC text** exact 100,000/100,000, ordered/equal across offsets, indexed range p50
  ~0.0067 ms, 7.43 MB table+index (table 3.72 MB, index 3.70 MB); **fixed9 text** exact at
  7.86 MB (+0.43 MB future nanosecond headroom).
* **Exact int64 100 ns ticks** exact/orderable/equal, 3.39 MB table+index (1.70+1.68 MB), range
  p50 ~0.0065 ms. From 0001-01-01 max SQL Server value `3,155,378,975,999,999,999` fits with
  headroom `6,067,993,060,854,775,808` to int64 max (~29,227-year span); cannot cover full
  PostgreSQL timestamp range (4713 BC–294276 AD) with one int64 column.
* **Split day + intraday ticks** exact/orderable/equal (3.79 MB, composite index, range p50
  ~0.0066 ms) supports very wide provider ranges at the cost of two columns/composite predicates.
* **Offset timestamps:** offset-bearing local text verbatim is exact text but misorders
  chronologically and gave equality 5/10 for same instant at two offsets. UTC fixed7 + offset
  minutes (7.69 MB) and UTC int64 ticks + offset minutes (3.65 MB) both preserved offsets,
  ordering and equality 10/10; keep normalized UTC instant as the order/equality key and original
  offset separately. Civil Date (`YYYY-MM-DD` text 3.79 MB or day integer 2.39 MB), Time of day
  (fixed7 text 5.01 MB or intraday ticks 2.99 MB) and LocalTimestamp (fixed7 text 7.24 MB or
  int64 ticks 3.39 MB) are separate no-zone kinds. Duration signed int64 100 ns ticks exact/ordered
  (2.99 MB; covers MySQL ±838:59:58.000001 extremes); PostgreSQL `interval` months/days need a
  structured calendar-interval kind, not sub-day ticks. Decimals remain `TEXT COLLATE MAD_DECIMAL`
  (exact/ordered; 5.41 MB vs 3.39 MB REAL which exact-matches only 4/100,000; BINARY text
  misorders; scaled int only fixed small scale). Trimmed text fractions with `Z` misorder
  (`…00Z` after `…00.000001Z`); reject REAL epochs/6-digit text as general contract. Store
  explicit kind/precision/range/encoding revision metadata; refuse values outside range/precision.

Pin probe: current generation export succeeds; superseded generation fails `E_GENERATION` in a
fresh process even while files remain, destination sentinel unchanged; `--cached --generation`
is a usage error. No production changes were made from these findings.

## Scrimpter comparison (read-only at `c03ce228c34e`)

`MADValue` stores only double/string/bool/null; arithmetic uses `doubleValue` and
locale-sensitive string conversion; comparisons are two-valued type-strict; NULL and divide by
zero yield soft NULL; `MADScrimpter run:completion:` installs process-global hooks and evaluates
during parse; the declared data-source protocol is never called; the build is Xcode-only
(macOS/iOS), with no compile-once plan, field identity, exact decimal, SQL 3-valued NULL,
cancellation or bound. Quantity × unit price therefore loses exactness (`0.1×3`), and
conditional style has no host/appearance contract in Scrimpter and collides with the static
style/model recorded in `DESIGN-007`. Recommendation: do not adopt its runtime; if expressions
are later authorized, share/extract MADQL's pure typed operations and define conditional
appearance separately.

## Reproducible probes (`probes/` in review ZIP)

Sanitized, reusable scripts include `make_typed_fixture.py`, `run_cli_probes.py`,
`run_live_probes.py` (opt-in only; requires `--live` and synthetic `MAD_*_TEST_*` credentials;
unique scratch names cleaned in `finally`), `make_large_fixture.py`, `bench_large_analysis.py`
(self-contained setup/cache/CLI timings), `scratch_encodings.py`, `grouping_probe.py`, and
`temporal_precision_probe.py`. They use synthetic data only and run from a clean temporary
directory with `--mad /path/to/base/mad`; no real credentials, private fixtures or destructive
operations against existing databases. Current defective-output characterization (e.g. grouping
aggregate mismatch, fixed6 loss) is explicitly labelled as characterization; intended correctness
is in the owner decision package, not asserted as already true.
