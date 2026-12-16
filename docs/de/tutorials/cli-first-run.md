---
layout: default
title: "Ihr erster Lauf mit der `mad`-Kommandozeile"
description: "Bauen oder installieren Sie `mad`, führen Sie die Offline-Demo mit zwei Quellen aus, lesen und exportieren Sie ein Ergebnis, pinnen Sie eine Berichtsgeneration und verwenden Sie eine Service-Map."
lang: de-DE
---

# Ihr erster Lauf mit der `mad`-Kommandozeile

Dieses Tutorial verwendet die Stage-1-Oberfläche der Binärdatei `mad` auf dem aktuellen Branch `master`
(auch die Stage-2-Verfassungsoberfläche ist auf `master` implementiert, aber unveröffentlicht; das jüngste
stabile Release v0.8.0 liegt vor beiden) und führt von einem Build zu einer
funktionierenden Abfrage, einem aktualisierten Bericht und einem gepinnten Export. Es
verwendet die Offline-Demonstration für die Abfragehälfte und das eingecheckte Beispiel
`Chinook-Standard.mad` für die Berichtshälfte; kein Datenbankserver ist erforderlich. Der
Abschnitt zur Service-Map beschreibt die Kommandos und die Dateien, die ein Betreiber
bereitstellt, aber sein letzter Lauf braucht den Server, den die Bindungen benennen.

Jedes Kommando unten wird von diesem Build implementiert. Die vollständige Oberfläche steht
in [der CLI-Anleitung](../developers/cli.html); die Sprache in
[der MADQL-Spezifikation](../developers/madql-spec.html).

---

## 1. `mad` bauen oder installieren

**macOS (nativ).** Die CLI wird aus denselben Quellen wie die App gebaut, gegen die
zwölf `macosx`-Frameworks:

```sh
./Mac/build.sh --cli
Mac/build/mad-cli/mad version
```

Installieren Sie sie mit `--install-cli` unter einem Präfix:

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

Das paketierte Programm trägt dieselbe Binärdatei unter
`MAD Designer.app/Contents/MacOS/mad`, also hat ein Mac mit installierter App das
Werkzeug bereits.

**Linux (das Runtime-Image).** `./Linux/build.sh --runtime` baut `mad-cli:latest`:

```sh
./Linux/build.sh --runtime
docker run --rm -v "$PWD":/work mad-cli:latest mad version
```

Das veröffentlichte Image ist `ghcr.io/mthomason/mad`; unter Apple Silicon ziehen Sie den
amd64-Tag ausdrücklich:

```sh
docker run --rm --platform linux/amd64 -v "$PWD":/work \
    ghcr.io/mthomason/mad mad version
```

**Windows.** Aus einer erhöhten PowerShell-Eingabeaufforderung erzeugt der Engine-Build
`Windows\Engine\build\mad.exe`:

```powershell
pwsh -File .\Windows\Engine\build.ps1
$env:PATH = "$PWD\Windows\Engine\build;C:\GNUstep\x64\Release\bin;" + $env:PATH
mad version
```

Führen Sie die Installationsprüfung aus. Sie meldet die Build-Identität, das
Cache-Verzeichnis, die gelinkten Treiber, Exporter und den Meldungskatalog:

```sh
mad doctor
```

---

## 2. Die Offline-Demonstration ausführen

`mad demo` schreibt zwei SQLite-Datenbanken, eine Bindungsdatei und ein MADQL-Programm. Es
braucht nie einen Server.

```sh
mad demo --out trial
cd trial
mad run balance.madql
```

Das Verzeichnis enthält `billing.sqlite3`, `ledger.sqlite3`, `sources.json` und
`balance.madql`. `mad run` findet `sources.json` neben dem Programm, also ist keine Option
nötig. Das Programm verknüpft ein Blatt auf `billing` mit einem auf `ledger`, lokal, und
sortiert das Ergebnis:

```
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
```

