# STATUS.md

A short, dated snapshot of where MAD stands. It records merged facts separately from
candidates, owner decisions and proposals; it is not a task queue. `TASKS.md` is the
approved engineering queue, `BUGS.md` and `DESIGN_ISSUES.md` hold the detailed records,
`ROADMAP.md` gives order and history, and `ARCHITECTURE.md` describes the system.

**Snapshot date:** 2026-12-20. **Integrated master at this date:** `66e75c637`
(Stage 3E.3B.1 exact aggregate corrections, Stage 3E.3B.2 measured rendering
improvements, continuity orientation and PR #132 exact signed row-id corrections
merged). Stage 3E.3B.4 layout-cache changes are a review candidate
(`fix/3e3b4-layout-cache`, code commit `4ae98a70e`), not yet merged; later stages
remain unmerged until their pull requests are reviewed and merged.

## Merged facts

- **Portable document and engine.** `.mad` is a bzip2 tar container whose
  `StoreContent/store.sqlite` holds the portable definition store; materialized results
  and receipts live in separate cache publications. The Objective-C/C engine,
  drivers (SQLite, MySQL, SQL Server, PostgreSQL), exporters and the shared `mad` CLI
  build on macOS, Linux and Windows. Public stable release remains 0.8.0 (composition
  reports, engine 9.1, container 1.0, store revision 2); `Versions.yml` is authoritative.
- **Aggregate correctness.** Exact decimal SUM/AVG checks and scale-six rounding have
  merged coverage on Apple and GNUstep (BUG-061/062/063 fixes). Live-provider suites
  still skip when no server is available; those skips are not integration proof.
- **Measured rendering improvements.** Stage 3E.3B.2 merged prepared element
  frame/style definitions scoped by definition revision, page-index builder snapshots,
  UTF-16 export run appending and UIKit Viewer navigation/lifecycle measurement tests;
  deterministic outputs stayed byte-identical with reduced page-walk/export cost.
- **Continuity and candidate state.** The continuity orientation package and
  `mad-continuity` guidance are merged. The Stage 3E.3B.3 production candidate (under
  review, not merged) returns exact signed 64-bit row ids (BUG-064 fix), adds
  render-scoped prepared field metadata, reduces decimal-presentation overhead and
  records BUG-065/BUG-066 and DESIGN-013 in the registers.
- **Platforms.** UIKit Designer/Viewer, AppKit Designer/Viewer, WPF Designer/Viewer
  through the shared engine and `serve`, and the Linux/Windows headless engine and CLI
  share the engine contracts. Platform-specific UI remains in each app target.
- **Layout cache.** Published rows and receipts are authoritative. Layout pages
  (`reportIndexes` membership and `reportLayout` placements) are derived caches in
  `.madac` stores; scratch overrides keep preview and export pagination isolated. On
  merged master the on-disk layout encoding remains NSKeyedArchiver. The Stage 3E.3B.4
  candidate (`fix/3e3b4-layout-cache`, commit `4ae98a70e`) replaces it with compact
  `MADPG001` records in a versioned namespace, canonical dependency identity,
  open-vs-access validation, one offline rebuild from pinned rows or explicit failure,
  and a 64 KiB decoded-page LRU; see `docs/project/design/MAD_LAYOUT_CACHE.md`. BUG-065,
  BUG-066 and DESIGN-013 record the candidate resolution pending PR review/merge. The
  corrective pass adds a checked-in independent correctness oracle, record/store
  corruption and receipt-preservation stress tests, concurrent export/stream contract
  coverage, ASan+UBSan and TSan checks, and a corrected-head cold/warm/budget performance
  recheck matching prior candidate measurements.
- **Contracts in force.** Publication pinning, offline reads, private operation scratch,
  credential separation, exact numeric/NULL/date semantics and the shared engine
  boundaries in `AGENTS.md` apply to all interfaces.

## Candidates for upcoming work

- **Visible-page aggregate scheduler (Stage 3E.3B.4 candidate).**
  `perf/3e3b4-visible-page-scheduler` adds a bounded visible-page scheduler for the
  UIKit Viewer over shared engine seams: one active operation per session (one global
  serial worker), coalesced exact keys, latest visible page queued values, localized
  accessible pending state, stale-delivery rejection on navigation/refresh/edit/
  replacement/dismissal, visible-page key protection beyond the 64-entry cache bound,
  window-gated page-view participation, shared exporter live-layout preservation
  (`BUG-068`), and synchronous unchanged headless/print/export paths; see
  `docs/project/design/MAD_VISIBLE_PAGE_SCHEDULER.md`. Live Release simulator
  acceptance on the 331,603-row ledger and full Apple MAD tests passed on the
  corrected branch; not yet merged.
