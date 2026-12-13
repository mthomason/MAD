---
layout: default
title: "MADQL (implemented Stage 1 subset)"
description: "The shipped standalone query text, its grammar, semantics, and the proposed existing-document editing profile."
---

# MADQL (implemented Stage 1 subset)

**Implemented Stage 1 subset, plus a proposed editing profile.** A shipped `mad`
binary parses and executes the standalone language in §0.1 and §0.1.1 against
caller-bound sources. The existing-document profile in §1.1 and §2-§6 -- `madql
emit`, `madql apply` and saving a program to a `.mad` -- remains proposed and is
not implemented by any stage. `MUST` and `MUST NOT` are requirements for a host
that claims the implemented core; `SHOULD` marks a recommendation whose violation
the implementation must document. The Stage 1 implementation record lives in the
internal design tree; the companion [`cli-spec.md`](cli-spec.html) owns the
commands, the process contract, credentials, output envelopes, and platform
adapters; this file owns the program, its grammar, its static semantics, its
canonical text, and its mapping onto the document's query graph. The acceptance
examples for the editing profile are specifications for future work; the examples
in §0.1 are executed by the Stage 1 process tests.

---

## 0. The implemented standalone contract

MADQL is a standalone relational query language over named, configured data sources. Given
source bindings and authorization, an author can reference accessible relations, define new
joins and intermediate queries, and execute the program to obtain a tabular result. A `.mad`
document, a pre-existing report graph, and a report layout are all optional: none is required
to write or run a MADQL program.

The program names its sources; the caller binds each name to a configured data source and
supplies authorization. Credentials never appear in the program. The program's explicit
outputs, not a report layout, determine the result columns. A `.mad` may optionally supply
source bindings through `mad run --against DOC`; it is not required to run.

### 0.1 Worked example: two database systems, no report (implemented)

The following program is the one `mad demo` writes, and the Stage 1 process tests execute
it. `billing` and `ledger` are SQLite files here, so the example runs offline; the same
program binds to MySQL, PostgreSQL or SQL Server by changing `sources.json`:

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

Each leaf has an explicit output list; the composing query reads the leaves' output keys.
The caller binds the names:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

and runs:

```sh
mad run balance.madql --bindings sources.json --format json
```

With Invoice rows `(1, 40)`, `(2, 60)` and Payment rows `(1, 10)`, `(1, 15)`, the ordered
columns are `invoice_id`, `total`, `amount` and the rows are `(1, "40.00", "10.00")`,
`(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"command":"run","commandContractVersion":2,
 "columns":[{"key":"invoice_id","type":"Integer"},
            {"key":"total","type":"String"},
            {"key":"amount","type":"String"}],
 "rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],
 "rowCount":3}
```

The CLI owns the result envelope and the command contract ([`cli-spec.md`](cli-spec.html)).
What the language fixes is the contract: source names are bound outside the text,
credentials are outside the text, and the program's outputs determine the columns.

### 0.1.1 The implemented grammar

The Stage 1 parser accepts this grammar; a construct outside it is a diagnostic, not a
silent approximation.

```ebnf
program    = "MADQL", "1", ";", {source}, query, {query}, "ROOT", name, ";" ;
source     = "SOURCE", name, ";" ;
query      = "QUERY", name, ["ON", name], "AS", "SELECT", output, {",", output},
             "FROM", input, {join}, ["WHERE", predicate, {"AND", predicate}],
             ["GROUP", "BY", field, {",", field}],
             ["ORDER", "BY", ordering, {",", ordering}], ";" ;
output     = field | aggregate, ["AS", name] ;
aggregate  = ("COUNT", "(", ("*" | field), ")")
           | ("SUM" | "MIN" | "MAX" | "AVG"), "(", field, ")" ;
input      = name, ["AS", name] ;
join       = ("INNER" | "LEFT" | "RIGHT" | "FULL"), ["OUTER"], "JOIN", input, "ON", field, "=", field ;
predicate  = field, ("=" | "<>" | ">" | ">=" | "<" | "<="), (field | string | number) ;
ordering   = field, ["ASC" | "DESC"] ;
field      = name, ".", name ;
name       = bare | quoted ;
```

Rules:

- UTF-8, no BOM. Space, tab, CR, LF and a line comment from `--` through end of line
  separate tokens.
- Keywords are ASCII, case-insensitive and reserved: `MADQL`, `SOURCE`, `QUERY`, `ON`,
  `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`, `WHERE`,
  `AND`, `GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`, `MAX`,
  `AVG`. A reserved word used as a name is double-quoted.
- `bare` matches `[A-Za-z_][A-Za-z_0-9]*`. A double-quoted name doubles an embedded
  quote and denotes the exact decoded scalar sequence; comparison is case-sensitive.
- A `string` is single-quoted and doubles an embedded quote. A `number` is an optional
  `-` and ASCII digits, with no exponent.
- A query with `ON` is a leaf: its inputs are physical tables of that source, and
  `field` names a table alias and a schema field. A query without `ON` is composing:
  its inputs are query symbols, and `field` names a child output key.
- An output's key is its explicit `AS` name, or the field name when `AS` is omitted.
  An output is a field or one of the five aggregates; an arbitrary expression is not
  an output.
- A leaf may join several tables of its source; a composing query joins materialized
  child outputs. Each join has exactly one equality, evaluated left to right.
- Predicates are AND-ed and compare a field with a field, string or number.
- A query that mixes aggregate and non-aggregate outputs must group every non-aggregate
  output; `GROUP BY` without an aggregate is an error. `ORDER BY` names a field in
  scope; in an aggregate query it must be grouped or be an output.
- `ROOT` names the returned query. Every declared query is checked, including nodes
  outside the root's closure.
- `SELECT *`, arbitrary expressions, `OR`, `IN`, `LIKE`, `BETWEEN`, `DISTINCT`,
  `LIMIT`, parameters and subqueries are not in the grammar.

`COUNT(*)` counts rows. `SUM` and `AVG` return exact decimals, `MIN` and `MAX` keep the
operand's kind, and `COUNT` returns an integer. Aggregation and grouping are evaluated
locally with exact decimal arithmetic after the inputs are materialized.

**Local comparison semantics.** A composing join or predicate compares materialized SQLite
values. Text equality is exact Unicode code-point equality (SQLite `BINARY`), independent
of source collations. Both operands must be integer/boolean or both must be
text/date/time/timestamp; an exact decimal or floating-point operand is `E_TYPE` because
SQLite cannot compare it without loss, and incompatible kinds are `E_TYPE` as well. A leaf
join or predicate follows its source driver's comparison instead.

The language diagnostics use `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED` and `E_LIMIT`; input and output failures use
`E_INPUT` and `E_OUTPUT`. A syntax or semantic diagnostic carries a zero-based,
end-exclusive UTF-8 span where one is known.

### 0.2 Layout-independent projection is implemented for standalone programs

The standalone profile implements layout-independent projection: a query's explicit output
list, not a report layout, determines what it exposes. A leaf exposes exactly its listed
fields, under their output keys, in order; a composing query exposes its ordered outputs.
Fields needed only for joins, filters or grouping are read internally but are not part of
the public result. `SELECT *` is not accepted.

The existing-document editing profile (§1.1, §2-§6) still derives a leaf's fields from the
document's layout, and its projection representation -- whether explicit outputs reuse
`outputKey`/`outputIndex`, a new projection entity, or a per-query mode -- remains a design
decision. §2.2.5 gives the designs and §8 the open choices.

### 0.3 Design intent and history

The first proposal, before the engine review, began with a clean relational model: every
query — leaf or composing — had a named, ordered output schema; a leaf was a `SELECT` with
explicit projections and aliases; a composing query read the outputs of other nodes. The
shipped engine does not store that for a leaf. The rewrite kept the graph-edit and
preservation intent and moved leaf projection into the target profile. Stage 1 implements
that target for standalone programs: a query over configured sources, with
layout-independent projection.

