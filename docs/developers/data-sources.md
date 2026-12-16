---
layout: default
title: "Data sources, connections, and credentials"
description: "How a .mad document identifies a data source, stores its connection, and obtains credentials at refresh."
---

# Data sources, connections, and credentials

This page is the definitive contract for a report's source connection. It has two halves. The first half records what MAD stores and does today, verified in the source at commit `2f77939d8161e55d711d6f6c1541f88221230db8` (2026-12-01) and inspected on 2026-12-03. The second half is the agreed contract for the next version; it is design, not implementation. Anything marked **next version** does not exist yet.

The contract answers two questions precisely enough to implement a headless connection resolver: what a `.mad` document stores about its source, and where each runtime gets the secret that opens it. It does not cover MADQL grammar, the layout, or the general permissions model.

## 1. The contract at a glance

A report stores its connection as a small row of portable fields and a separate driver identifier, not as a connection string; MAD reconstructs the active connection from those fields, and the driver decides what they mean. `RptqDatabaseCredentals.key` may contain a snapshot of a previous `connectionString`, but it is not the connection definition. Connection secrets are never in the document.

| Question | Answer | Where it lives |
| --- | --- | --- |
| What selects the driver? | The text identifier `MySQL`, `TDS`, `PostgreSQL`, or `Sqlite 3`. | `RptqDatabaseCredentals.driverID`, in the store |
| What locates the source? | `host`, `port`, and `dbname`; `server` is the SQL Server instance (and a duplicate host for other server drivers). | `RptqDatabaseCredentals` |
| What names the source for a person? | `RptqQuery.name` for a composition source; the document file name for an ordinary report. | `RptqQuery.name`, or the `.mad` file name |
| What is secret? | No connection secret is in the `.mad`. Usernames, passwords, API keys, and tokens are supplied by the runtime. | Keychain, Credential Manager, or the caller |
| What is stable? | The `RptqDatabase` and `RptqQuery` row identifiers. | Store primary keys |

In this page, "secret" means a connection credential. Report data, text, and layout may themselves be sensitive; this contract does not classify them.

## 2. What MAD stores today

### 2.1 The two rows behind one source

A source is two store rows joined one-to-one: `RptqDatabase` (driver, imported schema, queries) and `RptqDatabaseCredentals` (the connection fields). `RptqDatabaseCredentals.inDatabase_identifier` points at the database. A query hangs off the database, so a composition leaf is the pair (database row, query row). The store schema is declared in `MAD/Source/rptq/store/MADStoreSchema.m:439` and `:453`; the readers and writers are plain objects over those rows.

MAD reconstructs the active connection from `driverID`, `host`, `port`, `server`, and `dbname`. `RptqDatabaseCredentals.key` may contain a snapshot of a previous `connectionString`, but it is not the connection definition and is never required to open the report.

### 2.2 Field-by-field storage matrix

| Store column | Type | Written by | Read by | Meaning |
| --- | --- | --- | --- | --- |
| `RptqDatabase.identifier` | INTEGER, primary key | store | graph identity | Stable source identity inside the document |
| `RptqDatabase.databaseDriverType` | TEXT | creation/import writer | export and `document-info` display | Driver display string; NOT used to build a connection |
| `RptqDatabase.databaseDriverTypeEnum` | INTEGER | both writers | `-[RptqDatabase databaseType]` | Numeric driver type; NULL or 0 in some fixtures |
| `RptqDatabaseCredentals.driverID` | TEXT | both writers | `-databaseType`, then the connection builder | Authoritative driver identifier |
| `RptqDatabaseCredentals.host` | TEXT | both writers | SQLite resolver; server driver constructors | Hostname, or the SQLite file path |
| `RptqDatabaseCredentals.port` | INTEGER | both writers | server driver constructors | Numeric port; 0 means the driver default |
| `RptqDatabaseCredentals.server` | TEXT | both writers | TDS constructor only | SQL Server instance; duplicate host otherwise; never read for SQLite |
| `RptqDatabaseCredentals.dbname` | TEXT | both writers | all driver constructors | Database name, or the SQLite file basename |
| `RptqDatabaseCredentals.domain` | TEXT | sample and tooling writers | `document-info` `usernameHint`; macOS prefill | Non-secret account hint |
| `RptqDatabaseCredentals.key` | TEXT | both writers | macOS credential resolver (legacy) | Snapshot of `connectionString`; never a secret |
| `RptqDatabaseCredentals.url` | TEXT | never | never | Unused slot |
| `RptqDatabaseCredentals.inUse` | INTEGER | never | never | Unused slot |
| `RptqQuery.name` | TEXT, revision 3 and later | composition writers | UI, errors, `document-info` | Per-source nickname |
| `RptqQuery.identifier` | INTEGER, primary key | store | composed credential map | Source identity for runtime credentials |