- **Cleanup reliability (Stage 3E.3B.4 candidate).** `fix/3e3b4-cleanup-reliability`
  aligns the CLI's `<sqlite3.h>` resolution with the bundled 3.53.3 header, removes
  stale `usr/lib/libsqlite3.tbd` references, makes the MADQL local-timeout interrupt
  test readiness deterministic with an independent preparation-deadline and positive
  control, and characterizes Release malformed-binding NULL substitution for owner
  review (`BUG-067`, `docs/project/design/MAD_CLEANUP_RELIABILITY.md`); not yet merged.

These are evidenced candidates, not authorization to start them:

- **SQLite ownership (3E.3C.1).** Evidence resolves bundled SQLite 3.53.3 across
  targets and records the separately loaded system library, CLI SDK-header skew, flags,
  features and handle ownership; any vendor/flag/header/linkage cleanup still needs
  owner approval.
- **Field types and storage (3E.3C.2).** Agree acquired values, explicit
  interpretation, typed comparison, cache encoding, receipt versioning and canonical
  export; preserve precision, original offsets where applicable and existing offline
  results.
- **Local organization and independent invalidation (3E.3D.1).** Separate acquisition,
  report organization, pagination and appearance dependencies so regrouping and
  display changes can reuse verified materialized fields offline when safe.
- **Sampled preview (3E.3D.2).** Offer eligible fields under explicit row/byte budgets,
  separate sample storage from verified results, and label sample counts and totals.
- **Persistent preview (3E.3D.3).** AppKit and WPF docked/separate preview without
  weakening UIKit navigation, zoom and fast mode switching; only the latest preview
  may update the screen and its data source must be labelled.
- **Expressions, layout and grid.** Typed formulas/conditional formatting (3E.3E),
  generated layouts and printable bounds (3E.4), and a bounded data grid over a
  reviewed result (3F). User-controlled MADQL exchange (3G) remains the end-to-end
  acceptance direction.
- **Layout-cache candidate review.** The Stage 3E.3B.4 assignment approved the compact
  per-page SQLite direction (DESIGN-013) and dependency identity/rebuild rules
  (BUG-065/066); the candidate PR remains subject to review and merge. The indexed-file
  and whole-report memory alternatives remain excluded.

## Owner decisions needed

- SQLite linkage and build-flag changes, if ownership evidence supports them.
- Review and merge the Stage 3E.3B.4 derived-layout candidate (DESIGN-013, BUG-065/066);
  the encoding, compatibility/rollback and 64 KiB per-cache default are recorded in
  `docs/project/design/MAD_LAYOUT_CACHE.md`.
- Field interpretation and temporal representation (DESIGN-008), group hierarchy and
  detail ordering (DESIGN-011), formula evaluation (DESIGN-004, DESIGN-007), generated
  layout overflow (DESIGN-005), selected-result grid (DESIGN-006), arrangement
  persistence (DESIGN-009), UIKit result trust (DESIGN-010), aggregate authoring
  surface (DESIGN-012) and financial decimal mappings (DESIGN-003).
- Scheduling changes for heavy first-page aggregates; any proposal must stay bounded,
  cancellable and isolated from shared renderer state.

## Proposals

- Measure and review before changing storage or scheduling. Any approved change needs
  a compatibility path for existing documents/caches and a rollback that preserves the
  prior valid publication and offline results.
- Keep one canonical shared-engine implementation per operation and keep platform
  adapters limited to genuine platform needs.

## Platform view

| Platform | Surface | Current status |
|---|---|---|
| iOS/iPadOS | UIKit Designer and Viewer, shared engine | Ordinary reporting and Viewer navigation have regressions pinned by simulator suites; native interaction evidence is still required for UI changes. |
| macOS | AppKit Designer/Viewer, native CLI, shared engine | Builds and tests with the Xcode workspace; AppKit print/export and Viewer paths share engine publication rules. |
| Windows | WPF Designer/Viewer, `.NET` client, headless engine/CLI | Engine source builds with GNUstep/Clang in isolated checkouts; live Windows UI/provider checks depend on the Windows workstation. |
| Linux | Headless engine/CLI, Docker toolchain | Source build and tests run in the pinned container; Linux suites govern headless behavior. |

## Update contract

Substantial PRs update this file and `ROADMAP.md` when they change merged facts,
candidates, owner decisions or proposals. Follow `.claude/skills/mad-continuity/SKILL.md`.
Keep this file short: detailed evidence belongs in the registers, design documents or
private review evidence, never in private paths or raw logs here. Never move approved
queue items into this file by copy; link `TASKS.md` instead. Never edit `TODO.md`.
