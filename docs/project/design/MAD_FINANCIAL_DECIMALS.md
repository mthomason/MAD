# Financial exact decimals — remaining migration decisions

Status: design record for the Stage 3B.1 financial-correctness pass.  It records the
supported exact-decimal contract, the legacy type mappings that cannot be changed in
place, the versioned migration proposal, and the decisions that remain open.  It does
not authorize a format change by itself; the approval gate applies to the format and
public-schema changes described here.

## 1. Supported exact-decimal contract

`MADDataTypeDecimal` is the exact decimal type:

* Up to 38 significant digits and up to 38 fractional digits.  Values are canonical
  decimal text (no exponent, no leading zeroes except zero itself, no `-0`).
* Malformed text, empty text in a Decimal column, non-finite text (`NaN`, `Infinity`,
  `-Infinity`) and values outside the precision/scale contract are recoverable failures
  (`MADDatabaseDataBindingErrorDomain` / `E_UNREPRESENTABLE · numeric_loss`).  They are
  never silently converted to NULL or zero, and diagnostics do not include the rejected
  value.
* SQLite cache columns store Decimal as `TEXT ... COLLATE MAD_DECIMAL` and the driver
  installs `LSASC`, `MAD_DECIMAL`, `mad_decimal_sum`, `mad_decimal_avg`,
  `mad_decimal_min`, `mad_decimal_max` and `mad_decimal_compare` collations/functions.
  `MAD_DECIMAL` sorts and compares numerically and exact-decimal predicates for report
  filters use `mad_decimal_compare(left, right) <op> 0`.
* Live exact mappings: PostgreSQL `numeric`/`decimal`, MySQL `DECIMAL`/`NEWDECIMAL`
  and SQL Server `DECIMAL`/`NUMERIC` map to `MADDataTypeDecimal`.  Column metadata
  carries the declared scale (and declared precision where the provider gives it).
  Out-of-range or non-finite provider values fail explicitly.
* Arithmetic and aggregates stay exact where the exact-decimal path is used: SUM/AVG/MIN/
  MAX use decimal arithmetic; AVG and decimal rounding round half away from zero; an
  unrepresentable result (for example a 39-digit sum or product) fails with
  `E_UNREPRESENTABLE · numeric_loss` rather than wrapping or rounding silently.

The Stage 3B.1 live differential matrix and characterization observations are in the
evidence directory (`results/financial/report.md` and `financial_parity.json`).

### 1.1 Stage 3B.1 scope — what this branch fixes and what remains open

Fixed in the Stage 3B.1 driver work:

* PostgreSQL `FLOAT`/`DOUBLE PRECISION` non-finite values (`NaN`, `Infinity`,
  `-Infinity`) are rejected with a value-free `E_SOURCE` error rather than being
  coerced to zero by the character-stripping path.
* MySQL `FLOAT`/`DOUBLE` no longer inherit the wire display hint
  `decimals = 31` as a fixed metadata scale; only `DECIMAL`/`NEWDECIMAL` carry a
  declared scale.
* SQL Server `DECIMAL`/`NUMERIC` result columns carry their declared scale from
  `dbcoltypeinfo()` (previously `-1`, which dropped trailing scale zeros), and
  captured snapshots use declared precision rather than byte storage width.
* SQLite result-value casting for `MADDataTypeDecimal` reads canonical TEXT as
  exact `NSDecimalNumber` instead of converting through `sqlite3_column_double`.
* SQLite exact-decimal report predicates use the driver's
  `mad_decimal_compare()` scalar so `WHERE amount = 40` and `> 40` compare
  numerically rather than as TEXT/byte order.