"Both writers" means `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]` (`MAD/Source/rptq/RptqDocument+Extras.m:376`) and `-[MADHeadlessDocument applyDatabaseConnection:toDatabase:]` (`MAD/Source/MADHeadlessDocument.m:462`). The creation writer sets `databaseDriverType` from the driver class; the reconnect writer updates `driverID` and the enum but leaves the text field stale. That is why the text field is display-only and `driverID` is the contract.

These categories are not interchangeable. A UI field is a control on the connection sheet; it becomes serialized only when a writer copies it into the rows above. An in-memory property is a value on a `MADDatabaseConnection` built for one run. A runtime argument is a flag or a per-source map supplied to the engine (`--host`, `--credentials-stdin`, `--password-stdin`, `sourceCredentials`). An operating-system credential-store entry is a Keychain or Credential Manager item, keyed by the serialized connection, and it is never part of the `.mad`. The table records only the serialized column; the runtimes in §2.7 record the rest.

### 2.3 Driver identity

Three persisted signals describe the driver: `RptqDatabase.databaseDriverType` (text), `RptqDatabase.databaseDriverTypeEnum` (integer), and `RptqDatabaseCredentals.driverID` (text). On reopen, the connection builder reads `driverID` through `-[RptqDatabaseCredentals databaseType]` (`MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`) and dispatches to the driver registered for that type (`MADAPI/Source/MADDatabaseDriverRegistry.h`). The enum and the text field are not consulted to build the connection. An unknown or missing `driverID` maps to `MADDatabaseTypeSqlite3` in that method, which is a hazard rather than a valid default.

### 2.4 Per-driver field mapping

| Driver | `driverID` | `host` | `port` | `server` | `dbname` | `requiresCredentials` | Default port |
| --- | --- | --- | --- | --- | --- | --- | --- |
| MySQL | `MySQL` | Hostname | Numeric | Duplicate host; ignored by the reader | Database name | YES | 3306 |
| PostgreSQL | `PostgreSQL` | Hostname | Numeric | Duplicate host; ignored by the reader | Database name | YES | 5432 |
| SQL Server (TDS) | `TDS` | Hostname | Numeric | Instance name, or host | Database name | YES | 1433 |
| SQLite | `Sqlite 3` | Absolute file path | 0 or NULL; ignored | NULL; ignored | File basename | NO | None |

Each driver also computes a `connectionString`. It is not stored separately; `RptqDatabaseCredentals.key` may hold an old snapshot. The formats are the Apple Keychain keys and the composed connection-string map keys:

- MySQL: `(MySQL)[host:port]database`
- PostgreSQL: `(PostgreSQL)[host:port]database`
- SQL Server: `(TDS)[host:server:port]database`
- SQLite: `(Sqlite 3)[<file URL description>]`

The port is a number, not a string. A stored 0 means "driver default": PostgreSQL resolves it to 5432 in its descriptor, MySQL passes it to the client library, and SQL Server omits the port from its server string. The UI writes the effective default (3306, 5432, or 1433) when it creates a connection.

### 2.5 SQLite: the authoritative rule

SQLite is a file, not a server. The driver consumes exactly one value: the resolved file URL. The resolver is `+[MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:documentURL:]` (`MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96`). It applies this order:

1. `host`, when it is absolute and names an existing non-empty file.
2. `dbname`, when it is absolute and names an existing non-empty file.
3. Let `name` be the last path component of `dbname`; if that is empty, of `host`.
4. The sibling of the `.mad` document named `name`, when it is an existing non-empty file.
5. The Application Support directory named `name`: the group container first, then the per-app directory, when it is an existing non-empty file.
6. The app bundle resource named `name`, when it is an existing non-empty file.
7. The error fallback: the first absolute path of `host` or `dbname`, else the document sibling, else Application Support, else the default Application Support directory.

A zero-byte file is deleted and treated as missing. `server` is never read for SQLite. If both `host` and `dbname` are populated and differ, the first existing absolute path wins, so `host` beats `dbname`; if `host` names an existing file, a different `dbname` basename does not override it. The compatible write rule is the one the shipped writers already use: `host` is the absolute path, `dbname` is the last path component, `server` is NULL, and `port` is 0 or unset. A writer may omit `host` and write only the basename; `CLI/Fixtures/London.portable.mad` does exactly that, and the reader still finds the file by its basename. The absolute path is not portable by itself; the basename plus the sibling rule is what lets a document and its database travel together.

