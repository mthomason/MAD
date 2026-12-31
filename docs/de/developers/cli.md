---
layout: default
lang: de-DE
title: "Das Kommandozeilenwerkzeug `mad`"
description: "Datenbanken abfragen und `.mad`-Berichte ohne UI inspizieren, aktualisieren und exportieren."
---

# `mad` -- die MAD Designer-Kommandozeilenschnittstelle

Diese Seite beschreibt das `mad`-Kommandozeilenwerkzeug aus Stage 2 und Stage 3C auf dem aktuellen Branch `master` (noch nicht in einem getaggten Release; das jüngste Release v0.8.0 liegt davor): die Einbettungsoberfläche der Engine und den schnellsten Weg, eine Datenbank abzufragen, ein `.mad`-Dokument zu verfassen oder zu bearbeiten oder einen Bericht ohne die App durchzuspielen. Stage 3C ergänzt moderne MADQL-Dokumentpersistenz in Speicherrevision 5, die Containerfähigkeit `madql-definition`, typisierte Parameter für `refresh`/`export` von Dokumenten und strenge Parameteridentität der Generationsbelege; die Grenze der alten Bearbeitung von `MADQL 1;` bleibt. Lesen Sie zuerst die Formatspezifikation, falls Container und Speicher für Sie neu sind.

Derselbe Baum `CLI/Source` baut eine native macOS-Binärdatei (`./Mac/build.sh --cli`), das Linux-Runtime-Image und Windows `mad.exe`. Der Datenpfad -- das Dokument öffnen, die Abfrage ausführen, den Cache füllen, den Bericht rendern -- ist fast vollständig frei von UIKit, und das macht die CLI portabel. Die Binärdatei ist außerdem in `MAD Designer.app/Contents/MacOS/mad` gebündelt.

---

**Stage-3D-Ergänzungen.** Dokumente mit Verbundabfragen (`UNION`, `UNION ALL`, `INTERSECT`, `EXCEPT`), Skalarfunktionen, `CAST` oder `%` schreiben Sprachversion 2 und deklarieren `madql-extended` (in `mad capabilities` aufgeführt); Basisprogramme bleiben Sprachversion 1 mit `madql-definition`. `mad credentials template DOC` leitet dieselben Quellbezeichner wie der Dokument-Refresh ab (einschließlich der gespeicherten MADQL-Quellsymbole) und akzeptiert explizite Optionen `--transport`, `--server-name`, `--trust` und `--ca` wie `credentials add`. Transport- oder Endpunkt-Überschreibungen je Aufruf bei `mad refresh` bleiben sitzungsbezogen und veröffentlichen nie eine Generation.

## 1. Umfang

**Stage 2 und Stage 3C auf `master`.** Eine Binärdatei, `mad`, mit einer registerbasierten Kommandooberfläche:

- Discovery und Automatisierung: `help`, `version`, `capabilities`, `contract`, `completion`, `doctor`, `formats list|show`, `locales list`;
- eigenständiges MADQL: `run` (`madql run`), `check` (`madql check`), `plan` (`madql plan`), `sources list|show|test|schema` und das Offline-`demo`; moderne Kandidat-2-Grammatik mit typisierten Parametern;
- vorhandene Berichte: `inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`, `export`, `write`; Revision-5-MADQL-Dokumente laufen über ihre gespeicherte Definition und melden in `describe`/`query` den Treiber `madql`;
- Verfassen: `create`, `madql save|emit|apply` (moderne Revision-5-Persistenz und altes `MADQL 1;`), `layout emit|init|check|apply|verify|preview|kinds`, `labels extract|check`, `sources capture|compare|check|apply`, `diff`, `compose init|check|build`;
- Zugangsdaten: `credentials status|add|list|check|remove|link|uses|rotate|enable|disable|delete|template`.

Moderne Kandidat-2-Programme werden als Revision-5-Dokumente mit der Containerfähigkeit `madql-definition` (und `query-composition`), normalisierten Definitionstabellen, geprüftem kanonischem Text/Digest und stabilen Abfrage-/Feld-Brückenidentitäten gespeichert. `madql emit` gibt den regenerierten kanonischen Text aus; `madql apply` schreibt ein neues Revision-5-Dokument, das Layout und Feldidentitäten für kompatible Bearbeitungen erhält, und lehnt strukturelle, quellbindungs- oder layoutverwaiste Änderungen vor dem Schreiben ab. Alte `MADQL 1;`-Programme verwenden weiterhin das schmale Bearbeitungsprofil für vorhandene Dokumente.

Die Kommandos sind Einträge in einem Register (`MADCLICommandRegistry`), und `help`, `capabilities`, `contract` und `completion` werden daraus generiert. Ein Kommando, das nicht im Register steht, kann nicht laufen.

**Bewusst zurückgestellt.** Jobs und Zustellung (`job check|run|status|retry`), die interaktive `shell` und `mcp` gehören zu Stage 3. Sie sind nicht implementiert und werden von `capabilities` oder `contract` nicht angekündigt.

**Ebenfalls im Register.** `mad serve` behält sein zeilengetrenntes JSON-Protokoll, den Maschinenvertrag, den die Windows-Shell verwendet (siehe §3.9). Es ist ein gewöhnliches Registerkommando (Effekt `session`), daher führen `help`, `capabilities`, `contract` und `completion` es auf; das Erfolgsschema von `contract serve` ist ein Protokollbeschreiber (`x-envelope: false`) statt eines Kommando-Umschlags, weil das Protokoll die Standardausgabe besitzt, und `serve --json` ist ein Nutzungsfehler, bevor eine Anfrage gelesen wird.

---

## 2. Warum zuerst eine CLI

| | CLI | Mac-App |
|---|---|---|
| Braucht ein UI-Toolkit | nein | AppKit (Neuschreiben) oder Catalyst (abgelehnt) |
| Braucht portable Frameworks | **ja** | ja |
| Braucht einen portablen Zeilen-Cache | **ja** | ja |
| Braucht definiertes `.mad` | **ja** | ja |
| Liefert etwas, das gefragt war | ja | ja |
| Arbeit, die bei einer Formatänderung weggeworfen wird | keine | die UI |

Alles, was die Mac-Anwendung braucht, um zu existieren -- portable Frameworks, ein definiertes Dateiformat, für mehr als eine Plattform gebaute Bibliotheken -- braucht die CLI zuerst. Den UI-Port zuerst zu machen wäre der teure Weg, dieselben Probleme zu entdecken. Die Mac-Anwendung bleibt eine separate Entscheidung, später getroffen, mit bereits portablen Frameworks.

---

## 3. Kommandooberfläche

```
mad <command> [subcommand] [options] [operands]
```

Das Kommando ist der längste Pfad, der in `MADCLICommandRegistry` registriert ist. Optionen akzeptieren `--name value` und `--name=value`, vor oder nach Operanden; `--` beendet die Optionsanalyse; eine wiederholte skalare Option ist ein Nutzungsfehler; eine unbekannte Option ist ein Nutzungsfehler. `-o` und `-f` werden für `--out` und `--format` akzeptiert. `mad <command> --help` schreibt die Hilfe dieses Kommandos und endet mit 0.

Globale Optionen:

| Option | Bedeutung |
|---|---|
| `--json` | Genau ein JSON-Objekt und ein LF nach stdout schreiben. |
| `--quiet` | Informative stderr-Ausgabe unterdrücken; Fehler werden weiterhin ausgegeben. |
| `--verbose` | Details zu stderr hinzufügen. |
| `--non-interactive` | Eingabeaufforderungen und interaktive Eingaben vor jeder I/O zurückweisen. |
| `--locale TAG` | Eine menschliche Sprache wählen: en, zh-Hans, ja, pt-BR, de, es. |
| `--color MODE` | `auto`, `always` oder `never`; `NO_COLOR` wird beachtet. |
| `--no-color` | Dasselbe wie `--color never`. |
| `--help` | Die Hilfe dieses Kommandos ausgeben und mit 0 enden. |

Maschinenorientierter Text ist invariant: Kommandonamen, Flags, MADQL-Schlüsselwörter, JSON-Schlüssel, Fehlercodes, Typ-Tags, Exit-Codes und CSV-Schlüssel ändern sich nicht mit `--locale`. Menschliche Hilfe, Diagnosen mit einer Katalog-Meldungs-ID, Eingabeaufforderungen und Tabellenüberschriften schon.

### 3.1 Discovery und Automatisierung

```
$ mad help run
$ mad version --json
$ mad capabilities --json
$ mad contract run --json
$ mad completion zsh
$ mad doctor
$ mad formats list
$ mad formats show csv
$ mad locales list
$ mad demo --out trial
```

- `help [TOPIC...]` gibt die allgemeine Hilfe oder die Nutzung, Optionen und Beispiele eines Kommandos aus.
- `version` gibt die Anwendungsidentität, Engine-Version und -Revision, Commit und Kommandovertragszeile aus; `--json` gibt `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty`, `appVersion`, `commandContractVersion`, `madqlVersions` und `capabilities` aus (einschließlich der Containerfähigkeiten `query-composition` und `madql-definition` und Funktions-Tokens wie `madql-standalone-1`, `madql-core-1`, `inspect-json`, `result` und `generation-pin`).
- `capabilities` listet die Kommandos, Treiber-Tokens (mit ihren gespeicherten Bezeichnern), Dokumentexporteure, Zeilenformate, Grenzen, MADQL-Versionen, Grammatikprofile, Locales und Aliase; `--json` ist die Maschinenform.
- `contract [COMMAND...]` gibt ein JSON-Schema für die Eingabe, den Erfolgsumschlag und den Fehlerumschlag jedes Kommandos aus.
- `completion bash|zsh|fish|powershell` gibt ein aus dem Register generiertes Vervollständigungsskript aus.
- `doctor [DOC]` prüft die Build-Identität, das Cache-Verzeichnis, die gelinkten Treiber, Exporter und den Meldungskatalog; mit einem Dokument prüft es auch die Bereitschaft dieses Dokuments.
- `formats list|show` unterscheidet die Dokumentexporteure von den Zeilenformaten.
- `locales list` meldet den ausgewählten Katalog und jede installierte Sprache.
- `demo [--out DIR]` schreibt zwei SQLite-Datenbanken, eine Bindungsdatei und ein ausführbares MADQL-Programm. Ohne `--out` führt es das Programm in einem temporären Verzeichnis aus und entfernt es; mit `--out` darf das Verzeichnis nicht existieren.

### 3.2 Ein MADQL-Programm ausführen

`run PROGRAM` parst das ganze Programm, prüft es, verbindet sich mit jeder Quelle, die eine Abfrage liest, und gibt die Zeilen der Wurzel zurück. `PROGRAM` ist ein Pfad oder `-` für die Standardeingabe. Quellennamen werden durch `--bindings FILE` gebunden; `--against DOC` löst sie stattdessen aus den Blattabfragen eines Dokuments auf, und die beiden Optionen schließen sich gegenseitig aus. Wenn keine angegeben ist, sucht `mad run` nach `sources.json` neben dem Programm.

Zugangsdaten sind von Bindungen getrennt: die Bindungsdatei enthält nur Treiber- und Endpunktfelder. Wählen Sie einen Zugangsdatenmodus (§3.4): `--store user`, `--credential-map` mit `--credential-dir`, `--prompt`, `--credentials-stdin` oder `--user` mit `--password-stdin`. Umgeleitete Einmal-Eingabe braucht außerdem `--expect-endpoint`. Die CLI löst jede passwortführende Quelle auf, bevor sie die erste Verbindung öffnet.

```
$ mad demo --out trial
Created /path/to/trial
  billing.sqlite3  ledger.sqlite3  sources.json  balance.madql
Next: cd /path/to/trial && mad run balance.madql
$ cd trial
$ mad run balance.madql
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
$ mad run balance.madql --json
{"ok":true,"command":"run","commandContractVersion":2,"columns":[{"key":"invoice_id","name":"invoice_id","type":"Integer","encoding":"number"},{"key":"total","name":"total","type":"String","encoding":"string"},{"key":"amount","name":"amount","type":"String","encoding":"string"}],"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"rowCount":3,"returned":3,"truncated":false}
$ mad run balance.madql --format csv --out balance.csv
```

`check PROGRAM` führt die Grammatik-, Symbol-, Referenz- und Ausgabeprüfungen aus, plus Bindungsprüfungen, wenn Bindungen oder `--against` angegeben sind. `plan PROGRAM` gibt die Ausführungsstufen und das erzeugte Quell-SQL aus, ohne Zeilen zu lesen. Beide akzeptieren `--live`, das autorisierte Katalogmetadaten liest, um physische Felder und Typen zu prüfen; keines verbindet sich, außer `--live` ist angegeben.

