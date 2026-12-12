# Etc. Demo-Kit – Aufnahme-Anleitung

## Aktueller Ablauf in der App

Unter **Teach Eti → On this Mac** einen Fall wählen, **Review files** drücken
und die Karte mit Ctrl–Return bestätigen. Alternativ die unveränderten
Beispieldateien auf die Karte ziehen. Die folgenden Drehbuchszenen beschreiben
den Zielablauf. Für den aktuellen Build gelten diese Unterschiede.

- Excel und Word erhalten je eine neue, geprüfte Kopie inklusive des ersten Beispiels.
  Finder zeigt sie nach dem Lauf. Die offenen Originale bleiben unverändert.
- ClearLedger läuft in einem eigenen lokalen Formular mit vier Eingaben. Die
  Steuerung erfolgt im Formular selbst. Der Systemmauszeiger bewegt sich dabei nicht.
- Erinnerungen benötigt die Liste „Etc Demo“. Bei bereits angelegtem ersten
  Beispiel nur die zweite und dritte Mail ablegen. Das Abhaken separat bestätigen.
- Eine Aufnahme ist optional. In den Einstellungen die beteiligten Apps auswählen,
  die Beobachtung starten, die Routine aufnehmen und vor Ablauf von zwei Minuten
  speichern. **Match recording** prüft für 45 Sekunden den ersten Klick oder
  Kopiervorgang. Bei einem eindeutigen Treffer erscheinen die eigenen Schritte auf
  der Startseite. Alternativ lässt sich die Aufnahme unter **Saved routines** direkt
  wählen. Die neuen Werte eingeben und jeden Zielschritt mit Ctrl–Return bestätigen.
  Escape stoppt die nächsten Schritte. Die Beispieldateien bleiben separat verfügbar.

## Drehbuch

Für Sparsh & Mert. Einfach von oben nach unten abarbeiten.
Alle Dateien liegen im Ordner `etc-demo-kit`.

---

## 1. Überblick

| Case | Programme | Dauer | Wow-Moment für die Jury |
|---|---|---|---|
| 1 – PDF-Rechnungen → Excel | Vorschau, Excel (oder Numbers) | ca. 45 Sek. | "88 % Match · Instant" und danach "4 rows checked · 1 fix" mit Rückgängig-Knopf |
| 2 – Notizen → Word | TextEdit (oder Notizen), Word (oder Pages) | ca. 40 Sek. | Eti füllt 3 Briefings aus und prüft, dass kein Feld leer ist |
| 3 – Spesen-Portal ohne Schnittstelle | Safari oder Chrome | ca. 40 Sek. | Eti schaltet auf "Mouse & Keys" und klickt sichtbar durch |
| 4 – Mails → Erinnerungen | Mail, Erinnerungen | ca. 40 Sek. | Eti legt 2 Erinnerungen an und stoppt bei der dritten Mail |

Dazu immer: **Etc.** und die Bildschirmaufnahme (`⌘⇧5` oder QuickTime oder Screen Studio).

---

## 2. Vor der Aufnahme (einmal machen)

1. Den ganzen Ordner `etc-demo-kit` auf den Desktop des Aufnahme-Macs kopieren.
2. Danach den Ordner **noch einmal kopieren** und die Kopie `etc-demo-kit-Original` nennen. Nie öffnen. Sie ist der Reset.
3. **Nicht stören** einschalten (Kontrollzentrum → Fokus).
4. Alle anderen Programme schließen. Nur Etc. bleibt offen.
5. Desktop aufräumen. Nur der Ordner `etc-demo-kit` liegt dort.
6. Dock ausblenden: `⌥⌘D`.
7. Bildschirmauflösung auf 1920 × 1080 stellen. Schrift groß genug für die Kamera.
8. Mitteilungen und WLAN-Popups aus.
9. Etc. starten. Die Eti-Pill (gelb/honig) muss unten sichtbar sein.
10. Einmal kurz üben, dann Aufnahme starten.

**Für Case 4 zusätzlich:**
1. Erinnerungen öffnen. Neue Liste `Etc Demo` anlegen.
2. Dort **eine** Erinnerung anlegen: `Okapi: Rechnung INV-897 bis 14.12. bezahlen`.
3. Liste `Etc Demo` offen lassen.

---

## 3. Case 1 – PDF-Rechnungen → Excel (Hauptfall)

Ordner: `case-1-pdf-to-excel`

### Vorbereitung
1. `Invoice_Log.xlsx` in Excel öffnen. Links im Fenster.
2. `INV-900_Larkspur_Tea.pdf` in Vorschau öffnen. Rechts im Fenster.
3. Die anderen 4 PDFs (`INV-901` bis `INV-904`) im Finder bereit halten, noch nicht öffnen.
4. In Excel die Zelle **A7** anklicken. Die Zeilen 2–6 sind schon befüllt. Das ist gewollt.

