---
title: Dokumentation
description: >-
  Ein offenes Format und eine einbettbare Engine für relationales Reporting — MAD Designer und MAD Viewer für natives macOS (AppKit), Windows und iOS, die headless mad-CLI für Linux und Windows und die offene .mad-Spezifikation.
image: /assets/og-card.png
lang: de-DE
---

<div class="home-hero">
<h1>Ein offenes Format und eine einbettbare Engine für relationales Reporting</h1>
<p>Jeder Bericht ist ein portabler Abfragegraph, eine materialisierte SQLite-Tabelle und ein parametrisches Layout.</p>
</div>

MAD ist eine eingebettete Plattform für relationales Reporting für Ad-hoc-Abfragen, Berichte und Design: die Apps **MAD Designer** und **MAD Viewer** für natives macOS (`AppKit`), Windows und iOS, die headless Engine und die `mad`-CLI für Linux und Windows sowie das offene Dokumentformat `.mad`. Eine `.mad`-Datei enthält die gesamte Definition eines Berichts — den Schema-Snapshot der Datenbank, den Abfragegraphen (Tabellen, Joins, Prädikate, Gruppierungen) und das bandbasierte Layout seiner Elemente — in unter 100 KB, sauber getrennt von der materialisierten SQLite-Tabelle (`.maddb` + `.mdcache`), die sie beim Aktualisieren erzeugt. Ein **Kompositionsbericht** kombiniert mehrere Berichte — jeder mit eigener Abfrage, eigenem Layout und eigenen Daten — in einem Dokument und verknüpft MySQL, PostgreSQL, SQL Server und SQLite ohne Föderationsserver.