`check` akzeptiert außerdem `--for-save` und wiederholbares `--snapshot FILE` (einen erfassten Katalog-Snapshot für eine Offline-Prüfung); eine Speicher- oder Snapshot-Prüfung braucht eine ausdrückliche Angabe von `--bindings FILE`, und `--snapshot` schließt sich mit `--live` aus. Moderne Kandidat-2-Programme verwenden den gemeinsamen Parser, Binder und Executor: `check --for-save` validiert gegen den bereitgestellten Snapshot (der Offline-Modus lehnt AUTH, `--live` und TLS-Optionen ab) oder den Live-Katalog, fügt `save-profile` zu `checksPerformed` hinzu und meldet `saveable` und `saveDiagnostics`; ein Programm ohne gebundene physische Quelltabelle wird mit `E_UNREPRESENTABLE` (`missing_source`) abgelehnt, und eine scheiternde Speicherprofil-Prüfung endet mit Exit 6. Alte `MADQL 1;`-Programme behalten das Verhalten des Bearbeitungsprofils für vorhandene Dokumente und weisen `--param` und `--params` mit `E_UNSUPPORTED` zurück. Eigenständige MADQL-Befehle akzeptieren typisierte Laufzeitparameter über wiederholbares `--param NAME=JSON` und `--params FILE`, validiert vor jeder Quellverbindung; `mad refresh` und `mad export` akzeptieren dieselben Optionen für moderne MADQL-Dokumente.

Ressourcengrenzen sind `--timeout-ms`, `--max-rows`, `--max-bytes` und `--max-temp-bytes`; das Überschreiten einer Grenze bricht die Lesung ab und scheitert, ohne einen Erfolgsdatensatz zurückzugeben. `capabilities` meldet die Standardwerte des Builds. `--limit` und `--offset` blättern die zurückgegebenen Zeilen, und `--columns` wählt und ordnet Ausgabeschlüssel. Für die Datenformate CSV, JSON und NDJSON braucht ein Offset eine ausdrückliche `ORDER BY` in der Wurzelabfrage; verwenden Sie eine für eine stabile Seite in jedem Format.

Der Executor liest jede Blattabfrage einmal. Die Projektion, Joins, Prädikate und Sortierung eines einfachen Blatts werden an seine Quelle geschoben; ein Aggregatblatt liest seine referenzierten Felder und aggregiert lokal. Zusammensetzende Abfragen, Gruppierung und Aggregation laufen über eine isolierte temporäre SQLite-Datenbank (Verzeichnismodus 0700, Datenbankmodus 0600), die auf jedem Exit-Pfad entfernt wird. SQLite-numerische Abfragen werden auf den lokalen Pfad abgesenkt, damit deklarierte Skalen- und Legacy-Number-Vergleiche zur lokalen Semantik passen. Nichts wird in einen Berichtscache geschrieben, und die Quellen sind unabhängige Lesungen, keine eine Transaktion: das Ergebnis ist kein konsistenter Snapshot über die Quellen hinweg. Eine Aktualisierung eines Revision-5-MADQL-Dokuments führt die gespeicherte Definition durch denselben Executor aus, validiert deklarierte Parameter vor Zugangsdaten oder Verbindungen und veröffentlicht über den gestaffelten Ergebnisvertrag des Dokuments.

### 3.3 Mit Berichten arbeiten

```
$ mad inspect report.mad
$ mad inspect report.mad --json
$ mad describe report.mad --query 2 --json
$ mad query report.mad --query 2
$ mad validate report.mad
$ mad refresh report.mad --json
$ mad refresh report.mad --source 2 --host replica.example.com --json
$ mad result report.mad --limit 20
$ mad result report.mad --summary --json
$ mad export report.mad --format csv --cached --out rows.csv
$ mad write report.mad --out copy.mad --reproducible
```

- `inspect --json` liest den Container und meldet den Kompositionsgraphen, Quellen und Cache-Status; ein Revision-5-MADQL-Dokument führt seine gespeicherten Abfrage-Brückenzeilen auf. Es verbindet sich nie und schreibt das Archiv nie neu. `mad inspect DOC` schreibt denselben Bericht als Text.
- `schema` gibt das erfasste Schema jeder Quelle im Dokument aus, offline.
- `describe` listet die erfassten Tabellen, Felder und die Ausgabeschlüssel einer Abfrage; für ein Revision-5-MADQL-Dokument meldet es `driver: "madql"` und die geordneten öffentlichen Ausgaben des Knotens, ohne die synthetischen Ausgabetabellen. `query` mit `--query ID` oder `--root` gibt das erzeugte SQL eines Knotens, den Upstream-Graphen eines zusammensetzenden Knotens oder für ein Revision-5-Dokument seinen kanonischen MADQL-Text mit `driver: "madql"` aus; ohne Auswahl gibt es die Haupt-/Wurzelabfrage aus.
- `validate` prüft die Dokumentintegrität; für ein Revision-5-MADQL-Dokument validiert es Marker, Version, Digest, Struktur, Brückenidentitäten und kanonischen Text, und mit `--live` bindet es die gespeicherte Definition gegen den Live-Katalog.
- Ein Knoten wird mit dem zweiten `NODE`-Operanden, `--query ID` (dem dezimalen Abfragebezeichner) oder `--root` ausgewählt; die Formen schließen sich gegenseitig aus. Ohne Auswahl wird die Haupt- oder Standardabfrage des Dokuments verwendet.

`refresh` verbindet sich mit den Quellen, führt die Aktualisierung aus und veröffentlicht ein neues Ergebnis. Für ein modernes MADQL-Dokument liefern `--param NAME=JSON` (wiederholbar) und `--params FILE` die deklarierten typisierten Parameter; Werte werden gegen Deklarationsname/Typ/Präzision/Skala/Nullzulässigkeit/Reihenfolge vor Zugangsdaten oder Verbindungen validiert, und fehlende, unbekannte, doppelte, nicht passende oder außerhalb des Bereichs liegende Werte scheitern mit einer umsetzbaren Meldung. Parameterwerte werden nie in das Dokument, den Cache, den Beleg, die Telemetrie oder Logs geschrieben. `--json` meldet sowohl den Versuch als auch das derzeit verfügbare Ergebnis:

```
{"ok":true,"command":"refresh","commandContractVersion":2,"attempt":{"status":"ok","rowCount":275,"elapsed":0.06},"available":{"generation":"G2","rowCount":275,"publishedAt":"2026-12-12T21:53:28Z"},"published":true}
```

**Endpunkt-Überschreibungen.** `mad refresh` akzeptiert außerdem `--source ID`, `--host H`, `--port N` (1-65535) und `--database D` für eine einmalige Verbindung. `--source` ist ein Abfragebezeichner oder ein Name einer Blattquelle und muss mit einem Endpunkt- oder Transport-Flag kombiniert werden; ein Dokument mit einer Blattquelle darf es weglassen, ein Dokument mit mehreren Blattquellen muss eine nennen. Die Überschreibung gilt nur für die Sitzung: Sie bearbeitet weder das Dokument noch eine Zugangsdatenbindung, und ein gespeichertes Profil oder eine Service-Map-Bindung pinnt weiterhin seinen gespeicherten Endpunkt und schlägt daher mit `endpoint_mismatch` geschlossen fehl. Eine Aktualisierung, die eine Überschreibung verwendet, ist eine Vorschau, keine Veröffentlichung: Sie legt ihre Zeilen in einem privaten Sitzungs-Cache ab und endet, ohne die Generation des gespeicherten Dokuments zu ersetzen (`"published": false`). Kombinieren Sie eine Überschreibung mit `--prompt`, `--credentials-stdin`/`--password-stdin` plus `--expect-endpoint` oder provisionieren Sie die Service-Map für den neuen Endpunkt neu. Eine SQLite-Quelle lehnt `--host`, `--port`, `--database` und die Transport-Flags mit `E_USAGE` ab. `mad export` akzeptiert dieselben Flags für seine Live-Aktualisierung und rendert die Vorschau, ohne zu veröffentlichen; `--cached` und `--generation` weisen sie zurück.

**Transport.** Eine Netzwerkquelle verwendet standardmäßig `verify-full`; es gibt kein stilles Downgrade. `--transport` akzeptiert `verify-full`, `verify-ca`, `require`, `prefer`, `allow` oder `disable`; `--server-name` benennt die Zertifikatsidentität, `--trust system` ist die einzige akzeptierte Vertrauensrichtlinie, und `--ca PATH` liefert ein CA-Bundle. MySQL und PostgreSQL erzwingen für `verify-full` die Prüfung von Kette und Servername, für `verify-ca` die Kettenprüfung und für `require` die Verschlüsselung. MySQL stellt die erforderliche Verschlüsselung vor der Authentifizierung her: Ein Server ohne TLS wird abgelehnt, bevor das Passwort gesendet wird, und die Cipher-Prüfung nach dem Verbinden bleibt als Verifikation bestehen. Der mitgelieferte MariaDB-Client kann einen Loopback-Hostnamen nicht prüfen, daher liefert MySQL `verify-full` auf `localhost`, `127.0.0.1` oder `::1` `E_UNSUPPORTED`; `prefer` fordert TLS an und akzeptiert einen Server, der es nicht bereitstellen kann, während `allow` und `disable` im Klartext bleiben. FreeTDS db-lib kann weder Verschlüsselung verlangen noch eine Kette oder einen Namen prüfen, daher liefern SQL Server `require`, `verify-full` und `verify-ca` `E_UNSUPPORTED`, bevor ein Passwort gesendet wird; nur die ausdrücklichen unverwalteten Modi `prefer`, `allow` und `disable` verbinden sich. Ein `--transport`-Wert, der für einen unverwalteten Testcontainer gewählt wurde, muss auch beim Anlegen der verwalteten Bindung verwendet werden, weil er Teil des Endpunkt-Digests ist; eine spätere Aktualisierung mit einem anderen Wert scheitert als `endpoint_mismatch`, statt das gespeicherte Profil zu schwächen.

Eine mit `--ca` (oder `ca` in einer Bindungsdatei) gelieferte CA ist inhaltlich Teil der Endpunktidentität, nicht über den Pfad. `sources show`, eine Bindung und ein Geheimnis-Envelope vergleichen alle den Digest `MAD-ENDPOINT-V2`, der den SHA-256 des CA-Bundles enthält; dasselbe Bundle unter einem anderen Pfad ist derselbe Endpunkt, und ein anderes Bundle ist ein anderer Endpunkt. Vorhandene Fingerabdrücke der System-Vertrauensstellung behalten ihren exakten Wert `MAD-ENDPOINT-V1`, sodass vor dieser Änderung geschriebene Datensätze gültig bleiben. `--expect-endpoint` pinnt auch die CA und kann daher mit `--ca` kombiniert werden. Beim Verbinden lesen die MySQL- und PostgreSQL-Treiber das Bundle erneut, lehnen es ab, wenn sein Inhalt nicht mehr zur Identität passt, die es autorisiert hat, und geben ihrer TLS-Schicht eine private Kopie der verifizierten Bytes, die nur dem Eigentümer zugänglich ist; eine ausgetauschte Datei kann daher keinen anderen Vertrauensanker unterschieben.

Eine Aktualisierung speichert nie die Arbeitsdefinition. Eine Sitzung mit ungespeicherten Änderungen oder eine Aktualisierung, die einen nur für die Sitzung geltenden Endpunkt verwendet, legt ihre Zeilen in einem privaten Cache ab und lässt die Veröffentlichung des gespeicherten Dokuments unberührt; das Mitglied `published` des Ergebnisses sagt, was geschehen ist. Ein sauberes Dokument ohne Überschreibung veröffentlicht normal. Die native `serve`-Sitzung folgt derselben Regel: Eine Aktualisierung einer geänderten Arbeitsdefinition ist eine Vorschau, und ein ausdrückliches `write` ist die einzige Speicherung.

Ein Erfolg mit null Zeilen veröffentlicht eine neue Generation mit null Zeilen und endet mit 0. Eine fehlgeschlagene Aktualisierung lässt die vorherige Generation unberührt und meldet sie unter `available`.

`result` liest den veröffentlichten Cache ohne Verbindung. `--summary` gibt Metadaten und Spalten, aber keine Zeilen zurück; `--limit`, `--offset`, `--columns`, `--format`, `--out` und `--vertical` funktionieren wie bei einem Lauf. Ein nicht aktualisiertes Dokument ist `E_NO_RESULT` mit Exit 4. Für ein parametriertes MADQL-Dokument akzeptiert `result` (ebenso `export --cached`/`--generation`) `--param NAME=JSON` und `--params FILE`, validiert die deklarierten Parameter und prüft vor der Rückgabe von Zeilen die Parameteridentität des Belegs der Version 2; fehlende, ungültige oder nicht passende Werte scheitern, statt ein für eine andere Parametermenge veröffentlichtes Ergebnis wiederzuverwenden.

