---
layout: default
title: "The `mad` command-line tool"
description: "Query databases and inspect, refresh, and export `.mad` reports without a UI."
---

# `mad` -- the MAD Designer Command-Line Interface

This page describes the Stage 2 and Stage 3C `mad` command-line tool on the current `master` branch (unreleased; the latest release, v0.8.0, predates it): the engine's embedding surface, and the fastest way to query a database, author or edit a `.mad` document, or exercise a report without the app. Stage 3C adds modern MADQL document persistence at store revision 5, container capability `madql-definition`, typed parameters for document `refresh`/`export`, and strict generation-receipt parameter identity; the legacy `MADQL 1;` editing boundary remains. Read the format specification first if the container and store are new to you.

The same `CLI/Source` tree builds a native macOS binary (`./Mac/build.sh --cli`), the Linux runtime image, and Windows `mad.exe`. The data path -- open the document, run the query, fill the cache, render the report -- is almost entirely free of UIKit, which is what makes the CLI portable. The binary is also bundled in `MAD Designer.app/Contents/MacOS/mad`.

---

**Stage 3D additions.** Documents that use compound queries (`UNION`, `UNION ALL`, `INTERSECT`, `EXCEPT`), scalar functions, `CAST` or `%` write language version 2 and declare `madql-extended` (listed by `mad capabilities`); baseline programs remain language version 1 with `madql-definition`. `mad credentials template DOC` derives the same source identifiers used by document refresh (including the stored MADQL source symbols) and accepts explicit `--transport`, `--server-name`, `--trust` and `--ca` options like `credentials add`. Invocation-level transport or endpoint overrides on `mad refresh` remain session-only and never publish a generation.

## 1. Scope

**Stage 2 and Stage 3C on `master`.** One binary, `mad`, with a registry-backed command surface:

- discovery and automation: `help`, `version`, `capabilities`, `contract`, `completion`, `doctor`, `formats list|show`, `locales list`;
- standalone MADQL: `run` (`madql run`), `check` (`madql check`), `plan` (`madql plan`), `sources list|show|test|schema`, and the offline `demo`; modern candidate-2 grammar with typed parameters;
- existing reports: `inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`, `export`, `write`; revision-5 MADQL documents execute through their stored definition and report driver `madql` in `describe`/`query`;
- authoring: `create`, `madql save|emit|apply` (modern revision-5 persistence and legacy `MADQL 1;`), `layout emit|init|check|apply|verify|preview|kinds`, `labels extract|check`, `sources capture|compare|check|apply`, `diff`, `compose init|check|build`;
- credentials: `credentials status|add|list|check|remove|link|uses|rotate|enable|disable|delete|template`.

Modern candidate-2 programs are saved as revision-5 documents with container capability `madql-definition` (and `query-composition`), normalized definition tables, verified canonical text/digest and stable query/field bridge identities. `madql emit` prints the regenerated canonical text; `madql apply` writes a new revision-5 document preserving layout and field identities for compatible edits and refuses structural, source-binding or layout-orphaning changes before writing. Legacy `MADQL 1;` programs continue to use the narrow existing-document editing profile.

The commands are entries in one registry (`MADCLICommandRegistry`), and `help`, `capabilities`, `contract` and `completion` are generated from it. A command that is not in the registry cannot run.

**Deferred, deliberately.** Jobs and delivery (`job check|run|status|retry`), the interactive `shell`, and `mcp` are Stage 3. They are not implemented and are not advertised by `capabilities` or `contract`.

**Also in the registry.** `mad serve` keeps its newline-delimited JSON protocol, which is the machine contract the Windows shell uses (see §3.9). It is an ordinary registry command (effect `session`), so `help`, `capabilities`, `contract` and `completion` include it; `contract serve`'s success schema is a protocol descriptor (`x-envelope: false`) rather than a command envelope because the protocol owns stdout, and `serve --json` is a usage error before any request is read.

---

## 2. Why a CLI first

| | CLI | Mac app |
|---|---|---|
| Needs a UI toolkit | no | AppKit (rewrite) or Catalyst (rejected) |
| Needs the frameworks to be portable | **yes** | yes |
| Needs the row cache to be portable | **yes** | yes |
| Needs `.mad` to be defined | **yes** | yes |
| Delivers something you asked for | yes | yes |
| Work that is thrown away if the format changes | none | the UI |

Everything the Mac application needs in order to exist -- portable frameworks, a defined file format, libraries built for more than one platform -- the CLI needs first. Doing the UI port first would be the expensive way to discover the same problems. The Mac application remains a separate decision, taken later, with the frameworks already portable.

---

## 3. Command surface

```
mad <command> [subcommand] [options] [operands]
```

The command is the longest path registered in `MADCLICommandRegistry`. Options accept `--name value` and `--name=value`, before or after operands; `--` ends option parsing; a repeated scalar option is a usage error; an unknown option is a usage error. `-o` and `-f` are accepted for `--out` and `--format`. `mad <command> --help` writes that command's help and exits 0.

Global options:

| Option | Meaning |
|---|---|
| `--json` | Write exactly one JSON object and one LF to stdout. |
| `--quiet` | Suppress informational stderr; errors still print. |
| `--verbose` | Add detail to stderr. |
| `--non-interactive` | Reject prompts and interactive input before any I/O. |
| `--locale TAG` | Select a human language: en, zh-Hans, ja, pt-BR, de, es. |
| `--color MODE` | `auto`, `always` or `never`; `NO_COLOR` is honoured. |
| `--no-color` | Same as `--color never`. |
| `--help` | Print this command's help and exit 0. |

Machine-facing text is invariant: command names, flags, MADQL keywords, JSON keys, error codes, type tags, exit codes and CSV keys do not change with `--locale`. Human help, prompts, table headings and diagnostics that carry a catalog message ID do.

### 3.1 Discovery and automation

```
$ mad help run
$ mad version --json
$ mad capabilities --json
$ mad contract run --json
$ mad completion zsh
$ mad doctor
$ mad formats list
$ mad formats show csv
$ mad locales list
$ mad demo --out trial
```

- `help [TOPIC...]` prints the general help or one command's usage, options and examples.
- `version` prints the application identity, engine version and revision, commit and command-contract line; `--json` prints `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty`, `appVersion`, `commandContractVersion`, `madqlVersions` and `capabilities` (including the container capabilities `query-composition` and `madql-definition` and feature tokens such as `madql-standalone-1`, `madql-core-1`, `inspect-json`, `result` and `generation-pin`).
- `capabilities` lists the commands with their effects, options and required options, driver tokens (with their stored identifiers), document exporters, row formats, limits, MADQL versions, grammar profiles, locales, aliases and the transport modes each driver enforces; `--json` is the machine form.
- `contract [COMMAND...]` prints a JSON Schema for each command's input, success envelope and failure envelope. The input names operands by meaning (`doc`, `program`, `shell`, ...), gives each option its JSON type and closed enum, lists required operands and options, marks mutually exclusive groups and includes the global options. The success schema requires the members that command always emits; the failure schema types the command-specific body fields that a failure still carries. `python3 CLI/Tests/contract-conformance.py` validates live envelopes against these schemas and checks that the parser enforces the declared requirements.
- `completion bash|zsh|fish|powershell` prints a completion script generated from the registry.
- `doctor [DOC]` checks the build identity, cache directory, linked drivers, exporters and message catalog; with a document it also checks that document's readiness.
- `formats list|show` distinguishes the document exporters from the row formats.
- `locales list` reports the selected catalog and every installed language.
- `demo [--out DIR]` writes two SQLite databases, a bindings file and a runnable MADQL program. Without `--out` it runs the program in a temporary directory and removes it; with `--out` the directory must not exist.

### 3.2 Run a MADQL program

`run PROGRAM` parses the whole program, checks it, connects to each source a query reads and returns the root's rows. `PROGRAM` is a path, or `-` for standard input. Source names are bound by `--bindings FILE`; `--against DOC` resolves them from a document's leaf queries instead, and the two options are mutually exclusive. When neither is given, `mad run` looks for `sources.json` beside the program.

Credentials are separate from bindings: the bindings file holds only driver and endpoint fields. Select one credential mode (§3.4): `--store user`, `--credential-map` with `--credential-dir`, `--prompt`, `--credentials-stdin`, or `--user` with `--password-stdin`. Redirected one-use input also needs `--expect-endpoint`. The CLI resolves every password-bearing source before it opens the first connection.

