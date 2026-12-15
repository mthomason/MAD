---
layout: default
title: "MADQL 1 (experimental implementation)"
description: "The experimental MADQL 1 standalone and existing-document editing profiles: grammar, semantics, representability limits, canonical text, and save/emit/apply behavior."
---

# MADQL 1 (experimental implementation)

**Stage 3A implementation note.** The standalone `mad run`, `mad check`, `mad plan` and `madql` alias commands now accept the candidate-2 grammar defined on this page, including nested SELECT relations, scoped aliases and local composition across independently bound sources. The experimental `MADQL 1;` text described in the sections below is no longer accepted by those standalone commands; it remains temporarily accepted only by the existing-document editing commands `madql save|emit|apply` and `check --for-save` while the portable store has no exact relational representation. Typed execution-time parameter binding is implemented for standalone programs (see the Stage 3B note below). SQLite declared `NUMERIC`/`DECIMAL` columns still use the legacy SQLite numeric mapping (REAL/double) in this release, so a source-local predicate compared on the driver's stored value and a wrapped/local predicate compared on the normalized materialized value can differ for values beyond double precision; the migration decision is recorded in the Stage 3B financial findings.

**Stage 3B implementation note — typed parameters and budgets.** A standalone program may declare `PARAMETER name TYPE [NULL];` for `INTEGER`, `DECIMAL(p, s)`, `TEXT`, `BOOLEAN`, `DATE`, `TIME`, `TIMESTAMP` and `TIMESTAMPTZ` and reference it as `:name`. Bind values with repeatable `--param NAME=JSON` or a JSON object in `--params FILE`: integers are lossless JSON integers, decimals are invariant JSON strings at the declared scale, booleans are JSON booleans, temporal values and text are JSON strings, and explicit `NULL` requires a `NULL` declaration. Missing, unknown, duplicate, mismatched, out-of-range and non-representable values are rejected before any source connection or local workspace opens. Local SQLite steps bind values as placeholders; source pushdown renders them through the driver's verified literal quoting (never as identifiers or SQL syntax), and diagnostics, plans and execution-trace SQL omit the values. `--max-rows` and `--max-bytes` apply per source query, intermediate node and final result (not as sums across independent leaves); `--max-temp-bytes` limits the private SQLite workspace database.

**Experimental implementation on current master.** This document describes the
MADQL 1 syntax currently implemented in two profiles: the **standalone profile**
(§0), executed by `mad run`, `mad check`, `mad plan`, the `madql run|check|plan`
aliases, `mad sources list|show|test|schema`, and `mad demo`; and the
**existing-document editing profile** (§1–§6), implemented by `check --for-save`,
`madql save`, `madql emit`, and `madql apply`. Both profiles are experimental.
The forthcoming language will be called MADQL and is not required to accept the
experimental query text described here; this file makes no backward-compatibility
commitment to that text.

**Latest public stable release.** The tagged release `v0.8.0` (MAD Designer 0.8.0,
engine 9.1 r5164) does not contain MADQL or the authoring CLI: its `mad` tool only
inspects, prints SQL, refreshes, exports, and writes existing `.mad` documents.
The implementation described here is present on current master after `v0.8.0` and
has not shipped in a tagged stable release.

The companion [`cli.md`](cli.html) and [`cli-spec.md`](cli-spec.html) own the
commands, process contract, credentials, output envelopes, and platform adapters;
this file owns the program, its grammar, its static semantics, its canonical text,
its mapping onto the document's query graph, and the editing profile's
representability and preservation rules. `MUST` and `MUST NOT` describe behavior
required of the implemented profiles; §8 records future design direction only and
is not a list of current gaps.

---

## 0. The implemented standalone profile

MADQL is a standalone relational query language over named, configured data
sources. Given source bindings and authorization, an author can reference
accessible relations, define joins and intermediate queries, and execute the
program to obtain a tabular result. A `.mad` document, a pre-existing report graph,
and a report layout are all optional: none is required to write or run a
standalone program.

The program names its sources; the caller binds each name to a configured data
source and supplies authorization. Credentials never appear in the program. The
program's explicit outputs, not a report layout, determine the result columns. A
`.mad` may optionally supply source bindings through `mad run --against DOC`; it
is not required to run.

### 0.1 Worked example: two sources, no report

The following program is the one `mad demo` writes, and the Stage 1 process tests
execute it. `billing` and `ledger` are SQLite files here, so the example runs
offline; the same program binds to MySQL, PostgreSQL, or SQL Server by changing
`sources.json`:

```
MADQL 1;
SOURCE billing;
SOURCE ledger;

QUERY invoices ON billing AS
  SELECT Invoice.InvoiceId AS invoice_id, Invoice.Total AS total
  FROM Invoice;

QUERY payments ON ledger AS
  SELECT Payment.InvoiceId AS invoice_id, Payment.Amount AS amount
  FROM Payment;

QUERY balance AS
  SELECT i.invoice_id, i.total, p.amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.invoice_id = p.invoice_id
  ORDER BY i.invoice_id;

ROOT balance;
```

Each leaf has an explicit output list; the composing query reads the leaves'
output keys. The caller binds the names:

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

With Invoice rows `(1, 40)`, `(2, 60)` and Payment rows `(1, 10)`, `(1, 15)`, the
ordered columns are `invoice_id`, `total`, `amount` and the rows are
`(1, "40.00", "10.00")`, `(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

The CLI owns the result envelope and the command contract
([`cli-spec.md`](cli-spec.html)). The language fixes the contract: source names
are bound outside the text, credentials are outside the text, and the program's
outputs determine the columns. `mad run` accepts a path or `-` for the program,
`--bindings FILE` or `--against DOC` (mutually exclusive; with neither it looks
for `sources.json` beside the program), and separate credential modes. Output
formats are `table`, `text`, `csv`, `json`, and `ndjson`; `--json` writes the
command envelope. `--param NAME=JSON` (repeatable) and `--params FILE` bind
declared typed runtime parameters, validated before any source connection;
`--offset` requires an explicit `ORDER BY` in the root query and otherwise fails
with `E_UNSUPPORTED`. `mad run` does not read or write a document's result cache.

### 0.1.1 The implemented grammar

MADQL 1 uses one grammar for both profiles. A construct outside it is a
diagnostic, not a silent approximation.

```ebnf
program    = "MADQL", version, ";", {source}, query, {query}, "ROOT", name, ";" ;
version    = "1" ;
source     = "SOURCE", name, ";" ;
query      = "QUERY", name, ["ON", name], "AS", "SELECT", output, {",", output},
             "FROM", input, {join}, ["WHERE", predicate, {"AND", predicate}],
             ["GROUP", "BY", field, {",", field}],
             ["ORDER", "BY", ordering, {",", ordering}], ";" ;
output     = (field | aggregate), ["AS", name] ;
aggregate  = "COUNT", "(", ("*" | field), ")"
           | ("SUM" | "MIN" | "MAX" | "AVG"), "(", field, ")" ;
