# STATUS.md

A short, dated snapshot of where MAD stands. It records merged facts separately from
candidates, owner decisions and proposals; it is not a task queue. `TASKS.md` is the
approved engineering queue, `BUGS.md` and `DESIGN_ISSUES.md` hold the detailed records,
`ROADMAP.md` gives order and history, and `ARCHITECTURE.md` describes the system.

**Snapshot date:** 2026-12-21. **Integrated master at this date:** `74f93529d`
(Stage 3E.3B.1 exact aggregate corrections, Stage 3E.3B.2 measured rendering
improvements, continuity orientation, PR #132 row-id/type/rendering corrections,
PR #134 cleanup reliability, PR #133 derived layout cache, PR #136 fail-closed
canonical binding, PR #135 visible-page aggregate scheduler and PR #137 immutable
MADQL bound statements merged).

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
- **Continuity and row-id corrections.** The continuity orientation package and
  `mad-continuity` guidance are merged. Stage 3E.3B.3 production changes merged in
  PR #132 at master `66e75c637`: exact signed 64-bit row ids in `MADDataTableFast`
  reads (BUG-064, moved to `BUGS_FIXED.md`), render-scoped prepared field metadata and
  direct scaled-decimal presentation with cached format properties.
- **Cleanup reliability and canonical binding.** PR #134 merged at master
  `b04ccd3aa`: CLI SQLite header alignment with bundled 3.53.3, removal of stale
  `libsqlite3.tbd` references, deterministic MADQL timeout-test readiness with
  independent preparation-deadline coverage, and the BUG-067 malformed-binding
  characterization. PR #136 merged at master `9cab00657` (fix commit `e199b961d`):
  malformed datatype/value pairings are refused in Debug and Release with a
  payload-free `MADDatabaseDataBindingErrorMalformedValuePairing` (code 9) before
  any SQLite bind call, decoded binding archives are revalidated, binary placeholder
  counts are checked and failed bulk statements clear bindings; legitimate values
  and genuine SQL NULL remain unchanged. BUG-067 is fixed and moved to
  `BUGS_FIXED.md` (`docs/project/design/MAD_CLEANUP_RELIABILITY.md`).
- **Visible-page aggregate scheduler.** PR #135 merged at master `e53dd9c02`
  (fix commit `75ffc2d6c`): the bounded UIKit Viewer scheduler adds one active
  operation per session over a global serial worker, coalesced exact keys, latest
  visible-page queued values, localized accessible pending state, stale-delivery
  rejection, visible-page key protection beyond the 64-entry cache bound,
  window-gated page-view participation, shared-exporter live-layout preservation
  and synchronous unchanged headless/print/export paths. BUG-068 is fixed and moved
  to `BUGS_FIXED.md`; DEBT-015 remains open for the measured serial-worker
  head-of-line blocking and obsolete worker computation
  (`docs/project/design/MAD_VISIBLE_PAGE_SCHEDULER.md`).
- **MADQL execution isolation and cancellation groundwork.** PR #137 merged at
  master `74f93529d` (implementation `d5fca42b5`): `MADQLBoundStatement` and its
  nested bound objects are immutable snapshots; runtime column kinds/scales are
  execution-local (`_resolvedColumnsByNodeID`); authoring stable-ID adoption clones
  and remaps the bound graph; document persistence maps authoritative bound node
  IDs. Sequential heterogeneous reuse, deep bound-graph immutability,
  compound/composition, shared-statement concurrent execution and authoring
  round-trip coverage merged across Apple/Linux/Windows; `BUG-069` is fixed and
  moved to `BUGS_FIXED.md`. Its sanitizer review recorded pre-existing `BUG-070`
  (cooperative cancellation flag data race), `BUG-071` (GNUstep libobjc2
  `@synchronized` lazy initialization) and `BUG-072` (test deadline/probe
  synchronization); none is part of PR #137.
- **Platforms.** UIKit Designer/Viewer, AppKit Designer/Viewer, WPF Designer/Viewer
  through the shared engine and `serve`, and the Linux/Windows headless engine and CLI
  share the engine contracts. Platform-specific UI remains in each app target.
- **Layout cache.** Published rows and receipts are authoritative. Layout pages
  (`reportIndexes` membership and `reportLayout` placements) are derived caches in
  versioned `.madac` stores with a canonical dependency identity, compact validated
  `MADPG001` records, open-vs-access validation, one offline rebuild from pinned rows
  or explicit failure, and a 64 KiB decoded-page LRU; scratch overrides keep preview
  and export pagination isolated. Merged in PR #133 at master `0868ba04f`; DESIGN-013
  is resolved and BUG-065/BUG-066 are fixed and moved to `BUGS_FIXED.md`. The corrected
  head includes the checked-in independent correctness oracle, record/store corruption
  and receipt-preservation stress tests, concurrent export/stream contract coverage,
  ASan+UBSan and TSan checks, and the cold/warm/budget performance recheck; see
  `docs/project/design/MAD_LAYOUT_CACHE.md`.
- **Contracts in force.** Publication pinning, offline reads, private operation scratch,
  credential separation, exact numeric/NULL/date semantics and the shared engine
  boundaries in `AGENTS.md` apply to all interfaces.

## Candidates for upcoming work

- **Cooperative cancellation and test synchronization (Stage 3E.3B.6 candidate).**
  `fix/3e3b6-cancellation-synchronization` addresses `BUG-070` and `BUG-072`:
  `MADQLExecutionOptions` cooperative cancellation becomes a C11 `stdatomic`
  release/acquire latch; the executor's production/test deadline is an
  `_Atomic NSTimeInterval` with relaxed access; `MADQLTestProbeCanceller` publishes
  observed and completion state under an `NSCondition` and waits deterministically
  instead of polling. Cross-platform regression and concurrency tests cover
  initially uncancelled and repeated cancellation, concurrent readers/requesters,
  independent options, cancellation across shared immutable bound statements,
  near-completion cancellation, cancellation-vs-timeout precedence, workspace
  cleanup and probe completion synchronization. TSan baseline reports 2 Group B, 3
  Group C and 1 Group D warnings; the candidate reports none (remaining warnings
  are pre-existing Groups A/E/F). `BUG-070` and `BUG-072` remain open pending
  independent review/merge; `BUG-071` remains open as a runtime/toolchain finding.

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

## Owner decisions needed

- SQLite linkage and build-flag changes, if ownership evidence supports them.
- Field interpretation and temporal representation (DESIGN-008), group hierarchy and
  detail ordering (DESIGN-011), formula evaluation (DESIGN-004, DESIGN-007), generated
  layout overflow (DESIGN-005), selected-result grid (DESIGN-006), arrangement
  persistence (DESIGN-009), UIKit result trust (DESIGN-010), aggregate authoring
  surface (DESIGN-012) and financial decimal mappings (DESIGN-003).
- Review and merge the Stage 3E.3B.6 cooperative-cancellation and test-synchronization
  candidate (`fix/3e3b6-cancellation-synchronization`, `BUG-070`, `BUG-072`); preserve
  idempotent monotonic cancellation, cancellation-over-timeout precedence and
  deterministic timeout/probe test behavior.
- Decide whether to update or pin GNUstep libobjc2 so `@synchronized` initializes its
  hidden-class mutex before publishing it (`BUG-071`); no runtime remediation is included
  in the candidate.
- Decide whether to add safe in-flight cancellation and/or prioritization for the
  merged visible-page scheduler (`DEBT-015`); any scheduling change must stay
  bounded, cancellable and isolated from shared renderer state.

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