An external SQLite source is a `RptqDatabase` with driver `Sqlite 3`. A `.maddb` result cache is not a source: it is a companion file outside the `.mad`, written by `MADDataTableFast` for a report's rows, and a composition's leaf materializations are addressed by query identifier, not by `RptqDatabaseCredentals`. Pointing a SQLite source at a `.maddb` is possible only as an explicit file choice, and the document never embeds either file.

### 2.6 What the shipped files contain

These values were read from the shipped fixtures with `sqlite3` after extracting `StoreContent/store.sqlite`. They show the field combinations the readers must accept.

| Fixture | Store revision | `driverID` | `host` | `port` | `server` | `dbname` | `domain` |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `Samples/Reports/Chinook-Standard.mad` | 2 | `Sqlite 3` | Absolute path | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Chinook-Composition.mad` | 4 | `Sqlite 3` (two rows) | Absolute path | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad` | 4 | `MySQL`, `PostgreSQL`, `TDS` | `127.0.0.1` | 13306, 5432, 1433 | `127.0.0.1` | `employees`, `chinook`, `AdventureWorksLT2022` | `root`, `mad`, `sa` |
| `Samples/Reports/PostgreSQL-Chinook.mad` | 2 | `PostgreSQL` | `127.0.0.1` | 5432 | `127.0.0.1` | `chinook` | `mad` |
| `CLI/Fixtures/MySQL.employees.mad` | 0 | `MySQL` | `mac` | 13306 | NULL | `employees` | NULL |
| `CLI/Fixtures/Postgres.chinook.mad` | 2 | `PostgreSQL` | `mac` | 5432 | NULL | `chinook` | NULL |
| `CLI/Fixtures/TDS.AdventureWorksLT2022.mad` | 0 | `TDS` | `mac` | 1433 | `mac` | `AdventureWorksLT2022` | NULL |
| `CLI/Fixtures/London.portable.mad` | 0 | `Sqlite 3` | NULL | 0 | NULL | `chinook.sqlite3` | NULL |

The composition fixture has four queries: `Result` (the root), `MySQL`, `PostgreSQL`, and `SQL Server`. Each leaf source has its own `RptqDatabase` row, its own credential row, and its own query identifier. Two sources can use the same driver, and the two SQLite composition sources point at the same file; the rows are still distinct. The store treats `PRAGMA user_version` 0 as revision 1 (`MADStore.openWithError:`), so the CLI fixtures in the table are readable as revision 1.

### 2.7 Where credentials live

The engine has no credential store of its own. The application resolves a credential and injects it into the refresh operation through `MADOperationHoldsCredentialsProtocol` (`MAD/Source/MADOperationHoldsCredentialsProtocol.h`). The runtime-specific stores are:

| Runtime | Store and name | Key | Missing credential |
| --- | --- | --- | --- |
| macOS and iOS app | Apple Keychain generic password; service `u:<key>` for the username and `p:<key>` for the password; account `Client Database Username` or `Client Database Password` | `connectionString`; macOS also tries the stored `key` and the driver identifier | iOS prompts; macOS reports the error and prompts |
| Windows app | Windows Credential Manager generic credential; target `MAD/<driver>:<host>:<port>/<database>` | That target, for example `MAD/mysql:127.0.0.1:13306/employees` | The app prompts for a composed source; the connection window supplies a standard report's credential |
| `mad` CLI (Stage 1) | Native: Apple Keychain on macOS, Windows Credential Manager on Windows, Linux Secret Service through `libsecret-1` when built with it. Service map: read-only envelope files. | Native: profile ID and version from the index. Service map: the profile's `secretRef`. | Released only when the effective endpoint matches the binding and profile; otherwise the refresh fails before connecting. |
| `mad serve` | None; the caller supplies the secret per request. | Not applicable. | The refresh fails and names the source. |
| A document's own session | In-memory `MADCredential`, keyed by connection string or query identifier | Not persisted | Not applicable |

The Stage 1 CLI keeps no plaintext password database. A native profile records the normalized endpoint and a secret version; a binding records the store scope, kind, canonical path, source key and expected endpoint. The secret envelope lives in the Keychain, Credential Manager or Linux Secret Service, never in the index. Linux compiles the Secret Service provider when `libsecret-1` is present (`-DMAD_WITH_LIBSECRET=OFF` omits it); a build without it reports `libsecret_absent`, and a session with no bus reports `no_session_bus`. Service maps and one-use input work with no desktop session. A saved credential is released only when the effective endpoint still matches the binding and the profile. `--credentials USER:PASS` was removed with the legacy dispatcher; a password is never accepted in argv.

