# Typed database parameters and driver binding

Internal design record (excluded from the published documentation site).
Branch `stage3b1/typed-params`. This document records the shared typed
parameter interface added in MADAPI, each driver's native binding path and
fallback boundary, and the rules for encodings, temporal values and redaction.

## 1. Shared interface

`MADDatabaseParameter` is defined in `MADAPI/Source/MADDatabaseDataBinding.h`
and implemented in `MADDatabaseDataBinding.m`. It carries:

- `kind`: `MADDatabaseParameterKind` one of `INTEGER` (1), `DECIMAL(p,s)` (2),
  `TEXT` (3), `BOOLEAN` (4), `DATE` (5), `TIME` (6), `TIMESTAMP` (7), or
  `TIMESTAMPTZ` (8);
- `isNull` plus `value` (nil for SQL NULL): `NSNumber` (`long long`/`BOOL`)
  for integer and boolean, exact canonical `NSString` for decimal, text and
  temporal kinds;
- `precision` and `scale` for decimal parameters (zero for other kinds).

The designated initializer and factory methods validate the value for the kind
and raise `NSInvalidArgumentException` without echoing the value for programmer
errors:

- INTEGER accepts only an exact integral `NSNumber` within the signed int64
  range; fractional values, NaN/infinity, doubles at or beyond 2^63 and unsigned
  integers above `LLONG_MAX` are rejected instead of truncating through
  `longLongValue`.
- BOOLEAN accepts only an `NSNumber` whose exact value is 0 or 1 (including
  `@YES`/`@NO`); other integers, fractions, NaN and infinity are rejected.
- DECIMAL requires exactly 0...38 precision and scale, with `scale <= precision`
  when precision is non-zero; a non-null value must be a finite numeric string
  (optional sign, digits with optional fractional part, optional exponent), with
  no embedded NUL. Valid non-canonical spellings such as leading zeros, a sign
  or exponent are kept verbatim, not rounded or canonicalized here.
- DATE is `YYYY-MM-DD`; TIME is `HH:MM:SS[.fraction]` (1–9 fraction digits);
  TIMESTAMP is the date plus `T` or space plus time; TIMESTAMPTZ additionally
  requires `Z` or `±HH:MM` (offset at most 14:00). Invalid calendar/time fields,
  wrong separators, forbidden offsets for TIMESTAMP and embedded NUL are
  rejected.
- TEXT accepts opaque `NSString` values. Embedded NUL and unrepresentable UTF-8
  are outside the value object's syntax check and remain recoverable driver
  validation failures (`NO` plus an error, never echoing the value) before any
  native bind; SQLite, PostgreSQL, MySQL and SQL Server each have negative
  tests for this boundary.

A nil or `NSNull` value becomes an explicit SQL NULL while preserving the
declared kind, so a driver can still type the placeholder; decimal precision and
scale are still validated. Values are copied, not interpolated or parsed to
floating point. Value-vs-declared-precision/scale representability is checked by
MADQL before constructing a parameter; direct driver callers keep exact text and
the driver/server declaration semantics apply.

`MADDatabaseDataSource` (`MADAPI/Source/MADDatabaseProtocol.h`) has two
optional additive methods:

```objc
- (BOOL)executeSQL:(NSString *)sql
    withParameters:(NSArray<MADDatabaseParameter *> *)parameters
         fieldKeys:(NSArray *)fieldKeys
      onConnection:(id)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
         withError:(NSError * __autoreleasing *)error;
- (BOOL)canExecuteSQLWithBoundParameters:(NSString *)sql
                              parameters:(NSArray<MADDatabaseParameter *> *)parameters;
```

The existing non-parameterized `executeSQL:...` remains the canonical method
and is unchanged. `MADDatabaseSQLProtocol` adds the required placeholder hook
`-sqlParameterPlaceholderForIndex:`. `MADDatabase` implements the default as
`?`; PostgreSQL overrides it as `$N` and SQL Server as `@pN` (1-based indexes in
the parameter array order).

