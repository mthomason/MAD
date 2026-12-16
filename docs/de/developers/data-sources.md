---
layout: default
lang: de-DE
title: "Datenquellen, Verbindungen und Anmeldeinformationen"
description: "Wie ein .mad-Dokument eine Datenquelle identifiziert, ihre Verbindung speichert und beim Aktualisieren Anmeldeinformationen erhält."
---

# Datenquellen, Verbindungen und Anmeldeinformationen

Diese Seite ist der maßgebliche Vertrag für die Quellverbindung eines Berichts. Sie hat zwei Hälften. Die erste Hälfte hält fest, was MAD heute speichert und tut, geprüft im Quellcode bei Commit `2f77939d8161e55d711d6f6c1541f88221230db8` (2026-12-01) und untersucht am 2026-12-03. Die zweite Hälfte ist der vereinbarte Vertrag für die nächste Version; sie ist Entwurf, keine Implementierung. Alles, was mit **nächste Version** markiert ist, existiert noch nicht.

Der Vertrag beantwortet zwei Fragen präzise genug, um einen headless Verbindungsauflöser zu implementieren: was ein `.mad`-Dokument über seine Quelle speichert und wo jede Laufzeitumgebung das Geheimnis erhält, das sie öffnet. Er behandelt nicht die MADQL-Grammatik, das Layout oder das allgemeine Berechtigungsmodell.

## 1. Der Vertrag auf einen Blick

Ein Bericht speichert seine Verbindung als eine kleine Zeile tragbarer Felder und eine getrennte Treiberkennung, nicht als Verbindungszeichenfolge; MAD rekonstruiert die aktive Verbindung aus diesen Feldern, und der Treiber entscheidet, was sie bedeuten. `RptqDatabaseCredentals.key` kann eine Momentaufnahme einer früheren `connectionString` enthalten, ist aber nicht die Verbindungsdefinition. Verbindungsgeheimnisse stehen nie im Dokument.

| Frage | Antwort | Wo sie liegt |
| --- | --- | --- |
| Was wählt den Treiber? | Die Textkennung `MySQL`, `TDS`, `PostgreSQL` oder `Sqlite 3`. | `RptqDatabaseCredentals.driverID`, im Speicher |
| Was lokalisiert die Quelle? | `host`, `port` und `dbname`; `server` ist die SQL-Server-Instanz (und ein doppelter Host für andere Servertreiber). | `RptqDatabaseCredentals` |
| Was benennt die Quelle für einen Menschen? | `RptqQuery.name` für eine Kompositionsquelle; der Dateiname des Dokuments für einen gewöhnlichen Bericht. | `RptqQuery.name` oder der `.mad`-Dateiname |
| Was ist geheim? | Kein Verbindungsgeheimnis ist in der `.mad`. Benutzernamen, Passwörter, API-Schlüssel und Token liefert die Laufzeitumgebung. | Keychain, Anmeldeinformationsverwaltung oder der Aufrufer |
| Was ist stabil? | Die Zeilenkennungen von `RptqDatabase` und `RptqQuery`. | Primärschlüssel des Speichers |

In dieser Seite bedeutet „Geheimnis“ eine Verbindungs-Anmeldeinformation. Berichtsdaten, Text und Layout können selbst sensibel sein; dieser Vertrag klassifiziert sie nicht.

## 2. Was MAD heute speichert

### 2.1 Die zwei Zeilen hinter einer Quelle

Eine Quelle besteht aus zwei eins-zu-eins verbundenen Speicherzeilen: `RptqDatabase` (Treiber, importiertes Schema, Abfragen) und `RptqDatabaseCredentals` (die Verbindungsfelder). `RptqDatabaseCredentals.inDatabase_identifier` zeigt auf die Datenbank. Eine Abfrage hängt an der Datenbank, also ist ein Kompositionsblatt das Paar (Datenbankzeile, Abfragezeile). Das Speicherschema wird in `MAD/Source/rptq/store/MADStoreSchema.m:439` und `:453` deklariert; die Leser und Schreiber sind einfache Objekte über diesen Zeilen.

MAD rekonstruiert die aktive Verbindung aus `driverID`, `host`, `port`, `server` und `dbname`. `RptqDatabaseCredentals.key` kann eine Momentaufnahme einer früheren `connectionString` enthalten, ist aber nicht die Verbindungsdefinition und wird zum Öffnen des Berichts nie benötigt.

### 2.2 Speichermatrix Feld für Feld

| Speicherspalte | Typ | Geschrieben von | Gelesen von | Bedeutung |
| --- | --- | --- | --- | --- |
| `RptqDatabase.identifier` | INTEGER, Primärschlüssel | Speicher | Graphidentität | Stabile Quellenidentität im Dokument |
| `RptqDatabase.databaseDriverType` | TEXT | Ersteller-/Import-Schreiber | Export- und `document-info`-Anzeige | Treiberanzeigetext; wird NICHT zum Aufbau einer Verbindung verwendet |
| `RptqDatabase.databaseDriverTypeEnum` | INTEGER | beide Schreiber | `-[RptqDatabase databaseType]` | Numerischer Treibertyp; in einigen Fixtures NULL oder 0 |
| `RptqDatabaseCredentals.driverID` | TEXT | beide Schreiber | `-databaseType`, dann der Verbindungsaufbau | Maßgebliche Treiberkennung |
| `RptqDatabaseCredentals.host` | TEXT | beide Schreiber | SQLite-Auflöser; Konstruktoren der Servertreiber | Hostname oder SQLite-Dateipfad |
| `RptqDatabaseCredentals.port` | INTEGER | beide Schreiber | Konstruktoren der Servertreiber | Numerischer Port; 0 bedeutet den Treiberstandard |
| `RptqDatabaseCredentals.server` | TEXT | beide Schreiber | nur der TDS-Konstruktor | SQL-Server-Instanz; sonst doppelter Host; für SQLite nie gelesen |
| `RptqDatabaseCredentals.dbname` | TEXT | beide Schreiber | alle Treiberkonstruktoren | Datenbankname oder SQLite-Dateibasisname |
| `RptqDatabaseCredentals.domain` | TEXT | Beispiel- und Werkzeugschreiber | `usernameHint` in `document-info`; macOS-Vorbelegung | Nicht geheimer Kontohinweis |
| `RptqDatabaseCredentals.key` | TEXT | beide Schreiber | macOS-Anmeldeinformationsauflöser (Altbestand) | Momentaufnahme von `connectionString`; nie ein Geheimnis |
| `RptqDatabaseCredentals.url` | TEXT | nie | nie | Ungenutzter Platz |
| `RptqDatabaseCredentals.inUse` | INTEGER | nie | nie | Ungenutzter Platz |
| `RptqQuery.name` | TEXT, Revision 3 und später | Kompositionsschreiber | UI, Fehler, `document-info` | Spitzname pro Quelle |
| `RptqQuery.identifier` | INTEGER, Primärschlüssel | Speicher | Zuordnung der Kompositions-Anmeldeinformationen | Quellenidentität für Laufzeit-Anmeldeinformationen |