input      = name, ["AS", name] ;
join       = ("INNER" | "LEFT" | "RIGHT" | "FULL"), ["OUTER"], "JOIN", input, "ON", field, "=", field ;
predicate  = field, ("=" | "<>" | ">" | ">=" | "<" | "<="), (field | string | number) ;
ordering   = field, ["ASC" | "DESC"] ;
field      = name, ".", name ;
name       = bare | quoted ;
```

Rules:

- UTF-8, no BOM. Space, tab, CR, LF, and a line comment from `--` through end of
  line separate tokens. A BOM or invalid UTF-8 is `E_SYNTAX`.
- Keywords are ASCII, case-insensitive, and reserved: `MADQL`, `SOURCE`, `QUERY`,
  `ON`, `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`,
  `WHERE`, `AND`, `GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`,
  `MIN`, `MAX`, `AVG`. A reserved word used as a name is double-quoted.
- `bare` matches `[A-Za-z_][A-Za-z_0-9]*`. A double-quoted name doubles an embedded
  quote and denotes the exact decoded scalar sequence; it may not be empty or
  contain NUL, CR, or LF. Comparison is case-sensitive.
- A `string` is single-quoted and doubles an embedded quote; it may not contain
  NUL. A `number` is an optional `-` and ASCII digits, with no exponent and no
  leading zero unless the value is exactly `0`. A leading zero is `E_SYNTAX`.
- `MADQL` must be followed by version `1` and `;`. A different version or a
  missing version number is `E_VERSION`.
- `SELECT *` is rejected with `E_UNSUPPORTED`; every output must name a field (or
  aggregate) and has an explicit key or takes the field name.
- A query with `ON` is a leaf: its inputs are physical tables of that source, and
  `field` names a table alias and a schema field. A query without `ON` is
  composing: its inputs are query symbols, and `field` names a child output key.
- Inputs accept an optional `AS` alias. A leaf may join several tables of its
  source; a composing query joins materialized child outputs. Each join has
  exactly one equality, evaluated left to right.
- Predicates are AND-ed and compare a field with a field, string, or number.
- A query that mixes aggregate and non-aggregate outputs must group every
  non-aggregate output; `GROUP BY` without an aggregate is an error. `ORDER BY`
  names a field in scope; in an aggregate query it must be grouped or be an
  output.
- `ROOT` names the returned query. Every declared query is checked, including
  nodes outside the root's closure.
- `SELECT *`, arbitrary expressions, `OR`, `IN`, `LIKE`, `BETWEEN`, `DISTINCT`,
  `LIMIT`, parameters, and subqueries are not in the grammar.

`COUNT(*)` counts rows; `COUNT(field)` counts non-NULL inputs; `SUM` and `AVG`
return exact decimals, `MIN` and `MAX` keep the operand's kind, and `COUNT`
returns an integer. NULL inputs are ignored by aggregates and an all-NULL group
returns NULL. `AVG` rounds to six decimal places. Aggregation and grouping are
evaluated locally with exact decimal arithmetic after inputs are materialized:
an input with more than 38 significant digits, a non-numeric value in a numeric
aggregate, an unrepresentable result or overflow, a non-finite value, or a value
that cannot fit its output kind fails with `E_UNREPRESENTABLE`. A SQLite column's
declared decimal scale is part of its value (`NUMERIC(12,2)` returns `"40.00"`).
Decimal ordering uses numeric comparison, so `10` sorts after `9`.

**Local comparison semantics.** A composing join or predicate compares
materialized SQLite values. Text equality is exact Unicode code-point equality
(SQLite `BINARY`), independent of source collations. Both operands must be
integer/boolean or both must be text/date/time/timestamp; an exact decimal,
floating-point, or binary operand is `E_TYPE` because SQLite cannot compare it
without loss, and incompatible kinds are `E_TYPE` as well. A leaf join or
predicate follows its source driver's comparison instead. MySQL has no `FULL
JOIN`; execution rejects it with `E_UNSUPPORTED`. The checker warns that a join
key has no proven uniqueness and that multi-source reads are independent, not one
transaction.

The language diagnostics use `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`,
`E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`,
`E_CREDENTIAL`, `E_UNREPRESENTABLE`, `E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`,
`E_INPUT`, `E_OUTPUT`, and `E_CANCELLED`. A syntax or semantic diagnostic carries
a zero-based, end-exclusive UTF-8 byte span where one is known. CLI authoring
surfaces add `E_SNAPSHOT`, `E_CONFLICT`, `E_USAGE`, `E_LAYOUT`, and `E_INTERNAL`.
Exit codes are owned by [`cli-spec.md`](cli-spec.html); in this file, validation
or profile failures exit 6, destination or `--if-match` conflicts exit 7, usage
errors exit 1, and an emit self-parse failure exits 9.

### 0.2 Layout-independent projection (standalone)

The standalone profile implements layout-independent projection: a query's
explicit output list, not a report layout, determines what it exposes. A leaf
exposes exactly its listed fields, under their output keys, in order; a composing
query exposes its ordered outputs. Fields needed only for joins, filters, or
grouping are read internally but are not part of the public result. `SELECT *` is
not accepted; `check`/`run` scan the grammar, symbols, references, outputs, and
bindings (and physical fields/types only with `--live` or a snapshot).

The existing-document editing profile does not derive a leaf's program text from
the layout. It requires every captured schema field to be listed explicitly and
stores all of them as the document's leaf query fields; the document's runtime
columns are still the active-plus-required fields §2.2 describes. The long-term
design for explicit leaf output storage remains open (§2.2.5, §8).

### 0.3 Status and history

The first proposal assumed a leaf had a stored `SELECT` list. The shipped store
does not: a leaf's generated `SELECT` is active-field driven. The standalone
profile solved the result-schema problem for programs; the editing profile
requires a leaf program to name every stored field and keeps the document's
active-field runtime. Stage 2 added `madql save`, `madql emit`, `madql apply`,
and `check --for-save` on top of the same program parser and query graph.

| Capability | Current master | Notes |
| --- | --- | --- |
| Standalone parse/check/execute | **Implemented** | `run`/`check`/`plan`, `madql` aliases, `demo` |
| Standalone source binding and authorization | **Implemented** | bindings file or `--against`; separate credential modes |
| Standalone explicit ordered outputs | **Implemented** | result schema comes from the program, not a layout |
| Standalone `GROUP BY`, aggregates, `ORDER BY` | **Implemented** | exact decimals; local materialization |
| Existing-document save | **Implemented** | `madql save` creates a document with a generated table layout |
| Existing-document emit | **Implemented, with limits** | canonical text; refusals in §6.4; predicate emit hits `E_INTERNAL` (§6.1) |
| Existing-document apply | **Implemented, with limits** | replaces predicates and one sort; structural changes `E_UNSUPPORTED` (§6.2) |
| Public stable release `v0.8.0` | **Not included** | no MADQL or authoring commands in the tagged release |
| Future MADQL language | **Design only** | name retained; experimental syntax has no compatibility promise (§8) |

The long-term goal is unchanged: define a multi-source query that can be understood
and used without a report layout. The standalone profile delivers it today; the
editing profile edits an existing document without expressing its layout.

---

## 1. What MADQL is, and what it is not

MADQL has two operating profiles, both implemented on current master and both
experimental. The **standalone profile** (§0) defines its own queries; source
names are bound by the caller to configured data sources, and explicit outputs
determine the result; no `.mad`, report graph, or layout is required. The
**existing-document editing profile** (§1.1, §2–§6) is a textual projection of
the query graph a `.mad` already stores: it saves a new document from a program,
emits an existing document's graph as canonical text, and applies an existing
document edit that replaces predicates and one sort while preserving the layout,
groups, source rows, endpoints, credentials, and metadata. The current editing
commands are `madql save`, `madql emit`, `madql apply`, and `check --for-save`.

| Concern | Owner |
| --- | --- |
| Target grammar, source references, projection, static semantics, canonical text, result shape | this file |
| Standalone run, source bindings, authorization, credentials, output envelopes, layout interchange | [`cli.md`](cli.html) and [`cli-spec.md`](cli-spec.html) |
| Query-graph mapping and preservation rules for the existing-document profile | this file |
| Translating one pasted `SELECT` into one query | [`sql-entry.md`](sql-entry.html) |
| Document and store format, query row identity, layout rows | [the `.mad` format specification](../README.html) and `MAD/Source/rptq/store/MADStoreSchema.m` |

Three rules hold in both profiles:

1. **No secret or endpoint is in the program.** In the standalone profile the
   caller binds a logical source name to a configured source and supplies
   authorization. In the editing profile a source declaration names a source
   already stored in the document (for `apply`) or supplied by the bindings file
   (for `save`); the document records endpoints, never credentials. The program
   never carries a host, port, database, username, password, or connection string.
2. **No layout is in the program.** The standalone profile has none. The editing
   profile preserves the document's layout and does not express it; `save`
   generates a table layout; layout interchange is a separate CLI surface.
3. **Outputs are the program's business.** The standalone profile requires
   explicit outputs, and they determine the columns. The editing profile requires
   explicit outputs too: a leaf lists every captured schema field, and a composing
   query lists its output keys in order. A future language may change how a leaf's
   public projection is stored; that is a design decision (§8), not a current
   editing feature.

The editing profile additionally preserves query identity, layout, groups,
sources, and metadata, and uses document-derived source names and query names
rather than store ids in the program. `save` creates a new document; `apply`
writes a new file and never edits its input in place.

### 1.1 Two profiles

| Capability | Standalone profile | Existing-document editing profile |
| --- | --- | --- |
| Base document | Optional; none required | Required for `emit`/`apply`; `save` creates one |
| Source binding | Caller binds logical names to configured sources | Program source symbols must match document source names (`apply`) or bindings/snapshots (`save`) |
| Authorization | Caller supplies credentials outside the text | Caller supplies credentials only for live capture; `emit`/`apply` are offline and store no secrets |
| Identifiers | No store ids; symbols are program-local names | No store ids in text; `apply` matches stored query names (or one unnamed leaf); emit derives symbols |
| Leaf projection | Explicit ordered outputs; keys from `AS` or field name | Explicit list of every captured schema field; keys default to field names |
| Composing outputs | Explicit ordered outputs | Explicit `field AS key` outputs in written order |
| Groups and aggregation | `GROUP BY`, aggregates, `ORDER BY` | Refused in the program (`E_UNREPRESENTABLE`); document layout groups are preserved |
| Layout | None required | Preserved by `apply`; emitted/ignored by `madql emit`; generated by `save` |
| Result schema | Defined by the program | Document runtime active fields; `result`/`node-result` are authoritative |
| Public schema | Outputs only; private fields are not addressable | Whole active-plus-required document result; public-schema design is future (§2.2.5) |
| Join keys | Outputs, or future hidden-key design | Any captured schema field a parent requires; composing joins use child outputs |
| Persistence | Text; `madql save` can write a `.mad` | `emit` reads; `apply` writes a new `.mad` preserving the base |

The existing SQL-entry compiler is not used by `madql save`/`emit`/`apply`: SQL
entry replaces a query by delete-and-recreate and can orphan layout references.
The editing profile uses the query graph's factories, preserves existing field
identity, and refuses a structural change (`E_UNSUPPORTED`) rather than
recreating a query.

---

## 2. What the existing-document profile can represent

This section records the document store and compiler behavior that the editing
profile preserves. The standalone profile shares the engine primitives but does not
use this document model; nothing here constrains the standalone language.

### 2.1 The query graph

A document stores a graph of `RptqQuery` rows. Each query owns:

- zero or more `RptqQueryTable` rows, each with an alias and either a
  `RptqDatabaseSchemaTable` (a physical table in that query's `inDatabase`) or an
  `upstreamQuery` (another report node);
- one `RptqQueryField` per schema field of each included table;
- zero or more `RptqQueryLinks` (one join condition each: a left field, a right
  field, and a `MADLinkType`);
- zero or more `RptqQueryPredicate` rows (a left side, a comparison operator, and
  a right side that is a field or a stored value string; predicates are AND-ed);
- zero or more `RptqQueryGroup` rows (a field, a sort direction, a weight, and the
  report's group header/footer sections);
- a `sqlSourceText` (provenance of the last applied SQL-entry text), `override`
  and `overrideText`, and a `cachedText` slot.

The entities and columns are declared in `MAD/Source/rptq/store/MADStoreSchema.m`.
The join types are in `MAD/Source/MADQueryLinkType.h`; the predicate operators are
in `MAD/Source/MADPredicateOperator.h`.

A **source query** (a leaf) has an `inDatabase`, zero or more physical tables, and
(under the editing profile) exactly one table. A **composing query** has query
tables whose `upstreamQuery` points at other queries, zero or more links, and
output fields. A query with both a source and an upstream input, or with neither,
is not created by `madql save` and is outside the editing profile; `emit` refuses
a leaf with no table, more than one table, or links, and a composing query with
no input, no output, or an unreducible join tree (§6.1). The graph must be
acyclic. A standard single-query report has no `RptqDocument.rootQuery`; its
default leaf query is the report's root. A composition has a
stored root query.

### 2.2 Leaf outputs, active fields, and stored projections

A leaf query has no stored `SELECT` list. Its generated `SELECT` is the set of
fields the report's data elements, aggregate elements, barcode elements, links,
groups, and downstream consumers require — `MADQueryActiveQueryFields` — and the
column names are generated `"<queryAlias>"."<schemaField>"` aliases sorted by the
alias (`MADQuerySelectExpressionActiveFields`). The all-fields form is a designer
preview; refresh uses the active set. The `outputKey`/`outputIndex` columns exist
on every field row, but the leaf compiler ignores them; there is no leaf output
list it honors.

A composing query does have an output list: its `SELECT` is
`orderedOutputFieldsWithError:`, the fields with a non-empty `outputKey` ordered
by `outputIndex`, each emitted under that key (`MAD/Source/MADQueryFull.m`).

Therefore a leaf with no active fields (no layout, link, group, or parent
requirement) compiles an empty SELECT and refresh fails with code 5774 ("Empty
query while using only active fields"); it does not return every schema column.
A leaf predicate does not by itself add a result column; a composing predicate
requires the child to project its operand, so the refresh walk adds it to the
required fields.

#### 2.2.1 Leaf projection in MADQL 1

MADQL 1 does not accept `SELECT *`: the parser rejects it with `E_UNSUPPORTED`.
The editing profile requires a leaf program to list every captured schema field
exactly once, in any order; `save` stores one `RptqQueryField` per schema field and
`emit` writes them in canonical field-name order. The runtime columns of the saved
document are still the active-plus-required fields of §2.2, not the written
program order: the generated table layout binds the output fields left to right in
the program's output order, and refresh selects the fields the layout, links,
groups, and parents require.

Spellings that mislead a SQL reader:

| Spelling | What it is | Why it misleads |
| --- | --- | --- |
| `SELECT *` | Rejected with `E_UNSUPPORTED` | SQL readers expect all columns; MADQL requires explicit outputs |
| `FROM q21` | An upstream query input, not a table | Looks like a table name |
| `field AS key` | An output-key binding (composing; leaf aliases are not preserved) | Looks like a SQL expression alias |
| `WHERE n = 1` | A stored value string, emitted unquoted when numeric-looking | SQL readers expect numeric typing |
| `JOIN ... ON a = b` | One equality in a graph edge | SQL readers expect arbitrary join predicates |
| No `GROUP BY` | Groups are layout state, not query text | SQL readers expect grouping in the statement |

#### 2.2.2 A leaf with a layout, a group, and a parent requirement

Take a `Customer` table with `CustomerID`, `CompanyName`, `City`, `Phone`, and
`Country`. The leaf's layout displays `CompanyName` in Report Detail; the query
groups on `City`; a composing parent joins on `CustomerID`.

The engine selects `CompanyName` because the data label references it, `City`
because the group references it, and `CustomerID` because the parent's join field
is a required field. `Phone` and `Country` are not active and no consumer requires
them. The leaf SQL is the generated aliases `"Customer0"."City"`,
`"Customer0"."CompanyName"`, and `"Customer0"."CustomerID"`, sorted by the full
alias. The result exposes those three columns with those keys.

Add a data label for `Phone`: it joins the active set and the result, appended
after `CustomerID` in this single-table example. Remove the `CompanyName` label:
`CompanyName` drops out only if no element, link, group, or parent requires it.
Remove the `City` group: `City` drops out unless something else references it.
Remove `CustomerID` from the parent's join: the leaf may stop selecting it, and
the parent reference must go with it. With no layout at all, the group still
makes `City` active and the parent requirement still makes `CustomerID` active;
with no layout, group, link, or parent requirement, the active set is empty and
refresh fails with code 5774.

#### 2.2.3 The field-selection modes

| Mode | What is selected | Where it is used | Addressable by a consumer |
| --- | --- | --- | --- |
| Active plus required (refresh) | Elements, links, groups, and downstream required fields | `MADQueryFull` with `onlyActiveFields:YES`; refresh | Every selected column in the leaf result |
| All fields | Every field of every query table | Designer preview; `serve` `query` fallback; `SQLOnlyActiveFields:NO` | No; it is not the refresh result |
| Explicit ordered outputs (standalone) | Public outputs; private fields stay internal | Standalone executor | Only the outputs |

#### 2.2.4 Finding the effective schema

A leaf's effective columns depend on the document context: its layout elements,
links, groups, and the parent's required fields. Program text is not a schema.

| Surface | What it reports | Is it the effective schema? |
| --- | --- | --- |
| one-shot `mad describe --query N` | A leaf's compiled active-field columns/output keys from `MADQueryFull` (generated query-alias keys such as `"Customer0"."City"`; `table` carries the stored schema table name, plus captured schema tables); a composing node's ordered outputs | No; it is the compiled/active projection (leaf) or declared outputs (composing), not the neutral candidate set or the retained result schema |
| `serve` `describe` with `query` | Every per-table field of a leaf under stored-alias keys (`<alias>.<field>`; `table` carries the stored alias), or a composing node's ordered outputs; works before refresh | No for a leaf; it is the candidate field list, not the active refresh selection or result columns |
| `layout-model --query N` | Sections, elements, field bindings | No; it shows which fields the layout selects, not the result columns |
| `node-result --query N` | The retained result's actual `columns` and `rows` | Yes, after a refresh; authoritative for a leaf and a node |
| `export --query N --format json` | The node's actual columns and rows | Yes; `json-report` is root-only |
| one-shot `mad query --query N` | Active-field SQL for a leaf | The SQL, not a schema; it can be empty |
| `serve` `query` | All-fields SQL first, active SQL fallback | No; the fallback is a preview, not the refresh query |

One-shot `mad describe --query N` derives a leaf's columns from the compiled
active-field query (`MADQueryFull -copySQLWithManagedObjectContext:`) and reports
generated query-alias keys such as `"Customer0"."City"`; the column's `table`
field carries the stored schema table name, not that key. `serve` `describe` with
`query` instead reports every field of the leaf's query tables using stored-alias
keys such as `Customer.City`, and its `table` field carries the stored alias; a
composing node reports ordered outputs on both surfaces (the `table` field is the
upstream query name on `serve`). Neither surface is the effective or retained
result schema. The read that returns actual result column keys and order is
`node-result` or a node export.

#### 2.2.5 The public-schema target (future design)

Today a leaf has no public/private distinction: its materialized table contains
the active and required fields, and a parent can reference any of them by making
the field required. The following three designs are recorded as future design
direction, not current behavior:

| Design | Public schema | Join keys | Cost |
| --- | --- | --- | --- |
| A. Outputs only | `outputKey` fields in `outputIndex` order | A parent join key must be an output | Compiler, resolver, and `describe`/`node-result` changes; no hidden flag |
| B. Outputs plus hidden keys | Outputs plus declared private keys | A private key can be referenced by a parent but not exposed outward | Needs a hidden/projection flag and resolver rules; likely a store revision |
| C. Current active-plus-required | The whole active-plus-required result | Any schema field | No change; no stable public schema |

The standalone profile already publishes only its explicit outputs. A future
editing profile would need unique output keys and a total, duplicate-free
`outputIndex` order; `orderedOutputFieldsWithError:` currently checks only that a
non-empty key exists. Existing documents must keep current behavior unless the
author deliberately opts in; that migration and mode flag are future work (§8).

### 2.3 Table aliases and input names

`RptqQueryTable` carries a stored alias. SQL-entry computes aliases (`Invoice`,
`Invoice0`, ...) and rejects a free alias; the generated SQL uses a separate
`queryAlias` carrying the index. MADQL's editing profile accepts an optional
`AS` alias on each input, stores it on the query table, and emits it; a leaf's
input alias defaults to its table name. `apply` requires a leaf program's table
name and alias to equal the stored values; changing either is
`E_UNSUPPORTED`. A composing input is identified by its child query symbol and
may have an alias; input aliases must be unique within the query. A duplicate
composing input alias is `E_UNREPRESENTABLE`.

A composing input's program symbol is the child query's symbol, and a field
reference is `<childSymbol>.<childOutputKey>`; with an alias, the program uses
`<alias>.<childOutputKey>` and the alias is stored and emitted.

### 2.4 Joins and predicates

A stored link is exactly one field pair, and the generator appends
`ON left = right` for every link type (`MAD/Source/MADQueryFull.m`). The store can
hold `INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER`, and
`FULL OUTER`. The editing program accepts only `INNER`, `LEFT`, `RIGHT`, and
`FULL`, each with one `ON` and optional `OUTER`; other join words are syntax
errors. A leaf in the editing profile reads exactly one table, so it has no joins;
a composing query connects each input with one equality. Other stored link types
(`EQUI`, `NATURAL`, `CROSS`) are outside the intended profile; current `emit`
lowers any non-LEFT/RIGHT/FULL link to `INNER JOIN` rather than refusing it
(§6.4).

A predicate has one operator from `=`, `<>`, `>`, `>=`, `<`, `<=` and a left side
that is a field. The right side is a field or a stored value string. All
predicates are AND-ed. There is no `OR`, `IN`, `LIKE`, `BETWEEN`, function,
subquery, `NOT`, `IS NULL`, or `NULL` literal. A value is stored as a string; a
program may write a string or a number. A string literal containing a backslash
is `E_UNREPRESENTABLE` in the editing profile. Canonical `emit` writes a
numeric-looking stored value unquoted and other values single-quoted.

### 2.5 Groups are presentation as well as definition

A `RptqQueryGroup` is both a query-level sort key and the owner of the report's
group header/footer sections. The SQL generator never emits `GROUP BY`; grouping
and aggregation are computed over the materialized SQLite table. The editing
profile refuses `GROUP BY` and aggregate outputs in a program with
`E_UNREPRESENTABLE` ("use layout group bands"). `emit` omits groups; `apply`
preserves every group and its sections because it never changes the query's
tables, fields, or layout. A future profile may map `GROUP BY`/`ORDER BY` onto
stored groups and sections (§8, decision 3).

### 2.6 Composition and per-node reports

Every node in a composition is a complete report with its own query and layout;
the root is the document's default node, not the only report
([Composition Reports](../composition.html)). A non-root node that is not an
upstream input of the root is still a legal, viewable report. `emit` declares
every query in the document, including nodes outside the root's closure. `apply`
can target any subset of stored queries named by the program and leaves the rest
untouched. A node may be consumed by more than one query and to any finite depth;
the graph must be acyclic.

---

## 3. The existing-document editing profile

The editing profile is implemented on current master by `check --for-save`,
`madql save`, `madql emit`, and `madql apply`. Program text contains no store
ids and no `ID` keyword: sources and queries are named by program-local symbols.
`save` allocates store identities and writes a new document; `emit` reads an
existing document; `apply` writes a new document from a base.

### 3.1 Program examples

A single-leaf program saved to `sales.mad` (described as matching the SQLite
source `sales`) is:

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
```

