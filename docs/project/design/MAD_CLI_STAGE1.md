# MAD CLI Stage 1 — query platform architecture

**Status:** implementation record for `feat/cli-query-platform`. Internal; not published.
**Baseline:** revision 5 intake design (2026-12-12) reconciled with `master` at
`b27065abe` and engine 9.1. The intake documents are references, not repository
content.

> **Update (2026-12-14):** Historical Stage 1 architecture record. Stage 1 and
> 1.2 have merged, and the narrow Stage 2 authoring profile (`check --for-save`,
> `madql save|emit|apply`, `layout`, `compose`, `sources`, `labels`, `diff`) is
> implemented on master via PR #111; the public stable release remains 0.8.0.
> The Stage 1 boundary below (including the deferred list and "not advertised"
> statements) is preserved as the Stage 1 scope; it is superseded where it says
> those authoring commands are not implemented. See [public CLI
> documentation](../../developers/cli.md), [Stage 1.2
> record](MAD_CLI_STAGE1_2.md), and [Stage 2 acceptance
> ledger](../registers/CLI_STAGE2_ACCEPTANCE.md). Hosted Windows CI and its
> pinned engine asset were repaired by the 2026-12-14 maintenance update; the
> platform note in §9 is historical.

This record fixes the architecture and the Stage 1 boundary. It is the durable state
for an engagement that spans several contexts. The requirement-by-requirement status
lives in [`../registers/CLI_STAGE1_COVERAGE.md`](../registers/CLI_STAGE1_COVERAGE.md).

---

## 1. Stage 1 boundary

Stage 1 makes `mad` a complete, practical, cross-platform command-line querying and
report-execution tool. It delivers:

- a native macOS `mad` built from the twelve `macosx` frameworks, alongside the
  existing Linux and Windows headless builds;
- a discoverable, registry-driven command surface with machine-readable contracts;
- secure credential profiles, bindings, one-use input and service maps;
- standalone MADQL: parse, check, plan, execute, and print/export across SQLite,
  MySQL, PostgreSQL and SQL Server sources, including local cross-source joins;
- existing-report operations: inspect, describe, query, validate, refresh, read a
  published generation, pin a generation, and export;
- professional terminal tables and the existing exporter registry unchanged;
- CLI localization infrastructure and translated resources for the six languages;
- a tested first-run demonstration and executable documentation.

**Deferred, deliberately.** Document creation and editing (`create`, `madql save`,
`madql emit`, `madql apply`, `layout`, `compose`, `sources capture/compare/apply`,
`diff`), jobs and delivery (`job`), the interactive `shell`, `mcp`, and report
label translation (`labels`) belong to Stages 2 and 3. They are enumerated in the
coverage record and are **not** advertised by `capabilities` or `contract`.

> **Superseded (2026-12-14):** On master, `create`, `madql save|emit|apply`,
> `layout`, `compose`, `sources capture|compare|check|apply`, `labels`, and
> `diff` are implemented and advertised within the narrow editing profile;
> `check --for-save` is implemented. `job`, `shell`, and `mcp` remain
> unimplemented and unadvertised. See [public CLI
> documentation](../../developers/cli.md) §3.10 and §3.12.

## 2. Layering

```
mad (CLI process)
├── Command registry / parser / help / completion / contract   CLI/Source/Core
├── Command modules                                            CLI/Source/Commands
├── Credential commands + input contract                       CLI/Source/Credentials
├── Terminal table and row writers                             CLI/Source/Output
└── Engine calls
    ├── MADQL language + executor                              MAD/Source/MADQL
    ├── MADQueryResult (typed ordered result)                  MAD/Source/MADQL
    ├── Document refresh / cache publication                   MAD (existing)
    ├── Exporters (registry, unchanged)                        MAD (existing)
    ├── Drivers and dialect quoting                            MAD* (existing)
    └── Credential index, providers, endpoint model            MADFoundation
```

The CLI contains no SQL knowledge: leaf SQL is generated with the linked driver's
`MADDatabaseSQLProtocol` (`newSafeIdentifier:`, `newSafeLiteral:`,
`identifierQuoteCharacters`), and local composition runs in SQLite through
`MADSqlite3`. The standalone executor and the document refresh both use the same
`MADDatabase` subclasses, so a dialect fix reaches both.