* SQLite source-local numeric lowering: `MADQLBinding` marks a simple SELECT as
  local (instead of source-local) when the source driver is `sqlite3` and any
  referenced field has `MADQueryValueKindNumber`.  This covers select outputs,
  WHERE/JOIN expressions, ORDER BY inputs (including direct bound references),
  grouping/having expressions and parameter comparisons.  Integer and text
  source-local pushdown is unchanged; non-SQLite drivers are untouched.  The
  `mad run` CLI binds SQLite sources with their local catalog so field kinds
  are available before choosing the node kind.  Exact
  decimal predicates, ordering, JOIN keys, parameters and malformed-row
  rejection now match the local materialized path, and legacy SQLite
  `NUMERIC` source-local vs local parity follows the local path too.  The fix
  intentionally lowers rather than rewriting source SQL in `MADQLExecutor.m`;
  type-aware exact-decimal pushdown (Option B) remains open for performance.

Remaining open or refused behavior (not claimed complete by this branch):

* Type-aware exact-decimal pushdown for SQLite source-local SQL (using
  `mad_decimal_compare`/`COLLATE MAD_DECIMAL` without full materialization);
  until then SQLite numeric queries materialize the source locally.  See §4.
* Legacy mappings in §2 (SQLite declared `NUMERIC`/`DECIMAL`, typeless/unknown
  SQLite types, SQL Server `MONEY`/`SMALLMONEY`, PostgreSQL `money`) remain on
  their legacy approximate `Number`/`Float`/`Blob` mappings; migration is
  versioned and not applied in place.
* Currency rendering rounding versus exact-decimal half-away rounding, JSON
  exact-decimal number tokens, legacy publication labelling, and provider width
  metadata choices in §4 remain product/migration decisions.

### 1.2 Stage 3C notes

- `MADQueryResult -machineValueForValue:` canonicalizes exact numeric text through
  `MADDecimalCanonicalString` before applying a declared scale, so GNUstep's
  `NSDecimalNumber` scientific spelling (`5.9922426E7`) becomes the exact plain
  string `59922426` on Linux/Windows just as on Apple. `mad result`, JSON exports
  and grouped aggregates therefore keep exact integer/decimal strings across
  platforms.
- The legacy SQLite declared-type mapping (`DATE`/`DATETIME`/`MONEY`/unknown
  `NUMERIC`/`DECIMAL` families) is deliberately unchanged; characterization and
  the decision to require a separate versioned migration for typed temporal/
  currency semantics are recorded in `MADQL_PERSISTENCE.md` §7.2a/§9.
- Precise code mapping clarification for the §2 table: only an empty declared
  type or one containing `BLOB` takes the `MADDataTypeBlob` branch; every other
  declared type that matches none of the int/char/clob/text/real/floa/doub or
  `MAD_DECIMAL` markers (including `DATE`, `DATETIME`, `TIME`, `TIMESTAMP`,
  `MONEY`, `NUMERIC`, `DECIMAL` without the marker, and `NUMERIC(p,s)`) falls
  through to `MADDataTypeNumber` (with declared scale preserved where parsed).
  The §2 table's "empty/unknown" row refers to the typeless/empty and heterogeneous
  `BLOB` cases, not to non-empty date/currency spellings.

## 2. Legacy mappings that cannot change in place

These mappings are embedded in captured schemas, saved documents, snapshots, published
caches and saved layouts.  Reinterpreting an existing field or cache column changes the
meaning of stored data, so each requires a versioned migration and an explicit refresh
from the source.  Until then the legacy behavior is retained and must be surfaced as
legacy/approximate where it affects a result.

