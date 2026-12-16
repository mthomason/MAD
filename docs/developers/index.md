---
layout: default
title: Developers
description: "Embed the MAD engine, use the mad CLI, add a driver or an export format, build the headless engine, and understand the .mad format."
---

# Developers

MAD is an embedded relational reporting engine: a portable `.mad` document, a
first-party Objective-C engine, and a `mad` command-line tool that runs the same
engine headless on Linux and Windows and natively on macOS. These pages are
organised by what you want to do.

**Contributing?** Read
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
for the prerequisites, the green baseline, and the first-task lanes. **An AI
agent?** Start with
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md) and the
repository skills under [`.claude/skills/`](https://github.com/mthomason/MAD/tree/master/.claude/skills):
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md),
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md),
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md),
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md), and
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md).

## Embed the engine

An application that links the `MAD` framework, a database driver (`MADMySQL`,
`MADPostgres`, `MADTdsClient`, or the SQLite driver in `MADSqlite3`), and
`MADSqlite3` for the local row cache has relational reporting with no server in
the loop. Open a document, refresh it through the shared operation chain, and
export it through the format registry:

```objc
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporting.h>
#import <MADFoundation/MADOperationQueue.h>

NSError *error = nil;
id <MADDocumentDataProtocol> document =
	[MADHeadlessDocument documentWithContentsOfURL: url error: &error];
if (document == nil) { /* report error */ }

MADOperationQueue *queue = [[MADOperationQueue alloc] init];
queue.maxConcurrentOperationCount = 1;

MADOperationRefreshInitializeMainDataTable *initializeTable =
	[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];
MADOperationRefreshInitialize *initialize =
	[[MADOperationRefreshInitialize alloc] initWithDocument: document];
MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument: document];

[initialize addDependency: initializeTable];
[refresh addDependency: initializeTable];
[refresh addDependency: initialize];

[queue addOperation: initializeTable];
[queue addOperation: initialize];
[queue addOperation: refresh];

// The operations are asynchronous; turn the run loop until they finish, as the CLI does.
while (queue.operationCount > 0) {
	@autoreleasepool {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
}
if (refresh.errors.count > 0) { /* report refresh.errors.firstObject */ }

Class <MADReportExporting> exporterClass =
	[MADReportExporterRegistry exporterClassForFormat: @"html"];
id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
[exporter exportDocument: document
				   toURL: outURL
				 options: MADReportExportOptionsNone
				   error: &error];
```