A caller uses native binding only when the driver responds to the optional
execute method and `canExecuteSQLWithBoundParameters:parameters:` (when
implemented) returns YES. Otherwise it must use a verified literal rendering.
`canExecute...` lets a driver refuse a request whose values cannot be
represented safely through its native path; refusal is explicit and the caller
falls back without requesting the operation twice on the same connection.
`error:NULL` works on every method; a nil connection or a bind failure returns
NO and fills the supplied error.

### ODBC extension point (design only)

An ODBC-backed `MADDatabase` would respond to the same optional methods and
map the placeholder hook to ODBC `?` markers. It would call `SQLNumParams` or
count placeholders before execution, bind each `MADDatabaseParameter` with
`SQLBindParameter` using an indicator array (`SQL_NULL_DATA` for SQL NULL):

- INTEGER: `SQL_C_SBIGINT` to `SQL_BIGINT`;
- DECIMAL: exact `SQL_C_CHAR` decimal text to `SQL_DECIMAL`/`SQL_NUMERIC` with
  `ColumnSize = precision` and `DecimalDigits = scale`;
- TEXT: `SQL_C_CHAR` UTF-8 (or `SQL_C_WCHAR` with explicit encoding policy) to
  `SQL_VARCHAR`/`SQL_WVARCHAR` and explicit byte/character lengths; zero-length
  strings remain non-NULL;
- BOOLEAN: `SQL_C_BIT` to `SQL_BIT`;
- DATE/TIME/TIMESTAMP: `SQL_C_TYPE_DATE`/`SQL_TYPE_DATE`,
  `SQL_C_TYPE_TIME`/`SQL_TYPE_TIME`, `SQL_C_TYPE_TIMESTAMP`/`SQL_TYPE_TIMESTAMP`
  with explicit fractional precision;
- TIMESTAMPTZ: only if the ODBC driver exposes a lossless timezone-aware
  timestamp binding; otherwise report NO from
  `canExecuteSQLWithBoundParameters:parameters:` so callers use the verified
  literal path rather than silently converting to session local time.

No ODBC driver is implemented in this change. The extension point requires no
new protocol methods: drivers choose their own native API behind the optional
method and declare placeholder syntax through the hook.

## 2. Per-driver binding matrix