| Provider | Source declaration | Current mapping | Stored/observed consequence | Where |
| --- | --- | --- | --- | --- |
| SQLite | `NUMERIC`, `DECIMAL`, `DECIMAL(p,s)` (no `MAD_DECIMAL` marker) | `MADDataTypeNumber` | SQLite affinity may store INTEGER or REAL. Binding converts through `double`; values above 2^53 lose precision (`9007199254740993` → `9007199254740992`); 38-digit values become ~17 significant digits; malformed/empty text in a NUMERIC column becomes `0` while genuine NULL stays NULL. Source-local and local predicates can disagree (see §5). | `MADSqlite3/Source/MADDatabaseSqlite3.m` `+dataTypeForNativeType:` fallback; `MADDataTableFast` Number binding |
| SQLite | empty/unknown declared type, or a type not matching int/text/real/blob rules (including a declared `BLOB` used for heterogeneous data) | `MADDataTypeBlob` | The driver reads by declared/affine type; a typeless column with mixed values materializes as Blob/binary and renders/coerces incorrectly (`40`, `-40.5`, `'abc'`, NULL, `'40.00'` were observed as CSV `40,-40,0,,"40"`).  Expression/undeclared result columns without a declared type also infer from the first row's runtime affinity, so a later fractional value can be truncated by an earlier Integer inference. | `+dataTypeForNativeType:` `isNone` branch; `dataTypeForStatementColumn` runtime fallback |
| SQL Server | `MONEY`, `SMALLMONEY` (`SYBMONEY`, `SYBMONEYN`, `SYBMONEY4`; system ids 60/122) | `MADDataTypeFloat` | TDS reads a `double`; the 4-decimal scale is not preserved through binary64.  MONEY maximum `922337203685477.5807` was observed as `922337203685477.6`; `123456789012345.6789` as `123456789012345.7`.  SMALLMONEY values round-trip approximately. | `MADTdsClient/Source/MADDatabaseSQLServer.m` native/system type mappings and SYBMONEY bind buffers |
| PostgreSQL | `money` (`CASHOID` / typname `money`) | `MADDataTypeFloat` | The driver strips currency symbols/separators and parses a `double`; PostgreSQL money stores two fractional digits.  Maximum `92233720368547758.07` was observed as `9.223372036854776e+16`; `123456789012345.6789` as `123456789012345.7`. | `MADPostgres/Source/MADDataTypePostgres.m` (`CASHOID`, `money`), `MADDatabasePostgres.m` money text reader |
| SQLite cache | old `Number` cache columns from the NUMERIC/typeless mappings above | `Number` / declared cache type | Existing published generations contain already-rounded binary values; the original decimal cannot be recovered from them. | Document schema snapshots and result cache |

### 2.1 SQLite declared `NUMERIC`/`DECIMAL` decision particularly

SQLite's `NUMERIC` affinity converts text that looks numeric into INTEGER or REAL when
it is stored.  A value such as `12345678901234.5678` is already a binary double in the
source file, so a new exact reader cannot know whether the user intended the original
decimal or the exact decimal spelling of that binary value.  The safe contract is:

* Do not silently map an existing SQLite `NUMERIC`/`DECIMAL(p,s)` column to exact
  `Decimal`.  Keep the legacy Number mapping for existing documents and caches.
* Offer an explicit, versioned migration only when the source column can be proved
  exact (new `MAD_DECIMAL` columns, or an explicit source rewrite/query cast to canonical
  text).  If a legacy NUMERIC column contains REAL values whose intended scale is
  ambiguous, the migration must refuse that column with an actionable reason instead of
  fabricating an exact value.
* Where an operation needs exact semantics on a legacy Number column (for example a
  predicate or aggregate), it must refuse or stay in native legacy semantics; it must not
  compare the approximate cache value as if it were exact.

## 3. Proposed versioned migration

### 3.1 Versioning

* Tie the migration to an explicit document/schema-format version bump (the artifact that
  owns source schema field types and cache column types), not to an implicit driver
  behavior change.  Save a separate `exactDecimalSchemaVersion`/migration revision in the
  document metadata and in any snapshot/result-cache publication.  Readers must reject an
  unknown future revision rather than guessing.
* Generation identity must include the type mapping revision so a new publication never
  mixes old approximate cache rows with new exact schema metadata.
* Source snapshots carry the captured field type plus the mapping revision.  A migration
  is a new captured snapshot; an old snapshot remains readable and is labelled legacy.

### 3.2 Readers

* Old documents/snapshots/caches with legacy `Float`/`Number`/`Blob` fields continue to
  read and publish exactly as before; no in-place rewrite of the original document.
* Readers never promote a legacy cached value to exact `Decimal` automatically.  If a
  migrated document opens a legacy generation, it reports the generation as legacy
  (approximate) or refuses exact operations that require a refreshed generation.
