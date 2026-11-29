# MAD Front-Door Rewrite Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rewrite MAD's public front door as a product-first invitation, make the contribution and agent paths concrete, correct the stale facts, and remove the author note and documentation references from Xcode.

**Architecture:** The README and docs landing lead with a minute-long try and a compact composition screenshot gallery; the deep technical detail lives in the existing `docs/` pages. The root contribution and security documents become on-ramps, `AGENTS.md` becomes the agent map, and the five translations plus the Jekyll site are updated in the same branch.

**Tech Stack:** Markdown, Jekyll (Primer theme), HTML/CSS for the docs gallery, Xcode project/workspace files, the repository's docs/localization/version check scripts.

**Spec:** `docs/superpowers/specs/2026-11-29-front-door-rewrite-design.md`

## Global Constraints

- Use tabs for spacing in source, scripts, CSS, and configuration; Markdown prose follows the existing files.
- Do not add a new public documentation page. The embedding example goes into `docs/developers/index.md`.
- Preserve every public URL and the existing language switcher/hreflang behavior.
- The localization set after this work is 41 public documents: 31 website pages plus 10 root/folder documents; root documents are 4. An author note is not part of the public set.
- The facts to use: 14 frameworks total, 12 multiplatform, 12 headless; 130 Linux suites, 1,313 tests; six languages (English plus five); apps on macOS, Windows, and iOS; headless engine/CLI supported on Linux and Windows; macOS CLI is the iOS Simulator developer build, not a native binary; current release 0.8.0, engine 9.1 (r5164); iOS is between releases and returns in early 2027.
- Do not edit `docs/project/registers/TODO.md`. Do not start work from `BUGS.md`/`TASKS.md`; only maintain their records.
- Every commit is signed off with `git commit -s`. Work on a feature branch; no direct push to `master`; PR with the required Linux and DCO checks.
- Screenshots: thumbnails in README/landing, full images only behind links. No full-width screenshot in README or the landing page.
- Translations: same structure, links, code spans, image paths, and version values as the English source. A structural rewrite is not complete until all five translations pass parity.
- No application/source behavior changes except removing Markdown file references from Xcode project/workspace files. The Xcode projects must remain listable.

## Review Focus

- A reader must not conclude the `mad` CLI is a native macOS binary.
- The README and landing must not regress to full-width screenshots; full images are one click away.
- The author note must have no remaining reference in README, Xcode workspace, localization contract, or translations.
- The public-document count must be 41 after the note removal, and the translation check must be complete.
- Removing documentation references from the Xcode navigators must not corrupt any project or workspace.

---

### Task 1: Remove the author note and Xcode documentation references

**Files:**
- Move: `Note from Author on Agentic Programming and LLMs.md` → `docs/project/notes/author-note.md`
- Delete: `translations/Note from Author on Agentic Programming and LLMs_{zh,ja,pt-BR,de,es}.md`
- Modify: `README.md` and `translations/README_{zh,ja,pt-BR,de,es}.md` (remove the note link only)
- Modify: `Reports.xcworkspace/contents.xcworkspacedata`
- Modify: the project files that reference Markdown files:
  `MADDesigner/MAD Designer.xcodeproj/project.pbxproj`,
  `MAD/MAD.xcodeproj/project.pbxproj`, `MADAPI/MADAPI.xcodeproj/project.pbxproj`,
  `MADBarcodes/MADBarcodes.xcodeproj/project.pbxproj`,
  `MADCocoaExtensions/MADCocoaExtensions.xcodeproj/project.pbxproj`,
  `MADDataStructures/MADDataStructures.xcodeproj/project.pbxproj`,
  `MADExplorer/MADExplorer.xcodeproj/project.pbxproj`,
  `MADFeedback/MADFeedback.xcodeproj/project.pbxproj`,
  `MADFileManager/MADFileManager.xcodeproj/project.pbxproj`,
  `MADFoundation/MADFoundation.xcodeproj/project.pbxproj`,
  `MADMySQL/MADMySQL.xcodeproj/project.pbxproj`,
  `MADPostgres/MADPostgres.xcodeproj/project.pbxproj`,
  `MADSqlite3/MADSqlite3.xcodeproj/project.pbxproj`,
  `MADTds/MADTds.xcodeproj/project.pbxproj`,
  `MADTdsClient/MADTdsClient.xcodeproj/project.pbxproj`
