---
layout: default
lang: de-DE
title: "MADQL 1 (experimentelle Implementierung)"
description: "Die experimentellen MADQL-1-Profile für eigenständige Abfragen und zur Bearbeitung vorhandener Dokumente: Grammatik, Semantik, Darstellungsgrenzen, kanonischer Text sowie save/emit/apply-Verhalten."
---

# MADQL 1 (experimentelle Implementierung)

**Umsetzungshinweis zu Stage 3A.** Die eigenständigen Befehle `mad run`, `mad check`, `mad plan` und die `madql`-Aliase akzeptieren jetzt die auf dieser Seite definierte Kandidat-2-Grammatik, einschließlich verschachtelter SELECT-Relationen, bereichsgebundener Aliase und lokaler Komposition über unabhängig gebundene Quellen. Der in den folgenden Abschnitten beschriebene experimentelle `MADQL 1;`-Text wird von diesen eigenständigen Befehlen nicht mehr akzeptiert; er wird vorübergehend nur noch von den Bearbeitungsbefehlen für vorhandene Dokumente `madql save|emit|apply` und `check --for-save` akzeptiert, solange der portable Speicher keine exakte relationale Darstellung besitzt. Die typisierte Bindung von Parametern zur Ausführungszeit ist für eigenständige Programme implementiert (siehe den Stage-3B-Hinweis unten).

**Umsetzungshinweis zu Stage 3B — typisierte Parameter und Budgets.** Ein eigenständiges Programm kann `PARAMETER name TYPE [NULL];` für `INTEGER`, `DECIMAL(p, s)`, `TEXT`, `BOOLEAN`, `DATE`, `TIME`, `TIMESTAMP` und `TIMESTAMPTZ` deklarieren und als `:name` referenzieren. Binden Sie Werte mit wiederholbarem `--param NAME=JSON` oder einem JSON-Objekt in `--params FILE`: Ganzzahlen sind verlustfreie JSON-Ganzzahlen, Dezimalzahlen invariante JSON-Zeichenketten im deklarierten Maßstab, Boolesche Werte JSON-Boolesche Werte, Zeitwerte und Text JSON-Zeichenketten, und explizites `NULL` erfordert eine `NULL`-Deklaration. Fehlende, unbekannte, doppelte, unpassende, außerhalb des Bereichs liegende und nicht darstellbare Werte werden abgelehnt, bevor eine Quellverbindung oder ein lokaler Arbeitsbereich geöffnet wird. Lokale SQLite-Schritte binden Werte als Platzhalter; Quell-Pushdown gibt sie über die geprüfte Literalquotierung des Treibers aus (niemals als Bezeichner oder SQL-Syntax), und Diagnosen, Pläne und Ausführungs-Trace-SQL enthalten die Werte nicht. `--max-rows` und `--max-bytes` gelten je Quellabfrage, Zwischenknoten und Endergebnis (nicht als Summen über unabhängige Blätter); `--max-temp-bytes` begrenzt die private SQLite-Arbeitsbereichsdatenbank. In dieser Version verwenden deklarierte `NUMERIC`/`DECIMAL`-Spalten von SQLite noch das bisherige SQLite-Zahlenmapping (REAL/double); daher können ein quelllokales Prädikat auf dem vom Treiber gespeicherten Wert und ein umschlossenes/lokales Prädikat auf dem normalisierten materialisierten Wert bei Werten jenseits der Double-Präzision abweichen. Die Migrationsentscheidung ist in den Finanzbefunden von Stage 3B festgehalten.

**Experimentelle Implementierung auf dem aktuellen Master.** Dieses Dokument beschreibt die
MADQL-1-Syntax, die derzeit in zwei Profilen implementiert ist: das **eigenständige Profil**
(§0), ausgeführt von `mad run`, `mad check`, `mad plan`, den Aliasen `madql run|check|plan`,
`mad sources list|show|test|schema` und `mad demo`; und das **Bearbeitungsprofil für
vorhandene Dokumente** (§1–§6), implementiert durch `check --for-save`, `madql save`,
`madql emit` und `madql apply`. Beide Profile sind experimentell. Die künftige Sprache wird
MADQL heißen und muss den hier beschriebenen experimentellen Abfragetext nicht akzeptieren;
diese Datei gibt keine Zusicherung der Rückwärtskompatibilität für diesen Text.

**Letzte öffentliche stabile Veröffentlichung.** Die markierte Veröffentlichung `v0.8.0`
(MAD Designer 0.8.0, Engine 9.1 r5164) enthält weder MADQL noch die Autoren-CLI: Ihr
`mad`-Werkzeug prüft nur, gibt SQL aus, aktualisiert, exportiert und schreibt vorhandene
`.mad`-Dokumente. Die hier beschriebene Implementierung befindet sich auf dem aktuellen
Master nach `v0.8.0` und wurde in keiner markierten stabilen Veröffentlichung ausgeliefert.

Die Begleitdateien [`cli.md`](cli.html) und [`cli-spec.md`](cli-spec.html) besitzen die
Kommandos, den Prozessvertrag, die Zugangsdaten, die Ausgabe-Umschläge und die
Plattformadapter; diese Datei besitzt das Programm, seine Grammatik, seine statische Semantik,
seinen kanonischen Text, seine Abbildung auf den Abfragegraphen des Dokuments sowie die
Darstellungs- und Bewahrungsregeln des Bearbeitungsprofils. `MUST` und `MUST NOT` beschreiben
das von den implementierten Profilen verlangte Verhalten; §8 hält nur die künftige
Gestaltungsrichtung fest und ist keine Liste aktueller Lücken.

---

## 0. Das implementierte eigenständige Profil

MADQL ist eine eigenständige relationale Abfragesprache über benannte, konfigurierte
Datenquellen. Mit Quellenbindungen und Autorisierung kann ein Autor auf zugängliche
Relationen verweisen, Joins und Zwischenabfragen definieren und das Programm ausführen, um
ein tabellarisches Ergebnis zu erhalten. Ein `.mad`-Dokument, ein bereits vorhandener
Berichtsgraph und ein Berichtslayout sind alle optional: Nichts davon ist erforderlich, um
ein eigenständiges Programm zu schreiben oder auszuführen.

Das Programm benennt seine Quellen; der Aufrufer bindet jeden Namen an eine konfigurierte
Datenquelle und liefert die Autorisierung. Zugangsdaten erscheinen nie im Programm. Die
expliziten Ausgaben des Programms, nicht ein Berichtslayout, bestimmen die Ergebnisspalten.
Ein `.mad` kann optional Quellenbindungen über `mad run --against DOC` liefern; es ist zum
Ausführen nicht erforderlich.

### 0.1 Ausgearbeitetes Beispiel: zwei Quellen, kein Bericht

Das folgende Programm ist das, das `mad demo` schreibt, und die Stage-1-Prozesstests führen
es aus. `billing` und `ledger` sind hier SQLite-Dateien, also läuft das Beispiel offline;
dasselbe Programm bindet an MySQL, PostgreSQL oder SQL Server durch Ändern von
`sources.json`:

```
MADQL 1;
SOURCE billing;
SOURCE ledger;

QUERY invoices ON billing AS
  SELECT Invoice.InvoiceId AS invoice_id, Invoice.Total AS total
  FROM Invoice;

QUERY payments ON ledger AS
  SELECT Payment.InvoiceId AS invoice_id, Payment.Amount AS amount
  FROM Payment;

QUERY balance AS
  SELECT i.invoice_id, i.total, p.amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.invoice_id = p.invoice_id
  ORDER BY i.invoice_id;

ROOT balance;
```

Jedes Blatt hat eine explizite Ausgabeliste; die zusammensetzende Abfrage liest die
Ausgabeschlüssel der Blätter. Der Aufrufer bindet die Namen:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

und erstellt und führt die Offline-Demonstration aus:

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

Mit Invoice-Zeilen `(1, 40)`, `(2, 60)` und Payment-Zeilen `(1, 10)`, `(1, 15)` sind die
geordneten Spalten `invoice_id`, `total`, `amount` und die Zeilen sind
`(1, "40.00", "10.00")`, `(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

Die CLI besitzt den Ergebnisumschlag und den Kommandovertrag
([`cli-spec.md`](cli-spec.html)). Die Sprache legt den Vertrag fest: Quellennamen werden
außerhalb des Texts gebunden, Zugangsdaten stehen außerhalb des Texts, und die Ausgaben des
Programms bestimmen die Spalten. `mad run` akzeptiert einen Pfad oder `-` für das Programm,
`--bindings FILE` oder `--against DOC` (gegenseitig ausgeschlossen; ohne beide sucht es nach
`sources.json` neben dem Programm) und getrennte Zugangsdaten-Modi. Ausgabeformate sind
`table`, `text`, `csv`, `json` und `ndjson`; `--json` schreibt den Kommando-Umschlag.
`--param NAME=JSON` (wiederholbar) und `--params FILE` binden deklarierte typisierte Laufzeitparameter und werden vor jeder Quellverbindung validiert; `--offset` verlangt ein
explizites `ORDER BY` in der Wurzelabfrage und schlägt sonst mit `E_UNSUPPORTED` fehl.
`mad run` liest oder schreibt keinen Ergebniscache eines Dokuments.

### 0.1.1 Die implementierte Grammatik

MADQL 1 nutzt eine Grammatik für beide Profile. Ein Konstrukt außerhalb ihrer ist eine
Diagnose, keine stille Annäherung.

```ebnf
program    = "MADQL", version, ";", {source}, query, {query}, "ROOT", name, ";" ;
version    = "1" ;
source     = "SOURCE", name, ";" ;
query      = "QUERY", name, ["ON", name], "AS", "SELECT", output, {",", output},
             "FROM", input, {join}, ["WHERE", predicate, {"AND", predicate}],
             ["GROUP", "BY", field, {",", field}],
             ["ORDER", "BY", ordering, {",", ordering}], ";" ;
output     = (field | aggregate), ["AS", name] ;
aggregate  = "COUNT", "(", ("*" | field), ")"
           | ("SUM" | "MIN" | "MAX" | "AVG"), "(", field, ")" ;
