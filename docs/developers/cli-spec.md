---
layout: default
title: "The `mad` command interface (draft)"
description: "The design record and milestone status for the headless `mad` command contract: discovery, scenarios, layout, credentials, and platform feasibility."
---

# The `mad` command interface (draft)

**Status (master, 2026-12-16).** Current master (after the v0.8.0 release) implements CLI
Stage 1, Stage 2 and Stage 3C, including the registry-backed command surface, credentials
and generation pins, standalone MADQL (`run`/`check`/`plan` and the `madql` aliases),
modern revision-5 MADQL document persistence and authoring (`madql save`/`emit`/`apply`
and `check --for-save`), container capability `madql-definition`, typed document
parameters on `refresh`/`export`, and receipt version 2 parameter identity. The legacy
`MADQL 1;` editing profile remains the narrow existing-document boundary. Jobs, the shell
and MCP remain Stage 3; the iOS adapter remains proposed. The latest public stable release,
**v0.8.0** (tag `v0.8.0`, engine 9.1 r5164), predates these Stage 1/2/3C additions and
MADQL: it ships the original eight commands (`inspect`, `schema`, `query`, `refresh`,
`export`, `write`, `serve`, `version`) and `serve`'s composition protocol, but not the
Stage 1/2 commands, MADQL, one-shot authoring or the native macOS CLI. The shipped command
surface, options and output are documented in [`cli.md`](cli.html); the MADQL language,
revision-5 persistence and legacy boundary are in [`madql-spec.md`](madql-spec.html). The
table below records milestone status on master; the proposal text that follows is retained
as the design record, with superseded statements marked inline.

| Milestone | Status | What ships on master |
|---|---|---|
| M1a discovery and operation | **Shipped** | `version` additions, `inspect`/`describe`/`query`/`refresh`/`result` JSON, credentials, `result` and generation pins |
| M1b standalone MADQL | **Shipped** | `run`/`check`/`plan` (`madql` aliases), `sources list/show/test/schema`, `demo`; candidate-2 grammar and typed parameters |
| M1b existing-document query text | **Shipped** | `madql emit`, `madql apply`, `madql save`, `check --for-save`; modern revision-5 persistence and legacy narrow editing profile (see [`cli.md`](cli.html) §3.12) |
| M2 authoring by text | **Shipped** | `create`, `madql save/emit/apply`, `layout emit/init/check/apply/verify/preview/kinds`, `labels extract/check`, `sources capture/compare/check/apply`, `diff`, `compose init/check/build` |
| M3 native macOS CLI | **Shipped** | `Mac/build.sh --cli`, `--install-cli DIR`, the binary in `MAD Designer.app` |
| M3 iOS adapter | Proposed | App Intent / Shortcuts document action (Stage 3 or later) |
| Credentials | **Shipped** | profiles, bindings, Keychain, Credential Manager, Secret Service (Linux), service maps, one-use input, endpoint pinning; plaintext `--credentials USER:PASS` removed on master |
| Generations | **Shipped** | `generation.json` receipt versions 1/2, `--generation`, `--cached`, `--max-age-seconds`; parameter declaration digest and keyed value fingerprint for parameterized MADQL documents |
| Refresh endpoint overrides | **Shipped** | `--source`/`--host`/`--port`/`--database` describe one disposable connection; `--param`/`--params` bind declared parameters on modern MADQL documents; saved credentials still fail closed on an endpoint mismatch |
| Layout, composition, jobs, shell, MCP | **Partly shipped** | `layout`, `compose`, `labels`, `sources` and `diff` ship; `job`, `shell` and `mcp` are Stage 3 |

**Stage 3C (implemented on master).** Modern candidate-2 MADQL programs persist at store
revision 5 with normalized `RptqMADQL*` tables, verified canonical text/digest and stable
bridge identities; repositories containing them declare container 1.1 capabilities
`madql-definition` and `query-composition`. `madql save|emit|apply`, `check --for-save`,
document `refresh`/`export` parameters, and the `describe`/`query`/`validate` MADQL
branches are implemented. The legacy `MADQL 1;` editing profile is unchanged and remains
the narrow boundary. Parameterized generations use receipt version 2; publication and
pinned/cached reads verify the declaration digest and keyed HMAC value fingerprint without
storing plaintext runtime values.

The measurements in §1, §8 and §12 describe the pre-Stage-1 baseline (`a84df882f`), whose
`CLI/Source` is identical to the stable `v0.8.0` tag. Where they say that no native macOS
CLI, no standalone MADQL run, no JSON output or no one-shot authoring exists, the status
table above, the inline superseded notes and [`cli.md`](cli.html) supersede them. The
proposal text is not rewritten.

Every claim below is marked **Shipped**, **Proposed**, or **Open**; inline **Superseded**
notes mark original proposal text that current master implemented differently or later
than predicted, and **Baseline** labels mark pre-Stage-1 evidence.

- **Shipped** means the current master source or a run of a current master binary does it.
  Unless stated otherwise it does not describe the stable `v0.8.0` release, which predates
  Stage 1 and Stage 2.
- **Proposed** is a requirement this draft would impose on a named milestone (§10; usually
  the first usable release). Unless marked superseded, it is not implemented on current
  master or in any release (for example Stage 3 jobs, shell and MCP, and the iOS adapter).
- **Open** is a product or design decision the maintainer must make; entries record where
  current master resolved the decision.
- **Superseded** marks historical proposal text kept for the design record; the note states
  what current master implements instead (and, where relevant, what the stable `v0.8.0`
  release still does).

The interface is measured against the jobs a headless caller must finish: a script or a
build job that opens, edits, runs, and inspects a report without the app. That premise does
not change the shipped commands; it sets the jobs the interface is measured against.

---

**Stage 3D additions.** Documents that use compound queries (`UNION`, `UNION ALL`, `INTERSECT`, `EXCEPT`), scalar functions, `CAST` or `%` write language version 2 and declare `madql-extended` (listed by `mad capabilities`); baseline programs remain language version 1 with `madql-definition`. `mad credentials template DOC` derives the same source identifiers used by document refresh (including the stored MADQL source symbols) and accepts explicit `--transport`, `--server-name`, `--trust` and `--ca` options like `credentials add`. Invocation-level transport or endpoint overrides on `mad refresh` remain session-only and never publish a generation.

## 1. What exists today

**Historical baseline.** Sections §1, §8 and §12 record the eight-command CLI measured at
`a84df882f`; that commit's `CLI/Source` matches the stable `v0.8.0` tag. Current master's
registry-backed surface is documented in [`cli.md`](cli.html); statements below that no
JSON output, native macOS CLI, standalone MADQL run or one-shot authoring exists are
superseded by the status table above.

### 1.1 The one-shot binary