The CLI's native providers use their own namespaces: the Keychain service `com.everydayapps.mad.cli` with account `<profileId>/<versionId>`, and Credential Manager targets `MAD/v2/<profile>/<version>`. The app stores described below are separate.

The app's Keychain names are `MADKeyChainUsernameAccountDesc` and `MADKeyChainPasswordAccountDesc`, and its service is `MADFoundation/Source/MADKeyChain.m:30` (`u:` and `p:` prefixes). The app's Windows store is `WindowsCredentialStore` (`Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`), which calls `CredRead`, `CredWrite`, and `CredDelete` with a generic credential whose target is prefixed `MAD/`. The Windows target uses the `serve` wire token (`mysql`, `sqlserver`, `postgres`), not the stored `driverID` (`MySQL`, `TDS`, `PostgreSQL`). The current Windows target omits the SQL Server instance (`server`); the Apple `connectionString` includes it. The two names are not interchangeable, and neither is part of the `.mad` format.

`RptqDatabaseCredentals.domain` is the only account information the document may carry. It is a non-secret username hint: the sample documents store `root`, `mad`, and `sa` there, `document-info` exposes it as `usernameHint`, and the Windows connection sheet prefills it. It is never a password and never a lookup key.

### 2.8 The resolution order used today

1. Read the source's `RptqDatabase` and `RptqDatabaseCredentals` rows.
2. Map `driverID` to a `MADDatabaseType`; an unknown or missing value currently falls back to SQLite.
3. Build the connection descriptor. SQLite resolves a file path with the rule in §2.5; the server drivers copy `host`, `port`, `server`, and `dbname`.
4. If the connection requires credentials, find one. The composed refresh prefers a map keyed by `RptqQuery.identifier`, then a map keyed by `connectionString`, then the single credential a dependency supplied (`-[MADOperationRefreshComposed credentialForQueryIdentifier:connectionString:fallbackCredential:]`, `MAD/Source/MADOperationRefresh.m:593`). The ordinary refresh uses the dependency credential; the macOS app resolves it from the session and Keychain (`-[MADMacDocument resolvedCredentialsForDatabaseConnection:query:allowGlobalSession:]`, `Mac/Source/MADMacDocument.m:766`), trying the current `connectionString`, then `credRow.key`, then the bare driver identifier (`MADMacDocument.m:790`); the iOS app reads the Keychain and prompts (`MADDesigner/Source/MADOperationGetCredentials.m`); the Windows app reads Credential Manager, and a composed refresh prompts for each missing source.
5. If a credential is required and none is found, the refresh fails before connecting with error domain `com.everydayapps.operation.refresh` and code 3. A composed refresh names the source in `MADOperationRefreshSourceNameKey`, `MADOperationRefreshSourceConnectionStringKey`, and `MADOperationRefreshSourceQueryIdentifierKey`.
6. Connect, execute, and materialize. A composed document runs its leaves bottom-up, attaches their materializations, and joins them in the root.

The two paths end to end:

- Ordinary report: `-[MADMacConnectionWindowController buildConnectionWithCredentials:error:]` creates the connection, `+[MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:]` stores it through `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]`, and `-[MADHeadlessDocument writeToURL:reproducible:error:]` writes the document. Reopening builds the connection from the credential row in `-[MADHeadlessDocument database]` and refreshes through `MADOperationRefresh`.
- Composed report: `-[MADMacDocument addSourceQueryNamed:withConnection:credentials:error:]` adds a source database and names its query, `-[MADMacDocument addRootQueryNamed:error:]` and `addChildQuery:error:` build the graph, and `saveComposed:` writes store revision 4. Reopening runs `MADOperationRefreshComposed`, which resolves each leaf's credentials, runs the leaf, and joins the results.

### 2.9 Discrepancies in the existing prose

