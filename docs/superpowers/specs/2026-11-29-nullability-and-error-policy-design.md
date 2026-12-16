# Nullability and error policy — statement design

**Status:** proposed 2026-11-29. No code and no file edit is part of this record; it
specifies the statement of the policy and where each part of it lives.

---

## 1. Intent

State one nullability and error-reporting convention that MAD maintainers and agents can
apply before fixing the ~110 nullability warnings Xcode reports. The convention must be
conventional (Cocoa/Foundation, Swift-bridge-compatible), small enough that nobody minds
adopting it, and discoverable from the file every agent already reads.

The policy is the prerequisite for the fixes; the fixes are not part of this change.

## 2. What already exists

[`docs/project/design/MAD_ERROR_AND_NULLABILITY.md`](../../project/design/MAD_ERROR_AND_NULLABILITY.md)
(committed 2026-11-28, "agreed in principle") already holds:

- the three outcomes — programmer error, recoverable runtime failure, expected absence;
- "never `@throw` the `NSError` object";
- honest nullability;
- public-headers-first scope and a four-step adoption order;
- a list of known violations, linked from `BUGS.md`.

It is missing four things the proposed table supplies: `error:NULL` must work, boundary
input validation, error domains and named codes, and a rule for resolving a warning. It is
also not linked from `AGENTS.md`, so an agent doing ordinary code work never sees it.

The annotation state measured 2026-11-29 across the twelve headless frameworks: 513 headers,
of which 86 have an `NS_ASSUME_NONNULL` region (all balanced, none nested), 18 carry
nullability annotations (`nullable`/`_Nullable` or `nonnull`/`_Nonnull`) without a region,
and 409 are bare, so their pointers are
"unspecified" and the compiler assumes nothing. All framework projects set
`CLANG_ANALYZER_NONNULL` and `CLANG_WARN_NULLABLE_TO_NONNULL_CONVERSION`; none sets
`CLANG_WARN_NULLABILITY_COMPLETENESS`.

## 3. Goals

- One normative internal document a maintainer or agent reads before touching a nullability
  warning or an error path.
- A short imperative summary in `AGENTS.md`, which is loaded into every agent session.
- Every one of the ~110 warnings resolvable to exactly one of a few stated outcomes.
- No mass annotation sweep: the policy says annotate public headers when touched.
- Consistent with Cocoa and with Swift's imported-error interface.

## 4. Non-goals

- Fixing the warnings, or the known violations, in this change.
- Annotating the 409 framework headers that carry no annotation today.
- Renaming existing error-domain strings or migrating existing codes.
- Turning on `CLANG_WARN_NULLABILITY_COMPLETENESS` (it would produce thousands of warnings).
- A new public page or any translated document.
- A CI lint or enforcement script (a later, separate decision).

## 5. Anti-goals

- A policy that makes every function open with a nil guard.
- A policy that can be satisfied by annotating `nonnull` to silence a warning.
- A "throw on every error" policy that cannot carry a network or SQL failure across the
  operation chain and the Swift `throws` bridge.
- Two sources of truth for the convention.

## 6. Approaches considered

| Approach | Trade-off | Verdict |
|---|---|---|
| Merge into the existing record, add an `AGENTS.md` summary, re-status `BUGS.md`, point `TASKS.md` §20.6 at it | Keeps one source of truth; reuses the record's adoption order and violation list; no translations | **Chosen** |
| New standalone policy document | Two documents describe the convention; the old one still holds the adoption order | Rejected: split authority |
| `AGENTS.md` only | Fits the discoverability need, but too long for a code-style section; no room for domains, adoption, or violations | Rejected: incomplete |
| Public developer page | Reachable by third parties, but costs five translations, and publishes a contract the headers do not yet honour | Rejected: internal audience and premature |

## 7. The policy to state

The normative text, to replace the record's §1 and to drive the `AGENTS.md` summary.

### 7.1 Three outcomes

Every public method states one of three outcomes in its declaration, and produces it.

| Outcome | When | What the method does |
|---|---|---|
| **Programmer error** | A nil for a `nonnull` parameter, an invalid index, a mis-wired queue. The caller broke the contract. | Raise a documented `NSException` (normally `NSInvalidArgumentException`) at the public entry point. Do not return an error object. |
| **Recoverable failure** | Network, file, SQL, credentials, malformed boundary input. The caller can report and retry. | Return `nil` or `NO` and fill the `NSError **` when one was supplied. |
| **Expected absence** | A lookup that legitimately finds nothing. Nothing went wrong. | Return `nil` without an error. |

