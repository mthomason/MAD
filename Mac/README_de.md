[English](README.md) | [简体中文](README_zh.md) | [日本語](README_ja.md) | [Português (Brasil)](README_pt-BR.md) | **Deutsch** | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="MAD Designer-Symbol" width="44" height="44" align="absmiddle" /></a> Mac — die native macOS-Anwendung (`AppKit`)

`Mac/` enthält das native macOS-Frontend (`AppKit`, SDK `macosx`,
`MACOSX_DEPLOYMENT_TARGET = 12.0`) für **MAD Designer**, gebaut auf den zwölf
multiplattformfähigen MAD-Frameworks (`MADFoundation`, `MADDataStructures`,
`MADCocoaExtensions`, `MADFileManager`, `MADAPI`, `MADSqlite3`, `MADTds`,
`MADTdsClient`, `MADMySQL`, `MADPostgres`, `MADBarcodes` und `MAD`) und den zehn
universellen (`arm64` + `x86_64`) statischen C-Bibliotheken, die `Compressor`
baut.

Für die benutzerseitige Übersicht der Arbeitsbereiche und Screenshots siehe
[`docs/macos.md`](../docs/de/macos.md). Für den Framework-für-Framework-Audit der
Portabilität und das Architekturprotokoll siehe
[`docs/developers/build/macos.md`](../docs/developers/build/macos.md).

## Eine vorgebaute Version installieren

```sh
brew install --cask mthomason/tap/mad-designer
```