input      = name, ["AS", name] ;
join       = ("INNER" | "LEFT" | "RIGHT" | "FULL"), ["OUTER"], "JOIN", input, "ON", field, "=", field ;
predicate  = field, ("=" | "<>" | ">" | ">=" | "<" | "<="), (field | string | number) ;
ordering   = field, ["ASC" | "DESC"] ;
field      = name, ".", name ;
name       = bare | quoted ;
```

Regeln:

- UTF-8, kein BOM. Leerzeichen, Tabulator, CR, LF und ein Zeilenkommentar von `--` bis zum
  Zeilenende trennen Tokens. Ein BOM oder ungültiges UTF-8 ist `E_SYNTAX`.
- Schlüsselwörter sind ASCII, groß-/kleinschreibungsunabhängig und reserviert: `MADQL`,
  `SOURCE`, `QUERY`, `ON`, `AS`, `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`,
  `OUTER`, `JOIN`, `WHERE`, `AND`, `GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`,
  `SUM`, `MIN`, `MAX`, `AVG`. Ein reserviertes Wort als Name wird doppelt zitiert.
- `bare` passt auf `[A-Za-z_][A-Za-z_0-9]*`. Ein doppelt zitierter Name verdoppelt ein
  eingebettetes Anführungszeichen und bezeichnet die exakte dekodierte Skalarfolge; er darf
  nicht leer sein und kein NUL, CR oder LF enthalten. Der Vergleich ist
  groß-/kleinschreibungssensitiv.
- Ein `string` ist einfach zitiert und verdoppelt ein eingebettetes Anführungszeichen; er darf
  kein NUL enthalten. Eine `number` ist ein optionales `-` und ASCII-Ziffern, ohne Exponent
  und ohne führende Null, außer der Wert ist genau `0`. Eine führende Null ist `E_SYNTAX`.
- Auf `MADQL` muss Version `1` und `;` folgen. Eine andere Version oder eine fehlende
  Versionsnummer ist `E_VERSION`.
- `SELECT *` wird mit `E_UNSUPPORTED` abgelehnt; jede Ausgabe muss ein Feld (oder Aggregat)
  benennen und hat einen expliziten Schlüssel oder übernimmt den Feldnamen.
- Eine Abfrage mit `ON` ist ein Blatt: Ihre Eingaben sind physische Tabellen dieser Quelle,
  und `field` benennt einen Tabellenalias und ein Schemafeld. Eine Abfrage ohne `ON` ist
  zusammensetzend: Ihre Eingaben sind Abfragesymbole, und `field` benennt einen
  Kind-Ausgabeschlüssel.
- Eingaben akzeptieren einen optionalen `AS`-Alias. Ein Blatt darf mehrere Tabellen seiner
  Quelle verknüpfen; eine zusammensetzende Abfrage verknüpft materialisierte Kind-Ausgaben.
  Jeder Join hat genau eine Gleichheit, von links nach rechts ausgewertet.
- Prädikate werden AND-verknüpft und vergleichen ein Feld mit einem Feld, String oder einer
  Zahl.
- Eine Abfrage, die Aggregat- und Nicht-Aggregat-Ausgaben mischt, muss jede
  Nicht-Aggregat-Ausgabe gruppieren; `GROUP BY` ohne Aggregat ist ein Fehler. `ORDER BY`
  benennt ein Feld im Gültigkeitsbereich; in einer Aggregatabfrage muss es gruppiert sein
  oder eine Ausgabe sein.
- `ROOT` benennt die zurückgegebene Abfrage. Jede deklarierte Abfrage wird geprüft,
  einschließlich Knoten außerhalb der Hülle der Wurzel.
- `SELECT *`, beliebige Ausdrücke, `OR`, `IN`, `LIKE`, `BETWEEN`, `DISTINCT`, `LIMIT`,
  Parameter und Unterabfragen sind nicht in der Grammatik.

`COUNT(*)` zählt Zeilen; `COUNT(field)` zählt Nicht-NULL-Eingaben; `SUM` und `AVG` geben
exakte Dezimalzahlen zurück, `MIN` und `MAX` behalten die Art des Operanden, und `COUNT`
gibt eine Ganzzahl zurück. NULL-Eingaben werden von Aggregaten ignoriert, und eine reine
NULL-Gruppe gibt NULL zurück. `AVG` rundet auf sechs Dezimalstellen. Aggregation und
Gruppierung werden lokal mit exakter Dezimalarithmetik ausgewertet, nachdem Eingaben
materialisiert sind: eine Eingabe mit mehr als 38 signifikanten Ziffern, ein nicht-numerischer
Wert in einem numerischen Aggregat, ein nicht darstellbares Ergebnis oder Überlauf, ein
nicht-finitiger Wert oder ein Wert, der nicht in seine Ausgabeart passt, schlägt mit
`E_UNREPRESENTABLE` fehl. Die deklarierte Dezimalskala einer SQLite-Spalte ist Teil ihres
Werts (`NUMERIC(12,2)` liefert `"40.00"`). Die Dezimalordnung verwendet numerischen
Vergleich, daher sortiert `10` nach `9`.

**Lokale Vergleichssemantik.** Ein zusammensetzender Join oder ein Prädikat vergleicht
materialisierte SQLite-Werte. Textgleichheit ist exakte Unicode-Codepunktgleichheit (SQLite
`BINARY`), unabhängig von Quellenkollationen. Beide Operanden müssen Ganzzahl/Boolean sein
oder beide müssen Text/Datum/Zeit/Zeitstempel sein; ein exakter Dezimal-, Gleitkomma- oder
Binäroperand ist `E_TYPE`, weil SQLite ihn nicht ohne Verlust vergleichen kann, und
inkompatible Arten sind ebenfalls `E_TYPE`. Ein Blatt-Join oder -Prädikat folgt stattdessen
dem Vergleich seines Quelltreibers. MySQL hat kein `FULL JOIN`; die Ausführung lehnt es mit
`E_UNSUPPORTED` ab. Der Prüfer warnt, dass ein Join-Schlüssel keine bewiesene Eindeutigkeit
hat und dass Mehrquellenlesevorgänge unabhängig und keine eine Transaktion sind.

Die Sprachdiagnosen verwenden `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`,
`E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`,
`E_UNREPRESENTABLE`, `E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT` und
`E_CANCELLED`. Eine Syntax- oder Semantikdiagnose trägt einen nullbasierten, endexklusiven
UTF-8-Byte-`span`, wo einer bekannt ist. Die CLI-Autorenoberflächen ergänzen `E_SNAPSHOT`,
`E_CONFLICT`, `E_USAGE`, `E_LAYOUT` und `E_INTERNAL`. Die Exit-Codes gehören zu
[`cli-spec.md`](cli-spec.html); in dieser Datei beenden Validierungs- oder Profilfehler mit
6, Ziel- oder `--if-match`-Konflikte mit 7, Nutzungsfehler mit 1 und ein interner
Emit-Parsefehler mit 9.

### 0.2 Layoutunabhängige Projektion (eigenständig)

Das eigenständige Profil implementiert layoutunabhängige Projektion: Die explizite
Ausgabeliste einer Abfrage, nicht ein Berichtslayout, bestimmt, was sie offenlegt. Ein Blatt
legt genau seine aufgelisteten Felder unter ihren Ausgabeschlüsseln in der Reihenfolge offen;
eine zusammensetzende Abfrage legt ihre geordneten Ausgaben offen. Felder, die nur für Joins,
Filter oder Gruppierung benötigt werden, werden intern gelesen, sind aber nicht Teil des
öffentlichen Ergebnisses. `SELECT *` wird nicht akzeptiert; `check`/`run` prüfen Grammatik,
Symbole, Referenzen, Ausgaben und Bindungen (physische Felder/Typen nur mit `--live` oder
einem Snapshot).

Das Bearbeitungsprofil für vorhandene Dokumente leitet den Programmtext eines Blatts nicht
vom Layout ab. Es verlangt, dass jedes erfasste Schemafeld explizit aufgeführt und als
Blatt-Abfragefeld des Dokuments gespeichert wird; die Laufzeitspalten des Dokuments sind
weiterhin die aktiv-plus-erforderlichen Felder aus §2.2. Das langfristige Design für die
Speicherung expliziter Blattausgaben bleibt offen (§2.2.5, §8).

### 0.3 Stand und Geschichte

Der erste Vorschlag ging davon aus, dass ein Blatt eine gespeicherte `SELECT`-Liste hat. Der
ausgelieferte Speicher hat sie nicht: Das erzeugte `SELECT` eines Blatts ist
aktivfeldgesteuert. Das eigenständige Profil löste das Ergebnisschema-Problem für Programme;
das Bearbeitungsprofil verlangt, dass ein Blattprogramm jedes gespeicherte Feld benennt, und
behält die aktivfeldgesteuerte Laufzeit des Dokuments bei. Stage 2 fügte `madql save`,
`madql emit`, `madql apply` und `check --for-save` auf demselben Programmparser und
Abfragegraphen hinzu.

| Fähigkeit | Aktueller Master | Hinweise |
| --- | --- | --- |
| Eigenständiges Parsen/Prüfen/Ausführen | **Implementiert** | `run`/`check`/`plan`, `madql`-Aliase, `demo` |
| Eigenständige Quellenbindung und Autorisierung | **Implementiert** | Bindungsdatei oder `--against`; getrennte Zugangsdaten-Modi |
| Eigenständige explizite geordnete Ausgaben | **Implementiert** | Ergebnisschema kommt aus dem Programm, nicht aus einem Layout |
| Eigenständiges `GROUP BY`, Aggregate, `ORDER BY` | **Implementiert** | exakte Dezimalzahlen; lokale Materialisierung |
| Speichern für vorhandene Dokumente | **Implementiert** | `madql save` erstellt ein Dokument mit generiertem Tabellenlayout |
| Emit für vorhandene Dokumente | **Implementiert, mit Grenzen** | kanonischer Text; Ablehnungen in §6.4; Prädikat-Emit trifft `E_INTERNAL` (§6.1) |
| Apply für vorhandene Dokumente | **Implementiert, mit Grenzen** | ersetzt Prädikate und einen Sortierbegriff; strukturelle Änderungen `E_UNSUPPORTED` (§6.2) |
| Öffentliche stabile Veröffentlichung `v0.8.0` | **Nicht enthalten** | keine MADQL- oder Autorenkommandos in der markierten Veröffentlichung |
| Künftige MADQL-Sprache | **Nur Gestaltung** | Name bleibt; experimentelle Syntax hat kein Kompatibilitätsversprechen (§8) |

Das langfristige Ziel ist unverändert: eine Mehrquellenabfrage definieren, die ohne ein
Berichtslayout verstanden und verwendet werden kann. Das eigenständige Profil liefert es
heute; das Bearbeitungsprofil bearbeitet ein vorhandenes Dokument, ohne sein Layout
auszudrücken.

---

## 1. Was MADQL ist und was es nicht ist

MADQL hat zwei Betriebsprofile, beide auf dem aktuellen Master implementiert und beide
experimentell. Das **eigenständige Profil** (§0) definiert seine eigenen Abfragen;
Quellennamen werden vom Aufrufer an konfigurierte Datenquellen gebunden, und explizite
Ausgaben bestimmen das Ergebnis; kein `.mad`, Berichtsgraph oder Layout ist erforderlich. Das
**Bearbeitungsprofil für vorhandene Dokumente** (§1.1, §2–§6) ist eine textuelle Projektion
des Abfragegraphen, den ein `.mad` bereits speichert: Es speichert ein neues Dokument aus
einem Programm, emittiert den Graphen eines vorhandenen Dokuments als kanonischen Text und
wendet eine Bearbeitung eines vorhandenen Dokuments an, die Prädikate und einen Sortierbegriff
ersetzt, während Layout, Gruppen, Quellenzeilen, Endpunkte, Zugangsdaten und Metadaten erhalten
bleiben. Die aktuellen Bearbeitungskommandos sind `madql save`, `madql emit`, `madql apply`
und `check --for-save`.

| Anliegen | Eigentümer |
| --- | --- |
| Zielgrammatik, Quellenreferenzen, Projektion, statische Semantik, kanonischer Text, Ergebnisform | diese Datei |
| Eigenständiger Lauf, Quellenbindungen, Autorisierung, Zugangsdaten, Ausgabe-Umschläge, Layout-Austausch | [`cli.md`](cli.html) und [`cli-spec.md`](cli-spec.html) |
| Abfragegraph-Abbildung und Bewahrungsregeln für das Profil für vorhandene Dokumente | diese Datei |
| Übersetzung eines eingefügten `SELECT` in eine Abfrage | [`sql-entry.md`](sql-entry.html) |
| Dokument- und Speicherformat, Zeilenidentität von Abfragen, Layout-Zeilen | [die `.mad`-Formatspezifikation](../README.html) und `MAD/Source/rptq/store/MADStoreSchema.m` |

Drei Regeln gelten in beiden Profilen:

1. **Kein Geheimnis und kein Endpunkt steht im Programm.** Im eigenständigen Profil bindet
   der Aufrufer einen logischen Quellennamen an eine konfigurierte Quelle und liefert die
   Autorisierung. Im Bearbeitungsprofil benennt eine Quellendeklaration eine Quelle, die
   bereits im Dokument gespeichert ist (für `apply`) oder von der Bindungsdatei geliefert
   wird (für `save`); das Dokument zeichnet Endpunkte auf, niemals Zugangsdaten. Das Programm
   trägt nie Host, Port, Datenbank, Benutzername, Passwort oder Verbindungsstring.
2. **Kein Layout steht im Programm.** Das eigenständige Profil hat keines. Das
   Bearbeitungsprofil bewahrt das Layout des Dokuments und drückt es nicht aus; `save`
   erzeugt ein Tabellenlayout; Layout-Austausch ist eine getrennte CLI-Oberfläche.
3. **Ausgaben sind die Sache des Programms.** Das eigenständige Profil verlangt explizite
   Ausgaben, und sie bestimmen die Spalten. Das Bearbeitungsprofil verlangt ebenfalls
   explizite Ausgaben: Ein Blatt listet jedes erfasste Schemafeld auf, und eine
   zusammensetzende Abfrage listet ihre Ausgabeschlüssel in Reihenfolge auf. Eine künftige
   Sprache kann ändern, wie die öffentliche Projektion eines Blatts gespeichert wird; das ist
   eine Gestaltungsentscheidung (§8), keine aktuelle Bearbeitungsfunktion.

Das Bearbeitungsprofil bewahrt zusätzlich Abfrageidentität, Layout, Gruppen, Quellen und
Metadaten und verwendet vom Dokument abgeleitete Quellen- und Abfragenamen statt
Speicher-IDs im Programm. `save` erstellt ein neues Dokument; `apply` schreibt eine neue Datei
und bearbeitet seine Eingabe nie an Ort und Stelle.

### 1.1 Zwei Profile

| Fähigkeit | Eigenständiges Profil | Bearbeitungsprofil für vorhandene Dokumente |
| --- | --- | --- |
| Basisdokument | Optional; keines erforderlich | Für `emit`/`apply` erforderlich; `save` erstellt eines |
| Quellenbindung | Aufrufer bindet logische Namen an konfigurierte Quellen | Programmsymbol der Quelle muss Dokumentquellenname sein (`apply`) oder Bindungen/Snapshots (`save`) |
| Autorisierung | Aufrufer liefert Zugangsdaten außerhalb des Texts | Aufrufer liefert Zugangsdaten nur für Live-Erfassung; `emit`/`apply` sind offline und speichern keine Geheimnisse |
| Bezeichner | Keine Speicher-IDs; Symbole sind programmlokale Namen | Keine Speicher-IDs im Text; `apply` gleicht gespeicherte Abfragenamen ab (oder ein unbenanntes Blatt); Emit leitet Symbole ab |
| Blattprojektion | Explizite geordnete Ausgaben; Schlüssel aus `AS` oder Feldname | Explizite Liste jedes erfassten Schemafelds; Schlüssel standardmäßig Feldnamen |
| Zusammensetzende Ausgaben | Explizite geordnete Ausgaben | Explizite `field AS key`-Ausgaben in geschriebener Reihenfolge |
| Gruppen und Aggregation | `GROUP BY`, Aggregate, `ORDER BY` | Im Programm abgelehnt (`E_UNREPRESENTABLE`); Layout-Gruppen des Dokuments bewahrt |
| Layout | Keines erforderlich | Von `apply` bewahrt; von `madql emit` ausgelassen/ignoriert; von `save` erzeugt |
| Ergebnisschema | Vom Programm definiert | Aktive Laufzeitfelder des Dokuments; `result`/`node-result` sind maßgeblich |
| Öffentliches Schema | Nur Ausgaben; private Felder nicht adressierbar | Gesamtes aktiv-plus-erforderliches Dokumentergebnis; öffentliches Schema ist künftiges Design (§2.2.5) |
| Join-Schlüssel | Ausgaben oder künftiges Hidden-Key-Design | Jedes erfasste Schemafeld, das ein Elternteil verlangt; zusammensetzende Joins nutzen Kind-Ausgaben |
| Persistenz | Text; `madql save` kann ein `.mad` schreiben | `emit` liest; `apply` schreibt ein neues `.mad` und bewahrt die Basis |

Der vorhandene SQL-Eingabe-Compiler wird von `madql save`/`emit`/`apply` nicht verwendet:
SQL-Eingabe ersetzt eine Abfrage durch Löschen und Neuerstellen und kann Layout-Referenzen
verwaist lassen. Das Bearbeitungsprofil nutzt die Fabriken des Abfragegraphen, bewahrt die
vorhandene Feldidentität und lehnt eine strukturelle Änderung (`E_UNSUPPORTED`) ab, statt
eine Abfrage neu zu erstellen.

---

## 2. Was das Profil für vorhandene Dokumente darstellen kann

Dieser Abschnitt hält das Dokumentenspeicher- und Compilerverhalten fest, das das
Bearbeitungsprofil bewahrt. Das eigenständige Profil teilt die Engine-Grundprimitive, nutzt
aber dieses Dokumentmodell nicht; nichts hier schränkt die eigenständige Sprache ein.

### 2.1 Der Abfragegraph

Ein Dokument speichert einen Graphen von `RptqQuery`-Zeilen. Jede Abfrage besitzt:

- null oder mehr `RptqQueryTable`-Zeilen, jede mit einem Alias und entweder einer
  `RptqDatabaseSchemaTable` (einer physischen Tabelle in der `inDatabase` dieser Abfrage)
  oder einer `upstreamQuery` (einem anderen Berichtsknoten);
- ein `RptqQueryField` pro Schemafeld jeder eingeschlossenen Tabelle;
- null oder mehr `RptqQueryLinks` (je eine Join-Bedingung: ein linkes Feld, ein rechtes Feld
  und ein `MADLinkType`);
- null oder mehr `RptqQueryPredicate`-Zeilen (eine linke Seite, ein Vergleichsoperator und
  eine rechte Seite, die ein Feld oder ein gespeicherter Wert-String ist; Prädikate sind
  AND-verknüpft);
- null oder mehr `RptqQueryGroup`-Zeilen (ein Feld, eine Sortierrichtung, ein Gewicht und die
  Gruppenkopf-/Fußabschnitte des Berichts);
- einen `sqlSourceText` (Herkunft des zuletzt angewendeten SQL-Eingabetexts), `override` und
  `overrideText` sowie einen `cachedText`-Platz.

Die Entitäten und Spalten sind in `MAD/Source/rptq/store/MADStoreSchema.m` deklariert. Die
Join-Typen stehen in `MAD/Source/MADQueryLinkType.h`; die Prädikatoperatoren in
`MAD/Source/MADPredicateOperator.h`.

Eine **Quellabfrage** (ein Blatt) hat eine `inDatabase`, null oder mehr physische Tabellen und
(im Bearbeitungsprofil) genau eine Tabelle. Eine **zusammensetzende Abfrage** hat
Abfragetabellen, deren `upstreamQuery` auf andere Abfragen zeigt, null oder mehr Links und
Ausgabefelder. Eine Abfrage mit sowohl einer Quelle als auch einer vorgelagerten Eingabe oder
mit keinem von beiden wird von `madql save` nicht erstellt und liegt außerhalb des
Bearbeitungsprofils; `emit` lehnt ein Blatt ohne Tabelle, mit mehr als einer Tabelle oder mit
Links ab sowie eine zusammensetzende Abfrage ohne Eingabe, ohne Ausgabe oder mit nicht
reduzierbarem Join-Baum (§6.1). Der Graph muss azyklisch sein. Ein üblicher Bericht mit einer
Abfrage hat keine `RptqDocument.rootQuery`; seine Standard-Blattabfrage ist die Wurzel des
Berichts. Eine Komposition hat eine gespeicherte Wurzelabfrage.

### 2.2 Blattausgaben, aktive Felder und gespeicherte Projektionen

Eine Blattabfrage hat keine gespeicherte `SELECT`-Liste. Ihr erzeugtes `SELECT` ist die Menge
der Felder, die die Datenelemente, Aggregat-Elemente, Barcode-Elemente, Links, Gruppen und
nachgelagerten Verbraucher des Berichts verlangen — `MADQueryActiveQueryFields` — und die
Spaltennamen sind erzeugte `"<queryAlias>"."<schemaField>"`-Aliase, sortiert nach dem Alias
(`MADQuerySelectExpressionActiveFields`). Die Alle-Felder-Form ist eine Designer-Vorschau;
Refresh nutzt die aktive Menge. Die Spalten `outputKey`/`outputIndex` existieren auf jeder
Feldzeile, aber der Blatt-Compiler ignoriert sie; es gibt keine Blattausgabeliste, die er
berücksichtigt.

Eine zusammensetzende Abfrage hat eine Ausgabeliste: Ihr `SELECT` ist
`orderedOutputFieldsWithError:`, die Felder mit nicht-leerem `outputKey`, geordnet nach
`outputIndex`, jedes unter diesem Schlüssel emittiert (`MAD/Source/MADQueryFull.m`).

Daher kompiliert ein Blatt ohne aktive Felder (kein Layout, Link, keine Gruppe oder
Elternanforderung) ein leeres SELECT, und Refresh schlägt mit Code 5774 fehl ("Empty query
while using only active fields"); es gibt nicht jede Schemaspalte zurück. Ein Blattprädikat
fügt allein keine Ergebnisspalte hinzu; ein zusammensetzendes Prädikat verlangt, dass das Kind
seinen Operanden projiziert, daher fügt der Refresh-Durchlauf ihn zu den erforderlichen
Feldern hinzu.

#### 2.2.1 Blattprojektion in MADQL 1

MADQL 1 akzeptiert kein `SELECT *`: Der Parser lehnt es mit `E_UNSUPPORTED` ab. Das
Bearbeitungsprofil verlangt, dass ein Blattprogramm jedes erfasste Schemafeld genau einmal in
beliebiger Reihenfolge auflistet; `save` speichert ein `RptqQueryField` pro Schemafeld, und
`emit` schreibt sie in kanonischer Feldnamenreihenfolge. Die Laufzeitspalten des gespeicherten
Dokuments sind weiterhin die aktiv-plus-erforderlichen Felder aus §2.2, nicht die
geschriebene Programmreihenfolge: Das erzeugte Tabellenlayout bindet die Ausgabefelder von
links nach rechts in der Ausgabereihenfolge des Programms, und Refresh wählt die Felder, die
Layout, Links, Gruppen und Eltern verlangen.

Schreibweisen, die einen SQL-Leser irreführen:

| Schreibweise | Was es ist | Warum es irreführt |
| --- | --- | --- |
| `SELECT *` | Mit `E_UNSUPPORTED` abgelehnt | SQL-Leser erwarten alle Spalten; MADQL verlangt explizite Ausgaben |
| `FROM q21` | Eine vorgelagerte Abfrageeingabe, keine Tabelle | Sieht wie ein Tabellenname aus |
| `field AS key` | Eine Ausgabeschlüsselbindung (zusammensetzend; Blatt-Aliase werden nicht bewahrt) | Sieht wie ein SQL-Ausdrucksalias aus |
| `WHERE n = 1` | Ein gespeicherter Wert-String, numerisch wirkend ohne Anführungszeichen emittiert | SQL-Leser erwarten numerische Typisierung |
| `JOIN ... ON a = b` | Eine Gleichheit in einer Graphkante | SQL-Leser erwarten beliebige Join-Prädikate |
| Kein `GROUP BY` | Gruppen sind Layoutzustand, kein Abfragetext | SQL-Leser erwarten Gruppierung in der Anweisung |

#### 2.2.2 Ein Blatt mit Layout, Gruppe und Elternanforderung

Nehmen wir eine `Customer`-Tabelle mit `CustomerID`, `CompanyName`, `City`, `Phone` und
`Country`. Das Layout des Blatts zeigt `CompanyName` im Report Detail; die Abfrage gruppiert
nach `City`; ein zusammensetzendes Elternteil verknüpft auf `CustomerID`.

Die Engine wählt `CompanyName`, weil die Datenbeschriftung darauf verweist, `City`, weil die
Gruppe darauf verweist, und `CustomerID`, weil das Join-Feld des Elternteils ein
erforderliches Feld ist. `Phone` und `Country` sind nicht aktiv und kein Verbraucher verlangt
sie. Das Blatt-SQL sind die erzeugten Aliase `"Customer0"."City"`,
`"Customer0"."CompanyName"` und `"Customer0"."CustomerID"`, sortiert nach dem vollen Alias.
Das Ergebnis legt diese drei Spalten unter diesen Schlüsseln offen.

Fügen Sie eine Datenbeschriftung für `Phone` hinzu: Sie tritt der aktiven Menge und dem
Ergebnis bei, in diesem Ein-Tabellen-Beispiel nach `CustomerID` angehängt. Entfernen Sie die
`CompanyName`-Beschriftung: `CompanyName` fällt nur heraus, wenn kein Element, Link, keine
Gruppe oder kein Elternteil es verlangt. Entfernen Sie die `City`-Gruppe: `City` fällt heraus,
sofern nichts anderes darauf verweist. Entfernen Sie `CustomerID` aus dem Join des
Elternteils: Das Blatt kann aufhören, es auszuwählen, und die Elternreferenz muss mitgehen.
Ohne jedes Layout macht die Gruppe `City` weiterhin aktiv und die Elternanforderung
`CustomerID` weiterhin aktiv; ohne Layout, Gruppe, Link oder Elternanforderung ist die aktive
Menge leer und Refresh schlägt mit Code 5774 fehl.

#### 2.2.3 Die Feldauswahlmodi

| Modus | Was ausgewählt wird | Wo er genutzt wird | Für Verbraucher adressierbar |
| --- | --- | --- | --- |
| Aktiv plus erforderlich (Refresh) | Elemente, Links, Gruppen und nachgelagerte erforderliche Felder | `MADQueryFull` mit `onlyActiveFields:YES`; Refresh | Jede ausgewählte Spalte im Blattergebnis |
| Alle Felder | Jedes Feld jeder Abfragetabelle | Designer-Vorschau; `serve`-`query`-Rückfall; `SQLOnlyActiveFields:NO` | Nein; es ist nicht das Refreshergebnis |
| Explizite geordnete Ausgaben (eigenständig) | Öffentliche Ausgaben; private Felder bleiben intern | Eigenständiger Ausführer | Nur die Ausgaben |

#### 2.2.4 Das effektive Schema finden

Die effektiven Spalten eines Blatts hängen vom Dokumentkontext ab: seinen Layout-Elementen,
Links, Gruppen und den erforderlichen Feldern des Elternteils. Programmtext ist kein Schema.

| Oberfläche | Was sie meldet | Ist es das effektive Schema? |
| --- | --- | --- |
| einmaliges `mad describe --query N` | Die kompilierten Aktivfeld-Spalten/-Ausgabeschlüssel eines Blatts aus `MADQueryFull` (erzeugte Abfrage-Alias-Schlüssel wie `"Customer0"."City"`; `table` trägt den gespeicherten Schema-Tabellennamen, plus erfasste Schema-Tabellen); die geordneten Ausgaben eines zusammensetzenden Knotens | Nein; es ist die kompilierte/aktive Projektion (Blatt) oder deklarierte Ausgaben (zusammensetzend), nicht die neutrale Kandidatenmenge oder das bewahrte Ergebnisschema |
| `serve` `describe` mit `query` | Jedes Tabellenfeld eines Blatts unter Schlüsseln des gespeicherten Alias (`<alias>.<field>`; `table` trägt den gespeicherten Alias), oder die geordneten Ausgaben eines zusammensetzenden Knotens; funktioniert vor jedem Refresh | Nein für ein Blatt; es ist die Kandidatenfeldliste, nicht die aktive Refresh-Auswahl oder die Ergebnisspalten |
| `layout-model --query N` | Abschnitte, Elemente, Feldbindungen | Nein; sie zeigt, welche Felder das Layout auswählt, nicht die Ergebnisspalten |
| `node-result --query N` | Die tatsächlichen `columns` und `rows` des bewahrten Ergebnisses | Ja, nach einem Refresh; maßgeblich für ein Blatt und einen Knoten |
| `export --query N --format json` | Die tatsächlichen Spalten und Zeilen des Knotens | Ja; `json-report` ist nur für die Wurzel |
| einmaliges `mad query --query N` | Aktivfeld-SQL für ein Blatt | Das SQL, kein Schema; es kann leer sein |
| `serve` `query` | Zuerst Alle-Felder-SQL, dann Aktiv-SQL-Rückfall | Nein; der Rückfall ist eine Vorschau, nicht die Refresh-Abfrage |

Einmaliges `mad describe --query N` leitet die Spalten eines Blatts aus der kompilierten
Aktivfeld-Abfrage (`MADQueryFull -copySQLWithManagedObjectContext:`) ab und meldet erzeugte
Abfrage-Alias-Schlüssel wie `"Customer0"."City"`; das `table`-Feld der Spalte trägt den
gespeicherten Schema-Tabellennamen, nicht diesen Schlüssel. `serve` `describe` mit `query`
meldet stattdessen jedes Feld der Abfragetabellen des Blatts unter Schlüsseln des gespeicherten
Alias wie `Customer.City`, und sein `table`-Feld trägt den gespeicherten Alias; ein
zusammensetzender Knoten meldet auf beiden Oberflächen geordnete Ausgaben (das `table`-Feld ist
auf `serve` der Name der vorgelagerten Abfrage). Keine Oberfläche ist das effektive oder
bewahrte Ergebnisschema. Die Leseoperation, die tatsächliche Ergebnisspaltenschlüssel und
-reihenfolge liefert, ist `node-result` oder ein Knotenexport.

#### 2.2.5 Das öffentliche Schema als Ziel (künftiges Design)

Heute hat ein Blatt keine Unterscheidung öffentlich/privat: Seine materialisierte Tabelle
enthält die aktiven und erforderlichen Felder, und ein Elternteil kann auf jedes davon
verweisen, indem es das Feld erforderlich macht. Die folgenden drei Entwürfe sind als
künftige Gestaltungsrichtung festgehalten, nicht als aktuelles Verhalten:

| Entwurf | Öffentliches Schema | Join-Schlüssel | Kosten |
| --- | --- | --- | --- |
| A. Nur Ausgaben | `outputKey`-Felder in `outputIndex`-Reihenfolge | Ein Eltern-Join-Schlüssel muss eine Ausgabe sein | Compiler-, Resolver- und `describe`/`node-result`-Änderungen; kein Hidden-Flag |
| B. Ausgaben plus versteckte Schlüssel | Ausgaben plus deklarierte private Schlüssel | Ein privater Schlüssel kann von einem Elternteil referenziert, aber nicht nach außen offengelegt werden | Braucht ein Hidden-/Projektions-Flag und Resolver-Regeln; wahrscheinlich eine Speicherrevision |
| C. Aktuell aktiv-plus-erforderlich | Das gesamte aktiv-plus-erforderliche Ergebnis | Jedes Schemafeld | Keine Änderung; kein stabiles öffentliches Schema |

Das eigenständige Profil veröffentlicht bereits nur seine expliziten Ausgaben. Ein künftiges
Bearbeitungsprofil bräuchte eindeutige Ausgabeschlüssel und eine vollständige,
duplikatfreie `outputIndex`-Ordnung; `orderedOutputFieldsWithError:` prüft derzeit nur, dass
ein nicht-leerer Schlüssel existiert. Bestehende Dokumente müssen das aktuelle Verhalten
behalten, außer der Autor entscheidet sich ausdrücklich dafür; diese Migration und das
Modus-Flag sind künftige Arbeit (§8).

### 2.3 Tabellenaliase und Eingabenamen

`RptqQueryTable` trägt einen gespeicherten Alias. SQL-Eingabe berechnet Aliase (`Invoice`,
`Invoice0`, ...) und lehnt einen freien Alias ab; das erzeugte SQL nutzt einen separaten
`queryAlias` mit Index. Das Bearbeitungsprofil von MADQL akzeptiert einen optionalen
`AS`-Alias an jeder Eingabe, speichert ihn auf der Abfragetabelle und emittiert ihn; der
Eingabe-Alias eines Blatts ist standardmäßig sein Tabellenname. `apply` verlangt, dass
Tabellenname und Alias eines Blattprogramms den gespeicherten Werten entsprechen; eine
Änderung eines von beiden ist `E_UNSUPPORTED`. Eine zusammensetzende Eingabe wird durch ihr
Kind-Abfragesymbol identifiziert und kann einen Alias haben; Eingabe-Aliase müssen innerhalb
der Abfrage eindeutig sein. Ein doppelter zusammensetzender Eingabe-Alias ist
`E_UNREPRESENTABLE`.

Das Programmsymbol einer zusammensetzenden Eingabe ist das Symbol der Kindabfrage, und eine
Feldreferenz ist `<childSymbol>.<childOutputKey>`; mit einem Alias nutzt das Programm
`<alias>.<childOutputKey>`, und der Alias wird gespeichert und emittiert.

### 2.4 Joins und Prädikate

Ein gespeicherter Link ist genau ein Feldpaar, und der Generator hängt `ON left = right` für
jeden Link-Typ an (`MAD/Source/MADQueryFull.m`). Der Speicher kann `INNER`, `EQUI`,
`NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER` und `FULL OUTER` halten. Das
Bearbeitungsprogramm akzeptiert nur `INNER`, `LEFT`, `RIGHT` und `FULL`, jeweils mit einem
`ON` und optionalem `OUTER`; andere Join-Wörter sind Syntaxfehler. Ein Blatt im
Bearbeitungsprofil liest genau eine Tabelle, hat also keine Joins; eine zusammensetzende
Abfrage verbindet jede Eingabe mit einer Gleichheit. Andere gespeicherte Link-Typen (`EQUI`,
`NATURAL`, `CROSS`) liegen außerhalb des beabsichtigten Profils; aktuelles `emit` senkt jeden
Nicht-LEFT/RIGHT/FULL-Link auf `INNER JOIN` ab, statt ihn abzulehnen (§6.4).

Ein Prädikat hat einen Operator aus `=`, `<>`, `>`, `>=`, `<`, `<=` und eine linke Seite, die
ein Feld ist. Die rechte Seite ist ein Feld oder ein gespeicherter Wert-String. Alle
Prädikate sind AND-verknüpft. Es gibt kein `OR`, `IN`, `LIKE`, `BETWEEN`, keine Funktion,
Unterabfrage, kein `NOT`, `IS NULL` oder `NULL`-Literal. Ein Wert wird als String gespeichert;
ein Programm kann einen String oder eine Zahl schreiben. Ein String-Literal mit einem
Backslash ist `E_UNREPRESENTABLE` im Bearbeitungsprofil. Kanonisches `emit` schreibt einen
numerisch wirkenden gespeicherten Wert ohne Anführungszeichen und andere Werte einfach
zitiert.

### 2.5 Gruppen sind Präsentation wie Definition

Ein `RptqQueryGroup` ist sowohl ein Sortierschlüssel auf Abfrageebene als auch der Besitzer
der Gruppenkopf-/Fußabschnitte des Berichts. Der SQL-Generator emittiert nie `GROUP BY`;
Gruppierung und Aggregation werden über der materialisierten SQLite-Tabelle berechnet. Das
Bearbeitungsprofil lehnt `GROUP BY` und Aggregat-Ausgaben in einem Programm mit
`E_UNREPRESENTABLE` ab ("use layout group bands"). `emit` lässt Gruppen aus; `apply` bewahrt
jede Gruppe und ihre Abschnitte, weil es Tabellen, Felder und Layout der Abfrage nie ändert.
Ein künftiges Profil kann `GROUP BY`/`ORDER BY` auf gespeicherte Gruppen und Abschnitte
abbilden (§8, Entscheidung 3).

### 2.6 Komposition und Berichte pro Knoten

Jeder Knoten einer Komposition ist ein vollständiger Bericht mit eigener Abfrage und eigenem
Layout; die Wurzel ist der Standardknoten des Dokuments, nicht der einzige Bericht
([Composition Reports](../composition.html)). Ein Nicht-Wurzelknoten, der keine vorgelagerte
Eingabe der Wurzel ist, ist weiterhin ein gültiger, ansehbarer Bericht. `emit` deklariert jede
Abfrage im Dokument, einschließlich Knoten außerhalb der Hülle der Wurzel. `apply` kann jede
Teilmenge der vom Programm benannten gespeicherten Abfragen anvisieren und lässt den Rest
unangetastet. Ein Knoten kann von mehr als einer Abfrage und bis zu beliebiger endlicher Tiefe
konsumiert werden; der Graph muss azyklisch sein.

---

## 3. Das Bearbeitungsprofil für vorhandene Dokumente

Das Bearbeitungsprofil ist auf dem aktuellen Master durch `check --for-save`, `madql save`,
`madql emit` und `madql apply` implementiert. Programmtext enthält keine Speicher-IDs und kein
`ID`-Schlüsselwort: Quellen und Abfragen werden durch programmlokale Symbole benannt. `save`
vergibt Speicheridentitäten und schreibt ein neues Dokument; `emit` liest ein vorhandenes
Dokument; `apply` schreibt ein neues Dokument aus einer Basis.

### 3.1 Programmbeispiele

Ein Ein-Blatt-Programm, gespeichert als `sales.mad` (passend zur SQLite-Quelle `sales`), ist:

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
```