`madql emit sales.mad` writes the canonical text below. Because a standard
single-query report has no stored query name, the emitter synthesizes the query
symbol `main`; because it has no stored source logical name, the emitter derives
the source symbol from the document filename stem (`sales`). Leaf fields are
emitted in canonical field-name order (`amount`, `id`, `region`), not program
order; the generated layout and `save`'s JSON `outputs` list still reflect the
program's output order for the layout.

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

A composition declares leaves and a composing root:

```
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i ORDER BY i.id ASC;
QUERY payments ON payments AS
  SELECT p.invoice_id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT i.id, i.label, i.total, p.invoice_id, p.amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.id = p.invoice_id
  ORDER BY i.id ASC;
ROOT joined;
```

`madql emit` writes:

```
MADQL 1;
SOURCE invoices;
SOURCE payments;

QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total
  FROM invoices AS i
  ORDER BY i.id ASC;

QUERY payments ON payments AS
  SELECT p.amount, p.invoice_id
  FROM payments AS p;

QUERY joined AS
  SELECT i.id AS id, i.label AS label, i.total AS total, p.invoice_id AS invoice_id, p.amount AS amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.id = p.invoice_id

  ORDER BY i.id ASC;

ROOT joined;
```

Here the saved document stores the leaf query names (`invoices`, `payments`) and
the root name (`joined`), so the emitted source symbols come from the leaf query
names; composing outputs remain in written order and each leaf's fields are in
canonical name order. The blank line before `ORDER BY` is current emitter
formatting.