**Optional, falls Eti die Selbstkorrektur zeigen soll:**
1. In Excel die Zelle **C9** anklicken.
2. Rechtsklick → "Zellen formatieren" → Kategorie **Text** → OK.
3. Dann landet der Betrag von INV-902 als Text in der Zelle. Eti merkt das beim Prüfen und korrigiert es.

### Schritt 1 – Du machst es 1× vor (Teach Eti)
1. In Etc. auf **Record a routine** klicken. Die Pill erscheint unten.
2. In der PDF `INV-900` die Rechnungsnummer markieren und kopieren.
3. In Excel in **A7** einfügen.
4. In **B7** tippen: `Larkspur Tea GmbH`.
5. In **C7** tippen: `1240`.
6. In **D7** tippen: `14.12.2026`.
7. In **E7** tippen: `Open`.
8. In der Pill auf **Done** klicken.
9. Der Routine einen Namen geben: `PDF-Rechnung → Rechnungsliste`.

### Schritt 2 – Eti übernimmt
1. Die 4 PDFs `INV-901` bis `INV-904` markieren und auf das Etc.-Fenster ziehen.
2. Eti zeigt die Karte **"88 % Match · Instant"**. Auf **Run** klicken.
3. Eti liest jede PDF und trägt Zeile 8 bis 11 ein.
4. Danach prüft Eti die Tabelle ("Checking").
5. Bei Fehler: **Self-Heal (1/2)**, dann ändert Eti die Zelle selbst.
6. Am Ende steht **"4 rows checked · 1 fix"** mit dem Knopf **Undo**.

Erwartetes Ergebnis in der Tabelle:

| Zeile | Rechnung | Firma | Betrag | Fällig |
|---|---|---|---|---|
| 7 | INV-900 | Larkspur Tea GmbH | 1.240,00 € | 14.12.2026 |
| 8 | INV-901 | Fernhill Print Studio | 318,50 € | 16.12.2026 |
| 9 | INV-902 | Okapi Design Studio | 2.075,00 € | 18.12.2026 |
| 10 | INV-903 | Moor & Co. Advisory | 640,00 € | 19.12.2026 |
| 11 | INV-904 | Pine Labs GmbH | 1.490,00 € | 21.12.2026 |

### Was die Kamera einfangen muss
1. Die gelbe Karte **"88 % Match · Instant"**. Das ist der Moment, in dem Eti das Muster erkennt.
2. Der Satz **"4 rows checked · 1 fix"**. Kurz stehen lassen, 2 Sekunden.

### Reset für Take 2
1. Excel schließen, **ohne zu speichern**.
2. Aus `etc-demo-kit-Original/case-1-pdf-to-excel/` die Datei `Invoice_Log.xlsx` in den Arbeitsordner kopieren. Ersetzen.
3. Neu öffnen. Fertig, ca. 5 Sekunden.

---

## 4. Case 2 – Notizen → Word

Ordner: `case-2-notes-to-word`

### Vorbereitung
1. `Client_Summary.docx` in Word öffnen. Rechte Bildschirmhälfte.
2. `01_Note_Isar_Coffee.txt` in TextEdit öffnen. Linke Hälfte.
3. Die anderen 2 Notizen (`02`, `03`) im Finder bereit halten.
4. In Word nach unten scrollen bis **Briefing 2**.

### Schritt 1 – Du machst es 1× vor (Teach Eti)
1. In Etc. auf **Record a routine** klicken.
2. In der Notiz den Firmennamen markieren, kopieren, in Word bei **Client** (Briefing 2) einfügen.
3. Das Datum kopieren und bei **Date** einfügen.
4. Die Kontaktperson kopieren und bei **Contact** einfügen.
5. Die "Key decisions" in 1–2 Sätzen bei **Summary** eintippen oder einfügen.
6. Die 2 "Next steps" kopieren und bei **Next Steps** einfügen.
7. In der Pill auf **Done** klicken.
8. Name der Routine: `Notiz → Client-Briefing`.

### Schritt 2 – Eti übernimmt
1. Die Dateien `02_Note_Nordlicht_Logistics.txt` und `03_Note_Alpenbau_Consulting.txt` auf Etc. ziehen.
2. Eti zeigt die Karte mit dem Match-Wert. Auf **Run** klicken.
3. Eti füllt **Briefing 3** und **Briefing 4** aus.
4. Zum Schluss prüft Eti: Sind alle 5 Felder in jedem Briefing gefüllt?
5. Meldung: alle Felder gefüllt.

### Was die Kamera einfangen muss
1. Das Word-Dokument, in dem sich die Felder **von selbst** füllen.
2. Die Abschlussmeldung von Eti.

### Reset für Take 2
1. Word schließen, **ohne zu speichern**.
2. `Client_Summary.docx` aus `etc-demo-kit-Original` zurückkopieren. Ca. 5 Sekunden.

---

## 5. Case 3 – Spesen-Portal (kein Zugang für Programme)

Ordner: `case-3-expense-portal`