`madql emit sales.mad` schreibt den folgenden kanonischen Text. Da ein üblicher Bericht mit
einer Abfrage keinen gespeicherten Abfragenamen hat, synthetisiert der Emitter das
Abfragesymbol `main`; da er keinen gespeicherten logischen Quellennamen hat, leitet der
Emitter das Quellensymbol vom Dateinamenstamm des Dokuments ab (`sales`). Blattfelder werden
in kanonischer Feldnamenreihenfolge (`amount`, `id`, `region`) emittiert, nicht in
Programmreihenfolge; das erzeugte Layout und die `outputs`-Liste von `save` im JSON spiegeln
für das Layout weiterhin die Ausgabereihenfolge des Programms.

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

Eine Komposition deklariert Blätter und eine zusammensetzende Wurzel:

```
MADQL 1;
SOURCE invoices;
SOURCE payments;
QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total FROM invoices AS i ORDER BY i.id ASC;
QUERY payments ON payments AS
  SELECT p.invoice_id, p.amount FROM payments AS p;
QUERY joined AS
  SELECT i.id, i.label, i.total, p.invoice_id, p.amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.id = p.invoice_id
  ORDER BY i.id ASC;
ROOT joined;
```

`madql emit` schreibt:

```
MADQL 1;
SOURCE invoices;
SOURCE payments;

QUERY invoices ON invoices AS
  SELECT i.id, i.label, i.total
  FROM invoices AS i
  ORDER BY i.id ASC;

QUERY payments ON payments AS
  SELECT p.amount, p.invoice_id
  FROM payments AS p;

QUERY joined AS
  SELECT i.id AS id, i.label AS label, i.total AS total, p.invoice_id AS invoice_id, p.amount AS amount
  FROM invoices AS i
  LEFT JOIN payments AS p ON i.id = p.invoice_id

  ORDER BY i.id ASC;

ROOT joined;
```

