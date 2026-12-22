# Internal project records

These are the repository's working records: defect registers, engineering
plans, build and design notes, and localization contracts. They are internal,
not part of the published site, and English-only unless a record says
otherwise.

`docs/_config.yml` excludes this whole tree, in every language. `BUGS.md` and
`BUGS_FIXED.md` are never translated. The legacy `docs/zh/project/` tree is a
frozen snapshot and is not maintained against these files.

## Start here

* [STATUS.md](STATUS.md) — dated snapshot separating merged facts, candidates, owner decisions and proposals.
* [ARCHITECTURE.md](ARCHITECTURE.md) — short map of the document, result publication, derived layout cache, platforms, extension boundaries and capability routes.
* [ENGINEERING_PRINCIPLES.md](ENGINEERING_PRINCIPLES.md) — the durable reasoning behind correctness, publication, performance, lifecycle, security and verification rules.
* [registers/ROADMAP.md](registers/ROADMAP.md) — current roadmap snapshot and preserved historical plan.
* [registers/TASKS.md](registers/TASKS.md) — the approved engineering queue.
* Root [AGENTS.md](../../AGENTS.md) — authoritative repository policy and skill routing.

Substantial PRs update `STATUS.md` and `ROADMAP.md` when facts, priorities or decisions
change; follow `.claude/skills/mad-continuity/SKILL.md`.

## Registers

* [BUGS.md](registers/BUGS.md) — the open defect, suspicious-behavior and quirk register.
* [BUGS_FIXED.md](registers/BUGS_FIXED.md) — the archive of fixed defects.
* [TECHNICAL_DEBT.md](registers/TECHNICAL_DEBT.md) — maintainability, resource-cost, duplication and test-divergence findings with concrete consequences.
* [DESIGN_ISSUES.md](registers/DESIGN_ISSUES.md) — unanswered decisions, options, costs and owners; approved decisions link the authoritative design.
* [UI_COVERAGE.md](registers/UI_COVERAGE.md) — authoritative user-facing capability coverage across engine, CLI, `serve`, native Designer/Viewer surfaces and Linux headless; maintain with `mad-ui-coverage`.
* [TASKS.md](registers/TASKS.md) — the approved engineering task queue; findings are cross-linked, not copied.
* [TODO.md](registers/TODO.md) — the author's product wishlist.
* [ROADMAP.md](registers/ROADMAP.md) — the order the tracks are picked up in.
* [CLI_STAGE1_COVERAGE.md](registers/CLI_STAGE1_COVERAGE.md) — the historical
  Stage 1 CLI coverage snapshot.
* [CLI_STAGE1_WINDOWS_HANDOFF.md](registers/CLI_STAGE1_WINDOWS_HANDOFF.md) —
  the historical Stage 1 Windows workstation handoff.
* [CLI_STAGE2_ACCEPTANCE.md](registers/CLI_STAGE2_ACCEPTANCE.md) — the Stage 2
  acceptance evidence and limits ledger.
* [FUTURE_FEATURES.md](registers/FUTURE_FEATURES.md) — the indexed register of
  vision-required features.

Structured register entries use stable `BUG-`, `DEBT-` and `DESIGN-` IDs and follow
`mad-engineering-review`; run `python3 -I scripts/docs/check_registers.py` after edits. `UI_COVERAGE.md`
records capability coverage rather than defects; maintain it with `mad-ui-coverage`.
When a debt or design register is split under the archive policy, the optional companion
files are `TECHNICAL_DEBT_ARCHIVE.md` and `DESIGN_ISSUES_ARCHIVE.md`; the checker
recognizes and validates either archive when present.

`WARNINGS_INVENTORY.md` and `WARNINGS_PLAN.md` live in `registers/` but are
gitignored local-only scratch; they are not in version control.

## Product

* [APPSTORE.md](product/APPSTORE.md) — the App Store listing text.
* [MAD_STRATEGY.md](product/MAD_STRATEGY.md) — the strategic analysis.
* [MAD_FUTURE.md](product/MAD_FUTURE.md) — the long-form vision.

## Design and history

* [MAD_SCRIPTING.md](design/MAD_SCRIPTING.md) — the Scrimpter revival analysis.
* [MAD_STORE_MIGRATION.md](design/MAD_STORE_MIGRATION.md) — the portable-store
  migration plan.
