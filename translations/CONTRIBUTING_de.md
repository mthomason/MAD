[English](../CONTRIBUTING.md) | [简体中文](CONTRIBUTING_zh.md) | [日本語](CONTRIBUTING_ja.md) | [Português (Brasil)](CONTRIBUTING_pt-BR.md) | **Deutsch** | [Español](CONTRIBUTING_es.md)

# Zu MAD beitragen

Danke, dass Sie hier sind. MAD (Mobile Analytics Document) ist ein offenes Format und eine einbettbare Engine für relationales Reporting: das `.mad`-Dokument, die Engine, die es aktualisiert und rendert, die Apps MAD Designer und MAD Viewer und die `mad`-CLI. Die Apps laufen unter macOS, Windows und iOS (iOS ist zwischen Releases und kehrt Anfang 2027 zurück); die headless Engine und die CLI laufen unter Linux und Windows, und unter macOS baut `./Mac/build.sh --cli` ein natives `mad` (der ältere Entwickler-Build über den iOS-Simulator `CLI/build.sh` bleibt für Abhängigkeitstests). Dreizehn Frameworks bilden das Repository — zwölf bauen für macOS wie für iOS, und zwölf kompilieren headless unter Linux und Windows.

Es ist ein Maintainer und ein offener Entwicklungsprozess; Beiträge jeder Größe sind willkommen, das Review ist exakt, und die beste erste Änderung ist klein. Diese Seite ist der Einstieg, und [`AGENTS.md`](../AGENTS.md) ist die Karte für KI-Agenten.

## Vor Ihrer ersten Änderung

Forken Sie das Repository, klonen Sie Ihren Fork, und bauen und testen Sie, bevor Sie etwas ändern, damit Sie wissen, wie Grün aussieht. Der gemeinsame DerivedData-Pfad ist nicht optional: Die Frameworks verweisen über `BUILT_PRODUCTS_DIR` aufeinander.

| Bedarf | Wofür | Hinweise |
| --- | --- | --- |
| macOS mit Xcode | die macOS- und iOS-Apps und die Apple-Frameworks | iOS 15+ und natives macOS 12.0+; Objective-C |
| Docker | der headless Linux-Build | der erste Lauf baut die libobjc2/GNUstep-Toolchain aus dem Quellcode |
| Optional: MySQL, SQL Server, PostgreSQL | die Live-Treiber-Suiten | die Suiten werden übersprungen, wenn kein Server erreichbar ist; [`DEVELOPER.md`](../docs/project/build/DEVELOPER.md) enthält Container |

```sh
# iOS — any framework's suite; pick a simulator by id from the list
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
    -destination 'platform=iOS Simulator,id=<device-udid>' \
    -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared

# macOS — the app and its end-to-end smoke suite
./Mac/build.sh --smoke-test

# Linux — the headless engine: 132 suites, 1,414 tests
./Linux/build.sh
```

