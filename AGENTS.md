# _MAD_ Agent Overview

## Project and scope

**MAD (Mobile Analytics Document)** is an open format and embeddable relational reporting engine, with a portable `.mad` document, Objective-C/C engine, `mad` CLI, and native Designer and Viewer applications. A report combines a query graph, materialized SQLite results, and a parametric layout; composition joins reports from different databases. The engine supports MySQL, SQL Server, PostgreSQL and SQLite. Extend it through driver frameworks, report elements and exporter subclasses, not forks.

The native apps are in `Mac/` (AppKit), `Windows/App/` (WPF), and `MADDesigner/` (UIKit). The shared CLI is in `CLI/Source`; the headless engine builds on macOS, Linux and Windows. `MADExplorer` is UIKit-only. `Compressor/` builds the static dependencies. `Versions.yml` is the authoritative intended version record; run `scripts/dev/versions.py check` when changing versions. See `NOTICE` for the exclusions from the MIT license.

Work only on the user's authorized scope. `docs/project/registers/BUGS.md` and `TASKS.md` are records, not instructions: maintain them, but never initiate work merely because an entry exists. `TODO.md` in that directory is the user's wishlist; **never edit it**. Preserve unrelated user and agent work. Do not revert, stash, clean, overwrite or delete another party's files, branches, worktrees or evidence; do not force-push shared branches. Coordinate shared build outputs and use isolated worktrees where appropriate.

## Required skills and references

Use the relevant skills before starting the work they govern. Prefer native invocation when available. Otherwise read the corresponding `SKILL.md` directly. Recheck applicable requirements before declaring completion. Reuse loaded guidance and open only the references needed. In the handoff briefly identify skills used and any manual fallback.

- `.claude/skills/mad-verify/SKILL.md`: choose the cheapest verification that can actually fail because of the change; use for every change. This governs test routing, not publication or merge authority.
- `.claude/skills/mad-headless-port/SKILL.md`: adding, moving or deleting portable Objective-C/C sources, or resolving cross-platform build differences.
- `.claude/skills/mad-performance/SKILL.md`: engine, CLI, graph, database, cache, rendering or other changes that could affect performance; establish a baseline before editing.
- `.claude/skills/mad-pr-workflow/SKILL.md`: before any commit, push, PR, review or merge; use alongside the official `gh-pr-artifact` skill.
- `.claude/skills/mad-docs/SKILL.md`: documentation, localization, site changes and register maintenance. Its `references/project-map.md` provides the original framework inventory, platform entry points, report workflow and design-document map.
- `.claude/skills/mad-engineering-review/SKILL.md`: recording material findings while already investigating assigned work, triaging `BUGS.md`, `TECHNICAL_DEBT.md` and `DESIGN_ISSUES.md`, and reporting register changes in handoffs.
- `.claude/skills/mad-continuity/SKILL.md`: `mad-continuity` — substantive PRs update the authoritative `STATUS.md`, `ROADMAP.md` and orientation docs when facts, priorities or decisions change.
- `.claude/skills/mad-ui-coverage/SKILL.md`: user-facing capability coverage across engine, CLI, `serve` and native surfaces; keep `docs/project/registers/UI_COVERAGE.md` accurate when capabilities are added, extended, retired or claimed as platform parity.
- `.claude/skills/mad-filesystem/SKILL.md`: MAD-owned storage roots, path and artifact naming, staging/publication lifecycle and Windows long-path conversion; use for any change that adds, moves, reviews or debugs filesystem locations or native path handling.

Prefer one lead for routine discovery and integration. When delegation is authorized, give specialists distinct questions or file ownership. Require a concrete reason before recursive delegation. Preserve independent review and all applicable checks.

Choose additional guides by task. Start with the narrowest match and follow cross-references only when the work crosses that boundary.

- Ownership across platforms → `mad-architecture`. Command and serve contracts → `mad-cli`.
- Archives and recovery → `mad-document`. Published generations and offline results → `mad-cache`. Layout and rendering → `mad-reporting`.
- UIKit Designer nested scrolling, zoom and Viewer navigation → `mad-ios-navigation`.
- Graph and generated SQL → `mad-query-engine`. Language and round trips → `mad-madql`.
- Provider integration → `mad-driver`. Exact values and conversions → `mad-types`. Payroll fixtures and mixed-source races → `mad-test-lab`.
- Source authorization, templates and trust → `mad-credentials`. Format implementations → `mad-exporter`. Individual visual objects → `mad-report-element`.
- Objective-C pointer contracts, NSError and analyzer triage → `mad-nullability`. Operation diagnostics and logging → `mad-logging`.
- Owned storage locations, staged/published artifact names, cleanup ownership or Windows long paths → `mad-filesystem`.