- The source nickname is not a standalone field. The only per-source name is `RptqQuery.name`, which exists only in store revision 3 and later and is written by composition flows. The connection UI's **Report Name** field names the document file (`MADDesigner/Source/MADDriverSelectorController.m:155`), not a source.
- SQLite does not put its path in `server`. The shipped writers put the absolute path in `host` and the basename in `dbname`; `server` is NULL and is never read. The `London.portable` fixture omits `host` and stores only the basename in `dbname`.
- At the inspected commit, `docs/developers/cli.md` described a Keychain fallback for `--credentials`, listed `--no-cache`, and gave exit code 3 for an unreachable database or rejected credentials. The code did not do those things: `MADCLIRefresh.m` and `MADCLIExport.m` build a credential only from the flag and the headless build excludes `MADKeyChain`; `--no-keychain` is parsed but never read; the parser rejects `--no-cache`; and the one-shot `refresh` verb returns code 4 for every refresh failure (`CLI/Source/MADCLIRefresh.m:57`). Only `mad serve`'s connection methods use code 3. The revised CLI guide now states those facts and distinguishes the one-shot process exit code from the engine error code.
- The Windows credential key omits `server` for SQL Server, while the Apple key includes it. Two named instances on one host and port can therefore share a Credential Manager entry.
- The store-schema comment says nothing reads `RptqDatabaseCredentals.key`. The macOS resolver reads it as a legacy Keychain key (`Mac/Source/MADMacDocument.m:790`), so the comment is stale.
- The multi-source design record describes `username` and `password` in the credential row and an options column. The store has neither; `domain` is the only account field, and there is no options column.

## 3. The next-version contract

In this section, **MUST** and **MUST NOT** are requirements for the next version. They are not descriptions of today. **SHOULD** marks a recommendation whose violation must be documented by the implementation.

### 3.1 Portable source definition

- Each source MUST store the driver identifier and the non-secret fields the driver needs to locate it: `host`, `port`, and `dbname`, with `server` reserved for the SQL Server instance.
- Each driver MUST define the meaning, label, validation, defaults, and unused fields for its source type. The UI MAY present `host` as **Host**, **File path**, or **Base URL**, but the stored column name does not change.
- The port MUST remain numeric. A stored 0 MUST mean the driver's default; an implementation SHOULD normalize 0 to the effective default before comparing or storing a credential key.
- SQLite MUST use the read rule in §2.5. Writers SHOULD write `host` as the absolute path and `dbname` as the basename; they MAY omit `host`; they MUST NOT write `server` or a non-zero port for SQLite.
- An unknown or missing `driverID` MUST fail with an error naming the document, the source, and the identifier. It MUST NOT silently become a SQLite connection.
- Credentials MUST NOT be stored in any of these fields. `domain` MAY carry a non-secret username hint.

### 3.2 Nickname and identity

The nickname is a user-defined reference, not an identifier. The word has two meanings. In this contract it means `RptqQuery.name`, which labels a query inside one report. A future server-side connection catalog could give a configured data source its own name (for example `accounting`) so a person or agent can discover it before a report exists; that catalog is a separate design and is not stored in the `.mad`. The display-only and non-key rules below apply to `RptqQuery.name`, not to a catalog name. The contract distinguishes the concepts in this table.

| Concept | Field | Scope | Mutable | Used for lookup |
| --- | --- | --- | --- | --- |
| Driver identity | `RptqDatabaseCredentals.driverID` | Document | No; changing it changes the driver | Selects the driver only |
| Source identity | `RptqDatabase.identifier` | Document | No | Graph identity |
| Query identity | `RptqQuery.identifier` | Document | No | Yes, for per-source credentials |
| Query nickname | `RptqQuery.name` | Document | Yes | Never |
| Document identity | File URL or file name | File system | Yes | Yes for the persistent binding; never alone |

- The query nickname (`RptqQuery.name`) MUST be document-scoped, non-unique, and display-only. It MUST NOT be a component of a credential binding or a credential key.
- A composed report MUST identify each source by its `RptqQuery.identifier` and its `RptqQueryTable.upstreamQuery` reference. Two sources with the same driver MUST be distinct database and query rows; the same endpoint is allowed.
- A rename MUST change only `RptqQuery.name`. It MUST NOT require re-entering a credential and MUST NOT change a credential key.
- Collisions MUST be allowed. The editor SHOULD warn about duplicate non-empty names, and an error SHOULD include both the nickname and the query identifier so the failing source is unambiguous.
- In an ordinary report the nickname MAY be empty; the document name identifies the report. Storing a nickname on an ordinary report requires the revision-3 `RptqQuery.name` column, which ordinary reports do not have today. This contract does not require that change.

### 3.3 Credentials outside the document

