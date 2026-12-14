---
layout: default
lang: de-DE
title: "Die `mad`-Kommandozeilenschnittstelle (Entwurf)"
description: "Ein Arbeitsentwurf des vorgeschlagenen Headless-Kommandovertrags: Discovery, Szenarien, Layout, Zugangsdaten und Plattformmachbarkeit."
---

# Die `mad`-Kommandozeilenschnittstelle (Entwurf)

**Status (2026-12-13).** Stage 2 liefert die in diesem Entwurf vorgeschlagene Verfassungsoberfläche aus; Jobs, Shell und MCP bleiben Stage 3. Die folgende
Tabelle hält den Meilenstein-Status fest; der danach folgende Vorschlagstext bleibt als
Design-Aufzeichnung erhalten. Die ausgelieferte Kommandooberfläche, die Optionen und die
Ausgabe sind in [`cli.md`](cli.html) dokumentiert.

| Meilenstein | Status | Was ausgeliefert wird |
|---|---|---|
| M1a Discovery und Betrieb | **Ausgeliefert** | Ergänzungen an `version`, `inspect`/`describe`/`query`/`refresh`/`result`-JSON, Zugangsdaten, `result` und Generations-Pins |
| M1b eigenständiges MADQL | **Ausgeliefert** | `run`/`check`/`plan` (`madql`-Aliase), `sources list/show/test/schema`, `demo` |
| M1b Abfragetext für vorhandene Dokumente | **Ausgeliefert** | `madql emit`, `madql apply`, `madql save` |
| M2 Authoring per Text | **Ausgeliefert** | `create`, `layout check/apply`, Kompositionsverben |
| M3 native macOS-CLI | **Ausgeliefert** | `Mac/build.sh --cli`, `--install-cli DIR`, die Binärdatei in `MAD Designer.app` |
| M3 iOS-Adapter | Vorgeschlagen | App-Intent-/Shortcuts-Dokumentaktion |
| Zugangsdaten | **Ausgeliefert** | Profile, Bindungen, Keychain, Credential Manager, Service-Maps, Einmal-Eingabe, Endpunkt-Pinning |
| Generationen | **Ausgeliefert** | `generation.json`-Beleg, `--generation`, `--cached`, `--max-age-seconds` |
| Endpunktüberschreibungen bei der Aktualisierung | **Ausgeliefert** | `--source`/`--host`/`--port`/`--database` beschreiben eine einmalige Verbindung; gespeicherte Zugangsdaten schlagen bei Endpunktabweichung weiterhin geschlossen fehl |
| Layout, Komposition, Jobs, Shell, MCP | **Teilweise ausgeliefert** | `layout`, `compose`, `labels`, `sources` und `diff` sind ausgeliefert; `job`, `shell` und `mcp` sind Stage 3 |

Die Messungen in §1, §8 und §12 beschreiben die Basislinie vor Stage 1 (`a84df882f`); wo sie
sagen, dass keine native macOS-CLI oder kein eigenständiger MADQL-Lauf existiert, haben die
Status-Tabelle oben und [`cli.md`](cli.html) Vorrang. Der Vorschlagstext wird nicht
umgeschrieben.

**Entwurf — nicht ausgeliefert.** Dies ist ein Arbeitsentwurf des Designs, keine Beschreibung
einer ausgelieferten Binärdatei. Er begleitet [`madql-spec.md`](madql-spec.html); diese Datei
besitzt die Kommandooberfläche, den Prozessvertrag, die Zugangsdaten, die Ausgabe-Umschläge
und die Plattformadapter, und MADQL besitzt den Text der Abfragedefinition. Die Basislinie ist
`master` bei `a84df882f` (Engine 9.1, Build `r5260`). Das ausgelieferte Verhalten in §1 wurde
durch Bauen und Ausführen der CLI aus diesem Commit erneut geprüft; §12 hält fest, was
ausgeführt und was aus dem Quellcode gelesen wurde. Die Schlussfolgerungen zu Linux und
Windows stammen aus den eingecheckten Build-Aufzeichnungen und dem Quellcode, nicht aus einem
Lauf in dieser Durchsicht.

Jede Aussage unten ist mit **Ausgeliefert**, **Vorgeschlagen** oder **Offen** markiert.

- **Ausgeliefert** bedeutet, dass der aktuelle Quellcode oder ein Lauf der aktuellen
  Binärdatei es tut.
- **Vorgeschlagen** ist eine Anforderung, die dieser Entwurf einem benannten Meilenstein
  auferlegen würde (§10; üblicherweise der ersten nutzbaren Version). Sie ist absichtlich im
  bestimmten Modus geschrieben, aber keine ausgelieferte Binärdatei implementiert sie.
- **Offen** ist eine Produkt- oder Designentscheidung, die der Maintainer treffen muss; dieser
  Entwurf nennt die Alternativen und empfiehlt eine.

Die Schnittstelle wird an den Aufgaben gemessen, die ein Headless-Aufrufer abschließen muss:
ein Skript oder ein Build-Job, das ein Bericht öffnet, bearbeitet, ausführt und inspiziert,
ohne die App. Diese Prämisse ändert die ausgelieferten Kommandos nicht; sie legt die Aufgaben
fest, an denen die Schnittstelle gemessen wird.

---

## 1. Was heute existiert

### 1.1 Die Einmal-Binärdatei