```
$ mad demo --out trial
Created /path/to/trial
  billing.sqlite3  ledger.sqlite3  sources.json  balance.madql
Next: cd /path/to/trial && mad run balance.madql
$ cd trial
$ mad run balance.madql
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
$ mad run balance.madql --json
{"ok":true,"command":"run","commandContractVersion":2,"columns":[{"key":"invoice_id","name":"invoice_id","type":"Integer","encoding":"number"},{"key":"total","name":"total","type":"String","encoding":"string"},{"key":"amount","name":"amount","type":"String","encoding":"string"}],"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"rowCount":3,"returned":3,"truncated":false}
$ mad run balance.madql --format csv --out balance.csv
```

`check PROGRAM` performs the grammar, symbol, reference and output checks, plus binding checks when bindings or `--against` are supplied. `plan PROGRAM` prints the execution stages and generated source SQL without reading rows. Both accept `--live`, which reads authorized catalog metadata to check physical fields and types; neither connects unless `--live` is given.

`check` also accepts `--for-save` and repeatable `--snapshot FILE` (a captured catalog snapshot for an offline check); a save check or snapshot check needs an explicit `--bindings FILE`, and `--snapshot` is mutually exclusive with `--live`. Modern candidate-2 programs use the shared parser, binder and executor: `check --for-save` validates against the provided snapshot (offline mode rejects AUTH, `--live` and TLS options) or the live catalog, adds `save-profile` to `checksPerformed`, and reports `saveable` and `saveDiagnostics`; a program with no bound physical source table is refused with `E_UNREPRESENTABLE` (`missing_source`), and a failing save-profile check exits 6. Legacy `MADQL 1;` programs keep the existing-document editing-profile behavior and reject `--param` and `--params` with `E_UNSUPPORTED`. Standalone MADQL commands accept typed runtime parameters through repeatable `--param NAME=JSON` and `--params FILE`, validated before any source connection; `mad refresh` and `mad export` accept the same options for modern MADQL documents.

Resource limits are `--timeout-ms`, `--max-rows`, `--max-bytes` and `--max-temp-bytes`; crossing one cancels the read and fails without returning a success record. `capabilities` reports the build's defaults. `--limit` and `--offset` page the returned rows, and `--columns` selects and orders output keys. For the CSV, JSON and NDJSON data formats an offset needs an explicit `ORDER BY` in the root query; use one for a stable page in every format.

The executor reads each leaf query once. A plain leaf's projection, joins, predicates and ordering are pushed to its source; an aggregate leaf reads its referenced fields and aggregates locally. Composing queries, grouping and aggregation run over an isolated temporary SQLite database (directory mode 0700, database mode 0600), which is removed on every exit path. SQLite numeric queries are lowered to the local path so declared-scale and legacy Number comparisons match local semantics. Nothing is written to a report cache, and the sources are independent reads, not one transaction: the result is not a consistent snapshot across sources. A revision-5 MADQL document refresh runs the stored definition through the same executor, validates declared parameters before credentials or connections, and publishes through the document's staged result contract.

### 3.3 Work with reports

```
$ mad inspect report.mad
$ mad inspect report.mad --json
$ mad describe report.mad --query 2 --json
$ mad query report.mad --query 2
$ mad validate report.mad
$ mad refresh report.mad --json
$ mad refresh report.mad --source 2 --host replica.example.com --json
$ mad result report.mad --limit 20
$ mad result report.mad --summary --json
$ mad export report.mad --format csv --cached --out rows.csv
$ mad write report.mad --out copy.mad --reproducible
```

- `inspect --json` reads the container and reports the composition graph, sources and cache status; a revision-5 MADQL document lists its stored query bridge rows. It never connects and never rewrites the archive. `mad inspect DOC` writes the same report as text.
- `schema` prints the captured schema of every source in the document, offline.
- `describe` lists the captured tables, fields and a query's output keys; for a revision-5 MADQL document it reports `driver: "madql"` and the node's ordered public outputs, omitting the synthetic output tables. `query` with `--query ID` or `--root` prints a node's generated SQL, a composing node's upstream graph, or for a revision-5 document its canonical MADQL text with `driver: "madql"`; with no selection it prints the main/root query.
- `validate` checks document integrity; for a revision-5 MADQL document it validates the marker, version, digest, structure, bridge identities and canonical text, and with `--live` binds the stored definition against the live catalog.
- A node is selected with the second `NODE` operand, `--query ID` (the decimal query identifier) or `--root`; the forms are mutually exclusive. With no selection, the document's main or default query is used.

`refresh` connects to the sources, runs the refresh and publishes a new result. For a modern MADQL document, `--param NAME=JSON` (repeatable) and `--params FILE` supply the declared typed parameters; values are validated against declaration name/type/precision/scale/nullability/order before credentials or connections, and missing, unknown, duplicate, mismatched or out-of-range values fail actionably. Parameter values are never written into the document, cache, receipt, telemetry or logs. `--json` reports both the attempt and the result currently available:

```
{"ok":true,"command":"refresh","commandContractVersion":2,"attempt":{"status":"ok","rowCount":275,"elapsed":0.06},"available":{"generation":"G2","rowCount":275,"publishedAt":"2026-12-12T21:53:28Z"},"published":true}
```

**Endpoint overrides.** `mad refresh` also accepts `--source ID`, `--host H`, `--port N` (1-65535) and `--database D` for one disposable connection. `--source` is a query identifier or a leaf source name and must accompany an endpoint or transport flag; a document with one leaf source may omit it, and a document with several leaf sources must name one. The override is session-only: it never edits the document and never rewrites a credential binding, and a saved profile or service-map binding still pins its stored endpoint, so it fails closed with `endpoint_mismatch`. A refresh that uses an override is a preview, not a publication: it stages its rows in a private session cache and exits without replacing the saved document's generation (`"published": false`). Pair an override with `--prompt`, `--credentials-stdin`/`--password-stdin` plus `--expect-endpoint`, or re-provision the service map for the new endpoint. A SQLite source rejects `--host`, `--port`, `--database` and the transport flags with `E_USAGE`. `mad export` accepts the same flags for its live refresh and renders the preview without publishing; `--cached` and `--generation` reject them.

**Transport.** A network source defaults to `verify-full`; there is no implicit downgrade. `--transport` accepts `verify-full`, `verify-ca`, `require`, `prefer`, `allow` or `disable`; `--server-name` names the certificate identity, `--trust system` is the only accepted trust policy, and `--ca PATH` supplies a CA bundle. MySQL and PostgreSQL enforce chain and server-name verification for `verify-full`, chain verification for `verify-ca`, and encryption for `require`. MySQL establishes the required encryption before authentication: a server without TLS is refused before the password is sent, and the post-connect cipher check remains as verification. The bundled MariaDB client cannot verify a loopback host name, so MySQL `verify-full` on `localhost`, `127.0.0.1` or `::1` returns `E_UNSUPPORTED`; `prefer` asks for TLS and accepts a server that cannot provide it, while `allow` and `disable` stay plaintext. FreeTDS db-lib cannot require encryption or verify a chain or name, so SQL Server `require`, `verify-full` and `verify-ca` return `E_UNSUPPORTED` before a password is sent; only the explicit unmanaged modes `prefer`, `allow` and `disable` connect. A `--transport` value chosen for an unmanaged test container must also be used when creating the managed binding, because it is part of the endpoint digest; a later refresh with a different value fails as `endpoint_mismatch` rather than weakening the stored profile.

A CA supplied with `--ca` (or `ca` in a bindings file) is part of the endpoint identity by content, not by path. `sources show`, a binding and a secret envelope all compare the `MAD-ENDPOINT-V2` digest, which includes the SHA-256 of the CA bundle; the same bundle at another path is the same endpoint, and a different bundle is a different endpoint. Existing system-trust fingerprints keep their exact `MAD-ENDPOINT-V1` value, so records written before this change remain valid. `--expect-endpoint` pins the CA as well and may therefore be combined with `--ca`. At connect, the MySQL and PostgreSQL drivers read the bundle again, refuse it if its content no longer matches the identity that authorized it, and give their TLS layer a private owner-only copy of the verified bytes; a replaced file therefore cannot substitute another trust anchor.

A refresh never saves the working definition. A session that has unsaved edits, or a refresh that uses a session-only endpoint, stages its rows in a private cache and leaves the saved document's publication untouched; the `published` member of the result says which happened. A clean document with no override publishes normally. The native `serve` session follows the same rule: a refresh of a dirty working definition is a preview, and an explicit `write` is the only save.