„Beide Schreiber“ bedeutet `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]` (`MAD/Source/rptq/RptqDocument+Extras.m:376`) und `-[MADHeadlessDocument applyDatabaseConnection:toDatabase:]` (`MAD/Source/MADHeadlessDocument.m:462`). Der Ersteller-Schreiber setzt `databaseDriverType` aus der Treiberklasse; der Wiederverbindungs-Schreiber aktualisiert `driverID` und die Enum, lässt das Textfeld aber veraltet. Deshalb ist das Textfeld nur zur Anzeige da, und `driverID` ist der Vertrag.

Diese Kategorien sind nicht austauschbar. Ein UI-Feld ist ein Steuerelement im Verbindungsblatt; es wird erst serialisiert, wenn ein Schreiber es in die obigen Zeilen kopiert. Eine In-Memory-Eigenschaft ist ein Wert auf einer `MADDatabaseConnection`, die für einen Lauf gebaut wurde. Ein Laufzeitargument ist ein Flag oder eine Zuordnung pro Quelle, die der Engine übergeben wird (`--host`, `--credentials-stdin`, `--password-stdin`, `sourceCredentials`). Ein Eintrag im Betriebssystem-Anmeldeinformationsspeicher ist ein Keychain- oder Anmeldeinformationsverwaltungs-Element, geschlüsselt nach der serialisierten Verbindung, und nie Teil der `.mad`. Die Tabelle erfasst nur die serialisierte Spalte; die Laufzeitumgebungen in §2.7 erfassen den Rest.

### 2.3 Treiberidentität

Drei gespeicherte Signale beschreiben den Treiber: `RptqDatabase.databaseDriverType` (Text), `RptqDatabase.databaseDriverTypeEnum` (Ganzzahl) und `RptqDatabaseCredentals.driverID` (Text). Beim Wiederöffnen liest der Verbindungsaufbau `driverID` über `-[RptqDatabaseCredentals databaseType]` (`MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`) und leitet an den für diesen Typ registrierten Treiber weiter (`MADAPI/Source/MADDatabaseDriverRegistry.h`). Die Enum und das Textfeld werden beim Aufbau der Verbindung nicht herangezogen. Eine unbekannte oder fehlende `driverID` wird in dieser Methode auf `MADDatabaseTypeSqlite3` abgebildet; das ist eine Gefahr und kein gültiger Standard.

### 2.4 Feldzuordnung pro Treiber

| Treiber | `driverID` | `host` | `port` | `server` | `dbname` | `requiresCredentials` | Standardport |
| --- | --- | --- | --- | --- | --- | --- | --- |
| MySQL | `MySQL` | Hostname | Numerisch | Doppelter Host; vom Leser ignoriert | Datenbankname | YES | 3306 |
| PostgreSQL | `PostgreSQL` | Hostname | Numerisch | Doppelter Host; vom Leser ignoriert | Datenbankname | YES | 5432 |
| SQL Server (TDS) | `TDS` | Hostname | Numerisch | Instanzname oder Host | Datenbankname | YES | 1433 |
| SQLite | `Sqlite 3` | Absoluter Dateipfad | 0 oder NULL; ignoriert | NULL; ignoriert | Dateibasisname | NO | Keiner |

Jeder Treiber berechnet außerdem einen `connectionString`. Er wird nicht getrennt gespeichert; `RptqDatabaseCredentals.key` kann eine alte Momentaufnahme enthalten. Die Formate sind die Apple-Keychain-Schlüssel und die Schlüssel der Kompositions-Verbindungszuordnung:

- MySQL: `(MySQL)[host:port]database`
- PostgreSQL: `(PostgreSQL)[host:port]database`
- SQL Server: `(TDS)[host:server:port]database`
- SQLite: `(Sqlite 3)[<file URL description>]`

Der Port ist eine Zahl, keine Zeichenfolge. Eine gespeicherte 0 bedeutet „Treiberstandard“: PostgreSQL löst sie in seinem Deskriptor zu 5432 auf, MySQL reicht sie an die Clientbibliothek weiter, und SQL Server lässt den Port in seiner Serverzeichenfolge weg. Die UI schreibt beim Anlegen einer Verbindung den wirksamen Standard (3306, 5432 oder 1433).

### 2.5 SQLite: die maßgebliche Regel

SQLite ist eine Datei, kein Server. Der Treiber verwendet genau einen Wert: die aufgelöste Datei-URL. Der Auflöser ist `+[MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:documentURL:]` (`MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96`). Er wendet diese Reihenfolge an:

1. `host`, wenn er absolut ist und auf eine vorhandene, nicht leere Datei zeigt.
2. `dbname`, wenn er absolut ist und auf eine vorhandene, nicht leere Datei zeigt.
3. Sei `name` die letzte Pfadkomponente von `dbname`; ist sie leer, die von `host`.
4. Die gleichnamige Datei neben dem `.mad`-Dokument, wenn sie eine vorhandene, nicht leere Datei ist.
5. Das Application-Support-Verzeichnis mit dem Namen `name`: zuerst der Gruppencontainer, dann das App-Verzeichnis, wenn es eine vorhandene, nicht leere Datei ist.
6. Die App-Bundle-Ressource mit dem Namen `name`, wenn sie eine vorhandene, nicht leere Datei ist.
7. Der Fehler-Rückfall: der erste absolute Pfad von `host` oder `dbname`, sonst die Datei neben dem Dokument, sonst Application Support, sonst das Standard-Application-Support-Verzeichnis.

Eine Datei mit 0 Byte wird gelöscht und als fehlend behandelt. `server` wird für SQLite nie gelesen. Sind `host` und `dbname` beide gefüllt und verschieden, gewinnt der erste vorhandene absolute Pfad, also `host` vor `dbname`; wenn `host` auf eine vorhandene Datei zeigt, überschreibt ein anderer Basisname in `dbname` sie nicht. Die kompatible Schreibregel ist die, die die ausgelieferten Schreiber bereits verwenden: `host` ist der absolute Pfad, `dbname` die letzte Pfadkomponente, `server` ist NULL und `port` ist 0 oder nicht gesetzt. Ein Schreiber darf `host` weglassen und nur den Basisnamen schreiben; `CLI/Fixtures/London.portable.mad` tut genau das, und der Leser findet die Datei trotzdem über ihren Basisnamen. Der absolute Pfad ist für sich genommen nicht portabel; der Basisname plus die Nachbarregel lässt ein Dokument und seine Datenbank gemeinsam reisen.

Eine externe SQLite-Quelle ist eine `RptqDatabase` mit dem Treiber `Sqlite 3`. Ein `.maddb`-Ergebniscache ist keine Quelle: Er ist eine Begleitdatei außerhalb der `.mad`, die `MADDataTableFast` für die Zeilen eines Berichts schreibt, und die Blattmaterialisierungen einer Komposition werden über die Abfragekennung adressiert, nicht über `RptqDatabaseCredentals`. Eine SQLite-Quelle auf eine `.maddb` zu richten ist nur als ausdrückliche Dateiauswahl möglich, und das Dokument bettet keine der beiden Dateien ein.

### 2.6 Was die ausgelieferten Dateien enthalten

