---
layout: default
lang: de-DE
title: "Die `mad`-Kommandozeilenschnittstelle (Entwurf)"
description: "Die Design-Aufzeichnung und der Meilenstein-Status für den Headless-`mad`-Kommandovertrag: Discovery, Szenarien, Layout, Zugangsdaten und Plattformmachbarkeit."
---

# Die `mad`-Kommandozeilenschnittstelle (Entwurf)

**Status (Master, 2026-12-16).** Der aktuelle Master (nach der Version v0.8.0) implementiert CLI-Stage 1, Stage 2 und Stage 3C, einschließlich der registry-basierten Kommandooberfläche, Zugangsdaten und Generations-Pins, des eigenständigen MADQL (`run`/`check`/`plan` und die `madql`-Aliase), der modernen Revision-5-MADQL-Dokumentpersistenz und des Authorings (`madql save`/`emit`/`apply` und `check --for-save`), der Containerfähigkeit `madql-definition`, typisierter Dokumentparameter bei `refresh`/`export` und der Parameteridentität von Beleg-Version 2. Das alte `MADQL 1;`-Bearbeitungsprofil bleibt die schmale Grenze für vorhandene Dokumente. Jobs, die Shell und MCP bleiben Stage 3; der iOS-Adapter bleibt vorgeschlagen. Die neueste öffentliche stabile Version **v0.8.0** (Tag `v0.8.0`, Engine 9.1 r5164) stammt aus der Zeit vor diesen Ergänzungen der Stages 1/2/3C und MADQL: Sie liefert die ursprünglichen acht Kommandos (`inspect`, `schema`, `query`, `refresh`, `export`, `write`, `serve`, `version`) und das Kompositionsprotokoll von `serve`, aber nicht die Kommandos der Stages 1/2, MADQL, das Einmal-Authoring oder die native macOS-CLI. Die ausgelieferte Kommandooberfläche, die Optionen und die Ausgabe sind in [`cli.md`](cli.html) dokumentiert; die MADQL-Sprache, die Revision-5-Persistenz und die alte Grenze stehen in [`madql-spec.md`](madql-spec.html). Die folgende Tabelle hält den Meilenstein-Status auf dem Master fest; der danach folgende Vorschlagstext bleibt als Design-Aufzeichnung erhalten, mit überschriebenen Aussagen, die inline markiert sind.

| Meilenstein | Status | Was auf dem Master ausgeliefert wird |
|---|---|---|
| M1a Discovery und Betrieb | **Ausgeliefert** | Ergänzungen an `version`, `inspect`/`describe`/`query`/`refresh`/`result`-JSON, Zugangsdaten, `result` und Generations-Pins |
| M1b eigenständiges MADQL | **Ausgeliefert** | `run`/`check`/`plan` (`madql`-Aliase), `sources list/show/test/schema`, `demo`; Kandidat-2-Grammatik und typisierte Parameter |
| M1b Abfragetext für vorhandene Dokumente | **Ausgeliefert** | `madql emit`, `madql apply`, `madql save`, `check --for-save`; moderne Revision-5-Persistenz und altes schmales Bearbeitungsprofil (siehe [`cli.md`](cli.html) §3.12) |
| M2 Authoring per Text | **Ausgeliefert** | `create`, `madql save/emit/apply`, `layout emit/init/check/apply/verify/preview/kinds`, `labels extract/check`, `sources capture/compare/check/apply`, `diff`, `compose init/check/build` |
| M3 native macOS-CLI | **Ausgeliefert** | `Mac/build.sh --cli`, `--install-cli DIR`, die Binärdatei in `MAD Designer.app` |
| M3 iOS-Adapter | Vorgeschlagen | App-Intent-/Shortcuts-Dokumentaktion (Stage 3 oder später) |
| Zugangsdaten | **Ausgeliefert** | Profile, Bindungen, Keychain, Credential Manager, Secret Service (Linux), Service-Maps, Einmal-Eingabe, Endpunkt-Pinning; Klartext-`--credentials USER:PASS` auf dem Master entfernt |
| Generationen | **Ausgeliefert** | `generation.json`-Beleg Versionen 1/2, `--generation`, `--cached`, `--max-age-seconds`; Parameter-Deklarations-Digest und schlüsselgebundener Wert-Fingerabdruck für parametrierte MADQL-Dokumente |
| Endpunktüberschreibungen bei der Aktualisierung | **Ausgeliefert** | `--source`/`--host`/`--port`/`--database` beschreiben eine einmalige Verbindung; `--param`/`--params` binden deklarierte Parameter an modernen MADQL-Dokumenten; gespeicherte Zugangsdaten schlagen bei Endpunktabweichung weiterhin geschlossen fehl |
| Layout, Komposition, Jobs, Shell, MCP | **Teilweise ausgeliefert** | `layout`, `compose`, `labels`, `sources` und `diff` sind ausgeliefert; `job`, `shell` und `mcp` sind Stage 3 |

**Stage 3C (auf dem Master implementiert).** Moderne Kandidat-2-MADQL-Programme werden in Speicherrevision 5 mit normalisierten `RptqMADQL*`-Tabellen, geprüftem kanonischem Text/Digest und stabilen Brückenidentitäten persistiert; Repositories, die sie enthalten, deklarieren die Container-1.1-Fähigkeiten `madql-definition` und `query-composition`. `madql save|emit|apply`, `check --for-save`, Parameter für `refresh`/`export` von Dokumenten und die MADQL-Zweige von `describe`/`query`/`validate` sind implementiert. Das alte `MADQL 1;`-Bearbeitungsprofil ist unverändert und bleibt die schmale Grenze. Parametrierte Generationen verwenden Beleg-Version 2; Veröffentlichung und gepinnte/gecachte Lesezugriffe prüfen den Deklarations-Digest und den schlüsselgebundenen HMAC-Wert-Fingerabdruck, ohne Klartext-Laufzeitwerte zu speichern.

Die Messungen in §1, §8 und §12 beschreiben die Basislinie vor Stage 1 (`a84df882f`), deren `CLI/Source` mit dem stabilen Tag `v0.8.0` identisch ist. Wo sie sagen, dass keine native macOS-CLI, kein eigenständiger MADQL-Lauf, keine JSON-Ausgabe und kein Einmal-Authoring existiert, haben die Status-Tabelle oben, die überschriebenen Inline-Hinweise und [`cli.md`](cli.html) Vorrang. Der Vorschlagstext wird nicht umgeschrieben.

Jede Aussage unten ist mit **Ausgeliefert**, **Vorgeschlagen** oder **Offen** markiert; Inline-Hinweise **Überschrieben** markieren ursprünglichen Vorschlagstext, den der aktuelle Master anders oder später als vorhergesagt implementiert hat, und **Basislinie**-Label kennzeichnen Evidenz vor Stage 1.

- **Ausgeliefert** bedeutet, dass der aktuelle Master-Quellcode oder ein Lauf einer aktuellen Master-Binärdatei es tut. Sofern nicht anders gesagt, beschreibt es nicht die stabile Version `v0.8.0`, die vor Stage 1 und Stage 2 liegt.
- **Vorgeschlagen** ist eine Anforderung, die dieser Entwurf einem benannten Meilenstein auferlegt (§10; üblicherweise die erste nutzbare Version). Sofern nicht als überschrieben markiert, ist sie auf dem aktuellen Master oder in einer Version nicht implementiert (zum Beispiel Jobs, Shell und MCP der Stage 3 sowie der iOS-Adapter).
- **Offen** ist eine Produkt- oder Designentscheidung, die der Maintainer treffen muss; Einträge halten fest, wo der aktuelle Master die Entscheidung gelöst hat.
- **Überschrieben** markiert historischen Vorschlagstext, der für die Design-Aufzeichnung erhalten bleibt; der Hinweis nennt, was der aktuelle Master stattdessen implementiert (und, wo relevant, was die stabile Version `v0.8.0` noch tut).

Die Schnittstelle wird an den Aufgaben gemessen, die ein Headless-Aufrufer abschließen muss:
ein Skript oder ein Build-Job, das ein Bericht öffnet, bearbeitet, ausführt und inspiziert,
ohne die App. Diese Prämisse ändert die ausgelieferten Kommandos nicht; sie legt die Aufgaben
fest, an denen die Schnittstelle gemessen wird.

---

**Stage-3D-Ergänzungen.** Dokumente mit Verbundabfragen (`UNION`, `UNION ALL`, `INTERSECT`, `EXCEPT`), Skalarfunktionen, `CAST` oder `%` schreiben Sprachversion 2 und deklarieren `madql-extended` (in `mad capabilities` aufgeführt); Basisprogramme bleiben Sprachversion 1 mit `madql-definition`. `mad credentials template DOC` leitet dieselben Quellbezeichner wie der Dokument-Refresh ab (einschließlich der gespeicherten MADQL-Quellsymbole) und akzeptiert explizite Optionen `--transport`, `--server-name`, `--trust` und `--ca` wie `credentials add`. Transport- oder Endpunkt-Überschreibungen je Aufruf bei `mad refresh` bleiben sitzungsbezogen und veröffentlichen nie eine Generation.

## 1. Was heute existiert

**Historische Basislinie.** Die Abschnitte §1, §8 und §12 dokumentieren die CLI mit acht Kommandos, die an `a84df882f` gemessen wurde; das `CLI/Source` dieses Commits entspricht dem stabilen Tag `v0.8.0`. Die registry-basierte Oberfläche des aktuellen Masters ist in [`cli.md`](cli.html) dokumentiert; Aussagen unten, dass keine JSON-Ausgabe, native macOS-CLI, kein eigenständiger MADQL-Lauf und kein Einmal-Authoring existiert, werden durch die Status-Tabelle oben überschrieben.

### 1.1 Die Einmal-Binärdatei

