---
layout: default
lang: de-DE
title: "MADQL (aktuelle Implementierung)"
description: "Die implementierten MADQL-Kandidat-2-Profile für eigenständige Abfragen und Revision-5-Dokumente: Grammatik, typisierte Parameter, Persistenz, kanonischer Text und die alte MADQL-1-Bearbeitungsgrenze."
---

# MADQL (aktuelle Implementierung)

**Umsetzungshinweis zu Stage 3C.** Der aktuelle `master` implementiert MADQL in drei Profilen:
das **eigenständige Profil** (§0), ausgeführt von `mad run`, `mad check`, `mad plan`, den
Aliasen `madql run|check|plan`, `mad sources list|show|test|schema` und `mad demo`; das
**moderne Dokumentprofil**, das ein modernes Kandidat-2-Programm (`SELECT`/`WITH`/
`PARAMETER`) als **Revision-5**-`.mad`-Dokument persistiert und `check --for-save`,
`madql save`, `madql emit`, `madql apply`, `refresh`/`export` von Dokumenten sowie `describe`,
`query` und `validate` antreibt; und das **alte Bearbeitungsprofil**, das weiterhin den
historischen `MADQL 1;`-Text nur für `madql save|emit|apply` und `check --for-save` akzeptiert.
Das moderne Dokumentprofil ist für die unterstützten Kandidat-2-Konstrukte verlustfrei und
lehnt nicht unterstützte Formen mit einer codierten Diagnose ab, statt sie zu nähern.
Typisierte Parameter sind für eigenständige Programme und für `refresh`/`export` moderner
Dokumente implementiert; Werte werden vor Zugangsdaten, Verbindungen, Veröffentlichung oder
Artefakterstellung validiert und nie in `.mad`, Caches, Belegen oder Logs gespeichert. Die Fähigkeit
`madql-definition` deklariert die Containerabhängigkeit (§2.1).

**Grundlagen aus Stage 3A/3B.** Die moderne Grammatik unterstützt verschachtelte `SELECT`-
Relationen, `WITH`-Definitionen, bereichsgebundene Aliase, Ausdrücke, Joins, Gruppierung,
Aggregate, `DISTINCT`, Berichtsgruppenschlüssel, Sortierung mit `NULLS FIRST`/`NULLS LAST` und
typisierte Parameter. Eigenständige Programme materialisieren Zwischenabfragen in einem
isolierten privaten SQLite-Arbeitsbereich, wenden exakte Dezimal- und NULL-Semantik an und
erzwingen `--max-rows`/`--max-bytes` je Quellabfrage, Zwischenknoten und Endergebnis (nicht als
Summen über unabhängige Blätter) sowie `--max-temp-bytes` für den Arbeitsbereich. Die
historische `MADQL 1;`-Grammatik wird von eigenständigen Befehlen oder modernen
Dokumentbefehlen nicht akzeptiert; sie ist auf das alte Bearbeitungsprofil beschränkt (§4–§5).

**SQLite-deklarierte Typen.** Der Alt-Schemaimport von SQLite bildet die `INT`-Familie auf
Integer ab, `CHAR`/`CLOB`/`TEXT` auf String, `BLOB` oder leer auf Blob, `REAL`/`FLOA`/`DOUB` auf
Double und den Marker `MAD_DECIMAL` auf Decimal. Deklarierte Typen in keiner erkannten Familie
— einschließlich `DATE`, `DATETIME`, `TIME`, `TIMESTAMP`, `MONEY` und `NUMERIC`/`DECIMAL` ohne
den Marker — fallen auf `MADDataTypeNumber` durch; die Skala bleibt erhalten, wenn vorhanden (zum
Beispiel `NUMERIC(10,2)`), während klammerfreie `DATE`/`DATETIME`/`MONEY` keinen
zeitlichen/Währungs-Marker tragen. Stage 3C interpretiert diese alten Abbildungen bewusst nicht
neu: Bestehende Berichte behalten ihre Bytes und Semantik, und ausdrückliche typisierte
zeitliche/Währungs-Semantik erfordert eine separate versionierte Migration. MADQL-Authoring
zeichnet auf, was der Katalog meldet, und lehnt unsichere numerische Prädikate ab, etwa ein
datumartiges Literal auf einer Number-Spalte, statt rohe Arithmetik auszuwerten.

**Neueste öffentliche stabile Version.** Das getaggte Release `v0.8.0` (MAD Designer 0.8.0,
Engine 9.1 r5164) enthält kein MADQL und keine Authoring-CLI: Sein `mad`-Werkzeug inspiziert,
druckt SQL, aktualisiert, exportiert und schreibt nur vorhandene `.mad`-Dokumente. Die hier
beschriebene Implementierung ist auf dem aktuellen `master` nach `v0.8.0` vorhanden und wurde
in keinem getaggten stabilen Release ausgeliefert.

Die Begleitdateien [`cli.md`](cli.html) und [`cli-spec.md`](cli-spec.html) besitzen die
Kommandos, den Prozessvertrag, Zugangsdaten, Ausgabeumschläge und Plattformadapter; diese Datei
besitzt das Programm, seine Grammatik, seine statische Semantik, seinen kanonischen Text, seine
Abbildung auf den Abfragegraphen des Dokuments und die Revision-5-Erweiterung sowie die
Persistenz-, Repräsentierbarkeits- und Erhaltungsregeln. `MUST` und `MUST NOT` beschreiben
Verhalten, das von den implementierten Profilen verlangt wird; §8 hält nur verbleibende Grenzen
und Entscheidungen fest.