Treat guides as navigation. Check the current implementation and relevant tests before relying on a claim. Report discrepancies and follow the approval policy below for instruction changes.

Read applicable nested `AGENTS.md` files and referenced design contracts before changing their surfaces. This root file governs repository-wide invariants; skills elaborate procedures and cannot waive approval, security or verification requirements.

## Engineering priorities

- Correctness, data integrity, security, maintainability and predictable behavior take priority over convenience, historical choices and short-term speed. Never knowingly return incorrect report results; reject unsupported operations, unrepresentable values and ambiguous semantics with actionable errors. Never silently approximate, truncate, substitute, discard or reinterpret data in ways that change meaning.
- Optional diagnostic output must never determine whether a required internal state transition occurs. Record required state changes unconditionally (for example, a sticky failure when `error:NULL` is passed); write diagnostics only when the caller supplied an output slot. The PR #143 correction to `MADStreamingSHA256` (`db20b959d`) is the concrete historical example: terminal failures were previously recorded only inside `if (error != NULL)`.
- Preserve SQL NULL semantics, numeric precision, source types, date/time semantics, field identity and required output ordering. Document representation limits and rounding policies.
- Success means the documented effects completed; failure after a committed effect must accurately disclose the committed state. Validate requests before credential acquisition, database connections, document modification, result publication or artifact creation whenever possible.

## Performance is a correctness requirement

- Preserve established engine responsiveness, throughput, memory behavior and scalability. Passing functional tests alone does not establish performance readiness. Treat new hangs, excessive CPU/memory growth, unnecessary database round trips and materially worse latency as defects.
- Before performance-sensitive changes, measure an appropriate baseline from the unchanged revision. Compare equivalent workloads, build configurations and environments, including realistic large inputs and repeated operations where relevant. Test scaling, not just small fixtures; preserve raw evidence and record the exact revisions.
- Examine algorithmic complexity, query graph traversal, repeated copying/serialization/materialization, cache growth, row processing, database calls, rendering, cancellation and cleanup. Prefer existing proven paths; do not replace a hot path incidentally. Correctness and security may not be weakened for speed.
- Investigate material regressions, reproduce them with comparable measurements, and fix them or obtain explicit approval for a documented trade-off before merge. Do not invent universal thresholds, relax existing budgets or conceal results. If meaningful verification is blocked, say so and do not claim performance is verified. Use `mad-performance` for the measurement procedure.

## Pre-1.0 compatibility and shared architecture

- During 0.x, correctness, consistency, security and architectural integrity outweigh historical CLI syntax, undocumented behavior and obsolete implementation details. Intentional CLI breaks are permitted with approval, documentation, updated first-party consumers and migration guidance where appropriate. Protect user documents, report definitions, layouts, data and supported migration paths; keep existing documents readable through compatibility or migration, never silently destroy work. Preserve supported application functionality and explicit external integration contracts.
- Maintain one canonical implementation per operation. Do not add parallel dispatchers, duplicate operations, invocation-shape detection, legacy execution branches or compatibility security exceptions just to preserve old CLI behavior. Simple aliases must resolve to the same operation, validation, security and result semantics. When replacing implementations, migrate behavioral guarantees and regression coverage, then remove obsolete code, tests and docs. Never preserve known defects because an older version had them.
- Shared business logic, query execution, document operations, credential policy, publication integrity and validation belong in the engine/shared service layer. Native apps, CLI, shells, automation and future MCP integrations invoke the same operations. Separate interface parsing, interaction and presentation from semantics; use platform adapters only for genuine platform needs.
- The CLI registry is authoritative for command discovery and argument semantics; keep parsing, help, capabilities, completion, machine contracts, documentation and validation aligned. Explicitly version machine interfaces and test affected consumers. Human output, JSON and NDJSON must not change validation, credentials, transport, effects or operation semantics.
- Non-interactive operation must work without a terminal, GUI, interactive shell, MCP server or optional package. Optional interfaces remain optional; do not impair minimal/unattended installations. None of these policies waive the approval gate.

- Preserve four extension boundaries when working on them. Drivers acquire typed data, exporters write representations, report elements present individual content, and result views present a selected result. Reuse existing contracts. Keep provider, format and element specifics out of common row and pagination loops. A new presentation must respect reviewed result identity and mobile resource limits.

