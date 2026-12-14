---
layout: default
title: "The `mad` command interface (draft)"
description: "A working draft of the proposed headless command contract: discovery, scenarios, layout, credentials, and platform feasibility."
---

# The `mad` command interface (draft)

**Status (2026-12-13).** Stage 2 ships the authoring surface this draft proposes; jobs, the shell and MCP remain Stage 3. The table below records the
milestone status; the proposal text that follows is retained as the design record. The
shipped command surface, options and output are documented in [`cli.md`](cli.html).

| Milestone | Status | What ships |
|---|---|---|
| M1a discovery and operation | **Shipped** | `version` additions, `inspect`/`describe`/`query`/`refresh`/`result` JSON, credentials, `result` and generation pins |
| M1b standalone MADQL | **Shipped** | `run`/`check`/`plan` (`madql` aliases), `sources list/show/test/schema`, `demo` |
| M1b existing-document query text | **Shipped** | `madql emit`, `madql apply`, `madql save` |
| M2 authoring by text | **Shipped** | `create`, `layout check/apply`, composition verbs |
| M3 native macOS CLI | **Shipped** | `Mac/build.sh --cli`, `--install-cli DIR`, the binary in `MAD Designer.app` |
| M3 iOS adapter | Proposed | App Intent / Shortcuts document action |
| Credentials | **Shipped** | profiles, bindings, Keychain, Credential Manager, service maps, one-use input, endpoint pinning |
| Generations | **Shipped** | `generation.json` receipt, `--generation`, `--cached`, `--max-age-seconds` |
| Refresh endpoint overrides | **Shipped** | `--source`/`--host`/`--port`/`--database` describe one disposable connection; saved credentials still fail closed on an endpoint mismatch |
| Layout, composition, jobs, shell, MCP | **Partly shipped** | `layout`, `compose`, `labels`, `sources` and `diff` ship; `job`, `shell` and `mcp` are Stage 3 |

The measurements in §1, §8 and §12 describe the pre-Stage-1 baseline (`a84df882f`); where
they say that no native macOS CLI or no standalone MADQL run exists, the status table above
and [`cli.md`](cli.html) supersede them. The proposal text is not rewritten.

Every claim below is marked **Shipped**, **Proposed**, or **Open**.

- **Shipped** means the current source or a run of the current binary does it.
- **Proposed** is a requirement this draft would impose on a named milestone (§10; usually
  the first usable release). It is written in the definite mood on purpose, but no released
  binary implements it.
- **Open** is a product or design decision the maintainer must make; this draft names the
  alternatives and recommends one.

The interface is measured against the jobs a headless caller must finish: a script or a
build job that opens, edits, runs, and inspects a report without the app. That premise does
not change the shipped commands; it sets the jobs the interface is measured against.

---

## 1. What exists today

### 1.1 The one-shot binary