At the baseline `mad <command> [options] <document.mad>` dispatched eight commands
([`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m),
`MADCLI.m`). The command was the first positional argument; the second was the document.
Options were accepted before or after the command, a `--name=value` spelling was accepted,
and every unknown `--` option was a usage error (`MADCLI.m:118-252` at the baseline).
Current master parses commands through the registry in
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m);
the longest registered path is the command, options take `--name value` or `--name=value`,
`--` ends options, repeated scalar options are errors, and `--json` selects the envelope
in §5.3.

| Command | **Baseline** behaviour (`a84df882f`, same CLI source as `v0.8.0`) | Machine output then |
| --- | --- | --- |
| `inspect` | Reads the container only: format, members, generator, store, WAL, thumbnail, section/element counts, cache footprint. | Text only. |
| `schema` | Prints the captured schema of every `RptqDatabase` in the document, offline. A composition prints each source's schema in turn. | Text only. |
| `query` | Prints the SQL the document's `mainQuery` generates. On a composition this resolves the default source query, not the composed root (§1.4). | Text only. |
| `refresh` | Opens, connects, runs the (composed or ordinary) refresh, stages a result and publishes it. | A summary on stderr; exit 4 on any refresh failure. |
| `export` | Refreshes the document, then writes the selected format through `MADReportExporterRegistry`. | Bytes to stdout or `--out`; exit 4 if the refresh fails, 5 if the export fails. |
| `write` | Re-opens the document headlessly and writes it as a `.mad` copy. It does not edit. | A summary on stderr; exit 5 on failure. |
| `serve` | The newline-delimited JSON process described in §1.3. It was the only authoring surface at the baseline. | One JSON response per request on stdout. |
| `version` | Prints the engine identity; `--json` prints `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty`, and `capabilities`. | JSON with `--json`. |

**On current master (Stage 2):** every command is a registry entry with the global options,
JSON envelope and exit vocabulary in §5.2; `inspect`, `schema`, `describe`, `query`,
`validate`, `refresh`, `result`, `export` and `write` all support `--json`; `describe` and
`inspect --json` expose the graph and outputs; node selection uses a second `NODE` operand
or `--query`/`--root`; `query` reports `mode` (`refresh` or `preview`); `refresh --json`
reports `attempt` and `available`; `result` and `export --cached`/`--generation` read the
published cache offline; `version --json` adds `appVersion`, `commandContractVersion` 2,
`madqlVersions` `[1]` and the Stage 1/2 capability tokens. `serve` is no longer the only
authoring surface; one-shot authoring commands are documented in [`cli.md`](cli.html) §3.10.

**Data order versus rendered order.** A data result — `node-result`, CSV, JSON, and the
`mad result` read — is in the query's compiled column-alias order
(`MADQuerySelectExpressionActiveFields.m`), because that same order is the generated SQL
and the row-cache schema. A rendered report follows the layout's element order instead. The
two are independent and need not agree: the Sales fixture's data rows are
`amount, id, label` while its rendered table is `id, label, amount`. This is the shipped
contract, recorded in `CLI/Tests/run-sales-first-report-tests.sh`. Standalone `mad run`
follows its explicit output order, and `madql save` generates its default table layout in
that order. **Stage 3C update:** a modern revision-5 document persists explicit ordered
public outputs, so its result columns follow the written projection order; a legacy
`MADQL 1;` saved leaf remains `amount, id, label` as its compiled active-field order while
its generated layout is `id, label, amount`.

At the baseline the exit codes were [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h): 0 success,
1 usage, 2 unreadable document, 3 database unreachable (serve's connection methods only),
4 one-shot refresh/query failure, 5 export or write failure. The one-shot `refresh` reported
*every* refresh failure as 4, including a missing credential and an unreachable server
(`CLI/Source/MADCLIRefresh.m` at `v0.8.0`); code 3 was not used by the one-shot path.
**Superseded on master:** the registry dispatcher uses the wider exit vocabulary in
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h):
0–9, 10 for `diff --exit-code`, and 130 for cancellation (§5.2). Codes 6, 7 and 8 are
assigned, not reserved. `serve` keeps its baseline 0–5 error codes in its JSON error
objects.

At the baseline `mad export` always refreshed first, so there was no way to render the
previous published cache without contacting the source (`CLI/Source/MADCLIExport.m` at
`v0.8.0`). That mattered in §4.4. **Superseded on master:** `mad export --cached` and
`--generation` render the published cache without connecting, and `mad result` reads it
offline; the exporter lookup now lives in
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m).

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

### 1.3 `mad serve` is the shipped session interface

`mad serve` reads one JSON request per line and writes one response per line. It is the
contract the Windows WPF shell uses; [`docs/developers/build/windows.md`](build/windows.html)
§6d records the wire shape and the method table, and
[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) exercises it end to end. The
methods fall into seven groups (the recovery group is a master addition; the baseline had
six):

| Group | **Shipped** methods |
| --- | --- |
| Session | `open`, `create`, `create-empty`, `shutdown`, `engine-info`, `document-info` |
| Recovery | `recovery-list`, `recovery-checkpoint`, `recovery-discard`, `recovery-close`, `recovery-recover`, `recovery-adopt` (added on master) |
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


The method constants are at [`MADCLIServe.m:129-180`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) and
the dispatcher at `MADCLIServe.m:4386-4505`. The operations behind them are the same
factories and `MADSQLQueryDocument` helpers the Mac and Windows designers call; `add-table`
mirrors `-addSchemaTableToQuery:`, `apply-sql` runs `MADSQLParser` →
`MADSQLStatementResolver` → `MADSQLQueryCompiler`, and `layout-model` reads the query-scoped
layout the Designer edits. The original draft understated that **an agent could already do
substantive authoring through the baseline `mad` binary, by speaking `serve`'s JSON.**
**Superseded on master:** the same engine operations are also reachable through one-shot
authoring commands (`create`, `madql save`/`emit`/`apply`, `layout ...`, `labels ...`,
`sources ...`, `compose ...`, `diff`), documented in [`cli.md`](cli.html) §3.10; `serve`
remains the long-lived session boundary used by the apps and adds the recovery lifecycle
and generation fields.

`mad serve` is stateful: `create` and `create-empty` write the initial document, and after
that every mutation edits the open document; nothing reaches disk again until `write`. A
caller that edits in one process and then runs a one-shot verb in another must `write`
first.

**Where each interface becomes sufficient.** At the baseline `mad serve` was sufficient for
every authoring step and the one-shot verbs were not. M1a made discovery, refresh/result,
credentials, and layout inspection sufficient from the shell without adding authoring. M1b
added the MADQL query edit. M2 added one-shot creation, layout application, and composition
conveniences. §4.1 walks the same Chinook example at each point; the milestone table is in
§10. **Superseded on master:** the M1a/M1b/M2 one-shot verbs are implemented in Stage 1/2
within the editing profile, and standalone MADQL run is implemented experimentally; `mad
serve` remains the long-lived session boundary for the apps and incremental edits. The
original milestone narrative is retained.

### 1.4 Baseline discovery and output gaps

The bullets record the baseline limits (`a84df882f` / `v0.8.0`); each closes with the
current master status:

- **Baseline:** `version --json` had no command-contract or language version. **Superseded
  on master:** `version --json` reports `commandContractVersion` 2, `madqlVersions` `[1]`,
  `appVersion` and capability tokens including `madql-standalone-1`, `madql-core-1`,
  `inspect-json`, `result`, `credentials-v2`, `row-output`, `localization` and
  `generation-pin`.
- **Baseline:** only `version` honoured `--json`; other commands accepted the flag and
  ignored it. **Superseded on master:** every command honours `--json` with the envelope in
  §5.3 except `help`, `completion` and `serve`, which reject `--json` with `E_USAGE`
  (`help` writes text, `completion` writes a script, and `serve` owns stdout for its session
  protocol), and `version`, which writes its bare identity object rather than an envelope
  (see §5.3).
- **Baseline:** `inspect` reported container counts, not the query graph, source list,
  outputs or layout. **Superseded on master:** `inspect --json` reports document type, root,
  each query with flags/name/driver/leaf endpoint/`endpointSHA256`/composing inputs/output
  keys, section/element counts and cache availability; layout is read through
  `describe`/`layout emit`.
- **Baseline:** `schema` printed source schemas but not which query used which source.
  **Superseded on master:** `schema --json` reports captured schemas, while `describe
  --json` reports a node's driver, tables, fields, columns, output keys and query metadata;
  `inspect --json` lists query membership.
- **Baseline:** `query` on a composition printed the first source query's SQL (verified on
  `Samples/Reports/Chinook-Composition.mad`); `serve`'s `query` answered `""` for a composed
  root, and neither reported the root's definition. **Superseded on master:** `query`
  accepts a node (`NODE`, `--query` or `--root`), prints a composing node's `inputs` and
  `graph` (its `sql` is empty), and reports `mode` (`refresh` or `preview`, the latter with
  `--preview`).
- **Baseline:** `refresh` had no machine-readable row count, elapsed time or failing-source
  object. **Superseded on master:** `refresh --json` reports `attempt` (`status`, `rowCount`,
  `elapsed`), `available` (`generation`, `rowCount`, `publishedAt`), `published` and, on
  failure, an error object naming the source and phase; see [`cli.md`](cli.html) §3.3.
- **Baseline:** `export` could not select a node; `serve`'s `export` could. **Superseded on
  master:** `export` accepts a node, `--cached` or `--generation` to render a published
  result without connecting, and the same session-only endpoint overrides as `refresh`.
- **Baseline:** `write` copied a document and could not save edits made by another process.
  **Current master:** `write` is still a round-trip copy and does not save another process's
  edits; one-shot edits are written to a new document by `madql apply`, `layout apply`,
  `sources apply`, `compose build` and `create` (in-place editing is not provided).

The public CLI guide, [`docs/developers/cli.md`](cli.html) §1, used to say the CLI "does not
design documents." That was false for `mad serve` even at the baseline, and is false for
current master's one-shot authoring commands; the shipped guide distinguishes the report
verbs from the authoring commands and `serve`. This draft remains the design record and
forward contract for the remaining stages.

---

## 2. What this draft changes, and what it does not

**Status note.** Current master implemented the single authoring engine, the additive
discovery members and most of the one-shot surface in Stage 1/2, but not every compatibility
detail below; inline notes state the differences and the stable `v0.8.0` release predates
these changes.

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

**Superseded / implemented on master:** the shared registry-backed dispatcher and one-shot
commands (`create`, `madql`, `layout`, `labels`, `sources`, `compose`, `diff`, credentials)
are implemented; `mad credentials` shipped as native profiles/service maps/one-use input
rather than the file-based binding sketched in §4.4. The original rule text is retained.

**Proposed, compatibility — superseded on master.** The draft kept the eight baseline
commands' permissive legacy parser and applied the strict rules in §5 to new commands only.
Stage 1/2 replaced the legacy parser with the single registry parser: all commands,
including the seven original report verbs, now reject repeated scalar options, unknown
options and missing option values as usage errors, accept `--` to end options, and report
the exit vocabulary in §5.2. They still accept `--name=value`, `--format` and `--out`
where documented (with `-o`/`-f` aliases), but plaintext `--credentials USER:PASS` was
removed on master. The stable `v0.8.0` release still has the old permissive parser.

**Proposed, additive discovery — implemented on master.** `mad version --json` reports
`commandContractVersion` 2 (the draft predicted 1), `madqlVersions` `[1]`, `appVersion` and
the capability tokens including `madql-core-1`. The JSON below is the early version-1
proposal and is retained as history; an older engine omits the members.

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

**Open — resolved on master.** In `version --json`, the existing capability array carries
language tokens (`madql-standalone-1`, `madql-core-1`) alongside `madqlVersions`;
`grammarProfiles` is emitted by `mad capabilities --json`, not by `version --json`, and lists
`standalone-1` and `document-1`; `parameters` there reports declared-parameter support. The
baseline recommendation to keep the array and add `madql-core-1` there, rather than
introducing a separate `languages` object, is what shipped. **Stage 3C:** the capability
array also carries `madql-definition` alongside `query-composition` when the build
understands revision-5 documents.

**Non-goals.** This draft does not add a second query language (MADQL is in the companion
file), a second SQL compiler (the existing `MADSQLParser` path is reused), a second layout
model (`layout-model` is the model), a credential store in the engine, or a federation
engine. It does not change the `.mad` format or store revision. **Superseded in Stage 3C:**
the `.mad` format and store revision did change for modern MADQL documents — container 1.1
with `requirements.plist` capability `madql-definition` (alongside `query-composition`),
store revision 5 with the normalized `RptqMADQL*` extension, and receipt version 2 for
parameterized publications. The original sentence is retained as the draft's scoping
statement.

---

## 3. The proposed one-shot surface

**Status note.** Most commands in this surface shipped on master in Stage 1/2 (M1a, M1b and
M2), with the differences noted below and documented in [`cli.md`](cli.html). The syntax
block is the original proposal, not the shipped option set; treat it as the design record.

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
             save  PROGRAM --out NEW.mad [--bindings FILE]          # shipped on master (experimental; editing profile)
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a; shipped on master
             check LAYOUT --against DOC [--query ID] [--json]   # M2; shipped on master
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2; shipped on master
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` and `BASE` are paths. `PROGRAM` is `-` for stdin. On `emit`, `--out -` or no `--out`
selects stdout. A path containing spaces is one argv element; the tool performs no glob
expansion.

**Shipped on master:** the M1a/M1b/M2 commands are implemented with the option sets and
envelopes in [`cli.md`](cli.html) §3.10. The syntax above is the original proposal; in
particular the shipped `create` form is `NEW (--empty | --driver TOKEN [connection])`, the
credential family uses native profiles/service maps and one-use input (no
`--credentials-file` or `--credentials USER:PASS`), and `madql save` requires `--bindings`
plus a schema snapshot or live catalog. **Stage 3C:** `madql save|emit|apply` accept modern
candidate-2 programs and persist/read/update revision-5 documents; `check --for-save`
requires `--bindings` plus `--live` or `--snapshot` and validates modern programs as well as
legacy programs; `refresh` and live `export` accept repeatable `--param NAME=JSON` and
`--params FILE` for modern MADQL documents. `result` and cached exports verify parameterized
generation receipts against the caller's effective parameter values.

`mad madql run` is the standalone workflow: it executes the program against sources bound
by the caller and returns a tabular result; no `.mad` is required. `mad madql apply` is the
existing-document editing workflow: it replaces predicates and sort in a base document
while preserving its layout, field identities and surrounding state, and refuses structural
changes (table, alias, join or output binding) with `E_UNSUPPORTED` (an incomplete leaf
projection is `E_UNREPRESENTABLE`). `--against DOC` on `run` optionally resolves source
names from a document's sources; it is not required. **Superseded on master:** `madql save`
ships as the bridge from a standalone program to a new `.mad` document; modern candidate-2
programs persist as revision-5 documents with explicit public outputs, expressions, `WITH`
relations, joins, grouping and parameters, while legacy `MADQL 1;` programs retain the
narrow editing profile. It requires `--bindings` and a schema snapshot (`--snapshot`) or
live capture, refuses unrepresentable shapes with `E_UNREPRESENTABLE` before writing, and
does not replace an existing destination (`E_CONFLICT`). The original draft treated `save`
as a future bridge; see [`cli.md`](cli.html) §3.10–3.12 and
[`madql-spec.md`](madql-spec.html).

### 3.1 What each release makes sufficient

| Interface | What it is sufficient for | Chinook example |
| --- | --- | --- |
| Today: `mad serve` | Every authoring and operation step; the one-shot verbs only read, run, and copy | Create, add tables and the join, author the label and data fields, refresh, export, save |
| Today: one-shot | `inspect`, `schema`, `query`, `refresh`, `export`, `write` | Read the saved document, refresh it, export CSV |
| M1a: one-shot discovery and operation | `inspect`/`describe`/`query`/`refresh`/`result` JSON, `layout emit`, credentials file | Discover the saved graph, refresh with a binding, read the prior result, emit the layout |
| M1b: one-shot query text (editing) | `mad madql check`/`emit`/`apply` for an existing graph | Change a predicate or join without touching the layout |
| Standalone run (shipped on master, experimental) | `mad madql run` with bindings and credentials; no `.mad` | Join billing and ledger with no report |
| M2: one-shot authoring | `mad create`, `layout check`/`apply`, composition verbs, `export --query` | Create from an empty directory, apply a query and layout, export a node |

**Status on master:** every row except the original `Today` baseline is implemented (M1a,
M1b, standalone run, M2) or partially in M3 (native macOS CLI shipped; iOS adapter
proposed). Stage 3 jobs, shell and MCP remain unimplemented. The table retains the milestone
plan.

**M1a does not add a second authoring path for layout or composition.** Those jobs already run
through `mad serve`; M1a adds discovery, refresh/result, credentials, and layout inspection.
M1b adds the MADQL query edit. M2 adds `mad create`, `mad layout apply`, and composition
conveniences. M3 adds the native macOS binary (shipped on master) and the iOS adapter (still
proposed).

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
| `mad madql save` (shipped on master, experimental) | Store write and id allocation; editing-profile lowering | Narrow profile: one table per leaf, every stored field projected, generated table layout; refuses aggregates, `GROUP BY`, multiple orderings and multi-table leaves with `E_UNREPRESENTABLE` |
| `mad layout` | `serve` `layout-model` and the nine mutations | A canonical JSON emitter; a staged, conflict-checked applier |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 and §3.5 | The binding file and endpoint verifier; no engine store |

**Superseded on master:** the mappings above are implemented in Stage 1/2 except as noted;
the "New engine work" column records what the proposal expected, not remaining work. The
legacy editing profile is shared by `madql save`, `madql emit`, `madql apply` and `check
--for-save` in [`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m).
The legacy profile is deliberately narrow: a leaf reads one table and projects every stored
field (with optional predicates and at most one ordering); a composing query joins stored
queries on equality, projects named output keys, and may have predicates and at most one
ordering. Aggregates, `GROUP BY`, multiple orderings, multi-table leaves and leaf output
aliases are refused with `E_UNREPRESENTABLE` before any byte is written. Legacy `madql
apply` replaces predicates and sort only; structural changes are refused with `E_UNSUPPORTED`
and missing field bindings with `E_BINDING`. **Stage 3C:** modern candidate-2 programs use
`MAD/Source/MADQL/MADQLDocumentPersistence`, `MADQLDocumentAuthoring` and
`MADQLDocumentRefresh` with the revision-5 store extension instead; `save` creates a
container 1.1 revision-5 document, `emit` regenerates canonical text verified against the
stored digest, and `apply` preserves layout/field identity for compatible edits. See
[`cli.md`](cli.html) §3.12 and [`madql-spec.md`](madql-spec.html).

---

## 4. Scenarios

Each scenario names the job, shows the **Baseline Shipped** sequence recorded at
`a84df882f`/`v0.8.0`, then the **Proposed** one-shot form, then the gaps recorded at the
baseline. The baseline sequences were executed where §12 says so. On current master the
M1a/M1b/M2 one-shot commands and standalone MADQL are implemented experimentally (Stage
1/2) with the editing-profile limits noted below and in [`cli.md`](cli.html); the original
proposed sequences are retained as the design record, not as a statement that they are
unimplemented. Stage 3 jobs, shell and MCP and the iOS adapter remain unimplemented.

### 4.1 From an empty directory to a finished report

**Job.** Discover a source's schema, create a report, define its query, design a basic
layout, refresh it, inspect the result, and export a finished report.

**Shipped at the baseline.** `mad serve` already completes this job. The sequence below is condensed from a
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

- The layout model (`serve` `layout-model`, or `mad layout emit`, shipped on master) gives every section and
  element with its field binding (`field`), section (`section`), frame (`x`, `y`, `w`, `h`),
  typography, and paper size. It needs no connection.
- `export --format json-report` gives the page walk:
  `report.pages[].sections[].rows[].lines[]`, with each line's `kind`, `frame`, and resolved
  `text`. It proves the fields reached the page and rendered. It refreshes, so it needs a
  reachable source or a published cache; on master `export --cached` renders the published
  cache without connecting and `mad result` (or `node-result` in-process) reads it offline.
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

**Superseded on master:** `mad describe`, `mad layout emit` and `mad create` shipped in
Stage 1/2; the M1a/M2 labels record the original plan.

**Proposed, M2.** The text-only pipeline:

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**Superseded on master:** this pipeline is implemented within the editing profile (for
example `mad create`, `mad describe`, `mad madql apply`, `mad layout apply`, `mad refresh`,
`mad export`). A program outside the editing profile (aggregates, `GROUP BY`, multiple
orderings, multi-table leaf) is refused with `E_UNREPRESENTABLE` before writing.

**Baseline gaps and master status.** (a) **Baseline:** the one-shot surface could not create
or edit. **Superseded on master** for authoring within the editing profile (`create`, `madql
save/emit/apply`, `layout init/emit/check/apply/verify/preview/kinds`, `sources ...`, `labels
...`, `compose init/check/build`, `diff`); in-place editing of the input document is still
not provided. (b) **Baseline:** `add-element` covered six kinds — static label, data field,
aggregate, image, line, barcode — and not the group-key, chart, formula, aggregate-function-
list, whitespace, or label-link kinds the document model declares
([`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)).
**Current master:** `layout kinds --json` reports create/edit/render support for
`static-label`, `line`, `data-field`, `aggregate`, `barcode`, `image` and `group-key`;
`formula`, `chart` and `label-link` are emit-only (not created, edited, previewed or
rendered), and aggregate-function-list and whitespace elements are not supported by the
interchange model; `serve` `add-element` still accepts only the six baseline kinds. (c) The
layout model v1 records an element's `row` number, but `layout apply` attaches elements to a
section's first row and exposes no rows array; adding rows to a band remains unsupported.
(d) There is still no z-order primitive beyond section placement and layout order. (e)
**Superseded on master in part:** `layout check` validates a model offline, `layout verify`
walks a published generation and reports rendering defects such as out-of-page or empty
elements, and `mad diff --scope layout` compares layouts by meaning; only `export --format
json-report` proves the rendered page walk (§7).

**First release or later.** `mad create` and `mad describe` shipped in Stage 1/2. Missing
element kinds and row authoring remain future work in the order the product needs them. A
chart element, a formula element, and a label-link element need renderer/editing contracts
and designer surfaces, not just a serve arm (group-key now renders in the layout model;
formula, chart and label-link remain emit-only). Do not claim "layout parity" until §7's
acceptance test passes.

### 4.2 Open an existing document, discover it, change one thing, and prove the rest survived

**Job.** Open a `.mad`, discover its contents and capabilities, make a targeted change,
save it, and verify that unrelated report content survived.

**Shipped at the baseline.** `mad inspect` reports the container; `mad schema` reports every source's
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

**Superseded on master:** `mad inspect --json`, `mad describe`, `mad query`, `mad result`,
`mad madql emit`/`apply` and `mad layout emit` shipped in Stage 1/2; the shipped options and
envelopes are in [`cli.md`](cli.html) §3.3 and §3.10. `madql apply --json` reports `path`,
`bytes` and `queries` rather than a detailed node/field change report; prove preservation
with `mad diff`, `madql emit`, and `layout emit` comparisons. **Stage 3C:** modern
revision-5 documents support alias and projection-order edits that preserve field/layout
identity; `madql emit` regenerates canonical text from the stored structure; and
`describe`/`query`/`validate` report `driver: "madql"` with public outputs or canonical
text.

**Proposed, M2.** `mad layout apply` makes the layout half editable by text; until then the
layout half is `serve`'s `layout-model` plus its mutations.

**Superseded on master:** `mad layout check` and `mad layout apply` shipped in Stage 2,
together with `layout init`, `layout verify`, `layout preview` and `layout kinds`.

**Baseline gaps and master status.** At the baseline there was no shipped content digest or
diff; `inspect` could not answer "what queries and outputs does this document have?";
`query` was not query-scoped one-shot; and the layout model was only available through
`serve`. **Superseded on master:** `mad diff` compares documents by meaning and `--if-match`
pins a SHA-256 digest on `apply` commands (`E_CONFLICT` on mismatch); `inspect --json`
reports the graph, `describe --json` reports tables, fields, columns and output keys, and
`query` selects a node and reports `mode`; `layout emit` writes the versioned layout model
offline. A move to a new path still creates a new cache namespace, so the revised document
has no cached rows even if the base did
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)); verification must
compare the definition, not the cache.

