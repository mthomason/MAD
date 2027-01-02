# BUGS_FIXED.md

The archive of [`BUGS.md`](BUGS.md): every entry whose defect has been fixed, moved
here verbatim so the open file stays readable. Nothing is deleted -- the text, the
bug's behaviour, what the fix took, the test that pins it and the commit hash are all
as they were in `BUGS.md`.

An entry arrives here when its Status says the defect is fixed (or it sits under
*Already fixed (for reference)*, which predates the in-place convention). A partly
fixed entry stays in `BUGS.md`, because the rest of it is still open.

`BUGS.md` keeps a one-line index of each entry below its framework heading, so a
reference to "BUGS.md, the X entry" still lands.

## MADAPI

### `MADDatabaseDataBinding` turned malformed, empty or out-of-range Decimal values into SQL NULL
- **Status:** Fixed 2026-12-15 (Stage 3B branch `feat/madql-stage3b`).
- **Where:** `MADAPI/Source/MADDatabaseDataBinding.{h,m}`,
  `MADSqlite3/Source/MADDatabaseSqlite3.m`, `MADSqlite3/Source/MADDataTableFast.m`,
  `MADPostgres/Source/MADDatabasePostgres.m`.
- **Behavior:** `MADCanonicalValueForType` fell through to `[NSNull null]` when a
  `MADDataTypeDecimal` value was empty text, malformed text, or outside the exact
  decimal range (and the PostgreSQL direct decimal helper returned `NSNull` for
  empty/malformed finite tokens). A financial row could silently become SQL NULL;
  an empty decimal string was indistinguishable from a genuine NULL.
- **Now:** a malformed, empty or out-of-range Decimal is a recoverable
  `MADDatabaseDataBindingErrorDomain` failure (`InvalidDecimal`, `EmptyDecimal`,
  `DecimalOutOfRange`, `UnrepresentableDecimalValue`) with value-free field/column/type
  userInfo and a nullable `error` property; the binding carries no value and
  `MADDatabaseSqlite3` refuses to bind it, propagating
  `MADDatabaseSqlite3ErrorValueUnrepresentable` with column context through the bulk,
  non-bulk, group-key and select paths. Genuine NULL remains `[NSNull null]`, zero remains
  `"0"`, and empty string columns remain `@""`; non-finite tokens stay text so downstream
  refresh/aggregates reject them explicitly. Aggregate failure messages no longer include
  the rejected value. PostgreSQL's direct helper preserves malformed/empty tokens instead
  of returning NULL.
- **Test:** `MADDatabaseDataBindingTests` (`testDecimalMalformedEmptyOutOfRangeAndUnsupportedFailExplicitly`,
  error-context/copy cases), `MADDatabaseSqlite3BindingTests`
  (`testDecimalMalformedEmptyAndOutOfRangeBindingsFailInsteadOfStoringNull`),
  `MADDataTableFastSelectTests` (bulk/non-bulk/group-key/select propagation and exact
  decimal sums), `MADDatabaseSqlite3DatabaseTests` (end-to-end Decimal materialization,
  legacy NUMERIC characterization) and `MADPostgresTests` helper assertions, with Linux
  and Windows ports.
- **Remaining migration decisions:** SQLite NUMERIC/DECIMAL declared-type mapping and
  SQL Server/PostgreSQL MONEY remain legacy Float/Number mappings pending a versioned
  cache/document migration; recorded in
  the Stage 3B evidence directory (outside the repository) and
  `docs/project/design/MADQL_STAGE3B.md`.

### `MADDatabaseConnection` subclasses do not survive the base class's `NSCopying` / `NSCoding`
- **Status:** Fixed 2026-10-18 (commit `a25756b5d`).
- **Where:** `MADAPI/Source/MADDatabaseConnection.m:34-62`
- **Behavior:** `-initWithCoder:` / `-encodeWithCoder:` / `-copyWithZone:` read and write
  the base class's *own* ivars. A concrete subclass cannot see those ivars (they are
  synthesized in the base `.m`, not declared in the header) and therefore shadows each
  one with its own storage — `MADDatabaseConnectionMySql` does exactly this with
  `@synthesize databaseType = _databaseType;`. The base's accessors are never consulted,
  so a copied or archived connection reads back with `MADDatabaseTypeUnknown`, a nil
  connection string, `requiresCredentials == NO` and a nil identifier.
  `MADDatabaseConnectionMySql` works around the copy half by overriding
  `-copyWithZone:` with a real initializer; nothing overrides the coding half.
- **Why it matters:** Any future persistence of a connection object — or of a
  `MADDatabase` that encodes its `databaseConnection` — silently loses the connection's
  state. Latent today: no archive of either type exists in the app or frameworks.
- **Now:** the four ivars are declared `@protected` in
  `MADAPI/Source/MADDatabaseConnection.h`, so a driver uses the base class's storage
  instead of shadowing it; the base's `-copyWithZone:` and coding methods therefore
  carry the standard properties, and `-initWithCoder:` dispatches through `[self init]`
  so a decoded driver's own initializer runs. The three drivers carry their own
  parameters as well: `MADDatabaseConnectionMySql` (host, database, port),
  `MADDatabaseConnectionSqlite3` (URL) and `MADDatabaseConnectionSQLServer` (host,
  server, database, port) override the coding pair, call super and restate
  `+supportsSecureCoding`. The header documents the contract for a third-party driver.
- **Test:** `MADDatabaseConnectionTests testSubclassCopyCarriesSubclassState` and
  `testSubclassNSCodingCarriesSubclassState` (renamed from `...DoesNotCarry...`), plus
  `MADMySQLTests testConnectionCodingRoundTripCarriesTheConnectionState`,
  `MADDatabaseSqlite3Tests testConnectionCodingRoundTripCarriesTheUrl` and
  `MADTdsClientTests testConnectionCodingRoundTripCarriesTheConnectionState`, each with
  its Linux port.

### `MADDatabase` is NSCoding-only, so secure archiving rejects it
- **Status:** Fixed 2026-10-18 (commit `4e9f5af6f`).
- **Where:** `MADAPI/Source/MADDatabase.h:32`, `MADAPI/Source/MADDatabase.m:50-63`
- **Behavior:** The class declares `NSCoding`, not `NSSecureCoding`, and does not
  implement `+supportsSecureCoding`. `+[NSKeyedArchiver archivedDataWithRootObject:requiringSecureCoding:YES
  error:]` therefore returns `nil` with an error. Its `-initWithCoder:` also uses the
  non-secure `-decodeObjectForKey:`, so even the modern class-matching decode APIs
  (`-decodeObjectOfClass:forKey:`) refuse it. Round-tripping works only through the
  classic path (`[[NSKeyedArchiver alloc] initRequiringSecureCoding:NO]` and an
  unarchiver with `requiresSecureCoding = NO`, which is *not* the default for
  `-initForReadingFromData:error:`).
- **Why it matters:** If a caller ever reaches for the secure APIs — the enforced
  default in recent SDKs — archiving fails at runtime with a nil result. Nothing in
  the app or frameworks archives a `MADDatabase` today (checked: the only
  `NSKeyedArchiver` users archive caches and query-visualization payloads), so this
  is latent.
- **Now:** the class declares `NSSecureCoding` and implements
  `+supportsSecureCoding`; `-initWithCoder:` decodes the connection with
  `-decodeObjectOfClass:` and the errors array with `-decodeObjectOfClasses:` allowing
  `NSArray` and `NSError`. The classic insecure round trip still works.
  `MADDatabaseMySQL`, `MADDatabaseSqlite3` and `MADDatabaseSQLServer` override no
  coding methods, so they inherit the conformance and need no change (their own ivars
  were never encoded by the base class).
- **Now (initializer):** `-initWithCoder:` dispatches through `[self init]` rather
  than `[super init]` (commit `8d78329f9`), so a decoded subclass runs its own `-init`
  before the archived base state is applied -- `MADDatabaseSQLServer`'s
  `MADNotificationError` observer, for example. This matches `-copyWithZone:`, which
  already constructs the copy through the concrete class's initializer.
- **Test:** `MADDatabaseTests testSupportsSecureCoding` and
  `testSecureCodingRoundTrip` (which replaces `testSecureArchivingIsUnsupported`);
  `testInsecureNSCodingRoundTrip` still passes, and
  `testDecodingRunsTheSubclassInitializer` pins the initializer dispatch. The Linux
  port asserts the conformance claim and GNUstep's strict-archive refusal, because
  GNUstep has no secure archiving (`Linux/README.md`).

### `MADDatabaseDataBinding`: `nil` vs `[NSNull null]` handled inconsistently
- **Status:** Fixed
- **Where:** `MADAPI/Source/MADDatabaseDataBinding.m:153`
- **Behavior:** Setting a `nil` value stores `[NSNull null]`, but setting an
  explicit `[NSNull null]` value leaves the stored value as `nil`. The two
  "no value" inputs should be treated identically.
- **Why it matters:** The asymmetry is real but was **harmless**, and the
  earlier "bad report data" claim was wrong. The only production reader of
  `.value` is `MADDatabaseSqlite3.m -bindStatement:withBindings:`, and both
  inputs bind SQL NULL there: an explicit `[NSNull null]` is caught by the
  `isEqual:` test at the top, and a `nil` falls through to `case MADDataTypeNull:`
  (`MADDatabaseSqlite3.m:373`) → `sqlite3_bind_null`. No caller observes the
  difference. Pinned by `MADDatabaseDataBindingTests.m:58-60`.
- **Now:** the nil test and the `[NSNull null]` test share one branch, so both
  store `[NSNull null]` with `datatype == MADDataTypeNull`.
- **Test:** `testInitWithNullValueStoresNSNull` (renamed from
  `testInitWithNullValueLeavesValueNil`).

### `NSStringFromMADQueryType`: "TypeCache" missing for `MADQueryTypeCacheIndexDropParameters`
- **Status:** Fixed
- **Where:** `MADAPI/Source/MADQueryType.h:64`
- **Behavior:** `NSStringFromMADQueryType(MADQueryTypeCacheIndexDropParameters)`
  returns `@"MADQueryIndexDropParameters"` — the `TypeCache` segment is dropped.
- **Why it matters:** Any UI that surfaces the query-type name (logs, debug
  views, future AI-generated-query display) will show the wrong string.
- **Now:** it returns `@"MADQueryTypeCacheIndexDropParameters"`, matching the
  sibling `...IndexCreateParameters` case directly above it. Pinned by
  `testNSStringFromMADQueryTypeCacheIndexDropParameters` (renamed from
  `testNSStringFromMADQueryTypeCacheIndexDropParametersDefect`).

### `NSStringFromMADQueryType`: `MADQueryTypeSampleDataTableRange` unmapped
- **Status:** Fixed
- **Where:** `MADAPI/Source/MADQueryType.h:72`
- **Behavior:** `MADQueryTypeSampleDataTableRange` (raw value 28) falls through
  the switch and returns `@"MADQueryTypeUnknown"`.
- **Why it matters:** A whole query type is unnamed; anything keyed off the name
  (persistence, UI) will mislabel it.
- **Now:** it has its own case and returns `@"MADQueryTypeSampleDataTableRange"`.
  Pinned by `testNSStringFromMADQueryTypeSampleDataTableRange` (renamed from
  `testNSStringFromMADQueryTypeSampleDataTableRangeFallsThrough`).

### `MADConnectionViewController` / `MADConnectionSQLGenericViewController` `-databaseConnection` throws an NSString
- **Status:** Fixed 2026-10-18 (commit `f492cb00f`).
- **Where:** `MADAPI/Source/MADConnectionViewController.m:279`,
  `MADAPI/Source/MADConnectionSQLGenericViewController.m:353`
- **Behavior:** The override point is implemented as `@throw NSInternalInconsistencyException;`,
  which throws the *name constant* — an `NSString` — rather than an `NSException`.
  Every "subclass me" method on `MADDatabase` builds a real
  `[NSException exceptionWithName:NSInternalInconsistencyException reason:... userInfo:nil]`
  from the same constant; these two do not.
- **Why it matters:** A `@catch (NSException *e)` — the only shape anything in this
  codebase writes — does not catch it; the throw surfaces as an unknown exception
  object. Only the abstract-method misuse path hits it, so the blast radius is small,
  but the inconsistency is real.
- **Now:** both overrides build a real `NSException` with name
  `NSInternalInconsistencyException` and a reason naming the class to subclass,
  matching `MADDatabase`'s abstract methods.  A `@catch (NSException *)` now catches
  it.
- **Test:** `MADConnectionViewControllerTests testDatabaseConnectionThrowsOnBaseClass`
  and `testDatabaseConnectionThrowsOnSQLGenericClass`, which now catch `NSException`
  and assert its name and reason (previously they caught `id` and asserted the thrown
  object was the name constant).

## MADDataStructures

### The linked list and queue leaked their node chains on deallocation
- **Status:** Fixed 2026-11-30 (code commit `db484e277`).
- **What:** `MTLinkedListNode` links `next` and `prev` strongly.  A list (or
  `MTQueue`, which builds the same nodes) with two or more entries therefore held a
  retain cycle between adjacent nodes.  `-dealloc` released only the head/tail, so the
  cycle kept the chain and every payload alive after the container was gone.
- **Now:** both `MTLinkedList` and `MTQueue` unlink the chain in `-dealloc` (walk
  `next`, nil both links); the payloads are released with the nodes.
- **Test:** `MTLinkedListTests testDeallocatingTheListReleasesItsNodesAndData`,
  `testDeallocatingAfterInsertReleasesItsNodesAndData`,
  `testDeallocatingAfterReverseReleasesItsNodesAndData`;
  `MTQueueTests testDeallocatingTheQueueReleasesItsNodesAndData`.
- **Where:** `MADDataStructures/Source/MTLinkedList.m`, `MTQueue.m`.

### `MTEdge`'s convenience initializer dropped its object
- **Status:** Fixed 2026-11-30 (code commit `db484e277`).
- **What:** `-initWithUniqueID:origin:destination:andObject:` accepted an object and
  passed `nil` to the designated initializer, so `edge.object` was always nil.
- **Now:** it passes the object through.
- **Test:** `MTGraphTests testEdgeInitializerKeepsItsObject`.
- **Where:** `MADDataStructures/Source/MTEdge.m:44`.

### `MTGraph -removeVertex:` left edges that name the removed vertex
- **Status:** Fixed 2026-11-30 (code commit `db484e277`).
- **What:** an edge lives in its origin's `incidentEdges` and names both endpoints
  (weakly).  `-removeVertex:` removed only the vertex from the graph's array, so an
  edge whose destination was the removed vertex stayed in its origin's list with a nil
  destination; a half-edge remained in `allEdges` and in the algorithms.
- **Now:** `-removeVertex:` removes every edge that names the vertex from every
  remaining vertex before removing it.
- **Test:** `MTGraphTests testRemovingAVertexRemovesItsIncidentEdges`,
  `testDeallocatingTheGraphReleasesItsVerticesAndEdges`.
- **Where:** `MADDataStructures/Source/MTGraph.m -removeVertex:`.

## MAD (framework)

### BUG-041 — A superseded refresh could publish over newer pending state and clear the new operation
- **Component:** Shared portable document execution / publication commit boundary (UIKit and headless)
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `8177ecc2f`).
- **Where:** `MAD/Source/MADDocumentExecution.m` (`publishPendingResult:...`, `beginRefreshResultWithError:`, `discardPendingResult:`, publication gate).
- **Evidence:** `publishPendingResult:` checked `_pendingResult == pendingResult` before acquiring `_publicationGateLock`; a newer refresh could replace `_pendingResult` while the older refresh waited for the gate. The older refresh then committed its staged result, and its commit-state installation cleared `_pendingResult` unconditionally, erasing the newer operation's pending state. `MADOrdinaryReportTests testSupersededRefreshCannotPublishOrClearNewerPendingState` pauses refresh A after the early check, starts B staging, releases A, and verifies A is refused with `MADDocumentExecutionErrorStaleResult`, B's pending state remains staged and discardable, the prior verified result/receipt/timestamp are unchanged, only A's staging is removed and the baseline pin remains. The fix revalidates under `_publicationStateLock` after acquiring the publication gate, releases only the superseded operation's pins/staging, and clears pending state only when it still equals the operation's result.
- **Impact:** Under overlapping refreshes, an older result could overwrite a newer publication or erase the newer pending result, leaking or misreporting publication state and violating latest-intent semantics.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `DESIGN-010`.
- **Test:** `MADOrdinaryReportTests testSupersededRefreshCannotPublishOrClearNewerPendingState`; `MADPublicationIntegrityTests` and the existing cancellation/fresh-process tests.
- **Commit:** `8177ecc2f`.

### BUG-042 — Installed publication manifest could be reread after the publication lock was released
- **Component:** Shared portable document execution / committed manifest identity
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `8177ecc2f`).
- **Where:** `MAD/Source/MADDocumentExecution.m` (`publishPendingResult:...` commit state installation), `MADPublicationReceipt` `generation.json`.
- **Evidence:** The execution reread `generation.json` after releasing the shared publication lock, so a second writer/committed generation could replace the receipt between commit and installation; the installed in-memory manifest could then describe a different generation from the installed result. `MADOrdinaryReportTests testCommittedPublicationManifestMatchesInstalledResultDespiteReceiptReplacement` swaps `generation.json` in the `didCommit` observer, then verifies the installed manifest matches the installed result identifier even though the on-disk receipt now names another generation, and that publication load state/error remain consistent. The fix captures and validates the manifest inside the commit transaction's state-install hook while the shared publication lock is held and never rereads it afterward.
- **Impact:** Readers could observe metadata and data from different generations, undermining verification and cache trust after concurrent publication.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `DESIGN-010`.
- **Test:** `MADOrdinaryReportTests testCommittedPublicationManifestMatchesInstalledResultDespiteReceiptReplacement`.
- **Commit:** `8177ecc2f`.

### BUG-043 — Existing query fields absent from materialized rows were not treated as incomplete design previews
- **Component:** MAD document result verification / layout field availability / print-export refusal
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `8177ecc2f`).
- **Where:** `MAD/Source/MADocument.m` (`computeFieldsIncompleteForResult:`, `resultColumnKeyForQueryField:`, `isCurrentResultIncompleteForCurrentLayout`, `updatePreviewStateIfNeeded`, `verifyCurrentResultForExportWithError:`), `MAD/Source/MADocumentResult.h` (`MADocumentErrorResultIncomplete`).
- **Evidence:** Corrective branch lacked a structural check that active query fields and element bindings are present in the materialized result's `columnKeys`; a label for an existing query field not in the materialized rows could be treated as verified and was not refused for final print/export, and preview could not distinguish it from NULL/empty values. `MADOrdinaryReportTests testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification` materializes a subset (`amount` only), adds a layout label bound to existing unmaterialized `name`, verifies the result becomes incomplete design preview, rendering emits the localized placeholder, export fails with `MADocumentErrorResultIncomplete`, the receipt and prior verified result stay unchanged, and layout-only reuse of a materialized field remains verified. It also adds a projection-only newly created query field bound to a new label and verifies incomplete/preview placeholder classification (test-only commit `8ce87306a`). `testUnboundAndInvalidFieldBindingsAreIncompleteDesignPreview` covers unbound/invalid bindings; `testLegitimateNullEmptyAndZeroValuesAreNotMissingFields` proves NULL, empty string and zero are not missing fields.
- **Impact:** A report layout could display a blank/error for a real but unmaterialized field and final output could proceed as if complete; users could not tell a missing field from a legitimate NULL/blank/zero value.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `BUG-040`, `DESIGN-010`.
- **Test:** `MADOrdinaryReportTests testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification`, `testUnboundAndInvalidFieldBindingsAreIncompleteDesignPreview`, `testLegitimateNullEmptyAndZeroValuesAreNotMissingFields`.
- **Commit:** `8177ecc2f`.

### BUG-044 — Absent render column was reported as a datasource read failure
- **Component:** MAD report data source / preview placeholder resolution
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `8177ecc2f`).
- **Where:** `MAD/Source/MADDocumentRenderDataSource.m` (`table:hasColumnKey:`, `dataForRow:column:error:`).
- **Evidence:** Looking up a bound column key absent from the materialized table propagated `MADDataTableFast` code 8927 ("Missing results") as a datasource failure, rather than classifying the cell as absent so design preview can render `[Missing field: <key>]` while keeping real read errors. The data source now caches the table's column identifiers by table identity and column count and returns nil without error for an absent key; underlying representation/read failures still return structured errors. Verified by `testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification` rendering a preview page with an unmaterialized field and by the existing render failure tests.
- **Impact:** Design preview of an existing-but-unmaterialized field failed as a technical datasource error instead of showing a safe placeholder, and final export could not cleanly distinguish absence from failure.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `BUG-043`, `BUG-040`.
- **Test:** `MADOrdinaryReportTests testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification`; existing `MADReportRenderFailure`/render error tests.
- **Commit:** `8177ecc2f`.

### BUG-045 — Row-semantics snapshots missed parameter/typed binding changes and admitted delimiter collisions
- **Component:** MAD publication receipt / row-semantics identity used by design preview and commit verification
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `8177ecc2f`).
- **Where:** `MAD/Source/MADPublicationReceipt.{h,m}` (`MADPublicationRowSemanticsFingerprint`), `MAD/Source/MADocument.m` (`MADocumentRowSemanticsSnapshot`, refresh expected snapshot, commit validation, preview state), parameter revision tracking.
- **Evidence:** A textual snapshot concatenated source/query/join/filter/group/sort/parameter fields without unambiguous framing or value typing: values could collide across field boundaries, display-identical values of different types could compare equal, and parameter-only changes were not tracked when the store query-change revision was unchanged. The shared canonical fingerprint now hashes length-prefixed, tagged fields including selected database/query, source credentials (excluding sensitive key material), SQL, tables, links, predicates including literal operands, groups, sort, limit mode and typed runtime parameter bindings; `MADocument` compares it for preview, refresh validation and export. `testParameterAndTypedBindingChangesInvalidateVerification` verifies a parameter-only or typed-binding change invalidates verification and fails closed while preserving prior state; `testRowSemanticsFingerprintDistinguishesTypedAndDelimitedBindings` covers delimiter collisions, type differences and predicate literal changes.
- **Impact:** A result acquired under binding A or a row-set-changing edit could remain verified under binding B or be misclassified as a safe projection-only preview; commit could publish rows under changed semantics.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `DESIGN-010`, `BUG-043`.
- **Test:** `MADOrdinaryReportTests testParameterAndTypedBindingChangesInvalidateVerification`, `testRowSemanticsFingerprintDistinguishesTypedAndDelimitedBindings`, `testLayoutEditReusesVerifiedRowsWhileQueryEditRefusesVerification`.
- **Commit:** `8177ecc2f`.

### BUG-056 — Invalid or unset aggregate functions and scopes silently became SUM or an unfiltered report
- **Component:** MAD aggregate query generation / CLI layout interchange
- **Status:** Fixed 2026-12-20; merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1` (fix commit(s) `449bcb9f5fe651a4f0d8a4aa32c9bdebc7413a69`).
- **Where:** `MAD/Source/MADQueryCacheAggregateFunction.m` (`NSStringForAggregateFunctionType`, `-getSql:`), `CLI/Source/Authoring/MADCLILayoutInterchange.m` (`+modelForDocument:query:error:` aggregate emit branch).
- **Reproducer:** On base `a28e3afaf`, `MADQueryCacheAggregateFunction` mapped `MTAggregateFunctionTypeUnknown`, `MTAggregateFunctionTypeNotSet` and every unmatched function value to `SUM`, and its scope switch let any non-page/section value fall through to report scope. CLI layout emit likewise initialized `function = @"sum"` and `scope = @"report"` and only replaced known enum cases, so a stored aggregate with an unknown function or scope was emitted as SUM or report instead of being refused. Unit tests now feed unknown/unset/numeric-invalid function values and unknown scope and assert nil SQL plus an error; CLI `run-aggregate-render-tests.py` checks layout rejection for `median`/`worksheet`/missing group, and mutates a stored aggregate's `functionType` and `groupType` to 99 (`layout emit` refuses E_LAYOUT and creates no output).
- **Impact:** A malformed, newer or older stored aggregate could silently render a whole-column SUM or an unfiltered report aggregate, producing plausible but wrong totals. It now fails with an actionable aggregate/layout error before display or export.
- **Next decision / missing proof:** Fixed in merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1`. Existing invalid-function authoring checks remain the user-facing validation; no new functions are added.
- **Test:** `MADQueryCacheAggregateFunctionTests testUnknownAndUnsetAggregateFunctionsAreRefused`, `testUnsupportedAggregateScopeIsRefused` (Apple/Linux/Windows copies); `CLI/Tests/run-aggregate-render-tests.py` `unknown_function`, `unknown_scope`, `unknown_group`, `stored_unknown_function`, `stored_unknown_scope`.
- **Commit:** `449bcb9f5fe651a4f0d8a4aa32c9bdebc7413a69`.

### BUG-057 — SUM and AVG over non-numeric fields rendered a fabricated zero instead of refusing
- **Component:** MAD aggregate query generation / rendered exports
- **Status:** Fixed 2026-12-20; merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1` (fix commit(s) `449bcb9f5fe651a4f0d8a4aa32c9bdebc7413a69`).
- **Where:** `MAD/Source/MADQueryCacheAggregateFunction.m` (`-getSql:` arithmetic field-type check).
- **Reproducer:** On base, a report-footer `SUM` over the synthetic text column `label` (`Beta`, `alpha`, `gamma`) rendered `0` in JSON-report; `SUM` over a BLOB column was likewise not refused. The candidate refuses the query with `SUM requires a numeric field` and the export exits E_OUTPUT without producing a file; `MEAN` is covered identically. `COUNT`, `MIN` and `MAX` remain supported for non-numeric fields. Tests cover String, Blob, Date and Unknown column types; numeric Bit/Integer/Short/Long/LongLong/Int24/Float/Double/Number/Decimal types remain accepted.
- **Impact:** Users could receive a convincing zero total for an aggregate that has no numeric meaning. Unsupported arithmetic now fails explicitly instead of inventing a value.
- **Next decision / missing proof:** Fixed in merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1`. Numeric coercion or string parsing is not performed.
- **Test:** `MADQueryCacheAggregateFunctionTests testArithmeticAggregatesRequireNumericField` (Apple/Linux/Windows copies); `CLI/Tests/run-aggregate-render-tests.py` `sum_text`, `mean_text`, `sum_blob`.
- **Commit:** `449bcb9f5fe651a4f0d8a4aa32c9bdebc7413a69`.

### BUG-058 — Text MIN/MAX used SQLite binary collation instead of the report's LSASC fold
- **Component:** MAD aggregate query generation / text extrema rendering
- **Status:** Fixed 2026-12-20; merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1` (fix commit(s) `449bcb9f5fe651a4f0d8a4aa32c9bdebc7413a69`).
- **Where:** `MAD/Source/MADQueryCacheAggregateFunction.m` (`-getSql:` non-decimal MIN/MAX column expression), `MADFoundation/Source/NSString+Comparison.m` (`MADStringOrderedCompareUTF8` order).
- **Reproducer:** On the synthetic `text_probe` rows `label = Beta, alpha, gamma` (explicit MADQL order), base JSON-report rendered `MIN(label) = Beta` because SQLite's default binary collation places uppercase `B` before lowercase `alpha`; the report formatter's LSASC fold orders `alpha < beta < gamma`, so the candidate renders `alpha` for MIN and `gamma` for MAX. Exact-decimal MIN/MAX continue through the decimal UDFs; numeric/blob types keep plain comparison. Unit tests assert `MIN(main.tbl.amount COLLATE LSASC)`/`MAX(...)` for text and unchanged SQL for integer columns.
- **Impact:** Text extrema could disagree with report group ordering and folded group equality, including for case/accent-folded keys fixed under BUG-053. MIN/MAX now use the same type-derived collation as cache indexes and group boundaries.
- **Next decision / missing proof:** Fixed in merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1`. SQLite's tie result among fold-equal distinct spellings remains SQLite's choice; the selected value is a row value from the extremal folded key.
- **Test:** `MADQueryCacheAggregateFunctionTests testTextMinMaxUseReportCollation` (Apple/Linux/Windows copies); `CLI/Tests/run-aggregate-render-tests.py` text-probe `MINLABEL`/`MAXLABEL`/`COUNTLABEL`.
- **Commit:** `449bcb9f5fe651a4f0d8a4aa32c9bdebc7413a69`.

### BUG-059 — Render aggregate cache key omitted group-column identity and order, reusing results across different group memberships
- **Component:** MAD render data source / render-local aggregate result cache
- **Status:** Fixed 2026-12-20; merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1` (fix commit(s) `2b97501be2831c525b63ef1a21344fde4afdeec1`).
- **Where:** `MAD/Source/MADDocumentRenderDataSource.m` (`-cacheKeyForColumnKey:...`, `MADRenderAggregateCacheKey`).
- **Reproducer:** The incoming cache key for section-scope aggregates held the normalized ancestor key values and their types, but not the table sort-descriptor columns that `MADDataTableFast -whereClauseForGroupKeys:` pairs positionally with those values. In `MADRenderAggregateDataSourceTests testSectionSumTracksGroupFieldMembership` (rows with `(g1,g2,amount)` = `(A,B,1),(A,C,10),(D,A,100),(E,A,1000)`), grouping by `g1` and then changing the table sort to `g2` with the same group label `A` returned 11 instead of 1100; `testSectionSumTracksReversedGroupOrder` returned 10 instead of 20 when `(g1,g2)` was reversed. The cache key now includes the ordered group column keys as well as types and normalized values, and both tests pass.
- **Impact:** Changing a group field or group-level order within one pinned generation could reuse a sum/mean/count/min/max computed for a different row set, silently producing a wrong report value. Section membership is now keyed by the same positional columns the SQL predicate evaluates.
- **Next decision / missing proof:** Fixed in merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1`. Regression tests: `MADRenderAggregateDataSourceTests testSectionSumTracksGroupFieldMembership`, `testSectionSumTracksReversedGroupOrder`, plus folded/NULL/empty and decimal-scale key tests.
- **Test:** `MADRenderAggregateDataSourceTests testSectionSumTracksGroupFieldMembership`, `testSectionSumTracksReversedGroupOrder`, plus folded/NULL/empty and decimal-scale key tests.
- **Commit:** `2b97501be2831c525b63ef1a21344fde4afdeec1`.

### BUG-060 — Render aggregate cache key collapsed adjacent floating-point group keys through NSNumber.stringValue
- **Component:** MAD render data source / render-local aggregate result cache
- **Status:** Fixed 2026-12-20; merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1` (fix commit(s) `2b97501be2831c525b63ef1a21344fde4afdeec1`).
- **Where:** `MAD/Source/MADDocumentRenderDataSource.m` (`MADRenderNormalizeAggregateGroupValue`).
- **Reproducer:** Floating group values were normalized through `NSNumber -stringValue`, which keeps about 16 significant digits: `@(1.0000000000000002).stringValue` and `@(1.0000000000000004).stringValue` both equal `"1"`, while SQLite's `column = ?` predicate binds the exact doubles and distinguishes them. A Double group column with rows `(1.0000000000000002, 10)` and `(1.0000000000000004, 20)` returned 10 for the second group from the cache (`testSectionSumDistinguishesCloselySpacedDoubleGroupKeys` before correction). Floating/Number column values now normalize with a round-trip (`%.17g`) spelling before canonicalization; integer and NSDecimalNumber spellings are unchanged.
- **Impact:** Distinct floating group keys could silently share one cached aggregate result. The corrected key matches the exact predicate equality while retaining canonical decimal reuse for equal numeric values.
- **Next decision / missing proof:** Fixed in merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1`. Regression test: `MADRenderAggregateDataSourceTests testSectionSumDistinguishesCloselySpacedDoubleGroupKeys`.
- **Test:** `MADRenderAggregateDataSourceTests testSectionSumDistinguishesCloselySpacedDoubleGroupKeys`.
- **Commit:** `2b97501be2831c525b63ef1a21344fde4afdeec1`.

### BUG-061 — Enum-backed integer columns were refused by the numeric SUM/AVG field-type check
- **Component:** MAD aggregate query generation (`MADQueryCacheAggregateFunction`)
- **Status:** Fixed 2026-12-20; merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1` (fix commit(s) `2b97501be2831c525b63ef1a21344fde4afdeec1`).
- **Where:** `MAD/Source/MADQueryCacheAggregateFunction.m` (`MADAggregateFunctionSupportsArithmetic`).
- **Reproducer:** `MADDataTypeEnum` is stored as SQLite `INTEGER` (`+[MADDatabaseSqlite3 sqlite3NativeType:]`) and maps to `MADDataTypeInteger` in `MADDataType`/data binding, but the new arithmetic allow-list omitted it, so `SUM`/`AVG` over an Enum field returned the "requires a numeric field" refusal while `Integer`/`Short`/`Bit` passed. `MADRenderAggregateDataSourceTests testEnumArithmeticAggregateIsAccepted` asserts `SUM(main.tbl.status)` is generated for `MADDataTypeEnum`; it passed after adding Enum to the allow-list.
- **Impact:** Existing reports with integer-backed enum fields could no longer compute SUM or AVG after the BUG-057 validation was added. Non-numeric String/Blob/Date/Unknown types remain refused.
- **Next decision / missing proof:** Fixed in merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1`. Regression test: `MADRenderAggregateDataSourceTests testEnumArithmeticAggregateIsAccepted`.
- **Test:** `MADRenderAggregateDataSourceTests testEnumArithmeticAggregateIsAccepted`.
- **Commit:** `2b97501be2831c525b63ef1a21344fde4afdeec1`.

### BUG-065 — Layout cache key omits saved layout revision; edited report can reuse stale pages
- **Component:** MAD framework formatter layout/index cache (`MADReportFormatter`, `MADArrayCaching`)
- **Status:** Fixed 2026-12-20; merged PR #133 at master `0868ba04f637500b931cfa3c1671ba3e3878784a` (fix commit(s) `4ae98a70e818a6dd15a21060c80b0cb3a66ce229`).
- **Where:** `MAD/Source/MADReportFormatter.m` — `-newStringNameCurrentReportIndexes:andHash:` and `-newStringNameCurrentReportLayout:andHash:` build the cache name from `layoutIdentifier` (`_filename.hash` or `overrideIdentifier.hash`), `"ih"`/`"lh"`, printable size and generation identifier; no saved layout/definition/formatter dependency digest is included. `-format:contentChanged:NO` loads those stores and `needsFormat` returns NO when both counts are non-zero and the row cache exists.
- **Reproducer:** In an isolated cache environment, refresh `fixtures/layouts/base.mad` saved as `report.mad`, format it (114 pages), then overwrite `report.mad` with `fixtures/layouts/groups1.mad` (same filename and published generation). Calling `document format` or `[formatter format:size contentChanged:NO]` returns the stale 114-page layout with `layoutPasses=0`; the same layout in a fresh cache produces 115 pages. A font-style variant also reuses the old layout (`layoutPasses=0`); changing the printable size creates a new key and repaginates 186 pages; a refresh publishes a new generation key and repaginates correctly. `mad export --cached --deterministic --format json-report` refuses the changed definition with `E_STALE` before rendering.
- **Impact:** Direct formatter/document render paths that use `contentChanged:NO` (or an existing cache after a layout/group/font edit in the same filename and generation) can display pages, membership and totals from the previous saved definition instead of invalidating derived layout. CLI export is protected by the definition-receipt check, but the cache key itself does not derive validity from the layout definition or formatting dependencies.
- **Next decision / missing proof:** Fixed in merged PR #133 at master `0868ba04f637500b931cfa3c1671ba3e3878784a`. Implementation and regression coverage merged; no further owner decision is required for the approved dependency identity, versioned namespace, validation/recovery and 64 KiB decoded-page default.
- **Now:** `MADReportFormatter` derives a canonical SHA-256 dependency identity (`MAD-LAYOUT-DEPENDENCY-V1`) over engine/platform/locale, document path/name/override, render node, pinned result identifier and row count, result schema identity/types/precision, page geometry/margins/paper/options, and the canonical store graph of the effective definition (including unsaved edits, grouping/detail ordering, bands, frames, typography, formats, metrics); credentials are excluded. Versioned layout stores live in `<legacyIdentifier>_v2_<digest>.madac`, so a changed definition/group/font/paper/locale yields a different namespace and rebuilds while an unchanged document reopened in another process reuses the same layout. Existing result receipts, legacy-result policy, `E_STALE` export checks and provider SQL are unchanged; `E_STALE` still refuses CLI export of a changed definition before rendering. Presentation edits reuse only when the canonical identity matches; conservative local reformat is accepted. Design record: `docs/project/design/MAD_LAYOUT_CACHE.md` (`DESIGN-013`).
- **Test:** `MADReportExporterTests testLayoutCacheIdentityInvalidatesAndReusesByDependency` (Apple/Linux/Windows copies) verifies canonical digest, unchanged reuse, font edit and exact restore, page-height geometry, paper size, numeric-format locale, nested groups, refresh generation and same-named documents in different folders.
- **Commit:** `4ae98a70e818a6dd15a21060c80b0cb3a66ce229` (candidate branch `fix/3e3b4-layout-cache`).

### BUG-066 — Damaged layout cache page yields a partial page without error instead of rebuilding or failing
- **Component:** MAD framework/MADSqlite3 layout cache reads (`MADArrayCaching`, `MADReportPageBuilder`)
- **Status:** Fixed 2026-12-20; merged PR #133 at master `0868ba04f637500b931cfa3c1671ba3e3878784a` (fix commit(s) `4ae98a70e818a6dd15a21060c80b0cb3a66ce229`).
- **Where:** `MADSqlite3/Source/MADArrayCaching.m` `-objectAtIndex:` returns nil when unarchiving or page validation fails; `MAD/Source/MADReportPageBuilder.m` builds a page from a nil page-layout array instead of treating the damaged derived record as a cache miss to rebuild or a structural failure.
- **Reproducer:** Refresh the 5,000-row/114-page base fixture and build its `.madac` layout cache; flip one payload byte in row `ci=0` of both cache files. A full page build returns exit 0 with no reported render error, but sections drop 5230→5184, rowRepresentations 5230→5184, lines 30230→29969 and chars 663957→658424 (46 sections/261 lines lost on page 0). Removing the derived `.madac` files and rendering offline rebuilds the same 5230/30230/663957 counts with `layoutPasses=1`. With the compact experiment record, the damaged payload increments `binaryDecodes` with `legacyDecodes=0`, so no legacy archive fallback succeeds.
- **Impact:** Corrupt or partially written derived layout silently omits page content while the API reports a successful page/report; a failed derived-cache read must invalidate and rebuild from verified rows when possible, or explicitly fail without presenting partial output.
- **Next decision / missing proof:** Fixed in merged PR #133 at master `0868ba04f637500b931cfa3c1671ba3e3878784a`. Implementation and deterministic corruption/recovery coverage merged; no further owner decision is required for the approved validation, offline rebuild and explicit-failure rules.
- **Now:** compact `MADPG001` records are validated before consumption (magic/version/kind/flags/count with checked arithmetic/length/page identity/identity hash/FNV-1a checksum/section fields) and v2 stores validate schema, manifest checksum/version/digest/completion and contiguous page coverage (`count/min/max`, kind, blob type/length) at open without scanning every payload. `MADReportFormatter` validates page layout/row-ID correspondence before page building and on data-source row reads. On open or access failure it discards only that identity's v2 files/sidecars and rebuilds once from pinned verified rows offline with zero provider opens; a second failure returns structured `MADReportRenderErrorDerivedLayoutCorrupt` (code 7) with explicit localized error. No retry loops, omitted sections, mixed generations, blank success or partial export; existing output destination and prior valid result/receipt are preserved. Legacy `.madac` archives are never decoded as modern records and are rebuilt from verified rows. Scratch/export operation namespace tracking survives `overrideIdentifier` restoration. Design record: `docs/project/design/MAD_LAYOUT_CACHE.md`.
- **Test:** `MADDatabaseSqlite3DatabaseTests` golden/malformed/namespace/rollback/budget/concurrency tests (Apple/Linux/Windows); `MADReportExporterTests testLayoutCacheCorruptionRecoversOfflineAndMatchesCleanOutput` (late-page export corruption, swapped pages, damaged index page, incomplete manifests, direct shared-cache corruption, offline source-deleted rebuild matching clean output) and `testLayoutCacheUnrecoverableFailurePreservesDestination` (Apple/Linux; intentionally skipped on Windows where the directory-removal fault is unavailable).
- **Commit:** `4ae98a70e818a6dd15a21060c80b0cb3a66ce229` (candidate branch `fix/3e3b4-layout-cache`).

### BUG-067 — Assertion-disabled SQLite binder substitutes SQL NULL for a malformed hand-built binding and reports success
- **Component:** MADAPI database binding / MADSqlite3 binder (`MADDatabaseDataBinding`, `MADDatabaseSqlite3 -bindStatement:withBindings:`)
- **Status:** Fixed 2026-12-20; merged PR #136 at master `9cab006577d50b8005428ee555309cf8aef045ff` (fix commit(s) `e199b961d90dc8673852ce474874e5cf8b074c33`).
- **Where:** `MADAPI/Source/MADDatabaseDataBinding.m` (`-initWithCoder:`, `-canonicalValidationError`), `MADSqlite3/Source/MADDatabaseSqlite3.m` (`-bindStatement:withBindings:`, `-executeSQL:...`), `MADSqlite3/Source/MADDataTableFast.m`.
- **Reproducer:** `MADDatabaseSqlite3BindingTests testHandBuiltBindingOutsideTheContractFailsClosedInDebugAndRelease` (Apple/Linux/Windows copies) creates a binding through the validating initializer, then mutates readonly `value` through KVC to a class outside the declared type. Before the fix, assertion-enabled Debug raised `NSInternalInconsistencyException` while assertion-disabled Release logged once, called `sqlite3_bind_null`, returned YES and stored SQL NULL (`typeof(c) = 'null'`, read as `[NSNull null]`). After the fix both configurations return NO with `MADDatabaseDataBindingErrorMalformedValuePairing` (code 9), perform no `sqlite3_bind`/NULL substitution and insert no row.
- **Evidence / Now:** `canonicalValidationError` checks canonical datatype/value pairings and returns a payload-free error (column, declared type, value class only). The binder refuses nil/malformed bindings before any bind call, preserving all legitimate canonical bindings and genuine SQL NULL (`MADDataTypeNull`/nil/`NSNull`). `initWithCoder:` requires encoded fieldIndex/datatype, decodes with secure classes, rejects inconsistent failed-binding archives and revalidates canonical pairing. `executeSQL:` validates binary placeholder counts and clears reused bulk statements after a failed transaction set; `MADDataTableFast` propagates malformed-binding failures. Tests cover canonical acceptance/rejection matrix, invalid first/middle/last parameters, partially bound statements, reset/retry without stale or fabricated NULL, copies, decoded archives, bulk insert row preservation, and failed refresh preserving result/receipt/output (`MADReportExporterTests testFailedRefreshFromMalformedDecimalPreservesPublishedResultReceiptAndOutput`). Reachability is unchanged: production construction sites use validating constructors and no production archive caller was found; malformed hand-built/copied/decoded objects are the reachable paths.
- **Impact:** Eliminates silent SQL NULL substitution and assertion-only behavior for malformed bindings in Debug and Release while preserving valid values and genuine SQL NULLs.
- **Next decision / missing proof:** Fixed in merged PR #136 at master `9cab006577d50b8005428ee555309cf8aef045ff`; no further owner decision is required and no provider/type-policy redesign is included.
- **Test:** `testHandBuiltBindingOutsideTheContractFailsClosedInDebugAndRelease`, `testCanonicalValidationAcceptsLegitimateValuesAndRejectsMalformedMatrix`, `testMalformedFirstMiddleAndLastParametersRejectPartiallyBoundStatement`, `testResetAndRetryBindsFreshValuesWithoutStaleParameters`, `testCopiedMalformedBindingIsRejectedAndValidCopyBinds`, `testDecodedBindingArchiveValidatesCanonicalContract`, `testExecuteSQLRejectsMalformedBinaryBindingsInFirstMiddleAndLastPositions`, `testExecuteSQLReusedBulkStatementRetriesCleanlyWithoutStaleBindingsOrFabricatedNull`, `testBulkInsertMalformedRowPreservesExistingRowsAndDoesNotBindStaleValues`, `testCanonicalValidationAcceptsLegitimateValuesAndPreservesNull`, `testCanonicalValidationRejectsMalformedPairingsWithoutEchoingValue`, `testArchiveRoundTripPreservesAllCanonicalBindingsIncludingNull`, `testMalformedArchiveIsRejectedAndFailedBindingArchiveRemainsUnbindable`, `testFailedRefreshFromMalformedDecimalPreservesPublishedResultReceiptAndOutput`. Design record: `docs/project/design/MAD_CLEANUP_RELIABILITY.md`.
- **Commit:** `e199b961d90dc8673852ce474874e5cf8b074c33` (branch `fix/3e3b4-bug067`, merged PR #136 at master `9cab006577d50b8005428ee555309cf8aef045ff`).

### BUG-068 — Shared render exports reformatted a live Viewer document and changed its displayed pagination
- **Component:** MAD render/export lifecycle (`MADReportFormatter`, `MADReportPageBuilder`, JSON-report/HTML/HTML-flow/PDF exporters) with the UIKit Viewer.
- **Status:** Fixed 2026-12-21; merged PR #135 at master `e53dd9c02f5ceb18e40647f96139497f674278d2` (fix commit(s) `75ffc2d6c33dd58ad3e3fa9042eed93d6ff1f383`).
- **Where:** `MAD/Source/MADReportPageBuilder.m` (`+prepareDocumentForRender:error:`, `+builderForDocument:error:`), `MAD/Source/MADReportFormatter.m` (`-format:contentChanged:`, `-captureLiveRenderState`, `-restoreLiveRenderState:`), exporters `MADReportExporterJSONReport.m`, `MADReportExporterHTML.m`, `MADReportExporterHTMLFlow.m`, `MADReportExporterPDF.m`, `MADReportExporterPDFCairo.m`.
- **Reproducer:** On the live 331,603-row `sched_stress` Release simulator Viewer, page 6,659 initially rendered 44 rows, group/report aggregates and a page-footer SUM of `20314.8000`; after calling the shared JSON-report or HTML exporter on the same document while the page was pending, the formatter retained the exporter's preview margins `{1,1,1,1}` and a 6,660-page layout: the subsequent Viewer draw of page 6,659 showed 47 rows, page-footer `21968.0100` and no report footer, while the View slider still reported 6,659 pages. The export itself did not contain pending placeholders; the defect was the destructive change to the live document's formatter layout after the export returned.
- **Evidence:** `MADReportExporterTests testSharedExportsPreserveLiveDocumentFormatterLayout` formats a document through the live path (zero margins), exports JSON-report, HTML, HTML-flow and PDF, and asserts after each export (and after a failed HTML export) that the same formatter keeps the original page count, margins, layout size, override namespace and first-page row membership/rendered text. The live simulator scenario asserts the formatter state before/after JSON and HTML exports remains `{612,792}` margins `{0,0,0,0}`, 6,659 pages, then renders the restored final page with the exact oracle multiset.
- **Impact:** A shared in-process exporter invoked on an open document could silently repaginate the Viewer, alter page membership and page-scope aggregate values, and drop the report footer from the displayed last page. The fix snapshots an existing formatted layout before preview preparation and returns a retained `MADReportRenderGuard`; releasing/restoring it discards the preview scratch, restores the live page options/namespace and reloads the shared layout cache (or rebuilds it if unavailable). Exports on fresh/headless documents keep their existing preview behavior.
- **Next decision / missing proof:** Fixed in merged PR #135 at master `e53dd9c02f5ceb18e40647f96139497f674278d2`; no further owner decision is required. The scheduler's measured serial-worker head-of-line and obsolete-work trade-off remains recorded in `DEBT-015`.
- **Test:** `MADReportExporterTests testSharedExportsPreserveLiveDocumentFormatterLayout` (Apple simulator test target) and the live Release simulator acceptance scenario on the 331,603-row `sched_stress` ledger.
- **Commit:** `75ffc2d6c33dd58ad3e3fa9042eed93d6ff1f383` (branch `perf/3e3b4-visible-page-scheduler`, merged PR #135 at master `e53dd9c02f5ceb18e40647f96139497f674278d2`).

### BUG-069 — Concurrent MADQL executors sharing a bound statement race on runtime column metadata and can corrupt the heap
- **Component:** MAD MADQL executor (`MADQLExecutor`, `MADQLBoundStatement`, `MADQLBoundOutput`) and authoring stable-ID adoption
- **Status:** Fixed 2026-12-21; merged PR #137 at master `74f93529d7a5e84f5fb6cecba8f683a0c671733e` (implementation commit `d5fca42b51ffbc5e2ca4b9622563316029b96943`; branch `fix/3e3b5-madql-execution-isolation`, final PR head `5a6dcf872161c879d5b834aab951a611fc1f378f`).
- **Where:** `MAD/Source/MADQL/MADQLBinding.h` (bound nodes, outputs, inputs, order keys and statement now expose read-only properties and document ownership/concurrency), `MAD/Source/MADQL/MADQLExecutor.h` (executor ownership/concurrency contract for independent executors and the stateful single-executor boundary), `MAD/Source/MADQL/MADQLBindingPrivate.h` (internal construction/remapping contract), `MAD/Source/MADQL/MADQLBinding.m` (immutable remap finalizer and order-key construction helper), `MAD/Source/MADQL/MADQLExecutor.m` (execution-local `_resolvedColumnsByNodeID` only; no bound output or `columnsByNodeID` writes), `MAD/Source/MADQL/MADQLDocumentAuthoring.m` (stable-ID adoption creates a remapped bound statement through the private finalizer instead of mutating bound objects), `MAD/Source/MADQL/MADQLDocumentPersistence.m` (writer maps separately parsed query nodes to authoritative bound node IDs), `MAD/Source/MADQL/MADQLDocumentRefresh.m` (runtime column validation preserves bind-known kind/scale precedence).
- **Reproducer:** The initial test-only workspace-isolation concurrent test (`052bcc417` on PR #135, cherry-picked as `221e989f2` on PR #136) ran 8 worker threads for 8 rounds using one shared `MADQLBoundStatement` passed to every `MADQLExecutor`. On Linux GNUstep `MADQLTests` intermittently aborted with glibc `malloc_consolidate(): unaligned fastbin chunk detected` (CI job `156340329455`; local 60-run loop failed on run 7; gdb reproduced on try 7 while worker threads were in `MADQLExecutor executeWithError:`/`openLocalDatabaseWithError:` and SQLite interrupt-monitor startup). Follow-up test-only commits `b1a0bb150`/`e98aaa857` and the reviewed harness `4a12807e3`/`9fa5b8ead` give each worker an independently parsed and bound statement, deterministic dispatch-group completion after `@autoreleasepool` teardown, distinguishable fixtures and exact ordered value/column-kind checks. The deterministic probe `bug069_runtime_probe.m` reuses one bound statement across synthetic heterogeneous fixtures without a crash: on unchanged base `e53dd9c02f5ceb18e40647f96139497f674278d2` fresh-binding controls return fixture A `12.34` at `Number(2)`, B `12.3456` at `Number(4)`, C `7` as Integer, D containing `NULL` at `Number(4)` and E empty at `Number(2)`, with correct compound rows, while the shared sequence A→B returns stale `12.35` at `Number(2)` instead of `12.3456` at `Number(4)`, A→C returns stale `7.00` at `Number(2)` instead of `7` as Integer, C→B fails with `E_UNREPRESENTABLE` (code 12) instead of returning `12.3456` at `Number(4)`, shared compound and mixed compound rows stay at stale `Number(2)`, an incompatible-set fixture returns contaminated `E_UNREPRESENTABLE` instead of `E_TYPE`/`incompatible_types` (code 6), and the bound statement fingerprint reports `shared|unchanged=NO` with runtime kind/scale written into root, nested, compound and derived outputs. On the candidate branch the same probe returns exact per-fixture ordered values and column signatures for every sequence, `C→B` succeeds as `12.3456` `Number(4)`, compound incompatible fixtures preserve `E_TYPE`/`incompatible_types`, and `shared|unchanged=YES`.
- **Evidence / Now:** Execution-local runtime metadata now lives only in each `MADQLExecutor` (`_resolvedColumnsByNodeID`); `registerResolvedColumns:forNode:` and set-operation/compound typing no longer write bound outputs or `columnsByNodeID`. Bound statements expose read-only properties and immutable ownership documentation; construction/remapping remains internal. Authoring stable-ID adoption clones the bound graph via `MADQLBoundStatement -madql_boundStatementByRemappingNodeIDs:error:` and remaps node IDs, output identifiers, lineage, dependencies, set operands, input upstream IDs, order-key owners, `columnsByNodeID` keys and `upstreamOutputsByKey` to cloned outputs; malformed or colliding maps fail without modifying the receiver or parsed AST/document identity. `writeProgram:` and `MADQLAuthoringNodesForProgram` map separately parsed structure nodes to authoritative bound node IDs via bound-node `query` pointers/spans. New cross-platform tests cover sequential heterogeneous reuse (`NUMERIC(12,2)`, `NUMERIC(18,4)`, integer-first and reverse, alternating, NULL/empty, failure→success, cancellation→success, same/different executors, explicit expected values and fresh-binding controls), deep bound-graph immutability after success/failure/cancel/repeat including nested/compound/derived nodes and referenced metadata, non-identity remap/collision checks, compound/set-operation and composition refusal semantics, concurrent shared-statement workers (8 workers × 8 rounds, distinguishable fixtures/kinds/scales, barrier synchronization, independent error/cancellation, workspace cleanup, completion after autorelease-pool teardown, bound immutability) and repeated document authoring/round-trip stable-ID preservation. Candidate verification on branch `fix/3e3b5-madql-execution-isolation`: Linux Debug `MADQLTests` 40 tests / 11,093 checks / 1 pre-existing GNUstep NEED / 0 failures and `MADQLDocumentPersistenceTests` 13 tests / 980 checks / 0 failures; Apple simulator full `MAD` scheme 1,033 tests / 0 failures (`MADQLTests` 51, persistence 13); native macOS framework and CLI builds succeeded; Linux and Apple CLI/authoring process suites passed (select 188, document 319, authoring 593, Stage3D 177, Stage3D publication 104, formula-apply 172; zero failures each); 20 consecutive Linux `MADQLTests` runs and 5 repeated Apple shared-statement concurrency runs passed; ASan+UBSan passed with leak detection disabled (LSan reports process-lifetime fixture/GNUstep allocations); TSan completed all tests with 21 distinct warnings in pre-existing interrupt-monitor/cancellation-hook and GNUstep/libdispatch test-worker harness paths, none in corrected bound/executor metadata paths; Windows native source build and all 135 executables (smoke + 134 ported suites; 1,625 tests, 13 needs, 119 skips, 0 failures) passed; paired Linux Release benchmarks at base vs candidate showed no material regression (large ledger/result digests identical, medians -1.96%/+1.88% within overlapping ranges). The pre-existing TSan findings observed alongside that run are recorded separately as BUG-070, BUG-071 and BUG-072; none is part of this correction. Merged to master in PR #137 at `74f93529d7a5e84f5fb6cecba8f683a0c671733e` with the implementation and tests unchanged; the verification above is the merge evidence.
- **Impact:** Sharing a caller-supplied bound statement across concurrent executors previously raced nonatomic `columnsByNodeID` replacement (concurrent copy/release of the previous dictionary) and output kind/scale writes, which could corrupt the heap, abort the process, or cross-publish runtime type/scale metadata; sequential reuse could silently return stale-rounded values/scales or an `E_UNREPRESENTABLE` error. The correction makes one bound statement reusable sequentially and concurrently without global execution serialization, forced re-binding or stale synchronized metadata, while preserving bind-known type/scale precedence, runtime source-metadata resolution, compound typing and refusal behavior. Bound statements still intentionally retain read-only references to parser AST/query annotations populated during bind; execution does not mutate them and diagnostics/check collections are treated as read-only. Existing independent-statement workspace-isolation tests remain unchanged.
- **Next decision / missing proof:** Fixed in merged PR #137 at master `74f93529d7a5e84f5fb6cecba8f683a0c671733e`; no further owner decision is required. The pre-existing sanitizer findings BUG-070, BUG-071 and BUG-072 remain separately recorded.
- **Test:** `MADQLTests testBug069SequentialHeterogeneousReuseAndImmutability`, `testBug069CompoundAndComposedRuntimeResolution`, `testBug069ConcurrentSharedStatementIsolation` (Apple/Linux/Windows copies; these three methods fail deterministically on unchanged base and pass on the candidate), `MADQLDocumentPersistenceTests madqpTestRepeatedAuthoringPreservesImmutableBoundStatement` (Apple/Linux/Windows copies; repeated-authoring regression guard), plus existing workspace-isolation concurrent/stress tests.
- **Commit:** `d5fca42b51ffbc5e2ca4b9622563316029b96943` (branch `fix/3e3b5-madql-execution-isolation`, merged PR #137 at master `74f93529d7a5e84f5fb6cecba8f683a0c671733e`).

### BUG-070 — MADQL cooperative cancellation flag is a cross-thread data race on an unsynchronized volatile int32_t
- **Component:** MAD MADQL execution options (`MADQLExecutionOptions`) and CLI query cancellation
- **Status:** Fixed 2026-12-21; merged PR #138 at master `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (implementation commit `f051d7aaa963ff215e77195a299043c5f0666a76`; branch `fix/3e3b6-cancellation-synchronization`, final PR head `e895573dff7b739cb2fa7a66329c30990a490f2a`).
- **Where:** `MAD/Source/MADQL/MADQLSource.m:277` (`_Atomic int32_t _cancelled`), `:291-292` (`-cancel` `atomic_store_explicit(..., memory_order_release)`, `-cancelled` `atomic_load_explicit(..., memory_order_acquire)`), `MAD/Source/MADQL/MADQLSource.h:167-177` (thread-safe concurrent cancellation contract and cancellation-over-timeout precedence); read through `MAD/Source/MADQL/MADQLExecutor.m:3928-3935` (`-operationWasCancelled`, `-cancellationError`) on SQLite interrupt-monitor threads (`MADQLExecutor.m:4331`, `:4527`; `MADDatabaseSqlite3.m:836-838`, `1060-1063`), and written from the production CLI SIGINT dispatch-source event handler at `CLI/Source/Commands/MADCLIQueryCommands.m:1110` as well as test cancellation blocks/threads.
- **Evidence:** Baseline TSan (`sanitizers/tsan-baseline-symbolized.log`) reports 2 Group B races: write of size 4 in `-[MADQLExecutionOptions cancel]` (`MADQLSource.m:281`) racing with read of size 4 in `-[MADQLExecutionOptions cancelled]` (`:282`) from `-[MADQLExecutor operationWasCancelled]` (`MADQLExecutor.m:3925`) on local/database monitor threads (reports 1 and 5; the second is against the background probe canceller). Candidate TSan (`sanitizers/tsan-candidate-symbolized.log`, commit `f051d7aaa`) completes 43 tests / 11,197 checks / 1 pre-existing GNUstep NEED / 0 failures with **0 Group B** warnings; the total falls from 24 baseline warnings to 15 candidate warnings, and all remaining warnings are pre-existing Groups A (9), E (4) and F (2). New cross-platform tests `MADQLTests testBug070CancellationOptionsSynchronization` and `testBug070ConcurrentCancellationIsolation` cover initially uncancelled state, idempotent and repeated cancellation, a start-barrier wave of independent readers and concurrent requesters, cancel-before-observation and cancel-before-execution (no source connection, no workspace leak), independent options instances, cancellation of one execution while a second execution sharing the same immutable bound statement completes with exact results, cancellation near normal completion, cancellation-over-expired-timeout precedence (`E_CANCELLED`) and workspace cleanup. Linux Debug `MADQLTests` 43 tests / 11,197 checks / 0 failures and `MADQLDocumentPersistenceTests` 13 tests / 980 checks / 0 failures; Apple simulator `MADQLTests` 54 tests / 0 failures and full `MAD` scheme 1,036 tests / 0 failures; ASan+UBSan clean with leak detection disabled (LSan retains only the known process-lifetime fixture/GNUstep allocations); Windows native source build (`build.ps1 -SkipToolchain -NoTest`) passed all 135 executables (smoke + 134 ported suites) with 0 failures and the related suites passed: `MADQLTests` 43 tests / 11,205 checks / 0 failures, `MADQLDocumentPersistenceTests` 13 tests / 980 checks / 0 failures and smoke 0 failures. Raw logs are retained in the local evidence package (`logs/`, `sanitizers/`, `bench/`).
- **Impact:** Cooperative cancellation from another thread—including production CLI Ctrl-C handling—previously invoked C/Objective-C data-race undefined behavior on a plain `volatile int32_t`. The correction makes cancellation a valid C11 `stdatomic` release/acquire latch: initially uncancelled, idempotent, monotonic, safe for concurrent calls from any thread, independent per options instance, and preserving cancellation-over-timeout precedence and existing diagnostics. Only the latch value crosses threads; no executor result, workspace or bound-statement state is published through it, and no lock, worker thread or per-row allocation is added.
- **Next decision / missing proof:** Fixed in merged PR #138 at master `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`; no further owner decision is required. No signal-handler change or architectural redesign is included. The pre-existing runtime finding BUG-071 remains open.
- **Test:** `MADQLTests testBug070CancellationOptionsSynchronization`, `testBug070ConcurrentCancellationIsolation` (Apple/Linux/Windows copies), plus existing cancellation/timeout and probe tests.
- **Commit:** `f051d7aaa963ff215e77195a299043c5f0666a76` (branch `fix/3e3b6-cancellation-synchronization`, merged PR #138 at master `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`).

### BUG-072 — MADQL timeout test seam and cancellation-probe completion flag are unsynchronized across threads
- **Component:** MAD MADQL executor test hooks / MADQL cancellation test harness (test-only)
- **Status:** Fixed 2026-12-21; merged PR #138 at master `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38` (implementation commit `f051d7aaa963ff215e77195a299043c5f0666a76`; branch `fix/3e3b6-cancellation-synchronization`, final PR head `e895573dff7b739cb2fa7a66329c30990a490f2a`) — test-only, no production callers.
- **Where:** `MAD/Source/MADQL/MADQLExecutor.m:3476` (`_Atomic NSTimeInterval _deadline`), `:3535-3539` (`-testingArmTimeoutWithDuration:`, declared only in test categories `MAD/MADTests/MADQLTests.m:63`, `Linux/Tests/MADQLTests.m:59`, `Windows/Engine/Tests/MADQLTests.m:61`), `:3577` (`resetRunState` cleared deadline), `:3928-3935` (relaxed atomic loads in `operationWasCancelled`/`cancellationError`); `Linux/Tests/MADQLTests.m:328-411` (`MADQLTestProbeCanceller`, `NSCondition`-protected `observedOperation`/`cancelRequestedAt`/`completed`, synchronized accessors and `waitUntilCompletedWithTimeout:`), `:5744-5756` (deterministic wait replacing polling in `testExecutorSourceQueryCancellationDuringSQLiteStep`); Apple/Windows test copies have equivalent declarations and call sites.
- **Evidence:** Baseline TSan (`sanitizers/tsan-baseline-symbolized.log`) reports 3 Group C races (reports 2, 7, 10: write of size 8 in `-[MADQLExecutor testingArmTimeoutWithDuration:]` at `MADQLExecutor.m:3534` racing with read in `operationWasCancelled` at `:3926` on local/database monitor threads) and 1 Group D race (report 6: nonatomic `MADQLTestProbeCanceller.completed` write on the background canceller vs main-thread poll). Candidate TSan (`sanitizers/tsan-candidate-symbolized.log`, commit `f051d7aaa`) reports **0 Group C and 0 Group D** warnings across 43 tests / 11,197 checks, including the synchronized probe test and new `testBug072ProbeCancellerSynchronizedCompletion` bounded-wait negative control. Production `executeWithError:` still stores the deadline once before monitor threads start; the readiness seam remains test-only and preserves existing timeout units, precision and deterministic timeout coverage (`testExecutorBlockingLocalQueryCancellationAndTimeout`, `testExecutorSourceQueryCancellationDuringSQLiteStep`, `testExecutorLocalTimeoutDetectsIneffectiveInterrupt`, `testExecutorTimeoutDeadlineIncludesPreparation`). Linux Debug `MADQLTests` 43 tests / 11,197 checks / 0 failures; Apple simulator `MADQLTests` 54 tests / 0 failures and full `MAD` scheme 1,036 tests / 0 failures; ASan+UBSan clean with leak detection disabled; Windows native source build (`build.ps1 -SkipToolchain -NoTest`) passed all 135 executables (smoke + 134 ported suites) with 0 failures and the related suites passed: `MADQLTests` 43 tests / 11,205 checks / 0 failures, `MADQLDocumentPersistenceTests` 13 tests / 980 checks / 0 failures and smoke 0 failures. Raw logs are retained in the local evidence package (`logs/`, `sanitizers/`).
- **Impact:** Test-only data races produced sanitizer noise and could make timeout/cancellation tests flaky under timing or toolchain changes. The deadline is now an atomic scalar with relaxed ordering (independent value, no other state published) and the probe canceller publishes all state under one condition before broadcasting completion, so observers obtain a synchronized view with deterministic bounded waiting instead of polling; no production execution semantics or timeout/cancellation assertions changed.
- **Next decision / missing proof:** Fixed in merged PR #138 at master `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`; no further owner decision is required. No production timeout behavior change or new test-only production caller is included.
- **Test:** Existing `testExecutorBlockingLocalQueryCancellationAndTimeout`, `testExecutorSourceQueryCancellationDuringSQLiteStep`, `testExecutorLocalTimeoutDetectsIneffectiveInterrupt` and `testExecutorTimeoutDeadlineIncludesPreparation` (behavior retained with synchronized probe wait), new `testBug072ProbeCancellerSynchronizedCompletion`, and `testBug070ConcurrentCancellationIsolation` (cancellation-over-timeout precedence and workspace cleanup), on Apple/Linux/Windows.
- **Commit:** `f051d7aaa963ff215e77195a299043c5f0666a76` (branch `fix/3e3b6-cancellation-synchronization`, merged PR #138 at master `bfa9cbfd39f14e9927e2c0483cac64d9e1b63a38`).

### BUG-074 — Recorded row count is not enforced; a failed SQLite recount silently falls back to the recorded count
- **Component:** MADSqlite3 result loader and publication row-count integrity
- **Status:** Fixed 2026-12-26 on review branch `fix/r10a-sqlite-result-read-integrity` at implementation commits `e1e231e37597f53ac5591054db62f62dea875bda`, `83e382a2921fbb4f8d30da7d5eab34a175bb8a42` and independent-review correction `28428bc7b602253f9540553e670714d654712ed0` (test-only follow-up `16ca5985619c1aafe3dae5cd9e00d5269e5d4d21`); reviewed implementation corrected, merge approval and merge remain pending.
- **Where:** `MADSqlite3/Source/MADDataTableFast.m` (`loadWithPlist:error:` and `recountRowsWithError:observedCount:`; originally `recountRows` at `:636-657` returned the plist `rowCounter` on prepare failure and overwrote it on success), `MADSqlite3/Source/MADDatabaseSqlite3.h/.m` (`+verifyRowDatabaseFileIntegrity:url:error:`, `MADDatabaseSqlite3ErrorRowDatabaseInvalid`, `MADDatabaseSqlite3ErrorRowCountMismatch`), `MAD/Source/MADDocumentExecution.m:779-976` (loads the result and now receives load failures), `MAD/Source/MADPublicationReceipt.m` (receipt/map `rowCounter` validation), `MADFoundation/Source/MADDataTable.m` (`loadWithPlist:error:` recorded row-count validation, error code `-7`), `MADFoundation/Source/MADDataType.h/.m` (`MADNumberGetStrictUnsignedInteger`).
- **Evidence:** C4-02b receipt and map rowCount both changed 12→11 while the file holds 12 rows: exit 0, loader recount yields 12, summary/inspect report 12, no error; C4-02c both 12→13: exit 0, no error. C2-06 DELETE row 1005: `mad result --json` exits 0 with `rowCount:11` (11 rows, total 5034.41 vs reference 12 rows/5284.41); CSV/exports/serve return 11 rows; inspect/summary report 11. C2-07 INSERT row 1013: exit 0, `rowCount:13`, total 5294.41. C3-07 valid 6-row database replacing `.maddb`: exit 0, `rowCount:6`, all surfaces return 6 rows. Outcome classes (R1.0 assessment): C2-06/C2-07/C3-07 (and D-03/D-04) are **silent incorrect success**; C4-02b/C4-02c/D-09 are **inconsistent metadata** — receipt and map agree with each other but disagree with the SQLite rows, the recount silently overwrites the recorded count and the returned rows match the reference; C4-02a (receipt-only mismatch 12→11) is a **correctly refused control** with exit 4 `E_GENERATION` "row count does not match its column map" and no fallback. R1.0A candidate verification (2026-12-26, implementation commit `e1e231e`): on synthetic fixtures A–M, deleted (11 vs 12), inserted (13 vs 12) and valid incomplete (6 vs 12) row databases and both receipt/map count disagreements (11/13 vs 12) are refused at load with `MADDatabaseSqlite3ErrorRowCountMismatch`; a missing expected table and malformed count query fail closed with `MADDatabaseSqlite3ErrorExecuteFailed`; the recorded count is retained and connections are closed. CLI `result`, `result --summary`, cached CSV/exact JSON/rendered exports and `serve` refuse with `E_GENERATION` (exit 4), `inspect` exits 0 with `available:false` and actionable detail, destinations remain untouched, and the receipt-vs-map mismatch control remains refused (`E_GENERATION`, exit 4). Healthy 12-row and zero-row publications and the supported historical legacy zero-row cache remain readable. Independent-review correction baseline at reviewed HEAD `5bb0997c` (2026-12-26, synthetic metadata mutations): modern map `rowCounter` `12.5`/`12.0` and zero-row `0.5`/`0.0`/NaN were accepted with exit 0 and `inspect` available; legacy stripped-map `12.5` was accepted; legacy string/array/dictionary values escaped as an Objective-C `unrecognized selector` exception surfaced as `E_INPUT`. At correction `28428bc7b` the shared strict validator refuses fractional/floating, negative/overflow, boolean, missing, string, array, dictionary and non-finite representations before lossy conversion for the modern receipt map, the base/fast plist loader and the legacy stable map; malformed metadata returns a structured `E_GENERATION` result load failure or no-result refusal with no exception text, while valid integer zero/positive values and the supported historical zero-row cache remain usable. CLI `run-result-integrity-r10a-tests.py` O cases cover 26 modern/zero-row mutations, legacy map mutations, valid controls and the historical zero-row control.
- **Impact:** Deleted or inserted rows, a valid-but-incomplete result database and internally consistent but wrong recorded metadata were accepted without a refusal; rows are wrong in the first two classes and metadata is silently wrong in the third; the receipt's recorded row count was advisory rather than enforced, and a failed recount hid the failure behind a plausible number. The correction makes the recorded count enforced rather than advisory and leaves the row database unchanged on refusal.
- **Now:** `loadWithPlist:error:` records the plist row count, keeps it until verification succeeds, verifies the read-only row file's physical consistency (regular file, SQLite page size/page count and file size agreement), runs `SELECT COUNT(*) FROM <expected table>;`, and refuses on any prepare/step/finalize error or disagreement (`MADDatabaseSqlite3ErrorRowDatabaseInvalid`, `MADDatabaseSqlite3ErrorRowCountMismatch`, or `MADDatabaseSqlite3ErrorExecuteFailed`). On refusal it closes connections and never silently overwrites the receipt, map or row file. The legacy empty/zero-row allowance applies only to a recorded zero count with a resolved stored map URL and no opened selects database; healthy zero-row publications take the normal verified-count path. The CLI and `serve` propagate load failures instead of reporting a counted result; streaming and file exports preserve existing destinations and leave no staging files. The correction validates the original metadata representation through the shared `MADNumberGetStrictUnsignedInteger` helper (non-boolean integer-typed NSNumber, non-negative, in range) in `MADPublicationReceipt` and `MADDataTable -loadWithPlist:error:`; malformed values fail cleanly with no truncation, coercion, exception or legacy fallback, while valid recorded zero/positive counts and the supported historical empty-row publication still load.
- **Test:** `MADDataTableFastSelectTests` (`testReadOnlyCacheLoadRefusesRowCountDisagreement`, `testReadOnlyCacheLoadRefusesMissingTableAndMalformedCount`, `testReadOnlyCacheLoadPreservesSqlNullEmptyZeroAndZeroRows`, `testLoadWithPlistRejectsMalformedRecordedRowCounts`), `MADDataTableRegressionTests` (`testFastTableReloadRefusesMismatchedRowCounter`), CLI `run-result-integrity-r10a-tests.py` (cases A–M plus O metadata mutations including deleted/inserted/incomplete/disagreeing counts, missing table, malformed count, zero-row, legacy malformed/zero-row and receipt-vs-map controls), with Apple/Linux/Windows test copies and the Linux/Windows CLI surfaces.
- **Next decision / missing proof:** Fixed on the review branch; independent review and merge remain. Same-count row-content modification (BUG-073), schema/column validation and verification-state metadata (BUG-076, BUG-077, BUG-078), legacy labelling (BUG-079) and content binding remain separate open scope.
- **Commit:** `e1e231e37597f53ac5591054db62f62dea875bda` (implementation), `83e382a2921fbb4f8d30da7d5eab34a175bb8a42` (per-cell read performance refinement), `16ca5985619c1aafe3dae5cd9e00d5269e5d4d21` (CLI test portability/expectations), `28428bc7b602253f9540553e670714d654712ed0` (independent-review corrections: strict row-count representations, source conversion errors and enumerator error retention) on branch `fix/r10a-sqlite-result-read-integrity`; merged in PR #140 at `906a225befdaebda500d3027c7e4480c64779e37` (base `e850da2ce139c59ddb4949790a5791d705ce2baa`, reviewed head `e5e44be7ca9058ea53a27f323826d6d0c3ffd9ac`).

### BUG-075 — SQLite row acquisition failures appear as legitimate NULL values (truncated/corrupt row database returns all-NULL rows with exit 0)
- **Component:** MADSqlite3 result iteration and field conversion / report export row readers
- **Status:** Fixed 2026-12-26 on review branch `fix/r10a-sqlite-result-read-integrity` at implementation commits `e1e231e37597f53ac5591054db62f62dea875bda`, `83e382a2921fbb4f8d30da7d5eab34a175bb8a42`, independent-review correction `28428bc7b602253f9540553e670714d654712ed0` and extraction hot-path refinement `0696214ccfefc3c041a776246b106d280950abf3` (test-only follow-up `16ca5985619c1aafe3dae5cd9e00d5269e5d4d21`); reviewed implementation corrected, merge approval and merge remain pending.
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.h/.m` (`+databaseResultValue:columnNumber:dataType:error:`, strict UTF-8 validation, `+verifyRowDatabaseFileIntegrity:url:error:`, source row acquisition loop and `MADSQLiteResultData`/`MADSQLiteResultText` extraction), `MADSqlite3/Source/MADDataTableFast.m` (`objectAtRow:limit:`, `dataForRow:error:`, `dataForRow:column:error:`, `newCurrentObject:error:`, `newCurrentObject:fieldKey:error:`, `newCurrentObjectForGroupLookup:error:`, `runSelectQuery:error:`, `objectEnumerator`, `objectEnumeratorFromRow:limit:error:`), `MADSqlite3/Source/MADDataTableObjectEnumerator.h/.m`, `MADSqlite3/Source/MADDataTableSingleColumnEnumerator.h/.m`, `MAD/Source/MADReportFormatter.m` (enumerator error propagation and layout bulk rollback), `MADSqlite3/Source/MADArrayCaching.h/.m` (`abortBulkInserts`), `MAD/Source/MADPrintPageRendererDataSource.h` (`MADReportRenderErrorRowReadFailed`), `MAD/Source/MADReportExportSource.h` and `MADFoundation/Source/MADDataTable.h` legacy error-less API documentation, `CLI/Source/MADCLIServe.m` and `CLI/Source/Commands/MADCLIReportCommands.m`. Python SQLite `PRAGMA integrity_check`/`quick_check` on the R1.0 copy reported the file malformed (`Tree 2 page 2 cell 10: Rowid 0 out of order`, page fragmentation) while the base build returned rows.
- **Evidence:** `.maddb` truncated to 60%: `mad result --json` exits 0 returning 12 rows with every column `null` (macOS C3-03/D-05; Linux L-04; Windows W-04); `result --format csv`, cached CSV, exact JSON and `serve` node-result/export all exit 0 with NULL rows; `result --summary` reports `rowCount:12`; `inspect` available true, 12 rows. Compare C3-04 (corrupted bytes 100..4095) and C3-05 (table dropped), where data surfaces refuse `E_OUTPUT` but HTML still succeeds (`BUG-076`), and C3-06 (dropped column), refused by all row-consuming surfaces. R1.0A candidate verification (2026-12-26, implementation commit `e1e231e`): the truncated row database is refused before rows with `MADDatabaseSqlite3ErrorRowDatabaseInvalid`/`E_GENERATION` (the diagnostic reports file size versus SQLite pages; no 12-NULL-row result); invalid UTF-8 in a late row (cases K/L) delivers earlier good rows and then stops with `MADDatabaseSqlite3ErrorValueUnrepresentable` / `E_OUTPUT` without substituting NULL or committing a partial report; SQL NULL, empty text, numeric zero and missing/out-of-range distinctions are preserved; corrupt root page, missing result table, failed count query, read-time truncation and rendered-export enumeration failures are reported; healthy 12-row and zero-row results match independent references. Independent-review correction baseline at reviewed HEAD `5bb0997c` (2026-12-26): a synthetic SQLite source with valid rows followed by invalid UTF-8 in a non-NULL TEXT cell refreshed with exit 0 and published a new generation whose row 1006 was `NULL` (previous healthy generation/document bytes stayed untouched but the new corrupt generation was accepted); direct array/dictionary/void-writer acquisitions reported success and inserted/carried the bad row with a substituted NULL or missing field; `objectEnumerator` discarded preparation failures as nil; fast enumeration restarted a failed enumerator and cleared its error; finalization errors were ignored; `loadWithPlist` accepted fractional/zero-coerced recorded counts. At correction `28428bc7b`: the acquisition loop uses `+databaseResultValue:...error:` on both row paths, aborts before inserting a failed row and reports `ValueUnrepresentable`; refresh fails with a structured source error and retains the previous healthy publication (receipt, row DB and document bytes unchanged; healthy rows still readable); SQL NULL, empty text, empty blob, embedded NUL, zero and valid Unicode are preserved on both paths. `MADSQLiteResultData`/`MADSQLiteResultText` consult `sqlite3_errcode` immediately after a suspect NULL or zero-length extraction return and distinguish legitimate zero-length values from OOM; non-empty non-NULL returns cannot be OOM results and avoid redundant errcode calls (a deterministic SQLite column-conversion OOM fault is not available under this build's `SQLITE_DEFAULT_MEMSTATUS=0`; the OOM branch is source-reviewed and the non-OOM empty/NULL/invalid-UTF-8 paths are tested; see private probe logs). Both enumerators retain the first reported error across later reads, fast enumeration and close, do not restart after failure, mark normal exhaustion, treat normal early termination as non-error, and capture finalization errors only when the step/conversion path reported no earlier error; both prepare/SQL-error paths are retained; `objectEnumerator`/`objectEnumeratorFromRow:error:NULL` return an error-carrying empty enumerator instead of nil. Legacy error-less APIs (`objectAtRow:limit:`, `allObjects`, `MADReportExportSource rowEnumerator`) are documented as error-less/error-carrying-with-property; production consumers audited use error-aware readers or check the enumerator error.
- **Impact:** Corrupted authoritative data was presented as successful result rows with real values replaced by SQL NULL — indistinguishable from legitimate NULL values, a direct data-integrity silent failure. The correction keeps a genuine SQL NULL as `NSNull` while every failed storage read or conversion refuses explicitly and prevents partial success from being presented as a complete result.
- **Now:** SQLite open, integrity, prepare, step, finalize and column-conversion failures are propagated as `NSError`s instead of returning NULL or an error-less empty result; stored text is strictly UTF-8 validated on every platform; truncated or partially written row databases are refused by an O(1) physical size/page-count check at load and at enumerator open (no unconditional `quick_check` or per-row full scan). Both result enumerators expose `error`; earlier good rows remain observable as a prefix but the bad row is never emitted, limited/late slices that include a bad row fail, and slices ending before it succeed. `MADReportFormatter` detects an enumerator error after good rows, reports `MADReportRenderErrorRowReadFailed` with the underlying error, aborts and rolls back derived layout bulk inserts, and does not commit a partial page set; rendered exports and `serve` refuse and preserve destinations/staging. Cancellation/interruption SQLite error results remain errors rather than completion.
- **Test:** `MADDataTableFastSelectTests` (`testReadOnlyCacheLoadRefusesTruncatedRowDatabase`, `testReadOnlyCacheLoadRefusesRowCountDisagreement`, `testReadOnlyCacheLoadRefusesMissingTableAndMalformedCount`, `testReadOnlyCacheLoadPreservesSqlNullEmptyZeroAndZeroRows`, `testReadOnlyCacheRowReadFailuresCannotBecomeNullRows`, `testLoadWithPlistRejectsMalformedRecordedRowCounts`, `testObjectEnumeratorPreparationFailureIsCarriedNotDiscarded`, `testEnumeratorErrorRetentionNormalExhaustionAndEarlyTermination`), `MADDatabaseSqlite3DatabaseTests` (`testSourceAcquisitionRefusesInvalidUTF8OnArrayAndDictionaryPaths`, `testSourceAcquisitionPreservesNullEmptyEmbeddedNulZeroAndUnicode`), `MADDatabaseSqlite3ResultValueTests` (`testErrorAwareDecoderDistinguishesNullEmptyAndFailedConversion`), `MADReportExporterTests` (`testFormatterEnumerationErrorAfterGoodRowsPreservesDestination`), CLI `run-result-integrity-r10a-tests.py` (cases A–M plus N invalid-source refresh and O metadata mutations including truncated row file, corrupt header/root page, late invalid UTF-8, limited/offset reads, rendered formats, streaming CSV diagnostics, serve node-result/reviewed export and sentinel preservation), with Apple/Linux/Windows test copies and the compiled CLI.
- **Next decision / missing proof:** Reviewed implementation corrections are on the review branch; merge approval and merge remain. Same-count row content changes (BUG-073 and content binding), complete schema/column validation and lazy conversion metadata (BUG-076, BUG-077, BUG-078), legacy labelling (BUG-079) and pinned/content verification remain separate open scope; no complete content-integrity guarantee is claimed. The SQLite column-conversion OOM branch was not deterministically fault-injected without a global allocator/build configuration change; this remains a disclosed test limitation, not a claim of complete OOM testing. The extraction hot-path refinement `0696214cc` checks `sqlite3_errcode` only for suspect NULL/zero-length returns so normal non-empty cell reads keep the prior throughput while preserving the OOM distinction.
- **Commit:** `e1e231e37597f53ac5591054db62f62dea875bda` (implementation), `83e382a2921fbb4f8d30da7d5eab34a175bb8a42` (per-cell read performance refinement), `16ca5985619c1aafe3dae5cd9e00d5269e5d4d21` (CLI test portability/expectations), `28428bc7b602253f9540553e670714d654712ed0` (independent-review corrections: strict row-count validation, acquisition errors, extraction OOM/empty distinction, enumerator error retention and documentation), `0696214ccfefc3c041a776246b106d280950abf3` (hot-path extraction errcode optimization) on branch `fix/r10a-sqlite-result-read-integrity`; merged in PR #140 at `906a225befdaebda500d3027c7e4480c64779e37` (base `e850da2ce139c59ddb4949790a5791d705ce2baa`, reviewed head `e5e44be7ca9058ea53a27f323826d6d0c3ffd9ac`).


### BUG-076 — HTML rendered export reports success with incomplete output when row reads fail or the result table is missing
- **Component:** MAD HTML exporter / page builder row enumeration and error propagation
- **Status:** Fixed 2026-12-26 on review branch `fix/r10b-result-schema-integrity` at implementation commits `8e02683c6779974bbe34f839d77f07cf36bb7422` and `08e946f15d73254049d24455f24951a2f4159a6f`, independent-review correction commit `6194f86556af10a78eb32f576ff84cfcd081ecb3`, and following documentation/evidence commits on the same branch; merge approval and merge remain pending. Fixed scope is the shared headless engine/CLI/serve/exporter contract; native UI error/printing paths were source-audited only, not runtime-exercised, and the UIKit direct-print spooling gap remains UI-095. R1.0 finding: silent incorrect success on the HTML rendered surface (C3-04, C3-05, D-06, D-07; other data surfaces correctly refused `E_OUTPUT`; macOS CLI, shared exporter/renderer source). Partly fixed in R1.0A (commits `e1e231e`, `83e382a`): the shared formatter/enumerator error propagation refuses rendered exports after a row-read failure; R1.0B adds complete schema/column/row-identity validation and exhaustive rendered-surface regression/audit coverage.
- **Where:** `MAD/Source/MADReportExporterHTML.m` (rendered HTML path), `MAD/Source/MADReportPageBuilder.m` / `MADReportFormatter` row enumeration (row-read failures not propagated to the export result), compared with CSV/JSON exporters that return `E_OUTPUT`.
- **Evidence:** With bytes 100..4095 corrupted (C3-04/D-06) or the result table dropped (C3-05/D-07), `mad result`, a cached CSV/JSON/json-report export and `serve` refuse with exit 5 `E_OUTPUT`, but `mad export --cached --format html` exits 0 writing 1,995 bytes / 1 page / 7 line elements (static/host chrome only, no dynamic values) versus a healthy 15,210 bytes / 79 line elements. `inspect`/`summary` still report available rowCount 12 (`BUG-077`). D-08 (missing column) is refused by HTML as well. Other rendered exporters (`html-flow`, `json-report`, `pdf` and the Apple print path) were not individually fault-injected in R1.0.
- **Impact:** A rendered report artifact silently loses all dynamic content while the CLI reports success, violating the export rule that print/PDF/HTML/JSON-report/CSV/flow exports emit complete verified values or fail explicitly without leaving a successful artifact.
- **R1.0A progress:** The shared `MADReportFormatter` now detects enumerator row-read failures (`MADReportRenderErrorRowReadFailed`), aborts and rolls back the derived layout bulk build, and refuses `html`, `html-flow`, `json-report` and `pdf` exports without replacing an existing destination (`MADReportExporterTests testFormatterEnumerationErrorAfterGoodRowsPreservesDestination`; CLI `run-result-integrity-r10a-tests.py` corrupt-bytes, dropped-table and late-invalid-UTF-8 cases). Independent-review correction `28428bc7b` makes both result enumerators retain preparation/step/conversion errors across fast enumeration and close, treat normal exhaustion/early termination accurately, and carry preparation failures instead of discarding them; it does not add renderer-specific completeness validation.
- **Next decision / missing proof:** R1.0B remains open for complete schema/column validation, a shared exporter-completeness check before atomic destination replacement, and exhaustive renderer-specific fault injection on every rendered surface including native print paths not individually exercised in R1.0A; no complete HTML/rendering redesign is included. Permanent tests in `DEBT-017`.
- **R1.0B correction:** Result-table schema/identity/column/declared-type/row-identity validation now refuses missing, extra, reordered or type-contradicting result tables, views, virtual/shadow/`WITHOUT ROWID` tables, generated/hidden columns and explicit physical rowid aliases at shared load; cell storage classes are validated at decode with errors propagated through error-aware enumerators, formatter rollback and all rendered/data exporters. The compiled-CLI R1.0B suite verifies healthy grouped aggregates (4 pages, 32 detail rows, exact group/report totals), hidden detail, zero-row reports, late invalid UTF-8 in detail/amount and incompatible group-key cells across `json-report`, `html`, `html-flow`, `pdf`, `csv`, `json`, exact JSON and `text`, always preserving pre-existing destinations and leaving no staging files; composed root/node failures and physical row-identity variants are covered too. Independent-review correction: `serve node-result` no longer returns success with `verification.structure:"invalid"` (unverified/mismatched modern results fail closed; session/legacy/reviewed states remain successful only when correctly classified). Native path audit (source-audited only, not runtime-exercised in R1.0B): macOS Viewer clears the PDF/refuses print and shows the error when preview/export fails, and prints only a successfully rendered PDF; Windows Viewer clears the preview, sets error status and requires `PageCount > 0` before print using engine HTML; the UIKit share-sheet PDF provider buffers pages, detects formatter/page failures, removes the partial PDF and returns no item. UIKit direct printing still cannot return an error from its void draw callback or prevent UIKit from spooling pages once drawing begins; `reportPrintFailureWithError:renderer:` alerts on the recorded renderer error after completion (documented exact UI gap in `UI_COVERAGE.md` UI-095; no broad print redesign).
- **Test:** CLI `run-result-integrity-r10b-tests.py` (grouped/aggregate rendered cases, late row/group-key failures, destination preservation, composed root/node, schema/scale/cell/type refusal, legacy labels, offline/retry), Apple/Linux/Windows `MADReportExporterTests` and `MADDataTableFastSelectTests` schema/load coverage, plus R1.0A `testFormatterEnumerationErrorAfterGoodRowsPreservesDestination` and `run-result-integrity-r10a-tests.py`.
- **Commit:** `8e02683c6779974bbe34f839d77f07cf36bb7422` (implementation), `08e946f15d73254049d24455f24951a2f4159a6f` (canonical schema type-family compatibility follow-up) and the independent-review correction commits on branch `fix/r10b-result-schema-integrity`; final tested head, CI and merge remain pending.
- **Next decision / missing proof:** Fixed within R1.0B on the branch; the UIKit direct-print spooling gap remains tracked in `UI_COVERAGE.md` UI-095. Same-count content binding (BUG-073), legacy/unverified policy (BUG-079), derived-layout identity (BUG-080) and R1.0C–R1.0E remain open.

### BUG-077 — `inspect` and `result --summary` report a cache available with a row count when row data cannot be read
- **Component:** CLI report metadata reporting (`inspect`, `result --summary`) and the shared result-load path used by `serve`
- **Status:** Fixed 2026-12-26 on review branch `fix/r10b-result-schema-integrity` at implementation commits `8e02683c6779974bbe34f839d77f07cf36bb7422` and `08e946f15d73254049d24455f24951a2f4159a6f`, independent-review correction commit `6194f86556af10a78eb32f576ff84cfcd081ecb3`, and following documentation/evidence commits on the same branch; merge approval and merge remain pending. Fixed scope is the shared headless metadata surfaces; native presentation remains partial/source-audited as recorded in UI-104. R1.0 finding: inconsistent/misleading metadata (C3-04, C3-05, C3-06, D-06, D-07, D-08, Linux L-05, Windows W-05). Partly fixed in R1.0A (commits `e1e231e`, `83e382a`): load-time row-count and physical row-file inconsistencies are refused; R1.0B adds schema/column/row-identity/query-scoped validation, honest lazy row-conversion reporting and the additive verification-state machine contract.
- **Where:** `CLI/Source/Commands/MADCLIReportCommands.m:2062-2212` (`inspect`), `:3186-3535` (`result --summary`); `MAD/Source/MADDocumentExecution.m` (installs result metadata without SQLite schema/read validation); `MAD/Source/MADPublicationReceipt.m` (existence/non-zero file checks only).
- **Evidence:** With bytes 100..4095 corrupted, `ALTER TABLE DROP COLUMN amount`, or `DROP TABLE`, row-consuming surfaces later return `E_OUTPUT`, yet `mad inspect` exits 0 with `available:true, rowCount:12` and `result --summary` exits 0 with `rowCount:12` (macOS C3-04..C3-06, D-06..D-08; Linux L-05 and Windows W-05 result summary exit 0 report `rowCount:12` despite unreadable rows). For a valid-but-incomplete database (C3-07) or deleted rows (C2-06), summary/inspect report the recounted count without indicating disagreement with the receipt (`BUG-074`).
- **Impact:** Scripts and users treating `inspect`/summary as a readiness/availability check can accept an unreadable or damaged result as available and correctly counted; failures surface later as `E_OUTPUT` during row access or not at all for HTML (`BUG-076`).
- **R1.0A progress:** Deleted/inserted/incomplete row databases, receipt/map count disagreements, malformed recorded row-count representations (correction `28428bc7b` validates the original integer representation), a missing result table, malformed count query, corrupt header/root page and truncated row file are now refused at load; `mad result --summary` exits 4 `E_GENERATION` and `inspect` exits 0 with `available:false` and an actionable reason instead of reporting `rowCount:12` (CLI `run-result-integrity-r10a-tests.py` cases D–J/M/O). A failed source refresh caused by invalid UTF-8 in a non-NULL source cell now refuses and preserves the prior healthy publication (case N). Lazy row-conversion failures in a published row (invalid UTF-8 in a row, K/L) and schema damage that leaves `SELECT COUNT(*)` succeeding (for example a dropped column) are still reported as available metadata by `inspect`/`summary` while row-consuming surfaces refuse; metadata inspection is not yet a successful validation of a consumable result.
- **Next decision / missing proof:** R1.0B remains open: validate the result table/columns/schema and row conversion at open/selection, report verification state accurately and never claim availability when rows cannot be validated, and distinguish successful metadata inspection from successful result validation; machine-contract additions per `DESIGN-014` (D7) with negative tests in `DEBT-017`. Related: `BUG-074`, `BUG-078`.
- **R1.0B correction:** `inspect`, `result --summary` and `serve node-result` now share schema/column/declared-type/row-identity and query-scoped document type/scale validation at result load, so missing/unexpected/reordered columns, missing tables, wrong declared types, views, virtual/shadow/`WITHOUT ROWID` tables, generated/hidden columns, explicit rowid-alias columns, metadata disagreement and scale/type mismatches refuse before reporting availability (`inspect` exits 0 with `available:false`, `verification.structure:"invalid"` and actionable detail; `result --summary` exits 4 `E_GENERATION`; `serve` errors). Metadata-oriented outputs carry the additive `verification` object (`structure`: `verified`/`legacy`/`session`/`invalid`/`unavailable`/`none`; `rows`: `read`/`not-read`; `content`: `not-checked`). Independent-review correction: `serve node-result` records actually verified generations (receipt + retained map/schema or committed publication), preserves reviewed manifests/pins across competing publications, labels session-owned previews `session`, keeps legacy stable-map reads `legacy`, reports reviewed publication times, and refuses unverified/mismatched modern results instead of returning a successful response with `structure:"invalid"`; missing-node/invalid-node/corrupt-receipt/competing-refresh/legacy-competing cases are covered deterministically. Lazy row-conversion failures (invalid UTF-8, incompatible cell storage class) are honestly reported as structurally verified metadata with rows not read, while any slice/full read containing the bad cell refuses `E_OUTPUT`; early slices still succeed. No unconditional full row scan was added to metadata operations; only metadata schema inspection plus the existing single count query runs. Native UI presentation of verification state remains partial/source-audited (UI-104).
- **Test:** CLI `run-result-integrity-r10b-tests.py` (healthy/legacy/zero-row/edge metadata states, missing/unexpected/reordered columns, missing table, declared-type/view failures, all-layer wrong type, scale, cell BLOB and lazy invalid UTF-8, composed root/node selection, offline/cache stability), `MADDataTableRegressionTests` logical map validation, `MADDatabaseSqlite3ResultValueTests` storage-class/schema verification, `MADDataTableFastSelectTests` load-time schema mismatch/view refusal, and R1.0A `run-result-integrity-r10a-tests.py`.
- **Commit:** `8e02683c6779974bbe34f839d77f07cf36bb7422` (implementation), `08e946f15d73254049d24455f24951a2f4159a6f` (canonical schema type-family compatibility follow-up) and the independent-review correction commits on branch `fix/r10b-result-schema-integrity`; final tested head, CI and merge remain pending.
- **Next decision / missing proof:** Fixed within R1.0B on the branch; `content` remains `not-checked` because same-count content binding is BUG-073/DESIGN-014 (R1.0C–R1.0E). Legacy surface policy remains BUG-079; native UI presentation gaps remain in `UI_COVERAGE.md` UI-104.

### BUG-078 — Consistent wrong column-kind metadata is accepted; CSV silently loses decimal scale and map precision is unvalidated
- **Component:** MADSqlite3 column-map/receipt metadata consistency and format-specific value representation
- **Status:** Fixed 2026-12-26 on review branch `fix/r10b-result-schema-integrity` at implementation commits `8e02683c6779974bbe34f839d77f07cf36bb7422` and `08e946f15d73254049d24455f24951a2f4159a6f`, independent-review correction commit `6194f86556af10a78eb32f576ff84cfcd081ecb3`, and following documentation/evidence commits on the same branch; merge approval and merge remain pending. Corrected guarantees are bounded by query-scoped schema declarations: declared/resolvable wrong kinds and positive scales are refused (including identical source aliases in independent composition nodes); undeclared/zero scale or identifiers that cannot be resolved to the producing query remain DESIGN-008/DESIGN-014 gaps rather than guessed. R1.0 finding: silent incorrect success (C4-03b) and inconsistent metadata without observed output change (C4-03c).
- **Where:** `MAD/Source/MADPublicationReceipt.m` (`MADReceiptValidateColumn` compares receipt↔map only; receipt carries no scale; no SQLite schema/cell validation), `MADSqlite3/Source/MADDataTableFast.m` (loads map metadata), `MAD/Source/MADReportExporterCSV.m` / `MADReportExporterJSON.m` (representation derived from column kind/scale).
- **Evidence:** C4-03b (**silent incorrect success**): receipt and map both declare the amount column Integer/number while stored cells remain TEXT decimals: exit 0; `result --json` and exact JSON still render `1250.00` while cached CSV emits `1250` (scale lost), with no diagnostic. C4-03c (**inconsistent metadata, no observed output change**): changing only the map `dataPercision` 2→0 passes validation (the receipt records no scale) and B1 surfaces are unchanged because the document schema scale dominates; the map metadata is unvalidated. C4-03a (receipt-only type mismatch) is a **correctly refused control** with `E_GENERATION` "mismatched column type".
- **Impact:** Internally consistent metadata corruption can silently change exported representation (precision/scale) and make formats disagree (JSON vs CSV) without any surface refusing; fixing it needs schema-aware validation and the pending field-type contract (`DESIGN-008`).
- **Next decision / missing proof:** Stage R1.0B validation of SQLite schema/columns/affinity and scale/precision against receipt/map; `DESIGN-008` contract; `DESIGN-014`; acceptance tests in `DEBT-017`.
- **R1.0B correction:** Logical column-map validation checks ordered unique keys, unique non-empty identifiers, known logical types, integer scale bounds and well-typed display/native metadata (`MADDataTableErrorDomain -8`). Physical SQLite validation requires the expected ordinary rowid result table (refusing views, virtual/shadow/`WITHOUT ROWID`, generated/hidden columns and explicit physical rowid aliases), exact column names/order and declared types compatible with the map's logical types (accepting `INTEGER PRIMARY KEY`/ordinary rowid tables, documented historical Decimal `TEXT MAD_DECIMAL`/`TEXT`/`NUMERIC` declarations and canonical storage classes; refusing contradictions). Cell storage classes are checked at decode. Document schema types and positive decimal scales are cross-checked against the query that produced the result: generation root `0` resolves the root/default query, node identifiers resolve their own query, and independent composition nodes sharing identical physical identifiers (for example `"amounts0"."amount"` with Decimal(12,2), Decimal(18,6) and Integer declarations) each use their own declaration, so mutating or swapping one node's map/receipt/table metadata cannot hide behind another node or silently bypass validation. Receipt/map/table agreement on a wrong logical type is refused when the query declaration names the actual type. C4-03b now fails `E_GENERATION` naming the declared `TEXT MAD_DECIMAL` column versus required `INTEGER` (no CSV `1250` loss), C4-03c fails `E_GENERATION` naming scale `0` versus document scale `2`, and metadata-only surfaces report `invalid` instead of available. Integer vs Decimal/Number/String classification is refused when map, receipt and physical declaration agree but contradict the document schema. Residual limitation: receipt v1/v2 records no scale, and a zero/undeclared scale, unknown schema type, or result identifier not resolvable to the producing query is not independently confirmable; those remain DESIGN-008/DESIGN-014 pending decisions (documented rather than guessed). Healthy exact decimals, mixed Number, all-NULL, zero-row, Unicode/embedded-NUL/empty-text/binary edge values remain exact and byte/value consistent with independent references.
- **Test:** CLI `run-result-integrity-r10b-tests.py` (C4-03b, C4-03c, receipt-only mismatch control, all-layer wrong-type agreement, declared REAL, schema/view/storage-class/lazy-row cases, exact edges, mixed Number, grouped and composed cases, destination preservation), `MADDatabaseSqlite3ResultValueTests` (`testErrorAwareDecoderRefusesStorageClassContradictingLogicalType`, `testVerifyResultTableSchemaChecksIdentityColumnsOrderAndDeclaredTypes`), `MADDataTableRegressionTests` (`testColumnMapLogicalValidationRefusesMalformedMetadata`), `MADDataTableFastSelectTests` (`testReadOnlyCacheLoadRefusesRowSchemaMismatch`), plus Apple/Linux/Windows copies.
- **Commit:** `8e02683c6779974bbe34f839d77f07cf36bb7422` (implementation), `08e946f15d73254049d24455f24951a2f4159a6f` (canonical schema type-family compatibility follow-up) and the independent-review correction commits on branch `fix/r10b-result-schema-integrity`; final tested head, CI and merge remain pending.
- **Next decision / missing proof:** Fixed within the current receipt format on the branch. Receipt v1/v2 records no scale/precision or nullability and cannot independently confirm an undeclared/ambiguous document scale; receipt v3, canonical content binding and historical field-type compatibility remain DESIGN-014/DESIGN-008 (R1.0C–R1.0E). Same-count content changes remain BUG-073; stripped-cache labelling remains BUG-079; derived layout content identity remains BUG-080.

### `MADAlignment`'s coder read decoded bytes without checking the pointer or length
- **Status:** Fixed 2026-11-30 (code commit `601a4b682`).
- **What:** `-initWithCoder:` decoded the `@"a"` blob with
  `-decodeBytesForKey:returnedLength:` and `memcpy`'d `sizeof(MADAlignment_t)` from the
  result without checking that the pointer was non-NULL or that the returned length was
  large enough.  A missing key, an older or short archive, or corrupt data could crash on
  the NULL pointer or over-read the buffer.  The struct was also written unversioned, so a
  layout change would decode garbage, and the class conformed to `NSCoding` rather than
  `NSSecureCoding`.
- **Now:** the encoder writes a version plus the two alignment values under separate keys
  (and keeps the legacy `@"a"` bytes for older readers); the decoder checks for the
  versioned keys first, falls back to the legacy bytes only when the pointer is non-NULL
  and long enough, and decodes invalid values as `Unknown`.  The class is
  `NSSecureCoding`.
- **Test:** `MADCoreLogicTests testAlignmentSecureCodingRoundTrip`,
  `testAlignmentSecureCodingPreservesUnknown`, and
  `testAlignmentDecodesLegacyBytesAndRejectsMalformedData`.
- **Where:** `MAD/Source/MADAlignment.h`, `MAD/Source/MADAlignment.m`.

### The Apple print page walk's node substitution was inside a block comment
- **Status:** Fixed 2026-11-30 (dead code removed; code commit `ca65e9af3`).
- **Where:** `MAD/Source/MADPrintPageRenderer.m`, the three block comments that held
  `-updateAccessibilityItems`, `-accessibilityDrawingObjectsOnPageAtIndex:inPageRect:`,
  and `+displayDrawingObject:forItem:inSectionRect:` (originally `:373` through `:492`).
- **Behavior:** `-accessibilityDrawingObjectsOnPageAtIndex:inPageRect:` and the rest of the
  accessibility walk were inside a block comment, so the per-node band resolution added in
  `089f8c12a` was not in any binary. The `./Mac/build.sh --smoke-test` gate passed because
  the region was inert, not because it worked. Uncommented, it would not build: `:432` read
  `self.backgroundColorForDocumentSection:...];` with an opening `[` missing, and `:413`
  sent `+[MADDatabaseConnection newDatabaseConnectionForUserCredentals:]`, which is
  declared nowhere (the real factory is `+[... newDatabaseConnection:]`, and
  `RptqDatabaseCredentals` adopts `MADConnectionsPropertiesProtocol`).
- **Why it mattered:** A reader could believe the Apple print/accessibility path follows the
  selected node when it did not exist. The Mac Viewer prints the rendered PDF, not this
  renderer, so the app was unaffected.
- **Test:** none; the macOS smoke suite covers the PDF/Viewer print path, not
  `MADPrintPageRenderer`.
- **Now (2026-11-30):** the commented code was removed.  The accessibility walk is no
  longer a latent, misleading dead path; the requirement is queued as
  [`TASKS.md` §23](TASKS.md#23-the-print-page-renderers-accessibility-walk), with the
  original node-scoped behavior, the build defects, and the `UIFontDescriptor` text path
  recorded there.

### Decimal values rendered as integers because the formatter ignored the source field's scale
- **Status:** Fixed 2026-11-27.
- **Where:** `MAD/Source/rptq/RptqDocumentElement+Extras.m`
  (`-formattedString:forValue:`), `MAD/Source/MADDocumentObjectDataReference.m`
  (`-formattedStringForValue:` on the dynamic label and aggregate references),
  `MADSqlite3/Source/MADDatabaseSqlite3.m` (`-fieldsForTable:connection:error:`).
- **Behavior:** The non-currency numeric branch formatted every value with the
  element's `numericFormat.decimalCount`, which is 0 in a document that never
  touched the field. A DECIMAL value was therefore rounded to an integer: the
  Chinook grouped sample's `Total` printed 3.98 as "4", and the cross-database
  sample's amounts printed 101.50 as "102". The SQLite schema importer also
  discarded the declared precision and scale, so `NUMERIC(10,2)` imported as
  `MADDataTypeNumber` with `decimals` 0 and there was no source scale to fall back
  to. The server drivers already read the scale, which is why the same value
  rendered correctly from MySQL or PostgreSQL but not from SQLite.
- **Why it matters:** A report is its numbers. Silently rounding every decimal
  column changes the data the reader sees.
- **Now:** `-formattedString:forValue:decimals:` takes the source field's scale.
  A positive `numericFormat.decimalCount` still wins; a zero (unconfigured) count
  uses the field's `decimals`, clamped to 0-12. The data-label and aggregate
  references pass `referencesQueryField.databaseSchemaField.decimals` and
  `aggregateField.databaseSchemaField.decimals`. `-fieldsForTable:` parses the
  declared type (`NUMERIC(10,2)`, `NVARCHAR(70)`) and stores its width and scale.
- **Test:** `MADTests MADDocumentTests
  testFormattedStringUsesTheSourceScaleWhenTheFormatNamesNone`;
  `MADDocumentObjectDataReferenceLabelDynamicTests
  testFormattedStringUsesTheSchemaFieldsScale`;
  `MADDocumentObjectDataReferenceAggregateTests
  testFormattedStringUsesTheAggregateFieldsScale`;
  `MADSqlite3Tests MADDatabaseSqlite3DatabaseTests
  testFieldsForTableKeepsDeclaredPrecisionAndScale`. The regenerated Chinook
  grouped sample now renders `Total` as 3.98 and the cross-database sample as
  101.50.

### A newer store revision was opened and rewritten, and the container header was stripped without a version check
- **Status:** Fixed 2026-11-23 (commits `da80ef09e`, `ea080c423`).
- **Where:** `MAD/Source/rptq/store/MADStore.m:77` (`-openWithError:`),
  `MAD/Source/MADArchiveManager.m:332` (`-unarchive`), `MAD/Source/MADConstants.m:15`,
  `CLI/Source/MADCLIContainer.m:95`.
- **Behavior:** `-openWithError:` set the journal mode, ran `-createSchemaSQL` and the
  migration before reading `PRAGMA user_version`; `-migrateIfNeededWithError:` treated
  any version `>= MADStoreCurrentVersion` as current, so a store written by a newer build
  was opened, written to and left at the newer version with no warning. The archive
  reader stripped any `MADFILE` header after checking only the 8 magic bytes, so the
  header's two version words were never read; the CLI read the major word and ignored the
  minor word.
- **Why it matters:** A reader that cannot interpret a document must refuse it before it
  edits or saves it. Without the gate, a newer document opened by an older binary is
  flattened or corrupted silently -- the failure mode composition would make routine.
- **Now:** `-openWithError:` reads `user_version` before any write and returns
  `MADStoreErrorUnsupportedVersion` for a revision newer than this build. A shared
  `MADFileFormatHeaderIsSupported` validates the 16-byte header in both the app reader
  (`-unarchiveWithError:`) and `MADCLIContainer`, with a clear "Upgrade MAD Designer"
  message. The container stays 1.0 and the store revision stays 2 in this pass.
- **Test:** `MADStoreMigrationTests testAStoreFromANewerBuildIsRefusedBeforeAnyWrite`;
  `MADDocumentTests testContainerHeaderAcceptsVersionOneZero`,
  `testContainerHeaderRefusesANewerMajor`, `testContainerHeaderRefusesANewerMinor`,
  `testContainerHeaderTreatsNoMagicAsLegacy`; `mad inspect` of a header rewritten to
  2.0 exits 2 with the upgrade message, while `London.portable.mad` still inspects.

### `MADArchiveManager` kept writing archive members after the archive failed to open
- **Status:** Fixed 2026-11-21 (commit `75f3411ac`).
- **Where:** `MAD/Source/MADArchiveManager.m` (`write_archive`: the format, filter and
  open setup and the member walk), `MAD/Source/madtar.m` (`mad_archive_write_file`).
- **Behavior:** `write_archive` logged a failed `archive_write_open_filename` and then
  walked the file wrapper anyway. The archive was still in its new state, so every
  member's `archive_write_header` returned `ARCHIVE_FATAL` (-30), and the function wrote
  that member's data after the failed header regardless, logging an error per buffer.
  `mad_archive_write_file` also let a successful `close(fd)` overwrite a failed header
  status, and logged a data-write failure without returning it, so the caller could not
  see it. A document save whose target directory had gone -- a test fixture removed
  while a save was still pending, seen on CI -- produced the full error storm, and the
  test process took a SIGSEGV at the same moment.
- **Why it matters:** A save into a removed or unwritable directory should fail once,
  cleanly, and leave the previous document in place; instead it wrote every member into
  an archive that could never accept one.
- **Now:** `write_archive` returns at a failed format, filter or open, and stops the
  member walk at the first member that cannot be written. `mad_archive_write_file`
  returns at a failed header without writing data, reports a data-write failure, and no
  longer lets `close` mask it. The archive format and a successful write's bytes are
  unchanged; `-archive:` now reports the failure and restores the backup.
- **Test:** `MAD/MADTests/MADDocumentTests.m
  testArchiveAgainstARemovedDirectoryFailsCleanly` removes the destination directory
  before the save and asserts the clean failure.

### `+[MADDatabaseConnection newDatabaseConnection:documentURL:]` recursed until the stack ended for every non-SQLite driver
- **Status:** Fixed 2026-11-04.
- **Where:** `MAD/Source/MADDatabaseConnection+Constructor.m:53-72`; the optional
  two-argument message is implemented only by
  `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:168-176`.
- **Behavior:** The optional `MADDatabaseDriver` message
  `+newDatabaseConnection:documentURL:` has the same selector as the category method
  that dispatches it. Every driver class subclasses `MADDatabaseConnection` and so
  inherits that category method; `[(id)driver respondsToSelector:...]` was therefore
  true for MySQL, TDS, and PostgreSQL too, and the constructor sent the message back
  to the same class. It resolved to the category again with the same
  `credentals.databaseType`, recursing until the stack guard ended the process
  (SIGSEGV in `RptqSelectorName`). Opening any `.mad` whose stored database type was
  a server driver crashed before the document window appeared; the macOS app
  reproduced it when LaunchServices opened a document.
- **Now:** the constructor resolves the class method the driver actually implements
  and takes the two-argument path only when its implementation differs from the
  category's; otherwise it calls the required one-argument
  `+newDatabaseConnection:`.
- **Test:** `MADDatabaseDriverDispatchTests
  testDocumentURLConstructionDoesNotRecurseForAServerDriver` and
  `testDocumentURLConstructionReachesTheFileDriver`.

### `RptqDocument -storeDatabaseConnectionDefination:forManagedObjectContext:` dropped `credentals.key`, `databaseDriverTypeEnum`, and TDS `host`, and `MADMacDocument` refresh neither supplied server credentials nor surfaced refresh errors
- **Status:** Fixed 2026-10-31.
- **Where:** `MAD/Source/rptq/RptqDocument+Extras.m:208-235`, `MADFoundation/Source/MADKeyChain.m`,
  `Mac/Source/MADMacDocument.m` (`-refreshDataWithPassword:completion:`).
- **Behavior:** Three related defects broke refreshing MySQL, PostgreSQL, and SQL Server
  documents on macOS:
  1. `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]` persisted
     `username`, `host`, `database`, and `port` on `RptqDatabaseCredentals`, but never set
     `credentals.key = database.databaseConnection.connectionString` or
     `rptqDB.databaseDriverTypeEnum`, and for TDS (`MADDatabaseTypeTds`) overwrote
     `credentals.host` with `databaseConnection.server` instead of `databaseConnection.host`.
  2. `-[MADMacDocument refreshDataWithPassword:completion:]` enqueued `MADOperationRefresh`
     without attaching a `<MADOperationHoldsCredentialsProtocol>` dependency, so
     `MADOperationRefresh -execute` saw `credential == nil` for every database whose
     `requiresCredentials` is `YES` (`MADDatabaseMySQL`, `MADDatabasePostgres`,
     `MADDatabaseSQLServer`) and aborted with `errMissingCredentials`.
  3. `refreshOp.completionBlock` called `completion(YES, nil)` unconditionally without
     inspecting `refreshOp.errors`, so any missing-credentials, connection, or SQL error was
     silently swallowed and reported as a successful 0-row refresh.
- **Now:** `RptqDocument -storeDatabaseConnectionDefination:forManagedObjectContext:` writes
  `credentals.key = [database.databaseConnection.connectionString copy]`, sets
  `rptqDB.databaseDriverTypeEnum`, and preserves `databaseConnection.host` for TDS;
  `MADKeyChain` exposes `+usernameForKey:` and `+passwordForKey:`; and
  `MADMacDocument -refreshDataWithPassword:completion:` resolves credentials from
  `sessionCredentials`, `MADKeyChain`, or the `password` parameter, attaches a
  `<MADOperationHoldsCredentialsProtocol>` dependency operation to `refreshOp`, and forwards
  `refreshOp.errors.firstObject` to `completion(NO, firstErr)`.
- **Test:** `mad-mac-smoke-test` Section 8 (`Mac/Tests/MADMacSmokeTest.m`).

### `MADDesignerLayout` multi-selection undo clobbers per-element previous values with a single scalar
- **Status:** Fixed 2026-10-29.
- **Where:** `MAD/Source/MADDesignerLayout.m:157-555` (`-updateElements:setFontsize:`,
  `-updateElements:setFontname:`, `-updateElements:setVerticalAlignment:`,
  `-updateElements:setHorizontalAlignment:`, `-updateElements:setSizeWidth:`,
  `-updateElements:setSizeHeight:`, and the `-updateElements:setMargin*`,
  `-updateElements:setPadding*`, and `-updateElements:setBorder*` methods).
- **Behavior:** Each bulk-update method loops over `identifiers`, overwrites a single
  local `previous` scalar (`previous = element.fontsize;`, etc.), and then registers a
  single undo block that applies that one `previous` value back to all `elementIDs`.
  `-updateElements:setFontname:` (`:184`) captures only the *first* element's font name
  (`if (previous == nil) previous = element.fontname.copy;`), whereas all the numeric/enum
  setters capture only the *last* element's value (or `0.0` if `identifiers` is empty).
- **Why it matters:** When a user selects two or more report elements that have different
  sizes, fonts, alignments, margins, paddings, or borders and changes one property,
  pressing Undo overwrites every selected element with one element's old value instead of
  restoring each element's own prior state.
- **Now:** `MADDesignerLayout` records each element's prior value in a dictionary keyed by
  element identifier before applying the new value, and the undo/redo handler restores
  each element's individual value while recording the inverse dictionary on the opposite
  stack.
- **Test:** `MADDesignerViewerTests testDesignerLayoutMultiSelectionUndoRestoresPerElementValues`.

### `MADSQLParser` rejects schema-qualified table names (`schema.table`) in `FROM`, `JOIN`, and three-part column references
- **Status:** Fixed 2026-10-28.
- **Where:** `MAD/Source/sql/MADSQLParser.m:242-267` (`-parseSelectItemReturningError:`),
  `:367-380` (`-parseFromItemReturningError:`), and `:630-655`
  (`-parseColumnReferenceReturningError:`).
- **Behavior:** `MADDatabaseSQLServer` (`MADTdsClient`) and `MADDatabasePostgres`
  (`MADPostgres`, for tables outside `public`) store schema-qualified table names
  such as `SalesLT.Product` or `sales.orders` in the document schema and emit each
  dot-separated part as a separate quoted identifier (`[SalesLT].[Product].[Name]`,
  `"sales"."orders"."id"`).  `MADSQLParser` reads only a single identifier token after
  `FROM` or `JOIN` in `-parseFromItemReturningError:` (never consuming `.` + table) and
  at most one `.` qualifier in `-parseSelectItemReturningError:` /
  `-parseColumnReferenceReturningError:`, so pasting a statement generated for a
  schema-qualified table fails to parse even when the schema dictionary holds
  `"sales.orders"` or `"SalesLT.Product"`.  Tables in PostgreSQL's `public` schema are
  stored unqualified and round-trip through `MADSQLParser` without issue.
- **Why it is not changed here:** `MAD_SQL_ENTRY.md` §5 defines the parser grammar
  around single-token table names and two-part `table.column` references; extending it
  to optional `schema.table` / `schema.table.column` (plus drop-index alias checking on
  the qualified canonical name) is a parser grammar change in `MAD` outside the
  driver's scope.
- **Now:** `MADSQLParser` consumes an optional `.` + table identifier after the first
  identifier in `-parseFromItemReturningError:` (yielding `schema.table`), an optional
  second `.` in `-parseSelectColumnReturningError:` (`schema.table.col` and
  `schema.table.*`) and `-parseColumnReferenceReturningError:` (`schema.table.col`), and
  an optional `.` in a table alias.  Drop-index alias validation in both `MADSQLParser`
  and `MADSQLStatementResolver` accepts the table's own name or `<base><digits>` where
  `<base>` is either the qualified canonical name (`sales.orders0`) or the dot-stripped
  form emitted by `RptqQueryTable +queryAliasForSchemaTableName:dropIndex:`
  (`salesorders0`).
- **Test:** `MADSQLParserTests` (`testSchemaQualifiedTableAndThreePartColumnsParse`,
  `testQuotedSchemaQualifiedTableAndThreePartColumnsParsePerDialect`,
  `testSchemaQualifiedDropIndexAliasesParse`,
  `testAnUnknownSchemaQualifiedTableIsRejected`,
  `testAnUnknownThreePartColumnIsRejected`,
  `testARenamedSchemaQualifiedAliasIsRejected`) and `MADSQLQueryCompilerTests
  testSchemaQualifiedTableApplyAndFixpointRoundTrip`, plus their Linux ports.

### MADReportFormatter compares untyped values through id
- **Status:** Fixed 2026-10-18 (commit `483a77259`).
- **What:** `MADReportFormatter.m:219` and `:222` send `compare:` to a value held as `id`
  while several classes declare that selector with different argument types, so the
  compiler cannot bind it (`-Wstrict-selector-match`).  If the values being sorted are not
  all the same class -- the formatter sorts query results, which mix numbers and strings --
  the wrong implementation can be invoked, or none at all.
- **Where:** `MAD/Source/MADReportFormatter.m:210-225`.
- **Update (2026-10-18, documentation pass -- behaviour unchanged):** the value classes are
  bounded.  The values come from the row cache through
  `MADDataTableFast -enumeratorForKeyObjectsSorted:` -> `MADDataTableObjectEnumerator` ->
  `+[MADDatabaseSqlite3 databaseResultValue:columnNumber:]`, which maps SQLite's storage
  class to a Foundation class and carries no other tag: INTEGER/FLOAT -> `NSNumber`,
  TEXT -> `NSString`, BLOB -> `NSData`, NULL -> `NSNull`.  `NSDate` never comes from that
  reader.  The selector on each level's `NSSortDescriptor` is the schema-side type hint
  (`MADDataTypeSelectorForSorting`): string -> `localizedCaseInsensitiveCompare:`, blob ->
  `compareData:`, everything else -> `compare:`.  No new sqlite API and no per-value cache
  tag are needed: the object's class *is* the tag the reader produced, and the selector is
  the type already known further up the chain.  The cache's actual ordering is a separate
  matter: the formatter's enumerator builds its ORDER BY query with `columns:nil`, so today
  text keys sort binary while this selector says case-insensitive -- see "The cache's ORDER
  BY ignores column types" under MADSqlite3.  The warning is at the two `-compare:` sends in
  `-compareValue:withValue:usingSelector:`; the line numbers above have moved.
- **What actually goes wrong:** a mismatch between the selector and the value's class
  raises -- an `unrecognized selector` (for example an `NSNumber` sent
  `localizedCaseInsensitiveCompare:`) or Foundation's own argument-type exception -- it does
  not silently mis-sort.  The cache binds each column under its declared type, so a column
  is normally homogeneous, but the bind does not enforce the value's class.  Blob columns
  are the loose case (the bind accepts `NSString` and `NSData`, storing TEXT and BLOB), and a
  non-sqlite datasource can supply anything.  The London and Music fixtures exercise only
  matching pairs (London numeric, Music string).
  The entry's "mix numbers and strings" is across group levels, not within one: each level
  has its own value/selector pair, and only `NSOrderedSame` is read from the result.
- **Agreed design (2026-10-18):** the cache column's declared `MADDataType` is the source of
  truth for how a group key is compared -- it is the type the bind path actually stores and
  the type the cache's ORDER BY must use.  The grouping field's schema type is the design
  intent and the fallback when the cache has no column metadata.  A group level is one column
  with one declared type, and every key at that level is compared with a comparator chosen
  once, for that level, from the type.  Groups of groups are independent levels, each with its
  own comparator.  The per-group header/footer structure stays: the two walks express
  different domain behaviour (headers open outside-in, footers close inside-out), and both use
  the shared level comparator.  NULL is first-class in the comparator, not a fallback: `NSNull`
  implements no comparison, so the typed path never sees it.  Canonical representations:
  Date/DateTime/TimeStamp/Time -> `NSNumber` epoch (stored REAL, which is what the display
  path already reads); Decimal -> `NSNumber` double (stored REAL, with documented precision
  loss); the remaining `MADDataType` values get the same table before implementation.
- **Where the contract belongs:** `MADDatabaseDataBinding
  -initWithDataType:fieldIndex:value:` is the single construction point for the bulk insert,
  the non-bulk insert and the aggregate WHERE bindings, so it is where the canonical class is
  chosen; `-[MADDatabaseSqlite3 bindStatement:withBindings:]` keeps a defensive assertion and
  one-time log for a hand-built binding.  The bind path must store one canonical class per
  declared `MADDataType` -- number -> `NSNumber`, string -> `NSString`, blob -> `NSData`,
  null -> `NSNull`, with Date and Decimal as above -- and log or reject a value it cannot
  represent instead of binding nothing or another class.  The reader
  (`+databaseResultValue:columnNumber:`) can then answer a class that is a function of the
  column type.  Compatibility: a cache is reused without a refresh when the file exists
  (offline viewing), so a pre-contract cache can still reach the formatter.  Debug asserts;
  release logs once and takes a cold, safe class-checked fallback only on a violation -- not
  a branch in the healthy hot path.  An optional cache `user_version` stamp can retire the
  fallback later.
- **Work order (correctness before performance):** (0) fix the cache's ORDER BY so text keys
  sort with LSASC and every column uses its own `MADDataType`: pass the cache's columns into
  the enumerator query and switch the five `sortDescriptionForColumnType:` call sites from
  `nativeType` to `column.type` (see the MADSqlite3 entry).  Without this the comparator and
  the row order disagree and case-variant groups split.  (1) write down the canonical
  representation per `MADDataType`; (2) canonicalise in `MADDatabaseDataBinding`, keep the
  binder's defensive check, and move the MySQL first-row type mutation into
  `dataColumnForFieldName:`; (3) give the group level a comparator resolved from the cache
  column type (schema fallback) once per format, use it in both walks, and delete the generic
  `id` path; (4) tests: multi-level groups, string (LSASC case-insensitive), number, date,
  blob, NULL, a malformed cache value reported rather than crashing the formatter, and the
  legacy-cache tolerance.  Then, and only then, performance: the per-level function-pointer
  table, one changed/unchanged result per level per row shared by both walks, and, if still
  needed, boundary flags from the enumerator/SQL.
- **Deferred or rejected:** class-checked typed dispatch at the formatter (the previous
  revision's recommendation) is the release-time fallback for a legacy cache that violates
  the contract, not the target -- it leaves checks in the render loop and fixes only one
  consumer.  Making `MADResult` a real type would ripple through every datasource, dictionary
  and aggregate path.  A new sqlite API returning `(value, type)` duplicates the class.  A
  per-value tag in the cache or key array adds an allocation per row, and the key array's
  values are also fed to the aggregate WHERE clause, so they must stay raw.  Testing equality
  with `-isEqual:` was measured slower than `compare:` (32 ns vs 23 ns for an `NSNumber`).
  Boundary detection in SQLite (LAG or a second pass) is fastest in theory but couples the
  formatter to the cache and changes the datasource contract.
- **Resolved by the second opinion (2026-10-18):** the insert path is the enforcement point
  (with `MADDatabaseDataBinding` doing the canonicalisation); the cache column's type is the
  source of truth; Date/Decimal are `NSNumber` epoch/double; pre-contract caches are tolerated
  with a cold logged fallback; and the cache's ORDER BY is a live, separate defect (see the
  MADSqlite3 entry below).
- **Now:** the canonical table is one class per declared
  type, decided in `MADDatabaseDataBinding -initWithDataType:fieldIndex:value:`
  (`MADCanonicalValueForType`): Bit/Integer/Short/Long/LongLong/Int24/Enum -> `NSNumber`
  (`longLongValue`; a numeric `NSString` is parsed with a one-time log), Float/Double/
  Number/Decimal -> `NSNumber` (`doubleValue`; `NSDecimalNumber` is an `NSNumber`, so the
  precision loss is documented, not silent), String/VarChar/Set/Year/Geometry -> `NSString`
  (an `NSNumber` stores its text with a one-time log), Date/DateTime/TimeStamp/Time -> the
  `NSNumber` epoch (stored REAL, the class the display path reads; `NSDate`,
  `NSDateComponents` and an epoch string all convert), Blob/Image -> `NSData` (an
  `NSString` stores its UTF-8 bytes with a one-time log), Unknown -> stringified (as
  before), Null -> `NSNull`.  A value the type cannot represent stores NULL with a one-time
  log -- never silently another class, and the old binder crashes (data/date into numeric
  columns) are gone.  `-[MADDatabaseSqlite3 bindStatement:withBindings:]` now sees its own
  class per case and keeps a defensive one-time log + NULL for a hand-built binding outside
  the contract (debug asserts).  `MADReportFormatter +compareValue:withValue:forDataType:`
  replaced `-compareValue:withValue:usingSelector:` (the strict-selector-match warning is
  gone): NULL is first-class, the typed classes compare the way the cache's ORDER BY orders
  them, and each group level resolves its type once per format from the row cache's column
  (`-groupDataTypes`, schema field as fallback only when the cache holds no such column --
  a present column keeps its own type, Unknown included).  A violation among the reader's
  four classes -- what a pre-contract cache can hold -- logs once and compares by a safe
  class-checked fallback: same-class pairs compare by value, mixed pairs order by class
  (never Same, so homogeneous runs in a heterogeneous legacy column still group), and an
  offline open still formats; a class the reader can never produce asserts.  MySQL's
  first-row `column.type` correction is gone: TEXT vs BLOB is
  decided once in `+[MADMySQLFetch dataColumnForFieldName:mySqlField:]` from the column's
  charset (binary 63 is a BLOB), and the fetch respects the column's declared type.  Enum
  columns still store parsed numbers (pre-existing; "red" becomes 0) -- left as a follow-up,
  not silently changed here.  The optional cache `user_version` stamp remains a follow-up.
- **Test:** `MADSqlite3Tests/MADDatabaseSqlite3BindingTests.m` (the bind matrix),
  `MADAPITests/MADDatabaseDataBindingTests.m` (the canonical classes), and the group-boundary
  and comparator tranches in `MADTests/MADTestReportFormatter.m`, each mirrored under
  `Linux/Tests/`.  Characterization pins the pairs the contract keeps; the failing pins
  (number-in-string-level raise, date-binds-NULL, LSASC-less ORDER BY) were replaced by the
  contract assertions once green.
- **Documented in the code:** `MADReportFormatter.m`
  (`+compareValue:withValue:forDataType:`, `-groupDataTypes`, `-formatDocumentAddDetail`,
  `-newObjectArrayKeyValuesForResultRow:`, both group walks), `MADDatabaseDataBinding.m`
  (`MADCanonicalValueForType`), and `MADDatabaseSqlite3.m`
  (`+databaseResultValue:columnNumber:`, `-bindStatement:withBindings:`, the LSASC
  collation).

### MADSectionLayout reads CFNumbers at the wrong widths, corrupting adjacent ivars
- **Status:** Fixed 2026-10-17.
- **Where:** `MAD/Source/MADSectionLayout.m:52-67`.
- **What:** `MAD/Source/MADSectionLayout.m` fills its ivars with `CFNumberGetValue` but
  passes widths that do not match the destinations.  `:55` writes a `double` (8 bytes)
  into `float _height` (4 bytes), and `:61` writes `SInt64` (8 bytes) into
  `MADDocumentSectionType _type`, which is an `int16_t` (`MADDocumentSectionType.h:20`).
  Each call therefore overwrites the storage after its target -- `:55`'s high half lands
  in `_groupLevel`, and `:61`'s high half lands in `_height` -- and neither `_height` nor
  `_groupLevel` is ever assigned again in the file, so the corrupted values stand.
- **Why it is not fixed here:** the ivars are read as the layout's height and grouping;
  correcting the widths changes what those reads return (today `_height` is effectively
  zero), which would visibly change report layout.  That is a behaviour decision, not a
  warning fix.
- **Evidence:** `xcodebuild analyze`, `osx.coreFoundation.CFNumber`: "a CFNumber object
  that represents a 64-bit integer is used to initialize a 16-bit integer; 48 bits of the
  CFNumber value will overwrite adjacent storage".
- **Now:** `_height` is read with `kCFNumberFloatType` and `_type` with
  `kCFNumberSInt16Type`, matching the ivars.  `_height` now returns the stored declared
  height and the designer sizes section views by it; rendering still uses `displayHeight`,
  which is computed from the elements and is unchanged.  `_groupLevel` no longer holds the
  double's high half.
- **Test:** `MADDocumentTests testSectionLayoutReadsEachNumberAtItsDeclaredWidth`
  (`MAD/MADTests/MADDocumentTests.m`).
- **Commit:** `062eea381`.

### `digit_count_*_int`: `INT_MIN` collapsed onto `INT_MAX`
- **Status:** Fixed 2026-10-17.
- **Where:** `MAD/MADTests/MADCoreLogicTests.m`
- **Behavior:** `INT_MIN` is collapsed onto `INT_MAX` before counting digits.
  Both happen to have 10 digits, so the output is correct, but only by
  coincidence.
- **Why it matters:** Harmless today; note it only because the collapse is not
  mathematically general.
- **Now:** both functions divide before negating for `INT_MIN` and add the digit the
  division dropped, so the count does not depend on `INT_MAX`'s digit count and no
  negation overflows.  The result is identical for every input.
- **Test:** `MADCoreLogicTests testDigitCountRecurIntBounds` and
  `testDigitCountIterativeIntBounds` (iOS), and the same bounds checks in
  `Linux/Tests/MADCoreLogicTests.m`.
- **Commit:** `d2000e960`.

### `MADSectionGroupLayout` segfaults on a group whose field has no query table
- **Status:** Fixed 2026-10-17.
- **Where:** `MAD/Source/MADSectionGroupLayout.m:43`, `:46`, `:49`, `:58`
- **Behavior:** The initialiser lifts the group's `sort`, `weight` and
  `hasField.databaseSchemaField.dataType`, and the field's
  `inQueryTable.dropIndex`, straight out of the dictionary-result row and pushes
  each through `CFNumberGetValue`. A nil value is a NULL `CFNumberRef`, which
  `CFNumberGetValue` does not test for: the process dies with SIGSEGV instead of
  raising. Reached whenever a group's field is not backed by a `RptqQueryTable` --
  a document whose group field is not in a table the query selects.
- **Why it matters:** It is a hard crash in the formatter on data read back from a
  `.mad`, not an assertion or a wrong number. Found by `MADTestReportFormatter`:
  an incompletely-wired fixture took down the test host rather than failing a
  test, and the crash log was the only diagnosis.
- **Not yet fixed:** the fixture now wires the table, so the test passes without
  reaching it. Nobody has decided what the layout *should* do with a group it
  cannot place -- skip it, or default the four numbers and let it render
  mis-keyed. That is a behaviour decision, not a one-line guard.
- **Correction (2026-10-17):** after the portable-store migration, the nil
  `CFNumberRef` is reached only when `RptqQueryGroup.hasField` itself is nil
  (`MADSectionsLayout.m` then omits both number keys). A field that exists but has
  no `inQueryTable` no longer crashes there: `@(field.inQueryTable.dropIndex)` is
  `@0`, and the layout silently rendered the whole report as one group under a
  `"(null)"` key. Both states are invalid data: the add-group screen keeps Done
  disabled until a field is chosen
  (`MADQueryBuilderAddGroupViewController.m:145-154`), and
  `MADocument -addQueryGroupWithQueryField:` takes a field id, so the UI cannot
  persist either one; a legacy, converted, or hand-edited document can.
- **Now:** a group whose key cannot be derived is refused. The initialiser reads
  each number only when present and records whether the group resolved;
  `MADSectionGroupLayout -sortDescriptor` raises `NSInvalidArgumentException`
  naming the section, and `RptqQuery -sortDescriptorsForDatabase:` raises naming
  the query group before it can build a `"(null)"` key. Both log with
  `os_log_error` first. Construction itself does not raise:
  `MADReportSectionsDataSource.m` builds the same layout for the designer, which
  now labels the broken group `missing grouping field` instead of crashing in
  `-safeSortKey`. The invariant is written up in `MAD_DATA_OBJECT.md` section 3.1.
- **Test:** `testGroupWithoutFieldRaisesWhenFormatted`,
  `testGroupFieldWithoutQueryTableRaisesWhenFormatted`,
  `testDesignerDisplayOfGroupWithoutFieldDoesNotThrow`,
  `testQuerySortDescriptorsRejectGroupWithoutField`,
  `testQuerySortDescriptorsRejectGroupFieldWithoutQueryTable`
  (`MAD/MADTests/MADTestReportFormatter.m`).
- **Commit:** `3fcd388d2`.

### Rendered currency depended on the machine, not on the document
- **Status:** Fixed 2026-10-17.
- **Where:** `MAD/Source/rptq/RptqDocumentElement+Extras.m` (`-formattedString:forValue:`
  and `-awakeFromInsert`), `MAD/Source/MADCurrencyFormatter.h` (the locale and
  decimalCount the model stores), `MAD/Source/rptq/autogen/RptqNumericFormat.h` (the
  store's text column).
- **Behavior:** The currency branch built one `NSNumberFormatter` with
  `NSNumberFormatterCurrencyStyle` and `locale = [NSLocale currentLocale]` -- the
  *process's* locale and the *locale's* fraction digits -- while the element's numeric
  format already stores both the design-time locale (`"en_US"`, as text) and the
  decimal count.  The rendered text therefore depended on the rendering machine.  It
  went unnoticed because only Apple rendered; the render half's move to Linux
  (2026-10-16) measured it: the London fixture's HTML export said `$0.99` on Apple and
  `$ 1` in the image (the image's current locale is `en_US_POSIX`, and GNUstep's
  currency style rendered no fraction digits for any locale).
- **Why it matters:** The same report rendered on two machines, or on two platforms,
  showed different values.  A server rendering reports has no user locale to inherit,
  and a report's text is part of the report.
- **Now:** three things, all in the element's formatter:
  1. The locale comes from the document's numeric format -- a stored identifier when
     there is one, `en_US` when the document does not say.  The fallback is
     deliberately *not* `[NSLocale currentLocale]`: that is what made the two
     platforms disagree, and the London samples were designed in en_US, so the
     reference PDF's bytes do not move (`sha256 3eb2f1c4…`, 43,177 bytes).
  2. The element factory records the design locale when it creates a numeric format
     (`-awakeFromInsert`, as the identifier the store's text column keeps), so new
     documents carry their own locale and a French user's report stays French.
  3. The currency symbol is taken from the locale and written explicitly, with the
     yen sign normalized from GNUstep's fullwidth U+FFE5 to U+00A5.
- **Measured, not assumed:** with an explicit locale and the document's fraction
  digits, the two platforms' currency output is byte-identical across a 60-case
  comparison -- six locales (en_US, fr_FR, de_DE, ja_JP, en_GB, es_ES) times ten values
  including negatives, grouping, rounding at 0.005, and 1e12.  The only difference
  found was the yen-sign codepoint, which point 3 addresses.  The London fixture's
  `html`, `html-flow` and `json-report` exports are now the same sha256 on Apple and
  in the image (`ba12a289…`, `6baa43ed…`, `5ba282fc…`).
- **Test:** `testFormattedStringTakesTheCurrencyLocaleAndPrecisionFromTheDocument`
  (`MAD/MADTests/MADDocumentTests.m`, exact strings) and
  `testMoneyIsFormattedFromTheDocumentNotTheMachine`
  (`Linux/Tests/MADHeadlessDocumentTests.m`, the same facts on GNUstep, plus the
  negative-decimal-count guard).  The Linux exporter suite's three render-side
  checksums are now "the Mac's bytes" like text/csv/json.


### `MADQueryActiveQueryFields`: the SELECT list's order is set order, and set order is not stable
- **Status:** Fixed
- **Where:** `MAD/Source/MADQuerySelectExpressionActiveFields.m` (`MADActiveFieldAlias`
  and `MADActiveFieldsInOrder`), read by
  `MAD/Source/MADQuerySelectExpressionAllFields.m` (`MADAllFieldsInOrder`)
- **Behavior:** The active fields are collected into an `NSMutableSet`, so the SELECT
  list's column order was hash order. `RptqObject -hash` is
  `identifier ^ entity.hash` (`MAD/Source/rptq/store/RptqObject.m:42`), which makes
  the order look deterministic per build -- but it was not: measured 2026-10-16,
  **two documents built by the same fixture in one process enumerate the same two
  fields in different orders**, and Apple and GNUstep disagreed as well (the same
  `.mad` gave a different order under the Linux `mad query` than under the
  simulator's). The *fields* were always the right ones; only the order moved. The
  row cache inherited it: its columns are the field keys in this order.
- **Why it mattered:** Any byte-comparison of `mad query` output, or of a `.maddb`
  cache, across platforms (or across runs) saw a difference that was not in the data --
  exactly the comparison `MAD_LINUX.md` §9 Phase D asks for, and what a JSON or CSV
  export would otherwise have inherited. The refreshed **rows** were always identical
  once columns were matched by field name (verified on the London fixture: 21 columns,
  76 rows, every value equal).
- **Now:** the order is defined as the column alias (`Customer0.City`), compared with
  `-compare:` so Apple and GNUstep agree. `MADQueryActiveQueryFields` still collects
  into an `NSSet` -- a set is the right structure for "which fields are active" -- and
  the two builders that emit SQL sort it: `MADQuerySelectExpressionActiveFields` by
  alias, `MADQuerySelectExpressionAllFields` by field name within each table. The row
  cache inherits the order (its `c<hash-of-fieldName>` column *names* were already
  per-field-name and platform-stable). The change is Apple-visible: the same fields
  appear in a new order in the generated SQL, so a cache refreshed before the change
  and one refreshed after it order their columns differently -- the data is the same,
  the order is not.
- **Test:** `testActiveFieldsSelectListIsOrderedByColumnAlias` and
  `testAllFieldsSelectListIsOrderedByFieldName` in both
  `MAD/MADTests/MADQuerySelectExpressionTests.m` and its Linux port: each builds the
  same fields in both creation orders and asserts one list.
  `testActiveFieldsSelectListContentComesFromTheSet` stays as the content guard, so a
  future *content* change is caught separately from an order change.
- **What was decided:** the user chose the alias order (2026-10-16) over the schema
  snapshot's order, the query-field identifier order, and an export-only order, so
  that the generated SQL, the row cache and every export share one defined order on
  both platforms. Recorded in `MAD_CLI.md` §8 (the JSON export shape).

### The same document does not produce the same `.mad` on Linux and on Apple — and on Linux it cannot be written at all
- **Status:** Fixed (2026-10-16): the Linux writer terminates, a reproducible mode pins
  the archive's inputs, and the two platforms' bytes are equal and pinned by tests.
- **Where:** `MAD/Source/MADArchiveManager.m` (`-write_archive:`, the member walk, and
  `backup_file`), `MAD/Source/madtar.m` (`mad_archive_entry_set_attributes`,
  `mad_archive_write_file`), `MAD/Source/MADHeadlessDocument.m`
  (`-writeToURL:reproducible:error:`), against `MAD_FORMAT.md` §7 (the normative
  format) and §9 (verification).
- **Behavior:** Measured 2026-10-16. On one platform, two saves of a document whose
  members did not change produce **different bytes**: the member contents are identical
  (`store.sqlite` and `meta.plist` compare equal byte for byte) and the archive differs,
  because each tar header carries the member's mtime -- the fixture pair made minutes
  apart differ by one byte in size and by the mtime/checksum fields of every directory
  header.  Cross-platform the inputs that differ are wider: mtime, the filesystem's
  **uid/gid/mode**, the **member order** (the walk is `-enumeratorAtURL:...`, whose order
  is the enumerator's), and anything the SQLite writer decides for itself (the store
  *was* byte-identical across two saves here, so that layer is the least of it).
  **On Linux the writer does not finish at all**: `-write_archive:` walks each
  enumerated URL up to the directory being archived
  (`while (![baseUrl.lastPathComponent isEqualToString:directoryToArchiveFileName])`),
  and GNUstep's `-enumeratorAtURL:...` yields URLs with the containing directory
  stripped (the entry below), so the loop reaches `/`, stays there and allocates an
  `NSURL` a turn.  A 512 MB container killed the process (SIGKILL); a 30 s timeout
  simply elapsed.
- **Why it matters:** The user's requirement, 2026-10-16: *"I'd also, if possible, like
  Linux and iOS to produce the same exact MAD file."*  It is also what makes `.mad` a
  *format* rather than a dump: `MAD_FORMAT.md` §7 defines the container, and
  `MAD_CLI.md` §6.1's first round-trip fixture ("unpack, repack, assert the member list
  and each member's bytes are unchanged") is the test that would hold it -- it does not
  exist yet, which is why this is pinned by characterisation instead.  The `mad export
  --deterministic` flag (`MADCLIPinPDFMetadata`) is the same idea already applied to
  PDFs: pin what the clock and the filesystem stamp in.
- **What the fix took, in the order this entry asked for it:**
  1. **The Linux writer terminates.**  The walk-up loop is gone: the members are read
     with `-subpathsAtPath:` and named by their paths relative to the archived
     directory, so the walk cannot run away on either platform (the same correction the
     CLI's member list carries, `BUGS.md`'s enumerator entry).
  2. **The archive's inputs are pinned, in a mode.**  `MADArchiveManager.reproducible`
     (set before `-archive:`, as `-checkpointed` is) gives every tar member uid/gid 0,
     the fixed time `MADArchiveReproducibleModificationTime` (2001-01-12T00:00:00Z, the
     instant the PDF export pins its dates to) and nanosecond 0, and sorts the member
     walk; no birth time is written.  Ordinary saves are untouched and still record the
     filesystem's metadata.
  3. **The comparison runs, and passes.**  The same document written on the Mac and in
     the Linux image is the same file:
     `mad write CLI/Fixtures/London.portable.mad --out … --reproducible` gives 16,243
     bytes and sha256 `22dd3123ea1efe059f298fe39aa54aa3c7dd89aba33cf15870b55b309f9d1848`
     on both.  What that covers is the container: the members are the same bytes on
     both sides because they are the fixture's.  A future writer that *creates* a store
     rather than re-archiving one extends the same comparison to the store layer; the
     assumption there (SQLite is portable, our writes are identical) is untested today.
- **One defect the fix turned up.**  `backup_file` passes its argument to `dirname(3)`
  and `basename(3)`, which are allowed to modify what they are given -- glibc's do and
  Apple's do not.  On Linux the caller's archive path was left truncated at its last
  slash, so the composed document was written over its own directory ("Open (/tmp/out)
  failed - Is a directory") rather than the file.  Each call now gets its own copy.
  Nothing had noticed because on Linux the writer never got that far, and on Apple the
  buffer survives.
- **Test:** `Linux/Tests/MADArchiveManagerTests.m` (5 tests, 0 needs) is the coverage:
  the round trip (`MAD_CLI.md` §6.1: unpack, repack, unpack, and the member list and
  every member's bytes are unchanged), the ordinary mode's characterisation (an aged
  member changes the bytes), the reproducible mode (two writes are one file, and the
  bytes equal the Mac's -- an FNV-1a checksum of the whole document), and the document
  path (`MADHeadlessDocument -writeToURL:reproducible:error:` writes a copy and leaves
  the source untouched).  On Apple,
  `MADDocumentTests/testArchiveIsNotReproducibleFromUnchangedMembers` keeps pinning
  that the *ordinary* mode is not reproducible -- still true, because the mode is
  opt-in -- and `testArchiveIsReproducibleWithTheModeOn` pins the mode itself.

### `objectsForEntity:` missed every subentity row
- **Status:** Fixed
- **Where:** `MAD/Source/rptq/store/MADStoreGraph.m` (`-objectsForEntity:`) and
  the registry lookup in `MAD/Source/rptq/store/RptqStoreContext.m`
- **Behavior:** Rows are keyed in the graph by their concrete kind
  (`RptqDocumentElementLabel`), and the singular lookup had a table fallback for
  exactly that while the plural lookup returned only rows keyed under the exact
  requested name.  `objectsForEntity:@"RptqDocumentElement"` therefore returned
  nothing, and four live sites suffered: the element `awakeFromInsert` dropIndex
  scan found no rows (every new element got dropIndex 1, so z-order collided),
  `nextDropIndexForSection:` always answered 0, and the two
  `delete*RelatedToTable:` cleanups never deleted anything.  The converter test
  that should have caught it shared the blind spot -- its reference fetch set
  `includesSubentities = NO`.
- **Now:** both lookups apply the table fallback when the requested entity owns
  its table, so a base-entity query returns rows of every kind that shares the
  table while a query for one kind stays exact.  The converter test's reference
  fetch includes subentities for table-owning entities, its total counts each
  row once under its own kind, and
  `testBaseEntityQueryReturnsRowsOfMixedKinds` pins the mixed-kind query with a
  count, so a lookup that silently returned nothing cannot pass.
- **Found during the store migration.**

### Opening a large report and refreshing spikes memory to ~8 GB and never renders a page
- **Status:** Fixed -- root cause found 2026-10-03, fixed 2026-10-03
- **Where:** the app's open+refresh on the user's custom MySQL report: the
  `employees` database, `departments` LEFT OUTER JOIN `dept_emp` -- about 331,603
  detail rows, i.e. thousands of pages at ~45 rows a page.  Two elements.  The
  document is a legacy v0 `.mad` (Core Data `analyitics` store, converts on open)
  and was found in the iPhone 17 simulator's app group container as `Document.mad`.
  London (five pages) and Music (3,503 rows / 77 pages) both work, so the defect
  only bites at this report's scale.
- **Behavior:** on the user's device, opening this report and refreshing makes the
  print-page render do "all kinds of work": memory climbs to ~8 GB and the first
  page never renders.  "It doesn't get to the rendering -- the processing never
  finishes."  The symptom reads as "drawing the whole report instead of the visible
  page", but the two-pass design itself is intact at moderate scale: the CLI export
  of Music runs the same `MADReportFormatter` / `MADPrintPageRenderer` and finishes
  77 pages in ~4 s at ~17 MB RSS.  What Music cannot exercise is the per-row and
  per-page accumulation over 331k rows and ~7,000 pages -- the formatter's own
  comment (`MADReportFormatter.m:454-459`) warns that even an "8k page report"
  spikes 100 MB without the per-row autoreleasepool, and this report is an order of
  magnitude beyond anything the samples reach.
- **Reproduction:** the CLI now drives the user's actual document headlessly against
  the live MySQL server: `CLI/build.sh --run refresh --credentials root:root
  <copy-of-Document.mad>`, with `--rows N` to cap the query.  The CLI runs the same
  refresh chain as the app (the `MADOperationRefresh*` sources are compiled in from
  `MADDesigner`), so a headless failure here is the app's failure.
- **What has been ruled out** (checked against `master`, before assigning):
  - `MADReportFormatter.m`, `MADViewerController.m`, `MADRefreshOperationReload.m`,
    `MADReportPageView.m` are zero-diff; `MADPrintPageRenderer.m` is a mechanical
    4-line keying change; `MADArrayCaching.m` and `MADDataTableFast.m` still carry
    the hot paths unchanged.
  - Store lookups are not O(data): `objectForEntity:identifier:` is a registry
    lookup (`RptqStoreContext.m:129-166`) and every `objectsForEntity:` call site
    in the render/designer path is bounded by document-definition counts, not data
    rows.
  - Legacy conversion-on-open is one-time (`MADocument.m:515-544`), not per open.
- **Root cause -- found 2026-10-03, fix pending.**  Every attribute read on a
  store-backed object allocates.  `-[RptqObject valueForUndefinedKey:]`
  (`MAD/Source/rptq/store/RptqObject.m:64-93`) resolves each key with
  `MADStoreAttributeNamed` (a linear scan over `entity.allAttributes`) and then
  `anyRelationshipNamed:` (a linear scan over `entity.allRelationships`), and
  **both accessors build a fresh array on every call** --
  `-[MADStoreEntity allAttributes]` /
  `-[MADStoreEntity allRelationships]`
  (`MAD/Source/rptq/store/MADStoreSchema.m:151-161`) flatten the inheritance
  chain with `arrayByAddingObjectsFromArray:` on each invocation.  Under Core
  Data the same reads were direct ivar/accessor hits; the store-backed property
  layer turns each one into an entity lookup plus one or two array builds plus
  per-name `isEqualToString:` scans.  The render path reads element geometry and
  text styles per element per row per page, and the format path reads the same
  per row -- so at this report's scale (331k rows x 9,475 pages) that is tens of
  millions of reads, each allocating.  Reproduced headlessly on the user's own
  document: a 4 s `sample` of an export showed 2,343 of 2,351 samples inside
  `drawPageAtIndex:` -> `drawSection:` -> `RptqGetObject` ->
  `valueForUndefinedKey:` -> `MADStoreAttributeNamed` ->
  `-[MADStoreEntity allAttributes]` -> `arrayByAddingObjectsFromArray:`, with
  the bulk of the footprint in **Malloc Small**.  (A first measurement's
  absolute peak of ~5.8 GB is not trusted -- overlapping orphaned exports were
  running concurrently -- and the flat ~17 MB RSS in the A/B below is the
  honest single-process number; the stacks, not the absolute figure, are the
  evidence.)  The CLI's render loop also has no per-page autoreleasepool
  (`CLI/Source/MADCLIDocument.m:260-263`), so the garbage the lookups produce
  accumulates across all 9,475 pages until the loop ends.  On the device the
  same curve hits the memory limit (~8 GB) and the first page never renders.
- **Fix shape.**  Memoize the schema lookups: cache the flattened
  `allAttributes` / `allRelationships` per entity (compute-once after the schema
  is built), and replace the linear `MADStoreAttributeNamed` /
  `anyRelationshipNamed:` scans in `RptqObject` with per-entity cached
  name->descriptor dictionaries, so an attribute read is one dictionary hit and
  allocates nothing.  Wrap the CLI's per-page render body in `@autoreleasepool`
  so any residual garbage is bounded per page.  Behaviour must not change;
  verify with the existing suites plus the headless export below, whose peak RSS
  must come down from ~5.8 GB to a few hundred MB.
- **Now:** the flattened arrays are memoized per entity and warmed once at the
  end of schema construction (the descriptors are immutable after that), and the
  name lookups in `RptqObject`'s property layer are per-entity cached
  dictionaries -- an attribute read is one dictionary hit and allocates
  nothing.  First-match ordering, the attribute-before-relationship precedence,
  and the unknown-key raise through `NSObject` are preserved and pinned by
  `testSchemaFlattenedArraysAreMemoizedAndStable` and
  `testRptqObjectKVCSemanticsAreUnchanged`.  The CLI's per-page render body is
  wrapped in `@autoreleasepool`.
- **Measured (A/B, same document, same output 9,196,432 bytes / 9,475 pages):**
  master baseline 32 s / 17 MB RSS; the branch before the fix 89 s / 17 MB RSS;
  the branch with the fix 63 s / 17 MB RSS.  The RSS is flat in all three on
  this machine (the CLI's own pooling bounds it; the earlier 5.8 GB sample was
  not reproduced here), and the time improvement is real but leaves a ~2x gap
  to master: the remaining cost is the store layer's constant-factor read path
  (sampled: `valueForUndefinedKey:` -> two dictionary hits, the registry fault,
  and the selector-name string), all O(1) and allocation-free now, which the
  fix shape deliberately does not go beyond.  Music stays the control (77 pages
  / ~4-6 s / ~17 MB) and London stays 5 pages.
- **The rule this violated:** attribute reads on `RptqObject` must be
  allocation-free; the property layer is the render and format hot path.
- **Reproduction (the regression guard):** `CLI/build.sh --run export
  --credentials root:root --out /tmp/employees.pdf <copy-of-Document.mad>` --
  9,475 pages / 9,196,432 bytes.  Needs the MySQL server reachable; the
  document lives in the iPhone 17 simulator's app group container as
  `Document.mad` (MySQL, `employees`, `departments` LEFT OUTER JOIN
  `dept_emp`, two elements).

### Page draws run one SQLite transaction per cell, so opening a large report pegs the CPU
- **Status:** Fixed
- **Now:** `MADDataTableFast` caches the prepared select per column
  (`-selectStatementForColumn:database:error:`, keyed by column name; the SQL
  is `WHERE rowid = ?` and each call binds, steps, resets, and clears
  bindings, so one statement serves every row).  A `SQLITE_SCHEMA` step
  re-prepares once and retries -- the prepare-per-call code never saw a stale
  statement, and the cached one must not either -- and the cache is finalized
  when the connection is reopened, a column is added, or the table is
  deallocated.  `-beginReadTransaction` / `-commitReadTransaction` on the
  select connection (never the writer) wrap
  `MADPrintPageRenderer -drawPageAtIndex:withContext:inPageRect:` so a page's
  cell reads share one transaction.  Measured: the app's open-time first-page
  draw went from ~25 s at 100% CPU to ~2 s of CPU for launch, open, and the
  draw together (process idle immediately after; verified in the iPhone 17
  simulator via the launch hooks).  The CLI export is 58 s -> 52 s
  (9,196,432 bytes / 9,475 pages unchanged); a 25 s sample of the export's
  draw loop shows zero `sqlite3BtreeBeginTrans` and 255 of 10,151 samples in
  the whole `dataForRow:column:` chain -- the remaining CLI time is the
  store-context KVC draw path and Core Text glyph drawing, not this defect.
  Four new `MADDataTableRegressionTests` pin repeated-read identity, fresh
  values after an intervening write (same table and via a sibling table on
  the same cache file), and reads after a table rebuild.
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:981`
  (`-dataForRow:column:error:` prepares a fresh statement and steps it exactly
  once, in autocommit, so every cell read runs an implicit
  begin/journal-stat/lock/commit).  The caller is per cell:
  `MAD/Source/MADPrintPageElement.m:80-84`
  (`MADPrintPageElementTextDynamic -initWithDefinition:` asks the datasource
  for the row value every time the element is instantiated -- dynamic,
  data-bound elements have no value baked into the layout cache), reached
  from `MADReportPageView -drawRect:` on the main thread.
- **Behavior:** opening the user's large report in the app pegs the CPU at
  100% for ~25 s drawing a single page at ~900 MB RSS, before any refresh --
  reproduced in the simulator and sampled: all 2,908 samples inside one
  `drawRect:` -> `drawPageAtIndex:` -> `drawSection:` ->
  `newDocumentObject:` -> `dataForRow:column:error:` -> `sqlite3_step` ->
  `sqlite3BtreeBeginTrans` -> `lockBtree` -> per-cell journal `stat()` /
  `fcntl()` locks.  The viewer redraws the last page after every refresh, so
  the same storm is the "everything freezes when you hit refresh" symptom, and
  it is why a five-page report looks fine while this one does not: the cost
  scales with cells drawn, not with anything the small samples exercise.
- **Pre-existing or new?** The call pattern is zero-diff against `master`
  (the renderer and `MADDataTableFast` are unchanged), so master's app pays
  the same per-cell transaction; this report's scale (9,475 pages, two
  dynamic fields, 331k rows) was never opened in the old app, so there is no
  "worked before" measurement at this size.  Either way it is a live defect
  now: the design's purpose is fast page scanning from the hidden Sqlite3
  cache, and one transaction per cell defeats it.
- **Fix shape.**  Make the per-cell read cheap in the two places the storm
  lives, changing no results: (1) cache the prepared select statement per
  column in `MADDataTableFast` (prepare once; bind, step, reset per call),
  and (2) wrap each page draw in one read transaction on the select
  connection (begin before the draw, commit after) so the per-cell implicit
  transactions collapse into one.  The CLI export exercises the same
  `drawPageAtIndex:` path, so its wall time (59 s after the lookup fix) is
  the regression guard and should drop substantially.
- **The rule this violated:** the render path must not run one SQLite
  transaction per cell; page draws are the app's hottest loop.
- **Reproduction:** install the DEBUG app in the iPhone 17 simulator, launch
  with `-UITestOpenSample Document -UITestSelectTab Viewer`, and watch the
  main thread draw the last page at 100% CPU; or `sample` the app process
  during the peg (the stacks above are from exactly that).

### `insertObjectForEntity:` mints identifiers per entity, not per table
- **Status:** Fixed
- **Now:** `RptqStoreContext -insertObjectForEntity:identifier:` mints over
  the table's owner entity -- `descriptor.parentName` when the requested
  entity is a subentity sharing a parent's table, the requested entity itself
  otherwise -- whose `objectsForEntity:` table fallback returns every kind in
  the table, so a new `RptqDocumentElementLabel` is numbered past the last
  row of any element kind.  Two regression tests in
  `RptqStoreContextTests`: a label holding identifier 5 followed by a chart
  inserting with 0 returns a chart identifier greater than 5 (and not equal
  to 5), and an owner-entity insert (`RptqDatabaseSchemaField`) still mints
  past its own table's maximum.  Both suites green.
- **Where:** `MAD/Source/rptq/store/RptqStoreContext.m:183-188` -- when the
  identifier is 0, the new identifier is max-over-the-requested-entity plus
  one.  The nine `RptqDocumentElement*` kinds share one table with
  `identifier INTEGER PRIMARY KEY` (`MADStoreSchema.m:841`), and the
  factories insert with the concrete kind name, so a new
  `RptqDocumentElementLabel` is numbered past the last *label* only.  If any
  other kind already holds the next integer (the legacy store was one table
  for the whole hierarchy, so converted identifiers interleave kinds), the
  minted identifier collides with a live row -- and the table-wide primary
  key turns the collision into a failed write or a replaced row.
- **Why it changed:** under Core Data `identifier` was an indexed attribute
  with per-class fetch semantics (duplicates across kinds were legal and
  harmless); the portable store made it the table key, and the milestone-(a)
  minting (`RptqDataHelper nextIdentifierForClass:`'s replacement) did not
  pick up the new constraint.
- **Fix shape.**  Mint over the table owner: when the requested entity does
  not own its table, compute the maximum over
  `objectsForEntity:` of the *owner* entity (whose table fallback returns
  every kind that shares the table), then add one.  Add a regression test: a
  context holding a text field with identifier 5 inserts a new label with
  identifier 0 and the label's identifier must be greater than 5.
- **The rule this violated:** identifiers are table keys in the portable
  store; allocation must be per table, not per entity.

### The milestone-(a) model rewrites dropped the schema sort orders
- **Status:** Fixed
- **Now:** `MADModelTable -update` sorts the schema fields by `name`
  ascending and `MADModelDatabase -updateTables` sorts the schema tables by
  `name` ascending before building the model objects -- the same
  `NSSortDescriptor initWithKey:ascending:` the pre-migration fetches used.
  `MADDocumentTests testModelDatabaseSortsTablesAndFieldsByName` inserts
  tables and fields out of name order and pins the projected orders (green).
- **Where:** `MAD/Source/model/MADModelTable.m` (`-update`) and
  `MAD/Source/model/MADModelDatabase.m` (`-updateTables`)
- **Behavior:** both projection fetches sorted by `name` ascending before the
  migration; the store rewrites keep insertion order.  The model's field and
  table orderings feed the sample-data tables and the SQL/schema display
  paths, so the visible order can change even though nothing else did.
- **Fix shape.**  Restore the sorts -- one comparator each -- before building
  the model objects.

### A NULL read from a source database printed as the text `<null>`, or as the epoch
- **Status:** Fixed
- **Where:** the producer is
  `MAD/Source/rptq/RptqDocumentElement+Extras.m:973`
  (`-formattedString:forValue:`). The four callers that tried to undo it are
  `MAD/Source/MADDocumentObjectDataReference.m:185`, `:270` and
  `MAD/Source/MADDocumentObjectDataReferenceBarcode.m:59`, `:66`.
- **Behavior:** the method opened with `if (!value) return @"";`, which catches `nil`
  but not `[NSNull null]` — `NSNull` is an object, and truthy. A NULL read from a
  source database arrives as `NSNull` (see the `MADQueryCacheSelectGroupKeys` entry
  below for why that representation is deliberate), so it fell through to the branches
  below. Every text path there ends in `-initWithFormat:@"%@", value`, and
  `[NSNull description]` is `"<null>"` — angle brackets. The date branches are worse:
  `NSNull` is not `NSData`, not `NSString` and not `NSNumber`, so the time interval
  defaulted to 0 and a NULL date printed as the epoch, 1970-01-01.
- **Why it matters:** a NULL in the data was a visible `<null>` on the printed report,
  and a NULL date was a plausible-looking wrong date. The intended guard never worked:
  the four callers compared the result against `MTNullIdentifier`, which was declared
  `@"(null)"` — *parentheses*, the way a nil pointer formats, not the way `NSNull`
  does. The two strings differ, so `-isEqualToString:` was always false. The constant
  was dead from the day it was written, and the only value that could ever have matched
  it is real text in the data spelling `(null)`, which would then have been blanked.
- **Now:** the guard covers both cases — `if (!value || [value isKindOfClass:[NSNull
  class]])` — so a NULL is empty where it enters the formatter. The four comparisons
  and the constant go with it: `MTNullIdentifier` is deleted from
  `MAD/Source/rptq/autogen/RptqDocumentElement.h:24` and `:15` of the `.m`. They were
  removed rather than left in place because they are not merely unreachable after this
  change — they were already unreachable before it, and leaving a comparison against a
  string nothing produces invites the next reader to assume the round trip is live.
- **Note:** `MAD/Source/rptq/autogen/` holds Xcode-generated Core Data subclass code and
  is hand-edited here; nothing in the build regenerates it, so the deletion stands.
- **Test:** `MADTests MADDocumentTests testFormattedStringRendersNullAsEmpty`. It
  asserts `NSNull` formats empty for a string, an integer, a date and a datetime, that
  `nil` still does, and that a real value still formats. Run against the old guard it
  fails four ways, and the failure text is the evidence for the paragraph above:
  `("<null>") is not equal to ("")` for the string and integer cases, and
  `("12/31/69, 7:00 PM") is not equal to ("")` for the datetime — the epoch in US
  Eastern, which is 1970-01-01 UTC.

### `MADSectionLayout` computes no element height, so a report piles onto its first pages
- **Status:** Fixed -- found 2026-10-03, reproduced from the shipped samples
- **Where:** `MAD/Source/MADSectionLayout.m:63-65` (the stub). Consumed by
  `MAD/Source/MADReportFormatter.m:517`, `:522`, `:580-594`, `:626`.
- **Behavior:** `-initWithObject:managedObjectContext:` used to set `_displayHeight`
  to the **maximum calculated height of the section's elements** -- for each element,
  `rect.origin.y + rect.size.height + margin.top + margin.bottom + padding.top +
  padding.bottom + border.width.top + border.width.bottom`, computed by the Core Data
  projection `RptqDocumentElement +fetchRequestSectionHeight:`. Note what the old code
  did *not* do: `_displayHeight` started at zero and the section's own declared
  `height` never entered it. The projection went with the store migration and was
  replaced by `_displayHeight = _visibility ? _height : 0.0000f` -- the declared
  height, a value the old code never used for this purpose. `displayHeight` is what
  `MADReportFormatter` adds to `cumulativePageHeight` to place the next section and
  decide page breaks, so sections now advance by the wrong amount and overlap.
- **Why it matters:** Every rendered report is mispaginated, and a section whose
  declared height is zero collapses entirely onto the page it starts on. Measured on
  the London sample through the CLI: before the migration 5 pages / 43,177 bytes /
  638 text strings; after, 3 pages / 40,547 bytes / 636. The two strings are the page
  header, which now repeats on fewer pages; everything else is intact and piled onto
  three pages instead of five. The user-visible report is "everything prints on the
  first page".
- **Reproduction:** `CLI/build.sh --run export --out /tmp/london.pdf
  MADDesigner/Resources/Assets/Samples.xcassets/Reports/London.dataset/London.mad`
  -- 5 pages before the migration, 3 after. The CLI goes through the same
  `MADReportFormatter` the app does, so it is a headless check for the fix.
- **Now:** the computation is restored against the store in the same initialiser: the
  section resolves through `objectForEntity:@"RptqDocumentSection" identifier:`, its
  elements are walked over `hasRows` / `hasObjects`, and `_displayHeight` is the
  maximum of `rect.origin.y + rect.size.height + margin.top + margin.bottom +
  padding.top + padding.bottom + border.width.top + border.width.bottom`, where a
  missing edge contributes 0; an invisible section is 0 exactly as before.  The stub
  and its "stands in until" comment are gone.  The London export is 5 pages / 43,177
  bytes again.  Pinned by `testSectionDisplayHeightIsTheMaximumElementCalculatedHeight`
  (the sum, the maximum over a shorter element, and an element with every optional
  edge absent) and by the CLI export itself.  Along the way the element
  `awakeFromInsert` gained the four satellites the Core Data version created but the
  store version had dropped (alignment, border, dropPoint, numericFormat), which the
  test's border edge immediately exposed.

### `MADocument -managedObjectContext` returns a `RptqStoreContext` under a Core Data type
- **Status:** Fixed — 2026-10-06, in Phase D.
- **Where:** `MAD/Source/MADocument.h` (`managedObjectContext` is declared there as
  `RptqStoreContext *`, next to `storeContext`, which it returns).
- **Behavior:** `managedObjectContext` used to be inherited from `UIManagedDocument`
  as an `NSManagedObjectContext` while the override returned the store context — a
  type lie the compiler could not check.  Now the superclass is `UIDocument`, which
  has no such property: `MADocument` declares the property itself as
  `RptqStoreContext *` and returns `self.storeContext`, so every call site compiles
  against the real type (the `CLI/Source/MADCLIQuery.m` incompatible-pointer warning
  is gone with it).

### `MADReportTextRepresentation` `-characterCount` / `-elementCount` crash on non-empty input
- **Status:** Fixed
- **Where:** `MAD/Source/MADReportTextRepresentation.m:64` and `:76`
- **Behavior:** Both methods fast-enumerate the page map directly, which yields
  the `NSNumber *` **keys** rather than the page values. A non-empty
  representation raises an "unrecognized selector" exception.
- **Why it matters:** These are the text-export / character-count paths, which
  will be exercised by the text/JSON export work in TODO.md.
- **Now:** both iterate `self.pages.allValues`, so each element is the
  `MADReportPageRepresentation` the loop variable claims. The class also gained
  the `#import <Foundation/NSArray.h>` it was reaching through a transitive
  header for `-allValues`. `testTextRepresentationCountsSumPageValues` (renamed
  from `testTextRepresentationCountsEnumerateKeysDefect`) asserts the counts
  instead of asserting the throw.

### `RptqDirectionalAsymmetry +keyRight` returns `@"left"`
- **Status:** Fixed
- **Where:** `MAD/Source/rptq/RptqDirectionalAsymmetry+Extras.m:18`
- **Behavior:** `keyRight` delegates to `keyLeft`, returning `@"left"` instead of
  `@"right"`.
- **Why it matters:** Blast radius is smaller than the earlier "read/write the
  wrong key on the right edge" claim. All live right-edge access goes through the
  real Core Data properties (`MADDesignerLayout.m:368,456,544`;
  `RptqDocumentElement+Extras.m:751,769,792`), not these key builders. The six
  collapsed builders are consumed only by
  `+fetchRequestElementsInSectionDetailed:`, which has **no callers** — it would
  put duplicate key paths into `propertiesToFetch`. So the defect is real but
  currently unreachable. Pinned by `MADRptqValueTypeTests.m:99-100`.
- **Now:** `keyRight` returns `[RptqDirectionalProperty keyRight]`, matching the
  three sibling accessors that each return their own key.
  `testDirectionalAsymmetryKeyConstants` now asserts `@"right"` where it used to
  pin `@"left"`.

### `MADDatabaseTypeReuseIds` (10) vs `MADDatabaseTypeNames` (9) mismatch
- **Status:** Fixed
- **Where:** `MAD/Source/rptq/RptqDatabase+Extras.h:17`
- **Behavior:** The reuse-id table has one more entry than the localized-name
  table, so "Microsoft SQL Server" is missing a name and the two tables are
  misaligned past index 4.
- **Why it matters:** The new-document database-type picker likely iterates these
  arrays in lockstep; an off-by-one here can pick the wrong driver.
- **Now:** `MADDatabaseTypeNames` has the missing `@"Microsoft SQL Server"` at
  index 5, so both tables have ten entries and line up. Only "None" is wrapped in
  `NSLocalizedString`; leaving the rest as literals is a translation task, not
  part of this defect. `testDatabaseTypeReuseIdsAndNamesAlign` (renamed from
  `testDatabaseTypeReuseIdsAndNamesMismatch`) asserts the two counts match and
  pins index 5.

### `MADDataTableFast -allObjects` was unimplemented (FIXME)
- **Status:** Fixed
- **Commit:** `f25b53118`
- **Where:** `MAD/MADTests/MADDataTableRegressionTests.m`
- **Behavior:** Returned `nil` even when rows existed, from a method the header
  declares `nonnull`. It now returns the rows via `-objectAtRow:limit:`, and
  `@[]` for a table with no columns.
- **Why it mattered:** No production caller existed, so the annotation was a trap
  laid for the next one rather than a live crash. The test that pinned the `nil`
  was replaced by `testFastTableBulkInsertAllObjectsReturnsEveryRow` and
  `testFastTableAllObjectsIsEmptyWhenThereAreNoRows`.

### `MADQueryPredicate` and `MADQueryCacheSelectGroupKeys` quote string literals with double quotes
- **Status:** Fixed
- **Commit:** `0c187aca3`
- **Where:** `MAD/Source/MADQueryPredicate.m:80-88`. The hook is
  `MADAPI/Source/MADDatabaseSQLProtocol.h` (`-newSafeLiteral:`), with the base
  implementation in `MADAPI/Source/MADDatabase.m` and overrides in
  `MADTdsClient/Source/MADDatabaseSQLServer.m` and
  `MADMySQL/Source/MADDatabaseMySQL.m`. The group-key builder,
  `MAD/Source/MADQueryCacheSelectGroupKeys.m`, holds the old form in its history and
  now goes through the same hook — see *Now, the two sites left open* below.
- **Behavior:** A predicate's right-hand side was emitted as `"<value>"`:
  `[[NSString alloc] initWithFormat: @"\"%@\"", rightFieldID]`, and the group-key
  builder writes `[sqlPredicate appendFormat:@"%@ = \"%@\"", left, right]`. Both
  wrapped a *value* in double quotes. Neither escaped it, and neither bound it. The
  generated SQL read `("Customer0"."City" = "London")`.
- **Why it mattered:** By the SQL standard a double-quoted token is an *identifier*,
  so these literals only ever worked because SQLite was forgiving about it.
  `SQLITE_DQS=0`, pinned today in `Compressor/sqlite3.xcconfig` (commit
  `26ca18ff7`), turned that forgiveness off, and `sqlite3_prepare_v2` failed with
  *no such column: "London" — should this be a string literal in single-quotes?*.
  Every filtered report refreshed zero rows. Measured on the sample documents,
  `London.mad` went from 0 rows to 76 when `DQS` was set back to 3 with nothing else
  changed. This was the exact risk the `DQS=0` entry under `## MADSqlite3` set out to
  consider and then dismissed.
  Two consequences beyond SQLite. A value containing `'` or `"` was a syntax error
  at best and an injection at worst, since nothing escaped. And SQL Server, whose
  `QUOTED_IDENTIFIER` is ON by default, read these same tokens as identifiers — so
  `Document22.mad` (SQL Server, bracketed, AdventureWorksLT) would have failed the
  same way the moment it carried a filter. MySQL was unaffected by default, reading
  `"…"` as a string, which is why the defect hid in the one backend under test.
- **Now:** The value goes through `-newSafeLiteral:`, which quotes and escapes it for
  the database in use — declared on `MADDatabaseSQLProtocol` beside
  `-newSafeIdentifier:`, implemented once on `MADDatabase` as the ANSI `'…'` with the
  interior quote doubled, and overridden on `MADDatabaseSQLServer` to add T-SQL's `N`
  prefix, without which a literal is varchar and a non-ASCII value goes through the
  database's collation. SQLite and MySQL inherit the base rather than overriding: both
  read an interior quote doubled, and neither gives a backslash a meaning inside a
  literal, so the ANSI form is already what they escape to. `London.mad` refreshes 76
  rows again and the emitted predicate reads `("Customer0"."City" = 'London')`. The
  SQL Server schema lookup, which hand-quoted a table name into `OBJECT_ID('%@')`,
  goes through the same hook; an apostrophe in a table name used to end the literal
  early and leave the rest of the name as SQL.
- **Now, the two sites left open:** both are fixed.
  `MADQueryCacheSelectGroupKeys` adopts `MADQueryDatabaseProtocol`, so
  `-[MADQuery getSql:database:error:]` — the entry point every driver uses, including
  `MADDatabaseSqlite3.m:591` — hands it the database it is about to run against. The
  predicate is no longer assembled in the initializer, where no database existed yet;
  `-whereClauseQuotedByDatabase:` quotes the column with `-newSafeIdentifier:` and the
  value with `-newSafeLiteral:`, and the column and table names go through the same
  dialect. With no database injected — the plain `-getSql:` entry point — it quotes
  with a `MADDatabaseSqlite3`, because this query only ever runs against a document's
  Sqlite3 cache; the sort description it builds is already Sqlite3's. The class is
  still unreachable: only `-initWithQueryType:MADQueryTypeCacheSelectGroupKeys` builds
  it and no caller passes that type, the live group-key path being
  `MADQuerySelectItemsForGroup`, whose `-whereClauseWithParameters:`
  (`MADSqlite3/Source/MADQuery+Sqlite3.m`) binds `?`. Two smaller defects fell out of
  reading it closely. A statement with no predicates came out as
  `… FROM "Customer"  WHERE  ORDER BY …`, a syntax error, and now has no clause at
  all. And a `NULL` term was written `"<null>"` — `-appendFormat:` on an `NSNull` —
  which is a literal string that matches nothing; it is the keyword now. (`NSNull` in
  the cache is deliberate: a NULL read from a source database is stored as `NSNull`
  rather than `nil`, so unwrapping a column value into an `NSObject` never faces a
  nil. Not a defect, and not to be "fixed".)
  The other is MySQL's backslash, which needed the live connection the driver was
  not keeping. See the `## MADMySQL` entry *A backslash in a MySQL literal is an
  escape character*.
- **Test:** `MADAPITests testNewSafeLiteralQuotesAndEscapes` and
  `testNewSafeLiteralNilIsNull`; `MADTdsClientTests testNewSafeLiteralIsANvarcharLiteral`;
  and `MADSqlite3Tests testNewSafeLiteralProducesAValueSQLiteWillRead`, which puts a
  value containing a quote through a real query against the shipped `DQS=0` build, so
  a literal that is bare or double-quoted fails in the suite. That last one was
  confirmed to fail against the old behaviour before it was kept.
  For the group-key builder, `MADTests MADCoreLogicTests`:
  `testGroupKeysQuotesTheValueAsALiteralNotAsAName`,
  `testGroupKeysQuotesColumnAndTableAsIdentifiers`,
  `testGroupKeysWithoutPredicatesLeavesOutTheWhereClause`,
  `testGroupKeysWritesNullAsAKeyword` and
  `testGroupKeysEscapesAnApostropheInTheValue`. All five were run against
  `MADQueryCacheSelectGroupKeys.m` as it stood in `c2be14442` and all five failed,
  the old SQL printed in each failure — including `… FROM Customer  WHERE  ORDER BY
  …` and `= "<null>"`.

### `MADocument -paperSize` reads the `_paper` ivar the lazy `-paper` accessor builds
- **Status:** Fixed
- **Where:** `MAD/Source/MADocument.m`; the accessor is `-paper` in the same file
- **Behavior:** `- (CGSize)paperSize { return _paper.paperSize; }` read the ivar
  directly, but `_paper` stays nil until something calls the lazy `-paper` accessor,
  which is what builds it from `activeDocumentModel.paperType`. Asked first,
  `-paperSize` answered `{0, 0}`.
- **Why it matters:** `-format` and `-formatContentChange` both hand
  `self.paperSize` to the report formatter, and a zero layout size makes
  `PrintableHeightForPage` negative, so the formatter starts a new page on every
  row. The application never sees it because its viewer touches `paper` while
  opening the document. A second caller — the CLI — produced 11602 pages for 3503
  rows until it learned to ask for `document.paper` first.
- **Now:** `-paperSize` reads `self.paper` instead of `_paper`, so it builds the
  paper like any other caller. The CLI workaround — `(void)document.paper;` at
  `CLI/Source/MADCLIDocument.m`, with a comment pointing here — is gone. Verified
  with the CLI: Music, 3503 rows, went from 11602 pages to 77; London, 76 rows, 5.
- **Test:** `MADTestsMADDocumentTests testPaperSizeBuildsThePaperItself`, which
  gives a document a model whose `papersize` is letter and asserts `-paperSize` is
  non-zero, agrees with `-paper`, and is the letter size. Confirmed to fail against
  the ivar read before it was kept.

### `MTPaper -initWithType:` returned class objects for Legal and Government papers
- **Status:** Fixed
- **Where:** `MAD/Source/paper/MTPaper.m`; the `MTPaperLegal`,
  `MTPaperGovernemntLetter`, and `MTPaperGovernemntLegal` branches of the factory
- **Behavior:** `result = [MTPaperLegal init]` (and the two Government siblings)
  sent `init` to the class object instead of `[[MTPaperLegal alloc] init]`, so the
  factory returned the class itself. A document whose paper is Legal,
  Government-Letter, or Government-Legal then stored that class in `MADocument
  -paper`, and the first `-paperSize` read crashed with an unrecognized selector.
  (The correctly-spelled `MTPaperGovernmentLetter` and `MTPaperGovernmentLegal`
  interfaces in the subclass headers were never implemented at all — the `.m`
  files implemented the misspelled names.)
- **Why it matters:** a `.mad` document set to one of those three paper types
  could not be opened.
- **Now:** `MTPaper` is a single class with a static size table.
  `-initWithType:` stores a validated type and answers the Letter size for unknown
  types. The Legal/Government branches, the misspelled classes, and the 72
  boilerplate subclass files are gone; all 37 persisted paper types still answer
  their original sizes through `+sizeForType:`.
- **Test:** `MADTests MTPaperTests testEveryKnownTypeBuildsItsPaperAndSize`, which
  pins the size of every persisted paper type, and
  `testUnknownTypeFallsBackToLetter`.

### `MADArchiveManager -archive:` deleted its backup before it could restore it
- **Status:** Fixed
- **Where:** `MAD/Source/MADArchiveManager.m`
- **Behavior:** Two defects in the save path's failure recovery. The backup of the
  previous archive (written beside it with a `~` suffix) was removed *before* the
  code decided whether it needed it, and the restore guard was
  `if (!success && access(backup_path, F_OK))` — `access` answers 0 when the file is
  present, so the guard was true exactly when the backup did **not** exist. A write
  that failed partway therefore could never restore the previous document; it left
  the archive truncated or absent.
- **Why it mattered:** A failed save is the one place a corruption bug is
  unrecoverable, and the restore logic existed precisely to prevent it. Both defects
  together made the restore a no-op.
- **Now:** `mad_file_remove_if_exist(backup_path)` runs *after* the restore, and the
  guard is `access(backup_path, F_OK) == 0`, so the previous archive is put back
  when — and only when — a backup exists. A first save (no prior archive) produces no
  backup, so the guard correctly skips the restore.
- **Test:** the success path is pinned by
  `MADDocumentTests testArchiveRoundTripWritesAndStripsTheV1Header`. The restore
  path is verified by reasoning, not a fault-injected test: forcing `write_archive`
  to fail in the harness is not worth the machinery.

### MADocument calls writeContents: with nil contents
- **Status:** Fixed — 2026-10-04, in Phase D (`2bf9af919`), before this pass looked at it.
- **What:** `saveToURL:forSaveOperation:completionHandler:` passed `nil` for both the
  contents and the attributes (`:598`, and again at `:624`) to
  `-writeContents:andAttributes:safelyToURL:forSaveOperation:error:`, whose parameters are
  declared non-null.  The override of `contentsForType:error:` returns nil on purpose
  because the portable store writes itself, so the call was consistent with the design --
  but the compiler was right that the API's own contract was being broken.
- **Now:** the save path no longer calls `-writeContents:andAttributes:safelyToURL:…` at
  all: `-saveToURL:forSaveOperation:completionHandler:` and
  `-closeWithCompletionHandler:` call `-writeStoreAndArchiveWithError:` directly.  The
  two `writeContents:` overrides -- which ignore their contents and return that same
  store write -- remain for UIDocument's own machinery, which calls them with the
  file-wrapper contents it built.  The analyzer's two
  `nullability.NullPassedToNonnull` findings at those sites are gone with the calls.
- **Where:** `MAD/Source/MADocument.m:594-630`.
- **Locked down by:** nothing to pin -- the defect was the nil the production path
  passed, and the path no longer exists.  The tests that call `-writeContents:` with nil
  directly (`MADDocumentTests`, `MADOperationDocumentCloseDocumentTests`) exercise the
  override itself, whose `id` parameter has no header annotation of its own.

### UIManagedDocument's resetPersistentStore is declared but never implemented
- **Status:** Fixed — 2026-10-06, in Phase D.  The declaration was removed with the
  category's rename to `UIDocument (Extras)` (`UIDocument+Extras.h`); there is no
  `resetPersistentStore` anywhere in the tree now, so the unrecognized-selector risk
  is gone.
- **What:** `-resetPersistentStore` was declared on the `UIManagedDocument (Extras)`
  category (`UIManagedDocument+Extras.h:16`) with no implementation; the only reference
  in the implementation file was a commented-out call.  Any future call would have been
  an `unrecognized selector` crash.

### MADModelQuery can insert a nil table into its dictionary
- **Status:** Fixed
- **What:** `[_tables setObject:queryTable forKey:qtidn]` (`:301`) assumes `queryTable` was
  built earlier in the loop (`:289`), but the assignment only happens when
  `resultCounter == 0`, so a path that reaches `:301` with an unset `queryTable` sends nil
  to `setObject:forKey:`, which throws.
- **Where:** `MAD/Source/model/MADModelQuery.m:285-302`.
- **Evidence:** `osx.cocoa.NilArg` from `xcodebuild analyze`.
- **Now:** a table id whose projection filter matches no rows is skipped before anything
  is built, so the registration is never reached with an unset `queryTable` (and no stale
  identifier joins `_queryTableIDs` either).
- **Locked down by:** `xcodebuild analyze` on the MAD scheme, re-run with the edited file:
  zero `osx.cocoa.NilArg` findings in MADModelQuery.m where there was one.  No runtime
  test can reach the path: the ordered set of table ids is derived from the same
  projections the filter walks, so every id it holds matches at least one row today --
  which is also why the analyzer could only warn.

### The installed accessor blocks re-read a weak store context
- **Status:** Fixed
- **Now:** the four accessor blocks in `RptqObject.m` read the weak `storeContext` once
  into a strong local at the top of the block, and the block parameter that used to be
  named `self` is `target` (it shadowed the enclosing class method's `self`).  The
  to-many accessors therefore touch the weak property once per call instead of once per
  member, and the four `-Wshadow` findings are gone with the same edit.
- **Why the local is safe here:** the strong local lives for the block's *invocation*
  only; it is not captured by the stored block, so nothing gains a reference that
  outlives the call.  An earlier version of this entry claimed hoisting would create a
  retain cycle -- that is true only of a strong capture taken at *install* time, which
  this is not.
- **Where:** `MAD/Source/rptq/store/RptqObject.m:233-254`.

### MADDataTableFast returns nil from methods declared non-null
- **Status:** Fixed
- **What:** Five `return nil` / possibly-nil returns sat on paths of methods the
  declarations said always return a value: `:964`, `:973`, `:987`, `:1280`, `:1416`.
  Callers that trust the declaration will not nil-check.
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:964,973,987,1280,1416`.
- **Evidence:** `nullability.NullReturnedFromNonnull` in `xcodebuild analyze`.
- **Now:** the declarations admit what the code does, and no behaviour changed.
  `-dataForRow:column:error:` and `-runSelectQuery:` are nullable in
  `MADDataTableFast.h` -- the first matches the base protocol's nullable
  `-dataForRow:error:`, the second answers nil for a query that yields no row.  The
  `objectEnumerator` finding was the odd one: the Fast table answers nil when it has no
  columns *and* the abstract base answers nil in Release, so the untrue declaration was
  `MADDataTableCursoring`'s `nonnull` -- `MADFoundation/Source/MADDataTable.h` now
  declares it nullable, which is what both implementations have always done.  The
  property `databaseForSelects` is nullable too (a delegate-less table has none).
  MADDataTableFast's own header re-declares `objectEnumerator` nullable so the Fast
  call sites see it.  The sibling `-columnsEnumerator` carries the same untrue `nonnull`
  in the protocol and the same nil-on-the-abstract-path in the base class; it was left
  as it is -- no MADDataTableFast path answers nil for it -- so the next reader knows
  it was seen, not missed.
- **Locked down by:** the analyzer, re-run with its cached results removed: zero
  findings in MADDataTableFast.m where there were five.  A declaration change has no
  runtime failure to pin; the nil each declaration now admits is pinned where it is
  reachable -- `MADDataTableRegressionTests testFastTableDataForRowWithUnknownColumnReturnsError`
  and `MADDataTableFastSelectTests testRunSelectQueryYieldsNilWhenTheQueryHasNoRow`
  (which passes both before and after: it documents the behaviour the header now
  states) -- and `testFastTableObjectEnumeratorIsNilWithoutColumns` keeps pinning the
  enumerator.

### Image elements do not survive a save
- **Status:** Fixed
- **Where:** `MAD/Source/rptq/RptqDocument+Extras.m:559-562` (the factory assigns a
  `UIImage`), `MAD/Source/rptq/store/MADStoreSchema.m:563-565` (the attribute is a
  `BlobOpt`), `MAD/Source/rptq/store/MADStore.m:483-485` (the Blob binder accepts only
  `NSData` and otherwise binds `NULL`), `MADStore.m:217-220` (reads come back as
  `NSData`).
- **Behavior:** `RptqDocumentElementImage.image` is declared `UIImage *` and the
  factory stores one, but the store's Blob column binds bytes only for `NSData`; a
  `UIImage` therefore writes SQL NULL and the value is gone on the next open (a read
  would hand back `NSData` if anything had been written).  The store-open/again round
  trip in the test is the whole bug: in-memory the image is there, after save/reopen it
  is nil.
- **Why it matters:** An inserted picture silently disappears from the document the
  next time it is opened -- the one place a report can carry a logo.  The fix is a
  transform at the attribute boundary (PNG data in, UIImage out).
- **Now:** `RptqDocumentElementImage (Extras)` implements `-image` / `-setImage:` at the
  attribute boundary.  The setter writes `UIImagePNGRepresentation` bytes -- the wire
  format the legacy converter already pins (`MADStorePNGData`, and
  `MADStoreConverterTests` checks the bytes) -- and the getter answers
  `[UIImage imageWithData:]` for the bytes the store hands back.  The store's Blob
  binder and reader are unchanged, and a value already in memory as `NSData` reads back
  as a picture either way.  Apple only (`#if __APPLE__`): UIImage is UIKit's, and the
  factory refuses to build an image element off Apple.
- **Locked down by:** `MADDocumentObjectDataReferenceImageTests`:
  `testImageSurvivesSaveAndReopen` (replaces `testImageDoesNotSurviveSaveAndReopen`,
  which pinned the loss), `testTheStoredBlobIsTheImagesPNGData` (the backing attribute
  carries the PNG bytes, not the image or NULL) and `testImageIsTheElementImageWhileInMemory`
  (updated in step: the element hands back the same picture, not the same object).
  `MADPrintPageElementTests testImageElementAdoptsTheDefinitionImage` was updated for
  the same reason -- its identity assertion became a pixel-equality one.  Both new
  tests were confirmed to fail against the old code.  The Linux port pins the
  platform-neutral half: `Linux/Tests/MADDocumentObjectDataReferenceImageTests.m
  testImageDataSurvivesSaveAndReopen` (renamed from `testImageDoesNotSurviveSaveAndReopen`).

### `MADImageThumbnail` draws page 1, so a one-page document's thumbnail is blank
- **Status:** Fixed
- **Where:** `MAD/Source/MADImageThumbnail.m:102`
- **Behavior:** The renderer-based path called
  `[printPageRenderer drawPageAtIndex:1 inRect:rect withTransparentBackground:YES]`.
  `MADPrintPageRenderer`'s page loop is zero-based (`drawPageAtIndex:withContext:`), so
  index 1 is the *second* page; for a one-page report the bounds check answers no and
  the thumbnail is the blank white canvas.  The comment in the sibling draw code calls
  this "the first page is never drawn", so the off-by-one looks deliberate for
  multi-page reports and wrong for the cover.
- **Why it matters:** The document browser shows empty thumbnails for single-page
  reports.  Related quirk: the factory methods are declared on `MADImageThumbnail` (a
  `UIImage` subclass) with an `instancetype` return, but the object built is a plain
  `UIImage` -- callers that trust the static type would be wrong about the class.
- **Now:** the renderer path asks for page index 0 -- the report's first page -- so a
  single-page document's cover is the page itself and a multi-page document's cover is
  its opening page.  The transparent canvas behind it is real now too, see the
  `MADPrintPageRenderer` entry below.
- **Locked down by:** `MADImageThumbnailTests
  testRendererThumbnailIsASquareLetterPageAndDrawsPageOne` (its index assertion moved
  from 1 to 0), `testAOnePageDocumentsThumbnailIsNotBlank` -- a paged test renderer
  that bounds-checks the way the real one does, drawing a valid page and nothing at or
  past the page count; it failed before the fix -- and
  `testAMultiPageDocumentsThumbnailShowsTheFirstPage` for the other direction.

### `MADPrintPageRenderer` ignores `withTransparentBackground:`
- **Status:** Fixed
- **Where:** `MAD/Source/MADPrintPageRenderer.m:289-295`
- **Behavior:** `-drawPageAtIndex:inRect:withTransparentBackground:` never reads the
  flag; it always paints the opaque white canvas and then draws the page.  The header
  documents the parameter as "draws a transparent background instead of white", and
  `MADImageThumbnail` calls it with `YES` expecting transparency.
- **Why it matters:** Any caller asking for a transparent page gets an opaque white
  one; the parameter is a lie.
- **Now:** the flag is read -- the white canvas is drawn only when a transparent
  background was not asked for, so the page's own drawing stands alone over the
  caller's context.
- **Locked down by:** `MADPrintPageRendererTests
  testDrawPageWithATransparentBackgroundDrawsNoCanvas` (failed before the fix: the
  cleared pixel came back opaque white) and `testDrawPageWithAnOpaqueBackgroundDrawsTheWhiteCanvas`,
  which replaces `testDrawPageDrawsTheWhiteCanvasEvenWithTransparentBackground`.

### `MADSectionLayoutAttributes +movePlacedItem:` teleports an isolated item to the origin
- **Status:** Fixed
- **Where:** `MAD/Source/MADSectionLayoutAttributes.m:62-82`
- **Behavior:** The candidate drop point started as `CGPointZero` with its distance
  measured from the item's own origin, so when there is no *other* item to snap
  against, the loop never replaces the candidate and the item's frame is set to
  `(0, 0, w, h)` -- the origin, not a nearby valid point.  An item that was already
  somewhere sensible is yanked to the top-left the first time layout runs while it is
  alone.
- **Now:** the loop records whether there was another item to snap against at all, and
  with none the item keeps the frame it had.  In the with-neighbours case the search
  is unchanged: the origin is still the floor a far corner must beat, which is the
  shape the neighbouring tests pin.
- **Locked down by:** `MADSectionLayoutAttributesTests
  testPlaceItemWithNoOtherItemsStaysWhereItWas` (renamed from
  `testPlaceItemWithNoOtherItemsSnapsToTheOrigin`, which pinned the teleport), both
  halves of it confirmed failing before the fix;
  `testPlaceItemSnapsToTheNearestOtherCorner` and
  `testPlaceItemPrefersTheOriginOverADistantCorner` still pass unchanged.

### MAD's document fixtures shared one store across test runs

- **Status:** Fixed (tests); the underlying name-keying noted below
- **Where:** `MAD/MADTests/MADOperationCreateDocument*Tests.m`,
  `MADOperationDocumentCloseDocumentTests.m`, `MADOperationDeleteFileTests.m`,
  `MADDocumentTests.m` -- fixtures created documents with fixed names
  (`add-connection.mad`, `first-time.mad`, `open.mad`, ...).
- **Behavior:** a document's guts -- and the store inside them -- resolve to
  `<home>/tmp/<name>.mada` (`MADURLFactory
  +newURLDocumentArchiveForFileURL:extension:`), which the device shares and
  keeps between runs; the fixture's unique temp directory never enters the
  path.  So the second run of the suite opened the first run's store and
  `insertObjectForEntity:@"RptqDocument" identifier:1` threw "already in the
  graph".  Measured 2026-10-10: three such failures on the second run of the
  merged suite, a different single failure on the third (after clearing only
  two leftovers), none on the first.
- **Now:** each fixture document's name carries its fixture directory's UUID,
  so every fixture resolves to a fresh store; reopen flows reuse the one URL
  and still find what the first document wrote.
- **Noted (product level, not changed here):** two documents with the same
  file name in different folders resolve to the same guts directory while
  open.  The import path guards against duplicates
  (`MADURLFactory +newURLWithUniqueFilenameForURL:`), which is why this is
  recorded rather than worked around in the product.
- **Locked down by:** two consecutive MAD scheme runs, 547/547 each, with the
  old leftovers still on the simulator.

### The store's colour columns have no reader, and the model's colour properties have no column
- **Status:** Fixed 2026-10-21.
- **Where:** `MAD/Source/rptq/store/MADStoreSchema.m:496-503` (the columns),
  `MAD/Source/rptq/autogen/RptqDocumentElement.h:30-31` (`backgroundColor`,
  `foregroundColor` as `UIColor *`), `MAD/Source/rptq/store/RptqObject.m:63-92`
  (`-valueForUndefinedKey:`: exact name only), `MAD/Source/rptq/RptqDocumentElementBarcode+Extras.m:89-90`
  (the one writer).
- **Behavior:** The portable store gives every element eight colour columns --
  `backgroundColorR/G/B/A` and the same four for `foregroundColor` -- but the model's
  properties are `backgroundColor` / `foregroundColor`, and nothing maps the one to the
  other.  `RptqDocumentElement -backgroundColor` asks for an attribute of that exact
  name, finds none, finds no such relationship, and falls through to
  `NSObject -valueForUndefinedKey:`, which raises `NSUnknownKeyException`.  The one
  caller that writes a colour (`RptqDocumentElementBarcode+Extras.m:89-90`) looks like
  it would raise the same way; it is on the barcode creation path, which is off the
  headless build and untested on Apple.  The converter that writes the four columns
  (`MADDesigner/Source/MADStoreLegacy/MADStoreConverter.m:66-85, 111`) is the only code
  that touches them at all.
- **Why it matters:** A colour set on an element is not readable back, and the same
  document cannot paint it.  The HTML facsimile and the PDF are monochrome for this
  reason (both record it in their headers): the walk has no colour to give them.  The
  banner is only the first casualty -- any element styling that is a colour has the
  same hole.
- **Why it is not fixed here:** the mapping is a store-layer decision, not a format's.
  Reading needs four reals to become a colour -- a `UIColor` on Apple, and something
  portable for Linux, which has no `UIColor` -- and writing needs the reverse.  That is
  the same shape as the `MADCurrencyFormatter` locale question and belongs with the
  store, not with an exporter.
- **Test:** none; there is no reader to characterize.
- **Now:** `RptqObject` maps the two model properties through the four RGBA columns in
  both directions.  The getter assembles a `UIColor` on Apple (an `NSArray` of the four
  component `NSNumber`s off Apple, where there is no `UIColor`), and answers nil when
  all four columns are absent.  The setter decomposes the colour -- converting to sRGB
  when UIKit cannot describe it in RGB, as the converter does -- writes the four
  columns and dirties the row once; nil clears them.  The schema columns are unchanged.
  Pinned by `MADTests/RptqDocumentElementBarcodeTests
  testFactoryWritesAndReadsTheElementColours`, which creates a barcode element through
  `+barcodeWithMtBarcode:...` (the former crash site) and reads both colours back.

### `RptqStoreContext -setRelationship:value:onObject:` does not unlink old inverse targets when replacing or clearing a relationship
- **Status:** Fixed (2026-11-28, commit `90d11b5de`)
- **Where:** `MAD/Source/rptq/store/RptqStoreContext.m:335-440`
- **Behavior:** Two related omissions in `-setRelationship:value:onObject:`:
  1. In the to-one branch (`!relationship.isToMany`, `:324-342`), when `value` is `nil`
     (`targetIdentifier == 0`), the method clears the forward reference on `object` and
     returns early at `:328` without removing `object.identifier` from the previous
     target's inverse collection (or clearing its inverse to-one reference) and without
     marking the previous target dirty.  Similarly, when `value` is replaced with a new
     target (`object.inSectionRow = newRow`), `object.identifier` is appended to the new
     target's inverse collection (`newRow.hasObjects`) without being removed from the
     old target's inverse collection (`oldRow.hasObjects`).
  2. In the to-many branch (`relationship.isToMany`, `:344-362`), replacing a collection
     updates the inverse reference on the new members but never clears the inverse
     reference on members removed from the collection.
- **Why it matters:** Moving an `RptqDocumentElement` between sections via
  `element.inSectionRow = targetRow` alone (or deleting it via
  `element.inSectionRow = nil`) leaves the element in the old `RptqDocumentSectionRows`'s
  `hasObjects` collection, causing the element to appear in both sections (or remain in
  its old section after deletion) until the caller explicitly removes it from
  `oldRow.hasObjects` via `-removeHasObjectsObject:`.
- **Design context (2026-11-28):** the "an element must live in a section" rule is a
  drag-and-drop / UI invariant, not a reason for the store to keep two. The workaround
  exists because a dropped-outside element must go somewhere rather than disappear; the
  store should still maintain one inverse correctly. Fix the store method to unlink the
  old target on replace and clear (to-one and to-many), while the drop handler keeps
  enforcing "somewhere" -- snap back to the old section or the nearest valid target until
  a new one is chosen. That preserves the behaviour the workaround was written for and
  removes the duplicate membership.
- **Fix (2026-11-28):** `-setRelationship:` now records the previous target (to-one) or
  collection (to-many) before mutating, unlinks the old target's inverse on to-one
  replace and clear and on to-many replace, and marks the old target dirty so the unlink
  is saved. The drag-and-drop "must live somewhere" policy is unchanged; the caller's
  manual `-removeHasObjectsObject:` remains harmless.
- **Test:** `RptqStoreContextTests testReplacingAToOneRelationshipUnlinksTheOldTarget`,
  `testClearingAToOneRelationshipUnlinksTheOldTarget`,
  `testReplacingAToManyRelationshipUnlinksRemovedMembers`, and
  `testRemovingAMemberFromAToManyRelationshipUnlinksIt`.

### BUG-001 — Cairo PDF image drawing scales image pixels by the frame size instead of contain-fit
- **Component:** MAD / Cairo PDF exporter
- **Status:** Fixed 2026-12-17 (merged PR #119; merge commit `6ba0385f5`, reviewed head `5c742ad4e`; merged tree matches the reviewed head)
- **Where:** `MAD/Source/MADReportExporterPDFCairo.m -drawImageData:frame:cr:` (lines 742-755), called for static images and barcodes.
- **Evidence:** The code computes `scale = fmin(frameWidth / imageWidth, frameHeight / imageHeight)` and `drawnWidth`/`drawnHeight`, but then calls `cairo_scale(cr, drawnWidth, drawnHeight)` while painting a pixel-sized image surface rather than scaling a unit square. A 64x64 image in a 20x20 frame gets `drawnWidth = drawnHeight = 20` and paints a 1280x1280 image clipped by the page. `scripts/bench/image_workload.py` rejects the clean baseline's PDF geometry with this result; `Linux/Tests/MADPDFExportTests.m testThePDFCarriesTheBarcodeAndThePictureAsImages` only checks XObject pixel dimensions, so it misses the defect.
- **Impact:** Cairo PDF exports (Linux/Windows headless PDF) silently draw images and barcodes at the wrong size, clipping them and corrupting report layout while reporting success.
- **Next decision / missing proof:** Merge the reviewed PR #119 correction, which uses the shared contain-fit helper with uniform `cairo_scale(cr, scale, scale)` and pins real barcode and picture matrices. After the target revision contains the fix and tests, move this entry to `BUGS_FIXED.md` with the merged commit and test names; do not mark it fixed before merge.
- **Now:** The merged Cairo exporter uses the shared contain-fit helper (`-drawImageSurface:pixelWidth:pixelHeight:frame:cr:`): uniform `cairo_scale(cr, scale, scale)` on both axes plus centered translation, used for static images and barcodes. Merged source hash on `origin/master` `6ba0385f5` matches reviewed head `5c742ad4e`.
- **Test:** `Linux/Tests/MADPDFExportTests.m testThePDFCarriesTheBarcodeAndThePictureAsImages` pins the real 224×96 barcode at 112×48 centered in its 160×48 frame and the 1×1 picture at 64×64 centered in 96×64 for every walked placement; full Linux suite 135/135, `MADPDFExportTests` 6 tests/1,480 checks.
- **Commit:** `6ba0385f5583fa0176f0e854cfdf82a75b75e93b` (merge of PR #119; correction `d201ff5fb54f9a2bd4c9e54e2f7e84ee6d42b606`).

### BUG-002 — Apple byte-consuming exports omit static images because renderedImageData returns nil
- **Component:** MAD / image elements / Apple exporters
- **Status:** Fixed 2026-12-17 (merged PR #119; merge commit `6ba0385f5`, reviewed head `5c742ad4e`; merged tree matches the reviewed head)
- **Where:** `MAD/Source/MADPrintPageElement.m -renderedImageData` (lines 186-195), `MAD/Source/MADReportLineRepresentation.m -imageData`, `MAD/Source/MADReportExporterHTML.m -appendLine:toHTML:` and `MAD/Source/MADReportExporterJSONReport.m -appendLineToJSON:line:`.
- **Evidence:** On `__APPLE__`, `MADPrintPageElementImage -renderedImageData` unconditionally returns `nil`; the line representation therefore exposes no image bytes, so HTML/html-flow embed no data URI and json-report emits no image token even when the element has a decoded picture. The existing Apple test `testInvalidImageBytesReadAsNoImage` checks `reference.image`, not the byte-consumer path.
- **Impact:** Reports with images exported from Apple apps to HTML or json-report silently lose their image content while still reporting a successful export; byte outputs differ between Apple and headless platforms.
- **Next decision / missing proof:** Merge PR #119, which exposes validated original PNG bytes on every platform (`resource.encodedData`) and covers HTML/json-report on Apple. After the target revision supports and tests it, move this entry to `BUGS_FIXED.md` with the merged commit and tests.
- **Now:** Merged `MADPrintPageElementImage -renderedImageData` returns `self.staticImageResource.encodedData` on every platform: validated original PNG bytes, while Apple native drawing still uses the decoded native image. iPhone simulator full suite and macOS focused tests passed at the reviewed head; merged tree `6ba0385f5` matches `5c742ad4e`.
- **Test:** `MAD/MADTests/MADDocumentObjectDataReferenceImageTests.m testValidatedOriginalPNGBytesAreExposedToBytesConsumers`; `MAD/MADTests/MADReportExporterTests.m testElementBaselineImageDrawPlacement` asserts Apple HTML data URIs and json-report image tokens; Linux `MADReportExporterTests.m testElementBaselineImagesReusePlacementAndMissingControl` and `testImageMixedSectionsOverlapTransparencyAndPages` cover the same byte/export seams on headless.
- **Commit:** `6ba0385f5583fa0176f0e854cfdf82a75b75e93b` (merge of PR #119; implementation `acbfee979a092dacef8b0662b4229376c93dd742` and `d201ff5fb54f9a2bd4c9e54e2f7e84ee6d42b606`).

### BUG-003 — Malformed present static-image bytes silently degrade instead of failing explicitly
- **Component:** MAD / image elements / Cairo PDF and Apple image decoding
- **Status:** Fixed 2026-12-17 (merged PR #119; merge commit `6ba0385f5`, reviewed head `5c742ad4e`; merged tree matches the reviewed head)
- **Where:** `MAD/Source/MADPrintPageElement.m -initWithDefinition:` and `-renderedImageData` (171-195), `MAD/Source/MADReportExporterPDFCairo.m -drawImageData:frame:cr:` (718-733, silent return after decode failure), and `MAD/MADTests/MADDocumentObjectDataReferenceImageTests.m testInvalidImageBytesReadAsNoImage` (218-228).
- **Evidence:** Present non-PNG or corrupt bytes are accepted through the element and byte path without structural validation; Cairo's `drawImageData:` destroys a failed surface and returns void, so a present but undecodable image produces a successful PDF with no image. On Apple, `UIImage imageWithData:` returns nil and the existing characterization test pins `reference.image == nil` for `"not a PNG image"`, making a malformed present value indistinguishable from an intentional blank placeholder.
- **Impact:** Corrupt/truncated/unsupported image data can silently disappear from rendered output or produce broken byte exports; export succeeds with no structured error or element/page context, so users cannot tell a malformed image from a blank placeholder.
- **Next decision / missing proof:** Merge PR #119's structural/PNG validation, explicit placeholder-versus-malformed errors (`MADImageResourceErrorDomain`), page element error wrapping and malformed/truncated tests; its corrected branch also adds structured failure for a missing required Cairo surface. After merge, move this entry to `BUGS_FIXED.md` with the merged commit and tests. Preserve intentional nil/zero-length placeholders blank.
- **Now:** Merged `MADInspectPNGData` and platform decoders reject non-PNG, malformed, truncated, CRC-corrupt, unsupported and unsafe-dimension present data with `MADImageResourceErrorDomain` wrapped in `MADReportRenderErrorDomain`/`MADReportRenderErrorPageBuildFailed` with element identifier, page index and operation `image`; nil/zero-length bytes remain intentional blank placeholders. A present static resource with a missing Cairo surface fails with structured `ResourceUnavailable` rather than exporting a blank, preserving destination and reviewed generation. The reviewed correction also removed alias retention and the production diagnostics writer; merged tree `6ba0385f5` matches `5c742ad4e`.
- **Test:** `Linux/Tests/MADImageElementTests.m testInvalidTruncatedAndCorruptImagesFailExplicitly`, `testImagePlaceholdersAreBlankWithoutError`, `testResourceStoreDoesNotRetainEqualSourceAliases`, `testResourceStoreDoesNotWriteEnvironmentDiagnostics`; `Linux/Tests/MADReportExporterTests.m testPDFMissingCairoSurfaceFailsStructuredAndPreservesDestination`, `testImageDecodeFailureAfterGoodRowsPreservesDestination`; `MAD/MADTests/MADDocumentObjectDataReferenceImageTests.m testPlaceholderAndMalformedImagesOnApple`.
- **Commit:** `6ba0385f5583fa0176f0e854cfdf82a75b75e93b` (merge of PR #119; implementation `acbfee979a092dacef8b0662b4229376c93dd742` and `d201ff5fb54f9a2bd4c9e54e2f7e84ee6d42b606`).

### BUG-006 — SIGINT during a Cairo PDF export leaves a `.mad-pdf-*.part` staging file
- **Component:** MAD / Cairo PDF exporter / process cancellation
- **Status:** Fixed (merged in PR #121, merge commit `d2112ee79`; verified present at base `36e0b2612`)
- **Where:** `MAD/Source/MADReportExporterPDFCairo.m` (`MADReportPDFStagingPath`, staging write and cleanup), `MAD/Source/MADReportExporting.h` / `MADReportExportWriter.m` (`MADReportExportCancellation`, `MADReportExportErrorCancelled`), `CLI/Source/Commands/MADCLIReportCommands.m` (`MADCLIExportSignalMonitor`, `MADCLIExportSignalState`, `MADCLIReraiseExportInterrupt`), and the Apple/HTML/JSON/CSV/text exporters sharing the writer boundary.
- **Evidence:** Process-level sentinel check against the merged production Linux binary (long rotating PDF export, `SIGINT` sent during export): the export process terminated and left a `.mad-pdf-<uuid>.part` staging file in the destination directory; the existing destination sentinel remained byte-identical. On `feat/mad-elements-3e2b`, cooperative cancellation is polled before staging creation, per PDF page and immediately before the atomic rename. The CLI installs `SIGINT`/`SIGTERM` GCD dispatch sources on a serial queue whose handlers retain operation-owned `MADCLIExportSignalState` (not a stack pointer); delivery runs on the dispatch queue, never in raw signal context, and records the first signal/cancels the token without file I/O. `MADCLIExportSignalMonitor` enters a `dispatch_group` before resuming each source, leaves it from the source cancel handler, and on every exit path drains submitted handlers, restores the previous dispositions, drains again, cancels both sources, waits for the completion group off the signal queue, and reads the recorded signal. Failed source creation restores the previous disposition so SIGINT/SIGTERM are not swallowed. Before the publish rename, cancellation removes only this operation's staging path and leaves the destination untouched; once the rename commits, the complete destination remains and the observed signal is still re-raised. Regression coverage: `Linux/Tests/MADPDFExportTests.m`, `CLI/Tests/run-export-interrupt-tests.py` (29 checks), `CLI/Tests/run-concurrent-export-tests.py` (17 checks), and `CLI/Tests/run-signal-lifetime-tests.py` (28 checks on the opt-in build: deterministic delayed SIGINT/SIGTERM handlers proving handler state outlives export completion with commit-won complete output and signal death, SIGTERM near staging cancellation preserving the sentinel/staging/retry, repeated delivery, post-commit teardown delivery for SIGINT/SIGTERM with complete output, startup delivery not swallowed, failed source-creation hooks restoring dispositions, ordinary export with hooks unavailable, source guard, exclusive marker and outside-temp refusal). Destination bytes, reviewed generation and unrelated similarly named files are asserted unchanged on cancellation, failure, retry and success. Final corrective pass (`098ef8de6`): `finish` no longer calls `dispatch_source_get_data` outside its event handler (already undefined by libdispatch `source.h`); handlers alone record delivery, teardown drains submitted handlers before and after restoring dispositions and cancels/waits off the signal queue, so late signals either reach the handler and re-raise or terminate under the restored disposition; post-commit delivery still leaves complete committed output and is never treated as rollback. All four signal test hooks plus formatter/array-cache injection seams are compiled only under opt-in `MAD_TEST_HOOKS`; the marker hook exclusive-creates inside `TMPDIR` and preserves existing paths. Review follow-up: `finish` blocks SIGINT/SIGTERM across disposition restoration and cancellation and records any pending signal before unblocking; the source-failure helper is compiled only under `MAD_TEST_HOOKS`; marker containment resolves real paths and rejects symlink escapes. Production verification (`run-signal-production-tests.py`, 17 checks on Linux and macOS) proves the hooks inert with pre-existing/absent markers, normal and interrupted exports, delay/teardown/source-failure variables, real post-commit teardown stress, source guard and strings/symbol checks; the opt-in build (`run-signal-lifetime-tests.py`, 30 checks on Linux and macOS, run through `run-instrumented-hook-tests.sh`) exercises every injection including the blocked ownership-transition window, symlink containment and marker preservation.
- **Commit:** `098ef8de6eec081c4992cfe15b6c169a6e2824f9` (merged in PR #121)
- **Test:** `CLI/Tests/run-signal-production-tests.py` (17), `CLI/Tests/run-signal-lifetime-tests.py` (28), `CLI/Tests/run-export-interrupt-tests.py` (29), `CLI/Tests/run-concurrent-export-tests.py` (17)
- **Impact:** An interrupted long export previously could leave a stale hidden staging file beside the destination until manually removed; the documented destination stayed protected. Cooperative cancellation now unwinds through the normal failure path and removes only the operation's owned staging path; the lifetime fix removes the risk that an in-flight handler accesses stack storage after export teardown. `SIGKILL`, power loss and other backends/platforms not sharing the changed code remain outside this claim (stale files are still never cleaned up by wildcard).
- **Next decision / missing proof:** Reconciled after merge of PR #121; no additional product decision is required for the cooperative cancellation boundary. Linux ASan was unavailable in the phase-b image (missing `libclang_rt.asan_static-aarch64.a`) and no debugger is installed; macOS signal tests are run through the native CLI scripts. See the [Stage 3E.2B implementation record](../design/MAD_ELEMENTS_AND_EXTENSIONS.md#stage-3e2b-implemented-elements-cancellation-and-payload-policy).

### BUG-009 — Concurrent cached exports of the same document crash or fail intermittently
- **Component:** MAD / report formatter transient layout cache during concurrent cached exports
- **Status:** Fixed (merged in PR #121, merge commit `d2112ee79`; verified present at base `36e0b2612`)
- **Where:** `MAD/Source/MADReportFormatter.m` (`MADReportFormatterScratchCache`, `discardScratchCaches`), `MAD/Source/MADReportPageBuilder.m` (`prepareDocumentForRender`), `CLI/Source/Commands/MADCLIReportCommands.m` (export cleanup), `CLI/Source/MADCLIServe.m` (serve cleanup), and checked-in regression `CLI/Tests/run-concurrent-export-tests.py` (registered in `Linux/verify-cli.sh`).
- **Evidence:** Original pre-fix Release binary `997ca89a…` (actual `a86ab311d` product source) on a disposable refreshed fixture in one shared work directory/home/cache, serial oracle checked first and stable: 6 simultaneous processes × 15 rounds of same-document cached HTML export produced 82/90 successes, 6 `SIGSEGV` (`-11`, stderr stopping after `MADDataTableFast logging initialized`) and 2 exit-2 failures (`database is locked` / `MADArrayCaching addObject:` assertion). A separate-document control (six separate refreshed copies in the same work directory/home, each with its own serial oracle) produced 90/90 successes with overlap peak 6 in all 15 rounds on that same pre-fix binary, isolating the fault to per-document shared state rather than the shared result store/publication. Root cause: `MADReportPageBuilder prepareDocumentForRender` sets `reportFormatter.didRefresh = YES`, so every cached export reformats and wrote page-layout/page-index SQLite cache files (`*ih*.madac` / `*lh*.madac`) into the document's shared `cachedFilesDirectory`; concurrent processes opened and bulk-rewrote those same SQLite files into lock/assertion failures and crashes. Persistent `.maddb` result caches, receipts, publication locks and generation pins were not conflicting and remain shared read-only where appropriate. Fix: formatters with a render/preview `overrideIdentifier` use an operation-scoped `0700` temporary `MADReportFormatterScratchCache` directory; `prepareDocumentForRender` discards prior scratch, starts a new layout scratch and restores the caller's override namespace; CLI export and `mad serve` export discard scratch at operation end; `dealloc`/`atexit` registry retries deferred removal. Final review-fixed Release `3321d143…`: 90/90 same-document HTML results match the serial oracle (0 signals, 0 lock errors, 0 other/timeout/wrong output, overlap peak 6 in all 15 rounds); separate-document control 90/90 stable; checked-in regression `run-concurrent-export-tests.py` 17/0 covers synchronized same-document SIGINT cancellation with surviving exact PDF, six concurrent PDFs, pinned-generation reader during competing publication (exact reviewed bytes or explicit `E_GENERATION` refusal, never mixed rows), `0700` active scratch directories and no staging/scratch leftovers. No global serialization, report copy, silent refresh, whole-export retry, relaxed verification or unbounded wait is used. Final corrective pass (`098ef8de6`): `loadLayoutAndIndexesFromCache` now requires the private operation scratch or a structured `renderError` (`MADReportRenderErrorScratchUnavailable` / `MADReportRenderErrorCacheInitializationFailed`) before any shared cache initialization; it never falls back to `self.cachedDelegate` when `overrideIdentifier` is set. `MADArrayCaching initializeDatabaseWithError:` reports open/schema/statement failures; `MADReportPageBuilder`, PDF/HTML/html-flow/json-report exporters, `mad serve`, `MADActivityItemProviderPdf` and paper reformat propagate the failure instead of zero-page success; failure discards or retains deferred scratch ownership for retry. Review follow-up: `MADArrayCaching` schema/statement initialization no longer asserts on failure (returns NO with error), `finalizeDatabase` closes its handle so scratch removal succeeds on Windows, `loadFromCache:` returns BOOL for the viewer caller, and the UIKit preview provider checks both local and document formatter render errors. `run-scratch-failure-tests.py` proves 26 production checks on Linux/macOS (unusable/missing temp, shared `.madac`/destination/unrelated untouched, concurrent healthy sibling, pinned generation, interruption, serve failure/retry) and 58 opt-in checks on Linux including injected scratch-directory, index, layout, both-database and exception failures, deferred removal, serve retry and clean retry.
- **Commit:** `098ef8de6eec081c4992cfe15b6c169a6e2824f9` (merged in PR #121)
- **Test:** `CLI/Tests/run-scratch-failure-tests.py` (26 production / 58 opt-in), `CLI/Tests/run-concurrent-export-tests.py` (17), Apple `testOverrideIdentifierUsesPrivateScratchAndNeverSharedCache`, `testArrayCachingInitializationFailureReportsErrorWithoutHandle`
- **Impact:** Concurrent cached exports of one document no longer race on transient `.madac` layout scratch; persistent publications remain coherent and exact. The fix is present at base `36e0b2612` after the PR #121 merge. `SIGKILL`/power-loss scratch cleanup is not claimed.
- **Next decision / missing proof:** Reconciled after merge of PR #121; no further product decision required for the proven shared-layout-cache race. Resource-failure behavior now fails structurally rather than falling back to the shared cache; acquisition-vs-decode limits for selected BLOB values remain recorded as open follow-up `DEBT-005`. Linux ASan/backtrace was unavailable in the phase-b image (missing ARM ASan runtime, no debugger), so crash evidence is from captured signal/return codes and stderr.


### BUG-014 — Apple print path swallows report render errors
- **Component:** MAD print page renderer / iOS print dialog error reporting
- **Status:** Fixed (merged PR #123; verified present at base `9f5a887b9a2db48339014a47cce067028ee9a268`)
- **Where:** `MAD/Source/MADPrintPageRenderer.m` (`-drawPageAtIndex:inRect:withTransparentBackground:error:`, void `-drawPageAtIndex:inRect:withTransparentBackground:`, and the `UIPrintPageRenderer` override `-drawPageAtIndex:(NSInteger)index inRect:`), `MADDesigner/Source/MADViewerController+PrintingAndExport.m` (`-showPrintDialog`).
- **Evidence:** The error-returning renderer path exists (`-drawPageAtIndex:inRect:withTransparentBackground:error:` returns NO on context/build failure and `MADReportExporterPDF` uses it), but UIKit printing calls the `UIPrintPageRenderer` override `-drawPageAtIndex:(NSInteger)index inRect:`, which forwards to the void `-drawPageAtIndex:inRect:withTransparentBackground:` that only calls `os_log_error` and returns. `-showPrintDialog` installs `MADPrintPageRenderer` on `UIPrintInteractionController` and its completion handler declares `NSError *__unused error`, only restoring the page slider and tab bar; no renderer/delegate error is surfaced or used to cancel/alert. A page-build or element failure during print preview/printing can therefore leave a partially drawn/blank page with no user-visible error.
- **Reproducer (source-level):** Present `MADPrintPageRenderer` through `UIPrintInteractionController` as `-showPrintDialog` does; a failing page build takes the void bridge and completion handler discards `error`. No runtime execution was performed for this record.
- **Impact:** Users cannot see or act on print failures; the error-returning renderer contract used by PDF export is lost on the UIKit print path. Printer output may differ silently from the reviewed PDF/export.
- **Next decision / missing proof:** Decide how the print path reports failure (renderer delegate/state observed by `showPrintDialog`, alert/cancel, or disabling print when renderError is populated), and add a test with a failing element/page; no fix is authorized by this record.
- **Now:** Fixed in merged PR #123: the print path routes renderer errors through the print dialog instead of swallowing them; the fix and its regression coverage are present at base `9f5a887b9a2db48339014a47cce067028ee9a268`.
- **Test:** `CLI/Tests/run-element-integrity-tests.py`, `MAD/MADTests/MADPrintPageRendererTests.m`, Linux/Windows `MADPrintPageRendererTests`
- **Commit:** PR #123 merged at `9f5a887b9a2db48339014a47cce067028ee9a268`; fix implementation `40be2c74a6c947d0b0e8a27c69f9b72e14ba9027`.

### BUG-017 — Incremental store writes omit a cleared to-one relationship
- **Component:** MAD store incremental write / relationship persistence
- **Status:** Fixed (merged PR #123; verified present at base `9f5a887b9a2db48339014a47cce067028ee9a268`)
- **Where:** `MAD/Source/rptq/store/MADStore.m` (`-writeRowForObject:error:`), `Linux/Tests/RptqStoreContextTests.m`, `MAD/MADTests/RptqStoreContextTests.m`, `Windows/Engine/Tests/RptqStoreContextTests.m`.
- **Evidence:** Before this branch, the owning-foreign-key loop in `-writeRowForObject:error:` skipped relationships whose `referenceForName:` was nil, so the incremental UPSERT statement omitted that column entirely. An existing row whose relationship was cleared therefore kept its previous target when the graph was saved incrementally, even though the in-memory object had no relationship; the full-rewrite path did not have this defect. The new test `testClearingAToOneRelationshipIsWrittenIncrementally` (Linux, Apple, Windows) sets then clears an owning to-one relationship across incremental saves. The candidate write always includes the foreign-key column and binds `[NSNull null]` when the target is nil.
- **Reproducer:** In a store graph, set an owning to-one relationship on an object, save incrementally, clear the relationship, save incrementally, and reopen the store; the pre-fix store retains the old foreign-key value. Observed while exercising duplicate/remove/undo relationship clearing for aggregate inputs and field image/barcode bindings (`BUG-013`, `BUG-015`, `BUG-016`).
- **Impact:** Clearing or replacing a relationship in an incremental save could silently resurrect the old binding after save and reopen, corrupting authored element definitions (for example leaving an aggregate bound to a stale field or formula, or retaining an image/barcode reference).
- **Next decision / missing proof:** Candidate fix is on `feat/mad-element-integrity-refresh-lab`; pending PR review/merge. No further product decision is required for the incremental UPSERT omission.
- **Now:** Fixed in merged PR #123: incremental writes include the cleared owning to-one column and bind SQL NULL; the fix and regression coverage are present at base `9f5a887b9a2db48339014a47cce067028ee9a268`.
- **Test:** `RptqStoreContextTests.m` (`testClearingAToOneRelationshipIsWrittenIncrementally`, Linux/Apple/Windows), `CLI/Tests/run-element-integrity-tests.py`
- **Commit:** PR #123 merged at `9f5a887b9a2db48339014a47cce067028ee9a268`; fix implementation `40be2c74a6c947d0b0e8a27c69f9b72e14ba9027`.



### BUG-051 — Revision-5 MADQL document schema writes exact Decimal fields as Number and renderer/aggregates lose final digits
- **Component:** MADQL document authoring schema, report value resolution and aggregate formatting
- **Status:** Fixed (verified on PR head `23e93f1ad11a9ba42b71b7eb606e0608003347a2`; pending merge)
- **Where:** revision-5 `madql save` document schema emission; `RptqDocumentElement+Extras.m` / report aggregate SQL selecting formatting/aggregate path from the document schema field type; compare cache receipt `MADDataTypeDecimal` in `generation.json`.
- **Reproducer:** A `ledger` table with `TEXT MAD_DECIMAL(18,4)` amount (`12345678901234.5678`) and ordinary/modern layout: ordinary classic document schema type `Decimal` renders detail `…5678`, South total `12345678901243.9478`, report `12345678901271.2483`; a saved revision-5 MADQL document writes document schema field type `Number` while its cache receipt records `MADDataTypeDecimal` and `mad result`/CSV remain exact `…5678`. The modern report renders detail `12345678901234.5664`, South total `…9473`, report `…2461`. Mac Viewer of the modern document shows `.9473`; the same report's machine export/CSV is exact. Stage 3E.3A evidence package: `out/ordinary_ledger_grouped.mad`, `out/modern_ledger_grouped.mad`, `out/ledger-render-summary.json`, `out/cache/`, `native/screenshots/mac-viewer-modern-ledger.png`, `REPORT.md` §3.
- **Impact:** Printed, on-screen and rendered exports of a modern exact-decimal report differ from its verified result and from the ordinary document; financial totals lose final digits silently while machine exports appear correct.
- **Next decision / missing proof:** Owner decides the schema-kind canonicalization and rendering contract in `DESIGN-008`; preserve exact decimals on all render/aggregate paths without changing legacy document display until approved. Add a regression matrix using the independent ledger oracle before implementation. Related: `DESIGN-003`, `DESIGN-008`.
- **Now:** Fixed on the PR head: revision-5 authoring/persistence maps exact numeric kinds to `MADDataTypeDecimal`; value resolution promotes only schema `Number` fields whose materialized result column proves `Decimal`, preserving approximate `Number` otherwise without rewriting saved bytes or promoting receipts, and exact currency formatting inserts canonical scaled digits into a locale-derived template. The independent ledger suite verifies `12345678901234.5678`, South subtotal `12345678901243.9478` and grand total `12345678901271.2483` across typed result, CSV, rendered HTML/PDF/page content, ordinary and revision-5 documents, offline reopen, negative/scale/NULL/overflow cases and combined folded-group high precision; Apple and GNUstep formatting tests cover exact currency and metadata proof.
- **Test:** `MAD/MADTests/MADDocumentObjectDataReferenceLabelDynamicTests.m`, `MAD/MADTests/MADDocumentObjectDataReferenceAggregateTests.m`, `MAD/MADTests/MADDocumentTests.m` and Linux/Windows `MADDocumentObjectDataReference*Tests.m`; `CLI/Tests/run-data-integrity-3e3b-tests.py` (macOS 81 passed 0 skipped; Linux 79 passed 2 skipped where `pdftotext`/Node are absent). Apple MAD suite 974 passed 0 skipped.
- **Commit:** `23e93f1ad11a9ba42b71b7eb606e0608003347a2` (PR head code commit).

### BUG-052 — Report JSON and serve node-result lose exact decimals/64-bit integers and crash on binary values
- **Component:** Report JSON exporter, `mad serve` node-result JSON writer, JS/.NET/WPF consumers
- **Status:** Fixed (verified on PR head `a48d1da2eb461690ffcb5625fc2295b23a8a9776`; pending merge)
- **Where:** `MADReportExporterJSONReport.m` bare numeric emission; `CLI/Source/MADCLIServe.m` node-result JSON conversion (decimal through `double`, `NSData` passed to `JSONSerialization`); `Windows/App/.../MadReport.cs` and `NodeResult.cs` `ConvertValue` (`JsonValueKind.Number => GetDecimal()`).
- **Reproducer:** `exact_values` fixture via `mad run`/`mad result --format json` preserves exact decimals and `i64` values as strings and binary as base64. Report `export --format json` writes exact decimals and `9223372036854775807` as bare JSON numbers; JavaScript `JSON.parse` yields `9223372036854776000`, `9007199254740992`, `1.2345678901234569e+27` and `12345678901234.568`. `mad serve` node-result without blob yields the same two double losses for `dec_38_10`/`dec_18_4`; with a binary column the whole response fails with `engine error: Invalid type in JSON write (_NSInlineData)`. WPF-mirroring `ConvertValue` parses export `dec_38_10` to `1234567890123456789012345678.1` and serve values to `1234567890123456900000000000`/`12345678901234.568`. Stage 3E.3A evidence: `out/serve-exact-probe.json`, `out/serve-exact-noblob.json`, `out/javascript-json-parse-probe.txt`, `windows/ParseProbe.cs`, `REPORT.md` §5.
- **Impact:** Consumers of report/serve JSON can silently receive rounded or truncated financial values or unsafe integers; a binary field makes the entire serve result unreadable; WPF displays a different value than the engine has.
- **Next decision / missing proof:** Owner decides the versioned export/serve JSON contract (exact decimals and unsafe integers as typed strings/objects, base64 binary, preserve v1 bytes) in `DESIGN-008`/`DESIGN-003`, and updates all consumers with negative tests. Related: `DESIGN-003`, `DESIGN-008`.
- **Now:** Fixed on the PR head: capability-negotiated exact report export (`--exact` / serve `export` with `exact: true` for `json` and `json-report`) emits `mad.report/2` with per-column `encoding` metadata, canonical decimal strings, safe numbers or quoted unsafe integers, base64 binary and explicit string text without reinterpreting numeric-looking text; legacy `mad.report/1` bytes are unchanged. `engine-info` advertises `exact-values`; exact `node-result` adds `valueEncoding: "exact"` and column encodings, while legacy node-result with binary refuses explicitly rather than emitting malformed JSON. The production .NET/WPF client negotiates the capability, verifies exact responses, decodes `decimal-string` to `ExactDecimal` with exact comparison/sorting for the grid, and rejects malformed or unsupported payloads without silent downgrade. Round trips cover `9007199254740993`, int64 extrema, the 38-digit decimal, the ledger fixture, embedded NUL, empty/NULL binary and text, false/zero and pinned generations; a JavaScript consumer and .NET tests pass.
- **Review follow-up:** The exact transport contract was tightened to the contiguous safe-integer range ±9007199254740991 (quoting ±2^53, `INT64_MIN/MAX` and larger values); exact report/node-result consumers reject duplicate/missing columns or row members, type/encoding mismatches, malformed canonical decimal/base64/number encodings and row-count mismatches; `ExactDecimal` equality/ordering/hash normalize all accepted spellings and scales; legacy `mad.report/1` numeric decoding keeps `System.Decimal` only when value and scale are faithfully representable and otherwise preserves the raw token as `ExactDecimal` (it cannot recover digits lost before an older engine serialized JSON). The production client maps malformed protocol lines (including the pinned Windows CI engine `f645c14d` malformed legacy binary node-result) to a payload-free structured `MadEngineException` while consuming the bad line and retaining session usability, and verifies a bounded prefix (`mad.report/2`) for exact `path` exports. Tests cover both pinned and freshly built Windows engines, candidate and baseline iOS/CLI/cross-platform behavior.
- **Test:** `MAD/MADTests/MADReportExporterTests.m`; `CLI/Tests/run-data-integrity-3e3b-tests.py`, `OutputWriterTests.m`; `Windows/App/Mad.Designer.Windows.Tests/ExactValueTests.cs`, `ExactEngineTests.cs`, `CompositionAcceptanceTests.cs`, `SmokeTests.cs`; `Windows/Client/Mad.Client.Tests/MadEngineClientTests.cs`; full Windows solution passed against both the candidate engine and the pinned CI engine (client plus exact/pinned compatibility tests).
- **Commit:** `a48d1da2eb461690ffcb5625fc2295b23a8a9776` (original PR head code commit); review-correction commits on the same PR branch follow the exact-transport review.

### BUG-053 — Group-scoped aggregate and group-key lookups use SQLite binary equality instead of the report group collation
- **Component:** MAD report group-scoped aggregates/lookups and cache predicates (`MADDataTableFast -whereClauseForGroupKeys:`, `MADQueryCacheAggregateFunction`, `MADQuerySelectItemsForGroup`)
- **Status:** Fixed (verified on PR head `8213a06016fd1ee4c7f7c4ee2c013ab011061bf3`; pending merge)
- **Where:** `MADSqlite3/Source/MADDataTableFast.m` (`-whereClauseForGroupKeys:` constructs `MADQueryKeyPredicateColumn`/`Value` pairs), `MADSqlite3/Source/MADQuery+Sqlite3.m` (`-whereClauseWithParameters:` emits `column = ?`/`column = literal` without the column collation), `MAD/Source/MADQueryCacheAggregateFunction.m` (`-getSql:`), `MADSqlite3/Source/MADQuerySelectItemsForGroup.m`, and `MAD/Source/MADQueryCacheSelectGroupKeys.m`; compare `MADReportFormatter +compareValue:withValue:forDataType:`/`LSASC` and `MADSqlite3/Source/MADDatabaseSqlite3.m` `compare_string_utf8_localized_asc_collation`.
- **Reproducer:** Stage 3E.3A `probes/grouping_probe.py` fixture `nested` (18 rows, two report group levels `outer_key`/`inner_key`, duplicate keys, NULL, empty string, case/accent variants) with `nested_grouped.mad`. Formatter group boundaries and cache sort use the same `MADStringOrderedCompareUTF8` / `LSASC` fold, and the probe confirms equal folded keys remain contiguous with no group reopened within a parent (outer groups `NULL(blank)`, `''(blank)`, `A/a`, `B/b`, `C`, `Á/á`, `Å/å`; inner groups within each parent; 18 detail rows once). However group footers compute their scope from `whereClauseForGroupKeys:` using the last detail row's exact key bytes and SQLite binary `=`/no `COLLATE`. Observed totals: outer `A/a` group (ids 1,2,3,18; exact sum `24.0000`) renders `22.0000`; inner `x/X` group (ids 1,2,3; `6.0000`) renders `4.0000`; outer `B/b` group (ids 4,17,16,5; `42.0000`) renders `22.0000`; outer `Á/á` group (ids 11,10; `21.0000`) renders `10.0000`; inner `Z/z` group (`13.0000`) renders `6.0000`. Rows whose spelling differs from the last row are omitted by the associative lookup. Relational SQL `GROUP BY` groups byte-distinct values (`A` and `a` separate) and returns the exact per-value totals. Stage 3E.3A evidence: `probes/grouping_probe.py`, `probes/grouping/grouping-results.json`, private `REPORT.md` §4.
- **Impact:** Group-scoped SUM/AVG/MIN/MAX/COUNT/FIRST/LAST and group-key lookups can omit detail rows and display wrong totals while the group headers/details show a wider group; the error depends on which spelling of a collation-equal key happens to be last. Query-result order versus report traversal order (including NULL placement and relational `GROUP BY` byte grouping) is intentional architecture from the owner clarification and is not part of this defect; canonical report ordering/detail ordering/`REPORT GROUP BY` are tracked in `DESIGN-011`.
- **Next decision / missing proof:** Owner decides the canonical report ordering/group semantics in `DESIGN-011`; fix group-scoped predicates/aggregates to use the same typed collation/equality (or row-id scoping) as the formatter, add case/accent/NULL/empty/duplicate-key regression tests across Apple/GNUstep/Windows, and preserve exact typed comparisons. No production change is authorized in this research pass. Related: `DESIGN-008`, `DESIGN-011`, `BUG-040`.
- **Now:** Fixed on the PR head: shared `+[MADDatabaseSqlite3 collationForColumnType:]` drives both sort descriptors and `MADQuery+Sqlite3` group predicates: `Decimal` uses `COLLATE MAD_DECIMAL`, TEXT-affinity uses `COLLATE LSASC`, numeric/blob keeps plain equality, and SQL NULL emits `IS NULL` with no binding. Group-scoped aggregates and key lookups now consume exactly the displayed group's rows, preserve NULL versus empty and exact decimals, keep query-result order and relational `GROUP BY` untouched, and use index `i1` (`SEARCH ... USING INDEX i1`) instead of a scan. The 18-row nested fixture renders details 1-18 once with outer totals 24/42/21 and outer/inner footer sums 171 independently checked across ascending/descending, page break, duplicates, all-NULL/zero/empty, non-SUM and persisted MADQL reports; `REPORT GROUP BY` remains metadata without bands.
- **Test:** `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3Tests.m`, `MADSqlite3/MADSqlite3Tests/MADDataTableFastSelectTests.m`, `MAD/MADTests/MADQueryCacheAggregateFunctionTests.m` plus identical Linux/Windows test copies; `CLI/Tests/run-data-integrity-3e3b-tests.py` nested 18-row oracle and combined folded/high-precision cases.
- **Commit:** `8213a06016fd1ee4c7f7c4ee2c013ab011061bf3` (PR head code commit).

### BUG-083 — Publication cache directories and result files are created world-readable under default umask
- **Component:** Publication cache storage permissions (`MADURLFactory` cache/application-container roots, `MADDocumentStore` namespace creation, `MADPublicationReceipt` row/map/receipt/stable-map writes)
- **Status:** Fixed 2026-12-27; branch `fix/bug083-private-result-storage` in review (fix commit(s) `54537b0f6`; pending merge).
- **Where:** `MADFoundation/Source/MADURLFactory.m` (cache root via `NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask)` / application-group container on iOS and GNUstep/Windows user paths; directory creation with default attributes/umask), `MAD/Source/MADDocumentStore.m` (cache namespace creation), `MAD/Source/MADPublicationReceipt.m` (row DB/map/receipt/stable-map creation; telemetry and `.publication-param.key` explicitly `0600`). Source references are the `bef96a590` lines recorded in the private R1.0C evidence.
- **Evidence:** Private R1.0C synthetic fixture `work/b4-small-publish/home/Library/Caches/<namespace>` at umask 022: namespace directories `drwxr-xr-x` (`0755`); `<generation>.maddb`, `<generation>.mdcache`, `<namespace>.mdcache`, `generation.json`, `publication-format.json` `-rw-r--r--` (`0644`); only `<generation>.telemetry.json` and `.publication-param.key` were `-rw-------` (`0600`). Cache roots are per OS user in normal configurations, but `0755`/`0644` allow other local users to read result rows/maps/receipts wherever parent/home/share traversal permits; shared/network/roamed cache roots or permissive home directories widen exposure. No runtime test currently verifies cache permissions; no production fix is included in R1.0C.
- **Impact:** Result data and publication metadata are private business data under owner direction but rely on ambient home-directory/share permissions and umask rather than owner-only cache permissions. This conflicts with proposed private-by-default execution storage and context privacy (§2 of `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md`), although no live authorization bypass within a correctly separated user account was demonstrated.
- **Next decision / missing proof:** Fixed on branch `fix/bug083-private-result-storage` at code commit `54537b0f6`; the owner-private filesystem storage contract is documented in `docs/project/design/MAD_RESULT_INTEGRITY.md` and ADR-0004, and implemented in review without receipt v3 or execution-context binding. Execution-context descriptor/key derivation, account/profile/session binding, explicit sharing/import and historical snapshots remain pending `DESIGN-017`. Related: `DESIGN-017`, `DEBT-017`, ADR-0004.
- **Now:** `MADFoundation/Source/MADPrivateStorage.{h,m}` is the shared owner-private boundary: POSIX/Apple managed namespaces are created `0700` and files `0600` with creation-time primitives and private sibling temporaries (no process umask change), Apple extended ACL foreign ALLOW entries are removed/preserved as allowed and iOS writes retain file protection; Windows creates protected per-user DACLs (current user plus `SYSTEM` and `Administrators`) on local persistent-ACL volumes and refuses remote/UNC/device/non-ACL locations. Protected containers, unsupported roots and unrecognized existing directory names are refused unchanged; symlinks/reparse points, unexpected types and ownership mismatches fail closed with `MADPrivateStorageErrorDomain` and `error:NULL` support. Recognizable existing MAD namespaces are tightened in place one level (Windows repair sets the protected DACL through the handle without tree-wide inheritance propagation), rewriting no result bytes/identity and preserving unrelated files/ACL; recognized managed artifacts are covered across cache namespaces, pre-created SQLite row databases/maps, receipts, markers, parameter keys, telemetry, locks, pins/stage markers, composer/layout scratch and session/preview/workspace directories. Owning surfaces wrap privacy failures in their existing domains, preserve previous healthy generations and keep definitions, explicit export destinations, recovery and credential stores unchanged; no silent relocation or fallback occurs.
- **Test:** `MAD/MADTests/MADPublicationIntegrityTests.m` (private-storage, ACL and integration tests; full MAD suite 1045 tests), `Linux/Tests/MADPublicationIntegrityTests.m` and `Windows/Engine/Tests/MADPublicationIntegrityTests.m` (13 tests/207 checks Linux and 13 tests/220 checks Windows), `MADFoundation/MADFoundationTests/MADURLFactoryTests.m`, MADQL workspace-observer tests, and `CLI/Tests/run-private-storage-tests.py` (98 checks POSIX Linux/macOS, 41 checks Windows, 0 failed) covering umasks 000/022/077, report shapes, existing namespace repair/refusals, failed/concurrent refresh, derived layout, explicit export and `serve` pins. Raw platform evidence, sanitizers, performance comparison and environment limits are retained in the private BUG-083 review and PR artifacts.
- **Commit:** `54537b0f6` (implementation and tests; documentation/register commit follows on the same branch).
- **Independent-review correction (pending re-review):** On branch `fix/bug083-private-result-storage`, the reviewer-identified concerns were addressed without changing the format, scope or ownership direction: (1) production helpers coordinate with active SQLite connections through a reference-counted active-database registry (`MADDatabaseSqlite3` open/close/backup paths) and never independently open/close active `.maddb` or sidecar files; active validation is metadata-only, active repair/write/plain-copy refuse with `MADPrivateStorageErrorDatabaseInUse`, and SQLite online backup is the supported copy path; multi-process competing-writer regressions confirm locks remain held during privacy inspection and release only after legitimate completion; (2) `MADDataTableFast` detaches stale connections and records/refuses failed reopen/load transitions instead of consuming the previous database, and `MADArrayCaching` records legacy/layout reopen/prepare failures and rejects stale rows/decoded state; (3) managed ownership separates validation-only from provenance-gated repair, rejects unrelated files, intermediate symlinks, unexpected hard links (`MADPrivateStorageErrorUnexpectedHardLink`) and nil URLs, preserves caller temporary directories, validates historical absolute URLs read-only, and verifies `MADURLFactory` directories before managed consumers proceed; (4) the parameter-identity key policy treats an existing inadequately protected key as untrusted, refuses verified consumption, excludes the key from generic directory repair, preserves key bytes/identity and requires deliberate recovery; (5) repair sequences children before parents and preserves the first failure on POSIX and Windows, leaving parents non-private on failure so retries rescan nested children; (6) verification adds permanent Linux/Windows/Apple regressions, failing-before probes, compiled live-provider/platform matrices and performance evidence on the same branch. BUG-083 remains pending independent review and is not yet accepted as merged.
- **Correction test evidence:** Permanent regressions pass on Linux, Apple and Windows: `Linux/Tests/MADPublicationIntegrityTests.m` 17 tests/568 checks (including active-lock in-process + multi-process, boundary/provenance/links and partial-repair/retry), `Windows/Engine/Tests/MADPublicationIntegrityTests.m` 17/569 (real spawned-process lock regression and native ACLs), `MAD/MADTests/MADPublicationIntegrityTests.m` 14/0 (in-process active-lock coverage); `Linux/Tests/MADDatabaseSqlite3DatabaseTests.m` 57/567 (1 existing need), `Windows/Engine/Tests/MADDatabaseSqlite3DatabaseTests.m` 57/569, `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3DatabaseTests.m` 65/0; file utilities and data-table base suites pass (7/23 Linux, 5/17 Windows, 7 Apple; 10/46); compiled CLI private suite 102/0 Linux/macOS and 41/0 Windows (including untrusted parameter-key refusal, preservation and deliberate recovery). Final source gates: Linux full `ctest` 136/136, compiled CLI regression suites all 0 failed (private-storage, result-integrity r10a/r10b, MADQL stage3d publication, concurrent-export, export-interrupt, scratch-failure, signal-production, data-integrity, cli-tests), ASan+UBSan targeted suites and CLI all exit 0 with no sanitizer findings; Linux live providers 51/35/29 tests with 0 failures/skips and canonical `./Linux/build.sh --live` 63/0; Apple simulator full suites MADFoundation 303 (2 skipped), MADSqlite3 215 (5 skipped), MAD 1048, MADFileManager 88, focused publication 14, database 65, all 0 failed; native macOS smoke 63 PASS and rebuilt CLI 102/0; Windows full native suite 136 executables / 135 suites / 1,686 tests / 13 existing needs / 6 existing skips / 0 failed, live MySQL 51/452, TDS 35/264, PostgreSQL 29/327, all 0 skips/needs/failures. Failing-before probes against reviewed code, raw logs, sanitizer results and cross-platform/live-provider matrices are retained in the private BUG-083 engineering review and PR artifacts. Correction code/tests/localization commit: `daf936e4b` (documentation/evidence update commit follows on the same branch).
- **Final targeted independent-review reconciliation (pending re-review, 2026-12-27):** On branch `fix/bug083-private-result-storage` after review head `ff3370b0e32b24b02422b3d0db220a7b5a2bb31e`, code/tests commit `261b3829d831a7831aa8947099535ad4528910e3` addresses the remaining SQLite-lifetime and failed-enumerator findings without changing storage format or ownership scope. Active-database registration now travels with a connection-attached SQLite function destructor, so it remains active while an externally owned statement, BLOB handle or backup keeps a deferred `sqlite3_close_v2` connection alive; wrapper-owned bulk statements are cleared/finalized sequentially, unrelated statements are never finalized, failed closes retain handle ownership for retry, and failed open never overwrites a retained handle. `MADDataTableFast` convenience enumerators and ordinary/slice enumeration return error-carrying empty enumerators (or nil plus copied error for the explicit error-pointer contract) when `storageError` is set, never reopening a prior cache URL after a failed load before URL replacement; explicit recovery clears the failure and returns only the new location. Permanent Linux/Windows/Apple tests cover connection lifetime, BLOB/backup mechanism probes, failed initialization, ordinary/repeated closure, multiple simultaneous connections, wrapper-dealloc bulk cleanup, competing-process outstanding-statement lock preservation, all failed enumerator paths and recovery. Exact-commit evidence: Linux publication 18/587, database 60/628 (1 existing need), table/select/base/file/exporter suites 0 failed, ASan+UBSan all exit 0 with no findings, CLI private-storage 102/0, R1.0A 535/0/0 skipped, R1.0B 457/0; Apple iOS Simulator MADSqlite3 218 (5 skipped)/0 and publication 14/0, native macOS database class 69/0 normal and 69/0 ASan+UBSan (including `/usr/bin/sqlite3` competing process), rebuilt macOS CLI private-storage 102/0, R1.0A 535/0, R1.0B 457/0; Windows publication 18/587, database 60/630, table/select/base/file suites 0 failed, CLI private-storage 41/0, R1.0A 535/0, R1.0B 457/0 in fresh synthetic work paths (R1.0A/B rerun after first reuse hit GNUstep's user-cache persistence outside HOME). Raw logs and private report Section 15 remain outside the repository; documentation/evidence commit follows on the same branch.

### BUG-087 — Composed leaf query rebinding to another stored database kept the execution-definition identity and authorized stale rows
- **Component:** `MAD/Source/MADExecutionDefinition.{h,m}` `MAD-EXECUTION-DEFINITION-V1` classic/composed query projection and internal compatibility decision
- **Status:** Fixed 2026-12-29; merged in PR #155 at `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2` (fix commit `016157f30`, tested source `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`).
- **Where:** `MAD/Source/MADExecutionDefinition.m` `MADEDAAppendQueryProjection` (now records `optionalInt(owningDatabaseID)` after `query.identifier`) and `MADExecutionDefinition.h` byte-stream grammar; `MAD/Source/MADOperationRefresh.m:1197-1211` resolves each leaf connection through `query.inDatabase`.
- **Reproducer:** On the reviewed branch, a composed document with two same-driver SQLite sources (`invoices`, `rates`; identical `amounts(id, amount)` schema, distinguishable values) and fixed database inventory, identifiers, fields and query text was rebound by setting the reachable leaf `invoices.inDatabase` to the `rates` database through the test-only harness. The definition digest, source-context digest, required-node plan and projection shape stayed identical; a real refresh executed different rows (`invoice_amount` 2.00/3.00/4.00 instead of 100.00/250.00/50.00), and the D3B harness accepted the old publication under the unchanged identity and delivered the old rows.
- **Impact:** A changed leaf source binding could keep the old verified publication identity and present old rows as current through the internal v3 compatibility path; no public v3 consumer is active yet.
- **Next decision / missing proof:** Merge the PR #155 correction after independent review; keep the shared owning-database digest test and the D3C process regression on Apple/Linux/Windows; public v3 activation remains a separate owner decision (`DESIGN-014`/`DESIGN-017`). Related: BUG-084, `MAD_RESULT_INTEGRITY.md` R1.0D3C.
- **Test:** Shared owning-database digest test in `MAD/MADTests/MADExecutionDefinitionTestBody.h` via `MADVerifiedResultTests` on Apple/Linux/Windows; composed leaf-rebinding process regression in `CLI/Tests/run-result-integrity-r10d3c-tests.py` (independent role rows after D3D strengthening) on Linux/macOS/Windows.
- **Commit:** `016157f30` (owning-database identity fix), `c95fa847b` (D3C rebinding regression), merged in `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2`.

### BUG-088 — Internal preview publication evidence accepted incoherent source/declaration facts and could not distinguish session source override endpoints
- **Component:** `MAD/Source/MADExecutionDefinition.{h,m}` `MADExecutionProvenance.completeForPublication`, `MADExecutionCompatibility.evaluateCapturedSourceContext` and `MADExecutionPreviewPromotionCreate`
- **Status:** Fixed 2026-12-29; merged in PR #155 at `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2` (fix commit `016157f30`, tested source `c95fa847b5e2fd54c55e3b9d306453f74f5fea2d`).
- **Where:** `MAD/Source/MADExecutionDefinition.m` `completeForPublication`/`evaluateCapturedSourceContext`; `MAD/Source/MADReceiptV3Validation.m:943-953` (`source_key_mismatch`) and receipt-v3 expected source order, driver and parameter invariants; `MADExecutionSourceContextSnapshot` records only `observedSessionConnectionOverride`.
- **Reproducer:** On the reviewed branch, a positive preview test claimed success with source identity key id 64 `1`s while the execution-context key id was 64 `3`s, a combination receipt-v3 validation rejects. `completeForPublication` returned YES and promotion plans were produced for mismatched source key ids, wrong source drivers with unchanged count, declaration facts contradicting the captured definition snapshot, an undeclared value fingerprint and a mismatched declaration digest. Two different session-only SQLite endpoints with fixed stored configuration and transport settings shared an identical snapshot digest, compared compatible and produced a promotion plan across endpoints because only the override-present flag entered the digest.
- **Impact:** Internal preview eligibility could produce a plan carrying evidence that a future v3 receipt would reject or that does not establish the effective source binding; no writer or public v3 consumer is active.
- **Next decision / missing proof:** Merge the PR #155 correction after independent review; keep the shared coherent-evidence, declaration and session-override refusal tests and the D3C/D3B process suites; #154's serve source-override refusal is preserved and public v3 activation remains a separate owner decision (`DESIGN-014`/`DESIGN-017`). Related: BUG-084, `MAD_RECEIPT_V3_AND_VERIFIED_CONSUMPTION.md` §7.5.
- **Test:** Shared coherent-evidence/declaration/session-override refusal tests in `MAD/MADTests/MADExecutionDefinitionTestBody.h` (`testExecutionCompatibilityAndPreviewEligibility`, including D3D's genuinely parameterized declaration/fingerprint proof) via `MADVerifiedResultTests` on Apple/Linux/Windows; D3C and D3B compiled process suites on Linux/macOS/Windows.
- **Commit:** `016157f30` (coherent preview evidence/source override fix), tested source `c95fa847b`, merged in `02ac9a19b9716fcf7ab14a6dfd10dca9c5b93cf2`.

### BUG-114 — Long Windows customer document/export paths and export staging names remain limited by MAX_PATH
- **Component:** Windows path ownership and long-path handling across CLI export/document paths, `MADPublication` export staging, `MADURLFactory` temporary/cache/recovery roots, archive/SQLite/exporter native boundaries and WPF app-owned temporary/export paths (`MADFileSystemPath`, `MADURLFactory`, `MADPublication`, `MADReportExportWriter`, `MADReportExporterPDFCairo`, `MADArchiveManager`, `madtar`, `mad serve`, CLI/Mac/Designer consumers, `MadStoragePaths.cs`)
- **Status:** Fixed 2027-01-01 on branch `feat/fs01-filesystem-ownership` (base merged master `d4cc637e08b8cc820fc2983a534cdd8d7cc1343b`; implementation commit `ee218a8ff7301d4b2ca01e19f5de083edaf97c3a`; review-ready PR open, not merged).
- **Where:** `MADFoundation/Source/MADURLFactory.{h,m}` (authoritative pure root/naming/staging/publication/recovery/credential/layout policy), `MADFoundation/Source/MADFileSystemPath.{h,m}` (logical/native Windows conversion, SQLite/wide helper boundary, long-path-safe Foundation operations and exclusive/atomic publication), `MAD/Source/MADPublication.m` (compact `.mad-export-<pid>-<token8>-<id16>.part` staging and exclusive reservation), `MAD/Source/MADReportExportWriter.m`, `MAD/Source/MADReportExporterPDFCairo.m` (fd-backed PDF target and exclusive staging), `MAD/Source/madtar.m`/`MADArchiveManager.m` (wide archive open and recursive subpaths), `MADFoundation/Source/MADPrivateStorage.m` (extended-path local-volume recognition while preserving DACL/no-follow checks), `CLI/Source/Commands/MADCLIReportCommands.m` (exclusive `write --no-clobber` publication and exception cleanup), `CLI/Source/MADCLIServe.m`, `Mac/Source/MADMacDocument.m`, and `Windows/App/Mad.Designer.Windows/Infrastructure/MadStoragePaths.cs` plus its callers.
- **Evidence:** Isolated base probe against the shipping `mad.exe` built from `d4cc637e08b8cc820fc2983a534cdd8d7cc1343b` (SHA-256 `6f1c40bf5df1d615ac879532831f3373baee057fcdbec0022b1ae51006822f92`, 20,185,088 bytes; binary contains no `longPathAware`/`asInvoker` manifest strings and no registry/manifest change was made): a Unicode document path of 180 UTF-16 units (parent 172, destination 181, longest component 26) refreshed (rc 0) and exported valid 113,424-byte HTML (rc 0); a 203-unit document path (parent 195, destination 204) refreshed (rc 0) but cached HTML export failed rc 5 `E_OUTPUT` "Windows error 3" on the historical `.mad-export-<uuid>-<pid>-<token>.part` staging sibling (destination absent); a 280-unit document path failed refresh rc 2 `E_INPUT` "The document 'Doc.mad' is missing or is not a file." and export rc 5/2 before any write. The same short-destination control showed the failure was independent of output depth. Base reproduction record: `logs/base-longpath-repro.json`.
- **FS01 verification evidence after the fix:** Final branch `mad.exe` (SHA-256 `18a5b3b9a5c0a6e4fd7dd1627be2cd969eea5c63be66d734e05d5704b69084a4`, 20,216,832 bytes; engine 9.1) and the locally packaged app/engine copy of the identical binary passed the isolated matrices 261/261 checks each (`logs/branch-matrix-6.json` 85.694 s; `logs/packaged-matrix-1.json` 84.546 s). Matrices recorded exact UTF-16 lengths and verified: document input depths 120/180/203/248/259/260/261/280/320/400 with refresh, offline result, cached HTML/CSV, save round-trip copy, reopen, refresh and CSV equality (113,424-byte HTML and 7,328-byte CSV equal to short control) at every depth; independent destination-parent depths 120/180/190/195/203/208/209/210/211/247/259/260/261/280/320/400 (destination 129–409 UTF-16 units) byte-identical HTML and no staging debris; Unicode destination filenames; valid 200-unit leaf export and Save As; `html-flow`/`csv`/`json`/`json-report`/`text` at a 280-unit parent; PDF at parents 180/203/259/260/280/400 (complete `%PDF`/`%%EOF`, 8 pages, embedded `LiberationSans`/`FontFile2`, 35,992 bytes); deep private-root environment (root 220 units; HOME 225, LOCALAPPDATA 239, APPDATA/TMP/TEMP/TMPDIR 224, recovery 229; documents 232 and 400) with no owned temp leftovers; locked-destination failure preservation for HTML/PDF/live export/Save As with retry; over-limit destination leaf/parent/input refusals preserving source and sentinel siblings with no staging debris; concurrent distinct/same-destination exports, exclusive `create --empty`, exactly-one-winner concurrent `write --no-clobber` and replacement race; `serve` open/refresh/export/save-as/reopen/CSV equality. Windows native engine suites: 141/141 executables passed (`logs/branch-engine-tests.json`, 546.073 s); `.NET Mad.Client` deep paths 280/400 passed against both branch and packaged engines (7,328-byte CSV each, `logs/branch-dotnet-client.json` and `logs/packaged-dotnet-client.json`), and the .NET client/app suites passed against the final packaged engine (43/0 and 408/0, `logs/packaged-dotnet-tests.json`); the `.NET 10` long-path probe created/read/moved a 309-UTF-16-unit path without `LongPathsEnabled`. Linux full CTest 141/141, all final gate suites, ASan+UBSan targeted suites, Secret Service/credential-offline and macOS/iOS suites passed on the same code.
- **Reproducer:** On Windows with isolated profile/temp/cache/recovery, author/refresh a `.mad` in a directory whose document path is 203 UTF-16 units with Unicode components, then run `mad export Doc.mad --cached --format html --out <dir>\Out.html --json`; it fails `E_OUTPUT` (Windows error 3) before writing while 180 units succeeds. Create a >MAX_PATH directory with a `\?\` prefix and pass its normal path to `mad refresh`; it fails `E_INPUT` at open. After FS01, both lengths and a 400-unit document path open, refresh, save, reopen and export; the over-limit single component (260/300 UTF-16 units) is refused cleanly with source/sentinel preserved and no staging debris.
- **Impact:** Before FS01, customer documents and rendered exports near Windows MAX_PATH failed even though ordinary Unicode paths worked, while the historical staging sibling name could exceed MAX_PATH even when the requested destination fit; where combined paths exceeded 260 characters the destination was not created and sentinels were preserved. After FS01, Windows paths up to the supported local deep boundary work through open, refresh, save/reopen, data/rendered/PDF export, `serve` and private roots without shortening user filenames, redirecting output, lowering privacy or abandoning atomic same-directory publication. Existing formats, ACL/privacy, reservation, recovery, offline and publication semantics are unchanged; no registry/Group Policy/manifest/elevation change is required.
- **Now:** MAD-owned roots, names, staging siblings and publication leaves are computed only by `MADURLFactory`; `MADFileSystemPath` converts logical paths to `\?\C:\...`/`\?\UNC\server\share\...` only at native boundaries once the resolved path reaches 248 UTF-16 units, keeps short/device/already-extended paths stable, strips native spelling from URLs/errors/metadata/cache keys and supports SQLite, wide archive/CRT/Win32 calls and long-path-safe Foundation operations. Export staging is compact and exclusively reserved, atomic writes use `.mad-write-<id>.tmp` independent of user leaf length, PDF writes through a retained fd, archive/subpaths walk recursively with wide callbacks, `mad write --no-clobber` publishes exclusively via `MADFileSystemPublishFileExclusivelyFromPath`, and WPF app-owned paths are centralized in `MadStoragePaths.cs`. Reserved/staging failures clean only owned objects; the `.NET 10` client over `serve` handles deep paths. The `mad-filesystem` skill and `scripts/dev/check_filesystem_policy.py`/`_test.py` enforce the boundary.
- **Test:** `MADURLFactoryTests` (Apple/Linux/Windows; includes deep-path boundary/operations, purpose naming, staging/export parsing, exclusive publish and session predicate; Windows final full-suite rerun 141/141), `MADPublicationIntegrityTests`, `MADDocumentRecoveryStoreTests`, `MADArchiveManagerTests`, `MADTemporaryWorkspaceTests`, `MADFileUtilitiesTests`, CLI `run-cli-tests.sh`/authoring/MADQL/private-storage/BUG-112/reservation/export-interrupt/scratch-failure/root-edge suites, D3B/D3C/D4/D5 ALL gates, Windows branch and packaged matrices (`logs/branch-matrix-6.json`, `logs/packaged-matrix-1.json`), Windows engine tests (`logs/branch-engine-tests.json`), .NET client/engine tests against final packaged engine, ASan+UBSan final run (`logs/linux-asan-run-final.log`) and macOS/iOS final suites. No real UNC/network share was available or contacted; UNC conversion is verified by policy/unit tests and path conversion assertions only. Interactive WPF UI controls were not exercised on the headless workstation; the C# boundary, packaged app layout, `MadStoragePaths` callers, .NET client deep flow and .NET long-path probe were verified, and that UI limitation is recorded in the review.
- **Commit:** `ee218a8ff7301d4b2ca01e19f5de083edaf97c3a`.
- **Next decision / missing proof:** None for the Windows long-path defect; review and merge remain with Michael. Remaining owner decisions unrelated to this fix (execution-context binding, sharing/import, legacy `~/tmp` policy, broader result identity) stay open under `DESIGN-017`; residual internal/documentation items are recorded in the FS01 review and registers. Related: BUG-107 (scratch layout path fix), BUG-113, BUG-115/BUG-116 (merged storage/Windows corrections), `MAD_STORAGE_LAYOUT.md`, `mad-filesystem`.

## MADFoundation

### BUG-086 — Private-storage POSIX write and copy close their temporary descriptor twice and can close another thread's descriptor
- **Component:** MADFoundation owner-private result storage (`MADPrivateStorage`) and every engine process sharing its file-descriptor table (publication pins/locks, derived layout stores, exporters and receipts)
- **Status:** Fixed 2026-12-28; merged in PR #147 at master `154235ac07392a8debc919795fb6e3a9e65c85d5` (code/tests commit `d25612007efe371af0a055d6e25ca23109cab537`; final fix-branch head `b07df66df100282d5b3d618465056145e02c7f48`).
- **Where:** `MADFoundation/Source/MADPrivateStorage.m` `MADPosixWriteDataPrivate` and `MADPosixCopyFilePrivate` (base `282a9b55e` lines 1997-2003 and 2446-2452): on a successful `close(fd)`, `fd` remained non-negative and the cleanup `if (fd >= 0) close(fd)` closed the same descriptor number a second time; only the close-error path reset `fd`. Windows uses single `CloseHandle` calls and does not share this path.
- **Evidence:** PR #146 (`feat/r10d2a-receipt-v3-metadata`, head `97873775b`, base `282a9b55e`) failed macOS verification on merge ref `refs/pull/146/merge` commit `2de8cea21` in `MADReportExporterTests/testConcurrentOfflineExportsAndPageReadsShareOneCoherentPublication` (one error, three outputs for four readers; byte equality never failed). Artifact `18008064941` (attempt 2, 00:19 UTC 2026-12-28) reports `com.everydayapps.mad.publication` Code 5 `E_GENERATION` `pin_write_failed` without an underlying error; artifact `18023305669` (attempt 3, 04:50 UTC) reports `com.everydayapps.mad.render` Code 6 wrapping `com.everydayapps.mad.layoutrecord` Code 23 `MADLayoutRecordErrorStoreWrite`. The exporter test source is byte-identical on base and head, and base push run `52171830067` passed once. On un-fixed base `282a9b55e`, local focused Apple runs failed 1/10 and repeated in-process runs failed at iterations 4, 8, 12 and 40; temporary diagnostic instrumentation captured `NSPOSIXErrorDomain` code 9 (`Bad file descriptor`), `private_storage_unavailable` from an anchor `fstat` failure, `privatestorage/8` layout/ACL descriptor inspect failure, `layoutrecord/24 StoreRead`, `render/2` aggregate no-result-table after a failed render pin, `MADReportExport Code=5` bad export descriptor, and `render/8` with `MADDatabaseSqlite3/4787`. Attempt 3's console log places the first failing operation in layout cache initialization for an export's fresh scratch store: `MADReportFormatter -loadLayoutAndIndexesFromCache` → `MADArrayCaching -layoutCreateSchemaWithError`/`-layoutExecSQL:` returns `StoreWrite` while creating the scratch layout schema; attempt 2's first failing operation is the durable pin's publication lock setup (`MADPublicationPin +pinGeneration...` → `MADPublicationWithLock`/`MADPublicationLock`), whose error was previously discarded by passing `error:NULL`. The new `testPrivateStorageConcurrentWritesAndCopiesKeepOpenDescriptors` fails 3/3 on un-fixed Apple base (operation failures 3; closed-sentinel detections 4, 1, 7) and fails 2 checks on un-fixed Linux base, then passes 5/5 on fixed Apple and in the fixed Linux suite (19 tests/604 checks). Fix verification: Apple MAD 1049/0, MADSqlite3 218 with 5 existing skips/0, MADFoundation 303 with 2 existing skips/0, ASan+UBSan focused 2/0; full Linux `./Linux/build.sh` on clean `d25612007` 136/136 suites with 9 existing needs and 0 failures.
- **Impact:** Any thread in the same process that opened a descriptor in the window between the two closes could have its descriptor closed by the stale cleanup. This corrupts unrelated concurrent work: lost or aborted publication locks and failed pin creation, closed SQLite descriptors causing layout `StoreWrite`/`StoreRead` and row-read failures, and bad export staging descriptors. The resulting failures are nondeterministic and can misreport false timeout/timeout-like or aggregate errors for independent documents.
- **Fix:** PR #147 (`fix/bug086-private-storage-double-close`) closes each temporary descriptor exactly once on success and failure in `MADPosixWriteDataPrivate` and `MADPosixCopyFilePrivate`; `MADPublicationPin +pinGeneration...` preserves a lock-acquisition failure as the underlying cause of `pin_write_failed`; `MADPublicationLock` reports non-retryable `flock`/`LockFileEx` failures with their numeric system error code as `publication_lock_unavailable` rather than `E_TIMEOUT`; `MADDocumentRenderDataSource` logs fail-closed render-pin failures with domain/code/diagnostic/reason only. The concurrent exporter worker now preserves export, file-read and page-snapshot outcomes separately, reports per-reader index/stage/counts and sanitized error chains, and retains the original assertions and four-reader offline coherent-publication contract. Apple/Linux/Windows publication integrity suites gain the concurrent descriptor-integrity regression; the Windows port has compile parity only pending native Windows execution.
- **Test:** `testPrivateStorageConcurrentWritesAndCopiesKeepOpenDescriptors` in `MAD/MADTests/MADPublicationIntegrityTests.m`, `Linux/Tests/MADPublicationIntegrityTests.m` and `Windows/Engine/Tests/MADPublicationIntegrityTests.m` (failing before the fix and passing after, as recorded above) and the concurrent exporter worker diagnostics/assertions in `MAD/MADTests/MADReportExporterTests.m`; PR #147 verification recorded Apple MAD 1049/0, MADSqlite3 218 (5 existing skips)/0, MADFoundation 303 (2 existing skips)/0, ASan+UBSan 2/0 and Linux `./Linux/build.sh` 136/136 suites.
- **Commit:** `d25612007efe371af0a055d6e25ca23109cab537` (merged to master by `154235ac07392a8debc919795fb6e3a9e65c85d5`; register/docs commit `b07df66df100282d5b3d618465056145e02c7f48`).
- **Next decision / missing proof:** None for this defect; fixed and merged on master. CI artifact 18023305669 drops SQLite result/extended error and stage, and artifact 18008064941 drops the lock error, so the exact SQL sub-statement and lock sub-step were reconstructed from the code path and local instrumentation; no storage-format or architecture decision is required. Related: BUG-083.

### `MADURLFactory +newURLForLocalApplicationSupportDirectory` threw `NSInvalidArgumentException` without a bundle identifier, and `+groupRootURLForIdentifier:` targeted `~/Library/Group Containers` on macOS
- **Status:** Fixed 2026-10-29.
- **Where:** `MADFoundation/Source/MADURLFactory.m:190` (`+groupRootURLForIdentifier:`)
  and `:302-310` (`+newURLForLocalApplicationSupportDirectory`).
- **Behavior:** Two related issues surfaced when running `MADFoundationTests` and
  `MADTests` on native macOS:
  1. `+newURLForLocalApplicationSupportDirectory` passed
     `[[NSBundle mainBundle] bundleIdentifier]` directly to
     `[appSupportDirectory URLByAppendingPathComponent:bundleIdentifier]`. In an
     unbundled test host or command-line runner where `bundleIdentifier` is `nil`,
     Apple Foundation threw `NSInvalidArgumentException` (`pathComponent` cannot be nil).
  2. `+groupRootURLForIdentifier:` used `#if __APPLE__` around
     `[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:]`.
     On macOS 15+, that method returns `~/Library/Group Containers/<groupID>` even for an
     unentitled process, and creating directories inside `~/Library/Group Containers/`
     triggers a blocking macOS TCC modal dialog (`mkdirat` blocks waiting for user
     approval).
- **Now:** `+newURLForLocalApplicationSupportDirectory` falls back to
  `[MADApplication groupIdentifier]` when `bundleIdentifier.length == 0`, and
  `+groupRootURLForIdentifier:` guards the App Group container lookup with
  `#if defined(__APPLE__) && TARGET_OS_IPHONE` so macOS uses the standard per-user
  `~/Library/Application Support`, `~/Documents`, and `~/Library/Caches` directories.
- **Test:** `MADURLFactoryTests testLocalApplicationSupportDirectoryIncludesBundleIdentifier`
  and `testApplicationDirectoryFallsBackToUserDirectoriesWhenGroupContainerIsUnavailable`.

### `MADDataTable -cacheWithUrl:error:` passed `NSDataWritingFileProtectionCompleteUnlessOpen` on macOS, failing unentitled cache writes
- **Status:** Fixed 2026-10-29.
- **Where:** `MADFoundation/Source/MADDataTable.m:218`.
- **Behavior:** `-cacheWithUrl:error:` called
  `[plistData writeToURL:url options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUnlessOpen error:&writeError]`.
  On macOS without a Data Protection entitlement, `NSDataWritingFileProtectionCompleteUnlessOpen`
  causes `writeToURL:options:error:` to fail, breaking `MADDataTableVirtual` disk cache
  writes.
- **Now:** `NSDataWritingFileProtectionCompleteUnlessOpen` is guarded with
  `#if defined(__APPLE__) && TARGET_OS_IPHONE`, while `NSDataWritingAtomic` is used on
  macOS and Linux.
- **Test:** `MADDataTableRegressionTests testVirtualTableCacheAndReloadFromDisk`.

### `MADKeyChain` leaks every `CFDataRef` returned by `SecItemCopyMatching` in existence checks and mutating helpers
- **Status:** Fixed 2026-10-29.
- **Where:** `MADFoundation/Source/MADKeyChain.m:155-159` (`+credentialsExist:`),
  `:204-205` (`+saveToken:forKey:withDescription:`), `:221-223` (`+deleteKey:`), and
  `:235-247` (`+deleteSavedPasswordForKey:error:`).
- **Behavior:** All four methods construct a keychain query containing
  `(__bridge id)kSecReturnData : @YES` and pass `(CFTypeRef *)&query...Data` to
  `SecItemCopyMatching`. When an item exists (`errSecSuccess`), Security allocates and
  returns a `+1`-retained `CFDataRef` holding the decrypted secret bytes. None of the
  four methods ever reads that `CFDataRef` or calls `CFRelease` on it.
- **Why it matters:** Every call to `+credentialsExist:`, `+saveToken:forKey:withDescription:`,
  `+deleteKey:`, or `+deleteSavedPasswordForKey:error:` against an existing keychain entry
  leaks a `CFDataRef` containing plaintext credential bytes on the process heap.
- **Now:** `+saveToken:forKey:withDescription:` omits `kSecReturnData` and passes `NULL`
  as the result pointer to `SecItemCopyMatching`, and `+credentialsExist:`, `+deleteKey:`,
  and `+deleteSavedPasswordForKey:error:` release any non-NULL `CFDataRef` returned by
  `SecItemCopyMatching`.
- **Test:** `MADKeyChainTests testSaveCheckAndDeleteCredentialsRoundTrip`.

### MADDataTable's cache loader dereferenced a null error pointer
- **Status:** Fixed
- **Now:** both writes to `outError` in `-loadFromCacheWithUrl:error:` are guarded with
  `if (outError)`, matching the three other failure paths in the same method that already
  checked it.  A caller passing NULL -- the convention the parameter's `_Nullable`
  annotation invites -- now gets NO back instead of a null dereference.
- **Where:** `MADFoundation/Source/MADDataTable.m:150` (file-missing path) and `:187`
  (payload-failure path).
- **Why it changed:** `xcodebuild analyze` reported both sites under `osx.cocoa.NSError`
  ("Potential null dereference.  According to coding standards in 'Creating and Returning
  NSError Objects' the parameter may be null").  A sweep of MADFoundation found exactly
  these two unguarded writes in the module; `MADDataTableVirtual.m:95` and
  `MADKeyChain.m:257` already guard.
- **Locked down by:** `MADDataTableRegressionTests`
  `testBaseTableLoadFromCacheWithMissingFileAndNullErrorReturnsNo` and
  `testBaseTableLoadFromCacheWithInvalidPlistAndNullErrorReturnsNo`.  Both crashed the
  test process before the change (verified) and pass after it, and the existing
  `testBaseTableLoadFromCacheWithMissingFileReturnsError` (asserting error code -215) and
  `testBaseTableLoadFromCacheWithNilUrlThrows` still pass -- 76 tests green in the class.

### `MADOperationConditionResultTests`: the async-path assertion raced the dispatch_group

- **Status:** Fixed
- **Where:** `MADFoundation/MADFoundationTests/MADOperationConditionResultTests.m`,
  `-testCompletionIsNotCalledBeforeTheMethodReturnsForTheAsyncPath` (formerly the
  `XCTAssertFalse(calledBack, ...)` at :265).
- **Behavior:** the test called `evaluateConditions:` with a condition that reports
  on the spot, then asserted on the very next line that the completion had not run.
  A condition that reports immediately leaves the dispatch_group empty during the
  loop, so `dispatch_group_notify` enqueues its block to a global concurrent queue
  before the method returns -- another core can run it in that window.  Reliably
  green on a quiet machine; it failed twice under the Linux image's parallel
  `ctest` load (59 executables on a saturated VM), where the caller is descheduled
  right after the notify.
- **Now:** not weakened but made deterministic: the stub condition can defer its
  report (`defersCompletion` / `-reportDeferredCompletion`), so the "not yet
  called" observation happens while the condition is provably still outstanding
  -- and the test then waits for the completion it previously never observed.
  The same change is in the Linux port
  (`Linux/Tests/MADOperationConditionResultTests.m`), which is where the flake
  was measured.
- **Locked down by:** the same test; a 60-run loop of the Linux executable and
  eight parallel full-suite passes with zero failures (measured 2026-10-06), and
  MADFoundation 118/118 on the simulator.

### Framework targets dropped `$(inherited)`, so `DEBUG` never reached framework code

- **Status:** Fixed
- **Where:** the `GCC_PREPROCESSOR_DEFINITIONS` of every target that sets
  `MADLOG_ACCESSOR` -- `MADFoundation`, `MAD`, `MADAPI`, `MADCocoaExtensions`,
  `MADFileManager`, `MADSqlite3`, `MADMySQL`, `MADTds`, `MADExplorer`, and the
  `MAD Designer` app target.
- **Behavior:** each target's list was exactly `MADLOG_ACCESSOR=<accessor>`
  with no `$(inherited)`, so the project-level `DEBUG=1` was overridden away.
  Every `#if DEBUG` in framework code was therefore dead in Debug builds:
  `MADApplication +groupIdentifier` never answered the `.local` group,
  `MADLogDebug` was always the no-op arm (`madlog.h`), and
  `MADMySQL/Source/MADMySQLFetch.m`'s `#ifdef DEBUG` block never compiled.
- **Now:** `"$(inherited)"` added after the accessor in each list (Debug and
  Release, ten projects).  `-showBuildSettings` now resolves to
  `MADLOG_ACCESSOR=... DEBUG=1` for the framework and app targets.
- **Why it matters:** the group identity decides which shared container a
  Debug build uses, and the failure is silent -- a plausible-looking value
  from the wrong branch.
- **Locked down by:** `MADApplicationTests
  testGroupIdentifierMatchesBuildConfiguration` (which caught it, on the
  second run of the merged suite), and the eight framework schemes + the app
  build re-run green afterwards.

### `BDHost +addressForHostname:` crashes when the name resolves to no IPv4 address
- **Status:** Fixed (2026-11-28, commit `0e5176df6`)
- **Where:** `MADFoundation/Source/BDHost.m:27`
- **Behavior:** The guard is `addresses.class > 0 ? addresses[0] : nil`.  `[NSArray class]`
  is never 0, so the test only rejects nil; `+addressesForHostname:` answers an *empty*
  array for a name that resolves to IPv6 only (it filters everything that is not
  `AF_INET`), and subscripting element 0 of an empty array throws `NSRangeException`.
- **Why it matters:** An IPv6-only hostname -- the normal case on some networks -- takes
  the connection screen down instead of reporting a lookup failure.
- **Fix (2026-11-28):** the guard reads `addresses.count > 0`, so both nil and the empty
  array for an IPv6-only name answer nil instead of subscripting element 0.
- **Test:** `BDHostTests testIPv6OnlyHostnameReturnsNilInsteadOfCrashing`.  `::1`
  resolves through `CFHost` to one `AF_INET6` address and then filters to an empty
  array, which makes the path deterministic offline.  The non-empty path is pinned by
  `BDHostTests testLocalhostResolvesToLoopback`.

## MADCocoaExtensions

### `MADColorEverydayApps` header colors bypass the 8-bit-to-unit conversion
- **Status:** Fixed (2026-11-28, commit `f35d7c4c6`)
- **Where:** `MADCocoaExtensions/Source/UIColor+EverydayApps.m:30`
  (`-newColorHeaderColor`) and `:40` (`-blueHeaderSecondaryColor`)
- **Behavior:** Every other palette member builds its color through
  `newColorWitColors` / `newColorWithColorsAlpha`, which divide the 8-bit triple by
  255.  The light-mode branches of these two dynamic colors instead call
  `+[UIColor colorWithRed:green:blue:alpha:]` with the raw 8-bit numbers
  (2, 108, 182 and 13, 158, 215).  That initializer expects 0-1; the components are
  stored as given -- an extended-range sRGB color -- so the intended blue is not
  what the color carries, and at draw time Core Animation clamps the out-of-range
  components to white.
- **Why it matters:** In light mode the header tint renders as a 20%-alpha white
  veil instead of the blue.  `blueHeaderSecondaryColor` has the same arithmetic
  but an alpha of 0, so it is invisible either way.  The fix is dividing by 255,
  as every sibling does.
- **Fix (2026-11-28):** both UIKit light-mode branches divide by `MADF255`, as the
  macOS branches and the rest of the palette already did.
- **Test:** `MADColorEverydayAppsTests testHeaderColorLightModeUsesTheIntendedComponents`
  and `testBlueHeaderSecondaryLightModeUsesTheIntendedComponents`, which pin
  2/108/182 and 13/158/215 at unit scale; every other palette member is pinned
  the same way.

## MADFileManager

### `MADMetaData -fileSystemFileCreationDate` / `-fileSystemContentChangeDate` return `NSData` not `NSDate`
- **Status:** Fixed (type lie)
- **Where:** `MADFileManager/Source/MADMetaData.m`, `MADMetaDataLocal.m`, `MADMetaDataCloud.m`
- **Behavior:** The header declares both as `@property (readonly) NSDate *`, but the
  accessor implementations are typed `- (NSData *)...`. The object that actually
  comes back is an `NSDate` (copied out of the file attributes), so callers that
  trust the compiler's `NSData` type will crash on methods like `-length`.
- **Why it matters:** The compiler and runtime disagree about these two types; the
  property/accessor mismatch is exactly the kind of thing that will bite once
  file metadata is routed through the new manual-SQL cache.
- **Now:** both subclass accessors and the base class's throwing stubs are typed
  `- (NSDate *)...`, so the implementation agrees with the `NSDate *` property
  in the header. The returned object is unchanged.

### `MADMetaDataLocal` downloading-status reports "current" but the derived flag says NO
- **Status:** Fixed
- **Where:** `MADFileManager/Source/MADMetaDataLocal.m:125`
- **Behavior:** `-ubiquitousItemDownloadingStatus` returns
  `NSMetadataUbiquitousItemDownloadingStatusCurrent`, yet
  `-isUbiquitousItemDownloadingStatusCurrent` hardcodes `NO` instead of deriving
  from that string. A local file simultaneously claims "current" and "not current".
- **Why it matters:** Any UI keying off the status boolean (e.g. a "downloading"
  spinner) will disagree with the status string.
- **Now:** the boolean derives from `-ubiquitousItemDownloadingStatus`, so the two
  agree. `testLocalDownloadingStatusIsConsistent` (renamed from
  `testLocalDownloadingStatusInconsistency`) asserts it is YES.

### `MADFileInfo -isEqual:` has no matching `-hash` override
- **Status:** Fixed
- **Where:** `MADFileManager/Source/MADFileInfo.m:72`
- **Behavior:** `-isEqual:` compares `URL.absoluteURL`, but `-hash` is left to
  `NSObject`'s identity hash. Two `MADFileInfo` objects for the same file compare
  equal yet hash differently.
- **Why it matters:** Using `MADFileInfo` as an `NSSet` member or `NSDictionary`
  key silently fails lookups/`containsObject:`.
- **Now:** `-hash` returns `self.URL.absoluteURL.hash`, the same key `-isEqual:`
  compares. `testEqualObjectsHaveEqualHashes` (renamed from
  `testEqualObjectsHaveDifferentHashes`) pins it.

### `MADDirectoryMonitor`'s cancel handler dereferences a nil owner — SIGSEGV on dealloc
- **Status:** Fixed
- **Where:** `MADFileManager/Source/MADDirectoryMonitor.m:99-104`
- **Behavior:** Both handlers load their owner weakly
  (`MADDirectoryMonitor __weak *weakself = self;` at `.m:70`) and then use it
  without a nil check.  The cancel handler does it with **direct ivar access**:

  ```objc
  dispatch_source_set_cancel_handler(self.directoryMonitorSource, ^{
      MADDirectoryMonitor *sself = weakself;
      close(sself->_fileDescriptor);          // *(int *)((void *)0 + 8)
      sself->_fileDescriptor = NotListening;
      sself.directoryMonitorSource = nil;
  });
  ```

  A message send to nil is harmless; `->` on nil is a load/store at address
  `offset` and faults.  `_fileDescriptor` sits at offset 8, which is exactly the
  fault address reported.
- **Why it matters:** A monitor that is released with its source still live (or
  still cancelling) crashes in the cancel handler after the owner is gone:
  `dispatch_source_cancel` → cancel callout → `sself->_fileDescriptor` →
  `EXC_BAD_ACCESS (SIGSEGV) KERN_INVALID_ADDRESS at 0x8`.  There is no way for
  the caller to avoid it other than keeping the monitor alive until the cancel
  handler has run, which no caller does.  The same missing guard leaves the
  event handler one weak-load away from `dispatch_source_get_data(NULL)`.
- **Now:** the cancel handler captures the owner **strongly** and closes the descriptor
  through it; the `directoryMonitorSource = nil` on its last line is what breaks the
  source→block→self→source cycle, on its one and only run, so the monitor is released by
  the handler instead of faulting in it.  The event handler keeps its weak load — a
  strong capture there would hold the monitor for the whole life of the source — and
  nil-checks it, since the same missing guard left it one weak-load away from
  `dispatch_source_get_data(NULL)` (and, off Apple, from the same direct ivar read).
- **Locked down by:** `MADDirectoryMonitorTests
  testReleasingAMonitorWithACancelPendingDoesNotCrash`, on both platforms.  It suspends
  the monitor's queue so the cancel handler cannot have run before the monitor is
  released, releases it, then resumes the queue: the old code faults there (the iOS run
  reports "Restarting after unexpected exit, crash, or test timeout" with zero tests
  executed), and with the fix the test also asserts the monitor really was released, so
  a fix that leaked the owner would fail too.  (The stop-and-drain in the other tests
  is no longer load-bearing; it is left as it was.)

### `MADLocalFileCoordinator -removeFileAtURL:` reports the removal as an update
- **Status:** Fixed (2026-11-28, commit `f35d7c4c6`)
- **Where:** `MADFileManager/Source/MADLocalFileCoordinator.m:112-119`
- **Behavior:** The success branch builds `removes = @[URL]` and then calls
  `fileCoordinatorDidUpdateContentsWithInsertedURLs: removedURLs:updates
  updatedURLs:removes` — the `removes` and `updates` arrays are swapped. The
  delegate is told the file was *updated*, and `removedURLs` stays empty. The
  file is deleted either way.
- **Why it matters:** `MADFilesController` trusts the buckets: a removal reported
  as an update looks up the still-tracked entry and rewrites it in place
  (`.m:530-549`) instead of untracking it, so a file deleted through the
  coordinator stays in the browser list until a refresh notices a file-system
  difference. The same swapped call exists in
  `MADCloudFileCoordinator -createURLWithName:` (`.m:214-221`), where both arrays
  are empty and the inversion is inert.
- **Fix (2026-11-28):** the success branch passes `removedURLs:removes` and
  `updatedURLs:@[]`.  The cloud coordinator's identical call has both arrays empty,
  so it is left as is.
- **Test:** `MADLocalFileCoordinatorTests -testRemoveReportsTheURLAsRemoved`.

### `MADLocalFileCoordinator -documentsDirectory` has no setter
- **Status:** Fixed (2026-11-28, commit `f35d7c4c6`)
- **Where:** `MADFileManager/Source/MADLocalFileCoordinator.m:38` (`@dynamic`)
  against `MADFileCoordinatorProtocol.h:18-19` (`readwrite, copy`)
- **Behavior:** The class declares the property `@dynamic` and implements only
  `-documentsDirectory` (`.m:206-209`). The setter the protocol promises is never
  provided, so `-setDocumentsDirectory:` raises `NSInvalidArgumentException`
  ("unrecognized selector") at the call site.
- **Why it matters:** The protocol is the only contract a caller sees; code that
  holds an `id <MADFileCoordinatorProtocol>` is entitled to write the property and
  will crash instead. `MADFilesController` only reads it today, and the app's
  writes go through the reader-side accessors, which is why it has not surfaced.
- **Fix (2026-11-28):** the class stores a `documentsDirectoryOverride`; the setter
  assigns it, and the getter returns it when set and the App Group directory otherwise.
- **Test:** `MADLocalFileCoordinatorTests -testDocumentsDirectorySetterIsHonored`
  (`-respondsToSelector:` plus the round trip).

### `MADFilesController` gates the renaming failure on the removing callback
- **Status:** Fixed (2026-11-28, commit `f35d7c4c6`)
- **Where:** `MADFileManager/Source/MADFilesController.m:405-416`
- **Behavior:** `-fileCoordinatorDidFailRenamingFileAtURL:withError:` puts
  `@selector(filesController:didFailRemovingFileInfo:withError:)` in the
  `respondsToSelector:` check but sends
  `filesController:didFailRenamingFileInfo:withError:`. A delegate that implements
  only the renaming callback — the natural choice — never hears about a rename
  failure; one that implements only the removing callback gets the renaming
  failure anyway.
- **Why it matters:** A failed rename is silent for the expected delegate shape.
- **Fix (2026-11-28):** the `respondsToSelector:` check now names
  `@selector(filesController:didFailRenamingFileInfo:withError:)`, the selector it sends.
- **Test:** `MADFilesControllerTests
  -testRenamingFailureReachesTheRenamingCallback`.

## MADExplorer

### The document-browser thumbnail stayed blank after the viewer rewrote it
- **Status:** Fixed 2026-10-17.
- **Where:** `MADExplorer/MADExplorer/MADExplorer/MADThumbnailView.m`
  (`-setThumbnailPath:`), `MADDesigner/Source/MADReportPageView.m` (the write).
- **Behavior:** The viewer rewrites `Caches/<hash>/Name@2x.png` after every refresh.  The
  thumbnail view reloaded only when the *path* changed, and the path is stable, so a cell
  reconfigured after a refresh kept its old image -- usually the blank placeholder loaded
  before the first write.  The write was also non-atomic, so a reader could decode a
  half-written PNG and fall back to the blank image.
- **Why it matters:** Refreshing a report, or opening and leaving it, made a good
  thumbnail disappear from the document browser even though the PNG on disk was correct.
- **Now:** `-setThumbnailPath:` reloads when the file's modification date changes (the
  path alone is no longer the test), and `MADReportPageView` writes the PNG atomically and
  skips the write when encoding fails.
- **Test:** `MADExplorerTests testSamePathRewriteReloadsTheImage`
  (`MADExplorer/MADExplorerTests/MADExplorerTests.m`).
- **Commit:** `7dff3b42b`.

### `MADStandard -standardStringForFileSize:` has dead code with a latent throw
- **Status:** Fixed
- **Where:** `MADExplorer/MADExplorer/MADStandard.mm`
- **Behavior:** The guard `if (filesize_str.length() <= range_end) { filesize_str.append(zero, range_end); }`
  is never taken for a `double` (the formatted string is always `dec_pos + 7`
  chars while `range_end` is `dec_pos + 4`). If it ever did execute, the two-arg
  `append(str, subpos)` overload would try to read the single-character `"0"` at
  `subpos >= 4` and throw `std::out_of_range`.
- **Why it matters:** Dead code that would crash if the input format ever changed;
  worth deleting or fixing the append argument count.
- **Now:** the guard pads to `range_end` with the `(count, char)` overload —
  `append(range_end - filesize_str.length(), '0')` — so it does what it reads as
  and cannot throw. The unused `zero` constant is gone.

### `MADStandard` hides `+standardStringForDouble:` / `+standardStringForUnsignedLong:`
- **Status:** Fixed
- **Where:** `MADExplorer/MADExplorer/MADStandard.mm` (vs `MADStandard.h`)
- **Behavior:** Both class methods are implemented but not declared in the public
  header; the tests reach them via a test-only category.
- **Why it matters:** Same hidden-API smell as the `MADFileUtilities` helpers.
- **Now:** both are declared in `MADStandard.h`, and
  `MADStandardTests.m`'s test-only category is gone.

### `MADOpenDocumentManager -removeDocumentWithUrl:` removed `self.openUrl` instead of `url`
- **Status:** Fixed 2026-10-28.
- **Where:** `MADExplorer/MADExplorer/MADExplorer/MADOpenDocumentManager.m:58-67`.
- **Behavior:** `-removeDocumentWithUrl:` computed `absoluteString` from `self.openUrl.absoluteURL`
  instead of `url.absoluteURL`, so calling it with a URL other than `self.openUrl` removed the
  active document's entry from `self.openFiles` while leaving `self.openUrl` non-nil and leaving
  `url`'s entry in `self.openFiles`.  In addition, `MADOpenDocumentManager` typed its document
  accessor and storage as `UIManagedDocument *` even though `MADocument` now subclasses
  `UIDocument` directly.
- **Now:** `-removeDocumentWithUrl:` resolves `url.absoluteURL.absoluteString`, and
  `MADOpenDocumentManager` types its document parameter and return value as `__kindof UIDocument *`.
- **Test:** `MADExplorerTests -testRemoveDocumentWithUrlRemovesRequestedURLNotActiveURL`
  (`MADExplorer/MADExplorerTests/MADExplorerTests.m`).

### `MADThumbnailView` loaded thumbnails at `DISPATCH_QUEUE_PRIORITY_BACKGROUND` and blocked on `dispatch_sync(dispatch_get_main_queue(), …)`
- **Status:** Fixed 2026-10-28.
- **Where:** `MADExplorer/MADExplorer/MADExplorer/MADThumbnailView.m:42-92`.
- **Behavior:** `-setThumbnailToDefault` and `-setThumbnailPath:` dispatched image decoding onto
  `dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_BACKGROUND, 0)` (`QOS_CLASS_BACKGROUND`) and
  then called `dispatch_sync(dispatch_get_main_queue(), …)` to assign `self.image`.  Under Darwin's
  QoS scheduler, `QOS_CLASS_BACKGROUND` is throttled to idle CPU (starving for >2 seconds while the
  main thread pumps `NSRunLoop` in `MADExplorerTests -testSamePathRewriteReloadsTheImage`), and
  synchronously blocking a background worker on the main thread risks priority inversion.
- **Now:** Both methods decode on `QOS_CLASS_USER_INITIATED` and hop back to the main queue with
  `dispatch_async(dispatch_get_main_queue(), …)`.
- **Test:** `MADExplorerTests -testSamePathRewriteReloadsTheImage` (`0.225s`).

## MADSqlite3

### BUG-112 — Windows SQLite source connection deletes an existing source database larger than 2 GiB
- **Component:** MADSqlite3 SQLite source connection admission and candidate path resolution (`MADDatabaseSqlite3 -connectWithConnection:credentals:connectionError:`, `MADDatabaseConnectionSqlite3 +resolvedDatabaseURLForCredentials:documentURL:`)
- **Status:** Fixed 2026-12-31 on independent safety branch `fix/bug112-sqlite-source-preservation` (base merged master `d83d45b382266a863db311011884bd71691fea9e`; commits `420778d01` and test-script fix `f30628da1`; PR open, not merged). The defect was first recorded on the R1.0D5 branch (`feat/r10d5-verified-rendering`); this entry lands the remediation independently from current master. At merge reconciliation, the R1.0D5 branch's open BUG-112 entry resolves to this fixed record.
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`-connectWithConnection:credentals:connectionError:`, formerly lines 1758–1771), `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m` (`MADSqliteFileIsValidNonEmptyAtPath`, formerly deleted 0-byte candidates), `MADSqlite3/Source/MADDatabaseSqlite3.h` (`MADDatabaseSqlite3ErrorFileEmpty = 4834`), `MADSqlite3/Source/MADDatabaseSqlite3SourceFile.h` (shared read-only source-file classifier).
- **Evidence:** On the Windows 11 native build (`windows-d4-run1.log`, R1.0D5 evidence; consolidated probe record `windows-bug112-probe.txt`), an existing valid `ledger.sqlite3` of 2,281,046,016 bytes (created with Python SQLite and verified readable) disappeared within 0.5 s of launching `mad refresh Doc.mad --json`, and the command failed with `E_SOURCE` `MADDatabaseSqlite3ErrorFileNotFound` "Database file “ledger.sqlite3” could not be found." Size-boundary probes with truncated files preserved 2,147,483,000 bytes (failed with "file is not a database") and deleted 2,147,483,700 bytes (> `INT_MAX`, reported missing). Root cause: `[attrs fileSize] == 0` treated an unavailable or unrepresentable `NSFileSize` (GNUstep attributes for files above `INT_MAX` on Windows) as an empty file and called `removeItemAtPath:` on the configured source; the path-resolution helper had the same destructive zero-byte branch.
- **Now:** A configured SQLite source is treated as user property: connecting to or validating it never unlinks, truncates, recreates or replaces it. Both destructive branches are removed. A shared read-only classifier (`MADSQLiteInspectSourceFile`) reads 64-bit metadata through `GetFileAttributesExW` (with symbolic-link handle fallback) on Windows and `fstat`/`stat` elsewhere and distinguishes missing, zero-length regular file, inaccessible metadata/non-regular path and readable regular file. Missing paths keep `MADDatabaseSqlite3ErrorFileNotFound` (4833) and create nothing; an existing zero-length file reports the new `MADDatabaseSqlite3ErrorFileEmpty` (4834) and is left in place; unavailable metadata, non-regular paths and unreadable opens report `MADDatabaseSqlite3ErrorConnectFailed` (4832) with distinct failure reasons; invalid non-empty data opens normally and fails its first query with `MADDatabaseSqlite3ErrorExecuteFailed` ("file is not a database") while bytes stay identical; files at and above 2^31 bytes are classified readable instead of empty. Source opens keep `SQLITE_OPEN_READWRITE` without `CREATE` plus the `SQLITE_OPEN_READONLY` fallback, so a missing or vanished source is never created; intentional app-owned cache/row-store `CREATE` opens are unchanged. Path resolution uses the same non-destructive classifier. A deterministic metadata-failure seam (`MAD_TEST_FAIL_SOURCE_FILE_METADATA`) is compiled only under `MAD_TEST_HOOKS`; the Windows `build.ps1` and macOS `Mac/build.sh` test-hooks builds compile MADSqlite3 with that switch, and shipping binaries contain no seam token.
- **Impact:** On Windows any refresh or source validation backed by a SQLite source database larger than 2 GiB destroyed the user's source file before running a query; an existing zero-length source file was also deleted instead of being reported. Both are now refused with distinct errors and the file is preserved byte-for-byte; missing paths, invalid data and unreadable sources preserve prior publications and destinations.
- **Test:** `MADDatabaseSqlite3DatabaseTests` (Apple macOS 224 tests/5 skipped/0 failed and iOS Simulator 223 tests/5 skipped/0 failed; Linux 65 tests/658 checks/1 need/0 failed; Windows 1,738 native tests across 137 suites/13 needs/56 skips/0 failures in 138 executables) updated `testConnectWithConnectionPreservesPreExistingZeroByteFile` and added `testConnectWithConnectionPreservesDirectoryAtSourcePath`, `testConnectWithConnectionPreservesInvalidNonEmptySource`, `testConnectWithConnectionPreservesTwoGiBSizeBoundarySources`, `testReadWriteSourceOpenOnMissingPathDoesNotCreateFile` and `testResolvedSourcePathPreservesZeroByteAndLargeCandidates`; `CLI/Tests/run-source-preservation-bug112-tests.py` public refresh/export/result scenarios for missing, zero-length, invalid non-empty, unreadable POSIX permissions, valid small, metadata seam via hooks CLI, 2,147,483,647/648/649-byte boundary files, valid >2 GiB SQLite source, previous publication and destination-sentinel preservation (macOS 83 passed/0 failed; Linux 79 passed/0 failed/1 skipped root-only unreadable-source; Windows 79 passed/0 failed/1 skipped — POSIX permission mode unavailable on Windows; an initial Windows acceptance run stopped after its first five checks because the test script decoded child output with the Windows cp1252 locale and could not decode UTF-8 curly quotes (fixed in `f30628da1`; failed log retained)). The original unscaled Windows D4 X scenario against the fixed source-built engine passed 5/0 (2,350,178,304-byte large publication); Windows hooks→shipping switch-back removed the harness and the metadata-seam token is absent from shipping (`mad-shipping.exe` SHA-256 `dd4fc6b4493497eacc8d607f007fe1a4bf9647b0f5a00e9e70b17e584d0de08f`) and present in hooks (`mad-hooks.exe` `f4d76fe14a03c11631da933309745fe7e3a80163184092cc3fb85882f7f99fcf`, harness `999cb540e534ed9de6140c52fa64163fb211349ae6087e1ac28307f695d70d29`). `Mac/Tests/MADMacSmokeTest.m` section 8 expects a zero-byte source refused as empty and preserved.
- **Commit:** `420778d01` (fix and tests) and `f30628da1` (acceptance-script UTF-8 child output decoding for Windows; no production change; final PR head verified separately in PR evidence).
- **Next decision / missing proof:** Owner decides merge of the independent safety PR. At merge-time reconciliation, remove the R1.0D5 branch's open BUG-112 entry and keep this fixed record. Related: the unrelated single Windows refresh hang recorded separately on the R1.0D5 branch.

### BUG-062 — Exact decimal AVG at the 38-digit limit can lose digits instead of refusing
- **Component:** MADSqlite3 exact-decimal aggregate UDF (`mad_decimal_avg`)
- **Status:** Fixed 2026-12-20; merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1` (fix commit(s) `83596746323239d3d672082182044ae8ec5dea07`).
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`MADSQLiteDecimalAvgFinal`, `MADSQLiteDecimalRoundedAverage`).
- **Reproducer:** With two rows `9999999999999999999999999999999999.9999` and `0.0000`, the exact half is `4999999999999999999999999999999999.99995` (39 significant digits at scale six), but `mad_decimal_avg` returned `4999999999999999999999999999999999.9999`; the handler divided within the 38-digit NSDecimal precision and the final `MADDecimalCanonicalString` check accepted the already-truncated 38-digit result. The review oracle script (`scripts/decimal_oracle.py`) with the added BUG-062 cases returns the truncated value on the `46cafd059` build and refuses on the corrected build. The accumulator already holds an exact sum and count; AVG now computes the scale-six half-away-from-zero quotient with fixed unsigned decimal limbs from the exact quotient and remainder, round once, and validates the rounded canonical text through the existing contract (no floating-point arithmetic). SUM accumulation and its overflow protections are unchanged.
- **Impact:** A near-limit average could silently differ from the exact rounded at scale six value rather than refusing as unrepresentable. Unrepresentable rounded averages now fail with the existing not-representable error; representable near-limit neighbors, exact 38-digit fractions, carries, ties either side, negative values, repeating values, zeros/NULL/empty sets and intermediate overflow behave per the exact-decimal contract on Apple and GNUstep.
- **Next decision / missing proof:** Fixed in merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1`. Verified with `MADDataTableFastSelectTests` (Apple and GNUstep Linux), `CLI/Tests/run-aggregate-render-tests.py` including provider-free rendered refusal and preserved export destination, and the independent 45-case Decimal oracle.
- **Test:** `MADDataTableFastSelectTests testDecimalAggregateContractBoundaries` (Apple/Linux/Windows copies) — BUG-062 reproducer, negative, representable neighbors, exact 38-digit fractions, carries, ties either side, repeating, zeros/NULL/empty, intermediate overflow; `CLI/Tests/run-aggregate-render-tests.py build_decimal_average_limit` — representable neighbor rendered from cache, unrepresentable export refusal, sentinel destination preserved.
- **Commit:** `83596746323239d3d672082182044ae8ec5dea07`.

### BUG-063 — GNUstep exact-decimal AVG ignored the declared scale-six NSRoundPlain rounding
- **Component:** MADSqlite3 exact-decimal aggregate UDF (`mad_decimal_avg`) on GNUstep/Linux/Windows
- **Status:** Fixed 2026-12-20; merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1` (fix commit(s) `d94970932fcdf39086301c9e82753eb2db7e5c06`).
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`MADSQLiteDecimalAvgFinal`).
- **Reproducer:** The new portable `MADDataTableFastSelectTests` boundary cases for AVG of `1,0,0`, `2,0,0`, `-1,0,0` and `-2,0,0` passed on Apple (returning `0.333333`, `0.666667`, `-0.333333`, `-0.666667`) but failed in the first GNUstep Linux build: GNUstep's `decimalNumberByDividingBy:withBehavior:` returned the raw repeating quotient `3.3333333333333333333333333333333333E-1` (and corresponding raw values) instead of applying the handler's scale-six rounding. The finalizer now applies `NSDecimalRound(..., 6, NSRoundPlain)` to the quotient explicitly after division; Apple's handler result is already at that scale, and the Linux boundary suite now exercises the same rounded results.
- **Impact:** AVG values on GNUstep/Linux/Windows could carry an unrounded repeating quotient (38-ish significant digits) while Apple and the CLI/rendered contract expected the scale-six rounded value. This is a cross-platform implementation discrepancy, not a new rounding policy; near-limit 38-digit AVG loss was separately recorded in `BUG-062`, now corrected by the exact integer quotient in commit `835967463`.
- **Next decision / missing proof:** Fixed in merged PR #129 at master `b6f5afdb9d893a010b3338f6af211b1c2230a9d1`.

* BUG-064 — fixed 2026-12-20: see [BUGS_FIXED.md](BUGS_FIXED.md) (MADSqlite3).
- **Test:** `MADDataTableFastSelectTests testDecimalAggregateContractBoundaries` (Apple/Linux/Windows copies).
- **Commit:** `d94970932fcdf39086301c9e82753eb2db7e5c06`.

### BUG-064 — Single-column and whole-row MADDataTableFast reads report ROWID 0 instead of the actual row id
- **Component:** MADSqlite3 cached row reader (`MADDataTableFast`)
- **Status:** Fixed 2026-12-20 on Stage 3E.3B.3 production branch (`fix/3e3b3-rowid-fields`, commit `6aa85aea7`); merged to master in PR #132 at `66e75c637b06fa0658786ff45d70f49caf6b4c8a` (master commits `f650a1dfa`, `120c2e49f`, `74d7a55ed`).
- **Where:** `MADSqlite3/Source/MADDataTableFast.m`, `MADSqlite3/Source/MADDataTableObjectEnumerator.m`, `MADSqlite3/Source/MADQuery+Sqlite3.m`, `MADSqlite3/Source/MADQueryCacheSelectRowId.m`: `MADDataTableFast.m` — `-selectStatementForColumn:database:error:` builds `SELECT <column> FROM <table> WHERE rowid = ?` (one result column) while `-newCurrentObject:fieldKey:` reads `sqlite3_column_int(statement, 1)` and boxes it with `initWithInt:`; `-dataForRow:error:` builds `SELECT <columns> FROM <table> WHERE rowid = N` via `MADQueryCacheSelectRowId` (no ROWID projection) while `-newCurrentObject:error:` tests `sqlite3_column_count(statement) >= columnCounter` (true when equal) and reads `sqlite3_column_int(statement, columnCounter)` with `initWithInt:`. `-newCurrentObjectForGroupLookup:error:` shares the same `>=`/`int` pattern.
- **Reproducer:** A synthetic `MADDataTableFast` table (`t77`, one string column) with its single row's SQLite rowid updated to `9007199254740993`; direct SQLite selection reported `sqlite_select_columns=2 sqlite_rowid=9007199254740993 stored_value=value`, while `-dataForRow:column:error:` returned `{field = value; ROWID = 0}` and `-dataForRow:error:` returned `ROWID = 0`. The out-of-range column read yields 0 on SQLite; the `int` boxing would also truncate any rowid above 32 bits. Evidence: `measurements/rowid-mismatch-reproducer.log` in the 3E.3B.2 execution evidence directory (probe linked to `0803e337d` frameworks).
- **Impact:** Public `MADDataTableFast`/document `dataForRow:` callers that read `MADIdentifierROWID` from these dictionaries receive 0 instead of the row's real rowid. Current in-tree render consumers do not rely on it: `MADDocumentObjectDataReference` resolves the single-column dictionary by `fieldKey` (`MADResolveRowValue`), grouped page walks use the rowid-only enumerator or `MADDataTableObjectEnumerator`, and `MADReportFormatter` reads `MADIdentifierROWID` only from enumerated dictionaries. Raw row-dictionary consumers, tests and future code reading ROWID from single-column/whole-row reads are affected.
- **Now:** `MADDataTableFast` projects `rowid` explicitly as an additional validated column, reads it with `sqlite3_column_int64`, and boxes it losslessly (`numberWithLongLong:`); single-column, full-row and group-lookup paths validate the exact result-column count and explicit column positions. `MADDataTableObjectEnumerator` reads the explicit rowid position as signed 64-bit. `MADQueryCacheSelectRowId` projects rowid explicitly and `MADQuery+Sqlite3` formats signed rowid predicates with `%lld` on all platforms. Field values keep precedence over a column whose identifier collides with the rowid key; rowid is written first, then projected field keys. No schema or index change.
- **Test:** Apple MADSqlite3 `MADDataTableFastSelectTests` (`testRowIDReadsReturnExactSigned64BitValues`, `testRowIDReadsPreserveSignedBoundariesAndNegativeIDs`, `testRowIDReadsPreserveNullErrorAndRepeatedReadSemantics`, `testRowIDReadsDoNotConfuseRowidLikeColumnNames`; 2^53+1, ordinary/sparse, 32-bit boundaries, signed extrema and negative rowids, NULL/error/repeated reads, rowid-like names) and `MADDatabaseSqlite3Tests` (`testSelectRowIdPreservesSigned64BitValues`); Linux and Windows mirrored suites plus `CLI/Tests/run-rowid-3e3b3-tests.py` (33 checks; classic Chinook and revision-5 `orders` JSON-report/HTML byte-identical after sparse/boundary/negative/extreme rowid rewrite with First/Last and SQL SUM/COUNT/page membership intact). Evidence: `CLI/Tests/run-authoring-tests.sh` hooks the script; paired baseline probe reproduced `ROWID=0` before the fix.
- **Commit:** `6aa85aea7`.
- **Next decision / missing proof:** None; the explicit projection/64-bit read is merged and verified on Apple and GNUstep Linux, with Windows coverage verified for the candidate.


### `MADDatabaseSqlite3` opened source databases with `SQLITE_OPEN_CREATE` and tripped `NSAssert` on a missing directory, or created a 0-byte `.sqlite3` file with no tables
- **Status:** Fixed 2026-10-31.
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`-connectWithConnection:credentals:connectionError:`),
  `MAD/Source/MADDatabase+Constructor.m` (`+newDatabaseWithConnection:`),
  `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m` (`+resolvedDatabaseURLForCredentials:documentURL:`).
- **Behavior:** `+newDatabaseWithConnection:` called `[(MADDatabaseSqlite3 *)result openDatabase]`
  during descriptor construction, and `-connectWithConnection:credentals:connectionError:` called
  `[self openDatabase]` (`SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE`) when `self.databaseHandle == NULL`.
  When a `.mad` report referenced a SQLite file in a directory that existed on the user's machine
  (e.g. `Application Support`) where the `.sqlite3` file was absent, `sqlite3_open_v2` silently
  created a 0-byte file at that path, causing `SELECT` queries during refresh to fail with
  `no such table: <TableName>` while polluting disk with an empty file that broke subsequent opens.
  When the parent directory itself did not exist (e.g. a path from another machine or a deleted
  folder), `sqlite3_open_v2` returned `SQLITE_CANTOPEN` and `-openDatabaseWithFlags:` tripped
  `NSAssert(errorCode == SQLITE_OK, ...)` and crashed the app.
- **Now:** `+newDatabaseWithConnection:` assigns `result.databaseConnection = connection` without
  eagerly opening the file on disk. `-connectWithConnection:credentals:connectionError:` checks
  that the target file exists and is non-empty (`fileSize > 0`), deletes any 0-byte artifact left
  by older builds, and when the file is missing returns `nil` with a structured `NSError` in
  `MADDatabaseSqlite3ErrorDomain` (`MADDatabaseSqlite3ErrorFileNotFound = 4833`) without calling
  `sqlite3_open_v2` or tripping `NSAssert`. When the file exists and is non-empty, it opens with
  `SQLITE_OPEN_READWRITE | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX` (or falls back to
  `SQLITE_OPEN_READONLY` for read-only files), never passing `SQLITE_OPEN_CREATE` for a source
  database. Internal cache databases (`MADDataTableFast`, `MADArrayCaching`) continue to call
  `-openDatabase` / `-openDatabaseWithFlags:` directly with `SQLITE_OPEN_CREATE`. In addition,
  `MADDatabaseConnectionSqlite3 +resolvedDatabaseURLForCredentials:documentURL:` resolves source
  SQLite files across the stored path, the `.mad` document's sibling directory, `Application Support`,
  and the app bundle resources.
- **Test:** `MADDatabaseSqlite3DatabaseTests testConnectToMissingFileDoesNotCreateZeroByteFileAndPopulatesError`
  and `testConnectToExistingZeroByteFileRemovesArtifactAndFailsCleanly` (both iOS and `Linux/Tests`),
  plus `mad-mac-smoke-test` Section 8.

### `MADDatabaseSqlite3` called `-endBulkInsert` unconditionally on zero-row `SELECT`s, raising `cannot commit - no transaction is active`
- **Status:** Fixed 2026-10-29.
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m:545-605`
  (`-executeSQL:fieldKeys:onConnection:intoResultTable:transactionSet:returnsResults:binaryBindings:withError:`).
- **Behavior:** Inside the `if (returnsResults && dataTable != nil)` block,
  `[dataTable beginBulkInsert]` is called inside `if (rowCounter == 0)` on the first
  iteration of `while (sqlite3_step(statement) == SQLITE_ROW)` (`:583`), whereas
  `[dataTable endBulkInsert]` was called unconditionally after the `while` loop (`:603`).
  When a `SELECT` query returned 0 rows (`sqlite3_step` returned `SQLITE_DONE` on the
  first step), `rowCounter` stayed 0, `[dataTable beginBulkInsert]` was never called, and
  `[dataTable endBulkInsert]` executed `COMMIT TRANSACTION;` on `_databaseForInserts` when
  no transaction was active, tripping `NSAssert` (`cannot commit - no transaction is active`).
- **Now:** `[dataTable endBulkInsert]` is guarded with `if (rowCounter > 0)` so it is
  only called when `[dataTable beginBulkInsert]` was entered.
- **Test:** `MADDatabaseSqlite3DatabaseTests testDriverZeroRowSelectDoesNotCallUnpairedEndBulkInsert`.

### The cache's ORDER BY ignores column types, so text keys sort binary
- **Status:** Fixed 2026-10-18 (commit `483a77259`).
- **Where:** `MADSqlite3/Source/MADQueryCacheSelectLimitOffset.m`'s ORDER BY block; the
  report enumerators passed `columns:nil` in `MADDataTableFast.m`; the same
  `nativeType`-as-`MADDataType` cast sat at `MADQuery+Sqlite3.m`,
  `MADQueryCacheIndexCreate.m`, and `MAD/Source/MADQueryCacheSelectGroupKeys.m`.
- **Behavior:** `+[MADDatabaseSqlite3 sortDescriptionForColumnType:ascending:]` expects a
  `MADDataType` and returns `COLLATE LSASC` only for text types.  The callers passed
  `MADDataColumn.nativeType`, a driver-native code, and the report enumerators passed no
  columns at all, so `dataColumn` was nil and `nativeType` was 0 (`MADDataTypeBit`): every
  column got plain binary `ASC`.  The report formatter compares the same keys with
  `localizedCaseInsensitiveCompare:`, so equality and adjacency disagreed.  Rows
  `"Apple"`, `"Armadillo"`, `"apple"` arrived in that order and the formatter emitted three
  groups where case-insensitive ordering emits two (`{Apple, apple}`, `{Armadillo}`).
- **Why it matters:** group boundaries are found by comparing adjacent rows, so an ORDER BY
  that disagrees with the comparator splits case-variant groups (user-visible).  The typed
  comparator design depends on the two agreeing, so this was the first correctness step,
  not a performance follow-up.
- **Now:** the sorted enumerators (and the other `MADQueryCacheSelectLimitOffset`
  call sites in `MADDataTableFast.m`) pass the cache's `columns`, and every
  `sortDescriptionForColumnType:` call site passes `column.type`; a query handed no column
  sorts plainly rather than guessing a collation.  Text keys now order under LSASC, which
  is the same comparison the formatter makes, so equality and adjacency agree.  On GNUstep
  `localizedCaseInsensitiveCompare:` is case-sensitive (README.md), so the two sides still
  agree there, just without the case folding -- recorded as a need in the Linux suite.
- **Test:** `MADDataTableFastSelectTests testSelectLimitOffsetWithATextColumnOrdersWithLSASC`,
  `testEnumeratorOrdersTextKeysCaseInsensitively` (both platforms), and
  `testSelectLimitOffsetWithoutColumnsOrdersPlainly` (the no-columns fallback).  iOS and
  `Linux/Tests` mirrors agree.
- **Related:** "MADReportFormatter compares untyped values through id" above -- its
  comparator uses the cache column's type, and this ORDER BY fix was the prerequisite.

### `fieldsForTable:` ran the tables query and returned tables as fields
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`-fieldsForTable:connection:error:`)
- **Behavior:** The method ran the same `sqlite_master` query as
  `-getTablesFromConnection:`, wrapped each row in a `MADDatabaseTable`, and
  returned those as the field list.  The schema-import chain sent the result
  straight into `RptqDatabaseSchemaField` factories, which crashed sending
  `fieldType` to a `MADDatabaseTable`.
- **Now:** the method runs `PRAGMA table_info("…")`, builds a `MADDatabaseField`
  per column, and maps the declared type through `+dataTypeForNativeType:` with
  the primary-key flag from the `pk` column.  Found and fixed by the
  create-document chain test (`testCreateDocumentChainImportsAChinookSchema`),
  which imports all eleven Chinook tables.
- **Found during the store migration.**

### `connectWithConnection:credentals:connectionError:` returned nil after connecting
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADDatabaseSqlite3.m` (`-connectWithConnection:credentals:connectionError:`)
- **Behavior:** The driver opened the database and returned nil.  The create
  chain treats a nil connection object as a failed connection, so schema import
  aborted with "Failed to establish database connection for schema import (nil
  connection object)."
- **Now:** the driver returns itself as the handle; the callers that take a
  connection object pass it back to the table and field readers, which ignore
  it.  Found and fixed by the create-document chain test.
- **Found during the store migration.**

### `MADDataTableFast` stored an absolute cache URL that a container change invalidates

- **Status:** Fixed
- **Commit:** `d8de8ece0`
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:304` (`-loadWithPlist:`), written at
  `:244` (`-copyPlist:`), `:226` (`-encodeWithCoder:`), `:206` (`-initWithCoder:`)
- **Behavior:** The `.mdcache` plist records `urlFastCache` as an absolute URL —
  `file:///…/Containers/Data/Application/<container-UUID>/Library/Caches/<tag>/<tag>.maddb`.
  `-loadWithPlist:` adopted it verbatim, so the cache was opened at the path named by
  the container that *wrote* the plist. An application's data-container UUID is not
  stable: a reinstall or a device restore allocates a new one and deletes the old
  directory. The stored URL then names a directory that does not exist, and
  `sqlite3_open_v2` with `SQLITE_OPEN_CREATE` cannot create a file where the directory
  is missing, so it returns `SQLITE_CANTOPEN`.
- **Why it mattered:** This is a crash, not a mis-read. `-openDatabaseWithFlags:`
  asserts on a failed open, and every document open reaches it —
  `MADocument -initWithFileURL:andDatabaseConnection:` → `loadFromCacheWithUrl:` →
  `-loadWithPlist:` → `-reopenDbConnection` → `-openDatabaseWithFlags:`. So the whole
  application failed on the first tap in the file explorer, with nothing but
  `openDatabaseWithFlags failed (unable to open database file).` Three distinct dead
  container UUIDs were found across the four caches on the simulator this was diagnosed
  from, so each reinstall had been re-arming it.
- **Now:** `-loadWithPlist:` adopts the stored URL only when its directory still exists.
  Otherwise it discards it, logs the missing directory, and lets `-urlFastCache`
  recompute a path under the cache directory in use now. `-openDatabaseWithFlags:` also
  names the path in its assert, which is what the original message withheld — the
  failure says only "unable to open database file", which identifies neither the file
  nor the reason.
- **Test:** `testLoadWithPlistDiscardsACacheUrlWhoseDirectoryIsGone` and
  `testLoadWithPlistKeepsACacheUrlWhoseDirectoryIsPresent` in
  `MADSqlite3/MADSqlite3Tests/MADDatabaseSqlite3DatabaseTests.m`. With the guard removed,
  the first reproduces the crash exactly: `*** Assertion failure in
  -[MADDatabaseSqlite3 openDatabaseWithFlags:] … (unable to open database file) for
  …/gone/gone.maddb.`
- **Format, now fixed too:** `-copyPlist:` and `-encodeWithCoder:` wrote the absolute
  URL, so reading a stale one was safe but writing one was still how the staleness got
  in. They record the file name alone now — `<tag>.maddb` — and
  `-cacheUrlForStoredValue:` resolves it against the cache directory in use when the
  plist is read, which is `-cacheDirectoryURL:`: the caller's directory, else the cache
  delegate's, else the application group's. A plist written by an older build still
  holds the absolute form, and that is honoured only while the directory it names
  exists, so existing caches are still read. `-initWithCoder:` goes through the same
  helper. Verified by reading a cache plist the CLI wrote:
  `"urlFastCache" => "7308922102201200.maddb"`.
- **Tests:** `testCopyPlistStoresTheCacheFileNameNotAnAbsoluteUrl` and
  `testLoadWithPlistResolvesAStoredFileNameInTheDirectoryInUseNow`, both in
  `MADDatabaseSqlite3DatabaseTests.m`. The second writes a plist against one cache
  directory and reads it against another, which is what an absolute URL could not
  survive. Both were confirmed to fail against the old write before being kept.

### `MADDataTableFast` left its row counter stale after an in-memory drop or delete
- **Status:** Fixed
- **Commit:** `850c32f51`
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:799`, `:804`, `:818`, `:789`
- **Behavior:** `rowCounter` is the only thing `-count` and `-numberOfRows`
  consult (`:1216`, `:1222`), and none of `-dropTable`, `-dropTableName:`,
  `-deleteAll` or `-vacuumCacheDb` touched it. After any of the four the counter
  named a row count the file no longer held.
- **Why it mattered:** No caller could reach it — `-deleteAll` had no callers
  anywhere in the repository, and the other three are reached only from
  `-removeAllObjects`, which zeroes the counter itself — so no live path was
  broken. But `-count` is a *page cursor* to `MTTableController` (see the app
  section below), so the hazard was one new caller away from being live.
- **Now:** `-dropTable` and `-dropTableName:` zero the counter, as does
  `-deleteAll`. `-vacuumCacheDb` deliberately does not — VACUUM rewrites the file
  but keeps every row, and the source carries a comment saying so. `-dropTableName:`
  takes an arbitrary table name, so it zeroes the counter only when the table that
  went away is this one; dropping a foreign table must not touch this count.
- **Test:** `testFastTableDropTableZeroesRowCount`,
  `testFastTableDropForeignTableKeepsRowCount`,
  `testFastTableDeleteAllZeroesRowCount` and `testFastTableVacuumKeepsRowCount` in
  `MAD/MADTests/MADDataTableRegressionTests.m`, each driving one of the private
  methods directly. They call `-reopenDbConnection` first: `-endBulkInsert` closes
  the inserts connection and nulls its handle, so the mutations that send SQL
  through it cannot run until it is reopened. That is also what `-removeAllObjects`
  does.

### `MADDataTableFast -deleteAll` built its query with the wrong initializer
- **Status:** Fixed
- **Commit:** `850c32f51`
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:818`
- **Behavior:** `-deleteAll` sent `[[MADQueryCacheDeleteAllFromTable alloc]
  initWithObject:tableName]`. `-initWithObject:` expects the parameters
  *dictionary* and subscripts it, so an `NSString` raised
  `-[NSTaggedPointerString objectForKeyedSubscript:]` on the first row. The sqlite
  driver's own `-beginBulkInsert` uses `-initWithTableName:` for exactly this.
- **Why it mattered:** Nothing called the method, which is why nothing had ever
  hit it — the same reason the counter drift above went unnoticed. It would have
  raised on the first call from any future caller.
- **Now:** `-initWithTableName:`.
- **Test:** `testFastTableDeleteAllZeroesRowCount`.

### The bulk-insert row loop held the whole result set in autoreleased memory
- **Status:** Fixed
- **Commit:** `94a8d2068`, `3fbfb800b`
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:618`,
  `MADSqlite3/Source/MADQueryCacheAddRow.m:51`
- **Behavior:** `-addRowWithDataForFieldKeys:` is the write port's per-row entry,
  and the insert path below it autoreleases on every call — the binding
  statement builds autoreleased objects per column. There was no pool at this
  granularity: the method carried the author's
  `// FIXME: Maybe wrap in autorelease block.` with the pool written out and
  commented off at both ends, and no caller established one either, so the
  objects survived until the caller's own loop ended. A second, independent
  waste sat in the same path: `MADQueryCacheAddRow -update` runs once per row
  and rebuilt the entire `INSERT INTO … VALUES (?, ?, …)` statement each time —
  a string nothing reads after the first row's prepare — and replaced its
  bindings array rather than emptying the one it had.
- **Why it mattered:** A report is meant to hold hundreds of thousands of rows,
  and this is the path that puts them in. The spike is transient rather than a
  leak, but transient is enough: it is resident memory at the moment the process
  is most loaded, which is the shape of a jetsam kill. Reached from
  `MADDatabaseSqlite3.m:535`, the sqlite driver's own row loop, so every report
  refresh paid it.
- **Now:** `-addRowWithDataForFieldKeys:` opens an `@autoreleasepool` around the
  row, and `-update` keeps its bindings array and builds `_sql` once, guarded on
  `_sql == nil` the same way `_sqlColumnPart` beside it already was. The pool
  belongs in the table rather than the caller because that is the only place
  that knows a row has ended, and because the caller is a generic loop over a
  `<MADDataTableWriting>` with no reason to know it needs one.
- **Test:** `testIngestSpikeStaysBounded` in
  `MADSqlite3/MADSqlite3Tests/MADDataTableFastBenchmarkTests.m`, which skips
  unless built with `MAD_BENCH_ROWS`. At 200000 rows the spike fell from 49.1 MB
  to 2.5 MB (256 → 13 bytes per row) and ingest from 1.156 s to 0.975 s; the
  pool costs about 2%, within the run-to-run noise, so the path ends faster than
  it started. `testRetainedFootprintDoesNotScaleWithRowCount` pins the separate
  question of whether anything is held after the pool drains, and reports 0.0 MB
  growth for a second table of 200000 more rows.

### The SQLite engine was compiled with one of the twenty options the build script declared
- **Status:** Fixed
- **Commit:** `26ca18ff7`
- **Where:** `Compressor/build_sqlite3.sh:25`,
  `MADSqlite3/MADSqlite3.xcodeproj/project.pbxproj:571`, `:630`
- **Behavior:** `build_sqlite3.sh` declared twenty compile options for SQLite — FTS5,
  STAT4, column metadata, an 8192-byte page size, `DQS=0`, `TEMP_STORE=2` and so on —
  but they were never applied to the engine that ships. `sqlite3.c` is not built into a
  `.a`; it is a source file of the `MADSqlite3` target (`project.pbxproj:494`), and that
  target passed exactly one define, `SQLITE_ENABLE_COLUMN_METADATA=1`. Every other
  option fell back to the amalgamation's own `#ifndef` default.
- **Why it mattered:** For one of them, because it changes the file on disk. SQLite
  reports its options through a table built with `#ifdef` guards (`sqlite3.c:22411`), and
  the built framework listed `DEFAULT_PAGE_SIZE=4096` and `ENABLE_COLUMN_METADATA` and
  nothing else. Page size is recorded in the header of every database written, so the
  engine writing every `.maddb` cache produced a different file than the build script
  intended — and a second build (the macOS or CLI work, `LIBRARIES.md`) that *did*
  honour the script would have written caches this app reads but never wrote. For the
  rest, because the features were simply absent: FTS5 could never be used, its code
  never having been compiled in.
- **Now:** the options live in `Compressor/sqlite3.xcconfig`, named as the base
  configuration of the `MADSqlite3` target's Debug and Release, and read by
  `build_sqlite3.sh` for its own CFLAGS. One list, two consumers, so they cannot drift
  apart again. Rebuilt, the engine reports `DEFAULT_PAGE_SIZE=8192`, `DQS=0`,
  `ENABLE_FTS5`, `ENABLE_STAT4`, `TEMP_STORE=2` and `THREADSAFE=1`, and defines 599
  fts5 symbols where the guards above say it defined none.
- **Then (Compressor rework, 2026-10-04):** the two consumers became one. The
  sqlite3 recipe (`Compressor/lib/recipes/sqlite3.sh`) generates the amalgamation
  and compiles `libsqlite3.a` per slice with these defines, and `MADSqlite3` links
  that archive from `sqlite3.xcframework` — the target no longer compiles `sqlite3.c`
  and no longer names the xcconfig as its base configuration, so the two lists
  *cannot* disagree again. Verified against the rebuilt framework: the
  compile-option strings are all present and `sqlite3Fts5Init` is linked. The
  fts5 *symbol count* dropped from 599 to 336 because the archive is compiled
  `-Os` (the old count was a Debug `-O0` binary; at `-Os` the optimizer inlines
  away most of fts5's static functions) — the presence check is now the init
  symbol plus the option strings, not the count.
- **Test:** the `MADSqlite3` suite — 77 tests, 5 skipped, 0 failures — which did *not*
  cover the risk this option carried. `DQS=0` removes SQLite's habit of reading an
  unknown double-quoted token as a string literal, and an earlier version of this entry
  waved that through, claiming the query builder "quotes identifiers and binds values
  through `?`, so it was already written the way `DQS=0` requires". **That claim was
  wrong.** `MADQueryPredicate.m:81` and `MADQueryCacheSelectGroupKeys.m:55` each wrap a
  *value* in double quotes and neither binds, so this commit silently stopped every
  filtered report from refreshing. See the entry under `## MAD (framework)`. The check
  that catches it is `mad refresh` over the sample documents, and `London.mad` is the
  case that shows it: 0 rows at `DQS=0`, 76 rows at `DQS=3`, nothing else changed. Both
  quoting sites have since been fixed through `-newSafeLiteral:` (commit `0c187aca3`);
  that entry records what changed and the one path deliberately left open.
- **Also found, by compiling the list for the first time:**
  `SQLITE_OMIT_DECLTYPE` and `SQLITE_ENABLE_COLUMN_METADATA` are mutually exclusive —
  the amalgamation refuses both, *"Must not define both SQLITE_OMIT_DECLTYPE and
  SQLITE_ENABLE_COLUMN_METADATA"*, since column metadata is built on
  `sqlite3_column_decltype`. The script asked for both, which could never have built,
  and that is itself evidence the flags had not been in effect.
  `SQLITE_ENABLE_JSON1` was dropped as a no-op on 3.49, JSON having been part of the
  core since 3.38, and `-DNOMINMAX` as a Visual C++ artifact.

### `MADArrayCaching -isEmpty` and `-count` were wrong for an empty cache
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADArrayCaching.m`
- **Behavior:** `-isEmpty` returned `_numberOfRows > 0` — YES when the cache had rows,
  the inverse of its name. `-count` computed `max(ci) + 1`, but on an empty table the
  `SELECT ci ORDER BY ci DESC LIMIT 1` returns `SQLITE_DONE` and
  `sqlite3_column_int64` on a done statement reads garbage, so an empty cache reported
  1 row instead of 0. Both are the render cache (`MADReportFormatter`'s `.madac`
  stores), where `count` is read during layout.
- **Why it mattered:** `-isEmpty` was dead code (no caller), a latent trap. `-count`
  only misbehaved at the empty/edge case, which the normal add-then-read flow never
  hit — but a fresh cache asked for its count before any add would have reported 1.
- **Now:** `-isEmpty` is `_numberOfRows == 0` and exposed as a readonly property;
  `-count` returns 0 on `SQLITE_DONE`. The dead `readDataAtIndex:` / `writeData:`
  pair (raw-`NSData` leftovers with a type bug in `readDataAtIndex:`) was deleted, and
  the duplicated `MTArrayCached*` constants were consolidated into
  `MADArrayCaching.h`. The hot `objectAtIndex:` also gained a per-element memory cache
  so repeated reads do not re-run the SQLite round-trip and the unarchive.
- **Test:** `MADSqlite3Tests MADDatabaseSqlite3DatabaseTests
  testArrayCachingIsEmptyAndCountForEmpty` and
  `testArrayCachingRepeatedReadsReturnTheCachedObject`.

### `MADDataTableFast`'s read transactions crash without a selects database
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:1062-1082`
- **Behavior:** `-beginReadTransaction` and `-commitReadTransaction` guard on
  `self.databaseForSelects->_database == NULL`, but a table built without a cache
  directory or cache delegate has `databaseForSelects == nil`: the ivar read through
  the nil object crashes before the handle guard is reached.  Constructing such a table
  and calling the pair took the test process down; the test now pins only the
  precondition (`databaseForSelects` is nil).
- **Why it matters:** The renderer's draw loop calls the pair around every page draw;
  any fast table that reaches a draw without a cache directory takes the app down.
- **Now:** both methods read `self.databaseForSelects` once and return when it -- or its
  handle -- is nil: a table with no selects connection has nothing to begin or commit,
  so the pair is a no-op there.  The property is declared nullable in the header, which
  it always was in fact.
- **Locked down by:** `MADDataTableFastSelectTests
  testReadTransactionsWithoutASelectsDatabaseAreANoOp` (renamed from
  `testReadTransactionsWithoutASelectsDatabaseAreNotSafe`, which could pin only the
  precondition because the call itself was the crash).  Against the old code the call
  still takes the test process down -- the run reports "Restarting after unexpected
  exit, crash, or test timeout" -- and passes against the fix.
- **Noted, not changed:** the sibling select paths (`-selectStatementForColumn:`,
  `-objectsForGroupKeys:`, `-runSelectQuery:`, `:1044`, `:1250`, `:1433`) dereference
  `databaseForSelects->_database` the same way, but each needs a selects connection to
  do anything at all, so none is reached on a table that has none.

### `MADDataTableFast -whereClauseForGroupKeys:` indexes past the sort descriptors
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:1167-1182`
- **Behavior:** The loop walks the group keys and reads `self.sortDescriptors[i]` at the
  same index; with fewer sort descriptors than group keys it walks off the end of the
  array and raises `NSRangeException`.  The pairing is also purely positional -- the
  group keys' values are matched to descriptors by index, not by any key lookup.
- **Why it matters:** The call comes from the group-key cache path
  (`-objectsForGroupKeys:`), where the two arrays are built from different sources; a
  mismatch is a crash rather than an empty clause.
- **Now:** the loop is bounded by `MIN(groupKeys.count, self.sortDescriptors.count)`:
  a group key at a position with no descriptor cannot be named -- the descriptor *is*
  the column -- so its pair is left out and the shortfall is logged rather than walked
  off the end.  The pairs that can be built are the same ones the old loop built.
- **Locked down by:** `MADDataTableFastSelectTests
  testFewerSortDescriptorsThanGroupKeysClipsToTheDescriptors` (renamed from
  `testFewerSortDescriptorsThanGroupKeysRaises`; against the old code it fails with the
  `NSRangeException` the entry describes) and
  `testGroupKeysProducePositionalColumnValuePairs`, unchanged.

### `MADArrayCaching` could build a cache URL from an empty identifier
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADArrayCaching.h:53-57`,
  `MADSqlite3/Source/MADArrayCaching.m:121`, `:284-290`
- **Behavior:** `-url` appended `"madac"` to `self.identifier` and passed the result
  straight to `URLByAppendingPathComponent:`.  `-stringByAppendingPathExtension:` answers
  nil for an empty identifier, and the URL API raises on nil, so an empty or missing
  identifier surfaced as a deep `NSInvalidArgumentException` while constructing the cache
  URL.  The class also inherited `-init`, which left the identifier nil.
- **Why it matters:** The identifier becomes the on-disk file name; without a designated
  initializer the class advertised a construction path that could never work.
- **Now:** `-initWithIdentifier:cachedDelegate:types:` is marked
  `NS_DESIGNATED_INITIALIZER`, `-init` and `+new` are `NS_UNAVAILABLE`, and an empty
  identifier trips `NSParameterAssert` at initialization.  `-url` still guards the
  nullable file name and answers nil rather than raising when assertion checking is
  disabled.
- **Test:** `MADDatabaseSqlite3DatabaseTests` constructs the class through the designated
  initializer; the full suite passes 89/89 (5 benchmarks skipped).

### `MADDataTableFast` passed possibly-nil values into paths that raise
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADDataTableFast.m:447`, `:562`, `:1132`
- **Behavior:** Three nullable values crossed a nonnull boundary and would raise when nil:
  - `url.URLByDeletingLastPathComponent.path` was passed to `-fileExistsAtPath:`;
  - `NSSortDescriptor.key` was passed to `-indexOfObject:`;
  - `self.lastDataForCacheId.object` was passed to `-initWithDictionary:`.
  The analyzer reported all three as `-Wnullable-to-nonnull-conversion`.
- **Why it matters:** A stored cache URL with no directory, a descriptor with no key, or
  a last-row cache holding nil each took the process down instead of producing a defined
  answer.
- **Now:**
  - the directory path is stored in a local and checked; an unresolvable stored URL falls
    through to recomputing the cache URL (and the log names the stored value, not nil);
  - a nil sort key raises `NSInvalidArgumentException` with a message naming the cause --
    the same exception `-indexOfObject:nil` raised, but with a usable diagnosis;
  - a nil last-row cached object falls through to the SQLite query that rebuilds the row;
    the invariant violation is logged once per process through `dispatch_once`, off the
    successful-read path.
- **Test:** `MADSqlite3Tests` 89/89 (5 benchmarks skipped), including
  `MADDataTableFastSelectTests` and the database suite.

### `MADQueryCacheAddRow` built its placeholder list with `strcat`
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADQueryCacheAddRow.m:100-112`
- **Behavior:** The `?` list for the bulk insert was built with `strcat(buf, ", ?")`
  into a fixed-size stack buffer, while the write position was tracked separately in
  `buf_ptr`.  The analyzer reported `security.insecureAPI.strcpy` (CWE-119).
- **Why it matters:** The buffer is sized exactly for `n` placeholders, so the existing
  arithmetic cannot overflow, but the append itself was unbounded and its length was
  assumed rather than returned.
- **Now:** `buf_ptr = (int)strlcat(buf, ", ?", sizeof(buf));` bounds the append and takes
  the new length from the call.  The output is byte-identical under the existing sizing;
  the Linux image's glibc 2.39 provides `strlcat`.
- **Test:** the cache write paths in `MADDatabaseSqlite3DatabaseTests`; the Linux build is
  the cross-platform gate for the libc call.

## MADBarcodes

### `MADBarcode -drawInRect:` doubles `rect.origin` when `self.center` is `YES`
- **Status:** Fixed 2026-10-29.
- **Where:** `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcode.m:566-571`
- **Behavior:** `-drawInRect:` initializes `CGFloat x = rect.origin.x;` and
  `CGFloat y = rect.origin.y;`, and then inside `if (self.center)` executes:
  ```objc
  x += CGRectGetMidX(rect) - (bitmapWidth * skewValue) / 2.0000f;
  y += CGRectGetMidY(rect) - (bitmapHeight * skewValue) / 2.0000f;
  ```
  Because `CGRectGetMidX(rect)` is `rect.origin.x + rect.size.width / 2.0`, using `+=`
  instead of `=` adds `rect.origin.x` and `rect.origin.y` a second time.
- **Why it matters:** Whenever `self.center` is `YES` and `rect.origin` is non-zero (for
  example, drawing a centered barcode directly into a page context at an element's frame
  rather than into a zero-origin bounds rect), the barcode is shifted right by an extra
  `rect.origin.x` and down by an extra `rect.origin.y`, drawing outside `rect`.
- **Now:** the centered branch assigns `x = CGRectGetMidX(rect) - ...` and
  `y = CGRectGetMidY(rect) - ...` directly.
- **Test:** `MADBarcodeTests testCenteredDrawWithNonZeroOriginPaintsInsideTargetRect`.

### MADBarcode's type-name dictionary has a duplicate key
- **Status:** Fixed 2026-10-20.
- **What:** The dictionary literal built in `MADBarcode.m` uses both
  `@(MADBarcodeTypeEan14)` (`:693`) and `@BARCODE_EAN14` (`:719`); the enum aliases the zint
  macro, so both box the value 72 and the second entry silently replaces the first --
  "Code 128 (EAN-14)" can never be returned.
- **Where:** `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcode.m:693,719`.
- **Evidence:** `-Wobjc-dictionary-duplicate-keys`.
- **Now:** the redundant `@(MADBarcodeTypeEan14)` entry is deleted, so the surviving
  `@BARCODE_EAN14` entry supplies the type's single name, "EAN-14".
- **Test:** `MADBarcodeTests testDictionaryNamesAreWellFormed`.

### Two symbology classes initialize with another class's type
- **Status:** Fixed 2026-10-20.
- **Where:** `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcodeQrCodeIso18004.m` (init and
  `+type` both return `MADBarcodeTypeOneCode`) and
  `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcodeCode128Iso15417.m:145-161`
  (`MADBarcodeCode128Ean128`'s init assigns `[MADBarcodeCode128Hibc type]` -- HIBC Code
  128 -- while its `+type` says `MADBarcodeTypeEAN128`)
- **Behavior:** `+[MADBarcode newBarcodeWithType:MADBarcodeTypeQrcode]` builds an
  `MADBarcodeQrCodeIso18004` whose `barcodeType` is `MADBarcodeTypeOneCode`; the factory's
  `MADBarcodeTypeEAN128` case builds an `MADBarcodeCode128Ean128` whose `barcodeType` is
  `MADBarcodeTypeHibc128`.  `-drawInRect:` passes the instance's type straight to
  `barcode->symbology`, so each object draws a symbol other than the one it is named
  for -- QR code → USPS Intelligent Mail, GS1-128 → HIBC Code 128.
- **Why it matters:** Any feature that asks for a QR code or a GS1-128 barcode gets the
  wrong symbology and the wrong payload validation.  The exhaustive factory matrix found
  the second one; the other 63 mapped types round-trip correctly.
- **Test:** `MADBarcodeSymbologyTests testQrCodeClassClaimsTheOneCodeType` and
  `testEan128ClassClaimsTheHibcType`, with
  `testEveryMappedTypeRoundTripsExceptTheTwoKnownMismatches` covering the rest.
- **Now:** `MADBarcodeQrCodeIso18004 +type` returns `MADBarcodeTypeQrcode`, and
  `MADBarcodeCode128Ean128 -init` assigns `[MADBarcodeCode128Ean128 type]`.  `+type` is
  also declared on `MADBarcode` (the base answers 0), so a picker can ask a class for its
  type without a private-selector warning.  The two pinning tests became
  `testQrCodeClassClaimsTheQrType` and `testEan128ClassClaimsTheEan128Type`;
  `testEveryMappedTypeRoundTripsExceptTheTwoKnownMismatches` dropped its skip and became
  `testEveryMappedTypeRoundTrips`, which now covers all 65 mapped types.

### `MADBarcodeInternationalStandardBookNumberIsbn +type` calls itself
- **Status:** Fixed 2026-10-20.
- **Where:** `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcodeInternationalStandardBookNumberIsbn.m`
- **Behavior:** The class method's body is
  `return [MADBarcodeInternationalStandardBookNumberIsbn type];` -- itself, so any call
  recurses until the stack is exhausted.  The initializer is fine (it assigns
  `MADBarcodeTypeIsbnX` directly), so the factory path works; only the class-method
  accessor is a trap.
- **Why it matters:** A generic caller enumerating symbology classes for their `+type`
  (the obvious way to build a picker) takes the process down on the ISBN entry.
- **Test:** `MADBarcodeSymbologyTests testIsbnClassInitializesToItsOwnType` exercises the
  factory path only; `+type` is deliberately not called.
- **Now:** `+type` returns `MADBarcodeTypeIsbnX`.  The factory-path test is unchanged, and
  the new `MADBarcodeSymbologyTests testIsbnClassTypeReturnsItsOwnType` calls `+type`
  directly.

### `MADBarcode`'s NSCoding round trip loses everything
- **Status:** Fixed 2026-10-20.
- **Where:** `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcode.m:376-408`
- **Behavior:** `-encodeWithCoder:` writes every property under the same empty key
  (`@""`), so only the last value survives in the archive; `-initWithCoder:` ignores the
  decoder entirely and just calls `[super init]`.  A decoded barcode is therefore a
  default instance of the right class -- not even the subclass's `-init` defaults apply,
  because `[super init]` skips them.  The class conforms to `NSCoding`, not
  `NSSecureCoding`, so secure archiving rejects it outright.
- **Why it matters:** Nothing archives a barcode today, so this is latent; it would bite
  the first time one is persisted.
- **Test:** `MADBarcodeTests testNSCodingRoundTripLosesTheState`.
- **Now:** every `MADBarcodeProtocol` property, the two inputs (`input`, `primaryData`),
  and the subclass state (`name`, `detailsSegueIdentifer`, `has2dComponent`,
  `hasOptionalInput`, `center`, `width`, `has2dComponentType`, `rotate`) are encoded
  under their own string keys and decoded back; `-initWithCoder:` dispatches through
  `[self init]` so the subclass's own initializer runs before the archived values are
  applied.  The class declares
  `NSSecureCoding` and decodes strings with `-decodeObjectOfClass:forKey:`.  A workspace
  grep found no archiver use with a barcode object, so the old format needs no
  compatibility path.  The pinning test became
  `testNSCodingRoundTripPreservesTheState`.

### `MADBarcode -drawInRect:` copies user input into `primary[128]` unchecked
- **Status:** Fixed 2026-10-20.
- **Where:** `MADBarcodes/MADBarcodes/MADBarcodes/MADBarcode.m:492`
  (`strcpy(barcode->primary, primaryData)`), against
  `Compressor/library/zint/include/zint.h:121` (`char primary[128]`)
- **Behavior:** When `has2dComponentEnabled` is on, the user's second input is copied
  with `strcpy` into zint's fixed 128-byte `primary` buffer -- no length check ahead of
  it, unlike the main payload which goes through `ZBarcode_Encode_and_Buffer`'s
  length-taking API.
- **Why it matters:** A primary-data string of 128 bytes or more overruns the struct.
  Not exercised in tests: the failure mode is memory corruption, not an assertion.
- **Test:** none, deliberately.
- **Now:** the UTF-8 length is compared with `sizeof(barcode->primary)` before the copy;
  an overlong value is logged, skips `ZBarcode_Encode_and_Buffer`, and takes the
  ordinary error path -- the error text is drawn when `showErrorMessage` is on and no
  symbol is drawn either way.  `MADBarcodeTests testOverlongPrimaryDataIsRefused` covers
  both settings with a 200-byte input.

## MADMySQL

### The fetch corrected a column's type from its first row
- **Status:** Fixed 2026-10-18 (commit `483a77259`).
- **Where:** was `MADMySQL/Source/MADMySQLFetch+DataTable.m`, the `MYSQL_TYPE_*_BLOB` fetch
  branch: on the first row it decoded the bytes, and when they read as UTF-8 it mutated the
  cache column's `type` to String (a dead NSNumber branch mutated it to Integer).
- **Behavior:** a column's type depended on the content of its first row, and the cache
  table had already been created under the original affinity when the type changed.  Under
  the group-key contract (one canonical class per declared type, enforced at the bind) a
  type decided per row cannot stand.
- **Now:** TEXT and BLOB share the blob-ish protocol types; the column's charset is
  what tells them apart -- binary (63) is a BLOB, anything else is TEXT.  The decision now
  happens once in `+[MADMySQLFetch dataColumnForFieldName:mySqlField:]`, before the table is
  created, and the fetch branch stores bytes for a BLOB column and decodes UTF-8 for a TEXT
  column (empty text stores NULL, as before -- an empty NSData has no bytes).  A binary
  BLOB whose bytes happen to decode as UTF-8 is now data rather than text -- the correct
  reading, and a user-visible change for such columns.
- **Test:** the live suite (`MADMySQLLiveTests`) exercises the fetch; no content-based
  fixture exists for a binary blob that decodes, so the charset decision is pinned by the
  bind-path contract tests in `MADSqlite3Tests/MADDatabaseSqlite3BindingTests.m` instead.

### `MADMySQLFetch+DataTable`: no non-SELECT statement could ever execute
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m`
- **Behavior:** `mysql_stmt_bind_result` was called unconditionally. For any
  statement with `field_count == 0` — every `INSERT`, `UPDATE`, `DELETE`,
  `CREATE`, `DROP` — it fails client-side with code 3534, which aborted the call
  before `mysql_stmt_execute` was reached. All DDL and DML through `MADMySQLFetch`
  silently did nothing.
- **Why it matters:** `MADDatabaseMySQL -executeSQL:...` and the
  `MADMySQLInsert`/`MADMySQLUpdate`/`MADMySQLDelete`/`MADMySQLTruncate` builders all route
  through this path, so the whole write side of the MySQL driver was dead.

### `MADMySQLFetch+DataTable`: row loop spun forever on a fetch error
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m`
- **Behavior:** The row loop terminated only on `MYSQL_NO_DATA`. `mysql_stmt_fetch`
  returns `1` (`stmt_read_row_no_result_set` → `set_stmt_error`) rather than
  `MYSQL_NO_DATA` for a statement with no result set, so the loop never exited.
  Found by stack-sampling a test run pinned at 98% CPU.
- **Why it matters:** One bad statement hung the app thread with no error and no
  way out. The loop now ends on any result that is neither a row nor a truncation.

### `MADMySQLFetch+DataTable`: `MYSQL_TYPE_INT24` (MEDIUMINT) read 4 bytes as 8
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m`, `-fetchResultsFromConnection:`
- **Behavior:** The `MYSQL_TYPE_INT24` case had no `break` and fell through into
  the `MYSQL_TYPE_DECIMAL`/`MYSQL_TYPE_DOUBLE` case, which re-read the 4-byte
  `int` buffer as an 8-byte `double`. That is a heap over-read, and it overwrote
  the correct value with a garbage one.
- **Why it matters:** MEDIUMINT columns returned nonsense. Now covered live by a
  round-trip through a probe table.

### `MADMySQLFetch+DataTable`: bind and execute failures were never reported
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m`, `-fetchWithCommand:...`
- **Behavior:** Both failure branches built an `NSError` but never assigned it to
  the caller's `*error` out-parameter, so a failed bind or execute was
  indistinguishable from success. The nil-connection branch had the same problem.
- **Why it matters:** This is what made the DDL bug above invisible for so long:
  the statement did not run, and nothing said so.

### `MADMySQLFetch+DataTable`: `MYSQL_TYPE_NULL` left its out-parameters uninitialized
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m`, `-bindDataForStatement:andField:`
- **Behavior:** The `MYSQL_TYPE_NULL` case set only `buffer_type` and `buffer`,
  then fell through into `default:` and fired `NSAssert(NO, ...)`. The `length`,
  `error` and `is_null` pointers were left as uninitialized stack garbage, and the
  row loop dereferences `*bindings[x].is_null`.
- **Why it matters:** `SELECT NULL` — a literal `NULL` in any ad hoc query —
  asserted in debug builds and dereferenced a wild pointer in release.

### `MADMySQLFetch+DataTable`: bindings and statement leaked on the error paths
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m`, `-fetchWithCommand:...`
- **Behavior:** The `free()` calls and `mysql_stmt_close` sat inside the
  success-only branch, so a failed bind or execute leaked the `calloc`'d binding
  buffers and the `MYSQL_STMT` on every call.
- **Why it matters:** Leaks per failed statement. Became reachable once failing
  DML was able to run at all.

### `MADMySQLFetch`: `mySQLTypeForType` returned wrong names for three types
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch.m`
- **Behavior:** `MYSQL_TYPE_MEDIUM_BLOB` and `MYSQL_TYPE_LONG_BLOB` both returned
  `"MYSQL_TYPE_DECIMAL"` (copy-paste), and `MYSQL_TYPE_LONGLONG` had no case at
  all and fell through to `"Unknown"`.
- **Why it matters:** Diagnostics only, but this is the string in the
  `NSAssert` message for unmapped types, so it actively misleads debugging.

### `MADDataTypeMySQL` mapping is lossy for three types
- **Status:** Fixed (all three decided — two corrected, one kept on purpose)
- **Where:** `MADMySQL/Source/MADDataTypeMySQL.m`
- **Behavior:** `MYSQL_TYPE_TIME` mapped to `MADDataTypeDateTime` (not the dedicated
  `MADDataTypeTime`); `MYSQL_TYPE_NULL` maps to `MADDataTypeNumber` (not
  `MADDataTypeNull`); `MYSQL_TYPE_INT24` mapped to `MADDataTypeInteger` (not
  `MADDataTypeInt24`). All three dedicated enum cases exist.
- **Caller analysis (2026-10-01), and the decision for each:**
  - **INT24 — corrected.** Every consumer groups `MADDataTypeInt24` with
    `MADDataTypeInteger` (`MADDatabaseField.m -isDataTypeNumeric`, the sqlite3 bind
    switch, `RptqDocumentElement+Extras.m:1074` value formatting), so using the
    dedicated case is behaviour-neutral and more accurate. Tests updated:
    `MADMySQLTests.m`, `MADMySQLLiveTests.m:594`.
  - **TIME — corrected.** `MYSQL_TYPE_TIME` now maps to `MADDataTypeTime`. The
    mapping was reachable (`MADDatabaseMySQL.m:247` sets every schema field's
    `fieldType` from it) and wrong in a way that showed: `MADMySQLFetch+DataTable.m:431`
    builds the value from hour/minute/second alone, so the `NSDate` carries whatever
    date the calendar defaults to, and `RptqDocumentElement+Extras.m:1008-1076`
    rendered `MADDataTypeDateTime` through `dateTimeformatter` — a date part the value
    never had. `MADDataTypeTime` is the live case, not a dormant one: the SQL Server
    driver has produced it since long before this and its live suite asserts it
    (`MADDatabaseSQLServer.m:174`, `:251`), so the clock-only branch is exercised.
    The only user-visible change is that a MySQL TIME column now reads as a clock
    rather than "1/1/01, 1:45 PM". Test updated: `MADMySQLTests.m`.
  - **NULL — kept, on purpose.** `MYSQL_TYPE_NULL` stays `MADDataTypeNumber`.
    `MADDataTypeNull` is not a column type at all: it is the *binding* null,
    produced by `MADDatabaseDataBinding.m:141`/`:157` for a null parameter and
    consumed by `MADQuery+Sqlite3.m:66`. It has no display case in
    `RptqDatabaseSchemaField+Extras.m`, so a schema field carrying it renders as
    "Type 24" (`MADRptqDatabaseTests.m:45`). A column whose native type is NULL can
    never hold a value, so the mapping only chooses a schema label and a formatting
    branch, and `MADDataTypeNull` would be wrong for both. This is a decision, not a
    deferral. Pinned by `MADMySQLTests.m` `-testDataTypeForNativeTypeMapsNullToNumber`.

### `MADMySQLFetch+DataTable` comment claims SMALLINT/MEDIUMINT/BIT are unsupported
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m:139`
- **Behavior:** The comment block above the binding loop says these types are
  "not handled currently - exception will occur if used", but all three have
  `bindDataForStatement:` cases and fetch cases and work correctly.
- **Why it matters:** The comment discourages using types that are fine.
- **Now:** the three lines name the binding each type actually goes through
  (`MYSQL_TYPE_SHORT`, `MYSQL_TYPE_INT24`, `MYSQL_TYPE_BIT`), matching the
  comment's own style for the entries above them.

### A backslash in a MySQL literal is an escape character, so ANSI quoting alone is wrong
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADDatabaseMySQL.m` (`-newSafeLiteral:`, and the
  connection lifetime in `-connectWithConnection:credentals:connectionError:`,
  `-executeSQL:fieldKeys:onConnection:intoResultTable:withError:`,
  `-executeQuery:withDataTable:andError:`, `-getTables:` and `-closeConnection:`)
- **Behavior:** `-newSafeLiteral:` inherited the base's ANSI quoting from `MADDatabase`
  — `'…'` with the interior quote doubled — which is right for SQLite and for T-SQL but
  not for MySQL, where a backslash inside a literal is an escape character. The value
  `C:\temp` was written as `'C:\temp'` and read back by the server as `C:<TAB>emp`.
  Measured, not reasoned about: the failure output of the test below prints
  `("C:\temp") is not equal to ("C:	emp")` with the tab in it. The escape was recorded in
  the `MADQueryPredicate` / `MADQueryCacheSelectGroupKeys` entry above and left open there
  because the fix needed something this driver did not have.
- **Why it matters:** `mysql_real_escape_string` is the only thing that knows what a given
  session makes of a backslash, and it needs a live connection. This driver opened a
  connection per query and let it go without ever keeping it on `self`, so by the time the
  SQL builder ran `-newSafeLiteral:` there was nothing to ask. Every filter on a value
  containing a backslash — a UNC path, a Windows path, a regular expression — silently
  compared against a mangled string, and a value crafted to end its own literal had
  nothing stopping it.
- **Now:** the connection is held on `self` for as long as the query is being built and
  run: `-connectWithConnection:credentals:connectionError:` keeps the session it opened,
  and the query entry points that came through it let it go again — `-executeSQL:…`,
  `-executeQuery:withDataTable:andError:`, `-getTables:` and `-closeConnection:`, each
  guarded by `dbconn == self.liveConnection` so a connection the driver does not own is
  never dropped. The driver still holds no idle connection; only the window between
  opening and running changed. `-newSafeLiteral:` escapes through that session when it is
  there, and falls back to the base when it is not (SQL built with no session open, such
  as a preview that never connects), which is what the driver emitted before and is no
  worse for such a value than it ever was. The handle is still freed by
  `MADMySQLConnection -dealloc`: `mysql_init` is handed memory this side `calloc`'d, so the
  client's `free_me` is false and `mysql_close` does not free it.
- **Test:** `MADMySQLLiveTests testNewSafeLiteralEscapesABackslashThroughTheLiveSession`
  and `testNewSafeLiteralEscapesAnApostropheThroughTheLiveSession`. Each connects the way
  a query does, asks the driver for the literal and then has the server read it back —
  `SELECT <literal> AS v` — because only the server's reading proves the escape. Both were
  confirmed to fail against the old behaviour, printing the tab. The offline
  `MADMySQLTests testNewSafeLiteralWithoutASessionFallsBackToAnsiQuoting` pins the
  no-session path, backslash and all, so the limitation is stated rather than implied.

### `MADMySQLUpdate -execute` raises an out-of-bounds string exception instead of its own error
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLUpdate.m:56-62` (the three guards in `-execute`)
- **Behavior:** Both buffers are built with a leading separator and then trimmed with
  `deleteCharactersInRange:NSMakeRange(0, 2)` / `NSMakeRange(0, 4)`.  Nothing forces
  either buffer to have that many characters:

  - no `rowData` (or an empty dictionary) → the column list is still empty → the
    two-character delete raises `NSInvalidArgumentException` ("Range or index out of
    bounds");
  - `rowData` but no `qualifier` → the WHERE clause is still empty → the four-character
    delete raises the same way.

  The class intends to report "table must be specified" (it does, for a missing table)
  and needs the equivalent for a missing qualifier, but neither guard is reached.
- **Why it matters:** An update built without a qualifier is the classic "forgot the
  WHERE clause" mistake; instead of a diagnostic it takes the process down with an
  exception that names `__NSCFString`, not the caller's mistake.  (Losing the qualifier
  *silently* would be worse — the error is the point.)
- **Now:** `-execute` guards both before either buffer is built: no row data and no
  qualifier each raise the class's own `MADMySQLException` -- *row data must be specified
  to perform an update* and *a qualifier must be specified to perform an update* -- in
  the same nil-connection form as the table guard beside them.  The 2026-10-25
  connector rewrite rebuilt the statement without the leading-separator trims, so the
  buffers the old code trimmed no longer exist; the guards, their strings and the
  tests stand unchanged, and the "forgot the WHERE clause" update is refused with a
  diagnostic instead of an `__NSCFString` range exception.
- **Locked down by:** `MADMySQLUpdateTests testExecuteWithoutRowDataRaisesTheUpdatesOwnError`
  (renamed from `testExecuteWithoutRowDataRaisesAnInvalidArgumentException`) and
  `testExecuteWithAnEmptyRowDataDictionaryRaisesTheSameWay`, both confirmed failing
  against the old code, plus the new
  `testExecuteWithoutAQualifierRaisesTheUpdatesOwnError`, whose uncaught
  `NSInvalidArgumentException` also fails the old code.  The live
  `MADMySQLLiveTests testUpdateWithoutAQualifierRaisesTheUpdatesOwnError`
  (renamed) runs the same guard against a real server -- it now raises before the
  session call the old crash needed, but it keeps the live connection in the loop.
  Both Linux ports carry the same tests.

### `MADMySQLConnection +connectToServer:error:` wrote through a NULL error pointer
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLConnection.m:56-64` (`+connectToServer:error:`)
- **Behavior:** After `internal_connectToServer:outError:` returned a non-nil
  `connectionError`, the method did `*error = [connectionError copy]` without checking
  `error`.  `internal_connectToServer:outError:` and the neighbouring `:157` both treat
  the pointer as optional, so `+connectToServer:error:NULL` against an unreachable server
  dereferenced NULL and took the process down.  The analyzer reported it as
  `osx.cocoa.NSError`.
- **Why it matters:** A caller that only wanted the connection result had no safe way to
  opt out of the error object.
- **Now:** the write is guarded by `if (error != NULL)`.  Every caller that passes
  an error pointer behaves exactly as before; a NULL pointer asks for no error at all.
- **Test:** `MADMySQLTests testConnectToServerWithNoListenerAndANULLErrorPointerDoesNotCrash`
  (new; the old code crashes on it) and `testConnectToServerWithNoListenerFailsCleanly`
  for the non-NULL path.

### `MADMySQLConnection`'s transaction toggles crashed on a connection with no handle
- **Status:** Fixed by the first-party connector rewrite (2026-10-25, `c46201465`)
- **Where:** `MADMySQL/Source/MADMySQLConnection.m:157-186` (`enableTransactions`,
  `disableTransactions`, and the commit/rollback pair beside them)
- **Behavior:** The old class left its handle NULL after `-init`, and the toggles called
  `mysql_autocommit` / `mysql_commit` / `mysql_rollback` without checking it.
  `mysql_autocommit` dereferences the handle, so `[[MADMySQLConnection alloc] init]`
  followed by `-enableTransactions` crashed the process (verified: the test process died
  at that call, with no exception to catch).
- **Why it matters:** Only latent.  Every production path got its connection from
  `+connectToServer:…`, which answers `nil` rather than a handle-less object, and no
  in-tree caller invoked the transaction methods — they are API for the query cache and
  the portable store.  The trap was that the class is `init`-able and looked usable;
  note that the neighbouring accessors (`-errorNumber`, `-errorText`) were already
  NULL-safe, which is what made the omission look inconsistent rather than deliberate.
- **Now:** the rewrite's `-init` allocates the handle up front (`calloc` + `mysql_init`,
  freed by `-dealloc`), so every mutating session command has a handle to fail against
  and the toggles raise `MADMySQLException` (the commit/rollback pair their own
  subclasses) instead of dereferencing NULL.  A server-less connection now raises a
  catchable exception where it used to take the process down.
- **Test:** `MADMySQLTests testErrorAccessorsOnAConnectionWithoutAServer` and
  `testTransactionsFlagStartsOff` still pin the safe half.  The old crash could not be
  asserted — it terminated the test process, so there is nothing to catch.

### `MADMySQLFetch+DataTable` read an uninitialised `MYSQL_BIND` in its default case
- **Status:** Fixed
- **Where:** `MADMySQL/Source/MADMySQLFetch+DataTable.m:499`, `:668`
  (`+bindDataForStatement:andField:`)
- **Behavior:** `MYSQL_BIND binding;` was uninitialised, and the `default:` case evaluated
  `mySQLTypeForType(binding.buffer_type)` inside `NSAssert` before assigning anything.
  The analyzer reported `core.CallAndMessage`.  The default case also returned a struct
  whose `length`, `error` and `is_null` fields were uninitialised.
- **Why it matters:** Reaching the default case (an unsupported column type) read
  indeterminate memory; in Debug the assertion itself did.
- **Now:** `MYSQL_BIND binding = {0};` zero-initialises the struct, so every field the
  switch does not assign is zero on every path.  The `MYSQL_TYPE_NULL` case still fills
  the three out-parameter buffers.  The only observable difference is the Debug assertion
  text on the unsupported-type path (it now names DECIMAL, enum 0, instead of garbage).
- **Test:** the live suite's SELECT NULL and type-conversion cases; the default path is
  unreachable with the SQL types the driver supports.

### `MADDatabaseMySQL -closeConnection:` and `MADMySQLConnection -dealloc` both `mysql_close` the handle
- **Status:** Fixed (2026-11-28, commit `0e5176df6`)
- **Where:** `MADMySQL/Source/MADDatabaseMySQL.m:397-403` and `MADMySQL/Source/MADMySQLConnection.m:79-85`
- **Behavior:** `-closeConnection:` calls `mysql_close` on the connection's handle, and the
  connection's own `-dealloc` calls `mysql_close` on the same handle again when the object
  dies. The handle's storage is calloc'd by the connection and `free_me` is false, so
  neither call frees the struct -- but each call frees the session's internal buffers, so
  the second is a double free.
- **Why it matters:** Only latent. Every other path drops the connection without
  `-closeConnection:`, so the single close in `-dealloc` is the common case; the import
  path (`MADOperationCreateDocumentImportSchema.m:246,293`) is the only caller that
  closes and then releases. Recorded during the connector rewrite so the next reader does
  not mistake the arrangement for one that was checked.
- **Fix sketch (2026-11-28):** make the close idempotent rather than remove either
  call. The implementation uses a `handleClosed` flag on the connection rather than
  NULLing the handle pointer, because the calloc'd struct must stay for `-dealloc` to
  free; the flag is what prevents the second `mysql_close`. That keeps the import
  path's explicit close and the common dealloc-only path, and needs no rebuild of the
  MySQL client -- it is Objective-C ownership bookkeeping at two sites.
- **Fix (2026-11-28):** `MADMySQLConnection` now owns one idempotent `-closeHandle`;
  `-closeConnection:` calls it instead of `mysql_close`, and `-dealloc` calls it before
  freeing the struct.
- **Test:** `MADMySQLLiveTests testCloseConnectionThenReleaseDoesNotDoubleClose`
  (skips when no server is reachable).

### BUG-018 — Documented flat MADQL source-local ORDER BY is refused on MySQL
- **Component:** MADQL flat query execution / MySQL source-local ordering
- **Status:** Fixed (verified on PR head `23d15f2fd3aacdb138a3a90130c4d9e033273c1c`)
- **Where:** `MAD/Source/MADQL/MADQLExecutor.m` (source-local ordering equivalence guard near lines 5079 and 7641), `docs/project/design/MADQL_STAGE3D.md` (documented conservative `null_ordering_unavailable` note), and the flat pipe/file example path (`mad madql run - --bindings ...`).
- **Evidence:** A single-source flat query with `ORDER BY e.emp_no ASC` against the live disposable MySQL Employees database fails in both piped-stdin and file forms with `E_UNSUPPORTED` reason `null_ordering_unavailable` ("A source-local order with NULLS placement is not shown equivalent for this driver; lower with a derived query or use SQLite/PostgreSQL"). The identical program succeeds with exact native comparison on SQLite (pipe and file) and on live PostgreSQL (flat and join), where source-local ordering is accepted. A derived-query wrapper with local `ORDER BY` on the same MySQL source publishes and matches the independent native digest for 303,576 rows (Stage 3E.2D D2). The refusal is explicitly documented as conservative in `MADQL_STAGE3D.md`, but the simple documented flat form therefore does not work on MySQL without rewriting.
- **Reproducer:** Create a MySQL binding `hr` and run `printf 'SELECT e.emp_no, e.first_name FROM hr.employees AS e ORDER BY e.emp_no ASC;\n' | mad madql run - --bindings live-mysql-sources.json --json`; it exits with `E_UNSUPPORTED` / `null_ordering_unavailable`. The same program from a file produces the identical refusal.
- **Impact:** Users following the documented flat query form on MySQL cannot execute a valid ordered query; the error is actionable and conservative but asymmetric with SQLite/PostgreSQL, and the only recorded workaround is wrapping the source in a derived query with a local order. No SQL semantics change was made in Stage 3E.2D.
- **Next decision / missing proof:** Decide whether MySQL (and SQL Server) should implement equivalent NULLS-placement lowering or whether the limitation should remain and be made prominent in the flat-query documentation/examples; add a compact SQLite/native parity regression and retain the live MySQL reproducer. Related: `MADQL_STAGE3D.md`; no production change authorized by the Stage 3E.2D diagnostic scope.
- **Now:** Fixed on the PR head: one shared ordering strategy/terms drives planning, validation and SQL generation; MySQL/SQL Server use native direction when placement matches implicit NULL-lowest order and otherwise a deterministic null-rank CASE term before the directed value, with output aliases resolved to bound dialect-quoted source fields and hidden keys projected before LIMIT/TOP. SQLite/PostgreSQL keep native clauses; unsupported drivers/expressions still refuse `null_ordering_unavailable`.
- **Test:** `MAD/MADTests/MADQLTests.m`, `Linux/Tests/MADQLTests.m`, `Windows/Engine/Tests/MADQLTests.m` (`testSourceOrderLoweringAcrossDrivers`), `CLI/Tests/run-flat-pipe-regression.py`; live Stage 3E.2E matrix in private evidence (MySQL Employees 300,024 rows native digest parity, deterministic SQLite/MySQL/SQL Server fixture, PostgreSQL control).
- **Commit:** Commit `23d15f2fd3aacdb138a3a90130c4d9e033273c1c` (PR head).


## MADTdsClient

### `-getTables:` passed the process wrapper to freetds as if it were a `DBPROCESS`
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:241`
- **Behavior:** `-connectWithConnection:credentals:connectionError:` returns a
  `MADDatabaseProcessSQLServer` that wraps the `DBPROCESS`, but the code
  bridge-cast that object straight to `DBPROCESS *` and handed it to `dbcmd()`.
  freetds then realloc'd at an offset inside the Objective-C object instead of
  its command buffer, and every call aborted the process:
  `tds_realloc → dbcmd → -[MADDatabaseSQLServer getTables:]`. The wrapper is now
  unwrapped with `-process` before the first freetds call.
- **Why it matters:** The method could never work, and it takes the whole host
  process down rather than returning an error — the connection-creation flow is
  the one place it is called.

### Every `DECIMAL` / `NUMERIC` value is lost or corrupted
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1043`
  (`case SYBDECIMAL: case SYBNUMERIC:`)
- **Behavior:** The separator-detection block derives a "separator" by trimming
  decimal digits off both ends of the value string, then only ever assigns the
  working copy when that bogus separator differs from the locale separator:

  ```objc
  NSString *objectStr2 = nil;
  if (tdsDecimalSeperatorMatchesCocoaDecimalSeperator == NO) {
      objectStr2 = [objectStr stringByReplacingOccurrencesOfString:...];
  }
  NSDecimalNumber *decimalNumber = [[NSDecimalNumber alloc] initWithString:objectStr2];
  ```

  When no replacement is wanted `objectStr2` stays `nil`, and
  `-initWithString:` on `nil` returns `notANumber`. The value is discarded.
  The negative case is worse: the derived separator for `"-2.5"` is the literal
  `"-2."`, which occurs inside the string being rewritten, so `"-2.5"` becomes
  `".5"` and is reported as `0.5` — a plausible number that is silently wrong.
- **Verified against the server:** `sqlcmd` returns 3.5, 1.00 and 123.456 for
  the expressions the tests use; the loss is in the framework.
- **Why it matters:** Any report built on a `DECIMAL` or `NUMERIC` column shows
  `NaN`, or a wrong value with no indication anything failed.
- **Now:** the separator is found by scanning for the first character that is
  neither a digit nor a leading sign, so `"-2.5"` yields `"."` rather than
  `"-2."`; the working copy of the value string defaults to the value itself
  instead of `nil`; and the substitution runs only when there is a separator to
  substitute. `-2.5`, `3.5`, `1.00` and `123.456` all decode to their server
  values.
- **Test:** `testSelectDecimalReturnedValues` and
  `testSelectNegativeDecimalKeepsItsSign` (renamed from the characterization
  tests `testSelectDecimalReturnsNotANumber` /
  `testSelectNegativeDecimalReturnsCorruptedValue`), plus the DECIMAL column of
  `testTypeConversionRoundTrip`.

### `-fieldsForTable:connection:error:` feeds sybdb type codes into a table of SQL Server type ids
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1993`
- **Behavior:** The query selects `sys.columns.system_type_id` and passes it to
  `+dataTypeForNativeType:`, which is written against sybdb (`SYB*`) codes. The
  two numbering schemes overlap only for the legacy types, so the mapping is
  right by coincidence where it is right at all. `DECIMAL` is 106 in both — and
  106 has no case, so it falls to `default` and reports `String`. `VARBINARY` is
  165, which is not a sybdb code at all, so it also reports `String`. Unlike the
  query path there is no `SYBDECIMAL → SYBNUMERIC` rewrite here to save it.
- **Now:** a dedicated `+dataTypeForSystemTypeId:` (`.m:226`) maps
  `sys.columns.system_type_id` onto `MADDataType` on its own terms, and
  `-fieldsForTable:` calls it. `Weight` (106) is `MADDataTypeDecimal` and
  `ThumbNailPhoto` (165) is `MADDataTypeBlob`.
- **Test:** `testFieldsForTableMapsDecimalAndBinary` (renamed from
  `testFieldsForTableMisreportsDecimalAndBinaryAsString`), plus the new
  `+dataTypeForSystemTypeId:` cases in `MADTdsClientTests.m`.

### `+dataTypeForNativeType:` has no case for several live SQL Server types
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:156`
- **Behavior:** `SYBDECIMAL` (106), `SYBDATE` (49), `SYBTIME` (51), `SYBMONEY4`
  (122), `SYBMSDATE` (40), `SYBMSTIME` (41), `SYBMSDATETIME2` (42),
  `SYBMSDATETIMEOFFSET` (43), `SYBBIGDATETIME` (187) and `SYBBIGTIME` (188) all
  reach `default` and become `MADDataTypeString`. On the query path
  `-runSQL:` rescues `SYBDECIMAL` and `SYBMONEY4` by rewriting the code before
  calling this method, but nothing rewrites the post-2005 date/time types.
- **Why it matters:** `DATE`, `TIME`, `DATETIME2` and `DATETIMEOFFSET` columns
  are typed as strings, so date grouping, formatting and comparison in the
  designer do not apply to them.
- **Now:** all ten codes have a case. `SYBDECIMAL` joins `SYBNUMERIC` as
  `MADDataTypeDecimal`; `SYBMONEY4` joins the other money codes as
  `MADDataTypeFloat`; `SYBDATE`/`SYBMSDATE` are `MADDataTypeDate`;
  `SYBTIME`/`SYBMSTIME`/`SYBBIGTIME` are `MADDataTypeTime`; and
  `SYBBIGDATETIME`/`SYBMSDATETIME2`/`SYBMSDATETIMEOFFSET` are
  `MADDataTypeDateTime`.
- **Now (2026-10-01, values):** the modern codes carry their values too, and need
  no bind array to do it. freetds keeps each one in the row buffer in a layout
  only the type code explains, so the row conversion hands the buffer straight to
  `dbanydatecrack()` together with the column's own type code; a NULL reads back
  as a null pointer, the same signal the `SYBDATETIME` case already relied on.
  This is the call freetds makes for itself when it prints such a column
  (`src/dblib/dblib.c`, `dbspr1row`). Binding was the wrong shape: the bind
  constants for these codes write a *converted* layout, not the one
  `dbanydatecrack()` reads.
- **Test:** `testDataTypeForNativeTypeMapsModernDateTimeFamily`,
  `testDataTypeForNativeTypeMapsNumericToDecimal` and
  `testDataTypeForNativeTypeMapsMoneyAndFloatingPointToFloat` in the offline
  suite, and `testSelectModernDateTimeTypes` (values) and
  `testSelectModernDateTimeTypesNull` (NULLs) live.

### Every SQL `DATETIME` reads back one month late
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1330` and `:1354`
  (`case SYBDATETIME` and `case SYBDATETIMEN` in the row conversion)
- **Behavior:** both cases did `comps.month = dateinfo.datemonth + 1`. The record
  freetds fills in has *already* been shifted to the 1-based Microsoft month
  before it is returned — `dblib_datecrack()` bumps `datemonth` when the
  `DBPROCESS` is in MS mode, which this build is — so the extra `+ 1` counted
  January twice. Measured against the live server:
  `CAST('2020-01-15T13:45:00' AS DATETIME)` came back as February, and
  `CAST('2020-12-15T13:45:00' AS DATETIME)` came back as **2021**-01-15.
- **Why it matters:** every `DATETIME` and `SMALLDATETIME`-family value from SQL
  Server was shifted a month, and a December value also moved a year, in a
  shipping driver. Nothing downstream compensates: the shift is invisible in the
  value and only shows when a report is compared with the database.
- **Now:** both cases read `dateinfo.datemonth` as it arrives, with a comment
  giving the reason. Found while fixing the post-2005 date/time values above,
  which go through the same freetds record.
- **Not changed:** `SYBDATETIME4` does not use the cracked record — it does its
  own day/minute arithmetic — so it is unaffected. Its base date is another
  matter; see the note below.
- **Test:** `testSelectClassicDateTimeKeepsItsMonth` live, which pins January
  staying January and December staying in its own year.

### `-connectWithConnection:credentals:connectionError:` never reports its error
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1593`
- **Behavior:** `error = &dberror;` rebound the parameter to a local, so the
  caller's out-parameter was never written. It also meant the surrounding
  `if (error && dberror)` was always true when a failure occurred, so the
  `else` branch that would have produced the wrapper was skipped and the method
  returned `nil` — the only failure signal the caller got.
- **Why it matters:** Callers pass an `NSError **` and got back nothing, so a
  failed connection was indistinguishable from any other nil return. This was
  one of the two causes of the silent SQL Server create-report failure.
- **Now:** the method writes the underlying `dberror` through to the caller's
  pointee (guarded on non-NULL) and still inserts it into `self.errors`.
- **Test:** `testConnectWithConnectionReportsErrorToCaller` (renamed from the
  characterization test `testConnectWithConnectionDoesNotReportErrorToCaller`),
  now asserting the error is non-nil and in the `MTDatabaseTds` domain.

### `-connect:andPassword:error:` dereferences `*error` without a NULL check
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1602`
- **Behavior:** The first statement of the failure path is
  `if (*error != NULL)`, and several later paths assign `*error` directly. A
  caller that passes `NULL` — which is the documented Cocoa convention for "I
  don't care" — crashes.
- **Why it matters:** Passing `NULL` is exactly what a caller who only wants
  the `DBPROCESS *` back would do.
- **Now:** the method takes an `NSError * __autoreleasing *err` that aliases the
  caller's pointee when there is one and a throwaway local when there is not,
  and every assignment goes through `*err`. The inverted `if (*error != NULL)`
  guard on the `dbinit` failure is gone with it.

### `-fieldsForTable:connection:error:` has dead error handling that dereferences a known-NULL pointer
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1993`
- **Behavior:** A branch reads
  `if (sqlReturnCode != SUCCEED && error == NULL) { if (error != NULL) {...} NSAssert(error == NULL, @"...", *error); }`
  — the inner test can never be true inside a block that already established
  `error == NULL`, and the assertion's message argument dereferences `*error`
  anyway.
- **Why it matters:** The failure this code was meant to handle is not reported
  at all; the code only looks like it is handled.
- **Now:** on a non-`SUCCEED` return the method writes a `3456`-coded
  `MADDomainTDS` error describing the syntax failure to the caller's pointee,
  guarded on non-NULL. `MADTdsClientLiveTests` exercises it against the server.

### `port` is never passed to freetds
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1602`
- **Behavior:** `MADDatabaseConnectionSQLServer` carries a `port` and includes it
  in `connectionString`, but `-connect:andPassword:error:` only calls
  `DBSETLUSER`, `DBSETLPWD`, `DBSETLAPP` and `DBSETLDBNAME`. `DBSETLPORT` is
  never called, so freetds always dials its default port.
- **Why it matters:** A SQL Server listening anywhere other than the default
  port cannot be reached, even though the connection UI lets the user type the
  port in. The live suite works only because the test instance is on 1433.
- **Now:** this freetds build exports no `DBSETLPORT`, so the port travels in
  the server string handed to `dbopen()` — `"host:port"`, which freetds parses —
  when the connection carries a non-zero port.

### `+newSafeQueryField:andTable:` does not split a schema-qualified table
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1730`
- **Behavior:** The method brackets the table name as a single identifier —
  `[[NSString alloc] initWithFormat:@"[%@].[%@]", tableName, fieldName]` — with
  no handling of a dot. `dbo.employees` therefore becomes
  `[dbo.employees].[emp_no]`, which is a table named `dbo.employees`, not a
  column of `dbo.employees`.
- **Why it matters:** Schema discovery returns schema-qualified names
  (`SalesLT.Customer`), so the generated SQL for any query built on a discovered
  table names a table that does not exist.
- **Now:** the table half goes through `+newSafeIdentifier:`, which brackets
  each dot-separated component: `dbo.employees` → `[dbo].[employees]`, so the
  result is `[dbo].[employees].[emp_no]`.
- **Test:** `testNewSafeQueryFieldSplitsSchemaQualifiedTable` (renamed from the
  characterization test `testNewSafeQueryFieldDoesNotSplitSchemaQualifiedTable`).

### `-executeQuery:withDataTable:andError:` discards its error
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:325`
- **Behavior:** It declared `NSError * __autoreleasing dberror = nil`, passed
  `&dberror` to the connect call, and then never read `dberror` or wrote
  `*error`. A connection failure returned `NO` with no explanation.
- **Why it matters:** Same as `-connectWithConnection:...` above: the caller's
  `NSError **` contract was not honoured. Together, these two were the whole of
  the reported "SQL Server fails silently" symptom —
  `MADOperationDatabaseTestConnection.m:166-183` now routes into
  `finishWithError:` with the real error instead of `finishWithError:nil`.
- **Now:** on a nil process the method writes `dberror` to the caller's error;
  on success it forwards the caller's `error` to `-runQuery:...`. Note
  `-runQuery:...` and `-executeSQL:...withError:` still do not populate their own
  error out-parameters for post-connection SQL failures — separate findings.

### REAL and FLTN result values were narrowed through float before the NSNumber
- **Status:** Fixed -- though the narrowing is not observable with SQL Server's own types.
- **What:** the `SYBREAL` and `SYBFLTN` cases of the result-building switch built their
  `NSNumber` with `initWithFloat:` from a `double` bind buffer; the compiler reported it as
  an implicit precision-losing conversion.  Both now use `initWithDouble:`, matching the
  `SYBFLT8` case next to them, which boxes the double directly.
- **Why it is safe:** a `SYBREAL` value is a 4-byte float by definition, so it is exactly
  representable either way, and SQL Server sends `FLOAT` as `SYBFLT8` (already correct).
  The change removes the narrowing for the case where `SYBFLTN` carries an 8-byte value --
  which a Sybase server can do -- not for any value today's server produces.
- **Evidence that nothing changed for SQL Server:** the live suite was run against the
  old `initWithFloat:` code and the new code and passes identically both ways.
- **Locked down by:** `MADTdsClientLiveTests -testSelectFloatKeepsDoublePrecision`, which
  guards the 8-byte FLOAT path; its comment records that the SYBREAL/SYBFLTN cases cannot
  be told apart by any value, so no test can discriminate them.
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1131-1150`.

### dbdatecrack is called with the sybase DBDATETIME under a microsoft DBDATEREC name
- **Status:** Fixed -- the type-name mismatch is real, but the vendor guarantees the layouts match.
- **What:** `MADTdsClient/Source/MADDatabaseSQLServer.m` copies each `SYBDATETIME` /
  `SYBDATETIMN` value into a malloc'd buffer and passes it to `dbdatecrack`
  (`:1327`, `:1355`).  FreeTDS types the buffer as `struct tds_sybase_dbdaterec *`
  while the call's third parameter is `DBDATEREC *`, which this build aliases to
  `struct tds_microsoft_dbdaterec *`; the compiler reports the mismatch on both
  calls.  The surrounding local (`dateinfo`, `:1323`) is declared with the sybase
  struct as well.
- **Why it was not changed in the first pass:** the FreeTDS sybase/microsoft struct
  duality decides the layout of the data `dbdatecrack` reads, so the correct form
  depends on which compatibility mode the vendored FreeTDS was built with -- a
  driver-correctness question, not a cast to add mechanically.  The code carries
  `// CORRECTED:` notes from an earlier pass, so the area is already sensitive.
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:1320-1360`.
- **Evidence:** `xcodebuild analyze` reports `-Wincompatible-pointer-types` on both
  `dbdatecrack` calls; the two are the only remaining instances of that diagnostic in
  the workspace.
- **Now:** FreeTDS's own header states that the sybase and microsoft date records are
  physically identical in memory, and `dbdatecrack()` casts one to the other itself.
  Both calls now carry an explicit `(DBDATEREC *)` cast, and a file-scope
  `_Static_assert(sizeof(struct tds_sybase_dbdaterec) == sizeof(DBDATEREC), ...)`
  keeps that vendor guarantee honest across a FreeTDS bump.  No layout or runtime
  behaviour changed; both analyzer warnings are gone.
- **Test:** the live suite's DATETIME/SMALLDATETIME cases, including
  `testSelectClassicDateTimeKeepsItsMonth` and `testSelectModernDateTimeTypes`.

### `-runSQL:...`, `-runQuery:...` and `-executeSQL:...withError:` dropped their SQL errors
- **Status:** Fixed
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m` (`-runSQL:onDataTable:fieldKeys:process:`,
  `-runQuery:onProcess:withDataTable:withError:`, `-executeSQL:fieldKeys:onConnection:intoResultTable:withError:`)
- **Behavior:** `-runSQL:` built three `NSError` objects in a local named `localError`
  and returned `NO` without exposing any of them; the method had no error out-parameter.
  `-runQuery:withError:` discarded the error from `-getSql:` and never wrote through its
  own `error` parameter, and `-executeSQL:...withError:` ignored its `error` entirely.
  A caller of `-executeQuery:withDataTable:andError:` saw `NO` with a nil error.  The
  analyzer reported the three `localError` stores as `deadcode.DeadStores` because
  nothing read them.
- **Why it matters:** the error surfaces promised by `-executeQuery:withDataTable:andError:`
  and `-executeSQL:...withError:` could not explain a failed query; the user-visible
  failure was a silent `NO`.
- **Now:** `-runSQL:` takes `NSError * __autoreleasing *`, clears it on entry, logs a
  failure to `GetTdsLog()` (the error object only, not SQL or row data), and hands the
  error back before returning `NO`.  `-runQuery:` propagates a `-getSql:` error and
  forwards the caller's error to `-runSQL:`; `-executeSQL:` forwards its own.
  `-executeQuery:withDataTable:andError:` already forwards to `-runQuery:`, so it now
  receives post-connection SQL failures as well.  The `-runSQL:` body and its
  load-bearing `dbclose` are untouched.
- **Test:** `MADTdsClientLiveTests -testFailingStatementReturnsNo` now asserts both the
  `NO` and the propagated error domain; the full suite is 76 tests with the live server.

### `SYBDATETIME4` counts its days from the wrong epoch
- **Status:** Fixed (2026-11-28, commit `0dac8027f`)
- **Where:** `MADTdsClient/Source/MADDatabaseSQLServer.m:444`
  (`janFirst1900Components`, read at `:1310`)
- **Behavior:** the variable is named for 1990 and its components are 1900-01-00,
  but `DBDATETIME4.days` counts from **1900-01-01**, and day 0 must therefore be
  1900-01-01 too. Building the base as 1900-01-**00** (i.e. 1899-12-31) makes
  every `SMALLDATETIME` land one day early.
- **Why it matters:** `SMALLDATETIME` columns are off by a day.
- **Fix (2026-11-28):** the base is now 1900-01-01 (`janFirst1900Components`), so
  day 0 is the first day; the variable is named for the year it holds.
- **Observation (2026-11-28):** the live test also showed the time-of-day is built in
  the runner's local timezone (12:34 became 17:34 in UTC), unlike the classic
  DATETIME path, which carries the server's timezone.  That is a separate
  convention, not changed here.
- **Test:** `MADTdsClientLiveTests testSelectSmallDateTimeKeepsItsDay` — before the
  fix it read 2020-02-28 for a 2020-02-29 value; after, 2020-02-29.

## MAD Designer (app)

### BUG-032 — Group sort labels were misspelled and iOS displayed zero-based group numbers as human numbers
- **Component:** MAD group display strings / UIKit aggregate pickers
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `06eb8469b929d6a0fe0a58344f0754cd4688af5d`).
- **Where:** `MAD/Source/rptq/RptqQueryGroup+Extras.m` (`-sortDisplayNice`), `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.{h,m}` (`+displayGroupNumberForStoredLevel:`), `MADDesigner/Source/MTGroupByViewController.m`, `MADDesigner/Source/MTDocumentObjectNewAggregateViewController.m`, `MADDesigner/Source/MADDesignerElementPickerViewController.m`.
- **Reproducer:** UX.1's Groupings popover showed `1. Invoice.BillingCountry (accending)` and the query popover showed the misspelled sort labels `accending`/`decending`. UIKit group-by and aggregate pickers formatted the stored zero-based group level directly as the human number, displaying `Group 0` for the first group while Mac/CLI/aggregate format text used one-based numbering.
- **Evidence/Now:** `-sortDisplayNice` returns `ascending`/`descending`; `+displayGroupNumberForStoredLevel:` maps valid non-negative levels to `level + 1` and leaves invalid negative levels unchanged; the UIKit list and aggregate controllers use it only when displaying, while still storing the raw level. Mac scope conversion and band-owned resolution are covered by `BUG-023`. Existing enum names and stored values are unchanged.
- **Impact:** Misspelled sort labels misled users and iOS showed `Group 0` for the first group, conflicting with human numbering.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`.
- **Test:** `MADSmokeGroupAggregateSuite` conversion/negative and sort-display assertions; `MADDesignerUnitTests` 120/0; Linux full build; Windows engine build.
- **Commit:** `06eb8469b929d6a0fe0a58344f0754cd4688af5d`

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The barcode delegate's query-field accessors disagree with their declarations
- AppDelegate's retry blocks capture themselves
- An assertion formats an integer with %@
- `MADToolboxFormatViewController` multi-selection decimal-count check never evaluated to `YES`
- MADToolboxStyleViewController passes an uninitialized value to a setter
- The app passes possibly-nil values to non-null parameters
- `MADFontSelectorViewController -setFamilyName:` calls itself recursively
- The Refresh / Formatting / Page status label in the Viewer toolbar was unreadable on Liquid Glass
- `MADTabBarController` recreated all three tab view controllers on every `-viewWillAppear:`
- `MADDesignerViewController`: editing a dynamic label's field looked up the label by the field ID and anchored the popover at `CGRectZero`
- `MADDesignerViewController -sectionForLabelTag:` and `-documentSectionViewWithIdentifier:` looked up the wrong section
- `MADViewerController -showPrintDialog` inverted queue priority and `MADOperationLoadPrintPageRender -main` read an uninitialized `MADocument *` pointer
- Unselected tab bar icons forced `UIImageRenderingModeAlwaysOriginal` on white PNG strokes, making them invisible in Light Mode and over white surfaces on Liquid Glass
- `MADNavigationControllerViewer` and `MADNavigationControllerQueryBuilder` bottom toolbars overlapped the floating `UITabBar` on iOS 26 and squished `MADLabelStatus`
- `MAD Viewer` launched to a black screen with a missing `UIScene` lifecycle manifest, uncompiled app sources, and unbundled storyboards and sample assets
- `MADNavigationController +documentNavigationControllerWithType:document:` threw `NSInternalInconsistencyException` for `MADNavigationControllerTypeViewer` in `MAD Viewer`
- `MADViewerController` set its Refresh button, Done button, and refresh activity indicator on the hidden `self.tabBarController.navigationItem` instead of `self.navigationItem`
- `MADOperationInstallSampleDocument` checked `fileExistsAtPath:` before appending the `.mad` file extension, overwriting existing sample documents
- `MADExplorerController -documentManagerDidChangeContent:removes:updates:completion:` called `performBatchUpdates:` on an unmounted `UICollectionView` (`window == nil`), crashing with `NSInternalInconsistencyException`

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The refresh path reads the shared store context from operation-queue threads
- The page-count updates never fire because the formatter instance is unstable
- The open-time reload operation hides the refresh activity indicator
- The "Formatting page N." status message was set but never shown
- `MADOperationRefresh` reports the connection error in place of the execution error
- `MTTableController` read a stale page count after a failed fetch
- `MADPageViewAttributes` decodes a missing cache date as 2001-01-01
- `MADPageViewAttributes` narrows `zoomScaleInital` and `contentScaleFactor` to float
- `NSData (AES256)` encrypts with a NULL IV, so ciphertext is deterministic
- `NSData (AES256)` silently falls back to an all-zero key when the key is over 32 bytes
- `NSData (Base64) +dataFromBase64String:` writes past its output buffer
- `+[NSDateFormatter RFC_3339]` rejects RFC 3339 timestamps with a numeric offset
- `MADOperationConditionPolarQuestionAffirmative` discards the answer it was given
- `MADOperationConditionSuccess` asserts instead of failing when no dependency matches
- `MADOperationConditionDisplayedAlertConfirm` returns nil when nothing can answer
- The document status signalling is inert at both ends
- Saves run unconditionally now, and each rewrites the whole store
- The explorer lists no documents, and the Query tab lists no tables
- Query group, link, and predicate lists load every row in the store
- The choose-field list used to fetch a single field; it now fetches all of them

### BUG-038 — UIKit ordinary refresh misidentified its own pending generation map and refused publication
- **Component:** UIKit document publication / shared portable document execution
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `b791f424c, 5b5d0a20e, 3dfac0b3a, 099bbb856, 8177ecc2f, dabecfdc8 plus final verification follow-up`).
- **Where:** `MAD/Source/MADDocument.m`, `MAD/Source/MADHeadlessDocument.m`, `MAD/Source/MADDocumentExecution.{h,m}`, `MAD/Source/MADPublicationReceipt.{h,m}` (`MADPublicationCacheHasRetainedModernGenerationIgnoring`, `MADReceiptOwnPendingMapNames`), `MAD/Source/MADPublication.m`.
- **Reproducer:** On base, an app-created ordinary SQLite report opened and refreshed inside the hosted UIKit test process (`MADOrdinaryReportTests testFirstOrdinaryRefreshPublishesVerifiedGeneration`) failed on its first refresh with `E_GENERATION` code 17 ("This cache belongs to a modern publication receipt; this document type cannot update it. Refresh it with the headless engine."). The commit writes the staged `<UUID>.mdcache` into the cache directory before the retained-modern scan; the scan excludes only the stable `<hash>.mdcache`, and UIKit lacked receipt read/install support, so the transaction's own pending map looked foreign. The private customer log reproduced the same code/message at the refresh step; the report container was v1.0 ordinary with store revision 2 and no cache members in the `.mad` archive.
- **Evidence/Now:** `MADDocumentExecution` now owns table, staging, atomic commit, receipt write/read, pinning, verification and cleanup for both UIKit and headless adapters. The commit computes the exact canonical leaf names of its own pending/node maps and passes only those to `MADPublicationCacheHasRetainedModernGenerationIgnoring`; any other UUID/foreign/corrupt map still counts. UIKit implements the receipt selectors through the execution, reads only receipt-verified generations, stages dirty/unsaved refreshes in an owned private session cache, restamps the definition digest on same-path save, rebinds identity on Save As, refuses external replacement and save-during-refresh conflicts, and verifies before print/export. Red/green hosted logs are in the private UX.3 evidence run.
- **Impact:** Every first ordinary refresh in the UIKit app was refused after staging; users could not materialize a new report result, and the exposed error directed them to the headless engine.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Supersession/manifest/progress hardening is recorded in `BUG-041`, `BUG-042`, `BUG-039` and `BUG-046`.
- **Test:** `MADOrdinaryReportTests` (first refresh, offline reopen, same-path save restamp, dirty session refresh, Save As, external replacement, missing/corrupt/legacy caches, save during refresh/Save As refusal, cancellation, layout vs query edit, second document isolation, fresh-process fixture); `MADStatusLabelRefreshTests` (first-use/export refusal, progress/stale callbacks); `MADPublicationIntegrityTests testOwnPendingMapIsIgnoredOnlyByExactNameWhileForeignGenerationsStillCount` plus Linux/Windows ports; private live three-process UIKit workflow.
- **Commit:** `b791f424c, 5b5d0a20e, 3dfac0b3a, 099bbb856, 8177ecc2f, dabecfdc8 plus final verification follow-up`.

### BUG-039 — Row refresh progress could drop or duplicate the final count and mixed documents' notifications
- **Component:** MAD Designer (UIKit) refresh progress / shared numeric progress delivery
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `b791f424c, 5b5d0a20e, 3dfac0b3a, 099bbb856, dabecfdc8, 361b85650`).
- **Where:** `MADDesigner/Source/MADOperationRefreshReload.m` (at reference `617f6a979d402862ed17b8ad892b756e2f57ebf5` and current), `MADDesigner/Source/MADRefreshOperationReload.m`, `MADDesigner/Source/MADViewerController.m`, `MADFoundation/Source/MADProgressTracker.{h,m}`.
- **Evidence:** Comparing `617f6a979` with its parent shows the replacement scheduled a main-queue block per row notification, reset the pending flag before UI delivery, and detached the controller on completion, so a burst could drop/duplicate the final count and plateau the label; the row observer in `MADOperationRefreshReload` registered without filtering to the document's database, so another document's refresh shared the process-wide notification and could contaminate the count. The original private log did not contain a directly observed 98,000-row plateau, so the plateau's exact historical value is not claimed; the delivery/race defects are confirmed by code walk and deterministic stalled-UI/burst/final-partial tests. UX.3 adds `MADProgressTracker` (single pending delivery, newest value, ~30 Hz floor, immediate once-only terminal, cancellation and handler release), filters row notifications by `MADDatabase` identity, guards Viewer callbacks by current operation identity, and cancels on leave/document change. A live workflow phase against the disposable MySQL lab shows bounded row deliveries and final result counts matching materialized rows. The corrective pass serializes terminal row finalization (completion vs finishing operation vs cancellation), removes the duplicate MADQL terminal call, rejects nil/foreign database notifications, and lets the Viewer retain a just-finished operation's queued terminal callback until a newer operation takes ownership (`BUG-046`).
- **Impact:** The status label could stop updating or show a stale/final-inconsistent row count during large refreshes, and a second open document's row notifications could feed the wrong progress display.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Residual lifecycle corrections and their tests are cross-linked in `BUG-046`, `BUG-047`, `BUG-048` and `BUG-049`.
- **Test:** `MADStatusLabelRefreshTests testProgressTrackerCoalescesBurstWithStalledUI`, `testProgressTrackerTerminalValueIsImmediateAndOnce`, `testProgressTrackerCancelDropsPendingAndIgnoresLaterUpdates`, `testProgressTrackerRateLimitsSustainedBurstAndKeepsSpacing`, `testOperationRefreshReloadFiltersOtherDatabaseRowsAndDeliversLatestOnce`, `testOperationRefreshReloadConcurrentFinalizationDeliversTerminalOnce`, `testOperationRefreshReloadNilDatabaseNotificationsAreIgnored`, `testViewerIgnoresCallbacksFromAnUnrelatedOperation`, `testViewerTerminalProgressSurvivesCompletionAndRejectsDelayedCallbacks`, existing formatting-coalescing tests; private live phase A/C progress runs.
- **Commit:** `b791f424c, 5b5d0a20e, 3dfac0b3a, 099bbb856, dabecfdc8, 361b85650`.

### BUG-046 — Refresh terminal progress could be overwritten, lost after completion, or fed by nil/foreign databases
- **Component:** MAD Designer (UIKit) refresh progress terminalization / Viewer operation ownership
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `dabecfdc8, 361b85650`).
- **Where:** `MADDesigner/Source/MADOperationRefreshReload.m` (`reportDocumentDidReadRows:`, `claimRowProgressFinalization`, `finishRowProgressWithValue:success:`, `cancel`/`dealloc`), `MADDesigner/Source/MADViewerController.m` (`isCurrentOperation:`, `operationDidFinish`, `refresh.completionBlock`, `cancelActiveRefresh`).
- **Evidence:** In the corrective branch, completion and cancellation could race to finalize the row tracker with different values (and the MADQL refresh block also finalized separately), so a late success could overwrite cancellation or deliver a duplicate terminal count; the notification observer accepted a nil `ownDatabase`/nil notification source by equality (nil == nil) and could consume unrelated notifications; and the Viewer cleared the active operation before queued main-queue terminal callbacks ran, causing the final count/page update to be rejected and dropped. The pass guards terminalization with a lock and once-only claim, cancels the tracker on cancel/dealloc, removes the duplicate terminal call, requires a non-nil own database matching the source, and tracks a just-finished refresh/reload until a newer operation starts so queued terminal callbacks are delivered once while unrelated/delayed callbacks remain ignored. Tests verify concurrent finalization delivers the terminal value once, nil database notifications are ignored, and terminal progress survives completion while delayed callbacks from a replaced operation are rejected. The final acceptance pass adds actual-main-mutation ownership checks, cancellation/document/dismissal invalidation and single-family terminal grace (`BUG-047`, `BUG-048`), and corrects `completedSuccessfully`/reload/cancellation error outcomes (`BUG-049`).
- **Impact:** Users could see a missing final count, a cancelled refresh show a successful terminal count, or one document's refresh progress appear in another document's Viewer.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `BUG-039`, `BUG-047`, `BUG-048`, `BUG-049`, `DESIGN-010`.
- **Test:** `MADStatusLabelRefreshTests testOperationRefreshReloadNilDatabaseNotificationsAreIgnored`, `testOperationRefreshReloadConcurrentFinalizationDeliversTerminalOnce`, `testOperationRefreshReloadFiltersOtherDatabaseRowsAndDeliversLatestOnce`, `testViewerTerminalProgressSurvivesCompletionAndRejectsDelayedCallbacks`, `testViewerIgnoresCallbacksFromAnUnrelatedOperation`.
- **Commit:** `dabecfdc8, 361b85650`.

### BUG-047 — Queued Viewer refresh/reload callbacks mutated UI after ownership changed, cancellation, document replacement or dismissal
- **Component:** MAD Designer (UIKit) Viewer operation ownership / queued UI delivery
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `361b85650`).
- **Where:** `MADDesigner/Source/MADViewerController.m` (`isCurrentOperation:`, `isCurrentDeliveryOperation:`, `operationDidFinish:errors:`, `operation:setDisplayActive:`, `operation:finishReload:`, `finishReload:`, `refresh:` completion block, progress and operation-start callbacks, `cancelActiveRefresh`, `setDocument:`, `willMoveToParentViewController:`, render-failure alert), `MADDesigner/Source/MADRefreshOperationReload.m` (`execute` updateRecordsRead and post-format blocks), `MADDesigner/Source/MADViewerController_Private.h`.
- **Reproducer:** New deterministic interleaving tests were run against base `40651b3b0` in an isolated worktree: 8 of 9 failed (25 assertions plus one unexpected `No documents found` exception); the success-path `completedSuccessfully` test passed. Cases: (A) refresh A finishes on a background thread while main-queue delivery is delayed and refresh B takes ownership first, yet A's queued finish/display-active callback sets slider pages to 0, clears B's `refreshing` state and shows A's error; (B) A queues an error, the Viewer replaces its document, and A's error reaches the replacement's label; (C) A is cancelled/superseded while formatting with queued progress/page updates that still reach the label and modify counts; (E) the Viewer is dismissed/removed or its document replaced before a queued completion, yet superseded `finishReload:` installs a page controller/print renderer and throws `No documents found`. Validation happened before async main dispatch or inside helper methods without re-checking at the actual UI mutation.
- **Evidence/Now:** Ownership state is main-thread confined and revalidated immediately before each actual UI mutation; progress/control/page-install deliveries also reject cancelled operations and their groups. `finishReload:` is main-only after ownership and document-identity validation; cancellation, document replacement and `willMoveToParentViewController:nil` clear ownership and terminal grace. Valid terminal delivery with no newer owner is preserved. Regression tests: `testQueuedFinishAndDisplayActiveRejectedAfterNewOwnership`, `testQueuedRefreshErrorRejectedAfterOwnershipOrDocumentChange`, `testQueuedProgressRejectedAfterCancellationOrSupersession`, `testQueuedFinishReloadRejectedAfterOwnershipChangeOrDismissal`, plus `testTerminalGraceRejectedAcrossOperationFamilies` (`BUG-048`) and live phase A/C assertions.
- **Impact:** Superseded or cancelled operations could replace the page count, overwrite status/error text, clear a replacement's refreshing state, install an obsolete page controller or display an obsolete error; users could see the wrong page, error or control state and active replacement work could appear inactive.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `BUG-039`, `BUG-046`, `BUG-048`, `BUG-049`, `DESIGN-010`.
- **Test:** `MADStatusLabelRefreshTests testQueuedFinishAndDisplayActiveRejectedAfterNewOwnership`, `testQueuedRefreshErrorRejectedAfterOwnershipOrDocumentChange`, `testQueuedProgressRejectedAfterCancellationOrSupersession`, `testQueuedFinishReloadRejectedAfterOwnershipChangeOrDismissal`, `testViewerTerminalProgressSurvivesCompletionAndRejectsDelayedCallbacks`; private live phases A/B/C and visible-page interactive benchmark.
- **Commit:** `361b85650`.

### BUG-048 — Terminal grace crossed operation families and let finished work overwrite a new owner
- **Component:** MAD Designer (UIKit) Viewer operation ownership / terminal grace
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `361b85650`).
- **Where:** `MADDesigner/Source/MADViewerController.m` (`isCurrentOperation:`, `isCurrentDeliveryOperation:`, `operationDidFinish:errors:`, `refresh:`), `MADDesigner/Source/MADViewerController_Private.h`.
- **Evidence:** Base accepted a just-finished operation's queued terminal callbacks based only on its own family's last-finished slot, without checking whether the other family had taken ownership. In `testTerminalGraceRejectedAcrossOperationFamilies`, a completed refresh's queued progress and page update landed after a standalone reload became active (slider pages 44 instead of 9; label history 5 instead of 3), and symmetrically a completed standalone reload's progress/formatting callbacks landed after a refresh became active. The Viewer now allows only one owning family at a time: new ownership clears both last-finished slots, finishing a refresh clears last-finished reload and vice versa, and cross-family deliveries are rejected while preserving the valid just-finished terminal delivery when no newer owner exists.
- **Impact:** Terminal progress/page updates from a completed refresh could overwrite the page count, status and formatting progress of a newer reload (and vice versa), presenting stale status for the active operation.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `BUG-046`, `BUG-047`, `BUG-039`, `DESIGN-010`.
- **Test:** `MADStatusLabelRefreshTests testTerminalGraceRejectedAcrossOperationFamilies`.
- **Commit:** `361b85650`.

### BUG-049 — `completedSuccessfully` reported success for failed/cancelled refreshes and reload errors were swallowed
- **Component:** MAD Designer (UIKit) refresh/reload operation outcome propagation
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `361b85650`).
- **Where:** `MADDesigner/Source/MADOperationRefreshReload.{h,m}` (ordinary `finishRowProgressWithValue:success:`/finishing block, MADQL finishing block, `MADRefreshReloadCancelledError()`).
- **Evidence:** On base, the ordinary finishing block set `completedSuccessfully = YES` before checking refresh errors and never replaced it on cancellation or reload failure; reload errors were only logged, so the operation finished with no error (`errors.count == 0`) and success YES. The MADQL path reported error only for refresh errors, not cancellation, and left `completedSuccessfully` YES until failure. Baseline red tests: `testCompletedSuccessfullyIsNoOnRefreshError`, `testCompletedSuccessfullyIsNoOnCancellation`, `testCompletedSuccessfullyIsNoOnReloadError`; the success-path test passed. The header now documents that YES means an error-free, non-cancelled completion. The finishing paths set NO first, then propagate refresh errors, reload errors, then a localized `MADOperationRefreshErrorCancelled` cancellation error, and set YES only on success. No production consumer of `completedSuccessfully` exists outside tests in this repository.
- **Impact:** Callers could treat a failed or cancelled refresh as successful, a reload failure disappeared without an error, and cancellation could finish without a cancellation error; UI/test outcome reporting was unreliable.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `BUG-039`, `BUG-046`, `BUG-047`, `DESIGN-010`.
- **Test:** `MADStatusLabelRefreshTests testCompletedSuccessfullyIsYesOnlyAfterSuccessfulRefresh`, `testCompletedSuccessfullyIsNoOnRefreshError`, `testCompletedSuccessfullyIsNoOnCancellation`, `testCompletedSuccessfullyIsNoOnReloadError`; private live phase A/C assertions.
- **Commit:** `361b85650`.

### BUG-050 — Rapid scrub replaced a zoomed page with a default-scale page
- **Component:** MAD Designer (UIKit) Viewer page zoom across scrubbed page replacement
- **Status:** Fixed 2026-12-20; merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65` (fix commit(s) `361b85650`).
- **Where:** `MADDesigner/Source/MADViewerController.m` (`-moveToPageAtIndex:`), `MADDesigner/Source/MADDocumentPageController.m` (`-viewDidLoad`).
- **Reproducer:** The `scrubAfterZoom` scenario in `testLiveEmployeesInteractiveNavigationBaselineAndCorrected` sets 2× zoom on the visible page and scrubs 60 frames/moves; before the fix the final page reported `initialZoomScale = 2`, `finalZoomScale = 1`, `zoomPreserved = false` (private logs `visible-interactive-1.log`, `visible-interactive-2.log`). Rapid scrubbing replaces the page controller before its scroll view is loaded/laid out, so reading `documentScroller.zoomScale`/`contentOffset` yields default values and carries them to the replacement.
- **Evidence/Now:** `-moveToPageAtIndex:` carries the visible scroller's zoom/offset when loaded/windowed, otherwise falls back to the previous controller's `pageViewAttributes` initial zoom/offset; `MADDocumentPageController -viewDidLoad` seeds a non-default initial zoom before first layout. Two final passing runs both report `initialZoomScale = finalZoomScale = 2.0` and `zoomPreserved = true` at final index 5950 after 57 moves.
- **Impact:** A user who zoomed in and then scrubbed quickly could land on the right page at default 1× zoom instead of keeping the chosen scale.
- **Next decision / missing proof:** Fixed in merged PR #126 at master `6002a15e1739acff14deaf0bc1393850df527c65`. Cross-links `DESIGN-010`, design record §7/§10.2. Physical-device zoom/gesture smoothness remains unverified.
- **Test:** `MADStatusLabelRefreshTests testLiveEmployeesInteractiveNavigationBaselineAndCorrected` scenario `scrubAfterZoom` (private large fixture; two passing runs).
- **Commit:** `361b85650`.

### A fast drag left a static label clipped out of its section
- **Status:** Fixed 2026-11-29 (code commit `ac3a172f7`).
- **What:** Dragging a static label within its section and releasing quickly made the
  label disappear: the cell and the section stayed (the section height did not change),
  but the element view kept the frame it had in the designer's coordinate space.  For the
  London report's "Sales Report" label in a section at `(8, 141)`, the view ended at
  `(16, 282)` -- the section origin applied twice -- and the cell's clipping hid it.
  Re-entering the Designer rebuilt the view and restored it.
- **Why it appeared with the inverse-unlink fix:** `90d11b5de` (2026-11-28) stopped the old
  section from keeping a duplicate membership when the drag started.  The duplicate was
  never a correct owner; it was the reason the post-drop save happened to refresh the
  dragged view's frame.  With the membership gone, the frame stayed in the designer's
  space.
- **Now:** `-addElementView:` places the view at the cell's origin and size before adding
  it, so a dragged view cannot carry the designer offset into the cell.  The unit test
  pins the frame; the simulator reproduced the broken `(16, 282)` frame and confirmed two
  consecutive fast drags after the fix.
- **Where:** `MADDesigner/Source/MADCellElement.m -addElementView:`,
  `MADDesigner/Source/MADDesignerViewController.m -beginPanPiece:` /
  `-endPanPieceWithGesture:`.
- **Test:** `MADDesignerUnitTests testAddElementViewResetsTheFrameIntoTheCell`.

### The compiled model cannot be migrated by Core Data's inference (clashing renaming identifiers)
- **Status:** Fixed 2026-10-22 — merged as `c48a39fb7`; the fix is on the portable
  store side entirely.
- **What:** `MAD 3.xcdatamodel`'s `RptqDocumentElementBarcode` declares
  `barcodeBorderType` with `elementID="type"` while the same entity inherits the base
  element's `type` attribute.  Two properties of one entity therefore share the
  renaming identifier `type`, and `NSMappingModel` inference refuses the whole model
  with *"Each property must have a unique renaming identifier"* — so
  `NSMigratePersistentStoresAutomaticallyOption` can never migrate a store written
  against any model version that contains the barcode entity.  It went unnoticed
  because the momd's current version always matched the store exactly and no migration
  ever ran.
- **Why it was load-bearing-free:** no model version before `MAD 3` has a barcode
  entity at all (`MAD.mom` and `MAD 2.mom` both lack it), so the `elementID` renames
  nothing.  It is a fossil of the entity's re-integration (`TASKS.md` §15).
- **Where:** `MADDesigner/Resources/MADFileDefinition/MAD.xcdatamodeld/MAD 3.xcdatamodel`
  (still carries it — its version hash pins the in-the-wild documents and cannot
  change) and `MAD 4.xcdatamodel` (dropped on `sql-entry`).  Diagnosed with
  `-inferredMappingModelForSourceModel:destinationModel:error:` against each `.mom` in
  the compiled `MAD.momd`: `MAD`→`MAD 4` and `MAD 2`→`MAD 4` infer cleanly;
  `MAD 3`→`MAD 4` fails with the renaming-identifier error.
- **The fix (`sql-entry`, with SQL entry Phase A; merged `c48a39fb7`):** `MAD 4.xcdatamodel` drops the
  `elementID`, so the current model is a clean inference source for future versions;
  and `MADStoreConverter` opens each legacy store with the momd version matching its
  metadata (`-modelInMomdMatchingStoreAtURL:`) instead of attempting automatic
  migration — which also repairs the latent breakage for `MAD`/`MAD 2` documents.
  Pinned by `MADStoreConverterTests` (the London/Music samples convert and read back
  equal against a `MAD 4`-current momd).

### The barcode delegate's query-field accessors disagree with their declarations
- **Status:** Fixed 2026-10-22.
- **What:** The `MADViewControllerBarcodeOptionsDelegate` protocol declares
  `- (RptqQueryField *)barcodeQueryField1;` and `:2`
  (`MADViewControllerBarcodeOptionsDelegate.h:60-61`), but `MTViewControllerBarcode`
  implements both returning `int64_t` (`MTViewControllerBarcode.m:321`, `:325`).  The
  caller `MTViewControllerBarcodeOptions.m:347` then messages the result
  (`[[delegate barcodeQueryField1] toStringHumanReadable]`), so an integer is treated as an
  object pointer -- a crash whenever that cell is populated.  The same file resolves the
  identifiers to `RptqQueryField` objects itself at `:168` and `:219`, which is what the
  protocol's callers appear to expect.
- **Why it was documented rather than fixed:** the correct shape depends on intent -- return
  the looked-up field object, or change the protocol and both call sites to the identifier.
  Both are real options and neither is a compile-fix.
- **Where:** `MADDesigner/Source/barcodes/MTViewControllerBarcode.m:321-327`,
  `MADViewControllerBarcodeOptionsDelegate.h:60-61`,
  `MTViewControllerBarcodeOptions.m:347,516`.
- **Evidence:** `-Wmismatched-return-types` on both implementations.
- **Now:** the accessors return what the protocol declares.  Both getters delegate to
  `-queryFieldForIdentifier:`, which returns `nil` for identifier `0` (no field selected
  yet) and otherwise resolves the identifier through `self.document.storeContext` -- the
  same `objectForEntity:identifier:` lookup `MTViewControllerBarcode` already performs in
  `-viewWillAppear:` and the options controller performs when a field is chosen.  A
  stale/deleted identifier resolves to `nil` and the detail label simply stays empty.
  The inline EXC_BAD_ACCESS note at the call site is removed, and the
  `-Wmismatched-return-types` warning is gone.
- **Test:** none; exercising the getter needs a barcode view controller instantiated from
  the storyboard plus a document with a populated store, which the app's unit bundle has
  no fixture for.  Verified by the compiler (the warning above) and the app suite:
  74 unit tests and 33 UI tests, 0 failures, and the app builds.

### AppDelegate's retry blocks capture themselves
- **Status:** Fixed 2026-10-28.
- **What:** `tryOpen` and `tryRefresh` are `__block` blocks that reschedule themselves with
  `dispatch_after` (`AppDelegate.m:205`, `:256`), so each block retains itself until the
  retry chain ends.  These are the UI-test launch hooks; the cycle ends when the chain
  stops, but while retries are failing the block and everything it captures stay alive.
- **Where:** `MADDesigner/Source/AppDelegate.m:200-260`.
- **Now:** Each retry block reschedules through a `__weak __block dispatch_block_t` reference
  and clears the strong `__block` holder once the retry finishes or reaches its attempt cap,
  eliminating the `-Warc-retain-cycles` compiler warnings.

### An assertion formats an integer with %@
- **Status:** Fixed 2026-10-28.
- **What:** `MADQueryViewController.m:605` asserts
  `NSAssert(objectToDelete != nil, @"Need a non-nil value for %@", tableID)` where
  `tableID` is an `int64_t`; `%@` expects an object.  `NSAssert` is compiled out of
  Release builds, so this only bites in Debug, where the formatter will treat the integer
  as a pointer.
- **Where:** `MADDesigner/Source/MADQueryViewController.m:605`.
- **Now:** The format specifier is `%lld` with `(long long)tableID`.

### `MADToolboxFormatViewController` multi-selection decimal-count check never evaluated to `YES`
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/MADToolboxFormatViewController.m:152-170`.
- **Behavior:** When more than one document element was selected, `allTheSame` was initialized
  to `NO` and `lastInteger` was only assigned when `counter > 0`, so
  `lastInteger == element.numericFormat.decimalCount && allTheSame` could never evaluate to `YES`
  (noted in-source by `#warning Don't think BOOL allTheSame ever becomes "YES"`).  The decimal-count
  label was therefore always blank for any multi-selection, even when every selected element had
  the same decimal count.
- **Now:** `allTheSame` starts as `self.userSelectedObjectIDs.count > 0`, `lastInteger` is
  recorded on every iteration, and `allTheSame` is cleared to `NO` only when `counter > 0` and
  `lastInteger != element.numericFormat.decimalCount`.
- **Status:** Fixed
- **Now:** store reads on the refresh path are marshalled onto the main queue
  (inline when already there), the store's owning queue.  In
  `MADOperationRefresh -execute` the SQL build and the field-key read run on
  main and only the built string and key array cross back to the operation
  thread.  In `MADOperationRefreshInitialize -execute` the document-graph
  reads and the sort run on main and only the resolved query crosses back.
  `MADRefreshOperationReload -execute` now marshals `prepareForQuery`
  (whose sort-descriptor walk reads the store) onto main as well; the
  format's own layout-part reads still run on the operation thread -- they
  are what keep the per-page UI updates flowing during the page count, and
  the layout part is quiescent during a refresh (the open flow writes only
  the query part).  `MADQueryValueFromFieldController -loadPickerView`
  resolves the schema field and its credentials (building the database
  connection) on main before dispatching, so the global-queue block holds
  only plain values.  Of the create-document operations,
  `MADOperationCreateDocumentFirstTimeSetup` marshals its insert-and-save to
  main; `MADOperationCreateDocumentImportSchema` is deliberately left on its
  operation thread -- the whole point of the operation is a network-bound
  schema import whose store writes would block the UI for the import's
  duration, and the store is otherwise quiescent during document creation.
  `MADQuerySampleDataField -getSql:` still reads the schema field's
  `name`/`inTable.name` from inside the driver while the sample-data query
  executes on that same global queue; those attributes are immutable during
  the fetch, but it is the one residual off-main store read on this path.
  Chosen main-queue marshalling rather than a dedicated serial store queue
  because the store is already documented as main-thread-owned and the
  operations' store work is small.  No locking was added to any accessor.
- **Where:** `MADDesigner/Source/MADOperationRefresh.m:104-118` and
  `MADDesigner/Source/MADOperationRefreshInitialize.m:64-99` (the two live
  ones), plus the same pattern in `MADQueryValueFromFieldController.m:157-159`
  (a global GCD queue).  The other former `performBlock:` sites
  (`MADDesignerViewController`, `MADQueryViewController` delete/add flows) now
  run inline on the main thread, which changes timing but is thread-safe.
- **Behavior:** the milestone-(b) mapping replaced each private
  `NSManagedObjectContext` + `performBlockAndWait:` with a direct read of the
  shared `document.storeContext` on the operation's own thread.  Core Data's
  queue confinement is gone, and `RptqStoreContext` / `MADStoreGraph` keep
  plain mutable collections (registry, dirty sets, graph rows) with no
  synchronization.  A refresh therefore mutates and iterates those collections
  on a background thread while the main thread reads them continuously --
  a data race that can fault objects twice, lose registry entries, or corrupt
  iteration.  The Phase C design (docs/project/design/MAD_STORE_PHASE_C.md §2-3) specified the
  single shared context but never addressed queue confinement, so this is a
  design gap, not a mechanical slip.
- **Fix shape.**  Restore confinement on the refresh path without touching the
  hot paths: the store reads the refresh operations perform are small (SQL
  generation and layout setup), so marshalling them onto the main queue (or a
  single serial store queue that owns all context access) is the right
  restore; a lock inside every `RptqStoreContext` accessor is not (it taxes the
  render/formatter hot path the store was rebuilt to serve).  The
  `MADQueryValueFromFieldController` global-queue read should read the field on
  the main thread and pass plain values into the block.
- **The rule this violated:** the shared store context is main-thread-owned;
  only its owning queue may touch it unless confinement is explicitly added.

### The page-count updates never fire because the formatter instance is unstable
- **Status:** Fixed
- **Now:** the reload operation observes
  `MADNotificationDidFormatPagesName` with `object:nil` instead of the
  formatter instance, and re-asserts `didRefresh` on the formatter that is
  about to format.  The document's formatter is not a stable instance:
  `-activeDocumentModel` (reached through `-prepareForQuery`) calls
  `-resetReportFormatter`, and the refresh's initialize step replaces it
  with a fresh one, so an observation keyed to the instance could end up
  listening to a formatter that is no longer the one that formats -- the
  format ran, the pages were counted, and `reportFormatterDidFormatPage:`
  was never called.  The same churn could lose the `didRefresh` flag the
  refresh operation had set, after which a recreated formatter reloaded the
  old layout from the index cache and the format was skipped entirely.
  Verified with the launch hooks and the instrumented poster/observer: the
  per-page deliveries now reach the reload operation and the page count
  updates flow.
- **Where:** `MAD/Source/MADDocument.m` (`-activeDocumentModel` ->
  `-resetReportFormatter`), `MADDesigner/Source/MADOperationRefreshInitialize.m`
  (replaces `document.reportFormatter`), `MADDesigner/Source/MADRefreshOperationReload.m`
  (`-watchFormatter:` / `-ignoreFormatter:` / the format call).
- **Behavior:** reported by the user: "`reportDocumentDidReadRows:` should be
  called over-and-over as the report is refreshing, and
  `reportFormatterDidFormatPage:` is supposed to be called as each page is
  formatting... Now, it's never called during the formatting.  It does seem
  like the formatting is happening, but the UI updates are not working like
  they use to."  Both failure modes come from the formatter identity churn:
  the observer keyed to the old instance misses every post (formatting
  happens, updates do not), and the lost `didRefresh` skips the format
  (stale page count, no posts at all).  Which one appears depends on where
  the recreate lands relative to the watch and the refresh flag.
- **The rule this violated:** notification observation must not depend on an
  object identity the owning graph is free to replace.

### The open-time reload operation hides the refresh activity indicator
- **Status:** Fixed
- **Now:** the viewer's `operationDidFinish:` treated any
  `MADRefreshOperationReload` finish as reload-complete and flipped the
  display back to active.  The reload the viewer enqueues in
  `viewDidAppear:` is exactly that class, so when its finish landed while a
  user-initiated refresh was in flight, the activity indicator went dark
  mid-refresh (whether the indicator appeared at all depended on which
  operation finished last).  The callback now skips the display update for a
  `MADRefreshOperationReload` while `_refreshing` is set; the refresh group
  (a `MADOperationRefreshReload`) still updates the display through the
  first branch.  Verified with the launch hooks and the instrumented
  formatter gate: refresh -> format runs -> per-page updates flow -> final
  page count lands.
- **Where:** `MADDesigner/Source/MADViewerController.m`
  (`-operationDidFinish:`) and the reload enqueued in `-viewDidAppear:`.
- **Behavior:** reported by the user: "the app doesn't always display the
  refresh activity indicator," and after a refresh the reload's page-count
  updates were not displayed.  The refresh chain itself was completing --
  the instrumented formatter gate shows `formatDocument` running and the
  final count landing -- but the open-time reload's late finish could mask
  the indicator, and the whole format now completes in 1-3 s (the
  pre-migration Core Data version took long enough that the page count was
  visibly "analyzing the backing store").  The A/B against the pre-fix HEAD
  (`fff8d7dff`) shows identical end state, so this is a store-migration
  regression, not one of the four fixes' doing.
- **The rule this violated:** the activity indicator belongs to the refresh
  in flight; an unrelated operation's completion must not clear it.

### The "Formatting page N." status message was set but never shown
- **Status:** Fixed -- pending the user's check of the running app
- **Where:** `MADDesigner/Source/MADRefreshOperationReload.m` (the delivery
  path), `MADDesigner/Source/MADViewerController.m` (`-operation:didFormatPage:`
  and the reload enqueued in `-viewDidAppear:`),
  `MADDesigner/Source/MADLabelStatus.m` (`-updateFormattingStarted:`),
  `MADDesigner/Source/MADOperationRefreshReloadProtocol.h`.
- **Behavior:** reported by the user: during a refresh and during the open-time
  reload, `MADNotificationDidFormatPagesName` posts over and over and the final
  page count lands correctly, but the screen showed nothing changing for the
  2-3 s the format takes.  The label's text was being set (see the test), so
  what was wrong was when and how often the label was told.
- **Now:** the status line tells the run's phases instead of waiting on the
  formatter's posts.
  * The refresh's first phase is announced from the viewer at the start of the
    run (`-refresh:` and the open-time reload): the line reads "Refreshing…".
    The read can take seconds on a large report, and that window used to show
    the previous run's page position.
  * `-operationDidBeginFormatting:` (new protocol method) is sent before the
    format starts and puts "Formatting…" on the line; the page posts refine it
    from there.
  * The formatting progress is coalesced.  Only the newest page is kept,
    deliveries are floored at 10 Hz -- the rate the status label already
    re-renders at -- and the newest page that never got out is flushed just
    ahead of the page position in the same dispatch, so the position is still
    the label's last word.  For the 9,212-page sample (1,321 posts) the label
    now gets ~6 deliveries instead of 1,322; the records path coalesces the
    same way in `MADOperationRefreshReload -updateNumberOfRecords:`.
  * The open-time reload (`-viewDidAppear:`) disables the refresh button for
    its run and registers the viewer as its observer -- the branch
    `-operationDidFinish:` always had for that operation (`!_refreshing`) and
    never reached because nothing registered it.  A refresh started
    mid-format would have set a second format going against the same document.
    The button was already disabled for a user-started refresh by the
    indicator swap.
- **Verified in the running app:** launched headlessly with the app's own hooks
  (`-UITestOpenSample Music -UITestRefresh`) and streamed at debug level.  The
  full chain runs in the app -- posts, delivery, label write -- and with the
  format stretched to a few seconds for observation the label was traced
  through `-drawTextInRect:` drawing "Formatting…", then a rising
  "Formatting page N." every ~100 ms, then "Page 1 of 77 pages."  What the
  samples cannot show is the reported gap: their whole format is 40-80 ms, so
  the phase is a sub-frame event there -- which is why the line, not the
  screen, was where the fault had to be found.
- **Test:** `MADStatusLabelRefreshTests` (new) drives the real operation, the
  real notification singleton and a real label; it records every string the
  label is handed, renders the label's pixels to prove it draws, and pins both
  phase messages, the coalesced delivery count, the flush order and the final
  page position.  Run with
  `-only-testing:MADDesignerUnitTests/MADStatusLabelRefreshTests`.
- **Also worth knowing:** `MADViewerController -reportFormatterDidFormatPage:`
  and `-reportDocumentDidReadRows:` duplicate the reload operation's handlers
  but have no registrar -- the reload operation is the only observer of the
  format post -- so breakpoints there never fire during a refresh, and the log
  lines that do fire are the operation's.
- **Found during:** the user's report on the status label; the test is new
  infrastructure for this path, which had no coverage.

### `MADOperationRefresh` reports the connection error in place of the execution error
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADOperationRefresh.m`
- **Behavior:** When `-executeSQL:fieldKeys:onConnection:intoResultTable:withError:`
  returns NO, the handler finishes with `NSError *error = eerror;`. `eerror` is the
  *connection* error from the `-connectWithConnection:credentals:connectionError:`
  call at `:78-88`, which has already succeeded and is therefore still nil. The
  `executeError` captured one line earlier at `:104` is logged at `:112` and then
  dropped.
- **Why it matters:** `-finishWithError:nil` completes the operation with an empty
  error list, so a query that failed is indistinguishable from one that matched
  nothing — and, worse, from one that succeeded. `-resetCache`
  (`MAD/Source/MADocument.m:229-238`) *loads* the existing `.maddb` before this
  operation runs, so `-numberOfResults` still answers with the previous run's rows
  while the current query is failing, and those are the rows the caller sees.
  Measured on `London.mad` at `SQLITE_DQS=0`: with its stale 76-row cache present,
  `mad refresh` printed "refreshed 76 rows" and exited 0; with that cache moved
  aside, the identical command printed "refreshed 0 rows". The prepare failure was
  invisible in both cases and the real message only surfaced under instrumentation.
  Every failure between `-executeSQL:` and the cache is reported as success, and the
  cache makes the success look like it carries data.
- **Related:** the credentials branch raised domain `@"MADCache"` with code
  `errCache + 1` for a *missing credential*, so a document whose database needed
  credentials the caller did not supply reported "MADCache error 3" and read as a
  cache fault. Both were diagnosability defects in the same method, and both cost
  time in the CLI work.
- **Now:** the failure path finishes with `executeError`, and only builds its own
  error — domain `com.everydayapps.operation.refresh`, code `errExecute` — when the
  driver reported none. The credentials branch uses that domain with a new
  `errMissingCredentials` code and carries a description saying what is missing.
  The CLI's error output goes through `MADCLIDescriptionForError` (`CLI/Source/`),
  which appends `-localizedFailureReason` because the drivers put the database's own
  words there — without it the result was a bare "refresh failed: Error".
- **Verified:** with `chinook.sqlite3` moved aside, `mad refresh London.mad` exited
  0 with "refreshed 76 rows" under the old code (the stale cache's rows) and exits
  4 with `refresh failed: Error: no such table: Customer` under this one.
- **Test:** none; the repro needs a document whose query fails against a live
  database, which the CLI does and the unit targets do not.

### `MTTableController` read a stale page count after a failed fetch
- **Status:** Fixed
- **Commit:** `7b3e976db`
- **Where:** `MADDesigner/Source/MTTableController.m:449` (and `:380`, `:402`)
- **Behavior:** `-fetchFromAPIWithOffset:limit:completion:` answered
  `hasMore = (datatable.count == limit)` from *both* of its branches. On the
  success branch that is right: the driver clears the table before filling it, so
  the count is the page just written. On the failure branch the driver has not
  cleared anything, so the count still described the *previous* page — a failed
  fetch reported `hasMoreData = YES` and re-issued its own query. Two further
  sites, in `-fetchMoreRows` and `-fetchRowAtIndex:`, computed `offset + count - 1`
  without checking for an empty page; with `count == 0` and `offset == 0` that
  yields `NSUIntegerMax`, cast to `NSInteger` as `-1`, so `maxKnownRow` is left at
  `-1` instead of at a value meaning "no rows".
- **Why it mattered:** A query that failed once kept retrying itself instead of
  stopping — that half was live. The underflow was latent rather than visible:
  `-invalidateLayout`'s `maxKnownRow >= minKnownRow` guard turns the `-1` into a
  row count of 0, which is the right answer for an empty page, and
  `-fetchMoreRows`'s `maxKnownRow == NSIntegerMin` sentinel test then falls
  through to arithmetic that wraps `-1` back to an offset of 0. It worked by
  accident on both sides, which is what made it worth removing.
- **Now:** the failure path reports `completion(NO)`; the page-cursor arithmetic
  guards `count > 0` before deriving a last row.
- **Test:** none. `MTTableController` is app source, and the app's unit bundle
  reaches app classes only through locally-declared copies (the bundle's header
  search path does not include `MADDesigner/Source`), so there is nothing here to
  drive it from. The paging invariant it depends on — the driver clears the table
  before filling it — is pinned on the driver side instead, by
  `testDriverFillsAWritePortWithNoDataTableBehindIt` in `MADSqlite3Tests`.

### `MADPageViewAttributes` decodes a missing cache date as 2001-01-01
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADPageViewAttributes.m:66-67` and `:92-93`
- **Behavior:** `-encodeWithCoder:` writes
  `_reportLastCacheDate.timeIntervalSinceReferenceDate`; messaging `nil` yields
  `0.0`. `-initWithCoder:` reads it back with `-decodeDoubleForKey:` and builds
  `[[NSDate alloc] initWithTimeIntervalSinceReferenceDate:]`, which cannot return
  `nil`. "Never cached" therefore round-trips as the reference date, 2001-01-01
  00:00:00 UTC, and a caller testing the property for `nil` will not see it. A
  genuine 2001 date encodes to the same 0, so the two states are indistinguishable
  afterwards.
- **Now:** the date is written only when it is non-nil, under a companion
  `encodeBool:forKey:` presence flag, and read back only when that flag is set.
  `-decodeDoubleForKey:` alone cannot distinguish the two states, so the flag is
  what carries the nil.
- **Test:** `testPageViewAttributesCodingPreservesANilDate` (renamed from
  `testPageViewAttributesCodingTurnsANilDateIntoTheReferenceDate`) and
  `testPageViewAttributesCodingRoundTrip`.

### `MADPageViewAttributes` narrows `zoomScaleInital` and `contentScaleFactor` to float
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADPageViewAttributes.m:58` and `:61`
- **Behavior:** Both are `double` properties, encoded with `-initWithDouble:` and
  decoded with `-.floatValue`, so only single precision survives a round trip.
  Harmless for the values the app actually stores (zoom scales near 1.0), but the
  coding round trip is not lossless.
- **Now:** the decoded `NSNumber` is unwrapped with `-.doubleValue`, matching the
  `-initWithDouble:` that produces it.
- **Test:** `testPageViewAttributesCodingPreservesTheZoomScalePrecision` (renamed
  from `testPageViewAttributesCodingNarrowsTheZoomScaleToFloat`).

### `NSData (AES256)` encrypts with a NULL IV, so ciphertext is deterministic
- **Status:** Fixed
- **Where:** `MADDesigner/Source/NSData+AES256.m:43` and `:87`
- **Behavior:** `CCCrypt` is called with a NULL IV, so every encryption under a
  given key uses an all-zero IV. The same plaintext always produces the same
  ciphertext, which leaks whether two stored values are equal. Fixing it means
  generating a random IV and storing it alongside the ciphertext.
- **Now:** both methods draw a fresh 16-byte IV from `arc4random_buf` and pass it
  to `CCCrypt`; `-AES256EncryptWithKey:` prepends it to the ciphertext, and
  `-AES256DecryptWithKey:` reads the first block as the IV and decrypts from the
  rest. A payload shorter than one block is refused rather than misread.
  Round-tripping is unchanged for callers; only the byte layout on the wire moved.
- **Test:** `testAES256EncryptionIsNotDeterministic`,
  `testAES256RoundTripOfAnEmptyPayload` and `testAES256RoundTrip`.
  The two category methods have no production caller -- the tests are the only
  users -- so the layout change breaks nothing outside the suite.

### `NSData (AES256)` silently falls back to an all-zero key when the key is over 32 bytes
- **Status:** Fixed
- **Where:** `MADDesigner/Source/NSData+AES256.m:24` and `:68`
- **Behavior:** The key is copied into a zeroed 33-byte buffer with
  `-getCString:maxLength:encoding:` and the return value is discarded. A key whose
  UTF-8 form does not fit fails the conversion and writes nothing, leaving the
  buffer as the 32 zero bytes it was `bzero`'d to. Two completely different
  over-long keys therefore produce identical ciphertext -- the key contributes
  nothing. A key of 32 bytes or fewer is copied in and zero-padded, which is the
  documented intent; the over-long case is not.
- **Now:** both methods check the `-getCString:maxLength:encoding:` result and
  return nil when the key does not fit. A short key is still zero-padded, which
  the test pins by decrypting under the explicitly padded form as well.
- **Test:** `testAES256KeyLongerThanThirtyTwoBytesIsRefused` and
  `testAES256ShortKeyIsZeroPadded`.

### `NSData (Base64) +dataFromBase64String:` writes past its output buffer
- **Status:** Fixed
- **Where:** `MADDesigner/Source/NSData+Base64.m:78`
- **Behavior:** `NewBase64Decode` sizes the buffer as `(length / 4) * 3`, but the
  store loop always writes 3 bytes per group, including the final partial group.
  For a length that is not a multiple of 4 the last group writes up to 3 bytes past
  the allocation: `@"YWJjY"` gets a 3-byte buffer and writes at offsets 3, 4 and 5.
  The decoded value is still correct because the returned length is tracked
  separately, so the overrun lands in malloc's slack and is invisible outside a
  guard-malloc or ASan run. The test can only pin the decoded value.
- **Now:** the allocation rounds up to a whole number of groups,
  `((length + 3) / 4) * 3`, so the final partial group is inside the buffer. The
  decoded bytes and the returned length are unchanged.
- **Test:** `testBase64DecodeOfTruncatedInput` (renamed from
  `testBase64DecodeOfTruncatedInputOverrunsItsBuffer`, whose old comment said the
  overrun was beyond what a test could see), with a comment recording that the
  buffer sizing is what changed.

### `+[NSDateFormatter RFC_3339]` rejects RFC 3339 timestamps with a numeric offset
- **Status:** Fixed
- **Where:** `MADDesigner/Source/NSDateFormatter+RFC_3339.m:23`
- **Behavior:** The format string ends in a literal `'Z'` rather than a timezone
  token, so only the `Z` spelling of UTC is accepted. Because the locale is
  `en_US_POSIX` the formatter is also strict, so `2020-01-15T13:45:00+02:00`
  returns `nil` instead of being misread as UTC. RFC 3339 permits both spellings,
  and a server timestamp using the offset form is silently dropped.
- **Now:** the format string ends in `XXXXX` ("ISO 8601 with a colon"), which
  emits `Z` for a zero offset and `±hh:mm` otherwise, and parses both spellings on
  the way in. The `Z` form still produces the same date as before.
- **Test:** `testRFC3339FormatterAcceptsAnExplicitNumericOffset` (renamed from
  `testRFC3339FormatterRejectsAnExplicitNumericOffset`), which asserts the epoch
  seconds of `2020-01-15T13:45:00+02:00`.

### `MADOperationConditionPolarQuestionAffirmative` discards the answer it was given
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADOperationConditionPolarQuestionAffirmative.m:65`
- **Behavior:** The satisfied branch calls
  `+[MADOperationConditionPolarQuestionAffirmativeResult newOperationConditionResult:name:]`
  with the *dependency object* in the `BOOL satisfied` position. On arm64, where
  `BOOL` is `_Bool`, the pointer converts to `YES` by way of "is not null" rather
  than by way of the dependency's answer -- so the condition does report satisfied,
  but the result's own `result` property is left at NO. A caller that reads the
  answer back off the result is told "no" after asking "yes".
  The negative condition next door does it correctly, through
  `+newOperationCondition:name:`, which sets `result`; the two are meant to be
  mirror images and only one of them is.
- **Why it matters:** Nothing points at the call site. `-fsyntax-only` on both
  `arm64` and `x86_64` accepts the line without a warning, so the mistake is only
  visible by reading the value back off the result. The behaviour pinned by the
  test is the arm64 one, where `BOOL` is `_Bool`; on `x86_64`, where it is
  `signed char`, the same expression is the low byte of the pointer instead.
- **Now:** the affirmative class declares and calls the same
  `+newOperationCondition:name:` the negative class uses, so the dependency's
  answer lands in the result's `result` property. The two classes are once again
  mirror images.
- **Test:** `testAffirmativeCarriesTheAnswerItWasGiven` (renamed from
  `testAffirmativeDropsTheAnswerItWasGiven`), which asserts the result's `result`
  is YES.

### `MADOperationConditionSuccess` asserts instead of failing when no dependency matches
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADOperationConditionSuccess.m:78`
- **Behavior:** When the loop finds no dependency whose `NSOperation.name` equals
  the condition's key, `result` is still nil at the end and the method hits
  `NSAssert(result != nil, @"We expect dependencies.")` before it can return. The
  `result != nil ? result : [self result: NO]` on the following line is therefore
  unreachable in Debug builds, which abort the calling operation instead. Release
  builds define `NS_BLOCK_ASSERTIONS` and do get the quiet failure, so the same
  input asserts in development and silently fails in production.
  Note also that `dependency.name` is read *before* the `conformsToProtocol:`
  check, which is only safe because `NSOperation` declares `name`.
- **Now:** the assert is gone and the method returns
  `result != nil ? result : [self result: NO]` in both configurations, so Debug
  and Release agree. The loop now skips dependencies that do not conform to
  `MADOperationTestResults` before reading their name, so the
  ordering note above no longer applies.
- **Test:** `testSuccessFailsWhenNoDependencyMatchesTheKey` (renamed from
  `testSuccessAssertsWhenNoDependencyMatchesTheKey`).

### `MADOperationConditionDisplayedAlertConfirm` returns nil when nothing can answer
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADOperationConditionDisplayedAlertConfirm.m:70`
- **Behavior:** If no dependency conforms to either
  `MADOperationConditionDisplayedAlertProtocol` or
  `MADOperationHoldsCredentialsProtocol`, the loop falls through and the method
  returns nil from a method declared `nonnull`. The empty-dependency case returns
  a proper failure, so the nil only appears when dependencies are present but
  none of them can answer -- which is the case a caller is least likely to test.
- **Now:** the fall-through returns
  `+[MADOperationConditionResult newOperationConditionResultFailedNotSatisfied:]`
  with the condition's name, the same failure the empty-dependency case above
  already returns.
- **Test:** `testDisplayedAlertConfirmFailsWhenNoDependencyCanAnswer` (renamed
  from `testDisplayedAlertConfirmReturnsNilWhenNoDependencyCanAnswer`).

### The document status signalling is inert at both ends
- **Status:** Resolved — 2026-10-06.  The signal end is wired (milestone d, below); the
  flag end is a **decision, not a defect**: `MADDocumentState.needsSave` and
  `.contextChagned` are kept deliberately as the reserved home of the planned
  cloud-status feature.  Nothing reads them today; nothing should delete them as dead
  code.
- **Where:** `MAD/Source/MADocument.m` (the `handleManagedObjectContext…` handlers and
  the `MADDocumentState` flags they write); `MADDesigner/Source/MADDesignerViewController.m`
  (`-managedObjectContextDidChange:`, `-managedObjectContextDidSave:`, `-addObservers`);
  `MADDesigner/Source/MADQueryViewController.m` (`-managedObjectContextDidChange:`,
  `-ingnoreManagedObjectContextChanges:` and `-observeManagedObjectContextChanges:`)
- **Behavior:** The status signalling is inert at **both** ends, not merely
  dormant pending a store signal.  Nothing can fire it -- `RptqStoreContext`
  posts no change notification -- and nothing consumes it either: a repo-wide
  grep shows no code reads `MADDocumentState.needsSave` or
  `.contextChagned`; the handlers write flags nothing uses.  The designer and
  query controllers likewise register for Core Data notifications the store
  never posts.  `MADDesignerViewController.m` carries a private `changedValues`
  shim on `RptqObject` that returns *every* attribute, not the actually-changed
  keys, so the handlers stay correct if they are ever delivered.
  `MADQueryViewController.m`'s `_suspendAutomaticTrackingOfChangesInManagedObjectContext`
  toggles nothing for the same reason, and its handler body was reduced to a
  no-op.  The observer method name `ingnoreManagedObjectContextChanges:` also
  carries a long-standing typo.
- **Now (milestone d):** the signal end is wired.  `RptqStoreContext` posts
  `RptqStoreContextObjectsDidChangeNotification` (object = the context, the same
  userInfo keys under `RptqStoreContext*` names since Phase D), coalesced to one post
  per run-loop turn, from `insertObjectForEntity:`, `markObjectChanged:`,
  `deleteObject:`, and after `save:`.  The designer's undo-button/element-refresh
  handler and the query controller's list tracking consume it again, and
  `MADModelDocument` / `MADQueryFull` receive it.  The remaining decision narrowed to
  the flags themselves and was made on 2026-10-06: keep `MADDocumentState.needsSave`
  and `.contextChagned` for the future cloud-status feature.
- **Found during the store migration.**

### Saves run unconditionally now, and each rewrites the whole store
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADDesignerViewController.m` (the bare
  `{ // Save unconditionally … }` blocks, e.g. `:2969`, `:2986`, `:3332`, `:3381`)
  and `MADDesigner/Source/MADDesignerElementView.m:286-292`
- **Behavior:** `RptqStoreContext` had no `hasChanges`, so every former
  `if ([context hasChanges])` guard was mechanically replaced with an
  unconditional save, and `-save:` was `writeGraph:replacingAll:YES` -- a full
  store rewrite. The pinch, pan, insert, and delete paths in the designer
  rewrote the entire store per gesture event, where Core Data saved only dirty
  objects.
- **Now:** `RptqStoreContext` tracks dirty objects -- every attribute set (a set
  to the same value is not a change), every relationship set on either end of
  the edge, every insert, and deletions as pending rows -- and `-save:` writes
  only the dirty rows, plus the position and join-table rows their to-many
  edges produce, in one transaction; a clean save does not touch the file.  The
  designer's guards are real `if ([context hasChanges])` checks again, so a
  no-op pan saves nothing.  Pinned by `testHasChangesTracksInsertEditAndSave`,
  `testSettingTheSameValueDoesNotDirtyTheRow`,
  `testACleanSaveLeavesTheStoreFileUntouched`,
  `testOnePropertyChangeWritesOnlyThatRow`,
  `testAnOrderedToManyReorderIsWrittenIncrementally`, and
  `testDeleteIsPendingUntilSave` in `RptqStoreContextTests`.

### The explorer lists no documents, and the Query tab lists no tables
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADExplorerController.m` (the file list) and
  `MADDesigner/Source/MADQueryViewController.m` / `MADQueryViewDataSource.m`
  (the query table list)
- **Behavior:** In the simulator the explorer's list stayed empty even with
  `London.mad` and `Music.mad` in the app group's `Documents/` directory, and
  the MAD Query tab rendered with no tables after opening London.
- **Now:** The Query tab was the gutted change-notification handler: once
  `RptqStoreContext` posts `NSManagedObjectContextObjectsDidChangeNotification`
  (milestone (d)'s change signal), the restored handler reloads the query lists
  and the tab shows the tables, links, groups, and predicate sections.  The
  explorer was not a store defect at all: its list is gated on the first-launch
  storage-option bootstrap, and in the headless simulator the option stays
  unset (no one can tap the prompt), leaving the explorer unconfigured.  With
  the storage option seeded to local, the explorer lists London and Music.
- **Found during the store migration.**

### Query group, link, and predicate lists load every row in the store
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADQueryViewDataSource.m` (the
  `queryLinksController`, `queryGroupsController`, and `queryPredicatesController`
  getters); `MADDesigner/Source/MTGroupByViewController.m` (`-viewDidLoad`)
- **Behavior:** Only `queryTablesController` filtered rows by the open query;
  the link, group, and predicate lists fetched every row of their entity, so a
  second query's rows would appear in the first query's lists.  The
  pre-migration fetched-results controllers had the same shape, so this was
  preserved behavior rather than a new regression.
- **Now:** the data source stores the query identifier and each list filters to
  it (links by `hasLeftField.inQueryTable.inQuery.identifier`, groups and
  predicates by `inQuery.identifier`); the group-by picker scopes to the
  document's default query; and the restored change-notification handler resets
  all four lists when any query row changes.
- **Found during the store migration.**

### The choose-field list used to fetch a single field; it now fetches all of them
- **Status:** Fixed
- **Where:** `MADDesigner/Source/MADQueryChooseFieldController.m`
  (`-sections`)
- **Behavior:** The pre-migration controller built its sectioned
  fetched-results controller from `[RptqQueryField fetchRequestFields:1]` -- a
  fetch limited to one row -- so the picker showed at most one field.  The
  store-backed getter fetches every `RptqQueryField` and groups them by table
  alias.
- **Now:** the all-fields shape is confirmed right -- a field picker showing one
  row was the bug -- and the list honors the presenter's `excludeTables` (the
  link builder excludes the table being linked, by alias).
- **Found during the store migration.**

### MADToolboxStyleViewController passes an uninitialized value to a setter
- **Status:** Fixed 2026-10-28.
- **What:** `core.CallAndMessage` reports that the argument to a property setter at
  `MADToolboxStyleViewController.m:609` is uninitialized -- the value can be read before
  any assignment on some paths.
- **Where:** `MADDesigner/Source/MADToolboxStyleViewController.m:609`.
- **Now:** `size` is initialized to `CGSizeZero` and `_stepperSizeHeight.value` /
  `_stepperSizeWidth.value` read `sizeHolder.height` and `sizeHolder.width`, matching
  the sibling margin, padding and border steppers above them.

### The app passes possibly-nil values to non-null parameters
- **Status:** Fixed 2026-10-28.
- **What:** Three argument sites where a value that can be nil reaches a parameter the
  declarations call non-null: `AppDelegate.m:210`, `MADQueryBuilderSplitViewController.m:151`,
  `MADQueryChooseFieldController.m:169`.
- **Where:** the file:line list above.
- **Evidence:** `nullability.NullPassedToNonnull` in `xcodebuild analyze`.
- **Now:** `AppDelegate.m` guards `rootClass` and `topClass` before calling
  `NSStringFromClass`; `MADQueryBuilderSplitViewController.m` guards
  `barButtonItemRevealQuery != nil` instead of passing a nil first argument to
  `-[NSArray initWithObjects:]`; and `MADQueryChooseFieldController.m` checks
  `current == nil` alongside the alias comparison so the first section array is
  always allocated even when a field's `inQueryTable.alias` is nil.

### `MADFontSelectorViewController -setFamilyName:` calls itself recursively
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/MADFontSelectorViewController.m:155`.
- **Behavior:** `- (void)setFamilyName:(NSString *)familyName` wrote
  `self.familyName = [familyName copy];`, invoking itself in an infinite recursion
  whenever `setSelectedFamilyName:` or `self.familyName = ...` was called.
- **Now:** `-setFamilyName:` assigns `_familyName = [familyName copy];`.

### The Refresh / Formatting / Page status label in the Viewer toolbar was unreadable on Liquid Glass
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/MADLabelStatus.m:50-58`,
  `MADCocoaExtensions/Source/MADLabelTitle.m:114`, and
  `MADDesigner/Source/MADThemeManager.m`.
- **Behavior:** `MADLabelStatus` and `MADLabelTitle` hardcoded
  `NSForegroundColorAttributeName: [UIColor whiteColor]`, and `MADThemeManager`
  configured opaque blue bars in Light Mode vs. dark blur in Dark Mode while forcing
  white `UIBarButtonItem.tintColor`. On modern iOS with system/Liquid Glass bar
  materials, white text and bar buttons had low or zero contrast in Light Mode.
- **Now:** `MADThemeManager` uses `configureWithDefaultBackground` and semantic
  dynamic colors (`labelColor`, `secondaryLabelColor`, `systemBlueColor`),
  `MADLabelTitle` uses `[UIColor labelColor]`, and `MADLabelStatus` uses
  `[UIColor labelColor]` and `[UIColor secondaryLabelColor]`.
- **Test:** `MADCocoaExtensionsTests/MADLabelTitleTests`.

### `MADTabBarController` recreated all three tab view controllers on every `-viewWillAppear:`
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/MADTabBarController.m:85-104,138-143`.
- **Behavior:** `-viewWillAppear:` unconditionally instantiated and assigned new
  Query, Designer, and Viewer view controllers, and `-viewDidDisappear:` cleared
  `self.viewControllers = nil` even when a modal sheet was presented over the tab bar.
- **Now:** `-viewWillAppear:` populates `self.viewControllers` only when
  `self.viewControllers.count == 0`, and `-viewDidDisappear:` clears them only when
  `self.isMovingFromParentViewController || self.isBeingDismissed`.

### `MADDesignerViewController`: editing a dynamic label's field looked up the label by the field ID and anchored the popover at `CGRectZero`
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/MADDesignerViewController+CollectionView.m`
  (`-editDocumentObjectLabelDynamic:`) and
  `MADDesigner/Source/MADDesignerViewController+ElementSaving.m`
  (`-tableViewControllerChooseFieldDidFinish:withFieldID:`).
- **Behavior:** `-editDocumentObjectLabelDynamic:` looked up `viewToEdit` in
  `self.view.scroller.container.sectionLabels` (which is keyed by section identifier)
  using the element's identifier, returning `nil` and anchoring the popover at
  `CGRectZero`. Then, when the user chose a new field in
  `-tableViewControllerChooseFieldDidFinish:withFieldID:`, it fetched
  `+[RptqDocumentElementLabelDataField newDocumentElementWithIdentifier:field.identifier ...]`
  instead of `self.objectIdEditDynamicLabel.longLongValue`, so the edited label element
  was never found or updated.
- **Now:** `-editDocumentObjectLabelDynamic:` looks up `viewToEdit` in
  `self.elementViewsDictionary[@(object.identifier)]`, and
  `-tableViewControllerChooseFieldDidFinish:withFieldID:` fetches the label element using
  `self.objectIdEditDynamicLabel.longLongValue` and clears `self.objectIdEditDynamicLabel`.
- **Test:** `MADDesignerUnitTests testChooseFieldDidFinishUpdatesEditedDynamicLabelFieldReference`.

### `MADDesignerViewController -sectionForLabelTag:` and `-documentSectionViewWithIdentifier:` looked up the wrong section
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/MADDesignerViewController.m` (`-sectionForLabelTag:`
  and `-documentSectionViewWithIdentifier:`).
- **Behavior:** `-sectionForLabelTag:(NSInteger)tag` ignored its `tag` parameter and
  queried `self.lastSelectedSectionControlPanel` instead.
  `-documentSectionViewWithIdentifier:(NSInteger)identifier` compared
  `((MADDesignerSectionView *)subview).tag == identifier`, but `MADDesignerSectionView`
  stores its section ID in `.identifier` while `UIView.tag` remains `0`.
- **Now:** `-sectionForLabelTag:` queries `(int64_t)tag`, and
  `-documentSectionViewWithIdentifier:` compares
  `((MADDesignerSectionView *)subview).identifier == identifier`.
- **Test:** `MADDesignerUnitTests testSectionForLabelTagUsesPassedTagNotLastSelectedSectionControlPanel`
  and `testDocumentSectionViewWithIdentifierMatchesIdentifierPropertyNotViewTag`.

### `MADViewerController -showPrintDialog` inverted queue priority and `MADOperationLoadPrintPageRender -main` read an uninitialized `MADocument *` pointer
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/MADViewerController+PrintingAndExport.m`
  (`-showPrintDialog` and `-[MADOperationLoadPrintPageRender main]`).
- **Behavior:** `-showPrintDialog` dispatched a block to
  `DISPATCH_QUEUE_PRIORITY_BACKGROUND` whose body immediately called
  `dispatch_sync(dispatch_get_main_queue(), ...)`, causing a main-thread priority
  inversion while doing no background work. In `MADOperationLoadPrintPageRender -main`,
  local variable `MADocument *document;` was never initialized from `self.document`
  before `document.printPageRenderer` was read and assigned.
- **Now:** `-showPrintDialog` dispatches UI presentation with
  `dispatch_async(dispatch_get_main_queue(), ...)`, and
  `-[MADOperationLoadPrintPageRender main]` initializes
  `MADocument *document = self.document;`.

### Unselected tab bar icons forced `UIImageRenderingModeAlwaysOriginal` on white PNG strokes, making them invisible in Light Mode and over white surfaces on Liquid Glass
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/UIViewController+tabBarItem.m:32-38`,
  `MADDesigner/Source/MADThemeManager.m:82-116`, and
  `MADDesigner/Resources/Assets/Images.xcassets/UIBarButtonItem*8.imageset/Contents.json`.
- **Behavior:** `UIViewController+tabBarItem` created `tabBarItem.image` with
  `UIImageRenderingModeAlwaysOriginal` while creating `tabBarItem.selectedImage` with
  `UIImageRenderingModeAutomatic`, and the three tab bar icon asset sets (`UIBarButtonItemDatabase8`,
  `UIBarButtonItemMadDesigner8`, `UIBarButtonItemMadViewer8`) had no template rendering intent.
  Because the underlying PNGs are white strokes with small red accents on a transparent background,
  the selected tab was tinted blue by UIKit, whereas unselected tabs rendered raw white pixels on
  the white Liquid Glass capsule in Light Mode (leaving only tiny red accents visible) and had
  poor contrast in Dark Mode when floating over white content.
- **Now:** Both `tabBarItem.image` and `tabBarItem.selectedImage` use
  `UIImageRenderingModeAlwaysTemplate`, the three asset catalog image sets declare
  `"template-rendering-intent" : "template"`, and `MADThemeManager` configures unselected tab
  bar items with full-contrast `[UIColor labelColor]`.
- **Test:** `MADDesignerUnitTests testTabBarAndViewerToolbarLayout`.

### `MADNavigationControllerViewer` and `MADNavigationControllerQueryBuilder` bottom toolbars overlapped the floating `UITabBar` on iOS 26 and squished `MADLabelStatus`
- **Status:** Fixed 2026-10-28.
- **Where:** `MADDesigner/Source/MADNavigationControllerViewer.m`,
  `MADDesigner/Source/MADNavigationControllerQueryBuilder.m`, and
  `MADDesigner/Source/MADLabelStatus.m`.
- **Behavior:** On iOS 26+, `UINavigationController` hosts its toolbar inside a private
  `FloatingBarContainerView` positioned using only the window's bottom safe area inset,
  ignoring the parent `UITabBarController`'s floating `UITabBar`. As a result, even though
  `UINavigationController` reserved space above the tab bar when sizing `MADViewerController.view`,
  the status toolbar itself was pinned at the bottom of the screen directly underneath the
  floating `UITabBar`. Additionally, iOS 26 wraps `UIBarButtonItem.customView` (`MADLabelStatus`)
  in `_UITAMICAdaptorView` inside `UIPlatformGlassInteractionView`, which compressed
  `MADLabelStatus` to `38pt` wide because `MADLabelStatus` had no `-intrinsicContentSize` or
  width/height constraints.
- **Now:** `MADNavigationControllerViewer` and `MADNavigationControllerQueryBuilder` implement
  `-viewDidLayoutSubviews` to position both classic `self.toolbar` (`self.toolbar.superview == self.view`)
  and iOS 26's `FloatingBarContainerView` directly above `self.tabBarController.tabBar` when the
  tab bar is visible, and `MADLabelStatus` provides `-intrinsicContentSize` (`230x44`) and
  explicit width/height constraints so the 3-line status readout is not compressed inside the
  floating toolbar pill.
- **Test:** `MADDesignerUnitTests testTabBarAndViewerToolbarLayout`.

### `MAD Viewer` launched to a black screen with a missing `UIScene` lifecycle manifest, uncompiled app sources, and unbundled storyboards and sample assets
- **Status:** Fixed 2026-10-29.
- **Where:** `MADDesigner/Targets/MADViewer/info.plist`,
  `MADDesigner/Targets/MADViewer/SupportingFiles/main.m`,
  `MADDesigner/Source/AppDelegate.m`, `MADDesigner/Source/MADTabBarController.m`,
  `MADDesigner/Source/MADExplorerNavigationItem.m`,
  `MADDesigner/Source/MADExplorerController.m`,
  `MADDesigner/Source/MADExplorerController+DocumentActions.m`,
  `MADDesigner/Source/MADUpgradeManager.m`, and
  `MADDesigner/MAD Designer.xcodeproj/project.pbxproj`.
- **Behavior:** Launching the `MAD Viewer` app target logged
  `"`UIScene` lifecycle will soon be required. Failure to adopt will result in an assert in the future."`
  and displayed a solid black window. Specifically:
  1. `MADDesigner/Targets/MADViewer/info.plist` had no `UIApplicationSceneManifest` and no
     `UIMainStoryboardFile`, and `MADViewerAppDelegate.m` instantiated a manual `UIWindow` with no
     `rootViewController`.
  2. In `project.pbxproj`, `MAD Viewer`'s `Sources` build phase compiled only 7 files (missing
     `AppDelegate.m`, `SceneDelegate.m`, `MADExplorerController.m`, `MADTabBarController.m`,
     `MADViewerController.m`, and the rest of `MADDesigner/Source/`), its `Resources` build phase
     bundled only 4 files (missing `MADExplorer.storyboard`, `MADDesigner.storyboard`,
     `SampleDatabases.xcassets`, `FontAwesome.ttf`, and the about/store storyboards), and its
     Debug configuration lacked `MAD DesignerDebug.entitlements` (`group.everydayapps.mad.local`).
  3. `MADTabBarController` always created all 3 tabs (`MADQueryBuilderSplitViewController`,
     `MADNavigationControllerDesigner`, and `MADNavigationControllerViewer`) and kept `UITabBar`
     visible; `MADExplorerNavigationItem` hardcoded `"MAD Designer"` as its title; and
     `MADExplorerController` left the `+` (Create New Document) bar button item visible.
- **Now:** `MAD Viewer` shares `AppDelegate` and `SceneDelegate` with `MAD Designer` (retiring the
  stale `MADViewerAppDelegate` copy and selecting viewer identifiers/names under `#if MAD_VIEWER`),
  declares `UIApplicationSceneManifest` (`SceneDelegate` + `MADExplorer` storyboard) in
  `MADDesigner/Targets/MADViewer/info.plist`, compiles the full shared source set and bundles all
  required storyboards/assets/resources in `project.pbxproj`, titles the explorer `"MAD Viewer"`,
  hides the `+` button in `MADExplorerController`, and configures `MADTabBarController` with a
  hidden `UITabBar` and `[navControllerViewer]` as its sole child controller when `MAD_VIEWER` or
  `[MADApplication isMADViewer]` is true.
- **Test:** `MADDesignerUnitTests testMADViewerModeHidesTabBarOmitsDesignerTabsAndHidesAddDocumentButton`.

### `MADNavigationController +documentNavigationControllerWithType:document:` threw `NSInternalInconsistencyException` for `MADNavigationControllerTypeViewer` in `MAD Viewer`
- **Status:** Fixed 2026-10-29.
- **Where:** `MADDesigner/Source/MADNavigationController.m:20-23,149-182`.
- **Behavior:** `+documentNavigationControllerWithType:document:` wrapped its entire `switch (type)`
  block (including `case MADNavigationControllerTypeViewer:`) inside `#if MAD_DESIGNER`, falling
  through to `@throw [NSException exceptionWithName:NSInternalInconsistencyException ...]` whenever
  compiled into the `MAD Viewer` target (where `MAD_VIEWER=1` and `MAD_DESIGNER` is not defined).
- **Why it matters:** Opening any document in `MAD Viewer` asks `MADTabBarController` to build the
  viewer navigation controller via
  `[UINavigationController documentNavigationControllerWithType:MADNavigationControllerTypeViewer document:document]`,
  which unconditionally crashed with `NSInternalInconsistencyException`.
- **Now:** `MADNavigationControllerViewer.h` is imported unconditionally and
  `case MADNavigationControllerTypeViewer:` is compiled in both `MAD Designer` and `MAD Viewer`,
  while `MADNavigationControllerTypeDesigner` and `MADNavigationControllerTypeQuery` remain scoped
  to `#if MAD_DESIGNER`.
- **Test:** `MADDesignerUnitTests testNavigationControllerViewerFactoryAndNavigationBar`.

### `MADViewerController` set its Refresh button, Done button, and refresh activity indicator on the hidden `self.tabBarController.navigationItem` instead of `self.navigationItem`
- **Status:** Fixed 2026-10-29.
- **Where:** `MADDesigner/Source/MADViewerController.m:203-204,225,421,442`.
- **Behavior:** `-viewDidAppear:`, `-viewDidDisappear:`, `-setDisplayActive`, and
  `-setDisplayInactive` mutated `self.tabBarController.navigationItem.rightBarButtonItem` and
  `leftBarButtonItem`. However, `MADTabBarController -viewDidLoad` hides its enclosing navigation
  controller's navigation bar (`[self.navigationController setNavigationBarHidden:YES animated:NO]`),
  and the visible navigation bar in the viewer is `MADNavigationControllerViewer`'s `MADViewerNavigationBar`,
  which displays `MADViewerController`'s own `self.navigationItem`.
- **Why it matters:** When `-setDisplayInactive` started a refresh, the spinning
  `UIActivityIndicatorView` was placed on the hidden `tabBarController.navigationItem` while the
  visible navigation bar kept showing the static Refresh icon; and `-viewDidAppear:` /
  `-setDisplayActive` wrote their fresh `buttonRefresh` and `buttonDone` items to the hidden
  navigation item instead of the visible one.
- **Now:** `-viewDidAppear:`, `-viewDidDisappear:`, `-setDisplayActive`, and `-setDisplayInactive`
  all update `self.navigationItem`.
- **Test:** `MADDesignerUnitTests testViewerControllerNavigationItemsSetOnOwnNavigationItem`.

### `MADOperationInstallSampleDocument` checked `fileExistsAtPath:` before appending the `.mad` file extension, overwriting existing sample documents
- **Status:** Fixed 2026-10-29.
- **Where:** `MADDesigner/Source/MADOperationInstallSampleDocument.m:60-85` (and the companion
  `fileExistsAtPath:` guard in `MADDesigner/Source/MADOperationInstallSampleDatabase.m:51-77`).
- **Behavior:** `MADOperationInstallSampleDocument -execute` built
  `destination = [localDocumentsDirectory URLByAppendingPathComponent:_filename isDirectory:NO]`
  (e.g. `.../Documents/London` without `.mad`), checked
  `[[NSFileManager defaultManager] fileExistsAtPath:destination.path isDirectory:&isDirectory]`,
  and only *after* `fileExistsAtPath:` returned `NO` appended
  `destination = [destination URLByAppendingPathExtension:_fileExtension]` (`.../Documents/London.mad`)
  and overwrote the file.
- **Why it matters:** Because `Documents/London` (without `.mad`) never exists on disk, the upgrade
  existence check always evaluated to `NO`, and launching `MAD Viewer` (or resetting `NSUserDefaults`)
  overwrote any existing `London.mad` or `Music.mad` in the shared app group container. Conversely,
  `MADOperationInstallSampleDatabase` trusted the `NSUserDefaults` boolean alone without checking
  whether `chinook.sqlite3` actually existed on disk.
- **Now:** `MADOperationInstallSampleDocument` appends `_fileExtension` to `destination` before
  calling `fileExistsAtPath:`, and `MADOperationInstallSampleDatabase` verifies both the user-defaults
  key and `fileExistsAtPath:` on `databaseURL.path`.
- **Test:** `MADDesignerUnitTests testInstallSampleDocumentDoesNotOverwriteExistingFileWithExtension`.

### `MADExplorerController -documentManagerDidChangeContent:removes:updates:completion:` called `performBatchUpdates:` on an unmounted `UICollectionView` (`window == nil`), crashing with `NSInternalInconsistencyException`
- **Status:** Fixed 2026-10-29.
- **Where:** `MADDesigner/Source/MADExplorerController.m:402-415`.
- **Behavior:** When `MADFilesController` finished enumerating files and delivered insertions to
  `MADExplorerController -documentManagerDidChangeContent:removes:updates:completion:` while
  `self.collectionView.window == nil` (before the collection view had ever been added to a window
  or performed its initial layout), calling `[self.collectionView performBatchUpdates:completion:]`
  caused `UICollectionView` to query `[dataSource collectionView:numberOfItemsInSection:0]` for the
  first time at the start of the batch — after `fileMetaDatum` already held the inserted items —
  and then apply `insertItemsAtIndexPaths:`, raising `NSInternalInconsistencyException`
  (`Invalid batch updates detected`).
- **Now:** When `self.collectionView.window == nil`, `-documentManagerDidChangeContent:removes:updates:completion:`
  calls `[self.collectionView reloadData]` and invokes `completion(YES, nil)` directly.
- **Test:** `MADDesignerUnitTests testMADViewerModeHidesTabBarOmitsDesignerTabsAndHidesAddDocumentButton`.

## CLI

### BUG-010 — `sources apply` formula rewrite lacks brace and dollar-brace reference tokens
- **Component:** CLI source migration / formula elements
- **Status:** Fixed (verified on PR head `23d15f2fd3aacdb138a3a90130c4d9e033273c1c`)
- **Where:** `CLI/Source/Commands/MADCLISourceMigration.m` (`MADCLISourceTokenKind`, `MADCLISourceTokenize`, `MADCLISourceIsIdentifierAtom`, `MADCLISourceQuoteReplacement`, `MADCLISourceFormulaResolver -rewriteSource:errorCode:errorDetail:`) and its per-formula migration loop; compare `MAD/Source/MADQL/MADQLDocumentAuthoring.m` (`MADQLFormulaTokenize` with `BraceQuoted`/`DollarBraceQuoted`, `MADQLFormulaReplacementForNewKey`), `docs/developers/cli.md` (`madql apply` formula token forms), `CLI/Tests/run-madql-apply-formula-tests.py` (`formula-escape-source`) and `CLI/Tests/run-authoring-tests.sh` (formula migration section).
- **Evidence:** `MADCLISourceTokenKind` has no brace or dollar-brace token. `{` and `}` fall through to `MADCLISourceTokenOther`, and `$` is an identifier-start character in `MADCLISourceIsIdentifierStart`, so `${...}` lexes as the identifier `$` followed by `{` and other tokens. The resolver treats `$` as a field reference and fails with `dangling-reference` ("the identifier '$' is not a field of this query"); `{Field}` is only rewritten when its inner identifier scans as a whole token and the replacement needs no quoting, otherwise it fails `unsupported-expression` although the brace form is a valid quoted reference. Every nonempty formula's source is passed through `rewriteSource:` during the migration pass, and failure records an error diagnostic ("The formula element … cannot be migrated"). `madql apply` has explicit `BraceQuoted`/`DollarBraceQuoted` tokens plus brace/dollar-brace escaping in `MADQLFormulaReplacementForNewKey`, and its CLI suite covers bracket, brace, dollar-brace, backtick and double-quoted escaped references; the `sources apply` formula test uses only bare `s.amount`.
- **Reproducer (source-level):** Take a formula element stored on a SQL-source document with `source` containing `${Amount}` (or `{Amount}` renamed to a non-bare alias) and drive the `sources apply` migration resolver: `MADCLISourceTokenize` emits `$` as an identifier token and the resolver rejects it before rewriting, whereas the same stored text on a revision-5 document is handled by `madql apply`. No runtime execution was performed for this record.
- **Impact:** `sources apply` cannot migrate or safely rebind SQL-source documents whose formulas use brace or dollar-brace reference spelling, and can reject representable `{...}` renames. Formula token acceptance is asymmetric between the two rename paths, so formula/token compatibility work for Stage 3E.3 cannot assume one implementation covers both.
- **Next decision / missing proof:** Extend or consolidate the migration formula tokenizer with the documented brace forms (`DEBT-006`), add `sources apply` regression coverage for `{...}`, `${...}` and escaped braces, and decide refusal behavior for unsupported token spellings; no fix is authorized by this record. Related design: `DESIGN-004`.
- **Now:** Fixed on the PR head: shared quoted-reference scanning and form-aware replacement helpers are exported from MADQLDocumentAuthoring and used by both `madql apply` and `sources apply`, adding `{...}`/`${...}` tokens and doubled-closer escaping while preserving each resolver's scopes, keyword rules and diagnostics; `DEBT-006` remains open for the remaining duplicated grammar/scope frontends.
- **Test:** `CLI/Tests/run-madql-apply-formula-tests.py` (172 passed), `CLI/Tests/run-authoring-tests.sh` (590 passed, including brace/dollar-brace rewrite, literal/comment preservation and malformed brace/dollar-brace refusals).
- **Commit:** Commit `23d15f2fd3aacdb138a3a90130c4d9e033273c1c` (PR head).

### BUG-015 — `mad serve` duplicate and WPF restore drop field-image presentation and binding
- **Component:** CLI `mad serve` layout contract / Windows WPF designer image element duplicate and restore
- **Status:** Fixed (merged PR #123; verified present at base `9f5a887b9a2db48339014a47cce067028ee9a268`)
- **Where:** Base `CLI/Source/MADCLIServe.m` (`MADCLIServeDuplicateElement`, element dictionary contract, `MADCLIServeSetElementContent`), `Windows/App/Mad.Designer.Windows/Models/LayoutModel.cs` (`ImageContent`), `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs` (`ElementContent` serialization), `Windows/App/Mad.Designer.Windows/ViewModels/DesignerViewModel.cs` (`CaptureContent`, `RestoreElementsAsync`), and `CLI/Tests/run-element-integrity-tests.py`.
- **Evidence:** The base duplicate helper copied `MADData` PNG bytes for a field-backed PNG image element but did not copy `presentation` or `referencesField`, so a field image duplicated as an embedded image with no binding (or an embedded image lost its declaration context); the serve element dictionary also omitted `image.presentation` and `image.field`/`referencesField`, and WPF `LayoutModel`/`EngineService`/`CaptureContent`/`RestoreElementsAsync` carried neither field, dropping them on delete-undo restore. The process fixture with two distinct field PNGs and one embedded image fails the snapshot/duplicate expectations against the base Linux binary (recorded in the Stage 3E.2C evidence); the candidate serializes `presentation` and `field`, validates image input before mutation, and carries both through duplicate and WPF-style restore.
- **Reproducer:** Build the shared fixture in `CLI/Tests/run-element-integrity-tests.py`; call `layout-model` and inspect an image element (base omits `presentation` and field binding), then `duplicate-elements` for the field image and embedded image, or remove and restore through WPF content capture (base loses presentation/binding). Reopen the saved document and render the duplicate/restore result.
- **Impact:** Duplicated or delete-undone image elements silently change representation: field-backed row PNGs become embedded bytes/unbound and embedded images lose their intended binding, producing blank or wrong images and persisting a different definition than the user duplicated.
- **Next decision / missing proof:** Candidate fix is on `feat/mad-element-integrity-refresh-lab`; pending PR review/merge. Related contract work: `BUG-013` (formula aggregate contract), sibling omission `BUG-016` (barcode payload mode and second slot).
- **Now:** Fixed in merged PR #123: serve/WPF duplicate and restore preserve image presentation and field binding; verification coverage is present at base `9f5a887b9a2db48339014a47cce067028ee9a268`.
- **Test:** `CLI/Tests/run-element-integrity-tests.py`, `Windows/App/Mad.Designer.Windows.Tests/ElementDefinitionIntegrityTests.cs`, `Linux/Tests/RptqDocumentElementFormulaTests.m`
- **Commit:** PR #123 merged at `9f5a887b9a2db48339014a47cce067028ee9a268`; fix implementation `40be2c74a6c947d0b0e8a27c69f9b72e14ba9027`.

### BUG-016 — `mad serve` duplicate and WPF restore drop barcode payload mode and second slot
- **Component:** CLI `mad serve` layout contract / Windows WPF designer barcode duplicate and restore
- **Status:** Fixed (merged PR #123; verified present at base `9f5a887b9a2db48339014a47cce067028ee9a268`)
- **Where:** Base `CLI/Source/MADCLIServe.m` (`MADCLIServeDuplicateElement`, `MADCLIServeElementDict`, `MADCLIServeSetElementContent`), `Windows/App/Mad.Designer.Windows/Models/LayoutModel.cs` (`BarcodeContent`), `Windows/App/Mad.Designer.Windows/Engine/EngineService.cs` (`ElementContent`), `Windows/App/Mad.Designer.Windows/ViewModels/DesignerViewModel.cs` (`CaptureContent`, `RestoreElementsAsync`), `CLI/Tests/run-element-integrity-tests.py`, and `DESIGN-001`.
- **Evidence:** The base duplicate implementation copied barcode type, human-readable setting, static input and first field binding but omitted `payloadMode`; the serve snapshot omitted `payloadMode` and the second slot (`useStaticInput2`, `staticInput2`, `field2`), and WPF layout/content capture and restore likewise dropped them. Canonical `DECIMAL(38,2)` `10.50` therefore reverted to the legacy path that encodes `11`, and a two-slot barcode lost its second payload (`000123` in the fixture). The shared fixture exercises canonical vs legacy 10.50/11, two-slot static/field inputs and malformed combinations; the base fails the expected snapshot/duplicate checks, while the candidate preserves `payloadMode`, both slots and field bindings, validates before mutation, and renders the exact payloads after save/reopen.
- **Reproducer:** Build the fixture in `CLI/Tests/run-element-integrity-tests.py` with canonical and legacy field barcodes and a two-slot barcode; duplicate or WPF remove/restore each, inspect `layout-model` (base omits payloadMode/slot2), and render the copies (base emits legacy `11` instead of canonical `10.50` and drops slot2).
- **Impact:** Duplicating or undoing deletion of a barcode silently changes encoded machine payloads and can discard the second field/static slot, violating the exact canonical payload contract (`BUG-004`); persisted bar codes can differ from the reviewed definition.
- **Next decision / missing proof:** Candidate fix is on `feat/mad-element-integrity-refresh-lab`; pending PR review/merge. Related: `BUG-013`, `BUG-015`, `BUG-004`, and resolved policy `DESIGN-001`.
- **Now:** Fixed in merged PR #123: serve/WPF snapshot, duplicate and restore preserve barcode payload mode and both slots; verification coverage is present at base `9f5a887b9a2db48339014a47cce067028ee9a268`.
- **Test:** `CLI/Tests/run-element-integrity-tests.py`, `Windows/App/Mad.Designer.Windows.Tests/ElementDefinitionIntegrityTests.cs`, `Linux/Tests/RptqDocumentElementFormulaTests.m`
- **Commit:** PR #123 merged at `9f5a887b9a2db48339014a47cce067028ee9a268`; fix implementation `40be2c74a6c947d0b0e8a27c69f9b72e14ba9027`.

### BUG-019 — `mad serve` has no per-handle close; open handles retain working copies, file descriptors and generation pins
- **Component:** CLI `mad serve` handle lifecycle / retained cache and temporary resources
- **Status:** Fixed (verified on PR head `23d15f2fd3aacdb138a3a90130c4d9e033273c1c`)
- **Where:** `CLI/Source/MADCLIServe.m` (`MADCLIServeOpen`, `MADCLIServeDispatch` method list, `MADCLIServeSyncProtectedGenerations`, `MADCLIRunServe` shutdown cleanup).
- **Evidence:** The serve method table exposes `open`, `refresh`, `shutdown` and recovery methods, with no close/release-handle operation; entries remain in the `documents` dictionary until process shutdown. In one long-lived Linux serve process (constant PID, warmed up, 5,000-row SQLite fixture), 20 same-handle refresh cycles kept 2 cache generations, 5 file descriptors and one persistent working copy; 20 open/refresh cycles without close accumulated 21 handles: RSS grew 55,664→80,852 kB, file descriptors 5→65 (one SQLite `.maddb` fd per handle), cache generations 2→21 (447,216→4,678,402 bytes), and 21 `/tmp/GNUstepSecure0/mad-headless-…/StoreContent/store.sqlite` working copies (~983 KB each) remained until shutdown, which removed the temp copies. The process remained alive and exact (`rowCount` 5000 each cycle, unique generations); a failed refresh after source corruption returned an error and a retry succeeded in the same process.
- **Reproducer:** Run D3 `controller.py` inside the Linux runtime container against the fixed 5,000-row SQLite fixture: open one handle and refresh 20 times (fds/cache constant, RSS growth separate in `BUG-020`), then open a new handle and refresh 20 times (fds/cache/temp copies grow with handle count). No close method exists to release a handle without `shutdown`.
- **Impact:** A long-lived native host or automation client that opens documents and replaces them without restarting `mad serve` cannot release document working stores, SQLite connections or pinned result generations; memory, file descriptors, temporary copies and cache storage grow with handled document count. This does not prove a leak within one handle (same-handle cache/fd/temp counts stayed bounded).
- **Next decision / missing proof:** Decide whether serve should expose an explicit close/release-handle request and its pin/temp cleanup semantics, or whether hosts must reuse one handle/shutdown. Production change is out of scope for the Stage 3E.2D diagnostic phase; owner review required. Related: `BUG-020` (same-handle RSS observations), `DEBT-009`.
- **Now:** Fixed on the PR head: additive protocol-2 `close` capability with monotonic positive 32-bit process-session handles, structured refusals (`invalid_handle`, `closed_handle`, `unknown_handle`, `handle_exhausted`, `document_busy`, `dirty_document`, `recovery_active`, `untitled_document`), clean-idle-only default close without implicit save/discard, and handle-owned cleanup. WPF negotiates the capability and leaves old engines untouched; window close remains process shutdown. A replaced dirty document is refused by close and remains open until process shutdown (no unsaved work is discarded); Linux cached-open `.mdcache` fd retention is tracked in `BUG-021`.
- **Test:** `CLI/serve-protocol.py` (490 passed including per-handle close, pins, preview/composed, recovery, dirty/conflict, stale/closed/unknown/invalid handles and EOF), `Windows/App/Mad.Designer.Windows.Tests/EngineServiceTests.cs` (`CloseAsync_IsCapabilityNegotiated_AndReleasesCleanHandles`), `Windows/Client/Mad.Client/MadEngineClient.cs`, `CLI/Source/MADCLIServe.m`; open/refresh/close matrix in private evidence (baseline 20 handles: 62 fds/20 temp copies/20 cache gens/20 pins vs candidate: 0 temp copies/2 cache gens/0 pins).
- **Commit:** Commit `23d15f2fd3aacdb138a3a90130c4d9e033273c1c` (PR head).

### BUG-020 — Same-process serve refresh shows linear RSS growth (~270 kB per 5,000-row cycle) with constant fds/cache/temp state
- **Component:** MAD refresh / headless serve per-cycle memory lifetime
- **Status:** Fixed (verified on PR head `23d15f2fd3aacdb138a3a90130c4d9e033273c1c`)
- **Where:** `CLI/Source/MADCLIServe.m` (`MADCLIServeRefresh`), `MAD/Source/MADOperationRefresh.m` (staging/commit), `MADSqlite3/Source/MADDataTableFast.m` / `MADDatabaseSqlite3.m` row materialization, and `MADAPI/Source/MADNotificationDidReadRows.m` (`DEBT-009`).
- **Evidence:** In one long-lived Linux serve process (constant PID, 5,000 rows per refresh, warmed up), 20 consecutive same-handle refresh cycles returned `ok`, `rowCount` 5000 and a new generation each time while VmRSS after each cycle rose monotonically from 50,272 kB to 55,664 kB (≈270 kB/cycle; final quiescent after the later cycles 80,852 kB). Throughout those 20 same-handle cycles file descriptors stayed 5, the single working-copy temp file remained (peak 2 during a refresh), cache generation count stayed 2, cache bytes stayed 446,926, and the generation receipt remained one. Competing explanations: retained ObjC/row buffers or operation/observer state per refresh versus allocator arenas/high-water not returned to the OS; RSS alone cannot distinguish them. `gdb`, `valgrind`, `perf`, and ASan were unavailable in the runtime image, so object/queue/observer/SQLite-statement lifetimes remain unverified.
- **Reproducer:** Run D3 `controller.py` (20 same-handle 5,000-row refreshes, sampling `/proc/<pid>/status` VmRSS and fds between cycles). Smallest falsifying experiment: run 200 same-handle cycles and sample RSS/allocated blocks on an instrumented Linux build (or add an autorelease-pool/ownership diagnostic) to distinguish linear retention from allocator high-water; do not optimize or alter synchronization before that proof.
- **Impact:** If retained rather than allocator high-water, long editing sessions in a single handle could grow memory proportionally to refresh count. No correctness failure or row mismatch occurred in any cycle; no production fix is authorized by the Stage 3E.2D diagnostic phase.
- **Next decision / missing proof:** Owner review of the diagnosis; instrumented lifetime measurement and 200-cycle scaling experiment to confirm or falsify retention. Related: `BUG-019`, `DEBT-009`, `DEBT-010`.
- **Now:** Fixed on the PR head: the recursive `__block` blocks in `MADQLBuildStatementFromRows` (`buildRelation`, `walk`) and the write-side `collectNodes` walk captured their own `__block` storage, retaining `MADQLRebuildContext`, `MADQLPersistedRows` and the rebuilt statement graph for every definition read during refresh. Clearing each block variable after its synchronous walk releases the graphs: 60-cycle same-handle RSS is flat after warm-up (52,368 kB unchanged) and native macOS leaks no longer reports `__MADQLBuildStatementFromRows_block_invoke` cycles; multi-read rebuilds remain. No restricted table, synchronisation, transaction, retain/release or row-notification code changed.
- **Test:** `MAD/MADTests/MADQLDocumentPersistenceTests.m`, `Linux/Tests/MADQLDocumentPersistenceTests.m`, `Windows/Engine/Tests/MADQLDocumentPersistenceTests.m` (ARC weak-lifetime regression for the rebuilt statement graph); ns6 same-handle 60-cycle series before/after and native macOS `leaks`/`heap` in private evidence.
- **Commit:** Commit `23d15f2fd3aacdb138a3a90130c4d9e033273c1c` (PR head).


### BUG-021 — Linux serve retains one deleted `.mdcache` descriptor per cached-open document refresh
- **Component:** CLI `mad serve` handle release / Linux GNUstep cache-map reader
- **Status:** Fixed (verified on PR head `2a15c1bbe608b29d48598fdc2508d1dc1978f0e1`)
- **Where:** `CLI/Source/MADCLIServe.m` (`MADCLIServeClose` cleanup matrix), `MADFoundation/Source/MADDataTable.m` (`-loadFromCacheWithUrl:error:`), `Linux/Compat/NSPropertyListSerialization+Stream.m`, and the GNUstep `NSInputStream`/`NSData` path used while loading a cached column map.
- **Evidence:** With a fresh GNUstep home, a pre-populated cache (one open/refresh/close seed), then one handle opened from that cache and refreshed once: `/proc/<pid>/fd` after the refresh (before and after close) contains `/root/GNUstep/Library/Caches/220572570/220572570.mdcache (deleted)`; further refreshes on the same handle add no descriptor, while each new open/refresh/close cycle adds one (20 cycles: 3→22 fds after close; tmp copies 0, cache generations 2, pins 0, RSS stable at 53,080 kB after cycle 3). A fresh document with no cached generation at open does not retain the descriptor; native macOS open-close shows no surviving table/document objects or equivalent descriptors. This descriptor retention is independent of the fixed rebuild-graph memory growth (`BUG-020`) and of the generation-pin/temp-store cleanup (`BUG-019`).
- **Reproducer:** In the Linux build image, seed one generation with open/refresh/close, open the document again, refresh once, and inspect `/proc/<pid>/fd` for the deleted `220572570.mdcache` entry after close; repeat open/refresh/close 20 times and count descriptors.
- **Impact:** A long-lived Linux serve process loses one descriptor per cached document replacement, even after explicit close; no file contents, published generation or other handle is affected.
- **Next decision / missing proof:** Identify the owning reader (GNUstep stream/data lifetime or `MADDataTable -loadFromCacheWithUrl:` map close) with a focused Linux lifetime probe and close only that owner; no restricted table synchronization or retain/release policy change is authorized by this record. Related: fixed `BUG-019`, fixed `BUG-020`, `DEBT-009`.
- **Root cause and verification:** `MADDataTable -loadFromCacheWithUrl:error:` opens the `NSInputStream` and closes it after `+propertyListWithStream:options:format:error:`. The Linux compatibility shim also called `[stream open]` and `[stream close]`; GNUstep's `GSFileInputStream -open` allocates a fresh descriptor on every call and overwrites the previous one, so the second open leaked the original descriptor and the closing calls affected only the second descriptor. A focused ARC stream probe confirmed single open/close releases the descriptor after pool drain while every double-open leak persists. An `LD_PRELOAD` trace of `mad serve` cached open/refresh showed the stable `220572570.mdcache` opened twice consecutively (fds 6 and 7) with only fd 7 closed, while generation-specific maps opened and closed normally. Pre-fix 5 warm-up + 50-cycle probe: post-close fds 3→57, deleted `.mdcache` descriptors 0→54, rows 5000 every cycle, one digest, temp files 0, pins 0. Post-fix 5 warm-up + 50-cycle probe: fds constant 3, deleted `.mdcache` 0, temp files 0, pins 0, rows 5000, one digest; trace shows one open/close per map. The Windows shim had already fixed this identical defect in `c09b0a00d`; the Linux copy was stale.
- **Now:** Fixed on the PR head by matching the Windows shim: `Linux/Compat/NSPropertyListSerialization+Stream.m` reads the caller-owned, already-open stream without opening or closing it, preserving read-error and property-list error semantics and caller ownership. Linux and Windows shim header comments state the contract. No restricted table synchronization, transaction, bulk insertion, notification, retain/release or unrelated ownership code changed. A separate silent close-cleanup finding is recorded as open `BUG-022`.
- **Test:** `Linux/Tests/MADDataTableRegressionTests.m` (`testBaseTableLoadFromCacheReleasesStreamDescriptors`; mirrored in `Windows/Engine/Tests/MADDataTableRegressionTests.m`, Linux-guarded) failed pre-fix with `open=3` valid / `open=2` malformed and passes post-fix (`tests=78 needs=0 skips=0 failed=0`, 3560 checks); `CLI/serve-protocol.py` 493/0; 50-cycle probe and descriptor trace in private evidence.
- **Commit:** `2a15c1bbe608b29d48598fdc2508d1dc1978f0e1` (PR head).


### BUG-054 — Layout interchange drops element numeric formatting on emit/apply round trip
- **Component:** CLI layout interchange (`layout emit`/`layout apply`), shared layout model, native formatting persistence
- **Status:** Fixed (verified on PR head `77d4e4cd8df4662d4f4ac2f0ba04794bf3c8c285`; pending merge)
- **Where:** `CLI/Source/Authoring/MADCLILayoutInterchange.m` element dictionary/model conversion; compare `RptqDocumentElement.numericFormat` persistence in `.mad`.
- **Reproducer:** A copied synthetic document whose element has persisted `numericFormat` (enabled, decimalCount 3) loads and renders `$25.000` in the base AppKit Viewer and renders `25.00` after the iOS Format tab change (decimalCount 2, currency off), proving document persistence works. `mad layout emit` output contains zero `numericFormat` or `decimalCount` entries; applying the emitted layout drops the formatting and renders `25.0000` (`out/ui-before.json-report.json` vs `out/ui-after.json-report.json`, `native/docs/ui_edited.mad`, Stage 3E.3A evidence `REPORT.md` §6). The same persisted format is visible in the iOS Format tab after Mac save.
- **Impact:** Layout interchange round trips are lossy for presentation; a CLI/automation or cross-app layout workflow silently removes user formatting, while native document save preserves it.
- **Next decision / missing proof:** Owner approves the shared versioned presentation descriptor in `DESIGN-008` #5; implement emit/apply round-trip, unknown-version refusal and fixtures with formatting. Related: `BUG-051`, `DESIGN-008`.
- **Now:** Fixed on the PR head: `mad layout emit` writes model version 2 with optional per-element `numericFormat` objects; `layout check`/`apply` accept versions 1 and 2, set explicit objects, reset on explicit null, preserve existing formats for omitted fields on legacy version-1 payloads, and reject incompatible versions, members or values with `E_LAYOUT` before writing outputs or touching input/sentinel files. Serve exposes `set-element-numeric-format` and layout-model `numericFormat`; WPF displays the stored setting read-only, preserves it across unrelated edits and restores it on delete-undo through the capability-gated setter; shared element copies carry `numericFormat` and new elements record a portable locale identifier. Formatted output changes while values, sorting, group membership and raw CSV/typed results remain unchanged; field inheritance and Interpret As remain separate design work.
- **Test:** `CLI/Tests/run-data-integrity-3e3b-tests.py`; `Windows/App/Mad.Designer.Windows.Tests/LayoutModelTests.cs`, `ExactEngineTests.cs`, `ElementDefinitionIntegrityTests.cs`; `CLI/Tests/run-element-integrity-tests.py`; `MAD/MADTests/MADDocumentTests.m` exact currency formatting.
- **Commit:** `a48d1da2eb461690ffcb5625fc2295b23a8a9776` (serve/WPF capability and preservation) and `77d4e4cd8df4662d4f4ac2f0ba04794bf3c8c285` (CLI layout interchange and regression suite).

## Mac (AppKit application)

### BUG-023 — Mac group-band aggregates used one-based group scope and failed to render
- **Component:** macOS Designer aggregate scope / MAD report renderer / CLI serve authoring / UIKit group display
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `06eb8469b929d6a0fe0a58344f0754cd4688af5d, 276aacf4b5e885cc6ad98f88bab3a3df8961cd10`).
- **Where:** `Mac/Source/MADMacDesignerViewController.m` (`+aggregateScopeTagForGroupLevel:groupCount:`, `+aggregateGroupLevel:forScopeTag:groupCount:`, `-rebuildQueryFieldAndScopePopups`, `-syncInspectorFromSelection`, `-aggregateScopeChanged:`, `-addAggregateWithFunction:queryField:inSection:atPoint:`), `MAD/Source/rptq/RptqDocumentElementAggregate+Extras.{h,m}` (`+displayGroupNumberForStoredLevel:`), `CLI/Source/MADCLIServe.m` (`MADCLIServeAddElement` aggregate branch), and `MADDesigner/Source/MTGroupByViewController.m`, `MADDesigner/Source/MTDocumentObjectNewAggregateViewController.m`, `MADDesigner/Source/MADDesignerElementPickerViewController.m`.
- **Reproducer:** In a fresh standard report on `Samples/Reports/chinook.sqlite3`, add `Invoice`, group by `Invoice.BillingCountry`, insert an Aggregate into the Group Footer (default SUM, scope Group #1), then refresh. UX.1 saw “Could not render the report.” with “The aggregate's group number is not present in the report.” because the Mac popup stored one-based tag 1 and insertion stored `groupNumber = 1`, while the renderer consumes zero-based group levels (`0 <= groupNumber < groupLevelKeys.count`). Moving the aggregate to Report Footer / Entire Report rendered 4 pages and 64 rows with `$942.32`.
- **Evidence:** Mac popup tags now reserve 0 for Entire Report and -1 for Each Page, with one-based group tags (`level + 1`) converted through the centralized class methods in both directions; inspector load maps stored level to `Group #n`. Aggregate insertion derives the owning group level from the selected band's `inGroup` position in the sorted groups (including inner footers in reverse band order) and rejects an unresolved band with an actionable sheet instead of assuming the first group. Duplicate/undo/redo and save/reopen preserve the stored zero-based level; unresolved stored levels show `Unavailable group level (%d)` with explanatory tooltip and are refused on scope change/renderer rather than silently remapped. `CLI/Source/MADCLIServe.m` resolves the owning band group before creating an aggregate and returns a usage error for an unresolved group band instead of falling back to level 0. UIKit displays one-based group numbers via the shared display helper while storing the original level. Invoice WHERE Total > 10 grouped by BillingCountry rendered 64 detail rows and all 24 country subtotals matching 94,232 exact cents independently computed with read-only SQLite; a nested ledger fixture with unequal inner/outer sums, repeated child names across parents and a page break verified actual rendered PDF currency subtotals and unchanged detail cardinality. Tests: `MADSmokeGroupAggregateSuite` (conversion round-trip/negative, inspector/save/reopen/duplicate/undo-redo, unresolved rejection, 24-country exact-cent subtotals, nested inner/outer sums across a page break) and full `./Mac/build.sh --smoke-test`.
- **Impact:** Default group totals — the main grouped detail-and-total task — failed to render with an internal diagnostic, forcing users to move totals to Entire Report and lose per-group totals.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`. Existing valid zero-based documents are unchanged; no bulk renumbering of stored values was performed.
- **Now:** Centralized one-based/zero-based conversion at the Mac/inspector/CLI/UIKit boundaries; band-owned default group; unresolved levels refused with diagnostics; verified on the Invoice and nested-ledger fixtures.
- **Test:** `MADSmokeGroupAggregateSuite`; `CLI/Tests/run-grouped-rendering-tests.sh` (89/0 with the rebuilt candidate `mad`); `CLI/Tests/run-element-integrity-tests.py` (65 passed including unresolved group-band refusal with unchanged document state; correction `36c1fbcc3e96e841db07d332de2faa6893eb2faf`); full macOS smoke suite.
- **Commit:** `06eb8469b929d6a0fe0a58344f0754cd4688af5d`

### BUG-025 — Automatic saving/AppKit safe-save adopted an intermediate temporary URL as document identity
- **Component:** macOS document lifecycle (`NSDocument` safe-save, automatic saving, recovery handoff)
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `b7138133fcfa4065767b9e030eed387e44cfd602`).
- **Where:** `Mac/Source/MADMacDocument.m` (`-writeToURL:ofType:forSaveOperation:originalContentsURL:error:`, `-saveToURL:ofType:forSaveOperation:completionHandler:`, `-reconcileSuccessfulSaveToURL:operation:writtenDigest:preservesReviewedResult:`, `-updateWindowRepresentations`), and `Mac/Source/MADMacWindowController.m` (credential-sheet suppression).
- **Reproducer:** With **File ▸ Save Named Documents Automatically** enabled (default is OFF), UX.1 refreshed a composition, entered connection credentials, and the 5-second autosave triggered `saveDocument:`; AppKit safe-save passed an intermediate URL (for example `/var/folders/.../TemporaryItems/NSIRD_.../items.mad`, with `originalContentsURL` equal to the final document URL) into `writeToURL:...`. The old code adopted the passed URL as the headless document/cache/recovery/recent URL, producing a false "file doesn't exist" alert and clearing the rendered Viewer result. A controlled recording document in the smoke suite proved the same safe-save URL ordering; the preference default remains OFF.
- **Evidence:** Save now separates byte writing from identity commit: it captures the final destination, operation, revision and digest before writing; AppKit safe-save writes bytes only to the intermediate URL; after successful completion the final URL is reconciled once. Same-path save preserves a valid durable reviewed result, updating the receipt definition digest under the cache lock only when definition revision/parameters were unchanged; Save As rebinds and clears the reviewed result; Save a Copy leaves active identity alone. Recent-file recording and recovery-session handoff happen only after success and use the final URL; cancelled or failed saves preserve original bytes, active identity, dirty edits, result and recovery; post-write replacement failure is kept distinct from write failure. External changes are refused against the final destination digest. An edit arriving during a write remains dirty and schedules another checkpoint/save, and autosave is skipped while a save/refresh is in flight or closing, suppressed during credential sheets and paused on failure. Window subtitles also preserve the recovery-error/recovered-working-copy state and Standard/Composition Report type instead of clearing them after save or mutation. Save As and untitled saves are refused while a refresh is in flight (the write path also refuses before writing), and a same-path restamp is skipped when a reopened composed document has no loaded node results so node generations cannot be dropped from the receipt.
- **Impact:** Optional automatic saving could rewrite identity/cache/recent with a transient path, silently lose the preview result, and make multi-source refresh fail with a misleading missing-file alert.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`. The default-OFF preference and pause/resume policy are unchanged.
- **Now:** Deferred identity reconciliation, temporary session-only cache, result/receipt preservation rules, safe autosave coordination and credential-sheet suppression implemented and verified.
- **Test:** `MADSmokeSaveIdentitySuite` (safe-save intermediate URL proof, same-path preservation, Unicode Save As/rebind/original/recovery, Save a Copy, post-write failure, external change, autosave with edit during write, suppression, Save As panel sheet/cancel, untitled close/quit save panel delegate and save-during-refresh refusal); correction pass adds overlapping-save, refresh-during-save, autosave/credential suppression, save-during-refresh and Save As isolation coverage in `MADSmokeCorrectionSuite` (`dc54110f0609cf00875f74f62751d924b3dbb7ed`); full macOS smoke suite.
- **Commit:** `b7138133fcfa4065767b9e030eed387e44cfd602`

### BUG-026 — Export after a failed refresh of a reopened cached result re-ran refresh instead of exporting the displayed result
- **Component:** macOS Viewer export gating / `MADMacDocument` reviewed result validation
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `b0390267be2a90c4277e889940f07e2b266758a6, b7138133fcfa4065767b9e030eed387e44cfd602`).
- **Where:** `Mac/Source/MADMacViewerViewController.m` (`-exportReportAction:`, `-exportReadinessErrorWithResult:`, `-presentExportRefusalWithError:`, `-presentExportPanel`, `-finishReviewedExportForDocument:...`), and `Mac/Source/MADMacDocument.m` (`-isResultCurrentForQuery:error:`, `-isReviewedResult:currentForQuery:error:`, `-verifyGenerationForResult:query:error:`, refresh paths, `-reconcileSuccessfulSaveToURL:...`).
- **Reproducer:** Refresh `UX1 Analyst Report.mad` (4 pages, 64 rows), close and reopen it (cached status shows the refresh time while `doc.refreshed` is NO), temporarily hide `chinook.sqlite3`, and press Refresh: the previous 4 pages remain with “Showing previous result — refresh failed · Refreshed …”. Dismissing Cancel and clicking **Export…** or pressing ⌘E re-ran Refresh and showed the missing-file alert instead of a save panel. The app also had no verification gate preventing a dirty/unsaved or changed-parameter working result from being exported or relabeled as the saved definition.
- **Evidence:** Export now never refreshes, acquires credentials or substitutes results; it captures the reviewed document/query/result/paper before presenting the panel and revalidates before committing output. Reviewed snapshots distinguish durable receipt-backed generations (including offline reopen) from session-only working results in a private temporary cache; a dirty/untitled/recovered definition never writes a publication receipt claiming the old disk definition. Verification checks the refresh snapshot, query change revision, effective parameter snapshot, on-disk definition digest (durable only), result presence, and per-query generation map; durable generation verification reads the receipt under the publication lock and pins/verifies the generation (with a retained-generation file check when another publisher replaced the receipt, without importing CLI publication results). Clean same-path save may restamp the receipt only for the exact reviewed definition after checking AppKit ownership, the manifest generation, and the previous definition digest (so another publisher's receipt is never overwritten); changed query/layout/paper definitions, Save As, stale parameters, missing generations and receiptless legacy publications are refused with actionable errors and destinations preserved. Selection-time structural provisioning for a source updates a current reviewed revision without masking user layout/paper edits. Reopened parameterized documents can re-verify when runtime `parameterValues` are restored; adopted refreshed documents verify publication markers and set the external-change digest before first save; Export/Print readiness performs deep result verification, and zero-page failure/verification states no longer show the successful zero-row message. Export and Print are disabled during refresh and Export is disabled when no result exists; Print also refuses without an implicit refresh when no rendered pages or layout are available; failure retains a verified prior result and its refresh time for offline export; no result shows explicit Refresh guidance instead of an implicit refresh.
- **Impact:** A customer could not export the verified previous result offline after a source failure following reopen, and Export silently changed semantics to Refresh; stale working results could be misidentified.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`.
- **Now:** Reviewed-result snapshot, generation verification, session-only refresh for unsaved work, explicit refusal/empty-state guidance and no implicit refresh on Export implemented.
- **Test:** `MADSmokeReviewedResultUX2Suite`, existing `MADSmokeReviewedExportIdentitySuite` and `MADSmokeViewerStatusSuite`; full macOS smoke suite. Evidence includes offline reopen CSV/PDF export with the source absent, destination-sentinel preservation on refusal, layout/paper stale invalidation and same-path restamp refusal (smoke `layout-stale`). Correction pass adds parameterized offline reopen/re-verification and reopened-composition save/export coverage in `MADSmokeCorrectionSuite` (`dc54110f0609cf00875f74f62751d924b3dbb7ed`).
- **Commit:** `b0390267be2a90c4277e889940f07e2b266758a6`

### BUG-027 — Designer inspector clipped the Y and height geometry fields
- **Component:** macOS Designer inspector position/size/box-model layout
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `276aacf4b5e885cc6ad98f88bab3a3df8961cd10`).
- **Where:** `Mac/Source/MADMacDesignerViewController.m` (`-populateRightInspector:` geometry/padding/margin cards, `-makeNumericInputFieldWithAction:`), `MADDesigner/Resources/Localizable.xcstrings`.
- **Reproducer:** UX.1 selected an element in the Designer at the default window width and saw only X/W: the Y and H fields occupied roughly 2 pt at the right edge (`Y` field `[1850,875 2x24]`, `H` field `[1850,903 2x24]` in a 1240-pt window), making vertical position and height impossible to type or verify without resizing. UX.2A live AX inspection at the minimum 960-pt window width also found the margin field in the old Pad/Margin row collapsed to 2 pt.
- **Evidence:** The geometry card now uses two equal-pair rows, `X:/Y:` and `W:/H:`, with short localized labels, accessible labels/tooltips, a 32-pt minimum field width and the stack pinned to its superview; numeric fields set `translatesAutoresizingMaskIntoConstraints = NO`. The padding/margin row now uses equal `Pad:/Margin:` pairs with localized labels and accessibility/tooltips (new keys translated in de/es/ja/pt-BR/zh-Hans); the border grid remains. Actual-app narrow-window testing verified X/Y/W/H and padding/margin editing and keyboard access; `MADSmokeViewerUXSuite` checks geometry, padding and margin fields at 260-pt and 220-pt inspector widths, editing persistence and undo. A screenshot of the narrow inspector is retained in the private evidence.
- **Impact:** Users could not inspect or edit vertical position or height in the inspector, forcing imprecise canvas dragging or window resizing; the adjacent margin field had the same collapse.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`.
- **Now:** Equal-pair geometry and box-model layout with accessible localized fields; verified at default/minimum sizes.
- **Test:** `MADSmokeViewerUXSuite` inspector checks; full macOS smoke suite; live AX and keyboard edit/undo check in the candidate app.
- **Commit:** `276aacf4b5e885cc6ad98f88bab3a3df8961cd10`

### BUG-034 — Save As menu action failed when the app forced local save panels
- **Component:** macOS document saving / save panel dispatch
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `b7138133fcfa4065767b9e030eed387e44cfd602`).
- **Where:** `Mac/Source/MADMacDocumentController.m` (`+initialize`/`-init` registering `NSUseRemoteSavePanel = NO`), `Mac/Source/MADMacDocument.m` (`-saveDocument:`, `-saveDocumentAs:`, `-presentSavePanelForOperation:`).
- **Reproducer:** On macOS 26.7.4, select **File ▸ Save As…** or press ⇧⌘S on an open `.mad` document. The menu item is enabled and target dispatch resolves to `MADMacDocument`; AppKit calls `-[NSDocument saveDocumentAs:]` and `-[NSDocument runModalSavePanelForSaveOperation:delegate:didSaveSelector:contextInfo:]`, but the action raises `NSInvalidArgumentException: -[NSLocalSavePanel _prepareForReuse]: unrecognized selector sent to instance` inside `-[NSDocument(NSDocumentSaving) _preparedSavePanelForOperation:]` and returns without showing a panel (captured with lldb breakpoints; same on baseline and pre-fix candidate). The app registers `NSUseRemoteSavePanel = NO` so its Open panel exposes the custom bottom-left **New Document** button through private local-panel methods; `NSLocalSavePanel` does not implement the reuse selector that AppKit's default document save-panel path calls.
- **Evidence/Now:** `MADMacDocument` now presents its own `NSSavePanel` directly for Save As and for untitled Save (`fileURL == nil`), and overrides `saveDocumentWithDelegate:didSaveSelector:contextInfo:` so the close/quit save prompt for untitled or recovered-untitled documents uses the same direct panel and invokes the caller's `document:didSave:contextInfo:` callback; it uses allowed `.mad` content types, current directory/name, and routes an accepted URL through `saveToURL:ofType:forSaveOperation:completionHandler:` with `NSSaveAsOperation`/`NSSaveOperation`. Cancellation is inert; errors are presented; the Open panel's New Document configuration is preserved. Live app checks: Save As opens as a sheet, Cancel leaves bytes/identity unchanged, saving to a Unicode directory and filename writes the new file while preserving the original bytes, and the window title/subtitle update correctly. A smoke regression asserts the Save As action presents an attached save sheet and cancelling leaves identity, bytes and subtitle intact. `-updateWindowRepresentations` now restores the Standard/Composition Report subtype instead of clearing it after save or recovery updates. Review correction `30e12311979b50dd510981be14b39c5f84ca2af5`: NSDocument marks the saved file's extension hidden and presents `displayName` with or without `.mad` according to the user's Finder show-all-filenames preference; the Save As smoke assertion accepts either canonical form, requires the window title to equal the document's display name, and reports both on failure (CI run 50389577312 failed here with hidden extensions).
- **Impact:** Save As appeared enabled but did nothing on macOS 26, blocking Save As to a new name/location and similarly threatening untitled first saves; no destination or dirty state was damaged.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`. Main menu Open panel behavior remains intentionally local for the New Document button; no global AppKit default was changed.
- **Test:** `MADSmokeSaveIdentitySuite` Save As sheet/cancel check, full macOS smoke suite; live native-app Save As/Unicode/cancel/external-change checks recorded in private evidence.
- **Commit:** `b7138133fcfa4065767b9e030eed387e44cfd602`, `30e12311979b50dd510981be14b39c5f84ca2af5`

### BUG-035 — AppKit could claim a foreign CLI generation as its own and raced CLI publication commit
- **Component:** macOS AppKit cache ownership / MAD publication commit transaction
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `34cf81f0b2778c1063d043f87d2bda8982ebedd1, 6791735a1abfc8c60c4abbd0e2188f5cb00c1da2, 71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`).
- **Where:** `Mac/Source/MADMacDocument.m` (`-attachPublicationHooksForDocument:`, `-installPublicationCommitValidatorForDocument:expectation:`, `MADMacValidatePublicationCommit`, `-reconcileSuccessfulSaveToURL:...`), `MAD/Source/MADPublicationReceipt.{h,m}` (`MADPublicationCommitPendingResultWithHooks`), `MAD/Source/MADHeadlessDocument.{h,m}` (`publicationCommitValidator`, `publicationCommitObserver`).
- **Reproducer:** On `30ed6fdf2328febbe2439120ed2f68442679a76e`: (1) AppKit refreshes generation A in shared cache; CLI refreshes distinct data as generation B; an ordinary same-path AppKit save refuses restamping B but old `-recordAppKitOwnershipForDocument:` then read the current manifest B from disk and wrote `appkit-owner.json` with B; the next AppKit refresh treated B as its own instead of isolating. (2) The same claim happened when AppKit had no reviewed snapshot before the CLI publication and then saved. (3) A deterministic pause immediately before the publication lock (test headless override in `writePublishedColumnMapData:toURL:error:`) let CLI B commit first; AppKit's old commit then overwrote B with A. Red logs: correction `red-correction-1.log`, `red-correction-2.log`, `red-correction-3.log`. Legacy shared-cache compatibility (no modern publication markers) remains intact.
- **Evidence/Now:** AppKit installs a commit validator and observer on its headless document. Under the shared publication lock the validator allows a shared-directory commit only when no modern manifest/marker exists or the existing manifest generation is the exact generation already recorded by AppKit; a `mac-designer` namespace or unpublished session cache is app-owned. After a successful commit the observer verifies the newly written manifest generation under the same lock and writes `appkit-owner.json` for that exact root generation. The blind manifest-reading ownership function was removed; restamp keeps its existing ownership/generation/digest checks. Hooks are short, hold no source query, and preserve CLI publication files and legacy layouts. Review correction `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`: the validator checks the document source path against the expectation and reuses the engine's in-lock fingerprint instead of hashing the archive again; receipt validation reuses the same in-lock fingerprint for the commit path so a refresh holds the lock across one SHA-256 pass rather than three.
- **Impact:** AppKit could mark a CLI/serve result as AppKit-owned, then overwrite or prune the CLI's current generation on the next refresh, or concurrently overwrite a CLI publication committed between AppKit's pre-query check and its commit.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`.
- **Test:** `MADSmokeCorrectionSuite` ownership-save, ownership-no-snapshot and deterministic ownership-race cases; existing Reviewed export identity isolation checks; full macOS smoke; Linux, iOS and Windows framework gates.
- **Commit:** `34cf81f0b2778c1063d043f87d2bda8982ebedd1`, `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`

### BUG-036 — Overlapping AppKit saves shared pending-save state and could lose an edit made during a write
- **Component:** macOS AppKit save operation coordination
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2, 71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`).
- **Where:** `Mac/Source/MADMacDocument.m` (`-saveToURL:ofType:forSaveOperation:completionHandler:`, `-writeToURL:ofType:forSaveOperation:originalContentsURL:error:`, `-currentSaveContext`, `-saveInProgress`, `MADMacSaveContext`).
- **Reproducer:** A smoke subclass starts a nested save after the outer save's bytes are written and edits the report definition in between. On `30ed6fdf2` both saves wrote distinct files, but the nested save overwrote the single `pendingSave*` fields; the outer completion compared the context revision with the nested write's revision, marked the document clean, and reopened the original path showing only the outer archive (`PROBE save-overlap ... edited=0 diskName=Outer Save`; red probe log `probe-save-overlap-edit.log`). A nested save during an outer save also looked up the outer destination for writing-source checks, allowing pending destination state to be shared across operations.
- **Evidence/Now:** Every `saveToURL:` invocation now has its own `MADMacSaveContext` held in a per-document stack; `writeToURL:` records written digest, revision, preservation decision and destination on the active context. Review correction `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`: every successfully completed save context reconciles the identity, recovery session and snapshot of the destination that actually committed (not only the first context), while automatic-save request completion remains owned by the first context. A nested save that succeeds to a different destination therefore keeps that destination when the outer save fails instead of leaving the document bound to the outer path. The edit-during-write check compares against each context's revision, so a newer edit stays dirty and recovery/save preserve it. Save a Copy and direct `writeToURL:` behavior are unchanged. Assessment of the removed source path in the artificial overlap case: the case passed a different destination URL with `NSSaveOperation`, which AppKit treats as moving the document and removes the source; the app's ordinary Save/Save As/Save a Copy paths use the same path or `NSSaveAsOperation`, preserve the original, and the regression now uses supported `NSSaveAsOperation` and asserts both the original source bytes and the committed inner destination survive (`30e12311979b50dd510981be14b39c5f84ca2af5`).
- **Impact:** A closely sequenced or overlapping save could falsely clear the dirty state while the disk file lacked the edit, and could bind destination and result checks to another in-flight operation.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`.
- **Test:** `MADSmokeCorrectionSuite` save-overlap, overlap-save-destination, save-as-isolation, save-during-refresh, save-refresh-race, autosave-during-refresh and credential-suppression cases; existing save identity suite; full macOS smoke; Linux, iOS and Windows framework gates.
- **Commit:** `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`, `30e12311979b50dd510981be14b39c5f84ca2af5`

### BUG-037 — Refreshing after external definition replacement could publish A's rows under B's receipt
- **Component:** macOS AppKit refresh identity / publication definition fingerprint
- **Status:** Fixed 2026-12-20; merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc` (fix commit(s) `34cf81f0b2778c1063d043f87d2bda8982ebedd1, 6791735a1abfc8c60c4abbd0e2188f5cb00c1da2, 71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`).
- **Where:** `Mac/Source/MADMacDocument.m` (`-refreshDataWithPassword:completion:`, `MADMacPublicationCommitExpectation`, `MADMacValidatePublicationCommit`, refresh branch completion digests), `MAD/Source/MADPublicationReceipt.m` (`MADPublicationCommitPendingResultWithHooks` fingerprint computed under the lock).
- **Reproducer:** Open a clean saved items report A (definition pointing at A's source, 2 rows), replace the on-disk `.mad` with distinct definition B built elsewhere (3 rows), then refresh the still-open in-memory document. On `30ed6fdf2` the ordinary, composed and MADQL paths computed the refresh digest from the replaced file B and the engine wrote a receipt whose `definitionSha256` matched B while materializing A's rows; AppKit could then verify/export that result as B. A dirty working copy remains session-only by design and does not publish a durable receipt.
- **Evidence/Now:** `refreshDataWithPassword:` validates the saved source digest against `sourceDigestAtOpen` before querying and refuses replaced/removed definitions with an actionable error. A per-refresh expectation is installed on the headless document; the publication commit validator under the shared lock requires the tested in-lock definition fingerprint to equal the expected digest for the expected source path (allowing only this app's own same-path save during the same refresh to update the expectation when the definition revision is unchanged), while the engine computes the receipt fingerprint inside the same lock. Review correction `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`: refresh completion verifies the published generation against the manifest on disk and records the committed receipt digest rather than a mutable expectation; a same-path save that lands after the background publication commit but before main-thread completion now leaves the result stale (no snapshot, refusal to export) instead of reporting current while verification fails. Ordinary, composed and MADQL replacement tests verify refusal, unchanged external bytes, unchanged prior publication and non-current result; `refresh-commit-before-save` deterministically pauses after commit and proves the stale outcome.
- **Impact:** Rows of definition A could be published, retained or verified under definition B's identity, silently mislabeling report results after an external file replacement.
- **Next decision / missing proof:** Fixed in merged PR #125 at master `5526272e2e86ba2f3290a6d3d8c6d80e41a1ddfc`. Long-lived non-AppKit headless clients that want the same protection can install `publicationCommitValidator` with their expected digest; CLI opens documents per operation.
- **Test:** `MADSmokeCorrectionSuite` external-ordinary, external-composed, external-madql, save-during-refresh and refresh-commit-before-save cases; full macOS smoke; Linux, iOS and Windows framework gates.
- **Commit:** `34cf81f0b2778c1063d043f87d2bda8982ebedd1`, `6791735a1abfc8c60c4abbd0e2188f5cb00c1da2`, `71ae781ffc0daa712b9b1d4d7bcd001887c1aba1`

*Archived (fixed; full text, test and any commit hash in [`BUGS_FIXED.md`](BUGS_FIXED.md)):*

- The macOS smoke suite can overlap a composed refresh with the next one

### The macOS smoke suite can overlap a composed refresh with the next one
- **Status:** Fixed (2026-11-28, commit `21909f839`)
- **Where:** `Mac/Tests/MADMacSmokeTest.m:77` (`MADSmokeRefreshComposed`); the
  source- and root-filtered checks are `:3038` and `:3053`. The unguarded action is
  `Mac/Source/MADMacViewerViewController.m:778` (`-refreshReportAction:`) through
  `:749` (`-performRefreshWithSuccessHandler:`).
- **Behavior:** the helper returns when the result table reaches the expected row count,
  not when the asynchronous refresh finishes. The next mutation and refresh can then run
  while the previous source connection is still closing, and the second refresh fails with
  the generic "Could not refresh report data" error after the SQLite busy timeout. Seen in
  roughly one in four macOS smoke runs, locally and on CI, at the source-filtered (exit
  212) or root-filtered (exit 213) step; a rerun passes. The Viewer's Refresh button is not
  disabled while a refresh is in flight, so a rapid double-refresh can reach the same path.
- **Why it matters:** a flaky release gate, and a transient refresh error for a user who
  presses Refresh again too quickly. It does not corrupt the document.
- **Fix (2026-11-28):** `MADMacSmokeTest.m` declares the document's private
  `refreshQueue` and drains it after the visible row/error signal, in
  `MADSmokeRefreshComposed` and in the failed and empty-payments steps. The
  observed failure on PR #59 was the empty-payments step (exit 107,
  `payments.sqlite` reported missing while the prior failed refresh was still
  tearing down), not only the source/root-filtered steps. Three consecutive
  `./Mac/build.sh --smoke-test` runs pass. The Viewer's in-flight button state
  remains a separate product change.
- **Test:** `./Mac/build.sh --smoke-test`, the authored-composition block and
  the empty-payments step.

### `MADDocumentTests` can time out opening a document on the macOS runner
- **Status:** Fixed (2026-11-28, commit `21909f839`)
- **Where:** `MAD/MADTests/MADDocumentTests.m:545`
  (`-testOpenAndCloseMoveThroughTheUIDocumentStateMachine`).
- **Behavior:** the 20-second asynchronous wait for the "open" expectation expires on the
  hosted macOS runner (observed on 2026-11-28, with the test reporting after 114 s), failing
  the MAD suite with exit 65. The same test passes on the release commit and on reruns; the
  failure is in UIDocument/file-coordination timing, not in the document code path the test
  exercises.
- **Why it matters:** it is an advisory macOS gate only (the required checks are Linux and
  DCO), but it makes a green master look red.
- **Fix (2026-11-28):** the fixture's `writer` and its `RptqStoreContext` are closed
  and released before the reader opens the same URL, so the reader no longer opens
  a second store context over the file while the writer's is live. Twenty
  consecutive runs of the test pass, and the full `MAD` suite is 787/787.
- **Test:** the `MAD` scheme's `MADDocumentTests`; the macOS verification workflow's
  "Run the MAD suite" step.

## Linux build

### `mad refresh` over MySQL aborted: a category is not a symbol, so the linker dropped it
- **Status:** Fixed
- **Where:** the arrangement in `Linux/CMakeLists.txt:138,381-384` and
  `Linux/cmake/MADLinuxFramework.cmake`; the failure showed in
  `CLI/Source/MADCLIDocument.m`'s refresh chain
- **Behavior:** The first `mad refresh` against live MySQL from inside the Linux image
  died with SIGABRT and no diagnostic, after `executeSQL:` had been entered and before
  the fetch. `MADMySQLFetch (DataTable)` -- `-fetchWithCommand:dataTable:onConnection:
  extendedNames:error:`, the only path that runs a prepared statement -- is a
  *category*, and a category is reached by message send, which leaves no symbol for
  the linker to resolve; libmadmysql.a was linked normally, so its member was never
  pulled in. `nm` showed `.objc_category_MADMySQLFetchDataTable` present in the MySQL
  test binary and absent from the CLI's; `instancesRespondToSelector:` was false at
  runtime, and the unrecognized selector ended in `abort()`.
- **Why it matters:** The same failure waits for every category in any framework
  archive that is not whole-archived. The build had known about the shape (one file,
  `MADQuery+Sqlite3.m`, was compiled into `libmad.a` by hand for exactly this reason)
  but the reason -- a category is invisible to the linker -- was not written down, so
  each new category was a new landmine.
- **Now:** `Linux/Compat/*` is its own static library, `madcompat`
  (`Linux/CMakeLists.txt:138`), whole-archived by every executable, so framework
  archives are pure and can themselves be whole-archived: the `mad` target
  whole-archives `madsqlite3`, `madmysql` and `madtdsclient` (and MADTds is
  deliberately left out -- it has no categories and whole-archiving it collides with
  freetds' `err_handler`). The per-file `target_sources` hack is gone. `Linux/README.md`
  has the story; `Linux/AGENTS.md` states the rule.
- **Test:** `Linux/Tests/MADDatabaseDriverDispatchTests.m`
  (`testTheDriversCategoriesAreLinked`) asserts at runtime that `MADMySQLFetch` still
  answers its `DataTable` selector and that `MADQuery` still answers
  `-whereClauseWithRowIds:` / `-whereClauseWithParameters:` -- the two categories the
  data path needs. It fails the moment an archive stops being whole-archived.

### Three `Rptq…+extras.h` imports were spelled in the wrong case, which only a case-sensitive filesystem can see
- **Status:** Fixed
- **Where:** `MAD/Source/MADOperationRefreshInitialize.m:34-36` (fixed in `a17d802be`),
  `MAD/Source/MADOperationCreateDocumentFirstTimeSetup.m` (the same three, fixed
  preventively)
- **Behavior:** The imports read `<MAD/RptqDocument+extras.h>`,
  `<MAD/RptqDatabase+extras.h>` and `<MAD/RptqQuery+extras.h>`; the headers are
  `RptqDocument+Extras.h`, `RptqDatabase+Extras.h`, `RptqQuery+Extras.h`. The Mac's
  filesystem is case-insensitive, so the app target compiled them for years and the
  simulator CLI compiled them too. The Linux image copies the sources onto ext4 and
  *refuses* them: the image build failed with a fatal error on the moved file.
- **Why it matters:** It is a class of defect, not an instance: any import whose case
  disagrees with the file resolves here and nowhere else, and nothing on the Mac can
  see it. The audit that finds them all is written down in `Linux/AGENTS.md`
  (compare every `<Framework/Header>` import against the directory listing for exact
  case).
- **Now:** all three spell the headers the way they are spelled on disk. The first was
  found by the image build; the second file is not in the Linux build yet (it is one of
  the create-document operations) and was corrected because it would have failed the
  same way the day it joins.
- **Test:** the Linux image build (the fix's own regression test).

### BUG-008 — Linux CTest failure diagnostics lost the failing assertion behind interleaved output
- **Component:** Linux build / CI test failure diagnostics
- **Status:** Fixed 2026-12-17 (merged PR #117; merge commit `08a458210`, implementation `43f79bbaa` and option parsing `6b1267b6b`)
- **Where:** `Linux/build.sh` CTest failure path; `Linux/ctest-failure-report.sh`; `Linux/ctest-failure-report_test.sh`.
- **Evidence:** Historical master run `49985140969`, job `154075311507` attempt 1 failed CTest #102 `MADQLTests` in 4.16 s with 134/135 suites passing and exit 8; the old `Linux/build.sh` failure branch captured verbose parallel CTest output, matched broad patterns including every `MADTEST` line and suite names containing `Failed`, and kept `tail -40`. Interleaved output from unrelated suites filled the tail, so the `MADQLTests` assertion was absent from the published log (PR #117 "Linux failure visibility diagnostics"). This records only the diagnostic-visibility defect; the underlying intermittent failure remains separate and unresolved in `BUG-007`.
- **Impact:** Linux jobs could fail with no actionable failing assertion or element context, making diagnosis of intermittent failures impossible and obscuring whether a product defect or infrastructure timing caused the run.
- **Now:** On nonzero CTest exit `Linux/build.sh` pipes the verbose transcript and `Testing/Temporary` to `Linux/ctest-failure-report.sh`, preserving the original exit status and success output. The helper prefers CTest's per-test `LastTest.log` output blocks, retains suite IDs and assertion/exception/crash text or a bounded fallback tail, bounds failures/lines/line length with explicit omission markers, and excludes command/directory metadata. It does not assert or imply resolution of `BUG-007`.
- **Test:** `Linux/ctest-failure-report_test.sh` (76 checks: deterministic 135-suite interleaved fixture, assertion/exception/crash/missing-log cases, bounds and omission markers, base-ten option parsing, controlled `build.sh` success/failure paths preserving exit 8/3) and `Linux/build.sh` failure path.
- **Commit:** `08a458210bcc48377af8d8a161d698bfd1752681` (merge of PR #117; implementation `43f79bbaa4461ed7e229f2a3bafe63b54906e6cf`, option bounds `6b1267b6b8ac1c656d0c7f24172bbae2f0a6e881`).
- **Next decision / missing proof:** None for the reporting defect; the separate intermittent `MADQLTests` failure is tracked as open `BUG-007` and needs a recurrence with captured diagnostics or a reproducible cause before any fix is decided.

## Build wiring (Xcode references)

### Three library references named directories that were never created
- **Status:** Fixed
- **Where:** `MAD/MAD.xcodeproj/project.pbxproj` — `libct.a` and `libsybdb.a`, both
  at `../opt/lib/freetds/`; `Scrimpter/Scrimpter.xcodeproj/project.pbxproj` —
  `MADDataStructures.framework` at `../MADDataStructures/build/Debug-iphoneos/`
- **Behavior:** all three paths are relative to the project directory, so they named
  `MAD/../opt/lib/freetds/` and `Scrimpter/../MADDataStructures/build/…`. Neither
  directory has ever existed in this checkout.
- **Why it matters:** a dangling reference does not fail the build, so nothing surfaces
  it. `ld` is handed a file that is not there, then finds the library anyway through
  `LIBRARY_SEARCH_PATHS` — for MAD's two, the iOS slice in
  `Compressor/library/freetds/iOS/lib`. The reference is a lie that reads as a real
  dependency: it is what makes `MAD` look like it links freetds directly, when
  `MADTds` is the framework that does.
- **Now:** all three are gone — `PBXBuildFile`, `PBXFileReference`, Frameworks-phase
  entry and group child. MAD's two are safe to remove because `nm -u` on the built
  `MAD.framework/MAD` reports no `ct_`, `sybdb` or `tds` undefined symbols.
  Scrimpter's is removed from a project outside the workspace with no shared scheme,
  which could not already link: its `LIBRARY_SEARCH_PATHS` names a
  `DerivedData/Reports-dojbzwnmytpjqefezxjmhftrkacg` that does not exist, and nothing
  builds `MADDataStructures`. That Scrimpter's headers do
  `#import <MADDataStructures/MADDataStructures.h>` is recorded here so the dependency
  is not lost with the reference.
- **Evidence:** `MAD Designer` builds; `MAD` 176 tests, 0 failures.

### Five library search paths named directories that were never created
- **Status:** Fixed
- **Where:** `MADMySQL/MADMySQL.xcodeproj/project.pbxproj` (the unsuffixed
  `LIBRARY_SEARCH_PATHS`, Debug and Release) and the MAD Viewer target in
  `MADDesigner/MAD Designer.xcodeproj/project.pbxproj` (Debug and Release)
- **Behavior:** MADMySQL's base value was
  `$(SRCROOT)/../Compressor/library/openssl/lib/iOS`; the real layout is
  `openssl/iOS/lib`, which the `[sdk=…]` arms already name correctly. The MAD Viewer
  target listed five directories that do not exist — `library/libsybdb`,
  `../libMySqlClientObjectiveC/build/Release-iphoneos`, `libMysqlClient/MysqlClient`,
  `../CloudManager/build/Debug-iphoneos`, `../MAD/MAD/build/Debug-iphoneos` — and named
  `$(PROJECT_DIR)` twice.
- **Now:** the base is `""` in MADMySQL, matching the sibling frameworks; the viewer's
  dead entries and the duplicate are gone. The link line the viewer target produces
  now carries exactly the surviving entries: `Compressor/library`,
  `library/libmysqlclient`, `library/libpng`, `library/openssl`, `MADDesigner`.
- **Test:** `MADMySQL` 58 tests, 0 failures, and the app build links MADMySQL.

### The workspace pinned MADTds with an absolute path
- **Status:** Fixed
- **Where:** `Reports.xcworkspace/contents.xcworkspacedata:44`
- **Behavior:** the MADTds `FileRef` was
  `location = "group:/Users/michael/Desktop/Reports/MADTds/MADTds.xcodeproj"` — the
  only absolute path in the workspace; every other project uses the portable
  `group:<name>` form. Moving the tree leaves a stale reference and the workspace
  drops MADTds.
- **Why it matters:** it makes the workspace machine-specific, so it is the first
  failure in the "move the source tree" portability test the Compressor rework sets
  out to pass.
- **Now:** `location = "group:MADTds/MADTds.xcodeproj"`, matching every other entry.
- **Evidence:** `xcodebuild -list -workspace Reports.xcworkspace` lists all 18
  schemes from a relocated copy of the tree.

### CLI/build.sh named a machine-specific DerivedData directory
- **Status:** Fixed
- **Where:** `CLI/build.sh:22`
- **Behavior:** the DerivedData default was
  `${HOME}/Library/Developer/Xcode/DerivedData/Reports-cozeiyczmvgrbeapplwfuygymqci`,
  a per-machine hash Xcode generated once on this machine. On any other checkout the
  script builds the frameworks and then looks for the products in a directory that
  does not exist.
- **Why it matters:** a fresh-clone `CLI/build.sh` could not find the frameworks it
  just built — the same portability failure the workspace fix above addresses, in the
  other build entry point.
- **Now:** the default is a project-local `${REPO_ROOT}/.cli-deriveddata`, passed to
  `xcodebuild -derivedDataPath`, and `.gitignore` carries it. `MAD_DERIVED_DATA`
  still overrides, as before.
- **Evidence:** `CLI/build.sh` builds from a clean tree and `CLI/build.sh --run
  inspect` runs.

### MADMySQL linked every build with a stray `-v`
- **Status:** Fixed
- **Where:** `MADMySQL/MADMySQL.xcodeproj/project.pbxproj` — the project-level Debug
  and Release `OTHER_LDFLAGS`
- **Behavior:** `OTHER_LDFLAGS = ("-lc++", "-v")` — every link of the framework and
  its tests ran the linker in verbose mode, burying the real link output.
- **Now:** `"-lc++"` alone.
- **Evidence:** `MADMySQL` 58 tests, 0 failures, with a quiet link line.

### The app target defined SQLITE_ENABLE_COLUMN_METADATA for nothing
- **Status:** Fixed
- **Where:** `MADDesigner/MAD Designer.xcodeproj/project.pbxproj` — the `MAD Designer`
  target's `GCC_PREPROCESSOR_DEFINITIONS_NOT_USED_IN_PRECOMPS`, Debug and Release
- **Behavior:** `SQLITE_ENABLE_COLUMN_METADATA=1` sat in the app's defines, where it
  is inert: the app compiles no `sqlite3.c` — the amalgamation is compiled by the
  `MADSqlite3` target, whose options come from `Compressor/sqlite3.xcconfig`. It read
  like a second home for SQLite flags, which is exactly the two-consumers mistake the
  H7 fix removed.
- **Now:** gone. The app's SQLite behavior is whatever `MADSqlite3` was built with,
  as it should be.
- **Evidence:** `MAD Designer` builds; `MADSqlite3` 72 tests pass, 5 skipped, 0
  failures.

### A macOS build cannot be wired from search paths alone
- **Status:** Fixed — by the Compressor rework's XCFramework rewiring
- **Where:** every vendored `.a` reference, e.g. `MAD/MAD.xcodeproj`'s `libarchive.a`
  at `../Compressor/library/libarchive/iOS/lib/libarchive.a`,
  `MADTds/MADTds.xcodeproj`'s `libct.a` at `freetds/iOS-arm64/lib/`, and
  `MADBarcodes/MADBarcodes.xcodeproj`'s `libpng.a` at `libpng/libpng.a`
- **Behavior:** `LIBRARY_SEARCH_PATHS` is the only one of the two that can be made
  SDK-conditional (the `[sdk=…]` arms). `PBXFileReference.path` cannot. A
  `[sdk=macosx*]` search path would therefore still link the iOS slice the file
  reference names, and `lipo -info` reports none of them as macOS:
  `libarchive/iOS/lib/libarchive.a` is `arm64 arm64e`, `freetds/iOS-arm64/lib/libct.a`
  is `arm64`, `openssl/iOS/lib/libssl.a` is `arm64 arm64e`. The linker refuses a file
  built for another platform.
- **Now:** every consumer target links an XCFramework, not a `.a` path, so the
  toolchain picks the slice for the platform being built and there is nothing to make
  SDK-conditional. The SDK-conditional search-path arms are deleted everywhere
  (the MAD Viewer target's legacy list and Scrimpter — outside the workspace — are
  the only survivors, unchanged). The matrix also builds macOS slices for every
  library, so `zlib/macOS` and `mysqlclient/macOS` now exist (Track 2.2's two
  missing rows).
- **Still blocked, and it stays so:** `SUPPORTED_PLATFORMS` cannot be extended with
  `macosx` yet, because every framework sits on `MADFoundation` and
  `MADFoundation/Source/MADApplication.h:13` imports `UIKit/UIApplication.h`. A probe
  (`xcodebuild build … -destination 'platform=macOS' SUPPORTED_PLATFORMS=macosx`) fails
  with `'UIKit/UIApplication.h' file not found`. Flipping the setting today would
  advertise a platform no target can compile for. The XCFrameworks are ready for the
  day that decoupling lands; nothing here unblocks the app-side macOS work.

### The MAD Viewer target has not linked since `09e0e7b8d`
- **Status:** Fixed
- **Where:** the MAD Viewer target in
  `MADDesigner/MAD Designer.xcodeproj/project.pbxproj`,
  `MADDesigner/Source/MADNavigationController.m`,
  `MADDesigner/Targets/MADViewer/MADViewerAppDelegate.m`
- **Behavior:** its build settings were left pointing into `MADStack/`, the directory
  `09e0e7b8d` ("Project cleanup and reorganization") deleted —
  `CODE_SIGN_ENTITLEMENTS` and `GCC_PREFIX_HEADER` at the Designer's old paths, and
  `INFOPLIST_FILE = MADStack/MADViewer/info.plist`. The build stopped at
  `ProcessProductPackaging` with *"Build input file cannot be found"*. Those six
  settings were pointed at `Targets/MADViewer/`, reaching the link step, which then
  failed on undefined classes (`MADApplication`, `MADDesignerNavigationBar`,
  `MADNavigationControllerDesigner`, `MADNavigationControllerViewer`,
  `MADSalesReceipt`, `MADThemeManager`, `MADViewerNavigationBar`) and missing
  framework links.
- **Now:** the `MAD Viewer` target compiles `MADStoreConverter.m`,
  `MADStoreLegacyConverter.m`, `MADThemeManager.m`, `MADSalesReceipt.m`,
  `NSData+Base64.m`, and `MADViewerNavigationBar.m`, links and embeds the workspace
  frameworks plus `openssl.xcframework`, scopes the Designer-tab
  `+documentNavigationControllerWithType:document:` factory in
  `MADNavigationController.m` under `#if MAD_DESIGNER`, and implements the missing
  `MADApplicationProtocol` methods on `MADViewerAppDelegate`.
- **Verification:** `xcodebuild build -workspace Reports.xcworkspace -scheme "MAD Viewer"`
  builds and links cleanly.

## Already fixed (for reference)

### MADFoundation batch: ten defects, each caller-audited first
- **Status:** Fixed
- **Commit:** `39ffa249c` (also corrects two BUGS.md impact notes that were wrong)
- **Where:** `MADFoundation/Source/MADDataColumn.{h,m}`, `MADGroupOperation.{h,m}`,
  `MADKeyChain.m`, `MADOperationConditionResult.m`,
  `MADOperationConditionTestConnectionSuccess.m`
- **Behavior and fixes:**
  - `MADDataColumn -addRows:` looped `i <= count`, adding one row too many.
    **Now:** `i < count`. The old note said the SQLite result cache would be
    "one row too long"; that was wrong — the method has **no production
    caller**, so no phantom row ever existed.
  - `MADDataColumn -initWithType:` stored the `length:` argument into
    `dataLength`. **Now:** it stores `dataLen:`, matching the property name.
    Inert today (the one caller never reads it back); `number:`,
    `indexOfType:` and `length:` stay unused for the MADTdsClient pass.
  - `MADDataColumn -initWithPlist:` did not decode the `@"~MTNull~"`
    sentinel that `-copyPlist` writes. **Now:** a single named constant is
    used by both sides and the sentinel decodes back to `[NSNull null]`.
    The old note said this "corrupts report data"; also wrong — the sentinel
    only ever touched `defaultValue`, which nothing reads, and row cells ride
    under a separate `"column"` key and round-tripped intact.
  - `MADDataColumn -initWithCoder:` encoded but never decoded `notNull` /
    `autoIncrement`. **Now:** both are decoded.
  - `MADDataColumn -objectAtIndex:` was declared `instancetype` in the
    header while the implementation already returned `id`. **Now:** the
    header says `id`.
  - `MADGroupOperation -addOperation:` was declared taking `NSArray` but
    implemented taking `NSOperation`; single-argument `-addOperations:` was
    missing from the header. **Now:** both match the implementation and are
    declared.
  - `MADGroupOperation`'s delegate called
    `-finishWithError:self.aggregatedErrors.copy`, passing an *array* where a
    single `NSError *` was expected, re-wrapping it as one bogus "error" that
    was itself an array. **Now:** it calls `-finish:`, which takes the array.
    One-word fix — `-finish:` was already declared on `MADOperation`. Removes
    a latent crash in `MADViewerController.m:925`, which sends
    `-localizedDescription` to every element.
  - `MADKeyChain -deleteSavedPasswordForKey:error:` guarded with
    `if (deleteError != nil && *error != nil)`, dereferencing a `NULL` `error`
    and silently swallowing failures into a fresh `&err`. **Now:** the
    `NULL` case is legal and failures surface.
  - `MADOperationConditionTestConnection` (abstract base) returned `nil` from
    `-evaluateForOperation:`, violating the protocol's nonnull contract.
    **Now:** it asserts (`NSAssert(NO, … must be overridden)`) and returns
    `nil` in Release, matching the `MADDataTable` base.
  - `MADOperationConditionResult` built errors with
    `domain:NSStringFromClass([self class])`, putting the *result subclass*
    name in the domain. **Now:** the fixed `@"MADOperationCondition"`; the
    condition name still travels in `userInfo[MADOperationConditionKey]`.
- **Test:** MADFoundation 116 → 118, 0 failures. The characterization tests
  that pinned the buggy behaviour are flipped; `-finish:` gains the
  regression guard it never had
  (`MADGroupOperationTests.m` `testFinishingWithSeveralErrorsKeepsThemSeparate`).

### MADCocoaExtensions batch: seven defects, one deliberate non-change
- **Status:** Fixed
- **Commit:** `86e9ecfb9` (also corrects a BUGS.md "unused" claim that was wrong)
- **Where:** `MADCocoaExtensions/Source/CGGeometry+Extras.h`, `MADTextStyle.m`,
  `MTMath.{h,m}`, `MADColorSocial.{h,m}`
- **Behavior and fixes:**
  - `CGRectBottomLeft` / `CGRectBottomRight` / `CGRectTopRight` returned
    transposed points (right only for a square rect at `(0,0)`). **Now:**
    the real corners, matching the `CGCorner*PointInRect` siblings.
  - `CGCenterRect` returned `((x + w)/2, (y + h)/2)`. **Now:**
    `origin + size/2`.
  - `MADDirectionHorizontalDirectionOfPoint` had Left/Right swapped.
    **Now:** the name's plain reading. No caller either way.
  - `MADDirectionVerticalDirectionOfPoint` compared X instead of Y, so a
    vertical segment reported `NoDirection`. **Now:** it compares Y.
  - `MADGeneralDirectionOfDegrees` used strict inequalities, so exact
    boundary angles (`0`, `30`, `60`, …) fell through to `north`. **Now:**
    half-open octants.
  - `MADTextStyle`'s initializer passed `(bold, strikethrough, italic,
    underline)` to `MADLayoutTextStyleMake`, scrambling the flags.
    **Now:** the struct maker's order. The setters were already correct.
  - `MTMath`'s file-size conversion used integer division
    (`1500000` → `1.0`). **Now:** divides by `1000000.0`. Kept decimal
    megabytes — the house convention (`MADStandard`). The integer→double
    promotion needs an explicit `(double)` cast or
    `-Wimplicit-int-float-conversion` fires in every target that includes
    the header.
  - `MADColorSocial +newBlueTwitter` was declared `instancetype` but returns
    `newColorWitColors(…)`, a plain `UIColor`. **Now:** declared `UIColor *`.
    The old note said "the classes appear unused" — that was wrong: it
    renders the Twitter button at `MADAttributedStringCommon.m:32`. The
    genuinely unused `+newBlueLinkedIn` / `+newBlueFacebook` (never
    declared, never called) are deleted.
- **Deliberately not changed:** `CGRectAdjustForScale` — see the load-bearing
  entry under MADCocoaExtensions above. Only a comment was added.
- **Test:** MADCocoaExtensions 76, 0 failures. Every characterization test is
  flipped to pin the corrected behaviour.

### `MADDataTableFast -objectAtRow:column:` ignored its `column` argument
- **Status:** Fixed
- **Commit:** `f51be71ef`
- **Note:** Found during testing; the method now honors the column argument.
  Kept here as a record of the kind of bug this effort is meant to catch.

### `sqlite3_mprintf` was passed the SQL as its format string (8 sites)
- **Status:** Fixed
- **Where:** `MADSqlite3/Source/MADDataTableFast.m`, `MADDatabaseSqlite3.m`,
  `MADDataTableObjectEnumerator.m`, `MADDataTableSingleColumnEnumerator.m`
- **Behavior:** `sqlite3_mprintf` treats its first argument as a *format*, so
  passing SQL directly (`sqlite3_mprintf(sql.UTF8String)`) meant a `%` in that
  SQL was read as a conversion. The function would then consume arguments that
  were never passed and read whatever sat on the stack — mangling the statement
  or crashing.
- **Now:** every call passes a literal `"%s"` and the SQL as the argument.
  `grep -n sqlite3_mprintf MADSqlite3/Source/*.m` shows fourteen calls, none
  with a variable format string.
- **Note:** Reachability was low — a `%` would have to appear in a column or
  table name — but the failure mode was silent corruption. Found by inspection
  while fixing the `-dataForRow:error:` contract, not by a test; there is no
  regression test, because exercising it needs a schema identifier containing
  `%`.

### `MADDataTable` base class failed silently instead of trapping
- **Status:** Fixed (Phase 0)
- **Where:** `MADFoundation/Source/MADDataTable.m`
- **Behavior:** The base class stubbed every row and column operation. Worst
  case, `-addRow:error:` returned `YES` while discarding the row, so a storage
  subclass that forgot an override lost data and reported success.
- **Now:** the nine operations a concrete subclass must implement assert with
  `NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__)`, matching the
  existing unimplemented-enumerator group. `-addRow:error:` returns `false` in
  Release rather than `YES`.
- **Deliberately unchanged:** the optional bulk-insert hooks, and the read
  answers that are *truthful* for an empty table (`-count` → `0`, `-allObjects`
  → `@[]`, and friends). Asserting on those would turn a correct answer into a
  crash. See §3.2 of the architecture report for the split.
- **Test:** `MADDataTableRegressionTests.m` `testBaseTableAbstractOperationsAssert`
  (Debug-gated, since `NSAssert` compiles out of Release) replaced
  `testBaseTableOperationsAreInert`, which had pinned the silent behaviour.

### `MADDataTableFast -addRow:error:` was unprotected while a bulk insert ran
- **Status:** Fixed
- **Commit:** `470dfcab6`
- **Where:** `MADSqlite3/Source/MADDataTableFast.m`
- **Behavior:** Under `-beginBulkInsert` the table reuses one cached
  `_statementInsert` across every `-addRow:error:`, running
  `sqlite3_bind_*` → `sqlite3_step` → `sqlite3_clear_bindings` →
  `sqlite3_reset` on it. Nothing serialized those sequences, so two writers
  racing on one table would interleave binds on the same statement and lose
  rows. `SQLITE_OPEN_FULLMUTEX` does not help: the race is in the sequence, not
  inside any single sqlite call. The class's one concurrency primitive,
  `queueBulkAdd`, was used in a single place — `-endBulkInsert`'s barrier —
  which made the teardown of `_statementInsert` race the inserts too.
- **Now:** `-addRow:error:` runs the insert body under
  `dispatch_sync(queueBulkAdd)`, and `-endBulkInsert` finalizes the cached
  statement *inside* its `dispatch_barrier_sync`. On a serial queue the barrier
  and the sync are mutually exclusive, which is all the mutual exclusion the
  sequence needs. No caller had ever driven `-addRow:` from more than one
  thread, so this was a hazard rather than a live loss.
- **Test:** `MADDataTableRegressionTests.m` `testFastTableConcurrentWritersLoseNoRows`
  (four writers from a concurrent queue, 100 rows in and 100 enumerated out).
  The CONTRACT note on `testFastTableSerializedConcurrentWritesLoseNoRows` said
  concurrent writers were unsupported; it now says the opposite.

### A reloaded `MADDataTableFast` trusted a row counter that could be stale
- **Status:** Fixed
- **Commit:** `470dfcab6` (reload half); `850c32f51` (in-memory half)
- **Where:** `MADSqlite3/Source/MADDataTableFast.m`
- **Behavior:** The plist carries `rowCounter` but no rows — the rows live in
  the `.maddb` file — so `-loadWithPlist:` rehydrated the count from one source
  and the data from another. A table whose counter had drifted from its file
  came back reporting the drifted count. `-dropTable:`, `-deleteAll` and
  `-vacuumCacheDb` all change the row count without touching the counter.
- **Now:** the reload half landed first: `-loadWithPlist:` ends with
  `-recountRows`, which runs `SELECT COUNT(*) FROM t<tag>` against the select
  connection and falls back to the stored counter only when the file cannot
  answer (no table yet, or no handle). The in-memory half followed in
  `850c32f51` — `-dropTable`, `-dropTableName:` and `-deleteAll` zero the
  counter, `-vacuumCacheDb` deliberately does not because VACUUM keeps every
  row. `-numberOfRows` / `-count` still return the ivar rather than querying the
  file: that is the design, not a remaining gap, since `-recountRows` is the
  reload path's check and not a per-read cost. The caller audit that this entry
  used to ask for is recorded in the `MADSqlite3` section above — `-deleteAll`
  has no callers, `-dropTable` is reached only from `-removeAllObjects`, and
  `MTTableController` treats `count` as a page cursor.
- **Test:** `MADDataTableRegressionTests.m` `testFastTableReloadRecountsRowsFromCacheFile`
  (a plist claiming 99 rows over a file holding 3 now reports 3), plus
  `testFastTableDropTableZeroesRowCount`, `testFastTableDropForeignTableKeepsRowCount`,
  `testFastTableDeleteAllZeroesRowCount` and `testFastTableVacuumKeepsRowCount`.

### `MADDesignerTestConnection.m` was an empty template that still ran
- **Status:** Fixed
- **Where:** `MADDesigner/Targets/MADDesignerUnitTests/MADDesignerTestConnection.m`
- **Note:** An untouched Xcode template -- an empty `-testExample` and an empty
  `-testPerformanceExample` -- contributing two no-op tests to every run. The file
  and its four `project.pbxproj` entries have been removed.

## Test infrastructure (not product bugs)

### `MADTestReportFormatter` was blocked, and the reason recorded was wrong
- **Status:** Fixed
- **Where:** `MAD/MADTests/MADTestReportFormatter.m`
- **Behavior:** The whole file was commented out. The register (and a memory note)
  said it could not be revived until the Core Data model was added to a build
  phase. That had already happened: `MAD.xcdatamodeld` is in the `MADTests`
  target's Sources phase, so `MAD.momd` is built into the test bundle and
  `MADCoreDataModelTests` has been loading it all along. The stated blocker was
  stale; what actually blocked the test was the fixture.
- **Now:** the test runs, and `testGroupFooterRowIDAssociation` passes. Four
  separate things had to be right, none of them the model:
  - `MADReportFormatter` takes a `MADocument` and reads `-filename`, the class of
    `-database`, `-managedObjectContext` and `-resetSectionLayoutManagers` from it.
    The test cast a plain `RptqDocument` to `MADocument *`, which is not one --
    hence the original `unrecognized selector`. A `MADTestReportFormatterDocument`
    test double now answers those four from the in-memory stack. A real
    `MADocument` cannot stand in: opening one routes through `-readFromURL:error:`,
    which unarchives a `.mad` the app's create path produces.
  - The model was loaded from `[NSBundle bundleForClass:[RptqDocument class]]`,
    the **MAD.framework** bundle, which has no `MAD.momd`. It is now loaded from
    the test bundle, the way `MADCoreDataModelTests` does it.
  - The context was flat. Every `Rptq` class assigns its required `identifier`
    in `-awakeFromInsert`, and that override is guarded by
    `self.managedObjectContext.parentContext`, so a flat context left every new
    object with a nil `identifier` and the save failed with
    `NSValidationMultipleErrorsError` (1560). The test now uses the two-context
    shape `MADocument` has.
  - Nothing was saved before formatting. `MADSectionsLayout` reads the sections
    through an `NSDictionaryResultType` fetch, and a dictionary-result fetch is
    answered from the store, so unsaved inserts are invisible to it and the
    layout came up with no sections -- nil-ing out the five section layouts and
    crashing at `MADSectionsLayout.m:115`. Both contexts are saved first.
- **Also:** the fixture had to model the cache's row shape: the group value keyed
  by `MADSectionGroupLayout -safeSortKey` (`alias + drop index + "." + field`),
  and a `MADIdentifierROWID` per row, which the sqlite-backed tables inject in
  their enumerators. With the bare field name as the key every row compared equal
  and the report collapsed into one group; with no row id every row reported 0.

### Two parallel Linux suites raced over the same London fixture and sample database
- **Status:** Fixed (2026-10-17)
- **Where:** `Linux/CMakeLists.txt` (the `mad_add_framework(mad …)` block),
  `Linux/Tests/MADHeadlessDocumentTests.m`, `Linux/Tests/MADReportExporterTests.m`
- **Behavior:** ctest runs the 119 test binaries in parallel, and both suites
  install `chinook.sqlite3` into the same per-user Application Support directory
  (remove-then-copy) and refresh the same London fixture into the same cache
  directory. When their windows overlapped, one of them failed — seen as
  `MADHeadlessDocumentTests`' *problem in testTheRefreshChainFillsTheRowCache*,
  and once as an unexplained `MADURLFactoryTests` failure. GNUstep takes the
  home directory from `getpwnam`, not `HOME`, so per-test `HOME` does not
  isolate them.
- **Now:** the pair carries a shared ctest `RESOURCE_LOCK`
  (`mad-london-fixture`), so they take turns while the rest of the suite stays
  parallel. Verified with 35 consecutive green parallel runs on 2026-10-17;
  `Linux/AGENTS.md` records the rule for future suites.
- **Test:** the suite itself (`./Linux/build.sh`).

## Linux build

### The pinned cross-platform export digests went stale on the Apple side

- **Status:** Fixed 2026-10-25 (commit `b07b51f43`).
- **Where:** the pinned digests in `Linux/README.md` (the export tables) and the
  FNV-1a expectations in `Linux/Tests/MADReportExporterTests.m`, recorded from the
  Mac's bytes on 2026-10-16.  The behaviour change is `c27cd4188` ("cache ORDER BY
  uses the column's MADDataType, so text keys sort under LSASC", 2026-10-18): the
  collation lives in `MADSqlite3/Source/MADDatabaseSqlite3.m`
  (`compare_string_utf8_localized_asc_collation`) and is selected by
  `MADDataTableFast -enumeratorForKeyObjectsSorted`
  (`MADSqlite3/Source/MADDataTableFast.m:1380`).
- **Behavior:** the cache's export ORDER BY sorts text keys under LSASC, which is
  `localizedCaseInsensitiveCompare:` — ICU on Apple, code-point on GNUstep (the
  divergence pinned per-platform in `MADDatabaseSqlite3Tests`).  ICU sorts
  punctuation before letters, so `[1997] Black Light Syndrome` sorts ahead of
  `Core`; code-point sorts `[` after `Z`.  Measured 2026-10-25 on
  `CLI/Fixtures/London.portable.mad`: the Mac CLI (iOS 26.0 and 26.1 simulators,
  frameworks built at `91d5b55ff`) exports the same *sizes* but a different *group
  order* for all six formats — html is `285541ed…` where the pin (and today's
  Linux) is `ba12a289…`; json, csv, text, json-report and html-flow diverge the
  same way.  The two caches' insertion order is identical (76 rows compared by
  value); only the collated order differs.  Linux still matches every pinned
  digest, so the Linux suite stays green and nothing re-measures the Mac — the
  staleness is silent.
- **Why it matters:** "the same bytes on two platforms" is the load-bearing claim
  of the launch (`MAD_STRATEGY.md` §3.2) and of the marketing drafts; the pinned
  digests are what the demo script shows.  Until this is settled the claim is
  true of Linux only.
- **Options:** (a) make the export order collation-independent — a stable,
  defined order both platforms can implement, which is the fix that keeps the
  claim; (b) re-baseline the pins to whichever platform's order is chosen as
  canonical and weaken the claim to "identical given the platform's collation";
  (c) accept and document.  Not a blocker for the Linux demo, but the launch
  post must not claim Apple/Linux byte identity until (a) lands.
- **Now:** option (a) landed: the export's group order is a defined order —
  case-fold (the simple one-to-one fold of Unicode 17.0.0, a checked-in table in
  `MADFoundation/Source/NSString+Comparison.m`), then UTF-8 code-point order —
  and one comparator (`-[NSString mad_orderedCompare:]` and its C core) drives
  all three sites: the LSASC collation, the in-memory sort descriptors
  (`MADDataTypeSelectorForSorting`) and the formatter's string pair.  All pins
  re-measured from both platforms and identical; the write `--reproducible`
  bytes (16,261, `09815b24…`) did not change.  On Apple the London fixture's
  group order did not move at all; `Music.portable.mad` moved 31 album blocks
  (89 rows) to the defined order.
- **Test:** the Mac CLI export compared against `Linux/README.md`'s table
  (2026-10-25).  No automated Mac-side digest gate exists; its addition (the
  Mac-side counterpart of `MADReportExporterTests`) is the fix's proof — now
  added (`MAD/MADTests/MADReportExporterTests.m` opens, refreshes and exports
  the London fixture and pins the FNV-1a checksums), alongside the defined-order
  tests (`NSStringComparisonTests`, both platforms) and the collation/formatter
  agreement sweeps in `MADDatabaseSqlite3Tests` and `MADReportExporterTests`.