Diese Werte wurden aus den ausgelieferten Fixtures mit `sqlite3` gelesen, nachdem `StoreContent/store.sqlite` entpackt wurde. Sie zeigen die Feldkombinationen, die die Leser akzeptieren müssen.

| Fixture | Speicherrevision | `driverID` | `host` | `port` | `server` | `dbname` | `domain` |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `Samples/Reports/Chinook-Standard.mad` | 2 | `Sqlite 3` | Absoluter Pfad | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Chinook-Composition.mad` | 4 | `Sqlite 3` (zwei Zeilen) | Absoluter Pfad | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad` | 4 | `MySQL`, `PostgreSQL`, `TDS` | `127.0.0.1` | 13306, 5432, 1433 | `127.0.0.1` | `employees`, `chinook`, `AdventureWorksLT2022` | `root`, `mad`, `sa` |
| `Samples/Reports/PostgreSQL-Chinook.mad` | 2 | `PostgreSQL` | `127.0.0.1` | 5432 | `127.0.0.1` | `chinook` | `mad` |
| `CLI/Fixtures/MySQL.employees.mad` | 0 | `MySQL` | `mac` | 13306 | NULL | `employees` | NULL |
| `CLI/Fixtures/Postgres.chinook.mad` | 2 | `PostgreSQL` | `mac` | 5432 | NULL | `chinook` | NULL |
| `CLI/Fixtures/TDS.AdventureWorksLT2022.mad` | 0 | `TDS` | `mac` | 1433 | `mac` | `AdventureWorksLT2022` | NULL |
| `CLI/Fixtures/London.portable.mad` | 0 | `Sqlite 3` | NULL | 0 | NULL | `chinook.sqlite3` | NULL |

Das Kompositions-Fixture hat vier Abfragen: `Result` (die Wurzel), `MySQL`, `PostgreSQL` und `SQL Server`. Jede Blattquelle hat ihre eigene `RptqDatabase`-Zeile, ihre eigene Anmeldeinformationszeile und ihre eigene Abfragekennung. Zwei Quellen können denselben Treiber verwenden, und die beiden SQLite-Kompositionsquellen zeigen auf dieselbe Datei; die Zeilen bleiben trotzdem verschieden. Der Speicher behandelt `PRAGMA user_version` 0 als Revision 1 (`MADStore.openWithError:`), daher sind die CLI-Fixtures in der Tabelle als Revision 1 lesbar.

### 2.7 Wo die Anmeldeinformationen liegen

Die Engine hat keinen eigenen Anmeldeinformationsspeicher. Die Anwendung löst eine Anmeldeinformation auf und injiziert sie über `MADOperationHoldsCredentialsProtocol` (`MAD/Source/MADOperationHoldsCredentialsProtocol.h`) in die Aktualisierungsoperation. Die laufzeitspezifischen Speicher sind:

| Laufzeitumgebung | Speicher und Name | Schlüssel | Fehlende Anmeldeinformation |
| --- | --- | --- | --- |
| macOS- und iOS-App | Apple Keychain, generisches Passwort; Dienst `u:<key>` für den Benutzernamen und `p:<key>` für das Passwort; Konto `Client Database Username` oder `Client Database Password` | `connectionString`; macOS versucht außerdem den gespeicherten `key` und die Treiberkennung | iOS fragt nach; macOS meldet den Fehler und fragt nach |
| Windows-App | Windows-Anmeldeinformationsverwaltung, generische Anmeldeinformation; Ziel `MAD/<driver>:<host>:<port>/<database>` | Dieses Ziel, zum Beispiel `MAD/mysql:127.0.0.1:13306/employees` | Die App fragt für eine Kompositionsquelle nach; das Verbindungsfenster liefert die Anmeldeinformation eines Standardberichts |
| `mad`-CLI (Stage 1) | Nativ: Apple Keychain unter macOS, Windows-Anmeldeinformationsverwaltung unter Windows, Linux Secret Service über `libsecret-1`, wenn damit gebaut. Service-Map: schreibgeschützte Envelope-Dateien. | Nativ: Profil-ID und Version aus dem Index. Service-Map: das `secretRef` des Profils. | Wird nur freigegeben, wenn der effektive Endpunkt zur Bindung und zum Profil passt; andernfalls schlägt die Aktualisierung vor dem Verbinden fehl. |
| `mad serve` | Keiner; der Aufrufer liefert das Geheimnis pro Anfrage. | Nicht zutreffend. | Die Aktualisierung schlägt fehl und nennt die Quelle. |
| Die Sitzung eines Dokuments | Im Arbeitsspeicher befindliche `MADCredential`, nach Verbindungszeichenfolge oder Abfragekennung geschlüsselt | Nicht gespeichert | Nicht zutreffend |

Die Stage-1-CLI führt keine Klartext-Passwortdatenbank. Ein natives Profil speichert den normalisierten Endpunkt und eine Geheimnisversion; eine Bindung speichert den Speicherbereich, die Art, den kanonischen Pfad, den Quellschlüssel und den erwarteten Endpunkt. Der Geheimnis-Envelope liegt im Keychain, in der Anmeldeinformationsverwaltung oder im Linux Secret Service, nie im Index. Linux kompiliert den Secret-Service-Provider, wenn `libsecret-1` vorhanden ist (`-DMAD_WITH_LIBSECRET=OFF` lässt ihn weg); ein Build ohne ihn meldet `libsecret_absent`, und eine Sitzung ohne Bus meldet `no_session_bus`. Service-Maps und Einmal-Eingabe funktionieren ohne Desktop-Sitzung. Eine gespeicherte Anmeldeinformation wird nur freigegeben, wenn der effektive Endpunkt noch zur Bindung und zum Profil passt. `--credentials USER:PASS` wurde mit dem Legacy-Dispatcher entfernt; ein Passwort wird nie in argv akzeptiert.

Die nativen Provider der CLI verwenden eigene Namensräume: den Keychain-Dienst `com.everydayapps.mad.cli` mit Konto `<profileId>/<versionId>` und Ziele der Anmeldeinformationsverwaltung `MAD/v2/<profile>/<version>`. Die unten beschriebenen App-Speicher sind getrennt.

Die Keychain-Namen der App sind `MADKeyChainUsernameAccountDesc` und `MADKeyChainPasswordAccountDesc`, und ihr Dienst ist `MADFoundation/Source/MADKeyChain.m:30` (Präfixe `u:` und `p:`). Der Windows-Speicher der App ist `WindowsCredentialStore` (`Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`), der `CredRead`, `CredWrite` und `CredDelete` mit einer generischen Anmeldeinformation aufruft, deren Ziel mit `MAD/` beginnt. Das Windows-Ziel verwendet das Wire-Token von `serve` (`mysql`, `sqlserver`, `postgres`), nicht die gespeicherte `driverID` (`MySQL`, `TDS`, `PostgreSQL`). Das aktuelle Windows-Ziel lässt die SQL-Server-Instanz (`server`) weg; der Apple-`connectionString` enthält sie. Die beiden Namen sind nicht austauschbar, und keiner ist Teil des `.mad`-Formats.

