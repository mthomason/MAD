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

## Malformed hand-built binding behavior (owner decision deferred)

`MADDatabaseDataBinding` constructors validate canonical values and set
`error`; `MADDatabaseSqlite3 -bindStatement:withBindings:` refuses a binding
whose `error` is non-nil. A binding that bypasses the constructors (KVC/direct
ivar mutation, copy of such a binding, or `NSCopying`/`NSSecureCoding` peer
construction) can hold a value class outside its declared type with no error.
In assertion-enabled builds the binder raises
`NSInternalInconsistencyException`; in assertion-disabled (Release) builds
`NSAssert` compiles out, the binder logs once and calls `sqlite3_bind_null`,
returns success, and stores SQL NULL. The corrected
`MADDatabaseSqlite3BindingTests.testHandBuiltBindingOutsideTheContractAsserts`
asserts both branches: Debug raises with no row inserted; Release returns YES,
`sqlite3_step` returns `SQLITE_DONE`, the stored column has `typeof(c) = 'null'`,
and it reads back as `[NSNull null]`, indistinguishable at the database from a
genuine `[NSNull null]` binding of the same declared type. Valid bindings and
genuine SQL NULL behavior are unchanged.

Reachability in the current tree: all production construction sites
(`MADDataTableFast` insert/select/group paths, `MADQueryCacheAddRow`,
`MADQuery+Sqlite3`, and typed parameter paths) call the validating constructors
and check `error` or the bind result. No production archive/unarchive caller
was found for `MADDatabaseDataBinding`; the remaining reachable paths are KVC or
direct ivar mutation, a copy of such an object, and public `NSCoding` decoding
of a crafted/corrupt archive (the coder accepts NSString/NSNumber/NSData/NSDate/
NSNull without re-validating the datatype/value class pairing). The binder's
Release fallback would therefore silently substitute NULL for any such
malformed binding once it reaches a bind call, including a future/third-party
caller.

Concrete fail-closed proposal (not implemented; owner review required):
`bindStatement:withBindings:` should return `NO` (with an actionable log/
diagnostic and no sqlite3_bind call) for any value/type combination outside the
canonical value classes, instead of asserting and falling back to
`sqlite3_bind_null`; genuine SQL NULL remains the explicit
`MADDataTypeNull`/`[NSNull null]` path. `MADDatabaseDataBinding
-initWithCoder:` should re-run canonical validation (or reject a malformed
archive with nil/error) so public archive decoding cannot create an invalid
binding, and callers already treat a `NO` bind as a failed query/bulk insert.
This changes the production binding contract for malformed inputs and is
deferred to the owner under `BUG-067`.