**Implementierungshinweis zu Stage 3D.** Der aktuelle `master` unterstützt direkte Joins über benannte Quellen mit denselben Ergebnissen wie die expliziten verschachtelten und `WITH`-Formen, Verbundabfragen (`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), exakte skalare Funktionen, `CAST` und den vorzeichenbehafteten ganzzahligen Rest `%`. Dokumente mit diesen neuen Konstrukten schreiben Sprachversion 2 und deklarieren die Fähigkeit `madql-extended`; reine Sprachversion-1-Programme (einschließlich direkter Joins, Verschachtelung, `WITH`, Aggregate und Parameter) schreiben weiterhin Version 1 mit `madql-definition`, sodass ältere Leser sie unverändert interpretieren und erweiterte Dokumente vor jedem Schreibzugriff ablehnen. `INTERSECT ALL` und `EXCEPT ALL` werden mit `E_UNSUPPORTED · unsupported_set_variant` abgelehnt. Die neuen Wörter sind kontextabhängig und nicht reserviert; bestehende persistierte Bezeichner bleiben gültig.

---

## 0. Das eigenständige Profil

MADQL ist eine eigenständige relationale Abfragesprache über benannte, konfigurierte
Datenquellen. Mit Quellenbindungen und Autorisierung kann ein Autor auf zugängliche Relationen
verweisen, Joins und Zwischenabfragen definieren und das Programm ausführen, um ein tabellarisches
Ergebnis zu erhalten. Ein `.mad`-Dokument, ein bereits vorhandener Berichtsgraph und ein
Berichtslayout sind alle optional: Nichts davon ist erforderlich, um ein eigenständiges Programm
zu schreiben oder auszuführen.

Das Programm benennt seine Quellen; der Aufrufer bindet jeden Namen an eine konfigurierte
Datenquelle und liefert die Autorisierung. Zugangsdaten erscheinen nie im Programm. Die
expliziten Ausgaben des Programms, nicht ein Berichtslayout, bestimmen die Ergebnisspalten. Ein
`.mad` kann optional Quellenbindungen über `mad run --against DOC` liefern; zum Ausführen ist es
nicht erforderlich.

### 0.1 Durchgearbeitetes Beispiel: zwei Quellen, kein Bericht

Das folgende moderne Programm ist das, das `mad demo` schreibt. `billing` und `ledger` sind hier
SQLite-Dateien, sodass das Beispiel offline läuft; dasselbe Programm bindet an MySQL, PostgreSQL
oder SQL Server, indem `sources.json` geändert wird:

```
SELECT
    i.invoice_id,
    i.total,
    p.amount
FROM
(
    SELECT
        Invoice.InvoiceId AS invoice_id,
        Invoice.Total AS total
    FROM billing.Invoice AS Invoice
) AS i
LEFT OUTER JOIN
(
    SELECT
        Payment.InvoiceId AS invoice_id,
        Payment.Amount AS amount
    FROM ledger.Payment AS Payment
) AS p
    ON i.invoice_id = p.invoice_id
ORDER BY
    i.invoice_id ASC;
```

Der Aufrufer bindet die Quellensymbole:

```json
{"billing":{"driver":"sqlite3","file":"billing.sqlite3"},
 "ledger":{"driver":"sqlite3","file":"ledger.sqlite3"}}
```

und erstellt und startet die Offline-Demo:

```sh
mad demo --out trial
cd trial
mad run balance.madql --bindings sources.json --json
```

Mit Invoice-Zeilen `(1, 40)` und `(2, 60)` sowie Payment-Zeilen `(1, 10)`, `(1, 15)` sind die
geordneten Spalten `invoice_id`, `total`, `amount` und die Zeilen
`(1, "40.00", "10.00")`, `(1, "40.00", "15.00")`, `(2, "60.00", NULL)`:

```json
{"ok":true,"columns":[{"key":"invoice_id","encoding":"number","name":"invoice_id","type":"Integer"},{"key":"total","encoding":"string","name":"total","type":"String"},{"key":"amount","encoding":"string","name":"amount","type":"String"}],"truncated":false,"commandContractVersion":2,"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"returned":3,"command":"run","rowCount":3}
```

Die CLI besitzt den Ergebnisumschlag und den Kommandovertrag
([`cli-spec.md`](cli-spec.html)). Die Sprache legt den Vertrag fest: Quellennamen werden außerhalb
des Textes gebunden, Zugangsdaten stehen außerhalb des Textes, und die Ausgaben des Programms
bestimmen die Spalten. `mad run` akzeptiert einen Pfad oder `-` für das Programm, `--bindings
FILE` oder `--against DOC` (schließen sich aus; mit keinem davon sucht es nach `sources.json`
neben dem Programm) und getrennte Zugangsdatenmodi. Ausgabeformate sind `table`, `text`, `csv`,
`json` und `ndjson`; `--json` schreibt den Kommando-Umschlag. `--param NAME=JSON` (wiederholbar)
und `--params FILE` binden deklarierte typisierte Laufzeitparameter, validiert vor jeder
Quellverbindung; `--offset` erfordert eine ausdrückliche `ORDER BY` in der Wurzelabfrage und
scheitert andernfalls mit `E_UNSUPPORTED`. `mad run` liest oder schreibt keinen Ergebnis-Cache
eines Dokuments.

### 0.1.1 Die implementierte Grammatik

Die moderne Kandidat-2-Grammatik hat keinen `MADQL 1;`-Header: Ein Programm beginnt mit
`PARAMETER`-Deklarationen, `WITH` oder `SELECT`. Ein Konstrukt außerhalb der Grammatik ist eine
Diagnose, keine stille Näherung.

```ebnf
program        = { parameter }, query, [ ";" ] ;
parameter      = "PARAMETER", name, type, [ "NULL" ], ";" ;
type           = "INTEGER" | "DECIMAL", "(", digits, ",", digits, ")"
               | "TEXT" | "BOOLEAN" | "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" ;
query          = [ with ], union_expr, [ report_order ], [ result_order ] ;
with           = "WITH", definition, { ",", definition } ;
definition     = name, "AS", "(", query, ")" ;
union_expr     = intersect_expr, { union_op, intersect_expr } ;
union_op       = "UNION", [ "ALL" | "DISTINCT" ]
               | "EXCEPT", [ "DISTINCT" ] ;
intersect_expr = operand, { "INTERSECT", [ "DISTINCT" ], operand } ;
operand        = select_core | "(", query, ")" ;
select_core    = "SELECT", [ "DISTINCT" ], select_item, { ",", select_item },
                 "FROM", relation, { join }, [ "WHERE", expr ],
                 [ "GROUP", "BY", expr, { ",", expr } ], [ "HAVING", expr ] ;
select_item    = "*" | name, ".*" | expr, [ [ "AS" ], name ] ;
report_order   = "REPORT", "GROUP", "BY", order_key, { ",", order_key } ;
result_order   = "ORDER", "BY", order_key, { ",", order_key } ;
order_key      = table_path, [ "ASC" | "DESC" ],
                 [ "NULLS", ( "FIRST" | "LAST" ) ] ;
relation       = table_path, [ [ "AS" ], name ]
               | "(", query, ")", [ "AS" ], name
               | "(", relation, ")" ;
join           = [ "INNER" ] "JOIN", relation, "ON", expr
               | ( "LEFT" | "RIGHT" | "FULL" ), [ "OUTER" ], "JOIN", relation, "ON", expr ;
table_path     = name, { ".", name } ;
expr           = or_expr ;
or_expr        = and_expr, { "OR", and_expr } ;
and_expr       = not_expr, { "AND", not_expr } ;
not_expr       = "NOT", not_expr | predicate ;
predicate      = additive, [ comparison_op, additive
               | "IS", [ "NOT" ], "NULL"
               | [ "NOT" ], "IN", "(", expr, { ",", expr }, ")"
               | [ "NOT" ], "BETWEEN", additive, "AND", additive
               | [ "NOT" ], "LIKE", additive ] ;
additive       = multiplicative, { ( "+" | "-" ), multiplicative } ;
multiplicative = unary, { ( "*" | "/" | "%" ), unary } ;
unary          = { "+" | "-" }, primary ;
primary        = table_path | ":", parameter_name | literal | aggregate
               | coalesce | searched_case | scalar | cast
               | "(", expr, ")" ;
coalesce       = "COALESCE", "(", expr, ",", expr, { ",", expr }, ")" ;
searched_case  = "CASE", when_arm, { when_arm }, "ELSE", expr, "END" ;
when_arm       = "WHEN", expr, "THEN", expr ;
scalar         = unary_fn, "(", expr, ")"
               | "NULLIF", "(", expr, ",", expr, ")"
               | "ROUND", "(", expr, [ ",", expr ], ")"
               | "SUBSTRING", "(", expr, ",", expr, [ ",", expr ], ")" ;
unary_fn       = "ABS" | "CEILING" | "FLOOR" | "UPPER" | "LOWER" | "TRIM" | "LENGTH" ;
cast           = "CAST", "(", expr, "AS", type, ")" ;
aggregate      = "COUNT", "(", "*", ")"
               | ( "COUNT" | "SUM" | "MIN" | "MAX" | "AVG" ), "(", [ "DISTINCT" ], expr, ")" ;
literal        = "NULL" | "TRUE" | "FALSE" | integer | decimal | string
               | ( "DATE" | "TIME" | "TIMESTAMP" | "TIMESTAMPTZ" ), string ;
comparison_op  = "=" | "<>" | "<" | "<=" | ">" | ">=" ;
```

| Ziel | Erlaubte Quellarten und Prüfungen |
| --- | --- |
| `INTEGER` | Integer oder Boolean (0/1); exaktes ganzzahliges Decimal; strikter Dezimaltext im Bereich vorzeichenbehafteter 64 Bit |
| `DECIMAL(p,s)` | Integer oder Boolean; exaktes Decimal; strikter Dezimaltext; Wert muss exakt in Präzision und Skala passen (nur Auffüllen, keine verlustbehaftete Rundung) |
| `TEXT` | Text (Identität); Integer; Boolean (`TRUE`/`FALSE`); Decimal in seiner deklarierten Skala; kanonischer Date/Time/Timestamp-Text |
| `BOOLEAN` | Boolean; Integer nur 0 oder 1; Text `TRUE`/`FALSE` (ASCII-groß-/kleinschreibungsunabhängig) |
| `DATE` | Date-Identität; strikter kalendergültiger `YYYY-MM-DD`-Text |
| `TIME` | Time-Identität; strikter `HH:MM:SS[.fraction]`-Text |
| `TIMESTAMP` | Zeitzonenunabhängige Timestamp-Identität; kanonischer zeitzonenunabhängiger Text |
| `TIMESTAMPTZ` | Zeitzonenbewusste Timestamp-Identität; kanonischer Text mit Offset |

CAST behält typisiertes NULL als NULL. Ungefähre Gleitkomma- und Binäroperanden werden nie umgewandelt; ein nicht unterstütztes Quell-/Zielpaar ist `E_TYPE · unsupported_cast`, ein nicht exakt darstellbarer oder für das Ziel ungültiger Wert ist `E_UNREPRESENTABLE` (`invalid_conversion` oder `numeric_loss`).

- Kontextabhängige Wörter und Verbundabfragen. `UNION`, `ALL`, `EXCEPT`, `INTERSECT`, `CAST`, `ABS`, `CEILING`, `FLOOR`, `ROUND`, `NULLIF`, `UPPER`, `LOWER`, `TRIM`, `LENGTH` und `SUBSTRING` werden kontextabhängig erkannt und nicht reserviert; bestehende persistierte Bezeichner bleiben gültig und kanonisch unverändert. `UNION ALL` verkettet Multimengen; `UNION`/`UNION DISTINCT` und `INTERSECT`/`EXCEPT` liefern eindeutige Zeilen; `INTERSECT` bindet stärker als `UNION`/`EXCEPT`, gleiche Präzedenz ist linksassoziativ, Klammern überschreiben. `INTERSECT ALL`/`EXCEPT ALL` werden abgelehnt (`E_UNSUPPORTED · unsupported_set_variant`). Operanden brauchen gleiche Spaltenzahlen; Namen und Schlüssel stammen vom ersten Operanden; pro Position gilt ein gemeinsamer exakter Typ (Integer + Decimal wird verlustfreies Decimal mit maximaler Skala, NULL-Literale übernehmen einen bekannten kompatiblen Typ, inkompatible Arten, untypisierte NULL-Positionen und unverträgliche Zeit-Zeitzonen-Erkennung ergeben `E_TYPE`). Die Duplikaterkennung vergleicht konvertierte Werte; NULL gilt für die Mengenzugehörigkeit als gleich, Dezimalzahlen numerisch und Text exakt nach Unicode-Codepunkten ohne Trimmen, Normalisierung oder Groß-/Kleinschreibungsfaltung. Das abschließende `ORDER BY` einer Verbundabfrage darf nur sichtbare Ausgabenamen verwenden (`E_FIELD · unknown_output`).
- Exakte Skalarfunktionen, CAST und Rest. `%` ist nur für Integer zulässig (Kürzung gegen null, vorzeichenbehafteter Rest, Null-Divisor wird abgelehnt). `ABS`, `CEILING`, `FLOOR` und `ROUND` rechnen exakt mit Integer/Decimal; `ROUND` rundet halb von null weg, akzeptiert eine optionale Ganzzahl-Stellenzahl und erhält die Skala. `UPPER`/`LOWER` falten nur ASCII, `TRIM` entfernt nur U+0020, `LENGTH` zählt Unicode-Skalarwerte, `SUBSTRING` nutzt einbasige Positionen mit optionaler Länge (Start 0 oder negative Länge ist `E_TYPE`). `NULLIF` liefert typisiertes NULL bei exakter Gleichheit (numerisch nach Wert), sonst sein erstes Argument. `CAST` erhält typisiertes NULL und unterstützt die veröffentlichte Umwandlungsmatrix; Teilnummern-Texte, verlustbehaftete Verengung, Überlauf, Nicht-Boolean-zu-BOOLEAN und ungültige Zeitangaben ergeben `E_UNREPRESENTABLE` (`numeric_loss`/`invalid_conversion`). `CASE` wertet nur das gewählte Ergebnis aus und `COALESCE` endet beim ersten Nicht-NULL-Argument.

Regeln:

- UTF-8, kein BOM. Leerzeichen, Tabulator, CR und LF trennen Token; `--` beginnt einen
  Zeilenkommentar und `/* ... */` einen Blockkommentar. Ungültiges UTF-8, NUL-Bytes, ein nicht
  geschlossener Kommentar oder ein BOM ist `E_SYNTAX`.
- Schlüsselwörter sind ASCII, unterscheiden keine Groß-/Kleinschreibung und sind reserviert; die
  reservierte Menge umfasst `PARAMETER`, `WITH`, `SELECT`, `FROM`, `WHERE`, `GROUP`, `HAVING`,
  `REPORT`, `ORDER`, `ASC`, `DESC`, `NULLS`, die Join-Wörter, Operatoren, Literalwörter,
  `CASE`/`WHEN`/`THEN`/`ELSE`/`END`, `COALESCE` und die Aggregatnamen. Ein reserviertes Wort,
  das als Name verwendet wird, steht in doppelten Anführungszeichen.
- Eine bloße Kennung entspricht `[A-Za-z_][A-Za-z_0-9]*`. Eine doppelt gequotete Kennung
  verdoppelt ein eingebettetes Anführungszeichen und bezeichnet die exakt decodierte Folge; sie
  darf nicht leer sein und kein NUL, CR oder LF enthalten. Unquotiertes Namensmatching ist
  ASCII-groß-/kleinschreibungsunabhängig; gequotete Namen stimmen exakt überein.
- Zeichenketten stehen in einfachen Anführungszeichen und verdoppeln ein eingebettetes
  Anführungszeichen; NUL ist verboten. Ganzzahlen sind ASCII-Ziffern; Dezimalzahlen sind
  ASCII-Ziffern mit Bruchteil; es gibt keinen Exponenten.
- Ein Programm, das mit `MADQL 1;` oder einem anderen Versionsheader beginnt, wird mit
  `E_VERSION` abgelehnt (`MADQL has no version header; start directly with SELECT, WITH or
  PARAMETER.`). Nur eine Anweisung ist erlaubt.
- `PARAMETER name TYPE [NULL];` deklariert einen typisierten Laufzeitparameter in Reihenfolge;
  `:name` referenziert ihn. Typen sind `INTEGER`, `DECIMAL(p, s)`, `TEXT`, `BOOLEAN`, `DATE`,
  `TIME`, `TIMESTAMP` und `TIMESTAMPTZ`. Doppelte Deklarationen sind `E_DUPLICATE`.
- `WITH`-Definitionen und abgeleitete Tabellen sind lexikalisch bereichsgebunden, müssen benannt
  und über Alias referenziert werden und dürfen von mehreren Eltern geteilt werden; geteilte
  Knoten werden einmal pro Aktualisierung ausgeführt. Doppelte Namen, unbekannte Verweise und
  Zyklen sind `E_DUPLICATE`, `E_REFERENCE` und `E_CYCLE`.
- Eine Tabellenrelation verwendet einen qualifizierten Pfad `<source>.<table>` (zusätzliche
  Qualifizierer-Komponenten bleiben erhalten). Eine abgeleitete Relation erfordert einen Alias.
  Joins unterstützen `INNER`, `LEFT`, `RIGHT` und `FULL` mit optionalem `OUTER` und einer
  beliebigen booleschen `ON`-Ausdruck; `NATURAL`- und `CROSS`-Joins werden nicht unterstützt
  (`E_SYNTAX`). Eine geklammerte Relation erhält Gruppierung und ausdrückliche Klammern.
- Ausdrücke unterstützen Arithmetik (`+`, `-`, `*`, `/`, Vorzeichen), Vergleiche, `IS [NOT]
  NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT] LIKE`, `AND`, `OR`, `NOT`, `COALESCE` mit
  mindestens zwei Argumenten, `CASE WHEN ... THEN ... ELSE ... END` (ein `ELSE` ist
  erforderlich), typisierte Literale (`NULL`, `TRUE`, `FALSE`, Zeichenkette, Ganzzahl, Dezimal,
  `DATE`, `TIME`, `TIMESTAMP`, `TIMESTAMPTZ`) und Aggregate `COUNT(*)`, `COUNT([DISTINCT] expr)`,
  `SUM`/`MIN`/`MAX`/`AVG` (mit optionalem `DISTINCT`). Allgemeine Funktionsaufrufe sind
  `E_SYNTAX`.
- `REPORT GROUP BY` akzeptiert Sortierschlüssel (einen Feldpfad mit optionalem `ASC`/`DESC` und
  `NULLS FIRST`/`NULLS LAST`); es sind Präsentationsmetadaten und es führt keine relationale
  Gruppierung aus. `ORDER BY` steuert die Ergebniszeilenreihenfolge. `GROUP BY` mit Aggregaten
  führt eine relationale Gruppierung aus; `HAVING` filtert Gruppen.
- `COUNT(*)` zählt Zeilen; `COUNT(field)` zählt Nicht-NULL-Eingaben; `SUM` und `AVG` liefern
  exakte Dezimalzahlen; `MIN` und `MAX` behalten die Operandenart; `COUNT` liefert eine
  Ganzzahl. NULL-Eingaben werden von Aggregaten ignoriert, und eine vollständig NULL-Gruppe
  liefert NULL. `AVG` rundet auf sechs Dezimalstellen. Aggregation und Gruppierung werden lokal
  mit exakter Dezimalarithmetik ausgewertet, nachdem Eingaben materialisiert wurden: eine
  Eingabe mit mehr als 38 signifikanten Ziffern, ein nicht numerischer Wert in einem numerischen
  Aggregat, ein nicht darstellbares Ergebnis oder Überlauf, ein nicht endlicher Wert oder ein
  Wert, der nicht in seine Ausgabeart passt, scheitert mit `E_UNREPRESENTABLE`. Die deklarierte
  Dezimalstelle einer SQLite-Spalte ist Teil ihres Werts (`NUMERIC(12,2)` liefert `"40.00"`).
  Die Dezimal-Sortierung verwendet numerischen Vergleich, sodass `10` nach `9` sortiert.

**Lokale Vergleichssemantik.** Ein zusammensetzender/lokaler Join oder ein Prädikat vergleicht
materialisierte SQLite-Werte. Textgleichheit ist exakte Unicode-Codepunkt-Gleichheit (SQLite
`BINARY`), unabhängig von Quell-Kollationen. Beide Operanden müssen Integer/Boolean sein oder
beide text/date/time/timestamp; ein exakter Dezimal-, Gleitkomma- oder Binäroperand ist
`E_TYPE`, weil SQLite ihn nicht verlustfrei vergleichen kann, und inkompatible Arten sind
ebenfalls `E_TYPE`. Ein Blatt-Join oder -Prädikat folgt stattdessen dem Vergleich seines
Quelltreibers; SQLite-numerische Abfragen werden auf lokale Materialisierung abgesenkt, damit
alte Number-Prädikate und -Sortierungen dem lokalen Pfad folgen. MySQL hat kein `FULL JOIN`;
die Ausführung lehnt es mit `E_UNSUPPORTED` ab. Der Checker warnt, dass ein Join-Schlüssel keine
nachgewiesene Eindeutigkeit hat und dass Lesezugriffe auf mehrere Quellen unabhängig und keine
eine Transaktion sind.

Die Sprachdiagnosen verwenden `E_SYNTAX`, `E_VERSION`, `E_DUPLICATE`, `E_REFERENCE`, `E_FIELD`,
`E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`, `E_CREDENTIAL`, `E_UNREPRESENTABLE`,
`E_UNSUPPORTED`, `E_TIMEOUT`, `E_LIMIT`, `E_INPUT`, `E_OUTPUT`, `E_GENERATION`, `E_STALE` und
`E_CANCELLED`. Eine Syntax- oder semantische Diagnose trägt eine nullbasierte, Ende-exklusive
UTF-8-Bytespanne, wo eine bekannt ist. CLI-Authoring-Oberflächen ergänzen `E_SNAPSHOT`,
`E_CONFLICT`, `E_USAGE`, `E_LAYOUT` und `E_INTERNAL`. Exit-Codes gehören
[`cli-spec.md`](cli-spec.html); in dieser Datei enden Validierungs- oder Profilfehler mit 6,
Ziel- oder `--if-match`-Konflikte mit 7, Nutzungsfehler mit 1 und ein Emit-Selbstparse-Fehler mit
9.

### 0.2 Layoutunabhängige Projektion (eigenständig)

Das eigenständige Profil implementiert layoutunabhängige Projektion: Die explizite Ausgabeliste
einer Abfrage, nicht ein Berichtslayout, bestimmt, was sie offenlegt. Ein Blatt legt genau seine
aufgeführten Felder offen, unter ihren Ausgabeschlüsseln, in Reihenfolge; eine zusammensetzende
Abfrage legt ihre geordneten Ausgaben offen. Felder, die nur für Joins, Filter oder Gruppierung
benötigt werden, werden intern gelesen, sind aber nicht Teil des öffentlichen Ergebnisses.
`SELECT *` erfordert Katalogmetadaten: Offline-`check` lehnt es mit `E_UNSUPPORTED` ab, während
`run` oder `--live`/`--snapshot` es gegen den Katalog bindet. `check`/`run` durchsuchen die
Grammatik, Symbole, Verweise, Ausgaben und Bindungen (und physische Felder/Typen nur mit
`--live` oder einem Snapshot).

Das moderne Dokumentprofil persistiert dieselben expliziten geordneten öffentlichen Ausgaben als
Revision 5 (§2.2). Das alte `MADQL 1;`-Bearbeitungsprofil verlangt weiterhin, dass jedes erfasste
Schemafeld explizit aufgeführt wird, und speichert alle als Blattabfragefelder des Dokuments;
diese alte Regel ist in §2.2.1 und §4–§5 beschrieben.

### 0.3 Status und Verlauf

Der erste Vorschlag ging davon aus, dass ein Blatt eine gespeicherte `SELECT`-Liste hat. Der alte
Speicher hatte das nicht: Das erzeugte `SELECT` eines Blatts wurde von Aktivfeldern gesteuert,
und das alte Bearbeitungsprofil verlangt, dass ein Blattprogramm jedes gespeicherte Feld
benennt. Stage 3C ergänzt die Revision-5-Erweiterung, die explizite geordnete öffentliche
Ausgaben, verborgene interne Felder, Ausdrücke, Joins, Gruppierung, Sortierung,
Berichtsgruppenschlüssel und Parameterdeklarationen für moderne Dokumente speichert;
`madql save|emit|apply` und `check --for-save` verwenden jetzt diesen Pfad für modernen
Kandidat-2-Text und behalten den alten `MADQL 1;`-Pfad für vorhandene Dokumente.

| Fähigkeit | Aktueller Master | Hinweise |
| --- | --- | --- |
| Eigenständiges Parsen/Prüfen/Ausführen | **Implementiert** | `run`/`check`/`plan`, `madql`-Aliase, `demo`; Kandidat-2-Grammatik |
| Eigenständige Quellenbindung und Autorisierung | **Implementiert** | Bindungsdatei oder `--against`; getrennte Zugangsdatenmodi |
| Eigenständige typisierte Parameter, Budgets und exakte Dezimalzahlen | **Implementiert** | `--param`/`--params`, `--max-rows`/`--max-bytes`/`--max-temp-bytes`, lokale Materialisierung |
| Moderne Dokumentpersistenz | **Implementiert (Revision 5)** | `madql save`, Container 1.1 `madql-definition`, normalisierte Definitionstabellen und Brückenidentitäten |
| Modernes Dokument-Emit/Apply/Check | **Implementiert** | kanonische Ausgabe, semantischer Ausgabeabgleich, Layouterhaltung, Snapshot-/Live-`check --for-save` |
| Dokumentparameter und Veröffentlichungsidentität | **Implementiert** | `refresh`/`export --param/--params`; Beleg-Version 2 Deklarations-Digest und schlüsselgebundener Wert-Fingerabdruck |
| Altes `MADQL 1;`-Bearbeitungsprofil | **Implementiert, schmal** | `madql save|emit|apply`, `check --for-save`; eine Tabelle pro Blatt, alle Felder, Prädikate und eine Sortierung; siehe §4–§6 |
| Öffentliche stabile Version `v0.8.0` | **Nicht enthalten** | kein MADQL oder Authoring-Kommandos im getaggten Release |

Das langfristige Ziel ist unverändert: eine Multi-Quellen-Abfrage definieren, die ohne
Berichtslayout verstanden und verwendet werden kann. Die eigenständigen und modernen
Dokumentprofile liefern es heute; das alte Profil bleibt nur als vorübergehende `MADQL 1;`-Grenze
bestehen.

---

## 1. Was MADQL ist und was es nicht ist

MADQL hat drei Betriebsprofile, alle auf dem aktuellen Master implementiert. Das **eigenständige
Profil** (§0) definiert seine eigenen Abfragen; Quellennamen werden vom Aufrufer an konfigurierte
Datenquellen gebunden, und explizite Ausgaben bestimmen das Ergebnis; kein `.mad`, Berichtsgraph
oder Layout ist erforderlich. Das **moderne Dokumentprofil** (§2–§3) persistiert ein modernes
Kandidat-2-Programm in einem Revision-5-`.mad`-Dokument, gibt kanonischen Text aus der
gespeicherten Struktur aus, wendet kompatible Bearbeitungen unter Erhalt der Layoutidentität an
und führt die gespeicherte Definition bei der Aktualisierung mit typisierten Parametern aus. Das
**alte Bearbeitungsprofil** (§4–§6) bleibt die vorübergehende textuelle Projektion des
historischen `MADQL 1;`-Abfragegraphen: eine Tabelle pro Blatt mit jedem erfassten Feld,
optionale Prädikate und eine Sortierung, und eine zusammensetzende Abfrage, die gespeicherte
Kinder per Gleichheit verknüpft. Die aktuellen Dokumentbefehle sind `madql save`, `madql emit`,
`madql apply` und `check --for-save`.

| Belang | Zuständig |
| --- | --- |
| Zielgrammatik, Quellenverweise, Projektion, statische Semantik, kanonischer Text, Ergebnisform | diese Datei |
| Eigenständiger Lauf, Quellenbindungen, Autorisierung, Zugangsdaten, Ausgabeumschläge, Layout-Austausch | [`cli.md`](cli.html) und [`cli-spec.md`](cli-spec.html) |
| Abfragegraph-Abbildung und Erhaltungsregeln für die Dokumentprofile | diese Datei |
| Übersetzung eines eingefügten `SELECT` in eine Abfrage | [`sql-entry.md`](sql-entry.html) |
| Dokument- und Speicherformat, Abfragezeilenidentität, Layoutzeilen, Revision-5-Erweiterung | [die `.mad`-Formatspezifikation](../README.html), `MAD/Source/rptq/store/MADStoreSchema.m` und `MAD/Source/MADQL/MADQLDocumentPersistence.h` |

Drei Regeln gelten in jedem Profil:

1. **Kein Geheimnis oder Endpunkt steht im Programm.** Im eigenständigen Profil bindet der
   Aufrufer einen logischen Quellennamen an eine konfigurierte Quelle und liefert die
   Autorisierung. In den Dokumentprofilen benennt das Quellensymbol eine gespeicherte
   `RptqDatabase`-Zeile (oder eine Bindungsdateiquelle für `save`); das Dokument zeichnet
   nicht geheime Endpunkte auf, nie Zugangsdaten. Das Programm trägt nie einen Host, Port, eine
   Datenbank, einen Benutzernamen, ein Passwort oder eine Verbindungszeichenkette.
2. **Kein Layout steht im Programm.** Eigenständige Programme haben keines. Dokumentprofile
   erhalten das Layout, binden Layoutelemente an stabile öffentliche Ausgabefelder und drücken
   Layout nie im Programmtext aus; `save` erzeugt ein Tabellenlayout, und Layout-Austausch ist
   eine separate CLI-Oberfläche.
3. **Ausgaben sind Sache des Programms.** Moderne Programme erfordern explizite Ausgaben, und
   diese bestimmen die persistierten öffentlichen Ergebnisspalten; Felder, die nur für Joins,
   Filter, Gruppierung oder Sortierung verwendet werden, bleiben privat. Das alte
   `MADQL 1;`-Profil behält seine engere Regel „alle erfassten Felder“ für Blätter.

Die Dokumentprofile erhalten Abfrageidentität, Layout, Gruppen, Quellen und Metadaten. `save`
erstellt ein neues Dokument; `apply` schreibt eine neue Datei und bearbeitet seine Eingabe nie an
Ort und Stelle.

### 1.1 Implementierte Profile

| Fähigkeit | Eigenständiges Profil | Modernes Dokumentprofil | Altes `MADQL 1;`-Bearbeitungsprofil |
| --- | --- | --- | --- |
| Basisdokument | Optional; keines erforderlich | Von `save` erstellt; erforderlich für `emit`/`apply` | Erforderlich für `emit`/`apply`; `save` erstellt eines |
| Quellenbindung | Aufrufer bindet logische Namen an konfigurierte Quellen | Persistierte logische Quellensymbole in `RptqMADQLSource`; nicht geheime Endpunkte in vorhandenen `RptqDatabase`-Zeilen | Quellensymbole aus Blattnamen oder Dokumentstamm abgeleitet |
| Autorisierung | Aufrufer liefert Zugangsdaten außerhalb des Textes | Aufrufer liefert Zugangsdaten bei der Aktualisierung; `emit`/`apply` laufen offline | Aufrufer liefert Zugangsdaten nur für Live-Erfassung; `emit`/`apply` offline |
| Blattprojektion | Explizite geordnete Ausgaben | Explizite geordnete öffentliche Ausgaben; private Felder verborgen; `SELECT *` gegen Katalog gebunden | Explizite Liste jedes erfassten Schemafelds; Schlüssel standardmäßig Feldnamen |
| Ausdrücke, Joins, Gruppierung | Vollständige Kandidat-2-Grammatik | Persistierte Ausdruck-/Join-/Relations-/Gruppen-/Sortierbäume | Prädikate über Felder und Literalwerte; einzelne Gleichheits-Joins; Aggregate/`GROUP BY` abgelehnt |
| Parameter | Deklarierte typisierte Parameter bei `run`/`check`/`plan` | Deklarationen in `RptqMADQLParameter` persistiert; bei `refresh`/`export` geliefert; keine Vorgaben | Keine Dokument-Parameterdeklarationen; das alte `check --for-save` lehnt `--param`/`--params` mit `E_UNSUPPORTED` ab |
| Ergebnisschema | Vom Programm definiert | Öffentliche Wurzelausgaben; `describe`/`query`/`validate` melden Treiber `madql` | Aktiv-plus-erforderliche Dokumentfelder |
| Persistenz | Nur Text | Normalisierte Revision-5-Tabellen plus kanonischer Text/Digest | Alte Abfragegraph-Zeilen |
| Apply | Nicht anwendbar | Semantischer Ausgabeabgleich; Alias-/Umordnungs-/Prädikat-/Join-/Sortier-Bearbeitungen erhalten Layout und Feldidentitäten | Ersetzt Prädikate und eine Sortierung; strukturelle Änderungen abgelehnt |

Der bestehende SQL-Eingabe-Compiler wird von `madql save`/`emit`/`apply` nicht verwendet:
SQL-Eingabe ersetzt eine Abfrage durch Löschen-und-Neuerstellen und kann Layoutverweise
verwaisten lassen. Das moderne Dokumentprofil verwendet die Revision-5-Erweiterung plus stabile
Abfrage-/Feld-Brückenzeilen; das alte Profil verwendet die Fabriken des Abfragegraphen, erhält
die vorhandene Feldidentität und lehnt eine strukturelle Änderung (`E_UNSUPPORTED`) ab, statt
eine Abfrage neu zu erstellen.

---

## 2. Dokumentdarstellung und Projektion

### 2.1 Die gespeicherte Definition und der Abfragegraph

Ein altes Dokument speichert einen Graphen von `RptqQuery`-Zeilen. Jede Abfrage besitzt null
oder mehr `RptqQueryTable`-Zeilen (eine `RptqDatabaseSchemaTable` oder eine `upstreamQuery`),
ein `RptqQueryField` pro Schemafeld, `RptqQueryLinks`, UND-verknüpfte
`RptqQueryPredicate`-Zeilen, `RptqQueryGroup`-Zeilen (Feld, Richtung, Gewicht und
Berichtsgruppenabschnitte) sowie `sqlSourceText`/`override`/`overrideText`/`cachedText`. Diese
Entitäten und Spalten sind in `MAD/Source/rptq/store/MADStoreSchema.m` deklariert;
Join-Typen stehen in `MAD/Source/MADQueryLinkType.h` und Prädikatoperatoren in
`MAD/Source/MADPredicateOperator.h`.

Ein **modernes Revision-5-MADQL-Dokument** behält diesen portablen Speicher und ergänzt die
normalisierten `RptqMADQL*`-Erweiterungstabellen. `RptqMADQLProgram` hat eine Markerzeile mit
`formatVersion` (1), `languageVersion` (1), `definitionDigest` (`sha256:` plus 64
kleingeschriebene Hex-Ziffern des kanonischen Textes), `rootNodeID` und aufbewahrtem kanonischem
Text. Der normalisierte Baum speichert geordnete `RptqMADQLSource`-Symbole (jedes zeigt auf eine
nicht geheime `RptqDatabase`-Zeile), `RptqMADQLParameter`-Deklarationen,
`RptqMADQLQueryNode`-Zeilen mit stabilen Knoten-IDs (`q0`, `q1`, … in Quellenreihenfolge) und
lexikalischem Bereich, `RptqMADQLSelectItem`, `RptqMADQLRelation` (Tabellen-/abgeleitete-/Join-
Bäume mit expliziten Join-Arten, ON-Ausdrücken und Klammern), `RptqMADQLExpression`/
`ExpressionArgument` und `RptqMADQLNamePath` sowie `RptqMADQLOrderKey` (trennt Zeilen-`ORDER BY`
von `REPORT GROUP BY`). `RptqMADQLOutput` bildet die geordneten öffentlichen Ausgaben jedes
Knotens auf stabile `RptqQueryField`-Brückenzeilen ab; jeder Abfrageknoten hat außerdem eine
`RptqQuery`-Brückenzeile. Die strukturierten Zeilen sind maßgeblich; kanonischer Text ist
sekundär, wird aus den Zeilen regeneriert und bei jedem Lesen gegen den aufbewahrten Text und
Digest geprüft. Keine Zugangsdaten, Laufzeitparameterwerte, Vorgaben oder Ergebniszeilen werden
gespeichert.

Der Container schreibt Header-Minor 1 und `requirements.plist` mit `madql-definition` und
`query-composition` (siehe [Container-Kapitel](../02-container.html)); ein älterer Leser lehnt
ihn vor dem Öffnen des Speichers ab. Öffnen, Validieren oder Emittieren schreibt das Archiv nie
neu. Eine beschädigte, unvollständige, fehlende, doppelte, unbekannt-versionierte oder nicht
übereinstimmende Definition scheitert mit `MADStoreErrorInvalidMADQLDefinition` und `reason`
(`missing_program_marker`, `missing_extension_table`, `unsupported_format_version`,
`unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`,
`contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`,
dangling/cycle/mapping-Fehler); es gibt keinen Rückfall auf den alten Abfragegraphen.

### 2.2 Blattausgaben, aktive Felder und gespeicherte Projektionen

Eine alte Blattabfrage hat keine gespeicherte `SELECT`-Liste. Ihr erzeugtes `SELECT` ist die
Menge der Felder, die die Datenelemente, Aggregatelemente, Barcodeelemente, Links, Gruppen und
nachgelagerten Konsumenten des Berichts erfordern — `MADQueryActiveQueryFields` —, und
Spaltennamen sind erzeugte `"<queryAlias>"."<schemaField>"`-Aliase, sortiert nach dem Alias
(`MADQuerySelectExpressionActiveFields`). Die Alle-Felder-Form ist eine Designer-Vorschau; die
Aktualisierung verwendet die aktive Menge. Die Spalten `outputKey`/`outputIndex` existieren auf
jeder Feldzeile, aber der alte Blattcompiler ignoriert sie. Eine alte zusammensetzende Abfrage
verwendet `orderedOutputFieldsWithError:` (Felder mit nicht leerem `outputKey`, geordnet nach
`outputIndex`).

Ein moderner Revision-5-Abfrageknoten speichert `projectionMode = 1` (explizite öffentliche
Ausgaben). Seine geordneten `RptqMADQLOutput`-Zeilen definieren die öffentlichen Ergebnisspalten
in geschriebener Reihenfolge, mit stabilen Schlüsseln; Bindungen und
`RptqMADQLSelectItem`-Zeilen erhalten Aliase und Projektionsreihenfolge. Felder, die nur in
Joins, Filtern, Gruppierung, Sortierung oder Kindausgaben verwendet werden, bleiben interne
Knotenausgaben (private/verborgene Felder) und werden nie als Wurzelausgaben oder Layoutfelder
offengelegt, sofern sie nicht explizit ausgewählt wurden. Layoutelemente, Gruppen, Sortierungen,
Links, Prädikate und Formeln binden an die stabile `RptqQueryField`-Identität der öffentlichen
Wurzelausgabe; ein Element kann nicht an ein verborgenes oder internes Feld binden. Eine Wurzel
ohne öffentliche Ausgaben ist ungültig.

#### 2.2.1 Blattprojektion in MADQL 1

Das alte `MADQL 1;`-Profil akzeptiert kein `SELECT *`: Der Parser lehnt es mit `E_UNSUPPORTED`
ab. Es verlangt, dass ein Blattprogramm jedes erfasste Schemafeld genau einmal auflistet, in
beliebiger Reihenfolge; `save` speichert ein `RptqQueryField` pro Schemafeld, und `emit` schreibt
sie in kanonischer Feldnamenreihenfolge. Die Laufzeitspalten eines gespeicherten alten Dokuments
bleiben die aktiv-plus-erforderlichen Felder aus §2.2, nicht die geschriebene Programmreihenfolge:
Das erzeugte Tabellenlayout bindet die Ausgabefelder von links nach rechts in der
Ausgabereihenfolge des Programms, und die Aktualisierung wählt die Felder aus, die Layout, Links,
Gruppen und Eltern erfordern. Ein Blatt-Ausgabealias wird von `save`, `check --for-save` mit
einem Snapshot, `apply` und `emit` mit `E_UNREPRESENTABLE` abgelehnt.

Moderne Kandidat-2-Programme dürfen `SELECT *` verwenden (gegen den Katalog aufgelöst und als
Stern-Element gespeichert, nie in verborgene Spalten expandiert), explizite Ausgabealiasse,
Teilmengenprojektionen, geordnete Ausgaben, Ausdrücke, `DISTINCT`, Gruppierung und dynamische
`WITH`-/abgeleitete Relationen. `madql save` persistiert diese Ausgaben als öffentliche
Projektion; `madql apply` gleicht Ausgaben nach semantischer Identität statt nur nach
Ordinalzahl ab.

#### 2.2.2 Ein Blatt mit Layout, Gruppe und Eltern-Anforderung

Nehmen Sie ein altes `Customer`-Blatt mit den Feldern `CustomerID`, `CompanyName`, `City`, `Phone`
und `Country`; sein Layout zeigt `CompanyName`, die Abfrage gruppiert nach `City`, und ein
zusammensetzender Elternteil verknüpft über `CustomerID`. Die Engine wählt `CompanyName`
(Element), `City` (Gruppe) und `CustomerID` (vom Elternteil erforderliches Feld) und erzeugt so
die generierten Aliase `"Customer0"."City"`, `"Customer0"."CompanyName"` und
`"Customer0"."CustomerID"`, sortiert nach dem vollständigen Alias. `Phone` und `Country` sind
nicht aktiv. Das Hinzufügen eines `Phone`-Labels hängt es an die aktive Menge an; das Entfernen
von Verweisen lässt Felder fallen, sofern kein anderes Element, Link, keine Gruppe oder kein
Elternteil sie erfordert. Ohne Layout-, Gruppen-, Link- oder Elternanforderung ist die aktive
Menge leer, und die alte Aktualisierung scheitert mit Code 5774. In einem modernen
Revision-5-Dokument bindet das Layout nur an explizite öffentliche Ausgaben; das Hinzufügen einer
Ausgabe erfordert eine Programmbearbeitung und erneutes Anwenden, und eine layoutreferenzierte
Ausgabe kann nicht entfernt werden.

#### 2.2.3 Die Feldauswahlmodi

| Modus | Was ausgewählt wird | Wo er verwendet wird | Durch einen Konsumenten adressierbar |
| --- | --- | --- | --- |
| Aktiv plus erforderlich (alte Aktualisierung) | Elemente, Links, Gruppen und nachgelagerte erforderliche Felder | `MADQueryFull` mit `onlyActiveFields:YES`; alte Aktualisierung | Jede ausgewählte Spalte im Blattergebnis |
| Alle Felder | Jedes Feld jeder Abfragetabelle | Designer-Vorschau; `serve` `query`-Rückfall; `SQLOnlyActiveFields:NO` | Nein; es ist nicht das Aktualisierungsergebnis |
| Explizite geordnete öffentliche Ausgaben (eigenständig und Revision 5) | Öffentliche Ausgaben; interne/private Felder bleiben verborgen | Eigenständiger Executor; Aktualisierung, Layout und Export moderner Dokumente | Nur die öffentlichen Ausgaben |

#### 2.2.4 Das effektive Schema finden

Die effektiven Spalten eines alten Blatts hängen vom Dokumentkontext ab: seinen Layoutelementen,
Links, Gruppen und den erforderlichen Feldern des Elternteils. Die öffentlichen Spalten eines
Revision-5-Knotens sind seine gespeicherten geordneten Ausgaben.

| Oberfläche | Was sie meldet | Ist es das effektive Schema? |
| --- | --- | --- |
| Einmal-`mad describe` | Die kompilierten Aktivfeld-Spalten/-Ausgabeschlüssel eines alten Blatts; die geordneten öffentlichen Ausgaben eines zusammensetzenden oder Revision-5-Knotens; ein Revision-5-Dokument meldet `driver: "madql"` | Ja für die öffentlichen Ausgaben eines Revision-5-/zusammensetzenden Knotens; die Blattausgabe des alten Profils ist die aktive Projektion, nicht das beibehaltene Ergebnisschema |
| `serve` `describe` mit `query` | Jedes Tabellenfeld eines Blatts unter gespeicherten Alias-Schlüsseln oder die geordneten Ausgaben eines zusammensetzenden Knotens; funktioniert vor der Aktualisierung | Nein für ein Blatt; es ist die Kandidatenfeldliste, nicht die Ergebnisspalten |
| `layout-model --query N` | Abschnitte, Elemente, Feldbindungen | Nein; es zeigt, welche Felder das Layout auswählt |
| `node-result --query N` | Die tatsächlichen `columns` und `rows` des beibehaltenen Ergebnisses | Ja, nach einer Aktualisierung; maßgeblich für ein Blatt und einen Knoten |
| `export --query N --format json` | Die tatsächlichen Spalten und Zeilen des Knotens | Ja; `json-report` gilt nur für die Wurzel |
| Einmal-`mad query` | Erzeugtes SQL für eine alte/Kompositionsabfrage; kanonischer MADQL-Text mit `driver: "madql"` für ein Revision-5-Dokument | Das SQL oder kanonische Programm, kein Schema |
| `serve` `query` | Zuerst Alle-Felder-SQL, Rückfall auf aktives SQL | Nein; der Rückfall ist eine Vorschau, nicht die Aktualisierungsabfrage |

Einmal-`mad describe` leitet alte Blattspalten aus der kompilierten Aktivfeld-Abfrage ab und
meldet generierte Abfragealias-Schlüssel; `serve` `describe` meldet jedes Feld der Abfragetabellen
des Blatts unter gespeicherten Alias-Schlüsseln. Ein Revision-5-Dokument meldet `driver:
"madql"` mit seinen geordneten öffentlichen Ausgaben und lässt synthetische Ausgabetabellen aus
`tables` weg; `mad validate` validiert die gespeicherte Definition (Marker, Version, Digest,
Baum, Brücke und kanonischen Text) und bindet sie mit `--live` gegen den Live-Katalog. `mad query`
auf einem Revision-5-Dokument gibt den kanonischen MADQL-Text aus und schließt den
Brückengraphen in `--json` ein. `mad inspect` führt die gespeicherten Abfrage-Brückenzeilen für
ein Revision-5-Dokument auf und schreibt das Archiv nie neu. `node-result` oder ein
Knotenexport bleibt die maßgebliche Lesung tatsächlicher Ergebnisspalten und -reihenfolge.

#### 2.2.5 Der öffentliche-Schema-Vertrag (für Revision 5 implementiert)

Revision 5 löst die frühere öffentliche-Schema-Frage für moderne Dokumente. Jeder Knoten
speichert Projektionsmodus 1: Seine geordneten öffentlichen Ausgaben sind die einzigen nach außen
sichtbaren Spalten; interne Felder, Join-Schlüssel, Filter-/Gruppen-/Sortierausdrücke und
Kindausgaben sind privater Knotenzustand und werden nicht an der Wurzel offengelegt, sofern sie
nicht ausgewählt wurden. Alte Revision-2–4-Dokumente behalten das Verhalten
„aktiv-plus-erforderlich“ unverändert und werden nie implizit migriert.

| Design | Öffentliches Schema | Join-Schlüssel | Status |
| --- | --- | --- | --- |
| A. Nur Ausgaben | `outputKey`-Felder in `outputIndex`-Reihenfolge | Ein Eltern-Join-Schlüssel muss eine Ausgabe sein | Für Revision 5 durch B abgelöst |
| B. Ausgaben plus verborgene Schlüssel | Explizite öffentliche Ausgaben plus interne/private Felder | Private Felder können vom Knoten genutzt, aber nicht nach außen offengelegt werden | Für moderne Revision-5-Dokumente implementiert (Projektionsmodus 1) |
| C. Aktiv-plus-erforderlich | Das ganze aktiv-plus-erforderliche Ergebnis | Jedes Schemafeld | Für alte Revision-2–4-Dokumente beibehalten |

### 2.3 Tabellenaliase, Quellen und Eingabenamen

Eine alte `RptqQueryTable` trägt einen gespeicherten Alias; SQL-Eingabe berechnet Aliase, und
das erzeugte SQL verwendet einen separaten Abfragealias mit Index. Das alte Bearbeitungsprofil
akzeptiert einen optionalen `AS`-Alias bei jeder Eingabe, speichert und emittiert ihn; der
Eingabealias eines Blatts ist standardmäßig sein Tabellenname. `apply` verlangt, dass
Tabellenname und Alias eines alten Blattprogramms den gespeicherten Werten entsprechen, und
lehnt Änderungen ab. Moderne Programme persistieren logische Quellensymbole in `RptqMADQLSource`
unabhängig von Abfragenamen und Aliasen; mehrere Quellensymbole dürfen auf eine
`RptqDatabase`-Zeile auflösen (zum Beispiel `employees` und `periods`, die eine SQLite-Datei
teilen), und qualifizierte Tabellenpfade werden in `RptqMADQLNamePath` mit decodierten
Komponenten und Quote-Flags persistiert. Quellensymbole, physische Tabellenbindungen und
Wurzel-/verschachtelte Struktur sind im modernen `apply` strukturell: Hinzufügen, Entfernen oder
Neubinden wird mit `E_UNSUPPORTED` (`source_binding_change`/`structural_change`) abgelehnt.

Die Eingaben einer modernen Abfrage sind Tabellenpfade (`<source>.<table> [AS alias]`),
abgeleitete Tabellen (`(query) AS alias`) oder `WITH`-Namen; Verweise werden über Alias
qualifiziert und müssen sich innerhalb des lexikalischen Bereichs auflösen. Eingabealiasse sind
innerhalb einer Abfrage eindeutig; doppelte Aliase sind `E_DUPLICATE`/`E_SYNTAX`, je nach Fall.
Der kanonische Drucker gibt immer einen expliziten `AS`-Alias für Tabellenrelationen und
abgeleitete Relationen aus.

### 2.4 Joins und Prädikate

Der alte Speicher hält Links mit `INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER`
und `FULL OUTER`. Im alten Bearbeitungsprofil akzeptiert das Programm nur `INNER`, `LEFT`,
`RIGHT` und `FULL`, jeweils mit einer `ON`-Gleichheit (optional `OUTER`); andere Join-Wörter sind
Syntaxfehler. Gespeicherte `INNER` und `EQUI` werden als innere Joins gelesen; gespeicherte
`NATURAL`- und `CROSS`-Links werden abgelehnt (`E_UNREPRESENTABLE`), statt still als `INNER JOIN`
emittiert zu werden. Ein altes Blatt liest genau eine Tabelle und hat keine Joins; eine
zusammensetzende Abfrage verbindet jede Eingabe mit einer Gleichheit.

Ein altes Prädikat hat einen Operator (`=`, `<>`, `>`, `>=`, `<`, `<=`), ein linkes Feld und ein
rechtes Feld oder eine gespeicherte Wertzeichenkette; Prädikate werden in geschriebener
Reihenfolge UND-verknüpft. Es gibt kein `OR`, `IN`, `LIKE`, `BETWEEN`, keine Funktion, Unterabfrage,
kein `NOT`, `IS NULL` oder `NULL`-Literal in der alten Grammatik. Ein Zeichenkettenliteral mit
einem Backslash ist `E_UNREPRESENTABLE`. Das gespeicherte Prädikat behält nur die decodierte
Zeichenkette; die Ausgabe wählt die Quotierung anhand des Treibertyps des linken Felds. Ein Wert,
der mit einem numerisch typisierten linken Feld verglichen wird, muss ein sicheres SQL-numerisches
Literal sein (`[+-]?` ASCII-Ziffern mit optionalem Dezimalpunkt; kein Leerraum, keine Exponenten,
Anführungszeichen oder SQL-Syntax); andernfalls lehnen save/check/apply/emit mit
`E_UNREPRESENTABLE` ab, statt ihn ohne Quotierung einzuschleusen. Nicht numerische linke Felder
emittieren immer ein einfach gequotetes Literal, selbst wenn der Wert numerisch aussieht. Ein
Wert auf der linken Seite wird abgelehnt (`E_UNREPRESENTABLE`).

Moderne Revision-5-Programme speichern vollständige Ausdrucksbäume: Join-Relationen mit `INNER`,
`LEFT`, `RIGHT`, `FULL` (mit optionalem `OUTER`), beliebige `ON`-Ausdrücke, geklammerte
Join-Bäume und expliziten Alias pro Relation; Prädikate und Ausdrücke erhalten Literalart,
Integer-/Dezimaltext und exakte Skala, Boolean, `NULL`, zeitliche Literalart und Zeitzonentext,
Operatoren, `CASE`-Zweige, `COALESCE`-Argumente, Aggregate (mit `DISTINCT` und `*`) und
Parameterverweise. `NATURAL`- und `CROSS`-Joins stehen nicht in der modernen Grammatik
(`E_SYNTAX`). Kanonische Ausgabe druckt explizites `AS`, eindeutige Joins, notwendige Klammern
und exakte Literalschreibweise; die Struktur, nicht der Text, ist maßgeblich. Lokale Vergleiche
verwenden die Semantik aus §0.1.1; MySQL lehnt `FULL JOIN` mit `E_UNSUPPORTED` ab.

### 2.5 Gruppen sind Präsentation ebenso wie Definition

Eine alte `RptqQueryGroup` ist sowohl ein Sortierschlüssel auf Abfrageebene als auch der
Eigentümer der Kopf-/Fußabschnitte der Berichtsgruppe. Der alte SQL-Generator emittiert nie
`GROUP BY`; Gruppierung und Aggregation werden über der materialisierten SQLite-Tabelle
berechnet. Das alte Bearbeitungsprofil lehnt `GROUP BY` und Aggregat-Ausgaben in einem Programm
mit `E_UNREPRESENTABLE` ab („use layout group bands“); `emit` lässt Gruppen weg, und `apply`
erhält jede Gruppe und ihre Abschnitte.

Moderne Programme unterscheiden drei Klauseln, die separat gespeichert und emittiert werden:
relationales `GROUP BY` (mit optionalem `HAVING` und Aggregat-Ausgaben) reduziert Zeilen im
materialisierten Ergebnis; `REPORT GROUP BY` sind persistierte Präsentationsmetadaten für
Berichtsgruppenschlüssel (Sortierschlüssel, keine Aggregatgruppierungsklausel) und werden über
emit/apply erhalten; `ORDER BY` steuert die persistierte Ergebniszeilenreihenfolge, einschließlich
Richtung und `NULLS FIRST`/`LAST` (kanonische Ausgabe schreibt `ASC`/`DESC` und nur `NULLS FIRST`,
wenn explizit; `NULLS LAST` ist die Vorgabe und wird weggelassen). Zeilenreihenfolge und
Berichtsgruppenschlüssel bleiben getrennt; ein `REPORT GROUP BY`-Schlüssel impliziert keine
relationale Gruppierung und überschreibt `ORDER BY` nicht. Die Gruppierung und Aggregatelemente
der Berichtspräsentation laufen weiterhin über dem materialisierten Ergebnis.

### 2.6 Komposition und Berichte pro Knoten

Jeder Knoten in einer Komposition ist ein vollständiger Bericht mit eigener Abfrage und eigenem
Layout; die Wurzel ist der Standardknoten des Dokuments, nicht der einzige Bericht
[Kompositionsberichte](../composition.html). Ein Nicht-Wurzel-Knoten, der nicht oberhalb der
Wurzel liegt, ist trotzdem ein legaler, ansehbarer Bericht. Ein Knoten darf von mehr als einer
Abfrage und bis zu beliebiger endlicher Tiefe konsumiert werden; der Graph muss azyklisch sein.
Moderne Revision-5-Dokumente speichern geteilte Zwischen-/`WITH`-Knoten einmal, geschlüsselt
nach stabiler Knoten-ID, und führen sie einmal pro Aktualisierung aus. `madql emit` druckt die
gespeicherte strukturierte Definition; `madql apply` lehnt das Hinzufügen, Entfernen oder
Umordnen von Abfrageblöcken, `WITH`-Definitionen oder abgeleiteten Relationen ab
(`structural_change`), während unberührte Knoten und ihre Brücken-/Layoutidentitäten erhalten
bleiben.

---

## 3. Dokumentpersistenz und Authoring-Profil

Das moderne Dokumentprofil ist auf dem aktuellen Master durch `check --for-save`, `madql save`,
`madql emit` und `madql apply` implementiert, gestützt auf `MADQLDocumentPersistence`,
`MADQLDocumentAuthoring`, `MADQLDocumentRefresh` und die Revision-5-Speichererweiterung.
Programmtext enthält keine Speicher-IDs und kein `ID`-Schlüsselwort: Quellen, Abfragen und
Ausgaben werden durch programmlokale Symbole und Aliase benannt. `save` vergibt Speicheridentitäten
und schreibt ein neues Revision-5-Dokument; `emit` liest ein vorhandenes Dokument; `apply`
schreibt ein neues Dokument aus einer Basis.

### 3.1 Programmbeispiele

Ein modernes Ein-Quellen-Programm, das in `sales.mad` gespeichert wird, ist:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
```

`madql emit sales.mad` regeneriert kanonischen Text aus der gespeicherten Struktur:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

Der kanonische Drucker verwendet Vier-Leerzeichen-Einrückung, expandiert `SELECT`-Listen mit
mehreren Elementen und `ORDER BY` mit einem Schlüssel zu einem Schlüssel pro Zeile, schreibt
explizite `AS`-Aliase, Schlüsselwörter in Großbuchstaben und alle Kennungen nur bei Bedarf
gequotet; er endet mit einem Semikolon und einem abschließenden LF und enthält nie Kommentare,
Spannen oder Leerraum aus der Eingabe. Er emittiert `PARAMETER`-Deklarationen zuerst in
Deklarationsreihenfolge; `GROUP BY`, `HAVING`, `REPORT GROUP BY` und `ORDER BY` erscheinen in
dieser Reihenfolge; Joins drucken `INNER JOIN`/`LEFT OUTER JOIN`/`RIGHT OUTER JOIN`/`FULL OUTER
JOIN`; Literale erhalten exakte Integer-/Dezimalschreibweise und zeitliche Schlüsselwörter
(`DATE`/`TIME`/`TIMESTAMP`/`TIMESTAMPTZ`-Zeichenketten stehen in einfachen Anführungszeichen).
Erneutes Parsen des kanonischen Texts und erneutes Emittieren ist byte-identisch.

Ein parametriertes Programm, das über die Kommandozeile gespeichert und aktualisiert wird:

```
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY
    r.InvoiceRowId ASC;
```

Die gespeicherte Definition erhält Deklarationsreihenfolge, Typen und Präzision/Skala/
Nullzulässigkeit; Laufzeitwerte werden nie gespeichert. `mad refresh parameter.mad --param
minimum=1` bindet und validiert den Wert vor Zugangsdaten oder Quellverbindungen; `mad export
parameter.mad --format csv --param minimum=1 --out rows.csv` tut dasselbe für einen
Live-Export. Das Weglassen eines deklarierten Parameters, die Angabe eines unbekannten oder
doppelten Werts, ein Typfehler, ein NULL für eine Nicht-NULL-Deklaration oder eine Dezimalzahl
außerhalb ihrer Präzision/Skala scheitert, bevor eine Quelle geöffnet wird; die vorherige
Veröffentlichung bleibt erhalten.

Das alte `MADQL 1;`-Bearbeitungsprofil bleibt für alte Dokumente verfügbar. Seine schmale Form
ist in §4–§6 gezeigt: Ein Blatt listet jedes erfasste Schemafeld auf, Prädikate vergleichen ein
Feld mit einem Wert oder Feld, und zusammensetzende Abfragen verknüpfen Kinder per Gleichheit.

### 3.2 Umfang und Repräsentierbarkeitsgrenzen

Die moderne Dokument-Repräsentierbarkeit (Revision 5) deckt die Kandidat-2-Konstrukte ab, die
§0.1.1 zulässt und die normalisierte Erweiterung persistiert: `PARAMETER`-Deklarationen und
-Referenzen; `WITH`/verschachtelte abgeleitete Abfragen und geteilte Knoten; geordnete öffentliche
Ausgaben, Aliase, `SELECT *`, `DISTINCT`; Ausdrücke, `CASE`, `COALESCE`, Aggregate, `GROUP BY`,
`HAVING`, `REPORT GROUP BY`; typisierte Literale; `INNER`/`LEFT`/`RIGHT`/`FULL`-Joins mit
beliebigem `ON`; `ORDER BY` mit `NULLS FIRST`/`LAST`; und mehrere Quellensymbole. `save` verlangt
Quellenbindungen und ein Schema aus `--snapshot` oder Live-Erfassung; das resultierende Dokument
ist Container 1.1 mit `madql-definition` und `query-composition` und Speicherrevision 5. Die
Erweiterung lehnt ein Programm ab, dessen Plan keine gebundene physische Quelltabelle hat
(`missing_source`), dessen Ausdruck/Literal/Typ nicht exakt dargestellt werden kann oder dessen
gespeicherte Struktur das Zurücklesen der Bindung nicht besteht, statt ein verlustbehaftetes
Dokument zu schreiben. `apply` verlangt ein vorhandenes Revision-5-Dokument und lehnt
Quellensymbol- oder physische Bindungsänderungen ab, das Hinzufügen/Entfernen/Umordnen von
Abfrageblöcken, `WITH`-Definitionen oder abgeleiteten Relationen, mehrdeutige Ausgabeabgleiche,
das Entfernen einer layoutreferenzierten Ausgabe (`removed_field_referenced` mit abhängigen
Element-/Gruppen-/Formel-/Sortier-/Link-/Prädikatkennungen) und Änderungen an Art oder
Dezimalskala einer layoutreferenzierten Ausgabe (`incompatible_type_change`). Formelelemente
sind gespeicherter Quelltext und werden von diesem Build weder ausgewertet noch gerendert:
Während `apply` werden Ausgabeverweise aus den ursprünglichen Formel-Token gegen den Bereich der
Abfrage oder des Layouts aufgelöst, dem das Formelelement gehört, und gleichzeitig ersetzt, wenn
sich Ausgabealiasse ändern; dabei bleiben wiederholte, qualifizierte, bloße sowie
gequotete/escapte Verweisformen mit eckigen Klammern, geschweiften Klammern, Dollar-geschweiften
Klammern, Backticks und doppelten Anführungszeichen erhalten, während Literale, Kommentare,
Beschriftungen, Metadaten und unabhängige Knoten unverändert bleiben. Eine Formel, deren Syntax
oder Verweis nicht sicher aufgelöst werden kann oder deren neuer Name in der ursprünglichen
Token-Form nicht dargestellt werden kann, wird vor der Veröffentlichung mit `E_UNSUPPORTED` und
der ID des betroffenen Formelelements abgelehnt.

Materialisierte SQLite-Cache-Werte folgen einer Exaktwert-Richtlinie: Nicht endliche
Gleitkommawerte, negative Null in typisierten Gleitkommaspalten (SQLite-`REAL`/`NUMERIC`-Affinität
normalisiert ihr Vorzeichen), nicht ganzzahlige oder außerhalb des Bereichs liegende Ganzzahlen
einschließlich vorzeichenlosem Überlauf, fehlerhafte oder außerhalb des Bereichs liegende exakte
Dezimalzahlen, Text, der nicht als UTF-8 codiert werden kann, und Blobs jenseits des
SQLite-Byte-Limits werden während der Bindung/Materialisierung mit `E_UNREPRESENTABLE` abgelehnt,
statt `NULL` oder Näherungswerte zu werden. Leerer Text, Text mit eingebettetem NUL,
0-Byte-Blobs und SQL `NULL` bleiben unterscheidbar. Eine fehlgeschlagene Aktualisierung
veröffentlicht keine Teilzeilen und bewahrt die vorherige Generation.

Die Repräsentierbarkeit des alten `MADQL 1;` bleibt wie zuvor:

| Konstrukt | Ergebnis | Hinweise |
| --- | --- | --- |
| Blatt liest nicht genau eine Tabelle | `E_UNREPRESENTABLE` | In eine Abfrage pro Tabelle aufteilen und in einer zusammensetzenden Abfrage verknüpfen |
| Blatt lässt ein erfasstes Feld weg oder wiederholt es | `E_UNREPRESENTABLE` | Fehlende Felder werden in sortierter Reihenfolge benannt |
| Aggregat-Ausgabe oder `GROUP BY` in einer alten Abfrage | `E_UNREPRESENTABLE` | Dokumentaggregate verwenden Layoutelemente und Gruppenbänder |
| Mehr als eine Sortierung | `E_UNREPRESENTABLE` | Eine alte gespeicherte Abfrage hat ein Sortierfeld |
| Blatt-Ausgabealias | `E_UNREPRESENTABLE` | Ein altes Blatt legt seine Feldnamen offen; eine zusammensetzende Projektion verwenden |
| Doppelter Ausgabeschlüssel | `E_SYNTAX` | Diagnose des Bearbeitungsprofils |
| Zeichenkettenliteral mit Backslash | `E_UNREPRESENTABLE` | Portable alte Prädikatwerte können ihn nicht sicher speichern |
| Wiederholter Eingabealias einer zusammensetzenden Abfrage | `E_UNREPRESENTABLE` | Eine alte zusammensetzende Abfrage kann dieselbe Eingabe nicht selbst verknüpfen |
| Zusammensetzende Joins ungleich Eingaben minus eins | `E_UNREPRESENTABLE` | Eine Gleichheit pro verknüpfter Eingabe |
| Join-Wörter `NATURAL`, `CROSS`, `EQUI` | `E_SYNTAX` | Nicht in der alten Bearbeitungsgrammatik |
| Anwenden einer strukturellen Änderung | `E_UNSUPPORTED` | Änderung an Tabelle, Alias, Feldern, Join, Eingabe oder Ausgabebindung |

Das Speichern eines alten Programms erstellt die Quellenzeilen, das Schema, den Abfragegraphen,
strukturelle Abschnitte für Nicht-Wurzel-Knoten und ein generiertes bearbeitbares Tabellenlayout
für die Wurzel: ein Titel-Label im Berichtskopf, Spaltenüberschriften im Seitenkopf und
Detaildatenfelder in der Ausgabereihenfolge des Wurzelprogramms. `save` schreibt immer
`"layout": true`; es erstellt keinen layoutfreien Bericht.

---

## 4. Konkrete Syntax für das alte `MADQL 1;`-Bearbeitungsprofil

Die moderne Grammatik ist §0.1.1. Dieser Abschnitt hält die historische `MADQL 1;`-Grammatik
fest, die nur vom alten Bearbeitungsprofil (`MADQLProgram`/`MADQLCheck` und
`MADCLIEditingProfile`) beibehalten wird. Sie ergänzt kein `ID`-Schlüsselwort und keine
Speicherbezeichner-Produktion. Ihre Schlüsselwörter umfassen `MADQL`, `SOURCE`, `QUERY`, `ON`,
`AS`, `SELECT`, `FROM`, Join-Wörter (`INNER`, `LEFT`, `RIGHT`, `FULL`, `OUTER`, `JOIN`), `WHERE`,
`AND`, `GROUP`, `BY`, `ORDER`, `ASC`, `DESC`, `ROOT`, `COUNT`, `SUM`, `MIN`, `MAX`, `AVG`.

Die konkrete Form ist:

- `MADQL version ;` muss das Programm beginnen; eine andere Version als `1` ist `E_VERSION`. Ein
  modernes `SELECT`/`WITH`/`PARAMETER`-Programm ist keine alte Syntax: Die Authoring-Kommandos
  leiten es an den modernen Pfad, und der alte Parser selbst akzeptiert es nicht.
- `SOURCE name ;` deklariert ein Quellensymbol; `QUERY name [ON source] AS SELECT ... FROM ...
  [joins] [WHERE ...] [GROUP BY ...] [ORDER BY ...];` deklariert jede Abfrage; `ROOT name;`
  benennt die zurückgegebene Abfrage. Eine Abfrage mit `ON` ist ein Blatt, das physische Tabellen
  dieser Quelle liest; eine Abfrage ohne `ON` setzt über Abfragesymbole zusammen.
- Eingaben akzeptieren optionale `AS`-Aliase; ein Join hat eine `field = field`-Gleichheit;
  Prädikate vergleichen ein linkes Feld mit einem rechten Feld, einer Zeichenkette oder Ganzzahl
  und werden UND-verknüpft; Sortierung hat im alten Profil höchstens einen Schlüssel; ein Blatt
  muss eine einzelne Abfrage sein, und mehrere Abfragen erfordern eine zusammensetzende Wurzel.
  Aggregate, `GROUP BY`, Sortierbegriffe über einen hinaus, `SELECT *`, Ausdrücke, `OR`, `IN`,
  `LIKE`, `BETWEEN`, `DISTINCT`, Unterabfragen und Parameter liegen außerhalb des alten Profils
  oder der Grammatik.
- Gequotete Namen stehen in doppelten Anführungszeichen mit verdoppelten Anführungszeichen;
  Zeichenketten in einfachen Anführungszeichen mit verdoppelten Anführungszeichen; Ganzzahlen
  sind ein optionales `-` und ASCII-Ziffern ohne Exponent. Ein Backslash in einem
  Zeichenkettenliteral ist `E_UNREPRESENTABLE`.
- Der alte Editor lehnt die moderne Grammatik zur Parse-Zeit ab; moderne Kommandos akzeptieren
  keine `MADQL 1;`-Programme und liefern `E_VERSION`.

---

## 5. Statische Semantik des alten Bearbeitungsprofils

Der moderne Checker (`MADQLChecker`/`MADQLBinder`) erzeugt `E_SYNTAX`, `E_DUPLICATE`,
`E_REFERENCE`, `E_FIELD`, `E_TYPE`, `E_CYCLE`, `E_ROOT`, `E_BINDING`, `E_SOURCE`,
`E_UNSUPPORTED` und `E_LIMIT`-Diagnosen mit nullbasierten, Ende-exklusiven UTF-8-Bytespannen.
Die Diagnosen des alten Bearbeitungsprofils stammen aus `MADCLIEditingProfile` und verwenden
`E_UNREPRESENTABLE`, `E_BINDING`, `E_SYNTAX` und `E_SNAPSHOT`, mit einem Diagnoseobjekt, das
`code`, `message`, optional `query`, optional `field`, optional `reason` und `span`
(`startByte`/`endByte` oder `null`) trägt. `check --for-save` leitet moderne Kandidat-2-Programme
an den gemeinsamen Checker/Binder und validiert `saveable` gegen einen Snapshot oder
Live-Katalog; alte `MADQL 1;`-Programme verwenden die Repräsentierbarkeitsprüfungen des
Bearbeitungsprofils.

### 5.1 Namensräume, Identität und Zugehörigkeit

1. Ein Quellensymbol und ein Abfragesymbol sind programmlokale Namen. Jedes Abfragesymbol muss
   eindeutig sein (`E_SYNTAX` im alten Bearbeitungsprofil; `E_DUPLICATE` im modernen Checker).
   Quellen- und Abfragesymbole sind getrennte Namensräume. Moderne Programme referenzieren
   Quellen über qualifizierte Tabellenpfade und abgeleitete/`WITH`-Namen über Aliase; alte
   kanonisch emittierte Abfragesymbole sind der gespeicherte Abfragename, `main` für eine
   einzelne unbenannte Berichtsabfrage oder `q<queryID>`, wenn in einem Multi-Abfrage-Dokument
   unbenannt, mit Suffixen `_2`, `_3`, … für Duplikate; alte Quellensymbole sind der
   Blattabfragename in einer Komposition oder der Dokumentdateinamenstamm für einen
   Ein-Blatt-Bericht.
2. Keine Speicher-ID erscheint in einem Dokumentprofilprogramm. Altes `apply` gleicht jede
   Programmabfrage mit einer vorhandenen Abfrage über gespeicherten `RptqQuery.name` ab (ein
   einzelnes unbenanntes Blatt positionsbasiert); eine Programmabfrage, die keiner vorhandenen
   Abfrage entspricht, ist `E_BINDING`. Modernes `apply` gleicht gespeicherte Abfrageknoten
   strukturell und über Quellen-/Tabellenbindungen ab; es kann keinen Abfrageblock erstellen
   oder löschen und keine Wurzel-/verschachtelte Struktur ändern.
3. Das Quellensymbol einer Deklaration muss sich auflösen: `save` verlangt eine Bindung und ein
   erfasstes Schema für jede verwendete Quelle (aus Snapshot-Dateien oder Live-Erfassung);
   `check --for-save` verlangt `--bindings` plus `--live` oder `--snapshot`; `apply` verlangt,
   dass das Dokument die Quelle hat, oder für ein modernes Dokument dieselbe Quellensymbolmenge
   und physische Tabellenbindung. Eine unbekannte Quelle ist `E_BINDING`; ein fehlender,
   unvollständiger oder nicht passender Snapshot ist `E_SNAPSHOT` (oder `E_INPUT` für eine nicht
   lesbare Snapshot-Datei).
4. Moderne `WITH`-Namen und abgeleitete Aliase sind lexikalisch bereichsgebunden; doppelte Namen
   in einem Bereich sind `E_DUPLICATE`, nicht aufgelöste Verweise `E_REFERENCE` und Zyklen
   `E_CYCLE`. Ein geteilter Knoten wird einmal gespeichert und von jedem Elternteil
   wiederverwendet.
5. Vorwärtsverweise sind legal, wo die Grammatik sie erlaubt; die Abhängigkeitsreihenfolge wird
   vor der Ausführung aufgelöst. Ein Zyklus ist `E_SYNTAX` im alten Profil und `E_CYCLE` im
   modernen Checker.

### 5.2 Eingaben und Aliase

1. In einer modernen Abfrage ist eine Tabellenrelation `<source>.<table>` (mit optionalen
   zusätzlichen Komponenten), eine abgeleitete Relation `(query) AS alias`, und ein
   `WITH`-/abgeleiteter Verweis verwendet seinen Namen oder Alias; der Binder validiert physische
   Tabellen/Felder gegen den Katalog und löst Aliase lexikalisch auf. Die einzelne Eingabe eines
   alten Blatts ist eine physische Tabelle der deklarierten Quelle der Abfrage, aufgelöst gegen
   das erfasste Schema dieser Quelle; ein gequoteter Name stimmt exakt überein.
2. In einer alten zusammensetzenden Abfrage ist jede Eingabe ein deklariertes Abfragesymbol, das
   nicht die Abfrage selbst ist und keinen Zyklus erzeugt (`E_BINDING` für ein nicht deklariertes
   Kind, `E_SYNTAX` für einen Zyklus). Eine Blatteingabe und eine Abfrageeingabe können sich
   keine `FROM`-/Join-Kette teilen.
3. Ein Eingabealias ist standardmäßig der Eingabename; ein explizites `AS <name>` wird
   gespeichert. Tabellenname und Alias eines alten Blatts sind im `apply` strukturell: Eine
   Änderung von beidem ist `E_UNSUPPORTED`. Der Alias einer alten zusammensetzenden Eingabe muss
   innerhalb der Abfrage eindeutig sein; ein wiederholter Alias ist `E_UNREPRESENTABLE`. Moderne
   Aliase müssen innerhalb ihres Bereichs eindeutig sein.
4. Jeder Feldverweis wird über einen Eingabealias qualifiziert (oder aus einem Einzel-Eingabe-
   Bereich aufgelöst), wo erforderlich. Ein Verweis auf einen Alias außerhalb des Bereichs ist
   `E_BINDING` (alt) oder `E_REFERENCE` (modern); ein Feld, das nicht im Schema oder der
   Ausgabeliste dieser Eingabe liegt, ist `E_BINDING` (alt) oder `E_FIELD` (modern).

### 5.3 Projektion

1. Die Ausgabeliste eines alten Blatts muss jedes erfasste Schemafeld genau einmal enthalten.
   Fehlende Felder sind `E_UNREPRESENTABLE` und werden in sortierter Reihenfolge benannt; das
   Auswählen eines Felds mehr als einmal ist `E_UNREPRESENTABLE`. Eine Aggregat-Ausgabe ist
   `E_UNREPRESENTABLE`.
2. Der Schlüssel einer alten Blattausgabe ist ihr expliziter `AS`-Name oder Feldname; ein
   doppelter Schlüssel ist `E_SYNTAX`. Ein Blatt-Ausgabealias wird von `save`, `check --for-save`
   mit einem Snapshot, `apply` und `emit` abgelehnt (`E_UNREPRESENTABLE`); das gespeicherte Blatt
   verwendet Schema-Feldnamen.
3. Die Projektion einer alten zusammensetzenden Abfrage muss eine nicht leere Ausgabeliste sein;
   jede Ausgabe ist `<input>.<childOutputKey> AS <key>` (expliziter Schlüssel oder
   Kind-Ausgabeschlüssel). Eingabealias und Kind-Ausgabeschlüssel müssen sich auflösen
   (`E_BINDING`); ein doppelter Schlüssel ist `E_SYNTAX`; eine Aggregat-Ausgabe ist
   `E_UNREPRESENTABLE`.
4. Ein modernes Select-Element ist `*`, `name.*` oder ein Ausdruck mit optionalem explizitem oder
   implizitem Alias. Die Ausgabereihenfolge ist die geschriebene Reihenfolge und wird zu den
   geordneten öffentlichen Ausgaben des Knotens und den `RptqQueryField`-Ausgabeschlüsseln/-indizes.
   `SELECT *` wird als Stern-Element gespeichert, nie in verborgene Spalten expandiert; es löst
   sich zur Bindungszeit gegen den Katalog auf. Ein Feld, das nur in einem Join, Filter, einer
   Gruppe, Sortierung oder Kindausgabe verwendet wird, ist intern/privat und keine öffentliche
   Wurzelausgabe.
5. Kanonisches `emit` für ein altes Blatt sortiert Felder nach Schema-Feldname, dann
   Abfragefeldbezeichner; eine alte zusammensetzende Abfrage ordnet Ausgaben nach `outputIndex`.
   Ein modernes emittiertes Dokument erhält die gespeicherte öffentliche Ausgabereihenfolge und
   explizite `AS`-Aliase.

### 5.4 Joins

1. Ein altes Blatt hat keine Joins: Das Verknüpfen zweier Tabellen in einem Blatt ist
   `E_UNREPRESENTABLE`. Eine alte zusammensetzende Abfrage muss einen Join pro Eingabe nach der
   ersten haben (`joins.count + 1 == inputs.count`); andernfalls `E_UNREPRESENTABLE`.
2. Ein alter Join hat genau eine Gleichheit, `left = right`; beide Seiten sind Felder und lösen
   sich beide zu Kind-Ausgabeschlüsseln auf. Die Join-Arten sind `INNER`, `LEFT`, `RIGHT` und
   `FULL`; `OUTER` wird nach `LEFT`, `RIGHT` oder `FULL` akzeptiert und von altem `emit`
   weggelassen.
3. Gespeicherte Links anderer Typen (`EQUI`, `NATURAL`, `CROSS`) liegen außerhalb des alten
   Profils: `EQUI` wird als inner gelesen; `NATURAL` und `CROSS` werden mit
   `E_UNREPRESENTABLE` abgelehnt, und altes `emit` senkt sie nicht auf `INNER JOIN` ab. Der Graph
   muss azyklisch sein; Zyklen sind `E_SYNTAX` (alt) oder `E_CYCLE` (modern).
4. Moderne Joins verwenden den vollständigen Join-Baum mit beliebigen booleschen
   `ON`-Ausdrücken und optionalen Klammern; `NATURAL` und `CROSS` sind `E_SYNTAX`, und MySQL
   lehnt `FULL JOIN` bei der Ausführung mit `E_UNSUPPORTED` ab. `apply` lehnt Änderungen an
   Quellensymbolen, physischen Tabellenbindungen und der Abfrageblockstruktur ab.

### 5.5 Prädikate

1. Alte Prädikate sind `field operator (field | literal)`; das linke Feld und ein rechtes Feld
   lösen sich gegen Eingabealias und Schemafeld (Blatt) oder Kind-Ausgabeschlüssel
   (zusammensetzend) auf. Ein Literal ist eine Zeichenkette oder Zahl; seine gespeicherte Form
   ist die decodierte Zeichenkette. Ein Zeichenkettenliteral mit einem Backslash ist
   `E_UNREPRESENTABLE`.
2. Alte Prädikate werden in geschriebener Reihenfolge UND-verknüpft; doppelte Prädikate sind
   redundant, keine Fehler. Es gibt kein `OR`, `IN`, `LIKE`, `BETWEEN`, keine Funktion,
   Unterabfrage, kein `NOT`, `IS NULL` oder `NULL`-Literal in der alten Grammatik. Moderne
   Prädikate sind beliebige boolesche Ausdrücke mit den Operatoren und Literalen aus §0.1.1.
3. Ein altes Prädikat, dessen Operanden nicht treu verglichen werden können, ist `E_TYPE` in
   einer zusammensetzenden Abfrage; ein Blattprädikat folgt dem Vergleich seines Treibers. Altes
   `apply` ersetzt alle Prädikate jeder bearbeiteten Abfrage und bindet sie an vorhandene
   Feldzeilen. Ein Wert, der mit einem numerisch typisierten linken Feld verglichen wird, muss
   ein sicheres SQL-numerisches Literal sein; unsichere Werte werden von `save`,
   `check --for-save`, `apply` und `emit` mit `E_UNREPRESENTABLE` abgelehnt, statt unquotiert
   emittiert zu werden. Nicht numerische Felder quoten das Literal immer, selbst wenn es
   numerisch aussieht.
4. `ORDER BY` im alten Profil akzeptiert höchstens eine Sortierung; mehr ist
   `E_UNREPRESENTABLE`. Sein Feld muss sich zu einem erfassten Feld (Blatt) oder
   Kind-Ausgabeschlüssel (zusammensetzend) auflösen, andernfalls `E_BINDING`. `ASC` ist die
   Vorgabe; altes `emit` schreibt immer `ASC` oder `DESC`. Modernes `ORDER BY` akzeptiert mehrere
   Sortierschlüssel mit Richtung und `NULLS FIRST`/`LAST`; `REPORT GROUP BY`-Schlüssel werden
   separat gespeichert.
5. Altes `emit` schreibt Prädikate ohne Klammern und mit Quotierung, die aus dem Typ des linken
   Felds gewählt wird; die Ausgabe parst sich selbst und emittiert identisch neu. Ein Prädikat
   mit einem Wert auf der linken Seite, einem fehlenden rechten Operanden, einem unbekannten
   Operator oder einem Feld außerhalb der Abfrage wird mit `E_UNREPRESENTABLE` und keinem
   Teiltext abgelehnt.

### 5.6 Wurzel und Erreichbarkeit

1. Genau eine Wurzelabfrage ist erforderlich: `ROOT <query symbol>;` in der alten Grammatik
   oder die einzelne Top-Level-Abfrage (nach optionalem `WITH`/`PARAMETER`) im modernen Text.
   Eine unbekannte alte Wurzel ist `E_BINDING`; eine moderne Wurzeldiagnose verwendet `E_ROOT`.
2. Ein Ein-Abfrage-Programm im alten Profil muss ein Blatt sein (`QUERY ... ON ...`); eine
   einzelne zusammensetzende Abfrage ist `E_UNREPRESENTABLE`. Ein Programm mit mehreren
   Abfragen muss eine zusammensetzende Wurzel haben; eine Blattwurzel mit mehreren Abfragen ist
   `E_UNREPRESENTABLE`. Moderne Programme verwenden verschachtelte `SELECT`/`WITH`-Relationen
   statt Top-Level-`QUERY`-Blöcke.
3. Eine Abfrage, die nicht oberhalb der Wurzel liegt, ist in einer alten Komposition legal und
   unabhängig ansehbar; `emit` deklariert sie, und `apply` kann sie wie jede andere Abfrage
   anvisieren oder erhalten. Eine Abfrage darf mehrere Konsumenten speisen; der Graph muss
   azyklisch sein. Moderne geteilte/`WITH`-Knoten werden einmal ausgeführt; jeder gespeicherte
   Knoten muss von der Wurzel erreichbar sein, und Zyklen, doppelte IDs und ungültige
   Bereichseltern werden abgelehnt.
4. In einem standardmäßigen alten Ein-Abfrage-Bericht gibt es keine gespeicherte Wurzelzeile;
   `emit` benennt die Standardblattabfrage als `ROOT main;` und `apply` erhält den wurzellosen
   Zustand. Ein Revision-5-Dokument speichert immer seinen Wurzelknoten und seine
   Brückenabfrage; Öffnen, Validieren oder Emittieren ändert ihn nie.

### 5.7 Offline- und gebundene Prüfungen

| Kommando | Liest | Schreibt | Prüfungen und Verbindungen |
| --- | --- | --- | --- |
| `run` / `madql run` | Programm, Bindungen oder Dokument | Zeilen oder Datei | Grammatik, Symbole, Verweise, Ausgaben, Live-Felder/-Typen, Zugangsdaten, Parameter; verbindet sich |
| `check` / `madql check` | Programm, optionale Bindungen/Dokument | nichts | Graph-/Dokumentprüfungen; `--live` oder Snapshot ergänzt Katalogprüfungen; `--for-save` braucht `--bindings` plus `--live` oder `--snapshot`, validiert Speicherbarkeit und meldet `saveable`/`saveDiagnostics` |
| `plan` / `madql plan` | Programm, Bindungen oder Dokument | nichts | Ausführungsstufen und SQL; keine Zeilen; `--live` optional |
| `madql save` | Programm, Bindungen, Snapshots oder Live-Metadaten | neues `.mad` | modern: Revision-5-Persistenz, kanonischer Text/Digest, Brücke/Layout; alt: Diagnosen des Bearbeitungsprofils und generiertes Layout; Live-Erfassung verbindet sich für Passwortquellen |
| `madql emit` | `.mad` | Text nach stdout oder `--out` | offline; modern: regenerierter kanonischer Text gegen gespeicherten Digest geprüft; alt: Profil/Form und kanonisches Selbstparsen; keine Zugangsdaten |
| `madql apply` | Programm, Basis-`.mad` | neues `.mad` | offline; modern: semantischer Ausgabeabgleich, Layout-/Typ-/Quellenablehnungen, transaktionaler gestagter Schreibvorgang; alt: Dokumentschema-, Profil- und Strukturprüfungen; optional `--if-match`; keine Zugangsdaten oder Bindungen |

`check --for-save` meldet `saveable`, `saveDiagnostics` und ergänzt `save-profile` in
`checksPerformed`. Moderne Programme validieren gegen den bereitgestellten Snapshot (offline,
keine AUTH-/`--live`-/TLS-Optionen) oder den Live-Katalog; `--live` und `--snapshot` schließen
sich aus. Ein modernes Programm ohne gebundene physische Quelltabelle wird mit
`E_UNREPRESENTABLE` (`missing_source`) abgelehnt; wenn eine Speicherprofil-Prüfung scheitert,
endet das Kommando mit 6 und `saveable` ist false. Alte Programme werten die
Speicherprofil-Repräsentierbarkeit gegen das erfasste Schema aus und lehnen `--param`/`--params`
mit `E_UNSUPPORTED` ab. Ohne `--bindings` oder `--against` meldet `check` `level: "graph"`; mit
Bindungen, aber ohne Katalog meldet es `documentChecks: "pending"`. Der Snapshot-Modus ist
offline und lehnt Auth-, `--live`- und TLS-Optionen ab; das Snapshot-`logicalName` muss zu einer
Quelle passen, und ein Ein-Quellen-Snapshot ohne `logicalName` erbt das alleinige Quellensymbol
des Programms. `apply` führt dieselben Prüfungen gegen das Dokument aus und hat keinen
Force-Modus.

---

## 6. Serialisierung, Apply und Erhaltung

`emit` und `apply` sind die Serialisierungsoperationen der Dokumentprofile. Sie sind offline;
keiner verbindet sich mit einer Quelle. `save` ist die umgekehrte Operation: Es senkt ein
geprüftes Programm in ein neues Dokument mit Quellen, Schema, Definition, Abschnitten und einem
generierten Tabellenlayout ab.

### 6.1 Kanonischer Text und Emit

`madql emit DOC [--out PATH]` schreibt ein UTF-8-Programm mit abschließendem LF und ohne BOM. Für
ein Revision-5-Dokument regeneriert es kanonischen Text aus den normalisierten Zeilen und prüft
beim Lesen den aufbewahrten Text und `sha256:`-Digest; eine Abweichung ist eine
Integritätsablehnung, nie ein Rückfall oder eine Reparatur. Für ein altes Dokument gibt es die
kanonische `MADQL 1;`-Form aus. `--out PATH` schreibt die Datei atomar und ersetzt einen
vorhandenen Pfad; kein `--out` oder `--out -` schreibt nach stdout; `--json` verlangt `--out PATH`
und meldet `path` und `bytes` (andernfalls Nutzungsfehler `E_USAGE`). `emit` liest nur das
Dokument und aktualisiert oder schreibt nie einen Cache.

Kanonische Regeln für moderne Dokumente:

1. `PARAMETER name TYPE [NULL];`-Deklarationen stehen zuerst in Deklarationsreihenfolge, eine pro
   Zeile, gefolgt von einer Leerzeile, wenn Deklarationen existieren; die Wurzelabfrage folgt.
2. Die Abfrage beginnt mit optionalen `WITH`-Definitionen in geschriebener Reihenfolge (`WITH name
   AS` gefolgt von einer geklammerten Abfrage, Kommas zwischen Definitionen), dann `SELECT
   [DISTINCT]`, die geordneten Select-Elemente, `FROM` und den Join-Baum, dann `WHERE`, `GROUP
   BY`, `HAVING`, `REPORT GROUP BY` und `ORDER BY` in dieser Reihenfolge.
3. Schlüsselwörter sind Großbuchstaben; Einrückung ist vier Leerzeichen mit eingerückten
   verschachtelten Relationen; eine Select-Liste mit mehreren Elementen oder `ORDER BY` mit einem
   Schlüssel expandiert zu einem Element/Schlüssel pro Zeile; explizite `AS`-Aliase werden immer
   gedruckt; Joins drucken `INNER JOIN`, `LEFT OUTER JOIN`, `RIGHT OUTER JOIN` oder `FULL OUTER
   JOIN`; `ON`-Ausdrücke werden unter ihrem Join eingerückt.
4. Kennungen sind bloß, wenn sie `[A-Za-z_][A-Za-z_0-9]*` entsprechen, nicht reserviert und nicht
   gepunktet sind, und andernfalls doppelt gequotet mit verdoppelten Anführungszeichen oder wenn
   sie ursprünglich gequotet waren; Tabellenpfade behalten ihre decodierten Komponenten und
   Quotierung. Zeichenketten stehen in einfachen Anführungszeichen mit verdoppelten
   Anführungszeichen; Ganzzahlen und Dezimalzahlen behalten exakten Literaltext; Booleans sind
   `TRUE`/`FALSE`; `NULL` ist `NULL`; zeitliche Literale sind `DATE '...'`, `TIME '...'`,
   `TIMESTAMP '...'` oder `TIMESTAMPTZ '...'`; Parameter sind `:name`.
5. Ausdrücke drucken mit minimal notwendigen Klammern nach Präzedenz; Vergleiche drucken `=`,
   `<>`, `<`, `<=`, `>`, `>=`; `IS [NOT] NULL`, `[NOT] IN`, `[NOT] BETWEEN`, `[NOT] LIKE`, `AND`,
   `OR`, `NOT`, `CASE WHEN ... THEN ... ELSE ... END`, `COALESCE(...)` und Aggregate drucken in
   kanonischer Großschreibung mit `DISTINCT`/`*`, wo gespeichert. Sortierschlüssel drucken immer
   `ASC` oder `DESC` und drucken `NULLS FIRST`, wenn explizit; `NULLS LAST` wird weggelassen. Die
   letzte Zeile erhält `;`, gefolgt von einem einzelnen abschließenden LF.
6. Der emittierte Text parst sich erneut, bindet sich erneut gegen das Dokumentschema und
   emittiert byte-identisch neu. Kommentare, Spannen, Leerraum und Layoutzustand werden nicht
   emittiert.
7. `emit` ignoriert Layoutabschnitte, Elemente, Gruppen, Quellendpunkte, Zugangsdaten,
   Laufzeitparameterwerte und andere Metadaten: Es schreibt nur die Definition.

Altes `MADQL 1;`-Emit behält seine historischen kanonischen Regeln (Quellendeklarationen,
Abhängigkeitsreihenfolge, `QUERY`/`ROOT`-Blöcke, kanonische Feldnamenreihenfolge auf Blättern,
`ASC`/`DESC` und keine Klammern um Prädikate); es lehnt nicht darstellbare Formen mit
`E_UNREPRESENTABLE` ab und schreibt keinen Teiltext.

### 6.2 Apply

`madql apply PROGRAM --against DOC --out NEW [--if-match SHA256]`:

1. Parst das Programm, öffnet `DOC` offline, leitet Quellendeskriptoren und Schemata aus dem
   Dokument ab (keine `--bindings`, Zugangsdaten oder Verbindung) und validiert das Programm.
2. Lehnt `--out` gleich `--against` ab (Nutzung), ein vorhandenes `NEW` (`E_CONFLICT`) und ein
   nicht passendes `--if-match`-SHA-256 der Eingabebytes (`E_CONFLICT`). Die Eingabe wird nie an
   Ort und Stelle geändert.
3. Für ein modernes Programm verlangt es, dass `DOC` ein Revision-5-MADQL-Dokument ist (sonst
   `E_UNSUPPORTED`), validiert die gespeicherte Definition und bindet das Programm gegen das
   Schema und die Parameterdeklarationen des Dokuments. Ausgaben werden nach dem strukturellen
   Knotenschlüssel und der normalisierten gebundenen Ausdruckssignatur abgeglichen, nie nur nach
   Ordinalzahl; eine Umbenennung aktualisiert Feldname/outputKey unter Erhalt der
   `RptqQueryField`-Identität, Layoutreferenz und Formelverweise — Formelquellabhängigkeiten
   werden aus den ursprünglichen Token im zugehörigen Abfragebereich aufgelöst und gleichzeitig
   umgeschrieben, während Literale, Kommentare, Beschriftungen und unabhängige Metadaten
   erhalten bleiben; nicht unterstützte Formelsyntax/-bindungen oder nicht darstellbare
   Umschreibungen scheitern vor der Veröffentlichung mit der ID des betroffenen Formelelements;
   Projektionsumordnung ändert die Ergebnisreihenfolge, ohne Feldidentitäten zu verschieben. Prädikat-, Join-Bedingungs- und
   Sortierungsbearbeitungen werden angewandt. Quellensymbolmenge, physische Tabellenbindung,
   Hinzufügen, Entfernen oder Umordnen von Abfrageblöcken/`WITH`/abgeleiteten Relationen,
   Wurzel-/verschachtelte Strukturänderungen, mehrdeutige Ausgabeabgleiche, das Entfernen einer
   von einem Layoutelement/einer Gruppe/einer Sortierung/einem Link/einem Prädikat/einer Formel
   referenzierten Ausgabe (`removed_field_referenced`) und Änderungen an Art oder Dezimalskala
   einer layoutreferenzierten Ausgabe (`incompatible_type_change`) werden mit abhängigen
   Kennungen abgelehnt. Eine Ablehnung schreibt nichts und lässt die Eingabe und jedes vorhandene
   Ziel unverändert.
4. Für ein altes Programm gleicht es Abfragen nach gespeichertem Namen ab (ein einzelnes
   unbenanntes Blatt nach Position), prüft strukturelle Identität (Blatt-Tabelle/Alias/Felder/
   Eingabezahl/Ausgabeschlüssel; zusammensetzende Eingaben/Joins/Ausgabebindungen) und lehnt
   Änderungen mit `E_UNSUPPORTED` ab; dann ersetzt es Prädikate und die einzelne Sortierung an
   den Zielabfragen, gebunden an vorhandene `RptqQueryField`-Zeilen. Es löscht oder erstellt keine
   Abfragen, Tabellen, Felder, Links, Abschnitte, Gruppen oder Quellen neu.
5. Schreibt ein gestagtes temporäres Dokument neben `NEW`, validiert das Zurücklesen
   (einschließlich gespeicherter Definition/kanonischer Digest für moderne Dokumente) und
   veröffentlicht mit einem atomaren Umbenennen ohne Überschreiben. Bei jedem Fehler bleibt `NEW`
   unberührt und `DOC` unverändert. Das Kommando aktualisiert nicht; die neue Datei hat keinen
   Cache (ein späteres `result` endet mit 4 und `E_NO_RESULT`, bis `mad refresh` läuft).
6. Mit `--json` enthält der Erfolgsrumpf `path`, `bytes` und `queries` (und `madql: true` für
   moderne Dokumente); altes `apply` meldet die Abfragezahl des Programms, und modernes `apply`
   meldet die Anzahl gespeicherter Abfrageknoten. Es meldet keinen Diff und keine
   Provenienzentscheidung.

Die Grenzen des alten Apply bleiben: Ein Blatt-Ausgabealias ist eine strukturelle Abweichung
(`E_UNSUPPORTED`); der gespeicherte Vergleich einer zusammensetzenden Abfrage umfasst jede
Kind-Feldzeile, sodass ein unverändertes Apply einer emittierten Komposition, die eine
Kindausgabe weglässt, scheitert; das Anwenden eines Programms, das nur einige Abfragen benennt,
gelingt für diese und lässt den Rest unverändert.

### 6.3 Erhaltung

Für moderne Revision-5-Dokumente erhält `apply`:

- die stabile Knoten-ID jedes Abfrageknotens, seine Brücken-`RptqQuery`-Zeile, geordnete
  öffentliche Ausgaben, überlebende `RptqQueryField`-Identitäten und Layoutbindungen; Aliase und
  Ausgabereihenfolge werden nur aktualisiert, wo das Programm sie ändert;
- jeden Layoutabschnitt, jede Zeile, jedes Element, jede Typografie, Geometrie, Gruppe,
  Sortierung, jeden Link und jedes Prädikat; Namen, Beschriftungen, Positionen und unabhängige
  Metadaten von Formelelementen bleiben erhalten, während Ausgabeverweise gleichzeitig aus der
  ursprünglichen Formelquelle im zugehörigen Abfragebereich umgeschrieben werden; eine Änderung,
  die einen Verweis verwaisen lassen würde, wird mit den abhängigen
  Element-/Gruppen-/Formelkennungen abgelehnt, und unsichere Formelsyntax/-bindung oder eine
  nicht darstellbare Umschreibung wird mit der ID des Formelelements abgelehnt;
- das logische `RptqMADQLSource`-Symbol jeder Quelle und die
  `RptqDatabase`/`RptqDatabaseCredentals`-Zeile (Endpunkte, Treiber-ID, Benutzernamehinweis);
  Zugangsdaten werden nie in das Programm, die Erweiterung oder den Ausgabetext kopiert;
- Reihenfolge, Namen, Typen, Präzision/Skala und Nullzulässigkeit der Parameterdeklarationen;
  keine Laufzeitwerte, Vorgaben, Zugangsdaten oder Ergebniszeilen werden gespeichert;
- die Dokumentzeile, Papiergröße, Metadaten-Plist, Miniaturansicht, Container-1.1-Header und
  `requirements.plist`-Fähigkeiten, `user_version` 5 und alle überlebenden Erweiterungszeilen;
- jede vom Programm nicht anvisierte Abfrage und ihre unberührten Zeilen; eine
  Nur-Layout-Speicherung erhält die Revision-5-Erweiterung, den Definitions-Digest und die
  Fähigkeit `madql-definition`;
- `sqlSourceText` und andere alte Abfragemetadaten; `apply` löscht es weder noch markiert es es
  als veraltet.

Für alte Dokumente erhält `apply` Layout-Element-/Gruppen-/Abschnitts-/Feldidentitäten,
Quellenzeilen, Endpunkte, Zugangsdaten, Papier, Miniaturansicht, Metadaten und `sqlSourceText`;
es lehnt strukturelle Änderungen ab, die einen Layoutverweis verwaisen lassen könnten. Ein
No-op-`apply` erhält Identitäten, und `mad diff --scope all --exit-code` meldet `identical`, wenn
das Dokument ansonsten äquivalent ist. Der gestagte Schreibvorgang aktualisiert das Ziel nie
teilweise.

### 6.4 Ablehnungen und nicht darstellbare Formen

| Bedingung | Code | Oberfläche und Verhalten |
| --- | --- | --- |
| Neueres Speicher-`user_version` (>5) oder neuerer Container-Minor | `MADStoreErrorUnsupportedVersion` / `MADFileFormatErrorDomain` | Vor Extraktion/Schemaschreiben abgelehnt; Upgrade-Fehler |
| Fehlende/doppelte/unvollständige/unbekannt-versionierte Revision-5-Definition, ungültiger Digest/Wurzel, baumelnder Verweis, gebrochene Brücke oder kanonischer Textabweichung | `MADStoreErrorInvalidMADQLDefinition` (userInfo `reason`: `missing_program_marker`, `missing_extension_table`, `unsupported_format_version`, `unsupported_language_version`, `invalid_definition_digest`, `invalid_root_node`, `contradictory_store_version`, `secondary_text_mismatch`, `digest_mismatch`, …) | Öffnen/Validieren/Lesen abgelehnt; kein Rückfall auf den alten Graphen; Archiv unberührt |
| Unbekannte, fehlende oder fehlerhafte erforderliche Fähigkeit in 1.1 | `MADFileFormatErrorDomain` (fehlend/fehlerhaft/unbekannt) | Vor dem Öffnen/Installieren des entpackten Dokuments abgelehnt; Upgrade-Fehler |
| Altes Blatt liest nicht genau eine Tabelle oder hat einen Join; Blatt lässt ein Feld weg/wiederholt es; Aggregat/`GROUP BY`; mehr als eine Sortierung; Blatt-Ausgabealias; wiederholter Alias; zusammensetzende Joins != Eingaben - 1 | `E_UNREPRESENTABLE` | Altes save/check/apply/emit; keine Ausgabe geschrieben |
| `SELECT *` offline im modernen `check`; altes `SELECT *`; `NATURAL`/`CROSS`-Join; `MADQL 1;` in modernen Kommandos oder modernes `SELECT` in alten Kommandos | `E_UNSUPPORTED` / `E_VERSION` / `E_UNREPRESENTABLE` | Parser-/Checker-Ablehnung; keine Ausgabe geschrieben |
| Lokaler Vergleich exakter Dezimal-/Binär-/unpassender Arten; Parametertypfehler oder NULL für Nicht-NULL-Deklaration | `E_TYPE` (`type_mismatch`, `null_not_allowed`, …) | Validierungs-/Ausführungsablehnung nach Möglichkeit vor Quellen-E/A |
| Fehlender/unbekannter/doppelter Parameter oder Bindung; unbekannte Quelle/Tabelle/Feld/Abfrage | `E_BINDING` (`missing_parameter`, `unknown_parameter`, `duplicate_parameter`, `invalid_parameter_binding`, …) | Vor Zugangsdaten/Verbindungen validiert; kein Rückfall auf Wildcard |
| Präzisions-/Skalenüberlauf eines numerischen Parameters oder unsicheres numerisches Literal; geänderte layoutreferenzierte Art/Skala; entfernte referenzierte Ausgabe; mehrdeutige Ausgabeabbildung; keine gebundene Quelltabelle | `E_UNREPRESENTABLE` (`numeric_loss`, `incompatible_type_change`, `removed_field_referenced`, `ambiguous_output_mapping`, `missing_source`, …) | Modernes save/apply/check/refresh/export; keine Teilausgabe oder Veröffentlichung |
| Quellensymbol-/Bindungs- oder Strukturänderung im modernen Apply; Strukturänderung im alten Apply; `not_madql_document`; unbekannter Treiber | `E_UNSUPPORTED` (`source_binding_change`, `structural_change`, `not_madql_document`, `unsupported_driver`) | Keine Ausgabe geschrieben; Eingabe unverändert |
| Fehlender Snapshot/Schema, falscher Snapshot-logischer Name, doppelte Snapshot-Daten | `E_SNAPSHOT` / `E_INPUT` / `E_BINDING` | Snapshot-Validierung vor Ausgabe |
| Fehlender/fehlerhafter Layoutabschnitt oder Layoutverweis; fehlgeschlagene Layoutvalidierung | `E_LAYOUT` | Keine Teilausgabe |
| Vorhandenes Ziel oder veraltetes `--if-match` | `E_CONFLICT` (`output_exists`, `if_match`) | Exit 7; Eingabe und Ziel unberührt |
| Beleg fehlend/fehlerhaft/inkonsistent, falsche Version, fehlender/nicht passender Parameterschlüssel oder Fingerabdruck | `E_GENERATION` | Gecachtes Lesen/Export scheitert geschlossen; Aktualisierung erforderlich |
| Definition nach einer Veröffentlichung geändert oder Veröffentlichung älter als die Höchstzeit | `E_STALE` | Scheitert geschlossen; ersetzt nie eine andere Generation |
| Budget/Timeout/Abbruch | `E_LIMIT` / `E_TIMEOUT` / `E_CANCELLED` | Kein Erfolgsdatensatz; Aufräumen |

### 6.5 Durchgearbeitetes Save -> Emit -> Apply, Prädikat- und Parameterbeispiele

Erstellen Sie ein Offline-SQLite-Fixture mit modernem MADQL:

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
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY s.id;
EOF
```

Erfassen Sie das Schema und führen Sie den vollständigen Ablauf save -> emit -> apply aus:

```sh
mad sources capture --bindings sources.json --source sales --out sales.schema.json --json
mad check sales.madql --bindings sources.json --snapshot sales.schema.json --for-save --json
mad madql save sales.madql --bindings sources.json --snapshot sales.schema.json --out sales.mad --json
mad madql emit sales.mad --out emitted.madql
mad madql apply emitted.madql --against sales.mad --out applied.mad --json
```

Erwartetes Verhalten: `sources capture` endet mit 0 und `complete: true`; `check --for-save`
endet mit 0 mit `saveable: true`, leerem `saveDiagnostics` und `save-profile` in
`checksPerformed`; `save` endet mit 0 mit `madql: true`, `layout: true`, `liveValidation:
"pending"` und `outputs: ["id", "region", "amount"]`; `sales.mad` ist Container 1.1 mit
`requirements.plist`, das `madql-definition` und `query-composition` deklariert, Speicher
`user_version` 5 und den normalisierten Erweiterungszeilen; `emitted.madql` enthält:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
ORDER BY
    s.id ASC;
```

Das unveränderte Anwenden dieses Textes endet mit 0; `diff sales.mad applied.mad --scope all
--exit-code` druckt `identical`, Layoutabschnitts- und Element-IDs sind unverändert, und `mad
result applied.mad` endet mit 4 und `E_NO_RESULT` bis zu einer Aktualisierung.

Wenden Sie nun eine Prädikatbearbeitung an:

```
SELECT
    s.id,
    s.region,
    s.amount
FROM sales.sales AS s
WHERE s.region = 'North'
ORDER BY
    s.amount DESC;
```

`mad madql apply filtered.madql --against sales.mad --out filtered.mad --json` endet mit 0;
Layout-IDs und Feldidentitäten bleiben erhalten; `mad refresh filtered.mad --json` veröffentlicht
zwei Zeilen, und `mad result filtered.mad --json` liefert die Spalten `id`, `region`, `amount`
mit Zeilen in der gespeicherten `ORDER BY`-Reihenfolge: `[1, "North", "40.00"]` und
`[3, "North", "20.00"]`. `mad madql emit filtered.mad --out filtered.madql` gelingt, und seine
Ausgabe lässt sich erneut als No-op anwenden; der frühere Fehler bei der alten
Prädikat-Ausgabe gilt nicht mehr für Revision-5-Dokumente.

Ein parametriertes Dokument verwendet eine Deklaration und eine gebundene Referenz:

```
PARAMETER minimum INTEGER;
SELECT
    r.InvoiceId AS InvoiceId,
    r.Product AS Product,
    r.Amount AS Amount
FROM sales.InvoiceRows AS r
WHERE r.Quantity >= :minimum
ORDER BY
    r.InvoiceRowId ASC;
```

`mad madql save parameter.madql --bindings bindings.json --live --out parameter.mad --json`
gelingt; `mad refresh parameter.mad --json` ohne Wert endet mit 6, `E_BINDING`-Grund
`missing_parameter`, und erhält das Dokument; `mad refresh parameter.mad --param minimum=1
--json` veröffentlicht eine Generation, deren Version-2-Beleg den Deklarations-Digest und den
schlüsselgebundenen Wert-Fingerabdruck aufzeichnet (nie den Wert), und `mad result parameter.mad
--json` liest sie; `mad export parameter.mad --format csv --param minimum=1 --out rows.csv`
rendert dieselbe parametrierte Live-Aktualisierung; ein Wechsel auf `minimum=3` und Aktualisieren
veröffentlicht eine neue Generation mit einem anderen Fingerabdruck und einer Zeile.
Laufzeitparameterwerte erscheinen nie in `.mad`, Wiederherstellungssnapshots, Caches, Belegen,
Telemetrie oder Logs.

Ein abgelehntes modernes Apply (das Entfernen einer vom Layout referenzierten Ausgabe) endet mit
6, `E_UNREPRESENTABLE` und `reason: "removed_field_referenced"` mit Nennung der abhängigen
Elemente, und erstellt keine Datei; ein abgelehntes modernes Apply mit veraltetem `--if-match`
endet mit 7 und `E_CONFLICT`, und die Eingabe und das vorhandene Ziel bleiben byte-identisch
unverändert. Alte `MADQL 1;`-Programme behalten ihre eigenen Ablehnungsbeispiele: Ein
Blatt-Ausgabealias, gespeicherte `NATURAL`/`CROSS`-Links, eine geänderte Blatt-Quellenbindung,
eine unvollständige Blattprojektion, ein Zeichenkettenprädikat auf einem numerischen Feld und
eine strukturelle Apply-Änderung werden vor der Ausgabe abgelehnt (siehe §4–§6.4).

Bearbeiten ist nicht Rekonstruieren. `save` erstellt ein neues Dokument aus einem validierten
Programm, Bindungen und erfasstem Schema, mit vom Speicher vergebenen IDs, einem generierten
Tabellenlayout und (für moderne Programme) der normalisierten Revision-5-Definition. `apply`
schreibt eine neue Datei, die Layout, Gruppen, Quellen, Metadaten und überlebende Identitäten
des Basisdokuments erhält. Das Ändern eines Quellenendpunkts oder einer Anmeldeinformation ist
eine CLI-/Laufzeitoperation, keine MADQL-Bearbeitung; das Rekonstruieren des Layouts eines
vorhandenen Dokuments oder das Ändern eines Schemas ist keine Programmoperation.

---

## 7. Abnahmekorpus

Die Zeilen „Eingecheckter Test“ werden durch die genannten eingecheckten Tests ausgeübt. Die
Zeilen „Gebaute mad-Binärdatei“ wurden manuell gegen die gebaute `mad`-Binärdatei auf dem
aktuellen Master verifiziert und haben noch keine eigenen eingecheckten Prozesszusicherungen.
„Verbleibend“-Zeilen halten Grenzen fest, keine implementierten Ansprüche.

| Fall | Abdeckung | Grundlage |
| --- | --- | --- |
| Zwei-Quellen-Demoprogramm, exakte Spalten und Zeilen, JSON-Umschlag | `CLI/Tests/run-cli-tests.sh` (Teilzeichenkettenprüfungen) und gebaute `mad`-Binärdatei (voller Umschlag) | Eingecheckter Test + manuelle Verifikation |
| Parser-/Checker-Diagnosen: `E_VERSION`, `E_UNSUPPORTED` für Offline-`SELECT *`, `E_DUPLICATE`, `E_CYCLE`, `E_ROOT`, `E_FIELD`, Gruppierung `E_SYNTAX`, UTF-8-Spannen | `MAD/MADTests/MADQLTests.m` | Eingecheckter Test |
| Exakte Dezimal-`SUM`/`AVG`/`MIN`/`MAX`, deklarierte Skala, 38-stelliges/Überlauf-/nicht endliches/nicht ganzzahliges `E_UNREPRESENTABLE`, NULL-Aggregate | `MAD/MADTests/MADQLTests.m` | Eingecheckter Test |
| Lokaler Vergleich `E_TYPE`, Join-Eindeutigkeitswarnung, Warnung unabhängiger Quellen, Zeilenobergrenze `E_LIMIT`, Paging | `MAD/MADTests/MADQLTests.m` (Zeilenobergrenze, Paging, Warnungen ungleich null) und gebaute `mad`-Binärdatei (`E_TYPE`, Warntext) | Eingecheckter Test + manuelle Verifikation |
| Fehlende Bindung `E_SOURCE`, schlechte Syntax `E_SYNTAX`, Offset ohne Wurzel-`ORDER BY` `E_UNSUPPORTED` | `CLI/Tests/run-cli-tests.sh` | Eingecheckter Test |
| Typisierte Laufzeitparameter (alle Typen), Validierung vor der Verbindung, lokale/Quellenbindung, Trace-Redaktion | `CLI/Tests/run-madql-select-tests.sh` und `MAD/MADTests/MADQLTests.m` | Eingecheckter Test |
| Erhaltung von Öffnen/Speichern der Revision 2/3/4, transaktionale Revision-5-Migration und Rollback, Ablehnungen wegen Marker/Version/Digest/Struktur/kanonischem Text, Archiv-1.1-Fähigkeiten und Ablehnung unbekannter Fähigkeiten, kanonischer Round-Trip, Erhaltung von Alias/Umordnung/Prädikat/Layout beim Authoring, Aktualisierungs-/Parameterfehler | `MAD/MADTests/MADQLDocumentPersistenceTests.m` (identische Linux-/Windows-Kopien) | Eingecheckter Test (Apple/Linux/Windows) |
| Vollständiger moderner Dokumentlebenszyklus auf zwei SQLite-Quellen: Check/Save/Container-Speicher-Inspektion, validate/describe/query/inspect, Refresh/Result-Orakel, HTML-/CSV-Export, kanonisches Emit/Apply/Re-Emit, Alias-/Umordnungs-/Prädikat-Bearbeitungen mit Layouterhaltung, destruktive/Typ-/Quellenablehnungen, `--if-match`/Konflikt, Berichtsgruppen, geteiltes `WITH` + relationales `GROUP BY`, typisierte Parameter und Redaktionsscans | `CLI/Tests/run-madql-document-tests.sh` | Eingecheckter Test |
| Vier moderne Payroll-Berichtsfamilien und das Sechs-Quellen-/Vier-Ebenen-Ledger: Gleichheit eigenständiger/Dokument-Ergebnisse, exakte 1.000-Zeilen-Summen, gruppierte Berichte, kanonisches Apply, Verschiebung in Leerzeichen/Unicode, verteilte Aktualisierung/Validierung/Export des alten Beispiels | `CLI/Tests/run-modern-payroll-tests.py` | Eingecheckter Test |
| Alte `MADQL 1;`-Authoring-Roundtrips, Ablehnungen, Layoutidentität und Atomarität ohne Ausgabe | `CLI/Tests/run-authoring-tests.sh`, `run-sales-first-report-tests.sh` | Eingecheckter Test |
| Identität von Belegen für Aktualisierung/Export parametrierter Dokumente (`parameterDeclarationDigest`, schlüsselgebundener `parameterValueFingerprint`, Version-2-Ablehnung, fehlender/nicht passender Schlüssel, keine Klartextwerte) | Veröffentlichungsintegritätssuiten und `CLI/Tests/run-madql-document-tests.sh` | Eingecheckter Test / Stage-3C-Beleg |
| Einmal-`mad describe` aktive Spalten vs. `serve` `describe` Tabellenspalten, Knotenexport vs. Ergebnis | gebaute `mad`-Binärdatei | Manuelle Verifikation (kein eigener eingecheckter Test) |
| Alte Prädikat-Ausgabe, Blatt-Alias-Ablehnung, gespeicherte `EQUI`/`NATURAL`/`CROSS`, strukturelle Apply-Grenzen | gebaute `mad`-Binärdatei und alte Authoring-Suiten | Eingecheckter Test / manuelle Verifikation |
| Stage 3D direkte/verschachtelte/WITH-Joins, Verbundabfragen, Skalar-/CAST-/Rest-Matrix, C1-Parameter, portable Dokumente und Ablehnung durch alte Leser | `MAD/MADTests/MADQLTests.m`, `CLI/Tests/run-madql-stage3d-tests.py`, gemeinsame Persistenztests | Eingecheckter Test |
| Plattformübergreifende Live-Ausführung und Kollationsparität für MySQL/PostgreSQL/SQL Server; physische iOS-Leistung | Stage-3C-Beleg / verbleibende Verifikation | Verbleibend |

Das Dokumentkorpus läuft auf derselben Engine-Revision unter Linux, Windows und nativem macOS,
wo die Engine gebaut ist. Ein Build, der nur parst, ist nicht konform: Er muss speichern,
emittieren, anwenden, erneut öffnen, validieren und das Layout erhalten, wie §6.3 verlangt.

---

## 8. Entscheidungen und verbleibende Grenzen

| # | Entscheidung | Aktueller Status | Hinweise |
| --- | --- | --- | --- |
| 1 | Blattprojektion | Für Revision 5 gelöst | Explizite geordnete öffentliche Ausgaben; interne Felder verborgen; Layout bindet an öffentliche Ausgaben; alte Revision 2–4 behält aktiv-plus-erforderlich |
| 2 | Erstellung und IDs | Gelöst | `madql save` erstellt ein Dokument mit vom Speicher vergebenen IDs; modernes Apply bearbeitet kompatible Struktur, altes Apply kann Abfragen nicht erstellen/löschen |
| 3 | Gruppierung und Präsentationsgruppen | Für Revision 5 gelöst | Relationales `GROUP BY`/`HAVING` mit Aggregaten wird separat von `REPORT GROUP BY`-Präsentationsschlüsseln und `ORDER BY`-Zeilenreihenfolge gespeichert |
| 4 | Join-Typen | Gelöst | Moderne Grammatik hat `INNER`/`LEFT`/`RIGHT`/`FULL` mit beliebigem `ON`; gespeichertes altes `EQUI` liest inner und `NATURAL`/`CROSS` werden abgelehnt |
| 5 | SQL-Eingabe-Provenienz | Erhalten | `apply` erhält `sqlSourceText` unberührt und meldet keine Provenienzänderung |
| 6 | Literaltypisierung, NULL, Kollation | Für moderne Dokumente gelöst | Typisierte Literale, NULL, IN/BETWEEN/LIKE, Ausdrücke, CASE/COALESCE und zeitliche Formen machen Roundtrips; lokale Vergleiche lehnen verlustbehaftete Arten ab |
| 7 | Schema- und Katalogqualifizierung | Gelöst | Qualifizierte Quellen-/Tabellenpfade und decodierte Komponenten/Quote-Flags werden in `RptqMADQLNamePath` persistiert; alte deklarierte SQLite-Typen bleiben wie dokumentiert |
| 8 | Layout-Austausch | Separat | Layout bleibt außerhalb von MADQL; Layout-Austausch schützt Feldidentitäten und lehnt verwaisende Verweise ab |
| 9 | Treiberübergreifende Gleichheit | Ausdrückliches Scheitern | Lokale Vergleiche verwenden materialisierte SQLite-Werte und lehnen verlustbehaftete exakte Dezimal-/Binärvergleiche ab; Live-Treiberparität bleibt zu verifizieren |
| 10 | Sprach-/Versionsbenennung | Gelöst | Revision-5-Erweiterung trägt Format 1/Sprache 1; unbekannte Werte abgelehnt; `MADQL 1;` bleibt eine reine Legacy-Grammatik |
| 11 | Öffentliche Schemaoberfläche | Für Revision 5 gelöst | Nur öffentliche Ausgaben; describe/query/validate/result melden das öffentliche Schema oder das tatsächliche Ergebnis; verborgene Felder sind nicht adressierbar |
| 12 | Projektionsmodus-Opt-in | Gelöst | Revision 5 speichert Projektionsmodus 1 pro Knoten; alte Dokumente bleiben auf ihrer Revision und werden nie implizit migriert |
| 13 | Quellenbindung und Autorisierung | Gelöst | Bindungen und Zugangsdaten bleiben auf jeder Oberfläche außerhalb des Programmtexts; Quellensymbole persistieren unabhängig von Abfragenamen |
| 14 | Dokumentfreie Ausführung | Implementiert | Eigenständiger Executor materialisiert Zwischenabfragen in einem isolierten SQLite-Arbeitsbereich; Streaming-/begrenzte Speichersemantik bleibt erhalten |
| 15 | Speichern in `.mad` | Implementiert | `madql save` persistiert moderne Programme in Revision 5 oder alte Programme im alten Profil; generiertes Tabellenlayout; layoutfreie Berichte bleiben künftige Arbeit |

Verbleibende Grenzen und offene Produktentscheidungen: Stilllegung des alten `MADQL 1;` nach
Migration der alten Authoring-Abdeckung; ausdrückliche typisierte zeitliche/Währungs-
SQLite-Schemamigration; typbewusster exakter Dezimal-Pushdown für SQLite-quelllokales SQL;
treiberübergreifende Live-Belege für Kollation/Padding/Typäquivalenz; serve, das moderne
MADQL-Persistenz oder -Parameter als Sitzungsmethoden anbietet; und physische iOS-Leistungsmessung.

---

**Stage-3D-Grenze.** Direkte quellübergreifende Joins, Verbundabfragen (`UNION ALL`, `UNION`/`UNION DISTINCT`, `INTERSECT`, `EXCEPT`), exakte Skalarfunktionen, `CAST` und `%` sind in den eigenständigen und Revision-5-Dokumentprofilen implementiert und getestet. Dokument-Sprachversion 2 (Fähigkeit `madql-extended`) trägt diese Konstrukte; Sprachversion-1-Dokumente und ältere Leser bleiben kompatibel, und alte Leser lehnen Version-2-Dokumente vor jedem Schreiben ab. `INTERSECT ALL`/`EXCEPT ALL` bleiben abgelehnt. Formelelemente bleiben gespeicherter Text: Referenzen werden beim kompatiblen Anwenden erhalten/umgeschrieben, Arithmetik wird nur von MADQL-Abfragen ausgewertet, die Auswertung zur Druckzeit gehört zu Stage 3E. Quelllokale Sortierung auf MySQL/SQL-Server-Einzelquellenabfragen bleibt wegen NULL-Platzierungsäquivalenz konservativ abgelehnt; quellübergreifende, Verbund- und abgeleitete Abfragen sortieren lokal. Netzwerkdokumente speichern keine Transport- oder Vertrauensherabsetzung; Transport-Überschreibungen je Aufruf sind sitzungsbezogen und veröffentlichen nie. Rekursive CTEs, Fensterfunktionen, korrelierte Unterabfragen, DML, gespeicherte Prozeduren, ausführbare Benutzerfunktionen, ODBC, Zeitplanung und MCP bleiben außerhalb des Umfangs.

## 9. Übergabezusammenfassung

- **Welche Daten legt diese Abfrage offen?** Im eigenständigen Profil die expliziten geordneten
  Ausgaben des Programms. In einem modernen Revision-5-Dokument die geordneten öffentlichen
  Ausgaben des Wurzelknotens; interne Join-/Filter-/Sortier-/Gruppen-/Kindfelder sind privat und
  können nicht vom Layout gebunden werden. Im alten Profil sind die Laufzeitspalten eines Blatts
  seine aktiv-plus-erforderlichen Dokumentfelder; `node-result` oder ein Knotenexport ist die
  maßgebliche Lesung, nicht `describe` oder Programmtext.
- **Was überlebt eine Bearbeitung und erneutes Anwenden?** `emit` liest ein Dokument, ohne es zu
  ändern. Modernes `apply` schreibt ein neues Revision-5-Dokument unter Erhalt stabiler
  Knoten-IDs, Brückenzeilen, überlebender Abfragefeld-Identitäten, Layoutelemente/-gruppen/
  -abschnitte, Quellen, Endpunkte, Zugangsdaten (außerhalb des Dokuments), Parameterdeklarationen,
  Metadaten, Papier, Miniaturansicht, Containerfähigkeit und Digest, während es kompatible
  Prädikat-/Join-/Sortier-Bearbeitungen anwendet; inkompatible Änderungen werden vor dem
  Schreiben mit abhängigen Kennungen abgelehnt. Altes `apply` erhält seine etablierten
  Identitäten und `sqlSourceText` unter Ersetzung von Prädikaten und einer Sortierung. Eine
  abgelehnte Bearbeitung schreibt nichts; das neue Dokument hat keinen Cache bis zur
  Aktualisierung.
- **Was wird benötigt, bevor aus einem leeren Verzeichnis verfasst werden kann?** `madql save`
  erstellt einen Bericht aus einem Programm, wenn Quellenbindungen und ein erfasstes Schema
  (Snapshot oder live) geliefert werden, einschließlich moderner Programme mit Parametern,
  `WITH`-/verschachtelten Abfragen, Joins, Gruppierung und Aggregaten. Layout-Authoring sind die
  separaten Layout-Kommandos; Layout-Austausch, layoutfreie Berichte, Stilllegung des alten
  Profils und verbleibende Live-Treiberbelege bleiben in §8.

---

## 10. Referenzen

- [`docs/developers/cli.md`](cli.html) — aktuelle CLI-Kommandos, Optionen, Parameter,
  Generationsbelege und Grenzen.
- [`docs/developers/cli-spec.md`](cli-spec.html) — Kommando-, Prozess-, Ausgabe-, Zugangsdaten-,
  Layout- und Plattformverträge.
- [`docs/developers/sql-entry.md`](sql-entry.html) — der unabhängige SQL-Eingabe-Parser/-Compiler,
  den MADQL nicht zum Ersetzen verwendet.
- [`docs/developers/data-object.md`](data-object.html) — Definitions-, Schema- und
  Ergebnismengenvertrag.
- [Kompositionsberichte](../composition.html) — jeder Knoten ist ein Bericht; die Wurzel ist der
  Standardknoten.
- [`docs/developers/data-sources.md`](data-sources.html) — Quellenidentität,
  Endpunktnormalisierung und Zugangsdatenbindung.
- `MAD/Source/rptq/store/MADStoreSchema.m` — Speicherrevisionen und Abfragegraph-Entitäten;
  `MAD/Source/rptq/store/MADStore.m` — Leser-zuerst-Versionsprüfungen und Transaktionen.
- `MAD/Source/MADQL/MADQLDocumentPersistence.h` und `.m` — Revision-5-Schema, Marker,
  Validierung, strukturierte Zeilen, kanonischer Text/Digest und Brückenidentität.
- `MAD/Source/MADQL/MADQLDocumentAuthoring.h` und `.m` — `madql save`/`emit`/`apply`-
  Dokument-Authoring, semantischer Ausgabeabgleich und Layouterhaltung.
- `MAD/Source/MADQL/MADQLDocumentRefresh.h` und `.m` — Dokumentausführung, gestagte
  Cache-Veröffentlichung und Parametervalidierung.
- `MAD/Source/MADQL/MADQLStatement.m`, `MADQLBinding.m`, `MADQLCheck.m`, `MADQLExecutor.m` —
  Kandidat-2-Lexer/Parser, kanonischer Drucker, Binder, Checker, Executor und Parametervalidierung;
  `MAD/MADTests/MADQLTests.m` und `MAD/MADTests/MADQLDocumentPersistenceTests.m` — Grammatik-,
  Ausführungs-, Persistenz- und Archivtests.
- `CLI/Source/Commands/MADCLIAuthoringCommands.m`, `MADCLIQueryCommands.m`,
  `MADCLIReportCommands.m`, `MADCLIQueryCommands.h` — modernes/altes save/emit/apply,
  `check --for-save`, refresh/export-Parameter, describe/query/validate und inspect.
- `CLI/Tests/run-cli-tests.sh`, `run-madql-document-tests.sh`, `run-modern-payroll-tests.py`,
  `run-madql-select-tests.sh` und `run-authoring-tests.sh` — Prozesstests für eigenständiges
  MADQL, moderne Dokumentpersistenz/-aktualisierung, Parameter und altes Authoring.