`inspect --json`, `result --summary --json` und `serve` `node-result` (einschließlich vollständiger Lesezugriffe) fügen ein `verification`-Objekt hinzu: `structure` ist `verified`, `legacy`, `session`, `invalid`, `unavailable` oder `none`; `rows` ist `read` oder `not-read`; und `content` ist immer `not-checked`. Schema- oder Strukturfehler melden niemals `available: true` oder eine nutzbare `rowCount`; eine fehlgeschlagene Zeilenkonvertierung wird mit `E_OUTPUT` abgelehnt. Bestehende Ausgabefelder und die Command-Contract-Version bleiben unverändert; Inhaltsintegrität wird nicht zugesichert.

**Vorschau-Grenzen.** `--rows N` (N > 0) begrenzt die Aktualisierung auf N Zeilen. Wie eine Endpunktüberschreibung ist eine begrenzte Aktualisierung eine Sitzungsvorschau: Sie meldet die begrenzte Zeilenzahl mit `"published": false` und lässt die Generation des gespeicherten Dokuments unberührt. Ein späteres `result` liest weiterhin die letzte vollständige Veröffentlichung.

**Generationen.** Eine Aktualisierung ist eine Veröffentlichungstransaktion. Sie hält eine Sperre pro Dokument, erstellt einen Snapshot der vorherigen stabilen Zuordnung und des Belegs, aktualisiert in gestaffelte Dateien, kopiert jede beibehaltene Zuordnung, schreibt und validiert `generation.json`, spült sie und meldet erst dann Erfolg. Der Beleg benennt die Wurzel- und jede Nicht-Wurzel-Knotengeneration, ihre Veröffentlichungszeit, den Fingerabdruck der Dokumentdefinition, die beibehaltenen Spaltenzuordnungen und Zeilendateien sowie die Spalten- und Quelltabellen. Dokumente ohne Parameter erzeugen und lesen Beleg-**Version 1**; ein Dokument, das Parameter deklariert, verwendet Beleg-**Version 2** und ergänzt `parameterDeclarationDigest` und `parameterValueFingerprint` unter dem Schema `MAD-PARAM-VALUES-V1` (HMAC-SHA256 über kanonische typisierte Werte und Deklarationen, mit einem Geheimnis pro Veröffentlichungscache als Schlüssel, dessen SHA-256-`keyId` aufgezeichnet wird; kein Klartext-Laufzeitwert wird irgendwo geschrieben). Eine Änderung eines Parameterwerts ändert den Fingerabdruck und kann keine frühere Generation wiederverwenden oder veröffentlichen; gecachte Lesezugriffe und Exporte prüfen den Deklarations-Digest und den schlüsselgebundenen Fingerabdruck gegen die effektiven Werte des Aufrufers und scheitern geschlossen bei Abweichung. Eine parametrierte Sitzungsvorschau ist keine verifizierte Veröffentlichung des gespeicherten Dokuments, bis Definitions-Digest, Deklarations-Digest, Wert-Fingerabdruck und Quellidentitäten alle mit der beabsichtigten gespeicherten Definition und den Parametern übereinstimmen. Ein vorhandener, aber fehlerhafter, nicht unterstützter, unvollständiger oder inkonsistenter Beleg scheitert als `E_GENERATION`. Ein Cache ganz ohne Beleg ist nur lesbar, wenn er ein echter Cache aus der Auslieferungsära ist: kein `publication-format.json`-Marker und keine beibehaltene Generationszuordnung. Eine moderne Veröffentlichung schreibt an ihrem Commit-Punkt einen dauerhaften Formatmarker. Ein moderner Cache, dessen Pflichtbeleg fehlt, eine unterbrochene erste Veröffentlichung und ein Cache, dessen stabile Zuordnung sich ohne committeten Beleg geändert hat, scheitern alle geschlossen mit `E_GENERATION`; ein ausstehender Marker, der eine unveränderte Legacy-Zuordnung nennt, ist der eine Übergang, der noch auf die Legacy-Form zurückfallen darf, die nur die neueste Generation liest. Nach einer committeten Veröffentlichung werden Zeilen-, Zuordnungs- und Telemetriedateien von Generationen entfernt, die weder der aktuelle noch der unmittelbar vorherige Beleg nennt; so bewahrt ein Cache höchstens zwei Veröffentlichungen. Ein angehefteter Lesezugriff auf eine entfernte Generation scheitert geschlossen mit `E_GENERATION`. `--generation TOKEN` liest genau diese Veröffentlichung und scheitert mit `E_GENERATION`, statt eine neuere einzusetzen; das Token muss zum ausgewählten Knoten gehören, und ein Dokument, dessen Definition sich nach der Veröffentlichung geändert hat, ist `E_STALE`. `--cached` liest die neueste kompatible Generation und verbindet sich mit nichts. `--cached` und `--generation` schließen sich gegenseitig aus.

`--max-age-seconds N` vergleicht die aktuelle Zeit nur mit der Veröffentlichungszeit des Belegs -- nicht mit der Zeilenabrufzeit oder einer Dateiänderungszeit -- und scheitert mit `E_STALE`, wenn die Veröffentlichung älter als N Sekunden ist. Ein fehlender Beleg oder eine Veröffentlichungszeit mehr als fünf Minuten in der Zukunft scheitert ebenfalls. Ein Cache, der vor dem Beleg geschrieben wurde, ist als neueste Generation lesbar; eine gepinnte Lesung über einen solchen scheitert und verlangt eine Aktualisierung unter diesem Build.

Die Zeilen eines Nicht-Wurzel-Knotens überleben einen Prozessneustart nicht. `result --query N` (und `export --query N --cached`) installiert die Knotengeneration, die der Beleg nennt, weshalb ein Knotenergebnis eine von diesem Build (Legacy oder Stage 1) ausgeführte Aktualisierung braucht. Ohne einen Beleg ist nur der neueste Cache der Wurzel lesbar.

### 3.4 Zugangsdaten