`mad <command> [options] <document.mad>` dispatches eight commands
([`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m),
[`CLI/Source/MADCLI.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). The command is the first positional
argument; the second is the document. Options are accepted before or after the command, a
`--name=value` spelling is accepted, and every unknown `--` option is a usage error
(`MADCLI.m:118-252`).

| Command | **Shipped** behaviour | Machine output |
| --- | --- | --- |
| `inspect` | Reads the container only: format, members, generator, store, WAL, thumbnail, section/element counts, cache footprint. | Text only. |
| `schema` | Prints the captured schema of every `RptqDatabase` in the document, offline. A composition prints each source's schema in turn. | Text only. |
| `query` | Prints the SQL the document's `mainQuery` generates. On a composition this resolves the default source query, not the composed root (§1.4). | Text only. |
| `refresh` | Opens, connects, runs the (composed or ordinary) refresh, stages a result and publishes it. | A summary on stderr; exit 4 on any refresh failure. |
| `export` | Refreshes the document, then writes the selected format through `MADReportExporterRegistry`. | Bytes to stdout or `--out`; exit 4 if the refresh fails, 5 if the export fails. |
| `write` | Re-opens the document headlessly and writes it as a `.mad` copy. It does not edit. | A summary on stderr; exit 5 on failure. |
| `serve` | The newline-delimited JSON process described in §1.3. It is the only shipped authoring surface. | One JSON response per request on stdout. |
| `version` | Prints the engine identity; `--json` prints `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty`, and `capabilities`. | JSON with `--json`. |

**Data order versus rendered order.** A data result — `node-result`, CSV, JSON, and the
`mad result` read — is in the query's compiled column-alias order
(`MADQuerySelectExpressionActiveFields.m`), because that same order is the generated SQL
and the row-cache schema. A rendered report follows the layout's element order instead. The
two are independent and need not agree: the Sales fixture's data rows are
`amount, id, label` while its rendered table is `id, label, amount`. This is the shipped
contract, recorded in `CLI/Tests/run-sales-first-report-tests.sh`; a future MADQL projection
with explicit ordered outputs is the place to make a saved leaf's public order follow its
written projection, not an export-only reordering.

The existing exit codes are [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h): 0 success,
1 usage, 2 unreadable document, 3 database unreachable (serve's connection methods only),
4 one-shot refresh/query failure, 5 export or write failure. The one-shot `refresh` reports
*every* refresh failure as 4, including a missing credential and an unreachable server
([`MADCLIRefresh.m:55-58`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIRefresh.m)); code 3 is not used by the
one-shot path.

`mad export` always refreshes first, so there is no shipped way to render the previous
published cache without contacting the source
([`MADCLIExport.m:24-66`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIExport.m)). That matters in §4.4.

### 1.2 The cache is external, staged, and published

A refresh does not overwrite the live table in place. `beginRefreshResultWithError:` opens a
new staging generation and `publishPendingResultWithError:` makes it the published result
only at its commit point
([`MADHeadlessDocument.m:565-625`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADHeadlessDocument.m)). A failed
refresh leaves the previous published result usable; a successful refresh with zero rows
publishes the staged result (which may be empty) and replaces the previous one. The cache
directory is keyed by the
document's canonical path ([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)),
so a document written to a new path starts with no cache.

### 1.3 `mad serve` is the shipped authoring interface

`mad serve` reads one JSON request per line and writes one response per line. It is the
contract the Windows WPF shell uses; [`docs/developers/build/windows.md`](build/windows.html)
§6d records the wire shape and the method table, and
[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) exercises it end to end. The
methods fall into five groups:

| Group | **Shipped** methods |
| --- | --- |
| Session | `open`, `create`, `create-empty`, `shutdown`, `engine-info`, `document-info` |
| Connection | `test-connection`, `connection`, `apply-connection` (optional `query`) |
| Query definition | `query`, `query-model`, `add-table`, `remove-table`, `add-link`, `set-link-type`, `swap-link`, `delete-link`, `add-predicate`, `remove-predicate`, `add-group`, `remove-group`, `validate-sql`, `apply-sql` |
| Layout | `layout-model`, `add-element`, `remove-elements`, `duplicate-elements`, `move-elements`, `set-element-geometry`, `set-element-content`, `set-element-typography`, `set-element-box-model`, `set-section`, `set-paper-size`, `barcode-types` |
| Composition | `add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs` |
| Data and output | `refresh` (optional `rows`, `credentials`, `sourceCredentials`), `node-result` (optional `query`, `summary`), `export` (optional `path`, `query`, `generation`), `write` |

`export` treats a supplied `generation` as a reviewed identity, not a hint: it must be a
non-empty string naming the requested node's generation, and an unavailable or wrong-node
token fails without data or a destination change. An omitted key keeps ordinary export
semantics. File exports are staged beside the destination and moved into place only on
success.


The method constants are at [`MADCLIServe.m:119-164`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) and
the dispatcher at `MADCLIServe.m:3084-3180`. The operations behind them are the same
factories and `MADSQLQueryDocument` helpers the Mac and Windows designers call; `add-table`
mirrors `-addSchemaTableToQuery:`, `apply-sql` runs `MADSQLParser` →
`MADSQLStatementResolver` → `MADSQLQueryCompiler`, and `layout-model` reads the query-scoped
layout the Designer edits. This is the fact the original draft understated: **an agent can
already do substantive authoring through the shipped `mad` binary, by speaking `serve`'s
JSON.** The one-shot verbs are a read/run/copy convenience on top.

`mad serve` is stateful: `create` and `create-empty` write the initial document, and after
that every mutation edits the open document; nothing reaches disk again until `write`. A
caller that edits in one process and then runs a one-shot verb in another must `write`
first.

**Where each interface becomes sufficient.** `mad serve` is sufficient for every authoring
step today; the one-shot verbs are not. M1a makes discovery, refresh/result, credentials, and
layout inspection sufficient from the shell without adding authoring. M1b adds the MADQL
query edit. M2 adds one-shot creation, layout application, and composition conveniences.
§4.1 walks the same Chinook example at each point; the milestone table is in §10.

### 1.4 Discovery and output gaps in the shipped surface

These are the concrete limits a headless caller hits today:

- `version --json` has no command-contract or language version. A caller cannot ask
  "does this build understand MADQL?" without probing and failing.
- Only `version` honours `--json`. `inspect`, `schema`, `query`, and `refresh` accept the
  flag — the parser takes any `--` option anywhere — but ignore it. Their output is prose.
- `inspect` reports container counts, not the query graph, source list, outputs, or layout.
- `schema` prints source schemas but not which query uses which source.
- `query` on a composition prints the first source query's SQL (verified on
  `Samples/Reports/Chinook-Composition.mad`); `serve`'s `query` answers `""` for a composed
  root. Neither reports the root's definition.
- `refresh` has no machine-readable row count, elapsed time, or failing-source object; the
  text message names the source when the engine does.
- `export` cannot select a node; `serve`'s `export` can.
- `write` copies a document; it cannot save edits made by another process.

The public CLI guide, [`docs/developers/cli.md`](cli.html) §1, used to say the CLI "does not
design documents." That is false for `mad serve`, which creates documents, edits query graphs
and layouts, and authors compositions; the shipped guide now distinguishes the one-shot
verbs from the `serve` authoring mode. This draft remains the forward contract.

---

## 2. What this draft changes, and what it does not

**Proposed, the central rule.** The command interface has one authoring engine and three
fronts:

1. the shipped one-shot verbs, unchanged where they work;
2. the shipped `mad serve` JSON protocol, documented as the stable machine surface;
3. new one-shot verbs that project the same engine operations into a shell-friendly form:
   `mad madql` for the query graph, `mad layout` for layout interchange, `mad create` for
   creation, and `mad credentials` for unattended runs.

No new verb may contain a second implementation of a query edit, a layout mutation, a save,
a refresh, or an export. Each must call the same engine function `serve` calls. Where a
`serve` handler currently owns logic inline, that logic moves to a shared engine entry point
and both fronts call it.

**Proposed, compatibility.** The eight shipped commands keep their names, arguments,
defaults, output text, and exit codes. Their options stay permissive: repeated options
remain last-wins, and `--format` and `--out` remain accepted wherever they are today. The
new rules in §5 (reject repeated options, `--` end-of-options, no-replace output) apply to
the new commands only, so an existing script cannot be broken by this draft.

**Proposed, additive discovery.** `mad version --json` gains two members and one capability
token. An older engine omits them; absence means "this build does not implement the
contract."

```json
{
  "commandContractVersion": 1,
  "madqlVersions": [1],
  "capabilities": ["open", "describe", "query", "refresh", "export", "write",
                   "query-model", "layout-model", "sql-entry", "node-result",
                   "engine-info", "query-composition", "madql-core-1"]
}
```

`commandContractVersion` versions the command and output contract in this file, not the
engine or the document format. `madqlVersions` names the program versions this build can
parse; `madql-core-1` advertises that the mandatory MADQL checks and edits pass the corpus
in `madql-spec.md` §7. The version token in a program is the language's, not the engine's.

**Open.** Whether the existing capability array should carry language tokens at all. The
array already mixes document capabilities (`query-composition`) with engine surfaces
(`node-result`). The alternative is a separate `languages` object. Recommendation: keep the
array as shipped and add `madql-core-1` there; do not introduce a second discovery
mechanism for one token.

**Non-goals.** This draft does not add a second query language (MADQL is in the companion
file), a second SQL compiler (the existing `MADSQLParser` path is reused), a second layout
model (`layout-model` is the model), a credential store in the engine, or a federation
engine. It does not change the `.mad` format or store revision.

---

## 3. The proposed one-shot surface

The new commands are grouped by what they operate on. Each is a projection of a `serve`
method or an engine call; the mapping is in §3.2.

```
mad create   DOC --driver TOKEN (--file PATH | --host H --port N --database D)
             [--server INSTANCE] [--credentials USER:PASS] [--json]
mad describe DOC [--query ID] [--json]
mad inspect  DOC [--json]
mad query    DOC [--query ID] [--json]
mad refresh  DOC [--query ID] [--json]
             [--credentials USER:PASS | --credentials-file FILE]
             [--rows N] [--host H] [--port N] [--database D] [--source ID]
mad result   DOC [--query ID] [--json]
mad export   DOC --format NAME [--query ID] [--out PATH] [--deterministic]
mad write    DOC --out PATH [--reproducible]                    # unchanged
mad madql    run   PROGRAM [--bindings FILE] [--credentials-file FILE]
                   [--against DOC] [--format json|csv|text] [--out PATH] [--json]
             save  PROGRAM --out NEW.mad [--bindings FILE]          # future
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a
             check LAYOUT --against DOC [--query ID] [--json]   # M2
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` and `BASE` are paths. `PROGRAM` is `-` for stdin. On `emit`, `--out -` or no `--out`
selects stdout. A path containing spaces is one argv element; the tool performs no glob
expansion.

`mad madql run` is the target standalone workflow: it executes the program against sources
bound by the caller and returns a tabular result; no `.mad` is required. `mad madql apply` is
the existing-document editing workflow: it edits a base document and preserves its layout and
surrounding state. `--against DOC` on `run` optionally resolves source names from a
document's sources; it is not required. `save` is a future bridge from a standalone program
to a `.mad` and is not part of the first deliverable.

### 3.1 What each release makes sufficient

| Interface | What it is sufficient for | Chinook example |
| --- | --- | --- |
| Today: `mad serve` | Every authoring and operation step; the one-shot verbs only read, run, and copy | Create, add tables and the join, author the label and data fields, refresh, export, save |
| Today: one-shot | `inspect`, `schema`, `query`, `refresh`, `export`, `write` | Read the saved document, refresh it, export CSV |
| M1a: one-shot discovery and operation | `inspect`/`describe`/`query`/`refresh`/`result` JSON, `layout emit`, credentials file | Discover the saved graph, refresh with a binding, read the prior result, emit the layout |
| M1b: one-shot query text (editing) | `mad madql check`/`emit`/`apply` for an existing graph | Change a predicate or join without touching the layout |
| Target: standalone run | `mad madql run` with bindings and credentials; no `.mad` | Join billing and ledger with no report |
| M2: one-shot authoring | `mad create`, `layout check`/`apply`, composition verbs, `export --query` | Create from an empty directory, apply a query and layout, export a node |

**M1a does not add a second authoring path for layout or composition.** Those jobs already run
through `mad serve`; M1a adds discovery, refresh/result, credentials, and layout inspection.
M1b adds the MADQL query edit. M2 adds `mad create`, `mad layout apply`, and composition
conveniences. M3 adds the native macOS binary and the iOS adapter.

### 3.2 Mapping to the shipped engine

| New command | **Shipped** seam to reuse | New engine work |
| --- | --- | --- |
| `mad create` | `serve` `create`; `MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:` | None beyond extracting the handler |
| `mad describe` | `serve` `describe`; `MADCLIServeColumns` / `MADCLIServeTables` | Query-scoped describe already exists |
| `mad inspect --json` | `inspect` container reader; `serve` `document-info`; `RptqDocument` read model | A JSON projection of the existing reads |
| `mad query --query ID` | `serve` `query`; `MADQueryFull` | Resolve a selected query instead of `mainQuery` |
| `mad refresh --json` | `serve` `refresh`; `MADOperationRefresh` / `MADOperationRefreshComposed` | A result object with row count and source status |
| `mad result` | `serve` `node-result`; `MADDocumentDataProtocol` | Read the published cache without refreshing |
| `mad export --query ID` | `serve` `export`; `MADReportExporterRegistry` | One-shot plumbing only |
| `mad madql run` | `MADQueryFull` and the database drivers; no document | A document-free executor, source binding/authorization, and a result object |
| `mad madql check`/`emit`/`apply` | `MADSQLParser`/`MADSQLStatementResolver` for the SELECT body; `Rptq` graph for the edit program | A program parser, emitter, graph differ, and staged apply (see `madql-spec.md` §2 and §6) |
| `mad madql save` (future) | Store write and id allocation | A standalone-definition save bridge |
| `mad layout` | `serve` `layout-model` and the nine mutations | A canonical JSON emitter; a staged, conflict-checked applier |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 and §3.5 | The binding file and endpoint verifier; no engine store |

The query-text and layout-text work is the only substantial new engine surface. Everything
else is a projection.

---

## 4. Scenarios

Each scenario names the job, shows the **Shipped** sequence (what runs today), then the
**Proposed** one-shot form, then the gaps. The shipped sequences were executed against the
current build where §12 says so; the proposed sequences are not implemented.

### 4.1 From an empty directory to a finished report

**Job.** Discover a source's schema, create a report, define its query, design a basic
layout, refresh it, inspect the result, and export a finished report.

**Shipped.** `mad serve` already completes this job. The sequence below is condensed from a
run against `Samples/Reports/chinook.sqlite3`; the results in brackets are actual.

```jsonc
{"method":"create","params":{"path":"/tmp/fresh.mad","driver":"sqlite3",
                             "file":".../chinook.sqlite3"}}
// {"handle":0,"filename":"fresh.mad","driver":"Sqlite 3"}

{"method":"describe","params":{"handle":0}}
// {"driver":"sqlite3","columns":[],"tables":[{"name":"Album",...},...]}

{"method":"add-table","params":{"handle":0,"table":"Artist"}}
{"method":"add-table","params":{"handle":0,"table":"Album"}}
{"method":"add-link","params":{"handle":0,"leftField":5,"rightField":1}}
{"method":"set-link-type","params":{"handle":0,"link":1,"type":4}}   // left outer
{"method":"layout-model","params":{"handle":0}}
// {"paperSize":0,"sections":[{"id":5,"title":"Report Detail",...}],"elements":[],...}

{"method":"add-element","params":{"handle":0,"section":1,"kind":"label"}}
{"method":"set-element-content","params":{"handle":0,"element":2,
                                          "content":{"text":"Album List"}}}
{"method":"add-element","params":{"handle":0,"section":5,"kind":"data-field","x":0,"y":0}}
{"method":"set-element-content","params":{"handle":0,"element":3,
                                          "content":{"field":4}}}    // Album.Title
{"method":"set-element-geometry","params":{"handle":0,"elements":[3],
                                            "x":0,"y":0,"w":160,"h":20}}
// Two more data fields were added and bound to Artist.Name and Album.ArtistId;
// the three fields plus the join make four active columns.
{"method":"refresh","params":{"handle":0}}
// {"elapsed":0.055,"rowCount":347,"published":true,"generation":"G2"}

{"method":"node-result","params":{"handle":0}}
// {"rowCount":347,"columns":[...],"rows":[[1,"For Those...",1,"AC/DC"],...],
//  "generation":"G2","publishedAt":"2026-12-13T22:58:40Z"}

{"method":"export","params":{"handle":0,"format":"json","path":"/tmp/out.json",
                             "deterministic":true}}
// {"path":"/tmp/out.json","format":"json","bytes":59274}
{"method":"write","params":{"handle":0,"out":"/tmp/fresh.mad"}}
```

The report's references are what make fields active. A query table carries one
`RptqQueryField` per schema field, but the generated SELECT is the fields the report's
elements, links, and groups reference
([`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)).
In the run above the data-field elements plus the join produced four columns; adding the
tables alone would have produced a query the report does not select.

#### 4.1.1 Does the saved report still have the designed fields and placement?

A row count and a CSV prove the **data result**. They do not prove the saved **layout**. The
layout is proved by the query-scoped layout model plus the rendered page walk, compared before
and after reopening:

- The layout model (`serve` `layout-model`, or M1a `mad layout emit`) gives every section and
  element with its field binding (`field`), section (`section`), frame (`x`, `y`, `w`, `h`),
  typography, and paper size. It needs no connection.
- `export --format json-report` gives the page walk:
  `report.pages[].sections[].rows[].lines[]`, with each line's `kind`, `frame`, and resolved
  `text`. It proves the fields reached the page and rendered. It refreshes, so it needs a
  reachable source or a published cache (in the same process, `node-result`; one-shot, M1a
  `mad result`).
- Reopen the written document in a fresh process and repeat both. The layout models should be
  identical; the page walks should have the same sections, frames, and text. The cache
  generation may differ; compare the layout and report, not the cache.

Today through `serve`, the check is:

```jsonc
{"method":"open","params":{"path":"/tmp/fresh.mad"}}
{"method":"layout-model","params":{"handle":0}}
{"method":"export","params":{"handle":0,"format":"json-report","path":"/tmp/fresh.report.json"}}
```

On a composition, pass `query` to `layout-model` and use `export` with `query` and a format
that is node-scoped (`json-report` is root-only in the shipped contract). The assertions are
concrete: the Report Detail still has the label "Album List"; the data fields still bind to
`Album.Title`, `Artist.Name`, and `Album.ArtistId`; their frames are still the authored
`x`/`y`/`w`/`h`; the page walk still resolves the album title and artist name. In the Chinook
run those fields produced four columns and 347 rows; the layout check is what proves the four
columns are still placed as designed.

**Proposed, M1a.** No new authoring verbs are required for this job. `mad serve` remains the
authoring answer. Add `mad describe` and `mad layout emit` so discovery and layout inspection
do not need a JSON request; M2 adds `mad create`. Leave query and layout authoring to `serve`
until the text surfaces land.

**Proposed, M2.** The text-only pipeline:

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**Gaps.** (a) The one-shot surface cannot create or edit. (b) `add-element` covers six kinds
— static label, data field, aggregate, image, line, barcode — and not the chart, formula,
group-key, aggregate-function-list, whitespace, or label-link kinds the document model
declares ([`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)).
(c) The layout model exposes sections and elements, not rows: an agent can place several
elements at different `y` offsets in one row, but cannot add rows to a band. (d) There is no
z-order primitive beyond section placement. (e) A successful layout is only verified by
rendering; see §7.

**First release or later.** `mad create` and `mad describe` belong in M1a/M2; the missing
element kinds and row authoring can follow, in the order the product needs them. A chart
element, a formula element, and a group-key element each need a renderer contract and a
designer surface, not just a serve arm. Do not claim "layout parity" until §7's acceptance
test passes.

### 4.2 Open an existing document, discover it, change one thing, and prove the rest survived

**Job.** Open a `.mad`, discover its contents and capabilities, make a targeted change,
save it, and verify that unrelated report content survived.

**Shipped.** `mad inspect` reports the container; `mad schema` reports every source's
schema; `mad query` reports one generated statement; `mad serve` reports the definition:

```jsonc
{"method":"open","params":{"path":"Samples/Reports/Chinook-Composition.mad"}}
{"method":"document-info","params":{"handle":0}}
// {"composed":true,"rootQuery":1,"queries":[
//   {"id":1,"name":"Result","isRoot":true,"isComposing":true},
//   {"id":2,"name":"Albums","isRoot":false,"isComposing":false,
//    "connection":{"driver":"sqlite3","file":".../chinook.sqlite3",...}}, ...]}

{"method":"query-model","params":{"handle":0,"query":1}}
// {"isRoot":1,"isComposing":true,"tables":[
//   {"name":"Albums","upstreamQuery":2,"fields":[{"name":"AlbumId",
//     "outputKey":"album_id","outputIndex":0}, ...]},
//   {"name":"Artists","upstreamQuery":3, ...}],
//  "links":[{"id":1,"leftField":6,"rightField":9,"type":0}], ...}

{"method":"layout-model","params":{"handle":0,"query":2}}
// {"paperSize":0,"sections":[...],"elements":[...],"fields":[...]}
```

A targeted change is one mutation: `set-link-type`, `set-element-content`,
`set-element-geometry`, `add-predicate`/`remove-predicate`, and so on. `write` serializes the
live session to a new path. A caller then reopens the new document and compares
`document-info`, `query-model`, and `layout-model` with the originals.

**Proposed, M1a.** Add `mad inspect --json` and `mad describe --query ID --json` so the first
two discoveries are one-shot and offline. Add `mad madql emit`/`apply` for query-graph
edits. The verification triad is:

```sh
mad inspect base.mad --json            > before.json
mad madql emit base.mad                > before.madql
mad layout emit base.mad --query 2     > before.layout.json
mad madql apply change.madql --against base.mad --out revised.mad --json
mad madql emit revised.mad             > after.madql
mad layout emit revised.mad --query 2  > after.layout.json
diff before.layout.json after.layout.json       # must be empty
```

`mad madql apply --json` must report, not merely perform, the change: nodes added, removed,
or edited; field identities retained; layout bindings checked; and the document parts left
untouched. "The command succeeded" is not proof that unrelated content survived.

**Proposed, M2.** `mad layout apply` makes the layout half editable by text; until then the
layout half is `serve`'s `layout-model` plus its mutations.

**Gaps.** There is no shipped content digest or diff. `inspect` cannot answer "what queries
and outputs does this document have?" `query` is not query-scoped one-shot. The layout model
is only available through `serve`. A move to a new path creates a new cache namespace, so
the revised document has no cached rows even if the base did
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)); verification must
compare the definition, not the cache.

