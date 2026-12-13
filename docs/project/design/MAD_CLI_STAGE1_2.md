# MAD CLI Stage 1.2 — canonical interface and lifecycle consolidation

**Status:** implementation record for `feat/cli-query-platform`. Internal; not published.
**Baseline:** Stage 1.1 head `dead1c9fd`, the owner's policy update `fd01ff069`,
and revision 5 of the CLI design. The owner approved the architectural changes,
the removal of the legacy dispatcher, the associated test migrations and the
documentation changes described here.

This record is the migration inventory and the acceptance index. The durable
architecture continues in [`MAD_CLI_STAGE1.md`](MAD_CLI_STAGE1.md); the
document and recovery boundaries are in
[`MAD_DOCUMENT_LIFECYCLE.md`](MAD_DOCUMENT_LIFECYCLE.md).

---

## 1. One command architecture

Before Stage 1.2, `main.m` chose between two dispatchers:
`MADCLIIsLegacyInvocation()` sent a shipped argv shape to the old
`MADCLIParseInvocation`/`MADCLIRun*` verbs, and every other invocation to the
registry. `serve` always took the old path.

That split is removed. Every invocation is parsed, validated, localized and
dispatched by `MADCLIMain` and `MADCLICommandRegistry`:

* `MADCLIInspect.m`, `MADCLISchema.m`, `MADCLIQuery.m`, `MADCLIRefresh.m`,
  `MADCLIExport.m` and `MADCLIWrite.m` are deleted.
* `MADCLIParseInvocation`, `MADCLIIsLegacyInvocation`,
  `MADCLIApplyConnectionOverrides`, `MADCLIUsageString` and the legacy logging
  helpers are deleted.
* `serve` is a registry command (`MADCLIServeCommand`) with the same
  newline-delimited JSON protocol. It owns standard output, so `--json` is a
  usage error rather than a second output path.
* `MADCLIResolveArgumentPath`, the build identity and the engine-info object
  remain shared helpers in `MADCLI.m`.
* The command-contract version is **2**. The seven shipped verbs now report the
  rev 5 exit vocabulary on every argv shape, `--json` always means one command
  envelope, and `serve` appears in `capabilities` and `contract`.

### 1.1 Inventory and disposition

| Legacy element | Disposition |
|---|---|
| `MADCLIIsLegacyInvocation` invocation-shape detection | Deleted |
| `MADCLIParseInvocation` second parser | Deleted |
| `MADCLIRunInspect` / `MADCLIRunSchema` / `MADCLIRunQuery` | Deleted; registry commands are authoritative |
| `MADCLIRunRefresh` / `MADCLIRunExport` | Deleted; registry commands are authoritative |
| `MADCLIRunWrite` | Deleted; registry `write` is authoritative |
| Legacy `serve` path | Registered as an ordinary command; one protocol implementation |
| `--credentials USER:PASS` | Removed; passwords never in argv |
| `--no-keychain` | Removed; one-use and service-map modes never read the native store |
| Legacy unmanaged transport on `refresh`/`export` | Removed; every refresh/export installs the managed transport policy |
| Repeated-option tolerance on legacy shapes | Removed; duplicate scalar options are usage errors |
| `CLI/Tests/Fixtures/legacy/` captures | Retained as historical comparison material; no longer an executing gate |
| `MADCLIInvocation` | Deleted with the parser; `serve` uses its own request parameters |

## 2. Public migration table

| Before | After | Notes |
|---|---|---|
| `mad inspect DOC` (legacy text) | `mad inspect DOC` | Same command; text is the registry report |
| `mad schema DOC` | `mad schema DOC` | Same command |
| `mad query DOC` | `mad query DOC` | Main query's SQL; select a node with `--query`/`--root` |
| `mad refresh DOC --credentials u:p` | `mad refresh DOC --credentials-stdin` (or `--store user`, `--prompt`, `--credential-map`) | Password in argv is refused |
| `mad refresh DOC --no-keychain --credentials u:p` | the same one-use modes | No keychain read is implicit in them |
| `mad refresh DOC --rows N` | `mad refresh DOC --rows N` | Preserved; now a session preview that does not publish a truncated generation |
| `mad refresh DOC --host H --port N --database D` | same flags | Now a session-only preview: the saved publication is untouched and the result reports `"published": false` |
| `mad export DOC --format csv --out F` | same | Required `--format` remains required |
| `mad export DOC --credentials u:p ...` | one-use or managed credential mode | Password in argv is refused |
| `mad write DOC --out COPY` | same | `--reproducible` and `--no-clobber` preserved |
| `mad serve` | `mad serve` | Same protocol; an ordinary registry command |
| legacy exit 3 (database unreachable) | rev 5 exit 4 (`E_SOURCE`/`E_CREDENTIAL`) | One vocabulary |
| legacy `--json` raw objects | one success/failure envelope | `version --json` remains the identity object |