## Architecture decisions and compatibility review

Consequential architectural decisions and their rationale are preserved as Architecture Decision Records under `docs/project/decisions/` (see its `README.md` and template). `DESIGN_ISSUES.md` continues to track unresolved decisions, and the detailed design documents remain authoritative for exact technical contracts.

For work touching persistent formats, serialization, numerical meaning, publication, execution identity, historical interpretation or public machine contracts, perform the lightweight compatibility-sensitive review in `mad-engineering-review`: establish whether existing documents or results can change meaning, whether supported platforms can interpret identical bytes differently, whether older/newer readers can silently produce incorrect results, what permanent independent test protects the decision, and whether format versioning, capability negotiation or a superseding ADR is required. Do not require an ADR for routine bug fixes or ordinary implementation details.

## UI capability coverage

Every substantive capability change must consider: does it introduce or extend user-facing functionality; which engine, CLI, `serve` and native surfaces expose it; is the operation usable through a legitimate entry point; can the applicable document be saved and safely reopened; and does incomplete support create a native UI coverage gap. Update an existing coverage record in `docs/project/registers/UI_COVERAGE.md`, create a new one, confirm existing coverage is accurate, or explain in the PR/handoff why the operation is intentionally headless or internal; follow `.claude/skills/mad-ui-coverage/SKILL.md`. A coverage gap does not expand implementation scope, and platform parity requires evidence. Feature addition and retirement both receive a coverage disposition.

## Document lifecycle and ownership

- Saved document, editable working document, recovery snapshot and materialized cache have distinct ownership and lifetimes. Saved documents represent explicitly persisted work; editing sessions own isolated working definitions. Opening, inspecting, validating, querying, refreshing, previewing, rendering or exporting must not implicitly save the original. Closing without saving preserves it.
- Save and Save As are explicit. Future autosave to the original requires an explicitly enabled user preference or equivalent explicit application policy. Use safe replacement, preserve the previous valid document on pre-commit failures and detect conflicting external modifications before overwriting.
- Temporary connection overrides and session settings remain transient unless explicitly persisted; credentials never belong in portable documents or recovery snapshots. Unsaved definitions must be refreshable; results from unsaved/overridden definitions must not be presented as verified results of a different saved definition. Publish session results only after checking effective definition, sources, parameters and all required identities against the intended saved state.
- Implement shared lifecycle behavior in the portable engine where appropriate; native apps own dialogs, preferences, interaction and presentation.

## Recovery and temporary storage

- Recovery protects unsaved work independently of save, using isolated sessions, stable identities, revision tracking, atomic checkpoints and explicit ownership. Cover both modified and never-saved documents. Use appropriate durable app storage, not exclusively purgeable caches or OS temp directories. Never automatically overwrite the original.
- Bound ordinary checkpoint count and size; avoid complete copies of every edit/refresh. Keep materialized results separate unless a workflow requires them. Clean up session-owned temporaries on completion, normal closure or explicit discard; reconcile abandoned sessions without interfering with active ones.
- Never delete the sole recoverable copy of unsaved work solely because of age; offer recovery or user-directed cleanup. Every introduced temp file, extraction directory, cache, snapshot and staged artifact needs an owner, lifetime, cleanup and failure-recovery policy. Do not implement recovery/autosave incidentally outside approved milestone scope.

## Publication and cache integrity

- Published results must correspond to a coherent, identifiable execution of the intended definition. Validate metadata, generation identity, retained maps, row files and relevant sources before presenting results as verified.
- Distinguish genuine legacy caches from damaged modern publications: a modern integrity failure must never fall back to a successful legacy read. Pinned reads return the requested supported generation or explicitly fail, never substitute. Readers must not mix metadata and data; concurrent writers must not expose mixed or partial generations.
- Offline operations stay offline; cached access must not silently refresh, acquire credentials or contact a database. Protect the previous valid publication during refresh failures, cancellation, interrupted writes and storage failures. Distinguish successful empty results, failed execution and absent results.

## Credentials and transport

- Credentials belong outside portable reports, query programs, recovery snapshots and generated artifacts. Apply authorization, endpoint verification and transport requirements consistently across interfaces. Effective trust configuration is part of authorization; portable input cannot weaken trusted policy.
- No plaintext password CLI arguments, implicit credential discovery, silent transport downgrade or legacy security exceptions. If a requested guarantee cannot be enforced by the provider, driver or platform, fail before the protected operation proceeds.
- Never expose secrets in logs, diagnostics, command output, machine responses, source-control artifacts or test reports. Use isolated synthetic credentials for integration/provider tests; do not inspect, alter or delete unrelated personal credentials.