Hier speichert das gespeicherte Dokument die Blattabfragenamen (`invoices`, `payments`) und
den Wurzelnamen (`joined`), daher stammen die emittierten Quellensymbole von den
Blattabfragenamen; zusammensetzende Ausgaben bleiben in geschriebener Reihenfolge und die
Felder jedes Blatts stehen in kanonischer Namenreihenfolge. Die Leerzeile vor `ORDER BY` ist
die aktuelle Emitter-Formatierung.

### 3.2 Umfang und Darstellungsgrenzen

Im Umfang des Bearbeitungsprofils:

- Quellendeklarationen, Symbole, eine Wurzel, Blätter und zusammensetzende Abfragen;
- ein Blatt, das genau eine erfasste Tabelle mit allen erfassten Feldern, optionalen
  Prädikaten und höchstens einer Sortierung liest;
- eine zusammensetzende Abfrage, die deklarierte Abfragesymbole liest, jede Eingabe mit einer
  Gleichheit verknüpft, benannte Ausgaben projiziert und Prädikate sowie höchstens eine
  Sortierung trägt;
- `check --for-save`, `save` (Erstellen eines Dokuments mit generiertem Tabellenlayout),
  `emit` und `apply` gegen ein vorhandenes Dokument.

Außerhalb des Profils oder abgelehnt:

| Konstrukt | Ergebnis | Hinweise |
| --- | --- | --- |
| Blatt liest nicht genau eine Tabelle | `E_UNREPRESENTABLE` | In eine Abfrage pro Tabelle aufteilen und in einer zusammensetzenden Abfrage verknüpfen |
| Blatt lässt ein erfasstes Feld aus oder wiederholt es | `E_UNREPRESENTABLE` | Fehlende Felder werden sortiert benannt |
| Aggregat-Ausgabe oder `GROUP BY` in einer Abfrage | `E_UNREPRESENTABLE` | Dokumente aggregieren über Layout-Elemente und Gruppenbänder |
| Mehr als eine Sortierung | `E_UNREPRESENTABLE` | Eine gespeicherte Abfrage hat ein Sortierfeld |
| Doppelter Ausgabeschlüssel | `E_SYNTAX` | Diagnose des Bearbeitungsprofils |
| `SELECT *` | `E_UNSUPPORTED` | Parser-Ablehnung; Exit 6 |
| String-Literal mit Backslash | `E_UNREPRESENTABLE` | Portabler Prädikatwert kann ihn nicht sicher speichern |
| Wiederholter zusammensetzender Eingabe-Alias | `E_UNREPRESENTABLE` | Eine Dokumentabfrage kann dieselbe Eingabe nicht selbst verknüpfen |
| Zusammensetzende Joins ungleich Eingaben minus eins | `E_UNREPRESENTABLE` | Eine Gleichheit pro verknüpfter Eingabe |
| Blattwurzel mit mehreren Abfragen oder eine zusammensetzende Abfrage | `E_UNREPRESENTABLE` | Mehrere Abfragen brauchen eine zusammensetzende Wurzel |
| Anwenden einer strukturellen Änderung | `E_UNSUPPORTED` | Änderung von Tabelle, Alias, Feldern, Join, Eingabe oder Ausgabenbindung |
| Anwenden einer neuen oder entfernten Abfrage | `E_BINDING` | `apply` bewahrt vorhandene Abfrageidentitäten |
| Join-Wörter `NATURAL`, `CROSS`, `EQUI` | `E_SYNTAX` | Nicht in der Grammatik des Bearbeitungsprogramms |