Aliases (`madql run`, `madql check`, `madql plan`) resolve to the same registry
spec and therefore the same validation and semantics. No alias has its own
implementation.

## 3. Document ownership corrections

The Stage 1.1 `serve` refresh saved the working definition before publishing so
the receipt named the file. That is removed:

* a refresh never writes the document;
* a dirty working definition, or a refresh with a session-only endpoint or
  transport override, stages its rows in a private session cache and reports
  `"published": false`;
* a clean definition with no override publishes through the ordinary receipt
  transaction;
* an explicit `write` is the only save, and it refuses to overwrite a file that
  changed on disk after the session opened it;
* a save of an unchanged definition is a no-op, so it cannot invalidate a
  receipt without changing the definition;
* a session preview is never promoted by save; the next refresh under the saved
  definition publishes it.

The record for sessions, recovery boundaries and the ownership rules is
[`MAD_DOCUMENT_LIFECYCLE.md`](MAD_DOCUMENT_LIFECYCLE.md).

## 4. Modern publication format

`MADCLIGenerations.m` writes a durable `publication-format.json` marker:

```json
{"version":1,"format":"mad-generation","state":"committed"}
```

A transition starts with a `pending` marker naming the prior format
(`legacy`/`modern`/`none`) and the stable map digest it started from. The receipt
is still the commit point; the committed marker is written and flushed before
the refresh answers success. A missing receipt now fails closed when the marker
is committed, when a retained generation map exists, or when a pending
transition began from a modern or absent publication. A pending transition that
began from a legacy publication and whose stable map is unchanged may still be
read as that legacy publication, which is what makes a failed upgrade roll back
and an interrupted upgrade readable.

## 5. Query session lifetime

`MADSQLQueryCompiler`/`MADQLExecutor` now pass the source session to literal
construction. `MADDatabaseSQLProtocol` gains
`-newSafeLiteral:onConnection:`; MySQL and PostgreSQL escape through that
connection rather than only through the driver's first ambient session. A
multi-leaf program therefore escapes every leaf with its own live session, and
the driver still closes its connection exactly once.

Live evidence is in `CLI/Tests/run-live-tests.sh`: a two-leaf MySQL program under
`NO_BACKSLASH_ESCAPES` returns the backslash-bearing row on repeated runs.

## 6. Credential and transport identity

`MADEndpointDescriptor` gains an optional `trustAnchorSha256` (the CA bundle's
content digest) and `fingerprintVersion`:

* no trust anchor: the exact historical `MAD-ENDPOINT-V1` digest;
* a trust anchor: `MAD-ENDPOINT-V2`, the same fields plus the trust anchor.

A binding, profile and secret envelope therefore authorize a CA by content. The
same bundle at another path is the same endpoint; another bundle is a mismatch.
Existing system-trust records keep working unchanged.

MySQL `require` now enables the connector's pre-authentication TLS check and
installs a verification callback that declines certificate judgement; the
connector's verification status is cleared so the self-signed-certificate login
path does not reject the session after the TLS guarantee was met. `prefer`
requests TLS and accepts a server that cannot provide it.

## 7. Acceptance index

| Requirement | Evidence |
|---|---|
| One dispatcher | process suite; `capabilities`/`contract` include `serve`; no legacy symbols remain |
| Refresh leaves documents unchanged | `refresh-leaves-document-unchanged`, `failed-refresh-leaves-document-unchanged`, serve hash checks |
| Unsaved definitions refresh | serve protocol: standard report edits, refresh, `published:false` |
| Session-only overrides are transient | live suite: override refresh does not replace the published generation; serve open override tests |
| Session isolation | serve: a second session sees no rows from the first session's preview |
| Explicit save / Save As | serve: Save persists, Save As preserves the original, unchanged Save is a no-op |
| Read-only source | `refresh-read-only` |
| Modern vs legacy cache | `marker-committed`, `receipt-missing`, `legacy-cache-read`, `legacy-upgrade-*`, `interrupted-first-publication` |
| Session-aware literals | live `MySQL multi-leaf session-aware literals` |
| Verified transport | live `MySQL verified transport`, `MySQL required encryption`, `PostgreSQL verified transport` |
| Identity and trust rejection | live `MySQL untrusted CA`, `PostgreSQL untrusted CA`, `PostgreSQL certificate identity`, `required encryption` |
| FreeTDS guarantee | live `SQL Server verify-full is unsupported` |