### 3.2 Scope and representability limits

In scope for the editing profile:

- source declarations, symbols, a root, leaves, and composing queries;
- a leaf reading exactly one captured table with all captured fields, optional
  predicates, and at most one ordering;
- a composing query reading declared query symbols, joining each input with one
  equality, projecting named outputs, and carrying predicates and at most one
  ordering;
- `check --for-save`, `save` (creating a document with a generated table layout),
  `emit`, and `apply` against an existing document.

Outside the profile or refused:

| Construct | Result | Notes |
| --- | --- | --- |
| Leaf reading not exactly one table | `E_UNREPRESENTABLE` | Split into one query per table and join in a composing query |
| Leaf omits or repeats a captured field | `E_UNREPRESENTABLE` | Missing fields are named in sorted order |
| Aggregate output or `GROUP BY` in a query | `E_UNREPRESENTABLE` | Documents aggregate through layout elements and group bands |
| More than one ordering | `E_UNREPRESENTABLE` | A stored query has one sort field |
| Duplicate output key | `E_SYNTAX` | Editing profile diagnostic |
| `SELECT *` | `E_UNSUPPORTED` | Parser refusal; exit 6 |
| String literal containing a backslash | `E_UNREPRESENTABLE` | Portable predicate values cannot store it safely |
| Repeated composing input alias | `E_UNREPRESENTABLE` | A document query cannot self-join the same input |
| Composing joins not equal to inputs minus one | `E_UNREPRESENTABLE` | One equality per joined input |
| Leaf root with several queries, or one composing query | `E_UNREPRESENTABLE` | Several queries need a composing root |
| Applying a structural change | `E_UNSUPPORTED` | Table, alias, fields, join, input, or output-binding change |
| Applying a new or removed query | `E_BINDING` | `apply` preserves existing query identities |
| `NATURAL`, `CROSS`, `EQUI` join words | `E_SYNTAX` | Not in the editing program grammar |

Saving a program creates the source rows, schema, query graph, structural
sections for non-root nodes, and a generated editable table layout for the root:
a report-header title label, page-header column headings, and detail data fields
in the root program's output order. `save` always writes `"layout": true`; it
does not create a layout-free report.

---

## 4. Concrete syntax for the editing profile