| Driver | Placeholder | Native path | Binding representation | Capability/fallback boundary |
|---|---|---|---|---|
| SQLite (`MADSqlite3`) | `?` | `sqlite3_bind_*` on a prepared statement | INTEGER `sqlite3_bind_int64`; BOOLEAN integer 0/1; DECIMAL/TEXT/DATE/TIME/TIMESTAMP/TIMESTAMPTZ exact UTF-8 text via `sqlite3_bind_text` (`SQLITE_TRANSIENT`); NULL `sqlite3_bind_null` | All kinds supported. `sqlite3_bind_parameter_count` must equal the parameter count. Invalid UTF-8 or embedded NUL is rejected with error; all statements are finalized on every path. |
| PostgreSQL (`MADPostgres`) | `$N` | `PQsendQueryParams` (`PQsendQuery` on the literal path) with `PQsetSingleRowMode` and `PQgetResult` streaming | Explicit OIDs: `INT8OID`, `NUMERICOID`, `TEXTOID`, `BOOLOID`, `DATEOID`, `TIMEOID`, `TIMESTAMPOID`, `TIMESTAMPTZOID`; values in text format with UTF-8 byte lengths; NULL supplied as a NULL value pointer | Native for all kinds; `canExecute...` returns NO when any parameter is TIMESTAMPTZ so MADQL source execution falls back to the verified literal path and preserves the caller's offset text (direct driver callers can still use timestamptz OID 1184 and get the server-normalized instant). Ordinary and parameterized result retrieval stream one row per `PGresult` in single-row mode instead of buffering the whole result; every early exit drains pending results before returning, and cancellation and connection cleanup are shared with the existing path. |
| MySQL (`MADMySQL`) | `?` | `mysql_stmt_prepare` + `mysql_stmt_bind_param` | INTEGER `MYSQL_TYPE_LONGLONG` signed; BOOLEAN `MYSQL_TYPE_TINY` 0/1; DECIMAL `MYSQL_TYPE_NEWDECIMAL` exact text; TEXT/DATE/TIME/TIMESTAMP/TIMESTAMPTZ `MYSQL_TYPE_STRING` exact UTF-8 text; NULL via `is_null` | Native for all kinds; `mysql_stmt_param_count` must match. Parameterized result metadata is collected after `mysql_stmt_execute` because MariaDB Connector/C reports `SELECT ?` columns as placeholder strings at prepare and replaces them with resolved types after execute; result columns are rebuilt before fetching. Existing non-parameterized fetch behavior and cancellation monitor are preserved. |
| SQL Server (`MADTdsClient`) | `@pN` | FreeTDS db-lib RPC `dbrpcinit("sp_executesql")`, `dbrpcparam`, `dbrpcsend` | Declarations `bigint`, `decimal(p,s)`, `bit`, `nvarchar(max)`; text/temporal sent as `SYBVARCHAR` (FreeTDS sends UTF-8 client text as `XSYBNVARCHAR` using the login client charset UTF-8); NULL as `dbrpcparam(..., maxlen=0, datalen=0, NULL)` | Native when SQL, declarations and every non-NULL value are at most 3500 UTF-8 bytes, every value is non-empty, NUL-free and decimal precision/scale is valid. Otherwise `canExecute...` returns NO and MADQL uses the verified literal path. Empty strings are excluded because FreeTDS db-lib `dbrpcparam` encodes `datalen == 0` as SQL NULL; the 3500-byte cap keeps the request inside FreeTDS's RPC/XSYBNVARCHAR path without truncation. Results require one initial `dbresults` call after `dbrpcsend` to load metadata. |

SQL Server connections now set `DBSETLCHARSET(login, "UTF-8")` in both the
MADTds and MADTdsClient login paths, and SQL Server string result conversion
decodes UTF-8 rather than the old `NSStringEncodingConversionAllowLossy`
constant. Without this, Unicode bound values and Unicode result columns were
round-tripped through the server's single-byte collation as mojibake.

## 3. Encoding, temporal and redaction rules

- **Values are never SQL syntax.** Placeholders come only from
  `sqlParameterPlaceholderForIndex:`; identifiers, aliases, operators and SQL
  fragments are never built from parameter values. Native execution never
  interpolates parameter text into the statement.
- **Exact decimal.** DECIMAL values are carried as canonical invariant text
  with declared precision/scale (no `double` conversion). SQLite, PostgreSQL
  (`NUMERICOID`) and MySQL (`MYSQL_TYPE_NEWDECIMAL`) send exact decimal text;
  SQL Server declares `decimal(p,s)`. Out-of-range precision or scale is
  rejected before binding or falls back per driver capability; it is never
  rounded silently. Known SQLite declared `NUMERIC`/`DECIMAL` column mapping
  remains the legacy SQLite numeric mapping (see Stage 3B financial notes);
  this change does not alter table schema types or caches.
- **Text.** Text is UTF-8. Embedded NUL and unrepresentable UTF-8 are rejected
  with a value-free error before reaching a driver. Zero-length text is valid
  for SQLite, PostgreSQL and MySQL; SQL Server uses literal fallback for it.
- **Temporal.** DATE, TIME, TIMESTAMP and TIMESTAMPTZ values are validated and
  canonicalized by MADQL before parameter construction. SQLite and MySQL bind
  temporal values as exact text so fractional seconds and caller offsets are
  preserved; PostgreSQL uses explicit date/time/timestamp OIDs (timestamptz
  direct binding uses OID 1184); SQL Server passes temporal text through an
  `nvarchar(max)` declaration so SQL Server parses it with the same text
  semantics as the literal path. MADQL uses PostgreSQL literal fallback for
  TIMESTAMPTZ source expressions to avoid server session-timezone
  normalization changing the textual offset compared with the literal path.
