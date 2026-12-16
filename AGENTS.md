# _MAD_ Agent Overview

## Project Synopsis

**MAD (Mobile Analytics Document)** is an open format and embeddable engine for relational reporting: the portable `.mad` document, the Objective-C engine that refreshes and renders it, the `mad` command-line tool, and the `MAD Designer` and `MAD Viewer` apps.  Every report is a portable query graph, a materialized SQLite table, and a parametric layout; a composition report joins several reports from different databases into one document.  It provides ad hoc query, reporting, and design.  It is business intelligence (BI) software.

* **Apps:** native macOS (`AppKit`, macOS 12.0+), Windows (WPF, Windows 10 1903+), and iOS (`UIKit`, iOS 15+), in Objective-C and C.  iOS is between releases and returns in early 2027.
* **Headless engine and `mad` CLI:** Native macOS, Linux and Windows. The native macOS CLI is built with `./Mac/build.sh --cli`.  The iOS Simulator CLI (`CLI/build.sh`) remains a separate developer path with platform-specific limitations. See `docs/developers/cli.md`.
* **Composition reports:** authored in MAD Designer for macOS and Windows; the iOS app does not author compositions yet.
* **Current release:** app 0.8.0 / engine 9.1 (r5164).  `Versions.yml` is the one checked-in statement of intended versions; `scripts/dev/versions.py check` keeps other surfaces in agreement.
* **Format:** a `.mad` document is a portable, versioned SQLite store of our own inside a bzip2 tar container, cleanly separated from the materialized result table.  MIT-licensed software; the names and product artwork are excluded (see `NOTICE`).

## Project Overview

_MAD Designer_ defines a `.mad` file type.  A document's definition lives in a portable SQLite store of our own (`docs/project/design/MAD_STORE_MIGRATION.md`, `docs/project/MAD_FORMAT.md`); the MAD framework does not link Core Data — Core Data survives only to convert legacy documents, in the application target (`MADDesigner/Source/MADStoreLegacy/`).

It is BI software, and currently supports access to MySQL, SQL Server, and PostgreSQL databases.  It also uses Sqlite3 for example reports and internal data tables.

The software is designed to be extensible.  Developers should be able to do the following:

* Create frameworks which support new database types
* Create new document element types (e.g. static labels, data labels, aggregate types, and barcode labels)
* Create new document export formats (e.g. export to PDF and JSON)

## User Workflow

When a user launches the application, they are presented with a file explorer.  This can be local files, or iCloud files.

When they open a file, they are presented with a screen that has three core components on the tab bar:

* MAD Query: This is the tool for designing ad hoc queries
* MAD Designer: This is the tool for laying out the visual elements that will be shown on the report
* MAD Viewer: This is the document viewer where a user can view and refresh the report that they have designed

A user, when creating a new document, will start by pressing the plus button in the file explorer.  This with present them with options to choose a database type.  Once they choose a database type, then can enter the information to connect to the database.  Once they do this, the software attempts to connect to the database, and if it's successful, it reads the database scheme information, and creates a `.mad` document based on database schema.

A user can then open report.

Once they open the report, will only have the database schema.  In the query tab, MAD Query, they can add tables that they want to query to access.  They can add the links between the tables (e.g. left outer join or full join).  They can also add filters, groupings, and more to the query.  The software auto generates the SQL query for the database.  The user is required to understand their data, but not really know how to write SQL.

Once they are done with that, they can move to the designer tab.  In the designer tab, they can add the reporting elements.  The designer tab lays out the report with different groupings, and they choose which grouping to add the elements to.  The groups follow:

* Report Header
* Page Header
* Any query groupings
* Report Detail
* Any query grouping footers
* Page Footer
* Report Footer

The designer view is a scroll view that allows zooming.  Each of the groupings is represented as a collection view, which is on the designer scroll view.  The groupings also contain their own scroll view.  The document elements can be moved between these using touch.

Once this is complete, the user can go to the MAD Viewer screen and use the refresh button to load the report data.  The data is all read back at once, and stored in a Sqlite3 cache; this is needed to allow aggregate functions.

## Project Structure

