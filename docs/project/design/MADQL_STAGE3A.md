# MADQL Stage 3A — first executable SELECT language

**Status:** implemented and locally verified on branch `feat/madql-select`.
**Later change:** Stage 3B (`MADQL_STAGE3B.md`) implemented typed runtime
parameter binding, streaming source execution/compact results and per-node
budgets; the Stage 3A statements below describe the state at this milestone.
**Implemented in Stage 3C (2026-12-16):** the remaining persistence gate and
public-document reconciliation are now implemented — modern candidate-2
programs persist at store revision 5 with container capability
`madql-definition`, and `madql save|emit|apply` and `check --for-save` use the
revision-5 structure; legacy `MADQL 1;` remains the temporary boundary. See
`MADQL_PERSISTENCE.md` and `MADQL_IMPLEMENTATION_MAP.md`. The historical text
below is retained as the milestone record.
**Baseline:** `master` at `acf9464bf49200eb2f12f4982f76dbd64d7a3e62` (PR #112 merged).
**Scope authority:** the external MADQL Stage 3A intake package
(`START-HERE.md` and `MADQL-Specification.md`, candidate 2; not checked in).
This record reports the built binary, tests and evidence; it is not a
design-only proposal.

## 1. Architecture decisions

1. **New frontend, structured AST, no text rewriting.** The candidate-2 grammar
   is read by a byte-oriented UTF-8 lexer and recursive-descent parser
   (`MAD/Source/MADQL/MADQLStatement.{h,m}`) into `MADQLStatement`,
   `MADQLSelectQuery`, `MADQLRelation`, `MADQLExpression`, with zero-based
   end-exclusive UTF-8 byte spans on every node. There is no regular-expression
   translation, raw SQL passthrough, table-name special case or source-specific
   shortcut.
2. **Binding is separate from parsing and I/O.** `MADQLBinder`
   (`MADQLBinding.{h,m}`) resolves each SELECT in its own lexical scope,
   validates aliases and output names, assigns deterministic structural node and
   output IDs (`q0`, `q1`, …; `<node>.o<ordinal>`), derives dependency order, and
   classifies each node as a source-local statement or a local statement over
   materialized inputs. Physical catalog fields and types are validated only
   when a catalog is supplied; offline checks remain offline and make zero
   provider connection calls.
3. **One execution engine, reused materialization components.** The standalone
   executor (`MADQLExecutor.m`) uses the existing driver abstraction
   (`MADDatabase`, `MADDataTableVirtual`, driver quoting/literal hooks) and the
   existing private SQLite workspace pattern (`mad-run-<UUID>` mode 0700,
   `rows.sqlite3` mode 0600) with exact-decimal SQLite functions and collation.
   It does not create a second reporting engine, write a document, or publish a
   report cache.
4. **Source-local joins stay source-local; composition is local.** A source-local
   SELECT (including a join over tables of one bound source) is generated once
   through the driver and materialized with its declared public outputs. A local
   SELECT reads only those materialized child/scan tables in the private SQLite
   workspace. A direct join across sources lowers each physical table input to
   an internal synthetic scan node and joins the materialized results locally.
   The parent composition never opens a live source.
5. **Existing components reused, extended or replaced.**
   - Reused unchanged: `MADQLSourceDescriptor`/provider/catalog/options,
     `MADQueryResult`/`MADQueryColumn`, `MADQLErrorDomain` and diagnostic
     transport, `MADDatabase` driver quoting/execution, `MADDataTableVirtual`,
     SQLite cache/materialization patterns, CLI bindings/auth/envelope plumbing.
   - Extended: `MADQLPlan`/`MADQLPlanStage` gained structured node/name/site/
     dependency/risk/span/column fields while preserving existing JSON keys;
     `MADQLDiagnostic` gained optional `reason`/`phase`/`severity`/`nodePath`/
     `identifier`/`relatedSpan`; `MADQLErrorMake` now attaches a diagnostic.
   - Replaced: the old `MADQLExecutor` API took the experimental `MADQLProgram`
     model; it is now the candidate-2 bound-statement executor. The legacy
     `MADQLProgram`/`MADQLCheck` model remains only as the temporary
     existing-document editing-profile frontend used by `madql save|emit|apply`
     and `check --for-save` on legacy text.
6. **Editing profile kept separate during the transition.** New candidate-2
   programs are refused by `check --for-save`, `madql save` and `madql apply`
   with `E_UNREPRESENTABLE · document_capability` before binding data, acquiring
   credentials, opening a destination or touching the source. Legacy MADQL 1
   profile defects were characterized and fixed in the directly affected paths
   (predicate emission, leaf/composing alias loss, subset reapply, join-kind
   orientation/generalization, sort direction, live save-profile bypass, Author
   help); legacy behavior and all existing authoring tests remain operational.

## 2. Grammar actually supported

The parser implements the complete candidate-2 BNF: typed parameters, WITH
definitions, SELECT/DISTINCT, nested derived relations, join kinds
(JOIN/INNER/LEFT/RIGHT/FULL with optional OUTER and parenthesized join trees),
ON expressions, WHERE/GROUP BY/HAVING, REPORT GROUP BY (validated and preserved
as presentation metadata), ORDER BY with direction and NULLS placement,
qualified paths, quoted identifiers, string/typed literals, parameters, unary
and binary arithmetic, comparisons, boolean logic, IS [NOT] NULL, [NOT] IN,
[NOT] BETWEEN, [NOT] LIKE, CASE, COALESCE and COUNT/SUM/MIN/MAX/AVG with
DISTINCT.

Execution supports the required nested reference statement, explicit/implicit
aliases, source-local joins and filters, local LEFT/INNER/RIGHT/FULL composition
and ordering, plain single-source SELECTs, quoted identifiers, typed comparisons,
direct cross-source joins through implicit synthetic scans, WITH reuse, local
exact decimal arithmetic and GROUP BY/aggregates/HAVING/DISTINCT, and `SELECT *`
expansion with catalog metadata. Execution-time parameter value binding is not
implemented: a statement containing parameters is refused with
`E_UNSUPPORTED · parameter_unavailable` before any source connection, while
structural check and plan still validate declarations and references. Temporal
comparisons do not normalize offset-aware instants; source-local ordering on
drivers other than SQLite/PostgreSQL is refused when NULL placement cannot be
guaranteed. The executor uses per-child materialized tables in one private
SQLite workspace; separate-file read-only ATTACH acceptance remains open and is
not claimed.

## 3. Diagnostics and refusals

Diagnostics use the closed `MADQLDiagnostic` codes with `E_*` codes, optional
machine `reason`, zero-based end-exclusive UTF-8 byte spans, and node/output
identifiers. Representative refusals verified by tests:

- `E_VERSION · unsupported_version` for a `MADQL 1;`/`MADQL 2;` header.
- `E_SYNTAX · expected_token` for malformed input, multiple statements, comma
  joins, chained comparisons, missing derived aliases and unclosed comments.
- `E_DUPLICATE · duplicate_output`/`duplicate_alias` for ASCII-folded output or
  alias collisions within a block.
- `E_FIELD · ambiguous_field`/`not_projected` for unqualified ambiguity and
  hidden child outputs or cross-block/outer references; `E_REFERENCE ·
  unknown_alias` for unknown input aliases.
- `E_BINDING · missing_source` for an unbound source nickname when bindings are
  supplied.
- `E_UNSUPPORTED · feature_unavailable` for `SELECT *` without catalog metadata
  and other constructs outside the implemented profile.
- `E_UNREPRESENTABLE · document_capability` for document save/apply/--for-save
  on standalone MADQL text, with exit 6, no output file and a zero trace.
- Warnings: `possible_fanout` (keys, affected fields and guidance), Cartesian
  product, independent-source snapshot warning and unused WITH definition.

## 4. Verification record

- **Independent intake oracle (outside the build).** `python3 verify.py`: BNF
  accepted 21 programs and rejected 18; embedded grammar and all five printed
  programs verified; SQLite oracle returned 18/4/2/6 rows for cases 1–4;
  review-count alternative 6 lines/720 total/zero distinct from NULL; detached
  sources invoice A detail 600, joined 2400 (oracle itself tests no MAD binary).
- **Parser/printer (native).** All 39 `syntax.json` accept/reject cases pass;
  `Michael.madql`, example 01 and the implicit-AS/JOIN abbreviation canonicalize
  byte-for-byte to example 01; examples 03 and 04 canonicalize to their supplied
  files; reparsing canonical text is byte-stable; one trailing semicolon and no
  inner semicolons.
- **Executable reference statement.** Built native binary
  `Mac/build/mad-cli/mad` run against two independent SQLite files generated by
  `make_sources.py` with `sources.json`:
  - `mad check Michael.madql --bindings sources.json --json` succeeds
    (structure only, warnings include three `possible_fanout` notes and the
    independent-source note).
  - `mad plan Michael.madql --bindings sources.json --json` produces stages
    `source-read q1 s` (`sales/sqlite3`, reads InvoiceHeader+InvoiceRows, JOIN,
    LIMIT 1000001), `source-read q2 w` (`web/sqlite3`, reads Customer+Reviews,
    LEFT JOIN), `local-join q0 root` with dependencies `q1,q2`, and `return q0`;
    `checksPending` is `physical-field, field-types`; zero source-open trace.
  - `mad run Michael.madql --bindings sources.json --json` returns 18 rows and
    7 ordered columns: `InvoiceNumber` String, `InvoiceDate` String, `Product`
    String, `Quantity` Integer, `Amount` Number/decimal-string (scale 2,
    e.g. `"100.00"`), `Email` String, `Review` String. `CustomerId` is not in
    the final projection. Counts A/B/C/D = 12/4/1/1; C has email and NULL
    review; D has NULL email and review; A joined sum is `2400.00`; source
    details child sum before the join is `600.00` (child query: 6 rows;
    web child: 5 rows). All expected.json case-1 rows match after exact decimal
    normalization.
  - `madql check|plan|run` aliases succeed with identical results; the bare/
    implicit form and explicit form produce identical canonical text and rows.
  - Canonical re-emission exactly reparses and re-runs to identical columns/rows.
- **Additional independent coverage.** `CLI/Tests/run-madql-select-tests.sh`
  (93 checks, 0 failed) covers a second synthetic fixture with different table
  names/data, 3-level nesting, alias rename, empty child, source-local vs local
  composition, flat two-source join, WITH+GROUP BY exact totals, REPORT GROUP BY
  validation/preservation, quoted dotted/keyword identifiers, fully qualified
  unaliased inputs, NULL placement, trace `alpha:1, beta:1`, offline plan/check
  trace empty, negative cases (version header, multiple statements, comma join,
  chained comparison, missing derived alias, unclosed comment, unknown alias,
  duplicate alias/output, ambiguous field, hidden key, outer reference, unknown
  child output, star without catalog, report/order order, unknown parameter,
  live unknown field), review regressions (stdin read-once, live star run,
  pre-credential validation ordering, parameter refusal, invalid temporal
  literal, decimal precision overflow, mixed CASE/COALESCE, non-boolean WHERE,
  decimal COLLATE DISTINCT, bytewise NOCASE equality/order, local JOIN E_TYPE
  propagation, failed legacy saveable:false) and save/--for-save refusal with
  zero trace/no output.
- **Native suites.** `MAD/MADTests/MADQLTests.m` 25 XCTests, 0 failures in the
  full MAD framework suite (845 tests, 0 failures, iOS Simulator; rerun green
  after review fixes); the same
  suite ported to `Linux/Tests/MADQLTests.m` and
  `Windows/Engine/Tests/MADQLTests.m`; Linux Tier-2 build + run: 17 tests, 1080
  checks, 0 failed. Existing suites on the macOS binary: CLI 232/232, authoring
  324/324, grouped rendering 89/89, sales-first-report 39/39, contract
  conformance 63 contracts. Linux headless `./Linux/build.sh --verify`:
  51 passed, 0 failed (includes Stage 1, Stage 3A MADQL select, Stage 2
  authoring/grouped/sales and serve). Full `./Linux/build.sh`: 133 test
  executables, 100% passed, 0 failed (7 environment NEEDs recorded). The
  post-review-fix reruns were also green: full Linux 133/0 and
  `./Linux/build.sh --verify` 51/0. Windows workstation worktree results are
  recorded in the PR handoff; Windows CI uses a pinned earlier engine and is
  not used as evidence for new compiler behavior.
- **Performance.** Reference `mad run` wall time ~0.01–0.02 s for the two-source
  18-row fixture after build (tiny fixture; no claim about large results).
  macOS native smoke suite `./Mac/build.sh --smoke-test`: exit 0, 30 PASS,
  including standalone `Sales.mad` first-report result agreement and AppKit
  editing/export/recovery checks (also rerun green after review fixes). Raw
  sanitized command evidence is kept outside git in the engagement evidence
  directory.

## 5. Review findings and corrections

The installed high-effort code-review pass reported 15 findings against the
integrated branch. The following were corrected and covered by the expanded
CLI select suite or existing suites:

- MySQL source-local results now use the result table's actual `columnKeys`
  for metadata and row lookup (extended names on MySQL), instead of assuming
  requested `oN` keys.
- Exact-decimal parsing enforces 38 total precision digits after expansion, so
  values such as `10^38` reject with `E_UNREPRESENTABLE · numeric_loss`.
- Boolean literals are emitted as `TRUE`/`FALSE` for PostgreSQL pushdown and
  plan SQL while remaining `1`/`0` elsewhere.
- `mad check -` reads standard input once and passes the text through both
  mode branches.
- Failed legacy `check --for-save` responses always report `saveable:false`.
- FROM/JOIN expression compilation propagates the specific `context.error`
  (e.g. `E_TYPE` for an ON condition) rather than replacing it with
  `E_INTERNAL`.
- `MADQLMakeError` updates the existing diagnostic produced by `MADQLErrorMake`
  with reason, phase, query/node and identifier fields; `MADQLErrorMake` also
  populates phase/query/node/identifier.
- Runtime local compilation rejects incompatible `CASE`/`COALESCE` branch
  types and non-boolean WHERE/ON/HAVING/logical/CASE conditions with `E_TYPE`.
- `COUNT(DISTINCT ...)` over exact-decimal expressions applies the
  `mad_decimal` collation so equivalent scales deduplicate numerically.
- SQLite source-local comparisons, IN/BETWEEN terms and ORDER BY expressions
  explicitly carry `COLLATE BINARY`, giving bytewise equality and ordering
  regardless of a column's declared collation.
- DATE/TIME/TIMESTAMP/TIMESTAMPTZ literals are format- and calendar/range-
  validated at bind time (`E_TYPE · invalid_temporal_literal`).
- Offset-aware TIMESTAMPTZ comparisons are explicitly refused with
  `E_UNSUPPORTED · temporal_offset_comparison` rather than compared as text
  (instant normalization remains a future milestone).
- Catalog-independent failures and parameter declarations are refused before
  credentials/source access; `mad run` rebinds catalog-dependent statements
  (including `SELECT *`) against the live provider after authorization.

Remaining limitation from review: bytewise collation is explicitly enforced
for SQLite source-local pushdown; for MySQL/PostgreSQL/SQL Server source-local
text comparison/ordering still depends on the source's declared collation and
requires live-driver evidence or conservative refusal in the next slice.
MySQL result-key handling is build-verified here but not live-server verified in
this environment.

## 6. Remaining milestones

> **Stage 3C status note (2026-12-16):** milestones 1, 2 and 4 below are
> implemented: typed runtime parameters were added in Stage 3B; revision-5
> document persistence, modern `madql save|emit|apply`/`check --for-save` and
> canonical candidate-2 emission were implemented in Stage 3C; and the public
> MADQL/CLI documentation and all five translations were reconciled. Milestone 3
> remains open (live cross-driver evidence, offset-aware TIMESTAMPTZ and
> large-scale/ATTACH checks). Historical text retained.

1. Execution-time typed parameter binding through CLI `--param`/`--params` and
   local/source substitution (example 03 remains a future target).
2. Persistence gate: add a versioned relational extension to the portable store
   with reader-first refusal and exact round trips; then migrate the editing
   profile from the temporary legacy MADQL 1 frontend and make save/apply emit
   candidate-2 canonical text for supported shapes.
3. Separate-file read-only ATTACH acceptance and large-scale resource/limits
   tests; cross-driver collation/padding/type equivalence evidence for live
   MySQL/PostgreSQL/SQL Server; offset-aware TIMESTAMPTZ instant comparison
   and ordering semantics.
4. Reconcile public documentation (`docs/developers/madql-spec.md` and CLI
   pages and their five translations) with the candidate-2 implementation.

## 7. Stage 3A.3 final correctness and merge preparation (2026-12-15)

- **Aggregate failures are errors end to end.** `MADDataTableFast -runSelectQuery:error:`
  now distinguishes a legitimate SQL NULL (`NSNull`), zero, and an empty group from a
  failed statement: prepare, bind, step, decimal conversion, arithmetic and
  result-conversion failures return an `NSError` in `MADDatabaseSqlite3ErrorDomain`
  (including `MADDatabaseSqlite3ErrorValueUnrepresentable`) and a nil result. The optional
  render-data-source error methods carry those failures through
  `MADPrintPageElementAggregate`, `MADReportPageBuilder`,
  `MADPrintPageRenderer`, and the PDF/PDF Cairo/HTML/HTML flow/JSON report exporters as
  `MADReportRenderErrorDomain` errors (`AggregateQueryFailed`,
  `AggregateValueUnrepresentable`, `AggregateDefinitionInvalid`; page/context/row-add
  failures use `PageBuildFailed`) with element, page, aggregate function display name,
  field key and operation context where applicable, plus the underlying error for
  query/conversion failures (definition-resolution errors carry the definition reason). A failed
  page walk returns NO with the error before any destination is replaced; staging output
  and temporary PDF files are removed while existing destinations stay byte-for-byte
  unchanged. Diagnostics contain no credentials, and the older logging wrappers remain
  for non-rendering callers. Regression coverage exercises SQL prepare/bind/step,
  unrepresentable decimals, arithmetic overflow, NULL/zero/negative/high-precision and
  rounding-tie positive controls, ordinary and composed reports, and every render
  exporter; the Linux and Windows ported suites mirror the core data-table and exporter
  checks.
- **Cancellation and timeout failures are real and observable.** The prior macOS CI
  failure of `testExecutorBlockingLocalQueryCancellationAndTimeout` (elapsed 14.758 s)
  matched the full uninterrupted local triple-join work (local disabled-interrupt control
  ~16 s; prompt interrupt ~0.055 s). The old test signalled its gate before `super
  executeSQL:` entered SQLite, so it did not prove a source SQLite step was in flight,
  and its 50 ms timeout could expire during setup. `MADQLSQLiteInterruptMonitor` and
  `MADDatabaseSqlite3InterruptMonitor` now handshake that the polling thread has started
  before the query begins and propagate startup failure as an error instead of silently
  running without cancellation; the executor's deadline is set before the monitor thread
  starts and remains read-only while the query runs; and source result materialization
  checks cancellation at each `sqlite3_step` row boundary so a pre-step SQLite interrupt
  clear cannot swallow the request. The rewritten tests cancel during a genuine source
  SQLite custom-function probe inside a triple-join view; local cancellation and timeout
  use the pre-step hook against a blocking local query; cleanup and an immediate
  uncancelled retry are verified; and a test-only suppressed-interrupt positive control
  must run long while normal local timeout interruption returns promptly. The source probe
  test is also a positive control: an ineffective source interrupt would run the full
  blocking join past the elapsed bound. The test-only hooks are internal methods, not
  environment-variable injection. Linux and Windows suites carry the same deterministic
  probe and checks.
- **Publication reads stay on one generation.** Consumers that read a root result,
  child result, generation or telemetry were audited: export sources, JSON report rows and
  pages, node-scoped exports, Viewer selection/details and publish receipts capture one
  published generation’s `MADDataResult` (the result’s rows and identity are fixed;
  telemetry and the table object remain shared/mutable); table fallbacks use
  `result.dataTable` whenever a result object exists, and the render data source and
  formatter never borrow the live document table for a malformed result or an explicitly
  nil pin. An export source for a legacy/synthetic document with no result object captures
  the fallback table and row count once at source creation, and JSON report publishes that
  same snapshot to the render data source, so row and page reads cannot drift apart
  during a concurrent refresh. A stale implicit render pin is also cleared on cache
  reset/rebind/Save As and when a root render has no current result, so a previous
  generation cannot survive a document identity change. A deterministic regression found
  that root render preparation sorted a stale implicit pin and could publish a new
  generation inside `-format` after sorting the old one; the page builder now pins the
  captured root snapshot before sorting, keeps it through the format, respects explicit
  node pins in node-scoped renders, and demotes its pin to an implicit pin for page reads
  so the next format re-pins. Multiple independent getters remain individually
  synchronized rather than an atomic multi-property snapshot API.
- **Viewer failure presentation.** Failed refresh/render status keeps a compact localized
  primary line (`Refresh failed.`, `Showing previous result — refresh failed · Refreshed …`
  or `Could not render the report.`). The full error detail stays in the status tooltip and
  accessibility help; refresh-failure detail is also in `lastRefreshError` and in the
  failure alert when alerts are presented, while render-failure detail is carried only in
  the status detail/tooltip and accessibility help (cancellation states carry no error
  detail). Fresh success and grouped formatting are unchanged.
- **Independent review corrections.** The high-effort toolkit review and independent
  subagent review findings were resolved at their causes: the `addRowWithDataForFieldKeys:error:`
  ARC autorelease-pool out-parameter lifetime; bulk-insert prepare failure state and NULL
  statement use; SQLite bind failure propagation; row-read missing-connection guards;
  FIRST/LAST missing-table and missing-row failures; dynamic and group-key label row-read
  errors through `renderError`; Windows `@finally` cleanup in the export lock and
  node-scope paths (replaced with catch/rethrow plus normal cleanup); stale implicit pin
  cleanup; export-source fallback snapshot; optional `unpinRenderResult` selector guards;
  and main-thread Activity provider status update. The source-cancellation probe fixture
  is bounded at 300 rows while keeping the in-step probe deterministic.
- **Performance and financial regression checks.** On the final candidate, 1M composed and
  ordinary retrieval/streaming workloads stayed at the prior bounded levels: composed
  result slices 31.2–31.3 MiB, full CSV 31.9–32.0 MiB, cached CSV export 31.4–31.6 MiB,
  cached JSON export 31.7–32.0 MiB (cold refresh 80.0 MiB); ordinary result slices
  29.3–29.5 MiB, full CSV 30.6–30.8 MiB, cached CSV export 30.4–30.5 MiB, cached JSON
  export 30.5–30.6 MiB (cold refresh 35.0 MiB). All 12 cold/warm data and export outputs
  matched the `a632b0d4d` baseline CLI byte-for-byte. The live payroll lab passed the
  large run (237 checks; 500,000 rows; 149,998,513,733 cents; CSV 43,781,252 bytes
  SHA-256 `16bc924ae6aa26453fe00f626ba1e5721f9d7d44437319d1266b18060c4d0ac4`; document
  wall 24.284 s / 146,046,976 B peak; node stream 23.105 s / 131,186,688 B peak; large
  overlap PASS; standalone MADQL product-default remains explicitly BLOCKED with its
  diagnostic explicit-budget path at 644–721 MiB observed across the two flagship cases
  and prior runs, 675–744 MiB) and the restored small fixture (974 checks A–L; 1,000
  postings; 299,450,090 cents), plus CLI/serve surfaces (39 checks) and native AppCheck.
  The small scale and the four existing database containers were restored and verified.
- **Known pre-existing limitation recorded for follow-up.** `MADDatabaseDataBinding`
  still canonicalizes malformed or out-of-range Decimal tokens to SQL NULL, as its
  existing pinning test documents; that binding policy is upstream of the Stage 3A.3
  aggregate error propagation and is retained as a Stage 3B financial-binding follow-up
  rather than silently changing cross-driver materialization in this PR.
- **Deferred to later work (not part of PR #113):** standalone large MADQL query memory
  optimization — prior large nested/WITH standalone queries needed operator-raised
  budgets and about 675–710 MiB peak RSS, recorded as a significant Stage 3B engineering
  concern, with no product-default ceiling changed here; standalone MADQL resource-budget
  policy; typed runtime parameter completion; `UNION`/`UNION ALL`; multi-origin join-tree
  expansion; new MADQL document persistence; lossless graph/document round-trip
  architecture; broad Designer composition authoring improvements; WPF Refresh
  Details/status parity; CLI/serve cancellation protocol expansion; SQL Server
  MONEY/SMALLMONEY precision migration; SQLite legacy NUMERIC mapping policy; and physical
  iOS historical performance comparison. Existing explicit refusals and supported
  behaviors remain unchanged.

> **Stage 3D status note (2026-12-16):** direct cross-source joins, compound
> queries, scalar functions/CAST/remainder and revision-5 language version 2
> persistence are implemented and documented in `MADQL_STAGE3D.md` and
> `madql-spec.md` §0.1.1. The conservative source-local ordering refusal for
> non-SQLite/PostgreSQL single-source queries remains; cross-source/compound
> queries order locally. Deferred items listed below remain historical status
> for their stage except those superseded by `MADQL_STAGE3B.md`,
> `MADQL_STAGE3B1.md`, `MADQL_STAGE3C` records and `MADQL_STAGE3D.md`.
