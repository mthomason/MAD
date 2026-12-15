# MADQL Stage 3A — first executable SELECT language

**Status:** implemented and locally verified on branch `feat/madql-select`.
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