## Operation diagnostics

For new or materially changed user-facing operations, ensure safe diagnostic coverage of initiation, outcome and actionable failures. Reuse existing events and add missing coverage at operation boundaries. Keep hot loops free of added logging. Preserve CLI output contracts and omit sensitive data on every platform. Follow `mad-logging`.

## Testing behavioral guarantees

- Test observable behavior and architectural guarantees as well as individual functions. Reproduce bugs before fixing where practical. Cover success, malformed inputs, boundaries, unsupported combinations, failure paths, cancellation, concurrency and unintended effects as applicable; use deterministic fault injection for storage, publication, provider and network failures when practical.
- Exercise the actual compiled CLI through process tests; validate machine output against advertised schemas with negative and mutation cases. Test redirected/closed stdin and absence of optional features/packages. Preserve regression coverage when removing obsolete implementations; replace tests that pin obsolete syntax with tests of intended behavior.
- Identify exact tested revisions. Distinguish newly compiled source from prebuilt assets; report skipped, simulated, partial and blocked verification honestly. Smoke tests are not complete integration verification. Apply the performance requirements above.
- Use `mad-verify` for tiers and commands; don't rebuild everything after every edit. Headless source changes require the full Linux source-build gate once at PR time as described there. The iOS suites remain the arbiter of Apple behavior, Linux suites of headless behavior. Select simulator by available UDID; use a shared DerivedData path across dependent frameworks, isolated per concurrent worktree if needed. Live database suite skips are not evidence of provider integration success.

## Code Style Guidance

- **This project uses tabs for indentation.** Match the surrounding code; do not convert tabs to spaces or perform unrelated reformatting. Use limited comments where needed. Make strategic, scoped changes to minimize side effects.
- **Mark deliberately-unused code as unused with a clang attribute, at the declaration.** Do not silence warnings elsewhere or leave the declaration bare.
	- File-static function intentionally retained: `__attribute__((unused))` (see `MADArchiveManager.m`).
	- Unused local or parameter: `__unused` at the declaration (see `MADDataTableFast.m` for a local).
	- Non-functional initializer on a class that must not be constructed that way: `NS_UNAVAILABLE` in the header (see `MADCredential.h`).
	- Every framework target enables `GCC_WARN_UNUSED_FUNCTION` and `GCC_WARN_UNUSED_VARIABLE`. Treat unmarked warnings as dead-code candidates: establish that code is genuinely dead before removal and respect approval requirements. Do not mark accidentally dead code unused just to silence warnings.
- **Nullability and error reporting.** Every public method states one of three outcomes:
	- Programmer error (nil for a `nonnull` parameter, bad index): raise a documented `NSException` at the public entry point.
	- Recoverable failure (network, file, SQL, credentials, malformed input): return `nil`/`NO` and fill `NSError **` if supplied; `error:NULL` must work; the return value decides success. Never `@throw` an `NSError`.
	- Expected absence: return `nil` without an error.
	- When touching a public header, wrap it in `NS_ASSUME_NONNULL_BEGIN` / `NS_ASSUME_NONNULL_END`, annotate `nullable` exceptions and document nil meaning. All unannotated pointers in the region are nonnull; never annotate simply to silence warnings.
	- Check public boundaries; internal code trusts callers. Do not open every function with a nil guard. `NSAssert` is for internal invariants only (compiled out under `NS_BLOCK_ASSERTIONS`). External document/database/driver/user values yield recoverable failures, not exceptions; identify the affected object with a documented `userInfo` key.
	- One error domain per public surface, `MAD<Area>ErrorDomain` (`com.everydayapps.mad.<area>`), named `NS_ENUM` codes starting at 1; preserve underlying errors when wrapping.
	- Resolve warnings, never silence them: legitimate nil → `nullable` and document; impossible nil → fix the path; failure → return `nil`/`NO` and fill error; programmer error → enforce at the public entry.
- Full policy, adoption order and known violations: `docs/project/design/MAD_ERROR_AND_NULLABILITY.md`.

## Committing: the PR flow and approval gate

Every commit reaches `master` through a PR. Never commit directly to `master`, directly push to it, force-push it or bypass protections. Use a feature branch off current `master`; every commit must be DCO-signed (`git commit -s`).