* A reader that encounters a migrated exact field reads canonical decimal text through
  `MADDatabaseDataBinding`/the exact value reader, rejecting malformed/out-of-range text.
  A legacy `Number`/`Float` field keeps the legacy parser so existing reports do not
  change without user approval.
* Existing published generations remain pinned and readable by generation token; a
  generation produced before migration never appears as an exact publication.

### 3.3 Writers and migration flow

* New authoring (new document/source capture) after the format revision maps:
  * SQLite only declared `TEXT ... MAD_DECIMAL(p,s)` (and explicit new exact schema
    declarations) to `Decimal`; legacy SQLite `NUMERIC`/`DECIMAL` remains legacy unless
    the user runs the explicit migration and the source is proven exact.
  * SQL Server `MONEY`/`SMALLMONEY` to `Decimal` with declared scale 4 (and precision
    sufficient for the provider ranges: MONEY 19 digits, SMALLMONEY 10 digits), fetched
    via an exact TDS path or server-side cast to canonical decimal text rather than
    `double`.
  * PostgreSQL `money` to `Decimal` scale 2, fetched via `money::numeric` text or an
    exact text path rather than currency-symbol stripping and `double`.
* Migrating an existing document is explicit: compare old and new source snapshots, show
  every changed field type (`Number → Decimal`, `Float → Decimal`, `Blob → Decimal`)
  and require refresh from the source.  The migration never rewrites the original `.mad`
  in place; it writes a new document or an approved migration revision, preserving layout
  and query keys where representable.  If a field has no lossless exact source conversion,
  the migration reports it and leaves the document on the legacy mapping.
* After migration, exact columns use exact binding, exact predicate SQL
  (`mad_decimal_compare`, `COLLATE MAD_DECIMAL`), exact sorting/grouping/JOIN keys and
  exact aggregate functions.  Parameters bound to migrated Decimal fields use the
  canonical decimal contract and reject non-finite/overflow input before execution.
* Exports and result readers continue to preserve exact decimal tokens for migrated
  fields; legacy fields keep their existing formatting and documented approximate values.

### 3.4 Fallback behavior

* No lossless or approved migration: retain the legacy mapping and its documented
  behavior; do not silently approximate an exact operation.  A report whose definition
  requests exact semantics on a legacy field fails with an actionable error naming the
  field and the migration path; a legacy report without such a request keeps working.
* A migration failure (source unavailable, ambiguous REAL values, out-of-range row,
  malformed text, interrupted refresh) leaves the previous valid document and published
  generation intact.  Partial migration is not published.
* Offline reads of legacy published results stay offline; they do not acquire
  credentials or contact the source.  Refreshing to a migrated publication requires the
  normal live refresh/credentials flow.

### 3.5 Published-format compatibility

* Published results keep their existing container/result format; a new generation's
  metadata carries the schema/mapping revision and column types.  Old generations remain
  readable with their original types.
* A migrated document must not read an old generation as if it were refreshed exact data.
  Pinned reads return the requested supported generation or fail explicitly; readers
  validate generation metadata, type revision and row files together.
* Cache data from legacy `NUMERIC` cannot be converted into exact values; migration
  requires a new generation from source.  Legacy `MONEY`/`money` cache doubles are likewise
  not promoted.

### 3.6 Acceptance tests for the migration

1. Open/read/export an old document with SQLite `NUMERIC`, SQLite typeless, SQL Server
   MONEY/SMALLMONEY and PostgreSQL money fields: results, CSV/JSON/text/PDF and cache
   generation stay byte-for-byte compatible with the legacy baseline.
2. A new-version reader given a future revision fails with a version error; a new-version
   writer never emits an exact field without the revision marker.
3. Snapshot compare/check/apply shows each changed type and refuses, before writing, a
   document with an unprovable SQLite REAL NUMERIC column; approved migration produces a
   new document and leaves the original untouched.
4. After migration and refresh, exact values at 38 digits, scale 4/6/10, negative/zero/
   NULL, ties and rounding match the exact contract; legacy values remain approximate.
