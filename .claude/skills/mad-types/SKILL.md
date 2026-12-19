---
name: mad-types
description: "Investigate exact financial values, decimal scale, SQLite affinity, data conversion, NULLs or Apple/GNUstep type discrepancies."
---

# Trace a value end to end

Find the first representation that diverges. Start with a synthetic value, its source declaration, expected kind, precision, scale and nullability. Read the supported contract and legacy mappings separately. An untyped SQL literal or a UI-formatted value alone cannot establish correct storage.

## Follow both paths

1. Compare declared provider metadata and the driver's decoded value, including any parameter representation. Treat exact Decimal, integer, approximate floating point, legacy Number and temporal values separately. Avoid changing old SQLite NUMERIC, temporal or MONEY interpretation without compatibility analysis.
2. Inspect the shared binding path and optimized row insertion. Preserve exact decimal text without conversion through double. Keep numeric comparison separate from output padding. Check SQLite storage class and readback as well as input bytes. Numeric affinity may already have destroyed information. Typed floating-point storage that loses the sign of negative zero must preserve the existing refusal.
3. Check canonical decimal parsing and platform conversion. Test a nonzero final digit at the fractional precision boundary on GNUstep and Apple. A correctly stored decimal can still read back as zero. Compare raw SQLite, typed engine result, aggregate, CLI data and rendered formatting independently.
4. Distinguish missing input, SQL NULL, empty text, zero, false and empty blob. For data use explicit byte lengths, including embedded NUL and multibyte text. Lexical restrictions on MADQL program text are separate. Keep integer bounds, invalid conversions, overflow and non-finite values explicit. Carry field and operation context without echoing private values.

## Prove parity

Use an independent integer-cents or exact-decimal oracle. Check negative amounts, rounding ties, high precision beyond double, mixed scales, numeric ordering of 9 and 10, all-NULL groups and empty inputs. COUNT(*) counts rows and COUNT(field) skips NULL. Never silently turn a malformed amount into NULL. Compare provider and materialized operations where supported. Assert documented refusal where a comparison would be lossy.

Run optimized and reference paths on identical fixtures. Inject an invalid final row after good rows and confirm the failure propagates without partial publication or destination replacement. Exercise affected live drivers for shared binding changes even if driver files were untouched.

For new expressions check both integer limits, very large digit counts for ROUND, signed remainder and mixed typed NULL operands. Verify how date and timestamp offsets compare, or require a documented refusal. Exercise invalid unselected CASE branches. Keep the independent expected value separate from the implementation's formatting.

## Check every representation boundary (Stage 3E.3A)

- Trace a value through schema/document type, cache receipt, result, rendered display, canonical export and native parse separately; one surface preserving exact text does not prove the others. A revision-5 MADQL document can record a `TEXT MAD_DECIMAL` source field as schema `Number` while its cache receipt says Decimal, so result/CSV stay exact but rendering/aggregates lose final digits (`BUG-051`).
- Report JSON emits exact decimals/64-bit integers as bare numbers and `mad serve node-result` converts decimals through `double` and fails on binary (`NSData`) (`BUG-052`). WPF `ConvertValue`'s `GetDecimal()` truncates 38-digit tokens; JavaScript `JSON.parse` loses values above 2^53. Preserve exact typed strings/objects and base64 binary in versioned transports.
- Temporal/civil kinds need an explicit logical kind, encoding and zone/precision, never magnitude inference or display formatting. Supported providers require at least **7 fractional digits** (SQL Server `datetime2(7)`/`datetimeoffset(7)`, 100 ns); a fixed-6 text proposal is lossy (only 9,937/100,000 exact in Stage 3E.3A probe). Fixed-width 7-digit UTC/offset-less text is exact, orders lexicographically and preserves civil no-zone semantics; trimmed fractions (`…00Z` vs `…00.000001Z`) and offset-bearing text misorder/equality-fail. Exact int64 100 ns ticks are compact/exact/ordered and cover SQL Server 0001–9999 (max `3,155,378,975,999,999,999`, headroom `6,067,993,060,854,775,808`) but not full PostgreSQL timestamp range; split day+intraday ticks covers wide range at two-column cost. Keep offset timestamps as normalized UTC instant + separate signed offset column (original offset preserved; equality/order on instant); civil Date/Time/LocalTimestamp are separate no-zone kinds; duration signed int64 ticks, with structured calendar interval for PG months/days. Carry kind/precision/range/encoding revision metadata and refuse out-of-range values. For decimals only canonical `TEXT COLLATE MAD_DECIMAL` keeps 38-digit exactness/order (REAL/6-digit/scaled-lossy rejected). Stage 3E.3A measurements: `docs/project/design/STAGE3E3A_TYPED_FIELD_JOURNEY.md`.
- Provider live probes: MySQL unsigned wrap, BIT wrong observed values + separate source-level memory-safety finding (private `SECURITY.md` triage; no public exploit/memory diagnostic), TIME/DATETIME fraction/TIMESTAMP(6)→NULL/NUL/empty; SQL Server binary/guid→NULL, `datetimeoffset` wall-clock+Z (wrong instant; preserve offset separately), `MONEY` double loss; PG `money` double loss (microsecond temporal exact). Check declared provider type and real value, not just schema enum (`BUG-029`, `BUG-030`).