`RptqDatabaseCredentals.domain` ist die einzige Kontoinformation, die das Dokument tragen darf. Sie ist ein nicht geheimer Benutzernamenshinweis: Die Beispieldokumente speichern dort `root`, `mad` und `sa`, `document-info` gibt sie als `usernameHint` aus, und das Windows-Verbindungsblatt belegt sie vor. Sie ist nie ein Passwort und nie ein Suchschlüssel.

### 2.8 Die heute verwendete Auflösungsreihenfolge

1. Lies die Zeilen `RptqDatabase` und `RptqDatabaseCredentals` der Quelle.
2. Bilde `driverID` auf einen `MADDatabaseType` ab; ein unbekannter oder fehlender Wert fällt derzeit auf SQLite zurück.
3. Baue den Verbindungsdeskriptor. SQLite löst einen Dateipfad mit der Regel aus §2.5 auf; die Servertreiber übernehmen `host`, `port`, `server` und `dbname`.
4. Wenn die Verbindung Anmeldeinformationen benötigt, finde eine. Die Kompositionsaktualisierung bevorzugt eine Zuordnung nach `RptqQuery.identifier`, dann eine Zuordnung nach `connectionString`, dann die einzelne Anmeldeinformation, die eine Abhängigkeit geliefert hat (`-[MADOperationRefreshComposed credentialForQueryIdentifier:connectionString:fallbackCredential:]`, `MAD/Source/MADOperationRefresh.m:593`). Die gewöhnliche Aktualisierung verwendet die Anmeldeinformation der Abhängigkeit; die macOS-App löst sie aus Sitzung und Keychain auf (`-[MADMacDocument resolvedCredentialsForDatabaseConnection:query:allowGlobalSession:]`, `Mac/Source/MADMacDocument.m:766`) und versucht dabei den aktuellen `connectionString`, dann `credRow.key`, dann die bloße Treiberkennung (`MADMacDocument.m:790`); die iOS-App liest den Keychain und fragt nach (`MADDesigner/Source/MADOperationGetCredentials.m`); die Windows-App liest die Anmeldeinformationsverwaltung, und eine Kompositionsaktualisierung fragt für jede fehlende Quelle nach.
5. Wenn eine Anmeldeinformation erforderlich ist und keine gefunden wird, schlägt die Aktualisierung vor dem Verbinden mit der Fehlerdomäne `com.everydayapps.operation.refresh` und Code 3 fehl. Eine Kompositionsaktualisierung nennt die Quelle in `MADOperationRefreshSourceNameKey`, `MADOperationRefreshSourceConnectionStringKey` und `MADOperationRefreshSourceQueryIdentifierKey`.
6. Verbinde, führe aus und materialisiere. Ein Kompositionsdokument führt seine Blätter von unten nach oben aus, hängt ihre Materialisierungen an und verbindet sie in der Wurzel.

Die beiden Wege von Anfang bis Ende:

- Gewöhnlicher Bericht: `-[MADMacConnectionWindowController buildConnectionWithCredentials:error:]` erstellt die Verbindung, `+[MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:]` speichert sie über `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]`, und `-[MADHeadlessDocument writeToURL:reproducible:error:]` schreibt das Dokument. Beim Wiederöffnen baut `-[MADHeadlessDocument database]` die Verbindung aus der Anmeldeinformationszeile und aktualisiert über `MADOperationRefresh`.
- Kompositionsbericht: `-[MADMacDocument addSourceQueryNamed:withConnection:credentials:error:]` fügt eine Quellendatenbank hinzu und benennt ihre Abfrage, `-[MADMacDocument addRootQueryNamed:error:]` und `addChildQuery:error:` bauen den Graphen, und `saveComposed:` schreibt Speicherrevision 4. Beim Wiederöffnen läuft `MADOperationRefreshComposed`, das die Anmeldeinformationen jedes Blattes auflöst, das Blatt ausführt und die Ergebnisse verbindet.

### 2.9 Abweichungen in der vorhandenen Prosa

- Der Quellen-Spitzname ist kein eigenständiges Feld. Der einzige Name pro Quelle ist `RptqQuery.name`, der nur in Speicherrevision 3 und später existiert und von Kompositionsabläufen geschrieben wird. Das Feld **Report Name** der Verbindungsoberfläche benennt die Dokumentdatei (`MADDesigner/Source/MADDriverSelectorController.m:155`), nicht eine Quelle.
- SQLite legt seinen Pfad nicht in `server` ab. Die ausgelieferten Schreiber legen den absoluten Pfad in `host` und den Basisnamen in `dbname` ab; `server` ist NULL und wird nie gelesen. Das Fixture `London.portable` lässt `host` weg und speichert nur den Basisnamen in `dbname`.
- Beim untersuchten Commit beschrieb `docs/developers/cli.md` einen Keychain-Rückfall für `--credentials`, listete `--no-cache` und nannte Exit-Code 3 für eine nicht erreichbare Datenbank oder zurückgewiesene Anmeldeinformationen. Der Code tat das nicht: `MADCLIRefresh.m` und `MADCLIExport.m` bauen eine Anmeldeinformation nur aus dem Flag, und der headless Build schließt `MADKeyChain` aus; `--no-keychain` wird geparst, aber nie gelesen; der Parser weist `--no-cache` zurück; und das Einmal-Verb `refresh` gibt für jeden Aktualisierungsfehler Code 4 zurück (`CLI/Source/MADCLIRefresh.m:57`). Nur die Verbindungsmethoden von `mad serve` verwenden Code 3. Der überarbeitete CLI-Leitfaden nennt diese Fakten und unterscheidet den Exit-Code des Einmal-Prozesses vom Engine-Fehlercode.
- Der Windows-Anmeldeinformationsschlüssel lässt `server` für SQL Server weg, während der Apple-Schlüssel ihn enthält. Zwei benannte Instanzen auf einem Host und Port können daher einen Eintrag in der Anmeldeinformationsverwaltung teilen.
- Der Kommentar im Speicherschema sagt, niemand lese `RptqDatabaseCredentals.key`. Der macOS-Auflöser liest ihn als Altbestands-Keychain-Schlüssel (`Mac/Source/MADMacDocument.m:790`), der Kommentar ist also veraltet.
- Der Multi-Source-Entwurf beschreibt `username` und `password` in der Anmeldeinformationszeile und eine Optionsspalte. Der Speicher hat weder das eine noch das andere; `domain` ist das einzige Kontofeld, und es gibt keine Optionsspalte.

## 3. Der Vertrag der nächsten Version

In diesem Abschnitt sind **MUST** und **MUST NOT** Anforderungen für die nächste Version. Sie beschreiben nicht den heutigen Zustand. **SHOULD** markiert eine Empfehlung, deren Verletzung die Implementierung dokumentieren muss.

### 3.1 Tragbare Quellendefinition