A zero-row success publishes a new generation with zero rows and exits 0. A failed refresh leaves the previous generation untouched and reports it under `available`.

`result` reads the published cache without connecting. `--summary` returns metadata and columns but no rows; `--limit`, `--offset`, `--columns`, `--format`, `--out` and `--vertical` work as on a run. An unrefreshed document is `E_NO_RESULT` with exit 4. For a parameterized MADQL document, `result` (and `export --cached`/`--generation`) accepts `--param NAME=JSON` and `--params FILE`, validates the declared parameters, and verifies the receipt's version-2 parameter identity before returning rows; omitted, invalid or mismatched values fail instead of reusing a result published for another parameter set.

`inspect --json`, `result --summary --json` and `serve` `node-result` (including full reads) add a `verification` object: `structure` is `verified`, `legacy`, `session`, `invalid`, `unavailable` or `none`; `rows` is `read` or `not-read`; and `content` is always `not-checked`. Schema or structural failures never report `available: true` or a usable `rowCount`; a failed row conversion refuses with `E_OUTPUT`. Existing output fields and command-contract version remain unchanged; content integrity is not claimed.

**Preview limits.** `--rows N` (N > 0) caps the refresh at N rows. Like an endpoint override, a limited refresh is a session preview: it reports the limited row count with `"published": false` and leaves the saved document's generation untouched. A later `result` still reads the last full publication.

**Generations.** A refresh is a publication transaction. It holds a per-document lock, snapshots the previous stable map and receipt, refreshes into staged files, copies each retained map, writes and validates `generation.json`, flushes it, and only then reports success. The receipt names the root and each non-root node generation, its publication time, the document definition fingerprint, the retained column maps and row files, and the column and source tables. Unparameterized documents emit and read receipt **version 1**; a document that declares parameters uses receipt **version 2**, adding `parameterDeclarationDigest` and `parameterValueFingerprint` under scheme `MAD-PARAM-VALUES-V1` (HMAC-SHA256 over canonical typed values and declarations, keyed by a per-publication-cache secret whose SHA-256 `keyId` is recorded; no plaintext runtime value is written anywhere). Changing a parameter value changes the fingerprint and cannot reuse or publish an earlier generation; cached reads and exports verify the declaration digest and keyed fingerprint against the caller's effective values and fail closed on mismatch. A parameterized session preview is not a verified publication of the saved document until the definition digest, declaration digest, value fingerprint and source identities all match the intended saved definition and parameters. A receipt that is present but malformed, unsupported, incomplete or inconsistent fails as `E_GENERATION`. A cache with no receipt at all is readable only when it is a genuine release-era cache: no `publication-format.json` marker and no retained generation map. A modern publication writes a durable format marker at its commit point. A modern cache whose mandatory receipt is missing, an interrupted first publication, and a cache whose stable map changed without a committed receipt all fail closed with `E_GENERATION`; a pending marker that names an unchanged legacy stable map is the one transition that may still fall back to the legacy latest-only form. After a committed publication, generation row, map and telemetry files not referenced by the current receipt or the immediately previous receipt are pruned, so a cache keeps at most two publications; a pinned read of a pruned generation fails closed with `E_GENERATION`.

If the receipt cannot be committed after the engine has written rows, the previous stable map and receipt are restored and the unreferenced generation files are removed. If that rollback itself fails, the error reports the generation that may have committed and whether rollback failed instead of claiming the refresh did not happen. Concurrent publishers serialize on the lock. A reader installs the receipt's immutable retained map, so a publish that starts after the read cannot mix its metadata with the reader's rows.

`--generation TOKEN` reads that exact publication and fails with `E_GENERATION` rather than substituting a newer one; the token must belong to the selected node, and a document whose definition changed after the publication is `E_STALE`. Retention of a generation after it leaves the current receipt is optional: a pin whose generation is no longer available fails closed. `--cached` reads the latest compatible generation and connects to nothing. `--cached` and `--generation` are mutually exclusive.

On `result`, and on `export --cached` or `export --generation`, `--max-age-seconds N` compares the current time with the receipt's publication time only -- not with the row fetch time or a file modification time -- and fails with `E_STALE` when the publication is older than N seconds. A missing receipt, or a publication time more than five minutes in the future, also fails. A cache written before the receipt existed is readable as the latest generation; a pinned read over one fails and asks for a refresh under this build.

A non-root node's rows do not survive a process restart. `result --query N` (and `export --query N --cached`) installs the node generation named by the receipt, which is why a node result requires a refresh performed by this build (legacy or Stage 1). Without a receipt only the root's latest cache is readable.

### 3.4 Credentials