## Selective lookup

- `docs/project/design/MAD_FINANCIAL_DECIMALS.md` — `Supported exact-decimal contract`
- `MADFoundation/Source/MADDataType.m` — `MADDecimalNumberFromString`
- `MADAPI/Source/MADDatabaseDataBinding.m` — `MADExactInt64FromCanonicalDecimal`
- `MADSqlite3/Source/MADDataTableFast.m` — `MADDataTableFastBindCanonicalValue`
- `MADSqlite3/Source/MADDatabaseSqlite3.m` — `mad_decimal_compare`
- `MADSqlite3/MADSqlite3Tests/MADDataTableFastSelectTests.m` — `testOptimizedAndReferenceDecimalPathsPreserveExactAndScaleSensitiveValues`
- `MAD/MADTests/MADQLTests.m` — `testExactDecimalAverageRoundsSixPlacesHalfAway`

## Stage 3E.3B verified contract

- Revision-5 `madql save` maps exact numeric value kinds to `MADDataTypeDecimal`; existing documents whose schema still says `Number` are recovered as Decimal only when the materialized/cached result column itself declares Decimal. A `Number` result column remains approximate; do not infer from captions, samples or a refresh rewrite during open/export. Explicit `mad refresh`/`mad madql save` is the repair path (`BUG-051`).
- `mad.report/2` and exact `node-result` declare per-column `encoding` (`decimal-string`, `integer`, `number`, `boolean`, `base64`, `string`). Exact decimals are canonical strings at declared scale; integers outside ±9007199254740991 (the contiguous safe range; ±2^53 is quoted too) are canonical strings; binary is base64 (`""` vs `null`); text is never parsed as a number. Legacy `mad.report/1` bytes remain unchanged and the exact feature is capability-negotiated (`exact-values`); never silently downgrade an explicit exact request. Exact consumers validate unique/matching members and columns, type/encoding compatibility, canonical decimal/base64/number forms and row counts; `ExactDecimal` equality/hash agree across scales and exponents; legacy `System.Decimal` conversion requires faithful value and scale and otherwise retains the raw `ExactDecimal` token. A malformed protocol line is a payload-free `MadEngineException` that leaves the session usable; a legacy binary node-result from pinned Windows engine `f645c14d` exercises that boundary.
- MySQL `BIT(1)` preserves false/true/NULL; wider `BIT(M)` widths are refused before rows/schema with `MADMySQLFetch` code 4535 naming column and width (without raw values), while `BIT(1)` bad bytes use 4536. A refusal keeps the session usable for retry. Unsigned/temporal mappings remain open (`BUG-029`).