Das Speichern eines Programms erstellt die Quellenzeilen, das Schema, den Abfragegraphen,
strukturelle Abschnitte für Nicht-Wurzelknoten und ein generiertes bearbeitbares
Tabellenlayout für die Wurzel: eine Titellabel im Report-Header, Spaltenüberschriften im
Page-Header und Detail-Datenfelder in der Ausgabereihenfolge des Wurzelprogramms. `save`
schreibt immer `"layout": true`; es erstellt keinen layoutfreien Bericht.

---

## 4. Konkrete Syntax für das Bearbeitungsprofil

Das Bearbeitungsprofil nutzt die Grammatik aus §0.1.1 unverändert. Es fügt kein
`ID`-Schlüsselwort, keine Speicherbezeichner-Produktion, keine `SELECT *`-Form und keine neue
Literal- oder Join-Syntax hinzu. Die semantischen Regeln unten entscheiden, ob ein geparstes
Programm darstellbar ist.

- Eine andere Version als `1` ist `E_VERSION`; ein fehlerhaftes Token oder fehlendes `AS`,
  `SELECT`, `FROM`, `;` oder `ROOT` ist `E_SYNTAX`. `SELECT *` ist `E_UNSUPPORTED`.
- `quoted`-Namen sind doppelt zitiert; ein verdoppeltes Anführungszeichen kodiert eines. Der
  dekodierte Name muss nicht leer sein und darf kein NUL, CR oder LF enthalten. Bare und
  zitierte Namen bezeichnen exakte Unicode-Skalarfolgen; der Vergleich ist
  groß-/kleinschreibungssensitiv.
- `string`-Literale sind einfach zitiert; ein verdoppeltes Anführungszeichen kodiert eines;
  NUL ist verboten. `number` ist ein optionales `-` und ASCII-Ziffern, ohne Exponent und ohne
  führende Null, außer `0`.
- Eine `input` ist ein physischer Tabellenname, wenn die Abfrage `ON <source>` deklariert, und
  sonst ein Abfragesymbol. Ein optionales `AS <name>` benennt ihren Alias; ohne es ist der
  Alias der Eingabenname. Die zwei Namensräume überlappen sich nicht innerhalb einer Abfrage.
- Die `projection` ist immer eine nicht-leere Ausgabeliste. Die Ausgaben eines Blatts müssen
  jedes erfasste Feld einmal abdecken; die Ausgaben einer zusammensetzenden Abfrage müssen
  Kind-Ausgabeschlüssel benennen. Der Parser akzeptiert Aggregate syntaktisch, und das
  Bearbeitungsprofil lehnt sie dann mit `E_UNREPRESENTABLE` ab.
- `GROUP BY` und mehrere `ORDER BY`-Begriffe parsen, und das Bearbeitungsprofil lehnt sie mit
  `E_UNREPRESENTABLE` ab. `WHERE`-Prädikate sind AND-verknüpft; `NATURAL`, `CROSS`, `EQUI`,
  `OR`, `IN`, `LIKE`, `BETWEEN`, Funktionen, Unterabfragen, `NOT`, `IS NULL` und `NULL`
  werden nicht akzeptiert.

---

## 5. Statische Semantik des Bearbeitungsprofils

Die Diagnosen des Bearbeitungsprofils kommen aus `MADCLIEditingProfile`. Sie verwenden
`E_UNREPRESENTABLE`, `E_BINDING`, `E_SYNTAX` und `E_SNAPSHOT` und tragen ein Diagnoseobjekt
mit `code`, `message`, optional `query`, optional `field` und `span` (`startByte`/`endByte`,
UTF-8-Bytes oder `null`). Eigenständiges `check`/`run`/`plan` nutzen `MADQLChecker` und dessen
Codes `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE` und `E_ROOT`, wo
zutreffend. `check --for-save` führt den eigenständigen Prüfer aus; seine
Speicherprofil-Diagnosen des Bearbeitungsprofils werden nur ausgewertet, wenn `--snapshot`
geliefert wird. Mit `--live` und ohne Snapshot wird die Darstellbarkeit nicht ausgewertet und
das Ergebnis meldet `saveable: true` mit leerem `saveDiagnostics`.

### 5.1 Namensräume, Identität und Mitgliedschaft

1. Ein Quellensymbol und ein Abfragesymbol sind programmlokale Namen. Jedes Abfragesymbol
   muss eindeutig sein (`E_SYNTAX` im Bearbeitungsprofil; `E_DUPLICATE` im eigenständigen
   Prüfer). Quellen- und Abfragesymbole sind getrennte Namensräume. Kanonische emittierte
   Abfragesymbole sind der gespeicherte Abfragename, `main` für eine einzelne unbenannte
   Berichtsabfrage oder `q<queryID>`, wenn in einem Mehr-Abfragen-Dokument unbenannt;
   doppelte Namen erhalten Nachsilben `_2`, `_3`, .... Kanonische emittierte Quellensymbole
   sind der Blattabfragename in einer Komposition, der Dateinamenstamm des Dokuments für
   einen Ein-Blatt-Bericht oder `s<queryID>` als Rückfall, mit Nachsilben bei Bedarf.
2. Es gibt keine Speicher-ID im Programm. `apply` gleicht jede Programmabfrage über den
   gespeicherten `RptqQuery.name` mit einer vorhandenen Dokumentabfrage ab; ein üblicher
   Bericht, dessen einziges Blattabfrage unbenannt ist, wird positionsbasiert abgeglichen.
   Eine Programmabfrage, die keiner vorhandenen Abfrage entspricht, ist `E_BINDING`; `apply`
   erstellt oder löscht nie eine Abfrage. Es darf eine Teilmenge der Abfragen einer
   Komposition benennen; nicht benannte Abfragen werden bewahrt. `ROOT` muss eine im Programm
   deklarierte Abfrage benennen.
3. Das Quellensymbol einer Deklaration muss eine Quelle benennen, die das Kommando auflösen
   kann: `save` verlangt eine Bindung und ein erfasstes Schema für jede deklarierte Quelle
   (aus `--snapshot`-Dateien oder Live-Erfassung); `check --for-save` verlangt `--bindings`
   plus `--live` oder `--snapshot`, wertet die Darstellbarkeitsdiagnosen des
   Bearbeitungsprofils aber nur mit `--snapshot` aus (`--live` prüft den
   eigenständigen/Katalog-Pfad und wertet die Darstellbarkeit nicht aus); `apply` verlangt,
   dass das Dokument eine Quelle dieses Namens hat (abgeleitet vom Dateinamenstamm für einen
   Ein-Blatt-Bericht oder von Blattabfragenamen in einer Komposition). Eine unbekannte Quelle
   ist `E_BINDING`; ein fehlender, unvollständiger oder nicht passender Snapshot ist
   `E_SNAPSHOT` (oder `E_INPUT` für eine unlesbare Snapshot-Datei).
4. Ein Symbol ist kein Dokumentname. `QUERY q21` liest oder schreibt `RptqQuery.name` nicht;
   `save` schreibt die Programmabfragesymbole als gespeicherte Namen für Mehr-Abfragen-
   Dokumente und lässt das Blattabfrage eines einzelnen Berichts unbenannt.
5. Vorwärtsreferenzen zwischen Abfragen sind zulässig; Abfragen werden in Abhängigkeitsfolge
   verarbeitet. Ein Zyklus ist `E_SYNTAX` im Bearbeitungsprofil und `E_CYCLE` im
   eigenständigen Prüfer.

### 5.2 Eingaben und Aliase

1. In einem Blatt ist die einzige Eingabe eine physische Tabelle der deklarierten Quelle der
   Abfrage, aufgelöst gegen das erfasste Schema dieser Quelle. Der Tabellenname muss der
   erfassten Schreibweise entsprechen; ein zitierter Name wird exakt verglichen.
2. In einer zusammensetzenden Abfrage ist jede Eingabe ein deklariertes Abfragesymbol, das
   nicht die Abfrage selbst ist und keinen Zyklus erzeugt (`E_BINDING` für ein nicht
   deklariertes Kind, `E_SYNTAX` für einen Zyklus). Eine Blatteingabe und eine
   Abfrageeingabe können sich keine `FROM`-/Join-Kette teilen.
3. Ein Eingabe-Alias ist standardmäßig der Eingabenname; ein explizites `AS <name>` wird auf
   der `RptqQueryTable` gespeichert und emittiert. Tabellenname und Alias eines Blatts sind
   in `apply` strukturell: Eine Änderung eines von beiden ist `E_UNSUPPORTED`. Der Alias
   einer zusammensetzenden Eingabe muss innerhalb der Abfrage eindeutig sein; ein
   wiederholter Alias ist `E_UNREPRESENTABLE`.
4. Jede Feldreferenz ist durch einen Eingabe-Alias qualifiziert. Eine Referenz auf einen
   Alias, der nicht in der Abfrage ist, ist `E_BINDING` (Bearbeitungsprofil) oder
   `E_REFERENCE` (eigenständiger Prüfer); ein Feld, das nicht im Schema oder in der
   Ausgabeliste dieser Eingabe ist, ist `E_BINDING` (Bearbeitung) oder `E_FIELD`
   (eigenständig).

### 5.3 Projektion

1. Die Ausgabeliste eines Blatts muss jedes erfasste Schemafeld genau einmal enthalten. Ein
   ausgelassenes Feld ist `E_UNREPRESENTABLE` und nennt die fehlenden Felder sortiert; ein
   mehrfach ausgewähltes Feld ist `E_UNREPRESENTABLE`. Eine Aggregat-Ausgabe ist
   `E_UNREPRESENTABLE`.
2. Der Schlüssel einer Blattausgabe ist ihr expliziter `AS`-Name oder der Feldname; ein
   doppelter Schlüssel ist `E_SYNTAX`. Aktuelles `save` und `emit` bewahren einen
   Blattausgabe-Alias nicht: `save` gelingt und speichert das Schemafeld unter seinem
   Feldnamen, und `emit` schreibt den Feldnamen. Verlassen Sie sich nicht auf einen
   Blatt-`AS`-Alias mit Roundtrip (§6.4).
3. Die Projektion einer zusammensetzenden Abfrage muss eine nicht-leere Ausgabeliste sein;
   jede Ausgabe ist `<input>.<childOutputKey> AS <key>` (der explizite Schlüssel oder der
   Kind-Ausgabeschlüssel). Eingabe-Alias und Kind-Ausgabeschlüssel müssen auflösen
   (`E_BINDING`); ein doppelter Schlüssel ist `E_SYNTAX`; eine Aggregat-Ausgabe ist
   `E_UNREPRESENTABLE`.
4. Die Ausgabereihenfolge ist die geschriebene Reihenfolge und wird zu
   `outputKey`/`outputIndex` auf den entsprechenden `RptqQueryField`-Zeilen. Ein Feld, das
   nur in einem Join oder Prädikat genutzt wird, ist keine Ausgabe; es bleibt eine
   Nicht-Ausgabe-Feldzeile.
5. Kanonisches `emit` sortiert die Felder eines Blatts nach Schemafeldname, dann
   Abfragefeld-Bezeichner. Es ordnet die Ausgaben einer zusammensetzenden Abfrage nach
   `outputIndex`. Das von `save` erzeugte Layout ordnet die Datenfelder der Wurzel in der
   geschriebenen Ausgabereihenfolge des Wurzelprogramms.

### 5.4 Joins

1. Ein Blatt im Bearbeitungsprofil hat keine Joins: Zwei Tabellen in einem Blatt zu
   verknüpfen ist `E_UNREPRESENTABLE`. Eine zusammensetzende Abfrage muss einen Join pro
   Eingabe nach der ersten haben (`joins.count + 1 == inputs.count`); sonst ist es
   `E_UNREPRESENTABLE`.
2. Ein Join hat genau eine Gleichheit, `left = right`; beide Seiten sind Felder, und beide
   müssen zu Kind-Ausgabeschlüsseln auflösen. Die Join-Arten sind `INNER`, `LEFT`, `RIGHT`
   und `FULL`; `OUTER` wird nach `LEFT`, `RIGHT` oder `FULL` akzeptiert und von `emit`
   ausgelassen. Andere Join-Wörter sind `E_SYNTAX` in einem Programm.
3. Ein Link im Dokument, der einen anderen gespeicherten Typ nutzt (`EQUI`, `NATURAL`,
   `CROSS`), liegt außerhalb des beabsichtigten Profils; aktuelles `emit` senkt ihn auf
   `INNER JOIN` ab. Der Graph muss azyklisch sein; Zyklen sind `E_SYNTAX` (Bearbeitung) oder
   `E_CYCLE` (eigenständig).
4. Jede Eingabe ist durch die `FROM`-/Join-Kette konstruktiv verbunden; die Grammatik hat
   keinen Kommajoin und keinen Cross-Join. `apply` lehnt jede Änderung an Eingaben, Joins
   oder Ausgabenbindungen einer zusammensetzenden Abfrage ab (`E_UNSUPPORTED`).

### 5.5 Prädikate

1. Jedes Prädikat ist `field operator (field | literal)`. Das linke Feld und ein rechtes
   Feld lösen gegen Alias und Schemafeld (Blatt) oder Kind-Ausgabeschlüssel (zusammensetzend)
   auf. Ein Literal ist ein String oder eine Zahl; seine gespeicherte Form ist der dekodierte
   String. Ein String-Literal mit einem Backslash ist `E_UNREPRESENTABLE` im
   Bearbeitungsprofil.
2. Prädikate werden in geschriebener Reihenfolge AND-verknüpft, und doppelte Prädikate sind
   redundant, keine Fehler. Es gibt kein `OR`, `IN`, `LIKE`, `BETWEEN`, keine Funktion,
   Unterabfrage, kein `NOT`, `IS NULL` oder `NULL`-Literal.
