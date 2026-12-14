# CLI Stage 1 — implementation coverage

**Status:** maintained during `feat/cli-query-platform`. Internal; not published.
**Source of requirements:** revision 5 intake design (2026-12-12) and command
catalog, plus the repository's `docs/developers/cli.md`, `cli-spec.md`,
`madql-spec.md` and `data-sources.md`.

> **Update (2026-12-14):** This is the historical Stage 1 coverage snapshot
> (2026-12-12/13). On current master (PR #111 merged) the narrow Stage 2
> authoring profile is implemented, including `check --for-save` and
> `madql save|emit|apply`, along with `create`, `layout`, `compose`, `sources`,
> `labels` and `diff`; the public stable release remains 0.8.0. Rows, `pending`
> cells, the "Later engagements" table and the "Not implemented" list below
> describe the Stage 1 snapshot and are superseded where they say Stage 2
> authoring is not implemented. See [the Stage 2 acceptance
> ledger](CLI_STAGE2_ACCEPTANCE.md), [public CLI
> documentation](../../developers/cli.md), and [MADQL
> specification](../../developers/madql-spec.md). Hosted Windows CI and its
> pinned engine asset were repaired by the 2026-12-14 maintenance update; the
> Windows notes below are historical.

Status values:

- **Existing** — shipped before this engagement; preserved.
- **S1** — in scope for this engagement.
- **S2**, **S3** — belong to the later authoring/automation engagements.
- **Out** — explicitly not a product requirement.

Verification columns: `unit` (XCTest/fixture), `cli` (process-level test), `mac`,
`linux`, `win`. `—` means not applicable; `pending` means not yet verified.
Update the row when evidence changes; a claim without a test is `pending`.

## 1. Compatibility baseline

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| C01 | Existing commands keep their names and useful syntax; one canonical implementation validates and executes them | S1.2 (supersedes byte identity) | command registry | process suite, contract suite | pending | pending | pending |
| C02 | Existing document formats and store revisions unchanged | Existing | no format change | MAD suite | pending | pending | pending |
| C03 | Existing refresh/materialization preserved | Existing | shared refresh chain | MAD suite | pending | pending | pending |
| C04 | Existing exporters and their contracts preserved | Existing | registry unchanged | exporter fixtures | pending | pending | pending |
| C05 | `serve` protocol methods/wire shapes preserved | Existing | untouched | serve protocol test | pending | pending | pending |
| C06 | WPF consumers keep working | Existing | serve unchanged | Windows client | pending | — | pending |
| C07 | macOS/iOS app behavior unchanged | Existing | additive only | app suites | pending | — | — |
| C08 | Passwords are never accepted in argv | S1.2 (supersedes legacy retention) | AUTH gate | process suite | pending | pending | pending |
| C09 | Every invocation reports the rev 5 exit vocabulary | S1.2 (supersedes legacy 0–5) | one exit map | process suite | pending | pending | pending |

## 2. Native macOS CLI

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| M01 | Native `mad` binary outside the Simulator | S1 | `Mac/build.sh --cli` | smoke | pending | — | — |
| M02 | Same engine as the app, headless document | S1 | `MADHeadlessDocument` on macOS | scenario | pending | — | — |
| M03 | Practical build/install/debug | S1 | build script + install mode | docs test | pending | — | — |
| M04 | Simulator route retained for development | Existing | `CLI/build.sh` | smoke | pending | — | — |

## 3. Command architecture and discovery

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| D01 | Single command registry drives parser/help/contract/completion | S1 | `MADCLICommandRegistry` | unit | pending | pending | pending |
| D02 | Contextual help and executable examples | S1 | `help` | cli | pending | pending | pending |
| D03 | `version --json` additive identity | S1 | version | cli | pending | pending | pending |
| D04 | `capabilities --json` runtime truth | S1 | capabilities | cli | pending | pending | pending |
| D05 | `contract [COMMAND]` JSON schema index | S1 | contract | cli | pending | pending | pending |
| D06 | Completion scripts from local metadata | S1 | completion | cli | pending | pending | pending |
| D07 | `doctor` diagnostics | S1 | doctor | cli | pending | pending | pending |
| D08 | Consistent parsing, `--`, duplicates, exit codes | S1 | parser | unit | pending | pending | pending |
| D09 | Structured JSON success/failure envelopes | S1 | outcome | cli | pending | pending | pending |
| D10 | Typed diagnostics with codes/spans | S1 | diagnostics | unit | pending | pending | pending |
| D11 | Noninteractive execution; no prompts by default | S1 | input gate | cli | pending | pending | pending |
| D12 | Runtime format/driver discovery | S1 | formats/capabilities | cli | pending | pending | pending |
| D13 | Do not advertise unimplemented capabilities | S1 | registry | unit | pending | pending | pending |
| D14 | `--quiet`/`--verbose`, `--color`, `NO_COLOR` | S1 | presentation | cli | pending | pending | pending |

## 4. Credential architecture

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| K01 | Portable non-secret source definitions | S1 | bindings/source model | unit | pending | pending | pending |
| K02 | Explicit profiles and bindings, no global default | S1 | index model | unit | pending | pending | pending |
| K03 | Secure interactive entry (`--prompt`, /dev/tty) | S1 | input | cli | pending | pending | pending |
| K04 | Redirected one-use input, bounded and strict | S1 | input | cli | pending | pending | pending |
| K05 | One-use credentials, endpoint-pinned | S1 | input + resolver | cli | pending | pending | pending |
| K06 | Native user store: Apple Keychain | S1 | provider | integration | pending | — | — |
| K07 | Native user store: Windows Credential Manager | S1 | provider (Win32) | unit | — | — | pending |
| K08 | Secret Service optional adapter (Linux) | S1 | explicit unsupported provider | capability test | — | pending | — |
| K09 | Service map + credential directory | S1 | provider | unit/cli | pending | pending | pending |
| K10 | systemd credential directory support | S1 | `CREDENTIALS_DIRECTORY` | unit | — | pending | — |
| K11 | Status/list/check offline, no unlock | S1 | commands | cli | pending | pending | pending |
| K12 | Verification and rotation | S1 | commands | cli | pending | pending | pending |
| K13 | Sharing between sources only by explicit link | S1 | link/uses | cli | pending | pending | pending |
| K14 | Endpoint v1 normalization + digest vector | S1 | endpoint model | unit | pending | pending | pending |
| K15 | Changed endpoint rejected before secret release | S1 | resolver | cli | pending | pending | pending |
| K16 | Two accounts on one endpoint | S1 | binding key | cli | pending | pending | pending |
| K17 | Credential migration from legacy stores | S1 | migration path | cli | pending | pending | pending |
| K18 | No plaintext MAD password database | S1 | design invariant | review | — | — | — |
| K19 | Redaction of secrets from all surfaces | S1 | errors/logging | cli | pending | pending | pending |
| K20 | Headless provisioning without a desktop | S1 | service map | cli | pending | pending | pending |

## 5. Standalone MADQL

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| Q01 | Program parser + canonical diagnostics | S1 | `MADQLParser` | unit | pending | pending | pending |
| Q02 | Named sources and binding by file/document | S1 | binder | unit/cli | pending | pending | pending |
| Q03 | Schema discovery for validation (`sources schema`) | S1 | sources command | live | pending | pending | pending |
| Q04 | Static validation and `check` levels | S1 | checker | unit/cli | pending | pending | pending |
| Q05 | `plan` stages, dialects, warnings, no data query | S1 | planner | unit/cli | pending | pending | pending |
| Q06 | Leaf projection and aliases independent of layout | S1 | compiler | unit | pending | pending | pending |
| Q07 | Joins (INNER/LEFT/RIGHT/FULL) with one equality | S1 | executor | unit | pending | pending | pending |
| Q08 | Predicates (flat AND, six operators) | S1 | executor | unit | pending | pending | pending |
| Q09 | Local relational composition across sources | S1 | executor | integration | pending | pending | pending |
| Q10 | Multi-source execution, shared nodes once | S1 | executor | integration | pending | pending | pending |
| Q11 | Ordering (`ORDER BY`) and stable pagination | S1 | executor | unit | pending | pending | pending |
| Q12 | Aggregation and grouping with exact decimals | S1 | local aggregate | unit | pending | pending | pending |
| Q13 | NULL and type handling contract | S1 | result model | unit | pending | pending | pending |
| Q14 | Resource limits and cancellation | S1 | executor | cli | pending | pending | pending |
| Q15 | Actionable errors with source/field/span | S1 | diagnostics | unit | pending | pending | pending |
| Q16 | Unsupported semantics fail clearly | S1 | checker | unit | pending | pending | pending |
| Q17 | Two SQLite databases, standalone | S1 | demo | cli | pending | pending | pending |
| Q18 | MySQL + PostgreSQL standalone | S1 | drivers | live | pending | pending | pending |
| Q19 | No stored report required | S1 | run | cli | pending | pending | pending |
| Q20 | Sound foundation for save into `.mad` | S1 | engine model | design | — | — | — |
| Q21 | Parameters (declared slots, JSON values) | S1 | parser/executor | unit | pending | pending | pending |
| Q22 | `mad madql run/check/plan` aliases | S1 | registry | cli | pending | pending | pending |
| Q23 | No second query engine | S1 | shared dialect/drivers | review | — | — | — |

## 6. Existing report operation

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| R01 | `inspect` container + graph + cache status | S1 | inspect | cli | pending | pending | pending |
| R02 | `describe` captured schemas and outputs | S1 | describe | cli | pending | pending | pending |
| R03 | `query` generated SQL / composition graph | S1 | query | cli | pending | pending | pending |
| R04 | Node selection by ID / root | S1 | node resolver | cli | pending | pending | pending |
| R05 | `validate` integrity, optional live drift | S1 | validate | cli | pending | pending | pending |
| R06 | `refresh` publishes a generation | S1 | refresh | cli | pending | pending | pending |
| R07 | `result` reads published rows offline | S1 | result | cli | pending | pending | pending |
| R08 | Freshness and generation identity | S1 | manifest | unit/cli | pending | pending | pending |
| R09 | Pinned export of one reviewed generation | S1 | export | cli | pending | pending | pending |
| R10 | Failed refresh never substitutes a prior result | Existing/S1 | staged publish | fault test | pending | pending | pending |
| R11 | Zero rows distinct from failure | S1 | outcome | cli | pending | pending | pending |
| R12 | Ordinary and composed reports | Existing | engine | integration | pending | pending | pending |
| R13 | `--max-age-seconds` staleness | S1 | result/export | cli | pending | pending | pending |
| R14 | Layout inspection (`layout emit`) | S2 | — | — | — | — | — |

## 7. Terminal rendering and export

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| T01 | Readable default table | S1 | table renderer | unit/cli | pending | pending | pending |
| T02 | Numeric alignment, decimals, large IDs | S1 | renderer | unit | pending | pending | pending |
| T03 | NULL vs empty vs zero vs false | S1 | renderer | unit | pending | pending | pending |
| T04 | Unicode display widths, graphemes, truncation | S1 | renderer | unit | pending | pending | pending |
| T05 | 25-row default, explicit cap, omitted count | S1 | renderer | cli | pending | pending | pending |
| T06 | `--vertical`, `--width`, `--columns` | S1 | renderer | cli | pending | pending | pending |
| T07 | Pipe output identical, no color, no pager | S1 | renderer | cli | pending | pending | pending |
| T08 | CSV/JSON/NDJSON row output | S1 | row writers | cli | pending | pending | pending |
| T09 | Existing seven document exporters preserved | Existing | registry | fixtures | pending | pending | pending |
| T10 | Export format availability reflects build | S1 | formats | cli | pending | pending | pending |
| T11 | New exporter requires no command edits | S1 | test exporter | cli | pending | pending | pending |
| T12 | `--out -` only for streamable formats | S1 | writers | cli | pending | pending | pending |
| T13 | `--no-clobber` and atomic outputs | S1 | publisher | cli | pending | pending | pending |

## 8. Localization

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| L01 | Message registry with IDs/placeholders/plurals | S1 | registry | unit | pending | pending | pending |
| L02 | Locale selection and fallback | S1 | localization | unit | pending | pending | pending |
| L03 | Localized help/diagnostics/prompts/table headings | S1 | catalogs | cli | pending | pending | pending |
| L04 | Invariant machine contract | S1 | design + tests | cli | pending | pending | pending |
| L05 | en, zh-Hans, ja, pt-BR, de, es resources | S1 | catalogs | unit | pending | pending | pending |
| L06 | `locales list` | S1 | command | cli | pending | pending | pending |
| L07 | Report translation workflow | S2 | — | — | — | — | — |

## 9. Demonstration and documentation

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| E01 | Offline two-source demo | S1 | demo | cli | pending | pending | pending |
| E02 | `--out DIR` runnable example | S1 | demo | cli | pending | pending | pending |
| E03 | Installation/first-use/query/source/credential/report/export docs | S1 | docs | docs check | pending | pending | pending |
| E04 | Every documented example executed | S1 | examples test | cli | pending | pending | pending |
| E05 | Public docs reflect implemented behavior | S1 | docs | review | — | — | — |

## 10. Windows and CI

| ID | Requirement | Status | Implementation | Tests | mac | linux | win |
|---|---|---|---|---|---|---|---|
| W01 | Audit current Windows build/verification | S1 | record | — | — | — | pending |
| W02 | Native Windows engine from the revision under test | S1 | workflow | CI | — | — | pending |
| W03 | WPF app verification separated | S1 | workflow | CI | — | — | pending |
| W04 | No weakening of existing CI | S1 | workflows | review | — | — | — |
| W05 | Windows workstation handoff if needed | S1 | handoff doc | — | — | — | — |

## 11. Later engagements (not Stage 1)

> **Superseded (2026-12-14):** This table records Stage 1's stage assignment.
> The Stage 2 document, query, layout, composition and source-migration commands
> listed here are now implemented on master (PR #111, narrow editing profile;
> public stable release remains 0.8.0). Jobs, interactive shell, completion
> packaging, agent host (`mcp`) and report translation workflow remain later
> work/Stage 3 where still unimplemented; see [public CLI
> documentation](../../developers/cli.md) §3.10 and §3.12.

| Area | Commands | Stage |
|---|---|---|
| Document creation | `create`, `madql save` | 2 |
| Query editing | `madql emit/apply`, `diff` | 2 |
| Layout | `layout emit/init/check/apply/verify/preview`, `labels` | 2 |
| Composition | `compose init/check/build` | 2 |
| Schema migration | `sources capture/compare/check/apply` | 2 |
| Jobs/delivery | `job check/run/status/retry` | 3 |
| Interactive | `shell`, completion packaging | 3 |
| Agent host | `mcp` | 3 |

---

## Evidence snapshot (2026-12-12, branch `feat/cli-query-platform`)

This section supersedes the `pending` cells above where it gives a concrete
result.  Rows not mentioned remain as recorded.

### Implemented command surface

`help`, `version`, `capabilities`, `contract`, `completion`, `doctor`, `demo`,
`run` (alias `madql run`), `check` (alias `madql check`), `plan`
(alias `madql plan`), `sources list|show|test|schema`, `inspect`, `schema`,
`describe`, `query`, `validate`, `refresh`, `result`, `export`, `write`,
`formats list|show`, `locales list`, `credentials status|add|list|check|remove|link|uses|rotate|enable|disable|delete|template`,
and `serve` as an ordinary registry command.  `refresh` accepts per-invocation endpoint overrides
(`--source`, `--host`, `--port`, `--database`); they apply to that run only,
do not rewrite the document or a credential binding, and stage the rows in a
private session cache rather than replacing the saved publication.  Stage 1.2
removed the second dispatcher and the legacy credential/transport paths; see
`docs/project/design/MAD_CLI_STAGE1_2.md`.

Not implemented and not advertised: `create`, `madql save|emit|apply`, `diff`,
`layout *`, `compose *`, `sources capture|compare|check|apply`, `labels *`,
`job *`, `shell`, `mcp`.

**Superseded (2026-12-14):** On master, `create`, `madql save|emit|apply`,
`layout *` (`emit|init|check|apply|verify|preview|kinds`), `compose *`, `diff`,
`sources capture|compare|check|apply` and `labels extract|check` are implemented
and advertised within the narrow editing profile; `check --for-save` is
implemented. `job *`, `shell` and `mcp` remain unimplemented and unadvertised.
See [public CLI documentation](../../developers/cli.md) §3.10 and §3.12.

### Test evidence

| Area | Evidence | Result |
|---|---|---|
| MADQL grammar, checker, executor | `MAD/MADTests/MADQLTests.m` (29 cases) | MAD 833 tests pass on macOS (includes MADQL) |
| Credential model/providers | `MADFoundation/MADFoundationTests/{MADSHA256,MADEndpoint,MADCredentialIndex,MADCredentialProvider}Tests.m` | MADFoundation 273 tests pass |
| Driver suites | MADSqlite3 127 (5 skipped), MADMySQL 123, MADTdsClient 78, MADPostgres 35 | all pass on macOS |
| Row/terminal output | `CLI/Tests/OutputWriterTests.m` + `run-output-tests.sh` | pass |
| CLI localization | `CLI/Tests/LocalizationTests.m` + `run-localization-tests.sh` | 6,497 checks pass |
| CLI process surface | `CLI/Tests/run-cli-tests.sh` | 176/176 pass against the native macOS binary and the installed prefix |
| Cross-database standalone | MySQL `employees` + PostgreSQL `chinook` via a service map | implemented; left join over two servers returns the expected row |
| SQL Server standalone | `SalesLT.Product` over `mad-mssql` | implemented; typed row returned |
| Report refresh endpoint override | `PostgreSQL-Chinook.mad` with `--host/--port/--database` and one-use input | 347 rows; the override does not rewrite the document |
| CLI live suite | `CLI/Tests/run-live-tests.sh` | 9/9 pass in Stage 1.1 (MySQL, PostgreSQL, report override, live validate, cross-join, endpoint rejection, SQL Server, catalog reuse, verify-full refusal) |
| Linux headless engine | `./Linux/build.sh --test` | 132/132 ctest entries pass; `MADQLTests` 20 passed, 0 failed, 0 skipped |
| Linux runtime surface | `./Linux/build.sh --verify` | `MADVERIFY 47 passed, 0 failed`, including the Stage 1 command surface |
| Credential endpoint guard | edited binding host in place | `E_CREDENTIAL/endpoint_mismatch` before a connection |
| Corrective pass (review) | malformed program/document, stale cache, COUNT(*), kind propagation, identifier quoting, MySQL BIT/time/error, generation row file, shared-row override, credentials check | all reproduced as fixed with the process suite or a live container |
| Review residuals | Stage 1.1 closed the publication, transport, decimal/temporal, contract and credential-file findings; remaining limits are documented in `docs/developers/cli.md` §3.12 | see the Stage 1.1 acceptance report |
| Two accounts, one endpoint | two MySQL bindings with separate profiles | both bindings resolved independently |
| Rotation | envelope version replaced for one profile | next run used the new account |
| Limits/cancellation | `--max-rows`, `--timeout-ms` | `E_LIMIT`/`E_TIMEOUT`, no partial success |
| Pinned generation | refresh, `result --generation`, `export --generation` | retained map read offline |
| Composed report | `Chinook-Composition.mad` refresh, root and node result/export | root 347 rows; node read offline from the receipt |
| Native macOS CLI | `Mac/build.sh --cli`, installed prefix | `version`, help in six languages, demo and the process suite pass |
| Linux | `./Linux/build.sh` | compile and ctest result recorded in the PR |

### Deliberate decisions made during implementation

1. **Static vs runtime status.** A missing binding during `check`/`bind` is a
   validation failure (exit 6); the same `E_SOURCE` during execution is exit 4.
2. **Local comparison semantics.** Cross-source text equality is exact Unicode
   (SQLite BINARY), not the source collation.  Local joins and predicates over
   exact decimals or binary values are rejected with `E_TYPE`; a leaf's own
   joins and predicates are pushed to its driver.
3. **Aggregation.** `COUNT`, `SUM`, `MIN`, `MAX` and `AVG` are evaluated
   locally after the inputs are materialized, with exact decimal arithmetic.
   Integer `SUM` stays an integer.  Integer inputs to `AVG` return six decimal
   places.  This is one semantic across drivers; it is not pushed down.
4. **Freshness.** `--max-age-seconds` is measured from the publication receipt
   (`publishedAt`), not from per-source read start times; the engine does not
   yet record per-source intervals.
5. **Transport.** Superseded by the Stage 1.1 corrective pass: a network source
   defaults to `verify-full`; MySQL and PostgreSQL enforce the requested chain
   and name policy, FreeTDS returns `E_UNSUPPORTED` for `verify-full` and
   `verify-ca`, and capabilities state the per-driver modes.  SQLite records
   `plaintext`.
6. **Native provider on Linux.** No libsecret adapter is compiled.  The user
   store reports `libsecret_absent`; one-use input and service maps remain
   fully usable.  Do not describe a Linux native store as available.
7. **Service-map metadata checks.** `credentials list/check` validate the map
   without a credential directory and report `secretState: unchecked`; a live
   run still requires the directory.
8. **Help and version.** `mad help` and `mad version` now use the registry-based
   surface.  The seven data verbs keep the shipped dispatcher and byte
   fixtures; help/version are additive and were not an automation contract.
9. **Windows.** The provider and CLI sources are in the Windows build path, but
   this engagement did not execute the native Windows engine.  Hosted CI still
   uses the pinned release asset; it now warns when that asset's source commit
   differs from the checkout and states that the run verifies the WPF client,
   not the native engine.  Native verification is the workstation handoff in
   `CLI_STAGE1_WINDOWS_HANDOFF.md`.

   **Update (2026-12-14):** This is the Stage 1 state. Hosted Windows CI and its
   pinned engine asset were repaired by the 2026-12-14 maintenance update (see
   `.github/workflows/windows.yml` and `docs/project/build/DEVELOPER.md`
   §"The Windows engine asset").
   Native Windows Stage 2 verification is recorded in [the Stage 2
   ledger](CLI_STAGE2_ACCEPTANCE.md).

## Stage 1.1 corrective pass (2026-12-13)

The corrective pass kept the revision 5 design and catalog governing, and
closed the P0 findings from the Stage 1 acceptance report.  The branch remains
`feat/cli-query-platform`; every change is a signed-off commit on the Stage 1
pull request.

| Area | Change | Evidence |
|---|---|---|
| Publication | Receipt is the commit point; publication lock, snapshot, rollback and durable receipt writes; malformed/unsupported/inconsistent receipts are `E_GENERATION`; retained map column count must match the receipt | `CLI/Tests/run-cli-tests.sh`: corrupt, missing, version, fingerprint, node, row and map faults; rollback fault injection; concurrent writers; racing readers; composed nodes |
| Export | Destination preflight before the refresh; render failure reports the committed generation | process suite same-path, blocked-parent and render-failure cases |
| Transport | Secure `verify-full` default; MySQL/PG chain and name enforcement; TDS `E_UNSUPPORTED`; explicit transport flags on refresh/export/credentials add; transport/authentication reasons | live MySQL/PG/TDS probes and `run-live-tests.sh` |
| Query fidelity | Exact decimal overflow/precision/invalid/NULL; numeric decimal ordering; strict decimal literals and integer outputs; MySQL ENUM/SET as text; negative-offset times; quoted dotted/bracketed identifiers; PostgreSQL fractional seconds and offsets | `MADQLTests` 29 Apple cases (20 headless), `MADPostgresTests` 35, `MADDatabaseDataBindingTests` date-family text; live PG all-types |
| Credentials | Service map opens once and rejects symlink, hard link, owner, mode, size and Windows null DACL/extra links (index too); isolated native Keychain lifecycle; managed CA/pin and rotate fixes | `MADCredentialProviderTests` 18 (1 conditional skip); `run-credential-tests.sh` passes with Keychain |
| Contracts | Registry-driven input/success/failure schemas, required options, global options, mutual exclusions and per-driver transport; parser agreement and pre-command option validation | `contract-conformance.py`: 41 contracts, positive and negative cases; 178 CLI process tests |
| Localization | Every catalogued option summary and the four transport diagnostics in six languages; guide translations carry the transport, publication, precision and credential safety facts | 6,497 localization checks; option help verified in German/Japanese |
| Docs | Transport, publication transaction, decimal/temporal behavior, contracts and preflight; translated safety limits and tutorial corrected | `docs/developers/cli.md` and the five translations |
| macOS | CLI, framework suites, serve protocol and application suites | MAD 833, MADFoundation 275 (1 skip), MADAPI 116, MADSqlite3 127 (5 skips), MADFileManager 87, MADExplorer 10, MADBarcodes 31, MADDataStructures 81, MADCocoaExtensions 116 (4 skips), MADMySQL 123, MADPostgres 35, MADTdsClient 78; app unit 112 + UI 1; smoke 27 PASS; CLI 178/178; serve 104/104 |
| Windows | Native build, CLI, client and WPF | `### BUILD OK - 132 executable(s), 0 failures` (131 suites, 1,400 tests); CLI process suite 178/178 at `3b2bcc051`; `Mad.Client.Tests` 25/25; WPF 191/191; Unicode/spaced paths and closed stdin; Credential Manager lifecycle blocked by the SSH network logon (1312) |
| Linux | ctest and runtime verify | 132/132 ctest entries; `MADVERIFY 47 passed, 0 failed` including the Stage 1 command surface and serve 104/104 (`./Linux/build.sh --verify` at `3b2bcc051`) |