`mad <command> [options] <document.mad>` leitet acht Kommandos weiter
([`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m),
[`CLI/Source/MADCLI.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). Das Kommando ist das erste Positionsargument;
das zweite ist das Dokument. Optionen werden vor oder nach dem Kommando akzeptiert, eine
`--name=value`-Schreibweise wird akzeptiert, und jede unbekannte `--`-Option ist ein
Nutzungsfehler (`MADCLI.m:118-252`).

| Kommando | **Ausgeliefertes** Verhalten | Maschinenausgabe |
| --- | --- | --- |
| `inspect` | Liest nur den Container: Format, Mitglieder, Generator, Speicher, WAL, Miniaturansicht, Abschnitts-/Elementzählungen, Cache-Fußabdruck. | Nur Text. |
| `schema` | Gibt das erfasste Schema jeder `RptqDatabase` im Dokument aus, offline. Bei einer Komposition wird das Schema jeder Quelle der Reihe nach ausgegeben. | Nur Text. |
| `query` | Gibt das SQL aus, das die `mainQuery` des Dokuments erzeugt. Bei einer Komposition wird die Standardabfrage der Quelle aufgelöst, nicht die zusammengesetzte Wurzel (§1.4). | Nur Text. |
| `refresh` | Öffnet, verbindet, führt die (zusammengesetzte oder gewöhnliche) Aktualisierung aus, legt ein Ergebnis in einer Staging-Generation ab und veröffentlicht es. | Eine Zusammenfassung auf stderr; Exit 4 bei jedem Aktualisierungsfehler. |
| `export` | Aktualisiert das Dokument und schreibt dann das gewählte Format über `MADReportExporterRegistry`. | Bytes nach stdout oder `--out`; Exit 4, wenn die Aktualisierung scheitert, 5, wenn der Export scheitert. |
| `write` | Öffnet das Dokument erneut headless und schreibt es als `.mad`-Kopie. Es bearbeitet nicht. | Eine Zusammenfassung auf stderr; Exit 5 bei Fehler. |
| `serve` | Der durch Zeilenumbrüche getrennte JSON-Prozess aus §1.3. Er ist die einzige ausgelieferte Autorenoberfläche. | Eine JSON-Antwort pro Anfrage auf stdout. |
| `version` | Gibt die Engine-Identität aus; `--json` gibt `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty` und `capabilities` aus. | JSON mit `--json`. |

Die vorhandenen Exit-Codes sind [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h): 0 Erfolg,
1 Nutzung, 2 Dokument nicht lesbar, 3 Datenbank nicht erreichbar (nur die Verbindungsmethoden
von serve), 4 Einmal-Aktualisierungs-/Abfragefehler, 5 Export- oder Schreibfehler. Das
Einmal-`refresh` meldet *jeden* Aktualisierungsfehler als 4, einschließlich fehlender
Zugangsdaten und eines nicht erreichbaren Servers
([`MADCLIRefresh.m:55-58`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIRefresh.m)); Code 3 wird vom
Einmal-Pfad nicht verwendet.

`mad export` aktualisiert immer zuerst, sodass es keinen ausgelieferten Weg gibt, den zuletzt
veröffentlichten Cache zu rendern, ohne die Quelle zu kontaktieren
([`MADCLIExport.m:24-66`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIExport.m)). Das ist in §4.4 wichtig.

### 1.2 Der Cache ist extern, gestagt und veröffentlicht

Eine Aktualisierung überschreibt die Live-Tabelle nicht an Ort und Stelle.
`beginRefreshResultWithError:` öffnet eine neue Staging-Generation, und
`publishPendingResultWithError:` macht sie erst an ihrem Commit-Punkt zum veröffentlichten
Ergebnis ([`MADHeadlessDocument.m:565-625`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADHeadlessDocument.m)). Eine
fehlgeschlagene Aktualisierung lässt das zuletzt veröffentlichte Ergebnis nutzbar; eine
erfolgreiche Aktualisierung mit null Zeilen veröffentlicht das gestagte Ergebnis (das leer
sein kann) und ersetzt das vorherige. Das Cache-Verzeichnis ist nach dem kanonischen Pfad des
Dokuments geschlüsselt ([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)),
sodass ein an einen neuen Pfad geschriebenes Dokument ohne Cache beginnt.

### 1.3 `mad serve` ist die ausgelieferte Autorenoberfläche

`mad serve` liest eine JSON-Anfrage pro Zeile und schreibt eine Antwort pro Zeile. Es ist der
Vertrag, den die Windows-WPF-Shell verwendet; [`docs/developers/build/windows.md`](build/windows.html)
§6d hält die Wire-Form und die Methodentabelle fest, und
[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) prüft sie Ende-zu-Ende. Die
Methoden fallen in fünf Gruppen:

| Gruppe | **Ausgelieferte** Methoden |
| --- | --- |
| Sitzung | `open`, `create`, `create-empty`, `shutdown`, `engine-info`, `document-info` |
| Verbindung | `test-connection`, `connection`, `apply-connection` (optional `query`) |
| Abfragedefinition | `query`, `query-model`, `add-table`, `remove-table`, `add-link`, `set-link-type`, `swap-link`, `delete-link`, `add-predicate`, `remove-predicate`, `add-group`, `remove-group`, `validate-sql`, `apply-sql` |
| Layout | `layout-model`, `add-element`, `remove-elements`, `duplicate-elements`, `move-elements`, `set-element-geometry`, `set-element-content`, `set-element-typography`, `set-element-box-model`, `set-section`, `set-paper-size`, `barcode-types` |
| Komposition | `add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs` |
| Daten und Ausgabe | `refresh` (optional `rows`, `credentials`, `sourceCredentials`), `node-result` (optional `query`), `export` (optional `path`, `query`), `write` |

Die Methodenkonstanten stehen in [`MADCLIServe.m:119-164`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) und
der Dispatcher in `MADCLIServe.m:3084-3180`. Die Operationen dahinter sind dieselben Fabriken
und `MADSQLQueryDocument`-Helfer, die die Mac- und Windows-Designer aufrufen; `add-table`
spiegelt `-addSchemaTableToQuery:`, `apply-sql` führt `MADSQLParser` →
`MADSQLStatementResolver` → `MADSQLQueryCompiler` aus, und `layout-model` liest das
abfragebezogene Layout, das der Designer bearbeitet. Das ist die Tatsache, die der
ursprüngliche Entwurf unterschätzte: **ein Agent kann bereits substanzielles Authoring über
die ausgelieferte `mad`-Binärdatei erledigen, indem er das JSON von `serve` spricht.** Die
Einmal-Verben sind eine Komfortschicht zum Lesen/Ausführen/Kopieren darüber.

`mad serve` ist zustandsbehaftet: `create` und `create-empty` schreiben das initiale Dokument,
und danach bearbeitet jede Mutation das offene Dokument; nichts erreicht wieder die Platte bis
`write`. Ein Aufrufer, der in einem Prozess bearbeitet und dann in einem anderen ein
Einmal-Verb ausführt, muss zuerst `write` ausführen.

**Wo welche Oberfläche ausreicht.** `mad serve` reicht heute für jeden Schritt des Authoring;
die Einmal-Verben nicht. M1a macht Discovery, Aktualisierung/Ergebnis, Zugangsdaten und
Layout-Inspektion von der Shell aus ausreichend, ohne Authoring hinzuzufügen. M1b fügt die
MADQL-Abfragebearbeitung hinzu. M2 fügt Einmal-Erstellung, Layout-Anwendung und
Kompositions-Komfortfunktionen hinzu. §4.1 geht dasselbe Chinook-Beispiel an jedem Punkt
durch; die Meilensteintabelle steht in §10.

### 1.4 Lücken bei Discovery und Ausgabe in der ausgelieferten Oberfläche

Dies sind die konkreten Grenzen, auf die ein Headless-Aufrufer heute stößt:

- `version --json` hat keine Kommandovertrags- oder Sprachversion. Ein Aufrufer kann nicht
  fragen „versteht dieser Build MADQL?“, ohne zu sondieren und zu scheitern.
- Nur `version` beachtet `--json`. `inspect`, `schema`, `query` und `refresh` akzeptieren das
  Flag — der Parser nimmt jede `--`-Option überall —, ignorieren es aber. Ihre Ausgabe ist
  Prosa.
- `inspect` meldet Containerzählungen, nicht den Abfragegraphen, die Quellenliste, Ausgaben
  oder das Layout.
- `schema` gibt Quellenschemata aus, aber nicht, welche Abfrage welche Quelle verwendet.
- `query` gibt bei einer Komposition das SQL der ersten Quellabfrage aus (geprüft an
  `Samples/Reports/Chinook-Composition.mad`); `query` von `serve` antwortet `""` für eine
  zusammengesetzte Wurzel. Keines meldet die Definition der Wurzel.
- `refresh` hat keine maschinenlesbare Zeilenzahl, keine verstrichene Zeit und kein
  fehlerhaftes Quellenobjekt; die Textmeldung nennt die Quelle, wenn die Engine es tut.
- `export` kann keinen Knoten auswählen; `export` von `serve` kann es.
- `write` kopiert ein Dokument; es kann keine Änderungen speichern, die ein anderer Prozess
  vorgenommen hat.

Die öffentliche CLI-Anleitung, [`docs/developers/cli.md`](cli.html) §1, sagte früher, die
CLI „entwirft keine Dokumente“. Das ist für `mad serve` falsch, das Dokumente erstellt,
Abfragegraphen und Layouts bearbeitet und Kompositionen verfasst; die ausgelieferte Anleitung
unterscheidet jetzt die Einmal-Verben vom Authoring-Modus `serve`. Dieser Entwurf bleibt der
Vorwärtsvertrag.

---

## 2. Was dieser Entwurf ändert und was nicht

**Vorgeschlagen, die zentrale Regel.** Die Kommandooberfläche hat eine Engine zum Verfassen
und drei Fronten:

1. die ausgelieferten Einmal-Verben, unverändert, wo sie funktionieren;
2. das ausgelieferte `mad serve`-JSON-Protokoll, dokumentiert als die stabile
   Maschinenoberfläche;
3. neue Einmal-Verben, die dieselben Engine-Operationen in eine shellfreundliche Form
   projizieren: `mad madql` für den Abfragegraphen, `mad layout` für den Layout-Austausch,
   `mad create` für die Erstellung und `mad credentials` für unbeaufsichtigte Läufe.

Kein neues Verb darf eine zweite Implementierung einer Abfragebearbeitung, einer
Layout-Mutation, eines Speicherns, einer Aktualisierung oder eines Exports enthalten. Jedes
muss dieselbe Engine-Funktion aufrufen, die `serve` aufruft. Wo ein `serve`-Handler derzeit
Logik inline besitzt, wandert diese Logik zu einem gemeinsamen Engine-Einstiegspunkt, und
beide Fronten rufen ihn auf.

**Vorgeschlagen, Kompatibilität.** Die acht ausgelieferten Kommandos behalten ihre Namen,
Argumente, Standardwerte, Ausgabetexte und Exit-Codes. Ihre Optionen bleiben nachsichtig:
wiederholte Optionen bleiben „der letzte gewinnt“, und `--format` und `--out` bleiben überall
akzeptiert, wo sie es heute sind. Die neuen Regeln in §5 (wiederholte Optionen ablehnen, `--`
als Optionsende, keine ersetzende Ausgabe) gelten nur für die neuen Kommandos, sodass ein
bestehendes Skript durch diesen Entwurf nicht brechen kann.

**Vorgeschlagen, additive Discovery.** `mad version --json` gewinnt zwei Mitglieder und ein
Fähigkeits-Token. Eine ältere Engine lässt sie weg; Abwesenheit bedeutet „dieser Build
implementiert den Vertrag nicht“.

```json
{
  "commandContractVersion": 1,
  "madqlVersions": [1],
  "capabilities": ["open", "describe", "query", "refresh", "export", "write",
                   "query-model", "layout-model", "sql-entry", "node-result",
                   "engine-info", "query-composition", "madql-core-1"]
}
```

`commandContractVersion` versioniert den Kommando- und Ausgabevertrag in dieser Datei, nicht
die Engine oder das Dokumentformat. `madqlVersions` nennt die Programmversionen, die dieser
Build parsen kann; `madql-core-1` kündigt an, dass die obligatorischen MADQL-Prüfungen und
-Bearbeitungen den Korpus in `madql-spec.md` §7 bestehen. Das Versions-Token in einem Programm
gehört der Sprache, nicht der Engine.

**Offen.** Ob das vorhandene Fähigkeitsarray überhaupt Sprach-Tokens tragen sollte. Das Array
mischt bereits Dokumentfähigkeiten (`query-composition`) mit Engine-Oberflächen
(`node-result`). Die Alternative ist ein separates `languages`-Objekt. Empfehlung: das Array so
belassen, wie es ausgeliefert wird, und `madql-core-1` dort hinzufügen; keinen zweiten
Discovery-Mechanismus für ein Token einführen.

**Nicht-Ziele.** Dieser Entwurf fügt keine zweite Abfragesprache hinzu (MADQL ist in der
Begleitdatei), keinen zweiten SQL-Compiler (der bestehende `MADSQLParser`-Pfad wird
wiederverwendet), kein zweites Layout-Modell (`layout-model` ist das Modell), keinen
Zugangsdatenspeicher in der Engine und keine Föderations-Engine. Er ändert weder das
`.mad`-Format noch die Speicherrevision.

---

## 3. Die vorgeschlagene Einmal-Oberfläche

Die neuen Kommandos sind danach gruppiert, worauf sie operieren. Jedes ist eine Projektion
einer `serve`-Methode oder eines Engine-Aufrufs; die Zuordnung steht in §3.2.

```
mad create   DOC --driver TOKEN (--file PATH | --host H --port N --database D)
             [--server INSTANCE] [--credentials USER:PASS] [--json]
mad describe DOC [--query ID] [--json]
mad inspect  DOC [--json]
mad query    DOC [--query ID] [--json]
mad refresh  DOC [--query ID] [--json]
             [--credentials USER:PASS | --credentials-file FILE]
             [--rows N] [--host H] [--port N] [--database D] [--source ID]
mad result   DOC [--query ID] [--json]
mad export   DOC --format NAME [--query ID] [--out PATH] [--deterministic]
mad write    DOC --out PATH [--reproducible]                    # unchanged
mad madql    run   PROGRAM [--bindings FILE] [--credentials-file FILE]
                   [--against DOC] [--format json|csv|text] [--out PATH] [--json]
             save  PROGRAM --out NEW.mad [--bindings FILE]          # future
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a
             check LAYOUT --against DOC [--query ID] [--json]   # M2
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` und `BASE` sind Pfade. `PROGRAM` ist `-` für stdin. Bei `emit` wählt `--out -` oder kein
`--out` stdout. Ein Pfad mit Leerzeichen ist ein argv-Element; das Werkzeug führt keine
Glob-Expansion durch.

`mad madql run` ist der eigenständige Ziel-Workflow: es führt das Programm gegen vom Aufrufer
gebundene Quellen aus und gibt ein tabellarisches Ergebnis zurück; kein `.mad` ist
erforderlich. `mad madql apply` ist der Bearbeitungsworkflow für vorhandene Dokumente: es
bearbeitet ein Basisdokument und bewahrt dessen Layout und umgebenden Zustand. `--against DOC`
bei `run` löst Quellennamen optional aus den Quellen eines Dokuments auf; es ist nicht
erforderlich. `save` ist eine künftige Brücke von einem eigenständigen Programm zu einem
`.mad` und nicht Teil der ersten Lieferung.

### 3.1 Was jede Version ausreichend macht

| Oberfläche | Wofür sie ausreicht | Chinook-Beispiel |
| --- | --- | --- |
| Heute: `mad serve` | Jeder Authoring- und Operationsschritt; die Einmal-Verben lesen, führen aus und kopieren nur | Erstellen, Tabellen und den Join hinzufügen, das Label und die Datenfelder verfassen, aktualisieren, exportieren, speichern |
| Heute: Einmal-Verben | `inspect`, `schema`, `query`, `refresh`, `export`, `write` | Das gespeicherte Dokument lesen, es aktualisieren, CSV exportieren |
| M1a: Einmal-Discovery und -Operation | `inspect`/`describe`/`query`/`refresh`/`result` als JSON, `layout emit`, Zugangsdatendatei | Den gespeicherten Graphen entdecken, mit einer Bindung aktualisieren, das vorherige Ergebnis lesen, das Layout emittieren |
| M1b: Einmal-Abfragetext (Bearbeitung) | `mad madql check`/`emit`/`apply` für einen vorhandenen Graphen | Ein Prädikat oder einen Join ändern, ohne das Layout zu berühren |
| Ziel: eigenständiger Lauf | `mad madql run` mit Bindungen und Zugangsdaten; kein `.mad` | Billing und Ledger ohne Bericht verknüpfen |
| M2: Einmal-Authoring | `mad create`, `layout check`/`apply`, Kompositionsverben, `export --query` | Aus einem leeren Verzeichnis erstellen, eine Abfrage und ein Layout anwenden, einen Knoten exportieren |

**M1a fügt keinen zweiten Authoring-Pfad für Layout oder Komposition hinzu.** Diese Aufgaben
laufen bereits über `mad serve`; M1a fügt Discovery, Aktualisierung/Ergebnis, Zugangsdaten und
Layout-Inspektion hinzu. M1b fügt die MADQL-Abfragebearbeitung hinzu. M2 fügt `mad create`,
`mad layout apply` und Kompositions-Komfortfunktionen hinzu. M3 fügt die native
macOS-Binärdatei und den iOS-Adapter hinzu.

### 3.2 Zuordnung zur ausgelieferten Engine

| Neues Kommando | **Ausgelieferte** Naht zur Wiederverwendung | Neue Engine-Arbeit |
| --- | --- | --- |
| `mad create` | `serve` `create`; `MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:` | Keine über das Extrahieren des Handlers hinaus |
| `mad describe` | `serve` `describe`; `MADCLIServeColumns` / `MADCLIServeTables` | Abfragebezogenes describe existiert bereits |
| `mad inspect --json` | `inspect`-Container-Reader; `serve` `document-info`; `RptqDocument`-Read-Modell | Eine JSON-Projektion der vorhandenen Reads |
| `mad query --query ID` | `serve` `query`; `MADQueryFull` | Eine ausgewählte Abfrage statt `mainQuery` auflösen |
| `mad refresh --json` | `serve` `refresh`; `MADOperationRefresh` / `MADOperationRefreshComposed` | Ein Ergebnisobjekt mit Zeilenzahl und Quellenstatus |
| `mad result` | `serve` `node-result`; `MADDocumentDataProtocol` | Den veröffentlichten Cache lesen, ohne zu aktualisieren |
| `mad export --query ID` | `serve` `export`; `MADReportExporterRegistry` | Nur Einmal-Verkabelung |
| `mad madql run` | `MADQueryFull` und die Datenbanktreiber; kein Dokument | Ein dokumentfreier Executor, Quellenbindung/Autorisierung und ein Ergebnisobjekt |
| `mad madql check`/`emit`/`apply` | `MADSQLParser`/`MADSQLStatementResolver` für den SELECT-Körper; `Rptq`-Graph für das Bearbeitungsprogramm | Ein Programmparser, Emitter, Graph-Differ und gestagtes Apply (siehe `madql-spec.md` §2 und §6) |
| `mad madql save` (künftig) | Speicherschreiben und ID-Zuweisung | Eine Speicherbrücke für eigenständige Definitionen |
| `mad layout` | `serve` `layout-model` und die neun Mutationen | Ein kanonischer JSON-Emitter; ein gestagter, konfliktgeprüfter Applier |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 und §3.5 | Die Bindungsdatei und der Endpunktprüfer; kein Engine-Speicher |

Die Arbeit am Abfragetext und am Layout-Text ist die einzige substanzielle neue
Engine-Oberfläche. Alles andere ist eine Projektion.

---

## 4. Szenarien

Jedes Szenario nennt die Aufgabe, zeigt die **ausgelieferte** Sequenz (was heute läuft), dann
die **vorgeschlagene** Einmal-Form, dann die Lücken. Die ausgelieferten Sequenzen wurden gegen
den aktuellen Build ausgeführt, wo §12 es sagt; die vorgeschlagenen Sequenzen sind nicht
implementiert.

### 4.1 Von einem leeren Verzeichnis zu einem fertigen Bericht

**Aufgabe.** Das Schema einer Quelle entdecken, einen Bericht erstellen, seine Abfrage
definieren, ein einfaches Layout entwerfen, ihn aktualisieren, das Ergebnis inspizieren und
einen fertigen Bericht exportieren.

**Ausgeliefert.** `mad serve` schließt diese Aufgabe bereits ab. Die folgende Sequenz ist
verdichtet aus einem Lauf gegen `Samples/Reports/chinook.sqlite3`; die Ergebnisse in Klammern
sind tatsächlich.

```jsonc
{"method":"create","params":{"path":"/tmp/fresh.mad","driver":"sqlite3",
                             "file":".../chinook.sqlite3"}}
// {"handle":0,"filename":"fresh.mad","driver":"Sqlite 3"}

{"method":"describe","params":{"handle":0}}
// {"driver":"sqlite3","columns":[],"tables":[{"name":"Album",...},...]}

{"method":"add-table","params":{"handle":0,"table":"Artist"}}
{"method":"add-table","params":{"handle":0,"table":"Album"}}
{"method":"add-link","params":{"handle":0,"leftField":5,"rightField":1}}
{"method":"set-link-type","params":{"handle":0,"link":1,"type":4}}   // left outer
{"method":"layout-model","params":{"handle":0}}
// {"paperSize":0,"sections":[{"id":5,"title":"Report Detail",...}],"elements":[],...}

{"method":"add-element","params":{"handle":0,"section":1,"kind":"label"}}
{"method":"set-element-content","params":{"handle":0,"element":2,
                                          "content":{"text":"Album List"}}}
{"method":"add-element","params":{"handle":0,"section":5,"kind":"data-field","x":0,"y":0}}
{"method":"set-element-content","params":{"handle":0,"element":3,
                                          "content":{"field":4}}}    // Album.Title
{"method":"set-element-geometry","params":{"handle":0,"elements":[3],
                                            "x":0,"y":0,"w":160,"h":20}}
// Two more data fields were added and bound to Artist.Name and Album.ArtistId;
// the three fields plus the join make four active columns.
{"method":"refresh","params":{"handle":0}}
// {"elapsed":0.055,"rowCount":347,"published":true,"generation":"G2"}

{"method":"node-result","params":{"handle":0}}
// {"rowCount":347,"columns":[...],"rows":[[1,"For Those...",1,"AC/DC"],...],
//  "generation":"G2","publishedAt":"2026-12-13T22:58:40Z"}

{"method":"export","params":{"handle":0,"format":"json","path":"/tmp/out.json",
                             "deterministic":true}}
// {"path":"/tmp/out.json","format":"json","bytes":59274}
{"method":"write","params":{"handle":0,"out":"/tmp/fresh.mad"}}
```

Die Referenzen des Berichts machen Felder aktiv. Eine Abfragetabelle trägt ein
`RptqQueryField` pro Schemafeld, aber das erzeugte SELECT sind die Felder, auf die die
Elemente, Verknüpfungen und Gruppen des Berichts verweisen
([`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)).
Im obigen Lauf erzeugten die Datenfeldelemente plus der Join vier Spalten; allein das
Hinzufügen der Tabellen hätte eine Abfrage erzeugt, die der Bericht nicht auswählt.

#### 4.1.1 Hat der gespeicherte Bericht noch die entworfenen Felder und ihre Platzierung?

Eine Zeilenzahl und eine CSV beweisen das **Datenergebnis**. Sie beweisen nicht das gespeicherte
**Layout**. Das Layout wird durch das abfragebezogene Layout-Modell plus den gerenderten
Seitendurchlauf bewiesen, verglichen vor und nach dem erneuten Öffnen:

- Das Layout-Modell (`serve` `layout-model` oder M1a `mad layout emit`) liefert jeden Abschnitt
  und jedes Element mit seiner Feldbindung (`field`), seinem Abschnitt (`section`), seinem
  Rahmen (`x`, `y`, `w`, `h`), seiner Typografie und der Papiergröße. Es braucht keine
  Verbindung.
- `export --format json-report` liefert den Seitendurchlauf:
  `report.pages[].sections[].rows[].lines[]`, mit `kind`, `frame` und aufgelöstem `text`
  jeder Zeile. Es beweist, dass die Felder die Seite erreichten und gerendert wurden. Es
  aktualisiert, braucht also eine erreichbare Quelle oder einen veröffentlichten Cache (im
  selben Prozess `node-result`; als Einmal-Verb M1a `mad result`).
- Öffnen Sie das geschriebene Dokument in einem frischen Prozess erneut und wiederholen Sie
  beides. Die Layout-Modelle sollten identisch sein; die Seitendurchläufe sollten dieselben
  Abschnitte, Rahmen und Texte haben. Die Cache-Generation darf sich unterscheiden; vergleichen
  Sie Layout und Bericht, nicht den Cache.

Heute über `serve` ist die Prüfung:

```jsonc
{"method":"open","params":{"path":"/tmp/fresh.mad"}}
{"method":"layout-model","params":{"handle":0}}
{"method":"export","params":{"handle":0,"format":"json-report","path":"/tmp/fresh.report.json"}}
```

Bei einer Komposition übergeben Sie `query` an `layout-model` und verwenden `export` mit `query`
und einem Format, das knotenbezogen ist (`json-report` ist im ausgelieferten Vertrag nur für die
Wurzel). Die Zusicherungen sind konkret: der Abschnitt Report Detail hat weiterhin das Label
„Album List“; die Datenfelder binden weiterhin an `Album.Title`, `Artist.Name` und
`Album.ArtistId`; ihre Rahmen sind weiterhin die verfassten `x`/`y`/`w`/`h`; der Seitendurchlauf
löst weiterhin Albumtitel und Künstlername auf. Im Chinook-Lauf erzeugten diese Felder vier
Spalten und 347 Zeilen; die Layout-Prüfung ist es, die beweist, dass die vier Spalten noch wie
entworfen platziert sind.

**Vorgeschlagen, M1a.** Für diese Aufgabe sind keine neuen Authoring-Verben erforderlich. `mad
serve` bleibt die Authoring-Antwort. Fügen Sie `mad describe` und `mad layout emit` hinzu, damit
Discovery und Layout-Inspektion keine JSON-Anfrage brauchen; M2 fügt `mad create` hinzu.
Überlassen Sie das Authoring von Abfrage und Layout `serve`, bis die Textoberflächen landen.

**Vorgeschlagen, M2.** Die reine Text-Pipeline:

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**Lücken.** (a) Die Einmal-Oberfläche kann nicht erstellen oder bearbeiten. (b) `add-element`
deckt sechs Arten ab — statisches Label, Datenfeld, Aggregat, Bild, Linie, Barcode — und nicht
die Arten Diagramm, Formel, Gruppenschlüssel, Aggregatfunktionsliste, Leerraum oder Label-Link,
die das Dokumentmodell deklariert
([`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)).
(c) Das Layout-Modell legt Abschnitte und Elemente offen, nicht Zeilen: ein Agent kann mehrere
Elemente an verschiedenen `y`-Offsets in einer Zeile platzieren, aber keine Zeilen zu einem
Band hinzufügen. (d) Es gibt kein Z-Reihenfolge-Primitiv über die Abschnittsplatzierung hinaus.
(e) Ein erfolgreiches Layout wird nur durch Rendering verifiziert; siehe §7.

**Erste Version oder später.** `mad create` und `mad describe` gehören zu M1a/M2; die fehlenden
Elementarten und das Zeilen-Authoring können folgen, in der Reihenfolge, in der das Produkt sie
braucht. Ein Diagrammelement, ein Formelelement und ein Gruppenschlusselelement brauchen jeweils
einen Renderer-Vertrag und eine Designer-Oberfläche, nicht nur einen serve-Arm. Behaupten Sie
keine „Layout-Parität“, bis der Abnahmetest von §7 besteht.

### 4.2 Ein vorhandenes Dokument öffnen, es entdecken, eine Sache ändern und beweisen, dass der Rest überlebt hat

**Aufgabe.** Ein `.mad` öffnen, seinen Inhalt und seine Fähigkeiten entdecken, eine gezielte
Änderung vornehmen, es speichern und prüfen, dass unabhängiger Berichtsinhalt überlebt hat.

**Ausgeliefert.** `mad inspect` meldet den Container; `mad schema` meldet das Schema jeder
Quelle; `mad query` meldet eine erzeugte Anweisung; `mad serve` meldet die Definition:

```jsonc
{"method":"open","params":{"path":"Samples/Reports/Chinook-Composition.mad"}}
{"method":"document-info","params":{"handle":0}}
// {"composed":true,"rootQuery":1,"queries":[
//   {"id":1,"name":"Result","isRoot":true,"isComposing":true},
//   {"id":2,"name":"Albums","isRoot":false,"isComposing":false,
//    "connection":{"driver":"sqlite3","file":".../chinook.sqlite3",...}}, ...]}

{"method":"query-model","params":{"handle":0,"query":1}}
// {"isRoot":1,"isComposing":true,"tables":[
//   {"name":"Albums","upstreamQuery":2,"fields":[{"name":"AlbumId",
//     "outputKey":"album_id","outputIndex":0}, ...]},
//   {"name":"Artists","upstreamQuery":3, ...}],
//  "links":[{"id":1,"leftField":6,"rightField":9,"type":0}], ...}

{"method":"layout-model","params":{"handle":0,"query":2}}
// {"paperSize":0,"sections":[...],"elements":[...],"fields":[...]}
```

Eine gezielte Änderung ist eine Mutation: `set-link-type`, `set-element-content`,
`set-element-geometry`, `add-predicate`/`remove-predicate` und so weiter. `write` serialisiert
die Live-Sitzung an einen neuen Pfad. Ein Aufrufer öffnet dann das neue Dokument erneut und
vergleicht `document-info`, `query-model` und `layout-model` mit den Originalen.

**Vorgeschlagen, M1a.** Fügen Sie `mad inspect --json` und `mad describe --query ID --json`
hinzu, damit die ersten beiden Discovery-Schritte Einmal und offline sind. Fügen Sie
`mad madql emit`/`apply` für Bearbeitungen des Abfragegraphen hinzu. Die Verifikationstriade
ist:

```sh
mad inspect base.mad --json            > before.json
mad madql emit base.mad                > before.madql
mad layout emit base.mad --query 2     > before.layout.json
mad madql apply change.madql --against base.mad --out revised.mad --json
mad madql emit revised.mad             > after.madql
mad layout emit revised.mad --query 2  > after.layout.json
diff before.layout.json after.layout.json       # must be empty
```

`mad madql apply --json` muss die Änderung berichten, nicht nur ausführen: hinzugefügte,
entfernte oder bearbeitete Knoten; beibehaltene Feldidentitäten; geprüfte Layout-Bindungen; und
die Dokumentteile, die unberührt blieben. „Das Kommando war erfolgreich“ ist kein Beweis dafür,
dass unabhängiger Inhalt überlebt hat.

**Vorgeschlagen, M2.** `mad layout apply` macht die Layout-Hälfte per Text editierbar; bis
dahin ist die Layout-Hälfte `layout-model` von `serve` plus seine Mutationen.

**Lücken.** Es gibt keinen ausgelieferten Inhaltsdigest oder Diff. `inspect` kann nicht
beantworten: „Welche Abfragen und Ausgaben hat dieses Dokument?“ `query` ist nicht
abfragebezogen als Einmal-Verb verfügbar. Das Layout-Modell ist nur über `serve` verfügbar. Ein
Umzug an einen neuen Pfad erzeugt einen neuen Cache-Namensraum, sodass das überarbeitete
Dokument keine zwischengespeicherten Zeilen hat, selbst wenn das Basis-Dokument welche hatte
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)); die Verifikation
muss die Definition vergleichen, nicht den Cache.