Auf der Basislinie leitete `mad <command> [options] <document.mad>` acht Kommandos weiter
([`CLI/Source/main.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/main.m),
`MADCLI.m`). Das Kommando war das erste Positionsargument; das zweite war das Dokument.
Optionen wurden vor oder nach dem Kommando akzeptiert, eine `--name=value`-Schreibweise wurde
akzeptiert, und jede unbekannte `--`-Option war ein Nutzungsfehler (`MADCLI.m:118-252` auf
der Basislinie). Der aktuelle Master parst Kommandos über die Registry in
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m);
der längste registrierte Pfad ist das Kommando, Optionen nehmen `--name value` oder
`--name=value`, `--` beendet Optionen, wiederholte skalare Optionen sind Fehler, und `--json`
wählt den Umschlag in §5.3.

| Kommando | **Basislinien**-Verhalten (`a84df882f`, gleiches CLI-Source wie `v0.8.0`) | Maschinenausgabe damals |
| --- | --- | --- |
| `inspect` | Liest nur den Container: Format, Mitglieder, Generator, Speicher, WAL, Miniaturansicht, Abschnitts-/Elementzählungen, Cache-Fußabdruck. | Nur Text. |
| `schema` | Gibt das erfasste Schema jeder `RptqDatabase` im Dokument aus, offline. Bei einer Komposition wird das Schema jeder Quelle der Reihe nach ausgegeben. | Nur Text. |
| `query` | Gibt das SQL aus, das die `mainQuery` des Dokuments erzeugt. Bei einer Komposition wird die Standardabfrage der Quelle aufgelöst, nicht die zusammengesetzte Wurzel (§1.4). | Nur Text. |
| `refresh` | Öffnet, verbindet, führt die (zusammengesetzte oder gewöhnliche) Aktualisierung aus, legt ein Ergebnis in einer Staging-Generation ab und veröffentlicht es. | Eine Zusammenfassung auf stderr; Exit 4 bei jedem Aktualisierungsfehler. |
| `export` | Aktualisiert das Dokument und schreibt dann das gewählte Format über `MADReportExporterRegistry`. | Bytes nach stdout oder `--out`; Exit 4, wenn die Aktualisierung scheitert, 5, wenn der Export scheitert. |
| `write` | Öffnet das Dokument erneut headless und schreibt es als `.mad`-Kopie. Es bearbeitet nicht. | Eine Zusammenfassung auf stderr; Exit 5 bei Fehler. |
| `serve` | Der durch Zeilenumbrüche getrennte JSON-Prozess aus §1.3. Er war auf der Basislinie die einzige Autorenoberfläche. | Eine JSON-Antwort pro Anfrage auf stdout. |
| `version` | Gibt die Engine-Identität aus; `--json` gibt `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty` und `capabilities` aus. | JSON mit `--json`. |

**Auf dem aktuellen Master (Stage 2):** Jedes Kommando ist ein Registry-Eintrag mit den globalen Optionen, dem JSON-Umschlag und dem Exit-Vokabular aus §5.2; `inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`, `export` und `write` unterstützen alle `--json`; `describe` und `inspect --json` legen Graph und Ausgaben offen; die Knotenauswahl nutzt ein zweites `NODE`-Argument oder `--query`/`--root`; `query` meldet `mode` (`refresh` oder `preview`); `refresh --json` meldet `attempt` und `available`; `result` und `export --cached`/`--generation` lesen den veröffentlichten Cache offline; `version --json` ergänzt `appVersion`, `commandContractVersion` 2, `madqlVersions` `[1]` und die Fähigkeits-Tokens der Stages 1/2. `serve` ist nicht mehr die einzige Authoring-Oberfläche; Einmal-Authoring-Kommandos sind in [`cli.md`](cli.html) §3.10 dokumentiert.

**Datenreihenfolge versus gerenderte Reihenfolge.** Ein Datenergebnis — `node-result`, CSV, JSON und die `mad result`-Lesung — steht in der kompilierten Spaltenalias-Reihenfolge der Abfrage (`MADQuerySelectExpressionActiveFields.m`), weil dieselbe Reihenfolge das erzeugte SQL und das Row-Cache-Schema ist. Ein gerenderter Bericht folgt stattdessen der Elementreihenfolge des Layouts. Beide sind unabhängig und müssen nicht übereinstimmen: Die Datenzeilen der Sales-Fixture sind `amount, id, label`, während ihre gerenderte Tabelle `id, label, amount` ist. Dies ist der ausgelieferte Vertrag, festgehalten in `CLI/Tests/run-sales-first-report-tests.sh`. Eigenständiges `mad run` folgt seiner expliziten Ausgabereihenfolge, und `madql save` erzeugt sein Standard-Tabellenlayout in dieser Reihenfolge. **Stage-3C-Aktualisierung:** Ein modernes Revision-5-Dokument persistiert explizit geordnete öffentliche Ausgaben, sodass seine Ergebnisspalten der geschriebenen Projektionsreihenfolge folgen; ein mit altem `MADQL 1;` gespeichertes Blatt bleibt `amount, id, label` als seine kompilierte Aktivfeld-Reihenfolge, während sein erzeugtes Layout `id, label, amount` ist.

Auf der Basislinie waren die Exit-Codes [`MADCLI.h:13-20`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLI.h): 0 Erfolg,
1 Nutzung, 2 Dokument nicht lesbar, 3 Datenbank nicht erreichbar (nur die Verbindungsmethoden
von serve), 4 Einmal-Aktualisierungs-/Abfragefehler, 5 Export- oder Schreibfehler. Das
Einmal-`refresh` meldete *jeden* Aktualisierungsfehler als 4, einschließlich fehlender
Zugangsdaten und eines nicht erreichbaren Servers (`CLI/Source/MADCLIRefresh.m` in `v0.8.0`);
Code 3 wurde vom Einmal-Pfad nicht verwendet. **Auf dem Master überschrieben:** Der
Registry-Dispatcher nutzt das breitere Exit-Vokabular in
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h):
0–9, 10 für `diff --exit-code` und 130 für Abbruch (§5.2). Codes 6, 7 und 8 sind zugewiesen,
nicht reserviert. `serve` behält seine Basislinien-Fehlercodes 0–5 in seinen JSON-Fehlerobjekten.

Auf der Basislinie aktualisierte `mad export` immer zuerst, sodass es keinen Weg gab, den
zuvor veröffentlichten Cache zu rendern, ohne die Quelle zu kontaktieren (`CLI/Source/MADCLIExport.m`
in `v0.8.0`). Das war in §4.4 wichtig. **Auf dem Master überschrieben:** `mad export --cached`
und `--generation` rendern den veröffentlichten Cache ohne Verbindung, und `mad result` liest
ihn offline; die Exporter-Suche liegt jetzt in
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m).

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

### 1.3 `mad serve` ist die ausgelieferte Sitzungsoberfläche

`mad serve` liest eine JSON-Anfrage pro Zeile und schreibt eine Antwort pro Zeile. Es ist der
Vertrag, den die Windows-WPF-Shell verwendet; [`docs/developers/build/windows.md`](build/windows.html)
§6d hält die Wire-Form und die Methodentabelle fest, und
[`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) prüft sie Ende-zu-Ende. Die
Methoden fallen in sieben Gruppen (die Wiederherstellungsgruppe ist eine Master-Ergänzung;
die Basislinie hatte sechs):

| Gruppe | **Ausgelieferte** Methoden |
| --- | --- |
| Sitzung | `open`, `create`, `create-empty`, `shutdown`, `engine-info`, `document-info` |
| Wiederherstellung | `recovery-list`, `recovery-checkpoint`, `recovery-discard`, `recovery-close`, `recovery-recover`, `recovery-adopt` (auf dem Master ergänzt) |
| Verbindung | `test-connection`, `connection`, `apply-connection` (optional `query`) |
| Abfragedefinition | `query`, `query-model`, `add-table`, `remove-table`, `add-link`, `set-link-type`, `swap-link`, `delete-link`, `add-predicate`, `remove-predicate`, `add-group`, `remove-group`, `validate-sql`, `apply-sql` |
| Layout | `layout-model`, `add-element`, `remove-elements`, `duplicate-elements`, `move-elements`, `set-element-geometry`, `set-element-content`, `set-element-typography`, `set-element-box-model`, `set-section`, `set-paper-size`, `barcode-types` |
| Komposition | `add-root`, `add-source`, `add-upstream`, `import-child`, `convert`, `set-root-outputs` |
| Daten und Ausgabe | `refresh` (optional `rows`, `credentials`, `sourceCredentials`), `node-result` (optional `query`, `summary`), `export` (optional `path`, `query`, `generation`), `write` |

`export` behandelt ein geliefertes `generation` als geprüfte Identität, nicht als Hinweis: Es muss eine nicht leere Zeichenkette sein, die die Generation des angeforderten Knotens benennt, und ein nicht verfügbares oder knotenfremdes Token scheitert ohne Daten- oder Zieländerung. Ein weggelassener Schlüssel behält die gewöhnliche Export-Semantik. Dateiexporte werden neben dem Ziel gestaged und nur bei Erfolg an ihren Platz verschoben.

Die Methodenkonstanten stehen in [`MADCLIServe.m:129-180`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) und
der Dispatcher in `MADCLIServe.m:4386-4505`. Die Operationen dahinter sind dieselben Fabriken
und `MADSQLQueryDocument`-Helfer, die die Mac- und Windows-Designer aufrufen; `add-table`
spiegelt `-addSchemaTableToQuery:`, `apply-sql` führt `MADSQLParser` →
`MADSQLStatementResolver` → `MADSQLQueryCompiler` aus, und `layout-model` liest das
abfragebezogene Layout, das der Designer bearbeitet. Der ursprüngliche Entwurf unterschätzte,
dass **ein Agent bereits substanzielles Authoring über die Basislinien-`mad`-Binärdatei
erledigen konnte, indem er das JSON von `serve` spricht.** **Auf dem Master überschrieben:**
dieselben Engine-Operationen sind auch über Einmal-Authoring-Kommandos erreichbar (`create`,
`madql save`/`emit`/`apply`, `layout ...`, `labels ...`, `sources ...`, `compose ...`, `diff`),
dokumentiert in [`cli.md`](cli.html) §3.10; `serve` bleibt die langlebige Sitzungsgrenze der
Apps und ergänzt den Wiederherstellungslebenszyklus und Generationsfelder.

`mad serve` ist zustandsbehaftet: `create` und `create-empty` schreiben das initiale Dokument,
und danach bearbeitet jede Mutation das offene Dokument; nichts erreicht wieder die Platte bis
`write`. Ein Aufrufer, der in einem Prozess bearbeitet und dann in einem anderen ein
Einmal-Verb ausführt, muss zuerst `write` ausführen.

**Wo welche Oberfläche ausreicht.** Auf der Basislinie reichte `mad serve` für jeden Schritt
des Authoring; die Einmal-Verben nicht. M1a machte Discovery, Aktualisierung/Ergebnis,
Zugangsdaten und Layout-Inspektion von der Shell aus ausreichend, ohne Authoring hinzuzufügen.
M1b fügte die MADQL-Abfragebearbeitung hinzu. M2 fügte Einmal-Erstellung, Layout-Anwendung und
Kompositions-Komfortfunktionen hinzu. §4.1 geht dasselbe Chinook-Beispiel an jedem Punkt
durch; die Meilensteintabelle steht in §10. **Auf dem Master überschrieben:** Die
Einmal-Verben M1a/M1b/M2 sind in Stage 1/2 innerhalb des Bearbeitungsprofils implementiert, und
der eigenständige MADQL-Lauf ist experimentell implementiert; `mad serve` bleibt die
langlebige Sitzungsgrenze für die Apps und inkrementelle Bearbeitungen. Die ursprüngliche
Meilenstein-Erzählung bleibt erhalten.

### 1.4 Lücken bei Discovery und Ausgabe auf der Basislinie

Die Aufzählungspunkte halten die Basislinien-Grenzen fest (`a84df882f` / `v0.8.0`); jeder
endet mit dem Status des aktuellen Masters:

- **Basislinie:** `version --json` hatte keine Kommandovertrags- oder Sprachversion. **Auf dem
  Master überschrieben:** `version --json` meldet `commandContractVersion` 2, `madqlVersions`
  `[1]`, `appVersion` und Fähigkeits-Tokens einschließlich `madql-standalone-1`,
  `madql-core-1`, `inspect-json`, `result`, `credentials-v2`, `row-output`, `localization` und
  `generation-pin`.
- **Basislinie:** Nur `version` beachtete `--json`; andere Kommandos akzeptierten das Flag und
  ignorierten es. **Auf dem Master überschrieben:** jedes Kommando beachtet `--json` mit dem
  Umschlag aus §5.3 außer `help`, `completion` und `serve`, die `--json` mit `E_USAGE`
  ablehnen (`help` schreibt Text, `completion` schreibt ein Skript und `serve` besitzt stdout
  für sein Sitzungsprotokoll), und `version`, das sein nacktes Identitätsobjekt statt eines
  Umschlags schreibt (siehe §5.3).
- **Basislinie:** `inspect` meldete Containerzählungen, nicht Abfragegraph, Quellenliste,
  Ausgaben oder Layout. **Auf dem Master überschrieben:** `inspect --json` meldet Dokumenttyp,
  Wurzel, jede Abfrage mit Flags/Name/Treiber/Blatt-Endpunkt/`endpointSHA256`/Composing-Eingaben/
  Ausgabeschlüsseln, Abschnitts-/Elementzählungen und Cache-Verfügbarkeit; das Layout wird über
  `describe`/`layout emit` gelesen.
- **Basislinie:** `schema` gab Quellenschemata aus, aber nicht, welche Abfrage welche Quelle
  verwendete. **Auf dem Master überschrieben:** `schema --json` meldet erfasste Schemata,
  während `describe --json` Treiber, Tabellen, Felder, Spalten, Ausgabeschlüssel und
  Abfragemetadaten eines Knotens meldet; `inspect --json` listet die Abfragezugehörigkeit.
- **Basislinie:** `query` gab bei einer Komposition das SQL der ersten Quellabfrage aus
  (geprüft an `Samples/Reports/Chinook-Composition.mad`); `query` von `serve` antwortete `""`
  für eine zusammengesetzte Wurzel, und keines meldete die Definition der Wurzel. **Auf dem
  Master überschrieben:** `query` akzeptiert einen Knoten (`NODE`, `--query` oder `--root`),
  gibt bei einem Composing-Knoten `inputs` und `graph` aus (sein `sql` ist leer) und meldet
  `mode` (`refresh` oder `preview`, Letzteres mit `--preview`).
- **Basislinie:** `refresh` hatte keine maschinenlesbare Zeilenzahl, verstrichene Zeit oder
  fehlerhaftes Quellenobjekt. **Auf dem Master überschrieben:** `refresh --json` meldet
  `attempt` (`status`, `rowCount`, `elapsed`), `available` (`generation`, `rowCount`,
  `publishedAt`), `published` und bei Fehler ein Fehlerobjekt, das Quelle und Phase nennt;
  siehe [`cli.md`](cli.html) §3.3.
- **Basislinie:** `export` konnte keinen Knoten auswählen; `export` von `serve` konnte es.
  **Auf dem Master überschrieben:** `export` akzeptiert einen Knoten, `--cached` oder
  `--generation`, um ein veröffentlichtes Ergebnis ohne Verbindung zu rendern, und dieselben
  sitzungsgebundenen Endpunktüberschreibungen wie `refresh`.
- **Basislinie:** `write` kopierte ein Dokument und konnte keine Änderungen eines anderen
  Prozesses speichern. **Aktueller Master:** `write` ist weiterhin eine Round-Trip-Kopie und
  speichert keine Änderungen eines anderen Prozesses; Einmal-Bearbeitungen werden von `madql
  apply`, `layout apply`, `sources apply`, `compose build` und `create` in ein neues Dokument
  geschrieben (Bearbeitung an Ort und Stelle gibt es nicht).

Die öffentliche CLI-Anleitung, [`docs/developers/cli.md`](cli.html) §1, sagte früher, die
CLI „entwirft keine Dokumente“. Das war schon auf der Basislinie für `mad serve` falsch und
ist für die Einmal-Authoring-Kommandos des aktuellen Masters falsch; die ausgelieferte
Anleitung unterscheidet die Berichtsbefehle von den Authoring-Kommandos und `serve`. Dieser
Entwurf bleibt die Design-Aufzeichnung und der Vorwärtsvertrag für die verbleibenden Stufen.

---

## 2. Was dieser Entwurf ändert und was nicht

**Status-Hinweis.** Der aktuelle Master implementiert die eine Authoring-Engine, die additiven Discovery-Mitglieder und den Großteil der Einmal-Oberfläche in Stage 1/2, aber nicht jedes Kompatibilitätsdetail unten; Inline-Hinweise nennen die Unterschiede, und die stabile Version `v0.8.0` stammt aus der Zeit vor diesen Änderungen.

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

**Auf dem Master überschrieben / implementiert:** Der gemeinsame registry-basierte Dispatcher und die Einmal-Kommandos (`create`, `madql`, `layout`, `labels`, `sources`, `compose`, `diff`, Zugangsdaten) sind implementiert; `mad credentials` wurde als native Profile/Service-Maps/Einmal-Eingabe ausgeliefert statt als dateibasierte Bindung aus §4.4. Der ursprüngliche Regeltext bleibt erhalten.

**Vorgeschlagen, Kompatibilität — auf dem Master überschrieben.** Der Entwurf behielt den
nachsichtigen Legacy-Parser der acht Basislinien-Kommandos und wandte die strengen Regeln aus
§5 nur auf neue Kommandos an. Stage 1/2 ersetzte den Legacy-Parser durch den einen
Registry-Parser: Alle Kommandos, einschließlich der sieben ursprünglichen Berichtsverben,
lehnen jetzt wiederholte skalare Optionen, unbekannte Optionen und fehlende Optionswerte als
Nutzungsfehler ab, akzeptieren `--` als Optionsende und melden das Exit-Vokabular aus §5.2. Sie
akzeptieren weiterhin `--name=value`, `--format` und `--out`, wo dokumentiert (mit
`-o`/`-f`-Aliassen), aber Klartext-`--credentials USER:PASS` wurde auf dem Master entfernt.
Die stabile Version `v0.8.0` hat noch den alten nachsichtigen Parser.

**Vorgeschlagen, additive Discovery — auf dem Master implementiert.** `mad version --json`
meldet `commandContractVersion` 2 (der Entwurf sagte 1 voraus), `madqlVersions` `[1]`,
`appVersion` und die Fähigkeits-Tokens einschließlich `madql-core-1`. Das folgende JSON ist der
frühe Vorschlag für Version 1 und bleibt als Historie erhalten; eine ältere Engine lässt die
Mitglieder weg.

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

**Offen — auf dem Master gelöst.** In `version --json` trägt das vorhandene Fähigkeitsarray
Sprach-Tokens (`madql-standalone-1`, `madql-core-1`) neben `madqlVersions`; `grammarProfiles`
wird von `mad capabilities --json` ausgegeben, nicht von `version --json`, listet `standalone-1`
und `document-1` auf; `parameters` meldet dort die Unterstützung deklarierter Parameter. Die
Basislinien-Empfehlung, das Array zu behalten und `madql-core-1` dort hinzuzufügen, statt ein
separates `languages`-Objekt einzuführen, ist das, was ausgeliefert wurde. **Stage 3C:** Das
Fähigkeitsarray trägt außerdem `madql-definition` neben `query-composition`, wenn der Build
Revision-5-Dokumente versteht.

**Nicht-Ziele.** Dieser Entwurf fügt keine zweite Abfragesprache hinzu (MADQL ist in der
Begleitdatei), keinen zweiten SQL-Compiler (der bestehende `MADSQLParser`-Pfad wird
wiederverwendet), kein zweites Layout-Modell (`layout-model` ist das Modell), keinen
Zugangsdatenspeicher in der Engine und keine Föderations-Engine. Er ändert weder das
`.mad`-Format noch die Speicherrevision. **In Stage 3C überschrieben:** Das `.mad`-Format und
die Speicherrevision änderten sich für moderne MADQL-Dokumente — Container 1.1 mit der
`requirements.plist`-Fähigkeit `madql-definition` (neben `query-composition`),
Speicherrevision 5 mit der normalisierten `RptqMADQL*`-Erweiterung und Beleg-Version 2 für
parametrierte Veröffentlichungen. Der ursprüngliche Satz bleibt als Eingrenzungsaussage des
Entwurfs erhalten.

---

## 3. Die vorgeschlagene Einmal-Oberfläche

**Status-Hinweis.** Die meisten Kommandos dieser Oberfläche wurden auf dem Master in Stage 1/2
(M1a, M1b und M2) ausgeliefert, mit den unten genannten Unterschieden und dokumentiert in
[`cli.md`](cli.html). Der Syntaxblock ist der ursprüngliche Vorschlag, nicht die
ausgelieferte Optionsmenge; behandeln Sie ihn als Design-Aufzeichnung.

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
             save  PROGRAM --out NEW.mad [--bindings FILE]          # shipped on master (experimental; editing profile)
             check PROGRAM [--against BASE | --bindings FILE] [--json]
             emit  BASE [--out PATH]
             apply PROGRAM --against BASE --out NEW [--json]
mad layout   emit  DOC [--query ID] [--out PATH]                # M1a; shipped on master
             check LAYOUT --against DOC [--query ID] [--json]   # M2; shipped on master
             apply LAYOUT --against DOC [--query ID] --out NEW  # M2; shipped on master
mad credentials add --file FILE DOC --source ID --credentials USER:PASS
                list --file FILE DOC [--json]
                remove --file FILE DOC --source ID
mad serve    [--verbose]                                        # unchanged
mad version  [--json]                                           # extended
```

`DOC` und `BASE` sind Pfade. `PROGRAM` ist `-` für stdin. Bei `emit` wählt `--out -` oder kein
`--out` stdout. Ein Pfad mit Leerzeichen ist ein argv-Element; das Werkzeug führt keine
Glob-Expansion durch.

**Auf dem Master ausgeliefert:** Die Kommandos M1a/M1b/M2 sind mit den Optionsmengen und
Umschlägen in [`cli.md`](cli.html) §3.10 implementiert. Die Syntax oben ist der ursprüngliche
Vorschlag; insbesondere ist die ausgelieferte `create`-Form
`NEW (--empty | --driver TOKEN [connection])`, die Zugangsdatenfamilie verwendet native
Profile/Service-Maps und Einmal-Eingabe (kein `--credentials-file` oder
`--credentials USER:PASS`), und `madql save` verlangt `--bindings` plus einen Schema-Snapshot
oder einen Live-Katalog. **Stage 3C:** `madql save|emit|apply` akzeptieren moderne
Kandidat-2-Programme und persistieren/lesen/aktualisieren Revision-5-Dokumente;
`check --for-save` verlangt `--bindings` plus `--live` oder `--snapshot` und validiert moderne
Programme ebenso wie alte Programme; `refresh` und Live-`export` akzeptieren wiederholbares
`--param NAME=JSON` und `--params FILE` für moderne MADQL-Dokumente. `result` und gecachte
Exporte prüfen parametrierte Generationsbelege gegen die effektiven Parameterwerte des
Aufrufers.

`mad madql run` ist der eigenständige Workflow: Es führt das Programm gegen vom Aufrufer
gebundene Quellen aus und gibt ein tabellarisches Ergebnis zurück; kein `.mad` ist
erforderlich. `mad madql apply` ist der Bearbeitungsworkflow für vorhandene Dokumente: Es
ersetzt Prädikate und Sortierung in einem Basisdokument, während es Layout, Feldidentitäten und
umgebenden Zustand bewahrt, und verweigert strukturelle Änderungen (Tabelle, Alias, Join oder
Ausgabebindung) mit `E_UNSUPPORTED` (eine unvollständige Blattprojektion ist
`E_UNREPRESENTABLE`). `--against DOC` bei `run` löst Quellennamen optional aus den Quellen
eines Dokuments auf; es ist nicht erforderlich. **Auf dem Master überschrieben:** `madql save`
wird als Brücke von einem eigenständigen Programm zu einem neuen `.mad`-Dokument ausgeliefert;
moderne Kandidat-2-Programme werden als Revision-5-Dokumente mit expliziten öffentlichen
Ausgaben, Ausdrücken, `WITH`-Relationen, Joins, Gruppierung und Parametern persistiert, während
alte `MADQL 1;`-Programme das schmale Bearbeitungsprofil behalten. Es verlangt `--bindings`
und einen Schema-Snapshot (`--snapshot`) oder eine Live-Erfassung, verweigert nicht
darstellbare Formen vor dem Schreiben mit `E_UNREPRESENTABLE` und ersetzt kein vorhandenes
Ziel (`E_CONFLICT`). Der ursprüngliche Entwurf behandelte `save` als künftige Brücke; siehe
[`cli.md`](cli.html) §3.10–3.12 und [`madql-spec.md`](madql-spec.html).

### 3.1 Was jede Version ausreichend macht

| Oberfläche | Wofür sie ausreicht | Chinook-Beispiel |
| --- | --- | --- |
| Heute: `mad serve` | Jeder Authoring- und Operationsschritt; die Einmal-Verben lesen, führen aus und kopieren nur | Erstellen, Tabellen und den Join hinzufügen, das Label und die Datenfelder verfassen, aktualisieren, exportieren, speichern |
| Heute: Einmal-Verben | `inspect`, `schema`, `query`, `refresh`, `export`, `write` | Das gespeicherte Dokument lesen, es aktualisieren, CSV exportieren |
| M1a: Einmal-Discovery und -Operation | `inspect`/`describe`/`query`/`refresh`/`result` als JSON, `layout emit`, Zugangsdatendatei | Den gespeicherten Graphen entdecken, mit einer Bindung aktualisieren, das vorherige Ergebnis lesen, das Layout emittieren |
| M1b: Einmal-Abfragetext (Bearbeitung) | `mad madql check`/`emit`/`apply` für einen vorhandenen Graphen | Ein Prädikat oder einen Join ändern, ohne das Layout zu berühren |
| Eigenständiger Lauf (auf dem Master ausgeliefert, experimentell) | `mad madql run` mit Bindungen und Zugangsdaten; kein `.mad` | Billing und Ledger ohne Bericht verknüpfen |
| M2: Einmal-Authoring | `mad create`, `layout check`/`apply`, Kompositionsverben, `export --query` | Aus einem leeren Verzeichnis erstellen, eine Abfrage und ein Layout anwenden, einen Knoten exportieren |

**Status auf dem Master:** Jede Zeile außer der ursprünglichen `Today`-Basislinie ist
implementiert (M1a, M1b, eigenständiger Lauf, M2) oder teilweise in M3 (native macOS-CLI
ausgeliefert; iOS-Adapter vorgeschlagen). Die Stage-3-Jobs, Shell und MCP bleiben
unimplementiert. Die Tabelle behält den Meilensteinplan.

**M1a fügt keinen zweiten Authoring-Pfad für Layout oder Komposition hinzu.** Diese Aufgaben
laufen bereits über `mad serve`; M1a fügt Discovery, Aktualisierung/Ergebnis, Zugangsdaten und
Layout-Inspektion hinzu. M1b fügt die MADQL-Abfragebearbeitung hinzu. M2 fügt `mad create`,
`mad layout apply` und Kompositions-Komfortfunktionen hinzu. M3 fügt die native
macOS-Binärdatei (auf dem Master ausgeliefert) und den iOS-Adapter (noch vorgeschlagen) hinzu.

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
| `mad madql save` (auf dem Master ausgeliefert, experimentell) | Speicherschreiben und ID-Zuweisung; Lowering des Bearbeitungsprofils | Enges Profil: eine Tabelle pro Blatt, jedes gespeicherte Feld projiziert, erzeugtes Tabellenlayout; verweigert Aggregate, `GROUP BY`, mehrere Sortierungen und Mehr-Tabellen-Blätter mit `E_UNREPRESENTABLE` |
| `mad layout` | `serve` `layout-model` und die neun Mutationen | Ein kanonischer JSON-Emitter; ein gestagter, konfliktgeprüfter Applier |
| `mad credentials` | `docs/developers/data-sources.md` §3.3 und §3.5 | Die Bindungsdatei und der Endpunktprüfer; kein Engine-Speicher |

**Auf dem Master überschrieben:** Die Zuordnungen oben sind in Stage 1/2 implementiert, sofern nicht anders vermerkt; die Spalte „Neue Engine-Arbeit“ hält fest, was der Vorschlag erwartete, nicht verbleibende Arbeit. Das alte Bearbeitungsprofil wird von `madql save`, `madql emit`, `madql apply` und `check --for-save` in [`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m) geteilt. Das alte Profil ist bewusst eng: Ein Blatt liest eine Tabelle und projiziert jedes gespeicherte Feld (mit optionalen Prädikaten und höchstens einer Sortierung); eine zusammengesetzte Abfrage verknüpft gespeicherte Abfragen auf Gleichheit, projiziert benannte Ausgabeschlüssel und darf Prädikate und höchstens eine Sortierung haben. Aggregate, `GROUP BY`, mehrere Sortierungen, Mehr-Tabellen-Blätter und Blatt-Ausgabealiasse werden vor jedem geschriebenen Byte mit `E_UNREPRESENTABLE` verweigert. Altes `madql apply` ersetzt nur Prädikate und Sortierung; strukturelle Änderungen werden mit `E_UNSUPPORTED`, fehlende Feldbindungen mit `E_BINDING` verweigert. **Stage 3C:** Moderne Kandidat-2-Programme verwenden stattdessen `MAD/Source/MADQL/MADQLDocumentPersistence`, `MADQLDocumentAuthoring` und `MADQLDocumentRefresh` mit der Revision-5-Speichererweiterung; `save` erstellt ein Revision-5-Dokument mit Container 1.1, `emit` regeneriert kanonischen Text, der gegen den gespeicherten Digest geprüft wird, und `apply` erhält Layout-/Feldidentität für kompatible Bearbeitungen. Siehe [`cli.md`](cli.html) §3.12 und [`madql-spec.md`](madql-spec.html).

