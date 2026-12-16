# MADQL Stage 3B — implementation record (working tree)

**Branch:** `feat/madql-stage3b`, started from merged master `48fee6cc0`
(PR #113 merge commit; PR head `f04f1e278`). **Status:** implemented and verified
on this branch before merge; source verification commit `96454b81d` (final
docs/evidence commits change no source); not part of release 0.8.0. Internal
record; excluded from the published site.

This record summarizes the Stage 3B changes implemented in the working tree.
Evidence, raw measurements, logs and review archives live outside the repository
in the Stage 3B evidence directory outside the repository.

> **Implemented in Stage 3C (2026-12-16):** candidate-2 persistence is no
> longer refused. Revision-5 store tables, container capability
> `madql-definition`, modern `madql save|emit|apply`/`check --for-save`,
> document `refresh`/`export` typed parameters and strict receipt parameter
> identity are implemented as recorded in `MADQL_PERSISTENCE.md` §7–9 and
> `MADQL_IMPLEMENTATION_MAP.md`. The candidate-2 refusal statements below are
> historical Stage 3B behavior; the legacy `MADQL 1;` boundary remains for
> legacy documents/programs. The Windows WPF wording sentence in §8 is
> corrected below as historical scope.

> **Stage 3B.1 provenance correction.** The "final clean `96454b81d`" claims in
> this record describe a retrospective attribution of measurements that were
> not actually taken on a clean checkout. The recorded binary (SHA-256
> `607e1584…`, built `2026-12-16T00:45:32Z`) embedded parent commit
> `4a1df00e8` with `sourceDirty = true`, 33 seconds before `96454b81d` was
> committed; the benchmark ran later while the repository was clean, and the
> old tooling recorded the mismatch without rejecting it. Exact byte-equivalence
> of the pre-commit tree to `96454b81d` is inferred, not cryptographically
> proven. The historical JSON evidence is preserved unchanged; the discrepancy
> and correction record are in the Stage 3B.1 `bench-provenance` evidence.
> Strict build provenance was added in Stage 3B.1, and superseding clean-build
> measurements are recorded in the Stage 3B.1 evidence and design record. Read
> the old 500k MADQL/report benchmark figures below as dirty-build measurements
> with that caveat. This correction does not change the functional verification
> results, which were recorded by source revision separately.

## 1. Standalone MADQL memory and lazy result delivery

### Root cause (standalone path, before Stage 3B)

The standalone executor retained each source result several times before a
query completed:

- Each driver returned a `MADDataTableVirtual`: every row was an `NSDictionary`
  in its sort index and every value was also retained in per-column
  `MADDataColumn` arrays.
- `normalizedSourceRowsForTable` built a second full `NSArray` of `NSArray`
  graph for the local workspace; `insertRows` then inserted the rows after the
  complete source result was already resident.
- The executor kept the root rows (`_rootRows`) and `buildRootResultForNode` /
  paging allocated yet another row-array copy (and `MADQueryResult.rows`
  materialized all rows for callers and CLI writers).
- CLI `MADCLIPageRows` copied every row and the CSV/JSON/NDJSON writers built the
  whole output object before writing.

On the 500,000-row payroll standalone workload the old implementation peaked at
803.5 MiB for nested `SELECT` and 844 MiB for `WITH` and was blocked by the old
cumulative default row ceiling even though no single query exceeded the intended
bound.

### Implemented architecture

- **Streaming source sink.** `MADQLSourceSink` implements the existing
  `MADDataTableWriting` row port. Drivers stream rows directly into the private
  SQLite workspace table (prepared `INSERT`, `sqlite3_bind_*` per column) or,
  for a root source, into the compact root store. A source whose metadata cannot
  resolve every output kind falls back to the previous in-memory virtual table.
  No source-result vtable/object graph is retained for the normal path.
- **Streaming local SELECT.** A local node with known output kinds
  (`executeLocalNodeStreaming:sql:columns:bindings:error:`) steps SQLite and
  writes rows directly to the workspace table or compact root store. Unknown or
  NULL output kinds keep the legacy `runLocalSQL` path, which converts in
  batches under `@autoreleasepool`. Local SQL placeholders carry resolved typed
  parameter values through `sqlite3_bind_*`.
- **Compact chunked result storage.** `MADQLCompactColumn` / `MADQLCompactRowStore`
  hold the root result without one object per cell: chunked int64 storage for
  INTEGER/BOOLEAN, chunked UTF-8/BLOB byte storage with chunked uint64 offsets,
  and a null bitmap. `MADQueryResult` now supports a row source and lazy
  `rowAtIndex:`; `.rows` remains as a materializing compatibility accessor.
  Projection/paging uses lazy row sources (`MADQLProjectedRowSource`,
  `MADCLIResultPageSource`).
- **Streaming CLI output.** CSV, NDJSON and non-envelope JSON stream from
  `rowAtIndex:` via the existing `MADCLIRowWriter` lazy helpers. `--json` command
  envelopes stream through `MADCLIOutcome.JSONStreamWriter` and a spooled,
  atomic stdout writer, so a row read failure does not mix partial JSON with an
  error envelope. File outputs are written to a sibling staging file and
  replaced atomically; a failed write leaves the previous destination untouched.
  Table/text display keeps its bounded page behavior.
- **No second reporting engine.** The workspace remains the existing private
  SQLite database with the existing exact decimal functions/collation, monotonic
  deadline and interrupt monitor. Reporting, document, cache and driver paths
  continue to use the shared engine.

### Measured result (payroll standalone, 500,000 postings)

| Workload | Before peak RSS | Stage 3B peak RSS | Output |
|---|---:|---:|---|
| `ledger-nested` (`SELECT`) | 803.5 MiB | 131.5 MiB default / 131.1 MiB explicit (final clean `96454b81d`; earlier clean `481652f43` 121.1/130.6 MiB) | identical CSV bytes |
| `ledger-with` (`WITH`) | 844.0 MiB | 131.6 MiB default / 131.1 MiB explicit (final clean `96454b81d`; earlier 130.5 MiB) | identical CSV bytes |
| `directory-large` defaults | 357.4 MiB | 74.1 MiB | identical CSV bytes |
| `postings-only` explicit limits | 482.1 MiB | 68.9 MiB | identical CSV bytes |
| default budgets on nested | failed `E_LIMIT` after 2.96 s | passes with same row budget semantics | — |

Small-workload output hashes match the pre-change implementation. Exact final
numbers and binary/revision identities are in the evidence `SUMMARY.md`.

## 2. Resource budgets and execution safety

`MADQLExecutionOptions` / CLI option semantics are now explicit per-resource
policy (documented in `MADQLSource.h`, CLI help and `Messages.json` in all six
languages):

- `maximumRows` (`--max-rows`, default 1,000,000): maximum rows for each source
  query, each intermediate node and the final result — not a cumulative sum
  across independent leaves.
- `maximumBytes` (`--max-bytes`, default 128 MiB): maximum normalized value
  bytes for each node/result.
- `maximumTemporaryBytes` (`--max-temp-bytes`, default 512 MiB): maximum
  private SQLite workspace database size, checked against actual
  `PRAGMA page_count * page_size` (including growth before commit) with
  test-only peak tracking.
- `timeout` (`--timeout-ms`, default 60 s): monotonic elapsed deadline; a
  timeout or cooperative cancellation still returns the documented cancellation
  error and leaves the workspace/source sessions closed and destinations
  unchanged.

Boundaries are exact: at-limit succeeds, one over fails deterministically with
`E_LIMIT` / `reason: budget_exceeded` (row, byte, workspace and composed cases),
before publishing to the destination. Stage 3A cancellation/timeout coverage is
retained.

## 3. Typed MADQL runtime parameters

Standalone MADQL programs (`run`, `check`, `plan`) may declare
`PARAMETER name TYPE [NULL];` for `INTEGER`, `DECIMAL(p, s)`, `TEXT`,
`BOOLEAN`, `DATE`, `TIME`, `TIMESTAMP` and `TIMESTAMPTZ` and reference `:name`.

- Values come only from explicit caller bindings: repeatable
  `--param NAME=JSON` and `--params FILE` (strict JSON object, duplicate keys at
  any depth rejected). `--param` requires `NAME=JSON`. Values are never read
  from environment variables, document files or credential stores. The CLI
  strict JSON parser builds exact number tokens itself rather than relying on
  `NSJSONSerialization` (GNUstep otherwise parses every number through
  `double`): integer tokens become exact `long long` values, booleans become
  booleans, fractional tokens stay doubles for type checking, and integer
  tokens beyond `int64` are preserved as exact decimals so binding reports
  `E_UNREPRESENTABLE · integer_overflow` instead of rounding.
- Validation runs before any source connection, credential lookup or local
  workspace open, using the exported
  `MADQLValidateParameterValues(statement, values, requireAll, &error)`. It
  reports missing, unknown, duplicate (case-folded), type mismatch, nullability,
  malformed/empty/out-of-scale/precision decimal and invalid temporal values
  with `E_BINDING` / `E_TYPE` / `E_UNREPRESENTABLE` and stable reasons
  (`missing_parameter`, `unknown_parameter`, `duplicate_parameter`,
  `invalid_parameter_binding`, `type_mismatch`, `null_not_allowed`,
  `invalid_decimal`, `decimal_scale`, `decimal_precision`, `numeric_loss`,
  `integer_overflow`, `invalid_temporal_value`). Diagnostics never include the
  supplied value.
- JSON shapes: lossless integer JSON number (booleans/floats rejected),
  decimal invariant JSON string canonicalized to the declared precision/scale
  without rounding (negative zero normalized; extra non-zero digits and integer
  overflow rejected), text JSON string without NUL, boolean JSON boolean,
  temporal JSON strings validated as calendar dates/times/timestamps
  (`TIMESTAMPTZ` requires `Z` or numeric offset), explicit `NULL` only when
  declared `NULL`.
- Binding: local SQLite SELECTs bind values with `sqlite3_bind_*` placeholders.
  Source pushdown now uses the shared optional typed bound-parameter interface
  (`MADDatabaseParameter`, `executeSQL:withParameters:...`) when the driver
  supports it and `canExecuteSQLWithBoundParameters:parameters:` allows the
  request; the driver supplies placeholders (`?`, PostgreSQL `$N`, SQL Server
  `@pN`) and receives exact typed values without literal interpolation. When a
  driver has no native path or declines a request (for example PostgreSQL
  TIMESTAMPTZ offset preservation or SQL Server RPC length/empty-text limits),
  MADQL falls back explicitly to the existing driver-verified literal path
  (`newSafeLiteral:onConnection:`, integers from parsed int64, booleans as
  `TRUE/FALSE` on PostgreSQL and `1/0` elsewhere, NULL as `NULL`), never as
  identifiers, operators or SQL fragments. Plans and native traces show
  placeholders without values; diagnostics and literal-fallback execution-trace
  SQL redact parameter values, and a source driver error that echoes SQL is
  passed through recursive value redaction before it reaches `E_SOURCE`. TEXT
  parameters with NUL or non-UTF-8 content are rejected before binding. See
  `MAD_TYPED_PARAMETERS.md` for the shared interface, per-driver mapping,
  encodings/temporal rules and fallback limits.
- Scope: source-local joins, local joins/filters/expressions, aggregates,
  `WITH`, nested queries and repeated references; parameters are values only and
  cannot name sources, tables, columns, aliases or operators.
- Document/editing-profile commands still reject `--param`/`--params` with
  `E_UNSUPPORTED` and refuse parameter declarations when saving or emitting,
  because the document store cannot represent them losslessly (see
  `MADQL_PERSISTENCE.md`).

## 4. Financial correctness and decimal binding

`MADDatabaseDataBinding` now has an explicit error domain
(`com.everydayapps.mad.databasebinding`) and codes for invalid decimal, empty
decimal, out-of-range decimal and unrepresentable decimal, plus value-free
userInfo field/column/type keys and a nullable `error` state. A malformed,
empty or out-of-range typed Decimal is a recoverable failure, never silently
`[NSNull null]`:

- Genuine `nil`/`NSNull` remains SQL NULL; zero stays `"0"`; string-column empty
  text stays `@""`; a decimal-column empty string, invalid token and
  out-of-range value fail with specific errors. Non-finite tokens remain text so
  downstream refresh/aggregates reject them explicitly instead of storing NULL.
- SQLite cache materialization (`MADDataTableFast`) carries the binding error
  with column identifier and underlying error, and `MADDatabaseSqlite3`
  refuses to bind failed bindings and propagates
  `MADDatabaseSqlite3ErrorValueUnrepresentable`; bulk, non-bulk, group-key and
  select paths are covered. The SQLite aggregate diagnostics no longer include
  the offending value.
- PostgreSQL's direct decimal helper preserves malformed/out-of-range/empty
  tokens instead of returning `NSNull`; its row fetch still pre-validates.
- MySQL and SQL Server Decimal fetch paths already fail explicitly on invalid
  tokens; SQLite NUMERIC/DECIMAL declared-type mapping and SQL Server/PostgreSQL
  MONEY remain legacy Float/Number mappings, with characterization tests and a
  documented migration requirement in the evidence findings. Changing those
  mappings affects existing document schemas and caches and needs a versioned
  migration/refresh policy.
- Standalone MADQL normalization rejects non-finite or malformed numeric text
  before scaling (`E_UNREPRESENTABLE` / `numeric_loss`), closing the SQLite
  source path that bypasses `MADDatabaseDataBinding`.

## 5. MADQL document persistence and round-trip

The existing editing profile (`mad madql save|emit|apply`, `check --for-save`)
was audited against stored documents. Fixed localized silent-meaning defects:
left-literal predicate emission, leaf output alias emission, root/kind changes
accepted by `apply`, self-join save, duplicate child lineage, undeclared/duplicate/
unused source declarations, and unordered join/link traversal during apply.
Candidate-2 `SELECT`/`WITH`/`PARAMETER` programs remain refused with
`E_UNREPRESENTABLE · document_capability` before bindings/credentials/destination
writes. `MADQL_PERSISTENCE.md` records the representable subset, the gap
analysis and a proposed revision-5 lossless persistence design (reader-first,
version-gated, no manufactured equivalence and no irreversible migration).
**Superseded in Stage 3C:** modern candidate-2 programs now persist as revision
5 through `MADQLDocumentPersistence`/`MADQLDocumentAuthoring`; the legacy
editing profile still refuses its narrow out-of-profile shapes. This paragraph
records the Stage 3B boundary.

## 6. Distributable payroll sample reports

`Samples/Reports/Payroll/` contains four curated, relocatable reports and four
small SQLite sources generated by the authoritative payroll generator through
the production document writers:

- Payroll Allocation by Region
- Payroll Control Statement
- Payroll Exceptions
- Regional Budget Review

The original employee fixture derives from `datacharmer/test_db` (CC BY-SA 3.0;
attribution and changes recorded in `TestDatabase/payroll/fixtures/README.md`).
The distributable samples use deterministic synthetic employee records with the
same ids and financial totals, eliminating third-party data. Regional Budget
Review's subtitle truncation and repeated/misleading budget semantics were
fixed: the detail has no repeated budget column; the period footer shows the
single region-period budget target once (MAX, blank when missing, `$0.00` for
zero); actual and budget labels are explicit; all four reports' titles, labels,
footers and page counts (33/31/31/31) were reviewed; total remains 299,450,090
cents ($2,994,500.90). The sample README documents opening, sources,
multi-level composition, expected totals, regeneration, version and MADQL
examples without claiming lossless `.mad` ↔ MADQL conversion. `Samples/manifest.json`,
`Samples/Tools/MADSampleCheck.m` and `Samples/build.sh --payroll` integrate the
folder into discovery and checks. Relocation to a copied path with spaces and
Unicode was verified with the CLI and a native AppKit document/viewer harness.

## 7. Nested MADQL equivalence, benchmarks and historical regression study

### Nested/WITH equivalence and acceptance

The payroll lab's checked-in programs now include the six-source, four-level
shared `ledger` family (`ledger-nested.madql`/`ledger-with.madql`, 17 columns,
budget/NULL/fanout/decimal aggregates), `edge-semantics` (exact and unsafe
integers, NULLs, duplicate/missing matches, aggregates, CASE/COALESCE, aliases)
and `edge-joins` (FULL + LEFT with duplicate/NULL keys and pre-composition
filters), each in `SELECT` and `WITH` forms.  The verifier checks ordered
column metadata, rows, declarations and digests against independent oracle and
direct-SQLite references, canonical re-emission round-trips, filter-before/after
composition, alias/order keys, partial-leaf failure atomicity, and a runtime
single-read proof for shared WITH nodes.

- Small live verification: **183/183 checks pass** (SQLite base + 8 variants,
  live base/variants across the three drivers, ledger/edge nested-vs-WITH
  equality, credential isolation verified for six distinct live
  principals/sessions, and the A–L credential/timing/publication harness
  **974/974** checks).
- Large SQLite verification: **6/7 pass, 1 skip** (large live is bounded to
  small by lab policy), 500,000 rows, independent total **149,998,513,733 cents
  / $1,499,985,137.33**; nested/WITH CSV hashes equal; plan source accesses 6
  (`WITH`) vs 10 (nested).  Small total is **299,450,090 cents /
  $2,994,500.90**.
- Benchmark tool (`payroll_bench.py`) covers `run` (composed and ordinary
  reports, cold/warm refresh, paged inspection, CSV/PDF exports) and `madql`
  (standalone nested/WITH, budget plans) at 1k, 10k, 100k, 500k and 1m, with
  source/binary/build/hardware identity, peak RSS, temporary storage, hashes,
  correctness checks and `selfcheck` schema validation.  Final clean 500k
  standalone nested/WITH (`96454b81d`): default 11.446/11.134 s and
  137.9/137.95 MB (131.5/131.6 MiB) peak RSS; explicit 11.080/10.930 s and
  137.43/137.41 MB (131.1 MiB); 73,121,792 B workspace; identical CSV SHA-256
  `7b674d610650…`.  Earlier clean `481652f43` measured 121.1–130.6 MiB and
  10.90–11.31 s; both are well below the pre-change 803.5–844 MiB.  1m explicit
  budgets pass (snapshot 207/210 MB, 90.7 MB workspace); 1m product-default root
  byte budget refuses with actionable `E_LIMIT`.  Final 500k composed cold/warm
  refresh 12.337/12.490 s and 84.1/89.5 MB; ordinary cold 2.060 s; CSV export
  5.828 s / 43,781,252 B / SHA `16bc924ae6aa…`; first/last page 0.080/0.052 s.
- Defect found and fixed during acceptance: source execution errors exposed
  only the generic SQLite `Error` description; `MADQLSourceQueryError` now keeps
  the driver's failure reason (`no such column: …`) in the `E_SOURCE` message,
  with a CLI regression test.
- Known representation limits documented in the public Stage 3B note and here:
  SQLite declared `NUMERIC`/`DECIMAL` columns remain on the legacy SQLite
  numeric mapping (REAL/double), so a source-local predicate and a wrapped/local
  predicate can differ on values beyond double precision; fixing that requires
  the versioned SQLite-decimal migration recorded in the financial decisions.
  Unsafe 64-bit integers serialize as JSON strings by documented machine-value
  contract while the column's `encoding` remains `number`.

### Historical reporting-engine study

Baseline: tag `v0.7.0` (`0033ae3fe`, the last ordinary release before
composition, the new CLI platform and MADQL) versus master `48fee6cc0`, both
built as isolated Linux headless Debug CLI binaries in the same pinned
`mad-linux:phase-b` image, measured in fresh ephemeral containers with
`wait4` `ru_maxrss` and cold cache; repeated refresh/cache growth used
`mad serve`.  The full report, raw JSONL, tools, fixtures, binaries and patch
are in the Stage 3B evidence directory under `results/historical-performance/`.

Two demonstrated shared-path regressions were corrected:

1. **Full-table non-finite validation rescan on every ordinary refresh**
   (`4dcb68cb8`, `MAD/Source/MADOperationRefresh.m`).  The guard walked every
   materialized row through `objectEnumerator` (row dictionaries plus cache
   sorting) after materialization, adding +32–44% wall time on ungrouped 100k–1m
   reports and +11–18% on grouped reports and +14–26% peak RSS in the Linux
   baseline matrix (100k Single 0.63 s/46.6 MB → 0.84 s/58.7 MB; 500k Single
   2.99/62.2 → 4.14/76.1; 1m Grouped Decimals 34.61/81.2 → 40.89/94.8).
   Cancellation checks were within noise and are preserved.
   **Fix:** `MADDataTableFast -containsNonFiniteNumericValueWithDetail:incomplete:handled:`
   scans only numeric/decimal columns through one raw SQLite cursor (no row
   dictionaries or sort), keeping the existing detail wording, incomplete flag
   and enumerator fallback.  Candidate refresh recovers historical timing
   (100k Single 0.685 s; 500k Single 3.023 s; 500k Grouped 16.112 s) while
   preserving `REAL inf`/Decimal `NaN` rejection (`E_UNREPRESENTABLE`,
   `non_finite`, same detail).  Tests cover finite/non-finite rows in Apple,
   Linux and Windows `MADDataTableFastSelectTests`.
2. **Unbounded published-generation cache growth.**  Each CLI refresh left the
   previous UUID-named `.maddb`/`.mdcache`/`.telemetry.json` generation files
   behind: repeated `mad serve` at 100k grew 8→20 files and 13.5→67.7 MB over
   5 refreshes (+13.54 MB/refresh) versus a fixed 2 files/13.54 MB in v0.7.0;
   RSS stayed flat (~59→63 MB), so this was disk/lifetime retention, not a heap
   leak.  **Fix:** after a committed publication under the publication lock,
   both CLI publication paths (`MADCLIPublication.m`) and the shared engine
   publication path (`MADocument`/`MADHeadlessDocument`, via
   `MADRefreshPruneSupersededGenerationFiles` in `MADRefreshTelemetry.m`) remove
   unreferenced generation files while retaining the current and immediately
   previous publication for one-publication grace plus any pinned render/export
   result; the stable map/row are always kept.  A pinned read of a pruned
   generation fails closed with `E_GENERATION`.  CLI pruning accepts only UUID
   or legacy decimal generation tokens, skips directories and foreign files and
   fails safe on an unparsable previous receipt; engine pruning handles only
   UUID generation files and is disabled for caches with a CLI publication lock
   or receipt marker.  The fast non-finite scan also matches the enumerator's
   C-string truncation at an embedded NUL.  Tests cover bounded CLI refreshes
   (`CLI/Tests/run-cli-tests.sh`), foreign-file preservation, engine
   pruning/pin retention and CLI-owned cache guard (`MADReportExporterTests` in
   Apple/Linux/Windows), and embedded-NUL parity (`MADDataTableFastSelectTests`
   in Apple/Linux/Windows).  Cleanup is best effort and never changes a
   publication outcome.

Other measured findings: streaming CSV/JSON exports are major historical
improvements (100k CSV 156→62 MB, JSON 682→62 MB; 500k CSV 611→77 MB), while
the text export remains whole-table buffered in both revisions (~257 MB at
100k, ~1.1 GB at 500k; pre-existing limitation, not a regression); rendering
10k shows no significant time regression (json-report 8.805→8.873 s, RSS
173.6→99.8 MB; HTML/PDF +~8–9 MB constant); `result --limit/--offset` paging is
new functionality and flat (~0.043 s / ~50–52 MB at 100k); current adds a
roughly constant +8–12 MB peak RSS on refresh/inspect that is not
row-proportional and not a leak.  Live MySQL/PostgreSQL/SQL Server drivers were
source-reviewed but not timed; macOS Release/app/iOS/Windows benchmarks were not
run in the historical comparison.  Composition, MADQL, receipts, streaming
exports and pagination do not exist in v0.7.0, so they are non-comparable new
functionality.

## 8. Reporting UX and error visibility

iOS `MADReportPageView` records a render failure, draws a localized error
message instead of a blank page and exposes it via accessibility; the delegate
chain (`MADReportPageViewProtocol` → `MADDocumentPageController` →
`MADPrintingProtocol`) and viewer surface alerts/status, deduplicating repeated
refresh/render failures and avoiding a persistent warning with no document.
`MADLabelStatus` carries a sticky red error state with accessible detail.
Windows WPF status wording distinguishes report rows and rendered pages, formats
counts with `CultureInfo.CurrentCulture` `N0`, and keeps localized strings in
all six dictionaries. **Correction (Stage 3C):** the Windows viewer does not
currently display a live source-row count or a distinct live data-source count
in its status/summary strings; those counts exist in the shared refresh
telemetry (and macOS Refresh Details), not in the Windows WPF UI. The earlier
claim that Windows displayed source-row and unique-source counts was inaccurate.

## 9. Verification and evidence

See `SUMMARY.md` in the Stage 3B evidence directory (outside the repository) for
command-by-command results, platform identities, the independent review archive
and limitations.  Final source verification at commit `96454b81d` (the final
docs/evidence commit after it changes no source):

- Apple: `MAD` 891 tests/0 failures (includes new redaction, invalid-UTF-8,
  prune-guard, embedded-NUL and lazy-row coverage), `MADAPI` 125/0,
  `MADSqlite3` 147 tests (5 benchmark-default skips)/0, `MADPostgres` 38/0,
  `MADMySQL` 126/0, `MADTdsClient` 81/0; iOS `MAD Designer` 117/0; macOS
  `./Mac/build.sh --smoke-test` full pass.
- CLI: MADQL select 149/0, cli 252/0, authoring 384/0, grouped 89/0, sales 58/0,
  output pass, localization 7784 checks/0, benchmark selfcheck 21/21.
- Samples: authoritative generator rebuild/verify 47/47; `./Samples/check.sh`
  all pass; Unicode/space relocation CLI refresh/export all 4 reports 1,000 rows
  with zero path/secret leaks; AppKit check passed earlier in the workstream.
- Linux: full build 133 suites/0 failures (8 needs; one is GNUstep's inability
  to construct an unpaired surrogate for the invalid-UTF-8 test); runtime CLI
  verify 51/51 groups pass (select path PASS, MADSERVE 399/0).
- Windows: isolated-worktree native engine + .NET/WPF tests run from a fresh
  bundle at `96454b81d`; results are recorded in the evidence `SUMMARY.md`.
- Static gates: docs links 0 broken, site facts 0 leaks/mismatches, localization
  audit/sync/translations clean, source inventories and versions agree, git
  whitespace check clean.

### Independent review remediation

An independent read-only review of the branch found material issues that were
fixed in `96454b81d`: parameter-value redaction in source driver errors,
`TIMESTAMPTZ` parameter comparison refusal, checked `sqlite3_bind_*` results and
invalid UTF-8 rejection, overflow-safe page arithmetic and fail-loud lazy row
sources, fail-safe corrupt-receipt pruning with generation-token/foreign-file
and engine/CLI-ownership guards, embedded-NUL fast-scan parity, and cleanup of
an unused Windows helper.  Each fix has Apple/Linux/Windows or CLI regression
coverage; the full finding/disposition table is in
`results/review-archive.md` in the evidence directory.

Final clean 500k standalone MADQL benchmark: `results/final-bench-madql-large-96454.json`
(commit `96454b81d4a3299f2161ad6d7f3366d098a82b4d`, sourceDirty false, binary
SHA-256 `607e158473751a3b24781fb57c2e25a62c9c11379274605b8014b05d0475b67d`);
default nested 137,887,744 B / WITH 137,953,280 B; explicit nested 137,428,992 B
/ WITH 137,412,608 B; 500,000 rows, 149,998,513,733 cents, identical CSV SHA-256
`7b674d610650822c9114ae3ecc4f5bb779f3927c527e51f1a47b96d9791b734d`.

Final clean 500k report benchmark: `results/final-bench-run-large-96454.json`
(commit `96454b81d4a3299f2161ad6d7f3366d098a82b4d`, sourceDirty false, same
binary SHA-256): composed cold 12.337 s / 84,082,688 B peak RSS, warm 12.490 s /
89,538,560 B; ordinary cold 2.060 s / 37,191,680 B; CSV export 5.828 s /
33,161,216 B, 43,781,252 B SHA
`16bc924ae6aa26453fe00f626ba1e5721f9d7d44437319d1266b18060c4d0ac4`; first/last
pages 0.080/0.052 s; 500,000 rows, 149,998,513,733 cents; PDF skipped above cap;
temporary workspace cleaned.