```
$ mad credentials status
$ mad credentials list --bindings sources.json
$ mad credentials check --bindings sources.json
$ mad credentials template --bindings sources.json --out credentials.json
$ mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
$ printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

- `status` reports the store path, revision and provider without unlocking it.
- `add` creates one native profile and binds it to a source; it accepts the same one-use input modes as a run.
- `list` and `check` show redacted binding status and preflight every required binding without connecting. Both read a native store or a service map.
- `remove`, `link`, `uses`, `rotate`, `enable`, `disable` and `delete` manage one exact profile or binding.
- `rotate` keeps the profile's endpoint identity. A profile bound to a CA bundle needs that same bundle again with `--ca PATH`; another bundle is an `endpoint_mismatch` and the new password is not stored.
- `template` writes a disabled service map for the sources in a document or bindings file; it never contains a secret.

One credential mode is selected per command, and only one. `--store user` selects the OS user store. `--credential-map FILE` selects a service map and needs `--credential-dir DIR` or a systemd `CREDENTIALS_DIRECTORY`. `--prompt` reads a username and hidden password from the controlling terminal, `--credentials-stdin` reads one JSON `{user,password}`, and `--password-stdin` reads only the password when `--user` supplies the name. `--non-interactive` rejects `--prompt` before any I/O. Passwords are never accepted in argv.

| Provider | Selected by | Storage |
|---|---|---|
| Apple Keychain | `--store user` on macOS | generic-password items, device-only, non-synchronizing |
| Windows Credential Manager | `--store user` on Windows | `CRED_TYPE_GENERIC` under `MAD/v2/<profile>/<version>` |
| Service map | `--credential-map` | read-only secret-envelope files in the credential directory |
| Secret Service (Linux) | `--store user` on Linux built with libsecret-1 | `com.everydayapps.mad.credential` items keyed by random profile/version IDs, generic label `MAD credential` |
| No native store | `--store user` on a build without libsecret-1 | unavailable, reported with the stable reason `libsecret_absent` |

On Linux the Secret Service provider is built when `libsecret-1` is available; `-DMAD_WITH_LIBSECRET=OFF` omits it. Availability and every operation probe `org.freedesktop.secrets` without auto-starting a provider and carry a deadline. Non-interactive reads never unlock a collection. `status`, `doctor` and `capabilities` report the provider availability reason (`no_session_bus`, `provider_absent`, `timeout`, `access_denied`, `cancelled`, or `libsecret_absent` for a build without the provider); `credentials list`/`check` and protected operations report `store_locked`, `ambiguous_item`, `invalid_envelope`, `secret_too_large` and the same availability reasons. More than one matching item is `ambiguous_item`, and a test, check or lookup fails closed rather than selecting one.

The native profile records the normalized endpoint, its transport mode, server name and trusted-CA digest, and a secret version; a binding records the store scope, kind, canonical path, source key and expected endpoint. A credential is released only when the effective endpoint still matches the binding and the profile. `sources show` prints the endpoint fingerprint, and `--expect-endpoint` on redirected one-use input requires that SHA-256 digest. The digest is an aid to comparison; the protected binding is the authority.

Managed network access requires chain and server-name verification: the profile's transport fields come from trusted configuration, and a portable source cannot weaken them. A managed profile may name a CA; its SHA-256 is part of the profile's endpoint identity, so the same CA must be presented when the profile is used or the endpoint comparison fails closed. A portable source that names a CA the binding did not authorize is an `endpoint_mismatch`, not a trust extension. A driver that cannot enforce a requested mode returns `E_UNSUPPORTED`; there is no fallback to a weaker policy. Service-map secret files are opened once with no symlink following, then checked on the open descriptor for regular-file type, a single hard link, owner, private permissions and bounded size; the same handle is read. On Windows the directory and file are opened without following reparse points and their DACLs must allow reads only to the current user, SYSTEM or Administrators.

Passwords are never accepted in argv. `--credentials USER:PASS` was removed with the legacy dispatcher; use `--credentials-stdin`, `--password-stdin`, `--prompt`, `--store user` or `--credential-map`. The Windows build has no interactive prompt; use a service map or one-use input. Linux uses the session Secret Service when built with `libsecret-1` (a build without it reports `libsecret_absent`; a session with no bus reports `no_session_bus`); service maps and one-use input work with no desktop session.

### 3.5 Rows on the terminal

```
$ mad result report.mad --format csv --out rows.csv
$ mad run balance.madql --format ndjson
$ mad run balance.madql --columns total,amount --limit 2
$ mad result report.mad --vertical --limit 1
```

| Format | Writes | Rows |
|---|---|---|
| `table` | aligned terminal table; numeric columns right-aligned | first 25 by default |
| `text` | the same layout without ANSI color | first 25 by default |
| `csv` | RFC 4180, header from output keys, NULL as empty | every row in the page |
| `json` | typed result object: columns, rows, rowCount, returned, truncated | every row in the page |
| `ndjson` | schema, row and end records | every row in the page |

The table and text formats never ask the terminal for its size: the default width is 120 cells and `--width` sets another. Cells are measured in display cells, so CJK, combining marks and emoji stay aligned; an over-wide cell is truncated at a grapheme boundary with an ellipsis. NULL is the marker `NULL`, an empty string is `""`, and zero and false are `0` and `false`. A table or text page displays 25 rows unless `--limit` says otherwise; an explicit `--limit 0` shows columns only. The closing line reports the total and whether rows were shown or are available. `--vertical` writes one `key: value` block per record.

CSV, JSON and NDJSON are data formats: they carry every row in the result page and their values are invariant (exact decimals and unsafe integers as strings, binary as base64, instants as RFC 3339, NULL as null). An Integer column declares `encoding: "number"`, but a value outside the exact JSON integer range is still emitted as a string. `--format json` writes the bare result object; `--json` writes the command envelope. On `run` and `result`, combining `--json` with a non-JSON `--format` is a usage error; `export --json` writes the envelope only when the artifact has its own `--out`. Output is UTF-8, never colored unless `--color always` is given, and identical when piped.

Decimal SUM, AVG, MIN and MAX are evaluated as exact decimal arithmetic, not binary floating point. An input with more than 38 significant digits, a non-numeric value in a numeric aggregate, a result that cannot be represented exactly, or an overflow fails with `E_UNREPRESENTABLE`; a NULL input is ignored and an all-NULL group returns NULL. AVG rounds to six decimal places. Decimal ordering uses numeric comparison, so `10` sorts after `9`. PostgreSQL date, time and timestamp values are carried as the server printed them, including fractional seconds and any UTC offset; they are not converted to a calendar component or to local time.

### 3.6 JSON envelope and exit codes

With `--json`, a command writes one object and one LF to stdout. Diagnostics stay on stderr. A success envelope merges the command's body:

```
{"ok":true,"command":"validate","commandContractVersion":2,"valid":true,"diagnostics":[],"warnings":[]}
```

A failure keeps the same envelope and adds a typed error:

```
{"ok":false,"command":"check","commandContractVersion":2,"error":{"code":"E_SOURCE","phase":"check","message":"The source 'billing' has no binding.","retryable":false,"span":{"startByte":9,"endByte":16}}}
```

`version --json` is the one command whose JSON is not an `ok` envelope: it keeps its shipped identity object and gains the Stage 1 members additively. Error objects may carry `reason`, `phase`, `messageId`, `arguments`, `queryId`, `source`, `field` and a zero-based, end-exclusive UTF-8 `span` when the command knows them. Command names, codes, keys and exit statuses are stable; the human message may change.

| Exit | Meaning |
|---|---|
| 0 | Success, including a zero-row result |
| 1 | Usage or invocation error |
| 2 | Unreadable program, bindings file or document |
| 3 | Reserved for `serve` method semantics; not used by a one-shot process |
| 4 | Source, credential, query, limit, timeout, missing result, stale generation or generation-pin failure |
| 5 | Output, export or write failure |
| 6 | Validation, unsupported semantics or binding conflict |
| 7 | Conflict, including an existing destination with `--no-clobber` |
| 8 | Denied |
| 9 | Internal failure |
| 130 | Cancelled (including SIGINT) |

Every invocation, including the seven shipped report verbs, reports these exit statuses; there is no second vocabulary.

### 3.7 Export formats and `write`

`mad export` refreshes the document unless `--cached` or `--generation` selects the published result. For a modern MADQL document the live refresh path accepts `--param NAME=JSON` and `--params FILE`; `--cached`/`--generation` reads verify the receipt's parameter identity and reject a mismatch rather than reusing another parameter set. Before that refresh it resolves the format, checks availability and required options, refuses a destination that is the document, a directory, or a hard link to the document, creates the parent directory and verifies it accepts a file. A destination failure therefore leaves the prior generation untouched. It then writes through the exporter registry (§5.3): each format is a class registered with `MADReportExporterRegistry`, and the usage text names whatever the build has.

**Direct result export eligibility.** `mad export --cached`/`--generation`, `mad result` and `serve export` never refresh implicitly. A report that has never successfully executed has no exportable result: these direct exports refuse with `E_NO_RESULT` (`reason: not_refreshed`; `serve` answers exit code 5 with `reason: "not_refreshed"` and actionable Refresh guidance) before producing a payload or replacing a destination. A successful zero-row execution is a valid result and exports normally with its projected columns, headers, empty representation and rendered layout. A non-root node with no retained result refuses `E_NO_RESULT` (`serve` `reason` `node_not_refreshed`); a format that cannot export a specific node (`json-report`) keeps the node restriction (`serve` `reason` `node_unsupported`) before any missing-result check. These direct exports do not connect to sources or request credentials. `mad export` without `--cached`/`--generation` still refreshes first, as the native Viewer Export does where the application refreshes explicitly.

| Format | Writes | Where it runs |
|---|---|---|
| `pdf` | the rendered report (pages, drawn) | Apple: Core Graphics; Linux and Windows: Cairo and FreeType; says why not when the writer is absent |
| `html` | the rendered report as one HTML file, one page box per page, printed from a browser | every platform |
| `html-flow` | the rendered report as reflowable HTML, one table per section | every platform |
| `text` | the rows as a fixed-width table | every platform |
| `csv` | the rows as RFC 4180 CSV | every platform |
| `json` | the schema and the rows as JSON | every platform |
| `json-report` | `json` plus the rendered report's sections | every platform |

`--out` is optional for the Foundation formats -- absent, or `-`, writes the standard output -- and required for `pdf`. The Foundation formats write the same bytes on Apple, Linux and Windows for the same document (`Linux/README.md`; the platforms' exports of the London fixture compare equal by digest).

**The defined order.** The export's group order is part of that contract, so it is a defined order, not the platform's: text keys compare case-insensitively, then by code-point order on the UTF-8 bytes. The case fold is the simple (one-to-one) case fold of Unicode 17.0.0, held as a checked-in table (`MADStringOrderingTable` in `MADFoundation/Source/NSString+Comparison.m`, generated from the UCD's `CaseFolding.txt` status-C/S entries) -- ASCII and every Unicode pair the table maps fold; anything else, including diacritics, compares as its own code point. Because the fold sends every letter into the lowercase range, which follows every ASCII punctuation byte, a punctuation-led key (`[1997] Black Light Syndrome`) sorts before a word-led one (`Core`) -- the same place SQLite's `NOCASE` puts it. UTF-8 preserves code-point order, so the byte comparison is the code-point comparison. One comparator (`-[NSString mad_orderedCompare:]` and its C core `MADStringOrderedCompareUTF8`) drives all three sites: the cache's `LSASC` collation, the in-memory sort descriptors (`MADDataTypeSelectorForSorting`), and the report formatter's group-boundary comparison. The order is deterministic across platforms, OS releases and locales; it changed from the localized order on 2026-10-25, so exports before that date do not compare equal to exports after it.

**`json-report`** is the same schema with the rendered report as a `report` member: pages, each page's sections in draw order (type, group level, visibility), each section's rows, and each line's element kind, frame and resolved text. It is what testing and a renderer read, and it is the renderer's own structure -- the page walk with nothing drawn -- so it cannot drift from what a PDF shows. The frame is where the line sits **on the page** (the element's frame offset by its section), which is what a renderer or a browser needs. The render half is compiled on Linux and Windows now, so this format runs on all three platforms.

**`html`** is the page-shaped artifact a browser prints: one CSS page box per walked page, each element absolutely positioned at its frame, its resolved text in the element's own font, size, weight, slant, decoration and alignment. The line-break rule is the renderer's (`NSLineBreakByTruncatingTail` -> `white-space: pre; overflow: hidden; text-overflow: ellipsis`). It is one UTF-8 file with an embedded style block and no script. **`html-flow`** is the same report with the pages dropped: a `<section>` per report section, a `<table>` per section, a `<td>` per element, page furniture emitted once, and a generated class per distinct element style. It is a reading view; `json` is the data contract. Neither carries colours (the store's colour columns have no reader on any platform today) or images on Linux and Windows (the Apple path draws them from `UIImage`; a headless export places the empty box).

Rendering to PDF goes through `MADPrintPageRenderer` on Apple; the share-sheet wrapper `MADActivityItemProviderPdf` is its other caller, and `MADActivityItemProviderDelegate.h` is the protocol it talks to. All three live in the `MAD` framework rather than the app. The headless writer is `MADReportExporterPDFCairo`, which draws the same walked pages with Cairo and FreeType from the bundled Liberation faces.

**Exact values (`--exact`).** `mad export --format json|json-report --exact` writes the additive `mad.report/2` contract: every column declares an `encoding` (`decimal-string`, `integer`, `number`, `boolean`, `base64`, `string`); exact decimals are canonical invariant strings at their declared scale; integers outside ±9007199254740991 (the contiguous safe-integer range: ±2^53 is individually exact but outside it, so it is quoted too; signed 64-bit extremes are included) are canonical strings while safe integers remain JSON numbers; binary is base64 (empty blob `""`, SQL NULL `null`); booleans are JSON booleans; and text is never reinterpreted as a number. Formats without exact support are refused with `E_UNSUPPORTED` before writing. Without `--exact`, legacy `mad.report/1` bytes are unchanged, so existing consumers keep working. `mad serve` negotiates the same exact values through its `exact-values` capability; `node-result` and `export` accept an optional boolean `exact`, and an exact node result adds `valueEncoding: "exact"` plus per-column `encoding`.

### 3.7.1 `mad write <doc.mad> --out <copy.mad>`

Writes the document out as a `.mad` -- a *copy*: the guts directory the document was read into, archived again with the v1 header.  It does not edit the document it read,
and the CLI still does not design documents (§1); what this verb is for is the
byte-identity requirement -- the same document written on two platforms must be the
same file -- and §6.1's round-trip fixture, which needs a writer a script can run.

```
$ mad write London.portable.mad --out copy.mad --reproducible
wrote /tmp/copy.mad (16261 bytes, reproducible)
```

`--reproducible` pins what the clock and the filesystem would otherwise stamp into the
archive: a fixed modification time (2001-01-12T00:00:00Z, the instant the PDF export
pins its dates to), owner and group 0, and a sorted member walk
(`MADArchiveManager.reproducible`).  Without it an ordinary save is written, with the
members' real metadata.  The document is opened headlessly on both platforms
(`MADHeadlessDocument`), so the two sides of the comparison run the same writer, and
the same document writes the same bytes there (16,261 bytes on the London fixture,
`Linux/README.md`).

### 3.8 Localization

The CLI ships a message registry, `CLI/Resources/Messages.json`, with an ID, English text, translator note and per-language variants for every catalogued human-facing string. Diagnostic detail without a catalog entry falls back to English; machines identify it by the stable error code and `messageId`. `--locale` wins over `MAD_LOCALE`, which wins over the platform preference, then `en`; an exact tag falls back only to a supported parent. A catalog is loaded from `MAD_CLI_MESSAGES`, the executable's `Resources` directory, `../share/mad/messages`, or the build tree, and the English registry text is the last fallback. An explicitly unsupported tag fails before work. `locales list` reports what is installed. Report presentation flags (`--report-locale`, `--labels`, `--time-zone`) select the report language, a checked label catalog and the presentation zone; `export` applies them to the pinned generation it renders.

### 3.9 One dispatcher and `serve`

Every command, including the seven shipped report verbs, is parsed and validated by the same registry. There is no invocation-shape detection, second parser, legacy output path or compatibility-specific credential or transport rule. `mad refresh DOC`, `mad refresh DOC --json`, an alias and a script's spelling all reach the same operation, the same validation and the same credential and transport policy; only the presentation differs. The removed legacy spellings and their replacements are listed in the migration table in the repository's internal Stage 1.2 design record.

`version --json` keeps its shipped identity object and gains members. `serve` is an ordinary registry command: it reads one JSON request per line and writes one response per line, and it is the process boundary the Windows WPF shell uses. It owns standard output for its whole run, so `--json` is a usage error. Its `open` and `refresh` requests accept an optional `transport`, `serverName`, `trust` and `ca`; when supplied, the policy applies to every network source for the session, and a document that cannot enforce it is refused. Without one, the driver's documented default (prefer) applies and the native app owns the choice; the one-shot `refresh`/`export` surface defaults to `verify-full`. It is documented in [the Windows build record](build/windows.html) §6d.

### 3.10 Authoring, editing and composition

```
$ mad create report.mad --driver sqlite3 --file data.sqlite3
$ mad create empty.mad --empty
$ mad madql save program.madql --out report.mad --bindings sources.json
$ mad madql emit report.mad
$ mad layout init report.mad --style table --out layout.json
$ mad layout check layout.json --against report.mad --json
$ mad layout apply layout.json --against report.mad --out edited.mad --if-match SHA256
$ mad layout preview report.mad --fixture rows.json --out preview.html
$ mad sources capture --bindings sources.json --source report --out catalog.json
$ mad sources compare report.mad --source report --bindings sources.json --snapshot catalog.json --out plan.json
$ mad sources check plan.json --against report.mad --bindings sources.json --snapshot catalog.json
$ mad sources apply plan.json --against report.mad --bindings sources.json --snapshot catalog.json --out migrated.mad
$ mad labels extract report.mad --report-locale de-DE --out labels.json
$ mad labels check labels.json --against report.mad --strict
$ mad compose init --input invoices=invoices.mad --input customers=customers.mad --out composition.json
$ mad compose build composition.json --out composed.mad
$ mad diff before.mad after.mad --scope all --exit-code
```

- `create` writes an empty document, or one whose schema is captured from a live source; `--empty` skips the capture.
- `madql save` writes a checked MADQL program into a new document with sources, schema, a generated table layout and the stored definition. A modern candidate-2 program is persisted as a revision-5 document (container 1.1 declaring `madql-definition` and `query-composition`) with the normalized relational tree, canonical text/digest and stable query/field bridge rows; `madql emit` regenerates and prints canonical text from that structure; `madql apply` applies a compatible program to an existing revision-5 document, matching outputs by semantic identity so aliases and projection reordering preserve field/layout bindings, applying predicate/join/order edits, and refusing source-symbol, structural, ambiguous-match, removed-referenced-output or incompatible type/scale changes before writing. Formula elements keep their captions, metadata and token spelling: references to renamed outputs are resolved from the original formula tokens against the formula's owning query or layout scope and replaced simultaneously, including repeated, qualified and quoted/escaped bracket, brace and dollar-brace references; literals and comments are untouched. Formula syntax or a reference that cannot be bound safely is refused before publication with `E_UNSUPPORTED` and the affected formula element ID, and a rename that cannot be represented in the reference's token form is refused with `formula_rewrite_unrepresentable`. Formula elements remain emit-only and are not evaluated by this build. A legacy `MADQL 1;` program keeps the existing-document editing-profile behavior: it replaces predicates and one sort while preserving identities, refuses unrepresentable shapes with `E_UNREPRESENTABLE`, structural changes with `E_UNSUPPORTED`, and unknown references with `E_BINDING`, before any output is written.
- `layout emit|init` writes the versioned layout model; `layout check` validates a model against the document; `layout apply` replaces the layout; `layout verify` walks a publication and reports out-of-page or empty elements; for a parameterized revision-5 document it accepts `--param NAME=JSON` and `--params FILE` and verifies the receipt's parameter identity under the publication lock; `layout kinds` lists element kinds and which kinds authoring can edit; `layout preview` renders typed synthetic rows to a marked HTML preview without connecting to a source.
- `sources capture` records the live catalog in a versioned snapshot; `sources compare` writes a reviewable change plan; `sources check` validates the plan offline; `sources apply` rebinds renamed tables and fields in a new document.
- `labels extract` collects eligible static label text and label-link text with stable element identities; `labels check` verifies a translation catalog; `--strict` treats a missing translation as an error.
- `compose init` writes a manifest with candidate join keys for each input; `compose check` validates imports, joins, types and outputs; `compose build` imports saved documents and writes one composing document offline.
- `diff` compares two documents by meaning, ignoring identifiers and timestamps; `--scope` limits it to `query`, `layout` or `sources`; `--exit-code` exits 10 when they differ.

**Modern persistence is lossless or refuses.** For a modern candidate-2 program, `madql save` persists the supported definition as revision 5 and `madql apply` preserves output identity and layout; a program shape the revision-5 schema cannot represent exactly is refused with a coded diagnostic (`E_UNREPRESENTABLE`/`E_UNSUPPORTED`) and no output is written. Legacy `MADQL 1;` programs use the narrower editing profile: a leaf reads one table and projects every captured field once, a composing query joins stored queries on equality, aggregates/`GROUP BY`/multiple orderings/multi-table leaves/leaf output aliases are refused, stored `NATURAL`/`CROSS` links are refused, and `apply` replaces predicates and one sort while preserving identities. A refused command writes no partial file, and a no-op `emit`/`apply` changes nothing.

**The input document is never edited in place.** Every authoring command that changes a document writes a new file; `--if-match` pins the expected input digest and a stale plan or a concurrently changed input fails as `E_CONFLICT` before output. Exchanges are strict versioned JSON: duplicate keys, trailing data, a BOM and unknown fields are refused.

**Layout model version 2.** `mad layout emit` writes version 2, where each element carries an optional `numericFormat` object `{enabled, decimalCount (0–38), locale?}` or `null`. `layout check` and `layout apply` accept versions 1 and 2; an explicit object sets the format, `null` resets it, and an omitted member in a legacy version-1 payload preserves the existing element's stored format. Unknown versions or members are refused before any output is written. Numeric formatting changes rendered presentation only; the raw result, CSV export, sorting and group membership remain unchanged.

### 3.11 Recovery and the working session

The macOS app and the `serve` process keep unsaved work in a durable recovery session owned by the editing session, not by the saved document. A checkpoint is written after five seconds of idle edits or every sixty seconds of continuous edits; the latest two checkpoints are retained within a 64 MiB budget. Automatic saving to the original file is off by default and is a separate opt-in File-menu preference for named, writable documents; saving is explicit otherwise, and recovery never overwrites the saved file: after an unexpected termination the app offers Recover, Discard or Decide Later, and adopting a checkpoint marks the document dirty rather than saving it.

A session carries an owner lease (process, host, update time and a per-handle owner token), so a listing can distinguish a live editor from an abandoned session. On this host a process that still exists is the live owner regardless of lease age or machine sleep; only a dead process is abandoned. A checkpoint is validated as a reopenable MAD archive before it is committed, and its file order is allocated by the store rather than taken from a process-local edit counter. Recovering a checkpoint starts a distinct working session; the source session is retained until the replacement checkpoint is durable, then removed atomically in the claimable set. Damaged metadata is rebuilt from the newest valid checkpoint, and an older valid checkpoint survives a corrupt newest one. Claiming and discarding are serialized under the session lock: a discard writes a tombstone before removing the directory, so a competing claimant either wins a live session or is refused, never both. `serve` exposes the lifecycle through `recovery-list`, `recovery-checkpoint`, `recovery-recover`, `recovery-adopt`, `recovery-discard` and `recovery-close`, and `document-info` reports the session, its revision, its durable sequence, its source lineage and any failure. An explicit save retires the session it supersedes and starts a clean one that follows the new file. `MAD_RECOVERY_DIR` isolates the store for tests and embedders; the default is the user's application storage, never a purgeable cache.

### 3.12 Current limits

- Modern revision-5 document authoring covers the supported candidate-2 shapes (including `WITH`/nested queries, expressions, joins, grouping, aggregates, report group keys, ordering and typed parameters) and refuses unsupported shapes rather than approximating them. Legacy `MADQL 1;` authoring remains restricted to the narrow editing profile: aggregates, `GROUP BY`, multiple orderings, multi-table leaves and leaf output aliases are refused. `madql apply` cannot add, remove, reorder or rebind source symbols, query blocks, `WITH` definitions or derived relations; it refuses removing a layout-referenced output or changing its kind/scale with the dependent element/group/formula identifiers, and updates formula source references from original tokens in their owning query scope. `layout apply` edits sections, elements, styles and groups; formula, chart and label-link elements are emitted and checked (their structure is not edited; formula source references follow output aliases), and formulas remain emit-only without evaluation or rendering. `sources apply` rebinds schema fields, joins, predicates, groups, aggregates, labels, barcodes, composed projections and formula source tokens that resolve unambiguously by typed query-field identity; label links have no typed field binding and are preserved unchanged with a limitation warning. Stale plans, unsupported expressions, ambiguous or dangling references, and drops of referenced fields are refused before any output.
- SQLite cache materialization is exact or fails: non-finite floating values, negative zero in typed floating columns (SQLite `REAL`/`NUMERIC` affinity does not preserve its sign), non-integral or out-of-range integers including unsigned overflow, malformed or out-of-range exact decimals, text that cannot be encoded as UTF-8 and blobs larger than the SQLite byte limit are refused with `E_UNREPRESENTABLE` before binding. Empty text, text with embedded NUL, zero-byte blobs and SQL `NULL` stay distinct. A refresh that fails after some rows reports `published: false` and leaves the previous publication and its receipt intact.
- No jobs, interactive shell or agent host: `job check|run|status|retry`, `shell` and `mcp` are not implemented.
- Runtime parameters: standalone `mad run|check|plan` and `mad refresh`/`mad export` for modern revision-5 MADQL documents bind declared typed parameters from `--param NAME=JSON` and `--params FILE`; values are validated before credentials, connections, publication or artifact creation and are never stored in `.mad`, caches, receipts or logs. A parameterized generation uses receipt version 2 with declaration digest and keyed value fingerprint; changing values requires a new refresh, and cached reads/exports fail closed on identity mismatch. Legacy `MADQL 1;` documents have no parameter declarations, and legacy `check --for-save` rejects `--param`/`--params` with `E_UNSUPPORTED`; the parameter options apply only to modern revision-5 MADQL documents.
- SQLite declared types: legacy schema import maps `DATE`, `DATETIME`, `TIME`, `TIMESTAMP`, `MONEY`, and `NUMERIC`/`DECIMAL` without the `MAD_DECIMAL` marker to `MADDataTypeNumber` (declared scale is preserved when present); date-looking literals on such Number columns are refused rather than evaluated as arithmetic. Explicit typed temporal/currency semantics require a separate versioned migration.
- The iOS-Simulator developer build (`CLI/build.sh`) uses `MADocument`, which cannot install a transport policy or an isolated session cache; a network document refresh there returns `E_UNSUPPORTED`, and `serve` cannot save an in-memory app document with unsaved changes. The native macOS CLI and the headless Linux/Windows engine use `MADHeadlessDocument` and enforce the policy.
- SQL Server cannot require encryption or verify a certificate chain or server name through FreeTDS; managed `require`, `verify-full` and `verify-ca` return `E_UNSUPPORTED`. MySQL `verify-full` also refuses loopback host names because the bundled client skips hostname verification there; use a non-loopback name with a trusted certificate.
- A non-root node result requires the generation receipt written by this build; without one, only the root's latest cache is readable.
- Report presentation (`--report-locale`, `--labels`, `--time-zone`) applies on export; the presentation time zone currently accepts UTC only, and a label catalog must be the one checked against the document.
- CLI help headings, command summaries and catalogued option descriptions are translated; an uncatalogued diagnostic falls back to invariant English.
- A refresh endpoint override is refused when its leaf shares one database definition with another leaf, because redirecting that row would also redirect the sibling's connection while its binding still pins the old endpoint. MySQL has no `FULL JOIN`; that join is rejected rather than emulated.
- An explicit save promotes a complete preview when every identity is proven equal (definition digest, parameter declaration digest, keyed value fingerprint and source identities; see §9); a preview that is capped, overridden, or edited after its refresh is not promoted, and the next refresh under the saved definition publishes it.

---

## 4. What must exist before the CLI can be built

The data path is nearly UIKit-free already. This is measured, not estimated:

| Framework | Files importing UIKit | Needed by the CLI |
|---|---|---|
| `MADDataStructures` | 0 / 37 | yes |
| `MADFileManager` | 0 / 31 | yes |
| `MADSqlite3` | 0 / 65 | yes |
| `MADMySQL` | 0 / 42 | yes |
| `MADTds` / `MADTdsClient` | 0 / 3, 0 / 9 | yes |
| `MADFoundation` | 4 / 66 | yes |
| `MADAPI` | 3 / 34 | partly |
| `MAD` | 28 / 464 | partly |

Four files in `MADFoundation` carry the whole UIKit dependency of the base framework:

| File | UIKit use | Disposition |
|---|---|---|
| `MADApplication.{h,m}` | a `UIApplication` wrapper | included; the AppDelegate returns nil and the UIKit use is guarded |
| `MADURLFactory.m:32` | `UIScreen.mainScreen.scale > 1.0` | one call; return 2.0 off iOS |
| `MADOperation.m:550-563` | `beginBackgroundTaskWithName:` | one feature, guarded by `#if TARGET_OS_IPHONE` |