`NULL` ist die Markierung für SQL NULL. Das Programm ist das aus
[der MADQL-Spezifikation](../developers/madql-spec.html) §0.1; öffnen Sie `balance.madql`, um
die beiden `SOURCE`-Deklarationen, die beiden Blattabfragen und die zusammengesetzte Abfrage
zu sehen.

`check` validiert das Programm ohne Verbindung, und `plan` zeigt seine Stufen und das
Quell-SQL, das es ausführen wird:

```sh
mad check balance.madql
mad plan balance.madql
```

Die Prüfung warnt, dass der Verknüpfungsschlüssel nicht als eindeutig bewiesen ist und dass
die beiden Quellenlesungen keine eine Transaktion sind. Keine der Warnungen ist ein Fehler;
sie sagen, was das Ergebnis garantiert und was nicht.

---

## 3. JSON, CSV oder eine schmalere Seite anfordern

`--json` schreibt einen Kommando-Umschlag. Die Spalten, Zeilen und Zählungen des Ergebnisses
sind Mitglieder dieses Objekts:

```sh
mad run balance.madql --json
mad run balance.madql --format csv --out balance.csv
head -2 balance.csv
```

`--format csv` schreibt die Kopfzeile aus den Ausgabeschlüsseln und jede Zeile in der
Ergebnis-Seite. `--columns` wählt und ordnet Ausgabeschlüssel, und `--limit` und `--offset`
blättern die Zeilen:

```sh
mad run balance.madql --columns total,amount --limit 2
mad run balance.madql --format ndjson --limit 1
```

Die Formate Tabelle und Text zeigen standardmäßig 25 Zeilen; die Datenformate CSV, JSON und
NDJSON tragen jede Zeile in der Seite. `--format json` schreibt das nackte Ergebnisobjekt;
`--json` schreibt den Kommando-Umschlag. Bei `run` und `result` ist die Kombination von
`--json` mit einem Nicht-JSON-`--format` ein Nutzungsfehler.

---

## 4. Einen Bericht inspizieren und aktualisieren

Kehren Sie vor diesen Kommandos zum Repository-Stamm zurück (`cd ..` von `trial`). Die
`/tmp`-Pfade unten sind POSIX-Beispiele; unter Windows verwenden Sie ein beschreibbares
Verzeichnis. Der Beispielbericht des Repositorys speichert eine Sqlite3-Quelle und eine
Abfrage. Diese Kommandos sind offline:

```sh
mad inspect Samples/Reports/Chinook-Standard.mad
mad describe Samples/Reports/Chinook-Standard.mad --json
mad query Samples/Reports/Chinook-Standard.mad
mad validate Samples/Reports/Chinook-Standard.mad
```

`inspect` liest den Container (`--json` fügt den Abfragegraphen und den Cache-Status
hinzu); `describe` listet die erfassten Tabellen, Felder und Ausgabeschlüssel; `query` gibt
das erzeugte SQL aus; `validate` meldet `valid · 0 diagnostics` für das Beispiel.

Kopieren Sie das Beispiel vor der Aktualisierung, damit die eingecheckte Datei unberührt
bleibt, und veröffentlichen Sie dann ein Ergebnis und lesen Sie es offline:

```sh
cp Samples/Reports/Chinook-Standard.mad /tmp/chinook.mad
mad refresh /tmp/chinook.mad --json
mad result /tmp/chinook.mad --limit 5
mad result /tmp/chinook.mad --summary --json
mad export /tmp/chinook.mad --cached --format csv --out /tmp/chinook.csv
```

`refresh` verbindet sich, führt die Abfrage aus und veröffentlicht eine Generation; `--json`
meldet sowohl den Versuch als auch das derzeit verfügbare Ergebnis. `result` liest den
veröffentlichten Cache ohne Verbindung, und `--summary` gibt nur Metadaten und Spalten
zurück. `export --cached` rendert das veröffentlichte Ergebnis, statt erneut zu
aktualisieren.

