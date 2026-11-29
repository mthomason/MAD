# Nullability and Error Policy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** State the approved nullability and error-reporting convention in the four internal
surfaces maintainers and agents read, with no code changes.

**Architecture:** The existing design record becomes the normative policy (rules first,
then rationale, adoption order, and violations). `AGENTS.md` gets a short imperative
summary and a link, because it is the only file every agent session loads. `BUGS.md`
re-statuses the observation and stays open; `TASKS.md` §20.6 gains a pointer and the
warning inventory.

**Tech Stack:** Markdown, the repository's Python docs checks, Jekyll (CI only).

**Spec:** [`docs/superpowers/specs/2026-11-29-nullability-and-error-policy-design.md`](../specs/2026-11-29-nullability-and-error-policy-design.md)

## Global Constraints

- No product code, no header, and no project-file change. Documentation only.
- Internal trees only: `docs/project/`, `docs/superpowers/`, and `AGENTS.md`. No public
  page and no translation changes; `check_translations.py --require-complete` must pass
  unchanged.
- Keep the record's filename and keep the three outcomes at **§1**; `TASKS.md` §20.6
  references "§1" by number. No anchor links into the record exist today.
- Copy the policy text from spec §7.1–§7.8; do not re-invent wording. The spec is the
  authority for the rule text.
- Work on a branch off `master`; every commit uses `git commit -s`. Do not push until the
  user asks.
- `AGENTS.md` uses tab-indented sub-bullets; keep that indentation. Markdown in
  `docs/project/` uses plain `-` bullets and wrapped lines at column 0.

## Review Focus

1. An agent that reads only `AGENTS.md`: the summary must contain `error:NULL`, the
   warning-resolution rule, and the link, not rely on the reader following it.
2. A caller that passes `error:NULL`: the rule must appear in both the record and the
   summary.
3. A reader facing a bare header: the policy must say a region makes unannotated pointers
   nonnull, so it is applied when touched, never swept.
4. A reader following `TASKS.md`'s "§1": the three outcomes must remain §1 after the
   rewrite.
5. The internal trees must not leak to the published site or demand translations:
   `check_site_facts.py` and `check_translations.py --require-complete` must pass.

---

### Task 1: Branch, and rewrite the record as the policy

**Files:**
- Existing (already created from the approved spec): `docs/superpowers/specs/2026-11-29-nullability-and-error-policy-design.md`
- Existing (this plan): `docs/superpowers/plans/2026-11-29-nullability-and-error-policy.md`
- Modify: `docs/project/design/MAD_ERROR_AND_NULLABILITY.md`

**Interfaces:**
- Consumes: spec §7.1–§7.8 (rule text), spec §2 (measured header state), spec §8 (placement).
- Produces: the record's §1 three outcomes, §1.1 `error:` rules, §1.2 nullability, §1.3
  boundary check, §1.4 boundary input, §1.5 never `@throw NSError`, §1.6 domains and codes,
  §1.7 warning resolution, and §5.1 the 18-header inventory. `AGENTS.md` and `TASKS.md`
  later cite these numbers.

- [ ] **Step 1: Create the feature branch**

```bash
git checkout -b docs/nullability-error-policy
```

Expected: `Switched to a new branch 'docs/nullability-error-policy'`.

- [ ] **Step 2: Rewrite the record's head and rules**

In `docs/project/design/MAD_ERROR_AND_NULLABILITY.md`, replace the status line with:

```markdown
**Status: policy, adopted 2026-11-29.** This record is the normative convention for
nullability and error reporting. Adoption is phased and no code change is part of the
policy itself; the order and the known violations are queued as
[`TASKS.md` §20.6](../registers/TASKS.md#206-nullability-and-error-adoption-at-the-driver-boundary).
```

Replace the existing `## 1` body with the rules, copying the text of spec §7.1–§7.8 under
these headings, in this order:

```markdown
## 1. The three outcomes
### 1.1 The `error:` parameter
### 1.2 Nullability
### 1.3 Check at the boundary, trust inside
### 1.4 Boundary input is recoverable
### 1.5 Never `@throw` the `NSError` object
### 1.6 Errors: stable domain and named codes
### 1.7 Resolving a nullability warning
```

Keep the existing §2 "Correcting the framing", §3 "Scope", §4 "Adoption order", and §6
"The immediate mechanical fixes" essentially as they are; renumber only if an existing
number would collide. The old §1.1 and §1.2 text is folded into §1.5 and §1.2.

- [ ] **Step 3: Add the measured state and the header inventory to §5**

Append to §5, after the existing violation list:

```markdown
### 5.1 The unwrapped annotated headers

Eighteen headers carry `nullable`/`_Nullable` annotations without an
`NS_ASSUME_NONNULL` region. Wrap each when its framework is adopted; the annotations
already present stay.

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
```