- Modify: `docs/project/localization/LOCALIZATION.md`

**Interfaces:**
- Consumes: nothing.
- Produces: a clean root with no author note; an Xcode workspace whose navigator shows projects/code only; localization counts of 41 total, 31 website pages, 10 root/folder documents, 4 root documents.

- [ ] **Step 1: Move the English note and remove its translations**

```sh
mkdir -p docs/project/notes
git mv "Note from Author on Agentic Programming and LLMs.md" docs/project/notes/author-note.md
git rm "translations/Note from Author on Agentic Programming and LLMs_zh.md" \
  "translations/Note from Author on Agentic Programming and LLMs_ja.md" \
  "translations/Note from Author on Agentic Programming and LLMs_pt-BR.md" \
  "translations/Note from Author on Agentic Programming and LLMs_de.md" \
  "translations/Note from Author on Agentic Programming and LLMs_es.md"
```

- [ ] **Step 2: Remove the README link from every language**

Delete the author-note blockquote from `README.md` and from the five
`translations/README_*.md` files. Do not rewrite the rest of any README in this task.

- [ ] **Step 3: Clean the workspace**

In `Reports.xcworkspace/contents.xcworkspacedata`:
- Remove the `Documents` group (the group containing `README.md`, `LICENSE`, `NOTICE`, `CONTRIBUTING.md`, `SECURITY.md`, `CODE_OF_CONDUCT.md`, `AGENTS.md`, `CLAUDE.md`, and `docs`).
- Remove the top-level `Note from Author on Agentic Programming and LLMs.md` FileRef.
- In the `Linux` group, remove the `Linux/README.md` and `Linux/AGENTS.md` FileRefs; keep the code/build FileRefs.

- [ ] **Step 4: Clean the project navigators**

For each project named in Files, remove the file-reference definitions and group-child entries for Markdown documents: `AGENTS.md`, `README.md`, `MAD_STRATEGY.md`, and `Compressor/AGENTS.md`. The files stay on disk. Do not remove source, asset, build, or test references.

Verify no Markdown references remain:

```sh
grep -RIn --include='project.pbxproj' -E 'AGENTS\.md|README\.md|MAD_STRATEGY\.md' \
  MAD*/ 'MADDesigner/MAD Designer.xcodeproj' || true
```

Expected: no output.

- [ ] **Step 5: Update the localization contract**

In `docs/project/localization/LOCALIZATION.md`:
- `Six languages × 42 documents` → `Six languages × 41 documents`.
- `Root documents (5, under translations/)` → `Root documents (4, under translations/)`.
- Remove the author-note row from the root-document table.
- `All eleven documents` → `All ten documents`.
- Remove the author-note mention from the banner edit count and the "Adding the next language" steps.
- Keep the website pages at 31 and the folder documents at 6.

- [ ] **Step 6: Verify the note is gone and the Xcode files are valid**

```sh
grep -RIn --exclude-dir=.git --exclude-dir=superpowers --exclude='author-note.md' \
  'Note from Author' . || true
xcodebuild -list -workspace Reports.xcworkspace
for p in \
  "MADDesigner/MAD Designer.xcodeproj" \
  MAD/MAD.xcodeproj MADAPI/MADAPI.xcodeproj MADBarcodes/MADBarcodes.xcodeproj \
  MADCocoaExtensions/MADCocoaExtensions.xcodeproj \
  MADDataStructures/MADDataStructures.xcodeproj MADExplorer/MADExplorer.xcodeproj \
  MADFeedback/MADFeedback.xcodeproj MADFileManager/MADFileManager.xcodeproj \
  MADFoundation/MADFoundation.xcodeproj MADMySQL/MADMySQL.xcodeproj \
  MADPostgres/MADPostgres.xcodeproj MADSqlite3/MADSqlite3.xcodeproj \
  MADTds/MADTds.xcodeproj MADTdsClient/MADTdsClient.xcodeproj; do
  xcodebuild -list -project "$p"
done
```