---

## 4. Szenarien

Jedes Szenario nennt die Aufgabe, zeigt die **Basislinien**-Sequenz aus `a84df882f`/`v0.8.0`,
dann die **vorgeschlagene** Einmal-Form, dann die auf der Basislinie festgehaltenen Lücken.
Die Basislinien-Sequenzen wurden ausgeführt, wo §12 es sagt. Auf dem aktuellen Master sind die
Einmal-Kommandos M1a/M1b/M2 und eigenständiges MADQL experimentell implementiert (Stage 1/2)
mit den unten und in [`cli.md`](cli.html) genannten Grenzen des Bearbeitungsprofils; die
ursprünglichen vorgeschlagenen Sequenzen bleiben als Design-Aufzeichnung erhalten, nicht als
Aussage, dass sie unimplementiert sind. Stage-3-Jobs, Shell und MCP sowie der iOS-Adapter
bleiben unimplementiert.

### 4.1 Von einem leeren Verzeichnis zu einem fertigen Bericht

**Aufgabe.** Das Schema einer Quelle entdecken, einen Bericht erstellen, seine Abfrage
definieren, ein einfaches Layout entwerfen, ihn aktualisieren, das Ergebnis inspizieren und
einen fertigen Bericht exportieren.

**Auf der Basislinie ausgeliefert.** `mad serve` schließt diese Aufgabe bereits ab. Die folgende Sequenz ist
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

- Das Layout-Modell (`serve` `layout-model` oder `mad layout emit`, auf dem Master ausgeliefert) liefert jeden Abschnitt
  und jedes Element mit seiner Feldbindung (`field`), seinem Abschnitt (`section`), seinem
  Rahmen (`x`, `y`, `w`, `h`), seiner Typografie und der Papiergröße. Es braucht keine
  Verbindung.
- `export --format json-report` liefert den Seitendurchlauf:
  `report.pages[].sections[].rows[].lines[]`, mit `kind`, `frame` und aufgelöstem `text`
  jeder Zeile. Es beweist, dass die Felder die Seite erreichten und gerendert wurden. Es
  aktualisiert, braucht also eine erreichbare Quelle oder einen veröffentlichten Cache; auf
  dem Master rendert `export --cached` den veröffentlichten Cache ohne Verbindung, und
  `mad result` (oder `node-result` im Prozess) liest ihn offline.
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

**Auf dem Master überschrieben:** `mad describe`, `mad layout emit` und `mad create` wurden in
Stage 1/2 ausgeliefert; die M1a/M2-Labels halten den ursprünglichen Plan fest.

**Vorgeschlagen, M2.** Die reine Text-Pipeline:

```sh
mad create report.mad --driver sqlite3 --file ./chinook.sqlite3
mad describe report.mad --json
mad madql apply query.madql --against report.mad --out report-query.mad
mad layout apply layout.json --against report-query.mad --out report-designed.mad
mad refresh report-designed.mad --json
mad export report-designed.mad --format pdf --out report.pdf
```

**Auf dem Master überschrieben:** Diese Pipeline ist innerhalb des Bearbeitungsprofils
implementiert (zum Beispiel `mad create`, `mad describe`, `mad madql apply`, `mad layout
apply`, `mad refresh`, `mad export`). Ein Programm außerhalb des Bearbeitungsprofils
(Aggregate, `GROUP BY`, mehrere Sortierungen, Mehr-Tabellen-Blatt) wird vor dem Schreiben mit
`E_UNREPRESENTABLE` verweigert.

**Basislinien-Lücken und Master-Status.** (a) **Basislinie:** Die Einmal-Oberfläche konnte
nicht erstellen oder bearbeiten. **Auf dem Master überschrieben** für Authoring innerhalb des
Bearbeitungsprofils (`create`, `madql save/emit/apply`, `layout
init/emit/check/apply/verify/preview/kinds`, `sources ...`, `labels ...`, `compose
init/check/build`, `diff`); Bearbeitung des Eingabedokuments an Ort und Stelle wird weiterhin
nicht angeboten. (b) **Basislinie:** `add-element` deckte sechs Arten ab — statisches Label,
Datenfeld, Aggregat, Bild, Linie, Barcode — und nicht die Arten Gruppenschlüssel, Diagramm,
Formel, Aggregatfunktionsliste, Leerraum oder Label-Link, die das Dokumentmodell deklariert
([`MADDocumentObjectType.h:14-25`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentObjectType.h)).
**Aktueller Master:** `layout kinds --json` meldet Create/Edit/Render-Unterstützung für
`static-label`, `line`, `data-field`, `aggregate`, `barcode`, `image` und `group-key`;
`formula`, `chart` und `label-link` sind nur für emit (nicht erstellt, bearbeitet, in der
Vorschau gezeigt oder gerendert), und Aggregate-Function-List- und Whitespace-Elemente werden
vom Interchange-Modell nicht unterstützt; `serve` `add-element` akzeptiert weiterhin nur die
sechs Basislinien-Arten. (c) Das Layout-Modell v1 zeichnet die `row`-Nummer eines Elements
auf, aber `layout apply` hängt Elemente an die erste Zeile eines Abschnitts und legt kein
Rows-Array offen; das Hinzufügen von Zeilen zu einem Band bleibt nicht unterstützt. (d) Es gibt
weiterhin kein Z-Reihenfolge-Primitiv über Abschnittsplatzierung und Layout-Reihenfolge hinaus.
(e) **Auf dem Master teilweise überschrieben:** `layout check` prüft ein Modell offline,
`layout verify` durchläuft eine veröffentlichte Generation und meldet Rendering-Defekte wie
Elemente außerhalb der Seite oder leere Elemente, und `mad diff --scope layout` vergleicht
Layouts semantisch; nur `export --format json-report` beweist den gerenderten Seitendurchlauf
(§7).