The author already flagged the last one (`MADOperation.m:21`): *"Wish I didn't have to
import UIApplication here, but it's really the cleanest way."* For a headless build it
is not the cleanest way, and it is the only place in the base framework where that is
true.

`MADAPI`'s three UIKit files are connection *view controllers* and are simply not part
of a headless target.

### 4.1 The refresh core must move

The one substantive piece of work is this. The refresh orchestration is **in the application
target, not in a framework**:

| File | Lines | UIKit symbols | Role |
|---|---|---|---|
| `MADDesigner/Source/MADOperationRefresh.m` | 131 | **0** | builds the SQL, runs it, writes the cache |
| `MADDesigner/Source/MADOperationRefreshReload.m` | 196 | 3 | UI-side reload |
| `MADDesigner/Source/MADRefreshOperationReload.m` | 132 | 1 | UI-side reload |

`MADOperationRefresh.m` imports only `MADAPI`, `MADFoundation` and `MAD`, and touches
no UIKit. It is the CLI's refresh verb already; it is merely in the wrong target. It
moves to the `MAD` framework, and the two `Reload` operations stay behind in the app,
which is what their names have been saying all along.

### 4.2 The headless target

A build configuration of `MADFoundation`, `MADAPI` and `MAD` that compiles without
UIKit, plus the CLI target itself. Mechanically this is `SUPPORTED_PLATFORMS` extended
with `macosx`, the per-SDK library search paths from `LIBRARIES.md` §6, and the three
file-level exclusions above.