3. Ein Prädikat, dessen Operanden nicht treu verglichen werden können, ist `E_TYPE` in einer
   zusammensetzenden Abfrage; ein Blattprädikat folgt dem Vergleich seines Treibers. `apply`
   ersetzt alle Prädikate jeder bearbeiteten Abfrage und bindet sie an die vorhandenen
   Feldzeilen. Die gespeicherte Reihenfolge ist die Programmreihenfolge.
4. `ORDER BY` akzeptiert im Bearbeitungsprofil höchstens eine Sortierung; mehr ist
   `E_UNREPRESENTABLE`. Sein Feld muss zu einem erfassten Feld (Blatt) oder
   Kind-Ausgabeschlüssel (zusammensetzend) auflösen, sonst `E_BINDING`. `ASC` ist
   Standard; `emit` schreibt immer `ASC` oder `DESC`.
5. Aktuelles `emit` schreibt jedes Prädikat in Klammern; der MADQL-Parser akzeptiert keine
   geklammerten Prädikate. `emit` schlägt daher mit `E_INTERNAL` (Exit 9) fehl und schreibt
   keinen Text für ein Dokument mit einem Prädikat (§6.1).

### 5.6 Wurzel und Erreichbarkeit

1. Genau ein `ROOT <query symbol>;` ist erforderlich, und das Symbol muss eine deklarierte
   Abfrage benennen (`E_BINDING` im Bearbeitungsprofil; `E_ROOT` im eigenständigen Prüfer).
2. Ein Ein-Abfrage-Programm muss ein Blatt sein (`QUERY ... ON ...`); eine einzelne
   zusammensetzende Abfrage ist `E_UNREPRESENTABLE`. Ein Programm mit mehreren Abfragen muss
   eine zusammensetzende Wurzel haben; eine Blattwurzel mit mehreren Abfragen ist
   `E_UNREPRESENTABLE`.
3. Eine Abfrage, die nicht vorgelagert zur Wurzel ist, ist zulässig und unabhängig ansehbar
   (§2.6); `emit` deklariert sie, und `apply` kann sie wie jede andere Abfrage anvisieren
   oder bewahren. Eine Abfrage kann mehrere Verbraucher speisen. Der Graph muss azyklisch
   sein.
4. In einem üblichen Ein-Abfrage-Bericht gibt es keine gespeicherte Wurzelzeile; `emit`
   benennt die Standard-Blattabfrage als `ROOT main;` und `apply` bewahrt den
   wurzellosen Zustand. In einer Komposition wird die gespeicherte Wurzel bewahrt; `apply`
   ändert sie nicht. Das Anwenden eines Programms, das versucht, die Wurzelform zu ändern,
   wird durch die Programmprüfungen oben abgelehnt.

### 5.7 Offline- und gebundene Prüfungen

| Kommando | Liest | Schreibt | Prüfungen und Verbindungen |
| --- | --- | --- | --- |
| `run` / `madql run` | Programm, Bindungen oder Dokument | Zeilen oder Datei | Grammatik, Symbole, Referenzen, Ausgaben, Live-Felder/-Typen, Zugangsdaten; verbindet |
| `check` / `madql check` | Programm, optionale Bindungen/Dokument | nichts | Graphprüfungen; `--live` oder Snapshot ergänzt Dokument-/Katalogprüfungen; `--for-save` braucht `--bindings` plus `--live` oder `--snapshot` und wertet die Save-Profil-Darstellbarkeit nur mit `--snapshot` aus |
| `plan` / `madql plan` | Programm, Bindungen oder Dokument | nichts | Ausführungsstufen und SQL; keine Zeilen; `--live` optional |
| `madql save` | Programm, Bindungen, Snapshots oder Live-Metadaten | neues `.mad` | Parsen, Bindungen, erfasstes Schema, Diagnosen des Bearbeitungsprofils, erzeugtes Layout; Live-Erfassung verbindet für Passwortquellen |
| `madql emit` | `.mad` | Text nach stdout oder `--out` | offline; Profil-/Form- und kanonische Selbstprüfung; keine Zugangsdaten |
| `madql apply` | Programm, Basis-`.mad` | neues `.mad` | offline; vom Dokument geliefertes Schema, Diagnosen des Bearbeitungsprofils, Strukturprüfungen, optionales `--if-match`; keine Zugangsdaten oder Bindungen |

`check --for-save` meldet `saveable` und `saveDiagnostics` und ergänzt `save-profile` in
`checksPerformed`. Seine Save-Profil-Darstellbarkeitsdiagnosen werden nur ausgewertet, wenn
`--snapshot` geliefert wird; mit `--live` und ohne Snapshot führt `check --for-save` die
eigenständigen/Katalog-Prüfungen aus, wertet die Darstellbarkeit nicht aus und meldet
`saveable: true` mit leerem `saveDiagnostics` (ein Programm mit Teilprojektion endet mit 0).
Ohne `--bindings` oder `--against` meldet `check` `level: "graph"`; mit Bindungen, aber ohne
Katalog meldet es `documentChecks: "pending"`. Der Snapshot-Modus ist offline und lehnt Auth-,
`--live`- und TLS-Optionen ab; `--live` und `--snapshot` schließen sich gegenseitig aus.
Snapshots müssen vollständig sein und ihr `logicalName` muss zu einer deklarierten Quelle
passen; ein Ein-Quellen-Snapshot ohne `logicalName` erbt das einzige Quellensymbol des
Programms. `apply` führt dieselben Profilprüfungen gegen das Dokument aus und hat keinen
Force-Modus. `--param` und `--params` werden mit `E_UNSUPPORTED` abgelehnt.

---

## 6. Serialisierung, Apply und Bewahrung

`emit` und `apply` sind die Serialisierungsoperationen des Bearbeitungsprofils. Sie sind
offline; keines verbindet zu einer Quelle. `save` ist die umgekehrte Operation: Es senkt ein
geprüftes Programm in ein neues Dokument mit Quellen, Schema, Abfragegraph, Abschnitten und
einem generierten Tabellenlayout ab.

### 6.1 Kanonischer Text und Emit

`madql emit DOC [--out PATH]` schreibt ein UTF-8-Programm mit `MADQL 1;` zuerst, einem
abschließenden LF und ohne BOM. `--out PATH` schreibt die Datei atomar und ersetzt einen
vorhandenen Pfad; ohne `--out` oder mit `--out -` wird nach stdout geschrieben; `--json`
verlangt `--out PATH` und meldet `path` und `bytes` (sonst Nutzung `E_USAGE`). `emit` liest
nur das Dokument und aktualisiert nie oder schreibt keinen Cache.

Kanonische Regeln:

1. Quellendeklarationen kommen zuerst, dedupliziert nach Quellensymbol, in Erstnutzungsfolge
   unter abhängigkeitsgeordneten Abfragen; dann eine Leerzeile, falls Quellen vorhanden sind.
2. Abfragedefinitionen folgen in Abhängigkeitsfolge (vorgelagerte Abfragen vor Verbrauchern);
   die Wurzel wird zuletzt durch `ROOT <symbol>;` benannt.
3. Schlüsselwörter sind Großbuchstaben; zwei Leerzeichen Einrückung für `SELECT` und `FROM`;
   eine Deklaration pro Abfrage, getrennt durch eine Leerzeile; keine Tabulatoren; keine
   Kommentare.
4. Symbole und Bezeichner sind bar, wenn sie auf `[A-Za-z_][A-Za-z_0-9]*` passen und keine
   Schlüsselwörter sind; sonst sind sie doppelt zitiert mit verdoppelten Anführungszeichen.
5. Ein Blatt ist `QUERY <symbol> ON <source> AS` mit `SELECT <fields>` in kanonischer
   Feldreihenfolge und `FROM <table> AS <alias>`; das `AS <alias>` wird immer emittiert.
   Eine zusammensetzende Abfrage ist `QUERY <symbol> AS` mit Ausgaben nach `outputIndex`
   geordnet, `FROM <child> AS <alias>` und jedem Join `INNER|LEFT|RIGHT|FULL JOIN <child>
   AS <alias> ON <left> = <right>`; `OUTER` wird ausgelassen.
6. Ein Prädikat wird als `(<left> <op> <right>)` geschrieben, verbunden durch `AND` in
   gespeicherter Reihenfolge; ein numerisch wirkender gespeicherter Wert steht ohne
   Anführungszeichen, jeder andere Wert ist einfach zitiert mit verdoppelten
   Anführungszeichen. Aktuelles `emit` schlägt dann seine eigene Parseprüfung für jedes
   Dokument mit einem Prädikat fehl (§6.4).
7. Eine einzelne Sortierung wird als `ORDER BY <alias>.<key> ASC|DESC` geschrieben; keine
   Sortierung wird geschrieben, wenn keine gespeichert ist.
8. `emit` ignoriert Layout-Abschnitte, Elemente, Gruppen, Quellen-Endpunkte, Zugangsdaten,
   `sqlSourceText` und andere Metadaten: Es schreibt nur den Graphen.

