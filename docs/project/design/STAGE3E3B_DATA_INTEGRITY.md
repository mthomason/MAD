# Stage 3E.3B — data integrity contract

Status: implemented for Stage 3E.3B on `fix/3e3b-data-integrity` (base
`0b691ae3c42f97312f5087960ff26214c26c2c8f`, PR #127 merge).  This record
defines the contracts touched by the five scoped corrections and the
compatibility rules their implementations rely on.

## 1. BUG-029 — MySQL BIT safety

MySQL binary-protocol `BIT(M)` values arrive as `ceil(M/8)` big-endian bytes;
`MYSQL_FIELD.length` reports the bit width.  The fetch binding uses a buffer of
`ceil(M/8)` bytes (1–8) and validates every column before a result table is
created or any row is published.

* `BIT(1)` maps to Boolean and preserves `false` (`0`), `true` (`1`) and SQL
  `NULL` distinctly.  A wire byte other than 0/1 is a recoverable
  `MADMySQLFetch` error (`4536`) naming the column but not the raw value.
* Wider `BIT(>1)` widths have no lossless representation in the current API.
  They are refused before acquisition with `MADMySQLFetch` error `4535`, naming
  the column and `BIT(M)` width and never echoing a raw value; no rows or
  partial columns are published.  Parameterized execution follows the same
  validation and a refusal leaves the session usable for retry.
* Unsigned integer and temporal mappings remain open under `DESIGN-008`; the
  BIT correction intentionally does not collapse widths or guess values.  The
  separate source-level memory-safety finding is handled privately through
  `SECURITY.md` and is not described publicly.

## 2. BUG-053 — Report group equality

Report groups are a local presentation over materialized detail rows; they do
not change relational SQL `GROUP BY` or MADQL result ordering.  Every
group-scoped lookup and aggregate predicate now uses the same declared-type
equality as the cache sort index and report formatter:

| Column type | SQL predicate |
|---|---|
| `Decimal` | `column COLLATE MAD_DECIMAL = ?` |
| `Text`/`VarChar` (`TEXT` affinity) | `column COLLATE LSASC = ?` |
| numeric/blob | `column = ?` |
| SQL `NULL` key/value | `column IS NULL` (no binding consumed) |

`+[MADDatabaseSqlite3 collationForColumnType:]` is the shared source of that
mapping and of the sort/index descriptors.  On the 18-row nested fixture the
case/accent-folded groups total exactly 24/42/21 with 171 across seven outer and
eleven inner footers; every detail row 1–18 renders once.  `EXPLAIN QUERY PLAN`
for the corrected text predicate is `SEARCH ... USING INDEX i1
(region=COLLATE LSASC)`, while the former predicate was `SCAN`.  `REPORT GROUP
BY` remains metadata and does not create layout bands; report bands are still
`RptqQueryGroup` layout groups.  Canonical report ordering/detail ordering
remains `DESIGN-011`.

## 3. BUG-051 — Revision-5 exact decimals and existing documents

Revision-5 MADQL authoring (`madql save` and persistence import) now maps an
exact numeric value kind to `MADDataTypeDecimal` schema fields; the captured
scale is preserved.  Rendering resolves the presentation type in this order:

1. a non-`Number` schema type is authoritative;
2. otherwise, when the published/materialized result column itself declares
   `MADDataTypeDecimal`, that verified result-column metadata proves the legacy
   schema `Number` spelling came from the old revision-5 mapping, so the value
   is presented and aggregated exactly as `Decimal`;
3. a `Number` result column remains approximate `Number`.

The proof is metadata-only and never rewrites the saved document or promotes a
receipt.  Existing affected documents whose result column is Decimal recover
exact detail, subtotal and grand-total formatting on open/export without a
save; their saved bytes are unchanged.  Where the result column is genuinely
`Number`, legacy approximate presentation is retained rather than guessing
exactness.  The supported repair path for an unproved document is an explicit
`mad refresh` against the authoritative source (or `mad madql save` from the
source program), which publishes a new verified generation with exact result
metadata; opening, exporting and validating never perform that rewrite.

On a 38-significant-digit value with declared scale 4 (`1234567890123456789012345678901234.5678`)
the text is preserved; a 39-digit value fails with `E_UNREPRESENTABLE ·
numeric_loss` before publication.  The required ledger fixture renders exact
`12345678901234.5678`, South subtotal `12345678901243.9478` and grand total
`12345678901271.2483` in HTML, PDF, rendered page JSON and typed result/CSV on
ordinary and revision-5 documents and offline reopen.

## 4. BUG-052 — Exact report JSON and exact `node-result`

### Report export (`mad.report/2`)

`mad export --format json|json-report --exact` (and serve `export` with
`"exact": true` for those formats) writes `format: "mad.report/2"`.  The legacy
export without `--exact`/`exact` remains byte-for-byte `mad.report/1` and keeps
its previous shape.  Each v2 column carries `encoding`; each value follows it:

| Encoding | Type | JSON value |
|---|---|---|
| `decimal-string` | Decimal | canonical decimal string at the declared scale (no float/decimal rounding) |
| `integer` | Integer/Long/LongLong/Short/Int24/Year | JSON number only inside the contiguous safe-integer range `abs(value) <= 9007199254740991` (2^53−1); quoted canonical base-10 string outside it, including ±2^53 (individually exact doubles but outside the contiguous range, since 2^53+1 is not representable), `INT64_MIN/MAX` and `9007199254740993` |
| `number` | Float/Double/Number (approximate) | JSON number; non-finite refused |
| `boolean` | Bit | JSON `true`/`false` |
| `base64` | Blob/Image/Geometry | base64 string; empty blob is `""`, SQL NULL is `null` |
| `string` | text/date/time family | JSON string; text is never reinterpreted as a number |

Exact encoding refuses malformed/non-finite/out-of-contract values with
`MADReportExport` code 6 before publishing a destination; the previous file is
preserved.  `--exact` on an exporter or format without exact support fails with
`E_UNSUPPORTED` before side effects.

The exact contract is strict on consumers as well as producers.  A v2 report
must have unique root, column and row members; string column keys and names;
unique column keys; a known encoding compatible with the declared type; every
row member equal to a declared column and every declared column present; and
`rows.length == query.rowCount`.  Exact node results likewise require a unique
root, unique column keys/members, compatible type/encoding, positional rows
whose cell count matches the declared columns, and `rows.length == rowCount`.
Canonical decimal text has no exponent, leading `+`, extra leading zero,
trailing-point or negative zero; canonical base64 must round-trip exactly;
exact numbers must be finite and must not underflow a nonzero token to `0.0`;
approximate integer numbers outside ±9007199254740991 are refused and must be
strings.  Legacy v1/report and legacy node-result parsing remains permissive for
older engines.

### `mad serve`

`engine-info` advertises `exact-values` and `set-element-numeric-format`.
`node-result` accepts an optional boolean `exact` (missing/false = legacy;
non-boolean = usage error).  Exact responses add `valueEncoding: "exact"` and
column `encoding`s, use the same value encodings as v2 (unsafe integers remain
JSON strings, not binary-collapsed numbers), and keep `generation` identity
unchanged.  Legacy `node-result` responses keep their existing fields; a
binary column that the legacy serializer cannot encode fails explicitly with a
structured engine error rather than corrupting the response.  `export` accepts
the same optional boolean `exact`.  Serve protocol versioning (`protocolVersion:
2`) is independent of report data versioning (`mad.report/1` vs
`mad.report/2`): the exact feature is additive and capability-negotiated.

### Client compatibility matrix

| Client / engine | Engine without `exact-values` | Engine with `exact-values` |
|---|---|---|
| Legacy client (v1 parser) | `mad.report/1` and legacy node-result unchanged | Default export/node-result without `exact` remains legacy; opt-in `exact` gets v2/exact response |
| Current .NET/WPF client, default request | Legacy v1 request succeeds on supported values; binary legacy node-result fails explicitly | Negotiated exact path (`exact: true`); verifies `mad.report/2` / `valueEncoding: exact` or throws, never silently accepting a lossy response |
| Current .NET/WPF client, explicit exact | Refused explicitly (`MadEngineException`), no downgrade | Verified exact response |
| Current .NET/WPF client, malformed exact payload | — | `FormatException` (duplicate/missing column or row member, type/encoding mismatch, malformed decimal/integer/boolean/base64/number, row-count mismatch) |
| Current .NET/WPF client, malformed protocol line | `MadEngineException` code -1 with a payload-free message; the malformed line is consumed and the next request keeps the session usable (verified against pinned engine `f645c14d` whose legacy binary node-result emits malformed JSON) | Same |
| Current .NET/WPF client, `export` with both `path` and exact negotiation | — | After the engine writes the file, a bounded prefix check verifies the schema identifier is `mad.report/2`; a missing, malformed or downgraded file is refused |

The production .NET/WPF models decode v2 by declared encoding:
`decimal-string` becomes `ExactDecimal` (arbitrary-precision integer magnitude
plus preserved scale text; exact comparison/sorting for the WPF grid);
`integer` becomes `long`; `number` remains `double`; `boolean` becomes `bool`;
`base64` remains the base64 text (with `null` distinct from `""`); `string`
remains text.  `ExactDecimal` preserves canonical display text and scale while
equality, ordering and hash codes normalize all accepted numeric spellings
(`100`, `100.00`, `1e2`, `10e1` and `0.1e3` compare equal, share a hash code and
form one `HashSet`/`Dictionary` key; signed zero and differing scales behave the
same).  Legacy v1 decoding keeps its historical conversion: a raw JSON number
uses `System.Decimal` only when both its numeric value and applicable scale are
faithfully representable (0..28 scale, 96-bit coefficient), and otherwise keeps
the original token as `ExactDecimal`; this preserves what the engine serialized
but cannot recover digits an older engine already destroyed before writing the
JSON.  The production client also treats a malformed protocol line as a
structured `MadEngineException` without including the raw response in the error
message, and verifies the written file when an exact export uses `path`.
Clients with no editing support for numeric formats display the stored setting
read-only in WPF; unrelated edits and delete-undo preserve it.

## 5. BUG-054 — Layout interchange numeric format (version 2)

`mad layout emit` writes model `version: 2`.  Elements carry an optional
`numericFormat` member: an object `{enabled: bool, decimalCount: integer
0..38, locale?: non-empty identifier}` or `null`.  `layout check`/`layout apply`
accept version 1 and 2; other versions, booleans and unknown members are
refused (`E_LAYOUT`) before output is written, leaving existing destination
files and the input document unchanged.

Apply rules:

* `numericFormat` **present** with an object sets that exact format (creating
  the stored format object when absent);
* **present** with `null` explicitly resets the element to disabled, zero
  decimals and no locale (distinct from omission);
* **omitted** (typical version-1 legacy payload) preserves the existing
  element's stored format when the element id matches, and leaves a new
  element's engine default otherwise.

Delete-undo in WPF restores the stored format through the capability-gated
`set-element-numeric-format` method; duplicate copies the format in the shared
element copy; geometry, content, typography and box-model edits do not touch
it.  WPF displays the stored format read-only and states that editing is not
available in this build rather than offering a control that would erase it.

Formatting changes rendered output only: raw typed result, CSV export, sort
order and group membership remain identical.  Field inheritance and Interpret
As remain separate design work.

## 6. Performance evidence

The shared 331,603-row synthetic workload (`fixtures`/`make_large_fixture.py`,
base `6002a15e1`, candidate built from this branch) reports the same 7,715
rendered pages and 493,113,278-byte HTML; refresh, export, seek and group
lookup timings plus peak RSS and query plans are retained in the Stage 3E.3B
evidence package.  An initial fast-path regression in per-cell presentation
type resolution (calling the dynamic field-key builder for every value) was
found by the benchmark and removed before acceptance: non-`Number` fields take
the direct schema-type path, and only ambiguous legacy `Number` fields consult
the result-column proof.  Offline cached export succeeds after the provider is
removed, and a failed refresh leaves the prior published generation readable.

The CLI benchmark's `ORDER BY ... LIMIT 50 OFFSET ?` measurement is **SQLite
ordered row-window retrieval**, not report-page navigation (it still walks the
ordered index prefix and is retained unchanged as a bounded SQL measurement).
Actual report-page navigation was measured separately on the same 331,603-row
synthetic data through the existing UX.3 instrumentation on an iOS Simulator
(iPhone 18,1; not a physical device; clean base and candidate, one bounded run
each, 7,541 actual pages): indexed page-layout lookup p50 0.070→0.108 ms in
the first random-seek pass and 0.0011→0.0011 ms in the warm pass; page
controller/view lookup p50 0.157→0.268 ms and 0.160→0.154 ms; visible page
draw p50 16.99→17.54 ms and 17.12→16.89 ms (p95 ~17.4→18.2 / 17.5→17.5 ms,
with ~1.2 s first cold draw in both); sequential 10-page draw p50
17.61→17.50 ms; and real slider/window visible-page settlement p50
45.34→45.72 ms, p95 48.22→46.60 ms, with 10/10 visible pages settled correctly
on both.  SQL OFFSET retrieval, indexed layout lookup, rendering and visible
settlement are therefore reported as distinct measurements.
