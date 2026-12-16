# MADQL Stage 3B.1 — execution hardening, performance and financial integrity

**Branch:** `feat/madql-stage3b` (PR #114), based on master `48fee6cc0`;
Stage 3B.1 starts at `f28951bf8f50d5c557e8069526b9835dfc024699` and is
integrated on the existing branch. Internal record; excluded from the
published documentation site. Evidence, raw measurements, logs, screenshots and
the review archive live outside the repository in the Stage 3B.1 evidence
directory (`SUMMARY.md` and `results/`).

This record summarizes the Stage 3B.1 remediation of the macOS CI refresh race,
benchmark provenance, streaming export and result memory, financial exact
decimals, typed database parameters, publication/pruning lifecycle, sample
acceptance, persistence hardening and live/historical performance.

> **Implemented in Stage 3C (2026-12-16):** the "no store-format migration is
> introduced" statement in §6 described the Stage 3B.1 state and is now
> superseded: revision 5, container capability `madql-definition`, modern
> candidate-2 persistence/authoring, document parameters and strict receipt
> parameter identity are implemented. The legacy editing-profile hardening below
> remains in force. See `MADQL_PERSISTENCE.md` and
> `MADQL_IMPLEMENTATION_MAP.md`.

## 1. Benchmark provenance correction and enforcement

The Stage 3B record attributed its final clean benchmarks to `96454b81d`, while
the recorded binary (SHA-256 `607e1584…`, built `2026-12-16T00:45:32Z`)
embedded parent `4a1df00e8` with `sourceDirty = true`, 33 seconds before
`96454b81d` was committed. The benchmark ran later when the repository was
clean and the old tooling recorded the mismatch without rejecting it. Exact
byte-equivalence of the pre-commit tree to `96454b81d` is inferred, not
cryptographically proven. The historical JSON evidence is preserved unchanged;
the correction is recorded in `MADQL_STAGE3B.md` and in the Stage 3B.1
`bench-provenance` evidence.

`TestDatabase/payroll/lib/payroll_provenance.py` and `payroll_bench.py` now
collect and enforce expected commit (default `HEAD`), repository cleanliness,
executable path/SHA-256/size/mtime, embedded `mad version --json` versus the
adjacent `MADBuildInfo.plist`, exact twelve-framework identities and packaged
digests, build configuration, and post-run stability. Strict mode (default)
refuses a mismatched/dirty/missing-evidence build before writing a report;
`--provenance dev` / `--allow-dirty-build` is explicitly labelled
`development-build` and is never release-eligible. `scripts/dev/build-info.sh
--frameworks-dir` records `MADFrameworkDigests`, `Mac/build.sh` passes it for
app and CLI, and `scripts/dev/check_framework_freshness.py` rejects framework
products older than their source/header/resource/project inputs. Regression
tests cover clean strict success, dirty refusal, embedded-head mismatch, dev
labelling, stale/missing products and build-info manifests.

## 2. Bounded-memory streaming exports

- **Plain text (`MADReportExporterText`)** performs two bounded passes over the
  pinned snapshot: pass 1 validates rows and computes widths without retaining
  cells; pass 2 streams padded rows through `MADReportExportWriter` (256 KiB
  UTF-8 buffer; atomic sibling staging for files, stdout for nil URL). Output is
  byte-identical on ordinary, composed root/node/stdout, tricky Unicode,
  decimal-scale, elision and NULL cases, standalone MADQL text, and benchmark
  outputs. On the deterministic 8-column benchmark fixture peak RSS is flat
  31–35 MiB at 10k–1m (old 45.8/208.7/887.9/1,821.1 MiB), trading ~1.65–2.31×
  wall time for memory that no longer grows with output.
- **HTML (`MADReportExporterHTML`)** streams through a bounded 256 KiB UTF-8 sink
  with per-page/row autorelease pools. **HTMLFlow** spools the body to an owned
  temporary file (`NSTemporaryDirectory()/mad-html-flow-<UUID>.spool`, bounded
  writes, idempotent cleanup on success/error/exception/dealloc) and streams the
  copy. **JSON report** pools each page. All six London pinned format checksums
  and the 1k/10k/100k benchmark hashes match baseline; 100k Postings RSS fell
  from 482.4/266.0/186.2 MB to 39.3/39.3/39.9 MB for HTML/HTMLFlow/json-report.
- **Atomic CLI stdout staging (`MADCLIRowOutput`)** uses the same owned spool
  pattern instead of `tmpfile()`; output-writer tests assert exact bytes and
  cleanup on success, writer error and raised exception.

Other memory findings and recommendations (layout preview copies, serve inline
capture/node-result transient memory, composed non-root node retention, formatter
layout state, missing result-table indexes, PDF deterministic metadata copy,
PostgreSQL `PQexec` whole-result buffering, crash-left temp directories) are
measured and recorded in the `other-memory` evidence; they remain documented
findings rather than rewrites in this pass.

## 3. Disk-backed standalone MADQL result

`MADQLExecutor` stores the root result table in its existing private SQLite
workspace (`rows.sqlite3`) and returns a lazy `MADQueryResult` whose
`MADQLWorkspaceRowSource` owns the workspace handle/path/directory until the
result is released or `.rows` materializes it. Sequential scans share a cursor
and out-of-order pages use an `INTEGER PRIMARY KEY` lookup; the root table is
counted under `maximumTemporaryBytes`; failures, timeout, cancellation, budget
refusal and empty results close/remove the workspace synchronously. The removed
in-memory compact row store is not retained as a second representation. Exact
decimal/LIKE SQLite callbacks drain per-row autorelease pools, removing a
~1.2 GiB aggregate-step accumulation at 1m rows.

Peak RSS (flagship nested/with, baseline → after): 1k 22.8→22.4; 10k
28.9→28.4; 100k 71.2→57.7; 500k 129.2→59.4/62.2; 1m 200.8→61.9/62.2 MiB.
Ledger nested/with: 100k 200.3→58.8/59.0; 500k 747.8→61.7/62.3; 1m
1272.1→59.8/59.6 MiB. All CSV hashes, row counts and oracle totals
(500k 149,998,513,733 cents; 1k 299,450,090 cents) are byte-identical; small
queries are unchanged. Temp disk rises by the root table within explicit
budgets; default 500k flagship succeeded and default 1m flagship refused
explicitly with `E_LIMIT budget_exceeded` (unchanged contract). `.rows`
materialization, legacy unknown-kind/incomplete-metadata fallbacks and external
whole-result callers remain proportional by design; SQLite sort spill is outside
the temp counter; abrupt termination can leave an OS-temp workspace directory
with no automatic reconciler.

## 4. Financial exact decimals and predicate parity

`MADQueryPredicate` and the drivers fix demonstrated exact-decimal errors:
PostgreSQL non-finite FLOAT/DOUBLE values fail explicitly instead of being
coerced to zero (and direct helpers preserve the token); MySQL FLOAT/DOUBLE no
longer inherit the wire `decimals=31` display hint as fixed scale (only
DECIMAL/NEWDECIMAL carry scale); SQL Server DECIMAL/NUMERIC result columns carry
declared scale from `dbcoltypeinfo()` and snapshot width uses declared
precision; SQLite `MADDataTypeDecimal` results read exact TEXT through
`databaseResultValue:dataType:` rather than `sqlite3_column_double`; SQLite
report predicates compare exact decimals through `mad_decimal_compare()`.

MADQL SQLite source-local pushdown previously compared exact decimals textually
and diverged from local evaluation (predicates, `IN`/`BETWEEN`, ORDER BY, JOIN
keys, grouping, parameters, malformed-row rejection, legacy `NUMERIC`). The
follow-up lowers SQLite source-local queries referencing any
`MADQueryValueKindNumber` field to the exact local/materialized path in
`MADQLBinding` (`queryIsPushableSourceLocal:`), and `MADCLIQueryCommands`
rebinds SQLite sources with the local catalog so field kinds are known (giving
earlier field validation, including `E_FIELD` for unknown fields). Integer/text
pushdown and non-SQLite drivers are unchanged. The differential harness
`TestDatabase/payroll/lib/financial_parity.py` covers live PostgreSQL, MySQL,
SQL Server and a local SQLite fixture; SQLite parity is 100/100 and the full PostgreSQL/MySQL/SQL Server/SQLite matrix is 222/222 pass.

Legacy SQLite `NUMERIC`/`DECIMAL`/typeless mappings, SQL Server
`MONEY`/`SMALLMONEY` and PostgreSQL `money` remain deliberately unchanged.
`docs/project/design/MAD_FINANCIAL_DECIMALS.md` records the supported exact
contract, characterization, versioned migration proposal and acceptance tests,
and the open product decisions (type-aware exact-decimal pushdown performance,
currency-rendering rounding, JSON decimal tokens, legacy publication labelling,
typeless columns, non-finite coverage, provider precision metadata). No existing
document/schema/cache format was migrated in place.

## 5. Typed bound database parameters

`MADDatabaseParameter` and the optional
`executeSQL:withParameters:fieldKeys:onConnection:intoResultTable:withError:` /
`canExecuteSQLWithBoundParameters:parameters:` protocol methods bind typed
values natively where supported; the existing non-parameterized `executeSQL:`
path is unchanged. `sqlParameterPlaceholderForIndex:` returns `?` by default,
`$N` on PostgreSQL and `@pN` on SQL Server. Value construction validates exact
int64 integers, 0/1 booleans, finite decimal syntax and 0–38 precision/scale,
calendar/time/offset temporal grammar, and never echoes values in exception
reasons; TEXT NUL/invalid UTF-8 is refused at driver boundaries without echoing
the value.

Native paths: SQLite `sqlite3_bind_*`; PostgreSQL `PQexecParams` with explicit
OIDs; MySQL prepared `mysql_stmt_prepare/bind_param` with post-execute result
metadata rebuild and shared cancellation; SQL Server FreeTDS RPC
`sp_executesql` (`dbrpcinit/dbrpcparam/dbrpcsend`) with UTF-8 login/result
decoding. Capability queries fall back explicitly to the existing
driver-verified literal path for SQL Server requests over 3500 bytes or empty
strings and PostgreSQL MADQL TIMESTAMPTZ (to preserve caller offset text).
MADQL source execution binds parameters in deterministic traversal order for
repeated/nested/WITH/order cases, plans and traces show placeholders, and
source errors pass recursive parameter-value redaction. Driver mappings,
encoding/temporal rules, ODBC extension design and limitations are recorded in
`docs/project/design/MAD_TYPED_PARAMETERS.md`.

## 6. Document persistence and interoperability

`MADCLIEditingProfile`/`MADCLIDiffCommands` fix verified round-trip defects:
swapped leaf source binding on apply, raw SQL from string values on numeric
predicate fields, lossy crossing-type field comparisons, partial leaf emission
and nondeterministic link/predicate diff ordering. Supported ordered outputs,
aliases, source bindings, projection subsets, predicate operators/literals/NULL,
joins/ON reversal, sort order, decimal scale, node identity and layout/field
references round-trip with a realistic multi-source composition; unsupported
programs refuse before side effects. `MADQL_PERSISTENCE.md` records revision-5
schema/versioning/acceptance decisions and the approval list; no store-format
migration is introduced. **Stage 3C note:** this describes the Stage 3B.1
milestone; revision 5 was implemented subsequently as recorded in
`MADQL_PERSISTENCE.md` §7–9.

## 7. macOS Viewer refresh generation synchronization

The macOS CI smoke step 9c read `lastRefreshError` after a composed 3-row data
table appeared while the operation's main-queue completion (which clears the
previous error) was still pending. `MADMacDocument` now posts refresh
notifications tagged with `MADMacDocumentRefreshGenerationKey` for normal,
composed and early-failure outcomes; `MADMacViewerViewController` tracks active
and completed generations, applies newer document outcomes while superseding a
stale active request, and ignores stale notifications. The smoke test uses
generation-aware begin/wait helpers (no sleeps or timeout changes) across all
refresh waits and adds deterministic held-completion regression tests for
visible-result-before-clear, stale-notification ordering and superseding
document refresh. Full and load runs pass (including artificial CPU load).