* This is a large and complex project that currently includes a main project and thirteen (13x) frameworks.  Twelve of the thirteen are multiplatform (they build for macOS as well as iOS), and the same twelve compile headlessly on Linux and Windows; `MADExplorer` is UIKit-only.
	* `MADFoundation`: A base framework that defines classes used by all other frameworks.  This framework does not include any other frameworks, except references to `Foundation.framework` and `UIKit.framework`.  It includes important classes that can be abstracted away, such as `MADOperation` and `MADKeyChain`.
	* `MADAPI`: This framework only has a reference to `MADFoundation` and `MADCocoaExtensions`.
	* `MAD`: This framework defines `MADDatabase`, which is subclassed by custom database types (e.g. MySQL, SQL Server, or PostgreSQL).  It also defines other core types.
	* `MADCocoaExtensions`: These are some core helper classes that are used all over the project.  It's useful classes, categories, and functions that are abstracted into this framework.
	* `MADDataStructures`: This defines core data structures and algorithms. The data structures include a graph, tree, stack, and linked list.
	* `MADFileManager`: This framework includes core file management classes for file coordination, file meta data, and storage state.
	* `MADExplorer`: This framework holds some of the file explorer code.  Other code for the file explorer is in the main project.
	* `MADMySQL`: The MySQL implementation of the `MADDatabase`.
	* `MADTdsClient`: Implements `MADDatabaseSQLServer`, the SQL Server subclass of `MADDatabase`
	* `MADPostgres`: Implements `MADDatabasePostgres`, the PostgreSQL subclass of `MADDatabase` over `libpq`.
	* `MADSqlite3`: A wrapper around Sqlite3.
	* `MADTds`: A base wrapper around the freetds project.
	* `MADBarcodes`: This is used for the barcode element.  The framework is maintained, links zint 2.16.0 via the Compressor recipe, and backs the barcode element on every platform: the Apple drawing path is UIKit/AppKit, and `MADBarcode`'s encode + PNG core is UIKit-free, so the headless engine renders the same symbols.

The core iOS app is in `MADDesigner`.  Its source is in `MADDesigner/Source`, and its targets -- the iOS app itself, the native macOS app (`MAD Designer Mac`), the stand-alone viewer, and the unit and UI test bundles -- are in `MADDesigner/Targets`.

The native macOS (`AppKit`) application lives in `Mac` (`Mac/Source`, `Mac/Resources`, `Mac/Tests`, `Mac/build.sh`).  It links twelve of the thirteen frameworks compiled natively for `macosx` (`MACOSX_DEPLOYMENT_TARGET = 12.0`), provides a native `NSDocument` workflow across the `MAD Query`, `MAD Designer`, and `MAD Viewer` workspaces, and packages `MAD Designer.app`, `.zip`, and `.dmg` artifacts via `./Mac/build.sh --smoke-test --package`.  See `docs/macos.md`, `Mac/README.md`, and `docs/developers/build/macos.md`.

The native Windows application and engine live in `Windows/`: `Windows/Engine` compiles the same twelve headless frameworks with Clang against GNUstep Base and produces `mad.exe`, `Windows/App` is the WPF MAD Designer, and `Windows/Client` is the .NET acceptance client.  See `Windows/README.md` and `docs/developers/build/windows.md`.

The `mad` command-line tool's source is in `CLI/Source`. The native macOS CLI is built through `Mac/build.sh --cli`. Linux and Windows compile the shared CLI sources through their respective native build systems. `CLI/build.sh` remains the iOS Simulator developer path.  See `docs/developers/cli.md` and the platform build guides.

The codebase also includes static library build scrips in a file called `Compressor`.  This is used to build the static libraries used by the project.  This is a very important part of the project.

The codebase also includes `Linux`, the headless engine's build (`docs/developers/build/linux.md` §9): a Docker image that builds libobjc2, GNUstep and the C libraries from pinned sources, compiles all twelve headless frameworks against them, and runs their ported suites — 132 suites, 1,414 tests (`./Linux/build.sh`, see `Linux/README.md`), plus the CLI.  It proves the environment for the headless engine; nothing there ships in the app.  See `Linux/README.md`.

## Engineering priorities

MAD is a reporting engine, document format, application platform and programmable interface. Correctness, data integrity, security, maintainability and predictable behavior take priority over convenience, historical implementation choices and short-term development speed.

