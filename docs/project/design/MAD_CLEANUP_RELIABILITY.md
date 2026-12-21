# Focused SQLite header, timeout-test and binding reliability cleanup

This record covers the Stage 3E.3B.4 cleanup changes. It records toolchain and
test-readiness corrections without changing SQLite vendor/version/flags, Apple
framework dependencies, duplicate-index policy or database driver behavior.

## CLI SQLite header alignment and stale Xcode references

Before the change, the shared CLI compile commands in `CLI/build.sh` (tool and
fixture maker) and `Mac/build.sh` (bundled native CLI and standalone CLI) did not
include the products include directory exported by `MADSqlite3`. A CLI source
including `<sqlite3.h>` (for example `CLI/Source/Commands/MADCLIQueryCommands.m`)
resolved the macOS SDK header **3.54.0** (source ID `2026-04-09 12:25:13
8fa8248e...aapl`) while its symbols bound to the bundled **3.53.3**
`MADSqlite3.framework` (source ID `2026-06-26 20:14:12 d4c0e51e...`). The fix
adds `-I "${PRODUCTS}/include"` ahead of source include paths in both scripts;
`MAD/MAD.xcodeproj/project.pbxproj` also drops three obsolete references to
`usr/lib/libsqlite3.tbd`, which was redundant and could silently bind a missing
symbol to the system 3.51.0 library. No framework dependency, SQLite vendor
archive, compile option or driver policy was changed.

Evidence collected at the cleanup revision (private Stage 3E.3B.4 evidence):

- Header probe compiled with the old CLI flags: version **3.54.0**, source ID
  `2026-04-09 12:25:13 8fa8248e303219400c646a885e36dfc52eae33d83f4412e3f369b2be5373aapl`;
  `clang -H` resolved `MacOSX27.2.sdk/usr/include/sqlite3.h`.
- Header probe compiled with the new flags: version **3.53.3**, source ID
  `2026-06-26 20:14:12 d4c0e51e4aeb96955b99185ab9cde75c339e2c29c3f3f12428d364a10d782c62`;
  `clang -H` resolved the built products `include/sqlite3.h`.
- Runtime probe linked against `MADSqlite3`: `sqlite3_libversion()` 3.53.3 and
  matching source ID; `SQLITE_THREADSAFE=1`; bundled compile options
  `OMIT_PROGRESS_CALLBACK=1`, `ENABLE_FTS5=1`, `ENABLE_STAT4=1`,
  `ENABLE_COLUMN_METADATA=1`, `DQS=0`, `DEFAULT_PAGE_SIZE=8192`,
  `MAX_EXPR_DEPTH=0`; effective limits `SQLITE_LIMIT_ATTACHED=10`,
  `SQLITE_LIMIT_VARIABLE_NUMBER=32766`, `SQLITE_LIMIT_EXPR_DEPTH=0`,
  `SQLITE_LIMIT_FUNCTION_ARG=1000`; `sqlite3_interrupt` from a second thread
  stopped a recursive CTE step with `SQLITE_INTERRUPT` (9). The CLI's `otool -L`
  lists only `MADSqlite3.framework`, and sqlite symbols are `(from MADSqlite3)`.
- Existing cancellation/MADQL/SQLite suites continue to pass on Apple Debug and
  Release; Linux and Windows copies are verified by the Stage 3E.3B.4 run.

## MADQL timeout test readiness

The master failure of `MADQLTests.testExecutorLocalTimeoutDetectsIneffectiveInterrupt`
was a test setup race: a 0.5 s deadline started at execute entry could expire
during workspace/source preparation before the local statement reached its
`sqlite3_step` hook, leaving `normalHookAt` at zero and subtracting it from the
current monotonic time. The test now uses a generous pre-arm budget and arms the
measured 0.5 s deadline deterministically inside the existing test-only
`setTestingLocalSQLWillStepBlock:` hook via `testingArmTimeoutWithDuration:`
(the production deadline remains set once at execute entry and is unchanged).
Hook timestamps are only subtracted when set (`NAN` otherwise, which fails the
comparison instead of silently producing a value), and the positive control
with `setTestingSuppressLocalInterrupt:YES` still proves the test detects an
ineffective interrupt (suppressed completion takes the full scan).

An independent end-to-end test,
`MADQLTests.testExecutorTimeoutDeadlineIncludesPreparation`, sets a 0.15 s
production timeout and a deterministic provider connection delay of 0.4 s >
deadline; execution returns nil with `MADQLErrorDomain`/`MADQLErrorTimeout`
before the local step hook is reached, proving preparation is included in the
production deadline. Both tests passed repeated runs under CPU load (six
completed iterations, two tests each, zero failures) and in the full Apple
Debug suite; Linux and Windows ports carry the same changes.

