# Stage 3E.3A — Follow a field from database to screen (source-verified record)

**Base:** `6002a15e1739acff14deaf0bc1393850df527c65`. This is a characterization record, not an
approved design or remediation task. Decisions and sequencing are in
[STAGE3E3A_OWNER_DECISIONS.md](STAGE3E3A_OWNER_DECISIONS.md); related pending decisions
`DESIGN-003`, `004`, `007`, `008`, and confirmed findings `BUG-024`, `BUG-028`–`BUG-031`,
`BUG-051`–`BUG-054`, `DEBT-012`. Raw measurements, synthetic fixtures and annotated UI sketches
remain in the private Stage 3E.3A evidence package; only sanitized results are recorded here.

## What was exercised

A shared synthetic SQLite fixture (`sales`, `ledger`, `paged`, `dmy_cases`, `epochs`,
`exact_values`, `collation_cases`, `types_affinity`) and an independent Python `decimal`/`datetime`
oracle were followed through: the clean base `mac` CLI (ordinary classic queries, revision-5
MADQL `mad run`/save/refresh/result/export, composition), live MySQL/PostgreSQL/SQL Server
scratch probes, a 331,603-row synthetic large report (refresh/result/export/cache/EXPLAIN/index),
disposable scratch encodings for temporal and decimal candidates, base-owned SQLite binding tests
on Apple (32 tests) and GNUstep (26 select + 31 data-binding), Windows .NET client (25) and WPF
(229) tests plus a C# parse probe against a pinned packaged engine, and actual AppKit and UIKit
control interactions (iOS simulator, synthetic documents). Windows WPF GUI interaction was
blocked (no interactive desktop over SSH); source and tests only. No production file was changed.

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

| Provider | Observed loss | Observed safe behavior |
|---|---|---|
| SQLite | Declared temporal text → Number/truncated or refused; invalid UTF-8 → NULL; modern Decimal render bug (`BUG-051`) | 38/10 and 18/4 decimals exact; i64 boundaries/NUL/empty/blob preserved; malformed Decimal and negative zero refused |
| MySQL | Unsigned 8/16/32/64 wrap negative; BIT mapped Boolean and read from one byte (BIT(16)=1 reads False; 256 reads True; out-of-bounds read); TIME loses sign/fraction and wraps >23h; DATETIME fraction dropped; TIMESTAMP(6) returns NULL; TEXT/TINYTEXT truncate at NUL; empty text/blob → NULL | DECIMAL(38,10)/(18,4) exact; VARCHAR NUL/empty preserved; DECIMAL(65,30) explicit E_SOURCE refusal; TIMESTAMP(0) works |
| PostgreSQL | `money` via double loses precision (max `…58.07` → `9.223372036854776e+16`); numeric/interval kinds mapping; `-0.0`→`-0` | numeric(38/18) exact; microsecond date/time/timestamp/timestamptz and interval text preserved; numeric >38 or NaN explicit refusals; bytea/empty exact |
| SQL Server | `binary`/`varbinary`/`image`/`uniqueidentifier`→NULL; `datetime`/`datetime2` fraction dropped + Z; **`datetimeoffset` drops offset and labels wall clock Z** (wrong instant); `MONEY` double loses trailing zero/max precision; nvarchar truncates at NUL | DECIMAL/NUMERIC exact (scale padded), bit/date/time/unicode/empty vs NULL preserved; SMALLMONEY sampled exact text |

SQL Server `binary`/`guid` and MySQL BIT/TIME/temporal losses are provider-vs-MAD distinctions:
e.g. SQL Server datetime/datetime2 source precision is finite, but MAD discards all fractions;
SQLite's declared temporal type is a convention while MAD discards valid ISO text.

## Ordering, grouping and pages

* Raw `DDMMYYYY` integers sort numerically `[1012026, 15062025, 31122024]`, not chronologically;
  MADQL `ORDER BY dmy` returned `[7,11,3,9,2,8,5,6,4,1,10]` (NULLS LAST), matching persisted
  result. Independent typed chronological order of valid cases is `[5,1,7,11,2,8,3,9]`;
  `1012026` zero-pads to `01012026` → 2026-01-01; invalid `31022026`/`29022025` have no date
  semantics; month-of-year `[3,7,9,11,5,2,8,1]` differs from year-month; Unix seconds and
  milliseconds are never inferred from magnitude.
* SQL `GROUP BY region` returns `[North, South, NULL]` (NULLS LAST) while the same report's band
  grouping prints `[NULL/blank, North, South]` (NULL first). Query source-local ordering uses
  `COLLATE BINARY` + `NULLS LAST`; report cache grouping uses `LSASC` (case-fold) with NULL
  first, so `A`/`a`, `B`/`b`, `Á`/`á` positions also differ (`BUG-053`). Empty string and NULL
  are distinct groups that both render blank. Presentation changes never reorder.
* The 17-row paged fixture produced 3 pages with 17 details once; group A's footer appeared on
  page 2, B's header on page 2, its continuation page 3 did not repeat the header, report total
  on page 3. The 331,603-row report exported 11,848 pages with exact record count, 64 group
  headers/footers and total `83728901.1800`. No Designer-specific ordering divergence was
  reproduced; the Designer shares the report formatter and shows design placeholders.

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
`sortDescriptorIndexGroupsForSortDescriptors:` (`DEBT-012`), 36% of the file duplicated.
`rowid=?` uses INTEGER PRIMARY KEY (warm p50 5.5 µs, p95 6.5 µs); region equality uses `i1`
(p50 8.1 ms for ~5k rows); region+id ordering adds a temp B-tree (p50 2.13 s); unindexed day
ordering is 10.7–133.1 ms at several offsets. Timings: cold refresh 2.54 s / 37.6 MB RSS, warm
2.61 s / 43.5 MB; result CSV 3.94 s; export CSV 4.64 s; json-report 118.03 s / 165.5 MB RSS /
343 MB output (verified then removed); composed parent refresh 3.56 s / 74.7 MB, three 20.43 MB
row files, exact totals, no root indexes until sort.

Scratch 100k-row encodings: fixed-6 UTC instant text exact/ordered/equal (range p50 4.6 µs,
7.24 MB table+index) versus trimmed-fraction (misorders `…00Z` vs `…00.000001Z`) and
offset-bearing text (same-instant equality fails); epoch int64 microseconds compact (3.39 MB,
range 3.7 µs); REAL epoch round-trips the sampled 2024 microseconds but is not exact/zone
aware. Decimal: `TEXT COLLATE MAD_DECIMAL` exact/ordered (5.41 MB, range 8.8 µs, collation
build 485 ms Python vs 57 ms BINARY); BINARY exact but misordered; REAL exact 4/100,000; scaled
int only fixed small scale; raw DDMMYYYY misordered versus normalized YYYYMMDD/canonical ISO.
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