- Jede Quelle **MUST** die Treiberkennung und die nicht geheimen Felder speichern, die der Treiber zum Auffinden benötigt: `host`, `port` und `dbname`, wobei `server` der SQL-Server-Instanz vorbehalten ist.
- Jeder Treiber **MUST** Bedeutung, Beschriftung, Validierung, Standardwerte und ungenutzte Felder für seinen Quellentyp definieren. Die UI **MAY** `host` als **Host**, **File path** oder **Base URL** darstellen, aber der gespeicherte Spaltenname ändert sich nicht.
- Der Port **MUST** numerisch bleiben. Eine gespeicherte 0 **MUST** den Treiberstandard bedeuten; eine Implementierung **SHOULD** 0 vor dem Vergleich oder Speichern eines Anmeldeinformationsschlüssels auf den wirksamen Standard normalisieren.
- SQLite **MUST** die Leseregel aus §2.5 verwenden. Schreiber **SHOULD** `host` als absoluten Pfad und `dbname` als Basisnamen schreiben; sie **MAY** `host` weglassen; sie **MUST NOT** `server` oder einen Port ungleich 0 für SQLite schreiben.
- Eine unbekannte oder fehlende `driverID` **MUST** mit einem Fehler fehlschlagen, der Dokument, Quelle und Kennung nennt. Sie **MUST NOT** stillschweigend zu einer SQLite-Verbindung werden.
- Anmeldeinformationen **MUST NOT** in einem dieser Felder gespeichert werden. `domain` **MAY** einen nicht geheimen Benutzernamenshinweis tragen.

### 3.2 Spitzname und Identität

Der Spitzname ist eine benutzerdefinierte Referenz, keine Kennung. Das Wort hat zwei Bedeutungen. In diesem Vertrag meint es `RptqQuery.name`, das eine Abfrage innerhalb eines Berichts benennt. Ein künftiger serverseitiger Verbindungskatalog könnte einer konfigurierten Datenquelle einen eigenen Namen (zum Beispiel `accounting`) geben, damit eine Person oder ein Agent sie entdecken kann, bevor ein Bericht existiert; dieser Katalog ist ein eigener Entwurf und wird nicht in der `.mad` gespeichert. Die Regeln „nur zur Anzeige“ und „nie als Schlüssel“ unten gelten für `RptqQuery.name`, nicht für einen Katalognamen. Der Vertrag unterscheidet die Begriffe in dieser Tabelle.

| Begriff | Feld | Geltungsbereich | Veränderlich | Wird zum Nachschlagen verwendet |
| --- | --- | --- | --- | --- |
| Treiberidentität | `RptqDatabaseCredentals.driverID` | Dokument | Nein; eine Änderung ändert den Treiber | Wählt nur den Treiber |
| Quellenidentität | `RptqDatabase.identifier` | Dokument | Nein | Graphidentität |
| Abfrageidentität | `RptqQuery.identifier` | Dokument | Nein | Ja, für Anmeldeinformationen pro Quelle |
| Abfrage-Spitzname | `RptqQuery.name` | Dokument | Ja | Nie |
| Dokumentidentität | Datei-URL oder Dateiname | Dateisystem | Ja | Ja für die persistente Bindung; nie allein |

- Der Abfrage-Spitzname (`RptqQuery.name`) **MUST** dokumentweit gelten, nicht eindeutig sein und nur der Anzeige dienen. Er **MUST NOT** Bestandteil einer Anmeldeinformationsbindung oder eines Anmeldeinformationsschlüssels sein.
- Ein Kompositionsbericht **MUST** jede Quelle über ihre `RptqQuery.identifier` und ihre `RptqQueryTable.upstreamQuery`-Referenz identifizieren. Zwei Quellen mit demselben Treiber **MUST** verschiedene Datenbank- und Abfragezeilen sein; derselbe Endpunkt ist erlaubt.
- Eine Umbenennung **MUST** nur `RptqQuery.name` ändern. Sie **MUST NOT** das erneute Eingeben einer Anmeldeinformation verlangen und **MUST NOT** einen Anmeldeinformationsschlüssel ändern.
- Kollisionen **MUST** erlaubt sein. Der Editor **SHOULD** vor doppelten nicht leeren Namen warnen, und ein Fehler **SHOULD** sowohl den Spitznamen als auch die Abfragekennung nennen, damit die fehlschlagende Quelle eindeutig ist.
- In einem gewöhnlichen Bericht **MAY** der Spitzname leer sein; der Dokumentname identifiziert den Bericht. Das Speichern eines Spitznamens in einem gewöhnlichen Bericht erfordert die Spalte `RptqQuery.name` aus Revision 3, die gewöhnliche Berichte heute nicht haben. Dieser Vertrag verlangt diese Änderung nicht.

### 3.3 Anmeldeinformationen außerhalb des Dokuments

- Benutzernamen, Passwörter, API-Schlüssel und Token **MUST** außerhalb der `.mad` bleiben. Die tragbare Quellendefinition **MUST** nur die nicht geheimen Verbindungsfelder und, falls vorhanden, einen nicht geheimen Hinweis enthalten.
- Eine Anmeldeinformation **MUST** über einen kanonischen Endpunkt zugeordnet werden: Treiberkennung, Host, wirksamer Port, Datenbank und, wenn der Treiber `server` verwendet, die SQL-Server-Instanz. Eine Laufzeitumgebung **MAY** dieses Tupel als Apple-`connectionString` kodieren; das Windows-Ziel **MUST** erweitert werden, damit zwei Instanzen auf einem Host und Port nicht kollidieren.
- Eine persistente Bindung **MUST** den kanonischen absoluten Pfad des Berichts, die `RptqQuery.identifier` der Quelle und den erwarteten Endpunkt aufzeichnen. Sie **MUST** nur ausgewählt werden, wenn sowohl Pfad als auch Abfragekennung übereinstimmen; eine Abfrage 2 in einem anderen Bericht **MUST NOT** sie auswählen.
- Ein Spitzname, ein Dokumentpfad allein oder eine bloße Treiberkennung **MUST NOT** eine Anmeldeinformation autorisieren. Nur eine exakte Endpunktübereinstimmung darf ein gespeichertes Geheimnis freigeben.
- Die persistente Einmal-CLI-Bindung **MUST** über den kanonischen absoluten Pfad des Berichts und die `RptqQuery.identifier` der Quelle ausgewählt werden und **MUST** den wirksamen Endpunkt gegen den gespeicherten erwarteten Endpunkt prüfen, bevor sie die Anmeldeinformation freigibt.
- Ein Desktop-Client **MAY** eine gespeicherte Anmeldeinformation aus seinem eigenen Betriebssystem-Speicher über einen verifizierten kanonischen Endpunkt auflösen. Er **MUST NOT** einen Spitznamen, einen Berichtspfad oder eine bloße Treiberkennung als Übereinstimmung verwenden.
- `mad serve` **MAY** eine Anfrage-Anmeldeinformation von seinem Aufrufer annehmen. Die Engine persistiert sie nicht und prüft ihren Endpunkt nicht; der Aufrufer ist dafür verantwortlich, das richtige Geheimnis an den richtigen Endpunkt zu senden.
- Wenn eine Quelle, die Anmeldeinformationen verlangt, keine Anmeldeinformation für ihren Mechanismus hat, **MUST** die Aktualisierung mit einem Fehler fehlschlagen, der die Quelle nennt; für einen Treiber, der Anmeldeinformationen verlangt, gibt es keinen anonymen Rückfall.
- Die automatische Suche über eine bloße Treiberkennung oder über einen gespeicherten `RptqDatabaseCredentals.key`, dessen Endpunkt nicht verifiziert werden kann, **MUST** eingestellt werden. Gibt es keine verifizierte Übereinstimmung, **MUST** eine interaktive Laufzeitumgebung einmal nachfragen und die Anmeldeinformation unter dem kanonischen Endpunkt speichern; eine unbeaufsichtigte Laufzeitumgebung **MUST** vor dem Verbinden fehlschlagen.
- Zwei Quellen am selben Endpunkt mit unterschiedlichen Konten **MUST** getrennte Bindungen nach Berichtspfad und Abfragekennung haben; jede trägt denselben Endpunkt und ihre eigene Anmeldeinformation. Ein reiner Endpunktschlüssel kann sie nicht unterscheiden.