**Why MADQL lives in the `MAD` framework.** The language has to become the persisted
definition in Stage 2 (`madql save`/`emit`/`apply`) and must lower onto the same query
primitives. A CLI-only parser would be a second engine. The parser and executor are
therefore engine code; only rendering and the command process are CLI code.

## 3. Command architecture

One registry (`MADCLICommandRegistry`) owns every implemented command: path, operands,
options, effect, summary, examples and response schema name. The parser, `help`,
`capabilities`, `contract` and `completion` are generated from it. A command may not
be implemented anywhere else; `main.m` dispatches by registry path.

- Options accept `--name value` and `--name=value`, before or after operands; `--`
  ends option parsing; duplicate scalar options are usage errors; unknown options
  are usage errors. Every invocation is parsed by this one registry, including the
  seven shipped report verbs (Stage 1.2 removed the second dispatcher).
- `--json` writes exactly one JSON object and one LF to stdout. Diagnostics stay on
  stderr. `version --json` keeps its shipped object and gains members additively.
- Exit codes follow the rev 5 vocabulary: 0 success (including zero rows), 1 usage,
  2 input/document unreadable, 3 reserved (serve semantics), 4 connection/execution/
  cache read, 5 output/export/write, 6 validation/unsupported, 7 conflict/exclusive
  publication, 8 denied, 9 internal, 130 cancellation. Legacy invocations keep their
  shipped 0–5 meanings.
- Each command returns a `MADCommandOutcome`: exit code, optional JSON object, and
  optional machine error (`code`, `reason`, `phase`, `retryable`, `message`,
  `messageId`, source/query/span when known).

### 3.1 One dispatcher

The seven shipped commands (`inspect`, `schema`, `query`, `refresh`, `export`,
`write`, `serve`) are registry commands. Stage 1.2 removed invocation-shape
detection, the second parser and every legacy-only output, credential and
transport path; the process exit vocabulary is the rev 5 set on every argv
shape. Captured fixtures under `CLI/Tests/Fixtures/legacy/` remain historical
comparison material. The migration table is in `MAD_CLI_STAGE1_2.md`.

## 4. Standalone MADQL

### 4.1 Language

`MADQL 1;` program with `SOURCE`, `QUERY ... AS SELECT ...`, and `ROOT`. Each
source is bound by the caller through `--bindings` (JSON) or `--against DOC`.
Credentials are supplied separately; no secret is ever in the program or bindings.

Implemented core:

- leaf query (`QUERY q ON source AS ...`): one or more physical tables of that
  source, `INNER`/`LEFT`/`RIGHT`/`FULL` joins with one equality each, AND-ed
  predicates, explicit ordered outputs, optional `ORDER BY`;
- composing query (`QUERY q AS ...`): inputs are query symbols, same join and
  predicate model, outputs reference child outputs;
- `ROOT` selects the returned node; every declared query is validated, including
  nodes outside the root's closure;
- aggregate projections (`COUNT`, `SUM`, `MIN`, `MAX`, `AVG`) with `GROUP BY`,
  evaluated locally with exact decimal arithmetic (SQLite custom aggregate
  functions) after inputs are materialized. `COUNT(*)` counts rows.

Text equality in a local join or predicate is defined as exact Unicode
code-point equality (SQLite `BINARY`), independent of source collations. Join and
predicate operands must be integer, text, date/time or boolean; a decimal operand is
`E_TYPE` because SQLite cannot compare exact decimals without loss. This is a
documented language semantic, not an approximation.

Diagnostics carry the closed code set (`E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`,
`E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`,
`E_CREDENTIAL`, `E_UNREPRESENTABLE`, `E_UNSUPPORTED`, `E_LIMIT`) and a zero-based
end-exclusive UTF-8 span where available.

### 4.2 Bindings

```json
{"billing":{"driver":"mysql","host":"billing.example.com","port":3306,"database":"billing"},
 "ledger":{"driver":"postgres","host":"ledger.example.com","port":5432,"database":"ledger"},
 "local":{"driver":"sqlite3","file":"./billing.sqlite3"}}
```

