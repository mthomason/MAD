# MAD Error and Nullability Convention

**Status: policy, adopted 2026-11-29.** This record is the normative convention for
nullability and error reporting. Adoption is phased and no code change is part of the
policy itself; the order and the known violations are queued as
[`TASKS.md` §20.6](../registers/TASKS.md#206-nullability-and-error-adoption-at-the-driver-boundary).

---

## 1. The three outcomes

Every public method states one of three outcomes in its declaration, and produces it.

| Outcome | When | What the method does |
|---|---|---|
| **Programmer error** | A nil for a `nonnull` parameter, an invalid index, a mis-wired queue. The caller broke the contract. | Raise a documented `NSException` (normally `NSInvalidArgumentException`) at the public entry point. Do not return an error object. |
| **Recoverable failure** | Network, file, SQL, credentials, malformed boundary input. The caller can report and retry. | Return `nil` or `NO` and fill the `NSError **` when one was supplied. |
| **Expected absence** | A lookup that legitimately finds nothing. Nothing went wrong. | Return `nil` without an error. |

The distinction between the last two is the caller's question, "did this fail?" Recording an
error for a lookup that found nothing trains callers to ignore the error parameter.

### 1.1 The `error:` parameter

- `error:NULL` must work. A method must not read or write through a NULL pointer.
- The out-parameter is write-only on failure. Never read `*error` as an input; never leave a
  stale value from the caller.
- The return value, not the error pointer, decides success.
- Keep the Cocoa shape (`-…error:`) so Swift imports the method as `throws`.

### 1.2 Nullability

- Wrap public headers in `NS_ASSUME_NONNULL_BEGIN` / `NS_ASSUME_NONNULL_END`; annotate the
  exceptions `nullable`.
- A region is a default, not a promise: every unannotated pointer inside it is nonnull.
  Add a region when the header is touched, not in a sweep; a header that is bare today
  assumes nothing and may stay that way until its framework is adopted.
- Document what nil means where it changes the caller's behaviour ("use the default
  connection", "no matching field").
- A signature that says `nullable` and crashes on nil is a defect; so is one that says
  `nonnull` and accepts nil.
- Never annotate to silence a warning. Fix the value path or make the contract honest.

### 1.3 Check at the boundary, trust inside

- The public entry point enforces the contract: a check that raises, or an assertion for an
  internal invariant.
- Internal code trusts its callers. Do not open every function with nil guards; an internal
  helper may be permissive where the public entry point is strict.
- `NSAssert`/`NSParameterAssert` is compiled out under `NS_BLOCK_ASSERTIONS`, so it documents
  a programmer error in development but is not a release-time precondition. A public
  precondition that must hold in release raises a documented exception.

### 1.4 Boundary input is recoverable

A value read from a document, a database, a driver, or a user is validated where MAD reads
it. A malformed or missing value is a recoverable error, not an exception. The error names
the affected object (the query, field, or document) through a documented `userInfo` key, so
an embedder can report the bad document and open the next one.

### 1.5 Never `@throw` the `NSError` object

`NSError` is not an `NSException`. `@throw` on an `NSError` raises an object that
`@catch (NSException *)` cannot catch: it passes every handler and lands untyped at the top
of the stack. This is absolute, not "new APIs only"; the existing sites are recorded bugs.

### 1.6 Errors: stable domain and named codes

- One domain per public failure surface, normally one per framework:
  `extern NSString * const MAD<Area>ErrorDomain;`.
- New domain strings are reverse-DNS: `com.everydayapps.mad.<area>`. Existing strings stay
  until their owning code is touched; changing a domain breaks callers.
- Codes are `NS_ENUM(NSInteger, MAD<Area>ErrorCode)` with named cases, starting at 1.
- When wrapping adds MAD context, preserve the underlying error (`NSUnderlyingErrorKey` or a
  documented key).
- Document any `userInfo` key callers may depend on.
- No single project-wide domain or numeric range; domain by what callers handle together.

### 1.7 Resolving a nullability warning

Every warning resolves to one of these; none is resolved by annotation alone:

| Question | Resolution |
|---|---|
| Can the value legitimately be nil? | Annotate `nullable` and document the meaning. |
| Is nil impossible by construction? | Keep `nonnull`; fix the value path. |
| Is nil a failure? | Return `nil`/`NO` and fill the error. |
| Is nil a programmer error? | Enforce at the public entry: raise, or assert for an internal invariant. |

## 2. Correcting the framing

"The app never throws" is not the convention, and it was never Apple's. Foundation and
UIKit raise exceptions for programmer error routinely; what they do not do is use
exceptions for recoverable failure. The convention is the three-way split in §1:
exceptions for broken contracts, `NSError` for runtime failure, `nil` for absence.

The existing tree does not follow this uniformly. `BUGS.md` records the mixed state under
[Nullability and error reporting are not uniform across the program](../registers/BUGS.md#nullability-and-error-reporting-are-not-uniform-across-the-program).
That entry stays as the description of the current state; this record is the target state.

## 3. Scope

**Public framework headers first.** The convention governs what a caller may rely on. Go
through the public headers and make each one's declaration state one of the three outcomes.

Do **not** retrofit implementation files or private methods as part of this work. A
nil-tolerant internal path is not a contract violation; an internal helper may be
permissive where the public entry point is strict. The public entry point is where the
assertion belongs, and it is the only surface the convention promises.

## 4. Adoption order

When the work is picked up, in this order:

1. **`MADDatabase` and the three drivers** — `MADMySQL`, `MADTdsClient`, `MADPostgres` — at
   the wire boundary. This is the surface where network, SQL, and credential failures
   actually occur, and it is the one every app path crosses.
2. **`MADFoundation`** — the shared types and the keychain wrapper.
3. **`MADFileManager`** — file coordination and metadata.
4. **The application targets** — last, because they consume the frameworks' contracts.

The order is by value, not by size: the driver boundary has the failures, and the app
targets inherit the annotations rather than inventing their own.

## 5. Known violations

These are recorded in `BUGS.md`; fix them when the owning code is next touched, not in a
sweep.

* [`MADDataTable`'s caching pair throws the `NSError` object](../registers/BUGS.md#maddatatables-caching-pair-throws-an-nserror-object-not-an-nsexception).
  Both nil-URL guards `@throw` the error; the rest of each method returns `NO`.
* [`MADElementStylizedText` accepts a nullable font name that crashes when nil](../registers/BUGS.md#madelementstylizedtext-accepts-a-nullable-font-name-that-crashes-when-nil).
  The annotation promises a graceful nil; the dictionary literal raises instead.
* [The fourteen `nullability.NullReturnedFromNonnull` / `NullPassedToNonnull` analyzer sites](../registers/BUGS.md#the-nullability-analyzer-reports-nil-crossing-nonnull-boundaries).
  Each is a crash risk if its value is ever nil; fix the value path or make the annotation
  honest.
* [`MADQueryFull` treats its `error` out-parameter as an input and drops the sort error](../registers/BUGS.md#madqueryfull-treats-its-error-out-parameter-as-an-input-and-drops-the-sort-error).
  It reads `*error` before writing it, crashes when the caller passes `NULL`, and never
  reads the topological sort's own error.

### 5.1 The unwrapped annotated headers

Eighteen headers carry nullability annotations (`nullable`/`_Nullable` or
`nonnull`/`_Nonnull`) without an `NS_ASSUME_NONNULL` region. Wrap each when its framework
is adopted; the annotations already present stay.

- `MADFoundation/Source/MADExclusivityController.h`
- `MADFoundation/Source/MADOperationQueue.h`
- `MADFoundation/Source/MADOperationObserver.h`
- `MADFoundation/Source/MADDataTable.h`
- `MADFoundation/Source/MADOperationConditionResult.h`
- `MAD/Source/MADQueryFull.h`
- `MAD/Source/MADReportSectionRowsRepresentation.h`
- `MAD/Source/MADElementStylizedText.h`
- `MAD/Source/MADQueryPredicate.h`
- `MAD/Source/MADQuerySelectExpressionActiveFields.h`
- `MAD/Source/MADOperationRefresh.h`
- `MAD/Source/MADReportPageRepresentation.h`
- `MAD/Source/MADPrintPageElement.h`
- `MAD/Source/MADQueryActiveQueryFields.h`
- `MAD/Source/MADDocumentRenderProtocol.h`
- `MAD/Source/MADReportSectionRepresentation.h`
- `MAD/Source/rptq/RptqDocument+Extras.h`
- `MAD/Source/rptq/RptqQuery+Extras.h`

Measured 2026-11-29 across the twelve headless frameworks: 513 headers, 86 with an
`NS_ASSUME_NONNULL` region (all balanced, none nested), the 18 above annotated without a
region, and 409 bare. All framework projects set `CLANG_ANALYZER_NONNULL` and
`CLANG_WARN_NULLABLE_TO_NONNULL_CONVERSION`; none sets
`CLANG_WARN_NULLABILITY_COMPLETENESS`.

## 6. The immediate mechanical fixes

Not part of this record's adoption; recorded so the shape of each fix is decided.

* **The caching pair:** make it raise an `NSException` for the nil URL, or return `NO` and
  fill the error — one of the three outcomes, not the current `@throw NSError`.
* **The font name:** make the annotation honest, or accept nil and return nil.
* **`MADQueryFull`:** NULL-check the `error` parameter before reading or writing through it,
  and read `sortError` in the guard so a cyclic query reports itself.

Each is a small, testable change at one site; none needs the full adoption to land.