### 4.3 Eine Komposition aus Berichten auf verschiedenen Verbindungen bauen

**Aufgabe.** Eine Komposition aus Berichten mit verschiedenen Datenbankverbindungen bauen, ihren
Graphen und ihre Join-Schlüssel inspizieren, sie aktualisieren und die fehlerhafte Quelle
identifizieren, wenn eine Verbindung nicht verfügbar ist.

**Ausgeliefert.** Das Verfassen von Kompositionen gehört zu `serve`:

1. `create-empty` erzeugt ein Dokument ohne Quelle.
2. `import-child` öffnet ein anderes `.mad` **offline** und importiert seinen Abfragegraphen,
   sein Schema und sein Layout; `add-source` ist die Alternative, die sich mit einem laufenden
   Server verbindet und sein Schema importiert.
3. `add-upstream` fügt eine Kindabfrage als Eingabe der zusammengesetzten Wurzel hinzu.
4. `add-link` verknüpft die Eingaben der Wurzel; `set-link-type` wählt den Join.
5. `set-root-outputs` wählt und ordnet die Ausgabespalten der Wurzel; jede wird zu einem
   `outputKey`/`outputIndex` an einem Wurzelfeld.
6. `document-info` listet die Abfragen, ihre Root-/Composing-Flags und die nicht geheime
   Verbindung jedes Blatts; `query-model` zeigt `upstreamQuery`, Verknüpfungen und Ausgaben.
