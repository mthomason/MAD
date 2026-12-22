# MAD project map

On-demand orientation derived from the previous root `AGENTS.md`. Check source inventories, nested instructions and current design documents for exact implementation details; this map is not a separate policy or a release-status record.

## Product and workflow

MAD Designer creates portable `.mad` documents: a versioned SQLite definition store within a bzip2 tar container, separate from materialized results. Core Data survives only for legacy conversion in `MADDesigner/Source/MADStoreLegacy/`, not in the MAD framework. Composition joins reports from different sources and is authored in macOS and Windows Designer; the iOS app does not author compositions. `docs/project/registers/UI_COVERAGE.md` is the authoritative capability coverage inventory per surface; verify it rather than assuming parity.

The original application workflow starts from a local/iCloud file explorer (platform-dependent), creates a report by selecting a provider, connecting and discovering its schema, then exposes three workspaces:

- MAD Query: build queries from tables, joins, filters and groupings, generating provider SQL without requiring users to write it.
- MAD Designer: layout report elements in Report Header, Page Header, query group headers, Report Detail, query group footers, Page Footer and Report Footer. The UIKit designer uses zoomable scrolling and collection views with movable elements; consult platform-specific UI sources before assuming identical desktop behavior.
- MAD Viewer: refresh and view the report using materialized SQLite data, including aggregate calculations. The document lifecycle and cache publication guarantees in root `AGENTS.md` govern all interfaces.

## Source map

The same portable Objective-C/C framework source is compiled on Apple and headless Linux/Windows; the UIKit-only `MADExplorer` is excluded. Current inventory details and portability steps live in `mad-headless-port`.

| Framework | Role |
|---|---|
| `MADFoundation` | Core abstractions such as `MADOperation`, `MADKeyChain`; platform-specific dependencies are isolated. |
| `MADAPI` | `MADDatabase` base class and API abstractions over `MADFoundation` and `MADCocoaExtensions`. |
| `MAD` | Core types and query/report engine. |
| `MADCocoaExtensions` | Shared helper classes, categories, functions. |
| `MADDataStructures` | Graph, tree, stack, linked list and algorithms. |
| `MADFileManager` | File coordination, metadata and storage state. |
| `MADExplorer` | UIKit file explorer components; remaining UI in application targets. |
| `MADMySQL` | MySQL `MADDatabase` implementation. |
| `MADTdsClient` | `MADDatabaseSQLServer` implementation. |
| `MADPostgres` | `MADDatabasePostgres` over libpq. |
| `MADSqlite3` | SQLite wrapper. |
| `MADTds` | FreeTDS base wrapper. |
| `MADBarcodes` | Barcode elements via zint (`Compressor` recipe); UIKit/AppKit drawing and UIKit-free `MADBarcode` encoding/PNG core. |

| Entry point | Details |
|---|---|
| `MADDesigner/Source`, `MADDesigner/Targets` | iOS app, Apple application/viewer and unit/UI test targets; consult current Xcode workspace and schemes. |
| `Mac/Source`, `Mac/Resources`, `Mac/Tests` | Native AppKit/NSDocument app, query/designer/viewer. `./Mac/build.sh --cli` builds native CLI; `./Mac/build.sh --smoke-test --package` packages app/zip/dmg. See `docs/macos.md`, `Mac/README.md`, `docs/developers/build/macos.md`. |
| `Windows/Engine`, `Windows/App`, `Windows/Client` | GNUstep Base/Clang portable engine and `mad.exe`, WPF Designer, .NET acceptance client. See `Windows/README.md`, `docs/developers/build/windows.md`. |
| `CLI/Source`, `CLI/build.sh` | Shared CLI implementation; `CLI/build.sh` is the iOS Simulator developer path, not the native macOS CLI. See `docs/developers/cli.md`. |
| `Linux/` | Docker-based headless build of pinned libobjc2, GNUstep and C dependencies; builds portable frameworks, tests and CLI. See `Linux/README.md`, `docs/developers/build/linux.md`. |
| `Compressor/` | Critical static dependency build recipes; verify consuming targets when changing dependencies. |