### 4.3 Build a composition from reports on different connections

**Job.** Build a composition from reports using different database connections, inspect its
graph and join keys, refresh it, and identify the failing source when one connection is
unavailable.

**Shipped.** Composition authoring is `serve`'s:

1. `create-empty` makes a document with no source.
2. `import-child` opens another `.mad` **offline** and imports its query graph, schema, and
   layout; `add-source` is the alternative that connects to a live server and imports its
   schema.
3. `add-upstream` adds a child query as an input of the composed root.
4. `add-link` joins the root's inputs; `set-link-type` chooses the join.
5. `set-root-outputs` chooses and orders the root's output columns; each becomes an
   `outputKey`/`outputIndex` on a root field.
6. `document-info` lists the queries, their root/composing flags, and each leaf's
   non-secret connection; `query-model` shows `upstreamQuery`, links, and outputs.
7. `refresh` runs every node once; `node-result --query N` reads a node; `export --query N`
   exports one.

A failing source is named in the error. This is actual output from importing
`MySQL.employees.mad` into a new composition and refreshing without credentials:

```json
{"ok":false,"error":{"code":4,
 "message":"The source 'employees' requires credentials and none were supplied.",
 "source":{"name":"employees","queryId":1,
           "connectionString":"(MySQL)[mac:13306]employees"}}}
```

