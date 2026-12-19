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
- Temporal/civil kinds need an explicit logical kind, encoding and zone/precision, never magnitude inference or display formatting: fixed-width UTC text is exact and orders instantly; trimmed fractions (`…00Z` vs `…00.000001Z`) and offset-bearing text misorder or break same-instant equality; civil Date/Time/Timestamp must not gain a zone; duration is signed range-bearing. For decimals only canonical `TEXT COLLATE MAD_DECIMAL` keeps the 38-digit contract exactly and ordered (REAL loses almost all 10-digit decimals; scaled int is scale-bounded; BINARY text misorders). Stage 3E.3A measurements: `docs/project/design/STAGE3E3A_TYPED_FIELD_JOURNEY.md`.
- Provider live probes: MySQL unsigned wrap/BIT first-byte/FLOAT TIME/DATETIME fraction/TIMESTAMP(6)→NULL/NUL/empty; SQL Server binary/guid→NULL, `datetimeoffset` wall-clock+Z (wrong instant), `MONEY` double loss; PG `money` double loss (microsecond temporal exact). Check declared provider type and real value, not just schema enum (`BUG-029`, `BUG-030`).

## Selective lookup

- `docs/project/design/MAD_FINANCIAL_DECIMALS.md` — `Supported exact-decimal contract`
- `MADFoundation/Source/MADDataType.m` — `MADDecimalNumberFromString`
- `MADAPI/Source/MADDatabaseDataBinding.m` — `MADExactInt64FromCanonicalDecimal`
- `MADSqlite3/Source/MADDataTableFast.m` — `MADDataTableFastBindCanonicalValue`
- `MADSqlite3/Source/MADDatabaseSqlite3.m` — `mad_decimal_compare`
- `MADSqlite3/MADSqlite3Tests/MADDataTableFastSelectTests.m` — `testOptimizedAndReferenceDecimalPathsPreserveExactAndScaleSensitiveValues`
- `MAD/MADTests/MADQLTests.m` — `testExactDecimalAverageRoundsSixPlacesHalfAway`