A reporting engine must never knowingly return an incorrect result. Reject unsupported operations, unrepresentable values and ambiguous semantics with actionable errors. Never silently approximate, truncate, substitute, discard or reinterpret data where doing so could change the meaning of a report.

Preserve SQL NULL semantics, numeric precision, source type information, date and time semantics, field identity and output ordering wherever the supported operation requires them. Explicitly document representation limits and rounding policies.

An operation that reports success must have completed its documented effects. An operation that fails after committing an effect must accurately report the committed state.

Validate requests before acquiring credentials, connecting to databases, modifying documents, publishing results or creating artifacts whenever the required validation can be performed beforehand.

## Pre-1.0 compatibility and architectural integrity

MAD is under active development. During the 0.x release series, correctness, consistency, security and architectural integrity take precedence over preserving historical command-line syntax, undocumented behavior and obsolete implementation details.

Protect user documents, report definitions, layouts, stored data and supported document migration paths. Existing documents must remain readable through appropriate compatibility or migration mechanisms. Never silently destroy or discard user work.

Preserve supported application functionality and explicitly established external integration contracts. Update first-party consumers alongside intentional interface changes.

Breaking changes to the pre-1.0 CLI are permitted when they improve the design. Document meaningful changes, update affected consumers and provide migration guidance where appropriate.

Do not introduce parallel command dispatchers, duplicate operation implementations, invocation-shape detection, legacy execution branches or compatibility-specific security exceptions solely to preserve historical CLI behavior.

Maintain one canonical implementation for each operation. Simple aliases are acceptable when they resolve unambiguously to the same implementation, validation rules, security policy and result semantics.

When replacing an implementation, migrate all meaningful behavioral guarantees and regression coverage, then remove obsolete code, obsolete tests and obsolete documentation. Do not leave a second implementation behind as a precaution.

Do not preserve known defects, incorrect results or insecure behavior because an earlier version exhibited them.

Machine-readable interfaces must be explicitly versioned. Make changes to their semantics deliberately, document them and test affected consumers.

These policies do not waive the repository's approval gate for architectural changes, removals or public interface changes.

## Shared engine and interface architecture

Business logic, query execution, document operations, credential policy, publication integrity and validation belong in the shared engine or appropriate shared service layer.

Native applications, the command-line interface, interactive shells, automation adapters and future MCP integrations should invoke the same underlying operations.

Keep interface-specific parsing, presentation and interaction separate from operation semantics.

The CLI command registry is the authoritative source of command discovery and argument semantics. Keep parsing, help, capabilities, completion, machine-readable contracts, documentation and validation consistent.

Human-readable output, JSON, NDJSON and other presentation choices must not silently change the underlying operation, credential policy, transport requirements, validation or side effects.

Do not introduce independent execution paths for different output formats, platforms or consumers unless a genuine platform requirement necessitates an adapter.

Keep non-interactive operation fully functional without a terminal, graphical session, interactive shell, MCP server or optional integration package.

Optional interfaces must remain optional. Adding an interactive or agent-facing feature must not impair unattended or minimal installations.

## Document lifecycle and ownership

Treat the saved document, editable working document, recovery snapshot and materialized result cache as distinct concepts with independent ownership and lifetimes.

The saved document represents the user's explicitly persisted work.

An editing session owns an isolated working representation. Users must be able to edit, refresh, preview and experiment with a report without implicitly overwriting its saved definition.

Opening, inspecting, validating, querying, refreshing, previewing, rendering or exporting a document must not implicitly save changes to the original document.

Save and Save As are explicit persistence operations. Future automatic saving to the original document requires an explicitly enabled user preference or an equivalent explicit application policy.

Saving must use safe replacement semantics and preserve the previous valid document when a pre-commit failure occurs. Detect conflicting external modifications before overwriting a document.

Temporary connection overrides and other session-only settings must remain transient unless the user explicitly requests their persistence. Never persist credentials in portable documents or recovery snapshots.

An unsaved working definition must be refreshable. Results produced from an unsaved or temporarily overridden definition must not be presented as verified results of a different saved definition.

A session result may become a published result only after verifying that its effective definition, source identities, parameters and other required publication identities match the intended saved state.

Closing without saving must preserve the original document.

