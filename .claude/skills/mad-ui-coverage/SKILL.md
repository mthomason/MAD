---
name: mad-ui-coverage
description: "Inventory MAD user-facing capability coverage across engine, CLI, serve and native apps: audit platform parity, record missing, partial or unverified workflows in UI_COVERAGE.md, and keep capability additions and retirements current. Does not authorize implementation."
---

# UI capability coverage inventory

Follow root `AGENTS.md` for scope, approval, review and evidence policy; use
`mad-engineering-review` for defect/debt/design registers and `mad-docs` for
documentation rules. This guide is the single maintenance procedure for
[`UI_COVERAGE.md`](../../../docs/project/registers/UI_COVERAGE.md); other skills
reference it instead of restating it. Recording a gap never authorizes building
it, redesigning a surface or expanding the task scope.

## When to use

Use this skill for any substantive change that adds, extends, retires or
materially alters a user-facing capability, an engine operation that could have a
user-facing path, a platform-specific workflow, or a document save/reopen or
round-trip contract. Illustrative triggers: new element kind, new export format,
new command or `serve` method, new designer/viewer workflow, removal or
deprecation of an existing workflow, or a platform parity claim in docs, PRs or
commit messages.

Ask the five questions for every substantive capability change:

1. Does it introduce or extend user-facing functionality?
2. Which engine, CLI, `serve` and native surfaces expose it?
3. Is the operation usable through a legitimate, discoverable entry point?
4. Can the applicable document be saved and safely reopened with the new state?
5. Does incomplete support create a native UI coverage gap?

Then do exactly one of these and record which:

- **Update an existing coverage record** (`UI-NNN` row and, if present, its
  detailed entry) whose capability changed.
- **Create a new coverage record** for a new capability, after the collision
  check.
- **Confirm that coverage is already documented accurately** (note the reviewed
  revision in the PR/handoff if you checked it).
- **Explain why the operation is intentionally headless or internal** (for
  example a script-only build diagnostic) and needs no user-facing row.

A UI coverage gap does **not** automatically expand implementation scope. Do not
implement unrelated UI merely because an inventory entry exists. Require
evidence before claiming full platform parity; source-level presence of a model,
view class or sample document is not a complete user-accessible workflow.

## Audit method

1. Start from the real entry point on each surface: registry command specs,
   `MADCLIServe.m` method dispatch, exporter registry, menus/toolbuttons/
   view-models/controllers and storyboards/XAML.
2. Confirm the full path: engine support, interface entry point, persistence/
   round-trip, and existing behavioral evidence (named tests or recorded
   verification).
3. Search tests for each claim; distinguish **Verified** (named evidence),
   **Implemented** (source confirmed only), **Partial**, **Missing** (searched
   source/test inventory), **Intentional** (documented rationale), **Not
   applicable** (surface does not own it), **Unverified** (state the specific
   missing investigation) and **Proposed** (capability not implemented anywhere).
4. Never use a symbol that implies a test ran when only source was inspected.
   State the audit date and source revision; update the reviewed revision when
   you re-audit a row.
5. Only detailed gap entries need the extended fields (capability, purpose,
   engine support, platform coverage, entry points, missing workflows, related
   defects/design decisions, source/test references, proposed acceptance
   evidence, last reviewed). Keep matrix cells terse and link the entry.

## Register boundaries

- Observed wrong or suspicious behavior with proof → `BUGS.md`
  (`mad-engineering-review`); an existing UI that silently changes or loses
  report meaning is a defect, not just a coverage page.
- Maintenance/resource/test-divergence cost → `TECHNICAL_DEBT.md`.
- Unanswered design decisions → `DESIGN_ISSUES.md`; approved directions belong
  in the authoritative design record or design issue with rationale and owner.
- Which surfaces expose a capability and where it is missing/partial/unverified
  → `UI_COVERAGE.md`.
- Approved work queue → `TASKS.md`; sequencing → `ROADMAP.md`; never edit
  `TODO.md`.

Cross-link with one primary record for overlapping findings.

## Identifiers, retirement and resolution

- Stable IDs are `UI-NNN`. Before allocating one, run
  `grep -RhoE '\bUI-[0-9]{3}\b' docs/project/registers docs/project/design .claude | sort -u`
  and take the next unused number. Reuse the existing row for an existing
  capability; never renumber.
- Feature retirement: do not delete the row. Set `X` with a rationale or move the
  detailed entry to `## Resolved coverage` with the evidence/revision and leave
  a one-line index; keep matrix status accurate.
- When a gap closes fully, move its detailed entry to `## Resolved coverage`
  with the closing evidence and revision and leave the matrix row updated.
  Split to `UI_COVERAGE_ARCHIVE.md` under the documented thresholds.

## Verification

Run `python3 -I scripts/docs/check_registers.py`,
`python3 -I scripts/docs/check_links.py` and, when skills or routing change,
`python3 scripts/dev/check_mad_skills.py`. Report coverage additions, updates
and explicit non-changes in the handoff as `mad-engineering-review` and
`mad-pr-workflow` require. `UI_COVERAGE.md` itself is not yet schema-validated
by the register checker; proposed validation extensions are recorded in the
register for later approval.

## Evidence anchors

- `docs/project/registers/UI_COVERAGE.md` — `## Maintenance procedure`
- `docs/project/design/MAD_RESULT_INTEGRITY.md` — `## 1. D1`
- `Mac/Tests/MADMacSmokeTest.m` — `MADSmokeRefreshComposed`
- `Windows/App/Mad.Designer.Windows.Tests/CompositionAcceptanceTests.cs` — `CreateComposition_AuthorSaveReopenRefreshViewExport`