Expected: no note references outside the moved internal note; every `xcodebuild -list`
exits 0 and lists targets.

- [ ] **Step 7: Commit**

```sh
git add -A
git commit -s -m "docs: bury the author note and drop docs from Xcode"
```

---

### Task 2: Add the composition screenshot assets and gallery styles

**Files:**
- Create: `docs/assets/composition/macos-{query,designer,viewer}.webp`
- Create: `docs/assets/composition/windows-{query,designer,viewer}.webp`
- Create: `docs/assets/composition/thumbs/macos-{query,designer,viewer}.jpg`
- Create: `docs/assets/composition/thumbs/windows-{query,designer,viewer}.jpg`
- Modify: `docs/assets/css/site.css`

**Interfaces:**
- Consumes: the marketing site's `img/composition/` files at `/Users/michael/Projects/mad.github.io`.
- Produces: six full WebPs (110–210 KB) and six 250×150 JPEG thumbnails (24–41 KB); a `.shot-grid`/`.shot-card` CSS pattern used by README/landing.

- [ ] **Step 1: Copy the six composition images and thumbnails**

```sh
mkdir -p docs/assets/composition/thumbs
cp /Users/michael/Projects/mad.github.io/img/composition/macos-*.webp \
  /Users/michael/Projects/mad.github.io/img/composition/windows-*.webp \
  docs/assets/composition/
cp /Users/michael/Projects/mad.github.io/img/composition/thumbs/macos-*.jpg \
  /Users/michael/Projects/mad.github.io/img/composition/thumbs/windows-*.jpg \
  docs/assets/composition/thumbs/
```

- [ ] **Step 2: Add the gallery CSS**

Add to `docs/assets/css/site.css`:

```css
.shot-grid {
	display: grid;
	grid-template-columns: repeat(3, minmax(0, 1fr));
	gap: 14px;
	margin: 1.25rem 0;
}

.shot-card {
	margin: 0;
	padding: 0;
	border: 1px solid var(--border);
	border-radius: 10px;
	background: var(--surface-alt);
	overflow: hidden;
}

.shot-card a {
	display: block;
}

.shot-card img {
	display: block;
	width: 100%;
	height: auto;
	border: 0;
	border-radius: 0;
}

.shot-card figcaption {
	padding: 0.55rem 0.7rem;
	color: var(--muted);
	font-size: 0.82rem;
	line-height: 1.35;
}

@media (max-width: 700px) {
	.shot-grid {
		grid-template-columns: repeat(2, minmax(0, 1fr));
	}
}

@media (max-width: 460px) {
	.shot-grid {
		grid-template-columns: 1fr;
	}
}
```

- [ ] **Step 3: Verify the assets**

```sh
find docs/assets/composition -type f -maxdepth 2 -print0 | xargs -0 ls -lh
sips -g pixelWidth -g pixelHeight docs/assets/composition/thumbs/*.jpg
```

Expected: six WebPs, six JPEGs; every thumbnail is 250×150; no file over 250 KB.

- [ ] **Step 4: Commit**

```sh
git add docs/assets/composition docs/assets/css/site.css
git commit -s -m "docs: add the composition screenshot gallery assets"
```

---

### Task 3: Rewrite README.md

**Files:**
- Modify: `README.md`

**Interfaces:**
- Consumes: the six composition WebPs/thumbs from Task 2; the facts in Global Constraints; the existing `docs/` links.
- Produces: the product-first front door; no deep architecture/build matrix; no author note; no full-width screenshots.

- [ ] **Step 1: Write the new README**

Use this section order and content boundaries:

1. Language banner; title with the existing icon; CI badges; the one-sentence definition.
2. **What MAD is** — 3 short paragraphs: the portable `.mad` contract; the local SQLite result table and two-pass math; composition without a federation server.
3. **Try it in a minute** — macOS app (Homebrew + DMG/ZIP), Windows app (ZIP), Linux CLI (container); the SQLite sample needs no database setup; open `Samples/Reports/Chinook-Standard.mad` and press Refresh.
4. **See it** — the 3×2 composition gallery (macOS row, Windows row), each 250×150 thumbnail linked to the full WebP. Below it, the iOS video link and the CLI GIF at `width="640"`.
5. **Build with it** — one paragraph on the embedding surface (`MAD`, a driver, `MADSqlite3`, the CLI verbs), linking `docs/developers/`; no full architecture table.
6. **Get involved** — docs/test/exporter/driver-fix lanes; `good first issue` link; Discussions; `CONTRIBUTING.md`; `AGENTS.md`; the two skills.
7. **Support and licence** — a short sponsor/credits line; MIT/NOTICE; docs site link.

Use this exact gallery shape (English alt text; the localized READMEs get the equivalent structure in Task 8):

```html
<table>
<tr>
<td><a href="docs/assets/composition/macos-query.webp"><img src="docs/assets/composition/thumbs/macos-query.jpg" width="250" alt="The macOS query designer joining MySQL, PostgreSQL, and SQL Server sources"></a></td>
<td><a href="docs/assets/composition/macos-designer.webp"><img src="docs/assets/composition/thumbs/macos-designer.jpg" width="250" alt="The macOS report designer laying out a composition report"></a></td>
<td><a href="docs/assets/composition/macos-viewer.webp"><img src="docs/assets/composition/thumbs/macos-viewer.jpg" width="250" alt="The macOS viewer rendering a cross-database composition report"></a></td>
</tr>
<tr>
<td><a href="docs/assets/composition/windows-query.webp"><img src="docs/assets/composition/thumbs/windows-query.jpg" width="250" alt="The Windows query designer joining MySQL, PostgreSQL, and SQL Server sources"></a></td>
<td><a href="docs/assets/composition/windows-designer.webp"><img src="docs/assets/composition/thumbs/windows-designer.jpg" width="250" alt="The Windows report designer laying out a composition report"></a></td>
<td><a href="docs/assets/composition/windows-viewer.webp"><img src="docs/assets/composition/thumbs/windows-viewer.jpg" width="250" alt="The Windows viewer rendering a cross-database composition report"></a></td>
</tr>
</table>
```

Delete the old full-width screenshot paragraphs, the repository-layout section, the format table, the full macOS/Windows feature lists, the full build matrix, the privacy/export-compliance sections, and the deep roadmap. Replace each with a one-line link to its existing `docs/` page. Remove the "Why MAD" LLM/React polemic; keep a short factual paragraph about the format and composition.

- [ ] **Step 2: Verify README facts and links**

```sh
python3 -I scripts/docs/check_links.py
python3 -I scripts/docs/check_site_facts.py --docs docs --repo .
grep -n 'macOS CLI\|Linux and macOS\|DerivedData/Reports-' README.md || true
```

Expected: links 0 broken; facts 0 findings; the platform statement says the CLI is supported on Linux and Windows and names the macOS simulator path; no owner-specific DerivedData/UUID.

- [ ] **Step 3: Commit**

```sh
git add README.md
git commit -s -m "docs: rewrite README as a product-first front door"
```

---

### Task 4: Rewrite CONTRIBUTING.md

**Files:**
- Modify: `CONTRIBUTING.md`

**Interfaces:**
- Consumes: the facts and first-task lanes in the design.
- Produces: a contributor on-ramp with no release-manager or internal-register burden.

- [ ] **Step 1: Write the new CONTRIBUTING**

Section order:

1. Language banner; welcome; one paragraph on the repository and the one-maintainer/open-development model.
2. **Before your first change** — prerequisites table (macOS/Xcode, Docker, optional database servers); the shared `Reports-shared` DerivedData path; the baseline iOS/macOS/Linux commands.
3. **Choose a first task** — docs correction, test that pins a bug, small exporter, existing-driver fix; driver is advanced. Link the `good first issue` label and Discussions; explain how to claim an issue.
4. **The test-first rule** — failing test first, correct reason, implementation, whole suite; Linux gate when a headless source is touched.
5. **Style and DCO** — tabs, SPDX header, unused-code attribute; `git commit -s`; MIT.
6. **Pull requests** — one concern; PR template; test evidence; review expectations; a Linux check when relevant.
7. **If you are an agent** — read `AGENTS.md`; use `mad-verify` and `mad-headless-port`; approval gate before design/API/format/feature/dependency changes.
8. **Help** — Discussions and issues; no "once published" language.

Remove the release/build-identity section and the bug-register maintenance rules from the contributor path. Keep a one-line maintainer note if needed. Correct "eleven headless frameworks" to twelve.

- [ ] **Step 2: Verify**

```sh
grep -n 'once the repository is published\|once it opens\|eleven' CONTRIBUTING.md || true
python3 -I scripts/docs/check_links.py
```

Expected: no stale phrases; links 0 broken.

- [ ] **Step 3: Commit**

```sh
git add CONTRIBUTING.md
git commit -s -m "docs: turn CONTRIBUTING into a contributor on-ramp"
```

---

### Task 5: Rewrite AGENTS.md

**Files:**
- Modify: `AGENTS.md`

**Interfaces:**
- Consumes: the design facts and the existing skill paths.
- Produces: an accurate agent map; no translation obligation.

- [ ] **Step 1: Update the synopsis and operating sections**

- Synopsis: 14 frameworks, 12 multiplatform, 12 headless; apps macOS/Windows/iOS; CLI Linux/Windows; composition macOS/Windows; current 0.8.0; `.mad` store; MIT.
- Fix the counts: six languages, 41 public documents (31 site pages), 10 root/folder documents, 4 root documents.
- Remove "live once the repository is public"; the docs site is live.
- Add a **Skills** section naming `.claude/skills/mad-verify/SKILL.md` and `.claude/skills/mad-headless-port/SKILL.md`.
- Add **Public vs internal**: the site excludes `docs/project`, `docs/archive`, and `docs/superpowers`; never edit `TODO.md`; root-doc rewrites need five translations.
- Add **Where to start as an agent**: docs/test/exporter first; driver/element later; approval gate.
- Trim **Related Documents** to the 8–10 records an agent needs first; link the rest from `docs/developers/index.md`.

- [ ] **Step 2: Verify**

```sh
grep -n 'five languages\|25 public\|live once the repository is public\|iOS and native macOS' AGENTS.md || true
python3 -I scripts/docs/check_site_facts.py --docs docs --repo .
```

Expected: no stale phrases; facts 0 findings.

- [ ] **Step 3: Commit**

```sh
git add AGENTS.md
git commit -s -m "docs: make AGENTS.md an accurate agent map"
```

---

### Task 6: Rewrite SECURITY.md

**Files:**
- Modify: `SECURITY.md`

**Interfaces:**
- Consumes: the release facts and live GitHub advisory flow.
- Produces: an accurate security policy for a public, shipped project.

- [ ] **Step 1: Update the policy**

- Supported versions: latest release (0.8.0); older unsupported.
- Reporting: the live GitHub **Security → Advisories → Report a vulnerability** flow; remove "once the repository is published" and "until then."
- Scope: engine/frameworks, apps, CLI, composition, the four drivers including PostgreSQL, Windows/Linux headless.
- Trust model: a `.mad` is a definition, not sandboxed code.
- Known trade-offs: remove or date the H1 no-magic-byte statement; the shipping container has `MADFILE\0`; point the historical v0 detail to the spec status note.

- [ ] **Step 2: Verify**

```sh
grep -n 'not made a public release\|once the repository is published\|Until then' SECURITY.md || true
python3 -I scripts/docs/check_links.py
```