7. `refresh` führt jeden Knoten einmal aus; `node-result --query N` liest einen Knoten;
   `export --query N` exportiert einen.

Eine fehlerhafte Quelle wird im Fehler benannt. Dies ist tatsächliche Ausgabe aus dem Import von
`MySQL.employees.mad` in eine neue Komposition und einer Aktualisierung ohne Zugangsdaten:

```json
{"ok":false,"error":{"code":4,
 "message":"The source 'employees' requires credentials and none were supplied.",
 "source":{"name":"employees","queryId":1,
           "connectionString":"(MySQL)[mac:13306]employees"}}}
```

Das Bereitstellen der Zugangsdaten und das Herunterlassen des Servers erzeugten dieselbe Form:
`"The source 'employees' could not connect: Can't connect to server on 'mac' (36)"`.
`MADOperationRefreshComposed` füllt `MADOperationRefreshSourceNameKey`,
`...SourceQueryIdentifierKey` und `...SourceConnectionStringKey`, und `serve` projiziert sie
([`MADCLIServe.m:817-878`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)).

**Vorgeschlagen, M1a.** `mad inspect --json` muss denselben Graphen offenlegen: Dokumenttyp,
Wurzel, `isRoot`/`isComposing`/Name/ID jeder Abfrage, Treiber und Endpunkt jedes Blatts (nie
ein Geheimnis), Upstream-Eingaben, Verknüpfungen und geordnete Ausgaben jeder zusammengesetzten
Abfrage. `mad refresh --json` muss bei Fehler das Objekt der fehlerhaften Quelle und bei Erfolg
die Zeilenzahl der Wurzel zurückgeben. `mad result --query N --json` muss einen Knoten lesen,
ohne zu aktualisieren.

**Vorgeschlagen, M2.** Eine kleine Kompositionsfamilie, damit ein Shell-Skript nicht JSON-RPC
sprechen muss: `mad create --empty`, `mad import DOC --report CHILD.mad [--name N]`,
`mad compose input DOC --query ID` und `mad compose outputs DOC --query ID ...`. Dies sind
Projektionen von `create-empty`, `import-child`, `add-upstream` und `set-root-outputs`.

**Lücken.** (a) Kein Einmal-Authoring von Kompositionen oder Lesen/Exportieren pro Knoten. (b)
`mad schema` gibt Schemata aus, aber nicht, welche Abfrage welche verwendet. (c) Das
Einmal-`query` löst eine Quelle auf, nicht die Wurzel. (d) Endpunkt-Überschreibungen sind bei
einer Komposition mehrdeutig: `MADCLIApplyConnectionOverrides` leitet die neue Verbindung aus
`model.hasDatabaseSchemas.anyObject` ab — einer ungeordneten Menge — und wendet sie mit
`updateDatabaseWithConnection:` auf die Datenbank auf Dokumentebene an, nicht auf ein benanntes
Blatt. Die Aktualisierung pro Quelle empfängt sie nicht zuverlässig, sodass die Überschreibung
aus einer Quelle abgeleitet und von keiner verwendet werden kann
([`MADCLI.m:254-301`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)). **Vorgeschlagen:** Diese
Überschreibungen sind für einen Bericht mit einer Quelle definiert; bei einer Komposition sind
sie ein Nutzungsfehler, es sei denn, `--source ID` wählt das Blatt aus, und `--source` gilt nur
für dieses Blatt. Dies ist eine Verhaltensänderung nur für den mehrdeutigen Fall, auf den sich
kein korrektes Skript verlassen kann.

### 4.4 Einen gespeicherten Bericht unbeaufsichtigt ausführen und null Zeilen von einem Fehler unterscheiden

**Aufgabe.** Einen gespeicherten Bericht mit einer bestehenden Zugangsdatenbindung ausführen und
einen erfolgreichen Lauf mit null Zeilen von einer fehlgeschlagenen Aktualisierung
unterscheiden, die einen vorherigen Cache intakt gelassen hat.

**Ausgeliefert.** `mad refresh report.mad --credentials user:pass` endet bei Erfolg mit 0 und
bei jedem Fehler mit 4; es schreibt `refreshed N rows in S s` nach stderr. Ein Erfolg mit null
Zeilen gibt daher `refreshed 0 rows` aus und endet mit 0; ein Fehler endet mit 4 und gibt den
Fehler aus. Mit `--quiet` wird die Erfolgszusammenfassung unterdrückt, und der Exit-Code ist
das einzige Signal. Es gibt keine Zugangsdaten-Zuordnung pro Quelle am Einmal-Verb, sodass eine
Komposition mit zwei unabhängig authentifizierten Quellen nicht unbeaufsichtigt von der
ausgelieferten Binärdatei ausgeführt werden kann; die `sourceCredentials`-Zuordnung von `serve`
kann es.