- [ ] **Step 4: Verify the structure**

```bash
grep -n "^## 1\. The three outcomes" docs/project/design/MAD_ERROR_AND_NULLABILITY.md
grep -n "^### 1\.7 Resolving a nullability warning" docs/project/design/MAD_ERROR_AND_NULLABILITY.md
grep -n "error:NULL" docs/project/design/MAD_ERROR_AND_NULLABILITY.md
grep -c "^- \`MAD" docs/project/design/MAD_ERROR_AND_NULLABILITY.md
```

Expected: the two headings print with line numbers; `error:NULL` prints at least once; the
count is `18`.

- [ ] **Step 5: Commit the design, plan, and record**

```bash
git add docs/superpowers/specs/2026-11-29-nullability-and-error-policy-design.md \
        docs/superpowers/plans/2026-11-29-nullability-and-error-policy.md \
        docs/project/design/MAD_ERROR_AND_NULLABILITY.md
git commit -s -m "docs(policy): state the nullability and error policy"
```

---

### Task 2: Add the agent-facing summary to `AGENTS.md`

**Files:**
- Modify: `AGENTS.md` (Code Style Guidance, after the unused-code bullets, before `## Committing`)
- Test: the grep steps below

**Interfaces:**
- Consumes: the record's §1, §1.7 (Task 1).
- Produces: a self-contained summary and the relative link
  [`docs/project/design/MAD_ERROR_AND_NULLABILITY.md`](docs/project/design/MAD_ERROR_AND_NULLABILITY.md).

- [ ] **Step 1: Insert the summary**

Insert this block immediately before `## Committing: the PR flow, and the approval gate`:

```markdown
* **Nullability and error reporting.**  Every public method states one of three outcomes: a
  programmer error (nil for a `nonnull` parameter, a bad index) raises a documented
  `NSException` at the public entry point; a recoverable failure (network, file, SQL,
  credentials, malformed input) returns `nil`/`NO` and fills `NSError **` when one was
  supplied -- `error:NULL` must work, and the return value decides success; an expected
  absence returns `nil` with no error.  Never `@throw` an `NSError`.
	* Wrap a public header in `NS_ASSUME_NONNULL_BEGIN` / `NS_ASSUME_NONNULL_END` when you
	  touch it, annotate the exceptions `nullable`, and document what nil means.  A region
	  makes every unannotated pointer nonnull; never annotate to silence a warning.
	* Check at the public boundary; internal code trusts its callers.  Do not open every
	  function with a nil guard.  `NSAssert` is for internal invariants only -- it is compiled
	  out under `NS_BLOCK_ASSERTIONS`.
	* Values read from a document, database, driver, or user are recoverable failures, not
	  exceptions; name the affected object through a documented `userInfo` key.
	* One error domain per public surface, `MAD<Area>ErrorDomain`
	  (`com.everydayapps.mad.<area>`), with named `NS_ENUM` codes starting at 1; preserve the
	  underlying error when wrapping.
	* Resolve a warning, never silence it: nil legitimate -> `nullable` and document; nil
	  impossible -> keep `nonnull` and fix the value path; nil is failure -> return `nil`/`NO`
	  and fill the error; nil is a programmer error -> enforce at the public entry.

  The full policy, the adoption order, and the known violations are in
  [`docs/project/design/MAD_ERROR_AND_NULLABILITY.md`](docs/project/design/MAD_ERROR_AND_NULLABILITY.md).
```

- [ ] **Step 2: Verify the summary is self-contained**

```bash
grep -n "error:NULL" AGENTS.md
grep -n "Resolve a warning, never silence it" AGENTS.md
grep -n "MAD_ERROR_AND_NULLABILITY.md" AGENTS.md
grep -n "NS_BLOCK_ASSERTIONS" AGENTS.md
```

Expected: each prints exactly one line.

- [ ] **Step 3: Commit**

```bash
git add AGENTS.md
git commit -s -m "docs(agents): summarize the nullability and error policy"
```

---

### Task 3: Re-status the `BUGS.md` observation

**Files:**
- Modify: `docs/project/registers/BUGS.md` (the `### Nullability and error reporting are not uniform across the program` entry, currently at line 1522)

**Interfaces:**
- Consumes: the record path and `TASKS.md` §20.6 anchor (Task 1).
- Produces: a `Status` line and a `Policy` bullet that keep the entry open, per the
  register rules.

- [ ] **Step 1: Replace the status line**

Replace `- **Status:** Observation -- recorded, not a defect.` with:

```markdown
- **Status:** Policy decided 2026-11-29 -- the convention is
  [`MAD_ERROR_AND_NULLABILITY.md`](../design/MAD_ERROR_AND_NULLABILITY.md); the tree
  remains non-uniform, and adoption is
  [`TASKS.md` §20.6](TASKS.md#206-nullability-and-error-adoption-at-the-driver-boundary).
```