**Erste Version oder später.** `mad create` und `mad describe` wurden in Stage 1/2
ausgeliefert. Fehlende Elementarten und Zeilen-Authoring bleiben zukünftige Arbeit in der
Reihenfolge, in der das Produkt sie braucht. Diagramm-, Formel- und Label-Link-Elemente
brauchen Renderer-/Bearbeitungsverträge und Designer-Oberflächen, nicht nur einen serve-Arm
(Gruppenschlüssel rendert jetzt im Layout-Modell; Formel, Diagramm und Label-Link bleiben nur
für emit). Behaupten Sie keine „Layout-Parität“, bis der Abnahmetest von §7 besteht.

### 4.2 Ein vorhandenes Dokument öffnen, es entdecken, eine Sache ändern und beweisen, dass der Rest überlebt hat

**Aufgabe.** Ein `.mad` öffnen, seinen Inhalt und seine Fähigkeiten entdecken, eine gezielte
Änderung vornehmen, es speichern und prüfen, dass unabhängiger Berichtsinhalt überlebt hat.

**Auf der Basislinie ausgeliefert.** `mad inspect` meldet den Container; `mad schema` meldet das Schema jeder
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

**Auf dem Master überschrieben:** `mad inspect --json`, `mad describe`, `mad query`,
`mad result`, `mad madql emit`/`apply` und `mad layout emit` wurden in Stage 1/2 ausgeliefert;
die ausgelieferten Optionen und Umschläge stehen in [`cli.md`](cli.html) §3.3 und §3.10.
`madql apply --json` meldet `path`, `bytes` und `queries` statt eines detaillierten
Knoten-/Feld-Änderungsberichts; beweisen Sie die Erhaltung mit `mad diff`, `madql emit` und
`layout emit`-Vergleichen. **Stage 3C:** Moderne Revision-5-Dokumente unterstützen
Alias- und Projektionsreihenfolge-Bearbeitungen, die Feld-/Layoutidentität erhalten; `madql
emit` regeneriert kanonischen Text aus der gespeicherten Struktur; und
`describe`/`query`/`validate` melden `driver: "madql"` mit öffentlichen Ausgaben oder
kanonischem Text.

**Vorgeschlagen, M2.** `mad layout apply` macht die Layout-Hälfte per Text editierbar; bis
dahin ist die Layout-Hälfte `layout-model` von `serve` plus seine Mutationen.

**Auf dem Master überschrieben:** `mad layout check` und `mad layout apply` wurden in Stage 2
ausgeliefert, zusammen mit `layout init`, `layout verify`, `layout preview` und `layout kinds`.

**Basislinien-Lücken und Master-Status.** Auf der Basislinie gab es keinen ausgelieferten
Inhaltsdigest und keinen Diff; `inspect` konnte nicht beantworten: „Welche Abfragen und
Ausgaben hat dieses Dokument?“; `query` war nicht abfragebezogen als Einmal-Verb verfügbar; und
das Layout-Modell war nur über `serve` verfügbar. **Auf dem Master überschrieben:** `mad diff`
vergleicht Dokumente semantisch und `--if-match` fixiert einen SHA-256-Digest bei
`apply`-Kommandos (`E_CONFLICT` bei Abweichung); `inspect --json` meldet den Graphen,
`describe --json` meldet Tabellen, Felder, Spalten und Ausgabeschlüssel, und `query` wählt
einen Knoten und meldet `mode`; `layout emit` schreibt das versionierte Layout-Modell offline.
Ein Umzug an einen neuen Pfad erzeugt weiterhin einen neuen Cache-Namensraum, sodass das
überarbeitete Dokument keine zwischengespeicherten Zeilen hat, selbst wenn das Basis-Dokument
welche hatte
([`MADDocumentStore.m:57-66`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADDocumentStore.m)); die Verifikation
muss die Definition vergleichen, nicht den Cache.

### 4.3 Eine Komposition aus Berichten auf verschiedenen Verbindungen bauen

**Aufgabe.** Eine Komposition aus Berichten mit verschiedenen Datenbankverbindungen bauen, ihren
Graphen und ihre Join-Schlüssel inspizieren, sie aktualisieren und die fehlerhafte Quelle
identifizieren, wenn eine Verbindung nicht verfügbar ist.

**Auf der Basislinie ausgeliefert.** Das Verfassen von Kompositionen gehört zu `serve`:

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
([`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)).

**Vorgeschlagen, M1a.** `mad inspect --json` muss denselben Graphen offenlegen: Dokumenttyp,
Wurzel, `isRoot`/`isComposing`/Name/ID jeder Abfrage, Treiber und Endpunkt jedes Blatts (nie
ein Geheimnis), Upstream-Eingaben, Verknüpfungen und geordnete Ausgaben jeder zusammengesetzten
Abfrage. `mad refresh --json` muss bei Fehler das Objekt der fehlerhaften Quelle und bei Erfolg
die Zeilenzahl der Wurzel zurückgeben. `mad result --query N --json` muss einen Knoten lesen,
ohne zu aktualisieren.

**Auf dem Master überschrieben:** `inspect --json` meldet den Graphen (Abfrage-Flags/-Namen,
Blatt-Endpunkte mit `endpointSHA256`, Composing-Eingaben, Ausgabeschlüssel,
Abschnitts-/Elementzählungen); `refresh --json` meldet `attempt`, `available`, `published` und
einen Fehler, der die fehlerhafte Quelle nennt; `result` wählt einen Knoten und liest offline.
`describe` und `query` legen Knotendefinitionen offen.

**Vorgeschlagen, M2 — auf dem Master anders implementiert.** Das Verfassen von Kompositionen
wurde als `mad create --empty` und die Manifest-Familie `mad compose init --input NAME=DOC...
--out MANIFEST`, `mad compose check MANIFEST` und `mad compose build MANIFEST --out NEW`
ausgeliefert (Offline-Importe, Joins, Typen und Ausgaben); es gibt kein `mad import` oder
`mad compose input/outputs`-Kommando. Siehe [`cli.md`](cli.html) §3.10.

**Basislinien-Lücken und Master-Status.** (a) Auf der Basislinie gab es kein
Einmal-Authoring von Kompositionen und kein Lesen/Exportieren pro Knoten. **Auf dem Master
teilweise überschrieben:** Kompositions-Authoring existiert über die Manifest-Kommandos
`compose init/check/build` und `create --empty`, und die Knoten-Kommandos `describe`, `query`,
`result` und `export` wählen einen Knoten. Inkrementelle Graph-Bearbeitungen (`add-link`,
`set-link-type`, `add-upstream`, `set-root-outputs`) bleiben `serve`-Methoden; es gibt kein
Einmal-`mad import` oder `mad compose input/outputs`. (b) **Auf dem Master überschrieben:**
`inspect --json` listet jede Abfrage mit ihrem Blatttreiber/Endpunkt und ihren
Composing-Eingaben, und `describe --query` meldet Tabellen, Felder, Spalten und
Ausgabeschlüssel eines Knotens; `schema` allein gibt weiterhin die erfassten Quellenschemata
aus. (c) **Auf dem Master überschrieben:** `mad query DOC --root` oder `--query ID` gibt das
SQL eines Knotens oder `inputs`/`graph` und `mode` eines Composing-Knotens aus. (d) **Auf dem
Master überschrieben:** `refresh` und `export` akzeptieren `--source ID`/`--source NAME` mit
`--host`/`--port`/`--database` für eine einmalige Verbindung; ein Dokument mit mehreren
Blattquellen muss eine nennen, ein Blatt, das eine Datenbankdefinition mit einem Geschwister
teilt, wird verweigert statt umgeleitet, gespeicherte Zugangsdatenbindungen schlagen bei einer
Endpunktabweichung weiterhin geschlossen fehl, und eine Überschreibung ist eine
sitzungsgebundene Vorschau (`published: false`). Die Basislinien-Mehrdeutigkeit in
`MADCLIApplyConnectionOverrides` (`MADCLI.m:254-301` in `v0.8.0`) ist beseitigt; siehe
[`cli.md`](cli.html) §3.3.

### 4.4 Einen gespeicherten Bericht unbeaufsichtigt ausführen und null Zeilen von einem Fehler unterscheiden

**Aufgabe.** Einen gespeicherten Bericht mit einer bestehenden Zugangsdatenbindung ausführen und
einen erfolgreichen Lauf mit null Zeilen von einer fehlgeschlagenen Aktualisierung
unterscheiden, die einen vorherigen Cache intakt gelassen hat.

**Auf der Basislinie ausgeliefert (stabile Version v0.8.0).** `mad refresh report.mad
--credentials user:pass` endet bei Erfolg mit 0 und bei jedem Fehler mit 4; es schreibt
`refreshed N rows in S s` nach stderr. Ein Erfolg mit null Zeilen gibt daher
`refreshed 0 rows` aus und endet mit 0; ein Fehler endet mit 4 und gibt den Fehler aus. Mit
`--quiet` wird die Erfolgszusammenfassung unterdrückt, und der Exit-Code ist das einzige
Signal. Es gab keine Zugangsdaten-Zuordnung pro Quelle am Einmal-Verb, sodass eine Komposition
mit zwei unabhängig authentifizierten Quellen nicht unbeaufsichtigt von der Basislinien-Binärdatei
ausgeführt werden konnte; die `sourceCredentials`-Zuordnung von `serve` konnte es.

**Auf dem aktuellen Master:** Das Klartext-argv `--credentials USER:PASS` wurde entfernt.
Passwörter werden über einen Zugangsdatenmodus geliefert (`--store user` auf
Keychain/Credential Manager/Secret Service, `--credential-map` mit `--credential-dir`,
`--prompt`, `--credentials-stdin` oder `--password-stdin` mit `--expect-endpoint`); Profile
binden einen normalisierten Endpunkt und geben ein Geheimnis nur bei exakter Übereinstimmung
frei. `refresh --json` meldet `attempt`, `available` und `published`; `mad result` und
`mad export --cached`/`--generation` lesen den veröffentlichten Cache offline ohne Verbindung.
Siehe [`cli.md`](cli.html) §3.3–3.4.

Die Cache-Garantie in §1.2 ist real: eine fehlgeschlagene Aktualisierung lässt das zuletzt
veröffentlichte Ergebnis intakt. Auf der Basislinie aktualisierte `mad export` immer zuerst,
sodass die Einmal-Oberfläche den überlebenden Cache nach einer fehlgeschlagenen Aktualisierung
nicht rendern konnte; nur `node-result` von `serve` las das veröffentlichte Ergebnis, ohne zu
aktualisieren. **Auf dem Master überschrieben:** `mad result` und `mad export --cached` (oder
`--generation`) lesen das veröffentlichte Ergebnis offline, und `refresh --json` meldet sowohl
den Versuch als auch die überlebende `available`-Generation. Das erneute Öffnen eines Dokuments
lädt auch seinen veröffentlichten Cache unter demselben Pfad; eine Kopie unter einem neuen Pfad
nicht. **Stage 3C:** Die Live-Aktualisierung eines modernen MADQL-Dokuments akzeptiert
`--param NAME=JSON` und `--params FILE` und validiert die Werte vor Zugangsdaten oder
Verbindungen. Eine parametrierte Aktualisierung veröffentlicht Beleg-Version 2 mit
`parameterDeclarationDigest` und einem schlüsselgebundenen `parameterValueFingerprint`;
`result`, `export --cached` und gepinnte Lesezugriffe prüfen diese Identitäten gegen die
effektiven Werte des Aufrufers und scheitern bei Abweichung oder fehlendem Schlüssel
geschlossen mit `E_GENERATION`. Kein Klartext-Laufzeitparameterwert wird im Dokument, Cache,
Beleg oder in Logs gespeichert.

**Vorgeschlagen, M1a — auf dem Master mit anderer Zugangsdaten-Schnittstelle implementiert.**
Die Garantien des Vertrags (Zugangsdaten außerhalb des Dokuments, Endpunktbindung, geschlossenes
Scheitern bei Abweichung, kein Geheimnis in argv) wurden ausgeliefert, nicht aber die unten
skizzierte `--file FILE`-Zugangsdatendatei oder die Option `--credentials-file`. Der aktuelle
Master verwendet native Zugangsdatenprofile und Service-Maps (`--store user`,
`--credential-map` mit `--credential-dir` und Einmal-Eingabe) sowie die
`mad credentials`-Familie (`status`, `add`, `list`, `check`, `remove`, `link`, `uses`,
`rotate`, `enable`, `disable`, `delete`, `template`). Siehe [`cli.md`](cli.html) §3.4 und
[`docs/developers/data-sources.md`](data-sources.html). Der ursprüngliche Vorschlag bleibt
erhalten:

```sh
mad credentials add --file /etc/mad/credentials.json /srv/reports/ledger.mad \
    --source 2 --credentials report_reader:s3cret-one
mad refresh /srv/reports/ledger.mad --credentials-file /etc/mad/credentials.json --json
```

Die vorgeschlagene Datei war nach dem kanonischen absoluten Pfad des Berichts und der Abfrage-ID
der Quelle geschlüsselt, und jede Bindung zeichnete den normalisierten Endpunkt auf (Treiber,
Host, effektiver Port, Datenbank und die SQL-Server-Instanz, wenn verwendet). Ein Geheimnis
wurde nur freigegeben, wenn der effektive Endpunkt dem aufgezeichneten entsprach; andernfalls
scheiterte die Aktualisierung vor dem Verbinden, nannte die Quelle und gab beide Endpunkte aus.
Die Datei hatte Modus 0600 und gehörte dem Ausführenden. **Auf dem Master überschrieben:**
`--credentials USER:PASS` wurde entfernt statt aus Kompatibilität behalten, und die
Service-Map-/Native-Profil-Schnittstelle ersetzte die einzelne Zugangsdatendatei; die Regeln
zur Endpunktübereinstimmung und zum geschlossenen Scheitern bleiben.

`mad refresh --json` meldet sowohl den Versuch als auch das derzeit für die ausgewählte Abfrage
verfügbare Ergebnis:

```json
{"ok":true,"command":"refresh","query":1,
 "attempt":{"status":"succeeded","rowCount":347,"elapsed":0.06},
 "available":{"generation":"G2","rowCount":347,"publishedAt":"2026-12-03T19:00:00Z"}}
```

**Implementierungshinweis:** Der `refresh --json`-Umschlag des Masters verwendet
`attempt.status` `"ok"` oder `"failed"`, enthält das Top-Level-`published` und
`commandContractVersion` und platziert bei Fehler den typisierten `error` auf oberster Ebene (mit
der fehlerhaften Quelle); die `attempt.error`-Verschachtelung und der Wert `"succeeded"` in den
vorgeschlagenen Beispielen unten wurden nicht ausgeliefert. Die Unterscheidung
`attempt`/`available` und das Null-Zeilen-/Fehlerverhalten sind implementiert; die genaue Form
steht in [`cli.md`](cli.html) §3.3.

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

**Basislinien-Lücken; auf dem Master überschrieben.** Ein nativer Zugangsdatenspeicher und eine
Endpunktbindung pro Quelle existieren (Profile, Keychain/Credential Manager/Secret Service,
schreibgeschützte Service-Maps), und `mad result --query N` / `export --query N` lesen einen
Knoten offline. Es gibt keine einzelne Option `--credentials-file` und kein `mad credentials add
--file FILE`; der ausgelieferte Zugangsdatenvertrag steht in [`cli.md`](cli.html) §3.4.
`mad credentials add` braucht weiterhin keine Verbindung: Es liest die gespeicherten
Quellenfelder und normalisiert den Endpunkt; das Ändern des Endpunkts macht die Bindung
ungültig, und `apply --out NEW` erzeugt einen neuen Pfad ohne Bindung.

**Offen — auf dem Master anders gelöst.** `mad refresh` und `export` akzeptieren `--source ID`
plus `--host`/`--port`/`--database` als Vorschau mit einer einmaligen Verbindung, die nie
veröffentlicht oder das Dokument bearbeitet; gespeicherte Zugangsdaten fixieren weiterhin ihren
gespeicherten Endpunkt und scheitern geschlossen mit `endpoint_mismatch`. Operatoren testen ein
Replikat mit Einmal-Zugangsdaten oder einer neu provisionierten Service-Map. Siehe
[`cli.md`](cli.html) §3.3.

### 4.5 Ein eigenständiges MADQL-Programm gegen konfigurierte Quellen ausführen

**Aufgabe.** Zwei Tabellen aus verschiedenen Datenbanksystemen verknüpfen, die nie in einem
Bericht erschienen sind. Dies ist das MADQL-Ziel; es braucht kein `.mad`, keinen
Berichtsgraphen und kein Layout.

**Auf dem Master ausgeliefert (experimentell).** Eigenständiges MADQL ist in Stage 1
implementiert und experimentell ausgeliefert: `mad run` (`madql run`), `check` und `plan`
parsen und führen das Programm aus §0.1 gegen vom Aufrufer gebundene Quellen aus, und
`mad demo` erzeugt ein lokales Zwei-Quellen-Beispiel. Der ursprüngliche Aufrufvorschlag unten
bleibt erhalten; ausgelieferte Zugangsdaten verwenden einen Zugangsdatenmodus statt
`--credentials-file`.

Das Programm ist das Beispiel aus §0.1 in `madql-spec.md`; `billing` bindet an eine
MySQL-Quelle und `ledger` an PostgreSQL. Der Aufrufer liefert nicht geheime Bindungen und eine
separate Zugangsdatendatei:

```sh
mad madql run balance.madql --bindings sources.json \
    --credentials-file credentials.json --format json
```

Der ausgelieferte Aufruf ist in [`cli.md`](cli.html) §3.2 dokumentiert; er verwendet dieselbe
`--bindings`-Datei plus einen Zugangsdatenmodus (`--store user`, `--credential-map` mit
`--credential-dir`, `--prompt`, `--credentials-stdin` oder `--password-stdin` mit
`--expect-endpoint`) statt `--credentials-file`.

Die Bindungsdatei enthält nur die Treiber- und Endpunktfelder; Zugangsdaten bleiben außerhalb
ihrer und außerhalb des Programms. Eine fehlende oder ungeprüfte Bindung ist ein
Validierungsfehler (Exit 6); eine Quelle, die sich nicht verbinden kann oder Zugangsdaten
zurückweist, ist ein Ausführungsfehler (Exit 4). `--against report.mad` löst die Namen optional
aus den Quellen eines Dokuments auf; der Programmtext ändert sich nicht. **Auf dem Master
überschrieben:** `mad madql save` wird als Brücke ausgeliefert, die ein Programm in einem neuen
`.mad`-Dokument speichert; moderne Kandidat-2-Programme werden als Revision-5-Dokumente mit
geprüftem kanonischem Text/Digest und Brückenidentitäten persistiert, während alte
`MADQL 1;`-Programme das Bearbeitungsprofil behalten. Es verlangt `--bindings` plus einen
Schema-Snapshot oder eine Live-Erfassung, verweigert nicht repräsentierbare Programme mit
`E_UNREPRESENTABLE` und ein vorhandenes Ziel mit `E_CONFLICT` und erzeugt ein Tabellenlayout.
Es ist keine künftige Arbeit mehr; siehe [`cli.md`](cli.html) §3.10–3.12 und
[`madql-spec.md`](madql-spec.html). **Stage 3C:** Eigenständige und Dokument-`refresh`/`export`
akzeptieren deklarierte typisierte Parameter (`--param` `NAME=JSON`, `--params FILE`), die vor
Verbindungen validiert werden; parametrierte Dokumente verwenden Generationsbeleg Version 2
mit Deklarations-Digest und schlüsselgebundenem HMAC-Wert-Fingerabdruck.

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

**Implementierungshinweis:** Der ausgelieferte Umschlag ergänzt `commandContractVersion`,
`returned`, `truncated` und Spaltenfelder `key`/`encoding`; die tatsächliche Ausgabe steht in
[`cli.md`](cli.html) §3.2. Die Form oben ist die Design-Absicht (geordnete Spalten, typisierte
Zeilen, Zeilenzahl).

`--format csv` und `--format text` schreiben dieselbe Tabelle; `--out` schreibt sie in eine
Datei. Das Ergebnis ist eine Tabelle, kein `.mad`: `apply` ist der separate
Bearbeitungsworkflow, der `--against BASE --out NEW` nimmt und Layout, Gruppen, Quellen und
Metadaten der Basis bewahrt.

**Status.** Dieser Workflow und die Dokumentprofile wurden auf dem Master ausgeliefert:
Eigenständige Programme haben layoutunabhängige Projektion und einen dokumentfreien Executor;
moderne Kandidat-2-Programme werden als Revision-5-Dokumente mit normalisierten
Definitionszeilen, kanonischem Text/Digest, stabilen Brückenidentitäten und typisierten
Parametern persistiert; das alte `MADQL 1;`-Bearbeitungsprofil bleibt die enge repräsentierbare
Teilmenge, die in [`cli.md`](cli.html) §3.12 und [`madql-spec.md`](madql-spec.html) beschrieben
ist. Der Abhängigkeitsabsatz bleibt als ursprüngliche Planungsaufzeichnung erhalten; die
Meilensteinreihenfolge in §10 ist ansonsten unverändert.

---

## 5. Der Shell- und Automatisierungsvertrag

### 5.1 Aufruf

**Status auf dem Master.** Die Aufrufregeln unten sind im registry-basierten Parser
([`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m))
für jedes Kommando implementiert, einschließlich der sieben ursprünglichen Berichtsverben; die
Ausnahme ist der Kompatibilitätshinweis in §2 (die alten nachsichtigen Regeln wurden auf dem
Master nicht erhalten). `help` schreibt Text, `completion` schreibt ein Skript und `serve` besitzt
stdout für sein Sitzungsprotokoll; alle drei lehnen `--json` mit `E_USAGE` ab. Die stabile
Version `v0.8.0` stammt aus der Zeit vor diesem Parser.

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