### Vorbereitung
1. `expense-portal.html` per Doppelklick in Safari oder Chrome öffnen.
2. Fenster auf volle Größe ziehen.
3. `expenses-to-enter.txt` in TextEdit öffnen und neben den Browser legen.
4. Im Portal unten rechts auf **Reset Demo Data** klicken. Dann sind genau 2 Zeilen da.

### Schritt 1 – Du machst es 1× vor (Teach Eti)
1. In Etc. auf **Record a routine** klicken.
2. Feld **Date**: `08.12.2026`.
3. Feld **Vendor / Description**: `Deutsche Bahn Fahrkarte München-Nürnberg (Kundentermin)`.
4. Feld **Category**: **Travel** auswählen.
5. Feld **Amount (€)**: `39,90`.
6. Auf **Submit Expense** klicken.
7. Die grüne Meldung abwarten.
8. In der Pill auf **Done** klicken.
9. Name: `Spesen erfassen`.

### Schritt 2 – Eti übernimmt
1. Eti merkt: Dieses Portal hat keine Schnittstelle.
2. Eti schaltet um auf **Mouse & Keys**.
3. Die 3 übrigen Ausgaben aus `expenses-to-enter.txt` (Nummer 2, 3, 4) auf Etc. ziehen. Auf **Run** klicken.
4. Der Mauszeiger bewegt sich sichtbar. Eti klickt in jedes Feld und tippt.
5. Nach jedem Eintrag erscheint die grüne Zeile.
6. Am Ende prüft Eti die Tabelle.

Erwartet: **6 Zeilen**, Summe **378,94 €**.

### Was die Kamera einfangen muss
1. Der sichtbare Mauszeiger. Die Pill (honig) sticht klar vom blau-grauen Portal ab.
2. Die Summe unten, die bei jeder Zeile mitwächst.

### Reset für Take 2
1. Unten rechts auf **Reset Demo Data** klicken. 1 Sekunde.

---

## 6. Case 4 – Mails → Erinnerungen

Ordner: `case-4-mail-to-reminders`

### Vorbereitung
1. Erinnerungen öffnen, Liste **Etc Demo** anzeigen. Dort steht schon die Okapi-Erinnerung (siehe Abschnitt 2).
2. Auf `01_Larkspur_Delivery_Confirm.eml` doppelklicken. Mail öffnet sich in einem eigenen Fenster.
3. Die Mails `02` und `03` noch **nicht** öffnen.
4. Mail links, Erinnerungen rechts.

### Schritt 1 – Du machst es 1× vor (Teach Eti)
1. In Etc. auf **Record a routine** klicken.
2. In Erinnerungen auf **+** klicken (neue Erinnerung in Liste `Etc Demo`).
3. Titel: `Larkspur: Q4-Muster Empfang bestätigen`.
4. Fälligkeit: **Dienstag, 15.12.2026, 14:00**.
5. Notiz: `Mira Seidel, Larkspur Tea GmbH`.
6. In der Pill auf **Done** klicken.
7. Name: `Mail → Erinnerung`.

### Schritt 2 – Eti übernimmt
1. Die Mails `02_Fernhill_Print_Proof.eml` und `03_Okapi_Invoice_Conflict.eml` öffnen. Beide auf Etc. ziehen.
2. Eti zeigt **Match** und die Karte. Auf **Run** klicken.
3. **Mail 2:** Eti legt an: `Fernhill: Druckfreigabe geben`, **Mittwoch, 16.12.2026, 11:00**.
4. **Mail 3:** Eti **stoppt**. Der Grund steht dabei: INV-897 ist schon bezahlt, und die Okapi-Erinnerung gibt es noch.
5. Eti fragt, ob die alte Erinnerung **abgehakt** werden soll. Du klickst **Ja**.

### Was die Kamera einfangen muss
1. Die 2 neuen Erinnerungen mit Datum und Uhrzeit.
2. Der **Stopp** bei Mail 3 mit der Erklärung. Das zeigt: Eti handelt nicht blind.

### Reset für Take 2
1. In der Liste `Etc Demo` die beiden neuen Erinnerungen löschen. Die Okapi-Erinnerung wieder auf **offen** stellen.
2. Mails nur schließen. Sie ändern sich nicht. Ca. 10 Sekunden.

---

## 7. Dateien im Kit

```
etc-demo-kit/
├── DEMO_GUIDE.md
├── case-1-pdf-to-excel/   5 PDFs + Invoice_Log.xlsx
├── case-2-notes-to-word/  3 Notizen + Client_Summary.docx
├── case-3-expense-portal/ expense-portal.html + expenses-to-enter.txt
├── case-4-mail-to-reminders/ 3 .eml + emails-readable.txt
└── previews/              Vorschaubilder
```

## 8. Kurze Checkliste vor "Aufnahme"

1. Nicht stören an.
2. Nur Etc. und die Case-Programme offen.
3. Alle Dateien frisch aus `etc-demo-kit-Original`.
4. Pill sichtbar.
5. Aufnahme starten, 3 Sekunden warten, loslegen.