Expected: no stale phrases; links 0 broken.

- [ ] **Step 3: Commit**

```sh
git add SECURITY.md
git commit -s -m "docs: update the security policy for the public release"
```

---

### Task 7: Rewrite the docs landing and developer hub

**Files:**
- Modify: `docs/index.md`
- Modify: `docs/developers/index.md`
- Modify: `docs/README.md`
- Modify: `docs/06-hazards.md`

**Interfaces:**
- Consumes: the gallery assets and CSS from Task 2; the facts from Global Constraints; `site.data.versions`.
- Produces: the English docs landing with a compact 3×2 gallery, a task-based developer hub with an embedding example, and a corrected format-status note.

- [ ] **Step 1: Rewrite `docs/index.md`**

Keep the hero, the chapter links, the app-site link, and the "Why MAD" strongest points. Replace the two full-width screenshots with a 3×2 gallery using the `.shot-grid`/`.shot-card` markup and the six WebPs/thumbs. Add compact **Try it**, **Build with it**, **Contribute**, and **For agents** blocks. Render the Windows asset filename from `site.data.versions.release_tag` with the leading `v` removed (no hardcoded `0.8.0`). Remove the duplicated long "Why MAD" block and the platform sentence that disagrees with the README.

- [ ] **Step 2: Rewrite `docs/developers/index.md`**

Replace the flat link list with task-based sections: Embed the engine, Drive the CLI, Add a driver, Add an export format, Add an element, Build and verify, Understand the format, Contribute, For agents. Add a short Objective-C embedding example that links `MAD`, a driver, and `MADSqlite3`, opens a document, refreshes, and exports. Model it on `CLI/Source/MADCLIDocument.m` and `CLI/Source/MADCLIExport.m`: use `+[MADHeadlessDocument documentWithContentsOfURL:error:]`, the refresh chain (`MADOperationRefreshInitializeMainDataTable` → `MADOperationRefreshInitialize` → `MADOperationRefresh` on a `MADOperationQueue`), and `+[MADReportExporterRegistry exporterClassForFormat:]`; link the full pages. Put `CONTRIBUTING.md` and `AGENTS.md` near the top.

- [ ] **Step 3: Correct the format status**

In `docs/README.md`, state that chapters 1–6 describe the v0 history and chapter 7 is the current normative target, and that the shipping container begins with `MADFILE\0`. In `docs/06-hazards.md`, mark H1 as v0/extension-detection history rather than a current shipping hazard; leave the full spec rewrite as a separate task.

- [ ] **Step 4: Build and check**

```sh
jekyll build -s docs -d /tmp/docs-site
python3 -I scripts/docs/check_links.py
python3 -I scripts/docs/check_site_facts.py --docs docs --repo .
python3 -I scripts/dev/versions.py check
```

Expected: build 0; links 0; facts 0; versions pass.

- [ ] **Step 5: Commit**

```sh
git add docs/index.md docs/developers/index.md docs/README.md docs/06-hazards.md
git commit -s -m "docs: make the docs landing and developer hub front doors"
```

---

### Task 8: Update the five translations

**Files:**
- Modify: `translations/README_{zh,ja,pt-BR,de,es}.md`
- Modify: `translations/CONTRIBUTING_{zh,ja,pt-BR,de,es}.md`
- Modify: `translations/SECURITY_{zh,ja,pt-BR,de,es}.md`
- Modify: `docs/{zh,ja,pt-br,de,es}/index.md`
- Modify: `docs/{zh,ja,pt-br,de,es}/developers/index.md`

**Interfaces:**
- Consumes: the English rewrites from Tasks 3–7.
- Produces: six-language parity; localized README/landing image links use the existing localized screenshot WebPs with a 250px width inside the same link/table structure.

- [ ] **Step 1: Translate the root documents**

