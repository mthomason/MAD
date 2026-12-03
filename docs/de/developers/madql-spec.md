---
layout: default
lang: de-DE
title: "MADQL (Entwurf)"
description: "Ein Arbeitsentwurf des vorgeschlagenen Texts zur Abfragedefinition: Grammatik, Semantik, kanonische Form und Bewahrung des Dokuments."
---

# MADQL (Entwurf)

**Entwurf — nicht ausgeliefert.** Dies ist ein Kandidatenkern für die Design-Durchsicht, keine
ausgelieferte Sprache, und keine ausgelieferte Binärdatei parst sie. `MUST` und `MUST NOT` sind
Anforderungen an einen Host, der den vorgeschlagenen Kern beansprucht; `SHOULD` markiert eine
Empfehlung, deren Verletzung die Implementierung dokumentieren muss. Die Basislinie ist
`master` bei `a84df882f` (Engine 9.1, Build `r5260`). Die Begleitdatei
[`cli-spec.md`](cli-spec.html) besitzt die Kommandos, den Prozessvertrag, die Zugangsdaten,
die Ausgabe-Umschläge und die Plattformadapter; diese Datei besitzt das Programm, seine
Grammatik, seine statische Semantik, seinen kanonischen Text und seine Abbildung auf den
Abfragegraphen des Dokuments. Kein Teil von MADQL ist ausgeliefert: §2 hält ausgelieferte
Engine-Fakten fest, die die Sprache einschränken, und jede Grammatik- und Verhaltensregel
außerhalb von §2 ist vorgeschlagen. Die Abnahmebeispiele sind Spezifikationen für künftige
Tests, kein Beleg über eine ausgelieferte Binärdatei.

---

## 0. Gestaltungsabsicht und Geschichte

Der erste MADQL-Vorschlag vor der Engine-Durchsicht begann mit einem sauberen relationalen
Modell: jede Abfrage — Blatt oder Komposition — hatte ein benanntes, geordnetes
Ausgabeschema; ein Blatt war ein `SELECT` mit expliziten Projektionen und Aliasen; eine
zusammengesetzte Abfrage las die Ausgaben anderer Knoten. Die ausgelieferte Engine speichert
das für ein Blatt nicht. Das `SELECT` eines Blatts ist die Menge der Felder, die seine
Layoutelemente, Verknüpfungen, Gruppen und nachgelagerten Verbraucher verlangen, geordnet
nach dem erzeugten Alias; der Blatt-Compiler ignoriert `outputKey` und `outputIndex`. Die
Überarbeitung behielt die Absicht der Graphbearbeitung und Bewahrung bei und verlagerte die
Blattprojektion in das Zielprofil.

| Fähigkeit im ersten Vorschlag | Status in diesem Entwurf | Warum |
| --- | --- | --- |
| Explizite Blattprojektion und Aliase | Zurückgestellt; offene Entscheidung 1 | Der Blatt-Compiler hat keine gespeicherte Projektion, die er beachtet |
| Geordnetes Ausgabeschema an jeder Abfrage | Teilweise: Komposition ja, Blatt nein | `outputKey`/`outputIndex` werden nur vom Kompositions-Compiler beachtet |
| Prädikate | Enthalten | Das Prädikatmodell unterstützt flache AND-Vergleiche |
| Gruppen und Sortierung | Bewahrt, nicht ausgedrückt | Gruppen besitzen auch Berichtsabschnitte; Layout-Kopplung |
| Erstellung und ID-Zuweisung | An das Zielprofil zurückgestellt | Kern 1 bearbeitet ein vorhandenes Dokument |
| Nativer SQL-Eingabetext | Keine semantische Eingabe; Herkunft bewahrt | Der kompilierte Graph ist die Abfrage; `sqlSourceText` ist Herkunft |
| Knoten außerhalb der Hülle der Wurzel | Enthalten | Jeder Knoten in einer Komposition ist ein Bericht |
| Layout-Austausch | Getrennt (CLI-Spezifikation §7) | Layout ist kein Abfragetext |

Das langfristige Ziel ist unverändert: eine Mehrquellenabfrage definieren, die ohne ein
Berichtslayout verstanden und verwendet werden kann. Das Zielprofil (§1.1) und Entscheidung 1
(§8) tragen es.

---

## 1. Was MADQL ist und was es nicht ist

MADQL ist eine textuelle Projektion des Abfragegraphen, den ein `.mad`-Dokument bereits
speichert. Ein Programm bezeichnet eine Bearbeitung dieses Graphen: welche Quellen die
Abfragen lesen, welche Tabellen und Upstream-Abfragen jede Abfrage speisen, wie sie verknüpft
werden, welche Filter gelten, welcher Knoten die Wurzel ist und welche Ausgabespalten sie
veröffentlicht (eine zusammengesetzte Abfrage immer; ein Blatt im Zielprofil). Es bezeichnet
nicht das Berichtslayout, die Verbindungsendpunkte, die Zugangsdaten, die materialisierten
Zeilen oder die Dokumentmetadaten.

| Anliegen | Eigentümer |
| --- | --- |
| Programmgrammatik, Namensräume, kanonischer Text, Abfragegraph-Abbildung, Bewahrungsregeln | diese Datei |
| Kommandos, Argumente, Streams, Exit-Status, JSON-Umschläge, Zugangsdaten, Bindungen, Layout-Austausch, Plattformadapter | [`cli-spec.md`](cli-spec.html) |
| Übersetzung eines eingefügten `SELECT` in eine Abfrage | [`docs/developers/sql-entry.md`](sql-entry.html) |
| Dokument- und Speicherformat, Zeilenidentität von Abfragen, Layout-Zeilen | [die `.mad`-Formatspezifikation](../README.html) und `MAD/Source/rptq/store/MADStoreSchema.m` |

Daraus folgen drei Konsequenzen, und sie bestimmen den Rest dieser Datei.

1. **Ein Programm bearbeitet; es erstellt kein Dokument.** Kern 1 verlangt ein Basisdokument
   und behält dessen Abfragemitgliedschaft und Wurzelidentität. Ein Dokument zu erstellen ist
   eine CLI-Operation. Eine neue Abfrage-ID zuzuweisen ist ein späteres Profil (§8).
2. **Ein Programm trägt nie ein Geheimnis oder einen Endpunkt.** Eine Quellendeklaration bindet
   ein programmlokales Symbol über seinen Speicherbezeichner an eine vorhandene
   `RptqDatabase`-Zeile. Sie trägt keinen Host, Port, keine Datenbank, keinen Benutzernamen,
   kein Passwort und keinen Verbindungsstring. Diese sind Dokument- und Laufzeitzustand.
3. **Ein Programm trägt nie ein Layout.** Feldidentitäten, Abschnitte, Elemente und ihre
   Bindungen werden durch die Bearbeitung bewahrt, nicht in ihr ausgedrückt. Layout-Austausch
   ist §7 der CLI-Spezifikation, nicht diese Datei.

### 1.1 Zwei Profile

| Fähigkeit | Anfangsprofil: ein vorhandenes Dokument bearbeiten | Zielprofil: layoutunabhängiges Authoring |
| --- | --- | --- |
| Basisdokument | Erforderlich; Abfragemitgliedschaft und Wurzel stammen aus der Basis | Darf Abfragen erstellen; Quellen bleiben eine CLI/`serve`-Operation |
| Blattprojektion | Layoutgetrieben; als `SELECT *` geschrieben | Explizite, geordnete Blattausgaben |
| Kompositionsausgaben | Explizites `field AS key` | Explizites `field AS key` |
| Gruppen und Aggregation | Bewahrt, nicht ausgedrückt | Ausgedrückt und bearbeitet |
| Layout | Bewahrt; nicht ausgedrückt | Darf separat verfasst werden |
| Ergebnisschema | Hängt vom Layout, den Verknüpfungen, Gruppen und Verbrauchern des Dokuments ab | Durch das Programm definiert |
| Öffentliches Schema | Das gesamte aktive-plus-erforderliche Ergebnis | Nur Ausgaben; private Felder sind nicht adressierbar |
| Verknüpfungsschlüssel | Jedes Schemafeld, das ein Elternteil verlangt | Muss eine Ausgabe sein oder ein deklarierter versteckter Schlüssel (Entscheidung 1 und §2.2.5) |

Das Anfangsprofil ist Kern 1. Das Zielprofil ist das längerfristige Ziel: eine layoutunabhängige
Mehrquellenabfrage, die aus Text verfasst werden kann, ohne dass ein Berichtslayout ihre Spalten
entscheidet. Die explizite, geordnete Blattprojektion ist das entscheidende Merkmal des
Zielprofils; sie bleibt offen (Entscheidung 1 in §8), nicht angenommen.

Der vorhandene SQL-Eingabe-Compiler wird für den `SELECT`-Körper wiederverwendet, aber nicht
für seine Ersetze-die-Abfrage-Politik. SQL-Eingabe löscht und erzeugt die Abfrage neu und kann
Layout-Referenzen verwaisen lassen; MADQL muss die Feldidentität bewahren und eine Bearbeitung
verweigern, die eine Layout-, Gruppen- oder Elternreferenz verwaisen würde (siehe §6.3). Die
beiden sind in der Syntax kompatibel und in der Bewahrung unterschiedlich.

---

## 2. Was das Dokument darstellen kann

Dieser Abschnitt ist der Teil der Spezifikation, der keine Geschmacksfrage ist. Er hält den
ausgelieferten Speicher und Compiler fest; die Sprache ist um sie herum gebaut.

### 2.1 Der Abfragegraph

Ein Dokument speichert einen Graphen aus `RptqQuery`-Zeilen. Jede Abfrage besitzt:

- null oder mehr `RptqQueryTable`-Zeilen, jede mit einem berechneten Alias und entweder einer
  `RptqDatabaseSchemaTable` (einer physischen Tabelle in der `inDatabase` dieser Abfrage) oder
  einer `upstreamQuery` (einem anderen Berichtsknoten);
- ein `RptqQueryField` pro Schemafeld jeder eingeschlossenen Tabelle;
- null oder mehr `RptqQueryLinks` (je eine Join-Bedingung: ein linkes Feld, ein rechtes Feld
  und ein `MADLinkType`);
- null oder mehr `RptqQueryPredicate`-Zeilen (eine linke Seite, ein Vergleichsoperator und
  eine rechte Seite, die ein Feld oder ein gespeicherter Wertestring ist; Prädikate werden
  flach AND-verknüpft);
- null oder mehr `RptqQueryGroup`-Zeilen (ein Feld, eine Sortierrichtung, ein Gewicht und die
  Gruppenkopf-/Fußzeilenabschnitte des Berichts);
- ein `sqlSourceText` (Herkunft des zuletzt angewendeten SQL-Eingabetexts), `override` und
  `overrideText` (heute nur von einer Debug-Beschreibung gelesen) und einen `cachedText`-Slot.

