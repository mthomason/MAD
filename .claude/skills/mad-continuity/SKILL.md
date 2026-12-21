---
name: mad-continuity
description: "Keep project orientation and roadmap current at the end of substantial MAD work. Use when a merged or review-ready change alters platform status, architecture, priorities, known candidates, owner decisions or proposals, or when handing work to the next agent."
---

# MAD continuity

Follow root `AGENTS.md`; this guide is a reminder to keep the repository's orientation
current, not permission to start queued work or relax verification. Routine small fixes
need no roadmap edit; substantial PRs update the authoritative records before review.

## What to update

At the end of substantial work, compare the change with the current snapshot:

1. Update [STATUS.md](../../../docs/project/STATUS.md) when merged facts, candidates,
   owner decisions, proposals or platform status change. Keep it short and dated;
   separate merged facts from candidates, owner decisions and proposals. Do not claim
   unmerged work as integrated.
   Keep approved directions distinct from pending implementation decisions (for
   example the result-integrity directions in `MAD_RESULT_INTEGRITY.md`).
2. Update [ROADMAP.md](../../../docs/project/registers/ROADMAP.md) when order, active
   tracks, retained routes or platform coverage change. Preserve useful history and
   existing anchors; append or replace only what changed, and never rewrite historical
   evidence to make an outcome look better.
3. Update [ARCHITECTURE.md](../../../docs/project/ARCHITECTURE.md) or
   [ENGINEERING_PRINCIPLES.md](../../../docs/project/ENGINEERING_PRINCIPLES.md) only
   when the system map, capability route or durable principles actually changed.
4. Keep [README.md](../../../docs/project/README.md) as the single navigation entry,
   and keep `.claude/skills/mad-docs/references/project-map.md` consistent when source
   locations or platform entry points move.
5. Record detailed findings or decisions in the appropriate register with
   `mad-engineering-review`. Link entries instead of copying detail. Keep `TASKS.md`
   as the approved queue; never edit `TODO.md`.
6. Update [UI_COVERAGE.md](../../../docs/project/registers/UI_COVERAGE.md) with
   `mad-ui-coverage` when a capability, platform workflow, save/reopen contract or
   parity claim changes; record additions, updates, confirmations or an intentional
   headless explanation in the handoff.

## Constraints

- Cover all four platforms when status changes: iOS/iPadOS UIKit, macOS AppKit,
  Windows WPF/.NET and headless, and Linux headless/CLI.
- Retain the route back to field types, driver fixes, independent invalidation, local
  grouping, sampled preview, MADQL, expressions and the data grid in STATUS/ARCHITECTURE
  or ROADMAP links.
- Never put private paths, credentials, raw logs, screenshots or large evidence in
  tracked docs. Keep stage-specific detail in its existing design document or private
  review package; do not create duplicate stage documents.
- If a claim depends on tests or measurements, state the scope and date or link the
  register entry; do not infer unverified platform behavior.

## Verification

Run the Tier 0 documentation checks from `mad-verify`, including
`python3 scripts/dev/check_mad_skills.py` when skills or routing change, and
`python3 -I scripts/docs/check_registers.py` after register edits. Check that relative
links resolve and that a fresh reader can start at `docs/project/README.md` → `STATUS.md`
→ `ROADMAP.md` without private context.

## Anchors

- `docs/project/README.md` — `## Start here`
- `docs/project/STATUS.md` — `## Update contract`
- `docs/project/ARCHITECTURE.md` — `## Capability route`
- `docs/project/ENGINEERING_PRINCIPLES.md` — `Correctness and data integrity beat speed and convenience.`
- `docs/project/registers/ROADMAP.md` — `## Current roadmap (2026-12-20)`
- `docs/project/registers/UI_COVERAGE.md` — `## Maintenance procedure`
