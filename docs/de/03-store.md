---
layout: default
lang: de-DE
---

## 3. Der Speicher

`StoreContent/analyitics` ist eine gewöhnliche SQLite-Datenbank:

```
StoreContent/analyitics: SQLite 3.x database, last written using SQLite version 3043002,
  writer version 2, read version 2, file counter 52, database pages 126, cookie 0x6e,
  schema 4, largest root page 113, UTF-8, vacuum mode 1, version-valid-for 52
```

Er enthält die **Dokumentdefinition**: die Abfrage, ihre Tabellen und Joins, die
Bereiche und Elemente des Berichts sowie den Schema-Snapshot der Datenbank. Das
Core-Data-Modell ist `MAD/MAD.xcdatamodel`; alle seine Entitäten tragen das
Präfix `Rptq` (`RptqDocument`, `RptqQuery`, `RptqDocumentElement`,
`RptqDocumentSection`, …).

Die ersten beiden unten beschriebenen Eigenschaften betreffen den historischen Core-Data-Speicher vor der Migration; aktuelle Dokumente verwenden den portablen Speicher in §3.1 (`docs/project/design/MAD_STORE_MIGRATION.md`).

Zwei Eigenschaften dieses Speichers sind entscheidend für die Portabilität:

1. **Er wird im WAL-Modus geschrieben.** `-wal` und `-shm` werden zusammen mit der
   Hauptdatenbank im Archiv ausgeliefert. Ein Leser, der nur `analyitics`
   extrahiert und das WAL ignoriert, liest eine Datenbank, die bis zu einem
   Checkpoint veraltet ist. Im `Music`-Beispiel ist das WAL **313 KB groß bei
   einer Hauptdatei von 516 KB** – das ist kein theoretisches Risiko.
2. **Er ist ein Core-Data-Speicher**, sein Schema stammt also von Core Data und
   nicht von uns. Ihn ohne Core Data zu lesen bedeutet, die eigenen Tabellen von
   Core Data zu lesen. Das ist möglich – es ist SQLite, und die Abbildung ist
   stabil –, aber es ist der Teil dieses Formats, der einen Leser an Core Data
   bindet, und der Grund, warum die Ablösung von Core Data hier wichtiger ist als
   an jeder anderen Stelle.

### 3.1 Der portable Speicher (seit der Speichermigration)

Seit der Speichermigration (`docs/project/design/MAD_STORE_MIGRATION.md`) lebt die
Definition eines Dokuments in einem portablen SQLite-Speicher eigener Bauart.
Sein Schema wird durch die handgepflegten `MADStoreSchema`-Deskriptoren
(`MAD/Source/rptq/store/`) beschrieben, von `-createSchemaSQL` erzeugt und von
`MADStoreTests` gegen das kompilierte Modell abgeglichen. Der Speicher führt seine
Schema-Revision in `PRAGMA user_version`; die Leiter ist:

| Revision | Bedeutung |
|---|---|
| 1 (fehlend oder 0) | das Schema, wie es ausgeliefert wurde |
| 2 (`MADStoreCurrentVersion`) | ergänzt `RptqQuery.sqlSourceText`, das vom Benutzer eingefügte SQL, unverändert aufbewahrt (`docs/developers/sql-entry.md` §8); gewöhnliche Berichte werden in dieser Revision geschrieben |
| 3 | ergänzt Kompositionsfelder (`name`, `rootQuery`, `upstreamQuery`, `outputIndex`/`outputKey`) |
| 4 (`MADStoreCompositionVersion`) | ergänzt Layout-Eigentum pro Knoten (`RptqDocumentSection.ownerQuery`); zusammengesetzte Dokumente werden in dieser Revision geschrieben |
| 5 (`MADStoreMADQLVersion`) | ergänzt die strukturierte MADQL-Definitionserweiterung; ein Dokument mit einem modernen MADQL-Programm wird in dieser Revision geschrieben |

`MADStoreMaximumReadableVersion` ist 5. `MADStore` liest `PRAGMA user_version` und
verweigert einen Wert über 5 mit `MADStoreErrorUnsupportedVersion` vor Journalmodus-,
Schemaerstellungs-, Extraktions- oder Migrationsschreibvorgängen. Revisionen 2–4
öffnen sich genau wie zuvor und tragen keine Revision-5-Tabellen; Öffnen, Speichern,
Validieren oder Aktualisieren eines Alt-Dokuments lässt dessen Revision und das
Fehlen der Erweiterungstabellen unverändert. Revision 5 wird nur durch die explizite
transaktionale MADQL-Migration bzw. -Schreibung (2→3→4→5 oder 4→5) erstellt; ein
fehlgeschlagener Schreibvorgang oder eine schreibgeschützte Verbindung macht die
Erweiterungstabellen und den Versionsstempel rückgängig. Kompositionsschreibvorgänge
stempeln explizit Revision 4 und heben einen Alt-Speicher nie auf 5 oder senken eine
vorhandene Revision 5. Jeder Deskriptor markiert die Revision, die ihn eingeführt hat,
mit `introducedInVersion` in `MAD/Source/rptq/store/MADStoreSchema.m`.

Die Komposition ergänzte in Revision 3:

| Ergänzung | Zweck |
|---|---|
| `RptqQuery.name` | Ein benutzerseitig lesbarer Name für einen Bericht im Graphen. |
| `RptqDocument.rootQuery` | Der Standardbericht des Dokuments (das Ergebnis). |
| `RptqQueryTable.upstreamQuery` | Eine Tabelle, deren Quelle eine andere Abfrage ist, keine entfernte Schematabelle. |
| `RptqQueryField.outputIndex`, `RptqQueryField.outputKey` | Der stabile Name und die Reihenfolge der Ausgabespalten eines komponierenden Berichts. |

Revision 4 ergänzt `RptqDocumentSection.ownerQuery`: Jede Abfrage kann eigene
Layoutbereiche und -elemente besitzen, sodass jeder Bericht einer Komposition eigene
Bänder und Feldbindungen hat. Ein Leser muss jeden Schritt bis zur `user_version`
des Dokuments anwenden; ein älterer Leser verweigert ein neueres Dokument, statt ein
Teil-Schema zu lesen. Ein Revision-4-Speicher beansprucht nie die Revision-5-MADQL-Erweiterung, die er nicht trägt.

**Revision 5: die strukturierte MADQL-Definition.** Ein aus einem modernen Kandidat-2-MADQL-Programm gespeichertes Dokument (`madql save`) wird in Revision 5 geschrieben. Die Erweiterung ergänzt normalisierte Tabellen unter dem Präfix `RptqMADQL`: `RptqMADQLProgram` (eine Markerzeile mit `formatVersion`, `languageVersion`, `definitionDigest`, `rootNodeID` und kanonischem Text), geordnete Zeilen `Source`, `Parameter`, `QueryNode`, `SelectItem`, `Relation`, `OrderKey` und `Output` sowie `Expression`/`ExpressionArgument`- und `NamePath`-Referenzzeilen. Die strukturierten Zeilen sind maßgeblich; kanonisches MADQL wird als regenerierbarer Sekundärtext aufbewahrt, dessen `sha256:`-Digest bei jedem Lesen geprüft wird. Ein Revision-5-Lesevorgang validiert die einzelne Programm-Markerzeile, das Format-/Sprachversionspaar (beide 1), den Digest, die Baum-Integrität, Referenzen, Brückenidentitäten und den kanonischen Text; eine fehlende, doppelte, unvollständige, unbekannt-versionierte oder nicht übereinstimmende Definition schlägt mit `MADStoreErrorInvalidMADQLDefinition` fehl und fällt nie auf den alten Abfragegraphen zurück. Keine Anmeldedaten, kein geheimes Material, keine Laufzeit-Parameterwerte, Voreinstellungen oder Ergebniszeilen werden in der Erweiterung gespeichert. Jeder Abfrageknoten hat eine stabile Brückenzeile `RptqQuery`, und jede öffentliche Ausgabe eine Brückenzeile `RptqQueryField` mit ihrer `outputKey`/`outputIndex`; Layoutelemente, Gruppen und Sortierungen binden weiterhin an diese stabilen Feldidentitäten. Nur-Layout-Speicherungen erhalten die vorhandenen Erweiterungszeilen, den Definitions-Digest und die Fähigkeit `madql-definition`; kompatible Bearbeitungen schreiben die validierten Erweiterungszeilen und den Digest des kanonischen Texts atomar neu und bewahren die fortbestehenden Brücken-/Layoutidentitäten sowie die Fähigkeit.

Die Felder der Tabelle `RptqQuery`:

| Spalte | Typ | Hinweise |
|---|---|---|
| `identifier` | INTEGER | der Zeilenschlüssel |
| `cachedText` | TEXT | |
| `override` | INTEGER | |
| `overrideText` | TEXT | |
| `sqlSourceText` | TEXT | die zuletzt erfolgreich angewendete eingefügte Anweisung, unverändert; andernfalls NULL |
| `inDatabase_identifier` | INTEGER | Fremdschlüssel auf `RptqDatabase` |

Diese Spalten sind in Revision 5 unverändert: Brückenzeilen verwenden sie wie bisher. `sqlSourceText` bleibt die Herkunft einer eingefügten SQL-Eingabeanweisung und ist unabhängig von einer gespeicherten MADQL-Definition.

**Stage-3D-Sprachversionen.** Revision 5 akzeptiert `languageVersion` 1 oder 2. Version 2 ergänzt `RptqMADQLQueryExtension` (Mengenoperator- und Operandenkanten) sowie `RptqMADQLExpressionExtension` (Skalarfunktions- und `CAST`-Metadaten), die nur von Version-2-Dokumenten benötigt und über die Fähigkeit `madql-extended` deklariert werden; Version-1-Dokumente enthalten keine Erweiterungszeilen; der Revision-5-Schreiber legt beide neuen Erweiterungstabellen für Version 1 leer an (ältere Leser tolerieren diese leeren Tabellen) und behält die kanonischen Textzusagen. Eine Version-2-Struktur, die Version 1 beansprucht oder eine erforderliche Erweiterungstabelle vermisst, scheitert mit `MADStoreErrorInvalidMADQLDefinition`, statt teilweise zu öffnen. Verbundknoten speichern Operanden in der Abfrageerweiterung und halten ihre Armknoten als Bereichskinder.
