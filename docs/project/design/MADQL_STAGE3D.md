# MADQL Stage 3D — direct joins, compound queries, expressions and language version 2

Status: implemented on `feat/madql-stage3d` from merged base `8546a3f3d041b30067b7b552b6041f26596a8ee3`
(PR #115). This record is a working design and evidence map, not private
material. Tested evidence lives outside Git under
`/Users/michael/Projects/Reports-Evidence/madql-stage3d/`.

## 1. Capability inventory (3D.1)

| Feature | Parse | Bind / check | Plan | Execute | Save / reopen / emit / apply | App behavior | Linked tests |
|---|---|---|---|---|---|---|---|
| Ordinary `SELECT` joining named tables from different sources (direct form, acceptance A1) | Yes; relation grammar unchanged | Yes; each table binds to its source before planning; hidden keys stay private | Synthetic source scans per physical table + local join/order; public outputs separated from `internalColumns` | Yes; local materialized join with SQL NULL and duplicate preservation; no N+1 source loop | Yes; readable direct canonical text; language version 1 (no new capability); compatible alias/predicate apply | Existing Designer/Viewer refresh and export paths consume the stored MADQL definition and public fields | Shared `MADQLTests` Stage 3D block (A direct/nested/WITH parity, fan-out, ON/WHERE); `MADQLDocumentPersistenceTests` direct document; `CLI/Tests/run-madql-stage3d-tests.py`; live evidence `live/live-acceptance-report.json` |
| Explicit nested and `WITH` forms (A2, A3) | Yes; preserved forms | Yes; shared WITH nodes execute once per refresh | Local source leaves + composition with existing dedup rules | Yes; identical seven-column rows/types to direct form | Yes; explicit nesting and WITH intent emitted canonically | Yes | Same tests; `run-modern-payroll-tests.py` ledger and report families |
| `UNION ALL`, `UNION` / `UNION DISTINCT` | Yes (contextual `UNION`, `ALL`) | Equal arity, positional common type, first-arm output names; final ORDER restricted to visible outputs | `set-operation` stage over materialized operand tables | Yes; SQLite compound over converted typed columns; NULL membership equality; decimals by value; text exact code points; final local order; duplicate bags preserved | Yes; language version 2, `madql-extended`, `RptqMADQLQueryExtension`; canonical precedence/parentheses; compound and nested/derived/WITH round trips | Stored definition refreshes/renders through existing document paths | Shared `MADQLTests` set section; persistence tests compound; CLI test B section; live B acceptance |
| `INTERSECT`, `EXCEPT` (distinct) | Yes (contextual words) | Same rules; INTERSECT binds tighter, left-associative; parentheses override | `set-operation` | Yes; same typed materialization and NULL semantics | Yes; language version 2 | Yes | Same as UNION plus precedence tests |
| `INTERSECT ALL`, `EXCEPT ALL` | Parsed only to refuse | `E_UNSUPPORTED · unsupported_set_variant`; no multiplicity rule enabled | Refused | Refused | Not persisted | Readable diagnostics | Shared CLI/normalized test? Unit grammar refusal in shared `MADQLTests` parser block |
| `%` remainder | Yes; `Percent` token | Integer-only; truncation toward zero; signed remainder; zero divisor refused; min-int/-1 yields 0 | Local-forced evaluation | `mad_int_rem` exact integer UDF | Yes; language version 2 expression extension | Yes | Shared `MADQLTests`; CLI expression matrix |
| Exact scalar functions `ABS`, `CEILING`, `FLOOR`, `ROUND`, `UPPER`, `LOWER`, `TRIM`, `LENGTH`, `SUBSTRING`, `NULLIF` | Yes; contextual bare-word recognition before `(`; closed arity table | Central typed rules; exact integer/decimal arithmetic; ASCII-only case folding; U+0020 trim; Unicode scalar length/positions; NULLIF exact equality | Local-forced evaluation | Exact SQLite UDFs registered on the private workspace; half-away-from-zero rounding; typed diagnostics | Yes; language version 2 expression extension rows | Yes | Shared `MADQLTests` expression/failure matrix; CLI expression/text tests |
| `CAST` | Yes; target `type` with optional DECIMAL precision/scale | Published conversion matrix; NULL stays typed; exact numeric narrowing checked | Local-forced | `mad_cast_value`; strict decimal parser/formatter; temporal validation/canonicalization | Yes; language version 2 expression extension | Yes | Shared tests; CLI diagnostics |
| Aggregates (`COUNT`, `SUM`, `AVG`, `MIN`, `MAX`, DISTINCT, HAVING) | Existing grammar preserved | Existing rules; fan-out risk warning; grouping at intended grain | Local aggregate stages | Existing exact decimal path; empty/all-NULL behavior retained | Yes; language version 1 unless new expressions/sets are present | Report group bands separate from SQL GROUP BY | Shared tests C1/C2; CLI test; modern payroll suite |
| Formula elements | Stored text only | Token rewrite during apply; no evaluator | n/a | Not evaluated by app | Preserved; token references updated on compatible rename; refusal with element ID | Emit-only plain label (pre-existing) | `run-madql-apply-formula-tests.py`; formula boundary in §5 below |
| Live-provider document refresh | n/a | n/a | n/a | Yes via saved source descriptors | Transport policy is invocation-scoped; a `--transport` override is session-only and never publishes (verified live A) | Portable document carries no credentials or trust downgrade | Live evidence A session refresh; persistence/SQLite document publish tests |

Baseline failures (before 3D): compound syntax rejected at parse; scalar
functions/CAST/remainder rejected; direct cross-source joins already executed
but lacked the full A acceptance/live/persistence coverage; document language
version accepted only `1`; live MADQL document save failed for SQL Server
unqualified `InvoiceHeader` because the captured catalog names `dbo.InvoiceHeader`
and snapshot catalog used only `lastObject`; credential templates did not expose
MADQL source symbols or transport-policy binding; PostgreSQL/MySQL synthetic
setup in tests must quote CamelCase identifiers.

## 2. Implementation contracts

### 2.1 Contextual words and compatibility

The new words `UNION`, `ALL`, `EXCEPT`, `INTERSECT`, `CAST`, `ABS`, `CEILING`,
`FLOOR`, `ROUND`, `NULLIF`, `UPPER`, `LOWER`, `TRIM`, `LENGTH`, and `SUBSTRING`
are deliberately **not** added to the reserved keyword table (`DISTINCT` was
already reserved). They
are recognized contextually (set operator positions, `CAST`, or bare word
followed by `(`); an unquoted shorthand alias named `union`/`except`/`intersect`
is still accepted when no operand follows it (for example `FROM t union`),
while canonical documents always emit explicit `AS`. Previously valid
persisted identifiers with those spellings continue to parse, bind, emit and
apply unchanged. `MADQL 1;` remains confined
to the legacy editing profile.

### 2.2 Compound query binding and execution

- `MADQLSelectQuery` carries `isSetQuery`, `setOperation` (`UnionAll`,
  `UnionDistinct`, `Intersect`, `Except`), `setLeft`/`setRight`; wrappers preserve
  inner `WITH`/`ORDER`/`REPORT` ownership. Canonical emission uses precedence
  (INTERSECT tighter than UNION/EXCEPT; left-associative; minimal parentheses;
  right operand parenthesized when its precedence is not lower) and normalizes
  `UNION DISTINCT`/`INTERSECT DISTINCT` to `UNION`/`INTERSECT`.
- The binder creates `MADQLBoundNodeKindSetOperation` with operand nodes and
  validates column counts and positional common types before opening any source
  connection. Integer + decimal reconciles to exact decimal at maximum scale;
  NULL literals adopt a known compatible type; incompatible kinds, all-NULL
  untyped columns and temporal offset-aware mixes are diagnosed (`E_TYPE`).
  Output names/types/nullability come from the first operand; final `ORDER BY`
  and `REPORT GROUP BY` resolve only visible compound outputs.
- The executor materializes each operand into the private SQLite workspace,
  converting every column to the common type with checked exact conversions,
  then runs SQLite `UNION ALL` / `UNION` / `INTERSECT` / `EXCEPT` over typed
  converted expressions (decimal columns carry the exact `mad_decimal`
  collation; text is exact Unicode code points) inside one outer streaming
  select with the final local ORDER BY. Row/byte/time budgets, cancellation,
  workspace cleanup and trace apply across the new node; a failing final arm
  fails the whole query and publishes nothing.
- Without `ORDER BY` no row order is promised. Duplicates within/across arms
  are preserved by `UNION ALL`; set membership treats NULL as equal at each
  position, compares decimals by value and text without trimming/normalization/
  case folding.

### 2.3 Scalar expressions and CAST

Evaluation is forced local through typed expressions; exact decimal arithmetic
uses the existing exact decimal UDF library extended with scalar functions.
Documented rules: ASCII-only `UPPER`/`LOWER` (other scalars unchanged); `TRIM`
U+0020 only; `LENGTH`/`SUBSTRING` count Unicode scalar values, one-based start,
optional length through end, zero length empty, invalid start/negative length
`E_TYPE`; `ROUND` preserves operand scale and rounds half away from zero
(optional integer digit count); `ABS`/`FLOOR`/`CEILING` exact; `NULLIF` returns
typed NULL on exact equality (numeric by value); `%` integer-only with truncation
toward zero and checked divisor, `(-9223372036854775808) % -1` = 0; `CASE` and
`COALESCE` evaluate only selected/needed branches. `CAST` rejects partial parses,
lossy narrowing, overflow, non-boolean-to-BOOLEAN and invalid temporal text with
`E_UNREPRESENTABLE` (`numeric_loss` or `invalid_conversion`); argument errors
map to `E_TYPE` (`invalid_argument`). Diagnostics retain structured reason and
phase without leaking values or credentials. Fixed GNUstep zero formatting in
`MADQLDecimalFormatNumber` so exact zero results are representable at every
declared scale (found by Linux C1 acceptance).

### 2.4 Documents: language version 2 and `madql-extended`

Revision 5 remains the only store revision. Its schema now also creates
`RptqMADQLQueryExtension(nodeID, programID, setOperation, leftNodeID,
rightNodeID)` and `RptqMADQLExpressionExtension(expressionID, programID,
scalarFunction, castTypeKind, castPrecision, castScale)`. The writer selects:

| Program content | `RptqMADQLProgram.languageVersion` | Container requirements |
|---|---|---|
| Only language-version-1 constructs (including direct/nested/WITH joins, aggregates, parameters) | `1` | `madql-definition` (+ `query-composition` when composed) |
| Any compound query, scalar function, `CAST`, or remainder | `2` | `madql-definition`, `query-composition`, `madql-extended` |

Readers accept `1` or `2`; language version 2 requires the extension tables and
any `madql-extended` capability check occurs in the reader *before* extraction or
write. The writer creates the two extension tables on every revision-5 write
(empty for language version 1; the old Stage 3C reader tolerates these empty
tables and opens baseline version-1 archives), rows are written only for
version 2, and the tables are *required* only for version-2 definitions so
baseline definitions keep their canonical text/digest expectations. A version-1
store that contains extension rows is refused (`unexpected_extension_row`).
Compound/wrapper logical nodes keep `kind = 0` with scope-parent links to the
compound node; arm nodes reference the compound node as scope parent. Structural
authoring keys extend by `/s0`/`/s1`; compound output signatures are wrapped
with their node key (`<nodeKey>|set(<inner>)`) so nested/root compounds cannot
collide across nodes while preserving field identity across compatible edits.
Localized `MADDocumentCapabilityMADQLExtended` (`madql-extended`) is accepted
and emitted by `MADArchiveManager`, `MADEngineSupportsCapability`, `MADStore`,
`MADHeadlessDocument`, `MADocument` and `mad capabilities`.

Live compatibility was checked with the real Stage 3C runtime image
(`mad-cli:latest-stage3c-3d897`): language-version-2 compound documents are
refused at the capability check (`E_INPUT`, format error code 4) with bytes
unchanged, while a baseline language-version-1 direct document still validates.
A version-2 store tampered to claim `languageVersion = 1` or missing an
extension table is refused by validation/read (`missing_extension_table`).
`mad refresh` on a network document with an explicit transport override is
session-only (`published:false`, `available:null`) and never becomes a saved
generation; publishing network documents requires the document's effective
verify-full trust policy to pass without a session override.

### 2.5 Live provider integration fixes discovered by acceptance

- Catalog capture for SQL Server/PostgreSQL qualifies non-default tables
  (`dbo.InvoiceHeader`, `schema.table`). `MADQLBinder` now also matches an
  unqualified single-component table reference against the default-schema
  prefix for `sqlserver`/`tds` (`dbo.`) and `postgres` (`public.`), preserving
  quoted and schema-qualified matching. This makes `sales.InvoiceHeader` bind in
  `madql save`/live validation exactly as it executes in `mad run`.
- `MADCLISnapshotCatalog` joins stored table name components with `.` instead
  of dropping to `lastObject`, so schema-qualified snapshots bind correctly.
- Shared `MADCLIQueryIdentifiersForMADQLSources` computes the deterministic
  query-identifier → source-name map (existing query row in the source database
  or stable synthetic id; credential binding lookup inverts it to source-name →
  identifier). Both document refresh credential resolution and `credentials
template DOC` use it; `credentials template`
  accepts explicit `--transport`, `--server-name`, `--trust` and `--ca` like
  `credentials add` so a service-map binding can match a chosen runtime policy.
- Flat source-local ordering is lowered from one shared ordering decision used by
  planning, validation and SQL generation. SQLite and PostgreSQL use their native
  `NULLS FIRST`/`NULLS LAST` clause (SQLite keeps its binary collation wrapper).
  MySQL and SQL Server use the native direction only when the requested NULL placement
  matches the driver's implicit NULL-lowest order; other placements add a deterministic
  null-rank `CASE WHEN (<expr>) IS NULL THEN 1 ELSE 0 END ASC` (or the inverse for
  `NULLS FIRST`) before the directed value term. Output aliases resolve to their
  bound simple source field and are dialect-quoted inside the ranked term; hidden
  sort keys are added to the source projection so they remain usable without
  appearing as public outputs. Ordering precedes `LIMIT`/`TOP`. Unsupported drivers
  or order expressions that cannot be resolved as a bound field still refuse with
  `E_UNSUPPORTED` / `null_ordering_unavailable` rather than emitting guessed SQL.
  Stage 3E.2E covers the lowering with the SQLite-dialect unit matrix (Apple, Linux,
  Windows test doubles) and live MySQL/SQL Server/PostgreSQL/SQLite controls.

## 3. Performance and reliability notes

- Direct cross-source joins use existing synthetic scans and local materialized
  composition; bounded column lists keep only selected public fields plus
  required hidden join/filter/sort/group keys. Plans surface those hidden keys
  under `internalColumns` rather than public outputs.
- Compound execution materializes each operand once into the private SQLite
  workspace and evaluates the set operation with typed columns; UNION ALL still
  uses one disk-backed pass per arm and a streaming outer select. No extra
  whole-output in-memory accumulation was added. Measured results are recorded
  in the Stage 3D evidence root (`perf/` and the final verification report).
- The existing budgets (`--max-rows`, `--max-bytes`, `--max-temp-bytes`,
  `--timeout-ms`) apply per source statement, intermediate node/workspace and
  final result as before; compound arms and the compound node are counted as
  nodes, and workspace usage is checked after set materialization. A budget
  refusal is never reported as a successful run.
- No N+1 source loop: direct joins issue one query per physical synthetic scan
  per source; plans and traces show bounded source opens/reads. The live B trace
  records one `source-open` per regional source and the plan has three source
  reads plus local set/aggregate stages.

## 4. Formula boundary (3D.6)

The repository contains no formula expression evaluator: `MADPrintPageElementTypeFormula`
and `RptqDocumentElementFormula` persist `source`, `functionScope`,
`functionType`, `inputType` and `resultType`, the Designer renders the formula
as a plain label, and MADQL document authoring parses/tokenizes formula source
only to rewrite references to renamed outputs during compatible `apply`. The
original formula model, schema and history are untouched.

- **Preserved separately:** stored formula text, captions, metadata and
  identity remain byte-identical across open, layout-only save, compatible
  apply (except simultaneous output-reference rewrites in original token form),
  emit and refresh; formula syntax/reference failures refuse publication before
  writing with the element ID and structured reason (`formula_*`, e.g.
  `removed_field_referenced` for layout/formula dependencies).
- **Parity example:** `CLI/Tests/run-madql-apply-formula-tests.py` exercises
  formula references across renames and independently checks formula
  arithmetic in Python; the Stage 3D CLI test checks the same financial
  calculation evaluated by a MADQL query (including NULL/zero cases: C1
  `ProfitCents` 900/0/-100 and NULL Expenses coalesced to exact zero). The
  arithmetic is evaluated by the typed MADQL path, not by the formula element;
  the test report labels this explicitly.
- **Candidate shared primitives for Stage 3E:** the typed local expression
  operations (exact decimal add/subtract/multiply/divide, rounding, nullable
  exact comparison, ASCII/Unicode scalar text helpers, CAST conversion matrix)
  are isolated static functions in `MADQLExecutor.m` with SQLite wrapper
  plumbing. Stage 3E can factor the pure value operations into a shared
  portable helper module rather than linking SQLite or the executor.
- **Interfaces / phases kept separate:** formula source belongs to layout
  element rows and is resolved against owning query/group scopes during apply;
  MADQL typed evaluation belongs to query execution and publication. Group
  state, previous-row values, page numbers, running totals and print-time
  context are not part of MADQL rows and remain future print-engine work.
- **Compatibility risks:** formula token spelling (bracket, brace,
  dollar-brace, backtick, double-quoted, bare/qualified), locale-dependent
  formatting, rounding mode differences and NULL display policy. Stage 3E
  must not alter stored formula text on open or silently convert report
  grouping to relational grouping.

## 5. Remaining limits and follow-up

- `INTERSECT ALL`/`EXCEPT ALL` are refused (`unsupported_set_variant`);
  multiplicity was deliberately not enabled without a complete contract/tests.
- Source-local ordering on MySQL/SQL Server now supports the validated null-rank
  lowering described in §2.5 for simple bound fields, mixed directions and
  `NULLS FIRST`/`NULLS LAST`; cross-source/compound/derived forms and SQLite/PostgreSQL
  keep their existing paths.
- Network MADQL documents carry no stored transport/trust override by security
  design; a session `--transport`/`--host`/`--credentials` override never
  publishes a generation. Local lab non-TLS verification therefore exercises
  session refresh only, while publish/pinned generation behavior is verified
  with portable SQLite documents and existing publication-integrity suites.
- Formula evaluation, visual formula authoring, recursive CTEs, window
  functions, correlated subqueries, DML, stored procedures, executable user
  functions, ODBC, scheduling, MCP and release engineering remain out of scope
  for this pass.