### 3.4 Endpunkt ändern oder Geheimnis rotieren

- Für die persistente Einmal-CLI-Bindung **MUST** das Rotieren eines Passworts die Anmeldeinformation in derselben Bericht/Abfrage-Bindung überschreiben. Der erwartete Endpunkt ändert sich nicht, und der Bericht wird nicht bearbeitet.
- Für die persistente Bindung **MUST** eine Änderung von Host, Port, Datenbank oder SQL-Server-Instanz den gespeicherten erwarteten Endpunkt vom wirksamen Endpunkt abweichen lassen. Die Bindung **MUST** geschlossen fehlschlagen; der Betreiber richtet die Quelle neu ein, wodurch der neue Endpunkt erfasst wird, und liefert das neue Geheimnis. Ein altes Geheimnis **MUST NOT** an den neuen Endpunkt gesendet werden. Jede Migrationshilfe **MUST NOT** das alte Geheimnis zur Prüfung an den neuen Endpunkt übertragen.
- Für den endpunktgeschlüsselten Speicher eines Desktop-Clients **MUST** das Rotieren eines Passworts den Eintrag unter demselben kanonischen Endpunkt überschreiben. Eine Änderung des Endpunkts **MUST** einen neuen Schlüssel erzeugen, und das alte Geheimnis **MUST NOT** verwendet werden.
- Eine Laufzeitüberschreibung des Endpunkts (`mad refresh --host`, `--port` oder `--database`) **MUST** angewendet werden, bevor der wirksame Endpunkt berechnet wird. Die persistente Bindung **MUST** zum überschriebenen Endpunkt passen, ein Desktop-Speicherschlüssel **MUST** der überschriebene Endpunkt sein, und ein Anfrage-Aufrufer **MUST** seine eigene Anmeldeinformation auf die Überschreibung schlüsseln.
- Das Umbenennen einer Quelle **MUST NOT** eine Bindung oder einen Schlüssel beeinflussen, der die Abfragekennung oder den Endpunkt und nicht den Namen verwendet.

### 3.5 Unbeaufsichtigte Aktualisierung unter Linux

Die headless Engine hat keinen Prompt und keinen persistenten Anmeldeinformationsspeicher. Ein Bericht, der seine eigenen Quellendefinitionen trägt, sollte einen Administrator nicht zwingen, jeden Host, Port und jede Datenbank zu wiederholen; der Betreiber sollte nur die Geheimnisse liefern.

Eine Bindung kann nicht allein über die Abfragekennung geschlüsselt werden. Abfragekennungen sind lokal zu einem Bericht, und eine Abfrage behält ihre Kennung, wenn ihre Quelle mit einem anderen Host verbunden wird. Die Bindung muss daher den erwarteten Endpunkt und den Bericht, zu dem er gehört, aufzeichnen.

Das `.mad`-Format hat keine Dokument-UUID: `RptqDocument` hat nur `identifier` und `papersize` (`MAD/Source/rptq/store/MADStoreSchema.m:588`), und `meta.plist` trägt nur Generator und Version (`MAD/Source/MADDocumentStore.h:36`). Dieser Vertrag bindet über den kanonischen absoluten Pfad des Berichts und die `RptqQuery.identifier` der Quelle. Eine Abfrage 2 in einem anderen Bericht kann sie nicht auswählen. Ein verschobener oder umbenannter Bericht hat einen anderen Pfad und schlägt geschlossen fehl, bis er neu eingerichtet ist.

Die Garantie ist genau pfadbasiert: Ein anderer kanonischer Pfad kann den Eintrag nicht auswählen. Ein Ersatzbericht, der unter demselben Pfad mit derselben Abfragekennung und demselben Endpunkt geschrieben wird, kann ihn auswählen, weil die Bindung keine Dokument-UUID trägt. Einen neuen Bericht über den alten unter demselben Pfad zu legen, verwendet die Bindung daher bewusst wieder; wenn seine Abfrage 2 auf denselben Endpunkt zeigt, erbt er die Anmeldeinformation. Ist das nicht gewünscht, richte den neuen Bericht unter einem neuen Pfad ein oder entferne die Bindung vor der Bereitstellung. Wenn ortsstabile oder inhaltsidentitätsbasierte Bindungen erforderlich sind, ist das Hinzufügen einer Dokument-UUID zur `.mad` der genaue Grund, eine Formatänderung zu erwägen; dieser Vertrag verlangt sie nicht.

**In Stage 1 implementiert.** Die Einmal-CLI richtet eine Service-Map und ein Verzeichnis von Geheimnis-Envelopes ein und löst die Map auf, bevor sie eine Verbindung öffnet. `mad credentials template --bindings SOURCES.json --out MAP.json` schreibt die deaktivierten Profile, Bindungen und Endpunkt-Digests; der Betreiber füllt die Envelopes in `--credential-dir` und aktiviert die Profile. Die Map enthält nie ein Geheimnis. `mad credentials list` und `mad credentials check` zeigen den Bindungsstatus, ohne ihn zu entsperren, und `mad credentials add` erzeugt ein natives Profil im OS-Speicher.

```sh
mad credentials template --bindings sources.json --out credentials.json --json
mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
```

Für einen einzelnen manuell begleiteten Lauf liest `--prompt` den Benutzernamen und das verborgene Passwort vom steuernden Terminal. Für die Automatisierung braucht umgeleitete Einmal-Eingabe außerdem einen Endpunkt-Pin:

```sh
printf '%s' "$PASSWORD" | mad refresh report.mad --user report_reader \
    --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

Der Digest des wirksamen Endpunkts umfasst Treiber, Host, Port, Datenbank, Instanz, Authentifizierungsart, Transportmodus, Servernamen, Vertrauensrichtlinie und (wenn eine genannt ist) den Inhalt des CA-Bundles. Das Geheimnis-Envelope wiederholt den Digest; ein geänderter Endpunkt oder Vertrauensanker schlägt geschlossen fehl, bevor das Geheimnis freigegeben wird.

Bei der Aktualisierung, für jede Blattquelle, die Anmeldeinformationen benötigt:

1. Berechne den kanonischen absoluten Pfad des Berichts und die Abfragekennung der Quelle.
2. Suche die Bindung. Existiert keine, schlage vor dem Verbinden fehl und nenne die Quelle.
3. Wende Laufzeitüberschreibungen (`--host`, `--port`, `--database`) auf die Quellfelder an und normalisiere dann den wirksamen Endpunkt nach den Regeln des Treibers: Host trimmen, einen DNS- oder Instanznamen kleinschreiben, Port 0 auf den Treiberstandard auflösen, die Datenbankzeichenfolge bewahren, die SQL-Server-Instanz einschließen und den CA-Bundle-Digest einschließen, wenn einer genannt ist.
4. Vergleiche den wirksamen Endpunkt mit dem gespeicherten Endpunkt der Bindung. Weicht ein Feld ab, schlage vor dem Verbinden fehl, nenne die Quelle und beide Endpunkte und gib die Anmeldeinformation nicht frei.
5. Stimmen sie überein, gib die Anmeldeinformation für diese Quelle frei. Zwei Quellen am selben Endpunkt können unterschiedliche Konten halten, weil jede ihre eigene Bericht/Abfrage-Bindung hat.

Das Rotieren eines Passworts bearbeitet die Anmeldeinformation in einer bestehenden Bindung; der erwartete Endpunkt ändert sich nicht. Eine erneute Bereitstellung nach einer Endpunkt- oder Vertrauensankeränderung erfasst den neuen Endpunkt und das neue Geheimnis.

`sourceCredentials` von `mad serve` bleibt eine Anfragezuordnung nach Abfragekennung. Sie wird nicht persistiert und von der Engine nicht an den Endpunkt gebunden; ein Aufrufer, der sie verwendet, ist dafür verantwortlich, das richtige Geheimnis an den richtigen Endpunkt zu senden. Die native WPF-App liest ihre eigenen Einträge in der Anmeldeinformationsverwaltung; die Service-Map ist der Mechanismus der Einmal-CLI. Ein Linux-Secret-Service-Anbieter ist optional und für die unbeaufsichtigte Aktualisierung nicht erforderlich.

### 3.6 Ein Web-API-Treiber als Erweiterungsbeispiel

Ein künftiger Treiber kann dieselben Spalten ohne ein neues gespeichertes Feld abbilden. Diese Zuordnung ist veranschaulichend, nicht implementiert.

| Vorhandenes Feld | Vorgeschlagene Bedeutung für eine Web-API |
| --- | --- |
| `driverID` | Eine neue Kennung, die der Treiber registriert |
| `host` | Die Basis-URL, zum Beispiel `https://api.example.com/v1` |
| `port` | Ungenutzt; als 0 gespeichert |
| `database` (`dbname`) | Der Arbeitsbereich oder Datensatz, wenn der Dienst einen hat |
| `server` | Ungenutzt; als NULL gespeichert |
| Anmeldeinformation | Der API-Schlüssel oder das Token aus dem lokalen Speicher, geschlüsselt nach Basis-URL und Arbeitsbereich |

Der Treiber besitzt die Beschriftungen: Er kann `host` als **Base URL** und `database` als **Workspace** oder **Dataset** anzeigen und `port` und `server` ausblenden. Der tragbare Bericht **MUST** eine Basis-URL zurückweisen, die Benutzerinformationen oder ein Geheimnis in ihrer Abfragezeichenfolge trägt, und das Geheimnis **MUST** im Anmeldeinformationsspeicher liegen, nicht in der URL.

Der frühere Multi-Source-Entwurf (`docs/developers/multi-source.md` §9.2, Punkt 6) hält ein mögliches einzelnes erweiterbares Optionsfeld für einen künftigen generischen API-Treiber fest. Der untersuchte Speicher implementiert dieses Feld nicht: `RptqDatabaseCredentals` hat keine Optionsspalte. Dieser Vertrag fügt keine hinzu. Für diese Version **SHOULD** ein Treiber ein vorhandenes Feld nur verwenden, wenn seine Bedeutung mit den heutigen Lesern und Werkzeugen vereinbar ist. `domain` hat bereits einen Konsumenten, der es als Benutzernamenshinweis darstellt, daher **MUST NOT** ein Treiber es umwidmen. Wenn ein konkreter Treiber einen nicht geheimen Wert benötigt, den kein vorhandenes Feld kompatibel tragen kann, wird die Entscheidung über das Optionsfeld auf diesen Treiber vertagt und würde eine Speicherrevision erfordern; sie ist nicht Teil dieses Vertrags.

### 3.7 Kompatibilität

Der gewählte Entwurf ändert kein Dokumentformat, keine Speicherrevision und keine Fähigkeit. Die Tabelle hält fest, warum, nach den tatsächlichen Regeln des Repositories.

| Oberfläche | Änderung | Warum |
| --- | --- | --- |
| `.mad`-Container | Keine | Die Verbindung liegt im Speicher; kein Mitglied wird hinzugefügt oder entfernt |
| Speicherrevision | Keine für diesen Vertrag | Die Felder existieren bereits in den Revisionen 1 und 2; `RptqQuery.name` existiert in Revision 3 für Kompositionen; Kompositionsdokumente schreiben bereits Revision 4; moderne MADQL-Definitionsdokumente schreiben separat Revision 5 |
| Fähigkeit | Keine | Kompositionsdokumente deklarieren bereits `query-composition` in `requirements.plist` (`MAD/Source/MADArchiveManager.m`); moderne Revision-5-MADQL-Dokumente deklarieren zusätzlich `madql-definition` |
| Gewöhnliche Berichte | Keine | Die SQLite-Leseregel ist die des ausgelieferten Lesers, und ein Spitzname ist nicht erforderlich |

Die Kompatibilitätsregeln des Speichers sind die Versionsleiter in `MADStoreSchema` und das Tor in `MADStore.openWithError:` (`MAD/Source/rptq/store/MADStore.m`): Ein Leser weist einen Speicher ab, der neuer als `MADStoreMaximumReadableVersion` ist, vor jedem Schreibvorgang und liest nur Revisionen, die er versteht. Gewöhnliche Berichte bleiben bei Revision 2; Kompositionsberichte bleiben bei Revision 4; moderne MADQL-Definitionsdokumente schreiben Revision 5 und deklarieren `madql-definition` (zusammen mit `query-composition`, wenn sie zusammengesetzt sind). `query-composition` ist nicht länger die einzige mögliche erforderliche Fähigkeit. Ein künftiger Spitzname für gewöhnliche Berichte oder ein treiberspezifischer nicht geheimer Wert wäre ein Schreibvorgang ab Revision 3 und nicht Teil dieses Vertrags; er bräuchte eine eigene Kompatibilitätsentscheidung. Der Windows-Anmeldeinformationsschlüssel muss die SQL-Server-Instanz aufnehmen, daher wird ein vorhandener Eintrag für eine benannte Instanz einmal neu eingegeben; das ist eine Änderung des Laufzeitspeichers, keine des Dokumentformats. Die persistente Bindung ist Konfiguration außerhalb der `.mad`; sie fügt kein Dokumentfeld hinzu. Die Bindung über den Berichtspfad beruht auf der vorhandenen Dateiidentität; eine stabile Dokument-UUID wäre eine Formatänderung und ist für diesen Vertrag nicht erforderlich.

## 4. Abnahmeszenarien