Supplying the credential and leaving the server down produced the same shape:
`"The source 'employees' could not connect: Can't connect to server on 'mac' (36)"`.
`MADOperationRefreshComposed` fills `MADOperationRefreshSourceNameKey`,
`...SourceQueryIdentifierKey`, and `...SourceConnectionStringKey`, and `serve` projects them
([`MADCLIServe.m:817-878`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)).

**Proposed, M1a.** `mad inspect --json` must expose the same graph: document type, root,
each query's `isRoot`/`isComposing`/name/id, each leaf's driver and endpoint (never a
secret), each composing query's upstream inputs, links, and ordered outputs. `mad refresh
--json` must return the failing-source object on failure and the root's row count on
success. `mad result --query N --json` must read one node without refreshing.

**Proposed, M2.** A small composition family so a shell script need not speak JSON-RPC:
`mad create --empty`, `mad import DOC --report CHILD.mad [--name N]`,
`mad compose input DOC --query ID`, and `mad compose outputs DOC --query ID ...`. These are
projections of `create-empty`, `import-child`, `add-upstream`, and `set-root-outputs`.

**Gaps.** (a) No one-shot composition authoring or per-node read/export. (b) `mad schema`
prints schemas but not which query uses which. (c) One-shot `query` resolves a source, not
the root. (d) Endpoint overrides are ambiguous on a composition: `MADCLIApplyConnectionOverrides`
derives the new connection from `model.hasDatabaseSchemas.anyObject` — an unordered set —
and applies it with `updateDatabaseWithConnection:` to the document-level database, not to a
named leaf. The per-source refresh does not reliably receive it, so the override can be
derived from one source and used by none
([`MADCLI.m:254-301`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). **Proposed:** those overrides are
defined for a single-source report; on a composition they are a usage error unless
`--source ID` selects the leaf, and `--source` applies to that leaf only. This is a
behaviour change only for the ambiguous case, which no correct script can rely on.

### 4.4 Run a saved report unattended, and tell zero rows from failure

**Job.** Run a saved report using an established credential binding, and distinguish a
successful run with zero rows from a failed refresh that left a previous cache intact.

**Shipped.** `mad refresh report.mad --credentials user:pass` exits 0 on success and 4 on
any failure; it writes `refreshed N rows in S s` to stderr. A zero-row success therefore
prints `refreshed 0 rows` and exits 0; a failure exits 4 and prints the error. With
`--quiet`, the success summary is suppressed and the exit code is the only signal. There is
no per-source credential map on the one-shot verb, so a composition with two independently
authenticated sources cannot be run unattended by the shipped binary; `serve`'s
`sourceCredentials` map can.

The cache guarantee in §1.2 is real: a failed refresh leaves the previous published result
intact. But `mad export` always refreshes first, so the shipped one-shot surface cannot
render the surviving cache after a failed refresh. Only `serve`'s `node-result` reads the
published result without refreshing. Reopening a document also loads its published cache
under the same path; a copy at a new path does not.

**Proposed, M1a.** Adopt the credential contract already written in
[`docs/developers/data-sources.md`](data-sources.html) §3.3 and §3.5 rather
than inventing one:

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

The file is keyed by the report's canonical absolute path and the source's query id, and
each binding records the normalized endpoint (driver, host, effective port, database, and
the SQL Server instance when used). A credential is released only when the effective
endpoint matches the recorded one; otherwise the refresh fails before connecting, names the
source, and prints both endpoints. The file is mode 0600 and owned by the runner. `--credentials`
stays for compatibility, but this draft recommends the file because an argv secret is
visible in a process listing.

`mad refresh --json` reports both the attempt and the result currently available for the
selected query:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

#### 4.4.1 Zero rows, failure, and the surviving result

The refresh is whole-document; `--query ID` selects which node's `available` result is
reported (omitted: the root). `attempt` describes only this invocation; `available` describes
the last successfully published result. A zero-row success and a failed refresh differ in
`ok` and exit status, and in whether `available.generation` changed: `rowCount` alone is
ambiguous, because zero is a valid success and a failure keeps the prior rows.

Successful refresh, zero rows:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":0,"elapsed":0.04},
 "available":{"generation":"G2","rowCount":0,"publishedAt":"2026-12-03T19:00:00Z"}}
```