Die Entitäten und Spalten sind in
[`MADStoreSchema.m:494-586`](https://github.com/mthomason/MAD/blob/master/MAD/Source/rptq/store/MADStoreSchema.m) deklariert. Die
Join-Typen sind [`MADQueryLinkType.h:12-20`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryLinkType.h); die
Prädikatoperatoren sind [`MADPredicateOperator.h:12-19`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADPredicateOperator.h).

Eine **Quellabfrage** (ein Blatt) hat eine `inDatabase` und physische Tabellen. Eine
**zusammengesetzte Abfrage** hat Abfragetabellen, deren `upstreamQuery` auf eine andere Abfrage
zeigt. Eine Abfrage mit beidem liegt außerhalb des Profils; ebenso eine Abfrage mit keinem von
beidem (eine leere Abfrage), außer einer neu erstellten Wurzel vor ihrer ersten Eingabe, die
MADQL nie sieht.

### 2.2 Die Ausgabe der Abfrage ist keine gespeicherte SELECT-Liste

Dies ist die entscheidende Tatsache, und der ursprüngliche Entwurf nahm das Gegenteil an.

- **Eine Blattabfrage hat keine Projektion.** Das erzeugte `SELECT` ist die Menge der Felder,
  auf die die Datenelemente, Aggregat-, Barcodeelemente, Verknüpfungen und Gruppen des Berichts
  verweisen — `MADQueryActiveQueryFields` —, plus die Felder, die ein nachgelagerter
  Verbraucher verlangt
  ([`MADQueryActiveQueryFields.m:37-97`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryActiveQueryFields.m)).
  Die Alle-Felder-Form ist eine Designer-Vorschau; die Aktualisierung verwendet die aktive
  Menge. Die Spaltennamen sind die erzeugten `"<queryAlias>"."<schemaField>"`-Aliase — der
  SQL-Alias, zum Beispiel `Invoice0.InvoiceId` —, sortiert nach diesem Alias
  ([`MADQuerySelectExpressionActiveFields.m:32-56`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQuerySelectExpressionActiveFields.m)).
  Die Spalten `outputKey`/`outputIndex` existieren an jeder Feldzeile, aber der Blatt-Compiler
  ignoriert sie; es gibt keine Blattprojektion, die er beachtet.
- **Eine zusammengesetzte Abfrage hat eine Ausgabeliste.** Ihr `SELECT` ist
  `orderedOutputFieldsWithError:`: die Felder mit einem nicht leeren `outputKey`, geordnet nach
  `outputIndex`, jedes unter diesem Schlüssel ausgegeben
  ([`MADQueryFull.m:415-480`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)). Dies ist die eine
  Stelle, an der ein Programm Ausgabespalten benennen kann.

Daher:

- Eine Blattabfrage wird als `SELECT *` geschrieben. `*` bezeichnet „das Blatt hat keine
  Projektion zu deklarieren“; es ist **kein** Versprechen, dass das Laufzeitergebnis jedes
  Schemafeld hat. Die Laufzeitspalten sind eine Funktion des Graphen *und* des Layouts.
- Ein `AS`-Alias in einer Blattprojektion ist `E_UNREPRESENTABLE` in Kern 1. Es gibt keinen
  Ort, ihn zu speichern.
- Eine zusammengesetzte Abfrage wird mit expliziten `field AS key`-Ausgaben geschrieben; die
  Reihenfolge ist die Ausgabereihenfolge. Ein Ausgabeschlüssel muss nicht leer und eindeutig
  sein.

Wenn das Produkt eine textdefinierte Blattprojektion braucht, ist das eine Compiler- und
Speicherschreibänderung: Lassen Sie den Blatt-Compiler die vorhandenen
`outputKey`/`outputIndex` an jedem `RptqQueryField` beachten. Das ist Entscheidung 1 in §8;
Kern 1 nimmt es nicht an.

#### 2.2.1 Was `SELECT *` bedeutet

Unter dem anfänglichen, layoutgetriebenen Profil ist `SELECT *` **nicht** SQLs „alle Spalten“.
Es bedeutet „dieses Blatt deklariert keine Projektion; das Dokument entscheidet die
Laufzeitspalten“. Die Datenelemente, Aggregat-, Barcodeelemente, Verknüpfungen, Gruppen und
nachgelagerten Verbraucher des Dokuments liefern die aktiven Felder; der Blattcompiler ordnet
sie nach dem generierten Alias. Wenn keiner davon ein Feld
referenziert, hat das Blatt keine aktiven Felder: die Aktualisierung kompiliert ein leeres SELECT
und scheitert mit „Empty query while using only active fields.“ Die Alle-Felder-Form ist eine
Designer-Vorschau, nicht das Aktualisierungsergebnis. Ein Blatt ohne Layoutfelder und ohne
Link-, Gruppen- oder nachgelagerte Verbraucherreferenzen kann daher kein
Ergebnis erzeugen, statt jede Schemaspalte zurückzugeben.

Unter dem Zielprofil mit expliziter Projektion muss `SELECT *` eine andere Bedeutung erhalten
oder verboten werden. Wenn es beibehalten wird, bedeutet es alle Felder aller deklarierten Eingaben in einer
Reihenfolge, die das Zielprofil definiert; diese Reihenfolge muss vor der Auslieferung des
Modus festgelegt werden (zum Beispiel Eingabereihenfolge, dann Schema-Reihenfolge, oder
explizite Ausgabeindizes). Ist die Reihenfolge nicht definiert, ist `*` verboten und das
Programm listet jede Ausgabe explizit auf. Das erste ist näher an SQL; das zweite ist
eindeutig. Dies ist Teil von Entscheidung 1.

Schreibweisen, die einen SQL-Leser irreführen:

| Schreibweise | Was sie ist | Warum sie irreführt |
| --- | --- | --- |
| `SELECT *` (Anfangsprofil) | „Keine gespeicherte Projektion; das Layout entscheidet“ | SQL-Leser erwarten alle Spalten; ein Blatt ohne aktive Felder scheitert, statt sie zurückzugeben |
| `FROM q21` | Eine Upstream-Abfrageeingabe, keine Tabelle | Sieht wie ein Tabellenname aus |
| `field AS key` (Komposition) | Eine Ausgabeschlüsselbindung, kein Ausdrucksalias | Sieht wie ein SQL-Alias aus; es setzt den veröffentlichten Spaltennamen |
| `WHERE n = 1` | Ein gespeichertes String-Literal, zu `'1'` kanonisiert | SQL-Leser erwarten numerische Typisierung |
| `JOIN ... ON a = b` | Eine Gleichheit in einer Graphkante | SQL-Leser erwarten beliebige Join-Prädikate |
| Kein `GROUP BY` | Gruppen werden bewahrt, nicht ausgedrückt | SQL-Leser erwarten Gruppierung in der Anweisung |

Eine künftige Schreibweise wie `SELECT BY LAYOUT` (Anfangsprofil) oder `SELECT OUTPUT ...`
(Zielprofil) würde die Mehrdeutigkeit der ersten Zeile vermeiden; Kern 1 behält `SELECT *` und
dokumentiert es hier.

#### 2.2.2 Ein Blatt mit Layout, Gruppe und Elternanforderung

Nehmen Sie eine Tabelle `Customer` mit `CustomerID`, `CompanyName`, `City`, `Phone` und
`Country`. Das Layout des Blatts zeigt `CompanyName` im Berichtsdetail; die Abfrage gruppiert
nach `City`; ein zusammengesetztes Elternteil verknüpft über `CustomerID`.

Die Engine wählt `CompanyName`, weil das Datenlabel darauf verweist, `City`, weil die Gruppe
darauf verweist, und `CustomerID`, weil das Verknüpfungsfeld des Elternteils ein
erforderliches Feld ist. `Phone` und `Country` sind nicht aktiv, und kein Verbraucher verlangt
sie. Das Blatt-SQL sind die erzeugten Aliase `"Customer0"."City"`, `"Customer0"."CompanyName"`
und `"Customer0"."CustomerID"`, sortiert nach dem vollständigen Alias. Das Ergebnis legt
diese drei Spalten unter diesen Schlüsseln offen.

Das Layout entscheidet, welche Felder ausgewählt werden; das Elternteil entscheidet, dass
`CustomerID` ebenfalls erforderlich ist; keiner von beiden entscheidet die Reihenfolge. Der
Blatt-Compiler tut es.

Fügen Sie ein Datenlabel für `Phone` hinzu: es tritt der aktiven Menge und dem Ergebnis bei,
angehängt nach `CustomerID` in diesem Einzeltabellenbeispiel. Entfernen Sie das
`CompanyName`-Label: `CompanyName` fällt nur heraus, wenn kein Element, keine Verknüpfung,
keine Gruppe und kein Elternteil es verlangt; der `CustomerID`-Join des Elternteils ist
unberührt. Entfernen Sie die `City`-Gruppe: `City` fällt heraus, es sei denn, etwas anderes
verweist darauf. Entfernen Sie `CustomerID` aus dem Join und der Ausgabe des Elternteils: das
Blatt wählt es möglicherweise nicht mehr aus, und die Elternreferenz muss mitgehen.

Ohne Layout macht die Gruppe `City` weiterhin aktiv, und die Elternanforderung macht
`CustomerID` weiterhin aktiv; `CompanyName` verschwindet, es sei denn, das Elternteil verlangt
es. Ohne Layout, ohne Gruppe, ohne Verknüpfung und ohne Elternanforderung ist die aktive Menge
leer: der Compiler für aktive Felder gibt ein leeres SELECT zurück und die Aktualisierung
scheitert mit Code 5774 („Empty query while using only active fields“). Es werden nicht alle
Schemaspalten zurückgegeben.

#### 2.2.3 Die Feldauswahlmodi

| Modus | Was ausgewählt wird | Wo er verwendet wird | Für einen Verbraucher adressierbar |
| --- | --- | --- | --- |
| Aktiv plus erforderlich (Aktualisierung) | Elemente, Verknüpfungen, Gruppen und nachgelagerte erforderliche Felder | `MADQueryFull` mit `onlyActiveFields:YES`; Aktualisierung | Heute: jede ausgewählte Spalte im Blattergebnis |
| Alle Felder | Jedes Feld jeder Abfragetabelle | Designer-Vorschau; `serve`-`query`-Rückfall; `SQLOnlyActiveFields:NO` | Nein; es ist nicht das Aktualisierungsergebnis |
| Explizite geordnete Ausgaben (vorgeschlagenes Ziel) | Öffentliche Ausgaben plus private Felder für Layout, Joins, Gruppen und Prädikate | Ziel-Compiler | Nur die Ausgaben |

Blattprädikate sind ein Sonderfall: SQL darf auf eine Spalte filtern, die nicht ausgewählt
ist, daher fügt ein Blattprädikat nicht von selbst eine Ergebnisspalte hinzu. Ein
Kompositionsprädikat ist anders: das Kind muss den Operanden projizieren, also fügt der
Aktualisierungsdurchlauf ihn den erforderlichen Feldern hinzu.

#### 2.2.4 Das effektive Schema finden

Die effektiven Spalten eines Blatts hängen vom Dokumentkontext ab: seinen Layoutelementen,
Verknüpfungen, Gruppen und den erforderlichen Feldern des Elternteils. Der Programmtext kann
nicht als Schema gelesen werden.

| Oberfläche | Was sie meldet | Ist es das effektive Schema? |
| --- | --- | --- |
| `describe --query N` | Die deklarierten Felder eines Blatts (jedes Feld jeder Abfragetabelle); die Ausgaben eines zusammengesetzten Knotens | Nein für ein Blatt; es ist die Kandidatenmenge, nicht die ausgewählte Menge |
| `layout-model --query N` | Abschnitte, Elemente, Feldbindungen | Nein; es zeigt, welche Felder das Layout auswählt, nicht die Ergebnisspalten |
| `node-result --query N` | Die tatsächlichen `columns` und `rows` des behaltenen Ergebnisses | Ja, nach einer Aktualisierung; maßgeblich für ein Blatt und einen Knoten |
| `export --query N --format json` | Die tatsächlichen Spalten und Zeilen des Knotens | Ja; `json-report` ist im aktuellen Vertrag nur für die Wurzel |
| Einmal-`mad query --query N` | Aktivfeld-SQL für ein Blatt | Das SQL, kein Schema; es kann leer sein und scheitern |
| `serve` `query` | Zuerst Alle-Felder-SQL, Rückfall auf aktives SQL | Nein; der Rückfall ist eine Vorschau, nicht die Aktualisierungsabfrage |

Das erzeugte SQL verwendet den Abfragealias (`Customer0`); `describe` meldet den gespeicherten
Alias (`Customer`). Ein Aufrufer, der Schlüssel über Oberflächen hinweg vergleicht, muss das
berücksichtigen. Der Lesezugriff, der die tatsächlichen Spaltenschlüssel und die Reihenfolge
liefert, ist `node-result` oder ein Knoten-`export`.

#### 2.2.5 Das Ziel des öffentlichen Schemas

Heute hat ein Blatt keine Unterscheidung zwischen öffentlich und privat. Seine materialisierte
Tabelle enthält die aktiven und erforderlichen Felder, und ein Elternteil kann auf jedes
davon verweisen, indem es das Feld erforderlich macht. Ein Layoutfeld hinzuzufügen kann eine
Spalte hinzufügen, die ein Verbraucher lesen könnte; es zu entfernen kann die Spalte
entfernen. Das Schema ist eine Funktion des Dokuments, nicht der Abfrage.

Das Zielprofil gibt einer Abfrage ein stabiles öffentliches Schema: ihre geordnete
Ausgabeliste. Die Ergebnistabelle kann weiterhin private Felder für Layout, Joins, Gruppen
und Prädikate tragen, aber Verbraucher lösen nur Ausgaben auf. Drei Designs sind tragfähig:

| Design | Öffentliches Schema | Verknüpfungsschlüssel | Kosten |
| --- | --- | --- | --- |
| A. Nur Ausgaben | `outputKey`-Felder in `outputIndex`-Reihenfolge | Ein Eltern-Verknüpfungsschlüssel muss eine Ausgabe sein | Änderungen an Compiler, Resolver und `describe`/`node-result`; kein verstecktes Flag |
| B. Ausgaben plus versteckte Schlüssel | Ausgaben plus deklarierte private Schlüssel | Auf einen privaten Schlüssel kann ein Elternteil verweisen, aber er wird nicht nach außen offengelegt | Braucht ein Versteckt-/Projektions-Flag und Resolver-Regeln; wahrscheinlich eine Speicherrevision |
| C. Aktuell alle-erforderlich-sichtbar | Das gesamte aktive-plus-erforderliche Ergebnis | Jedes Schemafeld | Keine Änderung; kein stabiles Schema |

Empfehlung: A für das Ziel, mit B nur, wenn ein echter Bericht einen Verknüpfungsschlüssel
verbergen muss. C ist das Anfangsprofil. Bestehende Dokumente behalten C, es sei denn, der
Autor entscheidet sich für A oder B.

Beide Entwürfe verlangen eindeutige Ausgabeschlüssel und eine vollständige, duplikatfreie
`outputIndex`-Reihenfolge. Das aktuelle `orderedOutputFieldsWithError:` prüft nur, ob ein nicht
leerer Schlüssel existiert; ein Zielcompiler muss auch doppelte Schlüssel sowie doppelte oder
lückenhafte Indizes zurückweisen.

Ein Autor entscheidet sich für die expliziten Ausgaben, indem er die geordneten Ausgaben der
Abfrage deklariert (ein künftiger GUI- oder `serve`-Ausgabeneditor und die
Ziel-MADQL-Ausgabeliste) und den Projektionsmodus setzt; kein bestehendes Dokument ändert sich
von selbst.

Verfolgen Sie eine Ausgabe durch eine verschachtelte Komposition. Blatt L veröffentlicht
`customer_id`, `company_name` und `city`; Elternteil P verknüpft `L.customer_id` und
veröffentlicht `customer_name` und `customer.city`; Wurzel R konsumiert P und veröffentlicht
`customer_name`. Ls privates `Phone` und jedes reine Layoutfeld erreichen P nie. Wenn L
`company_name` entfernt, ist Ps Ausgabe `E_BINDING`; wenn L sie umbenennt, muss P aktualisiert
werden; wenn L `Phone` im Layout hinzufügt oder entfernt, ändert sich das öffentliche Schema
nicht.

### 2.3 Tabellenaliase werden berechnet, nicht deklariert

Der gespeicherte Alias von `RptqQueryTable` ist der Name der Schematabelle für die erste Kopie
und der Name plus ein Drop-Index für spätere Kopien (`Invoice`, `Invoice0`, …). Das erzeugte
SQL verwendet einen separaten `queryAlias`, der immer den Index trägt (`Invoice0`, `Invoice1`,
…); MADQL verwendet den gespeicherten Alias, und der Compiler bildet ihn auf den SQL-Alias ab.
Der SQL-Eingabe-Parser akzeptiert beide Formen und weist `Invoice AS i` zurück
([`docs/developers/sql-entry.md`](sql-entry.html) §5). MADQL folgt derselben
Regel: der Alias einer Eingabe ist der berechnete Alias des Dokuments. Ein Programm darf den
Alias schreiben, aber es kann eine Tabelle nicht umbenennen. Ein freier Alias ist
`E_UNREPRESENTABLE`.

Eine zusammengesetzte Eingabe hat keinen Schematabellen-Alias zu berechnen; sie wird durch
ihre `upstreamQuery` identifiziert. Ihr Programmsymbol ist das Symbol der Kindabfrage, und eine
Feldreferenz ist `<childSymbol>.<outputColumn>`.

### 2.4 Joins und Prädikate

Eine Verknüpfung ist genau ein Feldpaar, und der Generator hängt für jeden Verknüpfungstyp
`ON left = right` an ([`MADQueryFull.m:366-380`](https://github.com/mthomason/MAD/blob/master/MAD/Source/MADQueryFull.m)). Der
Speicher kann `INNER`, `EQUI`, `NATURAL`, `CROSS`, `LEFT OUTER`, `RIGHT OUTER` und
`FULL OUTER` halten; der SQL-Eingabe-Parser weist `NATURAL` und `CROSS` zurück, weil ihre
SQL-Formen diese Bedingung nicht annehmen.
Kern 1 unterstützt `INNER`, `LEFT`, `RIGHT` und `FULL`, jeweils mit einem `ON`. Die anderen
drei liegen außerhalb des Profils: ein Programm darf sie nicht schreiben, und ein Dokument,
das eine enthält, ist nicht darstellbar (`E_UNREPRESENTABLE`).

Ein Prädikat hat einen Operator aus `=`, `<>`, `>`, `>=`, `<`, `<=` und eine linke Seite, die
ein Feld ist. Die rechte Seite ist ein Feld oder ein gespeicherter Wertestring. Alle Prädikate
werden AND-verknüpft. Es gibt kein `OR`, `IN`, `LIKE`, `BETWEEN`, keine Funktion, keine
Unterabfrage und kein `NOT`. Ein Wert ist ein String im Speicher; der Treiber zitiert ihn bei
der Generierung. Kern 1 akzeptiert einen zitierten String oder eine Zahl als Zucker und
kanonisiert beide zu einem einfach zitierten String, weil das der Speicher hält.

### 2.5 Gruppen sind Präsentation wie Definition

Eine `RptqQueryGroup` ist sowohl ein Sortierschlüssel auf Abfrageebene als auch der Eigentümer
der Gruppenkopf-/Fußzeilenabschnitte des Berichts. Der SQL-Generator gibt nie `GROUP BY` aus;
Gruppierung und Aggregation werden über der materialisierten SQLite-Tabelle berechnet. Kern 1
drückt Gruppen nicht im Programm aus. `emit` lässt sie weg, `apply` bewahrt sie, und eine
Bearbeitung, die das Feld oder die Tabelle einer Gruppe entfernen würde, ist `E_BINDING`. Ein
späteres Profil kann `GROUP BY`/`ORDER BY` mit der Abschnittserstellungssemantik hinzufügen,
die der SQL-Eingabe-Compiler bereits hat; das ist Entscheidung 3 in §8.

### 2.6 Komposition und Berichte pro Knoten

Jeder Knoten in einer Komposition ist ein vollständiger Bericht mit eigener Abfrage und
eigenem Layout; die Wurzel ist der Standardknoten des Dokuments, nicht der einzige Bericht
([Kompositionsberichte](../composition.html)). Ein Nicht-Wurzel-Knoten, der keine
Upstream-Eingabe der Wurzel ist, ist weiterhin ein legaler, sichtbarer Bericht. Ein Programm
MUSS einen solchen Knoten bewahren; es DARF ihn nicht zurückweisen, weil er außerhalb der
transitiven Hülle der Wurzel liegt. Dies korrigiert §4.4 des ursprünglichen Entwurfs.

Ein Knoten kann von mehr als einer Abfrage verbraucht werden. Ein Knoten kann einen anderen
zusammengesetzten Knoten in beliebiger endlicher Tiefe speisen. Der Graph muss azyklisch sein.

---

## 3. Das Programm

### 3.1 Beispiel

Das Beispiel verwendet kanonische Symbole (`s<sourceID>`, `q<queryID>`), sodass es auch eine
gültige `emit`-Ausgabe ist. Quelle 7 ist SQL Server mit Tabelle `Invoice`; Quelle 9 ist
PostgreSQL mit Tabelle `Payment`. Die IDs sind illustrativ.

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;
QUERY q21 ID 21 ON s7 AS SELECT * FROM Invoice;
QUERY q22 ID 22 ON s9 AS SELECT * FROM Payment;
QUERY q23 ID 23 AS SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid FROM q21 LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;
ROOT q23;
```

Zur Lesbarkeit ist dies dasselbe Programm mit Zeilenumbrüchen; `emit` schreibt die
einzeilige kanonische Form von §6.1:

```
MADQL 1;
SOURCE s7 ID 7;
SOURCE s9 ID 9;

QUERY q21 ID 21 ON s7 AS
  SELECT * FROM Invoice;

QUERY q22 ID 22 ON s9 AS
  SELECT * FROM Payment;

QUERY q23 ID 23 AS
  SELECT q21.InvoiceId AS invoice_id, q22.Amount AS paid
  FROM q21
  LEFT JOIN q22 ON q21.InvoiceId = q22.InvoiceId;

ROOT q23;
```

`q21` und `q22` sind Blätter. `q23` ist zusammengesetzt: seine Eingaben sind die beiden
Abfragesymbole, seine Ausgaben sind die beiden benannten Spalten. `q21.InvoiceId` benennt die
Ausgabespalte des Blatts nach dem Namen des Schemafelds (der erzeugte Alias des Blatts ist
intern); `q22.Amount` ebenso. Wäre `q22` zusammengesetzt, wären seine Ausgaben seine
`outputKey`s.

Die Daten: Invoice-IDs 1, 2, 3; Payment-Zeilen `(1, 10)`, `(1, 15)`, `(3, 0)`. Das Ergebnis
ist der Beutel `(1, 10)`, `(1, 15)`, `(2, NULL)`, `(3, 0)`: beide Zahlungen überleben, die
unbezahlte Rechnung überlebt, und die Spalte `paid` ist auf der rechten Seite des Left Join
nullable. Dies ist das Abfrageergebnis vor Berichtsgruppierung, -sortierung oder -paginierung.

Die Laufzeitspalten der Blätter selbst werden von diesem Programm nicht spezifiziert:
`SELECT *` ist die layoutgetriebene Form von §2.2.1, nicht SQLs Alle-Spalten, und die
Laufzeitspalten sind die Felder, die der Bericht auswählt (§2.2). Das zusammengesetzte
Programm referenziert zwei davon, was sie im erzeugten `SELECT` jedes Blatts erforderlich
macht; die Blätter können für ihre eigenen Layouts immer noch mehr Felder projizieren.

### 3.2 Umfang von Kern 1

Im Umfang:

- Quellen, Abfrage-IDs und -Symbole, die Wurzel, Quellen versus zusammengesetzte Abfragen;
- physische Tabellen und berechnete Aliase in einem Blatt;
- Upstream-Abfrageeingaben in einer zusammengesetzten Abfrage;
- `INNER`-, `LEFT`-, `RIGHT`- und `FULL`-Joins mit einer Gleichheit;
- AND-verknüpfte Prädikate über Felder und String-/Zahlenwerte;
- Ausgabespalten der Komposition mit Namen und Reihenfolge;
- kanonisches Emit und gestagtes Apply gegen ein vorhandenes Dokument;
- Bewahrung von Layout, Gruppen, Quellen, Endpunkten, Zugangsdaten und Metadaten.

Außerhalb des Umfangs von Kern 1 und der Grund:

| Konstrukt | Status | Warum |
| --- | --- | --- |
| Eine Abfrage erstellen oder löschen | `E_REFERENCE` | Die Abfragemitgliedschaft gehört zur Basis; Zuweisung ist ein späteres Profil |
| Eine Blattprojektion oder ein Alias in Kern 1 | `E_UNREPRESENTABLE` | Der Blatt-Compiler hat keine gespeicherte Projektion zu beachten |
| Layoutunabhängige Blattprojektion | Außerhalb des Profils | Zielprofil; explizite geordnete Blattausgaben bleiben Entscheidung 1 |
| Ein freier Tabellenalias (`Invoice AS i`) | `E_UNREPRESENTABLE` | Aliase werden berechnet |
| `GROUP BY`, `ORDER BY`, Aggregation | `E_SYNTAX` | Gruppen besitzen Berichtsabschnitte; ein späteres Profil |
| `NATURAL`-, `CROSS`-, `EQUI`-Joins | `E_UNREPRESENTABLE` in einem Dokument; `E_SYNTAX` in einem Programm | Die Ein-Paar-Form des Generators passt nicht |
| `OR`, `IN`, `LIKE`, `BETWEEN`, Funktionen, Unterabfragen, `NOT` | `E_SYNTAX` | Nicht im Prädikatmodell darstellbar |
| `DISTINCT`, `LIMIT` | `E_SYNTAX` | Nicht gespeichert; die App besitzt ihr Ergebnislimit |
| Endpunkte, Zugangsdaten, Verbindungsstrings | n/a | CLI- und Dokumentzustand |
| Layout, Abschnitte, Elemente | n/a | CLI-Spezifikation §7 |

---

## 4. Konkrete Syntax

EBNF-Konvention: zitierte Terminals; Komma für Sequenz; `|` für Auswahl; `{}` null oder mehr;
`[]` optional. Das Startsymbol verbraucht die gesamte Eingabe. Die lexikalischen Tokens unten
sind atomar.

```ebnf
program    = "MADQL", version, ";", {source}, query, {query}, "ROOT", symbol, ";" ;
source     = "SOURCE", symbol, "ID", positive, ";" ;
query      = "QUERY", symbol, "ID", positive, ["ON", symbol], "AS", select, ";" ;
select     = "SELECT", projection, "FROM", input, {join}, [where] ;
projection = "*" | output, {",", output} ;
output     = field, "AS", name ;
input      = (tableName | symbol), ["AS", name] ;
join       = joinType, "JOIN", input, "ON", field, "=", field ;
joinType   = "INNER" | "LEFT" ["OUTER"] | "RIGHT" ["OUTER"] | "FULL" ["OUTER"] ;
where      = "WHERE", predicate, {"AND", predicate} ;
predicate  = field, operator, (field | literal) ;
field      = name, ".", name ;
operator   = "=" | "<>" | ">" | ">=" | "<" | "<=" ;
literal    = string | number ;
name       = bare | quoted ;
tableName  = name ;
symbol     = name ;
version    = "1" ;
positive   = decimal, 1..9223372036854775807, no leading zero ;
```

Lexikalische Regeln:

- UTF-8, kein BOM. Zwischen Tokens: Leerzeichen, Tabulator, CR, LF und ein Zeilenkommentar von
  `--` bis zum Zeilen- oder Dateiende.
- Scannen Sie maximale Tokens. Benachbarte Wort- oder Zahlentokens brauchen ein Trennzeichen.
- `bare` passt auf `[A-Za-z_][A-Za-z_0-9]*`. Schlüsselwörter sind ASCII, ohne Rücksicht auf
  Groß-/Kleinschreibung und reserviert: `MADQL`, `SOURCE`, `QUERY`, `ID`, `ON`, `AS`,
  `SELECT`, `FROM`, `INNER`, `LEFT`, `RIGHT`, `FULL`, `JOIN`, `WHERE`, `AND`, `ROOT`.
- `quoted` ist ein doppelt zitiertes Name; ein verdoppeltes Anführungszeichen kodiert ein
  Anführungszeichen. Der dekodierte Name muss nicht leer sein und darf kein NUL, CR oder LF
  enthalten. Bare und zitierte Namen bezeichnen die exakte dekodierte Sequenz von
  Unicode-Skalarwerten; der Vergleich ist case-sensitiv, ohne Normalisierung.
- `string` ist einfach zitiert; ein verdoppeltes einfaches Anführungszeichen kodiert ein
  Anführungszeichen. Der dekodierte Wert darf jedes Skalar außer NUL enthalten. `number` ist
  ein optionales `-` und ASCII-Ziffern, ohne Exponent und ohne führende Null, es sei denn, der
  Wert ist genau `0`.
- Eine Version außer `1` ist `E_VERSION`.
- Das Eingabeende innerhalb eines zitierten Namens oder Strings ist `E_SYNTAX`.
- Ein Name, der ein bares Schlüsselwort ist, muss zitiert werden.

Die Grammatik hat bewusst eine `projection`-Produktion für beide Abfragearten, aber die
Semantik unterscheidet sich (§5.3): `*` ist nur in einem Blatt legal; eine Ausgabeliste ist nur
in einer zusammengesetzten Abfrage legal. Das falsche zu schreiben ist
`E_UNREPRESENTABLE`, kein Parsefehler, weil der Text wohlgeformt ist und das Dokumentmodell es
ist, was ihn zurückweist.

Ein `input` ist ein physischer Tabellenname, wenn die Abfrage `ON <source>` deklariert; es ist
ein Abfragesymbol, wenn sie es nicht tut. Die beiden Namensräume überlappen sich innerhalb
einer Abfrage nicht.

Ein optionales `AS <name>` an einer Eingabe MUSS dem berechneten Alias der Eingabe entsprechen
(§2.3). `emit` lässt es weg, wenn es den Tabellennamen wiederholen würde. Ein anderer Alias ist
`E_UNREPRESENTABLE`.

---

## 5. Statische Semantik

### 5.1 Namensräume und Identität

1. Ein Quellensymbol und ein Abfragesymbol sind programmlokal. Jedes deklariert genau einmal.
   Quellensymbole und Abfragesymbole sind getrennte Namensräume; eine Quelle und eine Abfrage
   dürfen einen Namen teilen. Die kanonischen Symbole sind `s<decimal source id>` und
   `q<decimal query id>`.
2. Eine Quellen-`ID` ist eine vorhandene `RptqDatabase.identifier` in der Basis. Eine
   Abfrage-`ID` ist eine vorhandene `RptqQuery.identifier`. Eine Deklaration, deren ID nicht
   existiert oder deren ID zur falschen Art gehört, ist `E_REFERENCE`.
3. Ein Programm MUSS jede Abfrage in der Basis genau einmal deklarieren, mit derselben ID und
   derselben Wurzel. Fehlende, zusätzliche, doppelte oder umnummerierte Abfragen sind
   `E_REFERENCE`. Dies ist die Mitgliedschaftsregel. Sie ist es, die eine gezielte Bearbeitung
   unabhängige Knoten bewahren lässt.
4. Eine Quelle darf deklariert und von mehreren Blättern verwendet werden. Eine Quelle in der
   Basis, die kein Blatt verwendet, wird nicht deklariert und bleibt erhalten.
5. Ein Symbol ist kein Dokumentname. `QUERY q21` zu deklarieren liest oder schreibt
   `RptqQuery.name` nicht; es ist keine Umbenennung. Der Anzeigename einer Abfrage ist
   Dokumentmetadaten.

### 5.2 Eingaben und Aliase

1. In einem Blatt ist jede Eingabe eine physische Tabelle der deklarierten Quelle der Abfrage,
   gegen das erfasste Schema dieser Quelle aufgelöst. Der Tabellenname MUSS der erfassten
   Schreibweise entsprechen; ein zitierter Name wird exakt verglichen. Es gibt keine Katalog-
   oder Schemaqualifikation in Kern 1: ein Name mit einem Punkt ist ein Tabellenname, zitiert.
2. In einer zusammengesetzten Abfrage ist jede Eingabe ein Abfragesymbol, und diese Abfrage
   MUSS existieren, DARF nicht die Abfrage selbst sein und DARF keinen Zyklus erzeugen. Eine
   Blatteingabe und eine Abfrageeingabe können nicht ein `FROM` teilen.
3. Ein Eingabealias MUSS der berechnete Alias sein: der Tabellenname für die erste Kopie, der
   Name plus ein dezimaler Drop-Index für spätere Kopien, oder das Kindabfragesymbol für eine
   zusammengesetzte Eingabe. Ein Alias, der umbenennt, ist `E_UNREPRESENTABLE`.
4. Ein Relationsalias ist innerhalb eines `FROM` eindeutig. Zwei Kopien einer Tabelle verwenden
   zwei verschiedene berechnete Aliase.
5. Jede Feldreferenz ist durch einen Eingabealias qualifiziert. Eine Referenz auf einen Alias,
   der nicht im `FROM` ist, ist `E_REFERENCE`; ein Feld, das nicht im Schema dieser Eingabe ist,
   ist `E_FIELD`.

### 5.3 Projektion

1. Die Projektion eines Blatts MUSS `*` sein. Sie deklariert, dass das Blatt keine gespeicherte
   Projektion hat; die Laufzeitspalten folgen §2.2. Jede explizite Ausgabeliste in einem Blatt
   ist `E_UNREPRESENTABLE`.
2. Die Projektion einer zusammengesetzten Abfrage MUSS eine nicht leere Ausgabeliste sein.
   Jede Ausgabe ist `<input>.<field> AS <key>`:
   - `<input>` ist ein Eingabealias im `FROM`;
   - `<field>` ist ein Feld des Ausgabeschemas dieser Eingabe — ein Schemafeldname eines
     Blatt-Kindes oder ein `outputKey` eines zusammengesetzten Kindes;
   - `<key>` ist nicht leer und eindeutig über die Liste; ein Duplikat ist `E_DUPLICATE`.
3. Die Ausgabereihenfolge ist die geschriebene Reihenfolge, und sie wird zum
   `outputKey`/`outputIndex`-Paar an den entsprechenden `RptqQueryField`-Zeilen. Ein Feld, das
   nur in einem Join oder Prädikat verwendet wird, ist keine Ausgabe; es bleibt in der Abfrage
   als Nicht-Ausgabefeld.
4. Eine zusammengesetzte Abfrage MUSS mindestens eine Ausgabe haben. Eine zusammengesetzte
   Abfrage mit null Ausgaben hat in Kern 1 keine darstellbaren Ergebnisspalten; sie ist
   `E_UNREPRESENTABLE`, keine leere Liste.

### 5.4 Joins

1. Ein Join hat genau eine Gleichheit, `left = right`. Jede Seite ist ein Feld. Genau eine
   Seite gehört zur neu eingeführten Eingabe; die andere gehört zur akkumulierten linken Seite.
   Der Join wird von links nach rechts ausgewertet.
2. Der Join-Typ ist einer von `INNER`, `LEFT`, `RIGHT`, `FULL`. `OUTER` wird als optionales
   Wort nach `LEFT`, `RIGHT` oder `FULL` akzeptiert; `emit` lässt es weg. Ein Typ außerhalb
   dieser Menge ist `E_SYNTAX` in einem Programm und `E_UNREPRESENTABLE` in einem Dokument.
3. Der Join-Graph MUSS azyklisch sein. Eine Rückkante ist `E_CYCLE`, und die Diagnose
   identifiziert ein Mitglied des Zyklus.
4. Jede Eingabe ist durch die `FROM`/Join-Kette konstruktionsbedingt verbunden; die Grammatik
   hat keinen Komma-Join, und ein Cross Join ist nicht in Kern 1.

### 5.5 Prädikate

1. Jedes Prädikat ist `field operator (field | literal)`. Ein Feldoperand wird wie ein
   Projektionsfeld aufgelöst. Ein Literal ist ein String oder eine Zahl; seine gespeicherte
   Form ist der dekodierte String.
2. Ein Prädikat auf ein Feld einer Eingabe, die nicht im `FROM` ist, ist `E_REFERENCE`. Ein
   Vergleich, dessen Operanden nicht getreu verglichen werden können, ist `E_TYPE`; Kern 1
   definiert keine treiberübergreifenden Koerzitionen jenseits des eigenen Vergleichs des
   Blatttreibers und der SQLite-Materialisierungsregeln der zusammengesetzten Abfrage.
3. Prädikate werden in geschriebener Reihenfolge AND-verknüpft. Doppelte Prädikate sind kein
   Fehler; sie sind redundant, nicht falsch.
4. Ein Literal `NULL` ist nicht in Kern 1. Ein Vergleich mit SQL NULL hat kein darstellbares
   Prädikat; verwenden Sie einen Feldvergleich oder lassen Sie den Filter weg.

### 5.6 Wurzel und Erreichbarkeit

1. Genau ein `ROOT <query symbol>;` ist erforderlich. Das Symbol MUSS eine deklarierte Abfrage
   benennen.
2. In einer Komposition MUSS die Wurzel-ID der gespeicherten Wurzel-ID der Basis entsprechen;
   eine andere Wurzel ist `E_ROOT`. In einem gewöhnlichen Bericht gibt es keine gespeicherte
   `RptqDocument.rootQuery`: seine einzige Standardabfrage ist die Wurzel des Berichts für das
   Programm. `emit` benennt diese Abfrage, und `apply` bewahrt den wurzellosen
   Speicherzustand; eine Wurzelzeile in einem gewöhnlichen Bericht zu erzeugen ist `E_ROOT`,
   kein Kompatibilitätsfix.
3. Eine Abfrage, die nicht upstream der Wurzel ist, ist weiterhin legal: eine Komposition darf
   einen Blattbericht enthalten, den die Wurzel nicht verbraucht, und dieser Bericht ist
   unabhängig sichtbar (§2.6). Das Programm deklariert ihn wie jede andere Abfrage.
4. Der Graph MUSS azyklisch sein. Eine Abfrage darf mehrere Verbraucher speisen. Ein Verbraucher
   darf mehrere Eingaben verbrauchen.

### 5.7 Offline- und gebundene Prüfungen

1. Grammatik, Symbolnamensräume, doppelte Deklarationen, Eindeutigkeit von Ausgabenamen,
   Alias-Syntax und der Abhängigkeitsgraph sind ohne Dokument prüfbar (`check PROGRAM`).
2. Berechnete-Alias-Abgleich, Quellenschema-Auflösung, Existenz von Quellen-/Abfrage-IDs,
   Mitgliedschaft, Wurzelidentität, Blattdarstellbarkeit, Existenz von Ausgabefeldern und
   Bewahrung von Layout-/Gruppen-/Elternbindungen brauchen die Basis (`check --against BASE`
   und `apply`).
3. Keiner der Modi verbindet sich mit einer Quelle. Physische Feldprüfungen verwenden das
   erfasste Schema, nicht den laufenden Server. Ein `check PROGRAM` ohne Basis meldet
   `documentChecks: "pending"`.
4. `apply` führt dieselben Prüfungen aus wie das gebundene `check`; es gibt keinen separaten
   „force“-Modus in Kern 1.

---

## 6. Serialisierung, Apply und Bewahrung

### 6.1 Kanonischer Text

`emit BASE` schreibt ein UTF-8-Programm, zuerst `MADQL 1;`, ein abschließendes LF und kein
BOM. Es schreibt:

1. Quellendeklarationen in aufsteigender Quellen-ID;
2. Abfragedefinitionen in aufsteigender Abfrage-ID;
3. `ROOT q<id>;`.

Formatierungsregeln:

- Schlüsselwörter in Großbuchstaben; ein ASCII-Leerzeichen zwischen Tokens; ein Komma gefolgt
  von einem Leerzeichen; kein Padding um `.`; keine Tabulatoren; eine Deklaration pro Zeile.
- Kanonische Symbole sind `s<sourceID>` und `q<queryID>`, immer bar.
- Ein Tabellen-, Feld- oder Ausgabenname ist bar, wenn er auf `[A-Za-z_][A-Za-z_0-9]*` passt
  und kein Schlüsselwort ist; andernfalls ist er doppelt zitiert mit verdoppelten
  Anführungszeichen.
- Ein Prädikatwert ist immer ein einfach zitierter String, selbst wenn er numerisch aussieht.
  Dies ist die speicherbare Form; ein Programm darf eine Zahl schreiben, und `apply` speichert
  ihren Dezimaltext.
- Ein Blatt ist `SELECT * FROM <table> [AS <computed alias>] ...`; das `AS` wird weggelassen,
  wenn der Alias dem Tabellennamen entspricht.
- Eine zusammengesetzte Eingabe ist `FROM q<childID>`; ein Feld ist `q<childID>.<name>`.
- Ein Join ist `LEFT JOIN <input> ON <left> = <right>`. `INNER` wird für einen Inner Join
  geschrieben; `OUTER` wird weggelassen.
- Eine `WHERE`-Klausel ist `WHERE <predicate> AND <predicate> ...` in gespeicherter Reihenfolge.
- Kommentare werden bei der Eingabe ignoriert und nie ausgegeben.
- `emit` scheitert mit `E_UNREPRESENTABLE` und schreibt keinen Teiltext, wenn eine Abfrage
  nicht dargestellt werden kann.

Emission gefolgt von `apply` MUSS die Abfrage-IDs, Tabellenaliase und Drop-Indizes,
Verknüpfungstypen und Feldpaare, Prädikate und ihre gespeicherten Werte, Ausgabeschlüssel und
-reihenfolge, die Wurzel-ID und jede Abfrage, die nicht upstream der Wurzel ist, reproduzieren.
Ein erfolgreich angewendetes Programm erneut zu emittieren MUSS byte-identisch sein.

### 6.2 Apply ist eine gestagte Dokumentbearbeitung

`apply PROGRAM --against BASE --out NEW`:

1. Parst und prüft das Programm und prüft es dann gegen `BASE` (§5.7).
2. Kopiert `BASE` in ein Staging-Verzeichnis auf dem Dateisystem des Ziels.
3. Wendet die Graphbearbeitung auf den gestagten Speicher an, mit denselben Fabriken, die der
   Abfragedesigner und `serve` verwenden (`newQueryTableForSchemaTable:`,
   `newQueryLinksWithLeftField:`, `newQueryPredicateFactory…`, die Gruppen- und
   Ausgabehelfer). Es verwendet nicht die Löschen-und-Neu-Erzeugen-Ersetzung des
   SQL-Eingabe-Compilers.
4. Speichert, öffnet das gestagte Dokument erneut und prüft die IDs, Kanten, Ausgaben und
   überlebenden Bindungen.
5. Veröffentlicht `NEW` mit einer atomaren Umbenennung ohne Ersetzen; bei jedem Fehler bleibt
   `NEW` unberührt.

Der Kommandovertrag, das Staging und die Exit-Codes stehen in [`cli-spec.md`](cli-spec.html)
§5.4. `apply` aktualisiert nicht. Ein neuer Pfad hat keinen Cache und keine
Zugangsdatenbindung.

### 6.3 Bewahrung

Apply MUSS bewahren, byte-für-byte, wo das Format es erlaubt:

- die Layoutabschnitte, Zeilen, Elemente, Typografie, Geometrie und Feldbindungen jeder Abfrage;
- jede `RptqQueryGroup` und ihre Gruppenkopf-/Fußzeilenabschnitte;
- die `RptqDatabase`- und `RptqDatabaseCredentals`-Zeilen, Endpunkte, Treiber-ID und den
  Benutzernamenhinweis jeder Quelle;
- die Dokumentzeile, Papiergröße, Metadaten-Plist, Miniaturansicht und den Datensatz der
  erforderlichen Fähigkeiten;
- das `sqlSourceText` jeder Abfrage, wenn das Programm den Graphen dieser Abfrage nicht ändert;
- jede Abfrage, die nicht upstream der Wurzel ist.

Feldidentität ist `(query, query table, schema field)`. Eine Bearbeitung, die eine Tabelle und
ein Feld behält, behält die `RptqQueryField`-Zeile, sodass `referencesQueryField` eines
Layoutelements gültig bleibt. Eine zusammengesetzte Ausgabe, die ihren Schlüssel und ihr Feld
behält, behält ihre Ausgabezeile; eine umbenannte Ausgabe ändert den Schlüssel an derselben
Feldzeile, und ein Elternteil, der das geteilte Schemafeld auflöst, folgt dem neuen Schlüssel.
Die Ausgabe selbst zu entfernen ist anders: ein Verbraucher, der diese Spalte brauchte, hat sie
nicht mehr.

Apply MUSS die ganze Bearbeitung mit `E_BINDING` verweigern, wenn sie eine beibehaltene
Referenz verwaisen würde:

- das `referencesQueryField` eines Layoutelements, dessen Tabelle oder Feld entfernt würde;
- das Feld einer Gruppe oder ihre Abschnitte;
- die Referenz eines zusammengesetzten Elternteils auf ein Kindfeld, das nicht mehr eine
  Ausgabe wäre;
- eine Ausgabe, die ein Layoutelement am selben Knoten anzeigt, wenn die Ausgabe entfernt wird.

Nichts wird teilweise geschrieben: die Basis und das Ziel bleiben unverändert.

`sqlSourceText` ist Herkunft, nicht Semantik. Eine SQL-Eingabe-Abfrage emittiert aus ihrem
kompilierten Graphen; der eingegebene Text ist nicht Teil des Programms. Kern 1 SOLLTE
`sqlSourceText` bei einer Abfrage löschen, deren Graphen das Programm ändert, und MUSS es bei
einer Abfrage bewahren, die das Programm nicht ändert; das Apply-Ergebnis MUSS berichten, was
geschah. Entscheidung 5 in §8 hält die Alternative fest (den veralteten Text belassen und als
veraltet markieren) und die Empfehlung.

### 6.4 Was nicht darstellbar ist

Ein Dokumentzustand, den Kern 1 nicht reproduzieren kann, ist `E_UNREPRESENTABLE` bei `emit`.
Er DARF nicht still verworfen oder angenähert werden:

- eine Abfrage mit sowohl einer Quelldatenbank als auch einer Upstream-Eingabe oder mit keinem
  von beidem;
- eine Abfrage, deren Join-Typ `EQUI`, `NATURAL` oder `CROSS` ist;
- eine Abfrage mit einer Feldreferenz, die nicht genau zu einem Schemafeld auflöst;
- eine zusammengesetzte Abfrage mit einem doppelten oder leeren `outputKey` oder einer nicht
  zusammenhängenden Ausgabereihenfolge, die nicht rekonstruiert werden kann;
- eine Abfrage, deren `override` oder `overrideText` von einem künftigen Compiler gelesen wird
  (heute nicht; heute wird es als Metadaten bewahrt);
- ein Dokument, dessen Speicherrevision neuer ist als die Engine lesen kann, was früher als
  Container-/Dokumentfehler scheitert.

Nativer SQL-Eingabetext und berichtsabhängige Projektion sind **nicht** nicht darstellbar. Sie
sind Herkunft bzw. Layout; der kompilierte Graph ist es, was MADQL liest, und das Layout wird
bewahrt. Dies korrigiert L08 des ursprünglichen Entwurfs und seine „native SQL entry“-Regel.

### 6.5 Ausgearbeitete Bearbeitungen gegen ein zusammengesetztes Dokument

Nehmen Sie das Beispiel aus §3.1: die Blätter `q21` und `q22`, die zusammengesetzte Wurzel
`q23` und ein Layout an jedem Knoten. `emit` schreibt den Graphen, nicht das Layout.

**Den emittierten Text unverändert anwenden.** Es ist ein No-op: dieselben Abfrage-IDs,
Tabellen, Verknüpfungen, Prädikate, Ausgabeschlüssel und -reihenfolge und dieselbe Wurzel;
Layouts, Gruppen, Quellen, Endpunkte, Zugangsdaten, Papier und Metadaten sind unberührt;
`sqlSourceText` bleibt erhalten, weil sich kein Graph geändert hat. Es läuft keine
Aktualisierung, also wird kein Cache veröffentlicht.

**Ein Prädikat bearbeiten.** Ändern Sie das `WHERE Customer.City = 'London'` von `q21` zu
`'Paris'`. Die Abfrage wird durch die ID 21 identifiziert; der Prädikatoperand durch seinen
Eingabealias und sein Feld. Prädikate und Verknüpfungen werden für die bearbeitete Abfrage
vollständig ersetzt; Tabellen, Felder, Ausgabeschlüssel und -reihenfolge, Layoutbindungen,
Gruppen und Quellen überleben. `sqlSourceText` für `q21` wird gelöscht, weil sich sein Graph
geändert hat, und das Apply-Ergebnis berichtet es. Der Cache bleibt die vorherige Generation
bis zu einer Aktualisierung; ein an einen neuen Pfad geschriebenes Dokument hat keinen Cache.

**Eine nachgelagert verwendete Ausgabe entfernen oder umbenennen.** Eine Kindausgabe zu
entfernen, die ein zusammengesetztes Elternteil verbraucht — zum Beispiel den Kundenschlüssel,
auf den `q23` verknüpft —, während das Elternteil darauf verweist, ist `E_BINDING`; nichts
wird geschrieben. Sie umzubenennen behält die Feldzeile und jede Layoutbindung, ändert aber
den öffentlichen Schlüssel; ein Elternteil, der weiterhin auf den alten Schlüssel verweist,
ist `E_BINDING`, es sei denn, dasselbe Programm aktualisiert das Elternteil. Eine Ausgabe zu
entfernen, die niemand verwendet, ist erlaubt; das Feld kann privat bleiben, das öffentliche
Schema schrumpft, und ein externer Verbraucher, der die alte Spalte las, bricht auf eine Weise,
die MAD nicht sehen kann. Deshalb ist das Entfernen explizit und das Apply-Ergebnis benennt
die Änderung am öffentlichen Schema.

**Mehrdeutigkeitsregeln.** Eine Abfrage wird durch `RptqQuery.identifier` identifiziert, nie
durch den Anzeigenamen. Ein Feld wird durch seine Abfragetabelle (Alias und Drop-Index) und
sein Schemafeld identifiziert; ein Name, der zu zwei Kopien auflöst, ist `E_REFERENCE`, und
ein doppelter Ausgabeschlüssel ist `E_DUPLICATE`. Prädikate und Verknüpfungen werden pro
bearbeiteter Abfrage vollständig ersetzt, sodass doppelte `(left, operator, value)`-Tripel
nicht miteinander verwechselt werden können; keines davon wird von einem Layout referenziert.
Ein geänderter Ausgabeschlüssel am selben Feld ist eine Umbenennung; ein geändertes Feld mit
demselben Schlüssel ist eine Ersetzung; wenn eine nachgelagerte Referenz nicht klassifiziert
werden kann, ist die Bearbeitung `E_BINDING`.

Das Entfernen einer Tabelle entfernt auch ihre Links und Prädikate; wenn ein beibehaltenes Layout, eine Gruppe, eine Elternausgabe oder ein Elternlink eines ihrer Felder referenziert, ist die Bearbeitung `E_BINDING`. Eine Verknüpfung ist keine benannte Referenz für sich, daher kann ein konsistentes Programm sie ersetzen; sie wird nie allein durch den Namen bewahrt.

**Was die Sprache nicht ausdrücken kann und bewahren muss.** Layoutgeometrie, Inhalt,
Typografie, Abschnittszeilen, Gruppenabschnitte, Verbindungsfelder, Zugangsdaten, Papier und
Dokumentmetadaten stehen nicht im Programm. Apply bewahrt sie. Einen Quellenendpunkt oder ein
Zugangsdatum zu ändern ist eine CLI-/Laufzeitoperation, keine MADQL-Bearbeitung; eine
Quellen-ID im Programm zu ändern ist eine `E_REFERENCE`.

**Bearbeiten ist nicht Rekonstruieren.** Kern 1 bearbeitet ein vorhandenes `.mad`. Das
Programm verlässt sich auf die Abfrage-IDs, erfassten Schemata, Quellen, Layouts, Gruppen und
Metadaten der Basis. Ein Dokument allein aus MADQL-Text zu rekonstruieren bräuchte außerdem
Dokumenterstellung, Quellendefinitionen und Zugangsdaten, Schemaerfassung, Erstellung von
Abfrage/Layout/Gruppe/Abschnitt, ID-Zuweisung und Layout-Austausch. MADQL liefert das nicht;
die Erstellungs-, Zugangsdaten- und Layout-Oberflächen der CLI tun es. Diese Lücke ist die
Antwort auf „was mehr bräuchte MAD, bevor man aus einem leeren Verzeichnis verfassen kann“.

---

## 7. Abnahmekorpus

Die IDs unten sind stabile Testnamen. Jede Zeile nennt eine Mutation oder ein Fixture und das
beobachtbare Ergebnis. `L01`–`L12` überarbeiten den ursprünglichen Korpus; `L13`–`L23` fügen die
Fälle hinzu, die die Durchsicht als fehlend erkannte.

**Grundlage.** Die L-Zeilen sind vorgeschlagene Abnahmetests; L12, L16–L18 und L21–L22
prüfen außerdem Verhalten, das bestehende Tests festnageln. Die C-Zeilen sagen ausdrücklich,
ob das erwartete Verhalten aktuell oder vorgeschlagen ist. Vorhandene Belege:

| Bestehender Test | Was er festnagelt |
| --- | --- |
| `MADQuerySelectExpressionTests.m` | Elemente, Aggregate, Barcodes, Verknüpfungen und Gruppen machen Felder aktiv; ein nicht referenziertes Feld nicht |
| `MADQueryFullTests.m` | Aktiv- versus Alle-Felder-SQL; erzeugte Alias-Reihenfolge; der Vertrag zur leeren aktiven Abfrage (Code 5774) |
| `RptqStoreContextTests.m` | `outputKey`/`outputIndex` und Neubindung durch eine verschachtelte Komposition |
| `MADReportExporterTests.m` | Knotenprojektionen, schmale Projektionen und die veröffentlichten Spalten |

| ID | Mutation oder Fixture | Beobachtbares Ergebnis |
| --- | --- | --- |
| L01 | Das Beispiel aus §3.1 über den Zeilen aus §3.1 | Geordnetes Schema `invoice_id, paid` und der Vier-Zeilen-Beutel `(1,10) (1,15) (2,NULL) (3,0)` |
| L02 | `q23` vor `q21`/`q22` deklarieren | Derselbe Graph und dasselbe Ergebnis; Vorwärtsreferenzen sind legal |
| L03 | Ein Programm, das eine vierte Abfrage hinzufügt, die `q23` und `q22` verbraucht, und sie als Wurzel setzt | `E_REFERENCE` unter Kern 1 (Mitgliedschaft gehört zur Basis); derselbe Fall ist der erste Test des Erstellungsprofils in §8 |
| L04 | Ein zusammengesetztes `FROM` auf ein nicht deklariertes Abfragesymbol ändern | `E_REFERENCE` an dieser Eingabe |
| L05 | Eine Rückkante einführen | `E_CYCLE`; die Diagnose identifiziert ein Zyklusmitglied |
| L06 | Einen Ausgabeschlüssel, eine Abfrage-ID oder ein Abfragesymbol duplizieren | `E_DUPLICATE` an der zweiten Definition |
| L07 | Ein projiziertes Quellenfeld falsch schreiben | `E_FIELD` mit der Abfrage und der Feldposition |
| L08 | Ein Dokument emittieren, dessen Abfrage über SQL-Eingabe gebaut wurde | Emittiert aus dem kompilierten Graphen; die `sqlSourceText`-Politik von §6.3 wird geprüft; kein `E_UNREPRESENTABLE` allein wegen der Herkunft |
| L09 | Emit/apply/emit eines darstellbaren Graphen mit einem Layout an jedem Knoten | Identische kanonische Bytes; jedes Layout, jede Feldbindung und jede Gruppe unverändert |
| L10 | Eine Ausgabe entfernen, die ein Elternteil oder ein Layout am selben Knoten noch verwendet | `E_BINDING`; Basis und Ziel unverändert |
| L11 | Quellenfelder mit den Namen `Order`, `a.b` und `a"b` | Zitierte Namen überleben den Round Trip |
| L12 | Eine einzelne SQLite-Quelle, ein Blatt, keine Joins, keine gespeicherte Wurzelzeile | `emit` benennt die Standardabfrage als `ROOT`; apply bewahrt den gewöhnlichen (wurzellosen) Bericht und sein Layout |
| L13 | `SELECT i.Id AS x` an einem Blatt | `E_UNREPRESENTABLE`; ein Blatt hat keine Projektion |
| L14 | `FROM Invoice AS i` (ein freier Alias) | `E_UNREPRESENTABLE`; Aliase werden berechnet |
| L15 | Ein Prädikat `WHERE Invoice.City = 'London'` und ein Wert, der ein Anführungszeichen enthält | Der Round Trip bewahrt Operator und dekodierten Wert byte-für-byte |
| L16 | Ein Dokument mit einer `CROSS`-, `NATURAL`- oder `EQUI`-Verknüpfung | `emit` gibt `E_UNREPRESENTABLE`; ein Programm, das eine schreibt, gibt `E_SYNTAX` |
| L17 | Ein gruppierter Bericht emittiert ohne `GROUP BY`; apply lässt seine Gruppenabschnitte unverändert; das Gruppenfeld entfernen | Kanonischer Text lässt die Gruppe weg; die Abschnitte überleben; das Entfernen ist `E_BINDING` |
| L18 | Eine Abfragebearbeitung anwenden und erneut öffnen | `document-info` zeigt denselben Treiber, Endpunkt und Benutzernamenhinweis; kein Geheimnis erscheint irgendwo im Dokument |
| L19 | Die Wurzel-ID ändern | `E_ROOT`; nichts wird geschrieben |
| L20 | Eine Basisabfrage weglassen, eine neue Abfrage hinzufügen oder eine umnummerieren | `E_REFERENCE`; die Mitgliedschaft ist exakt |
| L21 | Ein Nicht-Wurzel-Blatt, das die Wurzel nicht verbraucht | Legal; emit deklariert es, apply bewahrt es und sein Layout |
| L22 | Ein Blatt ohne aktive Felder unter dem Anfangsprofil | `emit` schreibt `SELECT *`; die Aktualisierung scheitert mit „Empty query while using only active fields“; es werden keine Spalten erfunden |
| L23 | Ein Blatt des Zielprofils mit expliziten geordneten Ausgaben | Kern 1 weist es als außerhalb des Profils zurück; es ist der erste Test, wenn Entscheidung 1 den Modus mit expliziter Projektion wählt |

Das Blattbeispiel aus §2.2.2, als Fälle mit einer aktuellen/vorgeschlagenen Grundlage:

| ID | Mutation oder Fixture | Grundlage | Beobachtbares Ergebnis |
| --- | --- | --- | --- |
| C01 | Layout zeigt `CompanyName`, gruppiert nach `City`, Elternteil verknüpft `CustomerID` | Aktuell | Effektive Spalten `Customer0.City`, `Customer0.CompanyName`, `Customer0.CustomerID`, in dieser Reihenfolge; das Elternteil liest `CustomerID` |
| C02 | C01 plus ein `Phone`-Datenlabel | Aktuell für Legacy; vorgeschlagen für das Ziel | Legacy fügt `Customer0.Phone` hinzu; die öffentlichen Zielausgaben sind unverändert und `Phone` ist privat |
| C03 | C01 ohne das `CompanyName`-Label, mit und ohne Elternanforderung | Aktuell | Ohne Elternanforderung fehlt `CompanyName`; mit ihr bleibt es |
| C04 | C01 ganz ohne Layout | Aktuell | `City` (Gruppe) und `CustomerID` (Elternteil) bleiben; `CompanyName` fehlt |
| C05 | Kein Layout, keine Gruppe, keine Verknüpfung, keine Elternanforderung | Aktuell | Aktivfeld-SQL ist leer; die Aktualisierung scheitert mit Code 5774; `describe` listet weiterhin jedes Feld auf, und die Alle-Felder-Vorschau von `serve` ist nicht das Ergebnis |
| C06 | Explizite Blattausgaben `customer_id`, `company_name`, `city`; privates `Phone` | Vorgeschlagen | Öffentliche Spalten in `outputIndex`-Reihenfolge; `Phone` ist für ein Elternteil nicht adressierbar; `describe` und `node-result` melden nur Ausgaben |
| C07 | Verschachtelt: L gibt `customer_id`/`company_name`/`city` aus; P verknüpft `customer_id` und gibt `customer_name`/`city` aus; R verbraucht P | Vorgeschlagen | P sieht nur Ls Ausgaben; R sieht nur Ps Ausgaben; ein privates Layoutfeld an L hinzuzufügen oder zu entfernen ändert keines von beiden |
| C08 | Ls `company_name`-Ausgabe entfernen, während P sie ausgibt | Vorgeschlagen | `E_BINDING`; nichts wird geschrieben |
| C09 | Ls `company_name` zu `name` umbenennen, während P noch auf `company_name` verweist | Vorgeschlagen | `E_BINDING`; wenn dasselbe Programm P aktualisiert, überleben Feldidentität und Layout und der öffentliche Schlüssel ändert sich |
| C10 | Nur ein Prädikat bearbeiten | Vorgeschlagen | Layout, Gruppen, Quellen und Ausgaben überleben; `sqlSourceText` für diese Abfrage wird gelöscht; der Cache ist bis zur Aktualisierung unverändert |
| C11 | Unverändert emittieren und anwenden | Vorgeschlagen | No-op; erneut emittierte Bytes sind identisch; Layout, Gruppen, Quellen und Metadaten sind unverändert |
| C12 | Doppelte Tabellenkopien mit demselben Schemafeld; doppelte Ausgabeschlüssel | Aktuell für die Mehrdeutigkeit; vorgeschlagen für die Diagnosen | Eine Anforderung per Schemafeld-ID kann beide Kopien auswählen; eine unqualifizierte Programreferenz ist `E_REFERENCE`; doppelte Ausgabeschlüssel sind `E_DUPLICATE` |
| C13 | Dasselbe `SELECT *`-Blattprogramm gegen zwei verschiedene Layouts | Aktuell | Die beiden `node-result`-Schemata unterscheiden sich; der Aufrufer muss `node-result` oder einen Knotenexport lesen, nicht den Programmtext oder `describe` |

Der Korpus läuft auf derselben Engine-Revision unter Linux, Windows, nativem macOS und der
iOS-Aktion, wenn sie existiert. Ein Build, der nur parst, ist nicht konform: er muss anwenden,
speichern, erneut öffnen und das Layout bewahren (§6.3). Die Plattformmatrix und die Prüfungen
der installierten Binärdatei stehen in [`cli-spec.md`](cli-spec.html) §8.3.

---

## 8. Entscheidungen, bevor die Sprache 1.0 genannt wird

Dies sind echte Produktentscheidungen, nicht Formulierungen. Jede nennt die Alternativen und
eine Empfehlung; der Maintainer entscheidet. Die Entscheidungen, von denen eine
1.0-Implementierung am direktesten abhängt:

| Entscheidung | Empfohlene Richtung | Warum sie wichtig ist | Hängt ab von |
| --- | --- | --- | --- |
| 1. Blattprojektion | Layoutgetrieben für 1.0; explizite geordnete Ausgaben für das Zielprofil | Es ist der Unterschied zwischen einem dokumentabhängigen Ergebnis und einem stabilen öffentlichen Schema | Blatt-Compiler, Eltern-Resolver, `describe`/`node-result`, Korpus |
| 2. Erstellung und IDs | Separates Erstellungsprofil | Erforderlich, bevor ein Autor aus einem leeren Verzeichnis arbeiten kann | Speichereinfügung/ID-Zuweisung, Standardlayout für neue Knoten |
| 3. Gruppierung | Späteres Profil | Bestehende Gruppen müssen irgendwann ausdrückbar bleiben | Abschnitterstellung/-entfernung ohne verwaisste Elemente |
| 5. SQL-Eingabe-Herkunft | `sqlSourceText` löschen, wenn sich der Graph ändert | Hält „As entered“ ehrlich | Apply-Differ, Editor-UI |
| 11. Oberfläche des öffentlichen Schemas | Nur Berichtsausgaben für ein explizites Blatt | Ein Aufrufer muss wissen, was öffentlich ist | `describe`, `node-result`, Export |
| 12. Opt-in für den Projektionsmodus | Pro-Abfrage-Modusflag bei der nächsten Speicherrevision | Legacy-Dokumente müssen ihr Verhalten behalten; das Opt-in muss bewusst sein | Speicherrevision/Migration, GUI-/`serve`-Ausgaben-Editor, Apply |

1. **Die Projektion eines Blatts.** (a) Das layoutgesteuerte SELECT und `SELECT *` für das
   Anfangsprofil behalten (keine Speicheränderung; Kern 1). In diesem Modus bedeutet `SELECT *`
   „keine gespeicherte Projektion; das Layout entscheidet“, und ein Blatt ohne aktive Felder
   scheitert, statt alle Spalten zurückzugeben. (b) Den Blatt-Compiler die vorhandenen
   `outputKey`/`outputIndex` an jedem Feld für das Zielprofil beachten lassen, sodass ein Blatt
   eine geordnete, layoutunabhängige Projektion deklarieren kann (keine neue Spalte; eine
   Compiler- und Speicherschreibänderung). Unter (b) ist das öffentliche Schema die geordneten
   Ausgaben; private Felder für Layout, Joins, Gruppen und Prädikate dürfen weiterhin
   ausgewählt werden. `SELECT *` bedeutet dann jedes Feld jeder deklarierten Eingabe in einer
   definierten Reihenfolge (empfohlen: Eingabereihenfolge, dann Schema-Reihenfolge), oder es
   ist zugunsten einer expliziten Ausgabeliste verboten. **Empfehlung:** (a) für 1.0; (b) als
   Ziel, mit den Entscheidungen zu öffentlich/privat und Verknüpfungsschlüsseln in §2.2.5.
   Dies ist die größte einzelne Einschränkung im Entwurf, und die Schreibweise von `SELECT *`
   ändert ihre Bedeutung zwischen den beiden Modi.
2. **Erstellung und ID-Zuweisung.** Kern 1 verbietet neue Abfragen und neue Quellen. Einen
   Knoten hinzuzufügen verlangt eine Abfrage-ID, ein Standardlayout und möglicherweise eine
   Quelle. **Empfehlung:** ein separates Erstellungsprofil, das nur Abfragen hinzufügt; Quellen
   bleiben eine CLI-/`serve`-Operation, weil sie eine laufende Verbindung und einen Schemaimport
   brauchen.
3. **Gruppierung und Präsentationsgruppen.** Kern 1 bewahrt Gruppen. Ein späteres Profil kann
   `GROUP BY`/`ORDER BY` hinzufügen, auf `RptqQueryGroup` abgebildet, und Gruppenabschnitte
   erzeugen, wie es der SQL-Eingabe-Compiler tut. **Empfehlung:** nach dem Apply-Pfad
   hinzufügen, wenn er Abschnitte erzeugen und entfernen kann, ohne Elemente zu verwaisen.
4. **Join-Typen.** Kern 1 unterstützt `INNER`, `LEFT`, `RIGHT`, `FULL`. `NATURAL`, `CROSS` und
   `EQUI` existieren im Speicher, aber nicht in der Ein-Paar-Form des Generators.
   **Empfehlung:** weglassen; ein Dokument, das eine enthält, ist `E_UNREPRESENTABLE` statt
   angenähert.
5. **SQL-Eingabe-Herkunft.** `sqlSourceText` löschen, wenn sich der Graph seiner Abfrage ändert,
   belassen und als veraltet markieren oder die Bearbeitung verweigern. **Empfehlung:** bei
   Änderung löschen, bei einem No-op bewahren und im Apply-Ergebnis berichten. Die Alternative
   lässt den Tab „As entered“ der UI eine Anweisung behaupten, die nicht mehr zum Graphen
   kompiliert.
6. **Literaltypisierung, NULL und Collation.** Der Speicher hält Prädikatwerte als Strings, und
   der Treiber zitiert sie. Kern 1 hat kein `NULL`, kein `IS NULL` und keine
   Collation-Überschreibung. **Empfehlung:** diese Grenze beibehalten und Typ-/Koerzitionsvektoren
   pro Treiber festnageln, bevor treiberübergreifende Datenparität beansprucht wird.
7. **Schema- und Katalogqualifikation.** Das erfasste Schema hat Tabellen- und Feldnamen, keine
   Katalog-/Schema-Hierarchie. Kern 1 behandelt einen Punktnamen als einen zitierten Namen. Ein
   Treiber, der `schema.table` oder `catalog.schema.table` braucht, muss entweder den
   qualifizierten Namen als Tabellennamen erfassen oder auf ein Profil mit qualifizierten Namen
   warten. **Empfehlung:** die qualifizierte Schreibweise erfassen; keine zweite Namensgrammatik
   erfinden.
8. **Layout-Austausch.** Layout ist nicht in MADQL. §7 der CLI-Spezifikation schlägt ein
   deklaratives Layoutdokument vor. **Empfehlung:** die Abfrage- und Layout-Spezifikationen
   getrennt halten; ein Layout-Round-Trip muss weiterhin die Abfrage schützen und umgekehrt.
9. **Treiberübergreifende Gleichheit.** Ein zusammengesetzter Join vergleicht materialisierte
   SQLite-Werte; ein Blattvergleich folgt seinem Treiber. Kern 1 scheitert mit `E_TYPE`, wenn
   eine Gleichheit nicht getreu dargestellt werden kann. **Empfehlung:** den Fehler beibehalten;
   nicht still koerzieren.
10. **Sprach- und Dokumentbenennung.** `MADQL 1` ist die Programmversion; das Dokumentformat und
    die Speicherrevision sind unabhängig. Eine künftige Sprachversion muss von einem
    `1`-Parser mit `E_VERSION` zurückgewiesen und von `madqlVersions` angekündigt werden
    ([`cli-spec.md`](cli-spec.html) §2). Verwenden Sie die Engine- oder Formatversionsnummern
    nicht für die Sprache.
11. **Die Oberfläche des öffentlichen Schemas.** Für eine Abfrage mit expliziter Projektion
    sollten `describe --query` und `node-result --query` nur die Ausgaben melden; private
    Felder bleiben über `layout-model` und den gerenderten Bericht sichtbar. Die Alternative
    ist, jede materialisierte Spalte mit einer `public`/`private`-Markierung zu melden.
    **Empfehlung:** nur Ausgaben für den Standard-Lesezugriff, mit einem optionalen
    `includePrivate`-Diagnosemodus, falls nötig. **Warum es wichtig ist:** Der Zweck des
    Zielprofils ist ein stabiles öffentliches Schema; ein Aufrufer, der private Spalten sieht,
    kann nicht erkennen, was vertraglich ist. **Hängt ab von:** Änderungen an `describe`,
    `node-result` und Knoten-`export`; Korpus C06/C07.
12. **Opt-in für den Projektionsmodus.** Wie wird ein Blatt explizit? (a) Das Vorhandensein
    eines beliebigen `outputKey` am Blatt; (b) ein Pro-Abfrage-`projectionMode`-Flag bei der
    nächsten Speicherrevision; (c) ein Modus auf Dokumentebene. **Empfehlung:** (b) ein
    Pro-Abfrage-Flag, wobei Legacy-Dokumente zu layoutgetrieben migrieren und eine bewusste
    Autorenaktion zum Opt-in nötig ist. (a) ist verlockend, aber ein verirrter oder gemischter
    `outputKey` macht „explizit“ mehrdeutig, und es gibt heute keinen Blattausgaben-Editor in
    der GUI. **Warum es wichtig ist:** Bestehende Dokumente müssen ihr Verhalten behalten; ein
    Autor muss das stabile Schema ohne einen Stichtag wählen können. **Hängt ab von:**
    Speicherrevision und Migration, einem GUI-/`serve`-Blattausgaben-Editor und dem
    MADQL-Apply-Pfad.

---

## 9. Übergabezusammenfassung

- **Welche Daten legt diese Abfrage offen?** Im Anfangsprofil sind die effektiven Spalten das
  aktive-plus-erforderliche Ergebnis des Blatts, das vom Layout, den Verknüpfungen, Gruppen und
  Elternanforderungen abhängt; `node-result` (oder ein Knotenexport) ist der maßgebliche
  Lesezugriff, nicht `describe` oder der Programmtext. Im Zielprofil ist das öffentliche Schema
  die geordnete Ausgabeliste; private Felder, die für Layout, Joins, Gruppen oder Prädikate
  ausgewählt werden, sind für einen Verbraucher nicht adressierbar.
- **Was überlebt eine Bearbeitung und erneute Anwendung?** Abfrage-IDs, überlebende Tabellen
  und Felder, Ausgabeschlüssel und -reihenfolge, Layouts und ihre Feldbindungen, Gruppen,
  Quellen, Endpunkte, Zugangsdaten, Papier und Dokumentmetadaten. Eine entfernte oder
  umbenannte Ausgabe, die ein nachgelagerter Verbraucher oder ein Layout am selben Knoten
  verwendet, ist `E_BINDING`; ein entferntes Feld/eine Tabelle, das/die eine beibehaltene
  Referenz verwendet, ist ebenfalls `E_BINDING`. Prädikate und Verknüpfungen werden pro
  bearbeiteter Abfrage ersetzt; `sqlSourceText` wird bei einer geänderten Abfrage gelöscht und
  bei einem No-op bewahrt. Der Cache ist nicht Teil der Bearbeitung.
- **Was mehr bräuchte MAD, bevor man aus einem leeren Verzeichnis verfassen kann?**
  Dokumenterstellung und Abfrage-ID-Zuweisung, Quellendefinitionen mit Schemaerfassung,
  Zugangsdatenbereitstellung, Layout- und Gruppenerstellung oder Layout-Austausch und ein
  bewusstes Opt-in für den Projektionsmodus. MADQL-Text liefert nichts davon; die
  Erstellungs-, Zugangsdaten- und Layout-Oberflächen der CLI tun es.

---

## 10. Referenzen

- [`docs/developers/sql-entry.md`](sql-entry.html) — der Parser, Resolver,
  Compiler, die unterstützte Teilmenge und das atomare Apply, die dieser Entwurf
  wiederverwendet und erweitert.
- [`docs/developers/data-object.md`](data-object.html) — der Definitions-,
  Schema- und Ergebnismengenvertrag; §3 hält die Fakten zu aktivem Feld und einzelner Abfrage
  fest.
- [Kompositionsberichte](../composition.html) — jeder Knoten ist ein Bericht; die Wurzel
  ist der Standardknoten. Der abfragebezogene Layout-, Describe-, Node-Result- und
  Exportvertrag steht im internen Datensatz `docs/project/design/MAD_COMPOSITION_NODE_VIEW.md` §3.3-3.4b.
- [`docs/developers/data-sources.md`](data-sources.html) — Quellenidentität,
  Endpunktnormalisierung und die unbeaufsichtigte Zugangsdatenbindung, die die
  CLI-Spezifikation übernimmt.
- [`cli-spec.md`](cli-spec.html) — die Kommando-, Prozess-, Ausgabe-, Zugangsdaten-, Layout-
  und Plattformverträge.
- `MAD/Source/rptq/store/MADStoreSchema.m:494-586` — die Abfragegraph-Entitäten;
  `MAD/Source/MADQueryFull.m:245-480` — die Blatt- und Kompositionscompiler;
  `MAD/Source/MADQueryActiveQueryFields.m:37-97` — die Regel des aktiven Felds;
  `MAD/Source/MADOperationRefresh.m:384-451` — die erforderlichen Felder, die ein Elternteil
  einem Blatt auferlegt.
- `MAD/MADTests/MADQuerySelectExpressionTests.m` — die Aktivfeld-Fälle für
  Elemente/Verknüpfungen/Gruppen; `MAD/MADTests/MADQueryFullTests.m` — erzeugte
  Alias-Reihenfolge und der Vertrag zur leeren aktiven Abfrage;
  `MAD/MADTests/RptqStoreContextTests.m` — Ausgabeschlüssel und verschachtelte Neubindung;
  `MAD/MADTests/MADReportExporterTests.m` — Knotenprojektionen und schmale Projektionen.