Die Cache-Garantie in §1.2 ist real: eine fehlgeschlagene Aktualisierung lässt das zuletzt
veröffentlichte Ergebnis intakt. Aber `mad export` aktualisiert immer zuerst, sodass die
ausgelieferte Einmal-Oberfläche den überlebenden Cache nach einer fehlgeschlagenen
Aktualisierung nicht rendern kann. Nur `node-result` von `serve` liest das veröffentlichte
Ergebnis, ohne zu aktualisieren. Das erneute Öffnen eines Dokuments lädt auch seinen
veröffentlichten Cache unter demselben Pfad; eine Kopie unter einem neuen Pfad nicht.

**Vorgeschlagen, M1a.** Übernehmen Sie den Zugangsdatenvertrag, der bereits in
[`docs/developers/data-sources.md`](data-sources.html) §3.3 und §3.5 geschrieben steht, statt
einen zu erfinden:

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

Die Datei ist nach dem kanonischen absoluten Pfad des Berichts und der Abfrage-ID der Quelle
geschlüsselt, und jede Bindung zeichnet den normalisierten Endpunkt auf (Treiber, Host,
effektiver Port, Datenbank und die SQL-Server-Instanz, wenn verwendet). Ein Geheimnis wird nur
freigegeben, wenn der effektive Endpunkt dem aufgezeichneten entspricht; andernfalls scheitert
die Aktualisierung vor dem Verbinden, nennt die Quelle und gibt beide Endpunkte aus. Die Datei
hat Modus 0600 und gehört dem Ausführenden. `--credentials` bleibt aus Kompatibilität, aber
dieser Entwurf empfiehlt die Datei, weil ein argv-Geheimnis in einer Prozessliste sichtbar ist.

`mad refresh --json` meldet sowohl den Versuch als auch das derzeit für die ausgewählte Abfrage
verfügbare Ergebnis:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

#### 4.4.1 Null Zeilen, Fehler und das überlebende Ergebnis

Die Aktualisierung ist dokumentweit; `--query ID` wählt, welcher Knoten mit seinem
`available`-Ergebnis gemeldet wird (weggelassen: die Wurzel). `attempt` beschreibt nur diesen
Aufruf; `available` beschreibt das zuletzt erfolgreich veröffentlichte Ergebnis. Ein Erfolg mit
null Zeilen und eine fehlgeschlagene Aktualisierung unterscheiden sich in `ok` und Exit-Status
sowie darin, ob sich `available.generation` geändert hat: `rowCount` allein ist mehrdeutig, weil
null ein gültiger Erfolg ist und ein Fehler die vorherigen Zeilen behält.

Erfolgreiche Aktualisierung, null Zeilen:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":0,"elapsed":0.04},
 "available":{"generation":"G2","rowCount":0,"publishedAt":"2026-12-03T19:00:00Z"}}
```

`ok:true` und Exit 0; `available.generation` ist neu; `mad result --query 1 --json` liest null
Zeilen.

Fehlgeschlagene Aktualisierung, vorheriger Cache überlebt:

```json
{"ok":false,"command":"refresh","query":1,
 "attempt":{"status":"failed","error":{"code":"E_SOURCE",
   "message":"The source 'employees' could not connect: ...",
   "source":{"name":"employees","queryId":1,"connectionString":"..."}}},
 "available":{"generation":"G1","rowCount":347,"publishedAt":"2026-12-03T18:00:00Z"}}
```

Exit 4. `available` ist die vorherige erfolgreiche Generation; `mad result --query 1 --json`
liest sie:

```json
{"ok":true,"command":"result","query":1,"rowCount":347,
 "columns":[...],"rows":[...],"generation":"G1"}
```

Der Aufrufer darf `available.rowCount` nicht als Ergebnis dieses Versuchs lesen.
`attempt.error.source` benennt das fehlschlagende Blatt; die `query` auf oberster Ebene
identifiziert den Knoten, dessen vorheriges Ergebnis verfügbar ist. Ein neuer Pfad hat kein `available`;
`mad result` scheitert und nennt die Abfrage.

**Lücken.** Die Zugangsdatendatei, die Bindung pro Quelle und das Einmal-Lesen pro Knoten
existieren nicht. `mad credentials add` darf keine Verbindung brauchen: es liest die
gespeicherten Quellenfelder und normalisiert den Endpunkt. Das Ändern des Endpunkts macht die
Bindung ungültig; `apply --out NEW` erzeugt einen neuen Pfad, der Entwurf erbt keine Bindung.

**Offen.** Ob `mad refresh --credentials-file` auch eine Überschreibung des Endpunkts pro
Quelle auf der Kommandozeile akzeptieren sollte (die aktuellen `--host` usw. sind bei einer
Komposition mehrdeutig). Empfehlung: `--source ID` plus `--host/--port/--database`, vor dem
Endpunktvergleich auf dieses Blatt angewendet, sodass ein Operator ein Replikat testen kann,
ohne das Dokument zu bearbeiten.

### 4.5 Ein eigenständiges MADQL-Programm gegen konfigurierte Quellen ausführen

**Aufgabe.** Zwei Tabellen aus verschiedenen Datenbanksystemen verknüpfen, die nie in einem
Bericht erschienen sind. Dies ist das MADQL-Ziel; es braucht kein `.mad`, keinen
Berichtsgraphen und kein Layout.

**Vorgeschlagener Aufruf.** Das Programm ist das Beispiel aus §0.1 in `madql-spec.md`;
`billing` bindet an eine MySQL-Quelle und `ledger` an PostgreSQL. Der Aufrufer liefert nicht
geheime Bindungen und eine separate Zugangsdatendatei:

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

Die Bindungsdatei enthält nur die Treiber- und Endpunktfelder; Zugangsdaten bleiben außerhalb
ihrer und außerhalb des Programms. Eine fehlende oder ungeprüfte Bindung ist `E_SOURCE`
(Exit 6); eine Quelle, die sich nicht verbinden kann oder Zugangsdaten zurückweist, ist ein
Abfragefehler (Exit 4). `--against report.mad` löst die Namen optional aus den Quellen eines
Dokuments auf; der Programmtext ändert sich nicht. `mad madql save balance.madql --out
balance.mad` ist die künftige Brücke, die die Definition in einem Dokument speichert; sie ist
nicht Teil der ersten Lieferung.

**Erwartetes Ergebnis.** Der Aufrufer erhält die geordneten Spalten, typisierten Zeilen und die
Zeilenzahl des Programms, keinen gerenderten Bericht:

```json
{"ok":true,"command":"madql run",
 "columns":[{"name":"invoice_id","type":"Integer"},
            {"name":"customer_id","type":"Integer"},
            {"name":"total","type":"Number"},
            {"name":"amount","type":"Number"}],
 "rows":[[1,100,40,10],[1,100,40,15],[2,200,60,null]],
 "rowCount":3}
```

`--format csv` und `--format text` schreiben dieselbe Tabelle; `--out` schreibt sie in eine
Datei. Das Ergebnis ist eine Tabelle, kein `.mad`: `apply` ist der separate
Bearbeitungsworkflow, der `--against BASE --out NEW` nimmt und Layout, Gruppen, Quellen und
Metadaten der Basis bewahrt.

**Abhängigkeit.** Dieser Workflow ist das geklärte Ziel und braucht die layoutunabhängige
Projektion, den Quellenbindungs-/Autorisierungsvertrag und einen dokumentfreien Executor des
Ziels. M1b bleibt die Bearbeitung vorhandener Dokumente; der eigenständige Lauf folgt ihr. Die
Meilensteinreihenfolge in §10 ist ansonsten unverändert.

---

## 5. Der Shell- und Automatisierungsvertrag

### 5.1 Aufruf

**Vorgeschlagen.** Die Grammatik ist `mad <command> [<subcommand>] [options] [operands]`.

- `mad help`, `mad help <command>`, `mad help <command> <subcommand>` und
  `mad <command> --help` schreiben die Nutzung nach stdout und enden mit 0. Ein Nutzungsfehler
  schreibt eine kurze Meldung nach stderr und endet mit 1.
- `--` beendet die Optionsanalyse. Alles danach ist ein Operand.
- Eine wiederholte Option in einem neuen Kommando ist ein Nutzungsfehler. Ein fehlender Wert
  für eine Option ist ein Nutzungsfehler, kein stiller Standardwert. Eine unbekannte Option ist
  ein Nutzungsfehler.
- `-` bedeutet Standardeingabe für `PROGRAM` und Standardausgabe für `--out`, wo das Kommando
  es definiert. Es ist nie eine Datei namens `-`.
- Datei-Operanden werden wörtlich genommen; das Werkzeug führt keine Glob-Expansion durch.

Die nachsichtigen Regeln des ausgelieferten Parsers bleiben für die ausgelieferten Kommandos
(§2).

### 5.2 Streams und Exit-Status

**Vorgeschlagen.** Ergebnisse gehen nach stdout; Fortschritt, Warnungen und Diagnosen gehen
nach stderr. Dies ist bereits die ausgelieferte Konvention
([`MADCLI.m:352-376`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.m)).
`--quiet` unterdrückt informative stderr-Ausgaben, aber nie einen Fehler. `--verbose` fügt
Details zu stderr hinzu und nie zu stdout. Kein Kommando liest vom Terminal; kein Kommando
fragt nach.

| Prozess-Exit | Bedeutung | Gilt für |
| --- | --- | --- |
| 0 | Erfolg, einschließlich einer erfolgreichen Aktualisierung mit null Zeilen | jedes Kommando |
| 1 | Nutzungs- oder Aufruffehler | jedes Kommando |
| 2 | Nicht lesbares Programm, Basis- oder Dokument; fehlerhafter `.mad`-Container | jedes Kommando |
| 3 | Datenbank nicht erreichbar (reserviert; `serve` verwendet ihn in seinem JSON-Fehlercode) | `serve`-Methoden |
| 4 | Aktualisierung oder Abfrage fehlgeschlagen | `refresh`, `export` |
| 5 | Export oder Schreiben fehlgeschlagen | `export`, `write` |
| 6 | Ungültiges MADQL, nicht unterstützte Semantik oder Bindungskonflikt | `madql`, `layout` |
| 7 | Ziel existiert oder gestagte Veröffentlichung fehlgeschlagen | `create`, `madql apply`, `layout apply` |

Codes 6 und 7 sind **vorgeschlagene** Reservierungen. Die ausgelieferte Enum endet bei 5 und
kein Dispatcher verwendet 6 oder 7 (geprüft an
[`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h)); `error.code` von `serve` ist
dasselbe Vokabular 0–5 und behält seine Bedeutung. Frieren Sie diese Nummern erst ein, nachdem
das Dispatcher-Inventar in §12 erfasst und gegen sie geprüft wurde, und bevor einer der Codes
von `commandContractVersion` 1 angekündigt wird.

### 5.3 JSON-Ausgabe

**Vorgeschlagen.** `--json` schreibt genau ein UTF-8-JSON-Objekt gefolgt von einem einzelnen LF
nach stdout und nichts sonst. Diagnosen bleiben auf stderr. Bei einem wohlgeformten Aufruf
schreibt selbst ein Fehler das Objekt; ein Aufruf, der scheitert, bevor das Kommando erkannt
wird (z. B. eine unbekannte Option), darf mit 1 und nur einer stderr-Meldung enden. Dies ist
die Form von `serve`, keine neue: `{"ok":true,"command":"...","..."}` oder
`{"ok":false,"error":{"code":"E_...","message":"...","..."}}`.

