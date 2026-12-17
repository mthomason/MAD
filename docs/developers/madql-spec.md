---
layout: default
title: "MADQL (current implementation)"
description: "The implemented MADQL candidate-2 standalone and revision-5 document profiles: grammar, typed parameters, persistence, canonical text, and the legacy MADQL 1 editing boundary."
---

# MADQL (current implementation)

**Stage 3C implementation note.** Current `master` implements MADQL in three profiles:
the **standalone profile** (§0), executed by `mad run`, `mad check`, `mad plan`, the
`madql run|check|plan` aliases, `mad sources list|show|test|schema`, and `mad demo`; the
**modern document profile**, which persists a modern candidate-2 program (`SELECT`/`WITH`/
`PARAMETER`) as a **revision-5** `.mad` document and powers `check --for-save`,
`madql save`, `madql emit`, `madql apply`, document `refresh`/`export`, `describe`,
`query` and `validate`; and the **legacy editing profile**, which still accepts the
historical `MADQL 1;` text for `madql save|emit|apply` and `check --for-save` only. The
modern document profile is lossless for the supported candidate-2 constructs and refuses
unsupported shapes with a coded diagnostic rather than approximating them. Typed
parameters are implemented for standalone programs and for modern document
`refresh`/`export`; values are validated before credentials, connections, publication or
artifact creation and are never stored in `.mad`, caches, receipts or logs. Capability
`madql-definition` declares the container dependency (§2.1); documents using Stage 3D language extensions also declare `madql-extended` and store language version 2.

**Stage 3A/3B foundations.** The modern grammar supports nested `SELECT` relations, `WITH`
definitions, scoped aliases, expressions, joins, grouping, aggregates, `DISTINCT`, report
group keys, ordering with `NULLS FIRST`/`NULLS LAST`, and typed parameters. Standalone
programs materialize intermediate queries in an isolated private SQLite workspace, apply
exact decimal and NULL semantics, and enforce `--max-rows`/`--max-bytes` per source query,
intermediate node and final result (not as sums across independent leaves) and
`--max-temp-bytes` on the workspace. The historical `MADQL 1;` grammar is not accepted by
standalone commands or modern document commands; it is confined to the legacy editing
profile (§4–§5).

**SQLite declared types.** Legacy SQLite schema import maps `INT` family to Integer,
`CHAR`/`CLOB`/`TEXT` to String, `BLOB` or empty to Blob, `REAL`/`FLOA`/`DOUB` to Double,
and the `MAD_DECIMAL` marker to Decimal. Declared types in no recognized family — including
`DATE`, `DATETIME`, `TIME`, `TIMESTAMP`, `MONEY`, and `NUMERIC`/`DECIMAL` without the
marker — fall through to `MADDataTypeNumber`; scale is preserved when present (for example
`NUMERIC(10,2)`), while parenthesis-free `DATE`/`DATETIME`/`MONEY` carry no
temporal/currency marker. Stage 3C deliberately does not reinterpret these legacy mappings:
existing reports keep their bytes and semantics, and explicit typed temporal/currency
semantics require a separate versioned migration. MADQL authoring records what the catalog
reports and refuses unsafe numeric predicates, such as a date-looking literal on a Number
column, rather than evaluating raw arithmetic.

**Latest public stable release.** The tagged release `v0.8.0` (MAD Designer 0.8.0, engine
9.1 r5164) does not contain MADQL or the authoring CLI: its `mad` tool only inspects,
prints SQL, refreshes, exports, and writes existing `.mad` documents. The implementation
described here is present on current `master` after `v0.8.0` and has not shipped in a
tagged stable release.

The companion [`cli.md`](cli.html) and [`cli-spec.md`](cli-spec.html) own the commands,
process contract, credentials, output envelopes, and platform adapters; this file owns the
program, its grammar, its static semantics, its canonical text, its mapping onto the
document's query graph and revision-5 extension, and the persistence, representability and
preservation rules. `MUST` and `MUST NOT` describe behavior required of the implemented
profiles; §8 records remaining limits and decisions only.