The editing profile uses the grammar in §0.1.1 unchanged. It adds no `ID`
keyword, no store-identifier production, no `SELECT *` form, and no new literal
or join syntax. The semantic rules below decide whether a parsed program is
representable.

- A version other than `1` is `E_VERSION`; a malformed token or missing `AS`,
  `SELECT`, `FROM`, `;`, or `ROOT` is `E_SYNTAX`. `SELECT *` is `E_UNSUPPORTED`.
- `quoted` names are double-quoted; a doubled quote encodes one quote. The
  decoded name must be non-empty and contain no NUL, CR, or LF. Bare and quoted
  names denote exact Unicode scalar sequences; comparison is case-sensitive.
- `string` literals are single-quoted; a doubled quote encodes one quote; NUL is
  forbidden. `number` is an optional `-` and ASCII digits, no exponent and no
  leading zero unless `0`.
- An `input` is a physical table name when the query declares `ON <source>`, and a
  query symbol otherwise. An optional `AS <name>` names its alias; when omitted
  the alias is the input name. The two namespaces do not overlap within one query.
- The `projection` is always a non-empty output list. A leaf's outputs must cover
  every captured field once; a composing query's outputs must name child output
  keys. The parser accepts aggregates syntactically, and the editing profile then
  refuses them with `E_UNREPRESENTABLE`.
- `GROUP BY` and multiple `ORDER BY` terms parse, and the editing profile refuses
  them with `E_UNREPRESENTABLE`. `WHERE` predicates are AND-ed; `NATURAL`, `CROSS`,
  `EQUI`, `OR`, `IN`, `LIKE`, `BETWEEN`, functions, subqueries, `NOT`, `IS NULL`,
  and `NULL` are not accepted.

---

## 5. Static semantics of the editing profile

The editing profile's diagnostics come from `MADCLIEditingProfile`. They use
`E_UNREPRESENTABLE`, `E_BINDING`, `E_SYNTAX`, and `E_SNAPSHOT`, and carry a
diagnostic object with `code`, `message`, optional `query`, optional `field`, and
`span` (`startByte`/`endByte`, UTF-8 bytes, or `null`). Standalone `check`/
`run`/`plan` use `MADQLChecker` and its `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`,
`E_TYPE`, `E_CYCLE`, and `E_ROOT` codes where applicable. `check --for-save`
runs the standalone checker; its save-profile editing-profile diagnostics are
evaluated only when `--snapshot` is supplied. With `--live` and no snapshot,
representability is not evaluated and the result reports `saveable: true` with
empty `saveDiagnostics`.

### 5.1 Namespaces, identity, and membership

1. A source symbol and a query symbol are program-local names. Each query symbol
   must be unique (`E_SYNTAX` in the editing profile; `E_DUPLICATE` in the
   standalone checker). Source and query symbols are separate namespaces.
   Canonical emitted query symbols are the stored query name, `main` for a single
   unnamed report query, or `q<queryID>` when unnamed in a multi-query document;
   duplicate names receive `_2`, `_3`, ... suffixes. Canonical emitted source
   symbols are the leaf query name in a composition, the document filename stem
   for a single-leaf report, or `s<queryID>` fallback, with suffixes if needed.
2. There is no store id in the program. `apply` matches each program query to an
   existing document query by stored `RptqQuery.name`; a standard report whose
   sole leaf query has no name is matched positionally. A program query that
   matches no existing query is `E_BINDING`; `apply` never creates or deletes a
   query. It may name a subset of a composition's queries; queries not named are
   preserved. `ROOT` must name a query declared in the program.
3. A declaration's source symbol must name a source the command can resolve:
   `save` requires a binding and a captured schema for every declared source
   (from `--snapshot` files or live capture); `check --for-save` requires
   `--bindings` plus `--live` or `--snapshot`, but evaluates the editing-profile
   representability diagnostics only with `--snapshot` (`--live` checks the
   standalone/catalog path and does not evaluate representability); `apply`
   requires the document to have a source with that name (derived from the
   document filename stem for a single-leaf report, or from leaf query names in a
   composition). An unknown source is `E_BINDING`; a missing, incomplete, or
   mismatched snapshot is `E_SNAPSHOT` (or `E_INPUT` for an unreadable snapshot
   file).
4. A symbol is not a document name. `QUERY q21` does not read or write
   `RptqQuery.name`; `save` writes the program query symbols as stored names for
   multi-query documents and leaves a single report's leaf query unnamed.
5. Forward references between queries are legal; queries are processed in
   dependency order. A cycle is `E_SYNTAX` in the editing profile and `E_CYCLE` in
   the standalone checker.

### 5.2 Inputs and aliases

1. In a leaf, the single input is a physical table of the query's declared
   source, resolved against that source's captured schema. The table name must
   match the captured spelling; a quoted name is compared exactly.
2. In a composing query, every input is a declared query symbol that is not the
   query itself and does not create a cycle (`E_BINDING` for an undeclared child,
   `E_SYNTAX` for a cycle). A leaf input and a query input cannot share one
   `FROM`/join chain.
3. An input alias defaults to the input name; an explicit `AS <name>` is stored
   on the `RptqQueryTable` and emitted. A leaf's table name and alias are
   structural in `apply`: changing either is `E_UNSUPPORTED`. A composing input's
   alias must be unique within the query; a repeated alias is
   `E_UNREPRESENTABLE`.
4. Every field reference is qualified by an input alias. A reference to an alias
   not in the query is `E_BINDING` (editing profile) or `E_REFERENCE` (standalone
   checker); a field not on that input's schema or output list is `E_BINDING`
   (editing) or `E_FIELD` (standalone).

### 5.3 Projection

1. A leaf's output list must contain every captured schema field exactly once.
   Omitting a field is `E_UNREPRESENTABLE`, naming the missing fields in sorted
   order; selecting a field more than once is `E_UNREPRESENTABLE`. An aggregate
   output is `E_UNREPRESENTABLE`.
2. A leaf output's key is its explicit `AS` name or the field name; a duplicate
   key is `E_SYNTAX`. Current `save` and `emit` do not preserve a leaf output
   alias: `save` succeeds and stores the schema field under its field name, and
   `emit` writes the field name. Do not rely on a leaf `AS` alias round-tripping
   (§6.4).
3. A composing query's projection must be a non-empty output list; each output is
   `<input>.<childOutputKey> AS <key>` (the explicit key or the child output key).
   The input alias and child output key must resolve (`E_BINDING`); a duplicate
   key is `E_SYNTAX`; an aggregate output is `E_UNREPRESENTABLE`.
4. Output order is the written order and becomes `outputKey`/`outputIndex` on the
   corresponding `RptqQueryField` rows. A field used only in a join or predicate
   is not an output; it remains a non-output field row.
5. Canonical `emit` sorts a leaf's fields by schema field name, then query-field
   identifier. It orders a composing query's outputs by `outputIndex`. `save`'s
   generated layout orders the root's data fields in the root program's written
   output order.

### 5.4 Joins

1. A leaf in the editing profile has no joins: joining two tables in one leaf is
   `E_UNREPRESENTABLE`. A composing query must have one join per input after the
   first (`joins.count + 1 == inputs.count`); otherwise it is
   `E_UNREPRESENTABLE`.
2. A join has exactly one equality, `left = right`; both sides are fields and
   both must resolve to child output keys. The join kinds are `INNER`, `LEFT`,
   `RIGHT`, and `FULL`; `OUTER` is accepted after `LEFT`, `RIGHT`, or `FULL` and
   omitted by `emit`. Other join words are `E_SYNTAX` in a program.
3. A link in the document that uses another stored type (`EQUI`, `NATURAL`,
   `CROSS`) is outside the intended profile; current `emit` lowers it to
   `INNER JOIN`. The graph must be acyclic; cycles are `E_SYNTAX` (editing) or
   `E_CYCLE` (standalone).
4. Every input is connected by the `FROM`/join chain by construction; the grammar
   has no comma join and no cross join. `apply` refuses any change to a composing
   query's inputs, joins, or output bindings (`E_UNSUPPORTED`).

### 5.5 Predicates

1. Every predicate is `field operator (field | literal)`. The left field and a
   right field resolve against the input alias and schema field (leaf) or child
   output key (composing). A literal is a string or number; its stored form is
   the decoded string. A string literal containing a backslash is
   `E_UNREPRESENTABLE` in the editing profile.
2. Predicates are AND-ed in written order and duplicate predicates are redundant,
   not errors. There is no `OR`, `IN`, `LIKE`, `BETWEEN`, function, subquery,
   `NOT`, `IS NULL`, or `NULL` literal.
3. A predicate whose operands cannot be compared faithfully is `E_TYPE` in a
   composing query; a leaf predicate follows its driver's comparison. `apply`
   replaces all predicates on each edited query and binds them to the existing
   field rows. The stored order is the program order.