```
$ mad credentials status
$ mad credentials list --bindings sources.json
$ mad credentials check --bindings sources.json
$ mad credentials template --bindings sources.json --out credentials.json
$ mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
$ printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

- `status` meldet den Speicherpfad, die Revision und den Provider, ohne ihn zu entsperren.
- `add` erzeugt ein natives Profil und bindet es an eine Quelle; es akzeptiert dieselben Einmal-Eingabemodi wie ein Lauf.
- `list` und `check` zeigen den redigierten Bindungsstatus und prüfen jede erforderliche Bindung vorab, ohne sich zu verbinden. Beide lesen einen nativen Speicher oder eine Service-Map.
- `remove`, `link`, `uses`, `rotate`, `enable`, `disable` und `delete` verwalten genau ein Profil oder eine Bindung.
- `rotate` behält die Endpunktidentität des Profils. Ein an ein CA-Bundle gebundenes Profil braucht dasselbe Bundle erneut mit `--ca PATH`; ein anderes Bundle ist ein `endpoint_mismatch`, und das neue Passwort wird nicht gespeichert.
- `template` schreibt eine deaktivierte Service-Map für die Quellen in einem Dokument oder einer Bindungsdatei; sie enthält nie ein Geheimnis.

Pro Kommando wird ein Zugangsdatenmodus gewählt, und nur einer. `--store user` wählt den OS-Benutzerspeicher. `--credential-map FILE` wählt eine Service-Map und braucht `--credential-dir DIR` oder ein systemd-`CREDENTIALS_DIRECTORY`. `--prompt` liest einen Benutzernamen und ein verborgenes Passwort vom steuernden Terminal, `--credentials-stdin` liest ein JSON `{user,password}`, und `--password-stdin` liest nur das Passwort, wenn `--user` den Namen liefert. `--non-interactive` weist `--prompt` vor jeder I/O zurück. Passwörter werden nie in argv akzeptiert.

| Provider | Ausgewählt durch | Speicher |
|---|---|---|
| Apple Keychain | `--store user` unter macOS | generic-password-Elemente, nur auf dem Gerät, nicht synchronisierend |
| Windows Credential Manager | `--store user` unter Windows | `CRED_TYPE_GENERIC` unter `MAD/v2/<profile>/<version>` |
| Service-Map | `--credential-map` | schreibgeschützte Geheimnis-Envelope-Dateien im Zugangsdatenverzeichnis |
| Secret Service (Linux) | `--store user` unter Linux mit libsecret-1 gebaut | `com.everydayapps.mad.credential`-Einträge mit zufälligen Profil-/Versions-IDs, generischem Label `MAD credential` |
| Kein nativer Speicher | `--store user` in einem Build ohne libsecret-1 | nicht verfügbar, mit dem stabilen Grund `libsecret_absent` gemeldet |

Auf Linux wird der Secret-Service-Provider gebaut, wenn `libsecret-1` verfügbar ist; `-DMAD_WITH_LIBSECRET=OFF` lässt ihn weg. Verfügbarkeit und jeder Vorgang sondieren `org.freedesktop.secrets`, ohne einen Provider automatisch zu starten, und tragen eine Frist. Nicht-interaktive Lesevorgänge entsperren keine Sammlung. `status`, `doctor` und `capabilities` melden den Verfügbarkeitsgrund des Providers (`no_session_bus`, `provider_absent`, `timeout`, `access_denied`, `cancelled` oder `libsecret_absent` für einen Build ohne den Provider); `credentials list`/`check` und geschützte Vorgänge melden `store_locked`, `ambiguous_item`, `invalid_envelope`, `secret_too_large` und dieselben Verfügbarkeitsgründe. Mehr als ein passender Eintrag ist `ambiguous_item`; Test, Prüfung oder Lookup schlagen dann fehl, statt einen auszuwählen.

Das native Profil zeichnet den normalisierten Endpunkt, seinen Transportmodus, Servernamen und Vertrauens-CA-Digest sowie eine Geheimnisversion auf; eine Bindung zeichnet den Speicherbereich, die Art, den kanonischen Pfad, den Quellenschlüssel und den erwarteten Endpunkt auf. Ein Zugangsdatum wird nur freigegeben, wenn der effektive Endpunkt noch zur Bindung und zum Profil passt. `sources show` gibt den Endpunkt-Fingerabdruck aus, und `--expect-endpoint` bei umgeleiteter Einmal-Eingabe verlangt diesen SHA-256-Digest. Der Digest ist eine Hilfe zum Vergleich; die geschützte Bindung ist die Autorität. Dieser Build verlangt für verwalteten Netzwerkzugriff die Prüfung von Zertifikatskette und Servername; MySQL und PostgreSQL erzwingen die angeforderte Richtlinie, FreeTDS gibt für nicht prüfbare verify-full/verify-ca E_UNSUPPORTED zurück, und es gibt kein stilles Downgrade. Netzwerkquellen verwenden standardmäßig verify-full.

Passwörter werden nie in argv akzeptiert. `--credentials USER:PASS` wurde mit dem Legacy-Dispatcher entfernt; verwenden Sie `--credentials-stdin`, `--password-stdin`, `--prompt`, `--store user` oder `--credential-map`. Der Windows-Build hat keine interaktive Eingabeaufforderung; verwenden Sie eine Service-Map oder Einmal-Eingabe. Linux verwendet den Secret Service der Sitzung, wenn es mit `libsecret-1` gebaut wurde (ein Build ohne ihn meldet `libsecret_absent`; eine Sitzung ohne Bus meldet `no_session_bus`); Service-Maps und Einmal-Eingabe funktionieren ohne Desktop-Sitzung. Sicherheits- und Genauigkeitsgarantien: eine Aktualisierung ist eine Transaktion mit Sperre, Schnappschuss, gestaffelter Veröffentlichung und dauerhaftem, validiertem Beleg; ein Fehler vor dem Commit stellt den vorherigen Stand wieder her, und ein Leser mischt keine Metadaten mit fremden Zeilen. Ein vorhandener, aber fehlerhafter oder inkonsistenter Beleg ist `E_GENERATION`; ein ganz fehlender Beleg ist nur als echter Cache aus der Auslieferungsära lesbar. Exakte Dezimalzahlen unterstützen 38 signifikante Stellen; nicht darstellbare Werte scheitern mit `E_UNREPRESENTABLE`; `AVG` liefert sechs Nachkommastellen. PostgreSQL-Zeitstempel behalten Bruchteile und Offsets. Ein verwaltetes Profil darf eine CA nennen; ihr SHA-256 ist Teil der Endpunktidentität des Profils, daher muss dieselbe CA vorgelegt werden, wenn das Profil verwendet wird, sonst schlägt der Endpunktvergleich geschlossen fehl. Eine portable Quelle, die eine CA nennt, die die Bindung nicht autorisiert hat, ist ein `endpoint_mismatch`, keine Vertrauenserweiterung. Service-Maps werden einmal geöffnet und auf Symlink, zusätzlichen Hardlink, Besitzer, private Rechte, Größe und Windows-Reparse/DACL geprüft.

### 3.5 Zeilen im Terminal

```
$ mad result report.mad --format csv --out rows.csv
$ mad run balance.madql --format ndjson
$ mad run balance.madql --columns total,amount --limit 2
$ mad result report.mad --vertical --limit 1
```

| Format | Schreibt | Zeilen |
|---|---|---|
| `table` | ausgerichtete Terminaltabelle; numerische Spalten rechtsbündig | standardmäßig die ersten 25 |
| `text` | dasselbe Layout ohne ANSI-Farbe | standardmäßig die ersten 25 |
| `csv` | RFC 4180, Kopfzeile aus den Ausgabeschlüsseln, NULL als leer | jede Zeile in der Seite |
| `json` | typisiertes Ergebnisobjekt: columns, rows, rowCount, returned, truncated | jede Zeile in der Seite |
| `ndjson` | Schema-, Zeilen- und End-Datensätze | jede Zeile in der Seite |

Die Formate Tabelle und Text fragen das Terminal nie nach seiner Größe: die Standardbreite ist 120 Zellen, und `--width` setzt eine andere. Zellen werden in Anzeigezellen gemessen, sodass CJK, kombinierende Zeichen und Emoji ausgerichtet bleiben; eine zu breite Zelle wird an einer Graphemgrenze mit einer Ellipse abgeschnitten. NULL ist die Markierung `NULL`, eine leere Zeichenkette ist `""`, und null und falsch sind `0` und `false`. Eine Tabellen- oder Textseite zeigt 25 Zeilen, sofern `--limit` nichts anderes sagt; ein ausdrückliches `--limit 0` zeigt nur Spalten. Die Schlusszeile meldet die Summe und ob Zeilen gezeigt wurden oder verfügbar sind. `--vertical` schreibt einen `key: value`-Block pro Datensatz.

CSV, JSON und NDJSON sind Datenformate: sie tragen jede Zeile in der Ergebnisseite und ihre Werte sind invariant (exakte Dezimalzahlen und unsichere Ganzzahlen als Strings, Binäres als base64, Zeitpunkte als RFC 3339, NULL als null). Eine Integer-Spalte deklariert `encoding: "number"`, aber ein Wert außerhalb des exakten JSON-Ganzzahlbereichs wird dennoch als String ausgegeben. `--format json` schreibt das nackte Ergebnisobjekt; `--json` schreibt den Kommando-Umschlag. Bei `run` und `result` ist die Kombination von `--json` mit einem Nicht-JSON-`--format` ein Nutzungsfehler; `export --json` schreibt den Umschlag nur, wenn das Artefakt sein eigenes `--out` hat. Die Ausgabe ist UTF-8, nie farbig, außer `--color always` ist angegeben, und identisch, wenn sie durch eine Pipe läuft.

### 3.6 JSON-Umschlag und Exit-Codes

Mit `--json` schreibt ein Kommando ein Objekt und ein LF nach stdout. Diagnosen bleiben auf stderr. Ein Erfolgsumschlag verschmilzt den Körper des Kommandos:

```
{"ok":true,"command":"validate","commandContractVersion":2,"valid":true,"diagnostics":[],"warnings":[]}
```

Ein Fehler behält denselben Umschlag und fügt einen typisierten Fehler hinzu:

```
{"ok":false,"command":"check","commandContractVersion":2,"error":{"code":"E_SOURCE","phase":"check","message":"The source 'billing' has no binding.","retryable":false,"span":{"startByte":9,"endByte":16}}}
```

`version --json` ist das eine Kommando, dessen JSON kein `ok`-Umschlag ist: es behält sein ausgeliefertes Identitätsobjekt und gewinnt die Stage-1-Mitglieder additiv. Fehlerobjekte können `reason`, `phase`, `messageId`, `arguments`, `queryId`, `source`, `field` und einen nullbasierten, endexklusiven UTF-8-`span` tragen, wenn das Kommando sie kennt. Kommandonamen, Codes, Schlüssel und Exit-Status sind stabil; die menschliche Meldung darf sich ändern.

| Exit | Bedeutung |
|---|---|
| 0 | Erfolg, einschließlich eines Ergebnisses mit null Zeilen |
| 1 | Nutzungs- oder Aufruffehler |
| 2 | Nicht lesbares Programm, Bindungsdatei oder Dokument |
| 3 | Reserviert für die Methodensemantik von `serve`; von einem Einmal-Prozess nicht verwendet |
| 4 | Fehler bei Quelle, Zugangsdaten, Abfrage, Grenzwert, Timeout, fehlendem Ergebnis, veralteter Generation oder Generations-Pin |
| 5 | Ausgabe-, Export- oder Schreibfehler |
| 6 | Validierungsfehler, nicht unterstützte Semantik oder Bindungskonflikt |
| 7 | Konflikt, einschließlich eines vorhandenen Ziels mit `--no-clobber` |
| 8 | Verweigert |
| 9 | Interner Fehler |
| 130 | Abgebrochen (einschließlich SIGINT) |

Jeder Aufruf, einschließlich der sieben ausgelieferten Berichtsverben, meldet diese Exit-Status; es gibt kein zweites Vokabular.

### 3.7 Exportformate und `write`

`mad export` aktualisiert das Dokument, außer `--cached` oder `--generation` wählt das veröffentlichte Ergebnis. Für ein modernes MADQL-Dokument akzeptiert der Live-Aktualisierungspfad `--param NAME=JSON` und `--params FILE`; `--cached`/`--generation`-Lesezugriffe prüfen die Parameteridentität des Belegs und lehnen eine Abweichung ab, statt eine andere Parametermenge wiederzuverwenden. Vor dieser Aktualisierung löst es das Format auf, prüft Verfügbarkeit und erforderliche Optionen, lehnt ein Ziel ab, das das Dokument, ein Verzeichnis oder eine Festverknüpfung auf das Dokument ist, erstellt das übergeordnete Verzeichnis und prüft, dass es eine Datei aufnimmt. Ein Zielfehler lässt daher die vorherige Generation unberührt. Es schreibt dann über das Exporter-Register (§5.3): jedes Format ist eine bei `MADReportExporterRegistry` registrierte Klasse, und der Nutzungstext nennt, was der Build hat.

**Eignung für direkten Ergebnisexport.** `mad export --cached`/`--generation`, `mad result` und `serve export` aktualisieren nie implizit. Ein Bericht, der nie erfolgreich ausgeführt wurde, hat kein exportierbares Ergebnis: Diese direkten Exporte lehnen mit `E_NO_RESULT` (`reason: not_refreshed`; `serve` antwortet mit Exit-Code 5, `reason: "not_refreshed"` und umsetzbarer Aktualisierungsanleitung) ab, bevor eine Nutzlast erzeugt oder ein Ziel ersetzt wird. Eine erfolgreiche Ausführung mit null Zeilen ist ein gültiges Ergebnis und wird normal mit ihren projizierten Spalten, Kopfzeilen, leerer Darstellung und passendem Layout exportiert. Ein Nicht-Wurzelknoten ohne aufbewahrtes Ergebnis lehnt mit `E_NO_RESULT` ab (`serve` mit `reason` `node_not_refreshed`); ein Format, das keinen bestimmten Knoten exportieren kann (`json-report`), behält die Knotenbeschränkung (`serve` mit `reason` `node_unsupported`) vor jeder Prüfung auf ein fehlendes Ergebnis. Diese direkten Exporte verbinden sich nicht mit Quellen und fordern keine Zugangsdaten an. `mad export` ohne `--cached`/`--generation` aktualisiert weiterhin zuerst, ebenso der Export des nativen Viewers, wo die Anwendung ausdrücklich aktualisiert.

| Format | Schreibt | Wo es läuft |
|---|---|---|
| `pdf` | den gerenderten Bericht (Seiten, gezeichnet) | Apple: Core Graphics; Linux und Windows: Cairo und FreeType; sagt, warum nicht, wenn der Writer fehlt |
| `html` | den gerenderten Bericht als eine HTML-Datei, ein Seitenkasten pro Seite, aus einem Browser gedruckt | jede Plattform |
| `html-flow` | den gerenderten Bericht als umbrechbares HTML, eine Tabelle pro Abschnitt | jede Plattform |
| `text` | die Zeilen als Tabelle fester Breite | jede Plattform |
| `csv` | die Zeilen als RFC-4180-CSV | jede Plattform |
| `json` | das Schema und die Zeilen als JSON | jede Plattform |
| `json-report` | `json` plus die Abschnitte des gerenderten Berichts | jede Plattform |

`--out` ist für die Foundation-Formate optional -- fehlt es oder ist es `-`, wird die Standardausgabe geschrieben -- und für `pdf` erforderlich. Die Foundation-Formate schreiben für dasselbe Dokument auf Apple, Linux und Windows dieselben Bytes (`Linux/README.md`; die Exporte der Plattformen des London-Fixtures sind per Digest gleich).

**Die definierte Reihenfolge.** Die Gruppenreihenfolge des Exports ist Teil dieses Vertrags, also ist sie eine definierte Reihenfolge, nicht die der Plattform: Textschlüssel vergleichen ohne Rücksicht auf Groß-/Kleinschreibung und dann nach Codepunktreihenfolge über die UTF-8-Bytes. Die Case-Fold ist die einfache (eins-zu-eins) Case-Fold von Unicode 17.0.0, gehalten als eingecheckte Tabelle (`MADStringOrderingTable` in `MADFoundation/Source/NSString+Comparison.m`, erzeugt aus den Status-C/S-Einträgen der `CaseFolding.txt` des UCD) -- ASCII und jedes Unicode-Paar, das die Tabelle abbildet, folden; alles andere, einschließlich diakritischer Zeichen, vergleicht als eigener Codepunkt. Weil die Fold jeden Buchstaben in den Kleinbuchstabenbereich schickt, der jedem ASCII-Satzzeichenbyte folgt, sortiert ein satzzeichenführender Schlüssel (`[1997] Black Light Syndrome`) vor einem wortführenden (`Core`) -- dieselbe Stelle, an die SQLites `NOCASE` ihn setzt. UTF-8 bewahrt die Codepunktreihenfolge, also ist der Bytevergleich der Codepunktvergleich. Ein Comparator (`-[NSString mad_orderedCompare:]` und sein C-Kern `MADStringOrderedCompareUTF8`) treibt alle drei Stellen: die Kollation `LSASC` des Caches, die Sortierdeskriptoren im Speicher (`MADDataTypeSelectorForSorting`) und den Gruppengrenzenvergleich des Berichtsformatierers. Die Reihenfolge ist deterministisch über Plattformen, OS-Releases und Locales hinweg; sie änderte sich am 2026-10-25 von der lokalisierten Reihenfolge, also sind Exporte vor diesem Datum nicht gleich den Exporten danach.

**`json-report`** ist dasselbe Schema mit dem gerenderten Bericht als Mitglied `report`: Seiten, die Abschnitte jeder Seite in Zeichenreihenfolge (Typ, Gruppenebene, Sichtbarkeit), die Zeilen jedes Abschnitts und Art, Rahmen und aufgelösten Text jedes Elements jeder Zeile. Es ist das, was Tests und ein Renderer lesen, und es ist die eigene Struktur des Renderers -- der Seitendurchlauf mit nichts Gezeichnetem --, also kann es nicht von dem abweichen, was ein PDF zeigt. Der Rahmen ist, wo die Zeile **auf der Seite** sitzt (der Rahmen des Elements, versetzt um seinen Abschnitt), was ein Renderer oder ein Browser braucht. Die Render-Hälfte wird jetzt unter Linux und Windows kompiliert, also läuft dieses Format auf allen drei Plattformen.

**`html`** ist das seitenförmige Artefakt, das ein Browser druckt: ein CSS-Seitenkasten pro durchlaufener Seite, jedes Element absolut an seinem Rahmen positioniert, sein aufgelöster Text in Font, Größe, Gewicht, Neigung, Dekoration und Ausrichtung des Elements selbst. Die Zeilenumbruchregel ist die des Renderers (`NSLineBreakByTruncatingTail` -> `white-space: pre; overflow: hidden; text-overflow: ellipsis`). Es ist eine UTF-8-Datei mit einem eingebetteten Style-Block und ohne Skript. **`html-flow`** ist derselbe Bericht ohne die Seiten: ein `<section>` pro Berichtsabschnitt, eine `<table>` pro Abschnitt, ein `<td>` pro Element, Seitenzubehör einmal ausgegeben und eine generierte Klasse pro eigenständigem Elementstil. Es ist eine Leseansicht; `json` ist der Datenvertrag. Keines trägt Farben (die Farbspalten des Speichers haben heute auf keiner Plattform einen Leser) oder unter Linux und Windows Bilder (der Apple-Pfad zeichnet sie aus `UIImage`; ein headless Export platziert den leeren Kasten).

Das Rendern nach PDF geht auf Apple über `MADPrintPageRenderer`; der Share-Sheet-Wrapper `MADActivityItemProviderPdf` ist sein anderer Aufrufer, und `MADActivityItemProviderDelegate.h` ist das Protokoll, mit dem er spricht. Alle drei leben im Framework `MAD` statt in der App. Der headless Writer ist `MADReportExporterPDFCairo`, der dieselben durchlaufenen Seiten mit Cairo und FreeType aus den gebündelten Liberation-Schnitten zeichnet.

**Exakte Werte (`--exact`).** `mad export --format json|json-report --exact` schreibt den additiven Vertrag `mad.report/2`: jede Spalte deklariert ein `encoding` (`decimal-string`, `integer`, `number`, `boolean`, `base64`, `string`); exakte Dezimalwerte sind kanonische invariante Zeichenketten mit deklariertem Maßstab; Ganzzahlen außerhalb von ±9007199254740991 (der zusammenhängende sichere Ganzzahlbereich: ±2^53 ist einzeln exakt, liegt aber außerhalb und wird daher ebenfalls in Anführungszeichen gesetzt; die vorzeichenbehafteten 64-Bit-Grenzen sind eingeschlossen) sind kanonische Zeichenketten, sichere Ganzzahlen bleiben JSON-Zahlen; Binärdaten sind Base64 (leerer Blob `""`, SQL NULL `null`); Wahrheitswerte sind JSON-Boolesche Werte; und Text wird nie als Zahl umgedeutet. Formate ohne exakte Unterstützung werden vor dem Schreiben mit `E_UNSUPPORTED` abgelehnt. Ohne `--exact` bleiben die bisherigen `mad.report/1`-Bytes unverändert, sodass bestehende Konsumenten weiter funktionieren. `mad serve` verhandelt dieselben exakten Werte über die Fähigkeit `exact-values`; `node-result` und `export` akzeptieren ein optionales boolesches `exact`, und ein exaktes Knotenergebnis ergänzt `valueEncoding: "exact"` sowie `encoding` je Spalte.

### 3.7.1 `mad write <doc.mad> --out <copy.mad>`

Schreibt das Dokument als `.mad` aus -- eine *Kopie*: das Verzeichnis mit den Innereien, in das das Dokument gelesen wurde, erneut archiviert mit dem v1-Header. Es bearbeitet nicht das gelesene Dokument, und die CLI entwirft weiterhin keine Dokumente (§1); wofür dieses Verb da ist, ist die Byte-Identitätsanforderung -- dasselbe auf zwei Plattformen geschriebene Dokument muss dieselbe Datei sein -- und das Round-Trip-Fixture von §6.1, das einen Writer braucht, den ein Skript ausführen kann.

```
$ mad write London.portable.mad --out copy.mad --reproducible
wrote /tmp/copy.mad (16261 bytes, reproducible)
```

`--reproducible` legt fest, was die Uhr und das Dateisystem sonst ins Archiv stempeln würden: eine feste Änderungszeit (2001-01-12T00:00:00Z, derselbe Zeitpunkt, auf den der PDF-Export seine Daten festlegt), Besitzer und Gruppe 0 und einen sortierten Mitgliederdurchlauf (`MADArchiveManager.reproducible`). Ohne dies wird ein gewöhnliches Speichern geschrieben, mit den echten Metadaten der Mitglieder. Das Dokument wird auf beiden Plattformen headless geöffnet (`MADHeadlessDocument`), also laufen die beiden Seiten des Vergleichs denselben Writer, und dasselbe Dokument schreibt dort dieselben Bytes (16.261 Bytes beim London-Fixture, `Linux/README.md`).

### 3.8 Lokalisierung

Die CLI liefert eine Meldungsregistratur, `CLI/Resources/Messages.json`, mit einer ID, englischem Text, Übersetzerhinweis und sprachspezifischen Varianten für jede katalogisierte menschengerichtete Zeichenkette. Diagnosedetails ohne Katalogeintrag fallen auf Englisch zurück; Maschinen erkennen sie anhand des stabilen Fehlercodes und der `messageId`. `--locale` schlägt `MAD_LOCALE`, das schlägt die Plattformpräferenz, dann `en`; ein exakter Tag fällt nur auf einen unterstützten Eltern-Tag zurück. Ein Katalog wird aus `MAD_CLI_MESSAGES`, dem `Resources`-Verzeichnis der ausführbaren Datei, `../share/mad/messages` oder dem Build-Baum geladen, und der englische Registraturtext ist der letzte Rückfall. Ein ausdrücklich nicht unterstützter Tag scheitert vor der Arbeit. `locales list` meldet, was installiert ist. Berichtspräsentationsflags (`--report-locale`, `--labels`, `--time-zone`) wählen die Berichtssprache, einen geprüften Labelkatalog und die Darstellungszeitzone; `export` wendet sie auf die festgeschriebene Generation an, die es rendert.

### 3.9 Ein Dispatcher und `serve`

Jedes Kommando, einschließlich der sieben ausgelieferten Berichtsverben, wird vom selben Register geparst und validiert. Es gibt keine Erkennung der Aufrufsform, keinen zweiten Parser, keinen Legacy-Ausgabepfad und keine kompatibilitätsspezifische Zugangsdaten- oder Transportregel. `mad refresh DOC`, `mad refresh DOC --json`, ein Alias und die Schreibweise eines Skripts erreichen alle dieselbe Operation, dieselbe Validierung und dieselbe Zugangsdaten- und Transportrichtlinie; nur die Präsentation unterscheidet sich. Die entfernten Legacy-Schreibweisen und ihre Ersetzungen sind in der Migrationstabelle im internen Stage-1.2-Entwurfsdatensatz des Repositories aufgeführt.

`version --json` behält sein ausgeliefertes Identitätsobjekt und gewinnt Mitglieder. `serve` ist ein gewöhnliches Registerkommando: Es liest eine JSON-Anfrage pro Zeile und schreibt eine Antwort pro Zeile, und es ist die Prozessgrenze, die die Windows-WPF-Shell verwendet. Es besitzt die Standardausgabe für seinen gesamten Lauf, daher ist `--json` ein Nutzungsfehler. Seine Anfragen `open` und `refresh` akzeptieren optional `transport`, `serverName`, `trust` und `ca`; wenn angegeben, gilt die Richtlinie für jede Netzwerkquelle der Sitzung, und ein Dokument, das sie nicht erzwingen kann, wird zurückgewiesen. Ohne eine solche Angabe gilt der dokumentierte Standard des Treibers (prefer), und die native App besitzt die Wahl; die Einmal-Oberfläche `refresh`/`export` verwendet standardmäßig `verify-full`. Es ist in [der Windows-Build-Aufzeichnung](build/windows.html) §6d dokumentiert.

### 3.10 Verfassen, Bearbeiten und Zusammensetzen

```
$ mad create report.mad --driver sqlite3 --file data.sqlite3
$ mad create empty.mad --empty
$ mad madql save program.madql --out report.mad --bindings sources.json
$ mad madql emit report.mad
$ mad layout init report.mad --style table --out layout.json
$ mad layout check layout.json --against report.mad --json
$ mad layout apply layout.json --against report.mad --out edited.mad --if-match SHA256
$ mad layout preview report.mad --fixture rows.json --out preview.html
$ mad sources capture --bindings sources.json --source report --out catalog.json
$ mad sources compare report.mad --source report --bindings sources.json --snapshot catalog.json --out plan.json
$ mad sources check plan.json --against report.mad --bindings sources.json --snapshot catalog.json
$ mad sources apply plan.json --against report.mad --bindings sources.json --snapshot catalog.json --out migrated.mad
$ mad labels extract report.mad --report-locale de-DE --out labels.json
$ mad labels check labels.json --against report.mad --strict
$ mad compose init --input invoices=invoices.mad --input customers=customers.mad --out composition.json
$ mad compose build composition.json --out composed.mad
$ mad diff before.mad after.mad --scope all --exit-code
```

- `create` schreibt ein leeres Dokument oder eines, dessen Schema von einer laufenden Quelle erfasst wird; `--empty` überspringt die Erfassung.
- `madql save` schreibt ein geprüftes MADQL-Programm in ein neues Dokument mit Quellen, Schema, einem generierten Tabellenlayout und der gespeicherten Definition. Ein modernes Kandidat-2-Programm wird als Revision-5-Dokument persistiert (Container 1.1 mit `madql-definition` und `query-composition`) mit dem normalisierten relationalen Baum, kanonischem Text/Digest und stabilen Abfrage-/Feld-Brückenzeilen; `madql emit` regeneriert und gibt kanonischen Text aus dieser Struktur aus; `madql apply` wendet ein kompatibles Programm auf ein vorhandenes Revision-5-Dokument an, ordnet Ausgaben nach semantischer Identität zu, sodass Aliase und Projektionsumordnung Feld-/Layoutbindungen erhalten, wendet Prädikat-/Join-/Sortierungsänderungen an und lehnt Quellsymbol-, Struktur-, mehrdeutige Treffer-, entfernte referenzierte Ausgabe- oder inkompatible Typ-/Skalenänderungen vor dem Schreiben ab. Formelelemente behalten ihre Beschriftungen, Metadaten und Token-Schreibweise: Verweise auf umbenannte Ausgaben werden aus den ursprünglichen Formel-Token gegen den Bereich der Abfrage oder des Layouts aufgelöst, dem das Formelelement gehört, und gleichzeitig ersetzt, einschließlich wiederholter, qualifizierter sowie gequoteter/escapter Verweise in eckigen Klammern, geschweiften Klammern und Dollar-geschweifter Form; Literale und Kommentare bleiben unberührt. Formelsyntax oder ein Verweis, der nicht sicher gebunden werden kann, wird vor der Veröffentlichung mit `E_UNSUPPORTED` und der ID des betroffenen Formelelements abgelehnt, und eine Umbenennung, die in der Token-Form des Verweises nicht dargestellt werden kann, wird mit `formula_rewrite_unrepresentable` abgelehnt. Formelelemente bleiben nur für emit bestimmt und werden von diesem Build weder ausgewertet noch gerendert. Ein altes `MADQL 1;`-Programm behält das Verhalten des Bearbeitungsprofils für vorhandene Dokumente: Es ersetzt Prädikate und eine Sortierung unter Erhalt der Identitäten, lehnt nicht darstellbare Formen mit `E_UNREPRESENTABLE`, strukturelle Änderungen mit `E_UNSUPPORTED` und unbekannte Verweise mit `E_BINDING` ab, jeweils bevor eine Ausgabe geschrieben wird.
- `layout emit|init` schreibt das versionierte Layoutmodell; `layout check` prüft ein Modell gegen das Dokument; `layout apply` ersetzt das Layout; `layout verify` durchläuft eine Veröffentlichung und meldet Elemente außerhalb der Seite oder leere Elemente; für ein parametriertes Revision-5-Dokument akzeptiert es `--param NAME=JSON` und `--params FILE` und prüft die Parameteridentität des Belegs unter der Veröffentlichungssperre; `layout kinds` listet Elementarten und die Arten, die das Verfassen bearbeiten kann; `layout preview` stellt typisierte synthetische Zeilen ohne Quellverbindung in einer markierten HTML-Vorschau dar.
- `sources capture` zeichnet den laufenden Katalog in einem versionierten Snapshot auf; `sources compare` schreibt einen prüfbaren Änderungsplan; `sources check` prüft den Plan offline; `sources apply` bindet umbenannte Tabellen und Felder in einem neuen Dokument neu.
- `labels extract` sammelt geeigneten Text statischer Labels und Label-Links mit stabilen Elementidentitäten; `labels check` prüft einen Übersetzungskatalog; `--strict` behandelt eine fehlende Übersetzung als Fehler.
- `compose init` schreibt ein Manifest mit Kandidatenschlüsseln für jede Eingabe; `compose check` prüft Importe, Verknüpfungen, Typen und Ausgaben; `compose build` importiert gespeicherte Dokumente und schreibt ein zusammengesetztes Dokument offline.
- `diff` vergleicht zwei Dokumente nach Bedeutung und ignoriert Kennungen und Zeitstempel; `--scope` beschränkt den Vergleich auf `query`, `layout` oder `sources`; `--exit-code` beendet mit 10, wenn sie abweichen.

**Moderne Persistenz ist verlustfrei oder lehnt ab.** Für ein modernes Kandidat-2-Programm speichert `madql save` die unterstützte Definition als Revision 5 und `madql apply` erhält Ausgabeidentität und Layout; eine Programmform, die das Revision-5-Schema nicht exakt darstellen kann, wird mit einer codierten Diagnose (`E_UNREPRESENTABLE`/`E_UNSUPPORTED`) abgelehnt und keine Ausgabe geschrieben. Alte `MADQL 1;`-Programme verwenden das engere Bearbeitungsprofil: Ein Blatt liest eine Tabelle und projiziert jedes erfasste Feld einmal, eine zusammensetzende Abfrage verknüpft gespeicherte Abfragen per Gleichheit, Aggregate/`GROUP BY`/mehrere Sortierungen/Blätter mit mehreren Tabellen/Blatt-Ausgabealiasse werden abgelehnt, gespeicherte `NATURAL`/`CROSS`-Verknüpfungen werden abgelehnt, und `apply` ersetzt Prädikate und eine Sortierung unter Erhalt der Identitäten. Ein abgelehntes Kommando schreibt keine Teil-Datei, und ein `emit`/`apply` ohne Änderung ändert nichts.

**Das Eingabedokument wird niemals an Ort und Stelle bearbeitet.** Jedes verfassende Kommando, das ein Dokument ändert, schreibt eine neue Datei; `--if-match` fixiert den erwarteten Eingabe-Digest, und ein veralteter Plan oder eine gleichzeitig geänderte Eingabe schlägt als `E_CONFLICT` vor der Ausgabe fehl. Austauschdateien sind strikt versioniertes JSON: doppelte Schlüssel, nachfolgende Daten, ein BOM und unbekannte Felder werden abgelehnt.

**Layoutmodell Version 2.** `mad layout emit` schreibt Version 2, in der jedes Element ein optionales `numericFormat`-Objekt `{enabled, decimalCount (0–38), locale?}` oder `null` trägt. `layout check` und `layout apply` akzeptieren die Versionen 1 und 2; ein explizites Objekt setzt das Format, `null` setzt es zurück, und ein ausgelassenes Mitglied einer älteren Version-1-Nutzlast bewahrt das gespeicherte Format des vorhandenen Elements. Unbekannte Versionen oder Mitglieder werden abgelehnt, bevor eine Ausgabe geschrieben wird. Die Zahlenformatierung ändert nur die gerenderte Darstellung; Rohergebnis, CSV-Export, Sortierung und Gruppenmitgliedschaft bleiben unverändert.

### 3.11 Wiederherstellung und die Arbeitssitzung

Die macOS-App und der `serve`-Prozess halten ungespeicherte Arbeit in einer dauerhaften Wiederherstellungssitzung, die der Bearbeitungssitzung gehört, nicht dem gespeicherten Dokument. Ein Prüfpunkt wird nach fünf Sekunden untätiger Bearbeitung oder alle sechzig Sekunden fortlaufender Bearbeitung geschrieben; die letzten zwei Prüfpunkte werden innerhalb eines Budgets von 64 MiB behalten. Automatisches Speichern in die Originaldatei ist standardmäßig aus und eine separate, ausdrücklich aktivierte Einstellung im Datei-Menü für benannte, beschreibbare Dokumente; ansonsten ist Speichern ausdrücklich, und die Wiederherstellung überschreibt niemals die gespeicherte Datei: Nach einem unerwarteten Ende bietet die App Wiederherstellen, Verwerfen oder Später entscheiden an, und das Übernehmen eines Prüfpunkts markiert das Dokument als geändert, statt es zu speichern.

Eine Sitzung trägt einen Eigentümer-Lease (Prozess, Host, Aktualisierungszeit und ein Eigentümer-Token pro Handle), sodass eine Auflistung einen aktiven Bearbeiter von einer verwaisten Sitzung unterscheiden kann. Auf diesem Host ist ein noch existierender Prozess der aktive Eigentümer, unabhängig vom Alter des Leases oder vom Ruhezustand des Rechners; nur ein beendeter Prozess gilt als aufgegeben. Ein Prüfpunkt wird vor dem Festschreiben als wieder öffnbares MAD-Archiv validiert, und seine Dateireihenfolge wird vom Speicher vergeben, nicht von einem prozesslokalen Bearbeitungszähler übernommen. Das Wiederherstellen eines Prüfpunkts beginnt eine eigene Arbeitssitzung; die Quellsitzung bleibt erhalten, bis der Ersatz-Prüfpunkt dauerhaft ist, und wird dann atomar aus der beanspruchbaren Menge entfernt. Beschädigte Metadaten werden aus dem neuesten gültigen Prüfpunkt wiederhergestellt, und ein älterer gültiger Prüfpunkt überlebt einen beschädigten neuesten. Beanspruchen und Verwerfen werden unter der Sitzungssperre serialisiert: Ein Verwerfen schreibt einen Tombstone, bevor das Verzeichnis entfernt wird, sodass ein konkurrierender Beanspruchender entweder eine aktive Sitzung gewinnt oder abgelehnt wird, niemals beides. `serve` macht den Lebenszyklus über `recovery-list`, `recovery-checkpoint`, `recovery-recover`, `recovery-adopt`, `recovery-discard` und `recovery-close` verfügbar, und `document-info` meldet die Sitzung, ihre Revision, ihre dauerhafte Sequenz, ihre Quellherkunft und jeden Fehler. Ein ausdrückliches Speichern beendet die Sitzung, die es ablöst, und beginnt eine saubere Sitzung, die der neuen Datei folgt. `MAD_RECOVERY_DIR` isoliert den Speicher für Tests und Einbetter; der Standard ist der Anwendungsspeicher des Benutzers, niemals ein löschbarer Cache.

### 3.12 Aktuelle Grenzen

- Modernes Revision-5-Dokument-Authoring deckt die unterstützten Kandidat-2-Formen ab (einschließlich `WITH`/verschachtelter Abfragen, Ausdrücke, Joins, Gruppierung, Aggregate, Berichtsgruppenschlüssel, Sortierung und typisierte Parameter) und lehnt nicht unterstützte Formen ab, statt sie zu nähern. Altes `MADQL 1;`-Authoring bleibt auf das schmale Bearbeitungsprofil beschränkt: Aggregate, `GROUP BY`, mehrere Sortierungen, Blätter mit mehreren Tabellen und Blatt-Ausgabealiasse werden abgelehnt. `madql apply` kann Quellsymbole, Abfrageblöcke, `WITH`-Definitionen oder abgeleitete Relationen nicht hinzufügen, entfernen, umordnen oder neu binden; es lehnt das Entfernen einer layoutreferenzierten Ausgabe oder die Änderung ihrer Art/Skala mit den abhängigen Element-/Gruppen-/Formelkennungen ab und aktualisiert Formelquellverweise anhand der ursprünglichen Token in ihrem jeweils zugehörigen Abfragebereich. `layout apply` bearbeitet Abschnitte, Elemente, Stile und Gruppen; Formel-, Diagramm- und Label-Link-Elemente werden ausgegeben und geprüft (ihre Struktur wird nicht bearbeitet; Formelquellverweise folgen Ausgabealiasen), und Formeln bleiben nur für emit bestimmt, ohne Auswertung oder Rendern. `sources apply` bindet Schemafelder, Joins, Prädikate, Gruppen, Aggregate, Labels, Barcodes, zusammengesetzte Projektionen und Formelquell-Token neu, die sich eindeutig über die typisierte Abfragefeld-Identität auflösen; Label-Links besitzen keine typisierte Feldbindung und werden mit einer Hinweiswarnung unverändert beibehalten. Veraltete Pläne, nicht unterstützte Ausdrücke, mehrdeutige oder ins Leere zeigende Verweise und das Verwerfen referenzierter Felder werden vor jeder Ausgabe abgelehnt.
- Die SQLite-Cache-Materialisierung ist exakt oder scheitert: Nicht endliche Gleitkommawerte, negative Null in typisierten Gleitkommaspalten (SQLite-`REAL`/`NUMERIC`-Affinität bewahrt ihr Vorzeichen nicht), nicht ganzzahlige oder außerhalb des Bereichs liegende Ganzzahlen einschließlich vorzeichenlosem Überlauf, fehlerhafte oder außerhalb des Bereichs liegende exakte Dezimalzahlen, nicht als UTF-8 codierbarer Text und Blobs jenseits des SQLite-Byte-Limits werden vor dem Binden mit `E_UNREPRESENTABLE` abgelehnt. Leerer Text, Text mit eingebettetem NUL, 0-Byte-Blobs und SQL `NULL` bleiben unterscheidbar. Eine Aktualisierung, die nach bereits gelesenen Zeilen scheitert, meldet `published: false` und lässt die vorherige Veröffentlichung und ihren Beleg intakt.
- Keine Jobs, interaktive Shell oder Agent-Host: `job check|run|status|retry`, `shell` und `mcp` sind nicht implementiert.
- Laufzeitparameter: eigenständige `mad run|check|plan` und `mad result`/`mad refresh`/`mad export` für moderne Revision-5-MADQL-Dokumente binden deklarierte typisierte Parameter aus `--param NAME=JSON` und `--params FILE`; Werte werden vor Zugangsdaten, Verbindungen, Veröffentlichung oder Artefakterstellung validiert und nie in `.mad`, Caches, Belegen oder Logs gespeichert. Eine parametrierte Generation verwendet Beleg-Version 2 mit Deklarations-Digest und schlüsselgebundenem Wert-Fingerabdruck; geänderte Werte erfordern eine neue Aktualisierung, und gecachte Lesezugriffe/Exporte scheitern geschlossen bei Identitätsabweichung. Alte `MADQL 1;`-Dokumente haben keine Parameterdeklarationen, und das alte `check --for-save` lehnt `--param`/`--params` mit `E_UNSUPPORTED` ab; die Parameteroptionen gelten nur für moderne Revision-5-MADQL-Dokumente.
- SQLite-deklarierte Typen: Der Alt-Schemaimport bildet `DATE`, `DATETIME`, `TIME`, `TIMESTAMP`, `MONEY` und `NUMERIC`/`DECIMAL` ohne den Marker `MAD_DECIMAL` auf `MADDataTypeNumber` ab (die deklarierte Skala bleibt erhalten, wenn vorhanden); datumartige Literale auf solchen Number-Spalten werden abgelehnt, statt als Arithmetik ausgewertet zu werden. Ausdrückliche typisierte zeitliche/Währungs-Semantik erfordert eine separate versionierte Migration.
- Der iOS-Simulator-Entwicklungsbuild (`CLI/build.sh`) verwendet `MADocument`, das weder eine Transportrichtlinie noch einen isolierten Sitzungs-Cache installieren kann; eine Netzwerkdokument-Aktualisierung liefert dort `E_UNSUPPORTED`, und `serve` kann ein In-Memory-App-Dokument mit ungespeicherten Änderungen nicht speichern. Die native macOS-CLI und die headless Linux/Windows-Engine verwenden `MADHeadlessDocument` und erzwingen die Richtlinie.
- SQL Server kann mit FreeTDS weder Verschlüsselung verlangen noch Zertifikatskette oder Servername prüfen; verwaltetes require, verify-full und verify-ca liefern E_UNSUPPORTED. MySQL verify-full lehnt außerdem Loopback-Namen ab, weil der mitgelieferte Client dort die Namensprüfung überspringt; verwenden Sie einen Nicht-Loopback-Namen mit einem vertrauenswürdigen Zertifikat.
- Ein Nicht-Wurzel-Knotenergebnis braucht den Generationsbeleg, den dieser Build schreibt; ohne einen ist nur der neueste Cache der Wurzel lesbar.
- Die Berichtspräsentation (`--report-locale`, `--labels`, `--time-zone`) wird beim Export angewandt; die Darstellungszeitzone akzeptiert derzeit nur UTC, und ein Labelkatalog muss der gegen das Dokument geprüfte sein.
- CLI-Hilfeüberschriften und Kommandozusammenfassungen sind übersetzt; einzelne Optionsbeschreibungen und nicht katalogisierte Diagnosen fallen auf Englisch zurück und warten auf muttersprachliche Prüfung.
- Eine Endpunktüberschreibung beim Refresh wird abgelehnt, wenn das Blatt seine Datenbankdefinition mit einem anderen Blatt teilt, weil das Umleiten dieser Zeile auch die Verbindung des Geschwisters umleiten würde, während dessen Bindung weiter den alten Endpunkt pinnt. MySQL kennt kein `FULL JOIN`; dieser Join wird abgelehnt statt emuliert.
- Ein ausdrückliches Speichern übernimmt eine vollständige Vorschau, wenn alle Identitäten nachweislich gleich sind (Definitions-Digest, Parameter-Deklarations-Digest, schlüsselgebundener Wert-Fingerabdruck und Quellidentitäten; siehe §9); eine begrenzte, überschriebene oder nach der Aktualisierung bearbeitete Vorschau wird nicht übernommen, und die nächste Aktualisierung unter der gespeicherten Definition veröffentlicht sie.

---

## 4. Was existieren muss, bevor die CLI gebaut werden kann

Der Datenpfad ist bereits nahezu frei von UIKit. Das ist gemessen, nicht geschätzt:

| Framework | Dateien mit UIKit-Import | Von der CLI benötigt |
|---|---|---|
| `MADDataStructures` | 0 / 37 | ja |
| `MADFileManager` | 0 / 31 | ja |
| `MADSqlite3` | 0 / 65 | ja |
| `MADMySQL` | 0 / 42 | ja |
| `MADTds` / `MADTdsClient` | 0 / 3, 0 / 9 | ja |
| `MADFoundation` | 4 / 66 | ja |
| `MADAPI` | 3 / 34 | teilweise |
| `MAD` | 28 / 464 | teilweise |

Vier Dateien in `MADFoundation` tragen die gesamte UIKit-Abhängigkeit des Basisframeworks:

| Datei | UIKit-Verwendung | Behandlung |
|---|---|---|
| `MADApplication.{h,m}` | ein `UIApplication`-Wrapper | enthalten; der AppDelegate gibt nil zurück und die UIKit-Nutzung ist geschützt |
| `MADURLFactory.m:32` | `UIScreen.mainScreen.scale > 1.0` | ein Aufruf; außerhalb von iOS 2.0 zurückgeben |
| `MADOperation.m:550-563` | `beginBackgroundTaskWithName:` | eine Funktion, geschützt durch `#if TARGET_OS_IPHONE` |