`ok:true` and exit 0; `available.generation` is new; `mad result --query 1 --json` reads zero
rows.

Failed refresh, prior cache survives:

```json
{"ok":false,"command":"refresh","query":1,
 "attempt":{"status":"failed","error":{"code":"E_SOURCE",
   "message":"The source 'employees' could not connect: ...",
   "source":{"name":"employees","queryId":1,"connectionString":"..."}}},
 "available":{"generation":"G1","rowCount":347,"publishedAt":"2026-12-03T18:00:00Z"}}
```

Exit 4. `available` is the prior successful generation; `mad result --query 1 --json` reads it:

```json
{"ok":true,"command":"result","query":1,"rowCount":347,
 "columns":[...],"rows":[...],"generation":"G1"}
```

The caller must not read `available.rowCount` as this attempt's result.
`attempt.error.source` names the failing leaf; the top-level `query` identifies the node
whose prior result is available. A new path has no `available`; `mad result` errors and names
the query.

**Gaps.** The credential file, the per-source binding, and the one-shot per-node read do not
exist. `mad credentials add` must not need a connection: it reads the stored source fields
and normalizes the endpoint. Changing the endpoint invalidates the binding; `apply --out
NEW` produces a new path, which by design inherits no binding.

**Open.** Whether `mad refresh --credentials-file` should also accept a per-source override
of the endpoint on the command line (the current `--host` etc. are ambiguous on a
composition). Recommendation: `--source ID` plus `--host/--port/--database`, applied to that
leaf before the endpoint comparison, so an operator can test a replica without editing the
document.

### 4.5 Run a standalone MADQL program against configured sources

**Job.** Join two tables from different database systems that have never appeared in a
report. This is the MADQL target; it does not need a `.mad`, a report graph, or a layout.

**Proposed invocation.** The program is the §0.1 example in `madql-spec.md`; `billing` binds
to a MySQL source and `ledger` to PostgreSQL. The caller supplies non-secret bindings and a
separate credentials file:

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

The bindings file holds only the driver and endpoint fields; credentials stay outside it and
outside the program. A missing or unverified binding is `E_SOURCE` (exit 6); a source that
cannot connect or rejects a credential is a query failure (exit 4). `--against report.mad`
optionally resolves the names from a document's sources; the program text does not change.
`mad madql save balance.madql --out balance.mad` is the future bridge that stores the
definition in a document; it is not part of the first deliverable.

**Expected result.** The caller receives the program's ordered columns, typed rows, and row
count, not a rendered report:

```json
{"ok":true,"command":"madql run",
 "columns":[{"name":"invoice_id","type":"Integer"},
            {"name":"customer_id","type":"Integer"},
            {"name":"total","type":"Number"},
            {"name":"amount","type":"Number"}],
 "rows":[[1,100,40,10],[1,100,40,15],[2,200,60,null]],
 "rowCount":3}
```

`--format csv` and `--format text` write the same table; `--out` writes it to a file. The
result is a table, not a `.mad`: `apply` is the separate editing workflow, which takes
`--against BASE --out NEW` and preserves the base's layout, groups, sources, and metadata.

**Dependency.** This workflow is the clarified target and needs the target's layout-
independent projection, source-binding/authorization contract, and a document-free executor.
M1b remains the existing-document edit; the standalone run follows it. The milestone order
in §10 is otherwise unchanged.

---

## 5. The shell and automation contract

### 5.1 Invocation

**Proposed.** The grammar is `mad <command> [<subcommand>] [options] [operands]`.

- `mad help`, `mad help <command>`, `mad help <command> <subcommand>`, and
  `mad <command> --help` write usage to stdout and exit 0. A usage error writes a short
  message to stderr and exits 1.
- `--` ends option parsing. Everything after it is an operand.
- A repeated option in a new command is a usage error. A missing value for an option is a
  usage error, not a silent default. An unknown option is a usage error.
- `-` means standard input for `PROGRAM` and standard output for `--out` where the command
  defines it. It is never a file named `-`.
- File operands are taken literally; no glob expansion is performed by the tool.

The shipped parser's permissive rules stay for the shipped commands (§2).

### 5.2 Streams and exit status

**Proposed.** Results go to stdout; progress, warnings, and diagnostics go to stderr. This
is already the shipped convention ([`MADCLI.m:352-376`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)).
`--quiet` suppresses informational stderr but never an error. `--verbose` adds detail to
stderr and never to stdout. No command reads from the terminal; no command prompts.

| Process exit | Meaning | Applies to |
| --- | --- | --- |
| 0 | Success, including a successful zero-row refresh | every command |
| 1 | Usage or invocation error | every command |
| 2 | Unreadable program, base, or document; bad `.mad` container | every command |
| 3 | Database unreachable (reserved; `serve` uses it in its JSON error code) | `serve` methods |
| 4 | Refresh or query failed | `refresh`, `export` |
| 5 | Export or write failed | `export`, `write` |
| 6 | Invalid MADQL, unsupported semantics, or binding conflict | `madql`, `layout` |
| 7 | Destination exists, or staged publication failed | `create`, `madql apply`, `layout apply` |

Codes 6 and 7 are **Proposed** reservations. The shipped enum ends at 5 and no dispatcher
uses 6 or 7 (verified at [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)); `serve`'s
`error.code` is the same 0–5 vocabulary and keeps its meaning. Freeze these numbers only
after the dispatcher inventory in §12 is captured and checked against them, and before either
code is advertised by `commandContractVersion` 1.