Mirror the English structure, headings, links, code spans, and version values. For localized READMEs, use a 2-up gallery of the existing localized Query and Designer screenshot WebPs, each at `width="250"` and linked to the full localized WebP; there is no localized Viewer capture. Keep the language banner and the English-original-precedence note where the current translation uses one.

- [ ] **Step 2: Translate the docs landing and developer hub**

Mirror the English task sections. Use a 2-up localized gallery of the existing localized Query and Designer WebPs (no localized Viewer capture), with the full WebPs behind the links. Translate alt text and captions. Do not change the URLs or front matter `lang`.

- [ ] **Step 3: Run the complete translation checks**

```sh
python3 -I scripts/docs/check_translations.py --require-complete
python3 -I scripts/localization/audit.py
```

Expected: missing 0; code-drift 0; structure-drift 0; localization audit OK.

- [ ] **Step 4: Commit**

```sh
git add translations docs/zh docs/ja docs/pt-br docs/de docs/es
git commit -s -m "docs: update the five translations for the front-door rewrite"
```

---

### Task 9: Regenerate the site and verify the branch

**Files:** no new content; verification and any fixes.

**Interfaces:**
- Consumes: all previous tasks.
- Produces: a green branch ready for the PR.

- [ ] **Step 1: Build the docs site**

```sh
rm -rf /tmp/docs-site
jekyll build -s docs -d /tmp/docs-site
```

Expected: exit 0; only the known Primer Sass deprecation warnings.

- [ ] **Step 2: Run the docs and localization gates**

```sh
python3 -I scripts/docs/check_links.py
python3 -I scripts/docs/check_translations.py --require-complete
python3 -I scripts/docs/check_site_facts.py --docs docs --repo .
python3 -I scripts/localization/audit.py
python3 -I scripts/dev/versions.py check
```

Expected: all pass; no banned facts; no moved paths; no leaks.

- [ ] **Step 3: Verify the Xcode files and branch hygiene**

```sh
xcodebuild -list -workspace Reports.xcworkspace
git diff --check master...HEAD
git status --short
```

Expected: xcodebuild lists targets; no whitespace errors; only the intended files changed.

- [ ] **Step 4: Playwright check the rebuilt site**

Serve `/tmp/docs-site` on a free port and check the landing, a chapter, the developer hub, and a localized landing at 1440/1024/768/390. Use the Playwright environment at `/Users/michael/Projects/mad.github.io/.venv/bin/python`. Assert: zero axe violations, zero horizontal overflow, zero console/page errors; the README/landing gallery images are thumbnails, and the full image link resolves.

- [ ] **Step 5: Update the CLI bug entry after PR #74 lands**

If `docs/project/registers/BUGS.md` contains the CLI credential entry, update its `README.md:183` reference to the new README section; the line number will have moved. Keep the entry's substance unchanged.

- [ ] **Step 6: Commit any verification fixes and open the PR**

```sh
git add -A
git commit -s -m "docs: verify the front-door rewrite"
git push -u origin docs/front-door-rewrite
gh pr create --base master --head docs/front-door-rewrite \
  --title "docs: rewrite the public front door" \
  --body-file /tmp/front-door-pr.md
```

Wait for **Linux verification**, **DCO**, and **docs checks**; rebase-merge when green.

---

### Task 10: Draft the good-first issues (no GitHub creation)

**Files:** none in the repository; draft the issue bodies in chat or a temporary file.

**Interfaces:**
- Consumes: the rewritten contribution paths.
- Produces: 5–10 bounded issue drafts for owner approval.

- [ ] **Step 1: Draft the issues**

Prepare titles, scope, exact files, verification commands, and risk labels for:
- a docs correction that does not add a public page;
- a test that pins an existing bug from `BUGS.md`;
- a TSV or Markdown exporter behind `MADReportExporterRegistry`;
- one existing-driver fix with a failing test;
- an issue-template/Discussions routing change.

- [ ] **Step 2: Present them for approval**

Do not create GitHub issues until the owner approves. If approved, create them with the `good first issue` or `help wanted` label and link them from `CONTRIBUTING.md`.