The distinction between the last two is the caller's question, "did this fail?" Recording an
error for a lookup that found nothing trains callers to ignore the error parameter.

### 7.2 The `error:` parameter

- `error:NULL` must work. A method must not read or write through a NULL pointer.
- The out-parameter is write-only on failure. Never read `*error` as an input; never leave a
  stale value from the caller.
- The return value, not the error pointer, decides success.
- Keep the Cocoa shape (`-…error:`) so Swift imports the method as `throws`.

### 7.3 Nullability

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

### 7.4 Check at the boundary, trust inside

- The public entry point enforces the contract: a check that raises, or an assertion for an
  internal invariant.
- Internal code trusts its callers. Do not open every function with nil guards; an internal
  helper may be permissive where the public entry point is strict.
- `NSAssert`/`NSParameterAssert` is compiled out under `NS_BLOCK_ASSERTIONS`, so it documents
  a programmer error in development but is not a release-time precondition. A public
  precondition that must hold in release raises a documented exception.

### 7.5 Boundary input is recoverable

A value read from a document, a database, a driver, or a user is validated where MAD reads
it. A malformed or missing value is a recoverable error, not an exception. The error names
the affected object (the query, field, or document) through a documented `userInfo` key, so
an embedder can report the bad document and open the next one.

### 7.6 Never `@throw` the `NSError` object

`NSError` is not an `NSException`. `@throw` on an `NSError` raises an object that
`@catch (NSException *)` cannot catch: it passes every handler and lands untyped at the top
of the stack. This is absolute, not "new APIs only"; the existing sites are recorded bugs.

### 7.7 Errors: stable domain and named codes

- One domain per public failure surface, normally one per framework:
  `extern NSString * const MAD<Area>ErrorDomain;`.
- New domain strings are reverse-DNS: `com.everydayapps.mad.<area>`. Existing strings stay
  until their owning code is touched; changing a domain breaks callers.
- Codes are `NS_ENUM(NSInteger, MAD<Area>ErrorCode)` with named cases, starting at 1.
- When wrapping adds MAD context, preserve the underlying error (`NSUnderlyingErrorKey` or a
  documented key).
- Document any `userInfo` key callers may depend on.
- No single project-wide domain or numeric range; domain by what callers handle together.

### 7.8 Resolving a nullability warning

Every warning resolves to one of these; none is resolved by annotation alone:

| Question | Resolution |
|---|---|
| Can the value legitimately be nil? | Annotate `nullable` and document the meaning. |
| Is nil impossible by construction? | Keep `nonnull`; fix the value path. |
| Is nil a failure? | Return `nil`/`NO` and fill the error. |
| Is nil a programmer error? | Enforce at the public entry: raise, or assert for an internal invariant. |

## 8. Where the policy is stated

| Surface | Role | Internal? |
|---|---|---|
| `docs/project/design/MAD_ERROR_AND_NULLABILITY.md` | Normative policy: the rules above first, then rationale, adoption order, violations | Internal, no translation |
| `AGENTS.md` (at the time paired with a `CLAUDE.md` symlink; now a regular `@AGENTS.md` import), Code Style Guidance | ~10-line imperative summary and a link; the discoverability fix | Internal, no translation |
| `docs/project/registers/BUGS.md`, the nullability entry | Re-status to "policy decided; the tree remains non-uniform until `TASKS.md` §20.6"; stays open | Internal |
| `docs/project/registers/TASKS.md` §20.6 | Pointer to the policy and the warning count in its acceptance | Internal |

The public developer hub, `CONTRIBUTING.md`, and the tutorials are unchanged; the caller-
facing statement is published only when the headers honour it, at the end of §20.6.

## 9. What is left to the builder

- The final wording and order of the `AGENTS.md` summary (about ten lines).
- Whether the record keeps its filename (recommended, for existing links) and changes only
  its status line and body.
- Whether the warning-resolution table lives in the record or in a short section of its own
  (recommended: in the record, after the three outcomes).
- The exact re-status wording for the `BUGS.md` entry, which must stay open per the register
  rules because the code is still non-uniform.