**Auf dem Master überschrieben:** Der nachsichtige Legacy-Parser wurde nicht behalten; der eine
Registry-Parser wendet die Regeln oben (einschließlich Fehler bei wiederholten Optionen,
fehlenden Werten und unbekannten Optionen sowie `--`) auf alle Kommandos an. Die stabile
Basislinie `v0.8.0` behält den nachsichtigen Legacy-Parser.

### 5.2 Streams und Exit-Status

**Auf dem Master ausgeliefert.** Ergebnisse gehen nach stdout; Fortschritt, Warnungen und
Diagnosen gehen nach stderr. `--quiet` unterdrückt informative stderr-Ausgaben, aber nie einen
Fehler. `--verbose` fügt Details zu stderr hinzu und nie zu stdout. Kommandos fragen nicht
implizit nach; die explizite Zugangsdatenoption `--prompt` liest einen Benutzernamen und ein
verborgenes Passwort vom Terminal, und `--non-interactive` lehnt Abfragen vor jeder E/A ab.
Umgeleitete Einmal-Eingabe wird unterstützt. Diese Konvention und der eine Parser sind in
[`CLI/Source/Core/MADCLIKit.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.m)
und
[`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m)
implementiert.

| Prozess-Exit | Bedeutung | Gilt für |
| --- | --- | --- |
| 0 | Erfolg, einschließlich eines erfolgreichen Ergebnisses mit null Zeilen | jedes Kommando |
| 1 | Nutzungs- oder Aufruffehler | jedes Kommando |
| 2 | Nicht lesbares Programm, Bindungsdatei, Basis- oder Dokument; fehlerhafter `.mad`-Container | jedes Kommando |
| 3 | Für die `serve`-Methodensemantik reserviert; von einem Einmal-Prozess nicht verwendet | `serve`-JSON-Fehler |
| 4 | Quellen-, Zugangsdaten-, Abfrage-, Limit-, Timeout-, fehlendes Ergebnis-, veraltete Generations- oder Generations-Pin-Fehler | refresh, export, run, result usw. |
| 5 | Ausgabe-, Export- oder Schreibfehler | jedes Kommando mit Ausgabe |
| 6 | Validierung, nicht unterstützte Semantik oder Bindungskonflikt | check, validate, Authoring, apply |
| 7 | Konflikt, einschließlich vorhandenem Ziel oder veraltetem `--if-match` | create, save, apply, `--no-clobber` |
| 8 | Verweigert (`E_DENIED`) | jedes Kommando |
| 9 | Interner Fehler (`E_INTERNAL`) | jedes Kommando |
| 10 | Dokumente unterscheiden sich (`diff --exit-code`) | `diff` |
| 130 | Abgebrochen, einschließlich SIGINT | jedes Kommando |

**Auf dem Master überschrieben:** Der Entwurf reservierte Codes 6 und 7 als vorgeschlagen und
sagte, die ausgelieferte Enum endete bei 5. Stage 1/2 weisen 6 Validierung, 7 Konflikt, 8
Verweigerung, 9 internen Fehler, 10 Unterschied und 130 Abbruch bei jedem Aufruf zu,
einschließlich der sieben ursprünglichen Berichtsverben, über
[`CLI/Source/Core/MADCLIKit.h`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIKit.h).
Die stabile Version `v0.8.0` hat nur 0–5. `serve`'s JSON-`error.code` behält das
Basislinien-Vokabular 0–5 und seine Bedeutung (1 Nutzung, 2 fehlerhaftes Dokument, 3 Datenbank
nicht erreichbar, 4 Abfrage/Aktualisierung, 5 Export/Schreiben) und ist ein separates Vokabular
von den Prozess-Exits. Das Kommandoinventar wird von der Registry erzeugt (`mad capabilities
--json`, `mad contract --json`), nicht die Basislinien-Liste aus §12.

### 5.3 JSON-Ausgabe

**Auf dem Master ausgeliefert.** Mit `--json` schreibt ein Kommando genau ein UTF-8-JSON-Objekt
gefolgt von einem einzelnen LF nach stdout und nichts sonst; Diagnosen bleiben auf stderr. Ein
Erfolgs-Umschlag führt die Body-Felder des Kommandos zusammen:
`{"ok":true,"command":"...","commandContractVersion":2,"..."}`; ein Fehler ergänzt einen
typisierten Fehler: `{"ok":false,"command":"...","commandContractVersion":2,"error":{"code":"E_...",
"message":"...","..."}}`. Der Parser gibt auch diesen Fehler-Umschlag für Parse-Fehler aus,
wenn `--json` vor einem `--` erscheint; nur die menschlichen stderr-Zeilen werden daneben
geschrieben. `help` schreibt Text, `completion` schreibt ein Skript und `serve` besitzt stdout
für sein Sitzungsprotokoll; alle drei lehnen `--json` mit `E_USAGE` ab.
Fehlerobjekte können `code`, `reason`, `phase`, `message`, `messageId`, `arguments`,
`retryable`, `queryId`, `source`, `field`, `element` (die betroffene numerische Elementkennung, wenn eine einzelne Formel- oder Elementabhängigkeit vorliegt), `publication` und einen nullbasierten,
Ende-exklusiven UTF-8-Span (`startByte`/`endByte`) enthalten. Geheimnisse erscheinen nie in
einer Ausgabe. Der ursprüngliche Vorschlag erlaubte einem Fehler vor dem Kommando, nur stderr
zu schreiben; der ausgelieferte Parser liefert den JSON-Fehler-Umschlag, wann immer `--json`
angefordert wurde.

`version --json` ist das einzige Kommando, dessen JSON kein `ok`-Umschlag ist: Es behält sein
ausgeliefertes Identitätsobjekt und ergänzt `appVersion`, `commandContractVersion` 2,
`madqlVersions` `[1]`, `capabilities` und die Tokens der Stages 1/2.

**`check --json` (auf dem Master implementiert).** `check` schreibt einen Umschlag mit `level`,
`documentChecks`, `diagnostics`, `warnings`, `checksPerformed` und `checksPending`; mit
`--for-save` (das `--snapshot FILE` oder `--live` und eine explizite `--bindings FILE`
verlangt) ergänzt es `saveable`, `saveDiagnostics` und `save-profile` in `checksPerformed`. Für
ein modernes Kandidat-2-Programm validiert der gemeinsame Checker/Binder gegen den
bereitgestellten Snapshot (offline; lehnt AUTH/`--live`/TLS-Optionen ab) oder den Live-Katalog;
ein Programm ohne gebundene physische Quelltabelle wird mit `E_UNREPRESENTABLE`
(`missing_source`) abgelehnt, und ein ungültiges/nicht speicherbares Programm endet mit 6 und
`saveable: false`. Für ein altes `MADQL 1;`-Programm erfordert die
Repräsentierbarkeitsprüfung des Bearbeitungsprofils ein erfasstes Schema (einen Snapshot oder
eine Live-Erfassung), und die älteren engen Regeln gelten; alte `--param`/`--params` werden mit
`E_UNSUPPORTED` abgelehnt. `--live` und `--snapshot` schließen sich aus, und der
Snapshot-Modus ist offline. Das Beispiel des ursprünglichen Vorschlags war:

```json
{"ok":true,"level":"graph","documentChecks":"pending","diagnostics":[]}
```