## 8. Publication, pruning and concurrency lifecycle

The publication/pruning review fixed nine demonstrated defects: preview
promotion never wrote the shared stable map; retained map validation checked
only column counts; symlink/hard-link aliases allowed export overwrite;
promotion staging lacked flush/marker ordering; orphan SQLite
`-journal/-wal/-shm` companions were never pruned; `mad inspect` reported
damaged modern caches as available; serve node results after promotion lacked
the receipt manifest; Windows cache namespace did not canonicalize short/link
paths; Windows rejected uppercase `.MAD` 8.3 short names. Preview connections
are closed before session-cache cleanup. Verified two-process concurrent
writers/readers/exporters, pinned generations and retained results, slow export
across multiple publications, cancellation/failure/inspect/receipt matrices,
interrupted replacement and SIGKILL recovery, foreign files, bounded two-
publication caches and Windows namespace/open-handle behavior. Remaining
limitations: row-file deep checksum is summary-only, missing marker with valid
receipt is accepted, direct shared-engine and CLI writers do not share the CLI
lock, killed exports can leave `.mad-export-*.part`, and POSIX symlink cache
namespaces are separate.

## 9. Sample reports and application acceptance

`Samples/Reports/Payroll/` contains four relocatable reports whose README
compatibility metadata was corrected to actual container 1.1 (`query-composition`) and store revision 4. Data checks match: 1,000 postings /
299,450,090 cents ($2,994,500.90), region totals, 1,000 employees, 40 centers
and 4 region-period budgets; the regional budget target renders once per
region-period footer (R3 missing blank). Relocated Unicode/space offline copies
verified all four reports through refresh/navigation/export (PDF 33/31/31/31
pages, zero clipping on 24,315 CoreText-measured HTML lines), `verify-
distribution` 47/47, `Samples/check.sh`, AppKit relocation harness 36/36, and
the real interactive macOS app (isolated home/preferences restored, 16
screenshots). The iOS visible-window render-error alert test passed on a
temporary simulator clone. Windows interactive acceptance was not executed
(SSH Session 0 only); headless WPF tests are not represented as interactive
acceptance.

