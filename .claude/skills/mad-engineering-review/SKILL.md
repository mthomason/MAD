---
name: mad-engineering-review
description: "Record material findings while already investigating assigned MAD work: triage BUGS.md, TECHNICAL_DEBT.md and DESIGN_ISSUES.md, allocate stable IDs, preserve legacy register history and report register changes in handoffs. Does not authorize remediation, redesign or unrelated investigation."
---

# Engineering records and findings

Follow root `AGENTS.md` for scope, approval, confidentiality and the definition of done; use `mad-docs` alongside this guide for documentation and register rules. This guide governs recording, not remediation.

## When to record

- While already investigating assigned work, you have standing authorization to record material findings with appropriate evidence in the engineering registers. Recording an issue **never** authorizes remediation, redesign, unrelated investigation or implementing a queued task.
- Respect narrower user restrictions. If repository edits are prohibited, return a proposed entry privately outside the repository instead of modifying the registers.
- Avoid a whole-tree scan on routine tasks. Search only the relevant sections, code paths and existing entries. There is no quota, and do not make edits solely to report a zero-finding result.
- For a substantive capability change or finding, also make the UI-coverage disposition required by `mad-ui-coverage` and `AGENTS.md`: update an existing coverage record, create one, confirm existing coverage, or explain why the operation is intentionally headless or internal.
- Protect confidential data and follow the security disclosure policy. Do not publish unreviewed sensitive findings in the public repository; report the limitation privately to the owner.

## Registers and triage

- [`BUGS.md`](../../../docs/project/registers/BUGS.md) records observed wrong or suspicious behavior. Use **Confirmed** only with reproducible proof (test, command or source-level reproducer), **Investigate** when evidence is missing and **Quirk** or **Intentional** only with a stated rationale. Partly fixed entries stay open. On a full fix, move the complete entry verbatim — including its `Now:`, test and commit evidence — to `BUGS_FIXED.md`, leaving a one-line index under the same framework heading. Track a pending PR issue as open until the target revision supports the fix; never move it to fixed because a branch claims it.
- [`TECHNICAL_DEBT.md`](../../../docs/project/registers/TECHNICAL_DEBT.md) records maintainability, resource-cost, duplication and test-divergence findings with a concrete consequence. Do not file style-only complaints.
- [`DESIGN_ISSUES.md`](../../../docs/project/registers/DESIGN_ISSUES.md) records unanswered decisions, affected contracts, options, costs and the owner. Record an approved decision only with its rationale and a link to the authoritative design; never declare an agent preference approved. The owner retains approval.
- `TASKS.md` remains the approved engineering queue. Cross-link register findings instead of copying them, and never start a task merely because a finding is recorded. Never edit `TODO.md`.
- [`UI_COVERAGE.md`](../../../docs/project/registers/UI_COVERAGE.md) records user-facing capability coverage across engine, CLI, `serve` and native surfaces; use `mad-ui-coverage` for its maintenance procedure. It is not a defect/debt/design register, and recording a coverage gap never authorizes implementation. A capability finding is recorded there (or cross-referenced to one primary register entry) and its disposition is reported.

## Structured entries

New entries use a stable unique identifier on the heading: `### BUG-001 — Short title`, `### DEBT-001 — Short title` or `### DESIGN-001 — Short title`. Allocate the next unused number for the prefix after searching existing IDs (`grep -RhoE '\b(BUG|DEBT|DESIGN)-[0-9]{3}\b' docs/project/registers | sort -u`) and run the checker; it rejects duplicate IDs across the registers. Preserve legacy headings and anchors and do not rewrite historical entries or perform a wholesale migration.

Every structured entry carries:

- **Component:** affected framework, app or shared surface.
- **Status:** one of the documented statuses for the register (`Confirmed`, `Investigate`, `Quirk`, `Intentional`; `Fixed` only in `BUGS_FIXED.md`; `Open`, `Deferred`, `Resolved`, `Closed` for debt/design as documented).
- **Where:** source path and symbol, or the affected document/tool.
- **Evidence:** or **Reproducer:** concrete proof, command, test or source walk.
- **Impact:** the consequence for users, data or maintainers.
- **Next decision / missing proof:** what is needed next, including the owner for a design decision.

Cross-link overlapping entries and name one primary entry instead of duplicating the finding. For a `Fixed`, `Resolved` or `Closed` claim include the required proof: BUG Fixed entries need **Test:** and **Commit:**; resolved debt needs **Resolution:** with a link; resolved design entries need **Decision:**, **Rationale:**, a Markdown link in **Design:** and the approving owner in **Approved by:**. Keep completed debt and design items in the concise `## Resolved` section with links.

**Archive splitting:** when a register exceeds about 1,500 lines or its resolved section exceeds 50 entries, move resolved entries verbatim to the companion archive file — `TECHNICAL_DEBT_ARCHIVE.md` for `TECHNICAL_DEBT.md` and `DESIGN_ISSUES_ARCHIVE.md` for `DESIGN_ISSUES.md` — and leave a one-line index here, including the stable ID. `BUGS.md` keeps its existing `BUGS_FIXED.md` archive policy; `TODO.md` is owner-only and never edited. The local checker recognizes either companion archive file when present, validates its structured entries with the same resolved/closed evidence rules, keeps duplicate IDs and cross-references connected to the active register, and checks its links and anchors. Documented exceptions: legacy entries without a structured ID are valid legacy text and are not schema-validated.

## Verification and handoff

Run the standard-library-only local checker after register or policy edits (it is not a CI gate or enforcement hook):

```sh
python3 -I scripts/docs/check_registers.py
python3 -I scripts/docs/check_registers_test.py
```

It checks duplicate IDs, dangling ID cross-references, invalid statuses, closed/fixed claims missing required evidence, valid legacy text, and scoped Markdown links and anchors. Report register **additions, updates, resolutions, pending decisions and any explicitly skipped recording** in the handoff, plus the UI coverage disposition (added, updated, confirmed or intentionally not applicable); zero is acceptable. `mad-pr-workflow` requires the same handoff report.

## Source anchors

- `docs/project/registers/BUGS.md` — `Status key:`
- `docs/project/registers/BUGS_FIXED.md` — `# BUGS_FIXED.md`
- `docs/project/registers/TECHNICAL_DEBT.md` — `# TECHNICAL_DEBT.md`
- `docs/project/registers/DESIGN_ISSUES.md` — `# DESIGN_ISSUES.md`
- `scripts/docs/check_registers.py` — `check_registers`
- `docs/project/registers/UI_COVERAGE.md` — `## Maintenance procedure`
- `.claude/skills/mad-ui-coverage/SKILL.md` — `## When to use`