4. `ORDER BY` accepts at most one ordering in the editing profile; more is
   `E_UNREPRESENTABLE`. Its field must resolve to a captured field (leaf) or child
   output key (composing), otherwise `E_BINDING`. `ASC` is the default; `emit`
   always writes `ASC` or `DESC`.
5. Current `emit` writes each predicate parenthesized; the MADQL parser does not
   accept parenthesized predicates. `emit` therefore fails with `E_INTERNAL` (exit
   9) and writes no text for a document that carries any predicate (§6.1).

### 5.6 Root and reachability

1. Exactly one `ROOT <query symbol>;` is required, and the symbol must name a
   declared query (`E_BINDING` in the editing profile; `E_ROOT` in the standalone
   checker).
2. A single-query program must be a leaf (`QUERY ... ON ...`); a single composing
   query is `E_UNREPRESENTABLE`. A program with several queries must have a
   composing root; a leaf root with several queries is `E_UNREPRESENTABLE`.
3. A query not upstream of the root is legal and independently viewable
   (§2.6); `emit` declares it and `apply` can target or preserve it like any
   other query. A query may feed several consumers. The graph must be acyclic.
4. In a standard single-query report there is no stored root row; `emit` names the
   default leaf query as `ROOT main;` and `apply` preserves the rootless state.
   In a composition the stored root is preserved; `apply` does not change it.
   Applying a program that tries to change the root shape is rejected by the
   program checks above.

### 5.7 Offline and bound checks

| Command | Reads | Writes | Checks and connections |
| --- | --- | --- | --- |
| `run` / `madql run` | program, bindings or document | rows or file | grammar, symbols, references, outputs, live fields/types, credentials; connects |
| `check` / `madql check` | program, optional bindings/document | nothing | graph checks; `--live` or snapshot adds document/catalog checks; `--for-save` needs `--bindings` plus `--live` or `--snapshot`, and evaluates save-profile representability only with `--snapshot` |
| `plan` / `madql plan` | program, bindings or document | nothing | execution stages and SQL; no rows; `--live` optional |
| `madql save` | program, bindings, snapshots or live metadata | new `.mad` | parsing, bindings, captured schema, editing-profile diagnostics, generated layout; live capture connects for password sources |
| `madql emit` | `.mad` | text to stdout or `--out` | offline; profile/shape and canonical self-parse; no credentials |
| `madql apply` | program, base `.mad` | new `.mad` | offline; document-supplied schema, editing-profile diagnostics, structural checks, optional `--if-match`; no credentials or bindings |

`check --for-save` reports `saveable` and `saveDiagnostics` and adds
`save-profile` to `checksPerformed`. Its save-profile representability
diagnostics are evaluated only when `--snapshot` is supplied; with `--live` and
no snapshot, `check --for-save` runs the standalone/catalog checks, does not
evaluate representability, and reports `saveable: true` with empty
`saveDiagnostics` (a partial-projection program exits 0). Without `--bindings` or
`--against`, `check` reports `level: "graph"`; with bindings but no catalog it
reports `documentChecks: "pending"`. Snapshot mode is offline and rejects auth,
`--live`, and TLS options; `--live` and `--snapshot` are mutually exclusive.
Snapshots must be complete and their `logicalName` must match a declared source; a
single-source snapshot without `logicalName` inherits the program's sole source
symbol. `apply` performs the same profile checks against the document and has no
force mode. `--param` and `--params` are rejected with `E_UNSUPPORTED`.

---

## 6. Serialization, apply, and preservation

`emit` and `apply` are the editing profile's serialization operations. They are
offline; neither connects to a source. `save` is the reverse operation: it lowers
a checked program into a new document with sources, schema, query graph, sections,
and a generated table layout.

### 6.1 Canonical text and emit

`madql emit DOC [--out PATH]` writes one UTF-8 program with `MADQL 1;` first, a
final LF, and no BOM. `--out PATH` writes the file atomically, replacing an
existing path; no `--out` or `--out -` writes to stdout; `--json` requires
`--out PATH` and reports `path` and `bytes` (otherwise usage `E_USAGE`). `emit`
reads the document only and never refreshes or writes a cache.

Canonical rules:

1. Source declarations come first, deduplicated by source symbol, in first-use
   order among dependency-ordered queries; then a blank line if any source.
2. Query definitions follow in dependency order (upstream queries before
   consumers); the root is named last by `ROOT <symbol>;`.
3. Keywords are uppercase; two-space indentation for `SELECT` and `FROM`; one
   declaration per query separated by a blank line; no tabs; no comments.
4. Symbols and identifiers are bare when they match `[A-Za-z_][A-Za-z_0-9]*` and
   are not keywords; otherwise they are double-quoted with doubled quotes.
5. A leaf is `QUERY <symbol> ON <source> AS` with `SELECT <fields>` in canonical
   field order and `FROM <table> AS <alias>`; the `AS <alias>` is always emitted.
   A composing query is `QUERY <symbol> AS` with outputs ordered by `outputIndex`,
   `FROM <child> AS <alias>`, and each join `INNER|LEFT|RIGHT|FULL JOIN <child>
   AS <alias> ON <left> = <right>`; `OUTER` is omitted.
6. A predicate is written as `(<left> <op> <right>)` joined by `AND` in stored
   order; a numeric-looking stored value is unquoted and any other value is
   single-quoted with doubled quotes. Current `emit` then fails its own parse
   check for any document with a predicate (§6.4).
7. A single ordering is written `ORDER BY <alias>.<key> ASC|DESC`; no ordering is
   written when none is stored.
8. `emit` ignores layout sections, elements, groups, source endpoints,
   credentials, `sqlSourceText`, and other metadata: it writes the graph only.

