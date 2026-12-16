---
layout: default
lang: de-DE
title: Entwickler
description: "Binden Sie die MAD-Engine ein, verwenden Sie die mad-CLI, fügen Sie einen Treiber oder ein Exportformat hinzu, bauen Sie die headless Engine und verstehen Sie das .mad-Format."
---

# Entwickler

MAD ist eine eingebettete Engine für relationales Reporting: ein portables `.mad`-Dokument, eine eigenentwickelte Objective-C-Engine und ein Kommandozeilenwerkzeug `mad`, das dieselbe Engine headless unter Linux und Windows und nativ unter macOS ausführt. Diese Seiten sind danach geordnet, was Sie tun möchten.

**Beitragen?** Lesen Sie
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
für die Voraussetzungen, die grüne Basislinie und die ersten Aufgabenbereiche. **Ein KI-Agent?**
Beginnen Sie mit
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md) und den
Repository-Skills unter [`.claude/skills/`](https://github.com/mthomason/MAD/tree/master/.claude/skills):
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md),
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md),
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md),
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md) und
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md).

## Die Engine einbetten

Eine Anwendung, die das Framework `MAD`, einen Datenbanktreiber (`MADMySQL`,
`MADPostgres`, `MADTdsClient` oder den SQLite-Treiber in `MADSqlite3`) und
`MADSqlite3` für den lokalen Zeilen-Cache linkt, hat relationales Reporting ohne
Server im Spiel. Öffnen Sie ein Dokument, aktualisieren Sie es über die gemeinsame
Operationskette und exportieren Sie es über die Format-Registry:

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

