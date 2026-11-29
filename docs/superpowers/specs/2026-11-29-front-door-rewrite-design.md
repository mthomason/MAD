# MAD Front-Door Rewrite — Design

**Approved:** 2026-11-29

## Intent

Make MAD's public front door — the GitHub README, the root contribution/security
documents, and the documentation site landing — read as an invitation to try the
product, build with the engine, and contribute. Keep the depth in `docs/`; stop making
the README carry the whole project.

The primary audience is an evaluator or developer who has just found the repository.
The secondary audience is a human contributor or an AI agent looking for a safe first
task. The strongest existing material — the vision document, the test-first culture,
the composition screenshots, and the format story — is kept; the stale release facts,
inverted contribution funnel, and repeated screenshots are removed.

## Goals

- A 60-second try path for the app and the CLI.
- A clear "build with it" path for developers.
- A concrete contribution path for people and agents, with real first tasks.
- Truthful current facts: release, platforms, counts, and format status.
- A compact screenshot presentation that does not make readers scroll past
  full-width images.
- Six-language parity for the documents that are rewritten.
- A clean Xcode workspace that no longer carries documentation file references.

## Non-goals

- New product features.
- A native macOS `mad` CLI.
- A full rewrite of the nine-chapter `.mad` specification.
- A new public documentation page that would add another translation obligation;
  the embedding example goes into the existing developer hub.
- Community moderation policy or a new code of conduct.

## Decision

Three front-door approaches were considered:

- **A. Product-first:** the README leads with what MAD is, a minute-long try, and a
  compact visual, then "build with it" and "get involved." Deep detail moves to
  `docs/`.
- **B. Engine-first:** `.mad` and the embedding/CLI surface lead; the apps become the
  reference implementation.
- **C. Contributor-first:** good-first issues and the agent path lead.

**A was chosen.** It uses the strongest assets (the running app and the composition
screenshots), serves general interest, and still gives developers and contributors a
clear second path. B is narrower and requires a native macOS CLI decision; C is weak
until the repository has real good-first issues.

## Approved decisions

- **CLI platform copy:** the apps run on macOS, Windows, and iOS; the headless engine
  and `mad` CLI are supported on Linux and Windows. The macOS CLI is a developer build
  that runs through the iOS Simulator (`Cli/build.sh` and `xcrun simctl spawn`); it is
  not a native macOS binary. No native macOS CLI is added in this work.
- **Author note:** move the English note to `docs/project/notes/author-note.md`
  (excluded from the Jekyll site), remove its five translations, and remove the README
  link and workspace reference. Keep the useful agent-expectations content as a short,
  neutral section in `CONTRIBUTING.md`/`AGENTS.md`.
- **Xcode cleanup:** remove the Markdown file references from
  `Reports.xcworkspace/contents.xcworkspacedata` and from the Xcode project groups
  (`AGENTS.md`, `README.md`, `MAD_STRATEGY.md`, `Compressor/AGENTS.md`). The files stay
  on disk. Validate with `xcodebuild -list`.
- **Screenshots:** copy the six new composition WebPs and their 250×150 thumbnails from
  the marketing site into `docs/assets/composition/`. The English README and English
  docs landing use a 3×2 thumbnail grid (macOS Query/Designer/Viewer and Windows
  Query/Designer/Viewer), each thumbnail linking to the full WebP. Localized READMEs
  and localized docs landings use their existing localized screenshots as thumbnails.
  The iOS video and CLI GIF stay, below the gallery and at a capped width.
- **Translations:** update the five translations for `README.md`, `CONTRIBUTING.md`,
  `SECURITY.md`, `docs/index.md`, and `docs/developers/index.md`. Remove the note
  translations. Update the localization contract from 42 public documents to 41, root
  documents from 5 to 4, and "eleven" root/folder documents to ten.
- **Community:** draft 5–10 bounded `good first issue` tasks and an issue-template
  `config.yml` that routes questions to Discussions. The issue drafts are presented for
  approval; issues are not created on GitHub until the owner says so.

## Content structure

### README.md (~150 lines)

1. Title, icon, CI badges, one-sentence definition.
2. What MAD is: the portable `.mad` contract, local SQLite result table, composition
   without a federation server.
3. **Try it in a minute:** macOS app, Windows app, Linux CLI; open a sample and press
   Refresh; no database setup for the SQLite sample.
4. **See it:** 3×2 composition thumbnail table linked to the full images; iOS video and
   CLI GIF below at reduced width.