- Usernames, passwords, API keys, and tokens MUST stay outside the `.mad`. The portable source definition MUST contain only the non-secret connection fields and a non-secret hint, if any.
- A credential MUST be matched by a canonical endpoint: the driver identifier, the host, the effective port, the database, and the SQL Server instance when the driver uses `server`. A runtime MAY encode that tuple as the Apple `connectionString`; the Windows target MUST be extended so two instances on one host and port do not collide.
- A persistent binding MUST record the report's canonical absolute path, the source's `RptqQuery.identifier`, and the expected endpoint. It MUST be selected only when both the path and the query identifier match; a query 2 in another report MUST NOT select it.
- A nickname, a document path by itself, or a bare driver identifier MUST NOT authorize a credential. Only an exact endpoint match may release a saved secret.
- The persistent one-shot CLI binding MUST be selected by the report's canonical absolute path and the source's query identifier, and MUST verify the effective endpoint against the stored expected endpoint before releasing the credential.
- A desktop client MAY resolve a saved credential from its own operating-system store by a verified canonical endpoint. It MUST NOT use a nickname, a report path, or a bare driver identifier as the match.
- `mad serve` MAY accept a per-request credential from its caller. The engine does not persist it and does not verify its endpoint; the caller is responsible for sending the right secret to the right endpoint.
- When a credential-taking source has no credential for its mechanism, the refresh MUST fail with an error that names the source; there is no anonymous fallback for a credential-taking driver.
- Automatic lookup by a bare driver identifier, or by a stored `RptqDatabaseCredentals.key` whose endpoint cannot be verified, MUST be retired. If no verified match exists, an interactive runtime MUST prompt once and save the credential under the canonical endpoint; an unattended runtime MUST fail before connecting.
- Two sources on the same endpoint with different accounts MUST have separate bindings keyed by report path and query identifier; each carries the same endpoint and its own credential. An endpoint-only key cannot distinguish them.

### 3.4 Changing an endpoint or rotating a secret

- For the persistent one-shot CLI binding, rotating a password MUST overwrite the credential in the same report/query binding. The expected endpoint does not change, and the report is not edited.
- For the persistent binding, changing the host, port, database, or SQL Server instance MUST make the stored expected endpoint differ from the effective endpoint. The binding MUST fail closed; the operator re-provisions the source, which captures the new endpoint, and supplies the new secret. An old secret MUST NOT be sent to the new endpoint. Any migration aid MUST NOT transmit the old secret to the new endpoint to test it.
- For a desktop client's endpoint-keyed store, rotating a password MUST overwrite the entry under the same canonical endpoint. Changing the endpoint MUST create a new key, and the old secret MUST NOT be used.
- A runtime override of the endpoint (`mad refresh --host`, `--port`, or `--database`) MUST be applied before the effective endpoint is computed. The persistent binding MUST match the overridden endpoint, a desktop store key MUST be the overridden endpoint, and a per-request caller MUST key its own credential to the override.
- Renaming a source MUST NOT affect a binding or key that uses the query identifier or endpoint, not the name.

### 3.5 Unattended refresh on Linux

The headless engine has no prompt and no persistent credential store. A report that carries its own source definitions should not make an administrator restate every host, port, and database; the operator should supply only the secrets.

A binding cannot be keyed by the query identifier alone. Query identifiers are local to a report, and a query keeps its identifier when its source is reconnected to another host. The binding must therefore record the expected endpoint and the report it belongs to.

The `.mad` format has no document UUID: `RptqDocument` has only `identifier` and `papersize` (`MAD/Source/rptq/store/MADStoreSchema.m:588`), and `meta.plist` carries only the generator and version (`MAD/Source/MADDocumentStore.h:36`). This contract scopes a binding by the report's canonical absolute path and the source's `RptqQuery.identifier`. A query 2 in another report cannot select it. A moved or renamed report has a different path and fails closed until it is re-provisioned.

The guarantee is exactly path-based: a different canonical path cannot select the entry. A replacement report written to the same path with the same query identifier and the same endpoint can select it, because the binding carries no document UUID. Deploying a new report over the old one at the same path therefore reuses the binding deliberately; if its query 2 points at the same endpoint, it inherits the credential. If that is not wanted, provision the new report under a new path, or remove the binding before deployment. If move-stable or content-identity bindings are required, adding a document UUID to the `.mad` is the exact reason to consider a format change; this contract does not require it.

**Implemented in Stage 1.** The one-shot CLI provisions a service map and a
directory of secret envelopes, and resolves the map before it opens a
connection. `mad credentials template --bindings SOURCES.json --out MAP.json`
writes the disabled profiles, bindings and endpoint digests; the operator fills
the envelopes in `--credential-dir` and enables the profiles. The map never
contains a secret. `mad credentials list` and `mad credentials check` show the
binding status without unlocking it, and `mad credentials add` creates a native
profile in the OS store.

```sh
mad credentials template --bindings sources.json --out credentials.json --json
mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
```

For a single manually attended run, `--prompt` reads the username and hidden
password from the controlling terminal. For automation, redirected one-use input
also needs an endpoint pin:

```sh
printf '%s' "$PASSWORD" | mad refresh report.mad --user report_reader \
    --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

The effective endpoint's digest covers the driver, host, port, database,
instance, auth kind, transport mode, server name, trust policy and (when one is
named) the CA bundle's content. The secret envelope repeats the digest; a
changed endpoint or trust anchor fails closed before the secret is released.

At refresh, for each leaf source that requires credentials:

1. Compute the report's canonical absolute path and the source's query identifier.
2. Look up the binding. If none exists, fail before connecting and name the source.
3. Apply runtime overrides (`--host`, `--port`, `--database`) to the source fields, then normalize the effective endpoint with the driver's rules: trim the host, lower-case a DNS name or instance name, resolve port 0 to the driver default, preserve the database string, include the SQL Server instance, and include the CA bundle digest when one is named.
4. Compare the effective endpoint with the binding's stored endpoint. If any field differs, fail before connecting, name the source and both endpoints, and do not release the credential.
5. If they match, release the credential for that source. Two sources on the same endpoint can hold different accounts because each has its own report/query binding.

Rotating a password edits the credential in an existing binding; the expected endpoint does not change. Re-provisioning after an endpoint or trust-anchor change captures the new endpoint and the new secret.

`mad serve`'s `sourceCredentials` remains a per-request map keyed by query id. It is not persisted and is not endpoint-bound by the engine; a caller that uses it is responsible for sending the right secret to the right endpoint. The native WPF app reads its own Credential Manager entries; the service map is the one-shot CLI mechanism. A Linux Secret Service provider is optional and not required for unattended refresh.

### 3.6 A web API driver, as an extension example

A future driver can map the same columns without a new persisted field. This mapping is illustrative, not implemented.

| Existing field | Proposed meaning for a web API |
| --- | --- |
| `driverID` | A new identifier registered by the driver |
| `host` | The base URL, for example `https://api.example.com/v1` |
| `port` | Unused; stored as 0 |
| `database` (`dbname`) | The workspace or dataset, when the service has one |
| `server` | Unused; stored as NULL |
| Credential | The API key or token, from the local store, keyed by the base URL and workspace |

The driver owns the labels: it can show `host` as **Base URL** and `database` as **Workspace** or **Dataset**, and hide `port` and `server`. The portable report MUST reject a base URL that carries user information or a secret in its query string, and the secret MUST live in the credential store, not in the URL.

The earlier multi-source design (`docs/developers/multi-source.md` §9.2, item 6) records a possible single extensible options field for a future generic API driver. The inspected store does not implement that field: `RptqDatabaseCredentals` has no options column. This contract does not add one. For this version, a driver SHOULD use an existing field only where its meaning is compatible with today's readers and tools. `domain` already has a consumer that presents it as a username hint, so a driver MUST NOT repurpose it. If a concrete driver needs a non-secret value that no existing field can carry compatibly, the options-field decision is deferred to that driver and would require a store revision; it is not part of this contract.

### 3.7 Compatibility

The chosen design changes no document format, store revision, or capability. The table records why, using the repository's actual rules.

| Surface | Change | Why |
| --- | --- | --- |
| `.mad` container | None | The connection is inside the store; no member is added or removed |
| Store revision | None for this contract | The fields already exist at revisions 1 and 2; `RptqQuery.name` exists at revision 3 for compositions; composed documents already write revision 4; modern MADQL-definition documents write revision 5 separately |
| Capability | None | Composed documents already declare `query-composition` in `requirements.plist` (`MAD/Source/MADArchiveManager.m`); modern revision-5 MADQL documents additionally declare `madql-definition` |
| Ordinary reports | None | The SQLite read rule is the shipped reader's rule, and a nickname is not required |

The store's compatibility rules are the version ladder in `MADStoreSchema` and the gate in `MADStore.openWithError:` (`MAD/Source/rptq/store/MADStore.m`): a reader refuses a store newer than `MADStoreMaximumReadableVersion` before any write, and reads only revisions it understands. Ordinary reports stay at revision 2; composed reports stay at revision 4; modern MADQL-definition documents write revision 5 and declare `madql-definition` (alongside `query-composition` when composed). `query-composition` is no longer the only possible required capability. A future ordinary-report nickname or a driver-specific non-secret value would be a revision-3-or-later write, not part of this contract, and would need its own compatibility decision. The Windows credential key must gain the SQL Server instance, so an existing named-instance entry is re-entered once; that is a runtime-store change, not a document-format change. The persistent binding is configuration outside the `.mad`; it adds no document field. Scoping by the report path relies on the existing file identity; a stable document UUID would be a format change and is not required for this contract.

## 4. Acceptance scenarios