Implement shared document lifecycle behavior in the portable engine where appropriate. Native applications own platform-specific interaction, dialogs, preferences and presentation.

## Recovery and temporary storage

Automatic recovery protects unsaved work independently of saving the original document.

Design recovery around isolated editing sessions, stable session identities, revision tracking, atomic checkpoints and explicit ownership.

Recovery must accommodate modified documents and newly created documents that have never been saved.

Keep recoverable unsaved work in appropriate durable application storage. Do not rely exclusively on purgeable caches or operating-system temporary directories for crash recovery.

Recovery must never automatically overwrite the original document.

Bound the number and size of ordinary recovery checkpoints. Avoid accumulating complete historical copies of every edit or refresh. Keep materialized query results separate from recovery snapshots unless a particular workflow explicitly requires them.

Clean up session-owned temporary files after successful completion, normal closure and explicit discard. Reconcile abandoned sessions after unexpected termination without interfering with active sessions.

Never automatically delete the only recoverable copy of unsaved user work solely because of its age. Provide an appropriate recovery or user-directed cleanup mechanism.

Every temporary file, extraction directory, cache, snapshot and staged artifact introduced by a feature must have a defined owner, lifetime, cleanup policy and failure-recovery strategy.

Do not implement automatic recovery or automatic saving as an incidental side effect of unrelated work. Follow the approved milestone scope.

## Publication and cache integrity

A published result must correspond to a coherent, identifiable execution of the intended report definition.

Validate publication metadata, generation identity, retained maps, row files and relevant source identities before presenting a result as verified.

Distinguish genuine legacy caches from damaged or incomplete modern publications. A failed modern integrity check must never silently become a successful legacy read.

Pinned reads must return the requested supported generation or fail explicitly. Never silently substitute another generation.

Readers must not combine metadata and data from different publications. Competing writers must not produce mixed or partially visible results.

Offline operations must remain offline. Cached access must not silently refresh a report, acquire credentials or contact a database.

Protect the previous valid publication during failed refreshes, cancellation, interrupted writes and storage failures.

Distinguish a successful empty result from a failed execution and from the absence of a result.

## Credentials and transport

Credentials belong outside portable reports, query programs, recovery snapshots and generated artifacts.

Apply credential authorization, endpoint verification and transport requirements consistently across supported interfaces.

Do not introduce plaintext password command-line arguments, implicit credential discovery, silent transport downgrade or legacy security exceptions.

A request for a security guarantee that the current provider, driver or platform cannot enforce must fail explicitly before the protected operation proceeds.

Treat effective trust configuration as part of the authorization decision. Portable input must not weaken trusted credential or transport policy.

Never expose secrets through logs, diagnostics, command output, machine responses, source-control artifacts or test reports.

Use isolated synthetic credentials for provider and integration testing. Do not inspect, alter or delete unrelated personal credentials.

## Testing behavioral guarantees

Test observable behavior and architectural guarantees in addition to individual implementation functions.

For affected features, cover successful operation, malformed input, boundary conditions, unsupported combinations, failure paths, cancellation, concurrent access and unintended side effects.

When practical, use deterministic fault injection to test storage, publication, provider and network failures.

Verify the actual compiled command-line interface through process tests. Validate machine-readable responses against their advertised schemas, including negative and mutation cases.

Exercise non-interactive operation with redirected and closed stdin. Verify that optional features and packages can be absent.

Preserve regression coverage when removing obsolete implementations. Replace tests that merely pin obsolete syntax with tests that protect the intended behavior of the canonical implementation.

Distinguish native source verification from tests of previously built or published assets. Identify the exact revision tested.

Report skipped, simulated, partially verified and environmentally blocked behavior accurately. Do not represent a passing smoke test as complete integration verification.
## Code Style Guidance