`emit` schlägt mit `E_UNREPRESENTABLE` fehl und schreibt keinen Teiltext, wenn das Dokument
keine Abfrage hat, ein Blatt nicht genau eine Tabelle hat oder Links hat, eine
zusammensetzende Abfrage keine Eingabe oder keine Ausgaben hat oder der Join-Graph nicht auf
einen Join-Baum reduziert werden kann. Es schlägt mit `E_INTERNAL` fehl, wenn der erzeugte
Text nicht parst; der bekannte Fall ist das geklammerte Prädikat oben. Das erneute Emittieren
eines unveränderten Dokuments ist deterministisch; das erneute Anwenden eines unveränderten
emittierten Blattprogramms ist ein No-op.

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`:

1. Parst das Programm, öffnet `DOC` offline, leitet Quellenbeschreibungen und erfasste
   Schemata aus dem Dokument ab (keine `--bindings`, Zugangsdaten oder Quellenverbindung)
   und führt die Prüfungen des Bearbeitungsprofils aus.
2. Lehnt `--out` gleich `--against` ab (Nutzung), ein vorhandenes `NEW` (`E_CONFLICT`) und
   einen nicht passenden `--if-match`-SHA-256 der Eingabebytes (`E_CONFLICT`). Die Eingabe
   wird nie an Ort und Stelle verändert.
3. Gleicht jede Programmabfrage über den gespeicherten Namen mit einer vorhandenen Abfrage
   ab (einzelnes unbenanntes Blatt positionsbasiert); eine nicht zugeordnete Abfrage ist
   `E_BINDING`.
4. Prüft strukturelle Identität vor dem Schreiben: Eingabezahl, Joins, Tabellenname, Alias,
   Feldmenge und Ausgabeschlüssel eines Blatts müssen dem gespeicherten Blatt entsprechen,
   sonst `E_UNSUPPORTED`; Eingaben, Joins und Ausgabenbindungen einer zusammensetzenden
   Abfrage müssen entsprechen, sonst `E_UNSUPPORTED`.
5. Löscht und erstellt die Prädikate und die eine Sortierung jeder anvisierten Abfrage neu,
   gebunden an die vorhandenen `RptqQueryField`-Zeilen. Es löscht oder erstellt keine
   Abfragen, Tabellen, Felder, Links, Abschnitte, Gruppen oder Quellen neu.
6. Schreibt ein gestagtes temporäres Dokument neben `NEW`, liest es zurück und veröffentlicht
   es mit einer atomaren Umbenennung ohne Überschreiben. Bei jedem Fehler bleibt `NEW`
   unangetastet und `DOC` unverändert. Das Kommando aktualisiert nicht; die neue Datei hat
   keinen Cache (ein späteres `result` endet mit 4 und `E_NO_RESULT` bis `mad refresh`).
7. Mit `--json` enthält der Erfolgsbody `path`, `bytes` und `queries` (die Abfragezahl des
   Programms); er meldet keinen Diff und keine Herkunftsentscheidung.

Aktuelle Apply-Grenzen (verifiziertes Verhalten):

- Ein Blattausgabe-Alias ist ein struktureller Konflikt: Ausgabeschlüssel zu ändern oder
  hinzuzufügen ist `E_UNSUPPORTED`.
- Bei einer zusammensetzenden Abfrage enthält der gespeicherte Ausgabenvergleich jede
  Kind-Feldzeile, einschließlich Nicht-Ausgabe-Feldern. Das unveränderte Anwenden einer
  emittierten Komposition, deren zusammensetzende Abfrage eine Kind-Ausgabe auslässt,
  schlägt mit `E_UNSUPPORTED` fehl. Wenn jede Kind-Ausgabe mit ihrem gespeicherten Schlüssel
  vorhanden ist (Umbenennen über die volle Ausgabenmenge funktioniert nur, wenn alle Felder
  Ausgaben bleiben und Schlüssel eindeutig sind), gelingt unverändertes Apply.
- Das Anwenden eines Programms, das nur einige Abfragen einer Komposition benennt, gelingt
  für diese Abfragen und lässt die anderen unverändert.

### 6.3 Bewahrung

`apply` bewahrt, und der gestagte Schreibvorgang aktualisiert nie teilweise:

- jeden Layout-Abschnitt, jede Zeile, jedes Element, Typografie, Geometrie und Feldbindungen
  jeder Abfrage (`referencesQueryField`-Identitäten überleben);
- jede `RptqQueryGroup` und ihre Gruppenkopf-/Fußabschnitte;
- jede `RptqDatabase`- und `RptqDatabaseCredentals`-Zeile jeder Quelle, Endpunkte,
  Treiber-ID und Benutzername-Hinweis; Zugangsdaten werden nie in Programm- oder Ausgabetext
  kopiert;
- die Dokumentzeile, Papiergröße, Metadaten-Plist, Vorschaubild und
  erforderlichen-Fähigkeiten-Aufzeichnung;
- jede nicht vom Programm anvisierte Abfrage und IDs, Tabellenaliase, Drop-Indizes, Links,
  Feldzeilen, Ausgabeschlüssel und Ausgabereihenfolge jeder Abfrage;
- den `sqlSourceText` jeder Abfrage; anders als die früher vorgeschlagene Richtlinie löscht
  oder markiert `apply` ihn nicht als veraltet und meldet keine Herkunftsänderung.

Feldidentität ist `(Abfrage, Abfragetabelle, Schemafeld)`. Da `apply` strukturelle
Änderungen an Tabellen, Feldern, Links und Ausgabenbindungen ablehnt, kann es eine
Feldreferenz eines Layout-Elements oder ein Gruppenfeld durch eine Programmbearbeitung nicht
verwaist lassen; Prädikate und Sortierungen werden von Layout nicht referenziert. Ein
Layout-Element, das ein Feld anzeigt, überlebt mit derselben ID und Bindung eine angewendete
Prädikat- oder Sortierbearbeitung. Ein No-op-`apply` eines darstellbaren Blattdokuments
bewahrt Layout-Element-IDs, und `diff --scope all --exit-code` meldet `identical`.

### 6.4 Ablehnungen und nicht darstellbare Formen

| Bedingung | Code | Oberfläche und Verhalten |
| --- | --- | --- |
| Blatt liest nicht genau eine Tabelle oder hat einen Join | `E_UNREPRESENTABLE` | `save`/`apply`-Validierung; `check --for-save` mit `--snapshot`; `emit` lehnt ebenfalls ab |
| Blatt lässt ein erfasstes Feld aus oder wiederholt es | `E_UNREPRESENTABLE` | Fehlende Felder sortiert aufgeführt; keine Ausgabe geschrieben |
| Abfrage hat eine Aggregat-Ausgabe | `E_UNREPRESENTABLE` | Layout-Aggregat-Elemente verwenden |
| Abfrage hat `GROUP BY` | `E_UNREPRESENTABLE` | Layout-Gruppenbänder verwenden |
| Abfrage hat mehr als eine Sortierung | `E_UNREPRESENTABLE` | Gespeicherte Abfrage hat eine Sortierung; keine Ausgabe geschrieben |
| Doppelter Ausgabeschlüssel | `E_SYNTAX` | Diagnose des Bearbeitungsprofils; Exit 6 |
| `SELECT *` | `E_UNSUPPORTED` | Parser-Ablehnung; Exit 6 |
| String-Literal mit `\` | `E_UNREPRESENTABLE` | Portabler Prädikatwert kann es nicht sicher speichern |
| Wiederholter zusammensetzender Eingabe-Alias | `E_UNREPRESENTABLE` | Eine Eingabetabellenzeile pro Alias |
| Zusammensetzende Joins != Eingaben - 1 | `E_UNREPRESENTABLE` | Eine Gleichheit pro verknüpfter Eingabe |
| Blattwurzel mit mehreren Abfragen; eine zusammensetzende Abfrage | `E_UNREPRESENTABLE` | Wurzelformregel (§5.6) |
| Unbekannte Quelle, Tabelle, Feld, Abfrage, Eingabe, Prädikat oder Ordnungsfeld | `E_BINDING` | Bearbeitungsvalidierung; eigenständiger Prüfer nutzt `E_SOURCE`/`E_FIELD`/`E_REFERENCE`/`E_ROOT` |
| Doppeltes Abfragesymbol oder Graphzyklus | `E_SYNTAX` | Bearbeitungsprofil; eigenständig nutzt `E_DUPLICATE`/`E_CYCLE` |
| Strukturelle Apply-Änderung | `E_UNSUPPORTED` | Eingaben, Joins, Tabelle, Alias, Felder, Ausgabenbindungen; keine Ausgabe |
| Nicht zugeordnete Apply-Abfrage | `E_BINDING` | Keine Abfrageerstellung oder -entfernung |
| Emit-Dokument ohne Abfrage, Mehr-Tabellen-Blatt, ohne Eingabe/Ausgabe oder nicht verknüpfbarem Baum | `E_UNREPRESENTABLE` | Kein Teiltext |
| Emit-Selbstparsefehler bei geklammertem Prädikat | `E_INTERNAL` | Exit 9; kein Teiltext |
| Fehlender Snapshot, unvollständiger Snapshot oder Endpunktabweichung | `E_SNAPSHOT` | `save`/`check --for-save`-Snapshot-Validierung |
| Snapshot-Logikname nicht deklariert | `E_BINDING` | Snapshot-Validierung |
| Vorhandenes Ziel oder veraltetes `--if-match` | `E_CONFLICT` | Exit 7; Eingabe und Ziel unangetastet |

Weitere aktuelle Implementierungsgrenzen:

- Ein Blattausgabe-`AS`-Alias wird von `check --for-save` mit `--snapshot` und von `save`
  akzeptiert (eine solche Snapshot-Prüfung meldet `saveable: true`), aber von `save` nicht
  gespeichert, emittiert oder bewahrt: Das gespeicherte Blatt nutzt Schema-Feldnamen. `apply`
  sieht dann eine andere Ausgabeschlüsselmenge und lehnt es mit `E_UNSUPPORTED` ab.
- Ein Dokument mit gespeichertem Link-Typ `EQUI`, `NATURAL` oder `CROSS` liegt außerhalb des
  beabsichtigten Profils; aktuelles `emit` emittiert stillschweigend `INNER JOIN` dafür.
- Gespeicherte Abfragesortierung wird bewahrt und emittiert; die sichtbare Zeilenreihenfolge
  des Dokument-Refresh-Pfads ist durch diese Spezifikation nicht garantiert.
- Nativer SQL-Eingabetext (`sqlSourceText`) und Layoutzustand sind nicht nicht darstellbar:
  `emit` liest den kompilierten Abfragegraphen und ignoriert Layout; `apply` bewahrt beides.
  Berichtsabhängige Blattprojektion wird im Programm nicht ausgedrückt.

### 6.5 Ausgearbeitete Save -> Emit -> Apply- und Ablehnungsbeispiele

Erstellen Sie ein Offline-SQLite-Fixture und das passende Programm:

```
python3 -I - <<'PY'
import sqlite3, json
db = sqlite3.connect('sales.sqlite3')
db.executescript("CREATE TABLE sales(id INTEGER PRIMARY KEY, region TEXT, amount NUMERIC(12,2));"
                 "INSERT INTO sales VALUES (1,'North',40.00),(2,'South',60.00),(3,'North',20.00);")
db.commit(); db.close()
json.dump({"sales": {"driver": "sqlite3", "file": "sales.sqlite3"}}, open('sources.json', 'w'))
PY
cat > sales.madql <<'EOF'
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.region, s.amount FROM sales AS s ORDER BY s.id ASC;
ROOT sales;
EOF
```

Erfassen Sie das Schema und führen Sie den vollständigen Save -> Emit -> Apply-Ablauf aus:

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

Erwartetes Verhalten: `sources capture` endet mit 0 und `complete: true`; `check --for-save`
(mit dem gezeigten `--snapshot`) endet mit 0, `saveable: true` und leerem `saveDiagnostics`;
`save` endet mit 0, `layout: true`, `liveValidation: "pending"` und `outputs: ["amount", "id", "region"]` (sortierte
Schema-Feldnamen; die Datenfelder des erzeugten Layouts bleiben in Programmreihenfolge `id`,
`region`, `amount`); `emitted.madql` enthält:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

Das unveränderte Anwenden dieses Texts endet mit 0; `diff sales.mad applied.mad --scope all
--exit-code` gibt `identical` aus, Layout-Abschnitts- und Element-IDs sind unverändert, und
`mad result applied.mad` endet mit 4 und `E_NO_RESULT` bis zu einem Refresh.

Wenden Sie nun eine Prädikatbearbeitung an. Ein geändertes Programm (gleiche Felder) ist:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.amount, s.id, s.region
  FROM sales AS s
  WHERE s.region = 'North'
  ORDER BY s.amount DESC;

ROOT main;
```

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` endet mit 0;
Layout-IDs bleiben bewahrt; `mad refresh filtered.mad --json` veröffentlicht zwei Zeilen, und
`mad result filtered.mad --json` liefert Spalten `"sales0"."amount"`, `"sales0"."id"`,
`"sales0"."region"` mit Zeilen `["40.00", 1, "North"]` und `["20.00", 3, "North"]`.
`mad madql emit filtered.mad --out filtered.madql` wird derzeit abgelehnt: Exit 9 mit
`E_INTERNAL`, Meldung `The emitted program does not parse: Expected a name.`, und keine
Ausgabedatei (die Prädikat-Klammer-Grenze aus §6.1).

Ein verifiziertes nicht darstellbares Programm (fehlendes erfasstes Feld `region`) ist:

```
MADQL 1;
SOURCE sales;
QUERY sales ON sales AS
  SELECT s.id, s.amount FROM sales AS s;
ROOT sales;
```

Für dieses Programm in einer Datei `bad.madql` enden `check --for-save --bindings sources.json --snapshot
sales.schema.json` und `madql save` beide mit 6, bei `check` mit `saveable: false`,
`code: "E_UNREPRESENTABLE"`, Meldung `The query 'sales' does not select every field of
'sales'; missing: region. A stored leaf projects all fields, so a layout element can bind to
any of them.`, und `saveDiagnostics` mit `query: "sales"`, `field: "region"` und Span-Bytes
29–34; `bad.mad` wird nicht erstellt. `check --for-save --bindings sources.json --live` wertet die
Save-Profil-Diagnosen nicht aus und endet mit 0, `saveable: true` und leerem
`saveDiagnostics`.

Eine verifizierte Ablehnung einer strukturellen Bearbeitung nutzt einen geänderten
Ausgabeschlüssel:

```
MADQL 1;
SOURCE sales;

QUERY main ON sales AS
  SELECT s.id AS ident, s.region, s.amount
  FROM sales AS s
  ORDER BY s.id ASC;

