---
title: Documentation
description: >-
  An open format and embeddable engine for relational reporting — MAD Designer & MAD Viewer for native macOS (AppKit), Windows, and iOS, the headless mad CLI for Linux and Windows, and the open .mad specification.
image: /assets/og-card.png
---

<div class="home-hero">
<h1>An open format and embeddable engine for relational reporting</h1>
<p>Every report is a portable query graph, a materialized SQLite table, and a parametric layout.</p>
</div>

MAD is an embedded relational reporting platform for ad hoc query, reporting, and design: the **MAD Designer** and **MAD Viewer** apps for macOS (native `AppKit`), Windows, and iOS, the headless engine and `mad` CLI for Linux and Windows, and the open `.mad` document format. A `.mad` file holds a report's whole definition — the database schema snapshot, the query graph (tables, joins, predicates, groupings), and the banded layout of its elements — in under 100 KB, cleanly separated from the materialized SQLite table (`.maddb` + `.mdcache`) it produces on refresh. A **Composition Report** combines several reports — each keeping its own query, layout, and data — into one document, joining MySQL, PostgreSQL, SQL Server, and SQLite without a federation server.

The code is at
[github.com/mthomason/MAD](https://github.com/mthomason/MAD), MIT-licensed;
the names and app artwork are not covered by that licence (see
[NOTICE](https://github.com/mthomason/MAD/blob/master/NOTICE)).

**Platforms.** The apps run on macOS, Windows, and iOS (iOS is between releases and returns in early 2027). The headless engine and `mad` CLI are supported on Linux and Windows. On macOS, `./Mac/build.sh --cli` builds a native `mad` (macOS 12+, arm64) in `Mac/build/mad-cli`, and the packaged app carries the same binary at `MAD Designer.app/Contents/MacOS/mad`; the older iOS Simulator developer build (`CLI/build.sh`) remains for dependency testing.

## Try it in a minute

* **macOS** (12.0+, Apple Silicon) — `brew install --cask mthomason/tap/mad-designer`, or download the [DMG]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.dmg) / [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.zip). For a direct download, run `xattr -cr "/Applications/MAD Designer.app"` once after copying to `/Applications`. See [the macOS guide](macos.html).
* **Windows** (10 1903+, 11, 64-bit) — download the [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-Windows-{{ site.data.versions.release_tag | remove_first: "v" }}.zip). It is unsigned, so SmartScreen will ask: choose More info → Run anyway. Self-contained; no .NET install. See [the Windows guide](windows.html).
* **Linux CLI** (amd64, Docker) — download [mad-linux-amd64.tar.gz]({{ site.data.versions.release_base_url }}/mad-linux-amd64.tar.gz), then load and run the image:

  ```sh
  docker load -i mad-linux-amd64.tar.gz
  docker run --rm -v "$PWD:/docs:ro" mad-cli:{{ site.data.versions.release_tag | remove_first: "v" }} mad inspect /docs/Samples/Reports/Chinook-Standard.mad
  ```

* **Sample reports** — open [`Samples/Reports/Chinook-Standard.mad`](https://github.com/mthomason/MAD/tree/master/Samples/Reports) in MAD Designer and press **Refresh**. The SQLite sample needs no database server and no credentials.

The published release is app {{ site.data.versions.release_tag | remove_first: "v" }} / engine {{ site.data.versions.engine_version }} ({{ site.data.versions.engine_revision }}).

**Languages.** The application UI is available in English, Simplified Chinese, Japanese, Brazilian Portuguese, German, and Latin American Spanish. Translations are machine-assisted and may contain errors; report them at <https://github.com/mthomason/MAD/issues>.

## Help MAD grow

<div class="cta">
<p><strong>MAD works today.</strong> If it earns a place in your stack, a star on GitHub helps other developers find it — and helps justify the work that goes into the next release. Try it against a database you already understand; if something gets in your way, tell us. That feedback shapes what comes next.</p>
<p class="cta-actions"><a class="cta-primary" href="https://github.com/mthomason/MAD"><span aria-hidden="true">⭐️</span> Star the repository</a><a class="cta-secondary" href="https://mad.everydayapps.com/">Try MAD Designer</a><a class="cta-link" href="https://github.com/mthomason/MAD/issues">Report an issue</a></p>
</div>

## See it

Composition Reports on macOS (top row) and Windows (bottom row): the query designer, the report designer, and the viewer, each over the cross-database sample. Click a thumbnail for the full-size image.

<div class="shot-grid">
<figure class="shot-card">
<a href="assets/composition/macos-query.webp"><img src="assets/composition/thumbs/macos-query.jpg" width="250" height="150" alt="The macOS query designer joining MySQL, PostgreSQL, and SQL Server sources"></a>
<figcaption>macOS — Query designer</figcaption>
</figure>
<figure class="shot-card">
<a href="assets/composition/macos-designer.webp"><img src="assets/composition/thumbs/macos-designer.jpg" width="250" height="150" alt="The macOS report designer laying out a composition report"></a>
<figcaption>macOS — Report designer</figcaption>
</figure>
<figure class="shot-card">
<a href="assets/composition/macos-viewer.webp"><img src="assets/composition/thumbs/macos-viewer.jpg" width="250" height="150" alt="The macOS viewer rendering a cross-database composition report"></a>
<figcaption>macOS — Viewer</figcaption>
</figure>
<figure class="shot-card">
<a href="assets/composition/windows-query.webp"><img src="assets/composition/thumbs/windows-query.jpg" width="250" height="150" alt="The Windows query designer joining MySQL, PostgreSQL, and SQL Server sources"></a>
<figcaption>Windows — Query designer</figcaption>
</figure>
<figure class="shot-card">
<a href="assets/composition/windows-designer.webp"><img src="assets/composition/thumbs/windows-designer.jpg" width="250" height="150" alt="The Windows report designer laying out a composition report"></a>
<figcaption>Windows — Report designer</figcaption>
</figure>
<figure class="shot-card">
<a href="assets/composition/windows-viewer.webp"><img src="assets/composition/thumbs/windows-viewer.jpg" width="250" height="150" alt="The Windows viewer rendering a cross-database composition report"></a>
<figcaption>Windows — Viewer</figcaption>
</figure>
</div>

Read [the composition guide](composition.html) for the model, the workflow, and the current limits.

**MAD Designer for iOS**, from choosing a data source to reading the finished report in MAD Viewer:

<video controls playsinline preload="metadata" width="220"
  poster="assets/app-preview-poster.png">
  <source src="assets/app-preview.mp4" type="video/mp4">
  Your browser does not support the video element; the
  <a href="assets/app-preview.mp4">app preview</a> is a plain MP4.
</video>

**The same engine headless on Linux**, shown here with `inspect`, `schema`, `query`, `refresh`, and
`export` through the `mad` CLI, with no database server and no credentials:

<img src="assets/mad-cli-demo.gif" width="640" alt="The mad CLI inspecting, querying, refreshing, and exporting a .mad document">

The recording's [exported report](assets/london.html) is plain HTML, opened in
any browser.

## Build with it

The engine is an embedding surface: an application that links the `MAD` framework, a database driver (`MADMySQL`, `MADPostgres`, `MADTdsClient`, or the built-in SQLite driver), and `MADSqlite3` for the local row cache has relational reporting with no server in the loop. The `mad` CLI is that engine wearing a command line — `inspect`, `schema`, `query`, `refresh`, `export`, `write`, and the `serve` JSON protocol. Stable v0.8.0 has the original eight commands (`inspect`, `schema`, `query`, `refresh`, `export`, `write`, `serve`, `version`); unreleased current `master` also adds discovery, standalone MADQL with modern revision-5 document persistence and typed parameters (`run`/`check`/`plan`, `madql save|emit|apply`, `check --for-save`, `refresh`/`export --param/--params`) plus the remaining legacy `MADQL 1;` editing boundary, and Stage 2 authoring (`create`, `layout`, `labels`, `sources`, `compose`, `diff`). Drivers and export formats self-register (`MADDatabaseDriverRegistry`, `MADReportExporterRegistry`), so adding a data source or an output format is a subclass, not a fork; a composed document refreshes through `MADOperationRefreshComposed`, the same path the apps use. Twelve of the thirteen frameworks are UIKit-free and build headlessly, and the Linux suites run headlessly in Docker.

Start at the [developer hub](developers/) for the embedding surface and the [build-and-verify](developers/#build-and-verify) commands, then read the [CLI guide](developers/cli.html), the [driver-authoring tutorial](tutorials/driver-authoring.html), and the [data-object design](developers/data-object.html). The repository [README](https://github.com/mthomason/MAD#try-it-in-a-minute) carries the one-minute quick start, and [`mad-action`](https://github.com/mthomason/mad-action) runs a checked-in `.mad` in GitHub Actions.

## Contribute

MAD is one maintainer and an open development process; contributions of every size are welcome. Good first lanes:

* **Docs** — a correction, a clearer example, or a translation fix.
* **Tests** — a test that pins a real bug, with the failure understood before the fix.
* **An exporter** — a new output format through `MADReportExporterRegistry`.
* **A driver fix** — an improvement to the existing MySQL, SQL Server, PostgreSQL, or SQLite driver. A brand-new driver is a larger task; the [tutorial](tutorials/driver-authoring.html) walks it through.

Look for the [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) label, ask in [Discussions](https://github.com/mthomason/MAD/discussions), and read [CONTRIBUTING.md](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md) before your first pull request.

## For agents

An AI agent should start with [AGENTS.md](https://github.com/mthomason/MAD/blob/master/AGENTS.md) and the repository skills: [`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md) routes a change to the cheapest verification that can pass or fail because of it, and [`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md) ports a source file into the headless engine. The good first tasks are the human lanes above: a docs correction, a test that pins a bug, or a small exporter. Other repository skills: [`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md), [`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md), and [`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md).

## Why MAD

* **Interoperable by contract.** A `.mad` file packages the schema contract, the query AST, and the presentation layout into one inspectable, diffable artifact that produces byte-identical SQL and exports across Apple, Windows, and Linux.
* **Written, not assembled.** The SQL generation, the SQL parser, the data-table engine, the store, the layout model, and the renderer are first-party Objective-C across thirteen frameworks. Third-party code is limited to the wire — MariaDB Connector/C, FreeTDS, `libpq`, SQLite — plus `libarchive`/`bzip2` and `zint` for barcodes.
* **Mobile-first, embeddable, and portable.** A refresh reads the result set once into a SQLite row cache (`MADDataTableFast`) and computes groupings and aggregates from there, so paginated rendering stays fast on a phone; twelve of the thirteen frameworks are UIKit-free and run their suites on Linux in Docker.

## The `.mad` format

Read the [introduction to the specification](README.html) first, or jump to a chapter:

[What a document is](01-document.html) ·
[The container](02-container.html) ·
[The store](03-store.html) ·
[Reading and writing](04-reading-writing.html) ·
[Companion files](05-companion-files.html) ·
[Hazards](06-hazards.html) ·
[Normative `v1`](07-normative.html) ·
[Open questions](08-open-questions.html) ·
[Verification](09-verification.html)

## The direction

[Vision](vision.html) — from reports to composable data objects, multi-source
queries materialized locally, an embedded and headless engine, presentation
beyond the paper paradigm, and AI-authored, editable documents.

---

The **MAD Designer** app — the report designer built on this engine — has
its own site at [mad.everydayapps.com](https://mad.everydayapps.com/).
