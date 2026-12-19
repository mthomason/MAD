# Stage 3E.3A — Owner decisions (recommendation package)

**Base:** `6002a15e1739acff14deaf0bc1393850df527c65` (merge of PR #126; verified ancestor of `origin/master`).
**Status:** research and characterization complete; **nothing below is approved** and no production code changed.
**Evidence:** curated evidence is in the private Stage 3E.3A package (`REPORT.md`, `EVIDENCE-INDEX.md`,
`UI-PROPOSALS.md`, reproducible probes in `probes/` and the sanitized review ZIP); the source-verified
record is in [STAGE3E3A_TYPED_FIELD_JOURNEY.md](STAGE3E3A_TYPED_FIELD_JOURNEY.md).

## Existing approved policy and owner clarification (not reopened here)

Exact decimal ≤38/38 with explicit refusal, no silent approximation; presentation never changes
ordering, grouping, filtering, joins, aggregation or raw values; published results correspond to a
coherent generation; legacy caches are never silently reinterpreted; offline reads stay offline;
reviewed-generation pins never substitute generation B for A; credentials never enter documents or
caches; the original `.mad` is never implicitly rewritten. `DESIGN-003`, `004`, `007`, `008` and
the new `DESIGN-011` remain pending owner decisions; this package supplies evidence for them, not
approval.

Owner clarification: Query Designer report grouping establishes a logical report group for local
report/cache organization over materialized detail rows. It does not request relational SQL
`GROUP BY` from the provider. Relational `GROUP BY`, relational `ORDER BY`, report group hierarchy
and traversal, detail ordering within groups, group boundary equality, join equality/SQL NULL and
presentation formatting are independent semantics. A difference between query result order and
report traversal order is not by itself a defect (details in `DESIGN-011`).

## Recommended choices for DESIGN-008 (and cross-cutting decisions)

1. **Versioned logical-kind contract (DESIGN-008 #1) — approve, versioned, legacy-default.**
   Add an explicit logical kind (`Date`, `Time`, `LocalTimestamp`, `Instant`, `OffsetTimestamp`,
   `Duration`; `CalendarInterval` separately if PostgreSQL `interval` months/days are to be typed)
   plus input encoding, declared precision (0–7 supported provider digits) and range metadata to
   schema/cache metadata and publication receipts. Default old documents/caches to legacy; migrate
   only by an explicit reviewed refresh into a new generation; legacy rows are labelled approximate
   and never converted back to dates.
   **Corrected representation assessment (base `6002a15e1`, `probes/temporal_precision_probe.py`,
   100,000 values at SQL Server 100 ns precision):**
   - A fixed-width **6** fractional-digit text proposal is lossy: it preserved only 9,937/100,000
     values (lost 90,063 seventh digits) and cannot preserve `datetime2(7)`/`datetimeoffset(7)`.
     Reject it for the general contract.
   - **Fixed-width 7-digit text** (`YYYY-MM-DDTHH:MM:SS.fffffffZ` for Instant UTC; offset-less text
     for civil Date/Time/LocalTimestamp) is exact, chronologically orderable and equal across
     offsets: 100,000/100,000 exact, indexed range p50 ~0.0067 ms, 7.43 MB table+index for 100k
     rows (table 3.72 MB + index 3.70 MB). A 9-digit fixed variant is also exact at 7.86 MB (+0.43 MB
     for future nanosecond headroom); choose 7 for supported providers unless future-proofing is
     preferred. Civil Date/Time/LocalTimestamp must be separate kinds with no implicit zone.
   - **Exact int64 100 ns ticks** (per kind; epoch/range declared) are exact/orderable/equal and
     compact: 3.39 MB table+index (1.70 MB table + 1.68 MB index), range p50 ~0.0065 ms. From
     0001-01-01 they cover the full SQL Server 0001–9999 range (max `3,155,378,975,999,999,999`;
     headroom to int64 max `6,067,993,060,854,775,808`; ~29,227 years from year 1). They do **not**
     cover the full PostgreSQL timestamp range (4713 BC–294276 AD) with one int64 column.
   - **Split day + intraday ticks** (`INTEGER day`, `INTEGER ticks`, composite index) preserves wide
     date ranges and 100 ns exactness: 3.79 MB table+index, indexed day range p50 ~0.0066 ms,
     equality 10/10; costs a second column and composite predicates/ordering.
   - **Offset timestamps:** preserve the original offset separately (e.g. signed offset minutes
     `INTEGER`) while ordering/equality key the normalized UTC instant (fixed7 text or int64 ticks).
     UTC fixed7 + offset: exact including offsets, equality 10/10, ordering true, 7.69 MB; UTC ticks
     + offset: exact, equality 10/10, 3.65 MB. Storing offset-bearing local text verbatim misorders
     chronologically and gave equality 5/10 for the same instant at two offsets; do not use it as
     the order/equality key.
   - **Duration:** signed int64 100 ns ticks are exact/orderable/compact (2.99 MB; covers MySQL
     ±838:59:58.000001 extremes). PostgreSQL `interval` with months/days needs structured calendar
     components, not a sub-day tick count; do not silently convert.
   - Keep existing `TEXT COLLATE MAD_DECIMAL` for Decimal. Reject REAL epochs and 6-digit text for
     new typed temporals. Store exact 7-digit canonical values (or exact integer/split equivalent)
     with declared precision/range metadata; surface original precision for display without
     rounding/truncating stored values; refuse values outside the declared range/precision.
2. **SQLite ambiguous declarations (DESIGN-008 #2).** New authoring maps declared `DATE`/`DATETIME`/
   `TIME`/`TIMESTAMP` to typed kinds only when the stored text validates as canonical (invalid or
   numeric storage is an explicit refusal, never guessed from magnitude). `NUMERIC`/`DECIMAL`
   without `MAD_DECIMAL`, `MONEY`, `BOOLEAN`, typeless/unknown declarations stay legacy
   Number/Float/Blob unless the author makes an explicit per-field **Interpret as** choice.
   Ambiguous encodings (for example `DDMMYYYY` with zero-padding, Unix seconds vs milliseconds)
   require an explicit encoding and strict validation (leap/Gregorian, invalid `31022026` refused).
   Evidence: today `DATETIME '2013-03-10 00:00:00'` becomes `2013` on the classic path and
   `E_UNREPRESENTABLE` on the modern path; raw `DDMMYYYY` orders `1012026, 15062025, 31122024`,
   the inverse of chronological order. Presentation never implies interpretation.
3. **Unsigned, currency and numeric edges (DESIGN-008 #3).** Exact-or-refuse everywhere: MySQL
   unsigned values above `INT64_MAX` become exact Decimal text when the provider can cast losslessly,
   otherwise an explicit refusal — never wrap (today `BIGINT UNSIGNED` max reads `-1`);
   `MONEY`/`SMALLMONEY`/PG `money` become exact Decimal at declared scale via server text paths in a
   versioned mapping (today SQL Server `MONEY 972.7850→972.785`, max `…5807→…6`); SQL Server
   `binary`/`varbinary`/`image`/`uniqueidentifier` return exact bytes/text instead of NULL;
   `datetimeoffset` preserves both the instant and original offset (today it drops the offset and
   labels wall clock `Z`); fractional/time/duration/BIT/NUL/invalid-UTF-8/empty-blob losses are
   explicit or exact. Continue refusing negative zero in numeric caches (or store exact text/Decimal
   only by explicit policy). **Classification:** MySQL BIT has confirmed wrong observed values
   (`BIT(16)=1`→False, `256`→True; lost bitmask) and a separate source-level memory-safety finding
   that must be handled through the private `SECURITY.md` advisory process; no detailed exploit or
   memory diagnostic is published here. Immediate containment (safe length/bounds handling or
   explicit refusal) should be prioritized in the next production assignment.
4. **Export and JSON versioning (DESIGN-008 #4, DESIGN-003).** Keep legacy v1 export bytes; add a
   versioned canonical export contract (ISO temporal text; exact decimals and integers outside the
   JSON safe range as strings with type/encoding metadata, or an explicit decimal token). Fix
   `mad serve node-result` to encode exact decimals without `double` (today 38-digit value becomes
   `1.2345678901234569e+27`, 18,4 becomes `…568`) and to encode binary as base64 (today any BLOB
   fails the whole response with `Invalid type in JSON write (_NSInlineData)`). Fix report JSON/WPF
   parsing: today JSON.parse turns `i64_max` into `9223372036854776000`, JS loses >2^53, and WPF
   `GetDecimal()` silently turns a 38-digit decimal into `1234567890123456789012345678.1`.
5. **Presentation defaults and override (DESIGN-008 #5).** Add a shared presentation descriptor with
   a **field display default** inherited by placements and a per-element **Override** + **Reset to
   inherited**; two placements of one field can render differently without affecting typed
   ordering/grouping/export. Persist explicit locale; show a zone choice only for `Instant`; keep
   presets + optional validated pattern and a sample/invalid-value preview. Extend layout interchange
   to round-trip formatting (today `layout emit` omits `numericFormat` and `layout apply` silently
   drops it). Ship the same Format/Interpret controls on AppKit, UIKit and WPF in each slice.
6. **Report grouping/order architecture and one typing rule (cross-cutting, DESIGN-011).** Preserve
   the owner clarification: query report grouping (`RptqQueryGroup`) is local cache/report ordering
   and band ownership over materialized detail rows; the legacy provider SQL emits no GROUP BY/ORDER
   BY; relational `GROUP BY`/`ORDER BY` and `REPORT GROUP BY` metadata are distinct. Cache
   `LSASC`/formatter boundary equality agree (both `MADStringOrderedCompareUTF8`) for nested groups;
   NULL vs empty are distinct groups that both render blank; folded-equal keys stay contiguous
   (no reopened groups within a parent). `BUG-053` is retained only as a confirmed defect where
   group-scoped aggregate/lookup predicates use binary SQLite `=` instead of the report collation,
   producing wrong totals for case/accent variants. Proposed future report order (not approved):
   (1) outermost group ordering, (2) successive nested group ordering, (3) explicit detail ordering,
   (4) stable cached row ordinal final tie-breaker; define typed comparator/NULL placement and test
   each level. Group/detail ordering over already-materialized fields could be local with no provider
   request, but `MADPublicationRowSemanticsFingerprint` currently hashes `RptqQueryGroup` and
   `RptqQuerySort` and definition/query changes require refresh/revalidation; decide separation of
   row-set identity from local order metadata. `MADQL REPORT GROUP BY` is persisted/validated/emitted
   but not bridged to `RptqQueryGroup` bands today; decide bridge semantics. `DDMMYYYY`,
   month-of-year and year-month remain explicit semantic/derived operations, never display side
   effects.
7. **Expressions and conditional style (DESIGN-004/DESIGN-007).** Do not adopt Scrimpter's runtime:
   doubles + locale formatting, soft NULL, process-global hooks, no data binding/cancellation and
   Xcode-only build fail MAD's guarantees. Salvage only ideas/grammar diagnostics. If formulas or
   conditional styles are authorized later, share/extract MADQL's pure typed value operations
   (compile-once plan, exact decimals, SQL 3-valued NULL, stable field IDs, bounded/cancellable
   evaluation, Apple/GNUstep) and define conditional appearance as its own contract. No evaluator,
   editor or language expansion now.

## Immediate production priorities (not implemented here)

1. **Private security triage/containment for MySQL BIT** (observed wrong values are separate from
   the source-level memory-safety finding; use `SECURITY.md`, no public exploit details).
2. **Exact-value correctness at existing boundaries:** revision-5 Decimal schema rendering/aggregates
   (`BUG-051`), report/serve/WPF JSON exactness and binary crash (`BUG-052`), plus group-scoped
   aggregate/lookup collation (`BUG-053`) before broader schema work.
3. **Temporal contract correction:** require ≥7 fractional digits (or exact int/split equivalent),
   preserve original offset separately for `datetimeoffset`, and record precision/range/kind metadata.
4. **Presentation/layout interchange:** restore numeric formatting round-trip (`BUG-054`) and shared
   field-default/override controls. Duplicate cache index removal (`DEBT-012`) is lower priority and
   must be measured before/after; its current cost is 15.50% potential / 30.99% total index storage,
   not a realized saving.

## Smallest useful next change and sequence (each slice ships UI + CLI + tests + rollback)

1. **Slice A — Exact values across existing boundaries (no new logical kind, no cache change).**
   UI: the Format card above (inherits/override/reset, two placements on all three apps; existing
   numeric formatting is the first live body) + Interpret read-only badge. CLI/serve: fix revision-5
   Decimal schema kind (BUG-051), exact JSON/`node-result` encoding + binary base64 (BUG-052),
   layout interchange formatting (BUG-054), group aggregate/lookup collation (BUG-053), old client
   refusal for the new export/capability; keep v1 bytes. Tests: fixture ledger/nested grouping, WPF
   parse probe, pinned/legacy receipt checks. Rollback: capability/version gate; legacy read paths
   retained. Private security containment for MySQL BIT runs separately under the security process.
2. **Slice B — Versioned logical-kind cache and Interpret-as flow.** UI: Interpret sheet becomes
   editable (logical kind, encoding, validation/error preview, Refresh required banner, legacy
   read-only state), same on all three apps; CLI/serve: revisioned schema/cache/receipt metadata,
   canonical encodings with ≥7 fractional digits and separate offsets/range metadata, declared
   SQLite temporals, migration/refresh handoff, version negotiation and old-client refusal; tests:
   exact/order/index/range probes including 100 ns and offset preservation, legacy refusal, rollback
   via format revision and untouched original document.
3. **Slice C — Provider edge conformance.** MySQL unsigned/BIT value semantics/TIME/TIMESTAMP(6)/
   empty/NUL, SQL Server binary/uniqueidentifier/MONEY/datetimeoffset/NUL, PG numeric/temporal
   precision — exact or explicit refusal, with provider-specific diagnostics and the same
   Format/Interpret surfaces (read-only badge when unsupported). Rollback: legacy mapping remains
   under the legacy revision.
4. **Slice D (only if authorized) — Bounded expression/conditional appearance contract.** Factor
   shared typed operations from MADQL; authoring UI ships together with evaluation and CLI/serve
   semantics or stays read-only/preserved-text.

## Main uncertainties / untested

- Windows WPF interactive controls were not exercised over SSH; WPF acceptance tests passed
  (25 client + 229 WPF tests against packaged CI engine asset `ci-windows-engine-f645c14d`
  SHA-256 `8b3db723…aa7f`, whose revision `f645c14d` predates and is not built from base
  `6002a15e1`), and the parse probe mirrors `MadReport.cs`/`NodeResult.cs`. No live WPF GUI
  screenshot; do not treat those tests as base-engine verification.
- Linux/GNUstep headless source was not rebuilt for this docs-only branch; binding suites were run
  from base sources on Apple and in the existing GNUstep image (see the evidence package logs), and
  prior Stage 3B financial evidence is referenced. iOS full composition is out of scope; only
  ordinary iOS Viewer/Format controls were exercised (iPhone 17 Pro simulator).
- Live provider probes used synthetic, uniquely named scratch databases (dropped) and restored
  container states; replay is opt-in (`run_live_probes.py --live`) and requires synthetic lab
  credentials. Some provider paths remain source-only (e.g. SQL Server timestamp/rowversion). No
  production files were changed, so performance numbers are the unchanged base baseline for future
  comparison.
- The compact review ZIP includes sanitized reusable probe scripts and instructions verified from a
  clean temporary directory; raw logs, host preferences, lab config and private security details
  remain in the private evidence directory, not GitHub.