### 4.3 Build a composition from reports on different connections

**Job.** Build a composition from reports using different database connections, inspect its
graph and join keys, refresh it, and identify the failing source when one connection is
unavailable.

**Shipped at the baseline.** Composition authoring is `serve`'s:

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
([`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)).

**Proposed, M1a.** `mad inspect --json` must expose the same graph: document type, root,
each query's `isRoot`/`isComposing`/name/id, each leaf's driver and endpoint (never a
secret), each composing query's upstream inputs, links, and ordered outputs. `mad refresh
--json` must return the failing-source object on failure and the root's row count on
success. `mad result --query N --json` must read one node without refreshing.

**Superseded on master:** `inspect --json` reports the graph (query flags/names, leaf
endpoints with `endpointSHA256`, composing inputs, output keys, section/element counts);
`refresh --json` reports `attempt`, `available`, `published` and an error naming the failing
source; `result` selects a node and reads offline. `describe` and `query` expose node-level
definitions.

**Proposed, M2 — implemented differently on master.** Composition authoring shipped as
`mad create --empty` and the manifest family `mad compose init --input NAME=DOC... --out
MANIFEST`, `mad compose check MANIFEST`, and `mad compose build MANIFEST --out NEW` (offline
imports, joins, types and outputs); there is no `mad import` or `mad compose input/outputs`
command. See [`cli.md`](cli.html) §3.10.

**Baseline gaps and master status.** (a) At the baseline there was no one-shot composition
authoring or per-node read/export. **Superseded on master in part:** composition authoring
exists through the manifest commands `compose init/check/build` and `create --empty`, and
per-node `describe`, `query`, `result` and `export` select a node. Incremental graph edits
(`add-link`, `set-link-type`, `add-upstream`, `set-root-outputs`) remain `serve` methods;
there is no one-shot `mad import` or `mad compose input/outputs`. (b) **Superseded on
master:** `inspect --json` lists each query with its leaf driver/endpoint and composing
inputs, and `describe --query` reports a node's tables, fields, columns and output keys;
`schema` alone still prints the captured source schemas. (c) **Superseded on master:**
`mad query DOC --root` or `--query ID` prints a node's SQL or a composing node's
`inputs`/`graph` and `mode`. (d) **Superseded on master:** `refresh` and `export` accept
`--source ID`/`--source NAME` with `--host`/`--port`/`--database` for one disposable
connection; a document with several leaf sources must name one, a leaf sharing one database
definition with a sibling is refused rather than redirected, saved credential bindings still
fail closed on an endpoint mismatch, and an override is a session-only preview (`published:
false`). The baseline ambiguity in `MADCLIApplyConnectionOverrides` (`MADCLI.m:254-301` at
`v0.8.0`) is gone; see [`cli.md`](cli.html) §3.3.

### 4.4 Run a saved report unattended, and tell zero rows from failure

**Job.** Run a saved report using an established credential binding, and distinguish a
successful run with zero rows from a failed refresh that left a previous cache intact.

**Baseline shipped (stable v0.8.0).** `mad refresh report.mad --credentials user:pass`
exits 0 on success and 4 on any failure; it writes `refreshed N rows in S s` to stderr. A
zero-row success therefore prints `refreshed 0 rows` and exits 0; a failure exits 4 and
prints the error. With `--quiet`, the success summary is suppressed and the exit code is
the only signal. There was no per-source credential map on the one-shot verb, so a
composition with two independently authenticated sources could not be run unattended by
the baseline binary; `serve`'s `sourceCredentials` map could.

**On current master:** the plaintext argv `--credentials USER:PASS` was removed. Passwords
are supplied through a credential mode (`--store user` on Keychain/Credential Manager/
Secret Service, `--credential-map` with `--credential-dir`, `--prompt`,
`--credentials-stdin`, or `--password-stdin` with `--expect-endpoint`); profiles bind one
normalized endpoint and release a secret only at an exact match. `refresh --json` reports
`attempt`, `available` and `published`; `mad result` and `mad export --cached`/
`--generation` read the published cache offline without connecting. See [`cli.md`](cli.html)
§3.3–3.4.

The cache guarantee in §1.2 is real: a failed refresh leaves the previous published result
intact. At the baseline `mad export` always refreshed first, so the one-shot surface could
not render the surviving cache after a failed refresh; only `serve`'s `node-result` read the
published result without refreshing. **Superseded on master:** `mad result` and `mad export
--cached` (or `--generation`) read the published result offline, and `refresh --json`
reports both the attempt and the surviving `available` generation. Reopening a document
also loads its published cache under the same path; a copy at a new path does not.
**Stage 3C:** a modern MADQL document's live refresh accepts `--param NAME=JSON` and
`--params FILE` and validates the values before credentials or connections. A parameterized
refresh publishes receipt version 2 with `parameterDeclarationDigest` and a keyed
`parameterValueFingerprint`; `result`, `export --cached` and pinned reads verify those
identities against the caller's effective values and fail closed with `E_GENERATION` on
mismatch or missing key. No plaintext runtime parameter value is stored in the document,
cache, receipt or logs.

**Proposed, M1a — implemented on master with a different credential interface.** The
contract's guarantees (credentials outside the document, endpoint binding, fail-closed
mismatch, no secret in argv) shipped, but not the `--file FILE` credentials file or
`--credentials-file` option sketched below. Current master uses native credential profiles
and service maps (`--store user`, `--credential-map` with `--credential-dir`, and one-use
input) plus the `mad credentials` family (`status`, `add`, `list`, `check`, `remove`,
`link`, `uses`, `rotate`, `enable`, `disable`, `delete`, `template`). See
[`cli.md`](cli.html) §3.4 and [`docs/developers/data-sources.md`](data-sources.html). The
original proposal is retained:

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

The proposed file was keyed by the report's canonical absolute path and the source's query
id, and each binding recorded the normalized endpoint (driver, host, effective port,
database, and the SQL Server instance when used). A credential is released only when the
effective endpoint matches the recorded one; otherwise the refresh fails before connecting,
names the source, and prints both endpoints. The file was mode 0600 and owned by the runner.
**Superseded on master:** `--credentials USER:PASS` was removed rather than kept for
compatibility, and the service-map/native-profile interface replaced the single credentials
file; the endpoint-match and fail-closed rules remain.

`mad refresh --json` reports both the attempt and the result currently available for the
selected query:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

**Implementation note:** master's `refresh --json` envelope uses `attempt.status` `"ok"` or
`"failed"`, includes top-level `published` and `commandContractVersion`, and on failure
places the typed `error` at the top level (with the failing source); the `attempt.error`
nesting and `"succeeded"` value in the proposed examples below were not shipped. The
`attempt`/`available` distinction and the zero-row/failure behavior are implemented; the
exact shape is in [`cli.md`](cli.html) §3.3.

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

**Baseline gaps; superseded on master.** A native credential store and per-source endpoint
binding exist (profiles, Keychain/Credential Manager/Secret Service, read-only service maps),
and `mad result --query N` / `export --query N` read one node offline. There is no single
`--credentials-file` option or `mad credentials add --file FILE`; the shipped credential
contract is the one in [`cli.md`](cli.html) §3.4. `mad credentials add` still needs no
connection: it reads the stored source fields and normalizes the endpoint; changing the
endpoint invalidates the binding, and `apply --out NEW` produces a new path with no binding.

**Open — resolved on master differently.** `mad refresh` and `export` accept `--source ID`
plus `--host`/`--port`/`--database` as a one-disposable-connection preview that never
publishes or edits the document; saved credentials still pin their stored endpoint and fail
closed with `endpoint_mismatch`. Operators test a replica with one-use credentials or a
re-provisioned service map. See [`cli.md`](cli.html) §3.3.

### 4.5 Run a standalone MADQL program against configured sources

**Job.** Join two tables from different database systems that have never appeared in a
report. This is the MADQL target; it does not need a `.mad`, a report graph, or a layout.

**Shipped on master (experimental).** Standalone MADQL is implemented in Stage 1 and
shipped experimentally: `mad run` (`madql run`), `check` and `plan` parse and execute the
§0.1 program against caller-bound sources, and `mad demo` creates a local two-source
example. The original invocation proposal below is retained; shipped credentials use a
credential mode rather than `--credentials-file`.

The program is the §0.1 example in `madql-spec.md`; `billing` binds
to a MySQL source and `ledger` to PostgreSQL. The caller supplies non-secret bindings and a
separate credentials file:

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

The shipped invocation is documented in [`cli.md`](cli.html) §3.2; it uses the same
`--bindings` file plus a credential mode (`--store user`, `--credential-map` with
`--credential-dir`, `--prompt`, `--credentials-stdin`, or `--password-stdin` with
`--expect-endpoint`) rather than `--credentials-file`.

The bindings file holds only the driver and endpoint fields; credentials stay outside it and
outside the program. A missing or unverified binding is a validation failure (exit 6); a
source that cannot connect or rejects a credential is an execution failure (exit 4).
`--against report.mad` optionally resolves the names from a document's sources; the program
text does not change. **Superseded on master:** `mad madql save` ships as the bridge that stores a program in a
new `.mad` document; modern candidate-2 programs are persisted as revision-5 documents with
verified canonical text/digest and bridge identities, while legacy `MADQL 1;` programs
retain the editing profile. It requires `--bindings` plus a schema snapshot or live
capture, refuses unrepresentable programs with `E_UNREPRESENTABLE` and an existing
destination with `E_CONFLICT`, and generates a table layout. It is no longer future work;
see [`cli.md`](cli.html) §3.10–3.12 and [`madql-spec.md`](madql-spec.html). **Stage 3C:**
standalone and document `refresh`/`export` accept declared typed parameters (`--param`
`NAME=JSON`, `--params FILE`) validated before connections; parameterized documents use
generation receipt version 2 with a declaration digest and keyed HMAC value fingerprint.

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

**Implementation note:** the shipped envelope adds `commandContractVersion`, `returned`,
`truncated` and column `key`/`encoding` fields; see [`cli.md`](cli.html) §3.2 for actual
output. The shape above is the design intent (ordered columns, typed rows, row count).

`--format csv` and `--format text` write the same table; `--out` writes it to a file. The
result is a table, not a `.mad`: `apply` is the separate editing workflow, which takes
`--against BASE --out NEW` and preserves the base's layout, groups, sources, and metadata.

**Status.** This workflow and the document profiles shipped on master: standalone programs
have layout-independent projection and a document-free executor; modern candidate-2
programs persist as revision-5 documents with normalized definition rows, canonical
text/digest, stable bridge identities and typed parameters; the legacy `MADQL 1;` editing
profile remains the narrow representability subset described in [`cli.md`](cli.html) §3.12
and [`madql-spec.md`](madql-spec.html). The dependency paragraph is retained as the original
planning record; the milestone sequence in §10 is otherwise unchanged.

---

## 5. The shell and automation contract

### 5.1 Invocation

**Status on master.** The invocation rules below are implemented by the registry-backed
parser ([`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m))
for every command, including the seven original report verbs; the exception is the
compatibility note in §2 (the old permissive rules were not preserved on master). `help`
writes text, `completion` writes a script, and `serve` owns stdout for its session protocol;
all three reject `--json` with `E_USAGE`. The stable `v0.8.0` release predates
this parser.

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