### 5.3 JSON output

**Proposed.** `--json` writes exactly one UTF-8 JSON object followed by a single LF to
stdout, and nothing else. Diagnostics stay on stderr. On a well-formed invocation, a
failure still writes the object; an invocation that fails before the command is recognised
(e.g. an unknown option) may exit 1 with only a stderr message. This is the `serve` shape,
not a new one: `{"ok":true,"command":"...","..."}` or
`{"ok":false,"error":{"code":"E_...","message":"...","..."}}`.

`version --json` keeps its shipped shape and gains only the members in §2; it is the one
command whose JSON is not an `ok` envelope.

`check --json` writes:

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` is `graph` or `document` according to whether a base was supplied.
`documentChecks` is `pending`, `passed`, or `failed`. A failure has at least one diagnostic
with `code`, `message`, nullable `queryId`, and nullable `span`; a text span is
`startByte`/`endByte`, zero-based, end-exclusive UTF-8 offsets. A document-only diagnostic
uses `null` for the span. Secrets never appear in any output.

Key order is not part of the contract. Consumers parse the object, not its bytes.

### 5.4 Files, overwrite, and interruption

**Shipped.** `export` and `write` write to `--out` and may replace an existing file. Their
behaviour is preserved.

**Proposed.** New commands never overwrite:

- `mad create DOC` fails with code 7 if `DOC` exists.
- `mad madql apply` and `mad layout apply` require `--out NEW` to be absent. In-place edit is
  not provided; a caller that wants it writes a new file and replaces the old one itself.
- `mad layout` and `mad madql` outputs are staged on the destination's filesystem, reopened
  and verified, then published with a no-replace atomic rename
  (`renameatx_np(RENAME_EXCL)` on macOS, `renameat2(RENAME_NOREPLACE)` on Linux,
  `MoveFileEx(MOVEFILE_FAIL_IF_EXISTS)` on Windows). If a competing writer creates the
  destination first, the command fails with code 7 and leaves the competitor alone.
- On any failure or interruption before the commit point, the destination is untouched and
  the staging path is removed when the process can still run cleanup. The staging name is
  documented so a `SIGKILL` leaves an identifiable temp file rather than a half document.
- `mad madql apply` and `mad layout apply` do not refresh. The new document has no cache
  until `mad refresh` runs, because the cache is keyed by the canonical path.

### 5.5 Diagnostics and stable codes

**Proposed.** The core MADQL codes are closed for `commandContractVersion` 1:
`E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`,
`E_ROOT`, `E_BINDING`, `E_UNREPRESENTABLE`, `E_INPUT`, `E_OUTPUT`. Layout adds
`E_LAYOUT` for a malformed layout document and reuses `E_BINDING` for a field or section
reference that no longer resolves. Credentials add `E_CREDENTIAL` for a missing or
mismatched binding and `E_SOURCE` for a nameless or unknown source. Adding a code is a
contract-version change; changing a code's meaning is a breaking change.

The human message is for a person and may change. The code is for a script and may not.

---

## 6. Discovery and machine-readable output

**Proposed.** The M1a discovery surface is a small, stable set:

- `mad inspect --json`: container facts (format, members, generator, store revision,
  WAL, thumbnail), document type (`standard`/`composed`), root id, each query with
  `isRoot`/`isComposing`/name, each leaf's driver and non-secret endpoint, each composing
  query's upstream ids and output columns, and section/element counts. It never connects.
- `mad describe [--query ID] --json`: driver token, `columns` (`key`, `name`, `table`,
  `type`), and `tables` (name and fields). Without `--query`, the shipped all-database
  behaviour is preserved. With `--query`, a leaf reports its own schema tables and a
  composing node reports `[]`.
- `mad query [--query ID] [--json]`: the generated SQL for a leaf; for a composing root,
  `sql` is `""` and the JSON carries the upstream graph and outputs, matching `serve`.
  The one-shot and `serve` previews differ today: one-shot prints the active-field SQL the
  refresh uses (and a leaf with no active fields fails), while `serve` tries the all-fields
  preview first and falls back to active. The proposed `--json` object MUST say which form it
  reports (`mode: "refresh"` or `"preview"`), and a `--preview` option SHOULD request the
  all-fields form. This is the one CLI/MADQL cross-document inconsistency this review found.
- `mad result [--query ID] [--json]`: the published result (`query`, `name`, `rowCount`,
  `columns`, `rows`) without a connection; an unrefreshed node is an error naming it.

This is enough for an agent to answer "what is in this document, what can it do, and what
did the last run produce?" without parsing prose.

---

## 7. Layout authoring and verification

An exported data table is not a finished report. `mad export --format json` is the data
contract; `json-report` adds the rendered structure (pages, sections in draw order, rows,
lines with kind/frame/text). A layout is correct only when the page walk produces the
intended sections, rows, and resolved text.

**Shipped.** `serve`'s layout group is the authoring surface. It reads
`{paperSize, sections[], elements[], fields[]}` for a query and mutates it with:

| Mutation | What it changes |
| --- | --- |
| `add-element` | Inserts one of `label`, `data-field`, `aggregate`, `image`, `line`, `barcode` |
| `set-element-content` | Label text; data-field binding; aggregate function/scope/field; image PNG; barcode type/field/text |
| `set-element-typography` | Font, size, bold, italic, underline, strike, alignments |
| `set-element-geometry` | `x`, `y`, `w`, `h` (the parameter is `elements`, an array) |
| `set-element-box-model` | Borders, padding, margin |
| `move-elements` / `duplicate-elements` / `remove-elements` | Section moves, copies, deletion |
| `set-section` | Height, page break, visibility |
| `set-paper-size` | Document-level paper |

The layout is query-scoped: omit `query` for a standard report's document layout, pass a
query id for a node. A section or element id from another query is rejected. The per-node
model is described in [Composition Reports](../composition.html); the internal record
`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b gives the query-scoped serve
contract, and the mutations are implemented in
[`MADCLIServe.m:2407-2900`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m).

**Proposed, M1a.** `mad layout emit DOC [--query ID] [--out PATH]` writes the query-scoped
layout model as canonical JSON. It is read-only and offline. It is the "before" side of
every layout diff and the input to a future apply.

**Proposed, M2.** `mad layout check` and `mad layout apply` accept that document back. Apply
is a full replacement of the selected query's layout, not a per-control RPC:

- A section or element with a nonzero id must exist in the base and belong to the selected
  query; its identity is retained.
- A zero id creates a new section or element; the result returns the allocated ids.
- An element absent from the document is deleted; deleting a section deletes its elements.
- A field binding is resolved against the selected query; a missing field is `E_BINDING`
  and the whole edit is refused.
- The edit is staged, reopened, and published atomically; unrelated queries, the document
  metadata, captured schemas, connections, and the whole document layout are unchanged.

This is deliberately one command pair, not one command per designer control. The nine
`serve` mutations remain the interactive and incremental API; `mad layout apply` is the
declarative, diffable form.

**Acceptance.** `mad layout apply` a layout to a document; reopen it; `mad export --format
json-report`; assert the page walk has the intended sections, rows, frames, and text, and
that every other query's `layout-model` is byte-identical to its before-image.

**Open.** Whether the layout document is the `layout-model` JSON verbatim or a normalized
form with stable names instead of store ids. Recommendation: start with the model verbatim
(ids are stable within a document) and add a name-based form only when cross-document layout
portability is required. Cross-document layout portability is not in this draft.