**Done on Linux, 2026-10-16** (`MAD_LINUX.md` §9 Phase D), and done this way: the
headless target is the twelve frameworks compiled by `Linux/CMakeLists.txt` against
GNUstep, and the CLI is a target beside them. The piece §4.1 assigned to the `MAD`
framework — the refresh chain — moved there, and the piece it did not anticipate —
`MADocument`, a `UIDocument`, on which `MADCLIDocument` was built — is answered by
`MADHeadlessDocument` behind `MADDocumentDataProtocol`: the same data half, with no
document lifecycle and nothing to render. `inspect`, `schema`, `query` and `refresh`
are the same sources on every platform; `export` is on the seam everywhere. The native
macOS target shipped with Stage 1: `./Mac/build.sh --cli` builds `Mac/build/mad-cli/mad`
from the same sources, linked against the twelve `macosx` frameworks, and the app bundle
carries the same binary at `MAD Designer.app/Contents/MacOS/mad`.

---

## 5. Design

### 5.1 One binary, no frameworks in the way

`mad` links the headless frameworks directly. It does not load the application
bundle, and it must not require the Core Data model to be present in a build phase --
a constraint the test suite has already run into (see the note on
`MADTestReportFormatter` in the project memory).

### 5.2 The refresh verb reuses the measured path