* This project uses tabs for spacing.
* This project uses limited comments where needed
* This project is very complex, so fixes and changes should be made stratigicly to minimize side effects.
* **Mark deliberately-unused code as unused with a clang attribute, at the declaration.**  Do
  not silence the warning away from it, and do not leave the declaration bare.
	* A file-static function nothing calls yet: `__attribute__((unused))`, as
	  `MAD/Source/MADArchiveManager.m:47` does.
	* An unused local: `__unused`, as `MADSqlite3/Source/MADDataTableFast.m:606` does.
	* A non-functional initializer on a class that must not be built that way: `NS_UNAVAILABLE`
	  in the header, as `MADFoundation/Source/MADCredential.h:20` does.
	* An unused parameter: `__unused` on the parameter itself, so the signature stays honest
	  to its caller.

  Every framework target sets `GCC_WARN_UNUSED_FUNCTION` and `GCC_WARN_UNUSED_VARIABLE` to
  `YES`.  The point of the attribute is that what the compiler still reports is genuinely
  dead code rather than something parked on purpose -- an unmarked warning means delete it.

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

## Committing: the PR flow, and the approval gate

Every commit reaches `master` through a pull request. The "Protect master"
ruleset (`25908611`, updated 2026-11-29) requires a pull request and blocks
deletion, force-pushes, and direct pushes; its required checks are **Linux
verification**, **DCO**, and **docs checks**. A ruleset matches a check's
context to its **job name**, not its workflow name, so the job names in
`.github/workflows/linux.yml`, `dco.yml`, and `docs.yml` must keep those exact
names. **macOS verification** and **Windows verification** run on every change
but are advisory until each has a consecutive green PR/master streak; see
`docs/project/registers/TASKS.md` §21.2. Never make a flaky gate required.

When the user asks to commit, push, or merge work, agents **must** follow this
exact end-to-end sequence without needing the user to spell out each step:

1. **Create and work on a feature branch off `master`** (`git checkout -b <branch-name>`).
   Never commit directly to `master`. Commit on the branch with `git commit -s`
   so every commit carries a `Signed-off-by:` trailer (the DCO check fails the
   PR on any unsigned commit; to sign an existing branch:
   `git rebase --exec 'git commit --amend --no-edit -s' <base>`).
2. **Approval gate — push nothing until it passes.** Routine work (docs,
   comments, tests, small fixes whose behaviour existing tests pin) needs no
   approval. Everything else — design or architecture, the public API, the
   document or store formats, new or removed features and dependencies,
   rewrites and renames, deletions — is described to the user and approved
   **in chat before the branch is pushed**. The repo is public: a pushed
   branch is visible to everyone.
3. **Push the branch and open the PR against `master`:**
   ```sh
   git push -u origin <branch-name>
   gh pr create --base master --head <branch-name> --title "<title>" --body "<summary>"
   ```
4. **Watch the required checks and rebase-merge once green:**
   ```sh
   gh pr checks <n> --watch
   gh pr merge <n> --rebase --delete-branch
   ```
   The `--rebase` merge keeps `master` linear, and `--delete-branch` deletes
   both the remote and local feature branch and switches the local checkout
   back to `master`.
5. **Post-merge verification on `master`:** A merged push to `master`
   automatically re-runs **Linux verification** (`linux.yml`) and re-publishes
   the `ghcr.io/mthomason/mad` container image (`publish-image.yml`, tagged
   `latest` and `<short-sha>`, `linux/amd64`). The publication is automatic and
   public; the approval gate covers it too.

## Testing

Each framework has one test target, exposed by a shared scheme of the same name. Pick an
available simulator, then run the suite against it:

	xcrun simctl list devices available

	# Use a UDID from the list above.
	xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
		-destination 'platform=iOS Simulator,id=<device-udid>' \
		-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared

Choose the destination by device id from `simctl`, not by a device name: a name is only
valid on the runtimes that contain that device, so the `name=...` form fails with exit
code 70 when the newest installed runtime does not offer it.  Every framework suite must
use the same `-derivedDataPath` -- the frameworks reference each other via
`BUILT_PRODUCTS_DIR`, so a per-suite or per-invocation path breaks the build.
`Reports-shared` is the shared path the project documents (`CONTRIBUTING.md`).

`MADMySQL`, `MADTdsClient`, and `MADPostgres` each carry a second file -- `MADMySQLLiveTests.m`,
`MADTdsClientLiveTests.m`, and `MADPostgresLiveTests.m` -- that talks to a real database server and **skips** when one is
not reachable, so the suite still passes on a machine without a server. The credentials
they expect are in `docs/project/build/DEVELOPER.md`, and each can be overridden with a `MAD_MYSQL_TEST_*`,
`MAD_TDS_TEST_*`, or `MAD_PG_TEST_*` environment variable.