Das ist der eigene Pfad der CLI:
[`CLI/Source/MADCLIDocument.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIDocument.m)
baut genau diese Kette, und
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)
schlägt den Exporter nach Namen nach, statt eine Klasse zu benennen (`MADCLIExportCommand`). Ein Dokument,
dessen Quelle Zugangsdaten braucht, fügt eine Operation hinzu, die
`MADOperationHoldsCredentialsProtocol` adoptiert, als Abhängigkeit der Aktualisierungsoperation,
so wie es das `MADCLICredentialsOperation` der CLI tut. Ein zusammengesetztes Dokument nimmt
`MADOperationRefreshComposed`; `+[MADOperationRefresh documentUsesComposedRefresh:]`
ist der Test.

## Die CLI steuern

[Das Kommandozeilenwerkzeug `mad`](cli.html) ist dieselbe Engine mit Verben. Der aktuelle
Master liefert Stage 2 und Stage 3C aus: Discovery und Automatisierung (`help`, `version`,
`capabilities`, `contract`, `completion`, `doctor`, `formats`, `locales`); MADQL
(`run`/`check`/`plan` und die `madql`-Aliase, moderne Kandidat-2-Dokumentpersistenz in
Revision 5 über `madql save`/`emit`/`apply` und `check --for-save`, typisierte Parameter
für eigenständige Befehle sowie `refresh`/`export` von Dokumenten und die verbleibende
Grenze der alten Bearbeitung von `MADQL 1;`); Berichtsbefehle (`inspect`, `schema`,
`describe`, `query`, `validate`, `refresh`, `result`, `export`, `write`); die
`credentials`-Familie; Authoring (`create`, `layout ...`, `labels ...`, `sources ...`,
`compose ...`, `diff`); `demo`; und das JSON-Protokoll `serve`. Die CLI baut nativ unter
macOS (`./Mac/build.sh --cli`), Linux (das Runtime-Image) und Windows (`mad.exe`).
[Das Tutorial für den ersten Lauf](../tutorials/cli-first-run.html) führt von `mad demo`
über einen Zwei-Quellen-Join, eine Berichtsaktualisierung, einen gepinnten Export und
eine Service-Map.

Die neueste stabile Version `v0.8.0` stammt aus der Zeit vor diesen CLI-Ergänzungen der
Stages 1/2/3C und MADQL; sie liefert die ursprünglichen acht Kommandos und das
Kompositionsprotokoll von `serve`. Die Design-Aufzeichnung, der Meilenstein-Status, die
verbleibende Stage-3-Arbeit (`job`, `shell`, `mcp`) und die vorgeschlagenen
Plattformadapter stehen in [der `mad`-Kommando-Schnittstelle (Design-Aufzeichnung)](cli-spec.html).

## Einen Treiber hinzufügen

Ein Datenbanktreiber sind zwei Klassen: eine `MADDatabase`-Unterklasse, die das
Schema und die Zeilen zurückgibt, und eine `MADDatabaseConnection`-Unterklasse, die
`MADDatabaseDriver` entspricht und sich in `+load` bei `MADDatabaseDriverRegistry` registriert, sodass
die Engine ihn nach Typ ohne Fork baut. Das
[Tutorial zum Schreiben von Treibern](../tutorials/driver-authoring.html) führt den ersten
Treiber von Anfang bis Ende durch. Die Live-Suiten (`MADMySQLLiveTests`,
`MADTdsClientLiveTests`, `MADPostgresLiveTests`) werden übersprungen, wenn kein Server
erreichbar ist, sodass die Framework-Suiten ohne einen grün bleiben.

## Ein Exportformat hinzufügen

Ein Exportformat adoptiert `MADReportExporting` und registriert sich in
`+load` bei `MADReportExporterRegistry`; die CLI fragt es über den `--format`-Namen
an, und sonst ändert sich nichts. Das Protokoll liefert den Formatnamen,
die Beschreibung, die Dateiendung, die Anforderung an den Ausgabepfad und ein `+isAvailable`-Gate
für Maschinerie, die ein Build nicht haben muss. [Die CLI-Anleitung](cli.html) hält die
Exportnaht (`MADReportExporterRegistry`) fest.

## Ein Element hinzufügen

Ein Dokumentelement ist eine `RptqDocumentElement`-Unterklasse, die im portablen
Speicher abgelegt und über `RptqDocumentElementFactory` erzeugt wird; die Render-Hälfte zeichnet es
als `MADPrintPageElement`, und der Designer braucht eine Ansicht dafür. Ein Element
hinzuzufügen berührt das Dokumentmodell, den Designer und den Renderer, daher ist es eine fortgeschrittene
Aufgabe statt eines ersten Beitrags. Lesen Sie
[den Entwurf für das Datenobjekt](data-object.html) für den Platz des Layouts im
Vertrag und [die MADDataTable-Architektur](architecture/data-table.html) dafür,
wie die Zeilen dorthin gelangen.

## Bauen und verifizieren

Die Apple-Suiten laufen gegen einen gemeinsamen abgeleiteten Datenpfad (die Frameworks
verweisen über `BUILT_PRODUCTS_DIR` aufeinander); wählen Sie einen Simulator nach
Geräte-ID:

```sh
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
	-destination 'platform=iOS Simulator,id=<device-udid>' \
	-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared
```

Die headless Engine hat eigene Builds:

* [Die Engine unter Linux bauen](build/linux.html) — `./Linux/build.sh`, das Docker-Image,
  die zwölf headless Frameworks und ihre Suiten.
* [Die Engine unter Windows bauen](build/windows.html) — die festgeschriebene Clang- und
  GNUstep-Toolchain und `Windows/Engine/build.ps1`.
* [Portabilität und die native macOS-Anwendung](build/macos.html) — das Framework-Audit und
  die `AppKit`-Architektur; `./Mac/build.sh --smoke-test`
  baut und smoke-testet die App.
* [Der Compressor-Build der statischen Bibliotheken](build/libraries.html) — die C-Bibliotheken
  von Drittanbietern und wie Xcode sie erreicht.
* [Der headless PDF-Writer](build/pdf.html) — Cairo, FreeType und deterministischer
  Export.
* Die Anwendungen: [MAD Designer für macOS](../macos.html) und
  [MAD Designer für Windows](../windows.html). Die READMEs des Repositories enthalten die
  Build- und Layout-Details für [Linux](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
  [macOS](https://github.com/mthomason/MAD/blob/master/Mac/README.md) und
  [Windows](https://github.com/mthomason/MAD/blob/master/Windows/README.md).

## Das Format verstehen

* [Die `.mad`-Formatspezifikation](../README.html) — was ein Dokument ist, der
  Container, der Speicher, die Gefahren und das normative Ziel `v1`.
* [Das Datenobjekt](data-object.html) — Definition, Schema und
  Ergebnismenge eines Berichts als ein Vertrag, und wie die Komposition ihn verwirklicht.
* [Berichte mit mehreren Quellen](multi-source.html) — Berichte als Tabellen, Treiber für
  alles, was eine Tabelle zurückgibt, und die Komposition im selben Dokument.
* [Datenquellen, Verbindungen und Anmeldeinformationen](data-sources.html) — was eine Quelle
  speichert, wie jeder Treiber sie liest und woher die Anmeldeinformationen kommen.
* [SQL in den Abfragedesigner einfügen](sql-entry.html) — die unterstützte Teilmenge,
  der Parser und der Apply-Pfad.
* [MADQL](madql-spec.html) — die implementierten eigenständigen und
  Revision-5-Dokument-Abfrageprofile: Grammatik, typisierte Parameter, Persistenz,
  kanonische Ausgabe, layout-erhaltendes Apply und die verbleibende Grenze der alten
  Bearbeitung von `MADQL 1;`; die stabile Version `v0.8.0` stammt aus der Zeit vor MADQL.
* [Die MADDataTable-Architektur](architecture/data-table.html) — der
  Datenbanktabellen-Klassencluster über die Frameworks hinweg.
* [Die MADModel-Schicht](architecture/model-layer.html) — das Dokument-Read-Modell
  über den `Rptq`-Entitäten.
* [MADArrayCaching](architecture/array-caching.html) — das plattengestützte Array
  des Render-Caches.
* [Kompositionsberichte](../composition.html) und [die Vision](../vision.html) —
  Berichte als kombinierbare Datenquellen, lokal materialisiert.

## Mitwirken

MAD ist ein Maintainer und ein offener Entwicklungsprozess. Die guten ersten Bereiche sind
eine Dokumentationskorrektur, ein Test, der einen echten Fehler festnagelt, ein kleiner Exporter oder eine begrenzte
Korrektur an einem vorhandenen Treiber; ein neuer Treiber oder ein neues Element ist fortgeschritten. Lesen Sie
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
für die Voraussetzungen, die Test-first-Regel, den DCO-Sign-off und das Linux-Gate,
wenn eine headless Quelle sich ändert, suchen Sie das Label
[`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)
und fragen Sie in den [Diskussionen](https://github.com/mthomason/MAD/discussions).
[Satelliten-Repositories](satellites.html) hält fest, wie `mad-action` und das
Container-Image aus diesem Repository veröffentlicht werden.

## Für Agenten

Ein KI-Agent sollte mit
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md), der Repository-Karte und dem Genehmigungsgate, beginnen. Seine Skills sind
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md),
der eine Änderung zur günstigsten Verifikation leitet, die wegen ihr bestehen oder scheitern kann;
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md),
der eine Quelldatei in die headless Engine portiert;
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md),
der gemessene Leistung schützt;
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md),
der den PR-Lebenszyklus und Nachweise abdeckt; und
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md),
der Dokumentation, Lokalisierung und Register pflegt. Die ersten Aufgaben sind dieselben
wie die menschlichen Bereiche: eine Dokumentationskorrektur, ein Test, der einen Fehler festnagelt, oder ein kleiner
Exporter.