`level` ist `grammar`, `graph` oder `document`, je nachdem, was geprüft wurde;
`documentChecks` ist `pending`, `passed` oder `failed`. Eine Diagnose hat `code`, `message`,
optional `query` (das Abfragesymbol) und `span` (`startByte`/`endByte`, nullbasiert,
Ende-exklusive UTF-8-Offsets); eine reine Dokumentdiagnose lässt den Span weg. Geheimnisse
erscheinen nie in einer Ausgabe.

Die Schlüsselreihenfolge ist nicht Teil des Vertrags. Verbraucher parsen das Objekt, nicht seine
Bytes.

### 5.4 Dateien, Überschreiben und Unterbrechung

**Ausgeliefert.** `export` und `write` schreiben nach `--out` und dürfen eine vorhandene Datei
ersetzen; auf dem Master akzeptieren `export`, `result` und `write` auch `--no-clobber`, das
mit Exit 7 scheitert, wenn das Ziel existiert.

**Auf dem Master ausgeliefert.** Neue Kommandos überschreiben nie:

- `mad create DOC` scheitert mit Code 7, wenn `DOC` existiert.
- Die Dokument- und Austauschausgaben (`madql save`, `madql apply`, `layout init`, `layout
  apply`, `labels ...`, `sources capture/compare/check/apply`, `compose init/build`, `layout
  preview`) verlangen, dass das Ziel fehlt; eine Bearbeitung an Ort und Stelle wird nicht
  angeboten. Ein Aufrufer, der eine Ersetzung an Ort und Stelle will, schreibt eine neue Datei
  und ersetzt die alte selbst. `madql apply` und `layout apply` lehnen außerdem `--out` gleich
  der Eingabe ab. Die schreibgeschützten Text-/Modellausgaben `madql emit` und `layout emit`
  ersetzen eine vorhandene Ausgabedatei, wenn `--out` sie nennt, wie `export` und `write`.
- Ausgaben werden neben dem Ziel als `<destination>.tmp-<UUID>` gestagt (die interne
  Dokumentensicherung von `madql apply` nutzt eine benachbarte `.mad-apply-<UUID>.mad`-Datei),
  geleert und ohne Ersetzen veröffentlicht: POSIX nutzt exklusives `link(2)` und entfernt dann
  den Staging-Namen; Windows nutzt `MoveFileExW` ohne `MOVEFILE_REPLACE_EXISTING`. Wenn ein
  konkurrierender Schreiber das Ziel zuerst erzeugt, scheitert das Kommando mit Code 7 und
  lässt den Konkurrenten in Ruhe. Der Entwurf nannte
  `renameatx_np`/`renameat2`/`MOVEFILE_FAIL_IF_EXISTS`; der ausgelieferte Mechanismus hat
  dieselbe Garantie ohne Ersetzen.
- Bei jedem Fehler oder jeder Unterbrechung vor dem Commit-Punkt ist das Ziel unberührt, und
  der Staging-Pfad wird entfernt, wenn der Prozess noch Aufräumarbeiten ausführen kann. Ein
  `SIGKILL` kann die identifizierbare `<destination>.tmp-<UUID>` (oder
  `.mad-apply-<UUID>.mad`/`.mad-export-<UUID>.part`, Letztere von `export` vor seinem
  Ersetzungsschritt genutzt) neben dem Ziel hinterlassen statt eines halben Dokuments.
- `mad madql apply` und `mad layout apply` aktualisieren nicht. Das neue Dokument hat keinen
  Cache, bis `mad refresh` läuft, weil der Cache nach dem kanonischen Pfad geschlüsselt ist.
  Für ein modernes Revision-5-Dokument staggt apply das neue Archiv, validiert das Zurücklesen
  (Definition, kanonischen Text/Digest und Brücken-/Layout-Konsistenz) und erhält den
  Container-1.1-Header und den Requirements-Datensatz; eine Nur-Layout-Speicherung erhält die
  Revision-5-Erweiterung und den Definitions-Digest.

### 5.5 Diagnosen und stabile Codes

**Vorgeschlagen, auf dem Master mit breiterem Vokabular implementiert.** Der Entwurf schloss
für `commandContractVersion` 1 einen Kernsatz: `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`,
`E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_UNREPRESENTABLE`,
`E_INPUT`, `E_OUTPUT`; Layout ergänzt `E_LAYOUT` und Zugangsdaten ergänzen `E_CREDENTIAL` und
`E_SOURCE`. Der aktuelle Master nutzt `commandContractVersion` 2. Die MADQL-/Checker-Oberfläche
([`MAD/Source/MADQL/MADQLError.h`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQL/MADQLError.h))
definiert `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`,
`E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`, `E_UNREPRESENTABLE`,
`E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT`, `E_CANCELLED` und
`E_INTERNAL`; die CLI- und Authoring-Kommandos nutzen außerdem `E_USAGE`, `E_CONFLICT`,
`E_SNAPSHOT`, `E_LAYOUT`, `E_DENIED`, `E_GENERATION`, `E_STALE`, `E_NO_RESULT`, `E_DELIVERY`
und `E_QUERY`. Einen Diagnose-Code hinzuzufügen oder neu zu verwenden ist eine
Vertragsversionsänderung; die Bedeutung eines Codes zu ändern ist brechend. Die menschliche
Meldung ist für einen Menschen und darf sich ändern. Der Code ist für ein Skript und darf es
nicht. Geheimnisse erscheinen nie in der Ausgabe.

**Stage-3C-Diagnosekategorien.** Integritätsfehler des Revision-5-Speichers lösen
`MADStoreErrorInvalidMADQLDefinition` in `MADStoreErrorDomain` mit einem `reason` in userInfo
aus (`missing_program_marker`, `missing_extension_table`, `unsupported_format_version`,
`unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`,
`contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, dangling/cycle/
bridge-mapping-Fehler); eine künftige Speicherrevision löst
`MADStoreErrorUnsupportedVersion` aus, und Containerfähigkeitsfehler verwenden
`MADFileFormatErrorDomain` (fehlende/fehlerhafte/unbekannte erforderliche Fähigkeit).
CLI-Oberflächen melden Parameterfehler als `E_BINDING` (`missing_parameter`, `unknown_parameter`,
`duplicate_parameter`, `invalid_parameter_binding`), `E_TYPE` (`type_mismatch`,
`null_not_allowed`) oder `E_UNREPRESENTABLE` (`numeric_loss`, `integer_overflow`); moderne
Apply-Layout-Ablehnungen sind `E_UNREPRESENTABLE` (`removed_field_referenced`,
`incompatible_type_change`, `ambiguous_output_mapping`) mit abhängigen Element-/Gruppen-/
Formelkennungen und einem optionalen numerischen `element`, wenn eine einzelne Formelabhängigkeit
vorliegt; Ablehnungen wegen Formelbindung, Formelsyntax oder Formel-Rewrite sind `E_UNSUPPORTED`
(`formula_syntax`, `formula_unresolved_reference`, `formula_scope_unknown`,
`formula_rewrite_unrepresentable`, `formula_rewrite_conflict`, `formula_object_missing`) mit dem
betroffenen Formel-`element`; strukturelle/Quell-Ablehnungen sind `E_UNSUPPORTED`
(`source_binding_change`, `structural_change`, `not_madql_document`); Beleg-/Parameteridentitätsfehler
sind `E_GENERATION` und Fehler wegen veralteter Definition/Zeit sind `E_STALE`. Modernes `apply`
schreibt Verweise auf umbenannte Ausgaben gleichzeitig aus den ursprünglichen Token jeder Formel
in ihrem jeweils zuständigen Abfragebereich um und bewahrt Token-Schreibweise, Literale, Kommentare,
Beschriftungen und unberührte Metadaten; Formelelemente sind nur für emit bestimmt und werden von
diesem Build weder ausgewertet noch gerendert. Die SQLite-Cache-Bindung ist exakt oder lehnt ab:
Nicht endliche Gleitkommawerte, negative Null in typisierten Gleitkommaspalten
(`REAL`/`NUMERIC`-Affinität normalisiert ihr Vorzeichen), nicht ganzzahlige oder außerhalb des
Bereichs liegende Ganzzahlen einschließlich vorzeichenlosem Überlauf, fehlerhafte oder außerhalb
des Bereichs liegende exakte Dezimalzahlen, nicht als UTF-8 codierbarer Text und zu große Blobs
scheitern vor dem Binden mit `E_UNREPRESENTABLE`, während Text mit eingebettetem NUL, leerer
Text, 0-Byte-Blobs und SQL `NULL` unterscheidbar bleiben; eine Aktualisierung, die nach bereits
gelesenen Zeilen scheitert, veröffentlicht nichts (`published: false`) und bewahrt die vorherige
Generation. Diese Kategorien ändern die bestehenden Codebedeutungen nicht.

---

## 6. Discovery und maschinenlesbare Ausgabe

**Auf dem Master ausgeliefert (Stage 1/2/3C).** Die Discovery-Oberfläche ist:

- `mad inspect [--json]`: Container-Fakten (Format, Mitglieder, Speicher, WAL,
  Miniaturansicht), Dokumenttyp (`standard`/`composed`), Wurzel-ID, jede Abfrage mit
  `isRoot`/`isComposing`/Name/ID, Treiber, nicht geheimer Endpunkt und `endpointSHA256` jedes
  Blatts, `inputs` und `outputKeys` jeder zusammengesetzten Abfrage, Abschnitts-/Elementzählungen
  und Cache-Verfügbarkeit. Für ein Revision-5-MADQL-Dokument führt es die gespeicherten
  Abfrage-Brückenzeilen auf. Es verbindet sich nie und schreibt das Archiv nie neu; das Layout
  selbst wird über `describe`/`layout emit` gelesen.
- `mad describe [NODE] [--query ID|--root] [--json]`: Treiber-Token, `columns` (`key`, `name`,
  `table`, `type`), `tables` (Name und Felder), `outputKeys` und Abfragemetadaten. Ohne
  Auswahl wird die Standard-/Hauptabfrage des Dokuments beschrieben; ein Blatt meldet seine
  eigenen Schematabellen. Ein Revision-5-MADQL-Dokument meldet `driver: "madql"` und die
  geordneten öffentlichen Ausgaben des Knotens, ohne die synthetischen Ausgabetabellen. Die
  Formen `--query`/`--root` wählen einen Knoten explizit.
- `mad query [NODE] [--query ID|--root] [--json]`: das erzeugte SQL für ein Blatt
  (standardmäßig Aktivfelder für die Aktualisierung, `mode: "refresh"`; die 50-Zeilen-Vorschau
  des Designers mit `--preview`, `mode: "preview"`) oder `inputs`, `outputKeys` und `graph`
  eines zusammengesetzten Knotens mit leerem `sql`. Für ein Revision-5-MADQL-Dokument meldet
  es kanonischen MADQL-Text und `driver: "madql"` mit dem Brückengraphen. Der gewählte Knoten
  wird in `query` gemeldet.
- `mad result [NODE] [--query ID|--root] [--json]`: das veröffentlichte Ergebnis (`query`,
  `name`, `rowCount`, `columns`, `rows`, `generation`) ohne Verbindung; `--summary` liefert nur
  Metadaten und Spalten; `--limit`, `--offset`, `--columns`, `--format`, `--out`, `--vertical`,
  `--width`, `--no-clobber`, `--generation` und `--max-age-seconds` werden unterstützt; ein
  nicht aktualisierter Knoten ist `E_NO_RESULT` (Exit 4). Der gecachte Lesezugriff eines
  parametrierten Dokuments prüft den Deklarations-Digest und den schlüsselgebundenen
  Wert-Fingerabdruck des Generationsbelegs gegen die effektiven Werte des Aufrufers und
  scheitert geschlossen bei Abweichung.
- `mad validate [DOC] [--live] [--json]`: prüft die Dokumentintegrität; für ein
  Revision-5-MADQL-Dokument validiert es die gespeicherte Definition (Marker, Version, Digest,
  Baum, Brückenidentitäten und kanonischen Text), und `--live` bindet sie gegen den Katalog.

Das reicht aus, damit ein Agent „Was ist in diesem Dokument, was kann es tun und was hat der
letzte Lauf erzeugt?“ beantworten kann, ohne Prosa zu parsen. Die ausgelieferten Umschläge und
Optionen stehen in [`cli.md`](cli.html) §3.3 und §3.5. Das M1a-Label war ein Meilensteinname;
die Kommandos sind implementiert.

---

## 7. Layout-Authoring und -Verifikation

Eine exportierte Datentabelle ist kein fertiger Bericht. `mad export --format json` ist der
Datenvertrag; `json-report` fügt die gerenderte Struktur hinzu (Seiten, Abschnitte in
Zeichenreihenfolge, Zeilen, Linien mit Art/Rahmen/Text). Ein Layout ist nur korrekt, wenn der
Seitendurchlauf die beabsichtigten Abschnitte, Zeilen und aufgelösten Texte erzeugt.

**Status auf dem Master.** Die Layout-Gruppe von `serve` bleibt; der Layout-Austausch der
Einmal-Kommandos wurde in Stage 1/2 als `mad layout
emit|init|check|apply|verify|preview|kinds` ausgeliefert. Das Layout-Modell
ist exakt; Details und Optionen stehen in [`cli.md`](cli.html) §3.10, und das Layout-Modell ist
in [`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m)
implementiert.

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
`docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b, und die Mutationen sind in [`MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m)
implementiert. Auf dem Master meldet `layout kinds --json` die Fähigkeiten jeder Art; `serve`
`add-element` akzeptiert weiterhin nur die sechs Basislinien-Arten (`label`, `data-field`,
`aggregate`, `image`, `line`, `barcode`), nicht `group-key`.

**Auf dem Master ausgeliefert (M1a):** `mad layout emit DOC [--query ID|--root] [--out PATH]`
schreibt das versionierte Layout-Modell als JSON. Ohne `--out` oder mit `--out -` schreibt es
das Modell nach stdout; `--json` verlangt `--out PATH`, weil das Modell stdout nicht mit dem
Umschlag teilen kann. Es ist schreibgeschützt und offline: die „Vorher“-Seite jedes
Layout-Diffs und die Eingabe für `layout check`/`apply`.

**Auf dem Master ausgeliefert (M2):** `mad layout init DOC --style table --out PATH` erzeugt
ein Tabellenmodell; `mad layout check LAYOUT --against DOC [NODE]` prüft ein Modell offline;
`mad layout apply LAYOUT --against DOC [NODE] --out NEW [--if-match SHA256]` ersetzt das
Layout der ausgewählten Abfrage; `mad layout verify DOC [NODE] [--generation TOKEN]` durchläuft
eine veröffentlichte Generation und meldet Rendering-Defekte; `mad layout preview` rendert
typisierte synthetische Zeilen als markierte HTML-Vorschau. Das ausgelieferte Modell ist das
normalisierte, versionierte Layout-Modell v1, nicht das rohe `serve`-`layout-model`-JSON, und
seine Semantik unterscheidet sich vom ursprünglichen Vorschlag:

- Strukturelle Abschnitte werden über `type` abgeglichen (ihre IDs sind stabil);
  Gruppenabschnitte werden neu erstellt. Elemente werden vollständig ersetzt: `layout apply`
  weist neue Speicher-Element-IDs zu, verlangt nicht, dass eine von null verschiedene
  Element-ID in der Basis existiert, und gibt keine zugewiesenen IDs zurück (`--json` liefert
  `path`, `bytes` und `query`). Feldelement-Referenzen nutzen stabile Feldschlüssel
  (`alias.field` oder Ausgabeschlüssel), nicht Speicher-IDs.
- Ein Element oder eine Gruppe, das/die im Modell fehlt, wird gelöscht; Gruppenbänder und
  Gruppen werden aus dem Modell ersetzt.
- Ein Feldschlüssel, der gegen die ausgewählte Abfrage nicht aufgelöst wird, ist `E_LAYOUT` mit
  Diagnose `unknown-field` (Exit 6), nicht `E_BINDING`; die ganze Bearbeitung wird verweigert
  und kein Ziel geschrieben. (`E_BINDING` wird von `madql apply` für Programmbindungen
  verwendet.) Ein Abschnitt oder Element, das auf einen nicht deklarierten Abschnitt oder eine
  Gruppe verweist, ist ebenfalls `E_LAYOUT`. Das Modell zeichnet die `row`-Nummer eines Elements
  auf, aber `layout apply` hängt Elemente an die erste Zeile des Abschnitts und legt kein
  Rows-Array offen, sodass das Hinzufügen von Zeilen zu einem Band weiterhin nicht unterstützt
  wird.
- Die Bearbeitung wird in ein neues Dokument gestagt, erneut geöffnet und ohne Ersetzen
  veröffentlicht; `--if-match` fixiert den Basis-SHA-256 und eine Abweichung ist `E_CONFLICT`
  (Exit 7). Unabhängige Abfragen, Dokumentmetadaten, erfasste Schemata, Verbindungen und das
  Dokumentlayout außerhalb der ausgewählten Abfrage bleiben unverändert. `layout apply`
  aktualisiert nicht; das neue Dokument hat keinen Cache bis zur Aktualisierung. Für ein
  Revision-5-MADQL-Dokument binden Layoutfelder nur an die öffentlichen Ausgabeidentitäten der
  Wurzel; eine Nur-Layout-Speicherung erhält die Revision-5-Erweiterung, den Definitions-Digest
  und die Fähigkeit `madql-definition`, und `madql apply` lehnt das Entfernen einer
  layoutreferenzierten Ausgabe oder die Änderung ihrer Art/Skala mit den abhängigen
  Element-/Gruppenkennungen ab.

Dies ist bewusst ein Befehlspaar, nicht ein Kommando pro Designer-Steuerelement. Die neun
`serve`-Mutationen bleiben die interaktive und inkrementelle API; `mad layout apply` ist die
deklarative, diffbare Form.

**Abnahme auf dem Master.** Wenden Sie mit `mad layout apply` ein Layout auf ein Dokument an;
öffnen Sie es erneut; `mad export --format json-report`; stellen Sie sicher, dass der
Seitendurchlauf die beabsichtigten Abschnitte, Zeilen, Rahmen und Texte hat und dass das
`layout-model` jeder anderen Abfrage byte-identisch zu seinem Vorher-Bild ist. `layout verify`
prüft Rendering-Defekte an einer veröffentlichten Generation, und `mad diff --scope layout`
vergleicht Layouts semantisch; `export --format json-report` bleibt der vollständige
Seitendurchlauf-Beweis.

**Offen — auf dem Master gelöst.** Das ausgelieferte Layout-Modell ist ein normalisiertes
versioniertes JSON (`version: 1`), dessen Feldreferenzen stabile Schlüssel (`alias.field` oder
Ausgabeschlüssel) nutzen, während Element-/Abschnitts-IDs und die Abfrage-ID Speicher-IDs sind;
der `document`-Block zeichnet den SHA-256 der Quelle auf. Es ist nicht das rohe
`serve`-`layout-model`-JSON. Layout-Portabilität über Dokumente hinweg wird weiterhin nicht
angeboten.

---

## 8. Plattformmachbarkeit

Die Frage ist nicht nur „kann eine Binärdatei laufen?“, sondern „kann dieselbe
Engine-Operation laufen?“. Die Engine ist der gemeinsame Teil; der Adapter ist die
Plattformarbeit.

**Basislinien-Belege (vor Stage 1).** Die ursprüngliche Durchsicht verwendete einen Lauf im
**iOS-Simulator** (iPhone 17, iOS 26.0), kein physisches Gerät und keine native
macOS-Binärdatei. Die Befunde zu Linux und Windows stammten aus eingechecktem Quellcode und
Build-Aufzeichnungen ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
[`docs/developers/build/windows.md`](build/windows.html) §6b, §6d und den Workflows); sie
wurden hier nicht ausgeführt. **Aktueller Master:** Stage 1 (M3) liefert eine native macOS-CLI
(`./Mac/build.sh --cli`, installiert mit `--install-cli DIR`, gebündelt in `MAD Designer.app`),
gebaut aus demselben `CLI/Source`-Baum auf `MADHeadlessDocument`; das Linux-Laufzeit-Image und
Windows-`mad.exe` bauen ebenfalls die Stage-2-CLI. Die stabile Version `v0.8.0` stammt aus der
Zeit vor der nativen macOS-CLI und allen CLI-Ergänzungen der Stages 1/2 und MADQL.