- [ ] **Step 2: Append the policy bullet after the Mitigation bullet**

```markdown
- **Policy (2026-11-29):** the three outcomes, the `error:` parameter rules, boundary
  validation, and the domain/code rule are the target state.  The entry stays open until
  §20.6 completes.
```

Keep the existing What, Why, and Mitigation bullets verbatim; this is a re-status, not a
rewrite.

- [ ] **Step 3: Verify the entry and its links**

```bash
grep -n "Policy decided 2026-11-29" docs/project/registers/BUGS.md
grep -n "Policy (2026-11-29):" docs/project/registers/BUGS.md
python3 -I scripts/docs/check_links.py
```

Expected: two matching lines; `broken: 0`.

- [ ] **Step 4: Commit**

```bash
git add docs/project/registers/BUGS.md
git commit -s -m "docs(bugs): re-status the nullability entry to the policy"
```

---

### Task 4: Point `TASKS.md` §20.6 at the policy and its inventory

**Files:**
- Modify: `docs/project/registers/TASKS.md` (§20.6, currently lines 1414–1435)

**Interfaces:**
- Consumes: the record's §1 and §5.1 (Task 1).
- Produces: the §20.6 pointer sentence and a revised acceptance line naming the warning
  resolution and the 18 headers.

- [ ] **Step 1: Insert the pointer after §20.6's first paragraph**

After the paragraph ending `private methods.`, insert:

```markdown
The policy is stated in
[`MAD_ERROR_AND_NULLABILITY.md`](../design/MAD_ERROR_AND_NULLABILITY.md) §1. Before the
rest, wrap the eighteen headers that carry annotations without an `NS_ASSUME_NONNULL`
region (the list is in the record's §5.1); each is a one-line fix.
```

- [ ] **Step 2: Revise the acceptance line**

Replace the existing acceptance text with:

```markdown
**Acceptance:** every public entry point in the adopted layer declares one of the three
outcomes and matches it; the fourteen analyzer sites and the ~110
`-Wnullable-to-nonnull-conversion`/analyzer warnings each resolve to one of the four rows
in the record's §1.7; the eighteen unwrapped headers are wrapped; each changed contract
has a test; the Apple suites and `./Linux/build.sh` stay green.
```

- [ ] **Step 3: Verify**

```bash
grep -n "the ~110" docs/project/registers/TASKS.md
grep -n "eighteen headers" docs/project/registers/TASKS.md
python3 -I scripts/docs/check_links.py
```

Expected: one match each for the first two; `broken: 0`.

- [ ] **Step 4: Commit**

```bash
git add docs/project/registers/TASKS.md
git commit -s -m "docs(tasks): point 20.6 at the policy and its warning inventory"
```

---

### Task 5: Run the full local docs gate

**Files:**
- Verify only; no edits expected.

**Interfaces:**
- Consumes: all four edited files.
- Produces: the evidence that the change passes the docs checks and touches no public or
  translated document.

- [ ] **Step 1: Run the docs checkers**

```bash
python3 -I scripts/docs/check_links.py
python3 -I scripts/docs/check_translations.py --require-complete
python3 -I scripts/docs/check_site_facts.py --docs docs --repo .
```

Expected: `broken: 0`; translation parity passes; the facts/leaks check passes (the internal
trees are excluded and no public page changed).

- [ ] **Step 2: Confirm the change set**

```bash
git diff --name-only master...HEAD
```

Expected, exactly:

```text
AGENTS.md
docs/project/design/MAD_ERROR_AND_NULLABILITY.md
docs/project/registers/BUGS.md
docs/project/registers/TASKS.md
docs/superpowers/plans/2026-11-29-nullability-and-error-policy.md
docs/superpowers/specs/2026-11-29-nullability-and-error-policy-design.md
```

- [ ] **Step 3: Confirm the five Review Focus items**

```bash
grep -n "error:NULL" AGENTS.md docs/project/design/MAD_ERROR_AND_NULLABILITY.md
grep -n "unannotated pointer" docs/project/design/MAD_ERROR_AND_NULLABILITY.md
grep -n "^## 1\. The three outcomes" docs/project/design/MAD_ERROR_AND_NULLABILITY.md
git diff --name-only master...HEAD | grep -E '^(translations/|docs/(zh|ja|de|es|pt-br)/|CONTRIBUTING\.md|README\.md)' || true
```

Expected: `error:NULL` in both files; the region rule present; §1 present; the last command
prints nothing (no public or translated document touched).

- [ ] **Step 4: Stop before push**

Do not push or open a pull request until the user asks. Report the verification output and
the branch name.