**Stage 3D implementation note.** Current `master` adds direct joins across named sources at parity with the explicit nested and `WITH` forms, compound queries (`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), exact scalar functions, `CAST` and signed integer remainder `%`. Documents using these new constructs write document language version 2 and declare capability `madql-extended`; language-version-1 programs (including direct joins, nesting, `WITH`, aggregates and parameters) continue to write version 1 with `madql-definition`, so existing readers interpret them unchanged and refuse extended documents before any write. `INTERSECT ALL` and `EXCEPT ALL` are refused with `E_UNSUPPORTED · unsupported_set_variant`. The new words are contextual and not reserved; previously valid persisted identifiers remain valid.

---

## 0. The standalone profile

MADQL is a standalone relational query language over named, configured data sources.
Given source bindings and authorization, an author can reference accessible relations,
define joins and intermediate queries, and execute the program to obtain a tabular
result. A `.mad` document, a pre-existing report graph, and a report layout are all
optional: none is required to write or run a standalone program.

The program names its sources; the caller binds each name to a configured data source and
supplies authorization. Credentials never appear in the program. The program's explicit
outputs, not a report layout, determine the result columns. A `.mad` may optionally supply
source bindings through `mad run --against DOC`; it is not required to run.

### 0.1 Worked example: two sources, no report

The following modern program is the one `mad demo` writes. `billing` and `ledger` are
SQLite files here, so the example runs offline; the same program binds to MySQL,
PostgreSQL, or SQL Server by changing `sources.json`:

```
SELECT
    i.invoice_id,
    i.total,
    p.amount
FROM
(
    SELECT
        Invoice.InvoiceId AS invoice_id,
        Invoice.Total AS total
    FROM billing.Invoice AS Invoice
) AS i
LEFT OUTER JOIN
(
    SELECT
        Payment.InvoiceId AS invoice_id,
        Payment.Amount AS amount
    FROM ledger.Payment AS Payment
) AS p
    ON i.invoice_id = p.invoice_id
ORDER BY
    i.invoice_id ASC;
```

The caller binds the source symbols:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

and creates and runs the offline demo:

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

With Invoice rows `(1, 40)` and `(2, 60)` and Payment rows `(1, 10)`, `(1, 15)`, the
ordered columns are `invoice_id`, `total`, `amount` and the rows are
`(1, "40.00", "10.00")`, `(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

The CLI owns the result envelope and the command contract
([`cli-spec.md`](cli-spec.html)). The language fixes the contract: source names are bound
outside the text, credentials are outside the text, and the program's outputs determine
the columns. `mad run` accepts a path or `-` for the program, `--bindings FILE` or
`--against DOC` (mutually exclusive; with neither it looks for `sources.json` beside the
program), and separate credential modes. Output formats are `table`, `text`, `csv`,
`json`, and `ndjson`; `--json` writes the command envelope. `--param NAME=JSON` (repeatable)
and `--params FILE` bind declared typed runtime parameters, validated before any source
connection; `--offset` requires an explicit `ORDER BY` in the root query and otherwise
fails with `E_UNSUPPORTED`. `mad run` does not read or write a document's result cache.

### 0.1.1 The implemented grammar

The modern candidate-2 grammar has no `MADQL 1;` header: a program begins with `PARAMETER`
declarations, `WITH`, or `SELECT`. A construct outside the grammar is a diagnostic, not a
silent approximation.

```ebnf
program        = { parameter }, query, [ ";" ] ;
parameter      = "PARAMETER", name, type, [ "NULL" ], ";" ;
type           = "INTEGER" | "DECIMAL", "(", digits, ",", digits, ")"
               | "TEXT" | "BOOLEAN" | "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" ;
query          = [ with ], union_expr, [ report_order ], [ result_order ] ;
with           = "WITH", definition, { ",", definition } ;
definition     = name, "AS", "(", query, ")" ;
union_expr     = intersect_expr, { union_op, intersect_expr } ;
union_op       = "UNION", [ "ALL" | "DISTINCT" ]
               | "EXCEPT", [ "DISTINCT" ] ;
intersect_expr = operand, { "INTERSECT", [ "DISTINCT" ], operand } ;
operand        = select_core | "(", query, ")" ;
select_core    = "SELECT", [ "DISTINCT" ], select_item, { ",", select_item },
                 "FROM", relation, { join }, [ "WHERE", expr ],
                 [ "GROUP", "BY", expr, { ",", expr } ], [ "HAVING", expr ] ;
select_item    = "*" | name, ".*" | expr, [ [ "AS" ], name ] ;
report_order   = "REPORT", "GROUP", "BY", order_key, { ",", order_key } ;
result_order   = "ORDER", "BY", order_key, { ",", order_key } ;
order_key      = table_path, [ "ASC" | "DESC" ],
                 [ "NULLS", ( "FIRST" | "LAST" ) ] ;
relation       = table_path, [ [ "AS" ], name ]
               | "(", query, ")", [ "AS" ], name
               | "(", relation, ")" ;
join           = [ "INNER" ] "JOIN", relation, "ON", expr
               | ( "LEFT" | "RIGHT" | "FULL" ), [ "OUTER" ], "JOIN", relation, "ON", expr ;
table_path     = name, { ".", name } ;
expr           = or_expr ;
or_expr        = and_expr, { "OR", and_expr } ;
and_expr       = not_expr, { "AND", not_expr } ;
not_expr       = "NOT", not_expr | predicate ;
predicate      = additive, [ comparison_op, additive
               | "IS", [ "NOT" ], "NULL"
               | [ "NOT" ], "IN", "(", expr, { ",", expr }, ")"
               | [ "NOT" ], "BETWEEN", additive, "AND", additive
               | [ "NOT" ], "LIKE", additive ] ;
additive       = multiplicative, { ( "+" | "-" ), multiplicative } ;
multiplicative = unary, { ( "*" | "/" | "%" ), unary } ;
unary          = { "+" | "-" }, primary ;
primary        = table_path | ":", parameter_name | literal | aggregate
               | coalesce | searched_case | scalar | cast
               | "(", expr, ")" ;
coalesce       = "COALESCE", "(", expr, ",", expr, { ",", expr }, ")" ;
searched_case  = "CASE", when_arm, { when_arm }, "ELSE", expr, "END" ;
when_arm       = "WHEN", expr, "THEN", expr ;
scalar         = unary_fn, "(", expr, ")"
               | "NULLIF", "(", expr, ",", expr, ")"
               | "ROUND", "(", expr, [ ",", expr ], ")"
               | "SUBSTRING", "(", expr, ",", expr, [ ",", expr ], ")" ;
unary_fn       = "ABS" | "CEILING" | "FLOOR" | "UPPER" | "LOWER" | "TRIM" | "LENGTH" ;
cast           = "CAST", "(", expr, "AS", type, ")" ;
aggregate      = "COUNT", "(", "*", ")"
               | ( "COUNT" | "SUM" | "MIN" | "MAX" | "AVG" ), "(", [ "DISTINCT" ], expr, ")" ;
literal        = "NULL" | "TRUE" | "FALSE" | integer | decimal | string
               | ( "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" ), string ;
comparison_op  = "=" | "<>" | "<" | "<=" | ">" | ">=" ;
```

| Target | Allowed source kinds and checks |
| --- | --- |
| `INTEGER` | Integer or Boolean (0/1); exact integral Decimal; strict decimal text within signed 64-bit range |
| `DECIMAL(p,s)` | Integer or Boolean; exact Decimal; strict decimal text; value must fit precision and scale exactly (padding only, no lossy rounding) |
| `TEXT` | Text (identity); Integer; Boolean (`TRUE`/`FALSE`); Decimal at its declared scale; Date/Time/Timestamp canonical text |
| `BOOLEAN` | Boolean; Integer 0 or 1 only; text `TRUE`/`FALSE` (ASCII case-insensitive) |
| `DATE` | Date identity; strict calendar-valid `YYYY-MM-DD` text |
| `TIME` | Time identity; strict `HH:MM:SS[.fraction]` text |
| `TIMESTAMP` | Offset-unaware Timestamp identity; canonical offset-unaware text |
| `TIMESTAMPTZ` | Offset-aware Timestamp identity; canonical offset-bearing text |

CAST keeps NULL typed as NULL. Approximate floating-point and binary operands are never converted; an unsupported source/target pair is `E_TYPE · unsupported_cast`, and a value that cannot be represented exactly or is invalid for the target is `E_UNREPRESENTABLE` (`invalid_conversion` or `numeric_loss`).

- Contextual words and compound queries. `UNION`, `ALL`, `EXCEPT`, `INTERSECT`, `CAST`, `ABS`, `CEILING`, `FLOOR`, `ROUND`, `NULLIF`, `UPPER`, `LOWER`, `TRIM`, `LENGTH` and `SUBSTRING` are recognized contextually and are not added to the reserved set, so previously valid persisted identifiers with those spellings remain valid and canonical unchanged. `UNION ALL` concatenates bags; `UNION`/`UNION DISTINCT` and `INTERSECT`/`EXCEPT` return distinct rows; `INTERSECT` binds more tightly than `UNION`/`EXCEPT`, equal precedence is left-associative, and parentheses override. `INTERSECT ALL` and `EXCEPT ALL` are refused (`E_UNSUPPORTED · unsupported_set_variant`). Operands must have equal column counts; output names and keys come from the first operand; each position uses a common exact type (integer plus decimal becomes a lossless decimal at the maximum scale; a NULL literal adopts a known compatible type; incompatible kinds, all-NULL untyped positions and incompatible temporal offset-awareness are `E_TYPE`). Duplicate detection compares converted projected values with SQL NULL equal for membership, decimals by numeric value and text by exact Unicode code points without trimming, normalization or case folding. A compound's final `ORDER BY` may reference only its visible output names (`E_FIELD · unknown_output`).
- Exact scalar functions, CAST and remainder. `%` is integer-only (truncation toward zero, signed remainder, zero divisor refused). `ABS`, `CEILING`, `FLOOR` and `ROUND` operate on exact integers and decimals; `ROUND` rounds half away from zero, accepts an optional integer digit count and preserves the operand scale. `UPPER`/`LOWER` fold ASCII A–Z/a–z only; `TRIM` removes U+0020 only; `LENGTH` counts Unicode scalar values; `SUBSTRING` uses one-based scalar positions with optional length (zero start or negative length is `E_TYPE`). `NULLIF` returns typed NULL on exact equality (numeric by value) and otherwise its first argument. `CAST` keeps NULL typed and supports the published conversion matrix; partial numeric parses, lossy narrowing, overflow, non-boolean-to-BOOLEAN and invalid temporal text are `E_UNREPRESENTABLE` (`numeric_loss`/`invalid_conversion`). `CASE` evaluates only the selected result and `COALESCE` stops at its first non-NULL argument.

Rules:

- UTF-8, no BOM. Space, tab, CR and LF separate tokens; `--` starts a line comment and
  `/* ... */` a block comment. Invalid UTF-8, NUL bytes, an unclosed comment or a BOM is
  `E_SYNTAX`.
- Keywords are ASCII, case-insensitive, and reserved; the reserved set includes `PARAMETER`,
  `WITH`, `SELECT`, `FROM`, `WHERE`, `GROUP`, `HAVING`, `REPORT`, `ORDER`, `ASC`, `DESC`,
  `NULLS`, the join words, operators, literal words, `CASE`/`WHEN`/`THEN`/`ELSE`/`END`,
  `COALESCE` and the aggregate names. A reserved word used as a name is double-quoted.
- A bare identifier matches `[A-Za-z_][A-Za-z_0-9]*`. A double-quoted identifier doubles an
  embedded quote and denotes the exact decoded sequence; it may not be empty or contain
  NUL, CR or LF. Unquoted name matching is ASCII case-insensitive; quoted names match
  exactly.
- Strings are single-quoted and double an embedded quote; NUL is forbidden. Integers are
  ASCII digits; decimals are ASCII digits with a fractional part; there is no exponent.
- A program that starts with `MADQL 1;` or another version header is refused with
  `E_VERSION` (`MADQL has no version header; start directly with SELECT, WITH or
  PARAMETER.`). Only one statement is allowed.
- `PARAMETER name TYPE [NULL];` declares a typed runtime parameter in order; `:name`
  references it. Types are `INTEGER`, `DECIMAL(p, s)`, `TEXT`, `BOOLEAN`, `DATE`, `TIME`,
  `TIMESTAMP` and `TIMESTAMPTZ`. Duplicate declarations are `E_DUPLICATE`.
- `WITH` definitions and derived tables are lexically scoped, must be named and referenced
  by alias, and may be shared by several parents; shared nodes execute once per refresh.
  Duplicate names, unknown references and cycles are `E_DUPLICATE`, `E_REFERENCE` and
  `E_CYCLE`.
- A table relation uses a qualified path `<source>.<table>` (additional qualifier
  components are preserved). A derived relation requires an alias. Joins support `INNER`,
  `LEFT`, `RIGHT` and `FULL` with optional `OUTER` and an arbitrary boolean `ON` expression;
  `NATURAL` and `CROSS` joins are not supported (`E_SYNTAX`). A parenthesized relation
  preserves grouping and explicit parentheses.
- Expressions support arithmetic (`+`, `-`, `*`, `/`, unary signs), comparisons, `IS [NOT]
  NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT] LIKE`, `AND`, `OR`, `NOT`, `COALESCE` with at
  least two arguments, `CASE WHEN ... THEN ... ELSE ... END` (an `ELSE` is required),
  typed literals (`NULL`, `TRUE`, `FALSE`, string, integer, decimal, `DATE`, `TIME`,
  `TIMESTAMP`, `TIMESTAMPTZ`) and aggregates `COUNT(*)`, `COUNT([DISTINCT] expr)`,
  `SUM`/`MIN`/`MAX`/`AVG` (with optional `DISTINCT`). General function calls are
  `E_SYNTAX`.
- `REPORT GROUP BY` accepts order keys (a field path with optional `ASC`/`DESC` and
  `NULLS FIRST`/`NULLS LAST`); it is presentation metadata and does not perform relational
  grouping. `ORDER BY` controls result row order. `GROUP BY` with aggregates performs
  relational grouping; `HAVING` filters groups.
- `COUNT(*)` counts rows; `COUNT(field)` counts non-NULL inputs; `SUM` and `AVG` return
  exact decimals; `MIN` and `MAX` keep the operand kind; `COUNT` returns an integer. NULL
  inputs are ignored by aggregates and an all-NULL group returns NULL. `AVG` rounds to six
  decimal places. Aggregation and grouping are evaluated locally with exact decimal
  arithmetic after inputs are materialized: an input with more than 38 significant digits,
  a non-numeric value in a numeric aggregate, an unrepresentable result or overflow, a
  non-finite value, or a value that cannot fit its output kind fails with
  `E_UNREPRESENTABLE`. A SQLite column's declared decimal scale is part of its value
  (`NUMERIC(12,2)` returns `"40.00"`). Decimal ordering uses numeric comparison, so `10`
  sorts after `9`.

**Local comparison semantics.** A composing/local join or predicate compares materialized
SQLite values. Text equality is exact Unicode code-point equality (SQLite `BINARY`),
independent of source collations. Both operands must be integer/boolean or both must be
text/date/time/timestamp; an exact decimal, floating-point, or binary operand is `E_TYPE`
because SQLite cannot compare it without loss, and incompatible kinds are `E_TYPE` as
well. A leaf join or predicate follows its source driver's comparison instead; SQLite
numeric queries are lowered to local materialization so legacy Number predicates and
ordering follow the local path. MySQL has no `FULL JOIN`; execution rejects it with
`E_UNSUPPORTED`. The checker warns that a join key has no proven uniqueness and that
multi-source reads are independent, not one transaction.

The language diagnostics use `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT`,
`E_GENERATION`, `E_STALE`, and `E_CANCELLED`. A syntax or semantic diagnostic carries a
zero-based, end-exclusive UTF-8 byte span where one is known. CLI authoring surfaces add
`E_SNAPSHOT`, `E_CONFLICT`, `E_USAGE`, `E_LAYOUT`, and `E_INTERNAL`.
Exit codes are owned by [`cli-spec.md`](cli-spec.html); in this file, validation or profile
failures exit 6, destination or `--if-match` conflicts exit 7, usage errors exit 1, and an
emit self-parse failure exits 9.

### 0.2 Layout-independent projection (standalone)

The standalone profile implements layout-independent projection: a query's explicit
output list, not a report layout, determines what it exposes. A leaf exposes exactly its
listed fields, under their output keys, in order; a composing query exposes its ordered
outputs. Fields needed only for joins, filters, or grouping are read internally but are not
part of the public result. `SELECT *` requires catalog metadata: offline `check` refuses it
with `E_UNSUPPORTED`, while `run` or `--live`/`--snapshot` binds it against the catalog.
`check`/`run` scan the grammar, symbols, references, outputs, and bindings (and physical
fields/types only with `--live` or a snapshot).

The modern document profile persists the same explicit ordered public outputs as revision 5
(§2.2). The legacy `MADQL 1;` editing profile still requires every captured schema field to
be listed explicitly and stores all of them as the document's leaf query fields; that
legacy rule is described in §2.2.1 and §4–§5.

### 0.3 Status and history

The first proposal assumed a leaf had a stored `SELECT` list. The legacy store did not: a
leaf's generated `SELECT` was active-field driven, and the legacy editing profile requires
a leaf program to name every stored field. Stage 3C adds the revision-5 extension that
stores explicit ordered public outputs, hidden internal fields, expressions, joins,
grouping, ordering, report group keys and parameter declarations for modern documents;
`madql save|emit|apply` and `check --for-save` now use that path for modern candidate-2
text while retaining the legacy `MADQL 1;` path for existing documents.

| Capability | Current master | Notes |
| --- | --- | --- |
| Standalone parse/check/execute | **Implemented** | `run`/`check`/`plan`, `madql` aliases, `demo`; candidate-2 grammar |
| Standalone source binding and authorization | **Implemented** | bindings file or `--against`; separate credential modes |
| Standalone typed parameters, budgets and exact decimals | **Implemented** | `--param`/`--params`, `--max-rows`/`--max-bytes`/`--max-temp-bytes`, local materialization |
| Modern document persistence | **Implemented (revision 5)** | `madql save`, container 1.1 `madql-definition`, normalized definition tables and bridge identities |
| Modern document emit/apply/check | **Implemented** | canonical emission, semantic output matching, layout preservation, snapshot/live `check --for-save` |
| Document parameters and publication identity | **Implemented** | `refresh`/`export --param/--params`; receipt version 2 declaration digest and keyed value fingerprint |
| Legacy `MADQL 1;` editing profile | **Implemented, narrow** | `madql save|emit|apply`, `check --for-save`; one table per leaf, all fields, predicates and one sort; see §4–§6 |
| Public stable release `v0.8.0` | **Not included** | no MADQL or authoring commands in the tagged release |

The long-term goal is unchanged: define a multi-source query that can be understood and
used without a report layout. The standalone and modern document profiles deliver it
today; the legacy profile remains only as the temporary `MADQL 1;` boundary.

---

## 1. What MADQL is, and what it is not

MADQL has three operating profiles, all implemented on current master. The **standalone
profile** (§0) defines its own queries; source names are bound by the caller to configured
data sources, and explicit outputs determine the result; no `.mad`, report graph, or layout
is required. The **modern document profile** (§2–§3) persists a modern candidate-2 program
into a revision-5 `.mad` document, emits canonical text from the stored structure, applies
compatible edits while preserving layout identity, and executes the stored definition on
refresh with typed parameters. The **legacy editing profile** (§4–§6) remains the temporary
textual projection of the historical `MADQL 1;` query graph: one table per leaf with every
captured field, optional predicates and one sort, and a composing query joining stored
children by equality. The current document commands are `madql save`, `madql emit`,
`madql apply`, and `check --for-save`.

| Concern | Owner |
| --- | --- |
| Target grammar, source references, projection, static semantics, canonical text, result shape | this file |
| Standalone run, source bindings, authorization, credentials, output envelopes, layout interchange | [`cli.md`](cli.html) and [`cli-spec.md`](cli-spec.html) |
| Query-graph mapping and preservation rules for the document profiles | this file |
| Translating one pasted `SELECT` into one query | [`sql-entry.md`](sql-entry.html) |
| Document and store format, query row identity, layout rows, revision-5 extension | [the `.mad` format specification](../README.html), `MAD/Source/rptq/store/MADStoreSchema.m` and `MAD/Source/MADQL/MADQLDocumentPersistence.h` |

Three rules hold in every profile:

1. **No secret or endpoint is in the program.** In the standalone profile the caller binds
   a logical source name to a configured source and supplies authorization. In the document
   profiles the source symbol names a stored `RptqDatabase` row (or a bindings-file source
   for `save`); the document records non-secret endpoints, never credentials. The program
   never carries a host, port, database, username, password, or connection string.
2. **No layout is in the program.** Standalone programs have none. Document profiles
   preserve the layout, bind layout elements to stable public output fields, and never
   express layout in program text; `save` generates a table layout and layout interchange
   is a separate CLI surface.
3. **Outputs are the program's business.** Modern programs require explicit outputs, and
   they determine the persisted public result columns; fields used only for joins, filters,
   grouping or ordering remain private. The legacy `MADQL 1;` profile keeps its narrower
   all-captured-fields leaf rule.

The document profiles preserve query identity, layout, groups, sources, and metadata.
`save` creates a new document; `apply` writes a new file and never edits its input in place.

### 1.1 Implemented profiles

| Capability | Standalone profile | Modern document profile | Legacy `MADQL 1;` editing profile |
| --- | --- | --- | --- |
| Base document | Optional; none required | Created by `save`; required for `emit`/`apply` | Required for `emit`/`apply`; `save` creates one |
| Source binding | Caller binds logical names to configured sources | Persisted logical source symbols in `RptqMADQLSource`; non-secret endpoints in existing `RptqDatabase` rows | Source symbols derived from leaf names or document stem |
| Authorization | Caller supplies credentials outside the text | Caller supplies credentials on refresh; `emit`/`apply` are offline | Caller supplies credentials only for live capture; `emit`/`apply` offline |
| Leaf projection | Explicit ordered outputs | Explicit ordered public outputs; private fields hidden; `SELECT *` bound against catalog | Explicit list of every captured schema field; keys default to field names |
| Expressions, joins, grouping | Full candidate-2 grammar | Persisted expression/join/relation/group/order trees | Predicates over fields and literal values; single equality joins; aggregates/`GROUP BY` refused |
| Parameters | Declared typed parameters on `run`/`check`/`plan` | Declarations persisted in `RptqMADQLParameter`; supplied on `refresh`/`export`; no defaults | No document parameter declarations; legacy `check --for-save` refuses `--param`/`--params` with `E_UNSUPPORTED` |
| Result schema | Defined by the program | Public root outputs; `describe`/`query`/`validate` report driver `madql` | Active-plus-required document fields |
| Persistence | Text only | Revision-5 normalized tables plus canonical text/digest | Legacy query graph rows |
| Apply | Not applicable | Semantic output matching; alias/reorder/predicate/join/order edits preserve layout and field identities | Replaces predicates and one sort; structural changes refused |

The existing SQL-entry compiler is not used by `madql save`/`emit`/`apply`: SQL entry
replaces a query by delete-and-recreate and can orphan layout references. The modern
document profile uses the revision-5 extension plus stable query/field bridge rows; the
legacy profile uses the query graph's factories, preserves existing field identity, and
refuses a structural change (`E_UNSUPPORTED`) rather than recreating a query.

---

## 2. Document representation and projection

### 2.1 The stored definition and query graph

A legacy document stores a graph of `RptqQuery` rows. Each query owns zero or more
`RptqQueryTable` rows (a `RptqDatabaseSchemaTable` or an `upstreamQuery`), one
`RptqQueryField` per schema field, `RptqQueryLinks`, AND-ed `RptqQueryPredicate` rows,
`RptqQueryGroup` rows (field, direction, weight and report group sections), and
`sqlSourceText`/`override`/`overrideText`/`cachedText`. These entities and columns are
declared in `MAD/Source/rptq/store/MADStoreSchema.m`; join types are in
`MAD/Source/MADQueryLinkType.h` and predicate operators in `MAD/Source/MADPredicateOperator.h`.

A **revision-5 modern MADQL document** keeps that portable store and adds the normalized
`RptqMADQL*` extension tables. `RptqMADQLProgram` has one marker row with `formatVersion`
(1), `languageVersion` (1, or 2 with the Stage 3D extension tables and `madql-extended` capability), `definitionDigest` (`sha256:` plus 64 lowercase hex digits of
the canonical text), `rootNodeID`, and retained canonical text. The normalized tree stores
ordered `RptqMADQLSource` symbols (each pointing at a non-secret `RptqDatabase` row),
`RptqMADQLParameter` declarations, `RptqMADQLQueryNode` rows with stable node IDs (`q0`,
`q1`, … in source order) and lexical scope, `RptqMADQLSelectItem`, `RptqMADQLRelation`
(table/derived/join trees with explicit join kinds, ON expressions and parentheses),
`RptqMADQLExpression`/`ExpressionArgument` and `RptqMADQLNamePath`, and `RptqMADQLOrderKey`
(separating row `ORDER BY` from `REPORT GROUP BY`). `RptqMADQLOutput` maps each node's
ordered public outputs to stable `RptqQueryField` bridge rows; each query node also has a
`RptqQuery` bridge row. The structured rows are authoritative; canonical text is secondary,
regenerated from the rows and verified against the retained text and digest on every read.
No credentials, runtime parameter values, defaults or result rows are stored.

The container writes header minor 1 and `requirements.plist` declaring `madql-definition`,
`query-composition`, and (for language version 2: compound queries, scalar functions,
`CAST`, or remainder) `madql-extended` (see the [container chapter](../02-container.html));
an older reader refuses an unrecognized required capability before opening the store.
Language-version-2 documents store the `RptqMADQLQueryExtension` and
`RptqMADQLExpressionExtension` rows and are refused by older readers; baseline programs
remain language version 1 with no extension rows (the two extension tables exist empty
and are tolerated by older readers) and keep their capability list. Opening, validating or emitting never rewrites
the archive. A damaged, partial, missing, duplicate, unknown-version or mismatched
definition fails with `MADStoreErrorInvalidMADQLDefinition` and `reason` (`missing_program_marker`,
`missing_extension_table`, `unsupported_format_version`, `unsupported_language_version`,
`invalid_definition_digest`, `invalid_root_node`, `contradictory_store_version`,
`secondary_text_mismatch`, `digest_mismatch`, dangling/cycle/mapping errors); there is no
fallback to the legacy query graph.

### 2.2 Leaf outputs, active fields, and stored projections

A legacy leaf query has no stored `SELECT` list. Its generated `SELECT` is the set of
fields the report's data elements, aggregate elements, barcode elements, links, groups and
downstream consumers require — `MADQueryActiveQueryFields` — and column names are generated
`"<queryAlias>"."<schemaField>"` aliases sorted by the alias
(`MADQuerySelectExpressionActiveFields`). The all-fields form is a designer preview;
refresh uses the active set. The `outputKey`/`outputIndex` columns exist on every field
row, but the legacy leaf compiler ignores them. A legacy composing query uses
`orderedOutputFieldsWithError:` (fields with a non-empty `outputKey` ordered by
`outputIndex`).

A modern revision-5 query node stores `projectionMode = 1` (explicit public outputs). Its
ordered `RptqMADQLOutput` rows define the public result columns in written order, with
stable keys; bindings and `RptqMADQLSelectItem` rows preserve aliases and projection order.
Fields used only in joins, filters, grouping, ordering or child outputs remain internal
node outputs (private/hidden fields) and are never exposed as root outputs or layout fields
unless explicitly selected. Layout elements, groups, sorts, links, predicates and formulas
bind to the public root output's stable `RptqQueryField` identity; an element cannot bind to
a hidden or internal field. A root with no public outputs is invalid.

#### 2.2.1 Leaf projection in MADQL 1

The legacy `MADQL 1;` profile does not accept `SELECT *`: the parser rejects it with
`E_UNSUPPORTED`. It requires a leaf program to list every captured schema field exactly
once, in any order; `save` stores one `RptqQueryField` per schema field and `emit` writes
them in canonical field-name order. The runtime columns of a saved legacy document remain
the active-plus-required fields of §2.2, not the written program order: the generated table
layout binds the output fields left to right in the program's output order, and refresh
selects the fields the layout, links, groups and parents require. A leaf output alias is
refused with `E_UNREPRESENTABLE` by `save`, `check --for-save` with a snapshot, `apply`
and `emit`.

Modern candidate-2 programs may use `SELECT *` (resolved against the catalog and stored as
the star item, never expanded into hidden columns), explicit output aliases, subset
projections, ordered outputs, expressions, `DISTINCT`, grouping and dynamic `WITH`/derived
relations. `madql save` persists those outputs as the public projection; `madql apply`
matches outputs by semantic identity rather than ordinal alone.

#### 2.2.2 A leaf with a layout, a group, and a parent requirement

Take a legacy `Customer` leaf with fields `CustomerID`, `CompanyName`, `City`, `Phone`,
and `Country`; its layout displays `CompanyName`, the query groups on `City`, and a
composing parent joins on `CustomerID`. The engine selects `CompanyName` (element), `City`
(group) and `CustomerID` (parent required field), yielding generated aliases
`"Customer0"."City"`, `"Customer0"."CompanyName"`, and `"Customer0"."CustomerID"`, sorted by
the full alias. `Phone` and `Country` are not active. Adding a `Phone` label appends it to
the active set; removing references drops fields unless another element, link, group or
parent requires them. With no layout, group, link or parent requirement the active set is
empty and legacy refresh fails with code 5774. In a modern revision-5 document the layout
binds only to explicit public outputs; adding an output requires a program edit and
reapplication, and an output referenced by layout cannot be removed.

#### 2.2.3 The field-selection modes

| Mode | What is selected | Where it is used | Addressable by a consumer |
| --- | --- | --- | --- |
| Active plus required (legacy refresh) | Elements, links, groups and downstream required fields | `MADQueryFull` with `onlyActiveFields:YES`; legacy refresh | Every selected column in the leaf result |
| All fields | Every field of every query table | Designer preview; `serve` `query` fallback; `SQLOnlyActiveFields:NO` | No; it is not the refresh result |
| Explicit ordered public outputs (standalone and revision-5) | Public outputs; internal/private fields stay hidden | Standalone executor; modern document refresh, layout and export | Only the public outputs |

#### 2.2.4 Finding the effective schema

A legacy leaf's effective columns depend on the document context: its layout elements,
links, groups and the parent's required fields. A revision-5 node's public columns are its
stored ordered outputs.

| Surface | What it reports | Is it the effective schema? |
| --- | --- | --- |
| one-shot `mad describe` | A legacy leaf's compiled active-field columns/output keys; a composing or revision-5 node's ordered public outputs; a revision-5 document reports `driver: "madql"` | Yes for a revision-5/composing node's public outputs; legacy leaf output is the active projection, not the retained result schema |
| `serve` `describe` with `query` | Every per-table field of a leaf under stored-alias keys, or a composing node's ordered outputs; works before refresh | No for a leaf; it is the candidate field list, not the result columns |
| `layout-model --query N` | Sections, elements, field bindings | No; it shows which fields the layout selects |
| `node-result --query N` | The retained result's actual `columns` and `rows` | Yes, after a refresh; authoritative for a leaf and a node |
| `export --query N --format json` | The node's actual columns and rows | Yes; `json-report` is root-only |
| one-shot `mad query` | Generated SQL for a legacy/composition query; canonical MADQL text with `driver: "madql"` for a revision-5 document | The SQL or canonical program, not a schema |
| `serve` `query` | All-fields SQL first, active SQL fallback | No; the fallback is a preview, not the refresh query |

One-shot `mad describe` derives legacy leaf columns from the compiled active-field query
and reports generated query-alias keys; `serve` `describe` reports every field of the
leaf's query tables using stored-alias keys. A revision-5 document reports `driver:
"madql"` with its ordered public outputs and omits synthetic output tables from `tables`;
`mad validate` validates the stored definition (marker, version, digest, tree, bridge and
canonical text) and with `--live` binds it against the live catalog. `mad query` on a
revision-5 document prints the canonical MADQL text and includes the bridge graph in
`--json`. `mad inspect` lists the stored query bridge rows for a revision-5 document and
never rewrites the archive. `node-result` or a node export remains the authoritative read
of actual result columns and order.

#### 2.2.5 The public-schema contract (implemented for revision 5)

Revision 5 resolves the earlier public-schema question for modern documents. Every node
stores projection mode 1: its ordered public outputs are the only outward-visible columns;
internal fields, join keys, filter/group/sort expressions and child outputs are private
node state and are not exposed at the root unless selected. Legacy revision 2–4 documents
keep the active-plus-required behavior unchanged and are never migrated implicitly.

| Design | Public schema | Join keys | Status |
| --- | --- | --- | --- |
| A. Outputs only | `outputKey` fields in `outputIndex` order | A parent join key must be an output | Superseded by B for revision 5 |
| B. Outputs plus hidden keys | Explicit public outputs plus internal/private fields | Private fields can be used by the node but are not exposed outward | Implemented for modern revision-5 documents (projection mode 1) |
| C. Active-plus-required | The whole active-plus-required result | Any schema field | Retained for legacy revision 2–4 documents |

### 2.3 Table aliases, sources and input names

A legacy `RptqQueryTable` carries a stored alias; SQL-entry computes aliases and the
generated SQL uses a separate query alias carrying the index. The legacy editing profile
accepts an optional `AS` alias on each input, stores and emits it; a leaf's input alias
defaults to its table name. `apply` requires a legacy leaf program's table name and alias
to equal the stored values and refuses changes. Modern programs persist logical source
symbols in `RptqMADQLSource` independently of query names and aliases; multiple source
symbols may resolve to one `RptqDatabase` row (for example `employees` and `periods` sharing
one SQLite file), and qualified table paths are persisted in `RptqMADQLNamePath` with
decoded components and quote flags. Source symbols, physical table bindings and root/nested
structure are structural in modern `apply`: adding, removing or rebinding them is refused
with `E_UNSUPPORTED` (`source_binding_change`/`structural_change`).

A modern query's inputs are table paths (`<source>.<table> [AS alias]`), derived tables
(`(query) AS alias`), or `WITH` names; references are qualified by alias and must resolve
within the lexical scope. Input aliases are unique within a query; duplicate aliases are
`E_DUPLICATE`/`E_SYNTAX` as appropriate. The canonical printer always emits an explicit
`AS` alias for table relations and derived relations.

### 2.4 Joins and predicates

The legacy store holds links with `INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`,
`RIGHT OUTER`, and `FULL OUTER`. In the legacy editing profile the program accepts only
`INNER`, `LEFT`, `RIGHT`, and `FULL`, each with one `ON` equality (optional `OUTER`); other
join words are syntax errors. Stored `INNER` and `EQUI` are read as inner joins; stored
`NATURAL` and `CROSS` links are refused (`E_UNREPRESENTABLE`) rather than silently emitted
as `INNER JOIN`. A legacy leaf reads exactly one table and has no joins; a composing query
connects each input with one equality.

A legacy predicate has one operator (`=`, `<>`, `>`, `>=`, `<`, `<=`), a left field, and a
right field or stored value string; predicates are AND-ed in written order. There is no
`OR`, `IN`, `LIKE`, `BETWEEN`, function, subquery, `NOT`, `IS NULL`, or `NULL` literal in
the legacy grammar. A string literal containing a backslash is `E_UNREPRESENTABLE`. The
stored predicate keeps only the decoded string; emission chooses quoting from the left
field's driver type. A value compared to a numeric-typed left field must be a safe SQL
numeric literal (`[+-]?` ASCII digits with an optional decimal point; no whitespace,
exponents, quotes or SQL syntax); otherwise save/check/apply/emit refuse with
`E_UNREPRESENTABLE` instead of injecting it unquoted. Non-numeric left fields always emit a
single-quoted literal, even when the value looks numeric. A value on the left side is
refused (`E_UNREPRESENTABLE`).

Modern revision-5 programs store full expression trees: join relations with `INNER`,
`LEFT`, `RIGHT`, `FULL` (with optional `OUTER`), arbitrary `ON` expressions, parenthesized
join trees and explicit alias per relation; predicates and expressions preserve literal
kind, integer/decimal text and exact scale, boolean, `NULL`, temporal literal kind and
timezone text, operators, `CASE` branches, `COALESCE` arguments, aggregates (with
`DISTINCT` and `*`), and parameter references. `NATURAL` and `CROSS` joins are not in the
modern grammar (`E_SYNTAX`). Canonical emission prints explicit `AS`, unambiguous joins,
necessary parentheses and exact literal spelling; the structure, not the text, is
authoritative. Local comparisons use the semantics of §0.1.1; MySQL rejects `FULL JOIN`
with `E_UNSUPPORTED`.

### 2.5 Groups are presentation as well as definition

A legacy `RptqQueryGroup` is both a query-level sort key and the owner of report group
header/footer sections. The legacy SQL generator never emits `GROUP BY`; grouping and
aggregation are computed over the materialized SQLite table. The legacy editing profile
refuses `GROUP BY` and aggregate outputs in a program with `E_UNREPRESENTABLE` ("use layout
group bands"); `emit` omits groups and `apply` preserves every group and its sections.

Modern programs distinguish three clauses that are stored and emitted separately:
relational `GROUP BY` (with optional `HAVING` and aggregate outputs) reduces rows in the
materialized result; `REPORT GROUP BY` is persisted presentation metadata for report group
keys (order keys, not an aggregate grouping clause) and is preserved across emit/apply;
`ORDER BY` controls the persisted result row order, including direction and `NULLS
FIRST`/`LAST` (canonical emission writes `ASC`/`DESC` and only `NULLS FIRST` when explicit;
`NULLS LAST` is the default and omitted). Row ordering and report group keys stay distinct;
a `REPORT GROUP BY` key does not imply relational grouping or override `ORDER BY`. Report
presentation grouping and aggregate elements continue to run over the materialized result.

### 2.6 Composition and per-node reports

Every node in a composition is a complete report with its own query and layout; the root is
the document's default node, not the only report ([Composition Reports](../composition.html)).
A non-root node not upstream of the root is still a legal, viewable report. A node may be
consumed by more than one query and to any finite depth; the graph must be acyclic. Modern
revision-5 documents store shared intermediate/`WITH` nodes once, keyed by stable node ID,
and execute them once per refresh. `madql emit` prints the stored structured definition;
`madql apply` refuses adding, removing or reordering query blocks, `WITH` definitions or
derived relations (`structural_change`), while preserving untouched nodes and their
bridge/layout identities.

---

## 3. Document persistence and authoring profile

The modern document profile is implemented on current master by `check --for-save`,
`madql save`, `madql emit`, and `madql apply`, backed by
`MADQLDocumentPersistence`, `MADQLDocumentAuthoring`, `MADQLDocumentRefresh` and the
revision-5 store extension. Program text contains no store ids and no `ID` keyword: sources,
queries and outputs are named by program-local symbols and aliases. `save` allocates store
identities and writes a new revision-5 document; `emit` reads an existing document; `apply`
writes a new document from a base.

### 3.1 Program examples

A modern single-source program saved to `sales.mad` is:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
```

`madql emit sales.mad` regenerates canonical text from the stored structure:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

The canonical printer uses four-space indentation, expands multi-item `SELECT` lists and
single-key `ORDER BY` one key per line, writes explicit `AS` aliases, uppercase keywords
and all identifiers quoted only when required; it ends with one semicolon and one final LF
and never includes comments, spans or whitespace from the input. It emits `PARAMETER`
declarations first in declaration order; `GROUP BY`, `HAVING`, `REPORT GROUP BY` and
`ORDER BY` appear in that order; joins print `INNER JOIN`/`LEFT OUTER JOIN`/`RIGHT OUTER
JOIN`/`FULL OUTER JOIN`; literals preserve exact integer/decimal spelling and temporal
keywords (`DATE`/`TIME`/`TIMESTAMP`/`TIMESTAMPTZ` strings are single-quoted). Re-parsing
the canonical text and re-emitting it is byte-for-byte identical.

A parameterized program saved and refreshed from the command line:

```
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY
    r.InvoiceRowId ASC;
```

The stored definition preserves declaration order, types and precision/scale/nullability;
runtime values are never stored. `mad refresh parameter.mad --param minimum=1` binds and
validates the value before credentials or source connections; `mad export parameter.mad
--format csv --param minimum=1 --out rows.csv` does the same for a live export. Omitting a
declared parameter, supplying an unknown or duplicate value, a type mismatch, a null for a
non-null declaration, or a decimal outside its precision/scale fails before any source is
opened; the previous publication is preserved.

The legacy `MADQL 1;` editing profile remains available for legacy documents. Its narrow
shape is shown in §4–§6: a leaf lists every captured schema field, predicates compare a
field with a value or field, and composing queries join children by equality.

### 3.2 Scope and representability limits

Modern document representability (revision 5) covers the candidate-2 constructs admitted
by §0.1.1 and persisted by the normalized extension: `PARAMETER` declarations and
references; `WITH`/nested derived queries and shared nodes; ordered public outputs,
aliases, `SELECT *`, `DISTINCT`; expressions, `CASE`, `COALESCE`, aggregates, `GROUP BY`,
`HAVING`, `REPORT GROUP BY`; typed literals; `INNER`/`LEFT`/`RIGHT`/`FULL` joins with
arbitrary `ON`; `ORDER BY` with `NULLS FIRST`/`LAST`; and multiple source symbols. Stage
3D extends the same revision-5 definition with language version 2 for compound queries
(`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), scalar functions, `CAST`
and remainder, persisted in `RptqMADQLQueryExtension`/`RptqMADQLExpressionExtension` and
gated by capability `madql-extended`; direct cross-source joins keep language version 1. `save`
requires source bindings and a schema from `--snapshot` or live capture; the resulting
document is container 1.1 with `madql-definition` and `query-composition` and store revision
5. The extension refuses a program whose plan has no bound physical source table
(`missing_source`), whose expression/literal/type cannot be represented exactly, or whose
stored structure fails readback binding, rather than writing a lossy document. `apply`
requires an existing revision-5 document and refuses source-symbol or physical binding
changes, adding/removing/reordering query blocks, `WITH` definitions or derived relations,
ambiguous output matches, removal of a layout-referenced output (`removed_field_referenced`
with dependent element/group/formula/sort/link/predicate identifiers), and changes to a
layout-referenced output's kind or decimal scale (`incompatible_type_change`). Formula
elements are stored source text and are not evaluated or rendered by this build: during
`apply`, output references are resolved from the original formula tokens against the
formula element's owning query or layout scope and replaced simultaneously when output
aliases change, preserving repeated, qualified, bare and quoted/escaped bracket, brace,
dollar-brace, backtick and double-quoted reference forms while leaving literals, comments,
captions, metadata and unrelated nodes unchanged. A formula whose syntax or reference cannot
be resolved safely, or whose new name cannot be represented in the original token form, is
refused before publication with `E_UNSUPPORTED` and the affected formula element ID.

Materialized SQLite cache values follow an exact-value policy: non-finite floating values,
negative zero in typed floating columns (SQLite `REAL`/`NUMERIC` affinity normalizes its
sign), non-integral or out-of-range integers including unsigned overflow, malformed or
out-of-range exact decimals, text that cannot be encoded as UTF-8 and blobs beyond the
SQLite byte limit are refused during binding/materialization with `E_UNREPRESENTABLE`
instead of becoming `NULL` or approximate values. Empty text, embedded-NUL text, zero-byte
blobs and SQL `NULL` remain distinct. A failed refresh publishes no partial rows and
preserves the previous generation.

Legacy `MADQL 1;` representability remains as before:

| Construct | Result | Notes |
| --- | --- | --- |
| Leaf reading not exactly one table | `E_UNREPRESENTABLE` | Split into one query per table and join in a composing query |
| Leaf omits or repeats a captured field | `E_UNREPRESENTABLE` | Missing fields are named in sorted order |
| Aggregate output or `GROUP BY` in a legacy query | `E_UNREPRESENTABLE` | Document aggregates use layout elements and group bands |
| More than one ordering | `E_UNREPRESENTABLE` | A legacy stored query has one sort field |
| Leaf output alias | `E_UNREPRESENTABLE` | A legacy leaf exposes its field names; use a composing projection |
| Duplicate output key | `E_SYNTAX` | Editing-profile diagnostic |
| String literal containing a backslash | `E_UNREPRESENTABLE` | Portable legacy predicate values cannot store it safely |
| Repeated composing input alias | `E_UNREPRESENTABLE` | A legacy composing query cannot self-join the same input |
| Composing joins not equal to inputs minus one | `E_UNREPRESENTABLE` | One equality per joined input |
| `NATURAL`, `CROSS`, `EQUI` join words | `E_SYNTAX` | Not in the legacy editing grammar |
| Applying a structural change | `E_UNSUPPORTED` | Table, alias, fields, join, input, or output-binding change |

Saving a legacy program creates the source rows, schema, query graph, structural sections
for non-root nodes, and a generated editable table layout for the root: a report-header
title label, page-header column headings, and detail data fields in the root program's
output order. `save` always writes `"layout": true`; it does not create a layout-free
report.

---

## 4. Concrete syntax for the legacy `MADQL 1;` editing profile

The modern grammar is §0.1.1. This section records the historical `MADQL 1;` grammar
retained only by the legacy editing profile (`MADQLProgram`/`MADQLCheck` and
`MADCLIEditingProfile`). It adds no `ID` keyword and no store identifier production. Its
keywords include `MADQL`, `SOURCE`, `QUERY`, `ON`, `AS`, `SELECT`, `FROM`, join words
(`INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`), `WHERE`, `AND`, `GROUP`, `BY`,
`ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`, `MAX`, `AVG`.

The concrete form is:

- `MADQL version ;` must start the program; version other than `1` is `E_VERSION`. A modern
  `SELECT`/`WITH`/`PARAMETER` program is not legacy syntax: the authoring commands route it
  to the modern path, and the legacy parser itself does not accept it.
- `SOURCE name ;` declares a source symbol; `QUERY name [ON source] AS SELECT ... FROM ...
  [joins] [WHERE ...] [GROUP BY ...] [ORDER BY ...];` declares each query; `ROOT name;`
  names the returned query. A query with `ON` is a leaf reading physical tables of that
  source; a query without `ON` is composing over query symbols.
- Inputs accept optional `AS` aliases; a join has one `field = field` equality; predicates
  compare a left field with a right field, string or integer and are AND-ed; ordering has
  at most one key in the legacy profile; a leaf must be a single query, and several queries
  require a composing root. Aggregates, `GROUP BY`, ordering terms beyond one, `SELECT *`,
  expressions, `OR`, `IN`, `LIKE`, `BETWEEN`, `DISTINCT`, subqueries and parameters are
  outside the legacy profile or grammar.
- Quoted names are double-quoted with doubled quotes; strings are single-quoted with
  doubled quotes; integers are an optional `-` and ASCII digits with no exponent. A
  backslash in a string literal is `E_UNREPRESENTABLE`.
- The legacy editor rejects the modern grammar at parse time; modern commands do not
  accept `MADQL 1;` programs and return `E_VERSION`.

---

## 5. Static semantics of the legacy editing profile

The modern checker (`MADQLChecker`/`MADQLBinder`) produces `E_SYNTAX`, `E_DUPLICATE`,
`E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`,
`E_UNSUPPORTED` and `E_LIMIT` diagnostics with zero-based, end-exclusive UTF-8 byte spans.
The legacy editing profile's diagnostics come from `MADCLIEditingProfile` and use
`E_UNREPRESENTABLE`, `E_BINDING`, `E_SYNTAX`, and `E_SNAPSHOT`, with a diagnostic object
carrying `code`, `message`, optional `query`, optional `field`, optional `reason`, and
`span` (`startByte`/`endByte`, or `null`). `check --for-save` routes modern candidate-2
programs to the shared checker/binder and validates `saveable` against a snapshot or live
catalog; legacy `MADQL 1;` programs use the editing-profile representability checks.

### 5.1 Namespaces, identity, and membership

1. A source symbol and a query symbol are program-local names. Each query symbol must be
   unique (`E_SYNTAX` in the legacy editing profile; `E_DUPLICATE` in the modern checker).
   Source and query symbols are separate namespaces. Modern programs reference sources
   through qualified table paths and derived/`WITH` names through aliases; legacy canonical
   emitted query symbols are the stored query name, `main` for a single unnamed report
   query, or `q<queryID>` when unnamed in a multi-query document, with `_2`, `_3`, … suffixes
   for duplicates; legacy source symbols are the leaf query name in a composition or the
   document filename stem for a single-leaf report.
2. No store id appears in a document profile program. Legacy `apply` matches each program
   query to an existing query by stored `RptqQuery.name` (single unnamed leaf positionally);
   a program query that matches no existing query is `E_BINDING`. Modern `apply` matches
   stored query nodes structurally and by source/table bindings; it cannot create or delete
   a query block or change root/nested structure.
3. A declaration's source symbol must resolve: `save` requires a binding and captured schema
   for every used source (from snapshot files or live capture); `check --for-save` requires
   `--bindings` plus `--live` or `--snapshot`; `apply` requires the document to have the
   source, or for a modern document the same source symbol set and physical table binding.
   An unknown source is `E_BINDING`; a missing, incomplete or mismatched snapshot is
   `E_SNAPSHOT` (or `E_INPUT` for an unreadable snapshot file).
4. Modern `WITH` names and derived aliases are lexically scoped; duplicate names in one
   scope are `E_DUPLICATE`, unresolved references `E_REFERENCE`, and cycles `E_CYCLE`. A
   shared node is stored once and reused by every parent.
5. Forward references are legal where the grammar allows them; dependency order is
   resolved before execution. A cycle is `E_SYNTAX` in the legacy profile and `E_CYCLE` in
   the modern checker.

### 5.2 Inputs and aliases

1. In a modern query, a table relation is `<source>.<table>` (with optional extra
   components), a derived relation is `(query) AS alias`, and a `WITH`/derived reference uses
   its name or alias; the binder validates physical tables/fields against the catalog and
   resolves aliases lexically. A legacy leaf's single input is a physical table of the
   query's declared source, resolved against that source's captured schema; a quoted name
   matches exactly.
2. In a legacy composing query, every input is a declared query symbol that is not the
   query itself and does not create a cycle (`E_BINDING` for an undeclared child,
   `E_SYNTAX` for a cycle). A leaf input and a query input cannot share one `FROM`/join
   chain.
3. An input alias defaults to the input name; an explicit `AS <name>` is stored. A legacy
   leaf's table name and alias are structural in `apply`: changing either is
   `E_UNSUPPORTED`. A legacy composing input's alias must be unique within the query; a
   repeated alias is `E_UNREPRESENTABLE`. Modern aliases must be unique within their scope.
4. Every field reference is qualified by an input alias (or resolved from a single input
   scope) where required. A reference to an alias not in scope is `E_BINDING` (legacy) or
   `E_REFERENCE` (modern); a field not on that input's schema or output list is `E_BINDING`
   (legacy) or `E_FIELD` (modern).

### 5.3 Projection

1. A legacy leaf's output list must contain every captured schema field exactly once.
   Missing fields are `E_UNREPRESENTABLE` naming them in sorted order; selecting a field
   more than once is `E_UNREPRESENTABLE`. An aggregate output is `E_UNREPRESENTABLE`.
2. A legacy leaf output's key is its explicit `AS` name or field name; a duplicate key is
   `E_SYNTAX`. A leaf output alias is refused by `save`, `check --for-save` with a
   snapshot, `apply` and `emit` (`E_UNREPRESENTABLE`); the stored leaf uses schema field
   names.
3. A legacy composing query's projection must be a non-empty output list; each output is
   `<input>.<childOutputKey> AS <key>` (explicit key or child output key). The input alias
   and child output key must resolve (`E_BINDING`); a duplicate key is `E_SYNTAX`; an
   aggregate output is `E_UNREPRESENTABLE`.
4. A modern select item is `*`, `name.*` or an expression with an optional explicit or
   implicit alias. Output order is the written order and becomes the node's ordered public
   outputs and `RptqQueryField` output keys/indices. `SELECT *` is stored as the star item,
   never expanded into hidden columns; it resolves at bind time against the catalog. A
   field used only in a join, filter, group, order or child output is internal/private and
   is not a public root output.
5. Canonical `emit` for a legacy leaf sorts fields by schema field name, then query-field
   identifier; a legacy composing query orders outputs by `outputIndex`. A modern emitted
   document preserves the stored public output order and explicit `AS` aliases.

### 5.4 Joins

1. A legacy leaf has no joins: joining two tables in one leaf is `E_UNREPRESENTABLE`. A
   legacy composing query must have one join per input after the first
   (`joins.count + 1 == inputs.count`); otherwise `E_UNREPRESENTABLE`.
2. A legacy join has exactly one equality, `left = right`; both sides are fields and both
   resolve to child output keys. The join kinds are `INNER`, `LEFT`, `RIGHT`, and `FULL`;
   `OUTER` is accepted after `LEFT`, `RIGHT`, or `FULL` and omitted by legacy `emit`.
3. Stored links with other types (`EQUI`, `NATURAL`, `CROSS`) are outside the legacy
   profile: `EQUI` reads as inner; `NATURAL` and `CROSS` are refused with
   `E_UNREPRESENTABLE`, and legacy `emit` does not lower them to `INNER JOIN`. The graph
   must be acyclic; cycles are `E_SYNTAX` (legacy) or `E_CYCLE` (modern).
4. Modern joins use the full join tree with arbitrary boolean `ON` expressions and
   optional parentheses; `NATURAL` and `CROSS` are `E_SYNTAX`, and MySQL rejects `FULL
   JOIN` at execution with `E_UNSUPPORTED`. `apply` refuses changes to source symbols,
   physical table bindings and query-block structure.

### 5.5 Predicates

1. Legacy predicates are `field operator (field | literal)`; the left field and a right
   field resolve against the input alias and schema field (leaf) or child output key
   (composing). A literal is a string or number; its stored form is the decoded string. A
   string literal containing a backslash is `E_UNREPRESENTABLE`.
2. Legacy predicates are AND-ed in written order; duplicate predicates are redundant, not
   errors. There is no `OR`, `IN`, `LIKE`, `BETWEEN`, function, subquery, `NOT`,
   `IS NULL`, or `NULL` literal in the legacy grammar. Modern predicates are arbitrary
   boolean expressions with the operators and literals of §0.1.1.
3. A legacy predicate whose operands cannot be compared faithfully is `E_TYPE` in a
   composing query; a leaf predicate follows its driver's comparison. Legacy `apply`
   replaces all predicates on each edited query and binds them to existing field rows. A
   value compared to a numeric-typed left field must be a safe SQL numeric literal; unsafe
   values are refused by `save`, `check --for-save`, `apply` and `emit` with
   `E_UNREPRESENTABLE` rather than emitted unquoted. Non-numeric fields always quote the
   literal, even if it looks numeric.
4. `ORDER BY` in the legacy profile accepts at most one ordering; more is
   `E_UNREPRESENTABLE`. Its field must resolve to a captured field (leaf) or child output
   key (composing), otherwise `E_BINDING`. `ASC` is the default; legacy `emit` always
   writes `ASC` or `DESC`. Modern `ORDER BY` accepts multiple order keys with direction and
   `NULLS FIRST`/`LAST`; `REPORT GROUP BY` keys are stored separately.
5. Legacy `emit` writes predicates without parentheses and with quoting chosen from the
   left field's type; the output self-parses and re-emits identically. A predicate with a
   value on the left, an absent right operand, an unknown operator, or a field outside the
   query is refused with `E_UNREPRESENTABLE` and no partial text.

### 5.6 Root and reachability

1. Exactly one root query is required: `ROOT <query symbol>;` in the legacy grammar, or
   the single top-level query (after optional `WITH`/`PARAMETER`) in modern text. An
   unknown legacy root is `E_BINDING`; a modern root diagnostics uses `E_ROOT`.
2. A single-query legacy program must be a leaf (`QUERY ... ON ...`); a single composing
   query is `E_UNREPRESENTABLE`. A program with several queries must have a composing root;
   a leaf root with several queries is `E_UNREPRESENTABLE`. Modern programs use nested
   `SELECT`/`WITH` relations instead of top-level `QUERY` blocks.
3. A query not upstream of the root is legal in a legacy composition and independently
   viewable; `emit` declares it and `apply` can target or preserve it like any other query.
   A query may feed several consumers; the graph must be acyclic. Modern shared/`WITH`
   nodes execute once; every stored node must be reachable from the root, and cycles,
   duplicate IDs and invalid scope parents are refused.
4. In a standard legacy single-query report there is no stored root row; `emit` names the
   default leaf query as `ROOT main;` and `apply` preserves the rootless state. A revision-5
   document always stores its root node and bridge query; opening, validating or emitting
   never changes it.

### 5.7 Offline and bound checks

| Command | Reads | Writes | Checks and connections |
| --- | --- | --- | --- |
| `run` / `madql run` | program, bindings or document | rows or file | grammar, symbols, references, outputs, live fields/types, credentials, parameters; connects |
| `check` / `madql check` | program, optional bindings/document | nothing | graph/document checks; `--live` or snapshot adds catalog checks; `--for-save` needs `--bindings` plus `--live` or `--snapshot`, validates saveability and reports `saveable`/`saveDiagnostics` |
| `plan` / `madql plan` | program, bindings or document | nothing | execution stages and SQL; no rows; `--live` optional |
| `madql save` | program, bindings, snapshots or live metadata | new `.mad` | modern: revision-5 persistence, canonical text/digest, bridge/layout; legacy: editing-profile diagnostics and generated layout; live capture connects for password sources |
| `madql emit` | `.mad` | text to stdout or `--out` | offline; modern: regenerated canonical text verified against stored digest; legacy: profile/shape and canonical self-parse; no credentials |
| `madql apply` | program, base `.mad` | new `.mad` | offline; modern: semantic output matching, layout/type/source refusals, transactional staged write; legacy: document schema, profile and structural checks; optional `--if-match`; no credentials or bindings |

`check --for-save` reports `saveable`, `saveDiagnostics` and adds `save-profile` to
`checksPerformed`. Modern programs validate against the supplied snapshot (offline, no
AUTH/`--live`/TLS options) or the live catalog; `--live` and `--snapshot` are mutually
exclusive. A modern program with no bound physical source table is refused with
`E_UNREPRESENTABLE` (`missing_source`); when a save-profile check fails, the command exits
6 and `saveable` is false. Legacy programs evaluate save-profile representability against
the captured schema and reject `--param`/`--params` with `E_UNSUPPORTED`. Without `--bindings`
or `--against`, `check` reports `level: "graph"`; with bindings but no catalog it reports
`documentChecks: "pending"`. Snapshot mode is offline and rejects auth, `--live` and TLS
options; snapshot `logicalName` must match a source, and a single-source snapshot without
`logicalName` inherits the program's sole source symbol. `apply` performs the same checks
against the document and has no force mode.

---

## 6. Serialization, apply, and preservation

`emit` and `apply` are the document profiles' serialization operations. They are offline;
neither connects to a source. `save` is the reverse operation: it lowers a checked program
into a new document with sources, schema, definition, sections and a generated table
layout.

### 6.1 Canonical text and emit

`madql emit DOC [--out PATH]` writes one UTF-8 program with a final LF and no BOM. For a
revision-5 document it regenerates canonical text from the normalized rows and verifies the
retained text and `sha256:` digest on read; a mismatch is an integrity refusal, never a
fallback or repair. For a legacy document it emits the `MADQL 1;` canonical form. `--out
PATH` writes the file atomically, replacing an existing path; no `--out` or `--out -` writes
to stdout; `--json` requires `--out PATH` and reports `path` and `bytes` (otherwise usage
`E_USAGE`). `emit` reads the document only and never refreshes or writes a cache.

Canonical rules for modern documents:

1. `PARAMETER name TYPE [NULL];` declarations come first in declaration order, one per
   line, followed by a blank line when declarations exist; the root query follows.
2. The query begins with optional `WITH` definitions in written order (`WITH name AS`
   followed by a parenthesized query, commas between definitions), then `SELECT [DISTINCT]`,
   the ordered select items, `FROM` and the join tree, then `WHERE`, `GROUP BY`, `HAVING`,
   `REPORT GROUP BY` and `ORDER BY` in that order.
3. Keywords are uppercase; indentation is four spaces with nested relations indented; a
   multi-item select list or single-key `ORDER BY` expands one item/key per line; explicit
   `AS` aliases are always printed; joins print `INNER JOIN`, `LEFT OUTER JOIN`, `RIGHT OUTER
   JOIN` or `FULL OUTER JOIN`; `ON` expressions are indented under their join.
4. Identifiers are bare when they match `[A-Za-z_][A-Za-z_0-9]*`, are not reserved and are
   not dotted, and double-quoted with doubled quotes otherwise or when originally quoted;
   table paths keep their decoded components and quoting. Strings are single-quoted with
   doubled quotes; integers and decimals keep exact literal text; booleans are `TRUE`/
   `FALSE`; `NULL` is `NULL`; temporal literals are `DATE '...'`, `TIME '...'`,
   `TIMESTAMP '...'` or `TIMESTAMPTZ '...'`; parameters are `:name`.
5. Expressions print with minimal necessary parentheses by precedence; comparisons print
   `=`, `<>`, `<`, `<=`, `>`, `>=`; `IS [NOT] NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT]
   LIKE`, `AND`, `OR`, `NOT`, `CASE WHEN ... THEN ... ELSE ... END`, `COALESCE(...)` and
   aggregates print in canonical upper case with `DISTINCT`/`*` where stored. Order keys
   always print `ASC` or `DESC` and print `NULLS FIRST` when explicit; `NULLS LAST` is
   omitted. The final line gains `;`, followed by a single final LF.
6. The emitted text re-parses, re-binds against the document schema and re-emits
   byte-for-byte identically. Comments, spans, whitespace and layout state are not emitted.
7. `emit` ignores layout sections, elements, groups, source endpoints, credentials, runtime
   parameter values and other metadata: it writes the definition only.

Legacy `MADQL 1;` emit keeps its historical canonical rules (source declarations, dependency
order, `QUERY`/`ROOT` blocks, canonical field-name order on leaves, `ASC`/`DESC` and no
parentheses around predicates); it refuses unrepresentable shapes with `E_UNREPRESENTABLE`
and writes no partial text.

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`:

1. Parses the program, opens `DOC` offline, derives source descriptors and schemas from the
   document (no `--bindings`, credentials, or connection), and validates the program.
2. Rejects `--out` equal to `--against` (usage), an existing `NEW` (`E_CONFLICT`), and a
   mismatched `--if-match` SHA-256 of the input bytes (`E_CONFLICT`). The input is never
   modified in place.
3. For a modern program, requires `DOC` to be a revision-5 MADQL document
   (`E_UNSUPPORTED` otherwise), validates the stored definition and binds the program
   against the document's schema and parameter declarations. Outputs are matched by node
   structural key and normalized bound expression signature, never by ordinal alone; a
   rename updates the field name/outputKey while retaining the `RptqQueryField` identity,
   layout reference and formula references — formula source dependencies are resolved from
   the original tokens in the owning query scope and rewritten simultaneously while
   literals, comments, captions and unrelated metadata are preserved; unsupported formula
   syntax/bindings or unrepresentable rewrites fail before publication with the affected
   formula element ID; projection reordering changes result order without moving field
   identities. Predicate, join-condition and ordering edits are applied. Source-symbol
   set, physical table binding, query block/`WITH`/derived-relation addition, removal or
   reordering, root/nested structural changes, ambiguous output matches, removal of an
   output referenced by a layout element/group/sort/link/predicate/formula
   (`removed_field_referenced`), and changes to a layout-referenced output's kind or decimal
   scale (`incompatible_type_change`) are refused with dependent identifiers. A refusal
   writes nothing and leaves the input and any existing destination unchanged.
4. For a legacy program, matches queries by stored name (single unnamed leaf by position),
   checks structural identity (leaf table/alias/fields/input count/output keys; composing
   inputs/joins/output bindings) and refuses changes with `E_UNSUPPORTED`; then replaces
   predicates and the single sort on targeted queries, bound to existing `RptqQueryField`
   rows. It does not delete or recreate queries, tables, fields, links, sections, groups or
   sources.
5. Writes a staged temporary document beside `NEW`, validates read-back (including stored
   definition/canonical digest for modern documents), and publishes with a no-clobber
   atomic rename. On any failure `NEW` is untouched and `DOC` is unchanged. The command
   does not refresh; the new file has no cache (a later `result` exits 4 with `E_NO_RESULT`
   until `mad refresh`).
6. With `--json`, the success body contains `path`, `bytes`, and `queries` (and `madql:
   true` for modern documents); legacy `apply` reports the program's query count, and
   modern `apply` reports the stored query node count. It does not report a diff or a
   provenance decision.

Legacy apply limits remain: a leaf output alias is a structural mismatch
(`E_UNSUPPORTED`); a composing query's stored comparison includes every child field row,
so unchanged apply of an emitted composition that omits a child output fails; applying a
program naming only some queries succeeds for those and leaves the rest unchanged.

### 6.3 Preservation

For modern revision-5 documents, `apply` preserves:

- every query node's stable node ID, bridge `RptqQuery` row, ordered public outputs,
  surviving `RptqQueryField` identities and layout bindings; aliases and output order are
  updated only where the program changes them;
- every layout section, row, element, typography, geometry, group, sort, link and
  predicate; formula element names, captions, positions and unrelated metadata are preserved
  while output references are rewritten simultaneously from the original formula source in
  the owning query scope; a change that would orphan a reference is refused with the
  dependent element/group/formula identifiers, and unsafe formula syntax/binding or an
  unrepresentable rewrite is refused with the formula element ID;
- every source's `RptqMADQLSource` logical symbol and `RptqDatabase`/`RptqDatabaseCredentals`
  row (endpoints, driver id, username hint); credentials are never copied into the program,
  the extension or output text;
- parameter declaration order, names, types, precision/scale and nullability; no runtime
  values, defaults, credentials or result rows are stored;
- the document row, paper size, metadata plist, thumbnail, container 1.1 header and
  `requirements.plist` capabilities, `user_version` 5 and all surviving extension rows;
- every query not targeted by the program and its untouched rows; a layout-only save
  preserves the revision-5 extension, definition digest and `madql-definition` capability;
- `sqlSourceText` and other legacy query metadata; `apply` neither clears nor marks it
  stale.

For legacy documents, `apply` preserves layout element/group/section/field identities,
source rows, endpoints, credentials, paper, thumbnail, metadata and `sqlSourceText`; it
refuses structural changes that could orphan a layout reference. A no-op `apply` preserves
identities and `mad diff --scope all --exit-code` reports `identical` when the document is
otherwise equivalent. The staged write never partially updates the destination.

### 6.4 Refusals and unrepresentable shapes

| Condition | Code | Surface and behavior |
| --- | --- | --- |
| Newer store `user_version` (>5) or newer container minor | `MADStoreErrorUnsupportedVersion` / `MADFileFormatErrorDomain` | Refused before extraction/schema write; upgrade error |
| Missing/duplicate/partial/unknown-version revision-5 definition, invalid digest/root, dangling reference, broken bridge or canonical-text mismatch | `MADStoreErrorInvalidMADQLDefinition` (userInfo `reason`: `missing_program_marker`, `missing_extension_table`, `unsupported_format_version`, `unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`, `contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, …) | Open/validate/read refusal; no fallback to the legacy graph; archive untouched |
| Unknown, missing or malformed required capability on 1.1 | `MADFileFormatErrorDomain` (missing/malformed/unknown) | Refused before opening/installing the extracted document; upgrade error |
| Legacy leaf reads not exactly one table or has a join; leaf omits/repeats a field; aggregate/`GROUP BY`; more than one ordering; leaf output alias; repeated alias; composing joins != inputs - 1 | `E_UNREPRESENTABLE` | Legacy save/check/apply/emit; no output written |
| `SELECT *` offline in modern `check`; legacy `SELECT *`; `NATURAL`/`CROSS` join; `MADQL 1;` in modern commands or modern `SELECT` in legacy commands | `E_UNSUPPORTED` / `E_VERSION` / `E_UNREPRESENTABLE` | Parser/checker refusal; no output written |
| Local comparison of exact decimal/binary/mismatched kinds; parameter type mismatch or null for non-null declaration | `E_TYPE` (`type_mismatch`, `null_not_allowed`, …) | Validation/execution refusal before source I/O where possible |
| Missing/unknown/duplicate parameter or binding; unknown source/table/field/query | `E_BINDING` (`missing_parameter`, `unknown_parameter`, `duplicate_parameter`, `invalid_parameter_binding`, …) | Validated before credentials/connections; no fallback to wildcard |
| Numeric parameter precision/scale overflow or unsafe numeric literal; changed layout-referenced type/scale; removed referenced output; ambiguous output mapping; no bound source table | `E_UNREPRESENTABLE` (`numeric_loss`, `incompatible_type_change`, `removed_field_referenced`, `ambiguous_output_mapping`, `missing_source`, …) | Modern save/apply/check/refresh/export; no partial output or publication |
| Modern apply source-symbol/binding or structural change; legacy apply structural change; `not_madql_document`; unknown driver | `E_UNSUPPORTED` (`source_binding_change`, `structural_change`, `not_madql_document`, `unsupported_driver`) | No output written; input unchanged |
| Missing snapshot/schema, wrong snapshot logical name, duplicate snapshot data | `E_SNAPSHOT` / `E_INPUT` / `E_BINDING` | Snapshot validation before output |
| Missing/malformed layout section or layout reference; failed layout validation | `E_LAYOUT` | No partial output |
| Existing destination or stale `--if-match` | `E_CONFLICT` (`output_exists`, `if_match`) | Exit 7; input and destination untouched |
| Receipt missing/malformed/inconsistent, wrong version, missing/mismatched parameter key or fingerprint | `E_GENERATION` | Cached read/export fails closed; refresh required |
| Definition changed after a publication or publication older than max age | `E_STALE` | Fails closed; never substitutes another generation |
| Budget/timeout/cancellation | `E_LIMIT` / `E_TIMEOUT` / `E_CANCELLED` | No success record; cleanup |

### 6.5 Worked save -> emit -> apply, predicate and parameter examples

Create an offline SQLite fixture with modern MADQL:

```
python3 -I - <<'PY'
import sqlite3, json
db = sqlite3.connect('sales.sqlite3')
db.executescript("CREATE TABLE sales(id INTEGER PRIMARY KEY, region TEXT, amount NUMERIC(12,2));"
                 "INSERT INTO sales VALUES (1,'North',40.00),(2,'South',60.00),(3,'North',20.00);")
db.commit(); db.close()
json.dump({"sales": {"driver": "sqlite3", "file": "sales.sqlite3"}}, open('sources.json', 'w'))
PY
cat > sales.madql <<'EOF'
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
EOF
```

Capture the schema and run the complete save -> emit -> apply flow:

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

Expected behavior: `sources capture` exits 0 with `complete: true`; `check --for-save`
exits 0 with `saveable: true`, empty `saveDiagnostics` and `save-profile` in
`checksPerformed`; `save` exits 0 with `madql: true`, `layout: true`, `liveValidation:
"pending"`, and `outputs: ["id", "region", "amount"]`; `sales.mad` is container 1.1 with
`requirements.plist` declaring `madql-definition` and `query-composition`, store
`user_version` 5 and the normalized extension rows; `emitted.madql` contains:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

Applying that text unchanged exits 0; `diff sales.mad applied.mad --scope all --exit-code`
prints `identical`, layout section and element ids are unchanged, and `mad result
applied.mad` exits 4 with `E_NO_RESULT` until a refresh.

Now apply a predicate edit:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
WHERE s.region = 'North'
ORDER BY
    s.amount DESC;
```

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` exits 0;
layout ids and field identities are preserved; `mad refresh filtered.mad --json` publishes
two rows, and `mad result filtered.mad --json` returns columns `id`, `region`, `amount`
with rows in the stored `ORDER BY` order: `[1, "North", "40.00"]` and
`[3, "North", "20.00"]`. `mad madql emit filtered.mad --out filtered.madql` succeeds and
its output re-applies as a no-op; the earlier legacy predicate-emission failure no longer
applies to revision-5 documents.

A parameterized document uses a declaration and a bound reference:

```
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY
    r.InvoiceRowId ASC;
```

`mad madql save parameter.madql --bindings bindings.json --live --out parameter.mad --json`
succeeds; `mad refresh parameter.mad --json` without a value exits 6 with `E_BINDING`
reason `missing_parameter` and preserves the document; `mad refresh parameter.mad --param
minimum=1 --json` publishes a generation whose version-2 receipt records the declaration
digest and keyed value fingerprint (never the value), and `mad result parameter.mad --json`
reads it; `mad export parameter.mad --format csv --param minimum=1 --out rows.csv` renders
the same parameterized live refresh; changing to `minimum=3` and refreshing publishes a new
generation with a different fingerprint and one row. Runtime parameter values never appear
in `.mad`, recovery snapshots, caches, receipts, telemetry or logs.

A refused modern apply (removing an output referenced by layout) exits 6 with
`E_UNREPRESENTABLE` and `reason: "removed_field_referenced"` naming the dependent
elements, and creates no file; a refused modern apply with a stale `--if-match` exits 7
with `E_CONFLICT`, and the input and existing destination stay byte-for-byte unchanged.
Legacy `MADQL 1;` programs keep their own refusal examples: a leaf output alias, stored
`NATURAL`/`CROSS` links, a changed leaf source binding, an incomplete leaf projection, a
numeric-field string predicate and a structural apply change are refused before output
(see §4–§6.4).

Editing is not reconstructing. `save` creates a new document from a validated program,
bindings, and captured schema, with store-allocated ids, a generated table layout and (for
modern programs) the normalized revision-5 definition. `apply` writes a new file preserving
the base document's layout, groups, sources, metadata and surviving identities. Changing a
source endpoint or credential is a CLI/runtime operation, not a MADQL edit; reconstructing
an existing document's layout or altering schema is not a program operation.

---

## 7. Acceptance corpus

The `Checked-in test` rows are exercised by the named checked-in tests. The `Built mad
binary` rows were verified manually against the built `mad` binary on current master and do
not yet have dedicated checked-in process assertions. `Remaining` rows record limits, not
implemented claims.

| Case | Coverage | Basis |
| --- | --- | --- |
| Two-source demo program, exact columns and rows, JSON envelope | `CLI/Tests/run-cli-tests.sh` (substring checks) and built `mad` binary (full envelope) | Checked-in test + manual verification |
| Parser/checker diagnostics: `E_VERSION`, `E_UNSUPPORTED` for offline `SELECT *`, `E_DUPLICATE`, `E_CYCLE`, `E_ROOT`, `E_FIELD`, grouping `E_SYNTAX`, UTF-8 spans | `MAD/MADTests/MADQLTests.m` | Checked-in test |
| Exact decimal `SUM`/`AVG`/`MIN`/`MAX`, declared scale, 38-digit/overflow/non-finite/non-integral `E_UNREPRESENTABLE`, NULL aggregates | `MAD/MADTests/MADQLTests.m` | Checked-in test |
| Local comparison `E_TYPE`, join-uniqueness warning, independent-source warning, row ceiling `E_LIMIT`, paging | `MAD/MADTests/MADQLTests.m` (row ceiling, paging, nonzero warnings) and built `mad` binary (`E_TYPE`, warning text) | Checked-in test + manual verification |
| Missing binding `E_SOURCE`, bad syntax `E_SYNTAX`, offset without root `ORDER BY` `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | Checked-in test |
| Typed runtime parameters (all types), pre-connection validation, local/source binding, trace redaction | `CLI/Tests/run-madql-select-tests.sh` and `MAD/MADTests/MADQLTests.m` | Checked-in test |
| Revision 2/3/4 open/save preservation, transactional revision-5 migration and rollback, marker/version/digest/structure/canonical-text refusals, archive 1.1 capabilities and unknown-capability refusal, canonical round-trip, authoring alias/reorder/predicate/layout preservation, refresh/parameter failures; Stage 3D version-2 extension documents, compound/expression apply and version/missing-extension refusals | `MAD/MADTests/MADQLDocumentPersistenceTests.m` (identical Linux/Windows copies) and `CLI/Tests/run-madql-stage3d-tests.py` | Checked-in test (Apple/Linux/Windows) |
| Complete modern document lifecycle on two SQLite sources: check/save/container-store inspection, validate/describe/query/inspect, refresh/result oracle, HTML/CSV export, canonical emit/apply/re-emit, alias/reorder/predicate edits with layout preservation, destructive/type/source refusals, `--if-match`/conflict, report groups, shared `WITH` + relational `GROUP BY`, typed parameters and redaction scans | `CLI/Tests/run-madql-document-tests.sh` | Checked-in test |
| Four modern payroll report families and the six-source/four-level ledger: standalone/document result equality, exact 1,000-row totals, grouped reports, canonical apply, relocation into spaces/Unicode, distributed legacy sample refresh/validate/export | `CLI/Tests/run-modern-payroll-tests.py` | Checked-in test |
| Legacy `MADQL 1;` authoring round trips, refusals, layout identity and no-output atomicity | `CLI/Tests/run-authoring-tests.sh`, `run-sales-first-report-tests.sh` | Checked-in test |
| Parameterized document refresh/export receipt identity (`parameterDeclarationDigest`, keyed `parameterValueFingerprint`, version-2 refusal, missing/mismatched key, no plaintext values) | Publication integrity suites and `CLI/Tests/run-madql-document-tests.sh` | Checked-in test / Stage 3C evidence |
| One-shot `mad describe` active columns vs `serve` `describe` per-table columns, node export vs result | built `mad` binary | Manual verification (no dedicated checked-in test) |
| Legacy predicate emission, leaf alias refusal, stored `EQUI`/`NATURAL`/`CROSS`, structural apply limits | built `mad` binary and legacy authoring suites | Checked-in test / manual verification |
| Stage 3D direct/nested/WITH joins, compound queries, scalar/CAST/remainder matrix, C1 parameters, portable documents and old-reader refusal | `MAD/MADTests/MADQLTests.m`, `CLI/Tests/run-madql-stage3d-tests.py`, shared persistence tests | Checked-in test |
| Cross-platform live MySQL/PostgreSQL/SQL Server execution and collation parity (A/B/C1 live acceptance verified in Stage 3D evidence); physical iOS performance | Stage 3C/3D evidence / remaining verification | Checked-in test / live evidence; physical iOS performance remains unmeasured |

The document corpus runs on the same engine revision on Linux, Windows, and native macOS
where the engine is built. A build that only parses is not conformant: it must save, emit,
apply, reopen, validate and preserve the layout as §6.3 requires.

---

## 8. Decisions and remaining limits

| # | Decision | Current status | Notes |
| --- | --- | --- | --- |
| 1 | Leaf projection | Resolved for revision 5 | Explicit ordered public outputs; internal fields hidden; layout binds to public outputs; legacy revision 2–4 keeps active-plus-required |
| 2 | Creation and ids | Resolved | `madql save` creates a document with store-allocated ids; modern apply edits compatible structure, legacy apply cannot create/delete queries |
| 3 | Grouping and presentation groups | Resolved for revision 5 | Relational `GROUP BY`/`HAVING` with aggregates is stored separately from `REPORT GROUP BY` presentation keys and `ORDER BY` row order |
| 4 | Join types | Resolved | Modern grammar has `INNER`/`LEFT`/`RIGHT`/`FULL` with arbitrary `ON`; legacy stored `EQUI` reads inner and `NATURAL`/`CROSS` are refused |
| 5 | SQL-entry provenance | Preserved | `apply` preserves `sqlSourceText` untouched and reports no provenance change |
| 6 | Literal typing, NULL, collation | Resolved for modern documents | Typed literals, NULL, IN/BETWEEN/LIKE, expressions, CASE/COALESCE and temporal forms round-trip; local comparisons refuse lossy kinds |
| 7 | Schema and catalog qualification | Resolved | Qualified source/table paths and decoded components/quote flags are persisted in `RptqMADQLNamePath`; SQLite legacy declared types remain as documented |
| 8 | Layout interchange | Separate | Layout stays outside MADQL; layout interchange protects field identities and refuses orphaned references |
| 9 | Cross-driver equality | Resolved for local set/expression paths | Local comparisons use materialized SQLite values and refuse exact decimal/binary lossy comparisons; Stage 3D live A/B/C1 acceptance verified SQL Server 2022, PostgreSQL 17 and MySQL 8.4 parity for the documented matrix |
| 10 | Language/version naming | Resolved | Revision-5 extension carries format 1/language 1 or 2 (`madql-extended`); unknown values refused; `MADQL 1;` remains a legacy-only grammar |
| 11 | Public schema surface | Resolved for revision 5 | Public outputs only; describe/query/validate/result report the public schema or actual result; hidden fields are not addressable |
| 12 | Projection-mode opt-in | Resolved | Revision 5 stores projection mode 1 per node; legacy documents stay on their revision and are never migrated implicitly |
| 13 | Source binding and authorization | Resolved | Bindings and credentials stay outside program text on every interface; source symbols persist independently of query names |
| 14 | Document-free execution | Implemented | Standalone executor materializes intermediate queries in an isolated SQLite workspace; streaming/bounded memory semantics preserved |
| 15 | Saving to `.mad` | Implemented | `madql save` persists modern programs at revision 5 or legacy programs in the legacy profile; generated table layout; layout-free reports remain future work |

Remaining limits and open product decisions: legacy `MADQL 1;` retirement after legacy
authoring coverage is migrated; explicit typed temporal/currency SQLite schema migration;
type-aware exact-decimal pushdown for SQLite source-local SQL; broader cross-driver
collation/padding equivalence beyond the verified Stage 3D matrix; `INTERSECT ALL`/`EXCEPT
ALL` multiplicity variants (refused with `E_UNSUPPORTED · unsupported_set_variant`);
source-local ordering on MySQL/SQL Server single-source queries (conservative refusal for
NULL placement; local ordering is available through cross-source/compound/derived forms);
serve exposing modern MADQL persistence, parameters or the new expression/set constructs
as session methods; formula print-time evaluation (Stage 3E); and physical iOS performance
measurement.

---

**Stage 3D boundary.** Direct cross-source joins, compound queries (`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), exact scalar functions, `CAST` and `%` are implemented and tested in the standalone and revision-5 document profiles. Document language version 2 (capability `madql-extended`) holds these constructs; language-version-1 documents and older readers remain compatible, and old readers refuse version-2 documents before any write. `INTERSECT ALL`/`EXCEPT ALL` stay refused. Formula elements remain stored text: references are preserved/rewritten on compatible apply, arithmetic is evaluated only by MADQL queries, and print-time evaluation belongs to Stage 3E. Source-local ordering on MySQL/SQL Server single-source queries remains conservatively refused for NULL-placement equivalence; cross-source, compound and derived queries order locally. Network documents do not persist transport or trust downgrades; invocation transport overrides are session-only and never publish. Recursive CTEs, window functions, correlated subqueries, DML, stored procedures, executable user functions, ODBC, scheduling and MCP remain out of scope.

## 9. Handoff summary

- **What data does this query expose?** In the standalone profile, the program's explicit
  ordered outputs. In a modern revision-5 document, the root node's ordered public outputs;
  internal join/filter/sort/group/child fields are private and cannot be bound by layout.
  In the legacy profile, a leaf's runtime columns are its active-plus-required document
  fields; `node-result` or a node export is the authoritative read, not `describe` or
  program text.
- **What survives an edit and reapply?** `emit` reads a document without changing it. Modern
  `apply` writes a new revision-5 document preserving stable node IDs, bridge rows,
  surviving query-field identities, layout elements/groups/sections, sources, endpoints,
  credentials (outside the document), parameter declarations, metadata, paper, thumbnail,
  container capability and digest, while applying compatible predicate/join/order edits;
  incompatible changes are refused with dependent identifiers before writing. Legacy
  `apply` preserves its established identities and `sqlSourceText` while replacing
  predicates and one sort. A refused edit writes nothing; the new document has no cache
  until refresh.
- **What is needed before authoring from an empty directory?** `madql save` creates a
  report from a program when source bindings and a captured schema (snapshot or live) are
  supplied, including modern programs with parameters, `WITH`/nested queries, joins,
  grouping and aggregates. Layout authoring is the separate layout commands; layout
  interchange, layout-free reports, legacy retirement and remaining live-driver evidence
  stay in §8.

---

## 10. References

- [`docs/developers/cli.md`](cli.html) — current CLI commands, options, parameters,
  generation receipts and limits.
- [`docs/developers/cli-spec.md`](cli-spec.html) — command, process, output, credential,
  layout and platform contracts.
- [`docs/developers/sql-entry.md`](sql-entry.html) — the independent SQL-entry
  parser/compiler that MADQL does not use for replacement.
- [`docs/developers/data-object.md`](data-object.html) — definition, schema and result-set
  contract.
- [Composition Reports](../composition.html) — every node is a report; the root is the
  default node.
- [`docs/developers/data-sources.md`](data-sources.html) — source identity, endpoint
  normalization and credential binding.
- `MAD/Source/rptq/store/MADStoreSchema.m` — store revisions and query-graph entities;
  `MAD/Source/rptq/store/MADStore.m` — reader-first version checks and transactions.
- `MAD/Source/MADQL/MADQLDocumentPersistence.h` and `.m` — revision-5 schema, marker,
  validation, structured rows, canonical text/digest and bridge identity.
- `MAD/Source/MADQL/MADQLDocumentAuthoring.h` and `.m` — `madql save`/`emit`/`apply`
  document authoring, semantic output matching and layout preservation.
- `MAD/Source/MADQL/MADQLDocumentRefresh.h` and `.m` — document execution, staged cache
  publication and parameter validation.
- `MAD/Source/MADQL/MADQLStatement.m`, `MADQLBinding.m`, `MADQLCheck.m`, `MADQLExecutor.m`
  — candidate-2 lexer/parser, canonical printer, binder, checker, executor and parameter
  validation; `MAD/MADTests/MADQLTests.m` and `MAD/MADTests/MADQLDocumentPersistenceTests.m`
  — grammar, execution, persistence and archive tests.
- `CLI/Source/Commands/MADCLIAuthoringCommands.m`, `MADCLIQueryCommands.m`,
  `MADCLIReportCommands.m`, `MADCLIQueryCommands.h` — modern/legacy save/emit/apply,
  `check --for-save`, refresh/export parameters, describe/query/validate and inspect.
- `CLI/Tests/run-cli-tests.sh`, `run-madql-document-tests.sh`,
  `run-modern-payroll-tests.py`, `run-madql-select-tests.sh` and
  `run-authoring-tests.sh` — process tests for standalone MADQL, modern document
  persistence/refresh, parameters and legacy authoring.
