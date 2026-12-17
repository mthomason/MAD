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

## Selective lookup

- `docs/project/design/MAD_FINANCIAL_DECIMALS.md` — `Supported exact-decimal contract`
- `MADFoundation/Source/MADDataType.m` — `MADDecimalNumberFromString`
- `MADAPI/Source/MADDatabaseDataBinding.m` — `MADExactInt64FromCanonicalDecimal`
- `MADSqlite3/Source/MADDataTableFast.m` — `MADDataTableFastBindCanonicalValue`
- `MADSqlite3/Source/MADDatabaseSqlite3.m` — `mad_decimal_compare`
- `MADSqlite3/MADSqlite3Tests/MADDataTableFastSelectTests.m` — `testOptimizedAndReferenceDecimalPathsPreserveExactAndScaleSensitiveValues`
- `MAD/MADTests/MADQLTests.m` — `testExactDecimalAverageRoundsSixPlacesHalfAway`
