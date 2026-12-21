# MADQL implementation map — current master inventory

**Status:** internal implementation inventory, maintained with the code. Internal
records are excluded from the published site. The Stage 3A/3B/3B.1/3C design
records are `MADQL_STAGE3A.md`, `MADQL_STAGE3B.md`, `MADQL_STAGE3B1.md` and
`MADQL_PERSISTENCE.md`; this map describes the implemented surface on current
master.

**Baseline:** master at `729d46343` (PR #114 merged, Stage 3B) plus the Stage 3C
branch state at `96be3ab24` (revision-5 persistence, modern CLI, tests and
persistence design record).

## Scope and status

- **Standalone candidate-2 MADQL** lives in `MAD/Source/MADQL/` and backs
  `mad run`, `mad check` and `mad plan` (aliases `madql run|check|plan`). It
  parses the modern `SELECT`/`WITH`/`PARAMETER` statement model
  (`MADQLStatement.*`, `MADQLBinding.*`, `MADQLCheck.*`, `MADQLExecutor.*`,
  `MADQueryResult.*`) over caller-bound sources and executes it into a typed
  `MADQueryResult` through a private SQLite workspace. It does not write a
  document or a report cache. The historical `MADQLProgram.*` AST/parser is
  retained only for the legacy editing profile.
- **Revision-5 MADQL document persistence (Stage 3C)** lives in
  `MAD/Source/MADQL/MADQLDocumentPersistence.{h,m}`,
  `MADQLDocumentAuthoring.{h,m}` and `MADQLDocumentRefresh.{h,m}` with the
  revision-5 store extension in `MAD/Source/rptq/store/MADStore.{h,m}`. Modern
  candidate-2 text `madql save` creates a portable document whose normalized
  relational definition is authoritative and whose canonical text is
  regenerated and digest-verified; `madql emit` and `madql apply` rewrite or
  print that structure while preserving stable bridge field identities and
  layout references. `refresh` executes the stored definition through the
  MADQL executor and publishes through the document's staged result contract;
  `describe`/`query`/`validate` and the iOS/macOS document layers understand
  revision-5 documents.
- **Legacy editing profile** (`CLI/Source/Authoring/`) still backs legacy
  `MADQL 1;` `mad madql save|emit|apply` requests and legacy `check --for-save`.
  It accepts only the subset of MADQL 1 that a `.mad` query graph can preserve
  exactly, lowers or emits that subset, and refuses everything else before
  writing; modern candidate-2 programs no longer take this refusal path.
- **Separate surface, not MADQL:** the pasted-`SELECT` compiler in
  `MAD/Source/sql/` is a document query-graph importer used by the designers and
  `mad serve`. It does not parse MADQL and shares no grammar with it.
- **Release status:** `Versions.yml` records `published_release: 0.8.0`,
  `published_tag: v0.8.0`, `published_engine_revision: r5164`, and
  `next_release: 0.8.1`. Tag `v0.8.0` (commit `438ceb94e`, 2026-11-28) is the
  composition-report release and contains neither `MAD/Source/MADQL/` nor
  `CLI/Source/Authoring/`; both entered master after v0.8.0. Do not describe
  v0.8.0 as shipping standalone MADQL, revision-5 persistence or the editing
  profile.
- **Naming and compatibility:** the language is called MADQL. Modern
  candidate-2 syntax has no `MADQL 1;` compatibility commitment; existing
  revision 2–4 `.mad` documents, the portable store and the runtime/CLI/serve
  contracts remain protected (§10). The `MADQL 1;` legacy frontend remains the
  temporary editing boundary.
- **Documentation alignment:** the public `docs/developers/madql-spec.md`, CLI
  pages, format chapters and their five translations were reconciled to the
  Stage 3C implementation in the 2026-12-16 docs/localization pass; this map
  follows the code and records implementation boundaries, not a new language
  design.
- **Bound statement ownership (Stage 3E.3B.5 / BUG-069):** the engine contract
  is Parse → Bind → immutable `MADQLBoundStatement` → independent execution
  contexts → runtime-resolved metadata → result. `MADQLBoundStatement` and its
  nested node/input/output/order-key objects expose read-only properties after
  `+[MADQLBinder bindStatement:bindings:catalog:]`; execution resolves runtime
  column kinds/scales into executor-local state and never mutates the bound
  graph, so independent executors may reuse one successfully bound statement
  sequentially or concurrently. Authoring stable-ID adoption constructs a new
  immutable bound result rather than mutating bound nodes. See "Bound statement
  ownership and execution isolation" below.
- **Cancellation and timeout synchronization (Stage 3E.3B.6 / BUG-070, BUG-072):**
  `MADQLExecutionOptions` cooperative cancellation is a C11 `stdatomic`
  release/acquire monotonic latch safe for concurrent requests and observations
  from any thread (including the CLI SIGINT dispatch handler and SQLite interrupt
  monitors); `MADQLExecutor` keeps its wall-clock deadline in an atomic scalar so
  the test-only readiness seam can re-arm it while monitor threads poll, and
  test probe completion/state is published under an `NSCondition`. See
  "Cancellation and timeout synchronization" below.

Stage 3C additions (on `feat/madql-stage3c`, not released in 0.8.0):

- Store revision 5 (`MADStoreMADQLVersion = 5`, `MADStoreMaximumReadableVersion
  = 5`) with normalized `RptqMADQLProgram/Source/Parameter/QueryNode/SelectItem/
  Relation/Expression/ExpressionArgument/NamePath/OrderKey/Output` tables,
  created only by the explicit transactional migration/write path. Revision
  2–4 documents remain untouched on open/read and never gain extension tables;
  revision-5 reads validate marker/version/digest/structure/bridge/canonical
  text and refuse rather than fall back to the legacy query graph.
- Archive container header 1.1 and `requirements.plist` capability
  `madql-definition` (`MADDocumentCapabilityMADQL`) alongside
  `query-composition` when applicable; unknown/missing/malformed capability
  records are refused before opening/installing the store. Structured rows are
  authoritative; regenerated canonical text and `sha256:` digest are secondary
  and verified on every read.
- Modern CLI document path: `check --for-save` save-profile, `madql save`,
  `emit`, `apply` (semantic output matching, alias/order/predicate/join/order
  edits, refusal of destructive/type/source changes with dependent element IDs,
  no-clobber, `--if-match`), `describe`/`query`/`validate` MADQL branches
  (`driver: "madql"`), document `refresh`/`export --param/--params`, and native
  macOS/iOS refresh wiring (parameters supplied as nil for native app sessions;
  the CLI supplies validated values).
- Publication identity at the level documented in `MADQL_PERSISTENCE.md` §7.3:
  unparameterized documents use receipt version 1; parameterized documents use
  receipt version 2 with `parameterDeclarationDigest` and the keyed
  `parameterValueFingerprint` (`MAD-PARAM-VALUES-V1`, HMAC-SHA256 with a
  per-publication-cache key, no plaintext values). A shared publication service
  (`MADPublication`/`MADPublicationReceipt`, durable pins/staging locks,
  namespace canonicalization and strict receipt/parameter verification) is being
  integrated concurrently; final owner updates this inventory and the
  `MAD_Source/Commands/MADCLIPublication.*`/`MADCLIGenerations.*` rows once
  those files land.
- Coverage: `MADQLDocumentPersistenceTests` (Apple/Linux/Windows copies),
  `CLI/Tests/run-madql-document-tests.sh`, `CLI/Tests/run-modern-payroll-tests.py`,
  plus migrated authoring/sales/MADQL-select CLI tests.

Stage 3B additions (recorded in `MADQL_STAGE3B.md`, not released in 0.8.0):

- Standalone execution streams driver rows through `MADQLSourceSink` into the
  private SQLite workspace, including the root result table, returns lazy
  `MADQueryResult` rows whose writer owns that workspace until released or
  materialized, and streams CSV/NDJSON/JSON envelopes from the CLI; the
  root-result path no longer retains per-row dictionaries/arrays or a second
  in-memory root store.
- Budgets are per source/node/result (`maximumRows`, `maximumBytes`) plus actual
  workspace storage (`maximumTemporaryBytes`) with monotonic timeout/cancel;
  typed runtime parameters are declared with `PARAMETER` and bound with
  `--param`/`--params` (validated before connect; local SQLite placeholders,
  driver-verified source literals, redacted plans/traces).
- `MADDatabaseDataBinding` rejects malformed/empty/out-of-range Decimal values,
  non-finite/negative-zero typed floating values, non-integral/overflow integers,
  unencodable text and oversized blobs explicitly instead of storing SQL NULL;
  `MADDataTableFast` and `MADDatabaseSqlite3` propagate the error while keeping
  empty text, embedded-NUL text, zero-byte blobs and SQL NULL distinct. SQLite
  NUMERIC/DECIMAL and SQL Server/PostgreSQL MONEY migrations remain recorded
  decisions.
- The editing profile refuses unrepresented persistence shapes explicitly; the
  lossless persistence design is `MADQL_PERSISTENCE.md`.
- `Samples/Reports/Payroll/` adds four synthetic, relocatable payroll samples
  built by the payroll generator; `payroll_madql.py`/`payroll_bench.py` cover
  nested/WITH equivalence and performance baselines; iOS/Windows viewer error
  visibility and the historical reporting-engine study are recorded in Stage 3B
  evidence.

---

## 1. Standalone MADQL and revision-5 document engine (`MAD/Source/MADQL/`)

| Files | Current responsibility |
|---|---|
| `MAD/Source/MADQL/MADQLStatement.h`, `MAD/Source/MADQL/MADQLStatement.m` | Modern candidate-2 UTF-8 lexer and recursive-descent parser, structured statement/select/relation/expression/order ASTs, diagnostics with UTF-8 byte spans and line/column, and the canonical text printer (`MADQLCanonicalTextForStatement`, `MADQLCanonicalIdentifier`). Parses `PARAMETER`, `WITH`/derived relations, modern `SELECT`/`FROM`/joins/`WHERE`/`GROUP BY`/`HAVING`/`REPORT GROUP BY`/`ORDER BY`, expressions, aggregates, `CASE`/`COALESCE`, typed literals and named subqueries. No I/O. Re-parsing canonical text and re-emitting is byte-identical. Header comments name `madql-spec.md` as the grammar reference. |
| `MAD/Source/MADQL/MADQLProgram.h`, `MAD/Source/MADQL/MADQLProgram.m` | Historical `MADQL 1;` AST/parser retained only for the legacy editing profile (`madql save|emit|apply`, `check --for-save`). Defines `MADQLProgram`, `MADQLQuery`, `MADQLSourceDeclaration`, `MADQLInput`, `MADQLJoin`, `MADQLPredicate`, `MADQLOutput`, `MADQLOrdering`, `MADQLSpan`, `MADQLDiagnostic`, `MADQLParseProgram` and `MADQLValidateBindingsDictionary`. |
| `MAD/Source/MADQL/MADQLBinding.h`, `MAD/Source/MADQL/MADQLBinding.m`, `MAD/Source/MADQL/MADQLBindingPrivate.h` | Binder/static semantics for candidate-2 statements: resolves sources, scopes, aliases, tables/fields against a live or snapshot `MADQLSourceCatalog`, outputs, aggregates/grouping/order rules, literal/parameter types, pushdown vs local lowering (SQLite numeric queries lower locally), and binding diagnostics/checks/warnings. Produces the immutable bound graph: public bound-model properties are readonly, construction setters live in `MADQLBinding.m`, and the internal `MADQLBindingPrivate.h` finalizer returns a remapped immutable copy for authoring stable-ID adoption without mutating the source bound statement or its AST. |
| `MAD/Source/MADQL/MADQLError.h`, `MAD/Source/MADQL/MADQLError.m` | One `MADQLErrorDomain` with `MADQLErrorCode`; diagnostics-to-error mapping, diagnostic/query/source/phase/reason userInfo keys, and `MADQLErrorWithConnectionFailure` classification (policy the driver cannot enforce → `E_UNSUPPORTED`; other failures preserve the underlying error). |
| `MAD/Source/MADQL/MADQLSource.h`, `MAD/Source/MADQL/MADQLSource.m` | Non-secret `MADQLSourceDescriptor`: logical name, canonical driver token (`sqlite3`, `mysql`, `postgres`, `sqlserver`), host/port/database/instance or SQLite path, and transport mode/server name/trust policy/CA path with cached CA SHA-256. `descriptorWithLogicalName:dictionary:baseURL:error:` validates a binding, rejects unknown fields/secret fields, applies defaults and resolves relative SQLite/CA paths against the bindings file. Also defines `MADQLFieldInfo`, `MADQLTableInfo`, metadata-only `MADQLSourceCatalog`, `MADQLSourceConnectionProvider` (the only credential holder), and `MADQLExecutionOptions` (row/byte/temp limits, timeout, returned-page limit/offset/columns, cooperative cancel as a `stdatomic` monotonic latch safe for concurrent requests and observations). |
| `MAD/Source/MADQL/MADQueryResult.h`, `MAD/Source/MADQL/MADQueryResult.m` | Typed ordered result independent of documents/layout/exporters. `MADQueryColumn` carries unique `key`, author-facing `name`, `MADQueryValueKind`, declared decimal `scale`, `typeName`, `encoding`, and `machineValueForValue:`. `MADQueryResult` holds ordered columns, a lazy row contract (`rowAtIndex:` / row source; the SQLite-backed root source owns the private workspace until released or `rows` materializes it), `rowCount`, `returned`, `truncated`, optional cache `generation`, and key lookup. Exact decimals and unsafe integers encode as strings, instants as ISO/RFC 3339 strings, binary as `NSData`, NULL as `NSNull`. `MADQueryStringAtScale` pads trailing zeros without rounding; `machineValueForValue:` canonicalizes exact numeric text before scale. |
| `MAD/Source/MADQL/MADQLCheck.h`, `MAD/Source/MADQL/MADQLCheck.m` | Static semantics/checker for candidate-2 and shared diagnostics: `MADQLChecker`/`MADQLBinder` validate program/query structure, duplicate names, references, cycles, outputs, aggregates/GROUP BY/HAVING and order rules; with a catalog they validate physical tables/fields and derive output kinds. Returns checked/bound programs (ordered nodes, bindings, columns, warnings, diagnostics, checks performed/pending). `MADQueryValueKindForTypeName` maps engine type names. |
| `MAD/Source/MADQL/MADQLPlan.h`, `MAD/Source/MADQL/MADQLPlan.m` | Execution-plan model for `mad plan`: stages (`SourceRead`, `LocalJoin`, `LocalAggregate`, `LocalOrder`, `Return`) with source/driver, reads, local operations, output keys, source SQL and known columns; warnings and performed/pending checks. Derived without reading source rows; `--live` can supply catalog-derived types only. |
| `MAD/Source/MADQL/MADQLExecutor.h`, `MAD/Source/MADQL/MADQLExecutor.m` | Execution engine (immutable bound statement, bindings, provider and options). Supports `executeWithError:`, `planWithCatalog:error:`, `checkWithCatalog:`, plus typed runtime parameter resolution and validation (`MADQLValidateParameterValues`: missing/unknown/duplicate binding, type mismatch, nullability, decimal precision/scale/numeric loss, integer overflow, temporal validation). Generates leaf source SQL with source dialect quoting/live session; rejects MySQL `FULL JOIN`; reads each leaf once through a streaming row sink; streams local SELECT results and the root result table into the private SQLite workspace; performs joins/predicates/grouping/ordering, aggregations and paging; returns lazy rows backed by the workspace. Budgets apply per node/source/result (`maximumRows`, `maximumBytes`) and to workspace database pages (`maximumTemporaryBytes`), with monotonic timeout (`_Atomic NSTimeInterval _deadline`) and cooperative cancellation (`stdatomic` latch on `MADQLExecutionOptions`). Each executor owns its private SQLite workspace, source sessions, cancellation/trace state, parameters and `_resolvedColumnsByNodeID` runtime column map; source, local-inference and compound/set-operation kinds/scales are resolved per execution and never written into the bound graph. |
| `MAD/Source/MADQL/MADQLDocumentPersistence.h`, `MAD/Source/MADQL/MADQLDocumentPersistence.m` | Revision-5 extension: constants (`MADQLDocumentFormatVersion = 1`, `MADQLDocumentLanguageVersion = 1`, digest prefix), schema creation in `MADQLDocumentStoreAccess`, marker/legacy-store validation used by `MADStore`, source/schema/program models, `writeProgram:...` (insert rows, read back, regenerate canonical text/digest, bind against stored schema before commit; maps a separately parsed structure tree to the bound nodes' authoritative IDs and spans), `readProgramFromStore:` (full marker/version/tree/expression/relation/order/parameter/output/bridge/layout/canonical-text validation; any inconsistency fails with `MADStoreErrorInvalidMADQLDefinition` and a `reason`), and source descriptor reconstruction. No credentials, runtime values, defaults or result rows. |
| `MAD/Source/MADQL/MADQLDocumentAuthoring.h`, `MAD/Source/MADQL/MADQLDocumentAuthoring.m` | Modern document authoring: `MADQLDocumentCatalog` over stored schema rows; `createDocumentAtURL:...` builds a revision-5 `.mad` with source rows/captured schema, one bridge `RptqQuery`/`RptqQueryField` graph per node, synthetic `MADQL qN` output schema tables, generated table layout and validated normalized definition, archived as container 1.1 with `madql-definition` and `query-composition`; `canonicalTextForStore:`; `applyProgram:toDocument:outURL:ifMatch:error:` matches outputs by node structural key + normalized bound expression signature, preserves field/layout identities on alias/reorder, applies predicate/join/order edits, refuses source-binding/structural/ambiguous/removed-referenced/incompatible-type changes with dependent IDs, and stages/validates/publishes a no-clobber archive. Stable node-ID adoption returns a fresh immutable bound statement through the binding finalizer and rewrites node IDs, identifiers, lineage, dependencies, inputs, order keys and column maps together; it never mutates a caller-owned bound statement or its parsed AST. |
| `MAD/Source/MADQL/MADQLDocumentRefresh.h`, `MAD/Source/MADQL/MADQLDocumentRefresh.m` | Executes a revision-5 document's stored definition through `MADQLExecutor`/`MADQLDocumentProvider` (non-secret descriptors + caller credentials), validates parameter values before opening sources, streams rows into the document's staged cache table, and publishes through the document's staged generation/telemetry contract; failures leave the prior publication and staged result untouched. Validates result columns against immutable bind-time stored outputs: a concrete declared kind must match, a declared positive decimal scale must match, and an Unknown or untyped-NULL bind kind, or a zero Number scale, permits the execution's runtime-resolved kind/scale. Also used by native macOS/iOS refresh paths. |

### Bound statement ownership and execution isolation

The shared MADQL execution contract separates construction from per-execution state:

- **Immutable bound snapshot.** `MADQLBoundStatement` and its nested `MADQLBoundNode`, `MADQLBoundInput`, `MADQLBoundOutput` and `MADQLBoundOrderKey` objects expose read-only properties; copied collections (`nodesByID`, `orderedNodes`, `columnsByNodeID`, `inputs`, `outputs`, `orderKeys`, `dependencies`, `lineage`, `physicalPathComponents`, `tablePath`, `localOperations`, `warnings`, diagnostics/check arrays) and immutable `MADQueryColumn` values cannot be mutated through another reference. Construction-time setters are confined to `MADQLBinding.m`.
- **Construction-time versus post-binding mutation.** Binding annotates the parsed AST once (node IDs, star expansion, expression reference bindings and order-key bindings) and builds the bound snapshot. After binding, neither binding consumers nor execution write to the bound graph or the annotated AST. The bound statement references that parsed AST and its diagnostic records as read-only snapshots; callers must not mutate the parsed statement or diagnostics after binding (a documented remaining limitation of the shared AST representation).
- **Execution-local metadata.** Each `MADQLExecutor` owns its private SQLite workspace, source sessions, parameter values, cancellation/trace state, root result state and `_resolvedColumnsByNodeID`. Runtime kinds and decimal scales resolved from each source's driver metadata, local output inference, derived outputs and compound/set-operation branches live only in that map for that execution; cancellation, failure cleanup and trace records remain local to the executor. Runtime resolution never writes `output.kind`/`output.scale` or replaces `columnsByNodeID`.
- **Resolution precedence.** Bind-time declared kinds and positive decimal scales remain authoritative (a catalog can constrain SQLite/MySQL/SQL Server comparisons and conversions). A bind-time Unknown or untyped-NULL kind, or a zero decimal scale, is resolved from the execution's source metadata; set operations resolve their common runtime type from the materialized operand columns and preserve typed refusals for incompatible branch kinds or all-untyped-NULL branches. The immutable bound statement always retains the bind-time declarations; `MADQLPlanForBoundStatement` reports them as bind-time metadata.
- **Concurrent reuse.** One successfully bound statement may be handed to independent `MADQLExecutor` instances concurrently when each executor has its own provider and options. No lock serializes execution and no per-row runtime metadata work is added; executors share only read-only bound objects and AST reads. Sequential reuse with different source fixtures resolves each execution's own kinds/scales, including Decimal ⇄ Integer and differing decimal scales.
- **Authoring ownership.** `MADQLApplyBoundStatementByAdoptingStableNodeIDs` computes the stable-ID mapping and calls `-madql_boundStatementByRemappingNodeIDs:error:` to produce a new immutable bound statement; the receiver and shared AST remain unchanged. `writeProgram:` and `MADQLAuthoringNodesForProgram` map separately parsed structure queries to bound node identities (pointer/span) rather than relying on mutable AST nodeID fields. Repeated `createDocumentAtURL:`/`applyProgram:` calls with the same caller bound statement or program produce identical canonical/digest/query/field identities and leave the original bound snapshot unchanged.
- **Tests and coverage.** `MADQLTests` (Apple/Linux/Windows) adds `testBug069SequentialHeterogeneousReuseAndImmutability`, `testBug069CompoundAndComposedRuntimeResolution` and `testBug069ConcurrentSharedStatementIsolation`: deterministic heterogeneous sequential reuse (NUMERIC(12,2), NUMERIC(18,4), INTEGER, NULL, empty, source failure, cancellation, same-executor reuse), deep graph/object/collection immutability fingerprints, a non-identity remap finalization check, compound/set-operation and cross-source composed reuse, and an 8-worker × 8-round shared-statement concurrency barrier with distinguishable fixtures, independent refused/cancelled workers, workspace-cleanup checks and post-pool completion. Existing independent-statement workspace-isolation and negative-control tests remain. `MADQLDocumentPersistenceTests` adds repeated authoring/apply identity and bound-immutability coverage. No document, cache or store format changes.

### Cancellation and timeout synchronization (Stage 3E.3B.6 / BUG-070, BUG-072)

- **Cancellation latch ownership.** `MADQLExecutionOptions` stores cooperative cancellation in one `_Atomic int32_t _cancelled` field initialized to 0. `-cancel` performs an idempotent release store of 1; `-cancelled` performs an acquire load. The latch is monotonic, safe for concurrent calls from API callers, the CLI SIGINT dispatch-source handler (`MADCLIQueryCommands.m`) and SQLite interrupt monitors, and independent between options instances. Only the latch value crosses threads; no executor, result or workspace state is published through it. Release/acquire gives the request an explicit happens-before edge for work the requester completed before calling `-cancel`, without assuming cancellation carries unrelated state.
- **Failure classification.** `MADQLExecutor -cancellationError` classifies an operation as `E_TIMEOUT` only when the deadline has expired and the options are not cancelled; a cancellation request takes precedence when both conditions are present (`E_CANCELLED`). Pre-execution cancellation returns before source connections or workspace creation; mid-operation cancellation stops local and source statements through the existing interrupt monitors and removes the executor's workspace.
- **Deadline ownership.** `MADQLExecutor` keeps its wall-clock deadline in `_Atomic NSTimeInterval _deadline`. Production `executeWithError:` stores `now + effectiveTimeout` once before monitor threads start; `resetRunState` clears it. The test-only readiness seam `testingArmTimeoutWithDuration:` re-arms the deadline at local-statement readiness while monitor threads poll it. Relaxed loads/stores suffice because the deadline is an independent scalar that publishes no other state and atomicity plus modification order prevents torn reads.
- **Test harness synchronization.** `MADQLTestProbeCanceller` keeps `observedOperation`, `cancelRequestedAt` and `completed` under one `NSCondition`; the worker publishes all fields before broadcasting completion, and the test observes them through synchronized accessors and a bounded `waitUntilCompletedWithTimeout:` wait instead of polling. Test-only deadlines and probe state have no production callers.
- **Tests and coverage.** `MADQLTests` (Apple/Linux/Windows) adds `testBug070CancellationOptionsSynchronization` (initially uncancelled, idempotent/repeated cancellation, independent instances, start-barrier reader/requester wave, cancel-before-observation, cancel-before-execution without connecting or leaking workspace), `testBug070ConcurrentCancellationIsolation` (one execution cancelled from another thread while an independent execution sharing the immutable bound statement completes with exact results; near-completion cancellation; cancellation-versus-expired-timeout precedence; workspace cleanup and bound immutability), and `testBug072ProbeCancellerSynchronizedCompletion` (bounded-wait negative control); `testExecutorSourceQueryCancellationDuringSQLiteStep` uses the synchronized completion wait. Existing timeout readiness, preparation-deadline and ineffective-interrupt positive-control tests remain unchanged in behavior.

### Executor workspace and local semantics

- **Workspace:** `MADQLExecutor` creates a UUID-named `mad-run-…` directory under `NSTemporaryDirectory()` (mode 0700), opens `rows.sqlite3` (mode 0600) with `journal_mode=OFF`, `synchronous=OFF`, `temp_store=FILE`, and removes the directory/database on every failure path. A successful non-empty result transfers ownership of the handle, database and directory to the lazy `MADQLWorkspaceRowSource`, which removes them when the result is released or `MADQueryResult.rows` materializes the result and releases the source; empty results and refused budgets close and remove the workspace before `executeWithError:` returns. It registers SQLite functions `mad_decimal_sum`, `mad_decimal_min`, `mad_decimal_max`, `mad_decimal_avg`, and the `mad_decimal` numeric collation.
- **Query order:** dependency order from `MADQLCheckedProgram.orderedQueries`; each leaf or composing query is executed once and stored in a local materialized table. Local SQL uses internal result aliases `o0`, `o1`, …; `outputColumnsForQuery:kinds:` builds result columns in `query.outputs` order with each output's `key`, and the root `MADQueryResult` keeps that order.
- **Local comparisons:** composing joins/predicates compare materialized SQLite values; text equality is SQLite `BINARY` (exact Unicode code points), integer/boolean and text/date/time/timestamp families are allowed, while exact decimal/binary operands are refused with `E_TYPE` rather than compared lossily. Leaf comparisons follow the source driver.
- **Decimals and NULL:** Number normalization rejects non-finite values (`NaN`/infinity) with `E_UNREPRESENTABLE` and applies the source column's declared scale without rounding; integers use strict integer parsing. Decimal aggregates use exact `NSDecimalNumber` arithmetic (checked precision/overflow; non-representable input/result is an error), ignore SQL NULL, return `NULL` for no input rows, `COUNT` is integer, `MIN`/`MAX` preserve text/kind or use exact decimal comparison, and `AVG` is rounded to six decimal places. SQLite aggregate, scalar decimal and LIKE callbacks drain a per-row autorelease pool so long `sqlite3_step` calls do not accumulate autoreleased temporaries. `MADQueryResult.machineValueForValue:` keeps the same typed machine encoding.

---

## 2. Separate SQL entry compiler (`MAD/Source/sql/`)

**Do not conflate this with MADQL.** This path accepts one pasted SQL `SELECT`,
binds it to an existing document's schema, and replaces the document query's
rows. It is used by the native SQL editor and `mad serve`'s `validate-sql` /
`apply-sql`.

| Files | Current responsibility |
|---|---|
| `MAD/Source/sql/MADSQLTokenizer.h`, `MAD/Source/sql/MADSQLTokenizer.m` | Dialect-aware lexer: 1-based line/column tokens, driver quote pair for quoted identifiers, string literals with doubled quotes, numbers, comments, keywords and symbols. |
| `MAD/Source/sql/MADSQLStatement.h`, `MAD/Source/sql/MADSQLStatement.m` | Value-object AST for one supported `SELECT`: column references, literals, predicate terms, FROM items, join clauses, GROUP BY and ORDER BY terms, each carrying source positions. |
| `MAD/Source/sql/MADSQLParser.h`, `MAD/Source/sql/MADSQLParser.m` | Recursive-descent parser for the model-supported subset: select list, `FROM`, joins with one equality `ON`, flat AND `WHERE`, `GROUP BY`, `ORDER BY` inside the grouping, optional semicolon. Rejects unsupported constructs (`OR`, `IN`, `LIKE`, `BETWEEN`, `NOT`, subqueries, `UNION`, `DISTINCT`, expressions, select aliases, comma/natural/cross joins, `LIMIT`, etc.) with coded line/column errors. |
| `MAD/Source/sql/MADSQLStatementResolver.h`, `MAD/Source/sql/MADSQLStatementResolver.m` | Binds case-insensitive table/field names to `RptqDatabase` schema rows and produces a whole-validated `MADSQLQueryPlan` (tables + drop/copy indexes, links, predicates, groups) before any write. |
| `MAD/Source/sql/MADSQLQueryCompiler.h`, `MAD/Source/sql/MADSQLQueryCompiler.m` | Atomic apply through `MADSQLQueryDocument` (`MADocument` and `MADHeadlessDocument`): first checks whether a dropped table's fields are referenced by designer label-data/aggregate/barcode elements or group sections, refusing with `MADSQLCompileErrorDesignerConflict` before mutation; otherwise deletes/recreates query rows via the same factories as the designer, stores the verbatim `sqlSourceText`, and saves once. Nothing is written on failure. |
| `MAD/Source/sql/MADSQLCompileError.h`, `MAD/Source/sql/MADSQLCompileError.m` | One compile error domain, coded construct errors and 1-based line/column userInfo. |

Callers: `MADDesigner/Source/MADViewControllerSQL.m`,
`Mac/Source/MADMacQueryViewController.m`, and `CLI/Source/MADCLIServe.m`
(`MADCLIServeCompileSQL`). Tests: `MAD/MADTests/MADSQLParserTests.m`,
`MAD/MADTests/MADSQLQueryCompilerTests.m`,
`MADDesigner/Targets/MADDesignerUnitTests/MADOperationValidateSQLTests.m`, plus
headless ports `Linux/Tests/MADSQLParserTests.m`,
`Linux/Tests/MADSQLQueryCompilerTests.m`,
`Windows/Engine/Tests/MADSQLParserTests.m` and
`Windows/Engine/Tests/MADSQLQueryCompilerTests.m`.

---

## 3. Document authoring commands and legacy editing profile

The modern revision-5 document path lives in the shared engine
(`MADQLDocumentPersistence/Authoring/Refresh` + `MADStore` revision 5); the
legacy `MADQL 1;` editing profile in `CLI/Source/Authoring/` remains the narrow
boundary for legacy programs/documents.

| Files | Current responsibility |
|---|---|
| `CLI/Source/Authoring/MADCLIEditingProfile.h`, `CLI/Source/Authoring/MADCLIEditingProfile.m` | The narrow legacy `MADQL 1;` representable subset and the single lowering/emission implementation shared by legacy `check --for-save`, `madql save`, `madql emit` and `madql apply`. Also owns `MADCLIEditingDiagnostic` and default table-layout generation; refuses leaf output aliases, unrepresentable shapes, unsafe numeric literals, stored `NATURAL`/`CROSS` links and structural changes with coded diagnostics/spans before output. |
| `CLI/Source/Authoring/MADCLISourceSnapshot.h`, `CLI/Source/Authoring/MADCLISourceSnapshot.m` | Snapshot v1: versioned, non-secret source catalog evidence with endpoint SHA-256, qualified table names, field type/native/width/scale/nullability/collation, unique/foreign keys, completeness and constraint flags, identifier case and quoting. `captureSource:credential:error:` opens a connection once for metadata only and closes it; strict JSON reader rejects duplicate keys/trailing data; snapshot is evidence, never connection authorization. |
| `CLI/Source/Authoring/MADCLIAuthoringSources.h`, `CLI/Source/Authoring/MADCLIAuthoringSources.m` | `MADCLIBindingsSet` (authoring bindings file loading), descriptors from stored document leaves (`MADCLISourceDescriptorsForDocument`), offline snapshot from a stored schema (`MADCLISnapshotForDatabase`), live capture wrapper, and stored-driver token conversion. |
| `CLI/Source/Authoring/MADCLIAuthoringSupport.h`, `CLI/Source/Authoring/MADCLIAuthoringSupport.m` | Shared strict JSON reader (rejects BOM, trailing data, embedded NUL, duplicate keys, non-JSON numbers), authoring error domain/codes (`E_USAGE`, `E_INPUT`, `E_OUTPUT`, `E_CONFLICT`, `E_UNSUPPORTED`, `E_BINDING`), SHA-256 file digests, and `MADCLIWriteArtifact`: sibling temporary file plus exclusive atomic link/rename, no-clobber conflict before bytes are written. |
| `CLI/Source/Authoring/MADCLILayoutInterchange.h`, `CLI/Source/Authoring/MADCLILayoutInterchange.m` | Layout model v1 offline interchange. Element references use stable field keys (`outputKey` when present, else `<alias>.<schemaField>`), never captions or ordinals; group indexes and section references are validated. `modelForDocument:query:error:` emits, `tableModelForDocument:query:error:` generates a table layout, `checkModel:document:query:error:` validates, `applyModel:document:query:error:` resolves every reference before deleting/recreating the query's group bands and elements (structural section rows stay the document's/query's own), `verifyDocument:query:` walks a published generation with the real page renderer, `kindCapabilities` derives supported element kinds from linked classes. |
| `CLI/Source/Commands/MADCLIAuthoringCommands.h`, `CLI/Source/Commands/MADCLIAuthoringCommands.m` | Registers all Stage 2 authoring commands and implements the shared helpers plus the `create`, `madql save|emit|apply` and `layout` handlers; `labels`, `sources capture|compare|check|apply` and migration, `diff`, and `compose` handlers live in their sibling command modules below. `MADCLIAuthoringSchemasForProgram` loads offline `--snapshot` files (rejecting AUTH/LIVE/TLS selectors) or resolves every password-bearing source's credential before any live capture. |
| `CLI/Source/Commands/MADCLISourcesCommands.h`, `CLI/Source/Commands/MADCLISourcesCommands.m`, `CLI/Source/Commands/MADCLISourceMigration.h`, `CLI/Source/Commands/MADCLISourceMigration.m` | `sources capture/compare/check/apply`: snapshot capture, offline change-plan generation and validation, and reviewed source migration. Migration maps tables/fields by typed query-field identity across joins, predicates, sorts, groups, aggregates, parent projections, labels, barcodes and formula source text; ambiguous/dangling/unsupported changes and drops of referenced fields are refused before a destination is written; opaque label links are preserved with a warning. Plans use document/snapshot/bindings digests to reject staleness. |
| `CLI/Source/Commands/MADCLICompositionCommands.h`, `CLI/Source/Commands/MADCLICompositionCommands.m`, `CLI/Source/Commands/MADCLIDiffCommands.h`, `CLI/Source/Commands/MADCLIDiffCommands.m`, `CLI/Source/Commands/MADCLILabelsCommands.h`, `CLI/Source/Commands/MADCLILabelsCommands.m` | Offline composition manifest init/check/build (imports child query graphs via `importQueryGraphFromContext:`), semantic document diff by scope (`all`, `query`, `layout`, `sources`) independent of timestamps/ids/spelling, and label extract/check sidecars keyed by stable element id. |

### Document authoring rules and preservation

- **Modern revision-5 path:** `madql save` detects modern candidate-2 text
  (`SELECT`/`WITH`/`PARAMETER`, via `MADCLIEditingProfile
  standaloneProgramDiagnosticForText:`/`MADCLIAuthoringTextIsModernMADQL`),
  requires `--bindings` and a schema from `--snapshot` or live capture, binds the
  program, and calls `MADQLDocumentAuthoring createDocumentAtURL:...` to produce
  container 1.1 (`madql-definition` + `query-composition`), store revision 5,
  normalized rows, bridge identities and a generated table layout. `check
  --for-save` routes modern text to the shared checker/binder with snapshot/live
  validation and reports `saveable`/`saveDiagnostics` (`missing_source` when no
  bound physical table). `madql emit` regenerates canonical text verified against
  the stored digest. `madql apply` requires a revision-5 target, matches outputs
  semantically, applies compatible edits, refuses source/structural/layout/type
  changes and stages/validates/publishes a no-clobber archive.
- **Legacy representable shape:** a leaf reads exactly one source table, projects
  every field once (optional predicates, at most one ordering); a composing query
  joins each named input once by equality, projects child output keys (optional
  predicates, at most one ordering); multiple queries require a composing root
  and a single query must be a leaf. Aggregates, `GROUP BY`, multiple orderings,
  multi-table leaves, leaf output aliases, duplicate output keys, unknown
  fields/sources and unrepresentable expressions are refused with coded
  diagnostics and spans (`E_UNREPRESENTABLE`, `E_BINDING`, `E_SNAPSHOT`, etc.)
  before any output exists.
- **Legacy `madql save`:** requires `--bindings`, obtains schema via `--snapshot`
  or live capture, writes the source definition rows (endpoint and captured schema
  only, no secrets or data rows), the query graph and a generated table layout
  into a temporary archive, then atomically publishes it with no-clobber to a new
  `--out`. The generated layout's field/data-field order follows the program's
  explicit output list; canonical leaf field order is schema-field-name order
  (see §10).
- **Legacy `madql emit`/`apply`:** offline canonical `MADQL 1;` text from an
  existing document, refusing shapes outside the profile. `apply` preserves
  existing query/field/layout object identities, requires structural bindings
  (leaf table/alias/fields/output keys; composing inputs/joins/output bindings)
  to match exactly, replaces only predicates and sort, refuses `--out` equal to
  `--against` and `--if-match` digest mismatch, and writes a new archive atomically
  through `MADCLIWriteArtifact`. Because structural field/output changes are refused
  up front, surviving layout references keep their existing `RptqQueryField`
  objects.
- **Layout apply:** schema validation is complete before mutation; structural
  sections keep their store rows, while group rows and elements are recreated
  from the model with fresh store identifiers. Field bindings are preserved by
  stable key to existing `RptqQueryField` rows. For revision-5 documents, layout
  bindings are validated against public root outputs and a layout-only save
  preserves extension rows/digest/capability. The command writes a temporary `.mad`
  and atomically publishes to new `--out`.

---

## 4. Document query graph, composition validation and stored-query SQL

| Files | Current responsibility |
|---|---|
| `MAD/Source/rptq/RptqDocument+Extras.h`, `MAD/Source/rptq/RptqDocument+Extras.m` | Document/query-graph helpers: `defaultDatabase`, `mainQuery`, `rootQuery` helpers; `validateCompositionGraphWithError:` (missing upstream, cycles, mixed remote+upstream tables, more than 10 direct children for the SQLite attach limit); `orderedCompositionOutputsWithError:`; `convertToCompositionWithChildName:error:` (creates root, root fields/output keys/indexes, moves groups and sort, rebinds data-field/aggregate/barcode references to root fields); `addChildQuery:error:` (appends upstream table/fields and derived output keys after existing outputs). |
| `MAD/Source/rptq/RptqQuery+Extras.h`, `MAD/Source/rptq/RptqQuery+Extras.m` | `orderedOutputFieldsWithError:` collects all query-table fields, sorts by `outputIndex`, keeps fields with a non-nil `outputKey`, and errors rather than inventing an order when a query records fields but no outputs. `composeOutputKeysForFields:existingKeys:` derives deterministic unique keys (preserve existing key; bare schema name when unique; `<alias>.<name>` on collision; numeric suffix if still colliding). Also `isComposing`, `isLayoutRootInDocument:`, `sortedQueryGroups`, `sortDescriptorsForDatabase:`, ordered node layout sections and section lookup, and lazy structural-section creation for migrated nodes. |
| `MAD/Source/rptq/autogen/RptqQueryField.h`, `MAD/Source/rptq/autogen/RptqQueryField.m`, `MAD/Source/rptq/RptqQueryField+Extras.h`, `MAD/Source/rptq/RptqQueryField+Extras.m` | Persistent query field row: `databaseSchemaField` relation, owning `inQueryTable`, `outputIndex` and `outputKey`, plus inverse references to label-data, aggregate, barcode, group, link, predicate and sort rows. The autogenerated directory `MAD/Source/rptq/autogen/` holds the other `Rptq` rows; `MAD/Source/rptq/RptqQueryTable+Extras.h`, `MAD/Source/rptq/RptqQueryTable+Extras.m` handle per-query table aliases/drop indexes. |
| `MAD/Source/rptq/store/MADStoreSchema.h`, `MAD/Source/rptq/store/MADStoreSchema.m`, `MAD/Source/rptq/store/MADStore.h`, `MAD/Source/rptq/store/MADStore.m` | Portable store schema and revisions. Base/current ordinary report revision is 2 (`MADStoreCurrentVersion`); composition revision is 4 (`MADStoreCompositionVersion`); revision 5 (`MADStoreMADQLVersion`) adds the normalized MADQL definition tables and is the maximum readable (`MADStoreMaximumReadableVersion = 5`). Revision 3 adds query `name`, document `rootQuery`, table `upstreamQuery`, field `outputIndex`/`outputKey`; revision 4 adds per-node layout ownership (`RptqQuery.hasLayoutSections` / `RptqDocumentSection.ownerQuery`); revision 5 is validated marker-first before any write and created only by the transactional MADQL migration/write path. `RptqStoreContext` (`MAD/Source/rptq/store/RptqStoreContext.h`, `MAD/Source/rptq/store/RptqStoreContext.m`) owns object identity/faulting/dirty tracking and `save:` / `saveComposed:`; composed saves apply the composition migrations in the same transaction. |
| `MAD/Source/MADQueryFull.h`, `MAD/Source/MADQueryFull.m` | Stored-query SQL compiler and graph walker. `MADComposingChild` and `MADComposingResolver` resolve composing-node tables/fields to attached children's materialized row databases (leaf columns by alias/field, composing child columns by output key). Leaf compile uses `MADQuerySelectExpressionActiveFields` (or all fields for preview), active-field union, topological join walk, dialect quoting, producing the SQL string and `fieldKeys` without writing the store. Composing compile emits `orderedOutputFieldsWithError:` as the SELECT list, resolves all output/link/predicate expressions before SQL, walks the same join graph, and fails actionably on missing children/columns. |
| `MAD/Source/MADQuery+Extras.h`, `MAD/Source/MADQuery+Extras.m` | `MADQueryType` factory dispatch for cache/full/test/sample query models, including `MADQueryCacheAggregateFunction`, `MADQueryCacheSelectGroupKeys`, row-id/limit-offset cache selects and cache maintenance types. |
| `MAD/Source/MADQueryActiveQueryFields.h`, `MAD/Source/MADQueryActiveQueryFields.m`, `MAD/Source/MADQuerySelectExpressionActiveFields.h`, `MAD/Source/MADQuerySelectExpressionActiveFields.m`, `MAD/Source/MADQuerySelectExpressionAllFields.h`, `MAD/Source/MADQuerySelectExpressionAllFields.m` | Leaf projection is not a stored SELECT list: `MADQueryActiveQueryFields` collects fields referenced by label-data, aggregate, barcode, link and group rows plus `requiredQueryFields` (join/filter keys needed by a parent). `MADQuerySelectExpressionActiveFields` orders them deterministically by generated column alias (`<queryAlias>.<schemaField>`, non-localized `compare:`, field identifier tiebreak) and writes `"alias"."field"` column keys; the all-fields form is the designer preview. `MADQueryActiveQueryFields` and `MADQuerySelectExpressionActiveFields` are scoped to one query. |

---

## 5. Cache materialization, attachment, refresh and composition execution

| Files | Current responsibility |
|---|---|
| `MADSqlite3/Source/MADDatabaseSqlite3.h`, `MADSqlite3/Source/MADDatabaseSqlite3.m` | SQLite driver/result materializer used for both row caches and source reads. `executeSQL:fieldKeys:onConnection:intoResultTable:...` writes rows into a `MADDataTableWriting`; result typing preserves declared SQLite precision/scale (`NUMERIC(p,s)`) and falls back to runtime affinity/previous projection types only where defined. `attachReadOnlyDatabaseAtURL:asName:error:` attaches a child `.maddb` file read-only (URI open, `SQLITE_MAX_ATTACHED` limit, LSASC collation) for composition joins. `sortDescriptionForColumnType:ascending:` defines cache sort/order semantics by column type. |
| `MADSqlite3/Source/MADDataTableFast.h`, `MADSqlite3/Source/MADDataTableFast.m` | Materialized row cache: row file `<generation>.maddb`, column map `<generation>.mdcache`, separate insert/write and select connections, `cacheFileIdentifier` generation token, `cacheWithUrl:error:` / `loadFromCacheWithUrl:error:`, keyed row reads, sorted enumerators, group-key predicates (`whereClauseForGroupKeys:`), `runSelectQuery:` execution, read transactions, and explicit `closeConnections` before file removal (Windows file-sharing requirement). `rowDatabaseURL` is the physical SQLite file attached by composing nodes. |
| `MADSqlite3/Source/MADQueryCache.h`, `MADSqlite3/Source/MADQueryCache.m`, `MADSqlite3/Source/MADQuery+Sqlite3.h`, `MADSqlite3/Source/MADQuery+Sqlite3.m` | SQLite cache operation/query objects in `MADSqlite3/Source/` (add/drop column/table, add row, begin/end transaction, delete all, index create/drop, journal/sync mode, select row ids/limit-offset/vacuum), plus `MADQuery+Sqlite3` `whereClauseWithRowIds:`, `whereClauseWithParameters:` and `orderByClauseWithSortDescriptors:`. Higher-level cache query classes are listed in §6. |
| `MAD/Source/MADDocumentDataProtocol.h`, `MAD/Source/MADDocumentRenderProtocol.h` | Shared document contracts used by `MADOperationRefresh*`, formatters and exporters. `MADDataResult` identifies one generation token, its `MADDataTableFast`, row database URL, column map URL, ordered column keys, columns and row count. Protocols also carry session-only connection/transport overrides and session cache directory. |
| `MAD/Source/MADHeadlessDocument.h`, `MAD/Source/MADHeadlessDocument.m`, `MAD/Source/MADocument.h`, `MAD/Source/MADocument.m` | The two document implementations sharing one data/render protocol surface. Both stage a generation with `beginRefreshResultWithError:` (UUID generation, staged `MADDataTableFast` and `.mdcache` path), publish with `publishPendingResultWithError:` (write staged column map, verify row file, atomically replace stable `urlDataTableCache` map as commit point, swap `dataTable`/`currentResult`, remove staged map) and discard failed stages with `discardPendingResult` (close handles, remove staged row and map). They hold `currentResult`, `pendingResult`, per-node `nodeResults` keyed by query identifier, render-data-source pinning, and `writePublishedColumnMapData:toURL:error:` as an injectable publication seam; after publication under the publication gate they prune unreferenced UUID generation files via `MADRefreshPruneSupersededGenerationFiles`, retaining current/previous and pinned results and skipping caches owned by a CLI receipt/lock. `MADHeadlessDocument` also owns private work-store guts, `writeToURL:reproducible:error:`, checkpoint write/validate and generation install/load. |
| `MAD/Source/MADOperationRefresh.h`, `MAD/Source/MADOperationRefresh.m`, `MAD/Source/MADOperationRefreshInitialize.h`, `MAD/Source/MADOperationRefreshInitialize.m`, `MAD/Source/MADOperationRefreshInitalizeMainDataTable.h`, `MAD/Source/MADOperationRefreshInitalizeMainDataTable.m` | Refresh chain. Ordinary path: initializer stages the pending result; initialize resolves the document query/database and sort order; `MADOperationRefresh` connects, compiles `MADQueryFull` SQL on main, executes into the pending table, rejects non-finite values with `E_UNREPRESENTABLE`, then publishes or discards. Composed path (`MADOperationRefreshComposed`, selected by `documentUsesComposedRefresh:`): validates graph, topologically orders reachable nodes, computes required leaf projection fields, runs each non-root node once (leaf into its own `MADDataTableFast` + `MADDataResult` with per-query/per-connection/fallback credentials and session-aware literal quoting; composing nodes into a cache-directory scratch SQLite `<uuid>-composer.maddb` with child row files attached read-only as `att0...` via `MADComposingResolver`, then scratch closed and removed), runs the root into the staged pending result, publishes through the document, and only then installs `nodeResults`; failures discard staged/intermediate tables and leave the previous publication intact. |
| `CLI/Source/Commands/MADCLIPublication.h`, `CLI/Source/Commands/MADCLIPublication.m`, `CLI/Source/Commands/MADCLIGenerations.h`, `CLI/Source/Commands/MADCLIGenerations.m` | CLI publication/receipt layer around engine refresh. `MADCLIGenerations` writes/validates `generation.json` binding the root and node generation tokens, definition fingerprint, source endpoints, ordered columns and retained `.mdcache` maps; pinned reads verify the token/definition and fail closed (`E_GENERATION`/`E_STALE`) rather than substitute. `MADCLIPublication` takes a per-document lock, snapshots stable map/receipt/format marker, runs refresh, writes/flushes receipt and committed format marker, rolls back on failure, and after commit prunes unreferenced UUID/legacy-decimal generation files while protecting the stable map/row, current/previous receipts, foreign files/directories and pinned results (failing safe on an unparsable prior receipt); session cache mode stages a private preview without touching the shared publication. Stage 3C design (MADQL_PERSISTENCE §7.3): unparameterized documents keep receipt version 1; parameterized documents use receipt version 2 with `parameterDeclarationDigest` and the exact scheme-tagged `parameterValueFingerprint` (`MAD-PARAM-VALUES-V1`, HMAC-SHA256 over declarations and canonical typed values, per-publication-cache key whose SHA-256 `keyId` is recorded, never plaintext values); cached/pinned reads and preview promotion verify definition digest, declaration digest, value fingerprint and source identities. A shared publication service (`MADPublication`/`MADPublicationReceipt`, durable pins/staging locks, namespace canonicalization) is being integrated concurrently; final owner updates the file rows once landed. |

---

## 6. Report grouping, aggregation, projection, layout and rendering

| Files | Current responsibility |
|---|---|
| `MAD/Source/MADReportFormatter.h`, `MAD/Source/MADReportFormatter.m`, `MAD/Source/MADReportFormatterCache.h`, `MAD/Source/MADReportFormatterCache.m`, `MAD/Source/MADReportFormatterState.h`, `MAD/Source/MADReportFormatterState.m` | Page layout engine over `MADDocumentRenderProtocol`. Pins one published result generation at format start (`pinRenderResultToCurrentResult` unless an export pinned explicitly); page-index/layout cache names include layout identifier, page size and generation identifier; builds sections in order (report header, page header, group headers, detail, group footers, page footer, report footer). Detects group changes with typed `compareValue:withValue:forDataType:` and per-level comparators aligned to cache sort semantics, with NULL first-class; lays group headers/footers and pages; columns are read from the pinned result table. |
| `MAD/Source/MADSectionsLayout.h`, `MAD/Source/MADSectionsLayout.m`, `MAD/Source/MADSectionLayout.h`, `MAD/Source/MADSectionGroupLayout.h`, `MAD/Source/MADSectionGroupLayout.m` | Section/group layout model per document or query node. Sections are addressed in render order; groups are weight-sorted and produce `NSSortDescriptor`s. A group's sort key is its field's `outputKey` for a composed/output field, otherwise the database-safe qualified alias built from schema table name and drop index. Missing grouping fields are refused at execution rather than guessed. |
| `MAD/Source/MADQueryCacheAggregateFunction.h`, `MAD/Source/MADQueryCacheAggregateFunction.m`, `MAD/Source/MADQueryCacheSelectGroupKeys.h`, `MAD/Source/MADQueryCacheSelectGroupKeys.m`, `MAD/Source/MADParameters+QueryCacheAggregate.h`, `MAD/Source/MADParameters+QueryCacheAggregate.m`, `MAD/Source/MADQuery+Extras.h`, `MAD/Source/MADQuery+Extras.m` | Cache-side aggregation and group-key queries. `MADQueryCacheAggregateFunction` emits `COUNT/SUM/AVG/MIN/MAX/FIRST/LAST` over the cache table scoped by page row ids, group keys (WHERE clause) or report-wide; `MADQueryCacheSelectGroupKeys` emits `SELECT DISTINCT <column> FROM <table> WHERE ... ORDER BY ...` with dialect quoting and typed sort description. `MADParameters+QueryCacheAggregate` resolves field keys to physical cache column names and builds predicates. `MADQuery+Extras` constructs these by `MADQueryType`. |
| `MAD/Source/MADDocumentObjectDataReference.h`, `MAD/Source/MADDocumentObjectDataReference.m`, `MAD/Source/MADDocumentObjectDataReferenceBarcode.h`, `MAD/Source/MADDocumentObjectDataReferenceBarcode.m` | Element binding adapters used by the page walk. Data-field/label dynamic, aggregate, group-key and barcode references resolve from element rows to query fields (prefer `outputKey`, else dialect-qualified `<alias>.<field>`), expose formatting/decimals, and carry page/detail row id. Aggregate elements resolve their field, group level and `groupType` scope. Group-key elements resolve the query's weight-sorted group field for their level. |
| `MAD/Source/MADDocumentRenderDataSource.h`, `MAD/Source/MADDocumentRenderDataSource.m` | One shared read implementation for `MADocument` and `MADHeadlessDocument`: pins the active `MADDataResult`, supplies row/group/aggregate reads to formatter and page builder, orders data, and runs cache aggregate queries through `MADDataTableFast`. |
| `MAD/Source/MADReportPageBuilder.h`, `MAD/Source/MADReportPageBuilder.m`, `MAD/Source/MADReportExportSource.h`, `MAD/Source/MADReportExportSource.m`, `MAD/Source/MADReportExporterRegistry.h`, `MAD/Source/MADReportExporterRegistry.m`, `MAD/Source/MADPrintPageRenderer.h`, `MAD/Source/MADPrintPageRenderer.m` | Rendering consumers. `MADReportPageBuilder` is the shared page walk (sections/rows/lines/elements with optional drawing) used by PDF/HTML/HTML-flow/json-report and print; it prepares the document by sorting for the query, pinning one result, computing page bounds/trim and formatting. `MADReportExportSource` is the single column/row/value reader for data exporters: pins the published result at source creation (node-scoped when asked), yields columns in result/query order, and formats values with schema decimal scale (`stringForValue:columnKey:`), locale-independent numbers, ISO dates and NULL as empty string. `MADReportExporterRegistry` holds registered formats (`MAD/Source/MADReportExporterCSV.m`, `MAD/Source/MADReportExporterText.m`, `MAD/Source/MADReportExporterJSON.m`, `MAD/Source/MADReportExporterJSONReport.m`, `MAD/Source/MADReportExporterHTML.m`, `MAD/Source/MADReportExporterHTMLFlow.m`, `MAD/Source/MADReportExporterPDF.m`, `MAD/Source/MADReportExporterPDFCairo.m`). `MADReportFormatter` supplies page/section structure consumed by `MADPrintPageRenderer` on Apple. |

---

## 7. Source bindings, credentials and secrets

| Files | Current responsibility |
|---|---|
| `CLI/Source/Commands/MADCLIQueryCommands.m` | Defines `MADCLIBindings` (strict bindings JSON → `MADQLSourceDescriptor` map, relative paths resolved against the bindings file), `MADCLIDocumentBindings` (document sources → descriptors + query identifiers for `--against DOC`), `MADCLIQueryProvider` (`MADQLSourceConnectionProvider` + `MADQLSourceCatalog`; resolves credentials, connects lazily, reads metadata, caches `MADDatabase`/connections), and `MADCLISnapshotCatalog` (offline catalog from captured snapshots for `check`/`plan`). |
| `CLI/Source/Authoring/MADCLIAuthoringSources.h`, `CLI/Source/Authoring/MADCLIAuthoringSources.m` | `MADCLIBindingsSet` for authoring (`--bindings` optionally checked against an existing document), document source descriptors, stored-schema snapshot construction, and live metadata capture wrapper. |
| `MAD/Source/MADQL/MADQLSource.h`, `MAD/Source/MADQL/MADQLSource.m` | Descriptor parsing/validation `MADQLValidateBindingsDictionary` + `descriptorWithLogicalName:dictionary:baseURL:error:`: drivers and aliases, SQLite file vs server host/port/database/instance, transport mode/server name/trust/CA, relative path policy, unknown-field and secret-field rejection. `portableDictionary` excludes credentials and transport secrets; clients hold credentials separately in providers. |
| `CLI/Source/Credentials/MADCLICredentialSupport.h`, `CLI/Source/Credentials/MADCLICredentialSupport.m`, `CLI/Source/Credentials/MADCLICredentialCommands.m` | The one live credential resolver: turns AUTH selectors (`--store user`, `--credential-map`/`--credential-dir`, `--prompt`, `--credentials-stdin`, `--password-stdin`) into typed `MADCredential` values for all password-bearing sources before the executor opens any connection; endpoint and trust-anchor digests bind each profile to the exact source; passwords in argv are refused. Credential commands manage the user index, native provider profiles/bindings, status/list/check/remove/link/uses/rotate/disable/enable/delete/template. |
| `CLI/Source/Core/MADCLIConnectionSupport.h`, `CLI/Source/Core/MADCLIConnectionSupport.m` | Shared connection factory for a source descriptor and transport configuration application, so standalone executor, authoring commands and live capture cannot construct a weaker policy than the authorized descriptor. |
| `MADFoundation/Source/MADCredential.h`, `MADFoundation/Source/MADCredential.m`, `MADFoundation/Source/MADCredentialProvider.h`, `MADFoundation/Source/MADCredentialProvider.m`, `MADFoundation/Source/MADCredentialIndex.h`, `MADFoundation/Source/MADCredentialIndex.m`, `MADFoundation/Source/MADCredentialIndexStore.h`, `MADFoundation/Source/MADCredentialIndexStore.m`, `MADFoundation/Source/MADCredentialProfile.h`, `MADFoundation/Source/MADCredentialProfile.m`, `MADFoundation/Source/MADCredentialBinding.h`, `MADFoundation/Source/MADCredentialBinding.m`, `MADFoundation/Source/MADCredentialSecret.h`, `MADFoundation/Source/MADCredentialSecret.m`, `MADFoundation/Source/MADEndpointDescriptor.h`, `MADFoundation/Source/MADEndpointDescriptor.m`, `MADFoundation/Source/MADCredentialMapProvider.h`, `MADFoundation/Source/MADCredentialMapProvider.m`, `MADFoundation/Source/MADKeychainCredentialProvider.h`, `MADFoundation/Source/MADKeychainCredentialProvider.m`, `MADFoundation/Source/MADLinuxSecretServiceCredentialProvider.h`, `MADFoundation/Source/MADLinuxSecretServiceCredentialProvider.m`, `MADFoundation/Source/MADWindowsCredentialProvider.h`, `MADFoundation/Source/MADWindowsCredentialProvider.m`, `MADFoundation/Source/MADUnavailableCredentialProvider.h`, `MADFoundation/Source/MADUnavailableCredentialProvider.m` | Credential model, endpoint identity, index/profile/binding metadata, secret envelopes and platform providers (Keychain, libsecret, Windows Credential Manager, file/service map, explicit unavailable). Secrets never enter a source descriptor, MADQL program, bindings file or `.mad` document. |

The stored document connection row (`RptqDatabaseCredentals`, schema in
`MAD/Source/rptq/store/MADStoreSchema.m` and accessors in
`MAD/Source/rptq/autogen/RptqDatabaseCredentals.h`) records driver, host/port/
database/instance/key/URL but no username or password. `madql save` writes only
source descriptors and captured schema, never source data rows or credentials; archive
inspection in `CLI/Tests/run-sales-first-report-tests.sh` checks the saved `.mad`
for credentials, source data rows and cache tables.

---

## 8. CLI and serve integration

- **Core dispatch and contract:** `CLI/Source/main.m` parses platform arguments
  and calls `MADCLIMain`; `CLI/Source/Core/MADCLIParser.h` /
  `CLI/Source/Core/MADCLIParser.m` is the sole dispatcher. `CLI/Source/Core/MADCLIKit.h`
  / `CLI/Source/Core/MADCLIKit.m` own exit statuses, typed error envelopes,
  options, context, command specs and `MADCLICommandRegistry`. Help, capabilities,
  contract and completion derive from that registry
  (`CLI/Source/Commands/MADCLIDiscoveryCommands.m`,
  `CLI/Source/Core/MADCLIHelp.h`, `CLI/Source/Core/MADCLIHelp.m`, `CLI/Source/Core/MADCLILocalization.h`, `CLI/Source/Core/MADCLILocalization.m`).
  `CLI/Source/MADCLI.h` / `CLI/Source/MADCLI.m` hold build identity,
  `MADCLIEngineInfoDictionary`, path resolution and serve entry declaration.
- **Command groups:** Stage 1 query commands (`run`, `check`, `plan`, `demo`,
  `sources list|show|test|schema`; aliases `madql run|check|plan`) in
  `CLI/Source/Commands/MADCLIQueryCommands.m`; report commands (`inspect`,
  `schema`, `describe`, `query`, `validate`, `refresh`, `result`, `export`,
  `write`, `serve`) in `CLI/Source/Commands/MADCLIReportCommands.m`; Stage 2
  authoring in `CLI/Source/Commands/MADCLIAuthoringCommands.m` and its sibling
  command modules; credential commands in
  `CLI/Source/Credentials/MADCLICredentialCommands.m`.
- **Document/CLI plumbing:** `CLI/Source/MADCLIDocument.h`, `CLI/Source/MADCLIDocument.m` open a
  `MADocument` on Apple or `MADHeadlessDocument` elsewhere and run the same
  `MADOperationRefresh` / `MADOperationRefreshComposed` chain;
  `CLI/Source/MADCLIContainer.h`, `CLI/Source/MADCLIContainer.m` reads the `.mad` container/store header
  without modifying the source; `CLI/Source/Output/MADCLIRowOutput.h`, `CLI/Source/Output/MADCLIRowOutput.m` and
  `CLI/Source/Output/MADCLITableWriter.h`, `CLI/Source/Output/MADCLITableWriter.m` serialize `MADQueryResult` to
  table/text/CSV/JSON/NDJSON in result column order, applying declared decimal
  scale and typed encodings. `describe`/`result`/`export` read column order from
  `MADReportExportSource`/`MADQueryFull`/`orderedOutputFieldsWithError:`; the
  `mad refresh`/`result`/`export` paths use the publication receipt and
  generation pinning in `CLI/Source/Commands/MADCLIGenerations.m` and
  `CLI/Source/Commands/MADCLIPublication.m`.
- **Serve:** `CLI/Source/MADCLIServe.m` implements the newline-delimited JSON
  session protocol (`serve` command; protocol version in `Versions.yml`) over
  `CLI/Source/MADCLIDocument.m` / `MADHeadlessDocument` / `MADocument` sessions.
  It exposes document open/create/create-empty, connection apply, `describe`,
  `query`, `refresh`, `node-result`, `export`, `write`, `query-model` and the
  designer query-graph mutations, `validate-sql` / `apply-sql` through the
  `MAD/Source/sql/` compiler, `layout-model` and layout element/section
  mutations, composition authoring methods (`add-root`, `add-source`,
  `add-upstream`, `import-child`, `set-root-outputs`, `convert`), recovery
  methods, engine/document/layout info and shutdown. It also enforces session
  transport/endpoint policy, per-source credentials, pinned generations and
  save rules.
- **What serve does not expose:** the standalone MADQL parser/checker/planner/
  executor and its `mad run|check|plan` commands are not called from
  `CLI/Source/MADCLIServe.m`; the modern revision-5 persistence/authoring/
  refresh modules (`MADQLDocument*`), `madql save|emit|apply`,
  snapshot/layout interchange authoring commands and `MADCLIEditingProfile` are
  also not directly exposed by serve. Serve does expose the persistent query
  graph, SQL entry, result/cache/publication and composition execution; revision-5
  documents are handled by the one-shot CLI and native document refresh paths.

---

## 9. Tests and cross-platform source inventories

### Engine and document tests

- **Shared/Apple suites:** `MAD/MADTests/MADQLTests.m` (parsing, spans,
  diagnostics, checker, planner, SQLite source execution, composing queries,
  decimals/NULL/precision/overflow/non-finite, ordering, limits; with ports at
  `Linux/Tests/MADQLTests.m` and `Windows/Engine/Tests/MADQLTests.m`),
  `MAD/MADTests/MADQLDocumentPersistenceTests.m` (11 tests covering revision
  2/3/4 open/save preservation, transaction rollback/read-only, marker/version/
  digest/structure/canonical-text refusals, container 1.1 capabilities and
  unknown-capability refusal, canonical round-trip, apply matching/refusals,
  layout-only save, parameter hygiene, refresh publication failures and
  repeated-authoring immutable bound-statement preservation; identical copies in
  `Linux/Tests/` and `Windows/Engine/Tests/`),
  `MAD/MADTests/MADSQLParserTests.m`,
  `MAD/MADTests/MADSQLQueryCompilerTests.m`,
  `MAD/MADTests/MADQueryCacheAggregateFunctionTests.m`,
  `MAD/MADTests/MADDocumentObjectDataReferenceTests.m` and its aggregate/barcode/
  image/label-dynamic/label-static siblings,
  `MAD/MADTests/MADReportExporterTests.m`,
  `MAD/MADTests/MADRptqQueryTests.m`, `MAD/MADTests/MADQueryFullTests.m`,
  `MAD/MADTests/MADQuerySelectExpressionTests.m`,
  `MAD/MADTests/MADStoreTests.m`, `MAD/MADTests/MADStoreMigrationTests.m`,
  `MAD/MADTests/MADDocumentTests.m`, `MAD/MADTests/RptqStoreContextTests.m`,
  `MAD/MADTests/MADDesignerQueryTests.m`,
  `MAD/MADTests/MADDesignerViewerTests.m`, and
  `MAD/MADTests/MADPrintPageElementTests.m`.
- **Headless ports:** `Linux/Tests/` and `Windows/Engine/Tests/` contain
  standalone headless suites for `MADQLTests.m`, `MADSQLParserTests.m`,
  `MADSQLQueryCompilerTests.m`, `MADQueryCacheAggregateFunctionTests.m`,
  `MADDocumentObjectDataReferenceTests.m` (plus the aggregate, image and label
  suites), `MADReportExporterTests.m`, `MADPDFExportTests.m`,
  `MADHeadlessDocumentTests.m`, `MADDocumentRecoveryStoreTests.m`,
  `MADArchiveManagerTests.m`, `RptqStoreContextTests.m`, `MADRptqQueryTests.m`,
  `MADRptqDocumentSectionTests.m`, `RptqDocumentSectionEnumeratorTests.m` and
  store/element suites.
- **Windows app/client tests:** `Windows/Client/Mad.Client.Tests/MadEngineClientTests.cs`
  covers the stdio client and `mad serve`; `Windows/App/Mad.Designer.Windows.Tests/`
  covers composition graph/pane/acceptance, query model/editor, layout model,
  viewer, designer, recovery/session and smoke paths (including
  `CompositionAcceptanceTests.cs`, `DesignerAcceptanceTests.cs`,
  `ViewerAcceptanceTests.cs`, `RecoverySessionTests.cs`, `QueryModelTests.cs`,
  `LayoutModelTests.cs`, `DocumentViewModelTests.cs`, `SmokeTests.cs`).

### CLI process, contract and serve suites

- `CLI/Tests/run-cli-tests.sh`: Stage 1 process surface — discovery, demo,
  `run`/`check`/`plan` aliases, source list/show/test/schema, row formats,
  report inspect/schema/query/refresh/result/export/write, cache/publication
  integrity, credential/transport refusals, localization.
- `CLI/Tests/run-madql-document-tests.sh`: Stage 3C modern revision-5 document
  lifecycle on two SQLite sources — `run`/`check --for-save`/`save` container+
  store inspection, `validate --live`, `describe`/`query`/`inspect`, refresh/
  result multiplicity and exact decimals, HTML/CSV export, canonical emit/apply/
  re-emit, alias/reorder/predicate edits with layout preservation, destructive/
  type/source refusals, `--if-match`/conflict, changed-source refresh, report
  groups, shared `WITH` + `GROUP BY`, typed parameters and sentinel scans.
- `CLI/Tests/run-modern-payroll-tests.py`: modern revision-5 documents for the
  four payroll report families and six-source/four-level ledger — WITH vs
  nested equivalence, standalone/document result equality, exact 1,000-row
  totals, grouped reports retaining detail rows, canonical apply, relocation to
  spaces/Unicode, distributed legacy sample refresh/validate/export.
- `CLI/Tests/run-authoring-tests.sh`: Stage 2/3C offline and live authoring —
  create, snapshot capture, legacy and modern check/save/emit/apply round trips,
  non-finite refusal, layout init/check/apply/verify/preview/kinds, labels,
  sources compare/check/apply, grouped source migration, composition
  manifest/build, stale/ambiguous/unsupported/dangling refusals, structural
  apply refusal, and migrated modern positive paths.
- `CLI/Tests/run-sales-first-report-tests.sh`: deterministic Sales fixture;
  offline save/edit/layout/apply, source disconnection, zero source opens/secret
  acquisitions, archive checks for no credentials/rows/cache, canonical layout
  order, verified Windows handoff.
- `CLI/Tests/run-grouped-rendering-tests.sh`: grouped/nested/NULL-boundary
  rendering, group/report totals, page breaks, styles, visibility, locale and
  label catalogs, composed root/child layouts.
- Credential/live/output/localization suites:
  `CLI/Tests/run-credential-offline-tests.sh`,
  `CLI/Tests/run-credential-tests.sh`,
  `CLI/Tests/run-secret-service-tests.sh`,
  `CLI/Tests/run-live-tests.sh`, `CLI/Tests/run-output-tests.sh`,
  `CLI/Tests/run-localization-tests.sh`,
  `CLI/Tests/contract-conformance.py`, `CLI/Tests/LocalizationTests.m`,
  `CLI/Tests/OutputWriterTests.m`, `CLI/Tests/SecretServiceTestHelper.c`,
  `CLI/Fixtures/MADFixtureMaker.m`.
- `CLI/serve-protocol.py`: end-to-end newline-delimited JSON serve protocol
  across query-scoped layout/query-model/node-result/export, composition,
  credential/source scoping, publication and recovery sessions.
- `Linux/verify-cli.sh` runs the one-shot verbs and format digests, export
  refusals, `write --reproducible`, `CLI/Tests/run-cli-tests.sh`,
  `CLI/Tests/run-authoring-tests.sh`, `CLI/Tests/run-grouped-rendering-tests.sh`,
  `CLI/Tests/run-sales-first-report-tests.sh` and `CLI/serve-protocol.py` in the
  runtime image (plus optional live DB checks).
- `Mac/Tests/MADMacSmokeTest.m` and `Mac/build.sh` cover the native macOS app
  smoke/CLI build path; `CLI/build.sh` covers the iOS Simulator developer path.

### Source inventories

- **Apple:** `MAD/MAD.xcodeproj/project.pbxproj` lists the MAD framework and
  MAD test sources (including the MADQL and SQL files); `MAD/MAD.h` imports the
  public SQL entry headers (`MADSQLParser.h`, `MADSQLTokenizer.h`,
  `MADSQLStatement.h`, `MADSQLCompileError.h`). The CLI has no Xcode target: `CLI/build.sh` and
  `Mac/build.sh` find the `.m` sources beneath `CLI/Source/` (including the
  Authoring directory).
- **Linux:** `Linux/cmake/MADSources.cmake` and
  `Linux/cmake/MADSqlite3Sources.cmake` list framework sources (including
  `MADQLDocumentPersistence.m`, `MADQLDocumentAuthoring.m` and
  `MADQLDocumentRefresh.m`); `Linux/CMakeLists.txt` registers the headless test
  executables (including `MADQLTests`, `MADQLDocumentPersistenceTests`,
  `MADSQLParserTests`, `MADSQLQueryCompilerTests`, `MADHeadlessDocumentTests`,
  `MADDocumentRecoveryStoreTests`, `MADReportExporterTests`) and compiles the
  `.m` sources under `CLI/Source/` into `mad-cli` installed as `mad`.
  `Linux/verify-cli.sh` verifies the runtime image and the Stage 3C document
  process tests.
- **Windows:** `Windows/Engine/cmake/MADSources.cmake`,
  `Windows/Engine/cmake/MADSqlite3Sources.cmake` and
  `Windows/Engine/build.ps1` (framework build, test-name list including
  `MADQLDocumentPersistenceTests`, direct Clang CLI build to `mad.exe`) are the
  engine/CLI inventories; `Windows/Client/` and `Windows/App/` are the .NET/WPF
  consumers and tests. `Windows/Engine/Tests/` mirrors the ported headless
  suites.

---

## 10. Invariants that must survive the forthcoming compiler change

### Ordered outputs and projection order

- **Standalone MADQL:** the root's explicit `programQuery.outputs` order is the
  result column order (`MADQLExecutor` uses internal SQL aliases `o0..oN` and
  builds result columns in output order with output keys; `MADQueryResult`
  columns are ordered; CLI row writers preserve that order).
- **Revision-5 modern document:** each node's ordered public outputs
  (`RptqMADQLOutput`, `projectionMode = 1`) are the public result columns and
  layout-binding keys; internal join/filter/sort/group/child fields stay hidden.
  `describe`/`query`/`validate` use `driver: "madql"`; `apply` preserves public
  output identities across alias/reorder edits.
- **Stored composing query (legacy/current):** projection is
  `orderedOutputFieldsWithError:` (fields with non-nil `outputKey`, sorted by
  `outputIndex`, stable index meanings). A query with fields but no named
  outputs must error, not invent an order. `describe`, composition `SELECT`, node
  exports and composed export columns all rely on this order. Newly added child
  fields append after existing output indexes; existing output keys are never
  reused or renumbered.
- **Stored legacy leaf query:** there is no stored SELECT list; active fields are
  derived from layout elements, links, groups and parent-required fields, and
  ordered by the generated column alias `<queryAlias>.<schemaField>` (then field
  identifier). Keep this distinct from a modern revision-5 program output list
  and from layout left-to-right order.
- **Layout and field order:** `madql save` lays out fields/elements in the
  program's explicit output order; canonical emitted leaf fields and
  `layout init --style table` headers/data fields sort alphabetically by schema
  field name (deterministic tie-break), while compiled leaf result order is the
  alias-sorted active-field order. Sales regression
  (`CLI/Tests/run-sales-first-report-tests.sh`) pins both contracts; do not
  collapse them into one.
- **Consumer order:** `MADReportExportSource.columnKeys` is the pinned result
  table's column order (falling back to query field keys when empty), and
  `describe`/`result`/CSV/JSON/NDJSON/exporters preserve it. Group keys and
  layout elements bind by field key/output key rather than ordinal; group levels
  remain sorted by weight and map to renderer 0-based levels consistently.

### Field identity and layout binding preservation

- Persisted store rows keep stable identifiers and relationships: source
  database/schema table/schema field rows, `RptqQuery` nodes, `RptqQueryTable`
  aliases/drop indexes, `RptqQueryField` rows linked to one schema field, and
  layout elements/groups/sorts/links/predicates referencing those query fields
  and each other. `RptqStoreContext` mints identifiers above the entity's
  highest existing identifier on insert; existing objects must not be
  recreated or remapped during an edit that does not explicitly change them.
- `madql apply` preserves existing query/field/element objects: legacy apply
  replaces predicates/sort and refuses structural changes to table, alias, leaf
  fields/output keys, composing inputs/joins/output bindings before writing;
  modern revision-5 apply matches outputs by node structural key + normalized
  expression signature, preserves stable node/field/layout identities on alias
  and projection-order edits, applies predicate/join/order edits, and refuses
  source/structural/removed-referenced/incompatible-type changes with dependent
  element/group/formula IDs, and reconciles formula references from original
  tokens in the owning query scope (refusing unsafe syntax/bindings or
  unrepresentable token-form rewrites with the formula element ID). `layout apply`
  resolves all section/group/field references
  before mutation, keeps structural section rows, and rebinds elements to
  existing query fields by stable key; element/group rows are recreated (fresh
  store identifiers) and the model's element ids are interchange-local.
  `sources apply` rewrites by typed query-field identity across joins,
  predicates, sorts, groups, aggregates, parent projections, labels, barcodes
  and formula tokens; it refuses ambiguous/dangling/unsupported edits and drops
  of referenced fields before writing. Preserve this typed-identity approach in
  any lowering.
- All authoring writes are atomic and destination-oriented: build/check in
  memory or in a sibling temporary archive, then `MADCLIWriteArtifact` with
  exclusive/no-clobber semantics; `--out` never equals input; source documents
  are never modified in place. Recovery checkpoints in
  `MAD/Source/MADDocumentRecoveryStore.h` and `MAD/Source/MADDocumentRecoveryStore.m` are complete working-store
  archives in durable app storage, never the original document, results or
  credentials, and never clear pending dirty state.

### Typed decimals, exact numeric semantics and NULL

- Declared source schema precision/scale is preserved from capture/snapshot
  through store rows and result columns: `RptqDatabaseSchemaField.decimals`,
  `MADDatabaseSqlite3` declared-type parsing, `MADDataColumn`/`MADQueryColumn`
  scale, and `MADQueryStringAtScale` (pad only, never round).
- Exact numeric values are not silently converted to binary floating point:
  standalone MADQL Number values are exact decimal strings at declared scale,
  unsafe integers are strings in machine output, non-finite values are refused
  with `E_UNREPRESENTABLE`, integer outputs use strict integer parsing, and
  local comparisons refuse exact decimal/binary operands rather than compare
  lossily. Decimal aggregation (`SUM`/`AVG`/`MIN`/`MAX`) uses exact decimal
  arithmetic with precision/overflow checks (implemented in standalone
  execution by the `mad_decimal_sum`/`mad_decimal_min`/`mad_decimal_max`/
  `mad_decimal_avg` SQLite functions and `mad_decimal` collation); AVG is six
  decimal places; COUNT(*) counts rows.
- NULL is first-class and distinct from empty string, zero and missing:
  `NSNull` survives cache/result/JSON; SQL NULL is skipped by aggregates and
  yields NULL when no non-NULL input exists; outer joins preserve NULL;
  formatter comparisons treat NULL deterministically in sorted order; CSV/text
  presentation may render empty string but must not turn NULL into a value that
  changes grouping, filtering or aggregates.
- Report refresh rejects non-finite source values (`NaN`, infinity) instead of
  publishing them or coercing to NULL (`MAD/Source/MADOperationRefresh.m`), and export/data
  rendering applies the declared scale without locale-dependent separators.

### Snapshots, source validation and document/store protection

- A snapshot is versioned, non-secret metadata evidence, not authorization to
  connect: capture connects once, reads metadata only, closes, and requires a
  caller-supplied credential for password-bearing sources; unavailable metadata
  is distinguished from a known empty set (`complete`, `constraintsCaptured`,
  nullable tri-state). Snapshot loading is strict JSON parsing. Snapshots carry
  the schema field metadata (name/type/width/scale/nullability/collation) that
  `madql save` uses to create schema rows; identity and declared types are
  copied, never invented or approximated.
- Authoring validation runs before output: profile representability, binding and
  snapshot endpoint/identity checks, stale document/snapshot/bindings digests,
  ambiguous mappings, unsupported expressions, dangling layout references and
  destination conflicts all fail before any destination file is created; no
  partial artifact or partially mutated working store is claimed as success.
- Credential resolution for all password-bearing sources completes before the
  first live connection (`MADCLIResolveSourceCredentials` and
  `MADCLIAuthoringSchemasForProgram`); the standalone executor itself also
  refuses missing credentials from its provider (no anonymous fallback).
- The portable document format is protected: `MADDocumentStore` extracts each
  open into a private guts directory and converts a legacy store only on first
  open when no portable store exists; it never writes the original archive.
  `MADStore` opens existing stores read/write within supported revisions, refuses
  `user_version` above `MADStoreMaximumReadableVersion`, migrates ordinary
  stores atomically to revision 2, and writes composed documents at revision 4
  by applying revisions 3 and 4 in the same save transaction as the graph rows.
  Revision 5 is created only by the explicit transactional MADQL migration/write
  and validated marker-first; revisions 2–4 never gain extension tables or have
  their `user_version` changed by open/save/refresh/layout, and a damaged or
  unknown-version revision-5 definition is refused rather than read as legacy.
  Archive container 1.1 declares `madql-definition` and/or `query-composition`;
  unknown/missing/malformed capability records refuse before opening. Existing
  `.mad` documents (including legacy Core Data containers) must remain readable
  and writable through this store path; no compiler change may alter document
  format semantics or require rebuilding old documents.

### Composition, publication and cache generation boundaries

- A generation is a complete immutable identity (`MADDataResult.identifier`,
  `<id>.maddb` row file and `.mdcache` column map). Refresh stages into a
  pending table/map; the stable column map replacement is the commit point and
  only then are `dataTable`/`currentResult` swapped. Failed or cancelled refresh
  discards staged files and leaves the previous publication and bytes intact.
- Composed refresh executes each node once in topological order, keeps each
  child's row file separate, attaches children read-only to a scratch composer
  database, and exposes non-root results in `nodeResults` keyed by query
  identifier. The root publishes as `currentResult`; node results are installed
  only after root publication and superseded results are not silently mixed
  into a root read.
- Readers pin one generation: `MADReportExportSource` pins
  `currentResult`/the selected node result; `MADDocumentRenderDataSource` pins
  one result for the whole format/page walk; formatter cache keys include the
  generation identifier; CLI receipts (`generation.json`) validate retained maps
  and definition fingerprints and fail closed rather than substituting a newer
  generation; session-only previews stay in private session caches and never
  overwrite the saved document's publication. Parameterized documents use strict
  receipt version 2: normalized definition digest, parameter declaration digest,
  keyed value fingerprint (no plaintext values) and source identities must all
  match for a cached read/export or preview promotion; otherwise fail closed with
  `E_GENERATION`. `publish`/`save`/`refresh` remain distinct operations with
  their existing ownership rules.

### Existing runtime contracts

- `MADDocumentDataProtocol`, `MADDocumentRenderProtocol`,
  `MADDocumentTransportConfiguration`, `MADDocumentSessionConnectionConfiguration`,
  `MADDocumentSessionCacheConfiguration`, the `MADDatabase`/driver protocol
  surface (including dialect quoting and `newSafeLiteral:onConnection:`), the
  exporter registry and `MADQueryResult` machine encodings are public/shared
  contracts already consumed by the app, CLI, serve, Linux and Windows. A new
  MADQL implementation should lower into these contracts rather than fork
  document refresh, cache publication or rendering.
- CLI command contract version 2 and serve protocol version 2 (as exposed by
  `MADCLIKit`, `MADCLI`, `CLI/Source/MADCLIServe.m`, `Versions.yml`) and the
  current SQL-entry behavior used by the designers and serve remain protected
  unless an intentional, documented interface change updates all consumers and
  tests. Stage 3C adds the revision-5 MADQL persistence, container capability
  and parameter-identity contracts without changing the command-contract version;
  final publication-service integration updates the inventory rows above.

### Stage 3D additions (direct joins, compounds, expressions, language version 2)

- **AST/parser/printer (`MADQLStatement.h/.m`)** carries compound query nodes
  (`isSetQuery`, `setOperation`, `setLeft`/`setRight`), scalar function and
  `CAST` expression kinds, remainder `%` and contextual words; precedence and
  canonical parentheses follow `docs/developers/madql-spec.md` §0.1.1.
- **Binder (`MADQLBinding.h/.m`)** binds compound operands recursively, creates
  `MADQLBoundNodeKindSetOperation`, reconciles positional common types, exposes
  hidden keys through plan `internalColumns`, resolves unqualified SQL
  Server/PostgreSQL default-schema catalog names, and validates final compound
  ORDER/REPORT keys against visible outputs.
- **Executor (`MADQLExecutor.m`)** registers exact scalar/text/CAST/remainder
  SQLite UDFs on the private workspace, forces local evaluation for those
  expressions, and executes set operations with typed materialized operand
  tables, exact decimal collation, bounded budgets/cancellation and existing
  streaming result handling. `MADQLDecimalFormatNumber` normalizes exact zero
  at every declared scale for GNUstep parity.
- **Persistence (`MADQLDocumentPersistence.h/.m`)** adds language version 2
  (`MADQLDocumentLanguageVersionExtended`) with
  `RptqMADQLQueryExtension`/`RptqMADQLExpressionExtension`, version-aware read
  validation and capability `madql-extended`; baseline programs stay version 1.
  Authoring (`MADQLDocumentAuthoring.m`) adds `/s0`/`/s1` structural keys and
  node-key-wrapped compound signatures.
- **CLI (`CLI/Source/...`)** exposes the capability, resolves MADQL document
  source identifiers for refresh and `credentials template`, accepts explicit
  transport policy on `credentials template`, and preserves session-only
  behavior for invocation transport overrides.
- Design record and formula boundary: `MADQL_STAGE3D.md`.