Der Autor hat die letzte bereits markiert (`MADOperation.m:21`): *„Wish I didn't have to import UIApplication here, but it's really the cleanest way.“* Für einen headless Build ist sie nicht der sauberste Weg, und sie ist die einzige Stelle im Basisframework, an der das gilt.

Die drei UIKit-Dateien von `MADAPI` sind Verbindungs-*View-Controller* und einfach nicht Teil eines headless Targets.

### 4.1 Der Refresh-Kern muss umziehen

Die eine substanzielle Arbeit ist diese. Die Refresh-Orchestrierung liegt **im App-Target, nicht in einem Framework**:

| Datei | Zeilen | UIKit-Symbole | Rolle |
|---|---|---|---|
| `MADDesigner/Source/MADOperationRefresh.m` | 131 | **0** | baut das SQL, führt es aus, schreibt den Cache |
| `MADDesigner/Source/MADOperationRefreshReload.m` | 196 | 3 | Neuladen auf der UI-Seite |
| `MADDesigner/Source/MADRefreshOperationReload.m` | 132 | 1 | Neuladen auf der UI-Seite |

`MADOperationRefresh.m` importiert nur `MADAPI`, `MADFoundation` und `MAD` und berührt kein UIKit. Es ist bereits das Refresh-Verb der CLI; es liegt nur im falschen Target. Es zieht ins Framework `MAD` um, und die beiden `Reload`-Operationen bleiben in der App zurück, was ihre Namen die ganze Zeit gesagt haben.