`mad refresh` must call the same code the application calls:
`MADOperationRefresh` → `MADDatabase executeSQL:fieldKeys:onConnection:intoResultTable:`
→ `<MADDataTableWriting>`. It must not reimplement it. The benchmark added in
`MADDataTableFastBenchmarkTests` measures exactly this path at 200,000 rows
(1.16 s ingest, 2.5 MB transient), so a CLI that regresses it will show up as a
failed test rather than as a user complaint.

### 5.3 Export is a protocol, not a switch

`MAD_FORMAT.md` describes documents; documents contain report elements. Export should
be an extensible point, matching the project's stated goal that developers "create new
document export formats (e.g. export to PDF and JSON)". Define
`<MADReportExporting>` with one method and register implementations, so `--format json`
is a new class rather than a new branch in a switch.

**Done 2026-10-16**, in the shape §5.1's driver registry already has: `MADReportExporting.h` is the
protocol (a format's name, extension, whether it needs `--out`, whether this build can
produce it, and one export method), `MADReportExporterRegistry` is the lookup, and each
exporter registers itself in `+load` -- so which formats a process has is what it links,
and the CLI asks for one by name. `text`, `csv` and `json` are the framework's own
(`MADReportExporterText/CSV/JSON`, pure Foundation, every platform);
`MADReportExportSource` is the one place a document is read as columns and rows, so the
formats cannot disagree about what a document is; and `MADReportExportWriter` is the one
place bytes reach a file or the standard output. The CLI has no local export arms; every
format, `pdf` included, is looked up in the registry.

### 5.4 Credentials

The Stage 1 model is in §3.4: one selected mode, profiles and bindings in the platform
store or a service map, one-use input for automation, and endpoint pinning before a
secret is released. The CLI never puts a password in argv. The legacy `--credentials` option was removed
with the legacy dispatcher; a caller that still supplies it gets a usage error that
names the option but never echoes its value. The macOS and Windows applications keep their own credential UI; the
CLI's native store is the Keychain or Credential Manager (or the session Secret
Service on Linux when built with `libsecret-1`), not the app's keychain schema;
a Linux build without `libsecret-1` reports `libsecret_absent`.

### 5.5 Running it: the Linux image

`Linux/build.sh --runtime` builds `mad-cli:latest`, a runtime-only layer with the
CLI on PATH, the shared libraries it links, the Sqlite3 sample database, and the
message catalog at `/usr/local/share/mad/messages/Messages.json` — no compiler,
sources or test binaries (283 MB on disk; `Linux/README.md` has the contents). A
document is mounted, not stored:

	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		mad inspect /docs/London.portable.mad
	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		printf '%s' "$PASSWORD" | mad refresh /docs/MySQL.employees.mad \
			--user root --password-stdin --expect-endpoint "$ENDPOINT_SHA256" --rows 50

Stage 1 and Stage 2 commands run in the same image: `mad demo`, `mad run --bindings`,
`mad check`, `mad plan`, `sources list`, `result`, and the rest of §3. The
runtime image carries the libsecret-linked provider but no desktop keyring
daemon: `--store user` reports `no_session_bus` without a session bus, while a
build with `-DMAD_WITH_LIBSECRET=OFF` reports `libsecret_absent`. A headless
caller supplies credentials with `--credential-map`/`--credential-dir` or
one-use input without a bus.

The image is published (2026-10-26, reversing the earlier not-published
decision) as `ghcr.io/mthomason/mad`, tagged `latest` and the commit's short
SHA (the first 8 hex characters), after a push to `master` whose `Linux
verification` run succeeds: `.github/workflows/linux.yml` runs its
`publish-image` job only after the `Linux verification` job passes, and that
job calls the reusable `.github/workflows/publish-image.yml`. Publication is
skipped when `master` has moved past the verified commit (`require_tip`), so
`:latest` only moves forward for a verified tip; pull requests never publish,
and a manual `workflow_dispatch` of `publish-image.yml` is available with
`require_tip` off by default. The published tags are **linux/amd64**, built
by CI on ubuntu-24.04; the Mac's local `mad-cli:latest` is arm64, and on
Apple silicon the published tag needs `--platform linux/amd64` (run under
emulation; without the flag the pull fails with `no matching manifest`).
The same verbs over the published image:

	docker run --rm --platform linux/amd64 -v "$PWD/CLI/Fixtures":/docs:ro \
		ghcr.io/mthomason/mad mad inspect /docs/London.portable.mad

A Sqlite3 document resolves its stored database name against the per-user
Application Support directory, which is
`/root/GNUstep/Library/ApplicationSupport` in the image; `chinook.sqlite3` is
there, so the London and Music fixtures refresh without setup. The row cache
lives under the same home and is per-container; a clean export refreshes and
publishes the document's rows, so a cache does not need to persist between runs. The LGPL
components in the published image oblige relink offers; the written offer in
`ThirdParty/Licenses/README.md` names the image (`THIRD_PARTY_LICENSES.md`
§9 is the register entry).