[`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md) enthält die vollständige Befehlmatrix, den Bibliotheksbuild und die Einrichtung der Testdatenbanken.

## Eine erste Aufgabe wählen

Alles hier beginnt bei einer grünen Basislinie und einer begrenzten Änderung. Diese Bereiche sind für einen ersten Pull Request zugeschnitten:

* **Eine Dokumentationskorrektur.** Ein falscher Befehl, eine veraltete Tatsache, ein defekter Link oder ein klareres Beispiel. Eine Korrektur fügt keine öffentliche Seite hinzu: Die Dokumentation umfasst sechs Sprachen und 45 öffentliche Dokumente — 35 Seiten der Website, 10 Root- und Ordnerdokumente (4 im Repository-Root) —, und eine neue Seite muss sofort in alle fünf anderen Sprachen übersetzt werden.
* **Ein Test, der einen bekannten Fehler festnagelt.** Ein offenes Issue, das einen Defekt benennt, ist ein Zeuge, der geschrieben werden will: Machen Sie den Fehlschlag reproduzierbar und beheben Sie ihn dann.
* **Ein kleiner Exporter.** Ein neues Ausgabeformat über `MADReportExporterRegistry`; die Registry nimmt eine Unterklasse, keinen Fork.
* **Eine begrenzte Korrektur an einem vorhandenen Treiber.** Eine Korrektur oder kleine Verbesserung am MySQL-, SQL Server-, PostgreSQL- oder SQLite-Treiber.

Ein ganz neuer Datenbanktreiber ist ein fortgeschrittener Beitrag, nicht der beabsichtigte erste: Jeder Treiber ist ein eigenes Framework mit eigener C-Client-Bibliothek, eigenem Live-Testserver und headless Quellinventar. Das [Tutorial zum Schreiben von Treibern](../docs/de/tutorials/driver-authoring.md) führt durch, wenn Sie bereit sind.

Suchen Sie nach dem Label [`good first issue`](https://github.com/mthomason/MAD/labels/good%20first%20issue) und fragen Sie in den [Diskussionen](https://github.com/mthomason/MAD/discussions), wenn der Umfang unklar ist. Um ein Issue zu beanspruchen, kommentieren Sie, dass Sie es übernehmen; dieser Kommentar ist die Beanspruchung, und es gibt keinen separaten Zuweisungsschritt.

## Die Test-first-Regel

**Schreiben Sie zuerst den fehlschlagenden Test.** Das ist die Kultur des Projekts, kein Vorschlag: Der Test nagelt das Verhalten fest, bevor der Code existiert, und die Korrektur ist die Änderung, die ihn grün macht. Bei Format- oder Datenarbeit machen Sie einen Snapshot des Fixtures vor der Änderung, statt den erwarteten Wert mit neuem Code zu erzeugen — das Fixture ist der Zeuge, dass das Verhalten real war.

Die Schleife, in dieser Reihenfolge:

1. Fügen Sie einen fehlschlagenden Test hinzu, der das beabsichtigte Verhalten beschreibt.
2. Führen Sie ihn aus; beobachten Sie, dass er aus dem richtigen Grund fehlschlägt.
3. Implementieren Sie und machen Sie ihn grün.
4. Führen Sie die gesamte Suite für das aus, was Sie berührt haben — die iOS- und macOS-Targets des betroffenen Frameworks, die macOS-Smoke-Suite für App-Änderungen und `./Linux/build.sh`, wenn der headless Build die Datei kompiliert (`Linux/cmake/*Sources.cmake`, `Windows/Engine/cmake/*Sources.cmake`). Jeder Commit muss jede Suite grün hinterlassen.

Die Linux-Suiten zeichnen bekannte Plattformabweichungen als `NEED`-Zeilen auf, statt sie stillschweigend zu überspringen — eine neue `NEED` muss einen Grund tragen, und eine Abweichung, die weder behoben noch aufgezeichnet ist, ist eine fehlschlagende Änderung.

## Stil und DCO

* Tabs, keine Leerzeichen. Kommentare, wo sie ihren Platz verdienen, nicht überall.
* Neue Dateien tragen den einzeiligen Kopf, `Copyright © 2012-2026 Michael Thomason.
  SPDX-License-Identifier: MIT` (`//` für Quellcode, `#` für Skripte).
* Bewusst ungenutzter Code wird mit dem clang-Attribut `unused` an der Deklaration markiert — eine nicht markierte Unused-Warnung bedeutet, dass der Code tot ist.

Beiträge stehen unter der MIT-Lizenz (siehe [`LICENSE`](../LICENSE)) und verlangen einen DCO-Sign-off statt einer CLA. Jeder Commit muss enden mit:

    Signed-off-by: Name <email>

`git commit -s` fügt ihn hinzu. Mit der Zeile bescheinigen Sie unter [developercertificate.org](https://developercertificate.org), dass Sie die Änderung geschrieben haben oder das Recht haben, sie beizutragen. Die DCO-Prüfung läuft bei jedem Pull Request.

## Pull Requests

Arbeiten Sie auf einem Branch von `master` und öffnen Sie den Pull Request gegen `master`.

* Ein Anliegen pro PR. Halten Sie die Commits überprüfbar; die Geschichte des Projekts ist eine Aufzeichnung, kein Notizblock.
* Füllen Sie die [PR-Vorlage](../.github/PULL_REQUEST_TEMPLATE.md) aus — die Test-first-Checkliste ist für den Reviewer da, und "nicht zutreffend"-Antworten sind in Ordnung, wo sie zutreffen.
* Zeigen Sie die Testbelege: Nennen Sie den fehlschlagenden Test, sagen Sie, was er gezeigt hat, und melden Sie die gesamte Suite grün. Ein PR, der den headless Build berührt, muss `./Linux/build.sh` auf seinem eigenen Branch grün zeigen.
* Das Review ist exakt, und der Maintainer prüft jeden PR. Kleine, fokussierte Diffs landen am schnellsten; rechnen Sie mit Fragen zum fehlschlagenden Test und zum Umfang.

**Mergen veröffentlicht.** Nach einem Merge eines PR nach `master` veröffentlicht ein erfolgreicher `Linux verification`-Lauf automatisch das Laufzeit-Image öffentlich auf `ghcr.io/mthomason/mad` als `latest` und die ersten 8 Zeichen des Commit-SHA, gebaut für `linux/amd64`; die Veröffentlichung wird übersprungen, wenn `Linux verification` scheitert oder `master` über diesen Commit hinaus fortgeschritten ist, und Pull Requests veröffentlichen nie. Das Repository ist öffentlich, daher umfasst die Merge-Entscheidung diese Veröffentlichung. Siehe [`docs/developers/cli.md`](../docs/developers/cli.md) §5.5 und [`.github/workflows/linux.yml`](../.github/workflows/linux.yml).

## Wenn Sie ein Agent sind

Beginnen Sie mit [`AGENTS.md`](../AGENTS.md). Bevor Sie eine Änderung für abgeschlossen erklären, nutzen Sie den [`mad-verify`](../.claude/skills/mad-verify/SKILL.md)-Skill, um sie zur günstigsten Verifikation zu leiten, die tatsächlich fehlschlagen kann; wenn Sie in einem der zwölf headless Frameworks eine Quelldatei hinzufügen, verschieben oder löschen, nutzen Sie [`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md). Für leistungsempfindliche Arbeit nutzen Sie [`mad-performance`](../.claude/skills/mad-performance/SKILL.md), für Commits und PRs [`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md) und für Dokumentation und Register [`mad-docs`](../.claude/skills/mad-docs/SKILL.md).

Das Genehmigungsgate gilt: Design- oder Architekturänderungen, die öffentliche API, die Dokument- oder Speicherformate, neue oder entfernte Funktionen und Abhängigkeiten sowie Umschreibungen, Umbenennungen und Löschungen werden dem Maintainer beschrieben und im Chat genehmigt, bevor ein Branch gepusht wird. Das Repository ist öffentlich; ein gepushter Branch ist für alle sichtbar.

## Hilfe

Die [Diskussionen](https://github.com/mthomason/MAD/discussions) sind der Ort für Fragen, Ideen und "ist das im Umfang?", bevor Sie Zeit investieren. Bugs und Treibervorschläge gehören in Issues, mit den Vorlagen unter [`.github/ISSUE_TEMPLATE/`](../.github/ISSUE_TEMPLATE/). Sicherheitsmeldungen gehen über den privaten Weg in [`SECURITY.md`](SECURITY_de.md), niemals über ein öffentliches Issue.

**Hinweis des Maintainers.** Die Release-Identität ([`Versions.yml`](../Versions.yml); derzeit App 0.8.0 / Engine 9.1 (r5164)), die Bug- und Fixed-Register unter `docs/project/registers/` und die `good first issue`-Liste werden vom Maintainer gepflegt; Beitragende reichen Issues ein und senden Pull Requests.
