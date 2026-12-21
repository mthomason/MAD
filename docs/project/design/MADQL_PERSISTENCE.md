# MADQL document persistence and round-trip

**Status:** internal design and Stage 3B/3B.1 findings record, with the Stage 3C
revision-5 implementation recorded in §7–9. Sections 1–5 describe the historical
representable editing-profile subset, the gaps and the design analysis;
§7–9 record the implemented schema, reader-first validation, canonical text,
parameters, receipt identity and resolved decisions. The public CLI and format
contracts are reconciled in `docs/developers/madql-spec.md`, `cli.md`,
`cli-spec.md`, `02-container.md`, `03-store.md` and `07-normative.md`.

**Baselines:** Stage 3B on `feat/madql-stage3b` at `31cfb8be4` (Stage 3A merged
as `feat/madql-select`, PR #113); Stage 3B.1 persistence review on
`stage3b1/persistence` at `f28951bf8`. Internal records under `docs/project/`
are excluded from the published documentation site.

---

## 1. What is persisted today

Two independent frontends exist and must not be conflated:

- **Standalone candidate-2 MADQL** (`MAD/Source/MADQL/MADQLStatement.*`,
  `MADQLBinding.*`, `MADQLExecutor.*`) parses, binds, plans and executes
  candidate-2 statements into a typed `MADQueryResult`. It never writes a
  `.mad` document or a report cache.
- **Legacy editing profile** (`CLI/Source/Authoring/MADCLIEditingProfile.*`,
  `MAD/Source/MADQL/MADQLProgram.*`, `MADQLCheck.*`) accepts the historical
  `MADQL 1;` grammar only for `check --for-save`, `madql save`,
  `madql emit` and `madql apply` (aliases of the same shared implementation).
  Candidate-2 text beginning with `SELECT`, `WITH` or `PARAMETER` is refused
  by all three commands and `check --for-save` with
  `E_UNREPRESENTABLE · document_capability` (exit 6) before binding data,
  acquiring credentials or creating a destination. This refusal remains
  intentional until the store extension below exists and is approved.

The portable store is the hand-written SQLite definition plus the
materialized result cache; only the definition is persisted in the saved
document. Its base revision is 2 (`MADStoreCurrentVersion`), a composed
document is written at revision 4 (`MADStoreMaximumReadableVersion`), and
revision 3 adds query `name`, document `rootQuery`, table `upstreamQuery`,
field `outputIndex`/`outputKey`, while revision 4 adds per-node layout section
ownership (`ownerQuery`). A store with a `user_version` above the reader's
maximum is refused before schema creation, journal mode or any migration write
(`MAD/Source/rptq/store/MADStore.m`).

### 1.1 Current representable subset

The legacy editing profile lowers a program into the existing query graph:

- source declarations (one `RptqDatabase`/credential-endpoint row and captured
  schema rows per used source), no secrets or data rows;
- leaves reading exactly one captured table and projecting every captured
  field once (schema-field-name canonical order), optional AND-ed predicates
  (`field operator field|string|integer`) and at most one ordering; a stored
  leaf must cover every captured schema field exactly once or `emit` refuses
  (it may not silently emit a partial leaf);
- composing queries over declared child queries, each child consumed once,
  one equality `ON` per joined input, `INNER`/`LEFT`/`RIGHT`/`FULL` (stored
  `EQUI` reads as inner; `NATURAL`/`CROSS` refused), ordered output keys with
  aliases and subset projections, optional AND-ed predicates over child output
  keys (including non-projected fields) and at most one ordering;
- predicate literals: the document stores only the decoded string and later
  quotes it from the left field's type. A value compared to a numeric-typed
  left field must therefore be a safe SQL numeric literal (`[+-]?` ASCII
  digits with an optional decimal point; no whitespace, exponents, quotes or
  SQL syntax); anything else is `E_UNREPRESENTABLE` on save/check/apply and
  `emit`, because injecting it unquoted would change the predicate or turn it
  into SQL. Non-numeric left fields always emit a single-quoted literal, even
  when the value looks like a number. String literals containing a backslash
  remain refused;
- composing field-to-field joins and predicates follow the standalone
  checker's local-comparison policy: integer/boolean pairs and
  text/date/time/timestamp pairs are representable; any comparison involving
  an exact decimal/`Number`, `Double`, float or binary field, or mismatched
  categories, is refused (`E_UNREPRESENTABLE` in the profile, `E_TYPE` in
  `check --for-save`). Leaf field-to-field predicates remain driver
  comparisons;
- one `ROOT`; several queries require a composing root, one query must be a
  leaf; queries outside the root closure are preserved as viewable nodes;
- `madql save` generates a table layout in the root's written output order;
  `madql emit` writes canonical `MADQL 1;` text in dependency order;
  `madql apply` replaces predicates and the single sort on existing queries
  while preserving query/field/layout/section/group/source identities and
  `sqlSourceText`, refusing structural changes, unmatched queries, a changed
  leaf source binding, stale `--if-match`, existing destinations and
  `--out == --against`.

Refused as outside the profile: aggregates, `GROUP BY`, multiple orderings,
leaf input count other than one or links on a leaf, leaf output aliases,
partial leaf projections, repeated composing input aliases or the same child
query twice, join graphs not reducible to one equality per input, duplicate
source declarations, undeclared leaf sources, unused source declarations,
left-hand literal predicates, string literals containing a backslash,
unsupported stored join kinds and ambiguous child field lineage.

### 1.2 Current limitations confirmed in Stage 3B

- **Predicate storage is a string, not a typed expression.** A stored
  `RptqQueryPredicate` is one AND-ed comparison whose left side is a schema
  field and whose right side is either another field or one raw string value
  (`rightFieldID`/`rigthFieldID`); type/quoting/collation decisions are made
  later from the left field's driver type. It cannot represent OR/NOT,
  nesting, `IS NULL`, `IN`, `BETWEEN`, `LIKE`, expressions, `NULL`/`BOOLEAN`
  literals, exact decimal scale metadata, temporal semantics or parameter
  references. The store/designer also allow a value on the left side; the
  legacy profile cannot express that form. The profile's numeric-literal
  validation prevents a string value from escaping the unquoted numeric SQL
  slot, but the literal's parsed kind (integer vs string) is still lost.
  SQLite's declared `DATE`/`DATETIME`/unknown types map to `MADDataTypeNumber`
  (`MADDatabaseSqlite3 +dataTypeForNativeType:`), so a date-looking literal
  on such a SQLite column is refused rather than silently evaluated as
  arithmetic; a snapshot declaring a true `Date`/`DateTime`/`TimeStamp` type
  quotes the literal as text. This driver type-mapping gap is separate from
  the store extension and needs its own review.
- **Leaf projection is not a stored SELECT list.** A leaf's generated SQL is
  the active-plus-required field set derived from layout elements, groups,
  links and parent requirements, ordered by generated `<queryAlias>.<field>`
  aliases. `RptqQueryField.outputKey`/`outputIndex` are ignored by the leaf
  compiler. Ordered outputs, output aliases and subset projections at a leaf
  therefore have no persistent representation; layout elements may bind to any
  leaf field.
- **Composing child field identity is lossy.** A parent query field references
  the underlying `RptqDatabaseSchemaField`, not the child output row. Two
  child outputs that originate from the same schema field cannot be
  distinguished by the parent; the runtime's `logicalKeyForField:` chooses a
  matching output by schema field and can silently read the wrong child
  column. The profile now refuses a parent that consumes such a child.
- **A stored join is an unordered graph edge**, one equality per link with a
  `MADLinkType`. There is no stored join tree, parenthesization, multi-term
  `ON`, composite-key grouping, join on expressions, `NATURAL`/`CROSS`/`USING`
  or source-local multi-table leaf join. Composite links are not reducible by
  emit/apply; self-joining the same query instance is not executable because
  the composing resolver addresses an attached child by query identity and
  renders the same table reference for both aliases (now refused).
- **Sorting is a single field row** (`RptqQuerySort` field + direction), with
  no multiple keys, expressions, output aliases, collation or
  `NULLS FIRST/LAST`. `ORDER BY` is emitted/applied, but document refresh
  order is determined by the report/group sort path and is not guaranteed by
  this stored sort (see `docs/developers/madql-spec.md` §6.4).
- **Grouping/aggregation belong to the layout model, not the query.** Store
  `RptqQueryGroup` rows own group header/footer sections and weights;
  aggregates are layout elements evaluated over the materialized cache. There
  is no stored `GROUP BY`/`HAVING`, `DISTINCT`, aggregate expression or output
  type, and no query-level aggregate result schema.
- **Nested queries/WITH have no lexical scope storage.** All stored queries
  are flat document nodes with optional names and upstream relationships.
  There is no representation of derived table scopes, CTE definitions,
  shadowing, `WITH` reuse, `SELECT *` expansion metadata, or ordered
  `WITH`-definition text.
- **Parameter declarations are absent from the document store.** No store
  table records declarations, types, precision/scale/nullability, defaults, or
  parameter references. The candidate-2 model defines program-level
  `MADQLParameterDeclaration` and typed runtime values are implemented for
  standalone execution (Stage 3B), while the Stage 2 editing profile refuses a
  program with declarations as unrepresented (`E_UNREPRESENTABLE ·
  document_capability`) because the document cannot preserve them losslessly.
- **Source names and qualification are partially derived.** `RptqDatabase`
  stores endpoints/credentials and `RptqDatabaseSchemaTable` stores one name
  string; the logical source symbol is reconstructed from leaf query names or
  the document filename stem, and schema-qualified snapshot table names are
  collapsed to their last component in `addSource:`. Two same-named tables
  across schemas cannot be preserved losslessly. Unnamed multi-query and
  duplicate query-name documents are not cleanly matched by `apply`'s symbol
  lookup even though `emit` generates `q<id>`/suffix symbols.
- **Presentation vs definition are separate and must stay separate.** Layout
  elements, groups, fields and sections use stable store identifiers; the
  layout interchange keys elements by output key or `<alias>.<field>`. Any new
  persistence must preserve those identities, not rebuild a layout from a
  program.

---

## 2. Gap analysis for lossless candidate-2 persistence

The following candidate-2 constructs cannot be represented by the current
rows. Each requires an explicit persisted representation and execution
semantics; none may be approximated by a legacy row or silently dropped.

| Candidate-2 area | Current store gap | Required representation |
|---|---|---|
| Predicates and expressions | One left-field comparison with a raw string right value; AND only; no typed literal/scale; no NULL/OR/NOT/IN/BETWEEN/LIKE/CASE/COALESCE/arithmetic | Ordered expression tree (see §3) preserving literal kind, exact decimal text/scale, boolean, NULL, temporal kind/timezone, operator, case/coalesce branches, and parameter references |
| Ordered projections and output aliases | Leaf SELECT list is layout-derived; `outputKey` ignored for leaves; composing copy loses child output identity | Per-query ordered select-item rows with explicit output key/alias and a stored output-order/projection contract; stable identity for each projected field |
| Subset projections | Leaf always exposes all schema fields to layout/consumers; no public/private distinction | Stored public projection (ordered outputs) plus internal fields for joins/filters; explicit projection-mode opt-in/migration so old documents keep active-plus-required behavior; layout binding rules and refusal for references to hidden fields |
| JOIN identity and kinds | Graph edge (left field, right field, `MADLinkType`) with one equality; trivial address of child by query identity | Stored relation tree with parenthesized join nodes, join kind, arbitrary ON expression, alias/instance identity (allowing self-join of the same query under distinct instances), ordered left/right operands, explicit `NATURAL`/`CROSS`/`USING` or refusal; leaf joins over multiple tables |
| Sorting | One field + direction; refresh ignores it | Ordered order-key rows (expressions/aliases/refs, direction, `NULLS FIRST/LAST`, collation if supported), connected to SQL/local ordering and cache sort semantics; separate `REPORT GROUP BY` presentation metadata |
| Aggregates, `GROUP BY`, `HAVING`, `DISTINCT` | Layout-only aggregation over cache; no query grouping/aggregate outputs | Query-level group-by and having expression trees, aggregate select items (`COUNT`/`SUM`/`MIN`/`MAX`/`AVG`, `*`, `DISTINCT`) and output types; execution through exact decimal/local aggregation rules; layout group bands remain presentation and are not silently invented/removed |
| Nested queries and `WITH` | Flat global query graph only | Scoped query AST/plan nodes (derived relations, CTE definitions, scope parent/ordering, effective aliases, node IDs), canonical order, and lowering to the existing materialization/composition execution path |
| Fields and layout identity | Layout binds `RptqQueryField` rows; parent field lineage collapses to schema field | Persistent mapping between program outputs/internal fields and stable query-field rows (or new field entities) with identity preserved by ID across edits; layout/interchange keys validated; changes that would orphan layout references refused or explicitly remapped |
| Source binding identity | Logical source name derived from leaf names/filename; table qualification collapsed | Program-level source declarations referencing non-secret `RptqDatabase` rows by stable ID and canonical logical name; qualified table-path components preserved (including quoted flags); endpoints/credentials stay in existing external store/provider boundaries |

Additional round-trip gaps to close: canonical identifier spelling (quoted vs
bare), explicit `AS` vs bare select aliases, `distinct` and select-item kinds
(`*`/qualified `*`), explicit parentheses in join trees, `NULLS LAST`
presence, `REPORT GROUP BY` keys, parameter declaration order/names/types, and
query-node identity. Spans, comments and whitespace are presentation, not
definition, and are not required to round-trip byte-for-byte; the canonical
printer (`MADQLCanonicalTextForStatement`) already defines the semantic
normal form.

---

## 3. Versioned store extension proposal

The extension must be additive and reader-first: old unmodified documents stay
readable, a document carrying the new definition is refused by older builds
before any write, and the existing materialized result/cache and layout
contracts are reused rather than forked.

### 3.1 Revision and constants

Add store revision **5** as the MADQL-definition revision, separate from the
present meanings:

- `MADStoreCurrentVersion` remains 2 for ordinary reports until an explicit
  migration policy says otherwise.
- Introduce explicit `MADStoreCompositionVersion = 4` and
  `MADStoreMADQLVersion = 5`; `MADStoreMaximumReadableVersion = 5`.
- `applyCompositionMigrationWithError:` currently stamps up to
  `MADStoreMaximumReadableVersion`; it must target the composition revision
  (4) explicitly so composed documents do not accidentally claim revision 5.
- Revision 5 is created by the persistence writer's transactional block
  (`MADQLDocumentPersistence` → `performMADQLTransaction:` with the definition
  block), which creates the extension tables, writes the program marker and
  validates the tree before stamping `user_version = 5` in the same transaction.
  `applyMADQLMigrationWithError:` verifies an existing revision-5 store and
  refuses to stamp a legacy store without a program marker, because such a
  store could never reopen; a failed write rolls back and leaves the previous
  revision and archive intact.

Reader-first refusal already occurs in `MADStore` before journal mode, schema
creation or migration when `storedVersion > maxReadable`; keep that order and
add a test that a revision above the supported maximum is rejected with
`MADStoreErrorUnsupportedVersion` and no bytes changed. Reject a revision-5
store whose extension marker is missing, partial or carries an unsupported
program format/language version explicitly; never fall back to treating it as
a legacy graph.

**Table-creation gate.** Today `createSchemaSQL` creates every entity table
regardless of `user_version` (only attributes/relationships are gated by
`introducedInVersion`). New extension tables must either be entity-version
gated or created only by the explicit migration/write path. Opening a legacy
document must not add empty revision-5 tables or mutate its archive; when the
document is later written for another unrelated edit, the extension stays
absent and the store revision stays unchanged.

### 3.2 Relational sketch (names require approval)

A normalized tree is preferred over storing raw program text alone, so
semantic identity, validation and field/layout mapping stay queryable and
canonical text can always be regenerated. The sketch is conceptual; final
table/column names and the exact foreign-key layout are a store change.

- `RptqMADQLProgram` (one row per document): identifier, `formatVersion`,
  `languageVersion`, canonical-definition digest, root query-node reference,
  optional declaration/source ordering metadata. This is the explicit marker
  that the document carries a candidate-2 definition.
- `RptqMADQLSource` (ordered): program, ordinal, canonical logical source name
  (decoded + quoted flag) and `RptqDatabase` reference. Endpoints and
  credential metadata remain in `RptqDatabase`/`RptqDatabaseCredentals` (no
  secrets in the extension).
- `RptqMADQLParameter` (ordered): program, ordinal, decoded name + quoted flag,
  closed type-kind enum (`Integer`, `Decimal`, `Text`, `Boolean`, `Date`,
  `Time`, `Timestamp`, `Timestamptz`), precision, scale, nullable.
- `RptqMADQLQueryNode`: stable node ID (`q0`/UUID-style or explicit ID),
  program, lexical parent/scope, node kind (leaf, derived, composing, WITH
  definition), `distinct`, existing `RptqQuery` identity when lowered,
  optional name/alias.
- `RptqMADQLSelectItem` (ordered): node, ordinal, kind (`*`, qualified `*`,
  expression), expression reference, alias text + quoted flag + explicit-`AS`
  flag, public output key and stable projected-field identity when exposed.
- `RptqMADQLRelation`: node, ordinal/parent relation, kind (table / derived /
  join), table path components (each decoded text + quoted flag), source
  reference, effective alias, explicit-alias flag, left/right relation
  references, join type, ON expression reference, explicit-parentheses flag.
- `RptqMADQLExpression`: node/owner, role (select item, WHERE, GROUP BY,
  HAVING, ON, ORDER BY, CASE branch, COALESCE argument), parent expression +
  ordinal, kind/operator, aggregate kind/distinct/star, reference path/component
  bindings, parameter reference, literal kind/text/boolean (exact decimal text
  preserved; no lossy numeric conversion), child references. A single
  parent/ordinal tree covers arbitrary nesting and preserves evaluation order.
- `RptqMADQLOrderKey` (ordered): node, ordinal, kind (row ordering vs
  `REPORT GROUP BY`), key reference/expression, direction, nulls placement,
  explicit-nulls flag.
- Mapping rows from select items/query nodes to existing `RptqQueryField`
  and/or `RptqQuery` rows so layout elements, groups, aggregates, barcodes and
  formulas keep their references. Where a new field is needed, allocate a
  stable field row; never regenerate the layout. Identity migration follows
  the typed-identity approach used by `sources apply`: restructure/refuse
  before writing, preserve surviving IDs, and refuse an ambiguous mapping.

Do not store runtime parameter values, credentials, connection strings with
passwords, or result rows in these tables. Store canonical definition data
only. If a canonical source text is also retained for provenance it must be
clearly secondary to the structured tree, validated on read, and regenerated
by the canonical printer (no second semantics source).

### 3.3 Reader-first refusal and migration path

1. Old builds encounter `user_version = 5 > maxReadable = 4` and refuse to
   open before any write. The document archive remains untouched.
2. New builds read 2–4 exactly as today. A document with no extension marker
   is a legacy document; no extension tables are added on open.
3. Saving a candidate-2 definition explicitly writes the extension plus its
   `RptqQuery`/`RptqQueryField` identity bridge and advances to revision 5 in
   one transaction, using staged-file atomic replacement and readback
   verification. A failure leaves the previous revision/document intact.
4. Reading revision 5 validates the marker, version pair, tree integrity,
   references, source/field/layout mappings and parameter declarations before
   returning a model. Unknown `formatVersion`/`languageVersion` is an explicit
   refusal, never a guess.
5. Layout-only edits (`layout apply`), source-migration plans, predicates/sort
   edits or other existing commands that rewrite a revision-5 document must
   preserve the extension rows or perform an explicit validated update; they
   must refuse rather than silently drop or reinterpret the program.
6. Existing legacy documents stay on their graph representation. An opt-in
   migration can materialize a candidate-2 definition later only with explicit
   identity mapping and refusal of shapes that cannot be represented; there is
   no automatic lossy conversion in either direction.

### 3.4 Parameter persistence boundaries

Typed runtime parameters are a distinct concept from data-source bindings and
credentials:

- **Persisted:** declaration-only rows (`RptqMADQLParameter`): canonical name,
  closed type with precision/scale/nullability, program scope and ordinal,
  and references from expressions. The typed AST/printer must preserve
  declaration order and canonical spelling. If typed defaults are added later,
  store them as typed literal values with the same exact representation rules,
  never as connection or credential data.
- **Never persisted in `.mad`, recovery snapshots, publication caches or logs:**
  supplied parameter values, runtime bindings, credential secrets, and
  transient parameter overrides. Parameter values remain in the caller's
  invocation/session memory (CLI `--param`/`--params`, serve session, app
  refresh dialog) with their own lifetime and cancellation cleanup.
- **Distinct identity and policy:** parameter names/types/availability are
  validated before acquiring credentials or connecting. Missing, unknown,
  duplicate, mismatched and out-of-range parameter values fail actionably
  (`E_BINDING` / `E_TYPE` / `E_UNREPRESENTABLE` in standalone execution today;
  document persistence refuses declarations itself) without falling back to
  credentials or source bindings.
  Binding files remain non-secret endpoint configuration; credential providers
  remain the only secret holders. A parameter-looking value is not a
  credential and a credential is never a parameter.
- **Publication identity:** a published result must record the declaration
  digest and an opaque fingerprint of the effective typed parameter values
  (for example a salted/exact SHA-256 over canonical typed values plus
  declaration identity), not plaintext secrets. Re-verification compares the
  fingerprint; diagnostics name parameters and positions, not values.
  Session previews with overrides stay private until an explicit save/refresh
  with the same definition and parameters promotes them.

---

## 4. Round-trip semantics and refusal policy

For any shape admitted by the persistence writer, the semantic round-trip is:

1. parse candidate-2 text with the shared parser;
2. validate structure, sources, fields/types and layout/field bindings;
3. write the structured definition and identity bridge atomically;
4. reopen/reload and validate the same model and version pair;
5. emit canonical text with the shared printer;
6. execute/produce results.

The invariant is semantic identity: same sources and source identities,
queries/scopes/node order, select items/aliases/output order/types, expression
trees/literal kinds and exact values/scales, join tree/kinds/ON expressions,
ordering key order/directions/nulls placement and `REPORT GROUP BY` metadata,
parameter declarations and references, and stable field/layout references.
For a deterministic source, executed columns (keys, names, order, types,
encoding, scale) and rows (including NULL and exact decimals) must match
exactly. Canonical text must reparse and emit byte-for-byte the same
normalized program.

Refusals follow the existing repository policy:

- Validate before credentials, source connections, document mutation or
  destination creation. A refused save/apply/emit writes no output and leaves
  its input and any previous publication byte-for-byte unchanged.
- Unsupported constructs are refused with an actionable coded diagnostic
  (`E_UNREPRESENTABLE`/`E_UNSUPPORTED`, reason, query/field/node, byte span)
  rather than approximated, dropped, coerced or mapped to a different join
  kind/alias/literal type. Never manufacture equivalence by dropping clauses,
  discarding aliases, changing join types, inventing fields or rebuilding a
  layout.
- Preserve untouched query/field/layout/group/section/source identities and
  metadata across edits; structural changes are refused or explicitly mapped
  with validated identity preservation.
- Keep the explicit candidate-2 refusal
  (`E_UNREPRESENTABLE · document_capability`) until the extension is approved,
  written and read-validated; then switch supported shapes to lossless
  persistence and keep the same refusal style for shapes not yet supported.

---

## 5. Localized corrections made in Stage 3B

These are verified defects in the current legacy editing-profile transformation
and were fixed in `CLI/Source/Authoring/MADCLIEditingProfile.m` with regression
coverage in `CLI/Tests/run-authoring-tests.sh` and
`CLI/Tests/run-sales-first-report-tests.sh`:

- **Left-hand literal predicates were silently dropped by `emit`.** A stored
  `RptqQueryPredicate` with a value on the left and a field on the right made
  `emit` omit the predicate entirely; applying that text produced a different
  query graph (`diff` showed a removed predicate). `emit` now refuses with
  `E_UNREPRESENTABLE` before producing text; predicate emission also refuses
  an absent right operand, an unknown operator, and fields from outside the
  query, and uses the same emitted table alias as `FROM` for `WHERE`/`ORDER BY`.
- **Leaf output aliases were emitted as text the profile rejects.** A leaf
  field with a stored `outputKey` differing from its schema field name caused
  `emit` to produce `field AS key`, which `check --for-save` and `apply`
  refused. `emit` now refuses the leaf rename directly; post-parse
  schema-independent profile validation also guards emitted text.
- **Applying a program that changed `ROOT` silently kept the stored root.**
  `madql apply` accepted a program naming a different existing composing query
  as `ROOT`, wrote an identical document and left the old root in place. Apply
  now refuses with `E_UNSUPPORTED`; it also refuses a leaf/composing kind
  change for a matched query.
- **Self-joining the same composing input query was accepted by `save` and
  `check --for-save`.** Two aliases for the same child query built a document
  whose refresh failed (`ambiguous column name` via the shared attached table)
  because the composing resolver addresses children by query identity and
  ignores table-table alias instances. All profile validations now refuse a
  repeated input query name with `E_UNREPRESENTABLE`.
- **A composing child with duplicate schema-field lineage produced wrong
  parent results.** Saving a parent that consumed a child projecting the same
  schema field twice under two output keys succeeded and refresh resolved both
  parent outputs to one child output (while `emit` refused). Save/check/apply
  now compute output lineage and refuse a parent input whose child outputs
  share one stored schema field.
- **Undeclared, duplicate and unused `SOURCE` declarations were mishandled by
  `save`.** An undeclared leaf source bypassed schema validation and failed
  later with `E_LAYOUT`; duplicate declarations and an unused declaration
  before the used source failed layout or wrote an unreferenced database row.
  The profile now refuses undeclared sources (`E_BINDING`), duplicate
  declarations (`E_SYNTAX`) and unused declarations (`E_UNREPRESENTABLE`)
  before bindings, schema capture, build or output.
- **Build order and apply join canon had hash-order reliance.** Composing
  query table fields and non-root structural sections are now built in program
  order; apply canonicalizes stored links by identifier and input traversal
  order the same way `emit` does, so an emitted join tree can be re-applied
  deterministically.

Not changed in this workstream: issues outside `CLI/Source/Authoring/**` such
as `MADQueryFull`'s composing resolver addressing child instances by query
identifier only (mitigated here by refusal), `MADCLIQueryCommands` hard-coding
`E_UNREPRESENTABLE` for non-structural legacy `check --for-save` diagnostics,
and `createSchemaSQL` creating new tables independently of store revision are
recorded here for the primary agent/store owner.

---

## 6. What the next stage needs

> **Stage 3C status note (2026-12-16):** items 1, 2, 3, 6 and 7 below were
> implemented and recorded in §7–9 (revision-5 schema/validation, candidate-2
> persistence and authoring, projection mode/stable field identity, verification
> matrix, and public documentation reconciliation); item 4's parameter-bounded
> execution, exact decimals, joins, grouping and nested/`WITH` scopes are
> implemented for the supported candidate-2 constructs (see §8 for remaining
> live-driver/performance verification). Item 5 (retirement of the legacy
> `MADQL 1;` frontend) remains a future product decision. The text below is
> retained as the Stage 3B.1 pre-implementation record.

1. **Approve and implement the store revision change** in
   `MAD/Source/rptq/store/` (`MADStoreSchema`, `MADStore`, `RptqStoreContext`):
   separate composition/MADQL version constants, version-gated creation of
   revision-5 tables, contiguous transactional migration, reader-first
   refusal tests, and write paths that preserve extension rows.
2. **Implement the candidate-2 persistence adapter** in the shared engine:
   parse → validate → map the structured AST into revision-5 rows plus the
   existing `RptqQuery`/`RptqQueryField` identity bridge; reload → validate
   versions/references/mappings → reconstruct the AST → canonical
   `MADQLCanonicalTextForStatement`. Do not introduce a second execution path;
   lower/execute through the existing refresh/cache/publication contracts with
   the semantics of the new expression/join/group/sort/parameter features.
3. **Decide and implement leaf projection mode and field identity**: ordered
   public outputs with optional hidden internal fields, opt-in per query with
   deliberate migration for existing documents, layout/interchange validation
   against the public schema, and refusal of orphaned references.
4. **Complete candidate-2 runtime work required by persistence**: typed
   runtime parameter binding and CLI/serve surfaces, exact literal/scale and
   temporal semantics, local/source join expression evaluation, ordering
   semantics including `NULLS`, aggregates/`GROUP BY`/`HAVING`/`DISTINCT`, and
   nested/`WITH` scopes. Persistence without execution semantics must continue
   to refuse.
5. **Migrate and remove the temporary legacy frontend** only after candidate-2
   save/emit/apply covers the documented shapes and existing authoring tests
   are migrated to assert the new contracts; keep explicit refusal behavior
   for unsupported shapes in the meantime.
6. **Add the persistence verification matrix**: migration 1/2/3/4→5 and
   rollback, old-reader refusal of revision 5, missing/partial/unknown
   extension refusal, layout identity preservation across edits, semantic
   round-trip oracle (columns/order/types/NULL/exact decimals/parameters),
   refusal no-side-effect checks, credential/parameter archive scans, and
   cross-driver collation/type evidence before claiming live parity.
7. **Reconcile public documentation and translations** (`madql-spec.md`, CLI
   pages and the five translations) once the implemented persistence contract
   and any CLI surface changes are approved.

Remaining decisions that need explicit approval before coding the store
change: revision/constant naming and table/column schema; whether canonical
program text is retained as provenance alongside the structured tree; whether
leaf projection mode is a per-query flag or a document-level revision
property; how multi-schema table qualification is stored; the publication
fingerprint policy for non-secret vs sensitive parameter values; and the
timeline for retiring the legacy `MADQL 1;` editing frontend.

## 6. Stage 3B.1 supporting fixes and verified contract matrix

### 6.1 Localized corrections made in Stage 3B.1

These defects were found while reviewing the Stage 3B editing-profile
corrections and fixed in `CLI/Source/Authoring/MADCLIEditingProfile.m`, with
durable regression coverage in `CLI/Tests/run-authoring-tests.sh` (and the
existing sales/grouped suites):

- **`madql apply` accepted a swapped leaf source binding.** A program whose
  two leaves exchanged their declared `SOURCE` symbols was accepted whenever
  both logical source names existed in the document and the schemas matched;
  the stored databases stayed with the original leaf queries, so the applied
  program described different source bindings than the document executes.
  Apply now derives each leaf's stored source name exactly as
  `MADCLISourceDescriptorsForDocument` and `emit` do (leaf query name in a
  composition, document filename stem for a single unnamed leaf) and refuses a
  leaf whose program source symbol differs with `E_UNSUPPORTED` before any
  mutation or destination creation.
- **A string value on a numeric-typed predicate field became raw SQL.** The
  stored predicate chooses numeric vs quoted SQL from the left field type and
  inserts numeric values unquoted. A program such as
  `WHERE id >= '0 OR 1=1'` on an integer field passed `check --for-save`,
  saved, and refreshed with every row; a value equal to a column name could
  bind as an identifier, and a non-numeric value produced a driver error.
  Schema-dependent validation now requires a safe numeric literal
  (`[+-]?` ASCII digits with an optional decimal point) for every literal on
  a numeric-typed left field (`save`, `check --for-save --snapshot`, `apply`
  and `emit`), and `emit` refuses a stored unsafe value with
  `E_UNREPRESENTABLE`. Emission now chooses quoting from the left field's
  type: numeric fields emit integer-shaped values unquoted and other numeric
  spellings single-quoted (MADQL 1 has integer tokens only), while non-numeric
  fields always emit a quoted literal even when the value looks numeric.
- **Save/apply accepted composing local comparisons `check --for-save` refuses
  with `E_TYPE`.** Field-to-field composing joins and predicates comparing
  exact decimal/`Number`/float/double/binary fields or mismatched categories
  were accepted by `save` and `emit` even though the standalone checker
  rejects them as lossy. The profile now applies the same kind policy in
  schema-dependent diagnostics and emission validation (`E_UNREPRESENTABLE`),
  so save, check, apply and emit agree; leaf field-to-field predicates remain
  driver comparisons.
- **`emit` could emit a partial leaf projection.** A stored leaf whose field
  rows did not cover the captured schema table exactly once produced text
  that apply/save later refused. `emit` now verifies the stored leaf field set
  matches the schema table's fields (by name, each once) and refuses with
  `E_UNREPRESENTABLE` instead of emitting a different query.
- **Document diff ordering was nondeterministic for same-left-field
  predicates and links.** `MADCLIDiffCommands` sorted predicates and links only
  by their left field key, so two equivalent predicates on the same field
  (for example `order_id >= 10` and `order_id <= 17`) were ordered by hash
  iteration and `diff --scope all` reported false changes after an otherwise
  identical apply. The comparators now tie-break predicates by `(left, op,
  right)` and links by `(left, right, type)`; the realistic composition tests
  rely on the deterministic `diff --scope all --exit-code` result.
- **Stage 3B.1 contract coverage.** The authoring suite now exercises a
  realistic multi-level composition (two sources, shared intermediate child,
  nested composing nodes, explicit subset projections and output reordering,
  output aliases, hidden join/filter/sort fields, predicates including NULL,
  decimal/integer/temporal-looking/empty/quoted/numeric-looking-text literals,
  all six operators, field-to-field right operands, all four join kinds and
  reversed ON operands) through `check --for-save` → `save` → `refresh` →
  `result` → `layout emit` → `emit` → `apply` → `diff` → `refresh`/`result`.
  It compares exact column keys/names/order/types and rows before/after,
  compares every non-predicate/non-sort store table (queries, tables, fields,
  links, sources, schema, sections, rows, elements) for identity, compares
  the layout model ignoring only the document digest, verifies predicate/sort
  edits change only predicate/sort rows and produce the expected changed rows,
  and checks refusals leave inputs/destinations byte-identical with no temp
  files. Literal/operator edges and a Date-typed snapshot predicate are
  covered explicitly, as are numeric-literal injection refusal, source-swap
  refusal, decimal field-field refusal parity and existing grouped layout
  preservation.

Known limitations re-verified in Stage 3B.1 (unchanged by these fixes):

- Stored query sort direction/field survives save/emit/apply and layout
  identity, but document refresh row order still follows the report/group
  path, not the stored query sort (`madql-spec.md` §6.4).
- A composition's source declaration names are not stored separately from leaf
  query names; `emit` derives one source symbol per leaf query name (multiple
  leaf queries over one source emit multiple source symbols), and re-saving
  emitted text requires bindings under those derived names. Apply preserves
  the document's database rows and now refuses a changed leaf source symbol.
- Leaf output order remains canonical schema-field-name order (documented
  MADQL 1 leaf rule); composing output order, aliases and subset projections
  are preserved.
- SQLite declared `DATE`/`DATETIME`/unknown types map to `MADDataTypeNumber`;
  the new numeric-literal validation refuses a date-looking predicate on such
  a column rather than silently evaluating raw arithmetic, while a snapshot
  declaring a true `Date`/temporal type quotes the literal. The driver type
  mapping itself is outside the CLI profile.
- Public `docs/developers/madql-spec.md` and its translations are stale
  relative to Stage 3B/3B.1 for some details (leaf alias refusal, stored
  `EQUI`/`NATURAL`/`CROSS` emit refusal, complete-program apply, literal
  quoting and profile diagnostics). Reconciling public docs requires the
  localization updates and is not part of this internal record change.
  **Stage 3C note (2026-12-16):** the public MADQL/CLI/format pages and all
  five translations were reconciled to the implemented Stage 3C behavior;
  the modern revision-5 path in §7 supersedes these legacy-profile limits
  for modern candidate-2 documents.

## 7. Concrete schema, identity and versioning decisions for revision 5

The proposal in §3 is intentionally conceptual. The following are the
concrete decisions to implement and test; names marked *(provisional)* are
proposals that still need the approval in §9. All identifier components store
both the decoded Unicode text and a `quoted INTEGER NOT NULL` flag so canonical
spelling (bare vs double-quoted, doubled quote) round-trips; comparisons use
decoded text, rendering uses the flag.

### 7.1 Revision constants and validation order (implemented)

| Constant | Value | Meaning |
|---|---|---|
| `MADStoreCurrentVersion` | 2 | ordinary single-report definition baseline |
| `MADStoreCompositionVersion` | 4 | composition metadata (`name`, `rootQuery`, `upstreamQuery`, `outputIndex`/`outputKey`, `ownerQuery`) |
| `MADStoreMADQLVersion` | 5 | structured MADQL definition extension |
| `MADStoreMaximumReadableVersion` | 5 | newest store revision this build may open |
| `MADQLDocumentFormatVersion` | 1 | layout/meaning of the revision-5 extension rows |
| `MADQLDocumentLanguageVersion` | 1 | candidate-2 baseline language semantics stored by those rows (unchanged readers) |
| `MADQLDocumentLanguageVersionExtended` | 2 | Stage 3D language semantics: compound queries, scalar functions, `CAST`, remainder; requires the extension tables and container capability `madql-extended` |

Implemented reader order (`MADStore.m`): read `PRAGMA user_version`; refuse
`> 5` with `MADStoreErrorUnsupportedVersion` before journal-mode change, schema
creation, temp extraction or migration write. Revisions 2–4 open exactly as
before: `createSchemaSQL` does not create extension tables, and opening,
validating, refreshing, emitting or laying out a legacy document preserves
its `user_version` and adds no extension rows. Revision 5 requires exactly one
`RptqMADQLProgram` row with `formatVersion = 1`, `languageVersion` in `1` or `2`, a valid
`sha256:<64 hex>` definition digest and internally consistent tree. Any
inconsistency fails with `MADStoreErrorInvalidMADQLDefinition` and leaves the
store untouched; there is no fallback to reading a revision-5 store as a
legacy query graph. `MADStore -applyMADQLMigrationWithError:` verifies an
existing revision-5 store; the persistence module's
`-performMADQLTransaction:error:` with a definition block creates extension
tables, writes the program marker and stamps `user_version = 5` only after the
block succeeds and the commit completes (a nil block is refused unless the
store is already a verified revision-5 store); any failure rolls back the
block, tables and version stamp. Composition writes never raise a revision-4
store to 5, and `applyCompositionMigrationWithError:` returns success without
downgrading an existing revision 5.

Container capability is separate from the store revision: `MADArchiveManager`
writes header minor 1 and `requirements.plist` whenever a document is
composed or MADQL-backed, listing `query-composition`, `madql-definition` (`MADDocumentCapabilityMADQL`) and/or
`madql-extended` (`MADDocumentCapabilityMADQLExtended`) as applicable. Ordinary
reports with no required capability stay header 1.0 with no requirements
member. `MADEngineSupportsCapability` accepts all three capabilities; an unknown
capability or a malformed/missing requirements record on a 1.1 archive is
refused before extraction. Opening or inspecting never rewrites an archive.

### 7.2 Implemented relational schema

Extension tables are created only by the transactional migration/write path in
`MADQLDocumentPersistence.m` (`MADQLDocumentStoreAccess
-createSchemaIfNeededInDatabase:error:`), never by ordinary store open. All
identifier components store the decoded Unicode text and a `*Quoted` flag so
bare vs double-quoted spelling round-trips; comparisons use decoded text.
No table stores credentials, secrets, runtime parameter values, defaults or
result rows.

- **`RptqMADQLProgram`**: `identifier` (always 1), `formatVersion`,
  `languageVersion`, `definitionDigest`, `rootNodeID`, `canonicalText`.
- **`RptqMADQLSource`**: `identifier`, `programID`, `ordinal`,
  `logicalName`, `logicalNameQuoted`, `databaseID` → `RptqDatabase`. Each
  logical source symbol is persisted independently of mutable query names and
  aliases; multiple source symbols may resolve to one `RptqDatabase`
  identity (for example `employees` and `periods` sharing one SQLite file),
  and one document may contain multiple `RptqDatabase` rows. Endpoints live in
  the existing non-secret `RptqDatabase`/`RptqDatabaseCredentals` rows;
  credentials stay in the caller's credential store/CLI envelope and are never
  written into the extension. Machine-local cache names are not persisted.
- **`RptqMADQLParameter`**: `identifier`, `programID`, `ordinal`, `name`,
  `nameQuoted`, `typeKind`, `precision`, `scale`, `nullable`. Declaration
  order and spelling are preserved. Typed defaults are not persisted and not
  supported; every declared parameter must be supplied at execution time.
  Runtime values remain in memory and are never stored in `.mad`, recovery
  snapshots, publication caches, receipts or logs.
- **`RptqMADQLQueryNode`**: `nodeID` (`q0`, `q1`, … assigned in source order
  by the binder and stable across edits), `programID`, `scopeParentNodeID`
  (lexical scope for derived tables/CTEs), `kind` (SELECT/WITH definition),
  `name`, `nameQuoted`, `distinct`, `queryID` → the existing `RptqQuery`
  bridge row, `projectionMode` (always `1`, explicit public outputs),
  `ordinal`, optional `spanStart`/`spanEnd`. Shared intermediate nodes are
  one row referenced by every parent relation; execution and publication key
  results by node identity, not by source text or alias. Every node is
  reachable from the root, has a contiguous ordinal and valid scope parent;
  cycles, duplicate IDs and cross-scope references are refused.
- **`RptqMADQLSelectItem`**: `identifier`, `nodeID`, `ordinal`, `kind`
  (star/qualified star/expression), `starQualifier`, `starQualifierQuoted`,
  `expressionID`, `alias`, `aliasQuoted`, `aliasWasExplicitAS`. Explicit
  output order and explicit/implicit alias spelling survive; `SELECT *` is
  stored as the item itself (never expanded into hidden columns) and is
  resolved at bind time against the catalog.
- **`RptqMADQLRelation`**: `identifier`, `nodeID`, `ordinal`,
  `parentRelationID`, `childRole`, `kind` (table/derived/join), `sourceID`
  (table leaves), `targetNodeID` (derived/WITH references), `alias`,
  `aliasQuoted`, `aliasWasExplicit`, `joinType`, `onExpressionID`,
  `explicitParentheses`. Qualified table paths live in
  `RptqMADQLNamePath` with `ownerKind = relation`; join types, left/right
  roles, `ON` trees and explicit parentheses round-trip unchanged.
- **`RptqMADQLExpression`** and **`RptqMADQLExpressionArgument`**: normalized
  expression tree with `identifier`, `nodeID`, `ownerKind` (select item,
  where, group ordinal, having, join ON), `ownerID`, `kind`, `operation`,
  `literalKind`, exact `literalText`, `literalBoolean`, `parameterName`,
  `aggregateKind`/`aggregateDistinct`/`aggregateStar`, and operand references
  (`operandID`, `leftID`, `rightID`, `elseID`, ordered argument rows).
  Literal text is never parsed through floating point; exact decimals keep
  their scale. Reference paths and parameter names use `RptqMADQLNamePath`
  (`ownerKind` expression/relation/order key/report group key).
- **`RptqMADQLOrderKey`**: `identifier`, `nodeID`, `kind` (`0` row
  `ORDER BY`, `1` `REPORT GROUP BY`), `ordinal`, `direction`,
  `nullsPlacement`, `nullsWasExplicit`. Row order and report-group keys stay
  distinct; row ordering affects the persisted result surface without
  overriding report presentation sorting.
- **`RptqMADQLOutput`**: `identifier`, `nodeID`, `ordinal`, `outputIdentifier`
  (`<nodeID>.o<ordinal>`), `key`, `keyQuoted`, `valueKind`, `decimalScale`,
  `nullable`, `fieldID` → `RptqQueryField`. Output rows are the ordered public
  outputs of each node. Root outputs are bound to layout through stable
  `RptqQueryField`/`outputKey` identities and the synthetic per-node schema
  table (`MADQL qN`) used by the existing Designer/export path; internal join
  keys and child outputs are not exposed as root outputs or layout fields
  unless explicitly selected by the root. No speculative `RptqMADQLFieldMap`
  table is created: the bridge rows, `RptqMADQLOutput.fieldID`,
  `RptqQueryField.outputKey`/`outputIndex`, `RptqDocumentElement.fieldID` and
  schema-field back-references are validated directly on every read.

- **Stage 3D language-version-2 extensions:** the writer creates
  `RptqMADQLQueryExtension` and `RptqMADQLExpressionExtension` on every
  revision-5 write (empty for version 1; old Stage 3C readers tolerate the
  empty tables and continue to open baseline version-1 archives), writes rows
  only for version 2, and requires the tables only then. `RptqMADQLQueryExtension`
  (`nodeID` primary key, `programID`, `setOperation`, `leftNodeID`,
  `rightNodeID`) records compound set operators and operand edges;
  `RptqMADQLExpressionExtension` (`expressionID` primary key, `programID`,
  `scalarFunction`, `castTypeKind`, `castPrecision`, `castScale`) records
  scalar functions and casts. Both tables are created empty for version 1 and are
  required only when `languageVersion = 2`; language-version-1 documents carry
  no extension rows (a version-1 store containing rows is refused as
  `unexpected_extension_row`). A compound or
  wrapper node keeps `kind = 0` with arm nodes referencing it through
  `scopeParentNodeID`; a program that uses any set operation, scalar function,
  `CAST` or `%` writes `languageVersion = 2` and declares `madql-extended`,
  while baseline programs keep `languageVersion = 1` and `madql-definition`
  so existing readers interpret them unchanged. Readers accept language
  versions 1 and 2; a version-2 structure claiming version 1 or missing an
  extension table is refused with `MADStoreErrorInvalidMADQLDefinition`.

**Authoritative structure and secondary canonical text.**
The normalized `RptqMADQL*` rows are the sole semantic source. `writeProgram:…` inserts the
normalized rows, reads them back, regenerates canonical MADQL with the shared
canonical printer, stores its digest and validates the reconstructed program
by binding it against the stored schema before commit. `readProgramFromStore:`
regenerates canonical text from the rows and requires exact equality with the
retained `canonicalText` and its `sha256:` digest; a mismatch is an integrity
refusal (`secondary_text_mismatch`/`digest_mismatch`), never fallback or stale
execution. `madql emit` always prints regenerated canonical text, with
explicit `AS`, unambiguous joins, necessary parentheses, quoting and exact
decimals. `madql apply` parses canonical text into a fresh structure, validates
source/table binding and layout compatibility, and rewrites rows atomically.
Stable node-ID adoption is an immutable finalization: the freshly bound
statement is cloned with remapped node IDs, output identifiers/lineage and
column map (the source bound statement and its parsed AST are unchanged), and
the persistence writer maps the separately parsed structure tree to the bound
nodes' authoritative IDs and spans.

**Source, projection and layout preservation.**
`MADQLDocumentAuthoring -applyProgram:toDocument:outURL:ifMatch:error:`
matches old and new outputs by node structural key plus normalized bound
expression signature, never by ordinal alone. A rename updates the field
name/outputKey while retaining the `RptqQueryField` identity and layout
reference; projection reordering changes result order without moving field
identities. Removing an output referenced by an element, group, sort, link,
predicate or formula is refused with the dependent element IDs; changing a
layout-referenced field's type kind or decimal scale is refused as
`incompatible_type_change` with dependent IDs; ambiguous matches are refused;
a source-symbol set, physical table binding or root/nested structural change
not safely representable is refused; the destination must be absent and an
`ifMatch` SHA-256 mismatch or failed validation leaves the input, existing
destination and original archive bytes untouched. Formula elements are parsed
from their original tokens against the owning query or layout scope (section
ownerQuery, group inQuery, or aggregate parent), and references to renamed
outputs are replaced simultaneously in their original token form (bracket,
brace, dollar-brace, backtick, double-quoted and bare/qualified forms) while
literals, comments, captions, metadata and unrelated nodes stay unchanged; a
formula that cannot be parsed, resolved or rewritten safely is refused before
publication with `E_UNSUPPORTED` and its element ID (`formula_syntax`,
`formula_unresolved_reference`, `formula_scope_unknown`,
`formula_rewrite_unrepresentable`, `formula_rewrite_conflict`). Formula
elements remain emit-only and are not evaluated or rendered. Layout-only saves
preserve the revision-5 extension, program digest and `madql-definition`
capability.

**Legacy boundary.** Legacy `MADQL 1;` editing commands (`madql save|emit|apply`
and `check --for-save`) keep their established behavior while modern
candidate-2 text uses the revision-5 path; the standalone `run/check/plan`
surface shares parser, binder and executor with document execution. Opening
legacy documents never migrates them implicitly.

### 7.2a SQLite declared types: characterization and decision

Legacy SQLite schema import (`MADDatabaseSqlite3 +dataTypeForNativeType:`)
follows SQLite affinity for the recognized families (INT→Integer, CHAR/CLOB/
TEXT→String, BLOB/empty→Blob, REAL/FLOA/DOUB→Double, `MAD_DECIMAL`→Decimal);
declared types in no recognized family — including `DATE`, `DATETIME`, `TIME`,
`TIMESTAMP`, `NUMERIC`, `DECIMAL`, `MONEY` without a recognized type keyword —
fall through to `MADDataTypeNumber`. Width/scale parsing preserves
`NUMERIC(10,2)`/`DECIMAL(12,2)` as Number with `decimals = 2`, while
parenthesis-free `DATE`/`DATETIME`/`MONEY` carry no temporal/currency marker.
Runtime values keep their SQLite storage class and are validated for
representability on read; exact decimal TEXT/runtime handling is retained on
the MADQL SQLite path. The SQLite cache binding and result-value paths are
exact or refuse: non-finite floats, negative zero in typed floating columns
(SQLite REAL/NUMERIC affinity normalizes its sign), non-integral/out-of-range
integers including unsigned overflow, malformed/out-of-range exact decimals,
unencodable text and blobs larger than the SQLite byte limit fail with
`E_UNREPRESENTABLE` before binding; empty text, embedded-NUL text, zero-byte
blobs and SQL NULL remain distinct, and a failed refresh after good rows
publishes nothing while preserving the prior generation. **Decision:** Stage 3C does not silently reinterpret
these legacy mappings as temporal/currency types. Existing valid reports keep
their legacy interpretation and bytes; explicit typed temporal/MONEY/NUMERIC
semantics require a separate versioned schema migration with demonstration of
fidelity and refusal of ambiguous conversions (tracked as remaining work in
§9). MADQL authoring therefore records what the catalog reports (Number plus
scale when present); users needing a true temporal/currency type must not rely
on ambiguous SQLite declarations until that migration exists.

### 7.3 Parameter values, publication identity and compatibility (implemented)

- Parameter declarations live in `RptqMADQLParameter` and expression
  references. Runtime values are supplied by the caller (`--param NAME=JSON`,
  `--params FILE`, serve request, native refresh dialog/session) and are
  validated against declaration name/type/precision/scale/nullability/order
  before credentials, connections or artifact creation. Missing values for a
  declared parameter are an explicit error, never a wildcard; unknown,
  duplicate, mismatched and out-of-range values are rejected. Values never
  enter `.mad`, recovery snapshots, publication row/map caches, generation
  receipts, telemetry, logs, diagnostics or error envelopes.
- Generation receipts are versioned. Unparameterized documents emit and read
  receipt **version 1**, preserving compatibility with older readers. A
  document that declares parameters uses receipt **version 2**:
  - `parameterDeclarationDigest`: lowercase 64-hex SHA-256 over the canonical
    declaration rows (order, decoded name, type/precision/scale/nullability).
  - `parameterValueFingerprint`: exact object
    `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}`.
    The digest is HMAC-SHA256 over a domain-separated, length-prefixed encoding
    of declaration ordinal/name/type/precision/scale/nullability and the
    canonical typed value, preserving NULL vs empty string, zero vs false,
    decimal scale and temporal distinctions. No plaintext value or unkeyed
    low-entropy hash is written anywhere.
  - The HMAC key is a random 32-byte per-publication-cache secret stored in
    `<cacheDir>/.publication-param.key` (mode 0600, outside documents and
    receipts; never serialized into an artifact or log). The receipt records
    only its SHA-256 `keyId`. A missing key, mismatched `keyId`, malformed or
    unknown-scheme fingerprint, extra/missing member, unknown receipt version,
    or a version-1 receipt read against a parameterized document fails closed
    with `E_GENERATION` and an actionable refresh message; no unverified reuse
    or fallback occurs.
- Cached reads/exports (`result`, `export --cached`, serve node results,
  reviewed-result pins) pass the caller's effective parameter values into
  receipt verification; verification recomputes the declaration digest and
  keyed fingerprint and refuses when they do not match. A parameter change
  therefore cannot reuse or silently publish a prior generation; reviewed
  exports remain available only through an explicitly pinned, verifiable
  generation. Missing reviewed generations return `E_GENERATION` without
  refreshing or substituting. A parameterized refresh publishes a version-2
  generation carrying its declaration digest and keyed fingerprint; a read or
  export with different values cannot install it. Session-only previews
  (endpoint/transport/row overrides) stay in a private session cache and are
  not published/promoted into the shared generation unless definition digest,
  declaration digest, value fingerprint and source identities all match the
  intended saved definition.
- Compatibility: revisions 2–4 and every existing rendered document remain
  untouched and readable; opening, validating, refreshing or emitting them
  never adds extension tables or changes `user_version`. Existing documents
  are migrated to revision 5 only by an explicit opt-in write that preserves
  layout element/group/section/field identities or refuses unmapped shapes.
  Revision-5 stores and parameterized version-2 receipts are refused by older
  readers before any write or execution; there is no silent downgrade.
  Existing legacy `MADQL 1;` editing commands keep their behavior until the
  modern frontend fully replaces them; shared intermediate nodes are
  materialized once per refresh and keyed by stored node ID.

### 7.4 Stage 3D: language version 2, capability gating and authoring

Stage 3D keeps the single revision-5 schema and marker; it adds the two
extension tables above and the language-version gate rather than a new store
revision. Decisions and invariants:

1. **Writer selection.** `+[MADQLDocumentPersistence statementUsesExtendedLanguage:]`
   scans the parsed AST for a set query, function/cast expression or remainder
   operator. Extended programs write `languageVersion = 2`; baseline programs
   (including direct cross-source joins, nested/WITH, aggregates and parameters)
   remain `languageVersion = 1`, write no extension rows and keep the same
   canonical text expectations as Stage 3C (the two new extension tables exist
   empty and are tolerated by the old Stage 3C reader).
2. **Reader-first capability refusal.** Extended documents declare
   `madql-extended` in `requirements.plist` alongside `madql-definition` and
   `query-composition`. `MADArchiveManager` checks recognition of every required
   capability before extraction or writing. Verified with the real Stage 3C
   runtime image (`mad-cli:latest-stage3c-3d897`): a language-version-2 compound
   document is refused with `E_INPUT` (format error code 4) and bytes are
   unchanged; a language-version-1 baseline document still validates.
3. **Structural validation.** The reader requires `RptqMADQLQueryExtension`
   for set nodes and `RptqMADQLExpressionExtension` for function/cast
   expressions, validates operand/expression targets and program ownership,
   rejects orphan extensions, and refuses version-2 shapes (compound nodes with
   select items/relations, extension rows in version-1 documents) with
   `MADStoreErrorInvalidMADQLDefinition` and reasons such as
   `missing_extension_table`.
4. **Authoring and apply.** Structural keys for compound operands include
   `/s0`/`/s1`; compound output signatures wrap the leftmost operand signature
   with the node key (`<nodeKey>|set(<inner>)`) so nested and root compounds do
   not collide while surviving aliases keep stable `RptqQueryField`
   identities and layout references. Formula token rewriting is unchanged.
5. **Live credential template compatibility.** `MADCLIQueryIdentifiersForMADQLSources`
   deterministically maps representative query identifiers to source symbols
   (existing bridge query or stable synthetic id), inverted for the credential
   request's source-name → identifier lookup in both refresh and `credentials
template DOC`. `credentials template` accepts the same explicit
   `--transport`/`--server-name`/`--trust`/`--ca` options as `credentials add`
   so a service-map binding can pin a chosen policy. Invocation-scoped
   transport overrides remain session-only for refresh (`published: false`);
   portable documents never persist credentials or trust downgrades.

## 8. Acceptance-test matrix (Stage 3C status)

Implemented and passing suites (offline SQLite unless noted):

| Suite | Flow / coverage | Result |
|---|---|---|
| `MAD/MADTests/MADQLDocumentPersistenceTests.m` and identical `Linux/Tests` / `Windows/Engine/Tests` copies | Revision 2/3/4 open preservation; transactional revision-5 write/rollback and read-only failure; marker/version/digest/canonical-text refusals; structural-tree corruption matrix; archive 1.1 capability requirements and unknown-capability refusal; canonical round-trip; exact decimals, WITH/shared-node reuse, joins, parameters; authoring alias/reorder/predicate/refusal/layout preservation; refresh oracle and parameter/credential byte scans | Apple iOS Simulator 11 tests/0 failures; Linux 11 tests/0 failures; Windows engine source build and suite recorded in Stage 3C evidence; source lists agree |
| `CLI/Tests/run-madql-document-tests.sh` | Full CLI document lifecycle on the two-source sales/web fixture: `run`/`check --for-save`/`save` container+store inspection, `validate --live`, `describe`/`query`/`inspect`, refresh multiplicity/decimal oracle, HTML/CSV export, canonical emit/apply/re-emit stability, alias/reorder/predicate edits with layout preservation, destructive/type/source refusals, conflict/`if-match`, changed-source refresh, report groups retaining details and exact sums, shared WITH + relational GROUP BY, typed parameters including missing/bad/unknown values and sentinel scans | 147 passed, 0 failed (macOS and Linux runtime) |
| `CLI/Tests/run-modern-payroll-tests.py` | Modern revision-5 documents for all four payroll report families and the six-source/four-level ledger, WITH vs nested equality, standalone-vs-document result equality, 1,000-row total 299,450,090 cents and region subtotals, report grouping with 1,000 detail rows, canonical apply, relocation into spaces/Unicode, distributed legacy sample refresh/validate/export in a relocated copy | 148 passed, 0 failed |
| `CLI/Tests/run-authoring-tests.sh`, `run-sales-first-report-tests.sh`, `run-madql-select-tests.sh` | Stage 2 legacy plus modern positive paths migrated from the old candidate-2 refusal expectations; no-op/conflict/stale/refusal and existing legacy coverage retained | 576/0, 70/0, 188/0 |
| `CLI/Tests/run-cli-tests.sh`, `run-grouped-rendering-tests.sh`, `run-output-tests.sh`, `run-localization-tests.sh`, `contract-conformance.py` | Existing CLI/query/export/grouped/localization/contract surfaces unchanged by Stage 3C | 284/0, 89/0, pass, pass, 63 contracts |
| `TestDatabase/payroll` `verify-distribution` | Distributed legacy Payroll samples refresh/render with exact 1,000-row cent total and budget totals | pass |
| Publication integrity suites (see §7.3) | Shared lock/staging/durable pins, interrupted publication, prune ownership, namespace canonicalization, strict receipt + parameter identity, per-source refresh/session isolation, preview/reviewed-manifest parameter identity | Apple `MADPublicationIntegrityTests` 3/0; Linux 4/0; `run-madql-document-tests.sh` and `serve-parameter-identity.py` pass |
| `Linux/build.sh` and `Linux/build.sh --verify` | Full headless compile and test suite; runtime image CLI checks (help, formats, export digests, document lifecycle, payroll, authoring and contract surfaces) | 135 test executables, 0 failed, 9 documented NEEDs; runtime verify 53 passed, 0 failed |
| `MAD/MADTests/MADQLTests.m` Stage 3D block (identical Linux/Windows copies) | Acceptance A direct/nested/WITH parity, ON/WHERE NULL semantics, hidden keys, self-join and resolution; B set operations, precedence, decimal scales, text/NULL, budgets and final-arm failure; C1 profitability with parameters; scalar/CAST/remainder matrix and diagnostics | Apple 44 tests/0 failures (full MADQLTests), Linux 33/0 (subset executable, 1 documented NEED); Windows source build in Stage 3D evidence |
| `MAD/MADTests/MADQLDocumentPersistenceTests.m` Stage 3D test (identical Linux/Windows copies) | Direct version-1 document (no `madql-extended`), expression version-2 document with extension rows and apply rename/predicate, refused layout removal, version-1 tamper and missing extension table refusals, compound root/derived/WITH documents, stable canonical text, refresh rows | Apple 12 tests/0 failures; Linux 12/0; Windows source build in Stage 3D evidence |
| `CLI/Tests/run-madql-stage3d-tests.py` | Portable SQLite A/B/C1 acceptance, fan-out defeating SUM(DISTINCT), ON/WHERE NULL, expression/CAST diagnostics, budgets at/one over, compound documents and canonical apply stability, failed refresh preserving prior generation and retry, old-reader refusal via `MAD_STAGE3D_OLD_READER`; Stage 3D.1 exact-byte/SHA-256 pinned re-export and non-vacuous generation-token/retry oracles with negative controls | 177 passed without the optional old-reader wrapper; 179 passed, 0 failed with `MAD_STAGE3D_OLD_READER` (includes real Stage 3C reader refusal and baseline v1 open) |
| `CLI/Tests/run-madql-stage3d-publication-tests.py` | Stage 3D.1 separate-process direct-join, compound v2 and parameterized saved-plan publication, held serve handles, distinct generation/row/binding identity, pruning, rollback/retry, destination failure, exact byte/row/temp boundaries, timeout and SIGINT cancellation | 104 passed, 0 failed |
| Live acceptance (Stage 3D evidence `live/live-acceptance-report.json`) | SQL Server 2022 sales + PostgreSQL 17 web (A direct/nested/WITH parity, ON/WHERE, unaliased/quoted/schema/self-join, ambiguous/scope refusals, plan, live document save/emit/session refresh), PostgreSQL north + MySQL 8.4 south + SQL Server west (B group/UNION/INTERSECT/EXCEPT/precedence/decimal/text/sum/budgets), three-provider C1 profitability with typed parameters, session-only transport override behavior | 59 passed, 0 failed; disposable `mad3d_*` databases/roles dropped and verified |


Financial totals verified on modern Payroll Allocation documents against the
deterministic fixtures: 1,000 rows `299,450,090` cents (SQLite, default
budget), 500,000 rows `149,998,513,733` cents, and 1,000,000 rows
`299,998,064,842` cents (default budget refuses explicitly with
`E_LIMIT`/`budget_exceeded`; the explicit-budget diagnostic, timing, memory and
clean-build benchmark provenance are recorded in Stage 3C evidence). Grouped
reports retain all detail rows while relational `GROUP BY` reduces rows and
preserves exact decimal aggregates.

Cross-platform verification results are recorded in the Stage 3C evidence
directory: Apple framework/application suites, Linux full suite and runtime
`--verify`, source-built Windows engine/CLI tests, live small and large
mixed-source workloads on PostgreSQL, MySQL and SQL Server, the credential/
timing/publication harness, real macOS Designer/Viewer screenshots, and the
strict clean-build performance benchmark. Physical iOS performance remains
unmeasured on hardware.

## 9. Decisions (resolved and remaining)

Resolved by the approved Stage 3C assignment and implemented as described in
§7:

1. **Revision constants and schema:** `MADStoreMADQLVersion = 5`,
   `MADStoreMaximumReadableVersion = 5`, `MADQLDocumentFormatVersion = 1`,
   `MADQLDocumentLanguageVersion = 1`, the normalized `RptqMADQL*` tables in
   §7.2, and transactional migration/write-only creation (never created by
   ordinary open).
2. **Canonical text:** structured rows are authoritative; canonical MADQL is
   retained as regenerable secondary text with a `sha256:` digest verified and
   regenerated on every read; mismatch is refused, never executed or repaired
   implicitly.
3. **Projection mode:** every revision-5 node stores `projectionMode = 1`
   (explicit ordered public outputs); root outputs and layout fields are the
   public projection, while join/filter/sort/child fields remain internal node
   outputs and are never exposed at the root unless selected. No speculative
   field-map table was added; stable `RptqQueryField` identities and layout
   references are validated directly.
4. **Sources and qualification:** logical source symbols are persisted in
   `RptqMADQLSource` independently of query names/aliases and resolve to
   `RptqDatabase` rows; multiple symbols may share one database row; qualified
   table paths are stored in `RptqMADQLNamePath`; non-secret endpoint metadata
   stays in existing `RptqDatabase` rows and credentials stay external.
5. **Parameters:** declarations persist order/name/type/precision/scale/
   nullability; runtime values are caller-supplied only and never persisted;
   no typed defaults are supported in this revision. Publication identity uses
   the scheme and receipt version described in §7.3 (see Stage 3C publication
   implementation).
6. **Single revision:** all extension tables ship in revision 5; no split
   revisions are planned. Reader-first refusal and capability-gated container
   1.1 protect old readers.
7. **Legacy boundary:** legacy `MADQL 1;` commands keep their existing profile
   behavior; modern candidate-2 persistence is active for `madql
   save|emit|apply`/`check --for-save`, document refresh parameters, and
   describe/query/validate/inspect. Retiring the legacy frontend remains a
   future product decision after any remaining legacy authoring coverage is
   replaced.
8. **SQLite declared types:** legacy SQLite `DATE`/`DATETIME`/`MONEY`/unknown
   mappings remain unchanged for compatibility and are documented in §7.2a;
   explicit typed temporal/currency semantics require a separate versioned
   migration and are not guessed. Unsafe numeric literals continue to be
   refused rather than risking a wrong result.

Stage 3D decisions appended:

9. **Compound language semantics:** set operators use language version 2;
   `INTERSECT` binds tighter than `UNION`/`EXCEPT`, left-associative, output
   names from the first operand, exact positional common typing and SQL NULL
   membership equality; `INTERSECT ALL`/`EXCEPT ALL` stay refused.
10. **Scalar functions and CAST:** closed contextual function table and
    published CAST matrix evaluated exactly locally; ASCII-only case folding,
    U+0020 trim, Unicode scalar text indexing, half-away-from-zero rounding
    and integer-only signed remainder are the documented cross-platform rules.
11. **Version-2 capability:** `madql-extended` plus language version 2 gates
    the extended constructs; baseline programs remain version 1 and old
    readers refuse version-2 documents before any write. Extension tables are
    version-2-only requirements.
12. **Transport and credentials:** transport policies are invocation-level; a
    session endpoint/transport override never publishes a generation.
    Credential templates support explicit transport binding and MADQL source
    identifiers deterministically.