### 4.2 Das headless Target

Eine Buildkonfiguration von `MADFoundation`, `MADAPI` und `MAD`, die ohne UIKit kompiliert, plus das CLI-Target selbst. Mechanisch ist das `SUPPORTED_PLATFORMS` erweitert um `macosx`, die Bibliothekssuchpfade pro SDK aus `LIBRARIES.md` §6 und die drei Dateiausschlüsse oben.

**Erledigt unter Linux, 2026-10-16** (`MAD_LINUX.md` §9 Phase D), und so erledigt: das headless Target sind die zwölf Frameworks, die `Linux/CMakeLists.txt` gegen GNUstep kompiliert, und die CLI ist ein Target daneben. Das Stück, das §4.1 dem Framework `MAD` zuwies -- die Refresh-Kette --, ist dorthin umgezogen, und das Stück, das er nicht vorhersah -- `MADocument`, ein `UIDocument`, auf dem `MADCLIDocument` aufbaute --, wird beantwortet durch `MADHeadlessDocument` hinter `MADDocumentDataProtocol`: dieselbe Datenhälfte, ohne Dokumentlebenszyklus und ohne etwas zu rendern. `inspect`, `schema`, `query` und `refresh` sind auf jeder Plattform dieselben Quellen; `export` ist überall auf der Naht. Das native macOS-Target wurde mit Stage 1 ausgeliefert: `./Mac/build.sh --cli` baut `Mac/build/mad-cli/mad` aus denselben Quellen, gelinkt gegen die zwölf `macosx`-Frameworks, und das App-Bundle trägt dieselbe Binärdatei unter `MAD Designer.app/Contents/MacOS/mad`.