`version --json` behält seine ausgelieferte Form und gewinnt nur die Mitglieder aus §2; es ist
das einzige Kommando, dessen JSON kein `ok`-Umschlag ist.

`check --json` schreibt:

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` ist `graph` oder `document`, je nachdem, ob eine Basis übergeben wurde.
`documentChecks` ist `pending`, `passed` oder `failed`. Ein Fehler hat mindestens eine Diagnose
mit `code`, `message`, nullable `queryId` und nullable `span`; ein Text-Span ist
`startByte`/`endByte`, nullbasiert, Ende-exklusive UTF-8-Offsets. Eine reine Dokumentdiagnose
verwendet `null` für den Span. Geheimnisse erscheinen nie in einer Ausgabe.

Die Schlüsselreihenfolge ist nicht Teil des Vertrags. Verbraucher parsen das Objekt, nicht seine
Bytes.

### 5.4 Dateien, Überschreiben und Unterbrechung

**Ausgeliefert.** `export` und `write` schreiben nach `--out` und dürfen eine vorhandene Datei
ersetzen. Ihr Verhalten bleibt erhalten.

**Vorgeschlagen.** Neue Kommandos überschreiben nie:

- `mad create DOC` scheitert mit Code 7, wenn `DOC` existiert.
- `mad madql apply` und `mad layout apply` verlangen, dass `--out NEW` fehlt. Eine Bearbeitung
  an Ort und Stelle wird nicht angeboten; ein Aufrufer, der sie will, schreibt eine neue Datei
  und ersetzt die alte selbst.
- `mad layout`- und `mad madql`-Ausgaben werden auf dem Dateisystem des Ziels gestagt, erneut
  geöffnet und geprüft und dann mit einer atomaren Umbenennung ohne Ersetzen veröffentlicht
  (`renameatx_np(RENAME_EXCL)` unter macOS, `renameat2(RENAME_NOREPLACE)` unter Linux,
  `MoveFileEx(MOVEFILE_FAIL_IF_EXISTS)` unter Windows). Wenn ein konkurrierender Schreiber das
  Ziel zuerst erzeugt, scheitert das Kommando mit Code 7 und lässt den Konkurrenten in Ruhe.
- Bei jedem Fehler oder jeder Unterbrechung vor dem Commit-Punkt ist das Ziel unberührt, und
  der Staging-Pfad wird entfernt, wenn der Prozess noch Aufräumarbeiten ausführen kann. Der
  Staging-Name ist dokumentiert, sodass ein `SIGKILL` eine identifizierbare temporäre Datei
  hinterlässt statt eines halben Dokuments.
- `mad madql apply` und `mad layout apply` aktualisieren nicht. Das neue Dokument hat keinen
  Cache, bis `mad refresh` läuft, weil der Cache nach dem kanonischen Pfad geschlüsselt ist.

### 5.5 Diagnosen und stabile Codes

**Vorgeschlagen.** Die MADQL-Kerncodes sind für `commandContractVersion` 1 geschlossen:
`E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`,
`E_ROOT`, `E_BINDING`, `E_UNREPRESENTABLE`, `E_INPUT`, `E_OUTPUT`. Layout fügt
`E_LAYOUT` für ein fehlerhaftes Layout-Dokument hinzu und verwendet `E_BINDING` für eine Feld-
oder Abschnittsreferenz, die nicht mehr aufgelöst wird. Zugangsdaten fügen `E_CREDENTIAL` für
eine fehlende oder nicht übereinstimmende Bindung und `E_SOURCE` für eine namenlose oder
unbekannte Quelle hinzu. Einen Code hinzuzufügen ist eine Vertragsversionsänderung; die
Bedeutung eines Codes zu ändern ist eine brechende Änderung.

Die menschliche Meldung ist für einen Menschen und darf sich ändern. Der Code ist für ein
Skript und darf es nicht.

---

## 6. Discovery und maschinenlesbare Ausgabe

**Vorgeschlagen.** Die M1a-Discovery-Oberfläche ist eine kleine, stabile Menge:

- `mad inspect --json`: Container-Fakten (Format, Mitglieder, Generator, Speicherrevision,
  WAL, Miniaturansicht), Dokumenttyp (`standard`/`composed`), Wurzel-ID, jede Abfrage mit
  `isRoot`/`isComposing`/Name, Treiber und nicht geheimer Endpunkt jedes Blatts, Upstream-IDs
  und Ausgabespalten jeder zusammengesetzten Abfrage sowie Abschnitts-/Elementzählungen. Es
  verbindet sich nie.
- `mad describe [--query ID] --json`: Treiber-Token, `columns` (`key`, `name`, `table`,
  `type`) und `tables` (Name und Felder). Ohne `--query` bleibt das ausgelieferte Verhalten für
  alle Datenbanken erhalten. Mit `--query` meldet ein Blatt seine eigenen Schematabellen und
  ein zusammengesetzter Knoten meldet `[]`.
- `mad query [--query ID] [--json]`: das erzeugte SQL für ein Blatt; für eine zusammengesetzte
  Wurzel ist `sql` `""` und das JSON trägt den Upstream-Graphen und die Ausgaben, passend zu
  `serve`.
  Die Einmal- und die `serve`-Vorschau unterscheiden sich heute: die Einmalvariante gibt das
  Aktivfeld-SQL aus, das die Aktualisierung verwendet (und ein Blatt ohne aktive Felder
  scheitert), während `serve` zuerst die Alle-Felder-Vorschau versucht und auf aktiv
  zurückfällt. Das vorgeschlagene `--json`-Objekt MUSS sagen, welche Form es meldet
  (`mode: "refresh"` oder `"preview"`), und eine `--preview`-Option SOLLTE die
  Alle-Felder-Form anfordern. Dies ist die einzige Inkonsistenz zwischen CLI- und
  MADQL-Dokument, die diese Durchsicht fand.
- `mad result [--query ID] [--json]`: das veröffentlichte Ergebnis (`query`, `name`,
  `rowCount`, `columns`, `rows`) ohne Verbindung; ein nicht aktualisierter Knoten ist ein
  Fehler, der ihn benennt.

Das reicht aus, damit ein Agent „Was ist in diesem Dokument, was kann es tun und was hat der
letzte Lauf erzeugt?“ beantworten kann, ohne Prosa zu parsen.

---

## 7. Layout-Authoring und -Verifikation

Eine exportierte Datentabelle ist kein fertiger Bericht. `mad export --format json` ist der
Datenvertrag; `json-report` fügt die gerenderte Struktur hinzu (Seiten, Abschnitte in
Zeichenreihenfolge, Zeilen, Linien mit Art/Rahmen/Text). Ein Layout ist nur korrekt, wenn der
Seitendurchlauf die beabsichtigten Abschnitte, Zeilen und aufgelösten Texte erzeugt.

**Ausgeliefert.** Die Layout-Gruppe von `serve` ist die Autorenoberfläche. Sie liest
`{paperSize, sections[], elements[], fields[]}` für eine Abfrage und verändert es mit:

| Mutation | Was sie ändert |
| --- | --- |
| `add-element` | Fügt eines von `label`, `data-field`, `aggregate`, `image`, `line`, `barcode` ein |
| `set-element-content` | Label-Text; Datenfeldbindung; Aggregatfunktion/-bereich/-feld; Bild-PNG; Barcode-Typ/-Feld/-Text |
| `set-element-typography` | Schrift, Größe, Fett, Kursiv, Unterstreichen, Durchstreichen, Ausrichtungen |
| `set-element-geometry` | `x`, `y`, `w`, `h` (der Parameter ist `elements`, ein Array) |
| `set-element-box-model` | Rahmen, Innenabstand, Außenabstand |
| `move-elements` / `duplicate-elements` / `remove-elements` | Abschnittsverschiebungen, Kopien, Löschung |
| `set-section` | Höhe, Seitenumbruch, Sichtbarkeit |
| `set-paper-size` | Papier auf Dokumentebene |

Das Layout ist abfragebezogen: lassen Sie `query` für das Dokumentlayout eines Standardberichts
weg, übergeben Sie eine Abfrage-ID für einen Knoten. Eine Abschnitts- oder Element-ID aus einer
anderen Abfrage wird zurückgewiesen. Das Modell pro Knoten wird in [Kompositionsberichte](../composition.html) beschrieben; der
abfragebezogene Serve-Vertrag steht im internen Datensatz
`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b, und die Mutationen sind in [`MADCLIServe.m:2407-2900`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)
implementiert.

**Vorgeschlagen, M1a.** `mad layout emit DOC [--query ID] [--out PATH]` schreibt das
abfragebezogene Layout-Modell als kanonisches JSON. Es ist schreibgeschützt und offline. Es ist
die „Vorher“-Seite jedes Layout-Diffs und die Eingabe für ein künftiges Apply.

**Vorgeschlagen, M2.** `mad layout check` und `mad layout apply` akzeptieren dieses Dokument
zurück. Apply ist eine vollständige Ersetzung des Layouts der ausgewählten Abfrage, kein RPC
pro Steuerelement:

- Ein Abschnitt oder Element mit einer von null verschiedenen ID muss in der Basis existieren
  und zur ausgewählten Abfrage gehören; seine Identität bleibt erhalten.
- Eine Null-ID erzeugt einen neuen Abschnitt oder ein neues Element; das Ergebnis gibt die
  zugewiesenen IDs zurück.
- Ein Element, das im Dokument fehlt, wird gelöscht; das Löschen eines Abschnitts löscht seine
  Elemente.
- Eine Feldbindung wird gegen die ausgewählte Abfrage aufgelöst; ein fehlendes Feld ist
  `E_BINDING`, und die ganze Bearbeitung wird verweigert.
- Die Bearbeitung wird gestagt, erneut geöffnet und atomar veröffentlicht; unabhängige
  Abfragen, die Dokumentmetadaten, erfasste Schemata, Verbindungen und das Layout des gesamten
  Dokuments bleiben unverändert.

Dies ist bewusst ein Befehlspaar, nicht ein Kommando pro Designer-Steuerelement. Die neun
`serve`-Mutationen bleiben die interaktive und inkrementelle API; `mad layout apply` ist die
deklarative, diffbare Form.

**Abnahme.** Wenden Sie mit `mad layout apply` ein Layout auf ein Dokument an; öffnen Sie es
erneut; `mad export --format json-report`; stellen Sie sicher, dass der Seitendurchlauf die
beabsichtigten Abschnitte, Zeilen, Rahmen und Texte hat und dass das `layout-model` jeder
anderen Abfrage byte-identisch zu seinem Vorher-Bild ist.