Driver tokens: `sqlite3`, `mysql`, `postgres`, `sqlserver`; the stored identifiers
(`Sqlite 3`, `MySQL`, `PostgreSQL`, `TDS`) are accepted as aliases. Unknown fields,
duplicate keys, invalid ports and mixed `file`/server forms are rejected. A relative
SQLite path resolves against the bindings file, never the process directory. No
secret field is accepted.

### 4.3 Execution

1. Parse the whole program; structural checks; detect ambiguous duplicate names.
2. Resolve every source name to a binding; validate driver availability before
   connecting. Missing binding is `E_SOURCE`/exit 6 before any connection.
3. Acquire credentials for every password-bearing source before the first
   connection; a failure closes all leases and opens no database.
4. Execute each query once in dependency order. Leaf reads push projection,
   predicates and ordering to the source when semantically safe. Rows are
   materialized in an isolated temporary SQLite database (mode 0600, removed on
   every exit path). Composing queries read the materialized inputs; SQLite performs
   the join, predicate, grouping and ordering stages.
5. Return the root's ordered columns and typed rows. No report cache is written.

Limits: `--timeout-ms`, `--max-rows`, `--max-bytes`, `--max-temp-bytes`. Crossing a
limit cancels and fails without returning a success record. `--limit`/`--offset`/
`--columns` apply to the returned page only; `--limit 0` returns columns only.

### 4.4 Result contract

`MADQueryResult` carries ordered `MADQueryColumn` objects (`key`, `name`, kind,
machine type) and rows of `NSNull`, `NSNumber`, `NSString` (exact decimals and
instants), `NSData`. JSON encodes exact decimals and potentially unsafe 64-bit
integers as strings, binary as base64, instants as RFC 3339, NULL as `null`.
`rowCount` is the total when known, `returned` the page, `truncated` the flag.
NDJSON emits a schema record, row records, and a terminal end record.

## 5. Document results and generations

The existing cache is already external and staged (`beginRefreshResultWithError:`,
`publishPendingResultWithError:`) and path-keyed. Stage 1 adds a publication
manifest beside the column map:

- a `MADResultGenerationToken` (opaque, unguessable) written at commit, bound to
  the document definition fingerprint, the effective source endpoints, the execution
  options that affect rows, and the schema;
- `result --generation TOKEN` and `export --generation TOKEN` open the published
  snapshot under a consistent read handle, verify the token, and fail with
  `E_GENERATION` rather than substitute a newer publication;
- `--cached` reads the latest compatible generation and reports its timestamp;
- a failed refresh leaves the prior manifest and rows untouched; a zero-row success
  publishes a new generation with zero rows;
- `refresh --json` reports `attempt`, `available` and `published`.

A durable `publication-format.json` marker distinguishes a genuine release-era
cache from a modern cache whose receipt is missing. A missing receipt on a
committed modern cache, an interrupted first publication or a switched stable
map without a committed receipt fails closed; a pending transition from an
unchanged legacy publication may still be read as legacy. A refresh of unsaved
work, or with a session-only endpoint, stages its rows in a private session cache
and does not replace the saved publication (`"published": false`).

## 6. Credentials

Mirrors rev 5's "storage decision":

- **Source**: portable, non-secret endpoint in the document or bindings file.
- **Profile**: random immutable ID, label, immutable normalized endpoint, transport
  settings, auth kind, current secret version, enabled flag. Index at
  `credentials-v2/index.json` under the platform configuration directory.
- **Binding**: store scope + kind + canonical path + source key -> profile ID,
  with the expected endpoint. One active binding per key.
- **Secret**: the provider stores a versioned envelope; the index never stores it.
  Providers: Apple Keychain (`kSecClassGenericPassword`, device-only,
  non-synchronizing, service namespace), Windows Credential Manager
  (`CRED_TYPE_GENERIC`, `MAD/v2/<profile>/<version>`, envelope in the blob, 2,560-byte
  check on the encoded envelope), service-map provider (read-only envelope files in
  `--credential-dir`). Linux without libsecret: no native provider, reported as
  unsupported; one-use and service maps work with no desktop session.
- **Input**: `--prompt` (controlling terminal only), `--credentials-stdin`
  (bounded JSON), `--user NAME --password-stdin`, `--credential-map PATH
  [--credential-dir DIR]`. Exactly one mode. `--non-interactive` rejects prompts and
  shells before I/O. Passwords are never accepted in argv.