## 10. Live database and historical performance

Live acceptance covers PostgreSQL A/B, MySQL and SQL Server with small
(3,040 source rows → 1,000 result rows) and 500k (1,100,088 source rows →
500,000 root rows) workloads; oracles and CSV hashes match, including a reduced
output workload returning 5 rows from 1,100,088 source rows. App RSS, DB-server
CPU/memory, source reads, temp disk and driver limitations (e.g. MySQL/SQL
Server source-local NULLS ordering refusal) are recorded in the
`live-perf` evidence. The small lab configuration is restored after large runs.

An optimized `-O2 -DNDEBUG` Linux historical comparison against v0.7.0 used
byte-identical regenerated fixtures and retained the old Debug baseline; all
executed export/render hashes match. Refresh/timing results show grouped
queries within historical range (1m grouped −7.6%) while the ungrouped
single-file regression remains (+34–52%); streaming export memory benefits are
preserved and the 100k serve cache stays bounded. Host-load caveats are
documented; no physical iOS measurement is claimed.

## 11. Verification and limitations

Independent review (code-reviewer and silent-failure-hunter) found and closed
18 issues before the final head: provenance validation now rejects unusable or
missing embedded fields and requires cold/warm composed and ordinary refreshes
plus non-skipped PDF evidence; SQL Server validates parameter declarations
before RPC submission and resets a failed pending RPC; row-source read failures
propagate through `MADQueryResult`, table writing and streaming query output
instead of yielding empty rows; publication parent-directory sync failures are
reported, session-cache cleanup is verified, rollback protects restored
generation files, and inspect surfaces receipt diagnostics without changing
its JSON contract; text export verifies both passes observe the same row count
and rejects non-dictionary rows while retaining the existing reported-row-count
contract; stdout and HTML flow spool through private mode-0600 unlinked temp
files and only reach stdout after success; export pins are refcounted in the
engine prune registry and a vanished pinned row file fails closed; authoring
classifies ENUM/BIT literals correctly and emit/apply agree on source symbols.
A regression test covers renamed single-leaf document emit/apply agreement.

Final integrated verification results and the final clean-build measurements
are recorded in the Stage 3B.1 evidence directory (`SUMMARY.md`), together with
the compact review archive. Platform verification covers Apple framework
suites, iOS application/unit tests, macOS CLI/smoke under load, headless Linux
full suite, native Windows engine and .NET/WPF tests, CLI/MADQL/sample/
localization/static gates, independent review remediation and PR CI for the
final head. Remaining limitations and open product decisions are listed in each
section above and in `MAD_FINANCIAL_DECIMALS.md`, `MAD_TYPED_PARAMETERS.md` and
the evidence reports.