`emit` fails with `E_UNREPRESENTABLE` and writes no partial text when the document
has no query, a leaf does not have exactly one table or has links, a composing
query has no input or no outputs, or the join graph cannot be reduced to one join
tree. It fails with `E_INTERNAL` when the text it produced does not parse; the
known case is the parenthesized predicate above. Re-emitting an unchanged document
is deterministic; re-applying an unchanged emitted leaf program is a no-op.

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`:

1. Parses the program, opens `DOC` offline, derives source descriptors and
   captured schemas from the document (no `--bindings`, credentials, or source
   connection), and runs the editing-profile checks.
2. Rejects `--out` equal to `--against` (usage), an existing `NEW` (`E_CONFLICT`),
   and a mismatched `--if-match` SHA-256 of the input bytes (`E_CONFLICT`). The
   input is never modified in place.
3. Matches each program query to an existing query by stored name (single
   unnamed leaf by position); an unmatched query is `E_BINDING`.
4. Checks structural identity before writing: a leaf's input count, joins, table
   name, alias, field set, and output keys must match the stored leaf, otherwise
   `E_UNSUPPORTED`; a composing query's inputs, joins, and output bindings must
   match, otherwise `E_UNSUPPORTED`.
5. Deletes and recreates the predicates and the single sort on each targeted
   query, bound to the existing `RptqQueryField` rows. It does not delete or
   recreate queries, tables, fields, links, sections, groups, or sources.
6. Writes a staged temporary document beside `NEW`, reads it back, and publishes
   it with a no-clobber atomic rename. On any failure `NEW` is untouched and
   `DOC` is unchanged. The command does not refresh; the new file has no cache
   (a later `result` exits 4 with `E_NO_RESULT` until `mad refresh`).
7. With `--json`, the success body contains `path`, `bytes`, and `queries` (the
   program's query count); it does not report a diff or a provenance decision.

Current apply limits (verified behavior):

- A leaf output alias is a structural mismatch: changing or adding output keys is
  `E_UNSUPPORTED`.
- For a composing query, the stored output comparison includes every child field
  row, including non-output fields. Applying unchanged an emitted composition
  whose composing query omits any child output fails with `E_UNSUPPORTED`. When
  every child output is present with its stored key (renaming across the full
  output set works only if all fields remain outputs and keys are unique),
  unchanged apply succeeds.
- Applying a program naming only some queries of a composition succeeds for
  those queries and leaves the others unchanged.

### 6.3 Preservation

`apply` preserves, and the staged write never partially updates:

- every query's layout sections, rows, elements, typography, geometry, and field
  bindings (`referencesQueryField` identities survive);
- every `RptqQueryGroup` and its group header/footer sections;
- every source's `RptqDatabase` and `RptqDatabaseCredentals` rows, endpoints,
  driver id, and username hint; credentials are never copied into the program or
  output text;
- the document row, paper size, metadata plist, thumbnail, and required
  capabilities;
- every query not targeted by the program, and every query's ids, table aliases,
  drop indices, links, field rows, output keys, and output order;
- every query's `sqlSourceText`; unlike the earlier proposed policy, `apply`
  neither clears nor marks it stale and does not report a provenance change.

Field identity is `(query, query table, schema field)`. Because `apply` refuses
structural changes to tables, fields, links, and output bindings, it cannot
orphan a layout element's field reference or a group's field through a program
edit; predicates and sorts are not referenced by layout. A layout element that
displays a field survives with the same id and binding across an applied predicate
or sort edit. A no-op `apply` of a representable leaf document preserves layout
element ids and `diff --scope all --exit-code` reports `identical`.

### 6.4 Refusals and unrepresentable shapes

| Condition | Code | Surface and behavior |
| --- | --- | --- |
| Leaf reads not exactly one table, or has a join | `E_UNREPRESENTABLE` | `save`/`apply` validation; `check --for-save` with `--snapshot`; `emit` also refuses |
| Leaf omits a captured field or repeats one | `E_UNREPRESENTABLE` | Missing fields listed in sorted order; no output written |
| Query has an aggregate output | `E_UNREPRESENTABLE` | Use layout aggregate elements |
| Query has `GROUP BY` | `E_UNREPRESENTABLE` | Use layout group bands |
| Query has more than one ordering | `E_UNREPRESENTABLE` | Stored query has one sort; no output written |
| Duplicate output key | `E_SYNTAX` | Editing profile diagnostic; exit 6 |
| `SELECT *` | `E_UNSUPPORTED` | Parser refusal; exit 6 |
| String literal containing `\` | `E_UNREPRESENTABLE` | Portable predicate value cannot store it safely |
| Repeated composing input alias | `E_UNREPRESENTABLE` | One input table row per alias |
| Composing joins != inputs - 1 | `E_UNREPRESENTABLE` | One equality per joined input |
| Root leaf with several queries; single composing query | `E_UNREPRESENTABLE` | Root shape rule (§5.6) |
| Unknown source, table, field, query, input, predicate, or order field | `E_BINDING` | Editing validation; standalone checker uses `E_SOURCE`/`E_FIELD`/`E_REFERENCE`/`E_ROOT` |
| Duplicate query symbol or graph cycle | `E_SYNTAX` | Editing profile; standalone uses `E_DUPLICATE`/`E_CYCLE` |
| Apply structural change | `E_UNSUPPORTED` | Inputs, joins, table, alias, fields, output bindings; no output |
| Apply unmatched query | `E_BINDING` | No query creation or removal |
| Emit document with no query, multi-table leaf, no input/output, or unjoinable tree | `E_UNREPRESENTABLE` | No partial text |
| Emit parenthesized predicate self-parse failure | `E_INTERNAL` | Exit 9; no partial text |
| Missing snapshot, incomplete snapshot, or endpoint mismatch | `E_SNAPSHOT` | `save`/`check --for-save` snapshot validation |
| Snapshot logical name not declared | `E_BINDING` | Snapshot validation |
| Existing destination or stale `--if-match` | `E_CONFLICT` | Exit 7; input and destination untouched |

Further current implementation limits:

- A leaf output `AS` alias is accepted by `check --for-save` with `--snapshot`
  and by `save` (such a snapshot check reports `saveable: true`), but is not
  stored, emitted, or preserved by `save`: the stored leaf uses schema field
  names. `apply` then sees a different output-key set and refuses it with
  `E_UNSUPPORTED`.
- A document with a stored link type `EQUI`, `NATURAL`, or `CROSS` is outside the
  intended profile; current `emit` silently emits `INNER JOIN` for it.
- Stored query sort is preserved and emitted; the document refresh path's visible
  row order is not guaranteed by this specification.
- Native SQL-entry text (`sqlSourceText`) and layout state are not
  unrepresentable: `emit` reads the compiled query graph and ignores layout;
  `apply` preserves both. Report-dependent leaf projection is not expressed in
  the program.

### 6.5 Worked save -> emit -> apply and refusal examples

Create an offline SQLite fixture and the matching program:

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
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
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

Expected behavior: `sources capture` exits 0 with `complete: true`; `check
--for-save` (with the `--snapshot` shown) exits 0 with `saveable: true` and empty
`saveDiagnostics`; `save` exits 0 with `layout: true`, `liveValidation: "pending"`, and
`outputs: ["amount", "id", "region"]` (sorted schema field names; the generated
layout's data fields stay in program order `id`, `region`, `amount`); `emitted.madql`
contains:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

Applying that text unchanged exits 0; `diff sales.mad applied.mad --scope all
--exit-code` prints `identical`, layout section and element ids are unchanged,
and `mad result applied.mad` exits 4 with `E_NO_RESULT` until a refresh.

Now apply a predicate edit. A changed program (same fields) is:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  WHERE s.region = 'North'
  ORDER BY s.amount DESC;

ROOT main;
```

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json`
exits 0; layout ids are preserved; `mad refresh filtered.mad --json` publishes
two rows, and `mad result filtered.mad --json` returns columns `"sales0"."amount"`,
`"sales0"."id"`, `"sales0"."region"` with rows `["40.00", 1, "North"]` and
`["20.00", 3, "North"]`. `mad madql emit filtered.mad --out filtered.madql` is
currently refused: exit 9 with `E_INTERNAL`, message `The emitted program does
not parse: Expected a name.`, and no output file (the predicate-parentheses
limitation of §6.1).

A verified unrepresentable program (missing captured field `region`) is:

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.amount FROM sales AS s;
ROOT sales;
```

For this program in a file `bad.madql`, `check --for-save --bindings sources.json --snapshot
sales.schema.json` and `madql save` both exit 6 with `saveable: false` for
`check`, `code: "E_UNREPRESENTABLE"`, message `The query 'sales' does not select
every field of 'sales'; missing: region. A stored leaf projects all fields, so a
layout element can bind to any of them.`, and `saveDiagnostics` naming `query:
"sales"`, `field: "region"`, and span bytes 29-34; `bad.mad` is not created.
`check --for-save --bindings sources.json --live` does not evaluate the save-profile diagnostics and
exits 0 with `saveable: true` and empty `saveDiagnostics`.

A verified structural-edit refusal uses a changed output key:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.id AS ident, s.region, s.amount
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

`mad madql apply changed.madql --against sales.mad --out changed.mad --json`
exits 6 with `E_UNSUPPORTED`, message `Apply cannot change the leaf 'main'
fields or output keys; save a new report instead.`, and writes no `changed.mad`.
A leaf table or alias change, a composing input/join/output-binding change, and a
join-type change on a composition all fail the same `E_UNSUPPORTED` way; a
mismatched `--if-match` exits 7 with `E_CONFLICT` and writes no output.

Editing is not reconstructing. `save` creates a new document from a validated
program, bindings, and captured schema, with store-allocated ids and a generated
table layout. `apply` edits an existing document's predicates and sort without
changing its query identities, layout, groups, sources, or metadata. Changing a
source endpoint or credential is a CLI/runtime operation, not a MADQL edit;
reconstructing an existing document's layout or altering schema is not a program
operation.

---

## 7. Acceptance corpus

The `Checked-in test` rows are exercised by the named checked-in tests. The `Built mad
binary` rows were verified manually against the built `mad` binary on current master and do
not yet have dedicated checked-in process assertions. `Future design` rows are design
targets, not current gaps.