| Capability | Status | Why |
| --- | --- | --- |
| Explicit leaf projection and aliases | **Implemented** for standalone programs; the editing profile remains open | The result schema comes from the program, not a layout |
| Ordered output schema on every query | **Implemented** for standalone leaves and composing queries | The output list is the result schema |
| Standalone source binding | **Implemented** (`--bindings`/`--against`) | A program names sources; the caller binds them to configured sources |
| Predicates | **Implemented** (flat AND comparisons) | The predicate model supports flat AND comparisons |
| Groups and ordering | **Implemented** in standalone programs; the editing profile preserves groups | Groups also own report sections; layout coupling remains for edits |
| Creation and id allocation | Standalone text names queries; saving to a `.mad` deferred | The edit profile requires store ids; the target does not |
| Native SQL-entry text | Not a semantic input; provenance preserved | The compiled graph is the query; `sqlSourceText` is provenance |
| Nodes outside the root's closure | **Implemented** in standalone programs | Every node in a composition is a report |
| Layout interchange | Separate (CLI spec §7) | Layout is not query text |

The long-term goal is unchanged: define a multi-source query that can be understood and used
without a report layout. Stage 1 delivers it for the standalone profile; §1.1 and decision 1
carry the remaining editing-profile choices.

---

## 1. What MADQL is, and what it is not

MADQL has two operating profiles. The **standalone profile** (§0) is implemented: a program
defines its own queries, source names are bound by the caller to configured data sources, and
explicit outputs determine the result; no `.mad`, report graph, or layout is required. The
**existing-document editing profile** (§1.1, §2–§6) is proposed: a program would be a textual
projection of the query graph a `.mad` already stores, editing that graph, keeping the
document's query membership and root, resolving store identifiers, and preserving the layout
and surrounding state. No Stage 1 command implements `emit`, `apply` or `save`.

| Concern | Owner |
| --- | --- |
| Target grammar, source references, projection, static semantics, canonical text, result shape | this file |
| Standalone run, source bindings, authorization, credentials, output envelopes, `emit`/`apply` commands | [`cli-spec.md`](cli-spec.html) |
| Query-graph mapping and preservation rules for the existing-document profile | this file |
| Translating one pasted `SELECT` into one query | [`docs/developers/sql-entry.md`](sql-entry.html) |
| Document and store format, query row identity, layout rows | [the `.mad` format specification](../README.html) and `MAD/Source/rptq/store/MADStoreSchema.m` |

Three rules hold in both profiles:

1. **No secret or endpoint is in the program.** In the target, the caller binds a logical
   source name to a configured source and supplies authorization. In the editing profile, a
   source declaration binds to an existing `RptqDatabase` row by its store identifier. The
   program never carries a host, port, database, username, password, or connection string.
2. **No layout is in the program.** The target has none. The editing profile preserves the
   document's layout and does not express it; layout interchange is the CLI spec's §7.
3. **Outputs are the program's business.** The standalone profile requires explicit outputs,
   and they determine the columns. The proposed editing profile would derive a leaf's fields
   from the document's layout, links, groups, and consumers; a future implementation must
   preserve that behavior.

The editing profile additionally fixes query membership and root identity, uses store
identifiers, and preserves layouts, groups, sources, and metadata. Those rules apply to that
profile only; they do not constrain the target.

### 1.1 Two profiles

| Capability | Standalone profile (implemented) | Editing profile (proposed) |
| --- | --- | --- |
| Base document | Optional; none required | Required; query membership and root are the base's |
| Source binding | Caller binds logical names to configured sources | `SOURCE ... ID` binds existing `RptqDatabase` rows |
| Authorization | Caller supplies credentials outside the text | Caller supplies credentials at refresh; no secret in the document |
| Store identifiers | None in the program | Query, source, and field store ids are the identity |
| Leaf projection | Explicit, ordered outputs (**implemented**) | Layout-driven active fields; written `SELECT *` |
| Composing outputs | Explicit, ordered outputs | Explicit `field AS key` |
| Groups and aggregation | `GROUP BY` and aggregates (**implemented**) | Preserved, not expressed |
| Layout | None required | Preserved; not expressed |
| Result schema | Defined by the program | Depends on layout, links, groups, and consumers |
| Public schema | Outputs only; private fields not addressable | The whole active-plus-required result |
| Join keys | Outputs, or a declared hidden key (open design) | Any schema field a parent requires |
| Persistence | Text; saving to a `.mad` is a future capability | Edits the existing `.mad` |

The standalone profile is implemented in Stage 1. The editing profile, including its
projection representation and migration path, remains proposed (§0.2, §8).

The existing SQL-entry compiler is reused for the `SELECT` body in the editing profile, but
not for its replace-the-query policy. SQL entry deletes and recreates the query and can
orphan layout references; the editing profile must preserve field identity and refuse an
edit that would orphan a layout, group, or parent reference (see §6.3). The target's
compiler may share the body parser, but its output and source-binding semantics are its own.

---

## 2. What the existing-document profile can represent

This section records the shipped store and compiler that the proposed editing profile must
preserve. The implemented standalone profile reuses the same engine primitives but does not
use this document model. Nothing in this section is a constraint on the standalone language.

### 2.1 The query graph

A document stores a graph of `RptqQuery` rows. Each query owns:

- zero or more `RptqQueryTable` rows, each with a computed alias and either a
  `RptqDatabaseSchemaTable` (a physical table in that query's `inDatabase`) or an
  `upstreamQuery` (another report node);
- one `RptqQueryField` per schema field of each included table;
- zero or more `RptqQueryLinks` (one join condition each: a left field, a right field, and a
  `MADLinkType`);
- zero or more `RptqQueryPredicate` rows (a left side, a comparison operator, and a right
  side that is a field or a stored value string; predicates are AND-ed flat);
- zero or more `RptqQueryGroup` rows (a field, a sort direction, a weight, and the report's
  group header/footer sections);
- a `sqlSourceText` (provenance of the last applied SQL-entry text), `override` and
  `overrideText` (read only by a debug description today), and a `cachedText` slot.

The entities and columns are declared at
[`MADStoreSchema.m:494-586`](https://github.com/mthomason/MAD/blob/master/MAD/Source/rptq/store/MADStoreSchema.m). The join
types are [`MADQueryLinkType.h:12-20`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryLinkType.h); the predicate
operators are [`MADPredicateOperator.h:12-19`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADPredicateOperator.h).

A **source query** (a leaf) has an `inDatabase` and physical tables. A **composing query**
has query tables whose `upstreamQuery` points at another query. A query with both is
outside the profile; so is a query with neither (an empty query), except for a newly created
root before its first input, which MADQL never sees.

### 2.2 The query's output is not a stored SELECT list

This is the decisive fact, and the original draft assumed the opposite.

- **A leaf query has no projection.** The generated `SELECT` is the set of fields the
  report's data elements, aggregate elements, barcode elements, links, and groups reference
  — `MADQueryActiveQueryFields` — plus the fields a downstream consumer requires
  ([`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)).
  The all-fields form is a designer preview; refresh uses the active set. The column names
  are the generated `"<queryAlias>"."<schemaField>"` aliases — the SQL alias, for example
  `Invoice0.InvoiceId` — sorted by that alias
  ([`MADQuerySelectExpressionActiveFields.m:32-56`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQuerySelectExpressionActiveFields.m)).
  The `outputKey`/`outputIndex` columns exist on every field row, but the leaf compiler
  ignores them; there is no leaf projection it honors.
- **A composing query does have an output list.** Its `SELECT` is
  `orderedOutputFieldsWithError:`: the fields with a non-empty `outputKey`, ordered by
  `outputIndex`, each emitted under that key
  ([`MADQueryFull.m:415-480`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)). This is the one place a
  program can name output columns.

Therefore:

- A leaf query is written `SELECT *`. `*` denotes "the leaf has no projection to declare";
  it is **not** a promise that the runtime result has every schema field. The runtime
  columns are a function of the graph *and* the layout.
- An `AS` alias in a leaf projection is `E_UNREPRESENTABLE` in core 1. There is nowhere to
  store it.
- A composing query is written with explicit `field AS key` outputs; the order is the output
  order. An output key must be non-empty and unique.

If the editing product needs a text-defined leaf projection, that is a compiler and
store-write change: make the leaf compiler honor the existing `outputKey`/`outputIndex` on
every `RptqQueryField`. The standalone profile already uses explicit outputs; the editing
profile does not.

#### 2.2.1 What `SELECT *` means

Under the initial, layout-driven profile, `SELECT *` is **not** SQL's "all columns." It
means "this leaf declares no projection; the document decides the runtime columns." The
document's data elements, aggregate elements, barcode elements, links, groups, and
downstream consumers supply the active fields; the leaf compiler orders them by generated
alias. If none of them reference a field, the leaf
has no active fields: refresh compiles an empty SELECT and fails with "Empty query while
using only active fields." The all-fields form is a designer preview, not the refresh
result. A leaf with no layout fields and no link, group, or downstream-consumer references
therefore cannot produce a result, rather than returning every schema column.

The implemented standalone profile disallows `SELECT *`: every output is listed explicitly,
so the result order is the written order and never depends on metadata. The editing profile
keeps the layout-driven meaning above.

Spellings that mislead a SQL reader:

| Spelling | What it is | Why it misleads |
| --- | --- | --- |
| `SELECT *` (initial profile) | "No stored projection; the layout decides" | SQL readers expect all columns; a leaf with no active fields fails rather than returning them |
| `FROM q21` | An upstream query input, not a table | Looks like a table name |
| `field AS key` (composing) | An output-key binding, not an expression alias | Looks like a SQL alias; it sets the published column name |
| `WHERE n = 1` | A stored string literal, canonicalized to `'1'` | SQL readers expect numeric typing |
| `JOIN ... ON a = b` | One equality in a graph edge | SQL readers expect arbitrary join predicates |
| No `GROUP BY` | Groups are preserved, not expressed | SQL readers expect grouping in the statement |

A future spelling such as `SELECT BY LAYOUT` (initial) or `SELECT OUTPUT ...` (target) would
avoid the first row's ambiguity; core 1 keeps `SELECT *` and documents it here.

#### 2.2.2 A leaf with a layout, a group, and a parent requirement

Take a `Customer` table with `CustomerID`, `CompanyName`, `City`, `Phone`, and `Country`.
The leaf's layout displays `CompanyName` in Report Detail; the query groups on `City`; a
composing parent joins on `CustomerID`.

The engine selects `CompanyName` because the data label references it, `City` because the
group references it, and `CustomerID` because the parent's join field is a required field.
`Phone` and `Country` are not active and no consumer requires them. The leaf SQL is the
generated aliases `"Customer0"."City"`, `"Customer0"."CompanyName"`, and
`"Customer0"."CustomerID"`, sorted by the full alias. The result exposes those three columns
with those keys.

The layout decides which fields are selected; the parent decides that `CustomerID` is also
required; neither decides the order. The leaf compiler does.

Add a data label for `Phone`: it joins the active set and the result, appended after
`CustomerID` in this single-table example. Remove the `CompanyName` label: `CompanyName`
drops out only if no element, link, group, or parent requires it; the parent's `CustomerID`
join is unaffected. Remove the `City` group: `City` drops out unless something else
references it. Remove `CustomerID` from the parent's join and output: the leaf may stop
selecting it, and the parent reference must go with it.

With no layout at all, the group still makes `City` active and the parent requirement still
makes `CustomerID` active; `CompanyName` disappears unless the parent requires it. With no
layout, no group, no link, and no parent requirement, the active set is empty: the
active-field compiler returns an empty SELECT and refresh fails with code 5774 ("Empty query
while using only active fields"). It does not return every schema column.

#### 2.2.3 The field-selection modes

| Mode | What is selected | Where it is used | Addressable by a consumer |
| --- | --- | --- | --- |
| Active plus required (refresh) | Elements, links, groups, and downstream required fields | `MADQueryFull` with `onlyActiveFields:YES`; refresh | Today: every selected column in the leaf result |
| All fields | Every field of every query table | Designer preview; `serve` `query` fallback; `SQLOnlyActiveFields:NO` | No; it is not the refresh result |
| Explicit ordered outputs (proposed target) | Public outputs plus private fields for layout, joins, groups, and predicates | Target compiler | Only the outputs |

Leaf predicates are a special case: SQL may filter on a column that is not selected, so a
leaf predicate does not by itself add a result column. A composing predicate is different:
the child must project the operand, so the refresh walk adds it to the required fields.

#### 2.2.4 Finding the effective schema

A leaf's effective columns depend on the document context: its layout elements, links,
groups, and the parent's required fields. The program text cannot be read as a schema.

| Surface | What it reports | Is it the effective schema? |
| --- | --- | --- |
| `describe --query N` | A leaf's declared fields (every field of every query table); a composing node's outputs | No for a leaf; it is the candidate set, not the selected set |
| `layout-model --query N` | Sections, elements, field bindings | No; it shows which fields the layout selects, not the result columns |
| `node-result --query N` | The retained result's actual `columns` and `rows` | Yes, after a refresh; authoritative for a leaf and a node |
| `export --query N --format json` | The node's actual columns and rows | Yes; `json-report` is root-only in the current contract |
| one-shot `mad query --query N` | Active-field SQL for a leaf | The SQL, not a schema; it can be empty and fail |
| `serve` `query` | All-fields SQL first, active SQL fallback | No; the fallback is a preview, not the refresh query |

The generated SQL uses the query alias (`Customer0`); `describe` reports the stored alias
(`Customer`). A caller comparing keys across surfaces must account for that. The read that
returns the actual column keys and order is `node-result`, or a node `export`.

#### 2.2.5 The public-schema target

Today a leaf has no public/private distinction. Its materialized table contains the active and
required fields, and a parent can reference any of them by making the field required. Adding a
layout field can add a column a consumer could read; removing it can remove the column. The
schema is a function of the document, not the query.

The target profile gives a query a stable public schema: its ordered output list. The result
table may still carry private fields for layout, joins, groups, and predicates, but consumers
resolve only outputs. Three designs are viable:

| Design | Public schema | Join keys | Cost |
| --- | --- | --- | --- |
| A. Outputs only | `outputKey` fields in `outputIndex` order | A parent join key must be an output | Compiler, resolver, and `describe`/`node-result` changes; no hidden flag |
| B. Outputs plus hidden keys | Outputs plus declared private keys | A private key can be referenced by a parent but not exposed outward | Needs a hidden/projection flag and resolver rules; likely a store revision |
| C. Current all-required-visible | The whole active-plus-required result | Any schema field | No change; no stable schema |

Either design requires unique output keys and a total, duplicate-free `outputIndex` order.
The current `orderedOutputFieldsWithError:` checks only that a non-empty key exists; a target
compiler must also reject duplicate keys and duplicated or gapped indices.

Recommendation: A for the target, with B only if a real report needs to hide a join key. C is
the initial profile. Existing documents keep C unless the author opts in to A or B. An author
opts in by declaring the query's ordered outputs (a future GUI or `serve` output editor, and
the target MADQL output list) and setting its projection mode; no existing document changes by
itself.

Trace one output through a nested composition. Leaf L publishes `customer_id`,
`company_name`, and `city`; parent P joins `L.customer_id` and publishes `customer_name` and
`customer.city`; root R consumes P and publishes `customer_name`. L's private `Phone` and any
layout-only field never reach P. If L removes `company_name`, P's output is `E_BINDING`; if L
renames it, P must update; if L adds or removes `Phone` in its layout, no public schema
changes.

### 2.3 Table aliases are computed, not declared

`RptqQueryTable`'s stored alias is the schema table's name for the first copy and the name
plus a drop index for later copies (`Invoice`, `Invoice0`, …). The generated SQL uses a
separate `queryAlias` that always carries the index (`Invoice0`, `Invoice1`, …); MADQL uses
the stored alias, and the compiler maps it to the SQL alias. The SQL-entry parser accepts
both forms and rejects `Invoice AS i`
([`docs/developers/sql-entry.md`](sql-entry.html) §5). MADQL follows the same
rule: an input's alias is the document's computed alias. A program may write the alias, but
it cannot rename a table. A free alias is `E_UNREPRESENTABLE`.

A composing input has no schema-table alias to compute; it is identified by its
`upstreamQuery`. Its program symbol is the child query's symbol, and a field reference is
`<childSymbol>.<outputColumn>`.

### 2.4 Joins and predicates

A link is exactly one field pair, and the generator appends `ON left = right` for every link
type ([`MADQueryFull.m:366-380`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)). The store can hold
`INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER`, and `FULL OUTER`; the SQL
entry parser rejects `NATURAL` and `CROSS` because their SQL forms do not take that
condition.
Core 1 supports `INNER`, `LEFT`, `RIGHT`, and `FULL`, each with one `ON`. The other three
are outside the profile: a program may not write them, and a document containing one is not
representable (`E_UNREPRESENTABLE`).

A predicate has one operator from `=`, `<>`, `>`, `>=`, `<`, `<=` and a left side that is a
field. The right side is a field or a stored value string. All predicates are AND-ed. There
is no `OR`, `IN`, `LIKE`, `BETWEEN`, function, subquery, or `NOT`. A value is a string in
the store; the driver quotes it at generation. Core 1 accepts a quoted string or a number
as sugar and canonicalizes both to a single-quoted string, because that is what the store
holds.

### 2.5 Groups are presentation as well as definition

A `RptqQueryGroup` is both a query-level sort key and the owner of the report's group
header/footer sections. The SQL generator never emits `GROUP BY`; grouping and aggregation
are computed over the materialized SQLite table. Core 1 does not express groups in the
program. `emit` omits them, `apply` preserves them, and an edit that would remove a group's
field or table is `E_BINDING`. A later profile may add `GROUP BY`/`ORDER BY` with the
section-creation semantics the SQL-entry compiler already has; that is decision 3 in §8.

### 2.6 Composition and per-node reports

Every node in a composition is a complete report with its own query and layout; the root is
the document's default node, not the only report
([Composition Reports](../composition.html)). A non-root node that is not an
upstream input of the root is still a legal, viewable report. A program MUST preserve such
a node; it MUST NOT reject it for being outside the root's transitive closure. This corrects
the original draft's §4.4.

A node may be consumed by more than one query. A node may feed another composing node to
any finite depth. The graph must be acyclic.

---

## 3. The existing-document program (proposed)

**Not implemented in Stage 1.** Everything in this section describes the proposed editing
profile. The implemented standalone example is §0.1; `emit`, `apply` and `save` are future
commands, so no shipped binary reads this form.

### 3.1 Example

The example uses canonical symbols (`s<sourceID>`, `q<queryID>`) so it is also a valid
`emit` output. Source 7 is SQL Server with table `Invoice`; source 9 is PostgreSQL with
table `Payment`. The ids are illustrative.

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;
QUERY q21 ID 21 ON s7 AS SELECT * FROM Invoice;
QUERY q22 ID 22 ON s9 AS SELECT * FROM Payment;
QUERY q23 ID 23 AS SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid FROM q21 LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;
ROOT q23;
```

For readability this is the same program with line breaks; `emit` writes the one-line
canonical form of §6.1:

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;

QUERY q21 ID 21 ON s7 AS
  SELECT * FROM Invoice;

QUERY q22 ID 22 ON s9 AS
  SELECT * FROM Payment;

QUERY q23 ID 23 AS
  SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid
  FROM q21
  LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;

ROOT q23;
```

`q21` and `q22` are leaves. `q23` is composing: its inputs are the two query symbols, its
outputs are the two named columns. `q21.InvoiceId` names the leaf's output column by the
schema field's name (the leaf's generated alias is internal); `q22.Amount` likewise. If
`q22` were composing, its outputs would be its `outputKey`s.

The data: Invoice ids 1, 2, 3; Payment rows `(1, 10)`, `(1, 15)`, `(3, 0)`. The result is
the bag `(1, 10)`, `(1, 15)`, `(2, NULL)`, `(3, 0)`: both payments survive, the unpaid
invoice survives, and the `paid` column is nullable on the right side of the left join.
This is the query result before report grouping, sorting, or pagination.

The leaves' own runtime columns are not specified by this program: `SELECT *` is the
layout-driven form of §2.2.1, not SQL's all-columns, and the runtime columns are the fields
the report selects (§2.2). The composing program references two of them, which makes them
required in each leaf's generated `SELECT`; the leaves may still project more fields for
their own layouts.

### 3.2 Core 1 scope

In scope:

- sources, query ids and symbols, the root, sources versus composing queries;
- physical tables and computed aliases in a leaf;
- upstream query inputs in a composing query;
- `INNER`, `LEFT`, `RIGHT`, and `FULL` joins with one equality;
- AND-ed predicates over fields and string/number values;
- composing output columns with names and order;
- canonical emit and staged apply against an existing document;
- preservation of layout, groups, sources, endpoints, credentials, and metadata.

Out of scope in core 1, and the reason:

| Construct | Status | Why |
| --- | --- | --- |
| Creating or deleting a query | `E_REFERENCE` | Query membership is the base's; allocation is a later profile |
| A leaf projection or alias in core 1 | `E_UNREPRESENTABLE` | The leaf compiler has no stored projection to honor |
| Layout-independent leaf projection | Out of the editing profile | **Implemented** in the standalone profile; the editing profile's storage is open |
| A free table alias (`Invoice AS i`) | `E_UNREPRESENTABLE` | Aliases are computed |
| `GROUP BY`, `ORDER BY`, aggregation | `E_SYNTAX` for an editing program | **Implemented** in the standalone profile; the editing profile preserves groups |
| `NATURAL`, `CROSS`, `EQUI` joins | `E_UNREPRESENTABLE` in a document; `E_SYNTAX` in a program | The generator's one-pair shape does not fit |
| `OR`, `IN`, `LIKE`, `BETWEEN`, functions, subqueries, `NOT` | `E_SYNTAX` | Not representable in the predicate model |
| `DISTINCT`, `LIMIT` | `E_SYNTAX` | Not stored; the app owns its result limit |
| Endpoints, credentials, connection strings | n/a | CLI and document state |
| Layout, sections, elements | n/a | CLI spec §7 |

---

## 4. Concrete syntax for the editing profile (proposed)

EBNF convention: quoted terminals; comma for sequence; `|` for choice; `{}` zero or more;
`[]` optional. The start symbol consumes the entire input. Lexical tokens below are atomic.
This is the core-1 editing grammar; the implemented standalone grammar is §0.1.1.

```ebnf
program    = "MADQL", version, ";", {source}, query, {query}, "ROOT", symbol, ";" ;
source     = "SOURCE", symbol, "ID", positive, ";" ;
query      = "QUERY", symbol, "ID", positive, ["ON", symbol], "AS", select, ";" ;
select     = "SELECT", projection, "FROM", input, {join}, [where] ;
projection = "*" | output, {",", output} ;
output     = field, "AS", name ;
input      = (tableName | symbol), ["AS", name] ;
join       = joinType, "JOIN", input, "ON", field, "=", field ;
joinType   = "INNER" | "LEFT" ["OUTER"] | "RIGHT" ["OUTER"] | "FULL" ["OUTER"] ;
where      = "WHERE", predicate, {"AND", predicate} ;
predicate  = field, operator, (field | literal) ;
field      = name, ".", name ;
operator   = "=" | "<>" | ">" | ">=" | "<" | "<=" ;
literal    = string | number ;
name       = bare | quoted ;
tableName  = name ;
symbol     = name ;
version    = "1" ;
positive   = decimal, 1..9223372036854775807, no leading zero ;
```

Lexical rules:

- UTF-8, no BOM. Between tokens: space, tab, CR, LF, and a line comment from `--` through
  end of line or file.
- Scan maximal tokens. Adjacent word or number tokens require a separator.
- `bare` matches `[A-Za-z_][A-Za-z_0-9]*`. Keywords are ASCII, case-insensitive, and
  reserved: `MADQL`, `SOURCE`, `QUERY`, `ID`, `ON`, `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`,
  `RIGHT`, `FULL`, `JOIN`, `WHERE`, `AND`, `ROOT`.
- `quoted` is a double-quoted name; a doubled quote encodes one quote. The decoded name must
  be non-empty and must not contain NUL, CR, or LF. Bare and quoted names denote the exact
  decoded sequence of Unicode scalar values; comparison is case-sensitive, with no
  normalization.
- `string` is single-quoted; a doubled single quote encodes one quote. The decoded value may
  contain any scalar except NUL. `number` is an optional `-` and ASCII digits, with no
  exponent and no leading zero unless the value is exactly `0`.
- A version other than `1` is `E_VERSION`.
- End of input inside a quoted name or string is `E_SYNTAX`.
- A name that is a bare keyword must be quoted.

The grammar deliberately has one `projection` production for both query kinds, but the
semantics differ (§5.3): `*` is legal only in a leaf; an output list is legal only in a
composing query. Writing the wrong one is `E_UNREPRESENTABLE`, not a parse error, because
the text is well-formed and the document model is what refuses it.

An `input` is a physical table name when the query declares `ON <source>`; it is a query
symbol when the query does not. The two namespaces do not overlap within one query.

An optional `AS <name>` on an input MUST equal the input's computed alias (§2.3). `emit`
omits it when it would repeat the table name. A different alias is `E_UNREPRESENTABLE`.

---

## 5. Static semantics of the editing profile (proposed)

The membership rule, store identifiers, layout-derived fields, and binding rules in this
section belong to the proposed editing profile. The implemented standalone semantics share
the relational intent but not these document-identity rules.

### 5.1 Namespaces and identity

1. A source symbol and a query symbol are program-local. Each declares exactly once. Source
   symbols and query symbols are separate namespaces; a source and a query may share a
   name. The canonical symbols are `s<decimal source id>` and `q<decimal query id>`.
2. A source `ID` is an existing `RptqDatabase.identifier` in the base. A query `ID` is an
   existing `RptqQuery.identifier`. A declaration whose id does not exist, or whose id
   belongs to the wrong kind, is `E_REFERENCE`.
3. A program MUST declare every query in the base exactly once, with the same id and the
   same root. Missing, extra, duplicated, or renumbered queries are `E_REFERENCE`. This is
   the membership rule. It is what lets a targeted edit preserve unrelated nodes.
4. A source may be declared and used by several leaves. A source in the base that no leaf
   uses is not declared and is preserved.
5. A symbol is not a document name. Declaring `QUERY q21` does not read or write
   `RptqQuery.name`; it is not a rename. A query's display name is document metadata.

### 5.2 Inputs and aliases

1. In a leaf, every input is a physical table of the query's declared source, resolved
   against that source's captured schema. The table name MUST match the captured spelling;
   a quoted name is compared exactly. There is no catalog or schema qualification in core
   1: a name with a dot is one table name, quoted.
2. In a composing query, every input is a query symbol, and that query MUST exist, MUST not
   be the query itself, and MUST not create a cycle. A leaf input and a query input cannot
   share one `FROM`.
3. An input alias MUST be the computed alias: the table name for the first copy, the name
   plus a decimal drop index for later copies, or the child query symbol for a composing
   input. An alias that renames is `E_UNREPRESENTABLE`.
4. A relation alias is unique within a `FROM`. Two copies of one table use two different
   computed aliases.
5. Every field reference is qualified by an input alias. A reference to an alias not in the
   `FROM` is `E_REFERENCE`; a field not on that input's schema is `E_FIELD`.

### 5.3 Projection

1. A leaf's projection MUST be `*`. It declares that the leaf has no stored projection; the
   runtime columns follow §2.2. Any explicit output list in a leaf is
   `E_UNREPRESENTABLE`.
2. A composing query's projection MUST be a non-empty output list. Each output is
   `<input>.<field> AS <key>`:
   - `<input>` is an input alias in the `FROM`;
   - `<field>` is a field of that input's output schema — a leaf child's schema field name,
     or a composing child's `outputKey`;
   - `<key>` is non-empty and unique across the list; a duplicate is `E_DUPLICATE`.
3. Output order is the written order, and it becomes the `outputKey`/`outputIndex` pair on
   the corresponding `RptqQueryField` rows. A field used only in a join or predicate is not
   an output; it stays in the query as a non-output field.
4. A composing query MUST have at least one output. A zero-output composing query has no
   representable result columns in core 1; it is `E_UNREPRESENTABLE`, not an empty list.

### 5.4 Joins

1. A join has exactly one equality, `left = right`. Each side is a field. Exactly one side
   belongs to the newly introduced input; the other belongs to the accumulated left side.
   The join is evaluated left to right.
2. The join type is one of `INNER`, `LEFT`, `RIGHT`, `FULL`. `OUTER` is accepted as an
   optional word after `LEFT`, `RIGHT`, or `FULL`; `emit` omits it. A type outside this set
   is `E_SYNTAX` in a program and `E_UNREPRESENTABLE` in a document.
3. The join graph MUST be acyclic. A back edge is `E_CYCLE`, and the diagnostic identifies
   a member of the cycle.
4. Every input is connected by the `FROM`/join chain by construction; the grammar has no
   comma join, and a cross join is not in core 1.

### 5.5 Predicates

1. Every predicate is `field operator (field | literal)`. A field operand resolves like a
   projection field. A literal is a string or number; its stored form is the decoded string.
2. A predicate on a field of an input that is not in the `FROM` is `E_REFERENCE`. A
   comparison whose operands cannot be compared faithfully is `E_TYPE`; core 1 does not
   define cross-driver coercions beyond the leaf driver's own comparison and the composing
   query's SQLite materialization rules.
3. Predicates are AND-ed in written order. Duplicate predicates are not an error; they are
   redundant, not wrong.
4. A literal `NULL` is not in core 1. A comparison to SQL NULL has no representable
   predicate; use a field comparison or leave the filter out.

### 5.6 Root and reachability

1. Exactly one `ROOT <query symbol>;` is required. The symbol MUST name a declared query.
2. In a composition, the root id MUST equal the base's stored root id; a different root is
   `E_ROOT`. In an ordinary report there is no stored `RptqDocument.rootQuery`: its single
   default query is the report's root for the program. `emit` names that query, and `apply`
   preserves the rootless store state; creating a root row on an ordinary report is
   `E_ROOT`, not a compatibility fix.
3. A query that is not upstream of the root is still legal: a composition may contain a
   leaf report that the root does not consume, and that report is independently viewable
   (§2.6). The program declares it like any other query.
4. The graph MUST be acyclic. A query may feed several consumers. A consumer may consume
   several inputs.

### 5.7 Offline and bound checks

1. Grammar, symbol namespaces, duplicate declarations, output-name uniqueness, alias syntax,
   and the dependency graph are checkable without a document (`check PROGRAM`).
2. Computed-alias matching, source-schema resolution, source/query id existence, membership,
   root identity, leaf representability, output field existence, and layout/group/parent
   binding preservation require the base (`check --against BASE` and `apply`).
3. Neither mode connects to a source. Physical-field checks use the captured schema, not the
   live server. A `check PROGRAM` without a base reports `documentChecks: "pending"`.
4. `apply` performs the same checks as bound `check`; there is no separate "force" mode in
   core 1.

---

## 6. Serialization, apply, and preservation (editing profile, proposed)

`emit` and `apply` are the proposed editing profile's operations, and no Stage 1 command
implements them. The standalone run does not use them: its program is the source text, and
running it produces a result rather than editing a report. The preservation rules below are
what a future editing implementation must keep.

### 6.1 Canonical text

`emit BASE` writes one UTF-8 program, `MADQL 1;` first, a final LF, and no BOM. It writes:

1. source declarations in ascending source id;
2. query definitions in ascending query id;
3. `ROOT q<id>;`.

Formatting rules:

- Uppercase keywords; one ASCII space between tokens; a comma followed by one space; no
  padding around `.`; no tabs; one declaration per line.
- Canonical symbols are `s<sourceID>` and `q<queryID>`, always bare.
- A table, field, or output name is bare when it matches `[A-Za-z_][A-Za-z_0-9]*` and is not
  a keyword; otherwise it is double-quoted with doubled quotes.
- A predicate value is always a single-quoted string, even when it looks numeric. This is
  the storable form; a program may write a number, and `apply` stores its decimal text.
- A leaf is `SELECT * FROM <table> [AS <computed alias>] ...`; the `AS` is omitted when the
  alias equals the table name.
- A composing input is `FROM q<childID>`; a field is `q<childID>.<name>`.
- A join is `LEFT JOIN <input> ON <left> = <right>`. `INNER` is written for an inner join;
  `OUTER` is omitted.
- A `WHERE` clause is `WHERE <predicate> AND <predicate> ...` in stored order.
- Comments are ignored on input and never emitted.
- `emit` fails with `E_UNREPRESENTABLE` and writes no partial text if any query cannot be
  represented.

Emission followed by `apply` MUST reproduce the query ids, table aliases and drop indices,
link types and field pairs, predicates and their stored values, output keys and order, the
root id, and every query not upstream of the root. Re-emitting a successfully applied
program MUST be byte-identical.

### 6.2 Apply is a staged document edit

`apply PROGRAM --against BASE --out NEW`:

1. Parses and checks the program, then checks it against `BASE` (§5.7).
2. Copies `BASE` to a staging directory on the destination filesystem.
3. Applies the graph edit to the staged store, using the same factories the query designer
   and `serve` use (`newQueryTableForSchemaTable:`, `newQueryLinksWithLeftField:`,
   `newQueryPredicateFactory…`, the group and output helpers). It does not use the
   SQL-entry compiler's delete-and-recreate replacement.
4. Saves, reopens the staged document, and verifies the ids, edges, outputs, and surviving
   bindings.
5. Publishes `NEW` with a no-replace atomic rename; on any failure, `NEW` is untouched.

The command contract, staging, and exit codes are in [`cli-spec.md`](cli-spec.html)
§5.4. `apply` does not refresh. A new path has no cache and no credential binding.

### 6.3 Preservation

Apply MUST preserve, byte-for-byte where the format allows:

- every query's layout sections, rows, elements, typography, geometry, and field bindings;
- every `RptqQueryGroup` and its group header/footer sections;
- every source's `RptqDatabase` and `RptqDatabaseCredentals` rows, endpoints, driver id,
  and username hint;
- the document row, paper size, metadata plist, thumbnail, and required-capabilities record;
- every query's `sqlSourceText` when the program does not change that query's graph;
- every query not upstream of the root.

Field identity is `(query, query table, schema field)`. An edit that keeps a table and field
keeps the `RptqQueryField` row, so a layout element's `referencesQueryField` stays valid. A
composing output that keeps its key and field keeps its output row; a renamed output changes
the key on the same field row, and a parent that resolves the shared schema field follows the
new key. Removing the output itself is different: a consumer that needed that column no
longer has it.

Apply MUST refuse the whole edit, with `E_BINDING`, when it would orphan any retained
reference:

- a layout element's `referencesQueryField` whose table or field would be removed;
- a group's field or its sections;
- a composing parent's reference to a child field that would no longer be an output;
- an output that a layout element on the same node displays, if the output is removed.

Nothing is partially written: the base and the destination are unchanged.

`sqlSourceText` is provenance, not semantics. A SQL-entry query emits from its compiled
graph; the entered text is not part of the program. Core 1 SHOULD clear `sqlSourceText` on a
query whose graph the program changes, and MUST preserve it on a query the program does not
change; the apply result MUST report which happened. Decision 5 in §8 records the
alternative (leave the stale text and mark it stale) and the recommendation.

### 6.4 What is unrepresentable

A document state that core 1 cannot reproduce is `E_UNREPRESENTABLE` on `emit`. It MUST not
be silently dropped or approximated:

- a query with both a source database and an upstream input, or with neither;
- a query whose join type is `EQUI`, `NATURAL`, or `CROSS`;
- a query with a field reference that does not resolve to exactly one schema field;
- a composing query with a duplicate or empty `outputKey`, or a non-contiguous output
  order that cannot be reconstructed;
- a query whose `override` or `overrideText` is read by a future compiler (today it is not;
  today it is preserved as metadata);
- a document whose store revision is newer than the engine can read, which fails earlier as
  a container/document error.

Native SQL-entry text and report-dependent projection are **not** unrepresentable. They are
provenance and layout, respectively; the compiled graph is what MADQL reads, and the layout
is preserved. This corrects the original draft's L08 and its "native SQL entry" rule.

### 6.5 Worked edits against a composed document

Take the §3.1 example: leaves `q21` and `q22`, composing root `q23`, and a layout on each
node. `emit` writes the graph, not the layout.

**Apply the emitted text unchanged.** It is a no-op: the same query ids, tables, links,
predicates, output keys and order, and root; layouts, groups, sources, endpoints, credentials,
paper, and metadata are untouched; `sqlSourceText` is preserved because no graph changed. No
refresh runs, so no cache is published.

**Edit one predicate.** Change `q21`'s `WHERE Customer.City = 'London'` to `'Paris'`. The
query is identified by id 21; the predicate operand by its input alias and field. Predicates
and links are replaced wholesale for the edited query; tables, fields, output keys and order,
layout bindings, groups, and sources survive. `sqlSourceText` for `q21` is cleared because
its graph changed, and the apply result reports it. The cache remains the previous generation
until a refresh; a document written to a new path has no cache.

**Remove or rename an output used downstream.** Removing a child output that a composing
parent consumes — for example, the customer key `q23` joins on — while the parent references
it is `E_BINDING`; nothing is written. Renaming it keeps the field row and every layout
binding, but changes the public key; a parent that still references the old key is
`E_BINDING` unless the same program updates the parent. Removing an output nobody uses is
allowed; the field may remain private, the public schema shrinks, and an external consumer
that read the old column breaks in a way MAD cannot see. That is why removal is explicit and
the apply result names the public-schema change.

**Ambiguity rules.** A query is identified by `RptqQuery.identifier`, never by display name.
A field is identified by its query table (alias and drop index) and schema field; a name that
resolves to two copies is `E_REFERENCE`, and a duplicate output key is `E_DUPLICATE`.
Predicates and links are replaced wholesale per edited query, so duplicate `(left, operator,
value)` triples cannot be mistaken for one another; neither is referenced by a layout. A
changed output key on the same field is a rename; a changed field with the same key is a
replacement; if a downstream reference cannot be classified, the edit is `E_BINDING`.

Removing a table also removes its links and predicates; if any retained layout, group, parent
output, or parent link references one of its fields, the edit is `E_BINDING`. A join is not a
named reference of its own, so a consistent program may replace it; it is never preserved by
name alone.

**What the language cannot express and must preserve.** Layout geometry, content, typography,
section rows, group sections, connection fields, credentials, paper, and document metadata
are not in the program. Apply preserves them. Changing a source endpoint or a credential is a
CLI/runtime operation, not a MADQL edit; changing a source id in the program is an
`E_REFERENCE`.

**Editing is not reconstructing.** Core 1 edits an existing `.mad`. The program relies on the
base's query ids, captured schemas, sources, layouts, groups, and metadata. Reconstructing a
document from MADQL text alone would also need document creation, source definitions and
credentials, schema capture, query/layout/group/section creation, id allocation, and layout
interchange. MADQL does not supply those; the CLI create, credential, and layout surfaces do.
That gap is the answer to "what more would MAD need before authoring from an empty
directory."

---

## 7. Acceptance corpus

The L and C cases are proposed existing-document editing-profile tests. `L01`–`L12` revise
the original corpus; `L13`–`L23` add the cases the review found missing. The T cases are
standalone requirements: T01 is implemented by the Stage 1 process tests, and the editing
cases are not implemented by any shipped command.

**Basis.** The L rows are proposed acceptance tests; L12, L16–L18, and L21–L22 also assert
behavior the current engine already has (and, for most, tests pin it). The C rows say
explicitly whether the expected behavior is current or proposed. Existing evidence:

| Existing test | What it pins |
| --- | --- |
| `MADQuerySelectExpressionTests.m` | Elements, aggregates, barcodes, links, and groups make fields active; an unreferenced field is not |
| `MADQueryFullTests.m` | Active versus all-fields SQL; generated alias order; the empty-active-query contract (code 5774) |
| `RptqStoreContextTests.m` | `outputKey`/`outputIndex` and rebinding through a nested composition |
| `MADReportExporterTests.m` | Node projections, narrow projections, and the published columns |

| ID | Mutation or fixture | Observable result |
| --- | --- | --- |
| L01 | The §3.1 example over the §3.1 rows | Ordered schema `invoice_id, paid` and the four-row bag `(1,10) (1,15) (2,NULL) (3,0)` |
| L02 | Declare `q23` before `q21`/`q22` | Same graph and result; forward references are legal |
| L03 | A program that adds a fourth query consuming `q23` and `q22`, and sets it as root | `E_REFERENCE` under core 1 (membership is the base's); the same case is the first test of the creation profile in §8 |
| L04 | Change a composing `FROM` to an undeclared query symbol | `E_REFERENCE` on that input |
| L05 | Introduce a back edge | `E_CYCLE`; the diagnostic identifies a cycle member |
| L06 | Duplicate an output key, a query id, or a query symbol | `E_DUPLICATE` on the second definition |
| L07 | Misspell a projected source field | `E_FIELD` with the query and field location |
| L08 | Emit a document whose query was built through SQL entry | Emits from the compiled graph; the `sqlSourceText` policy of §6.3 is asserted; no `E_UNREPRESENTABLE` merely for provenance |
| L09 | Emit/apply/emit a representable graph with a layout on each node | Identical canonical bytes; every layout, field binding, and group unchanged |
| L10 | Remove an output that a parent or a layout on the same node still uses | `E_BINDING`; base and destination unchanged |
| L11 | Source fields named `Order`, `a.b`, and `a"b` | Quoted names survive the round trip |
| L12 | A single SQLite source, one leaf, no joins, no stored root row | `emit` names the default query as `ROOT`; apply preserves the ordinary (rootless) report and its layout |
| L13 | `SELECT i.Id AS x` on a leaf | `E_UNREPRESENTABLE`; a leaf has no projection |
| L14 | `FROM Invoice AS i` (a free alias) | `E_UNREPRESENTABLE`; aliases are computed |
| L15 | A predicate `WHERE Invoice.City = 'London'` and a value containing a quote | Round trip preserves the operator and the decoded value byte-for-byte |
| L16 | A document with a `CROSS`, `NATURAL`, or `EQUI` link | `emit` gives `E_UNREPRESENTABLE`; a program writing one gives `E_SYNTAX` |
| L17 | A grouped report emits without `GROUP BY`; apply leaves its group sections unchanged; remove the group field | Canonical text omits the group; the sections survive; the removal is `E_BINDING` |
| L18 | Apply a query edit and reopen | `document-info` shows the same driver, endpoint, and username hint; no credential appears anywhere in the document |
| L19 | Change the root id | `E_ROOT`; nothing is written |
| L20 | Omit a base query, add a new query, or renumber one | `E_REFERENCE`; membership is exact |
| L21 | A non-root leaf that the root does not consume | Legal; emit declares it, apply preserves it and its layout |
| L22 | A leaf with no active fields under the initial profile | `emit` writes `SELECT *`; refresh fails with "Empty query while using only active fields"; no columns are invented |
| L23 | An editing-profile leaf with explicit ordered outputs | The standalone profile accepts it; the proposed editing profile rejects it as outside that profile; the first test of the editing-profile projection decision |

The §2.2.2 leaf example, stated as cases with a current/proposed basis:

| ID | Mutation or fixture | Basis | Observable result |
| --- | --- | --- | --- |
| C01 | Layout displays `CompanyName`, groups on `City`, parent joins `CustomerID` | Current | Effective columns `Customer0.City`, `Customer0.CompanyName`, `Customer0.CustomerID`, in that order; the parent reads `CustomerID` |
| C02 | C01 plus a `Phone` data label | Current for legacy; proposed for target | Legacy adds `Customer0.Phone`; target public outputs are unchanged and `Phone` is private |
| C03 | C01 without the `CompanyName` label, with and without a parent requirement | Current | Without a parent requirement `CompanyName` is absent; with one it remains |
| C04 | C01 with no layout at all | Current | `City` (group) and `CustomerID` (parent) remain; `CompanyName` is absent |
| C05 | No layout, group, link, or parent requirement | Current | Active-field SQL is empty; refresh fails with code 5774; `describe` still lists every field and the `serve` all-fields preview is not the result |
| C06 | Explicit leaf outputs `customer_id`, `company_name`, `city`; private `Phone` | Proposed | Public columns in `outputIndex` order; `Phone` is not addressable by a parent; `describe` and `node-result` report outputs only |
| C07 | Nested: L outputs `customer_id`/`company_name`/`city`; P joins `customer_id` and outputs `customer_name`/`city`; R consumes P | Proposed | P sees only L's outputs; R sees only P's outputs; adding or removing a private layout field on L changes neither |
| C08 | Remove L's `company_name` output while P outputs it | Proposed | `E_BINDING`; nothing is written |
| C09 | Rename L's `company_name` to `name` while P still references `company_name` | Proposed | `E_BINDING`; if the same program updates P, field identity and layout survive and the public key changes |
| C10 | Edit only a predicate | Proposed | Layout, groups, sources, and outputs survive; `sqlSourceText` for that query is cleared; the cache is unchanged until refresh |
| C11 | Emit and apply unchanged | Proposed | No-op; re-emitted bytes are identical; layout, groups, sources, and metadata are unchanged |
| C12 | Duplicate table copies with the same schema field; duplicate output keys | Current for the ambiguity; proposed for the diagnostics | A requirement by schema-field id may select both copies; an unqualified program reference is `E_REFERENCE`; duplicate output keys are `E_DUPLICATE` |
| C13 | The same `SELECT *` leaf program against two different layouts | Current | The two `node-result` schemas differ; the caller must read `node-result` or a node export, not the program text or `describe` |

The target's illustrative cases:

| ID | Case | Basis | Observable result |
| --- | --- | --- | --- |
| T01 | The §0.1 two-system program with both names bound | **Implemented** (Stage 1) | The ordered columns and three rows in §0.1; no `.mad`, report graph, or layout exists |
| T02 | Omit the `ledger` binding | **Implemented** (Stage 1) | `E_SOURCE` before connecting; the diagnostic names `ledger`; no partial result |
| T03 | Omit or reject the `billing` credential | **Implemented** (Stage 1) | `E_CREDENTIAL`/`E_SOURCE` before connecting; no secret appears in output |
| T04 | Run the same program with an optional document whose sources match | **Implemented** (`--against`) | Names resolve to the document's sources; the program text is unchanged |
| T05 | Save the program into a `.mad` | Future | A document carries the definition; a layout is optional; running it does not require `emit`/`apply` |

The editing corpus runs on the same engine revision on Linux, Windows, native macOS, and the
iOS action when that exists. A build that only parses is not conformant: it must apply, save,
reopen, and preserve the layout (§6.3). A target standalone run must produce the §0.1 result
from the same engine revision without a document. The platform matrix and the installed-binary
checks are in [`cli-spec.md`](cli-spec.html) §8.3.

---

## 8. Decisions before calling the language 1.0

These are design decisions and open implementation choices. Stage 1 implements the standalone
relational language with layout-independent projection, source binding and a document-free
executor. The editing-profile representation, migration and saving to a `.mad` remain
decisions. The decisions an implementation depends on most directly:

| Decision | Recommended direction | Why it matters | Depends on |
| --- | --- | --- | --- |
| 1. Leaf projection | **Implemented** for standalone outputs; editing-profile representation open | The result schema must come from the program, not a layout | Target compiler, public/private resolution, migration |
| 2. Creation and ids | Editing profile: separate creation; target: program-defined queries; save deferred | Empty-directory authoring needs a query identity that is not a store id | Store insert for saving, layout-optional nodes |
| 3. Grouping | **Implemented** in standalone programs; the editing profile preserves groups | Existing groups must remain expressible; target grouping is relational | Section creation/removal; target grammar |
| 5. SQL-entry provenance | Clear `sqlSourceText` when the graph changes | Keeps "As entered" honest | Apply differ, editor UI |
| 11. Public schema surface | Report outputs only for an explicit leaf | A caller must know what is public | `describe`, `node-result`, export |
| 12. Projection-mode opt-in | Per-query mode flag at the next store revision | Legacy documents must keep behavior; opting in must be deliberate | Store revision/migration, GUI/serve output editor, apply |
| 13. Source binding | **Implemented:** bindings file with non-secret fields plus separate credential modes | Names must bind outside the text and credentials must stay out | CLI `run`, source verification |
| 14. Document-free execution | **Implemented:** execute over the drivers, materialize nodes, return schema and rows | The target cannot depend on a `.mad` or a layout | Engine executor, result contract, T01 |
| 15. Saving to `.mad` | Save the standalone definition into a document with no layout | A `.mad` may receive the definition; layout remains optional | Store write/id allocation, layout-optional report |

1. **Leaf projection (implemented for standalone).** A standalone program, not a layout,
   determines its outputs: each query has explicit, ordered outputs. The editing profile
   keeps the layout-driven SELECT and `SELECT *` and remains proposed. Open editing choices:
   reuse `outputKey`/`outputIndex`, introduce a projection entity, or use a per-query mode;
   public/private resolution; hidden join keys; migration of legacy documents. **Recommended
   direction:** explicit ordered outputs, with unique keys and a total, duplicate-free index
   order (§2.2.5) for the editing profile too.
2. **Creation and id allocation.** The proposed editing profile forbids new queries and new
   sources. Adding a node requires a query id, a default layout, and possibly a source.
   **Recommendation:** a separate creation profile that adds queries only; sources remain a
   CLI/`serve` operation because they require a live connection and schema import.
3. **Grouping and presentation groups.** The standalone profile implements `GROUP BY` and
   `ORDER BY`. The editing profile preserves `RptqQueryGroup` rows; a later editing profile
   can map `GROUP BY`/`ORDER BY` onto them and create group sections as the SQL-entry
   compiler does. **Recommendation:** add it after the apply path can create and remove
   sections without orphaning elements.
4. **Join types.** Core 1 supports `INNER`, `LEFT`, `RIGHT`, `FULL`. `NATURAL`, `CROSS`, and
   `EQUI` exist in the store but not in the generator's one-pair shape. **Recommendation:**
   leave them out; a document containing one is `E_UNREPRESENTABLE` rather than approximated.
5. **SQL-entry provenance.** Clear `sqlSourceText` when its query's graph changes, leave it
   and mark it stale, or refuse the edit. **Recommendation:** clear on change, preserve on a
   no-op, and report it in the apply result. The alternative leaves the UI's "As entered"
   tab claiming a statement that no longer compiles to the graph.
6. **Literal typing, NULL, and collation.** The store keeps predicate values as strings and
   the driver quotes them. Core 1 has no `NULL`, no `IS NULL`, and no collation override.
   **Recommendation:** keep that boundary and pin type/coercion vectors per driver before
   claiming cross-driver data parity.
7. **Schema and catalog qualification.** The captured schema has table and field names, not
   a catalog/schema hierarchy. Core 1 treats a dotted name as one quoted name. A driver that
   needs `schema.table` or `catalog.schema.table` must either capture the qualified name as
   the table name or wait for a qualified-name profile. **Recommendation:** capture the
   qualified spelling; do not invent a second name grammar.
8. **Layout interchange.** Layout is not in MADQL. The CLI spec's §7 proposes a declarative
   layout document. **Recommendation:** keep the query and layout specs separate; a layout
   round trip must still protect the query, and vice versa.
9. **Cross-driver equality.** A composing join compares materialized SQLite values; a leaf
   comparison follows its driver. Core 1 fails `E_TYPE` when an equality cannot be
   represented faithfully. **Recommendation:** keep the failure; do not coerce silently.
10. **Language and document naming.** `MADQL 1` is the program version; the document format
    and store revision are independent. A future language version must be refused by a `1`
    parser with `E_VERSION` and advertised by `madqlVersions`
    ([`cli-spec.md`](cli-spec.html) §2). Do not reuse the engine or format version
    numbers for the language.
11. **The public schema surface.** For an explicit-projection query, `describe --query` and
    `node-result --query` should report only the outputs; private fields remain visible
    through `layout-model` and the rendered report. The alternative is to report every
    materialized column with a `public`/`private` marker. **Recommendation:** outputs only for
    the default read, with an opt-in `includePrivate` diagnostic if needed. **Why it matters:**
    the point of the target profile is a stable public schema; a caller that sees private
    columns cannot tell what is contractual. **Depends on:** `describe`, `node-result`, and
    node `export` changes; corpus C06/C07.
12. **Projection-mode opt-in in the editing profile.** How does a legacy leaf become
    explicit? (a) The presence of any
    `outputKey` on the leaf; (b) a per-query `projectionMode` flag at the next store revision;
    (c) a document-level mode. **Recommendation:** (b) a per-query flag, with legacy documents
    migrating to layout-driven and a deliberate author action to opt in. (a) is tempting but a
    stray or mixed `outputKey` makes "explicit" ambiguous, and there is no leaf-output editor
    in the GUI today. **Why it matters:** existing documents must keep their behavior; an
    author must be able to choose the stable schema without a flag day. **Depends on:** store
    revision and migration, a GUI/`serve` leaf-output editor, and the MADQL apply path.
13. **Source binding and authorization (implemented).** A program names its sources; the
    caller binds each name to a configured source and supplies credentials. Stage 1 implements
    a bindings file with non-secret endpoint fields (`--bindings`) or a document's sources
    (`--against`), plus separate credential modes: `--store user`, a service map, or one-use
    input. No secret is in the program or the bindings. **Why it matters:** the language
    cannot run without a binding and authorization story, and a document must not be required.
    **Depends on:** CLI `run`, source verification, the credential contract.
14. **Document-free execution and the result contract (implemented).** The executor runs a
    program over the drivers, materializes intermediate queries in an isolated local SQLite
    database, and returns the root as ordered columns, typed rows and a row count
    (`MADQueryResult`). Streaming remains an optimization. **Why it matters:** the language is
    a query language, not a report, and its result is the caller's contract. **Depends on:**
    the document-free executor, the query compiler, the CLI result envelope, T01/T02.
15. **Saving a standalone program to a `.mad` (future).** A `.mad` may receive the saved
    definition. Candidates: a new `mad madql save` that writes a document with the program's
    graph and source bindings and no layout; or an extension of `apply` that creates a new
    document. **Recommended direction:** `save` after the editing profile exists; the saved
    node is viewable as rows and may receive a layout later. **Why it matters:** it is the
    bridge from a standalone query to a report without making a document mandatory.
    **Depends on:** store write and id allocation, layout-optional nodes, the editing profile,
    CLI `save`.

---

## 9. Handoff summary

- **What data does this query expose?** In the implemented standalone profile, the program's
  explicit ordered outputs; the caller receives those columns, typed rows, and a row count,
  with no document or layout involved. In the proposed editing profile, the effective columns
  would be the leaf's active-plus-required result, which depends on the layout, links, groups,
  and parent requirements; `node-result` (or a node export) is the authoritative read, not
  `describe` or the program text.
- **What survives an edit and reapply?** In the standalone profile, a run leaves no document
  state to preserve; the program text is the definition, and saving it to a `.mad` is a future
  capability. In the proposed editing profile, query ids, surviving tables and fields, output keys and
  order, layouts and their field bindings, groups, sources, endpoints, credentials, paper, and
  document metadata survive. A removed or renamed output that a downstream consumer or a
  same-node layout uses is `E_BINDING`; a removed field/table that any retained reference uses
  is also `E_BINDING`. Predicates and links are replaced per edited query; `sqlSourceText` is
  cleared on a changed query and preserved on a no-op.
- **What more would MAD need before authoring from an empty directory?** The standalone
  profile implements layout-independent projection, source binding and authorization, a
  document-free executor, and the result contract. Saving the program to a `.mad` additionally
  needs store write, id allocation, and layout-optional nodes. The existing-document editing
  profile remains proposed and does not depend on those standalone pieces.

---

## 10. References

- [`docs/developers/sql-entry.md`](sql-entry.html) — the parser, resolver,
  compiler, supported subset, and atomic apply this draft reuses and extends.
- [`docs/developers/data-object.md`](data-object.html) — the definition,
  schema, and result-set contract; §3 records the active-field and single-query facts.
- [Composition Reports](../composition.html) — every node is a report; the root is the
  default node. The query-scoped layout, describe, node-result, and export contract is the
  internal record `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`docs/developers/data-sources.md`](data-sources.html) — source identity,
  endpoint normalization, and the unattended credential binding the CLI spec adopts.
- [`cli-spec.md`](cli-spec.html) — the command, process, output, credential, layout,
  and platform contracts.
- `MAD/Source/rptq/store/MADStoreSchema.m:494-586` — the query-graph entities;
  `MAD/Source/MADQueryFull.m:245-480` — the leaf and composing compilers;
  `MAD/Source/MADQueryActiveQueryFields.m:37-97` — the active-field rule;
  `MAD/Source/MADOperationRefresh.m:384-451` — the required fields a parent imposes on a leaf.
- `MAD/MADTests/MADQuerySelectExpressionTests.m` — the element/link/group active-field
  cases; `MAD/MADTests/MADQueryFullTests.m` — generated alias order and the empty-active-query
  contract; `MAD/MADTests/RptqStoreContextTests.m` — output keys and nested rebinding;
  `MAD/MADTests/MADReportExporterTests.m` — node projections and narrow projections.
