# MADQL document persistence and round-trip

**Status:** internal design and Stage 3B findings record. It describes the
current representable editing-profile subset, the gaps between the portable
store and lossless candidate-2 MADQL persistence, a versioned store-extension
and reader-first migration design, parameter persistence boundaries, and the
tests/corrections made in this stage. It does not change the store format or
the public CLI contract.

**Baseline:** branch `feat/madql-stage3b` at `31cfb8be4`, with Stage 3A
(`feat/madql-select`, PR #113) merged. Internal records under `docs/project/`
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
  (`field operator field|string|integer`) and at most one ordering;
- composing queries over declared child queries, each child consumed once,
  one equality `ON` per joined input, `INNER`/`LEFT`/`RIGHT`/`FULL` (stored
  `EQUI` reads as inner; `NATURAL`/`CROSS` refused), ordered output keys with
  aliases and subset projections, optional AND-ed predicates over child output
  keys (including non-projected fields) and at most one ordering;
- one `ROOT`; several queries require a composing root, one query must be a
  leaf; queries outside the root closure are preserved as viewable nodes;
- `madql save` generates a table layout in the root's written output order;
  `madql emit` writes canonical `MADQL 1;` text in dependency order;
  `madql apply` replaces predicates and the single sort on existing queries
  while preserving query/field/layout/section/group/source identities and
  `sqlSourceText`, refusing structural changes, unmatched queries, stale
  `--if-match`, existing destinations and `--out == --against`.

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
  legacy profile cannot express that form.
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
- A new transactional `applyMADQLMigrationWithError:` advances 2→3→4→5 (or 4→5)
  with contiguous migration steps and sets `user_version = 5` only inside the
  same transaction as the extension rows. A failed write rolls back and leaves
  the previous revision and archive intact.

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