5. **Build with it:** the embedding surface in one short paragraph and a link to the
   developer hub; the CLI verbs in one line.
6. **Get involved:** first-task lanes, `good first issue`, Discussions, CONTRIBUTING,
   AGENTS.md, and the two repo skills.
7. **Support and licence:** a short sponsor/credits line, MIT/NOTICE, and a link to the
   docs site. Drop the LLM/React polemic and the "No proprietary SDK" framing.

### CONTRIBUTING.md (~110 lines)

Welcome; prerequisites table; green baseline; choose a first task (docs correction,
test that pins a bug, small exporter, existing-driver fix; a new driver is advanced);
how to claim an issue; test-first rule; DCO; one concern per PR; Linux gate when
relevant; review expectations; agent box linking `AGENTS.md`, `mad-verify`, and
`mad-headless-port`; Discussions. Move release/build-identity and register-maintenance
detail out of the contributor path.

### AGENTS.md

Update the synopsis for macOS/Windows/iOS, the Linux/Windows CLI, composition, and the
current release. Fix counts to 13 frameworks / 12 multiplatform / 12 headless, six
languages, and 41 public documents after the note removal. Add the two skills, a
public-vs-internal section, and a "where to start as an agent" section. Move the long
related-document index to the developer hub.

### SECURITY.md

Supported version 0.8.0 and the latest-release policy; the live GitHub private-advisory
flow; PostgreSQL in scope; Windows/Linux CLI and composition in scope; remove the stale
"not published" language and correct or date the H1 magic-byte trade-off.

### docs/index.md

Keep the hero, the chapter links, and the app-site link. Replace the two full-width
screenshots with the 3×2 thumbnail grid. Add a compact try, build, contribute, and
agent block. Render the Windows asset name and versions from `site.data.versions`.

### docs/developers/index.md

Restructure by task: embed the engine, drive the CLI, add a driver, add an export
format, add an element, build and verify, understand the format, contribute, and for
agents. Add a short embedding example and the exact verification commands; link
`CONTRIBUTING.md` and `AGENTS.md` prominently.

### Format status

`docs/README.md` and `docs/06-hazards.md` currently say chapters 1–6 describe the
shipping format and that the container has no magic bytes. The shipping samples begin
with `MADFILE\0`. Add a status note that chapters 1–6 are the v0 history and chapter 7
is the current normative target; update the H1 wording. Leave the full normative
rewrite as a separate task.

## Files

- Root: `README.md`, `CONTRIBUTING.md`, `AGENTS.md`, `SECURITY.md`,
  `Note from Author on Agentic Programming and LLMs.md` (move).
- Translations: `translations/README_*.md`, `CONTRIBUTING_*.md`, `SECURITY_*.md`,
  `Note from Author ..._*.md` (remove), plus the docs-site translations under
  `docs/{de,es,ja,pt-br,zh}/index.md` and `developers/index.md`.
- Docs site: `docs/index.md`, `docs/developers/index.md`, `docs/README.md`,
  `docs/06-hazards.md`, `docs/assets/composition/`, `docs/assets/css/site.css`.
- Xcode/workspace: `Reports.xcworkspace/contents.xcworkspacedata` and the project
  `project.pbxproj` files that reference Markdown files.
- Localization contract: `docs/project/localization/LOCALIZATION.md`.
- Internal note: `docs/project/notes/author-note.md`.

## Verification

- `jekyll build -s docs -d /tmp/docs-site`.
- `python3 -I scripts/docs/check_links.py`
- `python3 -I scripts/docs/check_translations.py --require-complete`
- `python3 -I scripts/docs/check_site_facts.py --docs docs --repo .`
- `python3 -I scripts/localization/audit.py`
- `python3 -I scripts/dev/versions.py check`
- `xcodebuild -list -workspace Reports.xcworkspace` and `xcodebuild -list` for each
  edited project.
- Playwright at 1440/1024/768/390 on the landing page, a chapter, the developer hub,
  and a localized page: zero axe violations, no overflow, no console errors.
- `git diff --check`; every commit signed off.

## Review focus

- The README must not claim the macOS CLI is a native binary.
- The new screenshots must not be full-width in the README or landing; full images are
  one click away.
- The author note must disappear from the top level, README, Xcode workspace, and
  localization contract.
- The localization count must be 41 after the note removal, and no rewritten document
  may fail parity.
- The Xcode project files must remain valid after removing documentation references.