**Superseded on master:** the permissive legacy parser was not kept; the single registry
parser applies the rules above (including repeated-option, missing-value and unknown-option
errors and `--`) to all commands. The stable `v0.8.0` baseline keeps the permissive legacy
parser.

### 5.2 Streams and exit status

**Shipped on master.** Results go to stdout; progress, warnings, and diagnostics go to
stderr. `--quiet` suppresses informational stderr but never an error. `--verbose` adds
detail to stderr and never to stdout. Commands do not prompt implicitly; the explicit
`--prompt` credential option reads a username and hidden password from the terminal, and
`--non-interactive` rejects prompts before any I/O. Redirected one-use input is supported.
This convention and the single parser are implemented in
[`CLI/Source/Core/MADCLIKit.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.m)
and
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m).

| Process exit | Meaning | Applies to |
| --- | --- | --- |
| 0 | Success, including a successful zero-row result | every command |
| 1 | Usage or invocation error | every command |
| 2 | Unreadable program, bindings file, base, or document; bad `.mad` container | every command |
| 3 | Reserved for `serve` method semantics; not used by a one-shot process | `serve` JSON errors |
| 4 | Source, credential, query, limit, timeout, missing result, stale generation, or generation-pin failure | refresh, export, run, result, etc. |
| 5 | Output, export, or write failure | every command with an output |
| 6 | Validation, unsupported semantics, or binding conflict | check, validate, authoring, apply |
| 7 | Conflict, including an existing destination or a stale `--if-match` | create, save, apply, `--no-clobber` |
| 8 | Denied (`E_DENIED`) | every command |
| 9 | Internal failure (`E_INTERNAL`) | every command |
| 10 | Documents differ (`diff --exit-code`) | `diff` |
| 130 | Cancelled, including SIGINT | every command |

**Superseded on master:** the draft reserved codes 6 and 7 as proposed and said the shipped
enum ended at 5. Stage 1/2 assign 6 validation, 7 conflict, 8 denied, 9 internal, 10
difference, and 130 cancelled on every invocation, including the seven original report
verbs, through
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h).
The stable `v0.8.0` release has only 0–5. `serve`'s JSON `error.code` keeps the baseline
0–5 vocabulary and its meaning (1 usage, 2 bad document, 3 database unreachable, 4
query/refresh, 5 export/write) and is a separate vocabulary from the process exits. The
command inventory is generated by the registry (`mad capabilities --json`,
`mad contract --json`), not the §12 baseline list.

### 5.3 JSON output

**Shipped on master.** With `--json`, a command writes exactly one UTF-8 JSON object
followed by a single LF to stdout and nothing else; diagnostics stay on stderr. A success
envelope merges the command's body fields:
`{"ok":true,"command":"...","commandContractVersion":2,"..."}`; a failure adds a typed
error: `{"ok":false,"command":"...","commandContractVersion":2,"error":{"code":"E_...",
"message":"...","..."}}`. The parser also emits that failure envelope for parse failures
when `--json` appears before any `--`; only the human stderr lines are written alongside.
`help` writes text, `completion` writes a script, and `serve` owns stdout for its session
protocol; all three reject `--json` with `E_USAGE`. Error objects may include
`code`, `reason`, `phase`, `message`, `messageId`, `arguments`, `retryable`, `queryId`,
`source`, `field`, `element` (the affected numeric element identifier, when a single formula or element dependency applies), `publication`, and a zero-based, end-exclusive UTF-8 span
(`startByte`/`endByte`). Secrets never appear in any output. The original proposal allowed
a pre-command failure to write stderr only; the shipped parser provides the JSON failure
envelope whenever `--json` was requested.

`version --json` is the one command whose JSON is not an `ok` envelope: it keeps its
shipped identity object and adds `appVersion`, `commandContractVersion` 2, `madqlVersions`
`[1]`, `capabilities` and the Stage 1/2 tokens.

**`check --json` (implemented on master).** `check` writes an envelope with `level`,
`documentChecks`, `diagnostics`, `warnings`, `checksPerformed` and `checksPending`; with
`--for-save` (which requires `--snapshot FILE` or `--live`, and an explicit `--bindings
FILE`) it adds `saveable`, `saveDiagnostics` and `save-profile` to `checksPerformed`. For a
modern candidate-2 program, the shared checker/binder validates against the supplied
snapshot (offline; rejects AUTH/`--live`/TLS options) or the live catalog; a program with
no bound physical source table is refused with `E_UNREPRESENTABLE` (`missing_source`) and
an invalid/unsaveable program exits 6 with `saveable: false`. For a legacy `MADQL 1;`
program the editing-profile representability check requires a captured schema (a snapshot
or live capture) and the older narrow rules apply; legacy `--param`/`--params` are refused
with `E_UNSUPPORTED`. `--live` and `--snapshot` are mutually exclusive, and snapshot mode
is offline. The original proposal's example was:

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` is `grammar`, `graph` or `document` according to what was checked; `documentChecks`
is `pending`, `passed` or `failed`. A diagnostic has `code`, `message`, optional `query`
(the query symbol) and `span` (`startByte`/`endByte`, zero-based, end-exclusive UTF-8
offsets); a document-only diagnostic omits the span. Secrets never appear in any output.

Key order is not part of the contract. Consumers parse the object, not its bytes.

### 5.4 Files, overwrite, and interruption

**Shipped.** `export` and `write` write to `--out` and may replace an existing file; on
master `export`, `result` and `write` also accept `--no-clobber`, which fails with exit 7 if
the destination exists.

**Shipped on master.** New commands never overwrite:

- `mad create DOC` fails with code 7 if `DOC` exists.
- The document and exchange outputs (`madql save`, `madql apply`, `layout init`, `layout
  apply`, `labels ...`, `sources capture/compare/check/apply`, `compose init/build`,
  `layout preview`) require the destination to be absent; in-place edit is not provided.
  A caller that wants in-place replacement writes a new file and replaces the old one
  itself. `madql apply` and `layout apply` also refuse `--out` equal to the input. The
  read-only text/model outputs `madql emit` and `layout emit` replace an existing output
  file when `--out` names one, like `export` and `write`.
- Outputs are staged beside the destination as `<destination>.tmp-<UUID>` (the `madql apply`
  internal document write uses a sibling `.mad-apply-<UUID>.mad` file), flushed, and
  published without replacement: POSIX uses exclusive `link(2)` then unlinks the staging
  name; Windows uses `MoveFileExW` without `MOVEFILE_REPLACE_EXISTING`. If a competing
  writer creates the destination first, the command fails with code 7 and leaves the
  competitor alone. The draft named `renameatx_np`/`renameat2`/`MOVEFILE_FAIL_IF_EXISTS`;
  the shipped mechanism has the same no-replace guarantee.
- On any failure or interruption before the commit point, the destination is untouched and
  the staging path is removed when the process can still run cleanup. A `SIGKILL` can leave
  the identifiable `<destination>.tmp-<UUID>` (or `.mad-apply-<UUID>.mad`/`.mad-export-<UUID>.part`,
  the latter used by `export` before its replace step) beside the destination rather than a
  half document.
- `mad madql apply` and `mad layout apply` do not refresh. The new document has no cache
  until `mad refresh` runs, because the cache is keyed by the canonical path. For a modern
  revision-5 document, apply stages the new archive, validates read-back (definition,
  canonical text/digest and bridge/layout consistency), and preserves the container 1.1
  header and requirements record; a layout-only save preserves the revision-5 extension and
  definition digest.

### 5.5 Diagnostics and stable codes

**Proposed, implemented on master with a wider vocabulary.** The draft closed a core set
for `commandContractVersion` 1: `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_UNREPRESENTABLE`, `E_INPUT`,
`E_OUTPUT`; layout adds `E_LAYOUT` and credentials add `E_CREDENTIAL` and `E_SOURCE`.
Current master uses `commandContractVersion` 2. The MADQL/checker surface
([`MAD/Source/MADQL/MADQLError.h`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQL/MADQLError.h))
defines `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`,
`E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`, `E_UNREPRESENTABLE`,
`E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT`, `E_CANCELLED` and
`E_INTERNAL`; the CLI and authoring commands also use `E_USAGE`, `E_CONFLICT`, `E_SNAPSHOT`,
`E_LAYOUT`, `E_DENIED`, `E_GENERATION`, `E_STALE`, `E_NO_RESULT`, `E_DELIVERY` and
`E_QUERY`. Adding or repurposing a diagnostic code is a contract-version change; changing a
code's meaning is breaking. The human message is for a person and may change. The code is
for a script and may not. Secrets never appear in output.

**Stage 3C diagnostic categories.** Revision-5 store integrity failures raise
`MADStoreErrorInvalidMADQLDefinition` in `MADStoreErrorDomain` with a `reason` in userInfo
(`missing_program_marker`, `missing_extension_table`, `unsupported_format_version`,
`unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`,
`contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, dangling/
cycle/bridge-mapping errors); a future store revision raises
`MADStoreErrorUnsupportedVersion`, and container capability failures use
`MADFileFormatErrorDomain` (missing/malformed/unknown required capability). CLI surfaces
report parameter failures as `E_BINDING` (`missing_parameter`, `unknown_parameter`,
`duplicate_parameter`, `invalid_parameter_binding`), `E_TYPE` (`type_mismatch`,
`null_not_allowed`) or `E_UNREPRESENTABLE` (`numeric_loss`, `integer_overflow`); modern
apply layout refusals are `E_UNREPRESENTABLE` (`removed_field_referenced`,
`incompatible_type_change`, `ambiguous_output_mapping`) with dependent element/group/
formula identifiers and an optional numeric `element` when one formula dependency applies;
formula binding/syntax/rewrite refusals are `E_UNSUPPORTED` (`formula_syntax`,
`formula_unresolved_reference`, `formula_scope_unknown`, `formula_rewrite_unrepresentable`,
`formula_rewrite_conflict`, `formula_object_missing`) carrying the affected formula
`element`; structural/source refusals are `E_UNSUPPORTED` (`source_binding_change`,
`structural_change`, `not_madql_document`); receipt/parameter-identity failures are
`E_GENERATION` and stale definition/age failures are `E_STALE`. Modern `apply` rewrites
references to renamed outputs simultaneously from each formula's original tokens in its
owning query scope, preserving token spelling, literals, comments, captions and unaffected
metadata; formula elements are emit-only and are not evaluated or rendered by this build.
SQLite cache binding is exact or refuses: non-finite floating values, negative zero in
typed floating columns (`REAL`/`NUMERIC` affinity normalizes its sign), non-integral or
out-of-range integers including unsigned overflow, malformed/out-of-range exact decimals,
unencodable text and oversized blobs fail with `E_UNREPRESENTABLE` before binding, while
embedded-NUL text, empty text, zero-byte blobs and SQL `NULL` remain distinct; a failed
refresh after earlier rows publishes nothing (`published: false`) and preserves the prior
generation. These categories do not change existing code meanings.

---

## 6. Discovery and machine-readable output

**Shipped on master (Stage 1/2/3C).** The discovery surface is:

- `mad inspect [--json]`: container facts (format, members, store, WAL, thumbnail),
  document type (`standard`/`composed`), root id, each query with
  `isRoot`/`isComposing`/name/id, each leaf's driver, non-secret endpoint and
  `endpointSHA256`, each composing query's `inputs` and `outputKeys`, section/element
  counts, and cache availability. For a revision-5 MADQL document it lists the stored
  query bridge rows. It never connects and never rewrites the archive; the layout itself is
  read through `describe`/`layout emit`.
- `mad describe [NODE] [--query ID|--root] [--json]`: driver token, `columns` (`key`,
  `name`, `table`, `type`), `tables` (name and fields), `outputKeys` and query metadata.
  Without a selection the document's default/main query is described; a leaf reports its
  own schema tables. A revision-5 MADQL document reports `driver: "madql"` and the node's
  ordered public outputs, omitting synthetic output tables. The `--query`/`--root` forms
  select a node explicitly.
- `mad query [NODE] [--query ID|--root] [--json]`: the generated SQL for a leaf (active
  fields for refresh by default, `mode: "refresh"`; the designer's 50-row preview with
  `--preview`, `mode: "preview"`), or a composing node's `inputs`, `outputKeys` and `graph`
  with an empty `sql`. For a revision-5 MADQL document it reports canonical MADQL text and
  `driver: "madql"` with the bridge graph. The selected node is reported in `query`.
- `mad result [NODE] [--query ID|--root] [--json]`: the published result (`query`, `name`,
  `rowCount`, `columns`, `rows`, `generation`) without a connection; `--summary` returns
  metadata and columns only; `--limit`, `--offset`, `--columns`, `--format`, `--out`,
  `--vertical`, `--width`, `--no-clobber`, `--generation` and `--max-age-seconds` are
  supported; an unrefreshed node is `E_NO_RESULT` (exit 4). A parameterized document's
  cached read verifies the generation receipt's declaration digest and keyed value
  fingerprint against the caller's effective values and fails closed on mismatch.
- `mad validate [DOC] [--live] [--json]`: checks document integrity; for a revision-5
  MADQL document it validates the stored definition (marker, version, digest, tree,
  bridge identities and canonical text), and `--live` binds it against the catalog.

This is enough for an agent to answer "what is in this document, what can it do, and what
did the last run produce?" without parsing prose. The shipped envelopes and options are in
[`cli.md`](cli.html) §3.3 and §3.5. The M1a label was a milestone name; the commands are
implemented.

---

## 7. Layout authoring and verification

An exported data table is not a finished report. `mad export --format json` is the data
contract; `json-report` adds the rendered structure (pages, sections in draw order, rows,
lines with kind/frame/text). A layout is correct only when the page walk produces the
intended sections, rows, and resolved text.

**Status on master.** The `serve` layout group remains; the one-shot layout interchange
shipped in Stage 1/2 as `mad layout emit|init|check|apply|verify|preview|kinds`. The
layout model is exact; details and options are in
[`cli.md`](cli.html) §3.10, and the layout model is implemented in
[`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m).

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
[`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m).
On master `layout kinds --json` reports the capabilities of each kind; `serve`
`add-element` still accepts only the six baseline kinds (`label`, `data-field`, `aggregate`,
`image`, `line`, `barcode`), not `group-key`.

**Shipped on master (M1a):** `mad layout emit DOC [--query ID|--root] [--out PATH]` writes
the versioned layout model as JSON. With no `--out` or `--out -` it writes the model to
stdout; `--json` requires `--out PATH` because the model cannot share stdout with the
envelope. It is read-only and offline: the "before" side of every layout diff and the input
to `layout check`/`apply`.

**Shipped on master (M2):** `mad layout init DOC --style table --out PATH` generates a
table model; `mad layout check LAYOUT --against DOC [NODE]` validates a model offline;
`mad layout apply LAYOUT --against DOC [NODE] --out NEW [--if-match SHA256]` replaces the
selected query's layout; `mad layout verify DOC [NODE] [--generation TOKEN]` walks a
published generation and reports rendering defects; `mad layout preview` renders typed
synthetic rows to a marked HTML preview. The shipped model is the normalized, versioned
layout model v1, not raw `serve` `layout-model` JSON, and its semantics differ from the
original proposal:

- Structural sections are matched by `type` (their ids are stable); group sections are
  recreated. Elements are replaced wholesale: `layout apply` assigns new store element
  ids, does not require a nonzero element id to exist in the base, and does not return
  allocated ids (`--json` returns `path`, `bytes` and `query`). Element field references
  use stable field keys (`alias.field` or output key), not store ids.
- An element or group absent from the model is deleted; group bands and groups are
  replaced from the model.
- A field key that does not resolve against the selected query is `E_LAYOUT` with
  diagnostic `unknown-field` (exit 6), not `E_BINDING`; the whole edit is refused and no
  destination is written. (`E_BINDING` is used by `madql apply` for program bindings.) A
  section or element referencing an undeclared section or group is likewise `E_LAYOUT`. The
  model records an element's `row` number, but `layout apply` attaches elements to the
  section's first row and exposes no rows array, so adding rows to a band is still
  unsupported.
- The edit is staged to a new document, reopened and published without replacement;
  `--if-match` pins the base SHA-256 and a mismatch is `E_CONFLICT` (exit 7). Unrelated
  queries, document metadata, captured schemas, connections and the document layout
  outside the selected query are unchanged. `layout apply` does not refresh; the new
  document has no cache until refreshed. For a revision-5 MADQL document, layout fields
  bind only to the root's public output identities; a layout-only save preserves the
  revision-5 extension, definition digest and `madql-definition` capability, and `madql
  apply` refuses removing a layout-referenced output or changing its kind/scale with the
  dependent element/group identifiers.

This is deliberately one command pair, not one command per designer control. The nine
`serve` mutations remain the interactive and incremental API; `mad layout apply` is the
declarative, diffable form.

**Acceptance on master.** `mad layout apply` a layout to a document; reopen it; `mad export
--format json-report`; assert the page walk has the intended sections, rows, frames, and
text, and that every other query's `layout-model` is byte-identical to its before-image.
`layout verify` checks rendering defects on a published generation and `mad diff --scope
layout` compares layouts by meaning; `export --format json-report` remains the full
page-walk proof.

**Open — resolved on master.** The shipped layout model is a normalized versioned JSON
(`version: 1`) whose field references use stable keys (`alias.field` or output key) while
element/section ids and the query id are store ids; the `document` block records the source
SHA-256. It is not raw `serve` `layout-model` JSON. Cross-document layout portability is
still not provided.

---

## 8. Platform feasibility

The question is not only "can a binary run?" but "can the same engine operation run?" The
engine is the shared part; the adapter is the platform work.

**Baseline evidence (pre-Stage-1).** The original review exercised an **iOS Simulator**
run (iPhone 17, iOS 26.0), not a physical device and not a native macOS binary. The Linux
and Windows findings came from checked-in source and build records
([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
[`docs/developers/build/windows.md`](build/windows.html) §6b, §6d, and the workflows); they
were not executed here. **Current master:** Stage 1 (M3) ships a native macOS CLI
(`./Mac/build.sh --cli`, installed with `--install-cli DIR`, bundled in `MAD Designer.app`)
built from the same `CLI/Source` tree on `MADHeadlessDocument`; the Linux runtime image and
Windows `mad.exe` build the Stage 2 CLI as well. The stable `v0.8.0` release predates the
native macOS CLI and all Stage 1/2 CLI additions and MADQL.

| Platform | One-shot executable | `serve` | Authoring through the engine | Credentials | Evidence and status |
| --- | --- | --- | --- | --- | --- |
| Linux | Native `mad` on PATH in the runtime image ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md), `Linux/verify-cli.sh`) | Yes | Yes: the same `MADCLIServe` and Stage 2 sources compile | Secret Service (`--store user` with libsecret-1), service maps and one-use input; no store in the document | Shipped on master; Stage 2 process suites run in `Linux/verify-cli.sh`; see [`cli.md`](cli.html) §4.2 |
| Windows | Native `mad.exe` ([`docs/developers/build/windows.md`](build/windows.html) §6b, §6d) | Yes; the WPF shell uses it | Yes; the packaged app bundles `mad.exe` and the Stage 2 CLI builds | Windows Credential Manager (`--store user`), service maps and one-use input | Shipped on master; see [`cli.md`](cli.html) §3.4 and [`docs/developers/build/windows.md`](build/windows.html) §6b, §6d |
| macOS | Native `mad` on macOS (`./Mac/build.sh --cli`, `--install-cli DIR`, bundled in `MAD Designer.app`; uses `MADHeadlessDocument`) | Yes | Yes: same `MADHeadlessDocument` path as Linux/Windows | Keychain (`--store user`), service maps and one-use input | Shipped on master (M3); stable `v0.8.0` predates it; see [`cli.md`](cli.html) §4.2 |
| iOS | No process; the sandbox has no `exec` | Not meaningful as a long-lived process | In-process engine only | Keychain prompt / in-app | No physical-device test; proposed product work (App Intent / Shortcuts adapter, Stage 3 or later) |

### 8.1 macOS

**Status on master: shipped (M3).** The twelve frameworks build for `macosx` and the native
CLI target links them against `MADHeadlessDocument`, as the Linux and Windows builds do.
`./Mac/build.sh --cli` builds `Mac/build/mad-cli/mad`, `--install-cli DIR` installs the
binary, frameworks, model and message catalog, and `MAD Designer.app` bundles the binary.
The stable `v0.8.0` release predates this port. The original draft's proposed choice —
build the native target or state that macOS authoring is an app-only feature — was resolved
by building it; the implementation and current verification are documented in
[`docs/developers/cli.md`](cli.html) §4.2 and `Mac/build.sh`.

**Original pre-port checklist (historical).** Before estimating the port, the draft listed
what had to be verified. The port subsequently addressed these; the list is retained as the
requirements the implementation met, not as current gaps:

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

**Superseded on master:** the port is implemented; treat the effort as verified by the
checked-in build and process suites, not open.

### 8.2 iOS

**Status on master: proposed, not implemented.** The app is sandboxed, has no long-lived
process, and cannot execute another binary. No physical-device iOS behavior was tested in
this review; the following is design, and the Apple evidence elsewhere in this file is
Simulator-only. A useful iOS adapter is therefore a document-scoped action, not a shell:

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
document but not write a new one. **Status on master:** unimplemented proposed product
work; the iOS app is between releases and returns in early 2027, and this adapter is M3 or
later.

### 8.3 Conformance

**Status on master.** `CLI/Tests/contract-conformance.py` verifies live JSON envelopes
against the generated schemas and parser requirements, and the macOS/Linux/Windows process
suites run the CLI tests; the full cross-platform matrix below remains a future conformance
target (Stage 3 / iOS). Stage 3C adds engine persistence coverage
(`MADQLDocumentPersistenceTests` on Apple/Linux/Windows) and CLI modern-document lifecycle
fixtures (`run-madql-document-tests.sh`, `run-modern-payroll-tests.py`); live driver parity
and physical iOS performance remain to verify. The numeric exit codes in §5.2 are already
fixed.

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
5. The command/serve inventory is generated from the registry (`mad capabilities --json`
   and `mad contract --json`); the numeric exit codes in §5.2 are assigned on master.

---

## 9. Compatibility with the shipped JSON contract

**Status on master.** `mad serve` remains the newline-delimited JSON session boundary; its
baseline methods and response shapes are retained and additive fields were added (refresh
and `node-result` report `generation`/`publishedAt`; `export` accepts a reviewed
`generation`; recovery methods and `document-info` session state exist). The proposed
`engine-info` addition is **not implemented on master**: `engine-info` returns
`protocolVersion`, engine identity and capabilities (including the recovery methods) but
not `commandContractVersion` or `madqlVersions`; one-shot callers read those from `mad
version --json`.

**Proposed.** `mad serve` is not replaced. Its methods, parameters, and responses stay
backward compatible. New members are additive. A new optional parameter is ignored by an
old caller and has a documented default for an old server. The draft proposed that
`engine-info` gain the same `commandContractVersion` and `madqlVersions` members as
`version --json`; on master that addition is still missing (see status above).

The one existing meaning that must be preserved: `serve`'s `error.code` is the CLI's
0–5 vocabulary, and a composed refresh's failure carries the `source` object. Do not
renumber it to the new process exits; the two vocabularies differ by design (§5.2). This
remains true on master.

**Open (still open on master).** Whether `mad serve` should also accept a single-line MADQL
program as a method (`madql-check`, `madql-apply`) so a long-lived client can use the text
without spawning a one-shot process. Recommendation: yes, but only after the one-shot verbs
and the shared engine entry point exist; it is a thin projection, not a second parser.
Master exposes no such serve methods; MADQL text is handled by the one-shot commands only.
**Stage 3C:** revision-5 MADQL persistence, modern authoring and document parameter
identity are not exposed as new serve methods; serve opens documents through its existing
protocol and the one-shot/native paths own modern MADQL execution.

---

## 10. Milestones

**Status on master.** M1a, M1b, M2, Stage 3C and the macOS half of M3 are implemented;
standalone MADQL and modern revision-5 document persistence/parameters ship on master, while
the legacy `MADQL 1;` editing profile remains a narrow boundary (see [`cli.md`](cli.html)
§3.12). The iOS adapter (M3) remains proposed; jobs, shell and MCP remain Stage 3. The
stable `v0.8.0` release predates M1a, M1b, M2, Stage 3C and the native macOS CLI. The table
is the original plan.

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

**Differences from the plan on master:** the credentials family shipped without
`--credentials-file` (native profiles and service maps instead); `madql save` and `check
--for-save` shipped with the M2 authoring surface and, in Stage 3C, persist modern
candidate-2 programs as revision-5 documents with container capability `madql-definition`;
`layout init/verify/preview/kinds`, `labels`, `sources` migration, `compose
init/check/build` and `diff` were also added; modern document `refresh`/`export` accept
typed parameters and publish strict receipt v2 identities.

**Historical planning note (superseded on master).** The clarified MADQL target required
layout-independent projection, a source-binding/authorization contract and a document-free
executor. Those are implemented: standalone programs use explicit outputs, a bindings file,
credential modes and a document-free executor; modern documents persist explicit public
outputs and parameters at revision 5; the legacy `MADQL 1;` editing profile remains the
narrow representable subset. The M1a/M1b/M2/M3 sequence is otherwise unchanged.

---

## 11. Open decisions

1. **Native macOS CLI.** Build a `macosx` target, or declare CLI parity Linux/Windows only?
   Recommendation: build it in M3, on `MADHeadlessDocument`, so `serve`'s headless-only
   operations work. **Resolved on master:** built and shipped (M3); the stable `v0.8.0`
   release predates it.
2. **iOS entry point.** App Intent, Shortcuts action, in-app runner, or none? Does the
   Viewer write documents? Recommendation: Designer-only authoring, Viewer read/run/export.
   **Still open on master:** proposed; no adapter implemented.
3. **Layout interchange.** Is `layout-model` JSON the interchange, or a normalized document
   with names? Recommendation: model JSON in M2; names only for cross-document portability.
   **Resolved on master:** normalized versioned layout model v1 with stable field keys and
   the source SHA-256; cross-document portability is still not provided.
4. **MADQL creation.** May a program create a document from nothing, or does creation stay a
   CLI/`serve` operation? Recommendation: creation outside MADQL core 1; the CLI allocates
   ids, MADQL edits an existing graph. `madql-spec.md` §8 keeps this open. **Status on
   master:** the language still has no create-document statement; `mad madql save` builds a
   new `.mad` from a standalone program when bindings and a schema snapshot or live catalog
   are supplied. **Stage 3C:** modern candidate-2 programs persist as revision-5 documents
   with normalized definition rows and generated table layout; legacy `MADQL 1;` programs
   remain in the narrow legacy profile.
5. **Per-node refresh status.** Does `refresh --json` report a count per node, or only the
   root count and the failing source? Recommendation: root count plus failing source in M1a;
   per-node counts from `result --query` until the engine can report partial success.
   **Status on master:** `refresh --json` reports the attempt and `available` result for the
   selected node; per-node attempt counts are not reported and `result --query` reads one
   node offline. See [`cli.md`](cli.html) §3.3.
6. **The `--credentials` argv secret.** Keep it for compatibility, deprecate it in prose, or
   remove it? Recommendation: keep, warn, and make the file the documented path. **Resolved
   on master:** `--credentials USER:PASS` was removed; use one-use stdin, prompt, OS store
   or a service map. The stable `v0.8.0` release still accepted it.
7. **Exit codes 6 and 7.** Freeze them after the dispatcher inventory (§12). If a future
   command needs a distinct error class, it gets 8, not a renumber. **Resolved on master:**
   codes 6, 7, 8, 9, 10 and 130 are assigned in `MADCLIKit.h`; see §5.2. A future command
   needing a new class gets a new code, not a renumber.
8. **Query-scoped endpoint overrides.** `--source` plus `--host`/`--port`/`--database` on a
   composition, or no overrides at all? Recommendation: the `--source` form, applied before
   the credential endpoint comparison. **Resolved on master:** `--source` (query id or leaf
   name) plus `--host`/`--port`/`--database` on `refresh`/`export` is one disposable
   connection; a multi-leaf document must name a source, saved credentials fail closed on
   endpoint mismatch, and an override never publishes. See [`cli.md`](cli.html) §3.3.
9. **Standalone MADQL run.** The source-binding format and authorization, the document-free
   executor and result materialization, and saving to a `.mad` are the open choices in
   [`madql-spec.md`](madql-spec.html) §8 decisions 13–15. This draft owns the invocation,
   result envelope, and exit codes; it does not choose the binding or storage design.
   **Status on master:** standalone `run`/`check`/`plan`, the bindings file, separate
   credential modes, the document-free executor and `madql save` are implemented.
   **Stage 3C resolution:** modern candidates persist at revision 5 with explicit outputs,
   typed parameters and stable bridge identities; the legacy `MADQL 1;` profile remains the
   narrow boundary; layout-free reports and legacy retirement remain future decisions.

---

## 12. Verification log

**Historical baseline log.** This log was run on 2026-12-03 with a binary built from
`a84df882f` (engine 9.1, `MADBuildInfo` `r5260`; `sourceDirty` was `true` at the time of
the run because the draft directory was untracked) in an **iOS Simulator** (iPhone 17, iOS
26.0). That commit's `CLI/Source` is identical to the stable `v0.8.0` tag. No physical iOS
device, native macOS binary, or Linux/Windows binary was run in this review. It is not a
verification of current master or of the Stage 1/2 commands.

Current master verification is in the checked-in process suites:
`CLI/Tests/run-cli-tests.sh`, `run-authoring-tests.sh`, `run-sales-first-report-tests.sh`,
`run-grouped-rendering-tests.sh`, `run-credential-offline-tests.sh`,
`run-secret-service-tests.sh`, `run-output-tests.sh`, `run-localization-tests.sh`,
`CLI/Tests/contract-conformance.py`, and `CLI/serve-protocol.py`; this page does not repeat
their results.

| Check (pre-Stage-1 baseline) | Result |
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
scale beyond the 347-row Chinook run. The native macOS port's effort was unestimated until
the checks in §8.1 were made; all of these are historical baseline statements, and current
platform builds and tests are described in [`cli.md`](cli.html) §4 and the platform build
pages.

### References

- [`docs/developers/cli.md`](cli.html) — the shipped CLI guide (Stage 2 and Stage 3C).
- [`docs/developers/data-sources.md`](data-sources.html) — the source,
  connection, and credential contract; master's shipped credential commands are in
  [`cli.md`](cli.html) §3.4.
- [`docs/developers/build/windows.md`](build/windows.html) §6d — the
  `serve` method table and the Windows process boundary.
- [`docs/developers/sql-entry.md`](sql-entry.html) — the existing SQL parser,
  resolver, compiler, and atomic apply; the SELECT body of MADQL reuses it.
- [Composition Reports](../composition.html) — the per-node model. The query-scoped
  layout, describe, node-result, and export contract is the internal record
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — the shipped serve
  methods; [`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — the end-to-end check.
- [`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m),
  [`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m),
  [`CLI/Source/Commands/MADCLIAuthoringCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIAuthoringCommands.m),
  [`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m)
  and
  [`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m) —
  the current registry parser, report commands, authoring commands, editing profile and
  layout interchange; [`CLI/Tests/run-authoring-tests.sh`](https://github.com/mthomason/MAD/blob/master/CLI/Tests/run-authoring-tests.sh)
  — the authoring process tests.
- [`madql-spec.md`](madql-spec.html) — the implemented candidate-2 standalone language, its
  grammar, revision-5 document persistence, typed parameters, and the legacy `MADQL 1;`
  editing boundary with its round-trip corpus.

## Stage 2.1 corrections (master)

These corrections record current master behavior; the stable `v0.8.0` release predates them.
See [`cli.md`](cli.html) §9 for the full save-promotion, transport-minimum, decimal-scale and
recovery corrections.

An explicit save of a complete preview promotes it through the generation receipt transaction when the definition was not edited after the refresh, the preview was not capped or overridden, a Save As does not change where a relative SQLite source resolves, and (for a parameterized MADQL document) the definition digest, parameter declaration digest, keyed value fingerprint and source identities match the intended saved definition and parameters. The save answer gains `"promoted": true|false`; a failed publication keeps the preview and reports `promotionError`. A serve refresh may repeat or strengthen the transport policy the session opened with, but a weaker mode, a different server name or different CA content fails with `E_DENIED` before connecting. Declared SQLite decimal scale is preserved through execution and CSV/text export.

## Stage 3C corrections (master)

These corrections record current master behavior; the stable `v0.8.0` release predates them. See [`cli.md`](cli.html) and [`madql-spec.md`](madql-spec.html) for the shipped interfaces.

Modern candidate-2 MADQL documents persist at store revision 5 (`MADStoreMADQLVersion = 5`, `MADStoreMaximumReadableVersion = 5`, `MADQLDocumentFormatVersion = 1`, `MADQLDocumentLanguageVersion = 1`) with normalized `RptqMADQL*` tables, canonical text verified by a `sha256:` digest, stable query/field bridge rows and container 1.1 capabilities `madql-definition` and `query-composition`. Revisions 2–4 remain readable and unchanged; revision-5 migration/write is transactional and reader-first, unknown capabilities and missing/malformed requirements records are refused before opening the store, and damaged definitions fail with `MADStoreErrorInvalidMADQLDefinition` without fallback. `madql save|emit|apply`, `check --for-save`, and `describe`/`query`/`validate` use this structure; the legacy `MADQL 1;` editing profile remains the narrow boundary.

Typed parameters are accepted by standalone `run`/`check`/`plan` and by modern document `refresh`/`export` (`--param NAME=JSON`, `--params FILE`), validated before credentials, connections, publication or artifact creation, and never stored in `.mad`, caches, receipts, telemetry or logs. Parameterized generations use receipt version 2 with `parameterDeclarationDigest` and the exact `parameterValueFingerprint` object `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}` computed with a per-publication-cache key stored outside documents and receipts; a missing/mismatched key, wrong receipt version, malformed fingerprint or changed parameter value fails closed with `E_GENERATION` and cannot reuse an earlier generation. Cached reads, pinned reads and session-preview promotion verify definition digest, declaration digest, value fingerprint and source identities. SQLite declared `DATE`/`DATETIME`/`MONEY` and unmarked `NUMERIC`/`DECIMAL` retain the legacy `MADDataTypeNumber` mapping; typed temporal/currency semantics require a separate versioned migration, and unsafe numeric predicates are refused.