Der Code ist unter
[github.com/mthomason/MAD](https://github.com/mthomason/MAD) MIT-lizenziert;
die Namen und das App-Artwork sind nicht von dieser Lizenz abgedeckt (siehe
[NOTICE](https://github.com/mthomason/MAD/blob/master/NOTICE)).

**Plattformen.** Die Apps laufen unter macOS, Windows und iOS (iOS ist zwischen Releases und kehrt Anfang 2027 zurück). Die headless Engine und die `mad`-CLI werden unter Linux und Windows unterstützt. Unter macOS baut `./Mac/build.sh --cli` ein natives `mad` (macOS 12+, arm64) in `Mac/build/mad-cli`, und die paketierte App trägt dieselbe Binärdatei unter `MAD Designer.app/Contents/MacOS/mad`; der ältere Entwickler-Build über den iOS-Simulator (`CLI/build.sh`) bleibt für Abhängigkeitstests.

## In einer Minute ausprobieren

* **macOS** (12.0+, Apple Silicon) — `brew install --cask mthomason/tap/mad-designer`, oder laden Sie die [DMG]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.dmg) / das [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.zip) herunter. Bei einem direkten Download führen Sie nach dem Kopieren nach `/Applications` einmal `xattr -cr "/Applications/MAD Designer.app"` aus. Siehe [die macOS-Anleitung](macos.html).
* **Windows** (10 1903+, 11, 64 Bit) — Laden Sie das [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-Windows-{{ site.data.versions.release_tag | remove_first: "v" }}.zip) herunter. Es ist unsigniert, daher fragt SmartScreen nach: Wählen Sie Weitere Informationen → Trotzdem ausführen. Eigenständig; keine .NET-Installation. Siehe [die Windows-Anleitung](windows.html).
* **Linux-CLI** (amd64, Docker) — laden Sie [mad-linux-amd64.tar.gz]({{ site.data.versions.release_base_url }}/mad-linux-amd64.tar.gz) herunter, dann laden und starten Sie das Image:

  ```sh
  docker load -i mad-linux-amd64.tar.gz
  docker run --rm -v "$PWD:/docs:ro" mad-cli:{{ site.data.versions.release_tag | remove_first: "v" }} mad inspect /docs/Samples/Reports/Chinook-Standard.mad
  ```

* **Beispielberichte** — öffnen Sie [`Samples/Reports/Chinook-Standard.mad`](https://github.com/mthomason/MAD/tree/master/Samples/Reports) in MAD Designer und drücken Sie **Refresh**. Das SQLite-Beispiel braucht weder einen Datenbankserver noch Zugangsdaten.

Die veröffentlichte Version ist App {{ site.data.versions.release_tag | remove_first: "v" }} / Engine {{ site.data.versions.engine_version }} ({{ site.data.versions.engine_revision }}).

**Sprachen.** Die App-Oberfläche ist in Englisch, vereinfachtem Chinesisch, Japanisch, brasilianischem Portugiesisch, Deutsch und lateinamerikanischem Spanisch verfügbar. Die Übersetzungen sind maschinell unterstützt und können Fehler enthalten; melden Sie sie unter <https://github.com/mthomason/MAD/issues>.

## Helfen Sie, MAD wachsen zu lassen

<div class="cta">
<p><strong>MAD funktioniert heute.</strong> Wenn es einen Platz in Ihrem Werkzeugkasten verdient, hilft ein Stern auf GitHub anderen Entwicklern, es zu finden, und stützt die Entscheidung für die nächste Version. Probieren Sie es mit einer Datenbank aus, die Sie bereits kennen; wenn etwas im Weg steht, sagen Sie uns Bescheid. Dieses Feedback bestimmt, was als Nächstes kommt.</p>
<p class="cta-actions"><a class="cta-primary" href="https://github.com/mthomason/MAD"><span aria-hidden="true">⭐️</span> Repository mit einem Stern markieren</a><a class="cta-secondary" href="https://mad.everydayapps.com/">MAD Designer ausprobieren</a><a class="cta-link" href="https://github.com/mthomason/MAD/issues">Problem melden</a></p>
</div>

## In Aktion

MAD Designer für macOS: der Abfragedesigner und der Berichtsdesigner. Klicken Sie auf ein Vorschaubild, um das Bild in voller Größe zu sehen.

<div class="shot-grid shot-grid--two">
<figure class="shot-card">
<a href="../assets/macos-native-mad-query-de.webp"><img src="../assets/macos-native-mad-query-de.webp" width="250" height="150" alt="Der MAD Query-Abfragedesigner in der nativen macOS-Anwendung"></a>
<figcaption>macOS — Abfragedesigner</figcaption>
</figure>
<figure class="shot-card">
<a href="../assets/macos-native-mad-designer-de.webp"><img src="../assets/macos-native-mad-designer-de.webp" width="250" height="150" alt="Der MAD Designer-Berichtsdesigner in der nativen macOS-Anwendung"></a>
<figcaption>macOS — Berichtsdesigner</figcaption>
</figure>
</div>

Lesen Sie [die Kompositionsanleitung](composition.html) für das Modell, den Arbeitsablauf und die aktuellen Grenzen.

**MAD Designer für iOS**, von der Auswahl einer Datenquelle bis zum fertigen Bericht in MAD Viewer:

<video controls playsinline preload="metadata" width="220"
  poster="../assets/app-preview-poster.png">
  <source src="../assets/app-preview.mp4" type="video/mp4">
  Ihr Browser unterstützt das video-Element nicht; die
  <a href="../assets/app-preview.mp4">App-Vorschau</a> ist eine einfache MP4-Datei.
</video>

**Dieselbe Engine headless unter Linux**, hier mit `inspect`, `schema`, `query`, `refresh` und `export` über die `mad`-CLI, ohne Datenbankserver und ohne Zugangsdaten:

<img src="../assets/mad-cli-demo.gif" width="640" alt="Die mad-CLI beim Inspizieren, Abfragen, Aktualisieren und Exportieren eines .mad-Dokuments">

Der [exportierte Bericht](../assets/london.html) der Aufzeichnung ist reines HTML und lässt sich in jedem Browser öffnen.

## Damit bauen

Die Engine ist eine Einbettungsoberfläche: Eine Anwendung, die das Framework `MAD`, einen Datenbanktreiber (`MADMySQL`, `MADPostgres`, `MADTdsClient` oder den eingebauten SQLite-Treiber) und `MADSqlite3` für den lokalen Zeilen-Cache linkt, hat relationales Reporting ohne Server im Spiel. Die `mad`-CLI ist diese Engine in Kommandozeilengewand — `inspect`, `schema`, `query`, `refresh`, `export`, `write` und das JSON-Protokoll `serve`. Das stabile Release v0.8.0 hat die ursprünglichen acht Kommandos (`inspect`, `schema`, `query`, `refresh`, `export`, `write`, `serve`, `version`); der unveröffentlichte aktuelle Branch `master` ergänzt Discovery, eigenständiges MADQL mit moderner Revision-5-Dokumentpersistenz und typisierten Parametern (`run`/`check`/`plan`, `madql save|emit|apply`, `check --for-save`, `refresh`/`export --param/--params`) sowie die verbleibende Grenze der alten Bearbeitung von `MADQL 1;`, und Stage-2-Verfassen (`create`, `layout`, `labels`, `sources`, `compose`, `diff`). Treiber und Exportformate registrieren sich selbst (`MADDatabaseDriverRegistry`, `MADReportExporterRegistry`), sodass das Hinzufügen einer Datenquelle oder eines Ausgabeformats eine Unterklasse ist, kein Fork; ein zusammengesetztes Dokument wird über `MADOperationRefreshComposed` aktualisiert, denselben Pfad, den die Apps verwenden. Zwölf der dreizehn Frameworks sind frei von UIKit und lassen sich headless bauen, und die Linux-Suiten laufen headless in Docker.

Beginnen Sie beim [Entwickler-Hub](developers/) für die Einbettungsoberfläche und die Befehle zum [Bauen und Verifizieren](developers/), und lesen Sie dann die [CLI-Anleitung](developers/cli.html), das [Tutorial zum Schreiben von Treibern](tutorials/driver-authoring.html) und den [Entwurf für das Datenobjekt](developers/data-object.html). Die [README](https://github.com/mthomason/MAD/blob/master/translations/README_de.md) des Repositories enthält den Ein-Minuten-Schnellstart, und [`mad-action`](https://github.com/mthomason/mad-action) führt eine eingecheckte `.mad` in GitHub Actions aus.

## Mitmachen

MAD ist ein Maintainer und ein offener Entwicklungsprozess; Beiträge jeder Größe sind willkommen. Gute erste Bereiche:

* **Dokumentation** — eine Korrektur, ein klareres Beispiel oder eine Übersetzungskorrektur.
* **Tests** — ein Test, der einen echten Fehler festnagelt, mit dem vor der Korrektur verstandenen Fehlschlag.
* **Ein Exporter** — ein neues Ausgabeformat über `MADReportExporterRegistry`.
* **Eine Treiberkorrektur** — eine Verbesserung am vorhandenen MySQL-, SQL Server-, PostgreSQL- oder SQLite-Treiber. Ein ganz neuer Treiber ist eine größere Aufgabe; das [Tutorial](tutorials/driver-authoring.html) führt durch.

Suchen Sie nach dem Label [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22), fragen Sie in den [Diskussionen](https://github.com/mthomason/MAD/discussions) und lesen Sie [CONTRIBUTING.md](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md) vor Ihrem ersten Pull Request.

## Für Agenten

Ein KI-Agent sollte mit [AGENTS.md](https://github.com/mthomason/MAD/blob/master/AGENTS.md) und den Repository-Skills beginnen: [`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md) leitet eine Änderung zur günstigsten Verifikation, die wegen ihr bestehen oder scheitern kann, und [`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md) portiert eine Quelldatei in die headless Engine. Die ersten Aufgaben sind dieselben wie die menschlichen Bereiche: eine Dokumentationskorrektur, ein Test, der einen Fehler festnagelt, oder ein kleiner Exporter. Weitere Repository-Skills: [`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md), [`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md) und [`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md).

## Warum MAD

* **Interoperabel durch Vertrag.** Eine `.mad`-Datei bündelt den Schema-Vertrag, den Abfrage-AST und das Präsentationslayout in einem einzigen einsehbaren, diffbaren Artefakt, das byte-identisches SQL und byte-identische Exporte auf Apple-, Windows- und Linux-Plattformen erzeugt.
* **Geschrieben, nicht zusammengesetzt.** Die SQL-Generierung, der SQL-Parser, die Datenbanktabellen-Engine, der Speicher, das Layoutmodell und der Renderer sind eigenentwickeltes Objective-C über dreizehn Frameworks. Drittanbieter-Code beschränkt sich auf die Verbindungsebene — MariaDB Connector/C, FreeTDS, `libpq`, SQLite — plus `libarchive`/`bzip2` und `zint` für Barcodes.
* **Mobile-first, einbettbar und portabel.** Eine Aktualisierung liest die Ergebnismenge einmal in einen SQLite-Zeilen-Cache (`MADDataTableFast`) und berechnet Gruppierungen und Aggregate von dort, sodass gerendertes Paging auf einem Telefon schnell bleibt; zwölf der dreizehn Frameworks sind frei von UIKit und führen ihre Suiten unter Linux in Docker aus.

## Das `.mad`-Format

Lesen Sie zuerst die [Einführung in die Spezifikation](README.html), oder springen Sie zu einem Kapitel:

[Was ein Dokument ist](01-document.html) ·
[Der Container](02-container.html) ·
[Der Speicher](03-store.html) ·
[Lesen und Schreiben](04-reading-writing.html) ·
[Begleitdateien](05-companion-files.html) ·
[Gefahren](06-hazards.html) ·
[Normativ `v1`](07-normative.html) ·
[Offene Fragen](08-open-questions.html) ·
[Verifikation](09-verification.html)

## Die Richtung

[Vision](vision.html) — von Berichten zu kombinierbaren Datenobjekten, lokal materialisierten Abfragen mit mehreren Quellen, einer eingebetteten und headless Engine, Präsentation jenseits des Papierparadigmas und KI-verfassten, editierbaren Dokumenten.

---

Die App **MAD Designer** — der auf dieser Engine gebaute Berichtsdesigner — hat ihre eigene Website unter [mad.everydayapps.com](https://mad.everydayapps.com/).