**Offen.** Ob das Layout-Dokument das `layout-model`-JSON wörtlich ist oder eine normalisierte
Form mit stabilen Namen statt Speicher-IDs. Empfehlung: mit dem Modell wörtlich beginnen (IDs
sind innerhalb eines Dokuments stabil) und eine namensbasierte Form erst hinzufügen, wenn
Layout-Portabilität über Dokumente hinweg erforderlich ist. Layout-Portabilität über Dokumente
hinweg ist nicht Teil dieses Entwurfs.

---

## 8. Plattformmachbarkeit

Die Frage ist nicht nur „kann eine Binärdatei laufen?“, sondern „kann dieselbe
Engine-Operation laufen?“. Die Engine ist der gemeinsame Teil; der Adapter ist die
Plattformarbeit.

**Belege.** Die in dieser Durchsicht verwendete Apple-Laufzeit ist ein Lauf im
**iOS-Simulator** (iPhone 17, iOS 26.0), kein physisches Gerät und keine native
macOS-Binärdatei. Die Befunde zu Linux und Windows stammen aus eingechecktem Quellcode und
Build-Aufzeichnungen ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
[`docs/developers/build/windows.md`](build/windows.html) §6b, §6d und den Workflows); sie
wurden hier nicht ausgeführt. Die native macOS-CLI ist ein vorgeschlagener Port, kein
vorhandenes Artefakt.

| Plattform | Einmal-Programm | `serve` | Authoring über die Engine | Zugangsdaten | Belege und Status |
| --- | --- | --- | --- | --- | --- |
| Linux | Natives `mad` im PATH im Laufzeit-Image ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md), `Linux/verify-cli.sh`) | Ja | Ja: dieselben `MADCLIServe`-Quellen kompilieren | Vom Aufrufer geliefert; kein Speicher | Quellcode und Build-Aufzeichnungen; vollständig für M1a |
| Windows | Natives `mad.exe` ([`docs/developers/build/windows.md`](build/windows.html) §6b, §6d) | Ja; die WPF-Shell verwendet es | Ja; die paketierte App bündelt `mad.exe` | Windows Credential Manager für die App; vom Aufrufer geliefert für `mad` | Quellcode und Build-Aufzeichnungen; vollständig für M1a |
| macOS | **Keine native CLI.** `CLI/build.sh` baut für den iOS-Simulator und läuft über `xcrun simctl spawn` ([`docs/developers/cli.md`](cli.html) §4.2). | Ja, über den Simulator-Entwicklerbuild | Ja, aber über `MADocument` (ein `UIDocument`) auf Apple; das headless-only abfragebezogene `apply-connection` wird zurückgewiesen („requires a headless document“) | Vom Aufrufer geliefert | Nur Simulator-Lauf; nativer Port vorgeschlagen |
| iOS | Kein Prozess; die Sandbox hat kein `exec` | Nicht sinnvoll als lang laufender Prozess | Nur In-Process-Engine | Keychain-Abfrage / In-App | Kein Test auf physischem Gerät; Produktarbeit |

### 8.1 macOS

Die zwölf Frameworks bauen bereits für `macosx`; die native App tut es. Das fehlende Stück ist
ein CLI-Target, das sie linkt und `MADHeadlessDocument` verwendet, wie es die Linux- und
Windows-Builds tun, statt `MADocument` der App. Der ausgelieferte macOS-Entwicklerbuild ist kein
installierbares Kommando, und die Anforderung des ursprünglichen Entwurfs „jede Installation
liefert eine native ausführbare Datei“ ist eine Produktentscheidung, keine Tatsachenaussage.

**Vorgeschlagen.** Bauen Sie entweder das native Target oder erklären Sie, dass macOS-Authoring
eine App-Funktion ist, und behaupten Sie keine CLI-Parität. Empfehlung: bauen Sie es in M3; bis
dahin ist der Simulator-Build ein Entwicklerwerkzeug.

**Was geprüft werden muss, bevor der Port geschätzt wird.** Der mechanische Pfad ist eine
`macosx`-Konfiguration der CLI-Quellen, `MADHeadlessDocument` auf Apple, ein codesigniertes
Artefakt und ein `--smoke-test` in `Mac/build.sh`. Die Schätzung ist nicht ehrlich, bis diese
Punkte geprüft sind:

1. Alle zwölf Frameworks linken aus ihren `macosx`-Slices in ein `macosx`-CLI-Target, ohne
   Simulator, Xcode oder Docker zur Laufzeit.
2. Die Apple-CLI wechselt von `MADocument` zu `MADHeadlessDocument`, sodass die
   abfragebezogenen Operationen `apply-connection`, `node-result` und `layout-model` so
   funktionieren wie unter Linux/Windows.
3. Das Chinook-Szenario von der Erstellung bis zum Export und das Kompositionsszenario mit zwei
   Quellen laufen Ende-zu-Ende von einer sauberen Maschine aus.
4. Codesignierung, Notarisierung, Paketierung (Zip/Installer) sowie Größe und Startzeit der
   Binärdatei sind für ein installiertes Werkzeug akzeptabel.
5. Derselbe MADQL-Korpus, byte-identische Exporte und Layout-Prüfungen bestehen unter `macosx`.

Bis diese Messungen existieren, behandeln Sie den Aufwand als ungeschätzt.

### 8.2 iOS

Die App ist in einer Sandbox, hat keinen lang laufenden Prozess und kann keine andere
Binärdatei ausführen. In dieser Durchsicht wurde kein iOS-Verhalten auf einem physischen Gerät
getestet; das Folgende ist Design, und die Apple-Belege anderswo in dieser Datei stammen nur aus
dem Simulator. Ein nützlicher iOS-Adapter ist daher eine dokumentbezogene Aktion, keine Shell:

- **Aufruf.** Eine App-Intent-/Shortcuts-Aktion oder ein In-App-„Ausführen“-Panel empfängt ein
  argv-Array plus sicherheitsbezogene Dateihandles, die von der Person ausgewählt wurden. Es
  führt dieselben Engine-Operationen in-process aus und gibt stdout-Bytes, stderr-Bytes, einen
  Exit-Code und jedes Ausgabedokument zurück.
- **Fähigkeiten, die Sinn ergeben.** `inspect`, `describe`, `query`, `refresh` (mit einem über
  die Keychain aufgelösten Geheimnis oder einer Abfrage), `export`, `madql check/emit/apply`
  und `layout emit/apply` gegen das ausgewählte Dokument. Kein `serve`, keine beliebigen Pfade,
  keine persistente Zugangsdatendatei, keine Hintergrundaktualisierung jenseits des Budgets des
  Systems.
- **Erforderliche Arbeit.** App-Intents-/Shortcuts-Integration, ein Dokumentauswähler mit
  sicherheitsbezogenen Lesezeichen, ein Keychain-Geheimnisauflöser und eine Abfrage,
  Hintergrundaufgabenbehandlung für die Aktualisierung und ein Teilen-/Exportpfad für das
  Ausgabedokument. Dies ist Produktarbeit, kein Build-Flag.

**Offen.** Der iOS-Einstiegspunkt und ob ein separat gebrandeter Viewer ein neues Dokument
erzeugen darf. Empfehlung: Authoring bleibt im MAD Designer; der Viewer darf ein Dokument
ausführen und exportieren, aber kein neues schreiben. Die iOS-App ist zwischen Releases und
kehrt Anfang 2027 zurück; dieser Adapter ist M3 oder später.

### 8.3 Konformität

**Vorgeschlagen.** Eine Plattform beansprucht ein Kommando nur, wenn sie dieselbe
Engine-Revision ausführt und dieselben kanonischen Bytes, Diagnosen und Exit-Status wie der
Referenzbuild erzeugt:

1. Der MADQL-Korpus (`madql-spec.md` §7) unter Linux, Windows, nativem macOS und der
   iOS-Aktion: kanonische Bytes, Diagnosen, Schemata, Zeilenbeutel und überlebende
   Layout-Bindungen.
2. Treiberaufruf-Instrumentierung: emit, beide check-Modi und apply machen null
   Quellenverbindungen. Fügen Sie Quellen-, Parse-, Staging-Save- und
   Veröffentlichungsfehler ein; vergleichen Sie die Basis- und Zielbytes vorher und nachher.
3. Tests der installierten Binärdatei, einschließlich Pfaden mit Leerzeichen und
   UTF-8-Bezeichnern: erstellen, entdecken, bearbeiten, anwenden, erneut öffnen, aktualisieren,
   exportieren und die Zugangsdatenbindung.
4. Eingecheckte gewöhnliche, zusammengesetzte, Legacy- und SQL-Eingabe-Dokumente, unabhängig
   von generierten Fixtures. Ein getreuer Export oder das spezifizierte `E_UNREPRESENTABLE`;
   GUI-zu-Text- und Text-zu-GUI-Bearbeitungen auf jedem Host.
5. Ein erfasstes Kommando-/serve-Inventar aus dem kompilierten Dispatcher, das die
   Fixture-Zusicherungen abgleicht, bevor eine der numerischen Reservierungen (§5.2)
   eingefroren wird.

---

## 9. Kompatibilität mit dem ausgelieferten JSON-Vertrag

**Vorgeschlagen.** `mad serve` wird nicht ersetzt. Seine Methoden, Parameter und Antworten
bleiben rückwärtskompatibel. Neue Mitglieder sind additiv. Ein neuer optionaler Parameter wird
von einem alten Aufrufer ignoriert und hat einen dokumentierten Standardwert für einen alten
Server. `engine-info` gewinnt dieselben `commandContractVersion`- und
`madqlVersions`-Mitglieder wie `version --json`, sodass ein langlebiger Client sie einmal
entdecken kann.

Die eine bestehende Bedeutung, die erhalten bleiben muss: `error.code` von `serve` ist das
0–5-Vokabular der CLI, und der Fehler einer zusammengesetzten Aktualisierung trägt das
`source`-Objekt. Nummerieren Sie es nicht auf die neuen Prozess-Exits um; die beiden Vokabulare
unterscheiden sich absichtlich (§5.2).

**Offen.** Ob `mad serve` auch ein einzeiliges MADQL-Programm als Methode akzeptieren sollte
(`madql-check`, `madql-apply`), damit ein langlebiger Client den Text nutzen kann, ohne einen
Einmal-Prozess zu starten. Empfehlung: ja, aber erst nachdem die Einmal-Verben und der
gemeinsame Engine-Einstiegspunkt existieren; es ist eine dünne Projektion, kein zweiter Parser.

---

## 10. Meilensteine