---

## 8. Platform feasibility

The question is not only "can a binary run?" but "can the same engine operation run?" The
engine is the shared part; the adapter is the platform work.

**Evidence.** The Apple runtime exercised in this review is an **iOS Simulator** run (iPhone
17, iOS 26.0), not a physical device and not a native macOS binary. The Linux and Windows
findings are from checked-in source and build records ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
[`docs/developers/build/windows.md`](build/windows.html) §6b, §6d, and the workflows); they
were not executed here. The native macOS CLI is a proposed port, not an existing artifact.

| Platform | One-shot executable | `serve` | Authoring through the engine | Credentials | Evidence and status |
| --- | --- | --- | --- | --- | --- |
| Linux | Native `mad` on PATH in the runtime image ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md), `Linux/verify-cli.sh`) | Yes | Yes: the same `MADCLIServe` sources compile | Caller-supplied; no store | Source and build records; full for M1a |
| Windows | Native `mad.exe` ([`docs/developers/build/windows.md`](build/windows.html) §6b, §6d) | Yes; the WPF shell uses it | Yes; the packaged app bundles `mad.exe` | Windows Credential Manager for the app; caller-supplied for `mad` | Source and build records; full for M1a |
| macOS | **No native CLI.** `CLI/build.sh` builds for the iOS Simulator and runs through `xcrun simctl spawn` ([`docs/developers/cli.md`](cli.html) §4.2). | Yes, through the Simulator developer build | Yes, but through `MADocument` (a `UIDocument`) on Apple; the headless-only query-scoped `apply-connection` is rejected ("requires a headless document") | Caller-supplied | Simulator run only; native port proposed |
| iOS | No process; the sandbox has no `exec` | Not meaningful as a long-lived process | In-process engine only | Keychain prompt / in-app | No physical-device test; product work |

### 8.1 macOS

The twelve frameworks already build for `macosx`; the native app does. The missing piece is
a CLI target that links them and uses `MADHeadlessDocument`, as the Linux and Windows
builds do, instead of the app's `MADocument`. The shipped macOS developer build is not an
installable command, and the original draft's "every install ships a native executable"
requirement is a product decision, not a statement of fact.

**Proposed.** Either build the native target or state that macOS authoring is an app feature
and do not claim CLI parity. Recommendation: build it in M3; until then the Simulator build
is a developer tool.

**What must be verified before estimating the port.** The mechanical path is a `macosx`
configuration of the CLI sources, `MADHeadlessDocument` on Apple, a code-signed artifact, and
a `--smoke-test` in `Mac/build.sh`. The estimate is not honest until these are checked:

1. All twelve frameworks link into a `macosx` CLI target from their `macosx` slices, with no
   Simulator, Xcode, or Docker at run time.
2. The Apple CLI switches from `MADocument` to `MADHeadlessDocument`, so the query-scoped
   `apply-connection`, `node-result`, and `layout-model` operations work as they do on
   Linux/Windows.
3. The Chinook create-to-export scenario and the two-source composition scenario run end to
   end from a clean machine.
4. Code signing, notarization, packaging (zip/installer), and the binary's size and startup
   are acceptable for an installed tool.
5. The same MADQL corpus, byte-identical exports, and layout checks pass on `macosx`.

Until those measurements exist, treat the effort as unestimated.

### 8.2 iOS

The app is sandboxed, has no long-lived process, and cannot execute another binary. No
physical-device iOS behavior was tested in this review; the following is design, and the
Apple evidence elsewhere in this file is Simulator-only. A useful iOS adapter is therefore a
document-scoped action, not a shell:

- **Invocation.** An App Intent / Shortcuts action, or an in-app "Run" panel, receives an
  argv array plus security-scoped file handles selected by the person. It runs the same
  engine operations in-process and returns stdout bytes, stderr bytes, an exit code, and any
  output document.
- **Capabilities that make sense.** `inspect`, `describe`, `query`, `refresh` (with a
  Keychain-resolved credential or a prompt), `export`, `madql check/emit/apply`, and
  `layout emit/apply` against the selected document. No `serve`, no arbitrary paths, no
  persistent credential file, no background refresh beyond the system's budget.
- **Work required.** App Intents/Shortcuts integration, a document picker with
  security-scoped bookmarks, a Keychain credential resolver and prompt, background-task
  handling for refresh, and a share/export path for the output document. This is product
  work, not a build flag.

**Open.** The iOS entry point, and whether a separately branded Viewer may produce a new
document. Recommendation: authoring stays in MAD Designer; the Viewer may run and export a
document but not write a new one. The iOS app is between releases and returns in early
2027; this adapter is M3 or later.

### 8.3 Conformance

**Proposed.** A platform claims a command only when it runs the same engine revision and
produces the same canonical bytes, diagnostics, and exit status as the reference build:

1. The MADQL corpus (`madql-spec.md` §7) on Linux, Windows, native macOS, and the iOS
   action: canonical bytes, diagnostics, schemas, row bags, and surviving layout bindings.
2. Driver-call instrumentation: emit, both check modes, and apply make zero source
   connections. Inject source, parse, staged-save, and publication failures; compare the
   base and destination bytes before and after.
3. Installed-binary tests, including paths with spaces and UTF-8 identifiers: create,
   discover, edit, apply, reopen, refresh, export, and the credential binding.
4. Checked-in ordinary, composed, legacy, and SQL-entry documents, independent of generated
   fixtures. A faithful export or the specified `E_UNREPRESENTABLE`; GUI-to-text and
   text-to-GUI edits on each host.
5. A captured command/serve inventory from the compiled dispatcher, matching
   fixture assertions before either numeric reservation (§5.2) is frozen.

---

## 9. Compatibility with the shipped JSON contract

**Proposed.** `mad serve` is not replaced. Its methods, parameters, and responses stay
backward compatible. New members are additive. A new optional parameter is ignored by an
old caller and has a documented default for an old server. `engine-info` gains the same
`commandContractVersion` and `madqlVersions` members as `version --json`, so a long-lived
client can discover them once.

The one existing meaning that must be preserved: `serve`'s `error.code` is the CLI's
0–5 vocabulary, and a composed refresh's failure carries the `source` object. Do not
renumber it to the new process exits; the two vocabularies differ by design (§5.2).

**Open.** Whether `mad serve` should also accept a single-line MADQL program as a method
(`madql-check`, `madql-apply`) so a long-lived client can use the text without spawning a
one-shot process. Recommendation: yes, but only after the one-shot verbs and the shared
engine entry point exist; it is a thin projection, not a second parser.

---

## 10. Milestones

| Milestone | Deliverable | What it unlocks |
| --- | --- | --- |
| **M1a — discovery and operation** | `version --json` additions; `inspect --json`; `describe --json`; `query --query/--json`; `refresh --json` with attempt/available and zero-row/failure distinction; `result --json`; `mad credentials add/list/remove` and `--credentials-file`; `mad layout emit` (read-only); shared engine entry points for the projected `serve` handlers | Scenarios 1 (authoring through `serve`), 3 (graph via `inspect --json`, per-source failure via `refresh --json`), and 4 (unattended run and cache read) |
| **M1b — query text** | `mad madql check/emit/apply` for existing documents (query graph only) | Scenario 2 (text query edit plus layout emit) and targeted query changes without layout loss |
| **M2 — authoring by text** | `mad create`; `mad layout check/apply`; composition verbs (`create --empty`, `import`, `compose input/outputs`); `export --query`; portable layout ids if required | The text-only pipeline of §4.1 and full one-shot composition authoring |
| **M3 — platform parity** | Native macOS CLI target on `MADHeadlessDocument`; iOS App Intent/Shortcuts adapter; conformance matrix in §8.3 | The same jobs on every platform, measured, not assumed |