- **NULL.** nil/`NSNull` binds as SQL NULL with the declared kind; it does not
  collapse to empty string or zero. A NULL parameter is distinct from an empty
  text value on every native path.
- **Redaction.** Plan SQL and native execution SQL contain placeholders only,
  with no parameter values. When a literal fallback is used, the trace SQL is
  recompiled in redaction mode (`_redactParameterValues` and the fallback force
  flag) instead of echoing the value; source driver errors that echo SQL are
  passed through the existing recursive secret/value redaction before becoming
  `E_SOURCE`. Tests assert secret text and NUL-bearing values never appear in
  error messages or plan output.

## 4. MADQL integration

`MAD/Source/MADQL/MADQLExecutor.m` keeps the change tightly scoped to the
source-execution path:

- `sourceContextForNode:` enables `nativeParameterBinding` when the source
  database responds to the optional parameterized execute method and literal
  fallback has not been forced.
- `compileSourceExpression:` appends a `MADDatabaseParameter` in deterministic
  SQL traversal order and emits the driver placeholder; the existing
  `sourceSQLLiteralForParameter:` path is retained unchanged for fallback. Local
  SQLite node bindings and local evaluation are unchanged.
- `executeSourceNode:` compiles with parameter outputs, calls
  `canExecuteSQLWithBoundParameters:parameters:` when present, and on NO
  recompiles once with `_forceLiteralSourceParameters = YES` and executes
  through the canonical literal `executeSQL:` path. When native and a
  parameter list exist it calls the optional parameterized method; otherwise it
  calls the existing canonical method. Trace redaction uses the same fallback
  mode.
- `sourceSQLForNode:...` keeps its original signature as a wrapper over the
  parameter-aware overload, so existing callers and plan generation remain
  source-compatible.
- Result memory/disk-backed row-source work is orthogonal: our edits are
  confined to `sourceSQLLiteralForParameter:`, `MADQLCompileContext`,
  `locate localBindings` (resolution precision), `executeSourceNode:`,
  `sourceSQLForNode:` and `compileSourceExpression:`; no row-source or storage
  refactor is included.

## 5. Verification

Driver and CLI tests cover exact integer boundaries (`LLONG_MIN`/`LLONG_MAX`),
high-precision and scale decimal values (including near-tie and overflow
rejection), booleans, NULL vs null-not-allowed, Unicode/quotes/backslashes and
NUL/injection rejection, date/time/timestamp/timestamptz rules, repeated
parameters, nested `SELECT`/`WITH`, ordering, cancellation cleanup, capability
fallback and redaction. See the Stage 3B.1 typed-parameter evidence report
(outside the repository) for exact values, commands and live-server results.

## 6. Document parameters and publication identity

Stage 3C extends the same validation and redaction rules to modern revision-5
MADQL documents (`MADQL_PERSISTENCE.md` §7.2–7.3). Declarations persist as
`RptqMADQLParameter` rows (order, decoded name, type/precision/scale/nullability);
runtime values are supplied only by the caller (`--param NAME=JSON`,
`--params FILE`, serve/native refresh dialog/session) and validated against the
declarations before credentials, connections, publication or artifact creation.
Values are never stored in `.mad`, recovery snapshots, publication caches,
generation receipts, telemetry, logs or diagnostics. Parameterized generations
use receipt version 2 with `parameterDeclarationDigest` and the keyed
`parameterValueFingerprint` (`MAD-PARAM-VALUES-V1`, HMAC-SHA256 with a
per-publication-cache key; `keyId` recorded, never plaintext values); cached
reads, pinned reads and preview promotion verify definition digest, declaration
digest, value fingerprint and source identities and fail closed on mismatch.
See `MAD_REFRESH_PUBLICATION.md` §6 and `MADQL_PERSISTENCE.md` §7.3.