| Meilenstein | Lieferung | Was er freischaltet |
| --- | --- | --- |
| **M1a — Discovery und Operation** | Ergänzungen an `version --json`; `inspect --json`; `describe --json`; `query --query/--json`; `refresh --json` mit attempt/available und Unterscheidung zwischen null Zeilen und Fehler; `result --json`; `mad credentials add/list/remove` und `--credentials-file`; `mad layout emit` (schreibgeschützt); gemeinsame Engine-Einstiegspunkte für die projizierten `serve`-Handler | Szenarien 1 (Authoring über `serve`), 3 (Graph über `inspect --json`, Fehler pro Quelle über `refresh --json`) und 4 (unbeaufsichtigter Lauf und Cache-Lesen) |
| **M1b — Abfragetext** | `mad madql check/emit/apply` für vorhandene Dokumente (nur Abfragegraph) | Szenario 2 (Text-Abfragebearbeitung plus Layout-emit) und gezielte Abfrageänderungen ohne Layoutverlust |
| **M2 — Authoring per Text** | `mad create`; `mad layout check/apply`; Kompositionsverben (`create --empty`, `import`, `compose input/outputs`); `export --query`; portable Layout-IDs, falls erforderlich | Die reine Text-Pipeline aus §4.1 und vollständiges Einmal-Authoring von Kompositionen |
| **M3 — Plattformparität** | Natives macOS-CLI-Target auf `MADHeadlessDocument`; iOS-App-Intent-/Shortcuts-Adapter; Konformitätsmatrix in §8.3 | Dieselben Aufgaben auf jeder Plattform, gemessen statt angenommen |

M1a/M1b halten Layout- und Kompositions-Authoring bewusst in `serve`. Das ist keine Lücke in
der Aufgabe — es ist die ausgelieferte Authoring-Engine — und es vermeidet, eine zweite
Layout-Oberfläche zu bauen, bevor die Textform entworfen ist. Die Aufteilung von M1 verhindert,
dass die risikoarme Discovery-/Operationsarbeit auf den Graph-Differ wartet, den MADQL verlangt.

Das geklärte MADQL-Ziel fügt eine echte Abhängigkeit hinzu: `mad madql run` verlangt eine
layoutunabhängige Projektion, einen Quellenbindungs-/Autorisierungsvertrag und einen
dokumentfreien Executor. Es ist nicht M1b; M1b bleibt die Bearbeitung vorhandener Dokumente.
Der eigenständige Lauf folgt M1b, und die Reihenfolge M1a/M1b/M2/M3 ist ansonsten unverändert.

---

## 11. Offene Entscheidungen

1. **Native macOS-CLI.** Ein `macosx`-Target bauen oder CLI-Parität nur für Linux/Windows
   erklären? Empfehlung: in M3 bauen, auf `MADHeadlessDocument`, damit die headless-only
   Operationen von `serve` funktionieren.
2. **iOS-Einstiegspunkt.** App-Intent, Shortcuts-Aktion, In-App-Runner oder keiner? Schreibt
   der Viewer Dokumente? Empfehlung: Authoring nur im Designer, Viewer
   lesen/ausführen/exportieren.
3. **Layout-Austausch.** Ist das `layout-model`-JSON der Austausch oder ein normalisiertes
   Dokument mit Namen? Empfehlung: Modell-JSON in M2; Namen nur für Portabilität über Dokumente
   hinweg.
4. **MADQL-Erstellung.** Darf ein Programm ein Dokument aus dem Nichts erzeugen, oder bleibt die
   Erstellung eine CLI-/`serve`-Operation? Empfehlung: Erstellung außerhalb von MADQL-Kern 1;
   die CLI weist IDs zu, MADQL bearbeitet einen vorhandenen Graphen. `madql-spec.md` §8 hält
   dies offen.
5. **Aktualisierungsstatus pro Knoten.** Meldet `refresh --json` eine Zahl pro Knoten oder nur
   die Wurzelzahl und die fehlerhafte Quelle? Empfehlung: Wurzelzahl plus fehlerhafte Quelle in
   M1a; Zahlen pro Knoten aus `result --query`, bis die Engine partiellen Erfolg melden kann.
6. **Das `--credentials`-argv-Geheimnis.** Aus Kompatibilität behalten, in Prosa als veraltet
   markieren oder entfernen? Empfehlung: behalten, warnen und die Datei zum dokumentierten Weg
   machen.
7. **Exit-Codes 6 und 7.** Nach dem Dispatcher-Inventar einfrieren (§12). Wenn ein künftiges
   Kommando eine eigene Fehlerklasse braucht, bekommt es 8, keine Umnummerierung.
8. **Abfragebezogene Endpunkt-Überschreibungen.** `--source` plus `--host`/`--port`/`--database`
   bei einer Komposition oder gar keine Überschreibungen? Empfehlung: die `--source`-Form, vor
   dem Endpunktvergleich der Zugangsdaten angewendet.
9. **Eigenständiger MADQL-Lauf.** Das Quellenbindungsformat und die Autorisierung, der
   dokumentfreie Executor und die Ergebnismaterialisierung sowie das Speichern in ein `.mad`
   sind die offenen Wahlen in [`madql-spec.md`](madql-spec.html) §8 Entscheidungen 13–15.
   Dieser Entwurf besitzt den Aufruf, den Ergebnisumschlag und die Exit-Codes; er wählt das
   Bindungs- oder Speicherdesign nicht.

---

## 12. Verifikationsprotokoll

Lauf am 2026-12-03 mit einer Binärdatei, die aus `a84df882f` gebaut wurde (Engine 9.1,
`MADBuildInfo` `r5260`; `sourceDirty` war `true`, weil dieses Entwurfsverzeichnis nicht
versioniert war) in einem **iOS-Simulator** (iPhone 17, iOS 26.0). In dieser Durchsicht wurden
kein physisches iOS-Gerät, keine native macOS-Binärdatei und keine Linux-/Windows-Binärdatei
ausgeführt.

| Prüfung | Ergebnis |
| --- | --- |
| `mad help`, `mad version --json` | Hilfe listet die acht Kommandos und Formate; Versions-JSON hat kein `commandContractVersion` oder `madqlVersions` |
| `mad inspect` an `CLI/Fixtures/London.portable.mad` | v1-Container, vier Mitglieder, 41 Abschnitte, 25 Elemente |
| `mad schema` an `Samples/Reports/Chinook-Composition.mad` | Zwei `Sqlite 3`-Schemata, je 11 Tabellen |
| `mad query` an derselben Komposition | Gibt das SQL der ersten Quellabfrage aus, nicht die Wurzel |
| `mad serve` `create` an `Samples/Reports/chinook.sqlite3` | Erstellte ein Dokument, importierte 11 Tabellen |
| `mad serve` `add-table` ×2, `add-link`, `set-link-type` | Abfragemodell mit vier aktiven Spalten, nachdem die Elemente hinzugefügt wurden |
| `mad serve` `layout-model`, `add-element`, `set-element-content` | Fügte ein Label und drei Datenfelder hinzu; das Layout-Modell meldete sie |
| `mad serve` `refresh` | `rowCount` 347, `elapsed` 0.055 s |
| `mad serve` `node-result` | 347 Zeilen, vier Spalten |
| `mad serve` `export` `json`, `json-report`, `csv` | Schrieb 59.274 / 183.691 / 17.605 Bytes |
| `mad serve` `write` und dann Einmal-`inspect`/`query` | Das gespeicherte Dokument öffnet sich erneut; die Abfrage zeigt den Join |
| `mad serve` `create-empty` + `import-child` von `MySQL.employees.mad`, ohne Zugangsdaten | Aktualisierung scheiterte mit Code 4 und `source {name, queryId, connectionString}` |
| Dasselbe mit `sourceCredentials` und ohne Server | Aktualisierung scheiterte mit Code 4, „could not connect“, dasselbe Quellenobjekt |
| Einmal-`mad refresh` auf der gespeicherten importierten Komposition | Textfehler nennt `'employees'`; Exit ist der Aktualisierungsfehler 4 |
| `mad refresh` an `Samples/Reports/Chinook-Composition.mad` | 347 Zeilen, Exit 0 |
| `mad refresh` an `CLI/Fixtures/London.portable.mad` hier | Exit 4: die SQLite-Datei ist in diesem Simulator nicht installiert, das ist also ein Umgebungsfehler, kein Abfrageergebnis |

Aus dem Quellcode gelesen statt ausgeführt: das Linux-Laufzeit-Image und `verify-cli.sh`; der
Windows-`mad.exe`-Build und die `serve`-Nutzung der WPF-Shell; die Zugangsdatenquellen und
-speicher in `docs/developers/data-sources.md`; die gestagte Aktualisierung und der
Cache-Namensraum in `MADHeadlessDocument.m` und `MADDocumentStore.m`; die Projektionsregeln für
den Abfragegraphen in `MADQueryFull.m` und `MADQueryActiveQueryFields.m`; der
SQL-Eingabe-Compiler und sein `sqlSourceText`-Schreiben in `MADSQLQueryCompiler.m`; die Layout-
und Kompositionshandler in `MADCLIServe.m`.

Nicht hier verifiziert: ein physisches iOS-Gerät (App Intents, sicherheitsbezogene Lesezeichen,
Keychain, Hintergrundgrenzen); eine native macOS-CLI; die Linux- und Windows-Binärdateien;
laufende MySQL-, PostgreSQL- oder SQL-Server-Server; konkurrierende Schreiber, die auf dasselbe
Ziel zugreifen; und Maßstab jenseits des Chinook-Laufs mit 347 Zeilen. Der Aufwand des nativen
macOS-Ports ist ungeschätzt, bis die Prüfungen in §8.1 erfolgt sind.

### Referenzen

- [`docs/developers/cli.md`](cli.html) — die ausgelieferte CLI-Anleitung.
- [`docs/developers/data-sources.md`](data-sources.html) — der Quellen-,
  Verbindungs- und Zugangsdatenvertrag; §3.5 ist die unbeaufsichtigte Bindung, die dieser
  Entwurf übernimmt.
- [`docs/developers/build/windows.md`](build/windows.html) §6d — die
  `serve`-Methodentabelle und die Windows-Prozessgrenze.
- [`docs/developers/sql-entry.md`](sql-entry.html) — der vorhandene SQL-Parser,
  Resolver, Compiler und das atomare Apply; der SELECT-Körper von MADQL verwendet ihn wieder.
- [Kompositionsberichte](../composition.html) — das Modell pro Knoten. Der abfragebezogene
  Layout-, Describe-, Node-Result- und Exportvertrag steht im internen Datensatz
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — die ausgelieferten Authoring-
  Methoden; [`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — die Ende-zu-Ende-Prüfung.
- [`madql-spec.md`](madql-spec.html) — die Abfragedefinitionssprache und ihre
  Repräsentierbarkeitsregeln.

## Korrekturen in Stage 2.1

Ein ausdrückliches Sichern einer vollständigen Vorschau übernimmt sie über die Belegtransaktion der Generation, wenn die Definition nach der Aktualisierung nicht bearbeitet wurde, die Vorschau weder begrenzt noch überschrieben wurde und ein „Sichern unter“ nicht ändert, wo eine relative SQLite-Quelle aufgelöst wird. Die Antwort des Sicherns erhält `"promoted": true|false`; eine fehlgeschlagene Veröffentlichung behält die Vorschau und meldet `promotionError`. Eine serve-Aktualisierung darf die Transportrichtlinie der Sitzung wiederholen oder verstärken; ein schwächerer Modus, ein anderer Servername oder andere CA-Inhalte scheitern vor dem Verbinden mit `E_DENIED`. Die deklarierte SQLite-Dezimalstelle bleibt durch Ausführung und CSV-/Text-Export erhalten.