Verify deployment targets and current platform support against source/build guides instead of historical release dates or framework/test counts.

## Development and verification references

- `CONTRIBUTING.md`: task selection, coding and contribution workflow. Start with scoped fixes, reproducible tests or docs. New drivers/elements are advanced tasks requiring approval, portability and behavior contracts. Exporters extend `MADReportExporterRegistry` using subclasses; driver authoring: `docs/tutorials/driver-authoring.md`.
- `mad-verify`: test tiers and source-vs-prebuilt verification. Use available simulator UDIDs and shared DerivedData per build/worktree. `MADTds` and `Compressor` have no shared framework test scheme; use their appropriate verification paths.
- `docs/project/build/DEVELOPER.md`: build matrix and test database configuration. `MADMySQLLiveTests.m`, `MADTdsClientLiveTests.m`, `MADPostgresLiveTests.m` can skip if servers are unreachable; use isolated synthetic credentials through the `MAD_MYSQL_TEST_*`, `MAD_TDS_TEST_*`, `MAD_PG_TEST_*` environment variables as applicable. Do not publish credentials or mistake skips for integration verification.
- `docs/developers/index.md`: developer hub; `docs/developers/data-object.md`: report definition/schema/results and composition contract.
- `docs/project/MAD_FORMAT.md`, `docs/project/design/MAD_STORE_MIGRATION.md`, `docs/README.md` and numbered format chapters: format and migration contracts.
- `docs/project/design/MAD_LAYOUT_CACHE.md`: derived layout dependency identity, `MADPG001` record format, versioned `.madac` namespace, validation/recovery and decoded-page LRU (DESIGN-013, BUG-065, BUG-066).
- `docs/project/design/MAD_VISIBLE_PAGE_SCHEDULER.md`: visible-page aggregate scheduling ownership, pending presentation, cancellation and platform coverage.
- `docs/project/design/MAD_CLEANUP_RELIABILITY.md`: CLI SQLite header alignment, MADQL timeout test readiness and implemented fail-closed canonical binding contract (BUG-067, branch `fix/3e3b4-bug067`).
- `docs/project/design/MAD_ERROR_AND_NULLABILITY.md`: full error and nullability policy, adoption order and known violations.
- `docs/project/README.md` is the project-record entry point; `STATUS.md`, `ARCHITECTURE.md` and `ENGINEERING_PRINCIPLES.md` orient a new reader, and `mad-continuity` governs keeping them and `ROADMAP.md` current for substantial PRs.
- `docs/project/registers/BUGS.md`, `BUGS_FIXED.md`, `TECHNICAL_DEBT.md`, `DESIGN_ISSUES.md`, `TASKS.md`, `ROADMAP.md`: engineering records, not autonomous instructions; record and triage them with `mad-engineering-review` and verify with `python3 -I scripts/docs/check_registers.py`. `TODO.md` is user-owned and never edited by agents.
- `docs/project/registers/UI_COVERAGE.md`: authoritative user-facing capability coverage across shared engine, CLI, `serve`, iOS/macOS/Windows Designer and Viewer, and Linux headless; maintain with `mad-ui-coverage`.
- `docs/project/design/MAD_RESULT_INTEGRITY.md`: approved result-integrity directions (D1–D4), R1.0 finding traceability (`BUG-073`–`BUG-080`) and pending verification decisions (`DESIGN-014`–`DESIGN-016`).
- `docs/project/localization/LOCALIZATION.md`: authoritative translation and site requirements.
- `docs/project/THIRD_PARTY_LICENSES.md`, `docs/project/LICENSE_COMPLIANCE_PLAN.md`: required reading before dependency changes.
- `Versions.yml`, `scripts/dev/versions.py check`: intended versions and consistency verification.