* [MAD_STORE_PHASE_C.md](design/MAD_STORE_PHASE_C.md) — the Phase C mechanism.
* [MIGRATION_KICKOFF.md](design/MIGRATION_KICKOFF.md) — the migration handoff.
* [MAD_CLI_STAGE1.md](design/MAD_CLI_STAGE1.md) — the Stage 1 CLI architecture
  and historical boundary record.
* [MAD_CLI_STAGE1_2.md](design/MAD_CLI_STAGE1_2.md) — the Stage 1.2 canonical
  CLI interface and lifecycle record.
* [MAD_DOCUMENT_LIFECYCLE.md](design/MAD_DOCUMENT_LIFECYCLE.md) — document,
  working-session, recovery and publication boundaries.
* [MAD_QUERY_COMPOSITION.md](design/MAD_QUERY_COMPOSITION.md) — the composition
  implementation plan and progress record.
* [MADQL_IMPLEMENTATION_MAP.md](design/MADQL_IMPLEMENTATION_MAP.md) — the
  current experimental MADQL implementation map and invariants for the
  forthcoming language redesign.
* [MAD_ELEMENTS_AND_EXTENSIONS.md](design/MAD_ELEMENTS_AND_EXTENSIONS.md) —
  report element and extension boundary map, verified element behavior and
  open findings.
* [MAD_LAYOUT_CACHE.md](design/MAD_LAYOUT_CACHE.md) — derived layout dependency
  identity, compact per-page record format, versioned namespace, validation,
  recovery and bounded decoded-page cache.
* [MAD_VISIBLE_PAGE_SCHEDULER.md](design/MAD_VISIBLE_PAGE_SCHEDULER.md) —
  bounded visible-page aggregate scheduling for the UIKit Viewer, shared engine
  seams and platform coverage.
* [MAD_CLEANUP_RELIABILITY.md](design/MAD_CLEANUP_RELIABILITY.md) — SQLite
  header alignment for the CLI, MADQL timeout test readiness and implemented
  fail-closed canonical binding contract (BUG-067).
* [MAD_RESULT_INTEGRITY.md](design/MAD_RESULT_INTEGRITY.md) — owner-approved
  result-integrity directions (D1–D4), R1.0 finding traceability and pending
  verification decisions (DESIGN-014–016).

## Build

* [DEVELOPER.md](build/DEVELOPER.md) — build commands and local test servers.
  It contains local test credentials; it is internal.
* `TEST-DB-INFO.md` — local test endpoint credentials; gitignored and not in
  version control.

## Localization

* [LOCALIZATION.md](localization/LOCALIZATION.md) — the documentation
  localization contract and validation checklist.
* [MAD_APP_LOCALIZATION.md](localization/MAD_APP_LOCALIZATION.md) — the
  application localization plan and completion record.

## Agents

* [MAD_DATASOURCE_AND_CONNECTION_UX.md](agents/MAD_DATASOURCE_AND_CONNECTION_UX.md)
  — an agent prompt carrying private instructions; never publish it.

## Stable anchors at this root

* [MAD_FORMAT.md](MAD_FORMAT.md) — a pointer to the public specification. It
  stays here so references to it by name keep landing.
* [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) — the licensing register.
  The root `NOTICE` links it by path; it is English-only and verbatim.
* [LICENSE_COMPLIANCE_PLAN.md](LICENSE_COMPLIANCE_PLAN.md) — the licensing
  remediation plan; English-only.

## Promoted to the public site

The following records have moved to `docs/developers/` and are translated into
the five languages. The public page is the only copy:

[MAD_CLI](../developers/cli.md), [MAD_CLI_SPEC](../developers/cli-spec.md),
[MADQL_SPEC](../developers/madql-spec.md),
[MAD_DATA_OBJECT](../developers/data-object.md),
[MAD_MULTI_SOURCE](../developers/multi-source.md), [MAD_SQL_ENTRY](../developers/sql-entry.md),
[SATELLITE_REPOS](../developers/satellites.md),
[LIBRARIES](../developers/build/libraries.md),
[MAD_LINUX](../developers/build/linux.md),
[MAD_WINDOWS](../developers/build/windows.md),
[MAD_MACOS](../developers/build/macos.md),
[MAD_PDF_LINUX](../developers/build/pdf.md),
[MADDataTable_Architecture_Report](../developers/architecture/data-table.md),
[MADModel_Layer](../developers/architecture/model-layer.md),
[MAD_ARRAY_CACHING](../developers/architecture/array-caching.md).