| Case | Coverage | Basis |
| --- | --- | --- |
| Two-source demo program, exact columns and rows, JSON envelope | `CLI/Tests/run-cli-tests.sh` (substring checks) and built `mad` binary (full envelope) | Checked-in test + manual verification |
| Parser/checker diagnostics: `E_VERSION`, `E_UNSUPPORTED` for `SELECT *`, `E_DUPLICATE`, `E_CYCLE`, `E_ROOT`, `E_FIELD`, grouping `E_SYNTAX`, UTF-8 spans | `MAD/MADTests/MADQLTests.m` | Checked-in test |
| Exact decimal `SUM`/`AVG`/`MIN`/`MAX`, declared scale, 38-digit/overflow/non-finite/non-integral `E_UNREPRESENTABLE`, NULL aggregates | `MAD/MADTests/MADQLTests.m` | Checked-in test |
| Local comparison `E_TYPE`, join-uniqueness warning, independent-source warning, row ceiling `E_LIMIT`, paging | `MAD/MADTests/MADQLTests.m` (row ceiling, paging, nonzero warnings) and built `mad` binary (`E_TYPE`, warning text) | Checked-in test + manual verification |
| Missing binding `E_SOURCE`, bad syntax `E_SYNTAX`, offset without root `ORDER BY` `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | Checked-in test |
| Typed runtime parameters (INTEGER, DECIMAL, TEXT, BOOLEAN, DATE/TIME/TIMESTAMP/TIMESTAMPTZ, NULL), pre-connection validation, local/source binding, trace redaction | `CLI/Tests/run-madql-select-tests.sh` and `MAD/MADTests/MADQLTests.m` | Checked-in test |
| Partial leaf projection refused by `save`/`check --for-save --snapshot` with `E_UNREPRESENTABLE` and no file | `CLI/Tests/run-authoring-tests.sh` (`save`) and built `mad` binary (`check --for-save --snapshot`) | Checked-in test + manual verification |
| `check --for-save` save-profile diagnostics require `--snapshot`; `--live` does not evaluate representability (partial program reports `saveable: true`, empty `saveDiagnostics`) | built `mad` binary | Manual verification (no dedicated checked-in test) |
| One-shot `mad describe --query N` active compiled columns vs `serve` `describe` per-table stored-alias columns | built `mad` binary | Manual verification (no dedicated checked-in test) |
| Save, emit, run, and unchanged apply preserve layout ids; `diff` reports identical | `CLI/Tests/run-authoring-tests.sh` | Checked-in test |
| Stale `--if-match` and existing destination are `E_CONFLICT` with no output | `CLI/Tests/run-authoring-tests.sh` (stale apply, existing save destination) and built `mad` binary (existing apply destination) | Checked-in test + manual verification |
| Composition emit (from `compose build`) and structural join-kind change refused with `E_UNSUPPORTED` and no output | `CLI/Tests/run-authoring-tests.sh` | Checked-in test |
| Aggregate, `GROUP BY`, multiple orderings, multi-table leaf refused with `E_UNREPRESENTABLE` | built `mad` binary | Manual verification |
| Predicate edited by `apply`, refresh filters rows, layout ids preserved | built `mad` binary | Manual verification |
| Emit of a document with a predicate fails `E_INTERNAL`; leaf output alias not preserved; re-applying an emitted composition whose composing query projects only a subset of child outputs fails `E_UNSUPPORTED` | built `mad` binary | Manual verification (current limitation) |
| Leaf alias, free input alias, layout/field identity preservation, source endpoint preservation | built `mad` binary | Manual verification |
| Query creation/deletion through the editing profile | Future design | §8 decision 2 |
| Stored explicit leaf output list and projection-mode opt-in | Future design | §8 decisions 1 and 12 |
| `GROUP BY`/`ORDER BY` mapping to layout groups and sections | Future design | §8 decision 3 |
| Parameters, typed literals, `NULL`/`IS NULL`, collation controls | Future design | §8 decision 6 |
| Layout interchange around MADQL; final unified grammar | Future design | §8 decisions 8 and language direction |

The editing corpus runs on the same engine revision on Linux, Windows, and native
macOS where the engine is built. A build that only parses is not conformant: it
must save, emit, apply, reopen, and preserve the layout as §6.3 requires.

---

## 8. Future MADQL direction and open decisions

This section is future design direction, not a description of current gaps. The
experimental MADQL 1 syntax described in this file is not a compatibility
commitment: the forthcoming language will be called MADQL, and it is not required
to accept the experimental query text. The implemented code remains the reference
for current behavior and preservation guarantees until the new definition lands.

| # | Decision | Current experimental status | Future direction |
| --- | --- | --- | --- |
| 1 | Leaf projection | Standalone explicit ordered outputs; editing leaf lists every schema field | Define one stored leaf projection representation, unique keys, and stable order |
| 2 | Creation and ids | `madql save` creates a new document with store-allocated ids; `apply` cannot create/delete queries | Decide whether a future program creates queries or stays an existing-document edit |
| 3 | Grouping and presentation groups | Standalone `GROUP BY`/`ORDER BY` and aggregates; editing refuses them and preserves layout groups | Map grouping to layout groups/sections only after section creation/removal is safe |
| 4 | Join types | Program supports `INNER`, `LEFT`, `RIGHT`, `FULL`; other stored types lower to `INNER` on emit | Decide whether stored `EQUI`/`NATURAL`/`CROSS` are refused or represented explicitly |
| 5 | SQL-entry provenance | `apply` preserves `sqlSourceText` untouched and reports nothing | Choose clear-on-change, mark-stale, or refuse, and report it in the result |
| 6 | Literal typing, NULL, and collation | Store keeps predicate values as strings; no `NULL`/`IS NULL` or collation override | Pin typed literals, NULL, and per-driver coercion rules before parity claims |
| 7 | Schema and catalog qualification | Captured schema holds table/field names; dotted names are captured names | Define qualified-name spelling rather than inventing a second grammar |
| 8 | Layout interchange | Layout is not in MADQL; separate layout commands exist | Keep query and layout specifications separate and protect each round trip |
| 9 | Cross-driver equality | Composing comparisons use local SQLite; unfaithful comparisons fail `E_TYPE` | Keep explicit failure; do not coerce silently |
| 10 | Language and document naming | `MADQL 1` program version is independent of engine and format versions | Version machine-readable contracts and refuse unknown language versions with `E_VERSION` |
| 11 | Public schema surface | Standalone exposes outputs; documents expose active-plus-required columns | Define a stable public schema and how `describe`/`node-result`/export report it |
| 12 | Projection-mode opt-in | Editing leaves always use layout-driven all-field queries | Decide per-query flag or explicit declaration with deliberate opt-in and migration |
| 13 | Source binding and authorization | Bindings file or `--against` plus separate credential modes; secrets stay out | Keep binding and authorization outside program text on every interface |
| 14 | Document-free execution | Executor materializes intermediate queries in isolated SQLite and returns typed result | Consider streaming without changing result semantics or cache behavior |
| 15 | Saving to `.mad` | `madql save` creates a document with generated table layout; bindings and schema required | Define a layout-optional or layout-supplied save in the future language |

---

## 9. Handoff summary

- **What data does this query expose?** In the standalone profile, the program's
  explicit ordered outputs; the caller receives typed columns, rows, and a row
  count with no document or layout involved. In the editing profile, a leaf's
  runtime columns are its active-plus-required document fields; `node-result` or a
  node export is the authoritative read, not `describe` or the program text.
  Composing queries expose their ordered output keys.
- **What survives an edit and reapply?** `emit` reads a document without changing
  it. `apply` writes a new document preserving query ids, untouched queries,
  tables, aliases, field identities, links, output keys and order, layout elements
  and bindings, groups and group sections, source rows, endpoints, credentials,
  paper, thumbnail, metadata, and `sqlSourceText`. It replaces predicates and one
  sort on targeted queries; structural changes are `E_UNSUPPORTED`; a refused edit
  writes nothing and leaves both input and destination untouched; the new document
  has no cache until refresh.
- **What is needed before authoring from an empty directory?** `madql save`
  already creates a report from a program when source bindings and a captured
  schema are supplied, and generates an editable table layout. Layout authoring is
  the separate layout commands; layout interchange, layout-optional reports,
  parameters, and a final MADQL grammar remain future design (§8).

---

## 10. References

- [`docs/developers/cli.md`](cli.html) — current CLI commands, options, examples,
  and editing-profile limits.
- [`docs/developers/cli-spec.md`](cli-spec.html) — command, process, output,
  credential, layout, and platform contracts.
- [`docs/developers/sql-entry.md`](sql-entry.html) — the independent SQL-entry
  parser/compiler that MADQL's editing profile does not use for replacement.
- [`docs/developers/data-object.md`](data-object.html) — definition, schema, and
  result-set contract; active-field and single-query facts.
- [Composition Reports](../composition.html) — every node is a report; the root is
  the default node.
- [`docs/developers/data-sources.md`](data-sources.html) — source identity,
  endpoint normalization, and credential binding.
- `MAD/Source/rptq/store/MADStoreSchema.m` — query-graph entities; the editing
  profile preserves these rows.
- `MAD/Source/MADQueryFull.m` — leaf and composing query compilers;
  `MAD/Source/MADQueryActiveQueryFields.m` — the active-field rule;
  `MAD/Source/MADOperationRefresh.m` — required fields a parent imposes on a leaf.
- `CLI/Source/Authoring/MADCLIEditingProfile.h` and `.m` — editing-profile
  diagnostics, save lowering, canonical emit, and apply/preservation.
- `CLI/Source/Commands/MADCLIAuthoringCommands.m` and
  `CLI/Source/Commands/MADCLIQueryCommands.m` — `check --for-save`, `madql
  save|emit|apply`, and standalone command registration.
- `MAD/Source/MADQL/` — program parser, checker, executor, and result model;
  `MAD/MADTests/MADQLTests.m` — grammar, checker, and executor tests.
- `CLI/Tests/run-cli-tests.sh` and `CLI/Tests/run-authoring-tests.sh` — process
  tests for standalone MADQL and the authoring/editing surface.