---

## 5. Design

### 5.1 Eine Binärdatei, keine Frameworks im Weg

`mad` linkt die headless Frameworks direkt. Es lädt nicht das App-Bundle und darf nicht verlangen, dass das Core-Data-Modell in einer Build-Phase vorhanden ist -- eine Einschränkung, auf die die Testsuite bereits gestoßen ist (siehe die Anmerkung zu `MADTestReportFormatter` im Projektgedächtnis).

### 5.2 Das Refresh-Verb verwendet den gemessenen Pfad wieder

`mad refresh` muss denselben Code aufrufen, den die Anwendung aufruft:
`MADOperationRefresh` → `MADDatabase executeSQL:fieldKeys:onConnection:intoResultTable:`
→ `<MADDataTableWriting>`. Es darf ihn nicht neu implementieren. Der in `MADDataTableFastBenchmarkTests` hinzugefügte Benchmark misst genau diesen Pfad bei 200.000 Zeilen (1,16 s Aufnahme, 2,5 MB transient), also zeigt sich eine CLI, die ihn verschlechtert, als fehlschlagender Test statt als Beschwerde eines Nutzers.

### 5.3 Export ist ein Protokoll, kein Switch

`MAD_FORMAT.md` beschreibt Dokumente; Dokumente enthalten Berichtselemente. Export sollte ein erweiterbarer Punkt sein, passend zum erklärten Ziel des Projekts, dass Entwickler „neue Dokumentexportformate erstellen (z. B. Export nach PDF und JSON)“. Definieren Sie `<MADReportExporting>` mit einer Methode und registrieren Sie Implementierungen, sodass `--format json` eine neue Klasse ist statt ein neuer Zweig in einem Switch.

**Erledigt 2026-10-16**, in der Form, die das Treiberregister von §5.1 bereits hat: `MADReportExporting.h` ist das Protokoll (Name, Endung, ob es `--out` braucht, ob dieser Build es erzeugen kann und eine Exportmethode), `MADReportExporterRegistry` ist das Nachschlagen, und jeder Exporter registriert sich in `+load` -- also hat ein Prozess die Formate, die er linkt, und die CLI fragt eines nach Namen ab. `text`, `csv` und `json` sind die eigenen des Frameworks (`MADReportExporterText/CSV/JSON`, reines Foundation, jede Plattform); `MADReportExportSource` ist die eine Stelle, an der ein Dokument als Spalten und Zeilen gelesen wird, sodass die Formate nicht darüber uneinig sein können, was ein Dokument ist; und `MADReportExportWriter` ist die eine Stelle, an der Bytes eine Datei oder die Standardausgabe erreichen. Die CLI hat keine lokalen Exportzweige; jedes Format, `pdf` eingeschlossen, wird im Register nachgeschlagen.

### 5.4 Zugangsdaten

Das Stage-1-Modell steht in §3.4: ein ausgewählter Modus, Profile und Bindungen im Plattformspeicher oder einer Service-Map, Einmal-Eingabe für die Automatisierung und Endpunkt-Pinning, bevor ein Geheimnis freigegeben wird. Die CLI legt nie ein Passwort in argv. Die Legacy-Option `--credentials` wurde mit dem Legacy-Dispatcher entfernt; ein Aufrufer, der sie weiterhin liefert, erhält einen Nutzungsfehler, der die Option nennt, aber nie ihren Wert wiedergibt. Die macOS- und Windows-Anwendungen behalten ihre eigene Zugangsdaten-UI; der native Speicher der CLI ist die Keychain oder der Credential Manager (oder der Sitzungs-Secret-Service unter Linux, wenn mit `libsecret-1` gebaut), nicht das Keychain-Schema der App; ein Linux-Build ohne `libsecret-1` meldet `libsecret_absent`.

### 5.5 Ausführen: das Linux-Image

`Linux/build.sh --runtime` baut `mad-cli:latest`, eine reine Laufzeitschicht mit der CLI im PATH, den geteilten Bibliotheken, die sie linkt, der Sqlite3-Beispieldatenbank und dem Meldungskatalog unter `/usr/local/share/mad/messages/Messages.json` — kein Compiler, keine Quellen, keine Test-Binärdateien (283 MB auf der Platte; `Linux/README.md` enthält den Inhalt). Ein Dokument wird eingebunden, nicht gespeichert:

	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		mad inspect /docs/London.portable.mad
	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		printf '%s' "$PASSWORD" | mad refresh /docs/MySQL.employees.mad \
			--user root --password-stdin --expect-endpoint "$ENDPOINT_SHA256" --rows 50

Stage-1- und Stage-2-Kommandos laufen im selben Image: `mad demo`, `mad run --bindings`, `mad check`, `mad plan`, `sources list`, `result` und der Rest von §3. Das Laufzeit-Image enthält den libsecret-verknüpften Provider, aber keinen Desktop-Keyring-Daemon: `--store user` meldet ohne Sitzungsbus `no_session_bus`, während ein Build mit `-DMAD_WITH_LIBSECRET=OFF` `libsecret_absent` meldet. Ein headless Aufrufer liefert Zugangsdaten mit `--credential-map`/`--credential-dir` oder Einmal-Eingabe ohne Bus.

Das Image wird veröffentlicht (2026-10-26, die frühere Nicht-Veröffentlichungsentscheidung umkehrend) als `ghcr.io/mthomason/mad`, getaggt mit `latest` und dem kurzen SHA des Commits (den ersten 8 Hex-Zeichen), nach einem Push auf `master`, dessen `Linux verification`-Lauf erfolgreich ist: `.github/workflows/linux.yml` führt seinen Job `publish-image` nur aus, nachdem der Job `Linux verification` bestanden hat, und dieser Job ruft den wiederverwendbaren Workflow `.github/workflows/publish-image.yml` auf. Die Veröffentlichung wird übersprungen, wenn `master` über den verifizierten Commit hinaus fortgeschritten ist (`require_tip`), sodass `:latest` nur für eine verifizierte Spitze vorwärts wandert; Pull Requests veröffentlichen nie, und ein manueller `workflow_dispatch` von `publish-image.yml` steht zur Verfügung, wobei `require_tip` standardmäßig false ist. Die veröffentlichten Tags sind **linux/amd64**, von CI auf ubuntu-24.04 gebaut; das lokale `mad-cli:latest` des Macs ist arm64, und auf Apple Silicon braucht der veröffentlichte Tag `--platform linux/amd64` (Lauf unter Emulation; ohne das Flag scheitert der Pull mit `no matching manifest`). Dieselben Verben über das veröffentlichte Image:

	docker run --rm --platform linux/amd64 -v "$PWD/CLI/Fixtures":/docs:ro \
		ghcr.io/mthomason/mad mad inspect /docs/London.portable.mad

Ein Sqlite3-Dokument löst seinen gespeicherten Datenbanknamen gegen das benutzerspezifische Application-Support-Verzeichnis auf, das im Image `/root/GNUstep/Library/ApplicationSupport` ist; `chinook.sqlite3` liegt dort, also aktualisieren sich die Fixtures London und Music ohne Einrichtung. Der Zeilen-Cache lebt unter demselben Home und ist pro Container; ein sauberer Export aktualisiert und veröffentlicht die Zeilen des Dokuments, also muss ein Cache nicht zwischen Läufen bestehen bleiben. Die LGPL-Komponenten im veröffentlichten Image verpflichten zu Relink-Angeboten; das schriftliche Angebot in `ThirdParty/Licenses/README.md` benennt das Image (`THIRD_PARTY_LICENSES.md` §9 ist der Registereintrag).

