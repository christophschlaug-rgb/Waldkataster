# Mein Forstrevier

Android-App "Mein Forstrevier" (früher Waldkataster) für den Wald in Rheinland-Pfalz: Flurkarte und Luftbild mit
eigener GPS-Position, Grenzpunkte und Zielführung.
(Meilenstein 1 bis 5 der Anforderungen.)

## Funktionen in dieser Version

- Hintergrund wählbar: Karte (Karte RP) oder Luftbild (DOP20, 20 cm)
- Flurkarte (Flurstücksgrenzen und -nummern) darüber, Deckkraft einstellbar,
  Ebenen einzeln wählbar
- Optionale Ebene "Genauigkeit des Katasters" (Lagegenauigkeit)
- Eigene Position live mit Genauigkeitskreis und Anzeige "GPS ± x m"
- Karte nach Norden oder nach Blickrichtung (Kompass, Handy flach halten)
- Zwischenspeicher für Kartenkacheln (Funklöcher, schnelleres Laden)
- Display wach halten (optional)
- Quellenangabe der Geodaten in der Karte
- "Dienste prüfen": zeigt, welche Kartendienste erreichbar sind

### Neu in Version 1.1 (Meilenstein 2)

- Grenzpunkte aus dem Liegenschaftskataster (ab Zoomstufe 16), antippbar
- Zielführung: Entfernung, Richtungspfeil und Himmelsrichtung, Vibration bei
  10 m, 5 m und 2 m Entfernung, Ringe um das Ziel
- Positionsmessung über 60 Sekunden (gewichteter Mittelwert, Streuung)
- Status je Grenzpunkt (nicht gesucht, gefunden, nicht gefunden, Stein
  vermutlich unter der Erde), Notiz und gemessene Position