5. Migrated document pinned to an old generation refuses or labels it legacy and does
   not present old approximate rows as exact; failed/interrupted migration keeps the
   previous valid publication.
6. Exact predicates, sorting, grouping, JOINs, SUM/AVG/MIN/MAX, BETWEEN/IN/comparison,
   parameters and overflow return the same results as source-local exact evaluation, and
   malformed/empty/non-finite input is rejected without value leakage.
7. Credentials, transport policy and offline semantics are unchanged by migration.

## 4. Remaining decisions

1. **SQLite source-local execution for exact Decimal / legacy Number.**  `MADQLExecutor`
   still compiles SQLite source-local expressions with `COLLATE BINARY` and plain
   comparison operators, so pushing exact Decimal or legacy numeric predicates/ordering
   /JOIN keys directly would be textually wrong.  The Stage 3B.1 follow-up resolves the
   parity defect conservatively in `MADQLBinding` (`queryIsPushableSourceLocal:`):
   SQLite queries referencing any `MADQueryValueKindNumber` field are lowered to the
   local/materialized path, while integer/text pushdown is unchanged and non-SQLite
   drivers are untouched.  **Open:** type-aware exact-decimal pushdown in
   `MADQLExecutor` (Option B: `mad_decimal_compare`, `COLLATE MAD_DECIMAL`, canonical
   text literals/parameters) for performance without full materialization, and an
   explicit decision on whether legacy Number source-local operations should be
   lowered (current behavior) or refused with a migration pointer.  The detailed
   Option B notes remain in the Stage 3B.1 evidence directory
   (`primary-patch-notes.md`).
2. **Adopt a rounding policy for currency rendering.**  Plain exact decimal formatting
   and SQLite AVG use half away from zero (`MADDecimalStringAtScale`), while currency
   rendering on Apple uses `NSNumberFormatter` (observed `2.345 → $2.34` and
   `-2.345 → -$2.34`, zero-fraction `1234.5 → $1,234`; existing Apple tests pin the
   currency behavior).  Changing the formatter changes existing rendered reports, so
   choose one documented policy (recommend exact half-away for Decimal currency values,
   or document the platform-currency exception) and version tests/migration.
3. **JSON export of exact decimals.**  Current JSON export emits an exact Decimal as a
   bare JSON number token (up to 38 digits).  JavaScript/IEEE-754 consumers can lose
   precision when parsing it.  Decide whether to keep the numeric token (documented
   limitation), switch to a string for exact Decimal in a new export version, or add an
   explicit encoding marker; do not silently change existing consumers.
4. **Exact migration for SQLite `NUMERIC` with REAL storage.**  Decide whether a
   migration tool can never promote ambiguous REAL values (recommended) or offers a
   user-selected conversion (for example canonical text from a declared source or
   explicit cast), and record the refusal reason for each column.
5. **Typeless/undeclared SQLite columns and first-row inference.**  Decide whether
   migration should refuse typeless columns, map them to a union/dynamic type, or require
   a user-selected type; changing first-row inference affects existing documents.
6. **Legacy publication labelling.**  Decide whether old `Number`/`Float` generations
   need an explicit `legacyApproximate` flag in metadata, and whether readers may surface
   that flag in machine output without breaking old clients.
7. **Non-finite float coverage for MySQL/SQL Server.**  PostgreSQL `float8`/`real`
   non-finite values now fail explicitly; MySQL and SQL Server test data did not expose
   NaN/Infinity (SQL Server `FLOAT` accepts only values it can store in IEEE form).
   Decide whether all float fetch paths need the same explicit finite check and whether
   a provider-native non-finite representation is ever representable in a report.
8. **Provider precision metadata for MySQL/PostgreSQL.**  SQL Server snapshot width was
   corrected to declared DECIMAL/NUMERIC precision; MySQL currently reports its display
   width (for example 20 for DECIMAL(18,4)) while scale is authoritative.  Decide whether
   width should also be normalized to declared precision across providers.