`Linux/build.sh --verify` rebuilds the image and runs the repeatable check: all
six verbs on the fixtures, every format's pinned digest, `pdf`'s structural check, the
writer's bytes and the exit codes, plus the Stage 1 and Stage 2 process suites
(`CLI/Tests/run-cli-tests.sh` and `CLI/Tests/run-authoring-tests.sh`; `--live`
adds the three live databases).

---

## 6. Testing

The format and the CLI are pinned by **round-trip fixtures**, not by prose:

1. **Container fidelity.** Unpack `Music.mad` and `London.mad`, repack them, and
   assert the member list and each member's bytes are unchanged. This pins
   `MAD_FORMAT.md` §2 and catches H4 (hidden files) immediately.  **Landed
   2026-10-16** as `Linux/Tests/MADArchiveManagerTests.m`'s round trip -- `mad write`
   writes the container on both platforms now -- with the reproducible mode's bytes
   pinned against the Mac's.
2. **v0 readability.** `mad inspect` on both shipping samples must succeed and report
   the values in `MAD_FORMAT.md` §2 -- including the un-checkpointed WAL, which is the
   assertion that proves the WAL hazard is being reported rather than ignored.
3. **Cache-free round trip.** Open a document, refresh, export, close, reopen. The
   second open must not need the network. This pins §5 of the format document -- that
   the cache is derived and external.
4. **Scale.** `mad refresh --rows 200000` against a local SQLite source, asserted
   against the same ceilings the benchmark uses, so the CLI cannot quietly become the
   slow path.
5. **Exit codes.** Coverage for the documented exit classes, driven by deliberately broken
   inputs.

Process-level suites sit beside the CLI: `CLI/Tests/run-cli-tests.sh` drives
discovery, the offline demo, run/check/plan, sources, the row formats, report
inspection and a cached read against the built binary; `run-output-tests.sh` pins the
table and row writers; `run-localization-tests.sh` pins locale selection and the message
registry; `run-authoring-tests.sh` drives create, MADQL save/emit/apply, layout
init/check/apply/verify/preview, labels, sources migration, compose and diff, including
the no-output failure and `--if-match` conflict paths. `run-madql-document-tests.sh` and
`run-modern-payroll-tests.py` drive the modern revision-5 document lifecycle: container
1.1/store revision 5 inspection, canonical emit/apply round trips, predicate/alias/reorder
edits with layout preservation, refusals, report grouping, shared `WITH`, typed
parameters and redaction scans. Engine-level persistence is covered by
`MAD/MADTests/MADQLDocumentPersistenceTests.m` and its Linux/Windows copies.
`run-secret-service-tests.sh` exercises the Linux credential provider over a private D-Bus
session, including metadata redaction, locked collections, ambiguity and the stable
failure reasons; `run-credential-offline-tests.sh` covers the no-bus SQLite, service-map
and one-use paths for both the libsecret and the no-libsecret builds.
`CLI/serve-protocol.py` pins the serve protocol, including the recovery lifecycle. On
macOS the process suites run against `Mac/build/mad-cli/mad`; in the Linux image they run
inside `Linux/verify-cli.sh`.

Fixtures live beside the samples they test. Tests that need a live MySQL, SQL Server
or PostgreSQL server **skip** when one is not reachable, following the existing
convention in `MADMySQLLiveTests.m`, `MADTdsClientLiveTests.m` and
`MADPostgresLiveTests.m`.

---

## 7. Phasing

| Phase | Deliverable | Depends on |
|---|---|---|
| 0 | `MAD_FORMAT.md`, `MAD_CLI.md`, `LIBRARIES.md` | -- |
| 1 | Library build system, sqlite flags pinned | Phase 0 |
| 2 | Per-SDK search paths; macOS slices wired | Phase 1 |
| 3 | Headless subset; `MADOperationRefresh` moved to `MAD` | Phase 2 |
| 4 | `mad` target: `inspect`, `schema`, `query` | Phase 3 |
| 5 | `mad refresh` | Phase 4 |
| 6 | `mad export` (PDF first) | Phase 5 |
| 7 | Round-trip fixtures wired into the test matrix | Phase 6 |

Phases 4-6 are ordered by dependency, not by difficulty: `inspect` needs only the
container, `query` needs the document model, and `refresh` needs a database
connection. Stage 1 (the registry surface, MADQL, credentials, generations and the
native macOS build) is layered on the same phases and does not change the format.

---

## 8. Open questions

1. **Does the CLI ship, or is it a developer tool?** Answered for macOS: the CLI is
   built by `Mac/build.sh --cli`, installed by `--install-cli DIR`, and bundled in
   `MAD Designer.app`; code signing and notarisation remain packaging decisions.
2. **Should `mad` accept the row cache from an external file?** A packed `.mad`
   (§8.3 of the format document) would make offline export portable. Stage 1 reads
   the published cache and a retained generation, not an external cache file.
3. **What is the JSON export shape? — answered 2026-10-16: both, the report half as
   its own format.** `--format json` is the data contract, `--format json-report`
   adds the rendered report as an extra member. The shape is in
   `MADReportExporterJSON.h`, implemented by `MADReportExporterJSON` (the data half,
   every platform) and `MADReportExporterJSONReport` (the report member, where the
   render half is). Its columns are the query's own, in the order the SELECT
   list defines -- the column alias, sorted (`BUGS.md`, the SELECT-list entry) --
   and a value keeps its JSON type: numbers are numbers, NULL is `null`, dates are
   ISO 8601 and binary is base64.

## 9. Stage 2.1 corrections

An explicit save may promote a complete preview when every identity is proven equal: the working definition was not edited after the refresh, there was no row cap, endpoint override or transport override, a Save As does not move a relative SQLite source to another directory, and for a parameterized MADQL document the definition digest, parameter declaration digest, keyed value fingerprint and source identities all match the intended saved definition and parameters. The rows and column map are copied into the shared cache through the same receipt transaction, with no second source read; the save result reports `"promoted": true`. Otherwise the save succeeds, `"promoted"` is false, the preview remains a session result, and a refresh is required to publish. A capped or overridden preview is never promoted.

The transport policy accepted when a serve session opened is the trusted minimum. A later refresh may repeat it or strengthen it; a weaker mode, a different server name or different CA content is refused with `E_DENIED` before any connection or credential release. When a request omits the policy, the session policy applies.

A SQLite column's declared decimal scale is part of its value. A `NUMERIC(12,2)` column returns `"40.00"` and `"1234.50"` whether SQLite stored the value as an integer or a real, and `run`, result JSON and CSV/text exports keep those exact strings. Non-finite values are still refused with `E_UNREPRESENTABLE`.

**Stage 3C corrections.** Modern candidate-2 documents persist as revision 5 with container 1.1 `madql-definition` (and `query-composition` when composed); `madql save|emit|apply` and `check --for-save` use that structure, and legacy `MADQL 1;` remains the narrow editing profile. A document that declares parameters uses generation receipt version 2: `parameterDeclarationDigest` is the lowercase SHA-256 of canonical declaration rows, and `parameterValueFingerprint` is an exact `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}` object computed over declaration identity and canonical typed values with a per-publication-cache key; the key stays outside documents and receipts and no plaintext value is stored. Missing/mismatched keys, malformed or wrong-version receipts, and parameter-value mismatches fail closed with `E_GENERATION`. SQLite declared `DATE`/`DATETIME`/`MONEY` and unmarked `NUMERIC`/`DECIMAL` remain legacy `MADDataTypeNumber` mappings; explicit typed temporal/currency semantics require a separate versioned migration, and unsafe numeric predicates are refused.

Recovery checkpoints are validated as reopenable MAD archives before they are committed. A live process remains the owner for as long as it exists, regardless of how old its lease is or how long the machine slept; only a dead process is abandoned. Recovery and adoption claim a session exclusively, a damaged session metadata file is reconstructed from the newest valid checkpoint, and an older valid checkpoint survives a corrupt newest one. In the macOS app the idle timer tracks the working revision independently of the flushed `hasChanges` state, so a normal edit now checkpoints; the app also checkpoints on sleep and deactivation. Automatic saving to the original file remains off by default and is a separate File-menu preference, limited to named writable documents and paused on an external change or a failed save.