**Push nothing until the approval gate passes.** Routine docs, comments, tests and small fixes whose behavior existing tests pin need no separate approval. Design/architecture, public API, document/store formats, new or removed features/dependencies, rewrites, renames and deletions need approval in chat before pushing. Explicit user approval of a clearly scoped task satisfies that gate for the approved scope; obtain further approval for material deviations. The repo is public, including pushed branches.

Changes to governing instructions (`AGENTS.md`, `CLAUDE.md`, skills, hooks), CI/required checks, test exclusions/skip policies, security policies or performance acceptance criteria require explicit approval before modification, and never weaken acceptance criteria to make work pass. Ordinary tests that follow existing policy remain routine.

Preserve the normal end-to-end workflow: when the user asks to commit, push or merge work without a narrower endpoint, perform the full authorized PR lifecycle without making them spell out every step. Explicit local-only, push-only, PR-only, review-only, stop-for-review or no-merge instructions override that default. A request only to implement or review does not itself authorize pushing or merging. Never merge another agent's pending review or an expressly held PR.

1. Create/work on the feature branch, run relevant verification, DCO-sign commits and satisfy the approval gate.
2. Push the branch and open/update the PR against `master`.
3. Publish and verify PR evidence (below); watch required checks and investigate applicable advisory failures. Review the exact final PR head. Refresh stale evidence after corrective commits.
4. Merge when authorized and ready: normally rebase-and-merge with `--match-head-commit` and `--delete-branch`. Do not silently change the merge strategy if rebase is unavailable; obtain approval for an alternative or a split. Do not delete branches/worktrees holding others' work.
5. Verify the resulting `master` revision, including the automatic Linux verification and public container publication. Report the reviewed head, resulting master SHA, checks and publication status separately.

Expected required job names are **Linux verification**, **DCO**, **docs checks**; verify the live ruleset rather than weakening it. The job names (not workflow names) are the check contexts. **macOS verification** and **Windows verification** are advisory until the documented consecutive-green criterion is met (`TASKS.md` §21.2); advisory does not mean irrelevant. A new or unexplained relevant failure blocks readiness. Never make a flaky gate required or skip a necessary one. See `mad-pr-workflow` for exact commands, evidence handling, review and failure procedures.

## Pull Request Evidence and Artifacts

Whenever an engagement creates or updates a GitHub pull request, use the `gh-pr-artifact` skill to publish relevant verification evidence directly to that pull request. If the skill is absent, use the documented CLI or an equivalent authorized PR-artifact mechanism; these are not Actions artifacts.

**Publishing relevant evidence is part of the definition of done, not an optional follow-up task.**

- Retain the complete local evidence directory for subsequent investigation; record its location and owner. Do not delete evidence needed for active review or unresolved findings; clean up only owned, disposable material under an agreed retention policy.
- Publish curated, self-contained Markdown or HTML artifacts with substantive evidence: actual test results, regression reproductions, performance measurements, compatibility findings, architectural decisions, screenshots and relevant verification material.
- Preserve meaningful failures, skipped tests, unresolved findings and limitations; do not publish only favorable results. Include exact tested SHA, platform, environment, commands and exit statuses where applicable.
- Associate verification artifacts with the commit actually tested (`--commit`); use stable, descriptive names for versioned updates. Attach relevant screenshots and recordings (`--attach`). Never label dirty-tree results as clean-commit verification.
- Inspect and sanitize all material, including media. Never publish credentials, tokens, private data, environment dumps or confidential information. Do not indiscriminately upload the evidence directory or commit temporary evidence into the repository merely to share it.
- Verify publication using `gh pr-artifact list` and `gh pr-artifact view` (or equivalents); include artifact URLs in the PR description and final report. Reviewers should read existing evidence before repeating expensive investigations, and verify its revision and sufficiency.
- After corrective commits, refresh affected evidence. Never associate stale results with a newer untested revision. If publication is unavailable, failed or partial, retain the evidence and report the failure; mark the engagement incomplete for evidence and leave the PR unmerged unless the user explicitly waives that publication requirement. Never waive confidentiality or correctness.

For substantive assignments requiring independent review, follow `mad-pr-workflow` for the evidence standards:

- **Private engineering review deliverable.** Provide one primary self-contained Markdown document (a ZIP only when the contents materially require multiple files such as multimedia or large fixtures) covering PR URL, base/implementation/tested revisions, architectural summary, behavioral changes, independent expected values, before-and-after evidence, platform verification matrix, sanitizer findings and qualifications, performance evidence, remaining limitations, documentation and register changes, CI and mergeability, published artifact references, a private raw evidence index and reproduction instructions. Retain raw evidence outside the production repository.
- **Public PR evidence.** Publish sanitized, revision-associated artifacts through `gh-pr-artifact publish` (reports, comparisons, diagrams, sanitizer summaries, screenshots and recordings) without duplicating identical reports, credentials, private machine paths or raw private diagnostics.
- **Mermaid diagrams.** Use Mermaid when it materially improves review of architecture, ownership, ordering, data flow, state transitions, before/after behavior or recovery/failure handling; use native Mermaid in Markdown where supported, validate complete syntax with compatible tooling when available, avoid unescaped semicolons in sequence-diagram message text, describe labels clearly and separate messages where needed. Check rendered GitHub output when possible and preserve the distinction between syntax validation and visual confirmation. Prefer a self-contained HTML/SVG alternative when appropriate. For an evidence-only presentation correction, update the existing artifact in place while keeping its association with the tested commit; no new production commit is required.

Authorization to create/update a PR includes publishing sanitized, relevant evidence to that PR unless explicitly restricted; it does not authorize editing/deleting another author's artifacts. Historical artifact versions may retain published content.

## Documentation and tracking records

- `docs.everydayapps.com` is served from `docs/` by Jekyll. `docs/project/`, `docs/archive/` and `docs/superpowers/` are excluded from the site, not private: checked-in material is public. Public pages must not link to these trees. Follow `docs/project/localization/LOCALIZATION.md` and update all required translations in the same change. Keep the repo root limited to required project/tooling files. Use `mad-docs` for detailed rules and checks.
- Before adding/removing a dependency, read `docs/project/THIRD_PARTY_LICENSES.md` and `docs/project/LICENSE_COMPLIANCE_PLAN.md`; approval is required.
- When already investigating assigned work, you have standing authorization to record material findings with appropriate evidence in the engineering registers; recording an issue never authorizes remediation, redesign, unrelated investigation or implementing a queued task. Respect narrower user restrictions; if repository edits are prohibited, return a proposed entry privately instead. Avoid whole-tree scans on routine tasks: search only relevant sections and existing entries. There is no quota and no edits solely to report zero. Protect confidential data and follow security disclosure policy; do not publish unreviewed sensitive findings.
- Maintain `BUGS.md`, `TECHNICAL_DEBT.md`, `DESIGN_ISSUES.md` and `TASKS.md` accurately within scope, following `mad-docs` and `mad-engineering-review`. `BUGS.md` records observed wrong or suspicious behavior using `Confirmed` (reproducible proof), `Investigate` (missing evidence) and `Quirk`/`Intentional` (rationale); fixed bug entries move verbatim (including `Now:`, test and commit) to `BUGS_FIXED.md`, leaving an index under the same framework heading. Partly fixed entries stay open, and a pending PR issue moves to fixed only when supported by the target revision. `TECHNICAL_DEBT.md` records maintainability/resource costs/duplication/test divergence with a concrete consequence; `DESIGN_ISSUES.md` records unanswered decisions with affected contracts, options, costs and owner, and records an approved decision only with rationale and a link to the authoritative design — an agent never declares a preference approved. New structured entries use unique stable `BUG-`, `DEBT-` and `DESIGN-` IDs with a documented collision check, component, source path/symbol, evidence or reproducer, impact, status and next decision or missing proof; cross-link overlaps through one primary entry. `TASKS.md` remains the approved queue and cross-links findings instead of copying them. Preserve legacy headings and anchors, avoid wholesale migration, keep completed debt/design items in a concise resolved section and document when to split archives. Run `python3 -I scripts/docs/check_registers.py` for these records and policies. Never edit `TODO.md` or act autonomously on register entries.
- Maintain `docs/project/registers/UI_COVERAGE.md` for user-facing capability coverage following `mad-ui-coverage`; it is distinct from defects, technical debt, design decisions and the task queue, and recording a gap never authorizes implementation.
- Root and nested policy directories use `AGENTS.md` as the policy file. Each sibling `CLAUDE.md` is a regular file containing only `@AGENTS.md` (portable Claude instruction import), not a symlink; preserve that import and never maintain divergent copies. On systems that cannot resolve `@` imports, read `AGENTS.md` directly. Project skills live under `.claude/skills/` and are listed in [Required skills and references](#required-skills-and-references).