Oder laden Sie [**MAD-Designer-macOS.dmg**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [**MAD-Designer-macOS.zip**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip) aus dem [Release `v0.8.0`](https://github.com/mthomason/MAD/releases/tag/v0.8.0) herunter. Diese Version: **App 0.8.0 / Engine 9.1 (r5164)**.

## Aus dem Quellcode bauen und ausführen

```sh
./Mac/build.sh                     # build 12 macOS frameworks + Mac/build/MAD Designer.app
./Mac/build.sh --no-frameworks     # rebuild only MAD Designer.app (fast iteration)
./Mac/build.sh --smoke-test        # build and run the end-to-end macOS smoke suite
./Mac/build.sh --package           # create Mac/build/MAD-Designer-macOS.zip and .dmg
```

Sie können die Anwendung auch direkt in Xcode bauen, ausführen und debuggen, indem
Sie `Reports.xcworkspace` öffnen, das gemeinsame Scheme **`MAD Designer Mac`**
auswählen und als Ziel **My Mac** wählen.

## Das Kommandozeilenwerkzeug

`./Mac/build.sh --cli` baut das native `mad` aus demselben `CLI/Source`-Baum, den die Linux- und Windows-Builds kompilieren, gelinkt gegen die zwölf `macosx`-Frameworks und unter Verwendung von `MADHeadlessDocument`. Der Standard-Build baut auch zuerst die Frameworks; fügen Sie `--no-frameworks` hinzu, um die bereits in den Derived-Data-Produkten vorhandenen wiederzuverwenden.

Die Ausgabe ist `Mac/build/mad-cli/`:

* `mad` — die ausführbare Datei, mit `-rpath @executable_path/Frameworks`;
* `Frameworks/` — die zwölf Framework-Bundles, die die Binärdatei linkt;
* `MADBuildInfo.plist` — die generierte Identität, die `mad version` meldet;
* `Resources/Messages.json` — die englische Meldungsregistratur und die fünf Übersetzungen.

Installieren Sie sie mit `--install-cli DIR` unter einem Präfix:

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

Die Installation schreibt `DIR/bin/mad` und `DIR/bin/MADBuildInfo.plist`, `DIR/lib/mad/Frameworks` und `DIR/share/mad/messages/Messages.json`; `DIR/bin/Frameworks` ist ein relativer Symlink auf das Bibliotheksverzeichnis, sodass die Binärdatei aus dem Präfix ohne eine Umgebungsvariable läuft.

Das App-Bundle, das `--smoke-test` oder `--package` baut, trägt das Kommandozeilenwerkzeug ebenfalls unter `MAD Designer.app/Contents/MacOS/mad`, mit dem Meldungskatalog in `Contents/Resources/Messages.json` und seiner Identität in `Contents/MacOS/MADBuildInfo.plist`. Die App und die Terminal-Installation sind dieselben CLI-Quellen und dieselben gebündelten Frameworks.

Drei Testskripte decken die CLI ab. Sie brauchen keinen Simulator und keinen Datenbankserver:

```sh
CLI/Tests/run-cli-tests.sh            # Stage 1 process checks against Mac/build/mad-cli/mad
CLI/Tests/run-output-tests.sh         # table and row-writer tests
CLI/Tests/run-localization-tests.sh   # locale selection and the message registry
```

`run-cli-tests.sh` nimmt einen optionalen Pfad zu `mad` oder `MAD_BIN`; es setzt `MAD_CLI_MESSAGES` auf `CLI/Resources/Messages.json`, sofern die Variable nicht bereits gesetzt ist, und `MAD_TEST_DOC` wählt das Dokument aus, das es kopiert und aktualisiert (standardmäßig das eingecheckte `Samples/Reports/Chinook-Standard.mad`).

## Aufbau

* `Mac/Source/` — `AppKit`-Anwendung, `NSDocument`-Architektur und die drei
  Arbeitsbereiche:
  * `MADMacAppDelegate.{h,m}` — Anwendungslebenszyklus, Registrierung von
    Treibern/Konvertern und Hauptmenüleiste (`MAD Designer`, `File`, `Edit`,
    `View`, `Report`, `Window`, `Help`).
  * `MADMacAboutWindowController.{h,m}` — natives Fenster **About MAD Designer**, das
    die Engine-Version (`MADMeta.plist`) und die Version der macOS-Anwendung
    (`CFBundleShortVersionString`) als getrennte Werte zeigt; mit `Overview`,
    `License & Notice` und `Acknowledgements` (Komponenten-Seitenleiste und
    eingebettete Lizenztexte von Drittanbietern).
  * `MADMacDocumentController.{h,m}` — Unterklasse von `NSDocumentController`, die
    den Standard-Öffnen-Dialog mit `.mad`-`UTType`-Filtern
    (`com.everydayapps.productivity.mad` und `com.thomason.report.mad`) und einer
    primären Schaltfläche **New Document** konfiguriert.
  * `MADMacDocument.{h,m}` — `NSDocument`-Wrapper über `MADHeadlessDocument`,
    `MADDesignerLayout` (`NSUndoManager`), `MADSectionsLayout`, asynchronem Refresh
    (`MADOperationQueue`) und Export.
  * `MADMacWindowController.{h,m}` — Hauptdokumentfenster mit dem zentrierten
    segmentierten Steuerelement **Workspace** (`MAD Query`, `MAD Designer`,
    `MAD Viewer`).
  * `MADMacConnectionWindowController.{h,m}` — Assistent für
    Datenbankverbindung und Schema-Import mit Unterstützung für SQLite, MySQL,
    Microsoft SQL Server und PostgreSQL sowie Zugangsdatenspeicherung über
    `MADKeyChain`.
  * `MADMacQueryViewController.{h,m}` — Arbeitsbereich **MAD Query** mit der
    visuellen Tabellen-/Join-Leinwand (`MADMacQueryCanvasView`,
    `MADMacQueryTableCardView`, `MADMacQueryLinksOverlayView`), Popovern für
    Filter/Gruppierungen und dem SQL-Query-Editor über die volle Breite
    (`MADSQLParser` / `MADSQLQueryCompiler`).
  * `MADMacDesignerViewController.{h,m}` & `MADMacDesignerCanvasView.{h,m}` —
    Arbeitsbereich **MAD Designer** mit Elementpalette, interaktiver Page &
    Section Minimap (`MADMacDesignerMinimapView`), Gliederung Report Bands,
    Drag-Quelle Query Fields, zoombarer/mit Linealen versehener Design-Leinwand und
    zweikartigem Inspector rechts.
  * `MADMacViewerViewController.{h,m}` — Arbeitsbereich **MAD Viewer** mit
    Papierformat-Auswahl (`MTPaper`), Refresh, Zoom/Seitennavigation, gerahmter
    `PDFView`-Darstellung, Statusleiste, Drucken über `NSPrintOperation` und
    Export in 7 Formaten (`PDF`, `HTML`, `HTML Flow`, `CSV`, `JSON`, `JSON
    Report`, `Plain Text`).
* `Mac/Resources/Info.plist` — Bundle-Metadaten und Deklarationen für
  `.mad`-Dokumenttypen / UTIs.
* `Mac/Tests/MADMacSmokeTest.m` — End-to-End-Verifikationsprogramm, das
  Bundle-Struktur, Schema-Import, visuelles Abfragedesign, SQL-Eingabe, Änderungen
  an Designer-Leinwand/Minimap/Inspector, Rückgängig/Wiederholen, Datenaktualisierung
  und alle sieben Exportformate durchläuft.