- Eigene Punkte (langes Drücken auf die Karte oder Knopf "Punkt an meiner
  Position"), Liste "Meine Punkte"
- Luftbild und Flurkarte erscheinen erst ab der Zoomstufe, in der der Dienst
  Bilder liefert; darunter zeigt die Karte RP (kein weißes Bild mehr)
- Alle Punkte liegen verschlüsselt auf dem Gerät

### Neu in Version 1.2 (Meilenstein 3: Mein Wald)

- Parzellen auswählen: Knopf "Parzelle wählen", dann das Flurstück auf der
  Karte antippen und mit eigenem Namen speichern; alle Parzellen sind auf der
  Karte farbig hervorgehoben und beschriftet (auch ohne Netz sichtbar)
- Steckbrief je Parzelle: Bestandsaufnahme (Hauptbaumart, Mischbaumarten,
  Alter, Bestandsstruktur, Zustand, Bemerkungen) und Kulturen
- Abteilungen: fassen mehrere Parzellen zusammen, mit eigener
  Bestandsaufnahme und eigenen Kulturen
- Jagdeinrichtungen (Leiter, Drückjagdbock, Offene, Geschlossene und Mobile
  Kanzel) mit Zustand, Prüfdatum, Kommentar und Fotos
- Habitatbäume mit Baumart, selbst vergebener Nummer, Kommentar und Fotos
- Übersicht "Mein Wald" mit Suche, Knopf "Alle Parzellen anzeigen"
- Grenzpunkte: Punktgröße wächst mit dem Zoom (2 bis 20 Pixel), der Hinweis
  "Sehr viele Punkte" entfällt

Fotos liegen im geschützten Speicher der App (für andere Apps nicht lesbar),
nicht zusätzlich verschlüsselt.

## Einrichtung (einmalig)

Die App braucht **keine** Azure-Anmeldung und keine OneDrive-Anbindung.
Nur der Signatur-Schlüssel muss als GitHub-Secret hinterlegt werden.

Im Repository unter **Settings → Secrets and variables → Actions →
New repository secret** vier Secrets anlegen:

| Name | Wert |
|---|---|
| `KEYSTORE_BASE64` | Inhalt der Datei `keystore-base64.txt` |
| `KEYSTORE_PASSWORD` | Passwort des Keystores |
| `KEY_ALIAS` | `holzliste` (bzw. der beim Erzeugen gewählte Alias) |
| `KEY_PASSWORD` | Passwort des Schlüssels |

### Schlüssel neu erzeugen (nur falls nötig)

```
keytool -genkey -v -keystore waldkataster-release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias waldkataster
```

Umwandeln in Base64 (PowerShell):

```
[Convert]::ToBase64String([IO.File]::ReadAllBytes("$env:USERPROFILE\Desktop\waldkataster-release.jks")) | Out-File -Encoding ascii "$env:USERPROFILE\Desktop\keystore-base64.txt"
```

Schlüsseldatei und Passwörter sicher aufbewahren: Ohne sie lassen sich
spätere Updates nicht mehr signieren.

## Build

Jeder Push auf `main` baut eine signierte Release-APK. Manuell:
**Actions → Android Release Build → Run workflow**. Die fertige APK liegt
danach unter **Releases**.

## Installation auf dem Handy (Android 11)

APK herunterladen, öffnen, Installation aus dieser Quelle einmalig erlauben.
Beim ersten Start die Standortfreigabe erteilen ("Beim Verwenden der App").

## Datenquellen

Landesamt für Vermessung und Geobasisinformation Rheinland-Pfalz,
Datenlizenz Deutschland – Namensnennung 2.0 (dl-de/by-2-0). Die Quelle wird
in der Karte angezeigt. Die Flurkarte ist eine Orientierungshilfe und keine
rechtsverbindliche Grenzfeststellung.

## Hinweise zur Technik

Die Ebenennamen und Koordinatensysteme der Kartendienste liest die App beim
Start selbst aus den Dienstbeschreibungen (GetCapabilities). Falls eine Ebene
fehlt, hilft die Seite "Dienste prüfen" (Menü Ebenen → Dienste prüfen).

### Neu in Version 1.4 (Meilenstein 4: Schäden und Maßnahmen)

- Käfernester (Anzahl befallener Bäume, Status) und Sturmschäden (geschätzte
  Menge in Festmetern, Status) mit Datum, GPS, Fotos und Notiz; Zuordnung zur
  Parzelle automatisch über die Position; Marker auf der Karte
- Auswertung der Schäden je Parzelle und Jahr (Mein Wald → Schäden)
- Maßnahmenkalender (Mein Wald → Maßnahmen): Art, Zeitraum, Status, Notiz,
  zugeordnet zu Parzelle oder Abteilung; Filter nach Jahr, Status und
  Zuordnung; Maßnahmen auch direkt im Steckbrief von Parzelle und Abteilung
- Abteilungen: zur Auswahl stehen nur Parzellen, die in keiner anderen
  Abteilung sind

### Neu in Version 1.5 (Meilenstein 5: Flächen und Linien)

- Flächen zeichnen: Käfernest, Sturmschaden, Wildschadensfläche, Anpflanzung,
  Polterplatz; Linien: Rückegasse, Jagdschneise, Weg (jeweils mit Breite);
  alle Typen stehen unter "Fläche zeichnen" zur Auswahl
- Zwei Wege, auch kombinierbar: Eckpunkte auf der Karte antippen oder die
  Grenze zu Fuß aufzeichnen (Punkte alle 3 m, Glättung auf 2 m)
- Fläche, Umfang bzw. Länge werden berechnet, bei Linien zusätzlich die Fläche
  aus Länge und Breite; die Anteile je Parzelle werden automatisch ermittelt
- Käfernester und Sturmschäden, die zuerst als Punkt erfasst wurden, lassen
  sich später als Fläche einzeichnen ("Als Fläche einzeichnen")
- Steckbrief je Fläche oder Linie mit Datum, Status, Menge, Fotos und Notiz;
  Anpflanzungen haben zusätzlich Bestandsaufnahme und Kulturen; Maßnahmen können
  jeder Fläche oder Linie zugeordnet werden
- Schäden mit Datum: Hinweis, wenn sich eine Fläche mit früheren Einträgen
  gleichen Typs überschneidet; Auswertung je Parzelle und Jahr mit
  wiederkehrenden Schäden (Mein Wald → Flächen)

### Neu in Version 1.6

- Luftbild ohne gelbes Kachelraster und Befliegungsdaten; die Ebenen des
  Luftbilds lassen sich im Menü "Ebenen" bei Bedarf von Hand wählen
- Anpflanzung als Punkt (einzelne Bäume oder kleine Gruppe) mit Baumart, Anzahl,
  Status, Pflanzdatum und Fotos
- Punkte (Jagdeinrichtung, Habitatbaum, Anpflanzung, eigener Punkt) lassen sich
  frei auf der Karte setzen: Knopf "Punkt anlegen", Art wählen und dann
  "Stelle auf der Karte antippen" (oder "An meiner Position")

### Neu in Version 1.7

- Ansicht: einzelne Arten von Punkten, Flächen und Linien lassen sich im Menü
  (Ebenen → Ansicht) ein- und ausblenden; ausgeblendete Arten sind auch nicht
  antippbar; im Menü gibt es einen Pfeil zurück zur Karte
- Anpflanzung (Punkt) mit denselben Angaben wie die Anpflanzung als Fläche
- Habitatbaum wird immer an der eigenen Position angelegt
- Wege werden in kräftigem Pink dargestellt

### Neu in Version 2.0

- Neuer Name "Mein Forstrevier" mit neuer interner Kennung `de.meinforstrevier.app`
  (installiert sich als eigene App; alte Version bei Bedarf deinstallieren)
- Sicherung in einen Ordner deiner Wahl (z. B. OneDrive über "Anderer Speicher"):
  alle Daten als eine Datei, Fotos verkleinert und nur einmal übertragen;
  automatisch höchstens einmal täglich, nur im WLAN und nur bei Änderungen;
  "Jetzt sichern" und Wiederherstellung auf einem anderen Gerät
- PDF-Dokumentation des ganzen Betriebs (ohne Fotos)
- Info-Seite mit Kontakt, Datenschutz, Quellen, Lizenzen und Feedback-Knopf
  (E-Mail mit App- und Geräteangaben)
- Zukunftsbäume (Z-Bäume) mit Baumart, Nummer, BHD, Status und Fotos
- Abstand zur Parzellengrenze und zum nächsten Grenzpunkt der gewählten oder
  aktuellen Parzelle (abschaltbar)
- Bodentyp der Bodenübersichtskarte 1:50.000 wird beim Auswählen einer Parzelle
  in die Bemerkungen übernommen (Quelle: LGB Rheinland-Pfalz)

### Neu in Version 2.1

- Bodentyp im Steckbrief: beim Auswählen einer Parzelle wird nur noch die
  Bodengroßlandschaft (GENLEG1_T) übernommen und im neuen Feld "Bodentyp"
  der Bestandsaufnahme gespeichert (auch in der PDF-Dokumentation)
- Schummerung (Geländerelief) als zuschaltbare Ebene mit einstellbarer Deckkraft
- Sturzflutgefahrenkarte des Landes (Wassertiefe, Fließrichtung,
  Fließgeschwindigkeit; Szenarien wählbar) als zuschaltbare Ebene

### Version 2.1.1

- Schummerung wirkungsvoller: Sie liegt jetzt als deckende Ebene unter der
  (teiltransparenten) Hintergrundkarte, einstellbar über "Reliefstärke"; die
  Metadaten-Ebene des Dienstes wird nicht mehr mit angefordert
- "Dienste prüfen": Knopf "Test" je Dienst ruft eine Kachel an der aktuellen
  Kartenmitte ab und zeigt Antwort und Abfrage (Fehlersuche)

### Version 2.1.2

- Schummerung: kleine, glatte Kacheln wurden fälschlich als leer aussortiert
  (Ursache der milchigen Flächen und Schnitte); die Leerbild-Prüfung gilt jetzt
  nur noch für das Luftbild
- Schummerung als Schattierung über der Karte (Luftbild bleibt klar), über
  Kachelstufe 16 wird vergrößert (kein Verschwinden beim Hineinzoomen)
- Maßstabsgrenze der Dienste berücksichtigt die tatsächliche Kachelstufe
- GPS: Schalter "Nur GPS-Satelliten nutzen" und Filter für einzelne Ausreißer

### Version 2.1.3

- Kartenkacheln: höchstens 8 gleichzeitige Anfragen, Zeitlimit und bis zu zwei
  Wiederholungen bei Serverfehlern (429, 5xx) und Abbrüchen
- Luftbild: lernt anhand leerer Kacheln, ab welcher Kachelstufe der Dienst
  Bilder liefert, und zeigt darunter die Karte
- "Dienste prüfen": Kachelstatistik je Dienst und Kachelstufe, Kachelraster
  zum Einblenden (Stufe/Spalte/Zeile), Kachelspeicher leeren

### Version 2.1.4

- Schummerung: Die Schattierungs-Technik (Version 2.1.2/2.1.3) ist wieder
  entfernt, sie färbte die Karte schwarz. Die Schummerung liegt wieder als
  Untergrund unter der teiltransparenten Hintergrundkarte (Reliefstärke)

### Version 2.1.5

- Ursache der Kachelschnitte und fehlenden Ebenen gefunden: Der gemeinsame
  Kachel-Client wurde beim Ein- oder Ausschalten einer Ebene von der Karte
  geschlossen; danach konnten nur noch bereits gespeicherte Kacheln angezeigt
  werden, neue schlugen mit "Client is already closed" fehl. Der Client ist
  jetzt gegen vorzeitiges Schließen geschützt
- Reliefstärke der Schummerung: Standard 50 %

### Version 2.2.0

- Fotos zu Grenzpunkten (Katasterpunkte und eigene Punkte), auch in der Sicherung
- Eckpunkte einer Fläche oder Linie nachträglich verschieben, einfügen und
  löschen (Flächenseite: "Eckpunkte verschieben"); Fläche, Länge und
  Parzellenanteile werden neu berechnet

### Version 2.2.1

- Build-Umstellung auf Flutter 3.50.1, Gradle 9.5.0, Android-Gradle-Plugin 9.3.1
  und Kotlin 2.4.20 (kompatibler Weg mit `android.builtInKotlin=false` und
  `android.newDsl=false`); keine Änderung an den Funktionen der App

### Version 2.3.0

- Forstliche Rettungspunkte (KWF-Rettungspunkte V2.21, CC BY-ND 4.0) als
  Auszug für Rheinland-Pfalz und Randgebiet in der App (offline): zuschaltbare
  Ebene, Antippen zeigt Nummer, Beschreibung, Entfernung und Koordinaten,
  Zielführung zum Rettungspunkt, Hinweiszeile "Nächster Rettungspunkt"
- Notfall-Seite: Standort zum Durchsagen (Dezimalgrad, Grad und Minuten),
  112 wählen (öffnet die Telefon-App), nächste Rettungspunkte, Text kopieren
- Build: compileSdk 36 für alle Plugins (Fehler bei sqflite_sqlcipher mit
  Android-Gradle-Plugin 9)