ROOT main;
```

`mad madql apply changed.madql --against sales.mad --out changed.mad --json` endet mit 6,
`E_UNSUPPORTED`, Meldung `Apply cannot change the leaf 'main' fields or output keys; save a
new report instead.`, und schreibt kein `changed.mad`. Eine Änderung von Tabelle oder Alias
eines Blatts, von Eingabe/Join/Ausgabenbindung einer Komposition und von Join-Typ einer
Komposition schlagen alle auf dieselbe `E_UNSUPPORTED`-Weise fehl; ein nicht passendes
`--if-match` endet mit 7 und `E_CONFLICT` und schreibt keine Ausgabe.

Bearbeiten ist kein Rekonstruieren. `save` erstellt ein neues Dokument aus einem geprüften
Programm, Bindungen und erfasstem Schema mit speichervergebenen IDs und generiertem
Tabellenlayout. `apply` bearbeitet Prädikate und Sortierung eines vorhandenen Dokuments, ohne
Abfrageidentitäten, Layout, Gruppen, Quellen oder Metadaten zu ändern. Das Ändern eines
Quellen-Endpunkts oder Zugangsdatums ist eine CLI-/Laufzeitoperation, keine MADQL-Bearbeitung;
das Layout eines vorhandenen Dokuments zu rekonstruieren oder sein Schema zu ändern ist keine
Programmoperation.

---

## 7. Abnahmekorpus

Die Zeilen mit `Checked-in test` werden von den genannten eingecheckten Tests ausgeführt. Die
Zeilen mit `Built mad binary` wurden manuell gegen das gebaute `mad`-Binär auf dem aktuellen
Master verifiziert und haben noch keine eigenen eingecheckten Prozess-Assertions. Zeilen mit
`Future design` sind Gestaltungsziele, keine aktuellen Lücken.

| Fall | Abdeckung | Basis |
| --- | --- | --- |
| Zwei-Quellen-Demoprogramm, exakte Spalten und Zeilen, JSON-Umschlag | `CLI/Tests/run-cli-tests.sh` (Teilstring-Prüfungen) und gebautes `mad`-Binär (voller Umschlag) | Eingecheckter Test + manuelle Verifikation |
| Parser-/Prüferdiagnosen: `E_VERSION`, `E_UNSUPPORTED` für `SELECT *`, `E_DUPLICATE`, `E_CYCLE`, `E_ROOT`, `E_FIELD`, Gruppierung `E_SYNTAX`, UTF-8-Spans | `MAD/MADTests/MADQLTests.m` | Eingecheckter Test |
| Exaktes Dezimal-`SUM`/`AVG`/`MIN`/`MAX`, deklarierte Skala, 38-Ziffern-/Überlauf-/nicht-finit/Nicht-Ganzzahl-`E_UNREPRESENTABLE`, NULL-Aggregate | `MAD/MADTests/MADQLTests.m` | Eingecheckter Test |
| Lokaler Vergleich `E_TYPE`, Join-Eindeutigkeitswarnung, unabhängige-Quellen-Warnung, Zeilenobergrenze `E_LIMIT`, Paging | `MAD/MADTests/MADQLTests.m` (Zeilenobergrenze, Paging, nichtleere Warnungen) und gebautes `mad`-Binär (`E_TYPE`, Warntext) | Eingecheckter Test + manuelle Verifikation |
| Fehlende Bindung `E_SOURCE`, fehlerhafte Syntax `E_SYNTAX`, Offset ohne Wurzel-`ORDER BY` `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | Eingecheckter Test |
| Typisierte Laufzeitparameter (INTEGER, DECIMAL, TEXT, BOOLEAN, DATE/TIME/TIMESTAMP/TIMESTAMPTZ, NULL), Validierung vor der Verbindung, lokale/Quell-Bindung, Trace-Redaktion | `CLI/Tests/run-madql-select-tests.sh` und `MAD/MADTests/MADQLTests.m` | Eingecheckter Test |
| Teilweise Blattprojektion von `save`/`check --for-save --snapshot` mit `E_UNREPRESENTABLE` und keiner Datei abgelehnt | `CLI/Tests/run-authoring-tests.sh` (`save`) und gebautes `mad`-Binär (`check --for-save --snapshot`) | Eingecheckter Test + manuelle Verifikation |
| Save-Profil-Diagnosen von `check --for-save` brauchen `--snapshot`; `--live` wertet die Darstellbarkeit nicht aus (Teilprogramm meldet `saveable: true`, leeres `saveDiagnostics`) | gebautes `mad`-Binär | Manuelle Verifikation (kein eigener eingecheckter Test) |
| Einmaliges `mad describe --query N` aktive kompilierte Spalten vs. `serve` `describe` Tabellenfelder mit gespeichertem Alias | gebautes `mad`-Binär | Manuelle Verifikation (kein eigener eingecheckter Test) |
| Save, Emit, Run und unverändertes Apply bewahren Layout-IDs; `diff` meldet identisch | `CLI/Tests/run-authoring-tests.sh` | Eingecheckter Test |
| Veraltetes `--if-match` und vorhandenes Ziel sind `E_CONFLICT` ohne Ausgabe | `CLI/Tests/run-authoring-tests.sh` (veraltetes Apply, vorhandenes Save-Ziel) und gebautes `mad`-Binär (vorhandenes Apply-Ziel) | Eingecheckter Test + manuelle Verifikation |
| Kompositions-Emit (aus `compose build`) und strukturelle Join-Arten-Änderung mit `E_UNSUPPORTED` und ohne Ausgabe abgelehnt | `CLI/Tests/run-authoring-tests.sh` | Eingecheckter Test |
| Aggregat, `GROUP BY`, mehrere Sortierungen, Mehr-Tabellen-Blatt mit `E_UNREPRESENTABLE` abgelehnt | gebautes `mad`-Binär | Manuelle Verifikation |
| Prädikat von `apply` bearbeitet, Refresh filtert Zeilen, Layout-IDs bewahrt | gebautes `mad`-Binär | Manuelle Verifikation |
| Emit eines Dokuments mit Prädikat schlägt mit `E_INTERNAL` fehl; Blattausgabe-Alias nicht bewahrt; erneutes Anwenden einer emittierten Komposition, deren zusammensetzende Abfrage nur eine Teilmenge der Kind-Ausgaben projiziert, schlägt mit `E_UNSUPPORTED` fehl | gebautes `mad`-Binär | Manuelle Verifikation (aktuelle Grenze) |
| Blatt-Alias, freier Eingabe-Alias, Layout-/Feldidentität-Bewahrung, Quellen-Endpunkt-Bewahrung | gebautes `mad`-Binär | Manuelle Verifikation |
| Abfrageerstellung/-löschung über das Bearbeitungsprofil | Künftiges Design | §8 Entscheidung 2 |
| Gespeicherte explizite Blattausgabeliste und Projektionsmodus-Opt-in | Künftiges Design | §8 Entscheidungen 1 und 12 |
| `GROUP BY`/`ORDER BY`-Abbildung auf Layout-Gruppen und -Abschnitte | Künftiges Design | §8 Entscheidung 3 |
| Parameter, typisierte Literale, `NULL`/`IS NULL`, Kollationskontrollen | Künftiges Design | §8 Entscheidung 6 |
| Layout-Austausch um MADQL; endgültige vereinheitlichte Grammatik | Künftiges Design | §8 Entscheidungen 8 und Sprachrichtung |

Das Bearbeitungskorpus läuft auf derselben Engine-Revision unter Linux, Windows und nativem
macOS, wo die Engine gebaut wird. Ein Build, der nur parst, ist nicht konform: Er muss
speichern, emittieren, anwenden, wieder öffnen und das Layout bewahren, wie §6.3 verlangt.

---

## 8. Künftige MADQL-Richtung und offene Entscheidungen

Dieser Abschnitt ist künftige Gestaltungsrichtung, keine Beschreibung aktueller Lücken. Die
in dieser Datei beschriebene experimentelle MADQL-1-Syntax ist keine
Kompatibilitätszusage: Die künftige Sprache wird MADQL heißen, und sie muss den
experimentellen Abfragetext nicht akzeptieren. Der implementierte Code bleibt die Referenz
für aktuelles Verhalten und Bewahrungsgarantien, bis die neue Definition landet.

| # | Entscheidung | Aktueller experimenteller Stand | Künftige Richtung |
| --- | --- | --- | --- |
| 1 | Blattprojektion | Eigenständig explizite geordnete Ausgaben; Bearbeitungsblatt listet jedes Schemafeld | Eine gespeicherte Blattprojektionsdarstellung, eindeutige Schlüssel und stabile Ordnung definieren |
| 2 | Erstellung und IDs | `madql save` erstellt ein neues Dokument mit speichervergebenen IDs; `apply` kann Abfragen nicht erstellen/löschen | Entscheiden, ob ein künftiges Programm Abfragen erstellt oder eine Bearbeitung vorhandener Dokumente bleibt |
| 3 | Gruppierung und Präsentationsgruppen | Eigenständig `GROUP BY`/`ORDER BY` und Aggregate; Bearbeitung lehnt sie ab und bewahrt Layout-Gruppen | Gruppierung erst dann auf Layout-Gruppen/-Abschnitte abbilden, wenn das Erstellen/Entfernen von Abschnitten sicher ist |
| 4 | Join-Typen | Programm unterstützt `INNER`, `LEFT`, `RIGHT`, `FULL`; andere gespeicherte Typen werden bei Emit auf `INNER` gesenkt | Entscheiden, ob gespeicherte `EQUI`/`NATURAL`/`CROSS` abgelehnt oder explizit dargestellt werden |
| 5 | SQL-Eingabe-Herkunft | `apply` bewahrt `sqlSourceText` unangetastet und meldet nichts | Bei Änderung löschen, als veraltet markieren oder ablehnen wählen und im Ergebnis melden |
| 6 | Literaltypisierung, NULL und Kollation | Speicher hält Prädikatwerte als Strings; kein `NULL`/`IS NULL` oder Kollations-Override | Typisierte Literale, NULL und treiberbezogene Umwandlungsregeln vor Paritätsaussagen festlegen |
| 7 | Schema- und Katalogqualifizierung | Erfasstes Schema hält Tabellen-/Feldnamen; punktierte Namen sind erfasste Namen | Qualifizierte Namensschreibweise definieren, statt eine zweite Grammatik zu erfinden |
| 8 | Layout-Austausch | Layout ist nicht in MADQL; getrennte Layout-Kommandos existieren | Abfrage- und Layout-Spezifikationen getrennt halten und jeden Roundtrip schützen |
| 9 | Treiberübergreifende Gleichheit | Zusammensetzende Vergleiche nutzen lokales SQLite; untreue Vergleiche schlagen mit `E_TYPE` fehl | Explizites Scheitern beibehalten; nicht still umwandeln |
| 10 | Sprach- und Dokumentbenennung | Programmversion `MADQL 1` ist unabhängig von Engine- und Formatversionen | Maschinenlesbare Verträge versionieren und unbekannte Sprachversionen mit `E_VERSION` ablehnen |
| 11 | Öffentliche Schema-Oberfläche | Eigenständig Ausgaben; Dokumente legen aktiv-plus-erforderliche Spalten offen | Stabiles öffentliches Schema und dessen Meldung durch `describe`/`node-result`/Export definieren |
| 12 | Projektionsmodus-Opt-in | Bearbeitungsblätter nutzen stets layoutgesteuerte Alle-Felder-Abfragen | Pro-Abfrage-Flag oder explizite Deklaration mit bewusstem Opt-in und Migration entscheiden |
| 13 | Quellenbindung und Autorisierung | Bindungsdatei oder `--against` plus getrennte Zugangsdaten-Modi; Geheimnisse bleiben draußen | Bindung und Autorisierung auf jeder Oberfläche außerhalb des Programmtexts halten |
| 14 | Dokumentfreie Ausführung | Ausführer materialisiert Zwischenabfragen in isoliertem SQLite und liefert typisiertes Ergebnis | Streaming erwägen, ohne Ergebnissemantik oder Cache-Verhalten zu ändern |
| 15 | Speichern in `.mad` | `madql save` erstellt ein Dokument mit generiertem Tabellenlayout; Bindungen und Schema erforderlich | Layout-optionales oder layoutgeliefertes Speichern in der künftigen Sprache definieren |

---

## 9. Übergabezusammenfassung

- **Welche Daten legt diese Abfrage offen?** Im eigenständigen Profil die expliziten
  geordneten Ausgaben des Programms; der Aufrufer erhält typisierte Spalten, Zeilen und eine
  Zeilenzahl ohne Dokument oder Layout. Im Bearbeitungsprofil sind die Laufzeitspalten eines
  Blatts seine aktiv-plus-erforderlichen Dokumentfelder; `node-result` oder ein Knotenexport
  ist die maßgebliche Leseoperation, nicht `describe` oder der Programmtext. Zusammensetzende
  Abfragen legen ihre geordneten Ausgabeschlüssel offen.
- **Was überlebt eine Bearbeitung und erneutes Anwenden?** `emit` liest ein Dokument, ohne es
  zu ändern. `apply` schreibt ein neues Dokument, das Abfrage-IDs, unberührte Abfragen,
  Tabellen, Aliase, Feldidentitäten, Links, Ausgabeschlüssel und -reihenfolge,
  Layout-Elemente und -Bindungen, Gruppen und Gruppenabschnitte, Quellenzeilen, Endpunkte,
  Zugangsdaten, Papier, Vorschaubild, Metadaten und `sqlSourceText` bewahrt. Es ersetzt
  Prädikate und eine Sortierung an anvisierten Abfragen; strukturelle Änderungen sind
  `E_UNSUPPORTED`; eine abgelehnte Bearbeitung schreibt nichts und lässt Eingabe und Ziel
  unangetastet; das neue Dokument hat keinen Cache bis zum Refresh.
- **Was wird benötigt, bevor aus einem leeren Verzeichnis heraus erstellt werden kann?**
  `madql save` erstellt bereits einen Bericht aus einem Programm, wenn Quellenbindungen und
  ein erfasstes Schema geliefert werden, und erzeugt ein bearbeitbares Tabellenlayout.
  Layout-Erstellung sind die getrennten Layout-Kommandos; Layout-Austausch, layoutoptionale
  Berichte, Parameter und eine endgültige MADQL-Grammatik bleiben künftiges Design (§8).

---

## 10. Referenzen

- [`docs/developers/cli.md`](cli.html) — aktuelle CLI-Kommandos, Optionen, Beispiele und
  Grenzen des Bearbeitungsprofils.
- [`docs/developers/cli-spec.md`](cli-spec.html) — Kommando-, Prozess-, Ausgabe-,
  Zugangsdaten-, Layout- und Plattformverträge.
- [`docs/developers/sql-entry.md`](sql-entry.html) — der unabhängige SQL-Eingabe-Parser/-
  Compiler, den das MADQL-Bearbeitungsprofil nicht zur Ersetzung nutzt.
- [`docs/developers/data-object.md`](data-object.html) — Definitions-, Schema- und
  Ergebnismengenvertrag; Aktivfeld- und Einzelabfrage-Fakten.
- [Composition Reports](../composition.html) — jeder Knoten ist ein Bericht; die Wurzel ist
  der Standardknoten.
- [`docs/developers/data-sources.md`](data-sources.html) — Quellenidentität,
  Endpunktnormalisierung und Zugangsdatenbindung.
- `MAD/Source/rptq/store/MADStoreSchema.m` — Abfragegraph-Entitäten; das Bearbeitungsprofil
  bewahrt diese Zeilen.
- `MAD/Source/MADQueryFull.m` — Blatt- und Kompositionsabfrage-Compiler;
  `MAD/Source/MADQueryActiveQueryFields.m` — die Aktivfeldregel;
  `MAD/Source/MADOperationRefresh.m` — erforderliche Felder, die ein Elternteil einem Blatt
  auferlegt.
- `CLI/Source/Authoring/MADCLIEditingProfile.h` und `.m` — Diagnosen des Bearbeitungsprofils,
  Save-Absenkung, kanonisches Emit und Apply/Bewahrung.
- `CLI/Source/Commands/MADCLIAuthoringCommands.m` und
  `CLI/Source/Commands/MADCLIQueryCommands.m` — `check --for-save`, `madql save|emit|apply`
  und Registrierung der eigenständigen Kommandos.
- `MAD/Source/MADQL/` — Programmparser, Prüfer, Ausführer und Ergebnismodell;
  `MAD/MADTests/MADQLTests.m` — Grammatik-, Prüfer- und Ausführertests.
- `CLI/Tests/run-cli-tests.sh` und `CLI/Tests/run-authoring-tests.sh` — Prozesstests für
  eigenständiges MADQL und die Autoren-/Bearbeitungsoberfläche.
