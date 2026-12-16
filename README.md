**English** | [简体中文](translations/README_zh.md) | [日本語](translations/README_ja.md) | [Português (Brasil)](translations/README_pt-BR.md) | [Deutsch](translations/README_de.md) | [Español](translations/README_es.md)

# <a href="StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="docs/assets/mad-designer-macos-icon-256.png" alt="MAD Designer icon" width="44" height="44" align="absmiddle" /></a> MAD (Mobile Analytics Document)

[![Linux verification](https://github.com/mthomason/MAD/actions/workflows/linux.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/linux.yml) [![Windows verification](https://github.com/mthomason/MAD/actions/workflows/windows.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/windows.yml) [![macOS verification](https://github.com/mthomason/MAD/actions/workflows/macos.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/macos.yml)

[![License](https://img.shields.io/github/license/mthomason/MAD?label=License)](LICENSE) [![Latest release](https://img.shields.io/github/v/release/mthomason/MAD?label=Latest%20release)](https://github.com/mthomason/MAD/releases/latest)

**An open format and embeddable engine for relational reporting — where every report is a portable query graph, a materialized SQLite table, and a parametric layout, and a composition report joins several reports from different databases into one document.**

## What MAD is

A `.mad` file holds a report's whole definition — the database schema snapshot, the relational query graph (tables, joins, predicates, groupings), and the banded layout tree — in one portable container, cleanly separated from the data it displays. It is not a static printout and not a row dump: it is a declarative document any runtime that speaks `.mad` can open, inspect, compile to SQL, refresh, and render. The container is a versioned SQLite store inside a bzip2 tar archive, typically well under 100 KB, and opening it needs no Apple framework and no reporting server.

On refresh the engine validates the query graph against the document's schema snapshot, compiles deterministic SQL for the target database, and reads the result set once into a local SQLite table (`MADDataTableFast`). Groupings, sort keys, and header/footer aggregates (`SUM`, `COUNT`, `AVG`, `MIN`, `MAX`) are computed from that table in two passes, so re-rendering and re-pagination never re-query the remote database — a phone or a small container can paginate a hundred-thousand-row report without holding the dataset in memory.

A **Composition Report** combines other reports into one document. Each source is a complete report — query, layout, and rows — executed against its own database with its own credentials; the Result joins the materialized tables locally in SQLite. One portable `.mad` file can span MySQL, PostgreSQL, SQL Server, and SQLite with no federation server, no shared warehouse, and no second SQL dialect to maintain. Composition is in MAD Designer for macOS and Windows; the iOS app does not author compositions yet.

## Try it in a minute

* **macOS** (12.0+, Apple Silicon) — app 0.8.0: `brew install --cask mthomason/tap/mad-designer`, or download the [DMG](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip). For a direct download, run `xattr -cr "/Applications/MAD Designer.app"` once after copying to `/Applications`. See [the macOS guide](docs/macos.md).
* **Windows** (10 1903+, 11, 64-bit) — app 0.8.0: download the [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-Windows-0.8.0.zip). It is unsigned, so SmartScreen will ask — choose More info → Run anyway. Self-contained; no .NET install. See [the Windows guide](docs/windows.md).
* **Sample reports** — [MAD-Samples-0.8.0.zip](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Samples-0.8.0.zip), or the checked-in [`Samples/Reports/`](Samples/README.md).
* **Linux CLI** (amd64, Docker) — download [mad-linux-amd64.tar.gz](https://github.com/mthomason/MAD/releases/download/v0.8.0/mad-linux-amd64.tar.gz), then load and run the image:

	```sh
	docker load -i mad-linux-amd64.tar.gz
	docker run --rm -v "$PWD:/docs:ro" mad-cli:0.8.0 mad inspect /docs/Samples/Reports/Chinook-Standard.mad
	```

Open `Samples/Reports/Chinook-Standard.mad` in MAD Designer and press **Refresh**. The SQLite sample needs no database server and no credentials. The published download is app 0.8.0 / engine 9.1 (r5164).

**Platforms.** The apps run on macOS, Windows, and iOS (iOS is between releases and returns in early 2027). The headless engine and `mad` CLI are supported on Linux and Windows. On macOS, `./Mac/build.sh --cli` builds a native `mad` (macOS 12+, arm64) in `Mac/build/mad-cli`, and the packaged app carries the same binary at `MAD Designer.app/Contents/MacOS/mad`; the older iOS Simulator developer build (`CLI/build.sh`) remains for dependency testing.

## See it

Composition Reports on macOS (top row) and Windows (bottom row): the query designer, the report designer, and the viewer, each over the cross-database sample. Click a thumbnail for the full-size image.

<table>
<tr>
<td><a href="docs/assets/composition/macos-query.webp"><img src="docs/assets/composition/thumbs/macos-query.jpg" width="250" height="150" alt="The macOS query designer joining MySQL, PostgreSQL, and SQL Server sources"></a></td>
<td><a href="docs/assets/composition/macos-designer.webp"><img src="docs/assets/composition/thumbs/macos-designer.jpg" width="250" height="150" alt="The macOS report designer laying out a composition report"></a></td>
<td><a href="docs/assets/composition/macos-viewer.webp"><img src="docs/assets/composition/thumbs/macos-viewer.jpg" width="250" height="150" alt="The macOS viewer rendering a cross-database composition report"></a></td>
</tr>
<tr>
<td><a href="docs/assets/composition/windows-query.webp"><img src="docs/assets/composition/thumbs/windows-query.jpg" width="250" height="150" alt="The Windows query designer joining MySQL, PostgreSQL, and SQL Server sources"></a></td>
<td><a href="docs/assets/composition/windows-designer.webp"><img src="docs/assets/composition/thumbs/windows-designer.jpg" width="250" height="150" alt="The Windows report designer laying out a composition report"></a></td>
<td><a href="docs/assets/composition/windows-viewer.webp"><img src="docs/assets/composition/thumbs/windows-viewer.jpg" width="250" height="150" alt="The Windows viewer rendering a cross-database composition report"></a></td>
</tr>
</table>

**MAD Designer for iOS** — from choosing a data source to reading the finished report in MAD Viewer (28 seconds):

<a href="https://docs.everydayapps.com/assets/app-preview.mp4"><img src="docs/assets/app-preview-poster.png" width="180" alt="MAD Designer for iOS app preview video"></a>

**The same engine headless on Linux** — `inspect`, `schema`, `query`, `refresh`, and `export` through the `mad` CLI, with no reporting server:

<img src="docs/assets/mad-cli-demo.gif" width="640" alt="The mad CLI inspecting, querying, refreshing, and exporting a .mad document">

Read [the composition guide](docs/composition.md) for the model, the workflow, and the current limits.

## Build with it

The engine is an embedding surface: an application that links `MAD`, a database driver, and `MADSqlite3` has relational reporting with no server in the loop. The `mad` CLI is that engine wearing a command line — `inspect`, `schema`, `query`, `refresh`, `export`, `write`, and the `serve` JSON protocol. Drivers and export formats self-register (`MADDatabaseDriverRegistry`, `MADReportExporterRegistry`), so adding a data source or an output format is a subclass, not a fork; a composed document refreshes through `MADOperationRefreshComposed`, the same path the apps use. Twelve of the thirteen frameworks are UIKit-free and build headlessly, and the Linux suite runs 132 suites and 1,414 tests.

Start at the [developer hub](docs/developers/), then read the [CLI guide](docs/developers/cli.md), the [driver-authoring tutorial](docs/tutorials/driver-authoring.md), and the [data-object design](docs/developers/data-object.md).

## Get involved

MAD is one maintainer and an open development process; contributions of every size are welcome. Good first lanes:

* **Docs** — a correction, a clearer example, or a translation fix.
* **Tests** — a test that pins a real bug, with the failure understood before the fix.
* **An exporter** — a new output format through `MADReportExporterRegistry`.
* **A driver fix** — an improvement to the existing MySQL, SQL Server, PostgreSQL, or SQLite driver. A brand-new driver is a larger task; the [tutorial](docs/tutorials/driver-authoring.md) walks it through.

Look for the [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22) label, ask in [Discussions](https://github.com/mthomason/MAD/discussions), and read [CONTRIBUTING.md](CONTRIBUTING.md) before your first pull request. Agents start with [AGENTS.md](AGENTS.md) and the repository skills: [`mad-verify`](.claude/skills/mad-verify/SKILL.md) routes a change to the cheapest verification that can pass or fail because of it, and [`mad-headless-port`](.claude/skills/mad-headless-port/SKILL.md) ports a source file into the headless engine. Other repository skills: [`mad-performance`](.claude/skills/mad-performance/SKILL.md), [`mad-pr-workflow`](.claude/skills/mad-pr-workflow/SKILL.md), and [`mad-docs`](.claude/skills/mad-docs/SKILL.md).

## Support and licence

MAD is free software and stays free, kept by one maintainer. If it saves your team time, [sponsor the work](https://github.com/sponsors/mthomason) — and thank you either way.

MIT — see [LICENSE](LICENSE). The licence covers the software; the names "MAD", "MAD Designer", and "MAD Viewer", the app icons and other product artwork, and the app preview media are the author's and are excluded from it (see [NOTICE](NOTICE)).

The documentation site is <https://docs.everydayapps.com>. For the depth left out of this page, read the [`.mad` specification](docs/README.md), the [architecture records](docs/developers/), the [Linux](docs/developers/build/linux.md) and [Windows](docs/developers/build/windows.md) build guides, [privacy](https://mad.everydayapps.com/privacy.html), and the [vision](docs/vision.md); the [macOS](docs/macos.md) and [Windows](docs/windows.md) app guides are linked above.