Eine Aktualisierung schreibt einen Beleg, `generation.json`, neben den Zeilen-Cache. Ein
Generationstoken ist undurchsichtig; lesen Sie eines aus einem Ergebnis und fragen Sie dann
genau diese Veröffentlichung an:

```sh
mad result /tmp/chinook.mad --json --limit 1
# copy the "generation" member, then:
mad result /tmp/chinook.mad --generation "$GENERATION" --limit 5
mad export /tmp/chinook.mad --generation "$GENERATION" --format csv --out /tmp/pinned.csv
```

`--cached` und `--generation` schließen sich gegenseitig aus. `--max-age-seconds` weist eine
Veröffentlichung zurück, die älter als die Grenze ist; der Vergleich verwendet nur die
Veröffentlichungszeit des Belegs, nicht die Zeit, zu der die Zeilen abgerufen wurden:

```sh
mad result /tmp/chinook.mad --max-age-seconds 3600 --summary
```

Eine fehlgeschlagene Aktualisierung lässt die vorherige Generation unberührt. Die Zeilen
eines Nicht-Wurzel-Knotens werden ebenfalls über den Beleg gelesen, weshalb ein
Knotenergebnis eine von diesem Build ausgeführte Aktualisierung braucht. `mad write` kopiert
das Dokument, ohne es zu bearbeiten:

```sh
mad write /tmp/chinook.mad --out /tmp/chinook-copy.mad --reproducible
```

`--reproducible` legt die Zeit, den Besitz und die Mitgliederreihenfolge des Archivs fest,
sodass dasselbe Dokument auf jeder Plattform dieselben Bytes schreibt.

---

## 5. Zugangsdaten mit einer Service-Map

Eine Bindungsdatei enthält nur nicht geheime Endpunktfelder. Speichern Sie diese als
`sources.json` in einem Arbeitsverzeichnis; sie ist nicht die Bindungsdatei der Demo:

```json
{"billing":{"driver":"mysql","host":"billing.example.com","port":3306,"database":"billing"},
 "ledger":{"driver":"postgres","host":"ledger.example.com","port":5432,"database":"ledger"}}
```

Die Tabellen `Invoice` und `Payment` des Demo-Programms müssen auf den gebundenen Quellen
existieren; verwenden Sie andernfalls Ihr eigenes MADQL-Programm und Ihre eigenen
Tabellennamen. Eine Service-Map ist der headless, dateibasierte Zugangsdatenspeicher. Erzeugen Sie eine
deaktivierte Vorlage für die Quellen in einer Bindungsdatei:

```sh
mad credentials template --bindings sources.json --out credentials.json
mad credentials list --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

Die Vorlage benennt ein Profil und eine Bindung pro passwortführender Quelle und enthält
kein Geheimnis. Ein Betreiber aktiviert die Profile und stellt das Geheimnis-Envelope jedes
Profils im Zugangsdatenverzeichnis bereit, unter dem Dateinamen, den sein `secretRef` nennt.
Der Provider ist schreibgeschützt: er validiert das Verzeichnis und jede Datei (keine
Symlinks, eine reguläre Datei, höchstens 64 KiB, private Berechtigungen, der effektive
Benutzer als Eigentümer) und sucht nie nach etwas anderem.

`credentials check` prüft jede erforderliche Bindung vorab, ohne sich zu verbinden; es
scheitert, bis die Envelopes bereitgestellt sind. Der Lauf liefert dann dieselbe Map und
dasselbe Verzeichnis:

```sh
mad credentials check --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
mad run balance.madql --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

Auf einem systemd-Host liefert `CREDENTIALS_DIRECTORY` das Verzeichnis, wenn
`--credential-dir` fehlt. Unter macOS und Windows ist außerdem ein nativer Benutzerspeicher
verfügbar: `--store user` wählt die Keychain oder den Credential Manager, und
`mad credentials add ... --prompt` (macOS) erzeugt ein Profil und eine Bindung.

