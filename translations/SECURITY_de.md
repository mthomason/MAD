[English](../SECURITY.md) | [简体中文](SECURITY_zh.md) | [日本語](SECURITY_ja.md) | [Português (Brasil)](SECURITY_pt-BR.md) | **Deutsch** | [Español](SECURITY_es.md)

# Sicherheitsrichtlinie

## Unterstützte Versionen

Nur die neueste Version erhält Sicherheitskorrekturen. Die neueste Version ist **0.8.0**; alles Ältere wird nicht unterstützt, und Benutzer sollten aktualisieren.

| Version | Unterstützt |
|---|---|
| 0.8.0 (neueste Version) | :white_check_mark: |
| alles Frühere | :x: |

## Was im Umfang liegt

* Die Engine und ihre Frameworks: der `.mad`-Leser und -Schreiber, der Abfragecompiler und die Komposition, die Renderer, die vier Datenbanktreiber (MySQL, SQL Server, PostgreSQL und SQLite) und die `mad`-CLI.
* Die Apps, MAD Designer und MAD Viewer, unter macOS, Windows und iOS, für die von einem Dokument oder einer Verbindung aus erreichbaren Teile: Dokumentparsing, Speicherung von Zugangsdaten, Komposition und alles, was eine Serverantwort oder eine Datei als Eingabe nimmt.
* Die headless Engine und die CLI unter Linux und Windows.

Bitte erinnern Sie sich an das Vertrauensmodell: Ein `.mad`-Dokument enthält eine Abfrage, und es zu öffnen heißt, einen Bericht auszuführen — das Format ist eine Definition, kein sandboxed Code, und Code innerhalb eines Dokuments wird niemals ausgeführt.

## Eine Schwachstelle melden

**Eröffnen Sie kein öffentliches Issue.** Melden Sie privat über den GitHub-Ablauf **Report a vulnerability** (**Security → Advisories → Report a vulnerability**). Er hält die Meldung vertraulich und ermöglicht es uns, eine Advisory mit Ihrer Nennung zu veröffentlichen, wenn die Korrektur landet.

Fügen Sie nach Möglichkeit bei: die betroffene Komponente und Version, einen minimalen Reproduzierer oder das Dokument/die Abfrage, die es auslöst, und die erwartete Auswirkung. Sie erhalten innerhalb einer Woche eine Bestätigung und sobald vorhanden eine Korrektur oder eine schriftliche Einschätzung.

## Erwartungen

Es gibt kein Bug-Bounty. Das Projekt ist die Anstrengung eines einzelnen Maintainers; was Sie erhalten, ist eine schnelle, namentlich genannte Korrektur und eine schriftliche Advisory. Responsible Disclosure (die Meldung bleibt privat, bis eine Korrektur ausgeliefert ist) wird vorausgesetzt, und die Advisory nennt Reporter, die genannt werden möchten.

## Bekannte, akzeptierte Kompromisse

Dies sind Designentscheidungen, keine meldbaren Bugs — sie sind in der Spezifikation und im Bug-Register dokumentiert, und sie zu ändern ist eine Produktentscheidung:

* Der ausgelieferte Container trägt die 8-Byte-Magic `MADFILE\0`, sodass ein Leser ihn am Inhalt validieren kann, aber vor der Magic geschriebene Dokumente (v0) sind headerlos, und der Leser fällt auf sie zurück. Die Gefahr "keine Magic-Bytes" (H1 in [`docs/06-hazards.md`](../docs/de/06-hazards.md)) beschreibt diese v0-Geschichte; die Formatstatus-Notiz in [`docs/README.md`](../docs/de/README.md) zeichnet die Geschichte und das normative v1-Ziel auf, und die vollständige Neufassung der Spezifikation bleibt eine separate Aufgabe.
* Der Render-Cache ist nach Dateiname und Seitengröße geschlüsselt, nicht nach Inhalt ([`docs/05-companion-files.md`](../docs/de/05-companion-files.md) §5.3), sodass das Bearbeiten eines Dokuments unter demselben Namen veraltete Seiten liefern kann, bis die Cache-Dateien entfernt werden.
* Die Datenbank-Zugangsdaten der Testsuiten in [`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md) sind Wegwerf-Zugangsdaten für lokales Docker, keine Produktionsgeheimnisse.