- **Endpoint v1**: normalization and the `MAD-ENDPOINT-V1` length-prefixed digest
  reproduce the conformance vector in the catalog:
  `f1d2f806028b861a14ce735f43abd91c49039ff646ac98f1a9451bd9a4eeb076`.
  A digest is an aid to comparison; authority is the protected binding.

`--credentials user:pass` was removed with the legacy dispatcher; passwords are
never accepted in argv. The CLI never reconstructs a command line to launch
another process. A supplied CA is part of the endpoint identity by content
(`MAD-ENDPOINT-V2`), so a binding authorizes the exact trust anchor it recorded.

## 7. Native macOS CLI

`Mac/build.sh --cli` builds the twelve `macosx` frameworks (or reuses them) and
compiles the same `CLI/Source` tree with `xcrun clang -target arm64-apple-macos12.0`,
linking the bundled frameworks. The tool uses `MADHeadlessDocument` on every Apple
platform except the iOS Simulator developer build (which keeps `MADocument`), so the
query-scoped, headless operations behave as on Linux and Windows. The output is
`Mac/build/mad-cli/mad` with its frameworks beside it and an install mode that
copies the directory to a chosen prefix. The simulator route remains for iOS
dependency testing.

## 8. Localization

- One checked-in message registry, `CLI/Resources/Messages.json`: message ID,
  English text, translator note, and per-language variants (including plural
  categories). Machine-facing strings are never translated: command names, flags,
  MADQL keywords, JSON keys, error codes, type tags, exit codes, CSV keys.
- `MADCLILocalization` resolves `--locale` > `MAD_LOCALE` > platform UI preference >
  `en`, with exact-tag to parent fallback only. It loads `<tag>.json` catalogs from
  `MAD_CLI_MESSAGES`, the executable's `Resources`, `../share/mad/messages`, or the
  build tree, and falls back to the English text in the registry. Unsupported
  explicit tags fail before work.
- Languages: en, zh-Hans, ja, pt-BR, de, es. Help, diagnostics, prompts and table
  headings use the registry; report presentation flags (`--report-locale`,
  `--labels`, `--time-zone`) are rejected where the renderer does not support them
  and are not advertised as complete. Report translation belongs to Stage 2.
- Human table cell formatting may localize amounts; machine CSV stays invariant.

## 9. Verification

| Layer | Test |
|---|---|
| MADQL grammar/semantics | XCTest in `MAD/MADTests/MADQL*Tests.m`; negative corpus, span assertions, decimal/NULL/join/aggregation vectors |
| Executor | SQLite fixtures generated per test; live MySQL/PostgreSQL/SQL Server suites skip when unreachable |
| Credential model | Fake provider + endpoint conformance vector; fault injection for index write, envelope digest, rotation, disabled/deleted profiles |
| Credential providers | Keychain integration on macOS (isolated service namespace, synthetic values); the Windows provider is compiled and the synthetic lifecycle script is `CLI/Tests/run-credential-tests.sh` (its write path requires an interactive logon; see the Windows handoff) |
| CLI process | `CLI/Tests/run-cli-tests.sh` (native macOS, installed prefix, Windows Git Bash) and `Linux/verify-cli.sh`; every documented example executed through the real dispatcher |
| Migration | The seven shipped commands keep their names and useful syntax but share the registry's validation, exit vocabulary, credential and transport policy; captured legacy argv/stdout/exit fixtures remain historical material (`MAD_CLI_STAGE1_2.md`) |
| Exporters | Byte/structural fixtures for all seven formats, plus a linked test eighth exporter discovered and invoked with no command edits |
| Localization | Every catalogued message ID present in all six catalogs; placeholder parity; `--locale` matrix over help/errors/table; uncatalogued diagnostics remain invariant English |
| Platforms | macOS native (run), Linux (CI `--test` and `--verify`), Windows native engine/CLI on the workstation; hosted Windows CI exercises the pinned release asset, not the source build |

> **Platform note (2026-12-14):** The hosted Windows CI pinned-asset behavior
> described in the row above is historical; Windows CI and its engine asset pin
> were repaired by the 2026-12-14 maintenance update (see
> `.github/workflows/windows.yml` and `docs/project/build/DEVELOPER.md`
> §"The Windows engine asset"). Native Windows verification remains source-built.