| Szenario | Erwartetes Ergebnis |
| --- | --- |
| Unternehmensweite Weitergabe an verschiedene Benutzer | Die `.mad` des Autors enthält Treiber und Endpunkt, aber kein Geheimnis. Jeder Empfänger öffnet sie, wird gefragt und speichert seine eigene Anmeldeinformation unter seinem eigenen Konto. Kein Empfänger kann das Passwort eines anderen lesen. |
| Unbeaufsichtigte Aktualisierung mit zwei unabhängig authentifizierten Quellen | Der Betreiber richtet jede Quelle einmal mit `mad credentials add` ein; der Befehl erfasst den Endpunkt des Berichts. Die Aktualisierung verwendet die Bindungen wieder und gibt jede Anmeldeinformation nur frei, wenn der wirksame Endpunkt passt. Zwei Quellen am selben Endpunkt können unterschiedliche Konten verwenden. |
| SQLite-Dateien mit Altbestandsfeldwerten | Eine Datei mit `host` als absolutem Pfad verwendet ihn, solange er existiert; eine Datei mit nur `dbname` verwendet die gleichnamige Datei neben dem Dokument oder in Application Support; `server` wird ignoriert; `host` gewinnt gegen ein anderes `dbname`, wenn beide absolut und gültig sind. |
| Passwortrotation | Das neue Geheimnis ersetzt die Anmeldeinformation in derselben Bericht/Abfrage-Bindung. Der erwartete Endpunkt bleibt gleich, und die nächste Aktualisierung gelingt ohne Bearbeitung der `.mad`. |
| Geänderter Endpunkt | Der neue Host, Port, die neue Datenbank oder die neue SQL-Server-Instanz passt nicht mehr zum gespeicherten Endpunkt der Bindung. Die Aktualisierung schlägt vor dem Verbinden fehl; eine erneute Bereitstellung erfasst den neuen Endpunkt und ein neues Geheimnis. |
| Quelle neu verbunden, Abfragekennung bleibt | Die Bindung von Abfrage 2 zeichnet `accounting-prod` auf. Der Bericht wird mit `accounting-test` verbunden; die Aktualisierung berechnet den neuen Endpunkt, findet die Bindung unter Berichtspfad und Abfrage 2, vergleicht und schlägt vor dem Verbinden fehl. Eine erneute Bereitstellung von Abfrage 2 erfasst `accounting-test` und eine neue Anmeldeinformation. Das alleinige Umbenennen der Abfrage ändert keinen Endpunkt und gelingt weiterhin. |
| Spitznamenkollision und Umbenennung | Zwei Quellen namens `Sales` aktualisieren weiterhin unabhängig, weil Bindungen Berichtspfad und Abfragekennungen verwenden. Das Umbenennen einer Quelle ändert nur ihren Anzeigenamen und macht ihre Bindung nicht ungültig. |

## 5. Entscheidungen und offene Punkte

1. **Altbestands-Anmeldeinformationssuche (entschieden).** Der aktuelle macOS-Auflöser versucht den aktuellen `connectionString`, dann `RptqDatabaseCredentals.key`, dann die bloße Treiberkennung (`MADMacDocument.m:790`); §2.8 zeichnet dieses beobachtete Verhalten auf. Für die nächste Version stellt §3.3 die letzten beiden ein: Eine Anmeldeinformation wird nur für einen verifizierten kanonischen Endpunkt freigegeben, und ein Benutzer ohne verifizierte Übereinstimmung wird einmal gefragt und unter diesem Endpunkt gespeichert. Es bleibt keine Entscheidung des Maintainers offen.
2. **Ein Spitzname für gewöhnliche Berichte (zurückgestellt).** Die Spalte `RptqQuery.name` existiert nur in Speicherrevision 3, und gewöhnliche Berichte werden in Revision 2 geschrieben. Wenn ein Spitzname für einen Ein-Quellen-Bericht erforderlich ist, muss der Schreiber die Kompositionsmigration anwenden oder eine neue Revision hinzufügen; dieser Vertrag verlangt das nicht.
3. **Ein persistenter Linux-Anbieter (geklärt).** Der Secret-Service-Anbieter wird als optionale Build-Zeit-Komponente ausgeliefert (`libsecret-1`, mit `-DMAD_WITH_LIBSECRET=OFF` weggelassen) und ist für die headless Aktualisierung nie erforderlich. Die Anmeldeinformationsdatei bleibt der empfohlene unbeaufsichtigte Mechanismus.
4. **Ortsstabile Bindungen (zurückgestellt).** Die Pfadbindung schlägt geschlossen fehl, wenn ein Bericht verschoben wird. Eine Dokument-UUID in der `.mad` würde Bindungen ortsstabil machen, ist aber eine Änderung des Dokumentformats; dieser Vertrag verlangt sie nicht. Der genaue Grund für eine erneute Prüfung ist eine Bereitstellung, die den Berichtspfad nicht stabil halten kann.

## 6. Belege

Die obigen Beobachtungen wurden bei `2f77939d8161e55d711d6f6c1541f88221230db8` auf `master` geprüft. Die wichtigsten Symbole sind:

| Behauptung | Beleg |
| --- | --- |
| Die Treiberidentität wird aus `driverID` gelesen | `MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`; `MADAPI/Source/MADDatabaseDriverRegistry.h` |
| Die beiden Verbindungsschreiber | `MAD/Source/rptq/RptqDocument+Extras.m:376`; `MAD/Source/MADHeadlessDocument.m:462` |
| SQLite-Auflösungsreihenfolge | `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96` |
| Vorrang der Kompositions-Anmeldeinformationen | `MAD/Source/MADOperationRefresh.m:593`; `CLI/Source/MADCLIServe.m:293` |
| Apple-Keychain-Benennung | `MADFoundation/Source/MADKeyChain.m:30`; `Mac/Source/MADMacDocument.m:766` |
| Benennung der Windows-Anmeldeinformationsverwaltung | `Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`; `Windows/App/Mad.Designer.Windows/Models/ConnectionSpec.cs:60` |
| Speicherrevisionen und Kompatibilität | `MAD/Source/rptq/store/MADStoreSchema.m:13`; `MAD/Source/rptq/store/MADStore.m:112` |

Die Fixtures in §2.6 wurden mit `bzip2 -dc | tar -xf -` nach dem 16-Byte-`MADFILE`-Header entpackt und mit `sqlite3` abgefragt; so wurden die SQLite-Feldkombinationen und die Kompositionszeilen bestätigt. Das Verhalten ist außerdem durch `Mac/Tests/MADMacSmokeTest.m` (fehlende und 0-Byte-SQLite-Dateien, Nachbarauflösung, Wiederverbindung), `Linux/Tests/RptqStoreContextTests.m` (Hin- und Rückweg von `dbname`, Quellen nach Namen wiedergefunden), `Linux/Tests/MADDatabaseDriverDispatchTests.m` (Treiberweiterleitung nach Typ) und `MAD/MADTests/MADReportExporterTests.m` (Vorrang pro Abfrage und pro Verbindung) festgehalten.

Die Windows-Anwendung und der iOS-Keychain-Prompt wurden nur durch Quellcodeprüfung verifiziert; keine der beiden wurde für diese Seite gebaut oder ausgeführt. Es wurde kein Liveserver verwendet. Die Dokumentationsprüfungen wurden getrennt ausgeführt, wie in der Änderung festgehalten, die diese Seite hinzugefügt hat.