| Plattform | Einmal-Programm | `serve` | Authoring über die Engine | Zugangsdaten | Belege und Status |
| --- | --- | --- | --- | --- | --- |
| Linux | Natives `mad` im PATH im Laufzeit-Image ([`Linux/README.md`](https://github.com/mthomason/MAD/blob/master/Linux/README.md), `Linux/verify-cli.sh`) | Ja | Ja: dieselben `MADCLIServe`- und Stage-2-Quellen kompilieren | Secret Service (`--store user` mit libsecret-1), Service-Maps und Einmal-Eingabe; kein Speicher im Dokument | Auf dem Master ausgeliefert; Stage-2-Prozesssuiten laufen in `Linux/verify-cli.sh`; siehe [`cli.md`](cli.html) §4.2 |
| Windows | Natives `mad.exe` ([`docs/developers/build/windows.md`](build/windows.html) §6b, §6d) | Ja; die WPF-Shell verwendet es | Ja; die paketierte App bündelt `mad.exe` und die Stage-2-CLI baut | Windows Credential Manager (`--store user`), Service-Maps und Einmal-Eingabe | Auf dem Master ausgeliefert; siehe [`cli.md`](cli.html) §3.4 und [`docs/developers/build/windows.md`](build/windows.html) §6b, §6d |
| macOS | Natives `mad` unter macOS (`./Mac/build.sh --cli`, `--install-cli DIR`, gebündelt in `MAD Designer.app`; nutzt `MADHeadlessDocument`) | Ja | Ja: derselbe `MADHeadlessDocument`-Pfad wie Linux/Windows | Keychain (`--store user`), Service-Maps und Einmal-Eingabe | Auf dem Master ausgeliefert (M3); stabile Version `v0.8.0` stammt aus der Zeit davor; siehe [`cli.md`](cli.html) §4.2 |
| iOS | Kein Prozess; die Sandbox hat kein `exec` | Nicht sinnvoll als lang laufender Prozess | Nur In-Process-Engine | Keychain-Abfrage / In-App | Kein Test auf physischem Gerät; vorgeschlagene Produktarbeit (App Intent / Shortcuts-Adapter, Stage 3 oder später) |

### 8.1 macOS

**Status auf dem Master: ausgeliefert (M3).** Die zwölf Frameworks bauen für `macosx`, und das
native CLI-Target linkt sie gegen `MADHeadlessDocument`, wie es die Linux- und Windows-Builds
tun. `./Mac/build.sh --cli` baut `Mac/build/mad-cli/mad`, `--install-cli DIR` installiert die
Binärdatei, Frameworks, Modell und Nachrichtenkatalog, und `MAD Designer.app` bündelt die
Binärdatei. Die stabile Version `v0.8.0` stammt aus der Zeit vor diesem Port. Die
vorgeschlagene Wahl des ursprünglichen Entwurfs — das native Target bauen oder macOS-Authoring
als App-only-Funktion erklären — wurde durch den Bau gelöst; Umsetzung und aktuelle
Verifikation sind in [`docs/developers/cli.md`](cli.html) §4.2 und `Mac/build.sh` dokumentiert.

**Ursprüngliche Pre-Port-Checkliste (historisch).** Vor der Port-Schätzung listete der Entwurf,
was verifiziert werden musste. Der Port hat diese Punkte anschließend adressiert; die Liste
bleibt als Anforderungen erhalten, die die Implementierung erfüllt hat, nicht als aktuelle
Lücken:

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

**Auf dem Master überschrieben:** Der Port ist implementiert; behandeln Sie den Aufwand durch
die eingecheckten Build- und Prozesssuiten als verifiziert, nicht offen.

### 8.2 iOS

**Status auf dem Master: vorgeschlagen, nicht implementiert.** Die App ist in einer Sandbox,
hat keinen lang laufenden Prozess und kann keine andere Binärdatei ausführen. In dieser
Durchsicht wurde kein iOS-Verhalten auf einem physischen Gerät getestet; das Folgende ist
Design, und die Apple-Belege anderswo in dieser Datei stammen nur aus dem Simulator. Ein
nützlicher iOS-Adapter ist daher eine dokumentbezogene Aktion, keine Shell:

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
ausführen und exportieren, aber kein neues schreiben. **Status auf dem Master:** nicht
implementierte vorgeschlagene Produktarbeit; die iOS-App ist zwischen Releases und kehrt
Anfang 2027 zurück, und dieser Adapter ist M3 oder später.

### 8.3 Konformität

**Status auf dem Master.** `CLI/Tests/contract-conformance.py` prüft Live-JSON-Umschläge gegen
die erzeugten Schemata und Parser-Anforderungen, und die Prozesssuiten unter
macOS/Linux/Windows führen die CLI-Tests aus; die vollständige plattformübergreifende Matrix
unten bleibt ein künftiges Konformitätsziel (Stage 3 / iOS). Stage 3C ergänzt
Engine-Persistenzabdeckung (`MADQLDocumentPersistenceTests` unter Apple/Linux/Windows) und
CLI-Fixtures für den modernen Dokumentlebenszyklus (`run-madql-document-tests.sh`,
`run-modern-payroll-tests.py`); Live-Treiberparität und physische iOS-Leistung bleiben zu
verifizieren. Die numerischen Exit-Codes in §5.2 sind bereits festgelegt.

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
5. Das Kommando-/serve-Inventar wird aus der Registry erzeugt (`mad capabilities --json` und
   `mad contract --json`); die numerischen Exit-Codes in §5.2 sind auf dem Master zugewiesen.

---

## 9. Kompatibilität mit dem ausgelieferten JSON-Vertrag

**Status auf dem Master.** `mad serve` bleibt die zeilenorientierte JSON-Sitzungsgrenze; seine
Basislinien-Methoden und Antwortformen bleiben erhalten, und additive Felder wurden ergänzt
(refresh und `node-result` melden `generation`/`publishedAt`; `export` akzeptiert eine
geprüfte `generation`; Wiederherstellungsmethoden und `document-info`-Sitzungszustand
existieren). Die vorgeschlagene `engine-info`-Ergänzung ist **auf dem Master nicht
implementiert**: `engine-info` liefert `protocolVersion`, Engine-Identität und Fähigkeiten
(einschließlich der Wiederherstellungsmethoden), aber nicht `commandContractVersion` oder
`madqlVersions`; Einmal-Aufrufer lesen diese aus `mad version --json`.

**Vorgeschlagen.** `mad serve` wird nicht ersetzt. Seine Methoden, Parameter und Antworten
bleiben rückwärtskompatibel. Neue Mitglieder sind additiv. Ein neuer optionaler Parameter wird
von einem alten Aufrufer ignoriert und hat einen dokumentierten Standardwert für einen alten
Server. Der Entwurf schlug vor, dass `engine-info` dieselben `commandContractVersion`- und
`madqlVersions`-Mitglieder wie `version --json` gewinnt; auf dem Master fehlt diese Ergänzung
noch (siehe Status oben).

Die eine bestehende Bedeutung, die erhalten bleiben muss: `error.code` von `serve` ist das
0–5-Vokabular der CLI, und der Fehler einer zusammengesetzten Aktualisierung trägt das
`source`-Objekt. Nummerieren Sie es nicht auf die neuen Prozess-Exits um; die beiden Vokabulare
unterscheiden sich absichtlich (§5.2). Dies bleibt auf dem Master wahr.

**Offen (auf dem Master noch offen).** Ob `mad serve` auch ein einzeiliges MADQL-Programm als
Methode akzeptieren sollte (`madql-check`, `madql-apply`), damit ein langlebiger Client den Text
nutzen kann, ohne einen Einmal-Prozess zu starten. Empfehlung: ja, aber erst nachdem die
Einmal-Verben und der gemeinsame Engine-Einstiegspunkt existieren; es ist eine dünne Projektion,
kein zweiter Parser. Der Master bietet keine solchen serve-Methoden; MADQL-Text wird nur von
den Einmal-Kommandos behandelt. **Stage 3C:** Revision-5-MADQL-Persistenz, modernes Authoring
und Dokument-Parameteridentität werden nicht als neue serve-Methoden angeboten; serve öffnet
Dokumente über sein bestehendes Protokoll, und die Einmal-/native Pfade besitzen die moderne
MADQL-Ausführung.

---

## 10. Meilensteine

**Status auf dem Master.** M1a, M1b, M2, Stage 3C und die macOS-Hälfte von M3 sind
implementiert; eigenständiges MADQL und die moderne Revision-5-Dokumentpersistenz/-Parameter
werden auf dem Master ausgeliefert, während das alte `MADQL 1;`-Bearbeitungsprofil eine schmale
Grenze bleibt (siehe [`cli.md`](cli.html) §3.12). Der iOS-Adapter (M3) bleibt vorgeschlagen;
Jobs, Shell und MCP bleiben Stage 3. Die stabile Version `v0.8.0` stammt aus der Zeit vor M1a,
M1b, M2, Stage 3C und der nativen macOS-CLI. Die Tabelle ist der ursprüngliche Plan.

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

**Unterschiede zum Plan auf dem Master:** Die Zugangsdatenfamilie wurde ohne
`--credentials-file` ausgeliefert (stattdessen native Profile und Service-Maps); `madql save`
und `check --for-save` wurden mit der M2-Authoring-Oberfläche ausgeliefert und persistieren in
Stage 3C moderne Kandidat-2-Programme als Revision-5-Dokumente mit der Containerfähigkeit
`madql-definition`; `layout init/verify/preview/kinds`, `labels`, `sources`-Migration, `compose
init/check/build` und `diff` wurden ebenfalls ergänzt; `refresh`/`export` von Dokumenten
akzeptieren typisierte Parameter und veröffentlichen strenge Identitäten von Beleg v2.

**Historische Planungsnotiz (auf dem Master überschrieben).** Das geklärte MADQL-Ziel
verlangte layoutunabhängige Projektion, einen Quellenbindungs-/Autorisierungsvertrag und einen
dokumentfreien Executor. Diese sind implementiert: Eigenständige Programme nutzen explizite
Ausgaben, eine Bindungsdatei, Zugangsdatenmodi und einen dokumentfreien Executor; moderne
Dokumente persistieren explizite öffentliche Ausgaben und Parameter in Revision 5; das alte
`MADQL 1;`-Bearbeitungsprofil bleibt die enge repräsentierbare Teilmenge. Die Reihenfolge
M1a/M1b/M2/M3 ist ansonsten unverändert.

---

## 11. Offene Entscheidungen

1. **Native macOS-CLI.** Ein `macosx`-Target bauen oder CLI-Parität nur für Linux/Windows
   erklären? Empfehlung: in M3 bauen, auf `MADHeadlessDocument`, damit die headless-only
   Operationen von `serve` funktionieren. **Auf dem Master gelöst:** gebaut und ausgeliefert
   (M3); die stabile Version `v0.8.0` stammt aus der Zeit davor.
2. **iOS-Einstiegspunkt.** App-Intent, Shortcuts-Aktion, In-App-Runner oder keiner? Schreibt
   der Viewer Dokumente? Empfehlung: Authoring nur im Designer, Viewer
   lesen/ausführen/exportieren. **Auf dem Master noch offen:** vorgeschlagen; kein Adapter
   implementiert.
3. **Layout-Austausch.** Ist das `layout-model`-JSON der Austausch oder ein normalisiertes
   Dokument mit Namen? Empfehlung: Modell-JSON in M2; Namen nur für Portabilität über Dokumente
   hinweg. **Auf dem Master gelöst:** normalisiertes versioniertes Layout-Modell v1 mit stabilen
   Feldschlüsseln und Quell-SHA-256; Portabilität über Dokumente hinweg wird weiterhin nicht
   angeboten.
4. **MADQL-Erstellung.** Darf ein Programm ein Dokument aus dem Nichts erzeugen, oder bleibt die
   Erstellung eine CLI-/`serve`-Operation? Empfehlung: Erstellung außerhalb von MADQL-Kern 1;
   die CLI weist IDs zu, MADQL bearbeitet einen vorhandenen Graphen. `madql-spec.md` §8 hält
   dies offen. **Status auf dem Master:** Die Sprache hat weiterhin keine
   Dokumenterstellungs-Anweisung; `mad madql save` baut ein neues `.mad` aus einem
   eigenständigen Programm, wenn Bindungen und ein Schema-Snapshot oder Live-Katalog geliefert
   werden. **Stage 3C:** Moderne Kandidat-2-Programme werden als Revision-5-Dokumente mit
   normalisierten Definitionszeilen und generiertem Tabellenlayout persistiert; alte
   `MADQL 1;`-Programme bleiben im schmalen alten Profil.
5. **Aktualisierungsstatus pro Knoten.** Meldet `refresh --json` eine Zahl pro Knoten oder nur
   die Wurzelzahl und die fehlerhafte Quelle? Empfehlung: Wurzelzahl plus fehlerhafte Quelle in
   M1a; Zahlen pro Knoten aus `result --query`, bis die Engine partiellen Erfolg melden kann.
   **Status auf dem Master:** `refresh --json` meldet den Versuch und das `available`-Ergebnis
   für den ausgewählten Knoten; Versuchszahlen pro Knoten werden nicht gemeldet, und
   `result --query` liest einen Knoten offline. Siehe [`cli.md`](cli.html) §3.3.
6. **Das `--credentials`-argv-Geheimnis.** Aus Kompatibilität behalten, in Prosa als veraltet
   markieren oder entfernen? Empfehlung: behalten, warnen und die Datei zum dokumentierten Weg
   machen. **Auf dem Master gelöst:** `--credentials USER:PASS` wurde entfernt; nutzen Sie
   Einmal-stdin, Prompt, OS-Speicher oder eine Service-Map. Die stabile Version `v0.8.0`
   akzeptierte es noch.
7. **Exit-Codes 6 und 7.** Nach dem Dispatcher-Inventar einfrieren (§12). Wenn ein künftiges
   Kommando eine eigene Fehlerklasse braucht, bekommt es 8, keine Umnummerierung. **Auf dem
   Master gelöst:** Codes 6, 7, 8, 9, 10 und 130 sind in `MADCLIKit.h` zugewiesen; siehe §5.2.
   Ein künftiges Kommando mit neuer Klasse bekommt einen neuen Code, keine Umnummerierung.
8. **Abfragebezogene Endpunkt-Überschreibungen.** `--source` plus `--host`/`--port`/`--database`
   bei einer Komposition oder gar keine Überschreibungen? Empfehlung: die `--source`-Form, vor
   dem Endpunktvergleich der Zugangsdaten angewendet. **Auf dem Master gelöst:** `--source`
   (Abfrage-ID oder Blattname) plus `--host`/`--port`/`--database` bei `refresh`/`export` ist
   eine einmalige Verbindung; ein Dokument mit mehreren Blättern muss eine Quelle nennen,
   gespeicherte Zugangsdaten scheitern bei Endpunktabweichung geschlossen, und eine
   Überschreibung veröffentlicht nie. Siehe [`cli.md`](cli.html) §3.3.
9. **Eigenständiger MADQL-Lauf.** Das Quellenbindungsformat und die Autorisierung, der
   dokumentfreie Executor und die Ergebnismaterialisierung sowie das Speichern in ein `.mad`
   sind die offenen Wahlen in [`madql-spec.md`](madql-spec.html) §8 Entscheidungen 13–15.
   Dieser Entwurf besitzt den Aufruf, den Ergebnisumschlag und die Exit-Codes; er wählt das
   Bindungs- oder Speicherdesign nicht. **Status auf dem Master:** eigenständiges
   `run`/`check`/`plan`, die Bindungsdatei, getrennte Zugangsdatenmodi, der dokumentfreie
   Executor und `madql save` sind implementiert. **Stage-3C-Lösung:** Moderne Kandidaten werden
   in Revision 5 mit expliziten Ausgaben, typisierten Parametern und stabilen Brückenidentitäten
   persistiert; das alte `MADQL 1;`-Profil bleibt die schmale Grenze; layoutfreie Berichte und
   die Stilllegung der Legacy-Pfade bleiben künftige Entscheidungen.

---

## 12. Verifikationsprotokoll

**Historisches Basislinien-Protokoll.** Dieser Lauf erfolgte am 2026-12-03 mit einer aus
`a84df882f` gebauten Binärdatei (Engine 9.1, `MADBuildInfo` `r5260`; `sourceDirty` war `true`,
weil dieses Entwurfsverzeichnis nicht versioniert war) in einem **iOS-Simulator** (iPhone 17,
iOS 26.0). Das `CLI/Source` dieses Commits ist mit dem stabilen Tag `v0.8.0` identisch. In
dieser Durchsicht wurden kein physisches iOS-Gerät, keine native macOS-Binärdatei und keine
Linux-/Windows-Binärdatei ausgeführt. Es ist keine Verifikation des aktuellen Masters oder der
Stage-1/2-Kommandos.

Die aktuelle Master-Verifikation liegt in den eingecheckten Prozesssuiten:
`CLI/Tests/run-cli-tests.sh`, `run-authoring-tests.sh`, `run-sales-first-report-tests.sh`,
`run-grouped-rendering-tests.sh`, `run-credential-offline-tests.sh`,
`run-secret-service-tests.sh`, `run-output-tests.sh`, `run-localization-tests.sh`,
`CLI/Tests/contract-conformance.py` und `CLI/serve-protocol.py`; diese Seite wiederholt ihre
Ergebnisse nicht.

| Prüfung (Basislinie vor Stage 1) | Ergebnis |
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
macOS-Ports war ungeschätzt, bis die Prüfungen in §8.1 erfolgten; all dies sind historische
Basislinien-Aussagen, und aktuelle Plattform-Builds und -Tests sind in [`cli.md`](cli.html) §4
und den Plattform-Build-Seiten beschrieben.

### Referenzen

- [`docs/developers/cli.md`](cli.html) — die ausgelieferte CLI-Anleitung (Stage 2 und Stage 3C).
- [`docs/developers/data-sources.md`](data-sources.html) — der Quellen-,
  Verbindungs- und Zugangsdatenvertrag; die ausgelieferten Zugangsdaten-Kommandos des Masters
  stehen in [`cli.md`](cli.html) §3.4.
- [`docs/developers/build/windows.md`](build/windows.html) §6d — die
  `serve`-Methodentabelle und die Windows-Prozessgrenze.
- [`docs/developers/sql-entry.md`](sql-entry.html) — der vorhandene SQL-Parser,
  Resolver, Compiler und das atomare Apply; der SELECT-Körper von MADQL verwendet ihn wieder.
- [Kompositionsberichte](../composition.html) — das Modell pro Knoten. Der abfragebezogene
  Layout-, Describe-, Node-Result- und Exportvertrag steht im internen Datensatz
  `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`CLI/Source/MADCLIServe.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIServe.m) — die ausgelieferten serve-
  Methoden; [`CLI/serve-protocol.py`](https://github.com/mthomason/MAD/blob/master/CLI/serve-protocol.py) — die Ende-zu-Ende-Prüfung.
- [`CLI/Source/Core/MADCLIParser.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Core/MADCLIParser.m),
  [`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m),
  [`CLI/Source/Commands/MADCLIAuthoringCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIAuthoringCommands.m),
  [`CLI/Source/Authoring/MADCLIEditingProfile.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLIEditingProfile.m)
  und
  [`CLI/Source/Authoring/MADCLILayoutInterchange.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Authoring/MADCLILayoutInterchange.m) —
  der aktuelle Registry-Parser, Berichtskommandos, Authoring-Kommandos, Bearbeitungsprofil und
  Layout-Austausch; [`CLI/Tests/run-authoring-tests.sh`](https://github.com/mthomason/MAD/blob/master/CLI/Tests/run-authoring-tests.sh)
  — die Authoring-Prozesstests.
- [`madql-spec.md`](madql-spec.html) — die implementierte eigenständige Kandidat-2-Sprache, ihre
  Grammatik, Revision-5-Dokumentpersistenz, typisierte Parameter und die alte `MADQL 1;`-
  Bearbeitungsgrenze mit ihrem Round-Trip-Korpus.

## Korrekturen in Stage 2.1 (Master)

Diese Korrekturen halten das Verhalten des aktuellen Masters fest; die stabile Version `v0.8.0`
stammt aus der Zeit davor. Siehe [`cli.md`](cli.html) §9 für die vollständigen Korrekturen zu
Save-Promotion, Transport-Minimum, Dezimalstelle und Wiederherstellung.

Ein ausdrückliches Sichern einer vollständigen Vorschau übernimmt sie über die Belegtransaktion der Generation, wenn die Definition nach der Aktualisierung nicht bearbeitet wurde, die Vorschau weder begrenzt noch überschrieben wurde, ein „Sichern unter“ nicht ändert, wo eine relative SQLite-Quelle aufgelöst wird, und (bei einem parametrierten MADQL-Dokument) Definitions-Digest, Parameter-Deklarations-Digest, schlüsselgebundener Wert-Fingerabdruck und Quellidentitäten alle mit der beabsichtigten gespeicherten Definition und den Parametern übereinstimmen. Die Antwort des Sicherns erhält `"promoted": true|false`; eine fehlgeschlagene Veröffentlichung behält die Vorschau und meldet `promotionError`. Eine serve-Aktualisierung darf die Transportrichtlinie der Sitzung wiederholen oder verstärken; ein schwächerer Modus, ein anderer Servername oder andere CA-Inhalte scheitern vor dem Verbinden mit `E_DENIED`. Die deklarierte SQLite-Dezimalstelle bleibt durch Ausführung und CSV-/Text-Export erhalten.

## Korrekturen in Stage 3C (Master)

Diese Korrekturen halten das Verhalten des aktuellen Masters fest; die stabile Version `v0.8.0`
stammt aus der Zeit davor. Siehe [`cli.md`](cli.html) und [`madql-spec.md`](madql-spec.html) für
die ausgelieferten Schnittstellen.

Moderne Kandidat-2-MADQL-Dokumente werden in Speicherrevision 5 (`MADStoreMADQLVersion = 5`, `MADStoreMaximumReadableVersion = 5`, `MADQLDocumentFormatVersion = 1`, `MADQLDocumentLanguageVersion = 1`) mit normalisierten `RptqMADQL*`-Tabellen, durch einen `sha256:`-Digest geprüftem kanonischem Text, stabilen Abfrage-/Feld-Brückenzeilen und den Container-1.1-Fähigkeiten `madql-definition` und `query-composition` persistiert. Revisionen 2–4 bleiben lesbar und unverändert; die Revision-5-Migration/-Schreibung ist transaktional und Leser-zuerst, unbekannte Fähigkeiten und fehlende/fehlerhafte Requirements-Datensätze werden vor dem Öffnen des Speichers abgelehnt, und beschädigte Definitionen scheitern mit `MADStoreErrorInvalidMADQLDefinition` ohne Rückfall. `madql save|emit|apply`, `check --for-save` und `describe`/`query`/`validate` verwenden diese Struktur; das alte `MADQL 1;`-Bearbeitungsprofil bleibt die schmale Grenze.

Typisierte Parameter werden von eigenständigen `run`/`check`/`plan` und von `refresh`/`export` moderner Dokumente (`--param NAME=JSON`, `--params FILE`) akzeptiert, vor Zugangsdaten, Verbindungen, Veröffentlichung oder Artefakterstellung validiert und nie in `.mad`, Caches, Belegen, Telemetrie oder Logs gespeichert. Parametrierte Generationen verwenden Beleg-Version 2 mit `parameterDeclarationDigest` und dem exakten `parameterValueFingerprint`-Objekt `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}`, berechnet mit einem Schlüssel pro Veröffentlichungscache, der außerhalb von Dokumenten und Belegen gespeichert ist; ein fehlender/nicht passender Schlüssel, eine falsche Belegversion, ein fehlerhafter Fingerabdruck oder ein geänderter Parameterwert scheitert geschlossen mit `E_GENERATION` und kann keine frühere Generation wiederverwenden. Gecachte Lesezugriffe, gepinnte Lesezugriffe und die Sitzungsvorschau-Übernahme prüfen Definitions-Digest, Deklarations-Digest, Wert-Fingerabdruck und Quellidentitäten. SQLite-deklariertes `DATE`/`DATETIME`/`MONEY` und unmarkiertes `NUMERIC`/`DECIMAL` behalten die alte `MADDataTypeNumber`-Abbildung; typisierte zeitliche/Währungs-Semantik erfordert eine separate versionierte Migration, und unsichere numerische Prädikate werden abgelehnt.

