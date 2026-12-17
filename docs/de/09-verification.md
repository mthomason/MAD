---
layout: default
lang: de-DE
---

## 9. Verifikation

Die Aussagen in §§2–5 sind reproduzierbar (aus dem Wurzelverzeichnis des
Repository ausführen):

```sh
tar tjf MADDesigner/Resources/Assets/Samples.xcassets/Reports/Music.dataset/Music.mad
mkdir -p /tmp/mad && tar xjf … -C /tmp/mad
plutil -p /tmp/mad/meta.plist
file /tmp/mad/StoreContent/analyitics
```

Die Aussagen in §5 sind aus einem Geräte- oder Simulator-Container
reproduzierbar:

```sh
ls -la ~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Library/Caches/<dataTableIdHash>/
```

Jede Änderung am Format muss die Round-Trip-Fixtures erweitern, die in
`docs/developers/cli.md` §6 beschrieben sind, damit die Definition in dieser
Datei durch einen Test und nicht durch diese Prosa fixiert wird. Das Fixture des
Containers existiert seit dem 2026-10-16
(`../../Linux/Tests/MADArchiveManagerTests.m`: entpacken, neu packen, erneut
entpacken, Eintragsliste und Bytes unverändert), und das Checkpoint-Bit aus §7.2
wird durch den Schreiber fixiert, der es setzt (`mad write`). Der *reproduzierbare
Modus* des Schreibers – feste Zeitstempel der Einträge, Besitz 0, sortierter
Durchlauf – ist es, was die Dokumente zweier Plattformen gleich macht; er ist
opt-in, ein gewöhnliches Archiv zeichnet also weiterhin die Metadaten des
Dateisystems auf, und er ist keine Formatversion (die Datei ist in beiden Fällen
v1).

Revision-5- und Container-1.1-Fixtures werden durch `MAD/MADTests/MADQLDocumentPersistenceTests.m`
und seine identischen Linux- und Windows-Kopien fixiert. Sie decken das Öffnen und
die Speicherbewahrung von Revision 2/3/4 ab (keine Erweiterungstabellen,
`user_version` unverändert, kein Archiv-Neuschreiben); die transaktionale
Revision-5-Migration/-Schreibung und den Rollback (einschließlich Ablehnung bei
Schreibschutz); Ablehnungen wegen fehlender/doppelter Markerzeile, fehlender
Erweiterungstabelle, unbekannter Format-/Sprachversion, fehlerhafter Digest-/Wurzel
und widersprüchlicher Version; eine Revision oberhalb des lesbaren Maximums wird als
nicht unterstützt abgelehnt; Container-1.1-`requirements.plist`-Fähigkeiten
(`query-composition` und `madql-definition`), gewöhnliche 1.0-Archive ohne
Requirements-Mitglied und die Ablehnung unbekannter Fähigkeiten; kanonischen
Round-Trip, Struktur-Autorschaft und Digest-Prüfung; exakte Dezimalzahlen,
`WITH`-/Shared-Node-Wiederverwendung, Joins und Parameter; die Erhaltung von
Alias/Reihenfolge/Prädikat/Layout bei der Autorschaft; sowie Fehler bei der
Aktualisierungsveröffentlichung und Parameterprüfung. Die prozessweiten
Lebenszyklus-Fixtures `CLI/Tests/run-madql-document-tests.sh` und
`CLI/Tests/run-modern-payroll-tests.py` ergänzen Container-/Speicher-Inspektion,
Stabilität von kanonischem Emit/Apply sowie Parameter-/Redaktionsprüfungen.

§5 ist der Teil ohne ein solches Fixture – die Begleitdateien werden hier
anhand von Messungen beschrieben, und nichts schlägt fehl, wenn die Messung nicht
mehr stimmt.

Stage 3D ergänzt gemeinsame MADQL-Prüfungen für direkte quellübergreifende Joins, Verbundabfragen (`UNION ALL`, `UNION`, `INTERSECT`, `EXCEPT`), Skalarfunktionen, `CAST` und Rest; Persistenztests für Revision-5-Sprachversion-2-Erweiterungszeilen und die Fähigkeitsablehnung durch alte Leser; die Prozessabnahme `CLI/Tests/run-madql-stage3d-tests.py` über tragbare SQLite-Fixtures; sowie Live-Abnahmebelege für SQL Server 2022, PostgreSQL 17 und MySQL 8.4 für die Szenarien A, B und C1 mit anschließend entfernten testeigenen Datenbanken und Rollen.