`Linux/build.sh --verify` baut das Image neu und führt die wiederholbare Prüfung aus: alle sechs Verben auf den Fixtures, den festgeschriebenen Digest jedes Formats, die strukturelle Prüfung von `pdf`, die Bytes des Writers und die Exit-Codes, plus die Stage-1- und Stage-2-Prozesssuiten (`CLI/Tests/run-cli-tests.sh` und `CLI/Tests/run-authoring-tests.sh`; `--live` fügt die drei Live-Datenbanken hinzu).

---

## 6. Testen

Das Format und die CLI sind durch **Round-Trip-Fixtures** festgeschrieben, nicht durch Prosa:

1. **Containertreue.** `Music.mad` und `London.mad` entpacken, neu packen und prüfen, dass die Mitgliederliste und die Bytes jedes Mitglieds unverändert sind. Das schreibt `MAD_FORMAT.md` §2 fest und erkennt H4 (verborgene Dateien) sofort. **Gelandet 2026-10-16** als Round Trip von `Linux/Tests/MADArchiveManagerTests.m` -- `mad write` schreibt den Container jetzt auf beiden Plattformen --, mit den Bytes des reproduzierbaren Modus festgeschrieben gegen die des Macs.
2. **v0-Lesbarkeit.** `mad inspect` an beiden ausgelieferten Beispielen muss gelingen und die Werte aus `MAD_FORMAT.md` §2 berichten -- einschließlich des nicht gecheckpointeten WAL, was die Prüfung ist, die beweist, dass die WAL-Gefahr gemeldet statt ignoriert wird.
3. **Round Trip ohne Cache.** Ein Dokument öffnen, aktualisieren, exportieren, schließen, erneut öffnen. Das zweite Öffnen darf das Netzwerk nicht brauchen. Das schreibt §5 des Formatdokuments fest -- dass der Cache abgeleitet und extern ist.
4. **Maßstab.** `mad refresh --rows 200000` gegen eine lokale SQLite-Quelle, geprüft gegen dieselben Obergrenzen, die der Benchmark verwendet, sodass die CLI nicht still zum langsamen Pfad werden kann.
5. **Exit-Codes.** Abdeckung für die dokumentierten Exit-Klassen, angetrieben durch absichtlich fehlerhafte Eingaben.

Prozess-Suiten stehen neben der CLI: `CLI/Tests/run-cli-tests.sh` treibt Discovery, die Offline-Demo, run/check/plan, Quellen, die Zeilenformate, Berichtsinspektion und eine Cache-Lesung gegen die gebaute Binärdatei; `run-output-tests.sh` schreibt die Tabellen- und Zeilen-Writer fest; `run-localization-tests.sh` schreibt die Locale-Auswahl und die Meldungsregistratur fest; `run-authoring-tests.sh` treibt create, MADQL save/emit/apply, layout init/check/apply/verify/preview, labels, Quellenmigration, compose und diff, einschließlich der Fehlerpfade ohne Ausgabe und der `--if-match`-Konflikte. `run-madql-document-tests.sh` und `run-modern-payroll-tests.py` treiben den modernen Revision-5-Dokumentlebenszyklus: Container-1.1-/Speicherrevision-5-Inspektion, kanonische Emit/Apply-Roundtrips, Prädikat-/Alias-/Umordnungs-Bearbeitungen mit Layouterhaltung, Ablehnungen, Berichtsgruppierung, gemeinsames `WITH`, typisierte Parameter und Redaktionsscans. Die Engine-Persistenz wird durch `MAD/MADTests/MADQLDocumentPersistenceTests.m` und seine Linux-/Windows-Kopien abgedeckt. `run-secret-service-tests.sh` prüft den Linux-Zugangsdatenanbieter über eine private D-Bus-Sitzung, einschließlich Metadaten-Redaktion, gesperrter Sammlungen, Mehrdeutigkeit und der stabilen Fehlergründe; `run-credential-offline-tests.sh` deckt die SQLite-, Service-Map- und Einmal-Pfade ohne Bus für libsecret- und libsecret-lose Builds ab. `CLI/serve-protocol.py` schreibt das serve-Protokoll fest, einschließlich des Wiederherstellungslebenszyklus. Unter macOS laufen die Prozess-Suiten gegen `Mac/build/mad-cli/mad`; im Linux-Image laufen sie in `Linux/verify-cli.sh`.

Fixtures liegen neben den Beispielen, die sie testen. Tests, die einen echten MySQL-, SQL-Server- oder PostgreSQL-Server brauchen, **überspringen** sich, wenn keiner erreichbar ist, der bestehenden Konvention in `MADMySQLLiveTests.m`, `MADTdsClientLiveTests.m` und `MADPostgresLiveTests.m` folgend.

---

## 7. Phasen

| Phase | Lieferung | Hängt ab von |
|---|---|---|
| 0 | `MAD_FORMAT.md`, `MAD_CLI.md`, `LIBRARIES.md` | -- |
| 1 | Buildsystem der Bibliotheken, sqlite-Flags festgeschrieben | Phase 0 |
| 2 | Suchpfade pro SDK; macOS-Slices verdrahtet | Phase 1 |
| 3 | Headless-Teilmenge; `MADOperationRefresh` nach `MAD` verschoben | Phase 2 |
| 4 | Target `mad`: `inspect`, `schema`, `query` | Phase 3 |
| 5 | `mad refresh` | Phase 4 |
| 6 | `mad export` (PDF zuerst) | Phase 5 |
| 7 | Round-Trip-Fixtures in die Testmatrix verdrahtet | Phase 6 |

Die Phasen 4-6 sind nach Abhängigkeit geordnet, nicht nach Schwierigkeit: `inspect` braucht nur den Container, `query` braucht das Dokumentmodell, und `refresh` braucht eine Datenbankverbindung. Stage 1 (die Registeroberfläche, MADQL, Zugangsdaten, Generationen und der native macOS-Build) liegt auf denselben Phasen und ändert das Format nicht.

---

## 8. Offene Fragen

1. **Wird die CLI ausgeliefert, oder ist sie ein Entwicklerwerkzeug?** Für macOS beantwortet: die CLI wird von `Mac/build.sh --cli` gebaut, von `--install-cli DIR` installiert und in `MAD Designer.app` gebündelt; Code-Signierung und Notarisierung bleiben Packaging-Entscheidungen.
2. **Soll `mad` den Zeilen-Cache aus einer externen Datei akzeptieren?** Ein gepacktes `.mad` (§8.3 des Formatdokuments) würde Offline-Export portabel machen. Stage 1 liest den veröffentlichten Cache und eine beibehaltene Generation, keine externe Cache-Datei.
3. **Wie sieht die JSON-Exportform aus? — beantwortet 2026-10-16: beides, die Berichtshälfte als eigenes Format.** `--format json` ist der Datenvertrag, `--format json-report` fügt den gerenderten Bericht als zusätzliches Mitglied hinzu. Die Form liegt in `MADReportExporterJSON.h`, implementiert von `MADReportExporterJSON` (die Datenhälfte, jede Plattform) und `MADReportExporterJSONReport` (das Berichtsmitglied, wo die Render-Hälfte ist). Ihre Spalten sind die der Abfrage selbst, in der Reihenfolge, die die SELECT-Liste definiert -- der Spaltenalias, sortiert (`BUGS.md`, der SELECT-List-Eintrag) --, und ein Wert behält seinen JSON-Typ: Zahlen sind Zahlen, NULL ist `null`, Daten sind ISO 8601 und Binäres ist base64.

## 9. Korrekturen in Stage 2.1

Ein ausdrückliches Sichern kann eine vollständige Vorschau übernehmen, wenn alle Identitäten nachweislich gleich sind: Die Arbeitsdefinition wurde nach dem Aktualisieren nicht mehr bearbeitet, es gab keine Zeilenbegrenzung und keine Endpunkt- oder Transportüberschreibung, ein „Sichern unter“ verschiebt keine relative SQLite-Quelle in ein anderes Verzeichnis, und bei einem parametrierten MADQL-Dokument stimmen Definitions-Digest, Parameter-Deklarations-Digest, schlüsselgebundener Wert-Fingerabdruck und Quellidentitäten alle mit der beabsichtigten gespeicherten Definition und den Parametern überein. Zeilen und Spaltenzuordnung werden über dieselbe Belegtransaktion in den gemeinsamen Cache kopiert, ohne die Quelle ein zweites Mal zu lesen; das Ergebnis des Sicherns meldet `"promoted": true`. Andernfalls ist das Sichern erfolgreich, `"promoted"` ist false, die Vorschau bleibt ein Sitzungsergebnis und zum Veröffentlichen ist eine Aktualisierung erforderlich. Eine begrenzte oder überschriebene Vorschau wird nie übernommen.

Die Transportrichtlinie, die beim Öffnen einer serve-Sitzung akzeptiert wurde, ist das vertrauenswürdige Minimum. Eine spätere Aktualisierung darf sie wiederholen oder verstärken; ein schwächerer Modus, ein anderer Servername oder andere CA-Inhalte werden vor jeder Verbindung und jeder Freigabe von Anmeldedaten mit `E_DENIED` abgelehnt. Fehlt die Richtlinie in einer Anfrage, gilt die Sitzungsrichtlinie.

Die deklarierte Dezimalstelle einer SQLite-Spalte ist Teil ihres Werts. Eine Spalte `NUMERIC(12,2)` liefert `"40.00"` und `"1234.50"`, unabhängig davon, ob SQLite den Wert als Ganzzahl oder als Gleitkommazahl gespeichert hat; `run`, das Ergebnis-JSON und CSV-/Text-Exporte behalten diese genauen Zeichenfolgen. Nicht endliche Werte werden weiterhin mit `E_UNREPRESENTABLE` abgelehnt.

**Stage-3C-Korrekturen.** Moderne Kandidat-2-Dokumente werden als Revision 5 mit Container 1.1 `madql-definition` persistiert (und `query-composition`, wenn zusammengesetzt); `madql save|emit|apply` und `check --for-save` verwenden diese Struktur, und altes `MADQL 1;` bleibt das schmale Bearbeitungsprofil. Ein Dokument, das Parameter deklariert, verwendet Generationsbeleg Version 2: `parameterDeclarationDigest` ist der kleingeschriebene SHA-256 kanonischer Deklarationszeilen, und `parameterValueFingerprint` ist ein exaktes `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}`-Objekt, berechnet über Deklarationsidentität und kanonische typisierte Werte mit einem Schlüssel pro Veröffentlichungscache; der Schlüssel bleibt außerhalb von Dokumenten und Belegen, und kein Klartextwert wird gespeichert. Fehlende/nicht passende Schlüssel, fehlerhafte oder falsch versionierte Belege und Parameterwert-Abweichungen scheitern geschlossen mit `E_GENERATION`. SQLite-deklariertes `DATE`/`DATETIME`/`MONEY` und unmarkiertes `NUMERIC`/`DECIMAL` bleiben alte `MADDataTypeNumber`-Abbildungen; ausdrückliche typisierte zeitliche/Währungs-Semantik erfordert eine separate versionierte Migration, und unsichere numerische Prädikate werden abgelehnt.

Wiederherstellungsprüfpunkte werden vor dem Festschreiben als wieder öffnbare MAD-Archive geprüft. Ein laufender Prozess bleibt Eigentümer, solange er existiert, unabhängig vom Alter seines Leases oder der Schlafdauer des Rechners; nur ein beendeter Prozess gilt als aufgegeben. Wiederherstellung und Übernahme beanspruchen eine Sitzung exklusiv, beschädigte Sitzungsmetadaten werden aus dem neuesten gültigen Prüfpunkt rekonstruiert, und ein älterer gültiger Prüfpunkt überlebt einen beschädigten neuesten. In der macOS-App verfolgt der Leerlauf-Timer die Arbeitsrevision unabhängig vom geleerten `hasChanges`-Zustand, sodass eine normale Bearbeitung jetzt einen Prüfpunkt schreibt; die App schreibt auch beim Ruhen und bei Deaktivierung einen Prüfpunkt. Automatisches Sichern in die Originaldatei bleibt standardmäßig aus und ist eine separate Einstellung im Datei-Menü, beschränkt auf benannte beschreibbare Dokumente und pausiert bei einer externen Änderung oder einem fehlgeschlagenen Sichern.

