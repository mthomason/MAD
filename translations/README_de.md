[English](../README.md) | [简体中文](README_zh.md) | [日本語](README_ja.md) | [Português (Brasil)](README_pt-BR.md) | **Deutsch** | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="MAD Designer-Symbol" width="44" height="44" align="absmiddle" /></a> MAD (Mobile Analytics Document)

[![Linux verification](https://github.com/mthomason/MAD/actions/workflows/linux.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/linux.yml) [![Windows verification](https://github.com/mthomason/MAD/actions/workflows/windows.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/windows.yml) [![macOS verification](https://github.com/mthomason/MAD/actions/workflows/macos.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/macos.yml)

[![MIT-Lizenz](https://img.shields.io/github/license/mthomason/MAD?label=Lizenz)](../LICENSE) [![Neueste Version](https://img.shields.io/github/v/release/mthomason/MAD?label=Neueste%20Version)](https://github.com/mthomason/MAD/releases/latest)

**Ein offenes Format und eine einbettbare Engine für relationales Reporting — hier ist jeder Bericht ein portabler Abfragegraph, eine materialisierte SQLite-Tabelle und ein parametrisches Layout, und ein Kompositionsbericht verknüpft mehrere Berichte aus verschiedenen Datenbanken in einem Dokument.**

## Was MAD ist

Eine `.mad`-Datei enthält die gesamte Definition eines Berichts — den Schema-Snapshot der Datenbank, den relationalen Abfragegraphen (Tabellen, Joins, Prädikate, Gruppierungen) und den bandbasierten Layoutbaum — in einem einzigen portablen Container, sauber getrennt von den Daten, die sie anzeigt. Sie ist kein statischer Ausdruck und kein Zeilendump: Sie ist ein deklaratives Dokument, das jede Laufzeitumgebung, die `.mad` spricht, öffnen, inspizieren, in SQL kompilieren, aktualisieren und rendern kann. Der Container ist ein versionierter SQLite-Speicher in einem bzip2-tar-Archiv, typischerweise deutlich unter 100 KB, und zum Öffnen braucht es weder ein Apple-Framework noch einen Reporting-Server.

Beim Aktualisieren validiert die Engine den Abfragegraphen gegen den Schema-Snapshot des Dokuments, kompiliert deterministisches SQL für die Zieldatenbank und liest die Ergebnismenge einmal in eine lokale SQLite-Tabelle (`MADDataTableFast`). Gruppierungen, Sortierschlüssel und Kopf-/Fußzeilenaggregate (`SUM`, `COUNT`, `AVG`, `MIN`, `MAX`) werden aus dieser Tabelle in zwei Durchläufen berechnet, sodass erneutes Rendern und Neupaginierung niemals die entfernte Datenbank erneut abfragen — ein Telefon oder ein kleiner Container kann einen Bericht mit hunderttausend Zeilen paginieren, ohne den Datensatz im Speicher zu halten.

Ein **Kompositionsbericht** kombiniert andere Berichte in einem Dokument. Jede Quelle ist ein vollständiger Bericht — Abfrage, Layout und Zeilen —, der mit ihren eigenen Zugangsdaten gegen ihre eigene Datenbank ausgeführt wird; das Ergebnis verknüpft die materialisierten Tabellen lokal in SQLite. Eine portable `.mad`-Datei kann MySQL, PostgreSQL, SQL Server und SQLite umspannen, ohne Föderationsserver, ohne gemeinsames Warehouse und ohne einen zweiten zu pflegenden SQL-Dialekt. Komposition gibt es in MAD Designer für macOS und Windows; die iOS-App erstellt noch keine Kompositionen.

## In einer Minute ausprobieren

* **macOS** (12.0+, Apple Silicon) — App 0.8.0: `brew install --cask mthomason/tap/mad-designer`, oder laden Sie die [DMG](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / das [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip) herunter. Bei einem direkten Download führen Sie nach dem Kopieren nach `/Applications` einmal `xattr -cr "/Applications/MAD Designer.app"` aus. Siehe [die macOS-Anleitung](../docs/de/macos.md).
* **Windows** (10 1903+, 11, 64 Bit) — App 0.8.0: Laden Sie das [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-Windows-0.8.0.zip) herunter. Es ist unsigniert, daher fragt SmartScreen nach — wählen Sie Weitere Informationen → Trotzdem ausführen. Eigenständig; keine .NET-Installation. Siehe [die Windows-Anleitung](../docs/de/windows.md).
* **Beispielberichte** — [MAD-Samples-0.8.0.zip](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Samples-0.8.0.zip), oder das eingecheckte [`Samples/Reports/`](../Samples/README.md).
* **Linux-CLI** (amd64, Docker) — laden Sie [mad-linux-amd64.tar.gz](https://github.com/mthomason/MAD/releases/download/v0.8.0/mad-linux-amd64.tar.gz) herunter, dann laden und starten Sie das Image:

	```sh
	docker load -i mad-linux-amd64.tar.gz
	docker run --rm -v "$PWD:/docs:ro" mad-cli:0.8.0 mad inspect /docs/Samples/Reports/Chinook-Standard.mad
	```

Öffnen Sie `Samples/Reports/Chinook-Standard.mad` in MAD Designer und drücken Sie **Refresh**. Das SQLite-Beispiel braucht weder einen Datenbankserver noch Zugangsdaten. Der veröffentlichte Download ist App 0.8.0 / Engine 9.1 (r5164).

**Plattformen.** Die Apps laufen unter macOS, Windows und iOS (iOS ist zwischen Releases und kehrt Anfang 2027 zurück). Die headless Engine und die `mad`-CLI werden unter Linux und Windows unterstützt. Unter macOS baut `./Mac/build.sh --cli` ein natives `mad` (macOS 12+, arm64) in `Mac/build/mad-cli`, und die paketierte App trägt dieselbe Binärdatei unter `MAD Designer.app/Contents/MacOS/mad`; der ältere Entwickler-Build über den iOS-Simulator (`CLI/build.sh`) bleibt für Abhängigkeitstests.

## In Aktion

MAD Designer für macOS: der Abfragedesigner und der Berichtsdesigner. Klicken Sie auf ein Vorschaubild, um das Bild in voller Größe zu sehen.

<table>
<tr>
<td><a href="../docs/assets/macos-native-mad-query-de.webp"><img src="../docs/assets/macos-native-mad-query-de.webp" width="250" alt="Der MAD Query-Abfragedesigner in der nativen macOS-Anwendung"></a></td>
<td><a href="../docs/assets/macos-native-mad-designer-de.webp"><img src="../docs/assets/macos-native-mad-designer-de.webp" width="250" alt="Der MAD Designer-Berichtsdesigner in der nativen macOS-Anwendung"></a></td>
</tr>
</table>

**MAD Designer für iOS** — von der Auswahl einer Datenquelle bis zum fertigen Bericht in MAD Viewer (28 Sekunden):

<a href="https://docs.everydayapps.com/assets/app-preview.mp4"><img src="../docs/assets/app-preview-poster.png" width="180" alt="App-Vorschauvideo von MAD Designer für iOS"></a>

**Dieselbe Engine headless unter Linux** — `inspect`, `schema`, `query`, `refresh` und `export` über die `mad`-CLI, ohne Reporting-Server:

<img src="../docs/assets/mad-cli-demo.gif" width="640" alt="Die mad-CLI beim Inspizieren, Abfragen, Aktualisieren und Exportieren eines .mad-Dokuments">

Lesen Sie [die Kompositionsanleitung](../docs/de/composition.md) für das Modell, den Arbeitsablauf und die aktuellen Grenzen.

## Damit bauen

Die Engine ist eine Einbettungsoberfläche: Eine Anwendung, die `MAD`, einen Datenbanktreiber und `MADSqlite3` linkt, hat relationales Reporting ohne Server im Spiel. Die `mad`-CLI ist diese Engine in Kommandozeilengewand — `inspect`, `schema`, `query`, `refresh`, `export`, `write` und das JSON-Protokoll `serve`. Treiber und Exportformate registrieren sich selbst (`MADDatabaseDriverRegistry`, `MADReportExporterRegistry`), sodass das Hinzufügen einer Datenquelle oder eines Ausgabeformats eine Unterklasse ist, kein Fork; ein zusammengesetztes Dokument wird über `MADOperationRefreshComposed` aktualisiert, denselben Pfad, den die Apps verwenden. Zwölf der dreizehn Frameworks sind frei von UIKit und lassen sich headless bauen, und die Linux-Suite führt 132 Suiten und 1.414 Tests aus.

Beginnen Sie beim [Entwickler-Hub](../docs/de/developers/), und lesen Sie dann die [CLI-Anleitung](../docs/de/developers/cli.md), das [Tutorial zum Schreiben von Treibern](../docs/de/tutorials/driver-authoring.md) und den [Entwurf für das Datenobjekt](../docs/de/developers/data-object.md).

## Mitmachen

MAD ist ein Maintainer und ein offener Entwicklungsprozess; Beiträge jeder Größe sind willkommen. Gute erste Bereiche:

* **Dokumentation** — eine Korrektur, ein klareres Beispiel oder eine Übersetzungskorrektur.
* **Tests** — ein Test, der einen echten Fehler festnagelt, mit dem vor der Korrektur verstandenen Fehlschlag.
* **Ein Exporter** — ein neues Ausgabeformat über `MADReportExporterRegistry`.
* **Eine Treiberkorrektur** — eine Verbesserung am vorhandenen MySQL-, SQL Server-, PostgreSQL- oder SQLite-Treiber. Ein ganz neuer Treiber ist eine größere Aufgabe; das [Tutorial](../docs/de/tutorials/driver-authoring.md) führt durch.

Suchen Sie nach dem Label [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22), fragen Sie in den [Diskussionen](https://github.com/mthomason/MAD/discussions) und lesen Sie [CONTRIBUTING.md](CONTRIBUTING_de.md) vor Ihrem ersten Pull Request. Agenten beginnen mit [AGENTS.md](../AGENTS.md) und den Repository-Skills: [`mad-verify`](../.claude/skills/mad-verify/SKILL.md) leitet eine Änderung zur günstigsten Verifikation, die wegen ihr bestehen oder scheitern kann, und [`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md) portiert eine Quelldatei in die headless Engine. Weitere Repository-Skills: [`mad-performance`](../.claude/skills/mad-performance/SKILL.md), [`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md) und [`mad-docs`](../.claude/skills/mad-docs/SKILL.md).

## Support und Lizenz

MAD ist freie Software und bleibt frei, gepflegt von einem Maintainer. Wenn es Ihrem Team Zeit spart, [sponsern Sie die Arbeit](https://github.com/sponsors/mthomason) — und so oder so: danke.

MIT — siehe [LICENSE](../LICENSE). Die Lizenz deckt die Software ab; die Namen „MAD“, „MAD Designer“ und „MAD Viewer“, die App-Symbole und das übrige Produkt-Artwork sowie die Vorschau-Medien der App gehören dem Autor und sind von ihr ausgeschlossen (siehe [NOTICE](../NOTICE)).

Die Dokumentationsseite ist <https://docs.everydayapps.com>. Für die Tiefe, die diese Seite auslässt, lesen Sie die [`.mad`-Spezifikation](../docs/de/README.md), die [Architektur-Aufzeichnungen](../docs/de/developers/), die Build-Anleitungen für [Linux](../docs/de/developers/build/linux.md) und [Windows](../docs/de/developers/build/windows.md), [Datenschutz](https://mad.everydayapps.com/privacy.html) und die [Vision](../docs/de/vision.md); die App-Anleitungen für [macOS](../docs/de/macos.md) und [Windows](../docs/de/windows.md) sind oben verlinkt.