## Fail-closed canonical binding contract (BUG-067 implemented on `fix/3e3b4-bug067`)

`MADDatabaseDataBinding` constructors already validate canonical values and set
`error`; `MADDatabaseSqlite3 -bindStatement:withBindings:` refuses a binding
whose `error` is non-nil. A binding that bypassed the constructors (KVC or
direct ivar mutation, copying such a binding, or `NSCopying`/`NSSecureCoding`
decoding) could hold a value class outside its declared type with no error. In
assertion-enabled builds the old binder raised `NSInternalInconsistencyException`;
in assertion-disabled Release builds `NSAssert` compiled out, the binder logged
once, called `sqlite3_bind_null`, returned success and stored SQL NULL. The
characterization test `MADDatabaseSqlite3BindingTests.testHandBuiltBindingOutsideTheContractAsserts`
proved the old Release behavior (stored column `typeof(c) = 'null'`, read back as
`[NSNull null]`), indistinguishable from a genuine SQL NULL of the same declared
type. Reachability is unchanged: all production construction sites use the
validating constructors and check `error` or the bind result; no production
archive/unarchive caller exists for `MADDatabaseDataBinding`. The remaining
reachable paths are malformed hand-built, copied or decoded objects.

The implemented contract (owner-authorized in the Stage 3E.3B.4 correction
assignment) rejects malformed inputs in both Debug and Release:

- **Canonical contract and error.** `MADDatabaseDataBinding -canonicalValidationError`
  validates the stored datatype/value pairing against canonical resolved types:
  Null accepts only nil or `NSNull`; Integer an exact signed 64-bit `NSNumber`;
  Float/Double a finite non-negative-zero `NSNumber`; String UTF-8 text or a
  finite epoch `NSNumber`; Decimal canonical exact-decimal text or a recognized
  non-finite token; Blob bounded `NSData` (`<= INT_MAX` bytes, non-null bytes
  when non-empty); unknown datatypes are refused. A construction `error` is
  returned unchanged. Malformed pairings return
  `MADDatabaseDataBindingErrorMalformedValuePairing` (code 9) in
  `com.everydayapps.mad.binding` with column number, declared type and stable
  value-class category only — never the value payload.
- **Binder fail-closed behavior.** `MADDatabaseSqlite3 -bindStatement:withBindings:`
  calls `canonicalValidationError` before any `sqlite3_bind` call and returns
  `NO` for nil or malformed bindings; the `NSAssert` debug exception and Release
  `sqlite3_bind_null` fallback were removed. Every valid canonical value is
  bound with the same storage class as before; genuine SQL NULL remains the
  explicit `MADDataTypeNull`/nil/`NSNull` path. `executeSQL:` validates binary
  placeholder counts when no parameter array is supplied, propagates a
  malformed-pairing failure as `MADDatabaseSqlite3ErrorValueUnrepresentable`
  (4786) with the payload-free underlying binding error, and clears reused
  bulk-statement bindings after a failed transaction set so no stale or
  fabricated value survives a retry.
- **Decoded archives.** `MADDatabaseDataBinding -initWithCoder:` requires the
  encoded field index and datatype, decodes value/error with secure classes,
  catches decoding exceptions, rejects a failed binding that carries a value or
  non-canonical datatype, and re-runs canonical pairing validation on decoded
  values. Malformed archives return nil; a valid binding (including a genuine
  NULL or a valid failed binding) keeps its existing archive form.
- **Callers and failure preservation.** `MADDataTableFast` insert/query paths
  report malformed bindings through `MADDataTableFastBindingError` rather than
  treating a failed bind as a zero-row or stale-row success. Refresh failures
  preserve the prior published result, receipt, manifest and existing output;
  rollback and retry publish a fresh generation with correct values.

Regression coverage is in `MADAPI/MADAPITests/MADDatabaseDataBindingTests.m`,
`MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3BindingTests.m`,
`MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3DatabaseTests.m`,
`MADSqlite3/MADSqlite3Tests/MADDataTableFastSelectTests.m`, and
`MAD/MADTests/MADReportExporterTests.m`
(`testFailedRefreshFromMalformedDecimalPreservesPublishedResultReceiptAndOutput`),
with Linux and Windows test copies. Apple Debug and Release, Linux and Windows
verification results are recorded in the Stage 3E.3B.4 correction evidence.
