---
layout: default
lang: de-DE
---

## 7. Das Format, wie es definiert sein sollte

Dies ist das normative Ziel. Es weicht bewusst nur wenig vom Bestehenden ab,
weil das Bestehende nahezu richtig ist.

### 7.1 Identifikation nach Inhalt, nicht nach Namen

Eine `.mad`-Datei sollte mit einem festen Header **außerhalb** des
Komprimierungsstroms beginnen, damit ein Leser sie an den ersten Bytes erkennen
kann:

```
offset 0  8 bytes   "MADFILE\0"      magic
offset 8  2 bytes   uint16 LE        format major version
offset 10 2 bytes   uint16 LE        format minor version
offset 12 4 bytes   uint32 LE        flags (bit 0: WAL checkpointed)
offset 16 ...       bzip2 stream
```

Begründung: Das beseitigt das Windows-Problem. Die Dateiendung wird zu einer
*Konvention* für den Dateibrowser, nicht zu dem, was die Datei identifiziert. Eine
zu `.zip` umbenannte `.mad`-Datei oder ein Dokument, das über einen Kanal
empfangen wurde, der Dateiendungen verstümmelt, ist weiterhin erkennbar eine
`.mad`-Datei. Außerdem ermöglicht dies die Versionserkennung, ohne zu
dekomprimieren.

Der Header ist rückwärts inkompatibel zu den beiden ausgelieferten Beispielen. Das
ist *nur* akzeptabel, weil ein Leser zurückfallen kann: keine `MADFILE`-Magic → als
Legacy-Dokument der Version v0 behandeln (§7.4).

### 7.2 Ein Speicher mit Checkpoint

Der Schreiber führt vor dem Archivieren einen Checkpoint des WAL des Speichers
aus, sodass die Einträge WAL und SHM optional werden und ein Leser, der sie
vorfindet, sie erneut abspielen muss, statt sie zu ignorieren. Das Ergebnis wird
im Flag-Bit 0 des Headers festgehalten – **nicht** in `meta.plist`, das vor dem
Checkpoint geschrieben wird; das Flag ist also die maßgebliche Angabe und ohne
Dekomprimierung lesbar.

Damit schrumpfen auch die Dokumente: Das `Music`-Beispiel verwendet ein Drittel
seiner Bytes auf ein WAL, das ein Checkpoint in die Hauptdatei überführen würde.

### 7.3 Einträge

| Eintrag | Erforderlich | Inhalt |
|---|---|---|
| `meta.plist` | ja | `generator`, `version` |
| `requirements.plist` | für Dokumente, die erforderliche Fähigkeiten angeben (Komposition und/oder moderne MADQL-Definition) | `format`, `requiredCapabilities` (z. B. `query-composition`, `madql-definition`) |
| `StoreContent/<name>` | ja | die Dokumentdefinition |
| `StoreContent/<name>-wal` / `-shm` | nein | nur vorhanden, wenn kein Checkpoint ausgeführt wurde (Header-Flag-Bit 0 = 0) |
| `AdditionalContent/` | nein | `thumbnail@2x.png` |

### 7.4 Kompatibilität

- **v0** – was heute ausgeliefert wird: keine Magic, möglicherweise ein WAL,
  `version` 1. Leser müssen es auf unbestimmte Zeit akzeptieren; beide
  Beispieldokumente sind v0.
- **v1.0** – Magic-Header, Speicher mit Checkpoint, `version` 1, neue Einträge wie
  oben. Ein gewöhnlicher Bericht ohne erforderliche Fähigkeit wird als 1.0 ohne
  Requirements-Mitglied geschrieben.
- **v1.1** – ein Dokument, das erforderliche Fähigkeiten angibt: ein
  zusammengesetztes Dokument (`query-composition`), ein Dokument, dessen Speicher
  eine moderne MADQL-Definition in Revision 5 trägt (`madql-definition`), oder ein
  Dokument, das beides erfordert. Es hat denselben Header und dieselben Mitglieder
  wie v1.0, Minor-Version 1, plus `requirements.plist` mit den erforderlichen
  Fähigkeiten. Ein Leser prüft jede erforderliche Fähigkeit, bevor er den Speicher
  öffnet; eine unbekannte Fähigkeit oder ein fehlender bzw. fehlerhafter Datensatz
  in einem 1.1-Dokument wird mit einem Upgrade-/Lesefehler abgelehnt. Ein Leser, der
  nur 1.0 kennt, verweigert ein 1.1-Dokument mit einem Upgrade-Fehler, statt einen
  Speicher zu öffnen, dessen Schema er nicht lesen kann.

Ein Schreiber erzeugt v1 mit Minor 0 und ohne Requirements-Mitglied, wenn das
Dokument keine Fähigkeit erfordert, und andernfalls Minor 1 mit
`requirements.plist` (einer XML-Plist), die genau die erforderlichen Fähigkeiten
aufführt; er erzeugt nie `requirements.plist` ohne eine erforderliche Fähigkeit.
`meta.plist` bleibt unverändert. Ein Leser erkennt v0 am Fehlen der Magic.

Die Fähigkeitsliste kann für ein Revision-5-Dokument der Sprachversion 2 (Verbundabfragen, Skalarfunktionen, `CAST`, Rest) auch `madql-extended` enthalten. Ein Leser muss jede aufgeführte Fähigkeit vor dem Öffnen des Speichers erkennen und lehnt unbekannte vor dem Entpacken ab.