That is the CLI's own path:
[`CLI/Source/MADCLIDocument.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIDocument.m)
builds exactly this chain, and
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)
looks the exporter up by name instead of naming a class (`MADCLIExportCommand`). A document whose source
needs credentials adds an operation that adopts
`MADOperationHoldsCredentialsProtocol` as a dependency of the refresh operation,
the way the CLI's `MADCLICredentialsOperation` does. A composed document takes
`MADOperationRefreshComposed`; `+[MADOperationRefresh documentUsesComposedRefresh:]`
is the test.

## Drive the CLI

[The `mad` command-line tool](cli.html) is the same engine with verbs. Current master
ships Stage 2 and Stage 3C: discovery and automation (`help`, `version`, `capabilities`,
`contract`, `completion`, `doctor`, `formats`, `locales`); MADQL (`run`/`check`/`plan`
and the `madql` aliases, modern candidate-2 document persistence at revision 5 through
`madql save`/`emit`/`apply` and `check --for-save`, typed parameters on standalone and
document `refresh`/`export`, and the remaining legacy `MADQL 1;` editing boundary); report
commands (`inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`,
`export`, `write`); the `credentials` family; authoring (`create`, `layout ...`,
`labels ...`, `sources ...`, `compose ...`, `diff`); `demo`; and the `serve` JSON protocol.
The CLI builds natively on macOS (`./Mac/build.sh --cli`), Linux (the runtime image) and
Windows (`mad.exe`). [The first-run tutorial](../tutorials/cli-first-run.html) walks from
`mad demo` through a two-source join, a report refresh, a pinned export and a service map.

The latest stable release, `v0.8.0`, predates these Stage 1/2/3C CLI additions and MADQL;
it ships the original eight-command CLI and the `serve` composition protocol. The design
record, milestone status, remaining Stage 3 work (`job`, `shell`, `mcp`) and proposed
platform adapters are in [the `mad` command interface (design record)](cli-spec.html).

## Add a driver

A database driver is two classes: a `MADDatabase` subclass that returns the
schema and rows, and a `MADDatabaseConnection` subclass that conforms to
`MADDatabaseDriver` and registers with `MADDatabaseDriverRegistry` in `+load`, so
the engine builds it by type without a fork. The
[driver-authoring tutorial](../tutorials/driver-authoring.html) walks the first
driver end to end. The live suites (`MADMySQLLiveTests`,
`MADTdsClientLiveTests`, `MADPostgresLiveTests`) skip when no server is
reachable, so the framework suites stay green without one.

## Add an export format

An export format adopts `MADReportExporting` and registers itself with
`MADReportExporterRegistry` in `+load`; the CLI asks for it by the `--format`
name and nothing else changes. The protocol supplies the format name,
description, file extension, output-path requirement, and an `+isAvailable` gate
for machinery a build may not have. [The CLI guide](cli.html) records the export
seam (`MADReportExporterRegistry`).

## Add an element

A document element is an `RptqDocumentElement` subclass stored in the portable
store and produced through `RptqDocumentElementFactory`; the render half draws it
as a `MADPrintPageElement`, and the designer needs a view for it. Adding one
touches the document model, the designer, and the renderer, so it is an advanced
task rather than a first contribution. Read
[the data-object design](data-object.html) for where the layout sits in the
contract, and [the MADDataTable architecture](architecture/data-table.html) for
how the rows reach it.

## Build and verify

The Apple suites run against one shared derived-data path (the frameworks
reference each other through `BUILT_PRODUCTS_DIR`); choose a simulator by device
id:

```sh
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
	-destination 'platform=iOS Simulator,id=<device-udid>' \
	-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared
```

The headless engine has its own builds:

* [Building the engine on Linux](build/linux.html) — `./Linux/build.sh`, the Docker
  image, the twelve headless frameworks, and their suites.
* [Building the engine on Windows](build/windows.html) — the pinned Clang and
  GNUstep toolchain and `Windows/Engine/build.ps1`.
* [Portability and the native macOS application](build/macos.html) — the
  framework audit and the `AppKit` architecture; `./Mac/build.sh --smoke-test`
  builds and smoke-tests the app.
* [The Compressor static-library build](build/libraries.html) — the third-party
  C libraries and how Xcode reaches them.
* [The headless PDF writer](build/pdf.html) — Cairo, FreeType, and deterministic
  export.
* The applications: [MAD Designer for macOS](../macos.html) and
  [MAD Designer for Windows](../windows.html). The repository READMEs carry the
  [Linux](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
  [macOS](https://github.com/mthomason/MAD/blob/master/Mac/README.md), and
  [Windows](https://github.com/mthomason/MAD/blob/master/Windows/README.md) build
  and layout details.

## Understand the format

* [The `.mad` format specification](../README.html) — what a document is, the
  container, the store, the hazards, and the normative `v1` target.
* [The data object](data-object.html) — a report's definition, schema, and
  result set as one contract, and how composition realizes it.
* [Multi-source reports](multi-source.html) — reports as tables, drivers for
  anything that returns a table, and same-document composition.
* [Data sources, connections, and credentials](data-sources.html) — what a source
  stores, how each driver reads it, and where credentials come from.
* [Pasting SQL into the query designer](sql-entry.html) — the supported subset,
  the parser, and the apply path.
* [MADQL](madql-spec.html) — the implemented standalone and revision-5 document query
  profiles: grammar, typed parameters, persistence, canonical emission, layout-preserving
  apply, and the remaining legacy `MADQL 1;` boundary; the stable `v0.8.0` release predates
  MADQL.
* [The MADDataTable architecture](architecture/data-table.html) — the data-table
  class cluster across the frameworks.
* [The MADModel layer](architecture/model-layer.html) — the document read-model
  over the `Rptq` entities.
* [MADArrayCaching](architecture/array-caching.html) — the render cache's
  disk-backed array.
* [Composition reports](../composition.html) and [the vision](../vision.html) —
  reports as composable data sources, materialized locally.

## Contribute

MAD is one maintainer and an open development process. The good first lanes are
a docs correction, a test that pins a real bug, a small exporter, or a scoped fix
to an existing driver; a new driver or element is advanced. Read
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
for the prerequisites, the test-first rule, the DCO sign-off, and the Linux gate
when a headless source changes, look for the
[`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)
label, and ask in [Discussions](https://github.com/mthomason/MAD/discussions).
[Satellite repositories](satellites.html) records how `mad-action` and the
container image are published from this repository.

## For agents

An AI agent should begin with
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md), the
repository map and the approval gate. Its skills are
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md),
which routes a change to the cheapest verification that can pass or fail because
of it;
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md),
which ports a source file into the headless engine;
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md),
which protects measured performance;
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md),
which covers the PR lifecycle and evidence; and
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md),
which maintains documentation, localization and registers. The first tasks are the same
as the human lanes: a docs correction, a test that pins a bug, or a small
exporter.