`MADTds` and `Compressor` expose no shared test
scheme, so the command above does not reach them.

A change to a file the Linux build compiles (see `Linux/cmake/<Name>Sources.cmake`)
has a second gate: `./Linux/build.sh` from the repo root must stay green. The iOS
schemes remain the arbiter of Apple behaviour; the Linux suite is the arbiter of
the headless side.

## Skills

Two repository skills are checked in under `.claude/skills/`:

* `.claude/skills/mad-verify/SKILL.md` (`mad-verify`) -- routes a change to the cheapest verification that can pass or fail because of it: the Tier 0 static checks, a single-framework Apple suite, the headless compile proof, and the PR-only Linux/DCO gates.  Use it before claiming a change is complete.
* `.claude/skills/mad-headless-port/SKILL.md` (`mad-headless-port`) -- ports a new or moved Objective-C/C file into the headless engine: both source inventories, platform guards, compat shims, case-exact imports, whole-archive linkage, and test registration.  Use it when adding, moving, or deleting a source file in one of the twelve headless frameworks.

## Public vs internal

The documentation site is live at <https://docs.everydayapps.com>; GitHub Pages serves `docs/` via Jekyll (`_config.yml`, `docs/CNAME`, `docs/robots.txt`).  Jekyll publishes `docs/` except three internal trees:

* `docs/project/` -- the working records and design documents
* `docs/archive/` -- archived designs
* `docs/superpowers/` -- plans and specifications

Those trees are internal: `check_site_facts.py` asserts the built site contains none of them, and a public page must not link to them.  The documentation is six languages and 45 public documents -- 35 site pages, 10 root and folder documents, and 4 at the repository root.  Every public document has five translations: a rewrite of `README.md`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `docs/index.md`, or `docs/developers/index.md` must update the five translations in the same change, and a new public page must be translated into all five other languages at once.  The contract is `docs/project/localization/LOCALIZATION.md`.

Never edit `docs/project/registers/TODO.md`: it is the user's own wishlist (see *Tracking Files Are Maintained, Not Acted On* below).

## Pull request artifacts and engineering evidence

Use GitHub Pull Request Artifacts to preserve useful reviewer-facing engineering evidence for substantial pull requests.

Prepare publication-ready Markdown reports incrementally while implementing and verifying changes. Reuse existing summaries, test results and measurements. Avoid duplicating documentation or spending substantial time retrospectively processing raw evidence.

Depending on the scope of the change, include:

- Engineering summary and verification results.
- Architecture diagrams and representative examples.
- Before-and-after performance measurements.
- Selected screenshots and visual walkthroughs.
- Sample report previews and reproduction instructions.
- Significant review findings, corrections and remaining limitations.

Use one concise artifact for ordinary changes. Separate artifacts by subject for substantial implementations.

Use the authenticated GitHub CLI extension `gh-pr-artifact` when available. Verify the installed command syntax. Publish with an explicit full commit SHA and stable descriptive artifact names. Update existing named artifacts when appropriate. View `gh pr-artifact --help` and `gh pr-artifact publish --help` for syntax and help.

Preserve the source revision and environment associated with each measurement. Distinguish actual results, simulations, skipped tests, unsupported behavior and outstanding work.

Keep complete local engineering evidence outside the repository in the established evidence directory.

Publish only reviewed material intended for public distribution. Inspect the selected publication files and attachments. Do not recursively process unrelated evidence directories.

Documented, disposable local test fixture values may appear in reproduction instructions where appropriate. Never publish real credentials, authentication tokens, private keys, personal data, private environment details or sensitive diagnostic output.

Retain reproducible tests, sample generators and architectural decisions in the repository.

Artifact preparation should be proportional to the change. Do not rerun successful tests solely to create artifacts or modify product code solely to publish evidence.

Publish artifacts when authorized by the task. If publication is unavailable, preserve the prepared reports locally and record the reason.

## Where to start as an agent

Choose a task the way `CONTRIBUTING.md` does, cheapest first:

* **A docs correction** -- a wrong command, a stale fact, or a broken link.  Tier 0 static checks only; see `mad-verify`.
* **A test that pins a known bug** -- make the failure reproducible first, then fix it.
* **A small exporter** -- a new output format through `MADReportExporterRegistry`; the registry takes a subclass, not a fork.
* **A scoped existing-driver fix** -- a correction or small improvement in the MySQL, SQL Server, PostgreSQL, or SQLite driver.

A brand-new database driver or a new document element type is an advanced task: a driver is a framework of its own with a live server and a headless source inventory, and an element carries a layout contract and a renderer on every platform.  The driver path is walked through in `docs/tutorials/driver-authoring.md`.

The approval gate applies to all of it (see *Committing* below): design or architecture changes, the public API, the document or store formats, new or removed features and dependencies, rewrites, renames, and deletions are described to the user and approved **in chat before the branch is pushed**.

## Related Documents

The records an agent needs first; the remaining public material is linked from the developer hub, `docs/developers/index.md`, and the internal design records stay under `docs/project/` and `docs/archive/`:

* `docs/developers/index.md` -- the developer hub: the current entry points for the engine and CLI, the architecture records, and the Linux/Windows/macOS build and portability guides.
* `docs/project/registers/BUGS.md` -- the open defects and recorded quirks, grouped by framework, with `file:line` references and the tests that pin each one; fixed entries are archived in `docs/project/registers/BUGS_FIXED.md`.
* `docs/project/registers/TASKS.md` -- the engineering task queue: what is being worked, in order, with the context needed to start cold.
* `docs/project/registers/ROADMAP.md` -- the plan: which register, queue and design document gets picked up next, and in what order.
* `docs/project/MAD_FORMAT.md` -- what a `.mad` document is, and what it should be.
* `docs/developers/data-object.md` -- the data object itself: a report's definition, schema and result set as one contract, and how composition realizes it.
* `docs/developers/build/linux.md` -- compiling the headless engine on Linux: the dependency audit, GNUstep coverage, and the compile-and-call plan.
* `docs/developers/build/windows.md` -- the native Windows engine build: the pinned toolchain recipe (Clang 20.1.8, the STL gate override, the seven GNUstep revisions), the framework port and its shims, and the `Windows/Engine/build.ps1` entry point.
* `docs/project/build/DEVELOPER.md` -- test database credentials and common build commands.
* `docs/project/localization/LOCALIZATION.md` -- the documentation localization contract: the six languages, the 45 public documents that must exist in each, the naming and front-matter rules, the language switcher, the excluded internal record trees, and the validation checklist for adding the next language.

Before adding or removing a third-party library, read `docs/project/THIRD_PARTY_LICENSES.md`; `docs/project/LICENSE_COMPLIANCE_PLAN.md` records the remediation plan.

Documents live under `docs/`: the `.mad` format spec (`docs/README.md` and the numbered chapters), the tutorials (`docs/tutorials/`), the working records and design documents (`docs/project/`), and archived designs (`docs/archive/`).  Only the files GitHub and the agent tooling need stay at the repository root (`README.md`, `LICENSE`, `NOTICE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `AGENTS.md`).

## Tracking Files Are Maintained, Not Acted On

`docs/project/registers/BUGS.md` and `docs/project/registers/TASKS.md` are **records, not instructions**. An agent may -- and should --
keep them accurate: add an entry when new evidence appears, record a fix, and re-status a
task. What an agent must **not** do is start work because a file lists it. Entries there
are picked up when the user asks for that task by name or number, never on the agent's own
initiative.

`docs/project/registers/BUGS.md` is the **open** record: what is still wrong, still suspicious, or deliberately
left as it is. When a defect is fixed, the entry moves -- full text, its `Now:` line, its
test and any commit hash, verbatim -- to `docs/project/registers/BUGS_FIXED.md`, and a one-line index entry
stays under the same framework heading in `docs/project/registers/BUGS.md`, so a reference to "docs/project/registers/BUGS.md, the X
entry" still lands. The older entries under *Already fixed (for reference)* live there
too. Archiving is a move, never a rewrite. A partly fixed entry stays in `docs/project/registers/BUGS.md`
until the rest of it is closed.

`docs/project/registers/TODO.md` is the user's own wishlist and is not for agents to edit.

Every directory with an `AGENTS.md` also has a `CLAUDE.md` symlink to it, so the two names
always name the same file.

---
