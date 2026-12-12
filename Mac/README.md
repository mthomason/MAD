**English** | [简体中文](README_zh.md) | [日本語](README_ja.md) | [Português (Brasil)](README_pt-BR.md) | [Deutsch](README_de.md) | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="MAD Designer icon" width="44" height="44" align="absmiddle" /></a> Mac — the native macOS (`AppKit`) application

`Mac/` contains the native macOS (`AppKit`, `macosx` SDK, `MACOSX_DEPLOYMENT_TARGET = 12.0`) frontend for **MAD Designer**, built over the twelve multiplatform MAD frameworks (`MADFoundation`, `MADDataStructures`, `MADCocoaExtensions`, `MADFileManager`, `MADAPI`, `MADSqlite3`, `MADTds`, `MADTdsClient`, `MADMySQL`, `MADPostgres`, `MADBarcodes`, and `MAD`) and the ten universal (`arm64` + `x86_64`) static C libraries built by `Compressor`.

For the user-facing workspace overview and screenshots, see [`docs/macos.md`](../docs/macos.md). For the framework-by-framework portability audit and architecture record, see [`docs/developers/build/macos.md`](../docs/developers/build/macos.md).

## Installing a Prebuilt Release

```sh
brew install --cask mthomason/tap/mad-designer
```

Or download [**MAD-Designer-macOS.dmg**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [**MAD-Designer-macOS.zip**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip) from the [`v0.8.0` release](https://github.com/mthomason/MAD/releases/tag/v0.8.0). This release: **app 0.8.0 / engine 9.1 (r5164)**.

## Building & Running from Source

```sh
./Mac/build.sh                     # build 12 macOS frameworks + Mac/build/MAD Designer.app
./Mac/build.sh --no-frameworks     # rebuild only MAD Designer.app (fast iteration)
./Mac/build.sh --smoke-test        # build and run the end-to-end macOS smoke suite
./Mac/build.sh --package           # create Mac/build/MAD-Designer-macOS.zip and .dmg
```

You can also build, run, and debug the application directly in Xcode by opening `Reports.xcworkspace`, selecting the **`MAD Designer Mac`** shared scheme, and choosing the **My Mac** destination.

## The Command-Line Tool

`./Mac/build.sh --cli` builds the native `mad` from the same `CLI/Source` tree the Linux and Windows builds compile, linked against the twelve `macosx` frameworks and using `MADHeadlessDocument`. The default build also builds the frameworks first; add `--no-frameworks` to reuse the ones already in the derived-data products.

The output is `Mac/build/mad-cli/`:

* `mad` — the executable, with `-rpath @executable_path/Frameworks`;
* `Frameworks/` — the twelve framework bundles the binary links;
* `MADBuildInfo.plist` — the generated identity `mad version` reports;
* `Resources/Messages.json` — the English message registry and the five translations.

Install it under a prefix with `--install-cli DIR`:

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

The install writes `DIR/bin/mad` and `DIR/bin/MADBuildInfo.plist`, `DIR/lib/mad/Frameworks`, and `DIR/share/mad/messages/Messages.json`; `DIR/bin/Frameworks` is a relative symlink to the library directory, so the binary runs from the prefix without an environment variable.

The application bundle built by `--smoke-test` or `--package` also carries the command-line tool at `MAD Designer.app/Contents/MacOS/mad`, with the message catalog in `Contents/Resources/Messages.json` and its identity in `Contents/MacOS/MADBuildInfo.plist`. The app and the terminal install are the same CLI sources and the same bundled frameworks.

Three test scripts cover the CLI. They need no simulator and no database server:

```sh
CLI/Tests/run-cli-tests.sh            # Stage 1 process checks against Mac/build/mad-cli/mad
CLI/Tests/run-output-tests.sh         # table and row-writer tests
CLI/Tests/run-localization-tests.sh   # locale selection and the message registry
```

`run-cli-tests.sh` takes an optional path to `mad`, or `MAD_BIN`; it sets `MAD_CLI_MESSAGES` to `CLI/Resources/Messages.json` unless the variable is already set, and `MAD_TEST_DOC` selects the document it copies and refreshes (the checked-in `Samples/Reports/Chinook-Standard.mad` by default).

## Layout

* `Mac/Source/` — `AppKit` application, `NSDocument` architecture, and the three workspaces:
  * `MADMacAppDelegate.{h,m}` — application lifecycle, driver/converter registration, and main menu bar (`MAD Designer`, `File`, `Edit`, `View`, `Report`, `Window`, `Help`).
  * `MADMacAboutWindowController.{h,m}` — native **About MAD Designer** window showing the engine version (`MADMeta.plist`) and the macOS application version (`CFBundleShortVersionString`) as distinct values, with `Overview`, `License & Notice`, and `Acknowledgements` (component sidebar and bundled third-party license texts).
  * `MADMacDocumentController.{h,m}` — `NSDocumentController` subclass configuring the standard Open Panel with `.mad` `UTType` filters (`com.everydayapps.productivity.mad` and `com.thomason.report.mad`) and a primary **New Document** button.
  * `MADMacDocument.{h,m}` — `NSDocument` wrapper over `MADHeadlessDocument`, `MADDesignerLayout` (`NSUndoManager`), `MADSectionsLayout`, asynchronous refresh (`MADOperationQueue`), and export.
  * `MADMacWindowController.{h,m}` — main document window with the centered **Workspace** segmented control (`MAD Query`, `MAD Designer`, `MAD Viewer`).
  * `MADMacConnectionWindowController.{h,m}` — database connection and schema import assistant supporting SQLite, MySQL, Microsoft SQL Server, and PostgreSQL with `MADKeyChain` credential storage.
  * `MADMacQueryViewController.{h,m}` — **MAD Query** workspace with the visual table/join canvas (`MADMacQueryCanvasView`, `MADMacQueryTableCardView`, `MADMacQueryLinksOverlayView`), filter/grouping popovers, and the full-width SQL Query editor (`MADSQLParser` / `MADSQLQueryCompiler`).
  * `MADMacDesignerViewController.{h,m}` & `MADMacDesignerCanvasView.{h,m}` — **MAD Designer** workspace with the element palette, interactive Page & Section Minimap (`MADMacDesignerMinimapView`), Report Bands outline, Query Fields drag source, zoomable/ruled design canvas, and dual-card right inspector.
  * `MADMacViewerViewController.{h,m}` — **MAD Viewer** workspace with paper size selection (`MTPaper`), refresh, zoom/page navigation, framed `PDFView` rendering, status bar, `NSPrintOperation` printing, and 7-format export (`PDF`, `HTML`, `HTML Flow`, `CSV`, `JSON`, `JSON Report`, `Plain Text`).
* `Mac/Resources/Info.plist` — bundle metadata and `.mad` document type / UTI declarations.
* `Mac/Tests/MADMacSmokeTest.m` — end-to-end verification executable exercising bundle structure, schema import, visual query design, SQL entry, designer canvas/minimap/inspector mutations, undo/redo, data refresh, and all seven export formats.