| Scenario | Expected outcome |
| --- | --- |
| Enterprise sharing with different users | The author's `.mad` contains the driver and endpoint but no secret. Each recipient opens it, is prompted, and saves their own credential under their own account. No recipient can read another's password. |
| Unattended refresh with two independently authenticated sources | The operator provisions each source once with `mad credentials add`; the command captures the report's endpoint. The refresh reuses the bindings and releases each credential only when the effective endpoint matches. Two sources on the same endpoint can use different accounts. |
| SQLite files with legacy field values | A file with `host` set to an absolute path uses it while it exists; a file with only `dbname` uses the sibling or Application Support file of that basename; `server` is ignored; `host` wins over a different `dbname` when both are absolute and valid. |
| Password rotation | The new secret replaces the credential in the same report/query binding. The expected endpoint is unchanged, and the next refresh succeeds without editing the `.mad`. |
| Changed endpoint | The new host, port, database, or SQL Server instance no longer matches the binding's stored endpoint. The refresh fails before connecting; re-provisioning captures the new endpoint and a new secret. |
| Source reconnected while retaining its query ID | Query 2's binding records `accounting-prod`. The report is reconnected to `accounting-test`; the refresh computes the new endpoint, finds the binding under the report path and query 2, compares, and fails before connecting. Re-provisioning query 2 captures `accounting-test` and a new credential. Renaming the query alone changes no endpoint and still succeeds. |
| Nickname collision and rename | Two sources named `Sales` still refresh independently because bindings use the report path and query identifiers. Renaming one changes only its display name and does not invalidate its binding. |

## 5. Decisions and open items

1. **Legacy credential lookup (settled).** The current macOS resolver tries the current `connectionString`, then `RptqDatabaseCredentals.key`, then the bare driver identifier (`MADMacDocument.m:790`); §2.8 records that observed behavior. For the next version, §3.3 retires the last two: a credential is released only for a verified canonical endpoint, and a user with no verified match is prompted once and saved under that endpoint. No maintainer decision remains.
2. **A nickname for ordinary reports (deferred).** The `RptqQuery.name` column exists only at store revision 3, and ordinary reports are written at revision 2. If a nickname is required for a single-source report, the writer must apply the composition migration or add a new revision; this contract does not require it.
3. **A Linux persistent provider (settled).** The Secret Service provider ships as an optional build-time component (`libsecret-1`, omitted with `-DMAD_WITH_LIBSECRET=OFF`) and is never required for headless refresh. The credentials file remains the recommended unattended mechanism.
4. **Move-stable bindings (deferred).** Path scoping fails closed when a report moves. A document UUID in the `.mad` would make bindings move-stable, but it is a document-format change; this contract does not require it. The exact reason to revisit is a deployment that cannot keep the report path stable.

## 6. Evidence

The observations above were verified at `2f77939d8161e55d711d6f6c1541f88221230db8` on `master`. The main symbols are:

| Claim | Evidence |
| --- | --- |
| Driver identity is read from `driverID` | `MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`; `MADAPI/Source/MADDatabaseDriverRegistry.h` |
| The two connection writers | `MAD/Source/rptq/RptqDocument+Extras.m:376`; `MAD/Source/MADHeadlessDocument.m:462` |
| SQLite resolution order | `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96` |
| Composed credential precedence | `MAD/Source/MADOperationRefresh.m:593`; `CLI/Source/MADCLIServe.m:293` |
| Apple Keychain naming | `MADFoundation/Source/MADKeyChain.m:30`; `Mac/Source/MADMacDocument.m:766` |
| Windows Credential Manager naming | `Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`; `Windows/App/Mad.Designer.Windows/Models/ConnectionSpec.cs:60` |
| Store revisions and compatibility | `MAD/Source/rptq/store/MADStoreSchema.m:13`; `MAD/Source/rptq/store/MADStore.m:112` |

The fixtures in §2.6 were extracted with `bzip2 -dc | tar -xf -` after the 16-byte `MADFILE` header and queried with `sqlite3`; that is how the SQLite field combinations and the composition rows were confirmed. The behavior is also pinned by `Mac/Tests/MADMacSmokeTest.m` (missing and zero-byte SQLite files, sibling resolution, reconnect), `Linux/Tests/RptqStoreContextTests.m` (credential `dbname` round trip, sources recovered by name), `Linux/Tests/MADDatabaseDriverDispatchTests.m` (driver dispatch by type), and `MAD/MADTests/MADReportExporterTests.m` (per-query and per-connection credential precedence).

The Windows application and the iOS Keychain prompt were verified by source inspection only; neither was built or run for this page. No live server was exercised. The documentation checks were run separately, as recorded in the change that added this page.