M1a/M1b deliberately keep layout and composition authoring in `serve`. That is not a gap in
the job — it is the shipped authoring engine — and it avoids building a second layout surface
before the text form is designed. Splitting M1 keeps the low-risk discovery/operation work
from waiting on the graph differ that MADQL requires.

The clarified MADQL target adds a real dependency: `mad madql run` requires layout-
independent projection, a source-binding/authorization contract, and a document-free
executor. It is not M1b; M1b remains the existing-document edit. The standalone run follows
M1b, and the M1a/M1b/M2/M3 sequence is otherwise unchanged.

---

## 11. Open decisions

1. **Native macOS CLI.** Build a `macosx` target, or declare CLI parity Linux/Windows only?
   Recommendation: build it in M3, on `MADHeadlessDocument`, so `serve`'s headless-only
   operations work.
2. **iOS entry point.** App Intent, Shortcuts action, in-app runner, or none? Does the
   Viewer write documents? Recommendation: Designer-only authoring, Viewer read/run/export.
3. **Layout interchange.** Is `layout-model` JSON the interchange, or a normalized document
   with names? Recommendation: model JSON in M2; names only for cross-document portability.
4. **MADQL creation.** May a program create a document from nothing, or does creation stay a
   CLI/`serve` operation? Recommendation: creation outside MADQL core 1; the CLI allocates
   ids, MADQL edits an existing graph. `madql-spec.md` §8 keeps this open.
5. **Per-node refresh status.** Does `refresh --json` report a count per node, or only the
   root count and the failing source? Recommendation: root count plus failing source in M1a;
   per-node counts from `result --query` until the engine can report partial success.
6. **The `--credentials` argv secret.** Keep it for compatibility, deprecate it in prose, or
   remove it? Recommendation: keep, warn, and make the file the documented path.
7. **Exit codes 6 and 7.** Freeze them after the dispatcher inventory (§12). If a future
   command needs a distinct error class, it gets 8, not a renumber.
8. **Query-scoped endpoint overrides.** `--source` plus `--host`/`--port`/`--database` on a
   composition, or no overrides at all? Recommendation: the `--source` form, applied before
   the credential endpoint comparison.
9. **Standalone MADQL run.** The source-binding format and authorization, the document-free
   executor and result materialization, and saving to a `.mad` are the open choices in
   [`madql-spec.md`](madql-spec.html) §8 decisions 13–15. This draft owns the invocation,
   result envelope, and exit codes; it does not choose the binding or storage design.

---

## 12. Verification log

Run on 2026-12-03 with a binary built from `a84df882f` (engine 9.1, `MADBuildInfo`
`r5260`; `sourceDirty` was `true` at the time of the run because the draft directory was
untracked) in an **iOS Simulator** (iPhone 17, iOS 26.0). No physical iOS device, native
macOS binary, or Linux/Windows binary was run in this review.

| Check | Result |
| --- | --- |
| `mad help`, `mad version --json` | Help lists the eight commands and formats; version JSON has no `commandContractVersion` or `madqlVersions` |
| `mad inspect` on `CLI/Fixtures/London.portable.mad` | v1 container, four members, 41 sections, 25 elements |
| `mad schema` on `Samples/Reports/Chinook-Composition.mad` | Two `Sqlite 3` schemas, 11 tables each |
| `mad query` on the same composition | Prints the first source query's SQL, not the root |
| `mad serve` `create` on `Samples/Reports/chinook.sqlite3` | Created a document, imported 11 tables |
| `mad serve` `add-table` ×2, `add-link`, `set-link-type` | Query model with four active columns after the elements were added |
| `mad serve` `layout-model`, `add-element`, `set-element-content` | Added a label and three data fields; the layout model reported them |
| `mad serve` `refresh` | `rowCount` 347, `elapsed` 0.055 s |
| `mad serve` `node-result` | 347 rows, four columns |
| `mad serve` `export` `json`, `json-report`, `csv` | Wrote 59,274 / 183,691 / 17,605 bytes |
| `mad serve` `write` then one-shot `inspect`/`query` | The saved document reopens; the query shows the join |
| `mad serve` `create-empty` + `import-child` of `MySQL.employees.mad`, no credentials | Refresh failed with code 4 and `source {name, queryId, connectionString}` |
| Same, with `sourceCredentials` and no server | Refresh failed with code 4, "could not connect", same source object |
| One-shot `mad refresh` on the saved imported composition | Text error names `'employees'`; exit is the refresh failure 4 |
| `mad refresh` on `Samples/Reports/Chinook-Composition.mad` | 347 rows, exit 0 |
| `mad refresh` on `CLI/Fixtures/London.portable.mad` here | Exit 4: the SQLite file is not installed in this simulator, so this is an environment failure, not a query result |

Read from source and build records rather than executed: the Linux runtime image and
`verify-cli.sh`; the Windows `mad.exe` build and the WPF shell's `serve` use; the credential
sources and stores in `docs/developers/data-sources.md`; the staged refresh and cache
namespace in `MADHeadlessDocument.m` and `MADDocumentStore.m`; the query-graph projection
rules in `MADQueryFull.m` and `MADQueryActiveQueryFields.m`; the SQL-entry compiler and its
`sqlSourceText` write in `MADSQLQueryCompiler.m`; the layout and composition handlers in
`MADCLIServe.m`.

Not verified here: a physical iOS device (App Intents, security-scoped bookmarks, Keychain,
background limits); a native macOS CLI; the Linux and Windows binaries; live MySQL,
PostgreSQL, or SQL Server servers; concurrent writers racing on the same destination; and
scale beyond the 347-row Chinook run. The native macOS port's effort is unestimated until the
checks in §8.1 are made.

### References

- [`docs/developers/cli.md`](cli.html) — the shipped CLI guide.
- [`docs/developers/data-sources.md`](data-sources.html) — the source,
  connection, and credential contract; §3.5 is the unattended binding this draft adopts.
- [`docs/developers/build/windows.md`](build/windows.html) §6d — the
  `serve` method table and the Windows process boundary.
- [`docs/developers/sql-entry.md`](sql-entry.html) — the existing SQL parser,
  resolver, compiler, and atomic apply; the SELECT body of MADQL reuses it.
- [Composition Reports](../composition.html) — the per-node model. The query-scoped
  layout, describe, node-result, and export contract is the internal record
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — the shipped authoring
  methods; [`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — the end-to-end check.
- [`madql-spec.md`](madql-spec.html) — the query-definition language and its representability
  rules.

## Stage 2.1 corrections

An explicit save of a complete preview promotes it through the generation receipt transaction when the definition was not edited after the refresh, the preview was not capped or overridden, and a Save As does not change where a relative SQLite source resolves. The save answer gains `"promoted": true|false`; a failed publication keeps the preview and reports `promotionError`. A serve refresh may repeat or strengthen the transport policy the session opened with, but a weaker mode, a different server name or different CA content fails with `E_DENIED` before connecting. Declared SQLite decimal scale is preserved through execution and CSV/text export.

