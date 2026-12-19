# Stage 3E.3A — Owner decisions (recommendation package)

**Base:** `6002a15e1739acff14deaf0bc1393850df527c65` (merge of PR #126; verified ancestor of `origin/master`).
**Status:** research and characterization complete; **nothing below is approved** and no production code changed.
**Evidence:** private Stage 3E.3A evidence package (`REPORT.md`, `EVIDENCE-INDEX.md`, `UI-PROPOSALS.md`,
`OWNER-DECISIONS.md`); the source-verified record is in [STAGE3E3A_TYPED_FIELD_JOURNEY.md](STAGE3E3A_TYPED_FIELD_JOURNEY.md).

## Existing approved policy (not reopened here)

Exact decimal ≤38/38 with explicit refusal, no silent approximation; presentation never changes
ordering, grouping, filtering, joins, aggregation or raw values; published results correspond to a
coherent generation; legacy caches are never silently reinterpreted; offline reads stay offline;
reviewed-generation pins never substitute generation B for A; credentials never enter documents or
caches; the original `.mad` is never implicitly rewritten. `DESIGN-003`, `004`, `007`, `008` remain
pending owner decisions; this package supplies evidence for them, not approval.

## Recommended choices for DESIGN-008 (and two cross-cutting decisions)

1. **Versioned logical-kind contract (DESIGN-008 #1) — approve, versioned, legacy-default.**
   Add an explicit logical kind (`Date`, `Time`, `Timestamp`, `Instant`, `Duration` + existing
   Integer/Decimal/Float/Boolean/Text/Binary), input encoding and mapping revision to schema/cache
   metadata and publication receipts. Default old documents/caches to legacy; migrate only by an
   explicit reviewed refresh into a new generation; legacy rows are labelled approximate and never
   converted back to dates. Canonical cache forms: fixed-width UTC `YYYY-MM-DDTHH:MM:SS.ffffffZ`
   for Instant, fixed-width offset-less text for Date/Time/Timestamp (civil values never gain a
   zone), signed int64 microseconds for Duration (numeric order/bounded range), existing
   `TEXT COLLATE MAD_DECIMAL` for Decimal. Scratch 100k-row trade-off: canonical fixed text is
   exact/chronologically orderable/equal across offsets; it costs ~2× epoch int64 (7.24 vs 3.39 MB
   table+index; index 3.60 vs 1.68 MB) with similar indexed range latency (~5 µs). Trimmed instant
   fractions misorder (`…00Z` sorts after `…00.000001Z`); offset-bearing text breaks instant
   equality/ordering. Reject REAL epochs for new typed temporals.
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
   `datetimeoffset` preserves the instant (today it drops the offset and labels wall clock `Z`);
   fractional/time/duration/BIT/NUL/invalid-UTF-8/empty-blob losses are explicit or exact. Continue
   refusing negative zero in numeric caches (or store exact text/Decimal only by explicit policy).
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
6. **One canonical ordering (cross-cutting, DESIGN-008).** Define one typed total order used by
   query `ORDER BY`, report band sorting/grouping, cache indexes and joins, with explicit NULL
   placement and per-kind collation. Today MADQL source-local `ORDER BY` uses `COLLATE BINARY` and
   `NULLS LAST`, while report grouping caches sort with `LSASC` (ASCII case-fold) and SQLite NULL
   first for ASC; the same report returns NULL last in `mad result` but groups NULL first in the
   report, and `'B'/'b'`/`'Á'/'á'` positions change. `DDMMYYYY`, month-of-year and year-month are
   explicit semantic/derived operations, never display-format side effects.
7. **Expressions and conditional style (DESIGN-004/DESIGN-007).** Do not adopt Scrimpter's runtime:
   doubles + locale formatting, soft NULL, process-global hooks, no data binding/cancellation and
   Xcode-only build fail MAD's guarantees. Salvage only ideas/grammar diagnostics. If formulas or
   conditional styles are authorized later, share/extract MADQL's pure typed value operations
   (compile-once plan, exact decimals, SQL 3-valued NULL, stable field IDs, bounded/cancellable
   evaluation, Apple/GNUstep) and define conditional appearance as its own contract. No evaluator,
   editor or language expansion now.

## Smallest useful next change and sequence (each slice ships UI + CLI + tests + rollback)

1. **Slice A — Exact values across existing boundaries (no new logical kind, no cache change).**
   UI: the Format card above (inherits/override/reset, two placements on all three apps; existing
   numeric formatting is the first live body) + Interpret read-only badge. CLI/serve: fix revision-5
   Decimal schema kind (BUG-051), exact JSON/`node-result` encoding + binary base64 (BUG-052), old
   client refusal for the new export/capability; keep v1 bytes. Tests: fixture ledger, WPF parse
   probe, pinned/legacy receipt checks. Rollback: capability/version gate; legacy read paths retained.
2. **Slice B — Versioned logical-kind cache and Interpret-as flow.** UI: Interpret sheet becomes
   editable (logical kind, encoding, validation/error preview, Refresh required banner, legacy
   read-only state), same on all three apps; CLI/serve: revisioned schema/cache/receipt metadata,
   canonical encodings, declared SQLite temporals, migration/refresh handoff, version negotiation
   and old-client refusal; tests: exact/order/index/range probes, legacy refusal, rollback via
   format revision and untouched original document.
3. **Slice C — Provider edge conformance.** MySQL unsigned/BIT/TIME/TIMESTAMP(6)/empty/NUL,
   SQL Server binary/uniqueidentifier/MONEY/datetimeoffset/NUL, PG numeric/temporal precision —
   exact or explicit refusal, with provider-specific diagnostics and the same Format/Interpret
   surfaces (read-only badge when unsupported). Rollback: legacy mapping remains under the legacy
   revision.
4. **Slice D (only if authorized) — Bounded expression/conditional appearance contract.** Factor
   shared typed operations from MADQL; authoring UI ships together with evaluation and CLI/serve
   semantics or stays read-only/preserved-text.

## Main uncertainties / untested

- Windows WPF interactive controls were not exercised over SSH; WPF acceptance tests passed
  (25 client + 229 WPF tests against a pinned packaged engine predating the base revision), and the
  parse probe mirrors `MadReport.cs`/`NodeResult.cs`. No live WPF GUI screenshot.
- Linux/GNUstep headless source was not rebuilt for this docs-only branch; binding suites were run
  from base sources on Apple and in the existing GNUstep image (see the evidence package logs), and
  prior Stage 3B financial evidence is referenced. iOS full composition is out of scope; only
  ordinary iOS Viewer/Format controls were exercised (iPhone 17 Pro simulator).
- Live provider probes used synthetic scratch databases (dropped) and restored container states;
  some provider paths remain source-only (e.g. SQL Server timestamp/rowversion). No production files
  were changed, so performance numbers are the unchanged base baseline for future comparison.