Für ein Einmal-Zugangsdatum kommt das Passwort über die Standardeingabe, und der Endpunkt
wird durch seinen SHA-256-Digest gepinnt. Lesen Sie den Digest mit `sources show`:

```sh
mad sources show billing --bindings sources.json --json
printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

Passwörter werden nie in argv akzeptiert. `--credentials USER:PASS` wurde mit dem
Legacy-Dispatcher entfernt; verwenden Sie Einmal-Eingabe, eine Service-Map oder den nativen
Speicher. Linux verwendet den Secret Service der Sitzung, wenn es mit `libsecret-1` gebaut
wurde; ein Build ohne ihn meldet `libsecret_absent`, und eine Sitzung ohne Bus meldet
`no_session_bus`. Die Service-Map und die Einmal-Eingabe funktionieren weiterhin ohne
Desktop-Sitzung.

---

## 6. In ein Skript packen

Ein CI-Job oder Cron-Eintrag verwendet dieselben Kommandos. Dieses Skript aktualisiert die
Demo, schreibt CSV nur, wenn die Datei nicht existiert, und liest die Zeilenzahl aus dem
JSON-Umschlag:

```sh
#!/bin/sh
set -eu
cd "$(dirname "$0")"
mad run balance.madql --bindings sources.json --format csv \
    --out reviewed.csv --no-clobber
rows=$(mad run balance.madql --json | \
    python3 -c 'import json,sys; print(json.load(sys.stdin)["rowCount"])')
printf 'balance: %s rows\n' "$rows"
```

Speichern Sie es als `report.sh` neben `balance.madql`, machen Sie es ausführbar und führen
Sie es einmal aus. Ein zweiter Lauf scheitert an `--no-clobber`, statt das geprüfte CSV zu
überschreiben, was das beabsichtigte Verhalten für ein eingechecktes Artefakt ist.

---

## 7. Wie es weitergeht

- [Die CLI-Anleitung](../developers/cli.html) ist die vollständige Oberfläche: Discovery, der
  JSON-Umschlag und Exit-Codes, Zeilen und Terminals, Zugangsdaten, Generationen und Grenzen.
- [Die MADQL-Spezifikation](../developers/madql-spec.html) gibt die Grammatik und die
  lokale Vergleichs- und Aggregationssemantik.
- [Der Entwurf der CLI-Schnittstelle](../developers/cli-spec.html) ist der zukünftige Vertrag
  für die zurückgestellten Stage-3-Oberflächen: Jobs, die Shell und MCP.

Der aktuelle Branch `master` implementiert Stage 1, Stage 2 und Stage 3C Autorierung — `madql
save`, `emit` und `apply` (moderne Revision-5-MADQL-Dokumentpersistenz und die Grenze der
alten Bearbeitung von `MADQL 1;`), `check --for-save`, `layout`, Quellenmigration, `labels`,
`compose` und `diff` —, aber kein getaggtes Release enthält sie: Das jüngste stabile Release
v0.8.0 liegt vor diesen Stages. Jobs, die interaktive Shell und MCP bleiben Stage 3.
Eigenständige MADQL-Befehle und `mad refresh`/`mad export` für moderne
Revision-5-MADQL-Dokumente akzeptieren typisierte Laufzeitparameter über `--param NAME=JSON`
und `--params FILE`; Werte werden vor Verbindungen validiert und nie im Dokument, Cache oder
in Logs gespeichert, während Befehle des alten Bearbeitungsprofils für `MADQL 1;` sie
weiterhin zurückweisen. Verwaltete Netzwerkquellen verwenden standardmäßig `verify-full`, und
jede Aktualisierung und jeder Export verwendet dieselbe verwaltete Richtlinie. Eine
Aktualisierung nicht gespeicherter oder vorübergehend überschriebener Arbeit ist eine
Sitzungsvorschau: Sie speichert das Dokument nicht und ersetzt sein veröffentlichtes
Ergebnis nicht.
