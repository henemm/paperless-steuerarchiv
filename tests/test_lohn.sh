#!/usr/bin/env bash
# Lohnanteil ohne Archiv und ohne Claude: Was lesen die Regeln aus erfundenen Rechnungen, was rechnen sie, und wann lassen sie es?
# Dazu die Positionen einer Rechnung: Was zählt als Arbeit, was Claude dazu liest, und wann bleibt das Feld leer?
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import sys
import time
from decimal import Decimal

sys.path[:0] = ["."]
from steuerfelder import lohn, positionen, pruefen, regeln

NETTO = "\nSumme netto 500,00 EUR\nzzgl. 19 % MwSt 95,00 EUR\nRechnungsbetrag 595,00 EUR"
BRUTTO = "\nRechnungsbetrag 595,00 EUR"
fehler = 0


def pruefe(was, ist, soll):
    global fehler
    fehler += ist != soll
    print(f"ok   {was}" if ist == soll else f"FEHLT {was}: {ist} statt {soll}")


# Genannt mit Mehrwertsteuer: der Wert, wie er dasteht.
for was, text, wert in (
    ("brutto genannt", "Lohnanteil brutto: 238,00 EUR" + NETTO, "238.00"),
    ("„inkl. MwSt“", "Arbeitskosten inkl. 19 % MwSt: 238,00 EUR" + NETTO, "238.00"),
    ("„einschl. Anfahrt und MwSt“", "Lohnkosten einschl. Anfahrt und MwSt 238,00 EUR" + NETTO, "238.00"),
    ("„inkl. MwSt“ erst in der nächsten Zeile", "Lohnanteil nach § 35a EStG: 238,00 EUR\n(inkl. MwSt)" + NETTO, "238.00"),
    ("im Rechnungsbetrag enthalten", "Im Rechnungsbetrag sind Lohnkosten in Höhe von 238,00 EUR enthalten." + NETTO, "238.00"),
    ("der Rechnungsbetrag im selben Satz ist nicht der Lohnanteil", "Im Rechnungsbetrag von 595,00 EUR sind 238,00 EUR Lohnkosten enthalten." + NETTO, "238.00"),
    ("„darin“ meint die Summe darüber", "Rechnungsbetrag 595,00 EUR\nDarin sind 238,00 EUR Lohnkosten enthalten, Material 357,00 EUR", "238.00"),
    ("der Betrag steht unter der Bezeichnung", "Im Gesamtbetrag enthaltener Lohnanteil brutto:\nEUR 1'190.00\nGesamtbetrag 2'380.00", "1190.00"),
    ("Lohn und Material in einer Zeile", "Lohn und Anfahrt brutto 238,00 / Material brutto 357,00" + NETTO, "238.00"),
    ("der Lohnanteil ist der ganze Rechnungsbetrag", "Im Rechnungsbetrag enthaltene Arbeitskosten: 595,00 EUR" + NETTO, "595.00"),
    ("netto, Steuer und brutto in einer Zeile: brutto", "Lohnanteil 200,00 EUR 38,00 EUR 238,00 EUR" + NETTO, "238.00"),
    ("brutto und darin enthaltene Steuer", "Lohnanteil 238,00 EUR, darin MwSt 38,00 EUR" + NETTO, "238.00"),
    ("netto und brutto beide genannt: brutto", "Lohnkosten netto 200,00 EUR, brutto 238,00 EUR" + NETTO, "238.00"),
    ("netto und brutto in zwei Zeilen: brutto", "Lohnkosten netto 200,00 EUR\nLohnkosten brutto 238,00 EUR" + NETTO, "238.00"),
    ("der Rechenweg steht in Klammern dahinter", "Im Bruttobetrag sind 238,00 € Lohnkosten enthalten (200,00 € zzgl. 38,00 € Mehrwertsteuer)" + NETTO, "238.00"),
    ("„inkl. MwSt“ steht in der Überschrift darüber", "Material- und Lohnanteile im Endbetrag, inkl. MwSt: Materialanteil: EUR 300,00\nLohnanteil: EUR 238,00" + NETTO, "238.00"),
    ("ohne Mehrwertsteuer (0 %) ist netto gleich brutto", "Arbeitskosten 200,00 EUR\nMaterial 300,00 EUR\nNettosumme 500,00 EUR\nMehrwertsteuer: 0 % EUR 0,00\nEndbetrag 500,00 EUR", "200.00"),
    ("zweimal derselbe Wert", "Lohnanteil brutto 357,00 EUR" + NETTO + "\nLohnanteil nach § 35a EStG brutto 357,00 EUR", "357.00"),
    ("Kleinunternehmer: ohne Mehrwertsteuer ist der Wert der ganze", "Arbeitskosten 200,00 EUR\nRechnungsbetrag 300,00 EUR\nGemäß § 19 UStG wird keine Umsatzsteuer berechnet.", "200.00"),
    ("eine bezahlte Abschlagsrechnung macht daraus keine zweite Rechnung",
     "Schlussrechnung Nr. 2031-118\nabzüglich Abschlagsrechnung Nr. 2031-090 100,00 EUR\nRestbetrag 495,00 EUR\nLohnanteil brutto 238,00 EUR" + NETTO, "238.00"),
    ("dieselbe Nummer auf jeder Seite ist eine Rechnung", "Rechnung Nr. 2031-118\nLohnanteil brutto 238,00 EUR\nRechnung Nr. 2031-118 Seite 2" + NETTO, "238.00"),
    ("„238,- €“ ist ein voller Betrag", "Im Rechnungsbetrag von 595,- € sind Lohnkosten von 238,- € enthalten, MwSt 38,00 €" + NETTO, "238.00"),
    ("der Rechnungsbetrag steht dahinter in derselben Zeile", "Lohnkosten 238,00 EUR (inkl. MwSt) Rechnungsbetrag 595,00 EUR", "238.00"),
    ("netto, brutto und Steuer in beliebiger Folge", "§ 35a: Lohnanteil netto 200,00 brutto 238,00 MwSt 38,00" + NETTO, "238.00"),
    ("Lohn-, Maschinen- und Fahrtkosten gehören zusammen", "Lohn-, Maschinen- und Fahrtkosten brutto: 238,00 EUR" + NETTO, "238.00"),
    ("der nächste Satz gehört nicht dazu", "Lohnanteil brutto 238,00 EUR. Zahlbar in 14 Tagen." + NETTO, "238.00"),
    ("Leerzeichen als Tausendertrenner hinter dem Doppelpunkt", "Lohnanteil brutto: 1 190,00 EUR\nRechnungsbetrag 2 380,00 EUR", "1190.00"),
    ("im Bruttorechnungsbetrag", "Im Bruttorechnungsbetrag enthaltene Lohnkosten: 238,00 €" + NETTO, "238.00"),
    ("„steuerlich begünstigter Lohnanteil“", "Steuerlich begünstigter Lohnanteil (brutto): 238,00 €" + NETTO, "238.00"),
    ("„belaufen sich auf“", "Die Lohnkosten inklusive Mehrwertsteuer belaufen sich auf 238,00 €." + NETTO, "238.00"),
    ("Steuersatz in Klammern dahinter", "Lohnkostenanteil 238,00 € (inkl. 19% MwSt.)" + NETTO, "238.00"),
    ("die enthaltene Steuer in Klammern dahinter", "Im Rechnungsbetrag sind 238,00 EUR Lohnkosten (inkl. 38,00 EUR MwSt.) enthalten." + NETTO, "238.00"),
    ("begünstigte Leistungen", "Nach § 35a Abs. 2 Satz 1 EStG begünstigte Leistungen (brutto): Arbeitskosten 238,00 €" + NETTO, "238.00"),
    ("die Summe der Lohnkosten", "Summe Lohnkosten brutto 238,00 EUR" + NETTO, "238.00"),
    ("ein fremder Satz in der Zeile davor", "Barzahlung wird nicht anerkannt.\nLohnanteil brutto 238,00 EUR" + NETTO, "238.00"),
    ("steuerfrei nach dem Gesetz ist netto gleich brutto", "Lohnkosten netto 200,00 EUR\nRechnungsbetrag 300,00 EUR\nUmsatzsteuerfrei nach § 4 Nr. 16 UStG.", "200.00"),
    ("eine Zeile über die Steuer auf den Lohn stört nicht", "Lohnanteil netto 200,00 EUR\n19 % MwSt auf Lohnanteil 38,00 EUR\nLohnanteil brutto 238,00 EUR" + NETTO, "238.00"),
    ("eine abgezogene Anzahlung macht daraus keine Abschlagsrechnung", "Rechnung\nAnzahlung vom 01.02.2031 -200,00 EUR\nOffener Betrag 395,00 EUR\nLohnanteil brutto 238,00 EUR" + NETTO, "238.00"),
    ("die Nummer eines Abschlags ist keine zweite Rechnung", "Schlussrechnung Nr. 2031-118\nabzgl. Abschlag Rechnung Nr. 2031-090 100,00 EUR\nRestbetrag 495,00\nLohnanteil brutto 238,00 EUR" + NETTO, "238.00"),
    ("Belegnummer neben der Rechnungsnummer", "Rechnungs-Nr. 2031-118\nBeleg-Nr. 99812\nLohnanteil brutto 238,00 EUR" + NETTO + "\nBitte RE-Nr. 2031118 angeben", "238.00"),
    ("das Wort ist am Zeilenende getrennt", "Im Rechnungsbetrag sind Lohn-\nkosten in Höhe von 238,00 EUR enthalten." + NETTO, "238.00"),
    ("„haushaltsnahe Dienstleistungen“, „absetzbar“", "Haushaltsnahe Dienstleistungen nach § 35a EStG: steuerlich absetzbarer Arbeitsanteil 238,00 EUR inkl. 19 % MwSt" + NETTO, "238.00"),
    ("das Angebot dahinter macht aus der Rechnung kein Angebot", "Rechnung Nr. 2031-118\nAngebot vom 03.03.2031\nLohnanteil brutto 238,00 EUR" + NETTO, "238.00"),
):
    pruefe(was, lohn.lies(text), lohn.Lohn(Decimal(wert)))

# Nur ohne Mehrwertsteuer genannt: auf den Cent gerechnet, mit dem Satz vom Beleg.
for was, text, wert, netto, satz in (
    ("netto genannt", "Lohnkosten netto 200,00 EUR" + NETTO, "238.00", "200.00", "19"),
    ("„netto“ vor dem Betrag, Satz mit Nachkommastellen", "Lohnkosten: netto 1.234,50 €\nMaterialkosten: netto 300,00 €\nNetto EUR 1.534,50\n19,00% USt + EUR 291,56\nRechnungsbetrag EUR 1.826,06", "1469.06", "1234.50", "19"),
    ("aufgerundet wird ab dem halben Cent", "Lohnkosten netto 250,50 EUR\nzzgl. 19 % MwSt", "298.10", "250.50", "19"),
    ("im Nettobetrag enthalten, Betrag in der nächsten Zeile", "Hinweis nach § 35a EStG: Im Nettobetrag sind Arbeits- und\nFahrtkosten in Höhe von 200,00 EUR enthalten." + NETTO, "238.00", "200.00", "19"),
    ("„zzgl. MwSt“", "Lohnanteil 200,00 EUR zzgl. MwSt" + NETTO, "238.00", "200.00", "19"),
    ("Satz nur aus der Rechnung „p % von A = B“", "19% von 500,00€ = 95,00€ Enthalten ist ein Netto Lohnwert von: 200,00\nGesamtbetrag 595,00", "238.00", "200.00", "19"),
    ("eine unmögliche Summe zählt nicht", "Lohnkosten netto 200,00 EUR\nNettobetrag " + "9" * 30 + ",00\n7 % MwSt", "214.00", "200.00", "7"),
    ("„+ 19 % MwSt“ hinter „inkl. Anfahrt“", "Lohnanteil inkl. Anfahrt 200,00 EUR + 19 % MwSt" + NETTO, "238.00", "200.00", "19"),
    ("„zzgl. MwSt“ hinter „inkl. Anfahrt“", "Lohnanteil inkl. Anfahrt 200,00 EUR zzgl. MwSt" + NETTO, "238.00", "200.00", "19"),
    ("„plus MwSt“", "Lohnkosten 200,00 EUR plus 19 % MwSt" + NETTO, "238.00", "200.00", "19"),
    ("alle Summen in einer Zeile", "Lohnkosten netto 200,00 EUR\nNettobetrag 500,00 EUR 19 % MwSt 95,00 EUR Bruttobetrag 595,00 EUR", "238.00", "200.00", "19"),
    ("ermäßigter Satz", "Lohnkosten netto 200,00 EUR\nNettobetrag 500,00\n7 % MwSt 35,00\nRechnungsbetrag 535,00", "214.00", "200.00", "7"),
    ("zwei Sätze, einer steht beim Lohn", "Lohnkosten netto 200,00 EUR zzgl. 19 % MwSt\nPflanzen 7 % MwSt 14,00 EUR\n19 % MwSt 38,00 EUR", "238.00", "200.00", "19"),
    ("Skonto ist kein Steuersatz", "Lohnkosten netto 200,00 EUR" + NETTO + "\n5 % Skonto auf den Betrag inkl. MwSt", "238.00", "200.00", "19"),
):
    pruefe(was, lohn.lies(text), lohn.Lohn(Decimal(wert), Decimal(netto), Decimal(satz)))

# Nicht eindeutig oder nicht genannt: leer, mit Grund. Geschätzt wird nie.
for was, text, grund in (
    ("nichts genannt", "Fliesen verlegt" + NETTO, lohn.FEHLT),
    ("Arbeitszeit mit Stundensatz ist kein ausgewiesener Lohnanteil", "Arbeitszeit 4,0 Std. à 50,00 EUR 200,00 EUR" + NETTO, lohn.FEHLT),
    ("auch nicht, wenn die Zeile „Arbeitskosten“ heißt", "Arbeitskosten Monteur 4,00 Std 50,00 200,00" + NETTO, lohn.FEHLT),
    ("auch nicht mit der Einheit „h“", "Montagelohn 4 h x 50,00 EUR 200,00 EUR" + NETTO, lohn.FEHLT),
    ("ein Prozentanteil ohne Betrag", "Der Lohnanteil beträgt 80 % der Gebühr." + NETTO, lohn.FEHLT),
    ("die Summe darunter gilt nicht als Lohnanteil", "Der Lohnanteil nach § 35a EStG ist gesondert zu erfragen" + BRUTTO, lohn.FEHLT),
    ("ohne Angabe, ob mit oder ohne Mehrwertsteuer", "Lohnanteil 200,00 EUR" + NETTO, lohn.UNGEWISS),
    ("„inkl. Anfahrt“ sagt nichts über die Mehrwertsteuer", "Lohnanteil inkl. Anfahrt 200,00 EUR" + NETTO, lohn.UNGEWISS),
    ("aus den Summen wird nichts abgeleitet", "Arbeitskosten 200,00 EUR\nMaterial 300,00 EUR" + NETTO, lohn.UNGEWISS),
    ("Summen in einer Zeile sagen nicht, welche gemeint ist", "Nettobetrag 500,00 EUR 19 % MwSt 95,00 EUR Bruttobetrag 595,00 EUR\nDarin sind 238,00 EUR Lohnkosten enthalten.", lohn.UNGEWISS),
    ("„davon“ unter einer Summe ohne Steuer", "Gesamtbetrag netto 500,00 EUR\ndavon Lohnkosten 200,00 EUR\nzzgl. 19 % MwSt 95,00 EUR\nEndbetrag 595,00 EUR", lohn.UNGEWISS),
    ("„davon“ unter einer Summe, auf die noch Steuer kommt", "Gesamtbetrag 500,00 EUR\ndavon Lohnkosten 200,00 EUR\nzzgl. 19 % MwSt", lohn.UNGEWISS),
    ("der „Gesamtbetrag“ ist nicht der größte", "Gesamtbetrag 800,00 EUR\n7 % MwSt 21,00 EUR\n19 % MwSt 95,00 EUR\nEndbetrag 916,00 EUR\nIm Gesamtbetrag enthaltene Lohnkosten: 500,00 EUR", lohn.UNGEWISS),
    ("derselbe Betrag steht als Position ohne Steuer da", "Montage 4 Std. à 50,00 EUR 200,00 EUR" + NETTO + "\nIm Rechnungsbetrag enthaltene Lohnkosten: 200,00 EUR", lohn.UNGEWISS),
    ("Rabatt nach dem „Gesamtbetrag“", "Arbeitskosten 200,00 EUR\nMaterial 300,00 EUR\nGesamtbetrag 500,00 EUR\nabzgl. 10 % Rabatt 50,00 EUR\nNettobetrag 450,00 EUR\nzzgl. 19 % MwSt 85,50 EUR\nEndbetrag 535,50 EUR", lohn.UNGEWISS),
    ("„keine Mehrwertsteuer“ gilt nur für eine Gebühr", "Gebühr 50,00 EUR (keine Mehrwertsteuer)\nDach gedeckt\nLohnkosten netto 200,00 EUR\nNettobetrag 500,00 EUR\nMehrwertsteuer 95,00 EUR\nRechnungsbetrag 595,00 EUR", lohn.OHNE_SATZ),
    ("die Steuer auf den Lohn ist nicht der Lohn", "Im Rechnungsbetrag enthaltene MwSt auf Lohnkosten: 38,00 EUR" + NETTO, lohn.FEHLT),
    ("die im Lohn enthaltene Steuer auch nicht", "In den Lohnkosten brutto enthaltene Mehrwertsteuer: 38,00 EUR" + NETTO, lohn.FEHLT),
    ("„MwSt.“ mit Punkt auf den Lohn", "MwSt. auf Lohnkosten (netto): 38,00 EUR" + NETTO, lohn.FEHLT),
    ("Lohn und Material zusammen", "Summe Material- und Lohnkosten brutto 595,00 EUR" + NETTO, lohn.UNKLAR),
    ("der Rechenweg in Klammern geht nicht auf", "Im Bruttobetrag sind 238,00 € Lohnkosten enthalten (200,00 € zzgl. 48,00 € Mehrwertsteuer)" + NETTO, lohn.UNKLAR),
    ("eine Lohnzeile darüber mit eigenem Betrag ist keine Überschrift", "Lohnkosten brutto 238,00 EUR\nLohnkosten 150,00 EUR" + NETTO, lohn.VERSCHIEDEN),
    ("netto ohne Satz auf dem Beleg", "Lohnkosten netto 200,00 EUR\nNettobetrag 500,00 EUR", lohn.OHNE_SATZ),
    ("netto mit zwei Sätzen", "Lohnkosten netto 200,00 EUR\n7 % MwSt 14,00 EUR\n19 % MwSt 38,00 EUR", lohn.OHNE_SATZ),
    ("Summen, die nicht zum Satz passen", "Lohnkosten netto 200,00 EUR\nNettobetrag 500,00 EUR\n19 % MwSt\nRechnungsbetrag 605,00 EUR", lohn.STIMMT_NICHT),
    ("mehr als der Rechnungsbetrag", "Lohnanteil brutto 695,00 EUR" + NETTO, lohn.STIMMT_NICHT),
    ("zwei verschiedene Lohnanteile", "Lohnanteil brutto 238,00 EUR\nLohnanteil brutto 119,00 EUR" + NETTO, lohn.VERSCHIEDEN),
    ("netto und brutto passen nicht zusammen", "Lohnkosten netto 200,00 EUR\nLohnkosten brutto 300,00 EUR" + NETTO, lohn.VERSCHIEDEN),
    ("mehrere Rechnungen in einem Beleg", "Rechnung Nr. 2031-118\nLohnanteil brutto 238,00 EUR" + NETTO + "\nRechnung Nr. 2031-204\nRechnungsbetrag 80,00 EUR", lohn.MEHRERE),
    ("auch mit „Rechnungsnummer“", "Rechnungsnummer: 40118\nLohnanteil brutto 238,00 EUR\nRechnungsnummer: 40204", lohn.MEHRERE),
    ("eine Proforma-Rechnung", "Proforma-Rechnung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("„Unser Angebot“", "Unser Angebot\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("ein Preisangebot", "Preisangebot\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("eine Kostenschätzung", "Kostenschätzung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("ein gesperrt gedrucktes Angebot", "A N G E B O T\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("eine Rechnungs-Korrektur", "Rechnungs-Korrektur\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("eine Korrekturrechnung", "Korrekturrechnung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("eine stornierte Rechnung", "Rechnung\nSTORNIERT\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("ein Regie-Bericht", "Regie-Bericht\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("eine Abschlagsrechnung", "2. Abschlagsrechnung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("eine Anzahlungsrechnung", "Anzahlungsrechnung 2031-7\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("eine Teilrechnung", "Teilrechnung Nr. 5\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("ein Abschlag unter der Überschrift „Rechnung“", "Rechnung Nr. 2031-051\n1. Abschlag gemäß Vereinbarung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("ein Abschlag, der die Schlussrechnung nur erwähnt", "1. Abschlagsrechnung\nLohnanteil brutto 238,00 EUR" + NETTO + "\nDie Endabrechnung erfolgt mit der Schlussrechnung.", lohn.ABSCHLAG),
    ("der Abschlag steht mitten in der Zeile", "Rechnung - 2. Abschlag\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("eine A-conto-Rechnung", "A-conto-Rechnung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("eine Vorauszahlungsrechnung", "Vorauszahlungsrechnung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("eine Vorschussrechnung", "Vorschussrechnung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("eine Zwischenrechnung", "Zwischenrechnung\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ABSCHLAG),
    ("eine Nebenkosten-Abrechnung", "Nebenkosten-Abrechnung 2031\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ANTEIL),
    ("eine Betriebskosten Abrechnung", "Betriebskosten Abrechnung 2031\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ANTEIL),
    ("eine Jahresabrechnung", "Jahresabrechnung 2031\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ANTEIL),
    ("ein Anteil je Wohnung", "Kehrarbeiten\nLohnanteil brutto 238,00 EUR" + NETTO + "\nAuf Ihre Wohnung entfallen 119,00 EUR", lohn.ANTEIL),
    ("„Gutschrift“ hinter dem Firmennamen", "Muster Heizung GmbH Gutschrift\nzur Rechnung vom 01.02.2031\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("„Storno zu“ unter „Rechnung“", "Rechnung\nStorno zu 2031-5\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("zwei kurze Rechnungsnummern", "Rechnungs-Nr.: 17\nLohnanteil brutto 238,00 EUR" + NETTO + "\nRechnungs-Nr.: 18", lohn.MEHRERE),
    ("„R-Nr.“", "R-Nr. 4711\nLohnanteil brutto 238,00 EUR\nR-Nr. 4712", lohn.MEHRERE),
    ("eine Nebenkostenabrechnung", "Nebenkostenabrechnung 2031\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ANTEIL),
    ("nur ein Anteil gehört dem Empfänger", "Instandhaltung\nIhr Anteil (100/1000): 23,80 EUR\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.ANTEIL),
    ("abgekürzte Rechnungsnummern", "Re.-Nr. 2031-1\nLohnanteil brutto 238,00 EUR\nRe.-Nr. 2031-2", lohn.MEHRERE),
    ("„RG Nr.“", "RG Nr. 40118\nLohnanteil brutto 238,00 EUR\nRG Nr. 40204", lohn.MEHRERE),
    ("die Rechnungsnummer steht darunter", "Rechnung Nr.\n40118\nLohnanteil brutto 238,00 EUR\nRechnung Nr.\n40204", lohn.MEHRERE),
    ("eine Übersicht über Rechnungen", "Firma Datum Betrag Lohnanteil\nMusterbau 03.03.2031 595,00 238,00\nLohnanteil brutto 238,00", lohn.UEBERSICHT),
    ("ein Angebot", "Angebot Nr. 77\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("ein Kostenvoranschlag", "Kostenvoranschlag\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("ein Regiebericht", "Regiebericht Nr. 12\nLohnkosten brutto 238,00 EUR", lohn.KEINE),
    ("eine Gutschrift zu einer Rechnung", "Gutschrift\nzu Rechnung 2031-118\nLohnanteil brutto 238,00 EUR", lohn.KEINE),
    ("eine Lohnsteuerbescheinigung", "Ausdruck der elektronischen Lohnsteuerbescheinigung für 2031\nArbeitslohn brutto 48.000,00", lohn.KEINE),
):
    pruefe(was, lohn.lies(text), lohn.Lohn(grund=grund))

# Steht beim Lohn etwas, das den Betrag zu etwas anderem machen kann, bleibt der Wert leer, gleich aus welchem Grund.
GROSS = "\nNettobetrag 2.000,00\n19 % MwSt 380,00\nRechnungsbetrag 2.380,00"
for was, text in (
    ("gleicher Betrag für zwei Arbeiten", "Lohnkosten Bad brutto 238,00 EUR\nLohnkosten Küche brutto 238,00 EUR"),
    ("gleicher Nettobetrag für zwei Arbeiten", "Lohnanteil Heizung netto 200,00\nLohnanteil Dach netto 200,00"),
    ("ein Datum", "Lohnkosten brutto, Leistungsdatum 12.03."),
    ("ein Datum ohne Bezeichnung", "Lohnkosten brutto 12.03."),
    ("ein Datum mit „bis“", "Lohnkosten inkl. MwSt bis 31.03. berechnet"),
    ("eine Länge", "Montagelohn für 12,50 m Rohrleitung inkl. MwSt"),
    ("eine Zahl von Leuten", "Lohnkosten brutto für 2,00 Monteure"),
    ("eine Fläche", "Arbeitslohn 15,00 m² Fliesen verlegen brutto"),
    ("eine Positionsnummer vor dem Betrag", "Montagelohn Pos 1 250,00 € inkl. MwSt"),
    ("eine Menge vor dem Betrag", "Montagelohn 1 250,00 € inkl. MwSt"),
    ("eine Positionsnummer mit Punkt", "Lohnanteil aus Pos. 2 119,00 EUR brutto"),
    ("Prozent von einem Betrag", "Lohnanteil: 60 % von 2.000,00 EUR"),
    ("eine zweite Spalte für etwas anderes", "Lohnkosten 200,00 € Maschinenkosten 238,00 €"),
    ("eine zweite Spalte, die wie Steuer aussieht", "Lohnkosten 500,00 € Fahrtkosten 95,00 €"),
    ("zwei Spalten ohne Bezeichnung", "Lohnkosten 500,00 € 95,00 €"),
    ("ein Abzug", "abzüglich Lohnanteil aus 1. Abschlagsrechnung brutto -357,00 EUR"),
    ("ein Abzug mit eigenem Lohnanteil daneben", "Lohnanteil brutto 714,00 EUR\nabzüglich Lohnanteil aus 1. Abschlagsrechnung brutto 357,00 EUR"),
    ("ein Minusbetrag", "Lohnanteil brutto -357,00 EUR"),
    ("ein Minus hinter dem Betrag", "Lohnanteil brutto 357,00- EUR"),
    ("der Lohnanteil einer Abschlagsrechnung", "Schlussrechnung\nLohnanteil der Abschlagsrechnung brutto 357,00 EUR"),
    ("der Lohnanteil einer Abschlagszahlung", "abzgl. erhaltene Abschlagszahlung, darin Lohnanteil brutto 119,00 EUR"),
    ("§ 35a als Hinweis zum Aufbewahren", "Für Ihre Steuer (§ 35a EStG) bewahren Sie diese Rechnung über 595,00 EUR auf."),
    ("§ 35a neben dem Zahlbetrag", "Zahlbetrag brutto gemäß § 35a EStG unbar: 595,00 EUR"),
    ("„siehe unten“ und dann etwas anderes", "Arbeitskosten lt. § 35a: siehe unten\nGerüstmiete 238,00 EUR inkl. MwSt"),
    ("nicht begünstigte Lieferung", "Nicht nach § 35a EStG begünstigt: Lieferung brutto 357,00 EUR"),
    ("nicht begünstigte Arbeitskosten", "Nicht begünstigte Arbeitskosten (Neubau) brutto 238,00 EUR"),
    ("keine Lohnkosten enthalten", "Im Rechnungsbetrag sind keine Lohnkosten enthalten. Lieferung 595,00 EUR inkl. MwSt"),
    ("die nächste Zeile nennt Fahrtkosten", "Alle Preise inkl. MwSt\nLohnanteil nach § 35a EStG:\nFahrtkosten brutto 35,00 EUR"),
    ("die nächste Zeile nennt das Konto", "Lohnanteil inkl. MwSt:\n\nBankverbindung Konto 12,00"),
    ("ein Betrag davor für etwas anderes", "Fahrtkosten 35,00 EUR Lohnanteil brutto siehe unten"),
    ("ein Mindestbetrag", "Lohnanteil mindestens 100,00 EUR brutto"),
    ("ein Betrag je Termin", "Lohnanteil 35,70 EUR inkl. MwSt je Termin, 4 Termine"),
    ("„brutto“, aber die Steuer kommt dazu", "Lohnkosten brutto 200,00 EUR, MwSt 38,00 EUR"),
    ("der Lohn im Abschlag eine Zeile darüber", "Schlussrechnung\nabzgl. Abschlagsrechnung 2031-1 595,00 EUR\ndarin enthaltener Lohnanteil brutto 357,00 EUR"),
    ("„abzüglich“ in der Zeile darüber", "Abzüglich bereits berechnet:\nLohnanteil brutto 238,00 EUR"),
    ("„nicht begünstigt“ in der Zeile darüber", "Davon nicht begünstigt (Neubau):\nLohnkosten brutto 238,00 EUR"),
    ("„nicht begünstigt“ in der Zeile darunter", "Lohnkosten brutto 238,00 EUR\n(nicht begünstigt)"),
    ("ein Rabatt in der Zeile darunter", "Lohnkosten brutto 238,00 EUR\nabzgl. 10,00 EUR Rabatt"),
    ("„je Stunde“ in der Zeile darunter", "Arbeitslohn 65,00 EUR brutto\nje Stunde"),
    ("„pro Monat“ in der Zeile darunter", "Arbeitslohn 65,00 EUR brutto\npro Monat"),
    ("„x 12 Monate“ in der Zeile darunter", "Arbeitslohn 65,00 EUR brutto\nx 12 Monate"),
    ("ein zweiter Lohnanteil mit dem Betrag darunter", "Lohnanteil brutto 238,00 EUR\nLohnanteil Dach:\n119,00 EUR brutto"),
    ("ein zweiter Lohnanteil mit demselben Betrag darunter", "Montagelohn brutto 119,00 EUR\nMontagelohn Dach\n119,00 EUR brutto"),
    ("„Gesamtbetrag“ steht einmal ohne und einmal mit Steuer da", "Im Gesamtbetrag enthaltene Lohnkosten 200,00 EUR\nGesamtbetrag 500,00 EUR\nMwSt 19 % 95,00 EUR\nGesamtbetrag 595,00 EUR"),
    ("Spalten: erst zwei Bezeichnungen, dann zwei Beträge", "Materialanteil brutto:\nLohnanteil brutto:\n357,00 EUR\n238,00 EUR"),
    ("Spalten: die Summen zuerst", "Nettobetrag\n19 % MwSt\nRechnungsbetrag\ndavon Lohnkosten netto\n500,00\n95,00\n595,00\n200,00"),
    ("Spalten: der Betrag daneben fehlt", "MwSt 19 %:\nLohnanteil brutto:\n95,00 EUR"),
    ("gleicher Lohn in zwei Bereichen", "Objekt Bad\nLohnkosten netto 200,00 EUR\nObjekt Küche\nLohnkosten netto 200,00 EUR"),
    ("„Brutto“ in der Zeile darunter gehört zur Summe", "Lohnkosten 200,00 EUR\nBrutto\n595,00 EUR\nNetto\n500,00 EUR"),
    ("„Netto:“ in der Zeile darunter gehört zur Summe", "Arbeitskosten 238,00 EUR\nNetto:\n500,00 EUR"),
    ("der Betrag darunter ist die Steuer", "Lohnanteil inkl. MwSt:\n95,00 EUR MwSt"),
    ("ein Abschlag mit Betrag in der Zeile darüber", "Schlussrechnung\nabzgl. 1. Abschlagsrechnung 297,50 EUR\nLohnanteil brutto 119,00 EUR\nRestbetrag 297,50 EUR"),
    ("„4 Termine“ in der Zeile darunter", "Lohnanteil brutto 35,70 EUR\n4 Termine"),
    ("„Je Reinigung“ in der Zeile darüber", "Je Reinigung:\nLohnanteil brutto 35,70 EUR"),
    ("„Anzahl Monate“ in der Zeile darunter", "Lohnanteil brutto 119,00 EUR\nAnzahl Monate: 4"),
    ("ein Teil ist nicht begünstigt", "Lohnkosten brutto 238,00 EUR\ndavon nicht begünstigt 119,00 EUR"),
    ("nicht begünstigt, zwei Zeilen darüber", "Neubau, nicht nach § 35a EStG begünstigt\nGarage\nLohnkosten brutto 119,00 EUR"),
    ("nur ein Teil ist begünstigt", "Von den Lohnkosten brutto sind 119,00 EUR begünstigt"),
    ("Rabatt mit Prozent in der Zeile darunter", "Lohnkosten brutto 238,00 EUR\nRabatt 10 % 23,80 EUR"),
    ("„Bereits berechnet“ in der Zeile darüber", "Bereits berechnet:\nLohnanteil brutto 119,00 EUR"),
    ("das Vorjahr in der Zeile darüber", "Vorjahr zum Vergleich:\nLohnanteil brutto 119,00 EUR"),
    ("eine Position darüber", "Pos. 1 Fenster\nLohnanteil brutto 119,00 EUR\nPos. 2 Treppenhaus\nArbeitszeit 2 Std. 119,00 EUR"),
    ("eine Zahl mit 29 Stellen", "Lohnkosten netto " + "9" * 27 + ",00"),
    ("eine Zahl mit 5000 Stellen", "Lohnkosten netto " + "9" * 5000 + ",00"),
):
    for summe in (GROSS, "\nRechnungsbetrag 1.190,00 EUR"):
        pruefe(f"leer: {was}", lohn.lies(text + summe).wert, None)

# Auch ein kaputter Text hält den Ablauf nicht auf.
for was, text in (
    ("Leerzeichen", "Rechnung" + " " * 200_000 + "x"), ("Lohnzeilen", "Lohnkosten 1,00\n" * 20_000), ("Stunden", "Lohnkosten " + "std " * 50_000),
    ("Sätze", "im gesamtbetrag " * 12_000), ("Abstände", "Lohnkosten gesamtbetrag von" + " " * 200_000), ("kurze Zeilen", "1\n" * 100_000),
    ("Summen", "Lohnkosten netto 1,00\n" + "".join(f"Gesamtbetrag {i},10\nMwSt {i},20\nNettobetrag {i},30\n" for i in range(100, 4000))),
    ("Summen neben „enthalten“", "Im Gesamtbetrag enthaltene Lohnkosten 1,00\n" * 30 + "Gesamtbetrag 595,10 MwSt\n" * 8_000),
):
    beginn = time.process_time()
    pruefe(f"200.000 Zeichen {was}: leer", lohn.lies(text).wert, None)
    pruefe(f"200.000 Zeichen {was}: in wenigen Sekunden", time.process_time() - beginn < 5, True)

# Was Claude nachliest, gilt nur, wo die Regeln nichts finden und der Beleg den Betrag selbst brutto oder netto nennt.
D = Decimal
for was, text, grund, brutto, netto, soll in (
    ("brutto genannt", "Darin Arbeitsleistung inkl. MwSt 238,00 EUR" + BRUTTO, lohn.FEHLT, D("238.00"), None, (D("238.00"), None)),
    ("netto genannt: gerechnet", "Arbeitsleistung netto 200,00 EUR" + NETTO, lohn.FEHLT, None, D("200.00"), (D("238.00"), None)),
    ("beides genannt", "Arbeitsleistung netto 200,00 EUR, brutto 238,00 EUR" + NETTO, lohn.FEHLT, D("238.00"), D("200.00"), (D("238.00"), None)),
    ("beides passt nicht zusammen", "Arbeitsleistung netto 200,00 EUR, brutto 250,00 EUR" + NETTO, lohn.FEHLT, D("250.00"), D("200.00"), (None, lohn.VERSCHIEDEN)),
    ("weder brutto noch netto", "Arbeitsleistung 200,00 EUR" + NETTO, lohn.FEHLT, None, D("200.00"), (None, lohn.UNGEWISS)),
    ("netto genannt, brutto gelesen", "Arbeitsleistung netto 200,00 EUR" + NETTO, lohn.FEHLT, D("200.00"), None, (None, lohn.UNGEWISS)),
    ("der Betrag steht nicht da", "Arbeitsleistung netto 200,00 EUR" + NETTO, lohn.FEHLT, None, D("201.00"), (None, lohn.NICHT_DA)),
    ("der Betrag steht nur in einer Stundenzeile", "Monteur 4 Std. netto 200,00 EUR" + NETTO, lohn.FEHLT, None, D("200.00"), (None, lohn.NICHT_DA)),
    ("netto ohne Steuersatz", "Arbeitsleistung netto 200,00 EUR" + BRUTTO, lohn.FEHLT, None, D("200.00"), (None, lohn.OHNE_SATZ)),
    ("mehr als die Rechnung", "Arbeitsleistung brutto 695,00 EUR" + BRUTTO, lohn.FEHLT, D("695.00"), None, (None, lohn.STIMMT_NICHT)),
    ("der eigene Anteil einer Abrechnung", "Hausmeister 1.200,00 120,00", lohn.ANTEIL, D("120.00"), None, (D("120.00"), None)),
    ("der eigene Anteil, nur netto gelesen", "Hausmeister 1.200,00 120,00", lohn.ANTEIL, None, D("120.00"), (None, lohn.UNGEWISS)),
    ("beides gelesen, aber nicht so genannt", "Arbeitsleistung 200,00 EUR\nAnzahlung 238,00 EUR" + NETTO, lohn.FEHLT, D("238.00"), D("200.00"), (None, lohn.UNGEWISS)),
    ("die Summen der Rechnung", "Summe netto 500,00 EUR\n19 % MwSt 95,00 EUR\nGesamtbetrag brutto 595,00 EUR", lohn.FEHLT, D("595.00"), D("500.00"), (None, lohn.STIMMT_NICHT)),
    ("die Nettosumme der Rechnung", "Dachrinne erneuert" + NETTO, lohn.FEHLT, None, D("500.00"), (None, lohn.STIMMT_NICHT)),
    ("das Material", "Materialkosten netto 200,00 EUR" + NETTO, lohn.FEHLT, None, D("200.00"), (None, lohn.NICHT_DA)),
    ("das Material dahinter stört nicht", "Arbeitsleistung netto 200,00 EUR, Material netto 300,00 EUR" + NETTO, lohn.FEHLT, None, D("200.00"), (D("238.00"), None)),
    ("Arbeitsstunden mit Menge", "Arbeitsstunden 4,00 x 50,00 netto 200,00" + NETTO, lohn.FEHLT, None, D("200.00"), (None, lohn.NICHT_DA)),
    ("der eigene Anteil, den der Beleg netto nennt", "Arbeitsleistung netto 200,00 EUR" + NETTO, lohn.ANTEIL, D("200.00"), None, (None, lohn.UNGEWISS)),
    ("nichts gelesen", "Guten Tag", lohn.FEHLT, None, None, (None, lohn.FEHLT)),
    *((f"bei „{grund}“ zählt Claude nicht", "Arbeitsleistung brutto 238,00 EUR" + BRUTTO, grund, D("238.00"), None, (None, grund))
      for grund in (lohn.MEHRERE, lohn.UEBERSICHT, lohn.KEINE, lohn.ABSCHLAG, lohn.VERSCHIEDEN, lohn.STIMMT_NICHT, lohn.OHNE_SATZ, lohn.UNKLAR)),
):
    ist = lohn.nachgelesen(text, grund, brutto, netto)
    pruefe(f"nachgelesen, {was}", (ist.wert, ist.grund), soll)

pruefe("eine Abschlagsrechnung mit Umlage bleibt eine", lohn.lies("1. Abschlagsrechnung\nUmlage Gerüst\nIhr Anteil\nLohnkosten brutto 119,00 EUR" + BRUTTO).grund, lohn.ABSCHLAG)
pruefe("die Steuerfelder nennen den gerechneten Wert", regeln.lies("Lohnkosten netto 200,00 EUR" + NETTO).get("Lohnanteil"), "238.00")
pruefe("bei mehreren Rechnungen nennen sie keinen", regeln.lies("Rechnung Nr. 40118\nLohnanteil brutto 238,00 EUR\nRechnung Nr. 40204").get("Lohnanteil"), None)
# Nennt die Rechnung keinen Lohnanteil, zählen ihre Positionen: zuerst nach den Regeln, sonst nach Claude. Gerechnet wird immer hier.
KOPF = "Rechnung Nr. 40118\nPos. Bezeichnung Menge Einzelpreis Gesamtpreis\n"
STEUER = "\nNettobetrag EUR {}\n19 % MwSt. {}\nEndbetrag EUR {}"
NUR_ARBEIT = KOPF + "1 2,00 Std Facharbeiterstunden 60,00 120,00\n2 2,00 Std Helferstunden 40,00 80,00" + STEUER.format("200,00", "38,00", "238,00")
ANFAHRT = KOPF + "1 1,5 Std Arbeitszeit 80,00 120,00\n2 1 Stk Anfahrt 30,00 30,00" + STEUER.format("150,00", "28,50", "178,50")
GETRENNT = KOPF + "1 2 Std Arbeitszeit Monteur 60,00 120,00\n2 Anfahrt 30,00 30,00\n3 Material 50,00 50,00" + STEUER.format("200,00", "38,00", "238,00")
TUER = KOPF + "1 2 Std Arbeitszeit Monteur 60,00 120,00\n2 Türgriff Messing 50,00 50,00" + STEUER.format("170,00", "32,30", "202,30")
KEHREN = ("Rechnung Nr. K-118\nLeistungsbezeichnung Anz. Durchf. Betrag EUR\nGrundgebühr 1 1 30,10\nKehrarbeiten an senkrechten Teilen je 1 8 1 6,20\n"
          "Abgasanlage, für jeden vollen und angefangenen Meter, 2 mal\npro Jahr\n36,30\n+ 19 % MwSt. 6,90\nRechnungsendbetrag EUR 43,20")
GLAS = "Rechnungs-Nr.: 40118\nPos. Bezeichnung Gesamtpreis\n1 Glasreinigung zweiseitig Pauschal 100,00 €\nLieferdatum: 15.07.2031\n2 Glasreinigung zweiseitig 50,00 €\nErdgeschoss\nNetto 150,00 €\nUmsatzsteuer 19,00% 28,50 €\nBrutto 178,50 €"
PAUSCHAL = KOPF + "1 Montage pauschal 1 300,00 300,00" + STEUER.format("300,00", "57,00", "357,00")
OHNE = KOPF + "1 2 Std Arbeitszeit 60,00 120,00\n2 Material 30,00\nGesamtbetrag 150,00\nKeine Umsatzsteuer nach § 19 UStG"
EINS = STEUER.format("300,00", "57,00", "357,00")
ja = lambda *p: ([(name, D(betrag), art) for name, betrag, art in p], True)  # noqa: E731
# Der Betrag steht vor der Bezeichnung, und die ist verlesen: Nur Claude findet die Positionen.
WIRR = KEHREN.replace("Grundgebühr 1 1 30,10", "30,10\nGrundgebihr 1 1")
KEHR = ja(("Grundgebühr", "30.10", "arbeit"), ("Kehrarbeiten an senkrechten Teilen je Abgasanlage, für jeden vollen und angefangenen Meter, 2 mal pro Jahr", "6.20", "arbeit"))
GRIFF = ja(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Türgriff Messing", "50.00", "material"))
for was, text, claude, wert, netto in (
    ("nur Arbeit: der ganze Betrag", NUR_ARBEIT, None, "238.00", "200.00"),
    ("nur Arbeit und Anfahrt: der ganze Betrag", ANFAHRT, None, "178.50", "150.00"),
    ("Arbeit und Material getrennt: nur Arbeit und Fahrt, mit Steuer", GETRENNT, None, "178.50", "150.00"),
    ("eine Pauschale für die Montage", PAUSCHAL, None, "357.00", "300.00"),
    ("Kehrarbeiten mit Grundgebühr", KEHREN, None, "43.20", "36.30"),
    ("Reinigung", GLAS, None, "178.50", "150.00"),
    ("der Betrag steht erst Zeilen später", KOPF + "001 1.25 St Facharbeiterstunden für folgende Arbeiten:\nGriff neu befestigt, mit Holzdübel\nNach Aufwand: 60,00 €/Stunde\nzuzüglich Fahrtkosten 60,00 75,00\n002 1 St Helferstunden wie vor 25,00 25,00"
     + STEUER.format("100,00", "19,00", "119,00"), ja(("Facharbeiterstunden", "75.00", "arbeit"), ("Helferstunden", "25.00", "arbeit")), "119.00", "100.00"),
    ("der Übertrag zählt nicht mit", KOPF + "1 1 Std Arbeitszeit 60,00 60,00\n2 1 Stück Einsatzpauschale Fahrzeug\nÜbertrag: 60,00\nRechnung : 40118 Seite 2 von 2\nPos. Menge : Bezeichnung Gesamtpreis\nÜbertrag: 60,00\n40,00 40,00"
     + STEUER.format("100,00", "19,00", "119,00"), None, "119.00", "100.00"),
    ("eine Zwischensumme gleich der Nettosumme", "Belegnummer 40118\nMaterial Bezeichnung Menge Einzelpreis\n99991 Einsatzpauschale 1 ST 100,00 EUR 100,00\n10099 Arbeitszeit 1,5 H 60,00 EUR 90,00\nSumme Dienstleistung 190,00"
     + STEUER.format("190,00", "36,10", "226,10"), None, "226.10", "190.00"),
    ("Preise mit Mehrwertsteuer: nichts kommt dazu", KOPF + "1 2 Std Arbeitszeit 119,00\n2 Material 23,80\nRechnungsbetrag 142,80\nDarin 19 % MwSt 22,80", None, "119.00", None),
    ("eine Rechnung ohne Steuer", OHNE, None, "120.00", None),
    ("unbekannte Ware ordnet Claude zu", TUER, GRIFF, "142.80", "120.00"),
    ("Arbeit in der Werkstatt zählt nicht", TUER, ja(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Griff polieren", "50.00", "werkstatt")), "142.80", "120.00"),
    ("ein Lesefehler in einer Ziffer, alles ist Arbeit", KEHREN.replace("30,10", "30,70"), ja(("Grundgebühr", "30.70", "arbeit"), ("Kehrarbeiten", "6.20", "arbeit")), "43.20", "36.30"),
    ("denselben Lesefehler hat Claude schon berichtigt", KEHREN.replace("30,10", "30,70"), ja(("Grundgebühr", "30.10", "arbeit"), ("Kehrarbeiten", "6.20", "arbeit")), "43.20", "36.30"),
    ("Regeln und Claude sind sich einig", GETRENNT, ja(("Arbeitszeit", "120.00", "arbeit"), ("Anfahrt", "30.00", "fahrt"), ("Material", "50.00", "material")), "178.50", "150.00"),
    ("Claude ist unsicher, aber die Regeln kennen jede Bezeichnung", WIRR, (KEHR[0], False), "43.20", "36.30"),
    ("Claude hält für unklar, was die Regeln kennen, trotz Lesefehler", WIRR.replace("30,10", "30,70"), ([("Grundgebühr", D("30.70"), "unklar"), KEHR[0][1]], False), "43.20", "36.30"),
    ("die Rechnung nennt denselben Lohnanteil ohne Angabe zur Steuer", ANFAHRT + "\nLohnanteil gem. § 35a EStG: 150,00 €", None, "178.50", "150.00"),
    ("eine Position heißt Arbeitslohn", KOPF + "1 Arbeitslohn 120,00\n2 Material 30,00" + STEUER.format("150,00", "28,50", "178,50"), None, "142.80", "120.00"),
    ("der Hinweis auf § 35a nennt keinen Betrag", NUR_ARBEIT + "\nArbeitskosten sind nach § 35a EStG begünstigt.", None, "238.00", "200.00"),
    ("Porto im Briefkopf und Mengen mit Komma sind keine übrigen Beträge", "Porto 0,95\n" + TUER.replace("1 2 Std Arbeitszeit Monteur 60,00 120,00", "1 1,50 Std Arbeitszeit Monteur\n80,00 120,00"), GRIFF, "142.80", "120.00"),
    ("Porto im Briefkopf, der Spaltenkopf steht Zeile für Zeile", "DV 10.26 0,95 Porto\n" + WIRR.replace("Leistungsbezeichnung Anz. Durchf. Betrag EUR", "Betrag EUR\nAnz. Durchf.\nLeistungsbezeichnung"), KEHR, "43.20", "36.30"),
    ("Werkstatt im Briefkopf, Claude liest sicher", "Werkstatt Muster\n" + TUER, GRIFF, "142.80", "120.00"),
    ("der übliche Hinweis auf 20 % und den Höchstbetrag", NUR_ARBEIT + "\n20 % der Lohnkosten, höchstens 1.200 €, können Sie nach § 35a EStG absetzen.", None, "238.00", "200.00"),
    ("der genannte Lohnanteil in vollen Euro passt", NUR_ARBEIT + "\nLohnanteil: 238 €", None, "238.00", "200.00"),
    ("Material mit Mehrwertsteuer steckt nicht in der Arbeit", GETRENNT.replace("3 Material", "3 Material inkl. MwSt"), None, "178.50", "150.00"),
    ("unter der Arbeit steht Ware, Claude liest sicher nur Arbeit", PAUSCHAL.replace("300,00 300,00", "300,00 300,00\nvorhandene Leuchte wieder angebracht"), ja(("Montage pauschal", "300.00", "arbeit")), "357.00", "300.00"),
    *((f"der übliche Hinweis sperrt nicht: {z!r}", NUR_ARBEIT + "\n" + z, None, "238.00", "200.00") for z in (
        "Nach § 35a EStG sind Lohnkosten mit 20 % absetzbar.", "Lohnkosten sind nach § 35a EStG steuerlich absetzbar (20 %).", "Arbeitskosten sind zu 20 % steuerlich absetzbar.",
        "Vom Lohnanteil können Sie 20 % steuerlich geltend machen.", "Vom Lohnanteil können Sie 20 %\nsteuerlich geltend machen.", "Im Rechnungsbetrag sind 19 % MwSt enthalten.",
        "Im Rechnungsbetrag enthaltene Arbeitskosten\nin Höhe von 238,00 EUR", "Alle Preise inkl. Anfahrt.")),
    ("Ersatzteile im Kleingedruckten, Claude ist unsicher", PAUSCHAL + "\nErsatzteile 0555-12345 teile@example.org", ([("Montage pauschal", D("300.00"), "arbeit")], False), "357.00", "300.00"),
    ("Reinigung innen und außen", PAUSCHAL.replace("Montage pauschal", "Glasreinigung innen und außen"), None, "357.00", "300.00"),
    ("ein Satz nennt etwas im Preis, Claude liest sicher nur Arbeit", PAUSCHAL + "\nIm Preis ist die Endreinigung enthalten.", ja(("Montage pauschal", "300.00", "arbeit")), "357.00", "300.00"),
    ("die Steuer ist auf zehn Cent gerundet", KOPF + "1 Arbeitszeit 1 Std 97,10\n2 Material 1,60" + STEUER.format("98,70", "18,80", "117,50"), None, "115.55", "97.10"),
):
    ist = positionen.lies(text, *(claude or ((), False)))
    pruefe(f"Positionen, {was}", (ist.wert, ist.netto), (D(wert), D(netto) if netto else None))

roh = lambda *p, sicher=True: {"Positionen": pruefen.positionen_aus({"liste": [dict(zip(("bezeichnung", "betrag", "art"), e)) for e in p], "sicher": sicher})}  # noqa: E731
GRIFF_ROH = ("Türgriff Messing", "50.00", "material")
GEMISCHT = KOPF + "1 Montagekosten pauschal 300,00 300,00\nMontage der Anlage, incl. Kleinmaterial wie Kabel\n2 Ständer 100,00 100,00" + STEUER.format("400,00", "76,00", "476,00")
for was, text, claude in (
    ("Claude liest nichts und die Regeln kennen die Ware nicht", TUER, None),
    ("Claude ist sich nicht sicher", TUER, (GRIFF[0], False)),
    ("Claude ist unsicher, und eine Bezeichnung nennt ein Gerät", WIRR, ([KEHR[0][0], ("Kehrarbeiten mit Leihgerät", D("6.20"), "arbeit")], False)),
    ("Material steht erst am Ende einer langen Bezeichnung", TUER, roh(("Arbeitszeit Monteur für den Ausbau und Einbau aller Griffe im Haus samt Material", "120.00", "arbeit"), GRIFF_ROH)["Positionen"]),
    ("eine unklare Position", TUER, ja(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Türgriff Messing", "50.00", "unklar"))),
    ("eine Position aus Arbeit und Material", TUER, ja(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Türgriff mit Einbau", "50.00", "gemischt"))),
    ("Kleinmaterial steckt in der Pauschale", GEMISCHT, ja(("Montagekosten pauschal", "300.00", "arbeit"), ("Ständer", "100.00", "material"))),
    ("Claude nennt Material Arbeit", GETRENNT, ja(("Arbeitszeit", "120.00", "arbeit"), ("Anfahrt", "30.00", "fahrt"), ("Material", "50.00", "arbeit"))),
    ("Claude widerspricht den Regeln", GETRENNT, ja(("Arbeitszeit", "120.00", "werkstatt"), ("Anfahrt", "30.00", "fahrt"), ("Material", "50.00", "material"))),
    ("Claude hält für unklar, was die Regeln Arbeit nennen", PAUSCHAL, ja(("Montage pauschal", "300.00", "gemischt"))),
    ("unter dem zeilenweisen Spaltenkopf bleibt ein Betrag übrig", WIRR.replace("Leistungsbezeichnung Anz. Durchf. Betrag EUR", "Betrag EUR\nAnz. Durchf.\nLeistungsbezeichnung\nBürste 12,40"), KEHR),
    ("die Positionen ergeben nicht die Summe", TUER, ja(("Arbeitszeit Monteur", "120.00", "arbeit"))),
    ("ein Betrag steht nicht im Beleg", TUER, ja(("Arbeitszeit", "110.00", "arbeit"), ("Türgriff", "60.00", "material"))),
    ("ein Lesefehler, und nicht alles ist Arbeit", TUER.replace(" 50,00 50,00", " 50,80"), ja(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Türgriff", "50.80", "material"))),
    ("zwei Lesefehler", KEHREN.replace("30,10", "30,70").replace("6,20", "6,90"), ja(("Grundgebühr", "30.70", "arbeit"), ("Kehrarbeiten", "6.90", "arbeit"))),
    ("eine Position fehlt bei Claude", KOPF + "1 Arbeitszeit 1 Std 50,00\n2 Griff 5,00" + STEUER.format("55,00", "10,45", "65,45"), ja(("Arbeitszeit", "50.00", "arbeit"))),
    ("nur Ware", KOPF + "1 Material 100,00" + STEUER.format("100,00", "19,00", "119,00"), ja(("Material", "100.00", "material"))),
    ("zwei Rechnungen hintereinander", NUR_ARBEIT + "\nZähler" + STEUER.format("50,00", "9,50", "59,50"), ja(("Facharbeiterstunden", "120.00", "arbeit"), ("Helferstunden", "80.00", "arbeit"))),
    ("zwei Steuersätze", NUR_ARBEIT + "\n7 % MwSt 3,50", ja(("Facharbeiterstunden", "120.00", "arbeit"), ("Helferstunden", "80.00", "arbeit"))),
    ("ohne Angabe zur Steuer", KOPF + "1 2 Std Arbeitszeit 120,00\nRechnungsbetrag 120,00", ja(("Arbeitszeit", "120.00", "arbeit"))),
    ("nicht begünstigt", NUR_ARBEIT + "\nDie Leistung ist nicht nach § 35a EStG begünstigt.", None),
    ("Werkstattstunden", NUR_ARBEIT.replace("Helferstunden", "Helferstunden Werkstatt"), None),
    ("ein Gerät nach Stunden", NUR_ARBEIT.replace("Helferstunden", "Hebebühne"), None),
    ("Montage von etwas Genanntem", PAUSCHAL.replace("Montage pauschal", "Montage Haustür weiß"), None),
    ("„und“ mit etwas anderem", NUR_ARBEIT.replace("Helferstunden", "Helferstunden und Dichtung"), None),
    ("geliefert und montiert", NUR_ARBEIT.replace("Helferstunden", "Helferstunden, Rahmen geliefert"), None),
    ("leerer Text", "", ja(("Arbeitszeit", "120.00", "arbeit"))),
    ("Stunden neben einer Ware machen sie nicht zu Arbeit", KOPF + "1 Montage Haustür Aluminium weiß 300,00\nMontagedauer ca. 6 Std" + EINS, None),
    ("eine Ware mit Montagezeit", KOPF + "1 Montage Markise Typ Sol 3 h 300,00" + EINS, None),
    ("„24 h erreichbar“ ist keine Arbeitszeit", KOPF + "1 Reparatur Pumpe 300,00\nNotdienst 24 h erreichbar" + EINS, None),
    ("der Betrag gehört zu einer Ware in der Zeile darunter", KOPF + "1 Montage\nHeizungspumpe Wilo 300,00" + EINS, None),
    ("Arbeitszeit mit Kleinteilen", KOPF + "1 Arbeitszeit mit Kleinteilen 300,00" + EINS, None),
    ("Arbeitszeit mit einer neuen Pumpe", KOPF + "1 Arbeitszeit Austausch Pumpe Alpha2 neu 300,00" + EINS, None),
    ("Reinigung im Betrieb des Handwerkers", KOPF + "1 Reinigung Teppich in unserem Betrieb 300,00" + EINS, None),
    ("die Überschrift nennt die Werkstatt", KOPF.replace("\n", "\nWerkstattarbeiten an Ihrem Gartentor\n", 1) + "1 Arbeitszeit 5 Std 300,00" + EINS, None),
    ("die Fußzeile nennt die Werkstatt, Claude ist unsicher", KOPF + "1 Arbeitszeit 5 Std 300,00" + EINS + "\nAusgeführt in unserer Werkstatt", ([("Arbeitszeit", D("300.00"), "arbeit")], False)),
    ("Material ist im Preis enthalten", PAUSCHAL + "\nMaterial ist im Preis enthalten", ja(("Montage pauschal", "300.00", "arbeit"))),
    ("Claude zweifelt an dem, was die Regeln Arbeit nennen", GETRENNT, ([("Arbeitszeit", D("120.00"), "werkstatt"), ("Anfahrt", D("30.00"), "fahrt"), ("Material", D("50.00"), "material")], False)),
    ("Claude zweifelt, und seine Liste geht nicht auf", GETRENNT, ([("Arbeitszeit", D("120.00"), "werkstatt"), ("Anfahrt", D("30.00"), "fahrt")], False)),
    ("Claude nennt die Nettosumme eine Position", TUER, ja(("Arbeitszeit Monteur", "170.00", "arbeit"))),
    ("Claude zählt eine Position dreimal", KOPF + "1 Arbeitszeit 1 Std 50,00\n2 Türgriff 100,00" + STEUER.format("150,00", "28,50", "178,50"), ja(*[("Arbeitszeit", "50.00", "arbeit")] * 3)),
    ("Claude zählt eine Position dreimal, die andere ist verlesen", KOPF + "1 Arbeitszeit 1 Std 50,00\n2 Türgriff 1OO,OO" + STEUER.format("150,00", "28,50", "178,50"), ja(*[("Arbeitszeit", "50.00", "arbeit")] * 3)),
    ("Claude lässt Material weg, und es sieht nach einem Lesefehler aus", KOPF + "1 2 Std Arbeitszeit Monteur 60,00 120,00\n2 Dichtung 4,00 4,00\n3 Eckventil 6,00 6,00" + STEUER.format("130,00", "24,70", "154,70"), ja(("Arbeitszeit Monteur", "120.00", "arbeit"))),
    *((f"die Zeile unter oder über der Arbeit nennt Ware: {z!r}", KOPF + z + EINS, None) for z in (
        "1 Montage 1 300,00 300,00\nLeistung: Lieferung Pumpe\nMenge: 1", "1 Montage 1 300,00 300,00\nLeistung mit Material\nEinheit: psch", "1 Montage 1 300,00 300,00\nBeschreibung: Ersatzteil Ventil\nAnzahl 1",
        "1 Montage 1 300,00 300,00\nLeistung: Gerätemiete\nAnzahl: 1", "1 Montage 1 300,00 300,00\nPos. Leistung Lieferung und Material Anzahl", "1 Montage 1 300,00 300,00\nWaschtisch Keramik weiss mit Armatur",
        "1 Reparatur pauschal wie beschrieben 300,00\nAustausch Pumpe, neue Dichtungen", "Heizungspumpe Muster 25\n1 Montage 1 Stk 300,00 300,00")),
    ("unter der Arbeit steht Ware, und Claude ist unsicher", KOPF + "1 Montage 1 300,00 300,00\nWaschtisch Keramik weiss" + EINS, ([("Montage", D("300.00"), "arbeit")], False)),
    *((f"Material steckt im Preis: {z}", KOPF + "1 Montage pauschal 300,00" + EINS + "\n" + z, ja(("Montage pauschal", "300.00", "arbeit"))) for z in (
        "Die Pauschale beinhaltet sämtliches Material.", "Material im Preis.", "Alle Preise samt Material.", "Die Pauschale beinhaltet\nsämtliches Material.", "Ersatzteile sind enthalten.")),
    *((f"Claude übergeht {z}", KOPF + "1 Arbeitszeit 1 Std 60,00\n2 Anfahrt " + b + "\n" + z + STEUER.format(*summe), ja(("Arbeitszeit", "60.00", "arbeit"), ("Anfahrt", f"{b[:2]}.00", "fahrt"))) for z, b, summe in (
        ("3 Dichtung 10 EUR", "60,00", ("130,00", "24,70", "154,70")), ("3 Dichtung 1O,OO", "60,00", ("130,00", "24,70", "154,70")), ("3 Dichtung 10 EUR", "50,00", ("120,00", "22,80", "142,80")),
        ("3 Dichtung 1O,OO", "50,00", ("120,00", "22,80", "142,80")))),
    *((f"die Rechnung nennt es anders: {z}", NUR_ARBEIT + "\n" + z, None) for z in (
        "Lohnanteil gem. § 35a EStG: 100,00 €", "Lohnanteil: 100,00 EUR", "Enthaltene Lohnkosten 100,00 EUR", "Lohnanteil 2 Std: 100,00 EUR brutto", "Nach § 35a EStG begünstigter Betrag: 100,00 EUR",
        "Begünstigte Arbeitsleistung brutto 100,00 EUR", "Lohnanteil: 0,00 EUR", "Lohnanteil gem. § 35a EStG:\n100,00 €", "Im Rechnungsbetrag von 238,00 € sind 100,00 € Lohnkosten enthalten", "Lohnanteil: 120,00 EUR",
        "Lohnanteil: 119 €", "Lohnanteil: EUR 119", "Lohnanteil: 119 EUR", "Arbeitskosten gemäß § 35a EStG: 119 Euro", "Lohn- und Fahrtkosten 100 €", "Anteil Arbeit: 100,00 EUR", "Lohnaufwand 100,00 EUR", "Arbeitswert 100,00 EUR",
        "Lohnleistungen 100,00 EUR", "Montageanteil brutto 100,00 EUR", "Haushaltsnahe Dienstleistungen: 100,00 EUR", "Haushaltsnahe Dienstleistungen:\n100,00 EUR", "Steuerlich absetzbar: 100,00 EUR", "100,00 EUR\nLohnanteil",
        "Lohnanteil Materialanteil\n119,00 EUR 119,00 EUR", "Der Lohnanteil beträgt 80 % der Gebühr.", "Lohnanteil 20 %",
        "Lohnkostenanteil: 40 %", "Lohnkostenanteil 40%", "Der Lohnkostenanteil beträgt 40 % des Rechnungsbetrags.", "Lohnkosten: 40 %", "Die Lohnkosten betragen 60 % der Rechnungssumme.",
        "Der Lohnanteil beträgt 20 % der Rechnungssumme.", "Der absetzbare Lohnanteil beträgt 20 % der Rechnungssumme.", "Lohnkosten: 19 %", "Darin enthaltene Arbeitskosten\nin Höhe von 300,00 EUR",
        "Darin enthaltene Arbeitskosten\nin Höhe von 120,00 EUR", "Lohnanteil gemäß § 35a EStG\nbeträgt insgesamt 300,00 EUR", "Lohnanteil gemäß § 35a EStG\nbeträgt insgesamt\n300,00 EUR",
        "Im Rechnungsbetrag sind Arbeitskosten von\nrund 300,00 EUR enthalten.", "Lohnkosten 300.- €", "Lohnkosten 300,- €", "Lohnkosten 300,-- €", "Lohnkosten 300.-")),
    *((f"Material steckt in der Arbeit: {z!r}", text, claude) for z in ("Material ist in den Arbeitskosten eingerechnet.", "Kleinmaterial ist in der Arbeitszeit berücksichtigt.", "Ersatzteile sind einkalkuliert.")
      for text in (NUR_ARBEIT + "\n" + z, NUR_ARBEIT.replace("\nPos.", f"\n{z}\nPos.", 1)) for claude in (None, ja(("Facharbeiterstunden", "120.00", "arbeit"), ("Helferstunden", "80.00", "arbeit")))),
    *((f"etwas steckt im Preis, die Regeln allein füllen nicht: {z!r}", text + "\n" + z, claude) for z in (
        "inklusive neuer Mischbatterie", "Im Preis sind Dichtungen und Ventile enthalten.", "Das neue Thermostatventil ist im Preis enthalten.", "Im Pauschalpreis ist die Farbe enthalten.",
        "Die Stunden verstehen sich samt Farbe und Tapete.", "Im Preis enthalten:\nneues Thermostatventil")
      for text, claude in ((NUR_ARBEIT, None), (PAUSCHAL, ([("Montage pauschal", D("300.00"), "arbeit")], False)))),
    ("bei den Positionen steht Material ohne Betrag", NUR_ARBEIT.replace("\nNetto", "\nDas Material stellen wir.\nNetto"), None),
    *((f"Claude kürzt {lang!r} und ist unsicher", KOPF + f"1 {lang} 300,00" + EINS, ([(kurz, D("300.00"), "arbeit")], False)) for lang, kurz in (
        ("Arbeitszeit und Umwälzpumpe", "Arbeitszeit"), ("Montage Gastherme Muster", "Montage"))),
    *((f"das Material steht unter der Zeile mit dem Betrag: {w}", KOPF + f"1 Montage pauschal {w} 300,00\nKleinmaterial" + EINS, ja(("Montage pauschal", "300.00", "arbeit"))) for w in ("inklusive", "inkl.", "und", "mit")),
):
    pruefe(f"Positionen, leer: {was}", positionen.lies(text, *(claude or ((), False))).wert, None)

# Was über der Liste oder im Kleingedruckten steht: Material in der Pauschale sperrt, Steuer und Gewährleistung nicht.
MONTAGE = ja(("Montage pauschal", "300.00", "arbeit"))
GETRENNT = KOPF + "1 Arbeitszeit Monteur 2,00 Std 60,00 120,00\n2 Anfahrtpauschale 1 30,00 30,00\n3 Material 50,00 50,00" + STEUER.format("200,00", "38,00", "238,00")
for was, text, claude, soll in (
    *((f"Material steckt in der Pauschale: {z!r}", PAUSCHAL + "\n" + z, claude, None) for claude in (None, MONTAGE) for z in (
        "Pauschalpreis für Material und Montage.", "Material und Lohn pauschal wie vereinbart.", "Material- und Lohnkosten als Festpreis.", "Für Material und Arbeitszeit berechnen wir pauschal 357,00 EUR.",
        "Das Material ist Teil der Pauschale.", "Die Pauschale deckt auch das Material ab.", "Material wird nicht gesondert berechnet.", "Kleinteile ohne Berechnung.",
        "Der Betrag enthält die MwSt und das Material.", "In diesem Betrag sind Material und MwSt enthalten.", "Der Endbetrag beinhaltet die MwSt, Material und Entsorgung.", "Material, Montage und Anfahrt pauschal.",
        "Pauschalpreis für Material sowie Montage.", "Festpreis Material und Anfahrt und Montage.", "Material wurde nicht in Rechnung gestellt.")),
    *((f"der Betreff nennt die Lieferung: {z!r}", PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), claude, None) for claude in (None, MONTAGE) for z in (
        "Lieferung und Montage einer neuen Umwälzpumpe", "Liefern und Einbauen einer Haustür", "Montage und Lieferung einer Markise", "Erneuerung der Haustür, Material und Montage zum Festpreis", "Für Material und Arbeit berechnen wir pauschal:",
        "Neue Umwälzpumpe geliefert und montiert", "Wir haben eine neue Umwälzpumpe geliefert und eingebaut.", "Lieferung einer neuen Umwälzpumpe und Montage", "Lieferung sowie Montage einer Haustür", "Lieferung der Haustür mit Einbau")),
    *((f"nach Stunden abgerechnet sperrt die Lieferung nicht: {z!r}", ANFAHRT + "\n" + z, None, "178.50") for z in (
        "Zahlbar bei Lieferung, ohne Abzug.", "Zahlung sofort nach Lieferung und Rechnungserhalt.", "Bei Lieferung und Zahlung gelten unsere AGB.", "Lieferung und Ausführung: März 2031")),
    *((f"auch nach Stunden abgerechnet steckt Material im Preis: {z!r}", ANFAHRT + "\n" + z, None, None) for z in (
        "Material ist Teil der Arbeitszeit.", "Das Material ist Teil der Pauschale.", "Material wird nicht gesondert berechnet.", "Die Pauschale deckt auch das Material ab.", "Für Material und Arbeitszeit berechnen wir:",
        "Material und Montage zum Festpreis", "Kleinteile ohne Berechnung.")),
    *((f"Lohn ohne Stunden ist auch eine Pauschale: {name!r}, {z!r}", PAUSCHAL.replace("Montage pauschal 1 300,00", name) + "\n" + z, None, None) for name in ("Arbeitskosten pauschal", "Lohnkosten", "Arbeitslohn", "Montagelohn pauschal", "Montagezeit pauschal") for z in (
        "Das Material ist Teil der Pauschale.", "Lieferung und Montage einer neuen Umwälzpumpe", "Für Material und Arbeitskosten berechnen wir pauschal.")),
    *((f"keine Floskel, sondern eine Lieferung: {z!r}", PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), None, None) for z in (
        "Lieferung und Ausführung: neue Haustür", "Lieferung/Ausführung: neue Haustür", "Lieferung und Rechnung: neue Pumpe", "Lieferung und Leistung: neue Haustür", "Leistung/Lieferung: neue Haustür",
        "Lieferung und Leistung einer neuen Umwälzpumpe", "Nach Lieferung der neuen Pumpe erfolgte der Einbau.", "Gelieferte Ware: Umwälzpumpe", "Neue Pumpe laut Lieferschein Nr. 5",
        "Lieferung und Montage neue Pumpe, Rückfragen Tel. 0151 2345678")),
    *((f"eine Floskel bleibt eine: {z!r}", PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), None, "357.00") for z in (
        "Lieferantennummer: 4711")),
    *((f"auch nach Stunden abgerechnet sperrt jeder Satz zum Material: {z!r}", ANFAHRT + "\n" + z, None, None) for z in (
        "Material im Stundenlohn.", "Das Material steckt im Stundenlohn.", "Material ist im Stundensatz schon drin.", "Das Material\nist Teil der Arbeitszeit.", "Material wird nicht\ngesondert berechnet.", "Ersatzteile können nur kostenlos im Rahmen der Arbeitszeit gestellt werden.",
        "Material berechnen wir nicht gesondert.", "Material wurde nicht in Rechnung gestellt.", "Für Material entstehen keine Mehrkosten.", "Die Stundensätze decken auch das Material.")),
    *((f"hinter einer bekannten Angabe steht noch etwas: {z!r}", text, None, None) for z in (
        "Ersatzteile können nur in aus Kulanz zurück. Material 1 Haustür Eiche", "Ersatzteile können nur in Ausnahmefällen zurückgenommen werden. Material 1 Haustür Eiche", "Ersatzteile können nur in Ausnahmefällen zurückgenommen werden. Kleinteile frei",
        "Material Bezeichnung Menge Einzelpreis Haustür") for text in (PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), ANFAHRT + "\n" + z)),
    *((f"hinter einer bekannten Angabe steht noch eine Lieferung: {z!r}", PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), None, None) for z in (
        "Ersatzteile können nur in ausreichender Form. Lieferung einer Wärmepumpe", "Ersatzteile können nur in Ausnahmefällen zurückgenommen werden. Lieferung einer Wärmepumpe", "Lieferpumpennummer 5", "Kundenhaustürnummer 5 Lieferdatum 03.04.2031")),
    *((f"im Stundensatz steckt etwas Unbekanntes: {z!r}", ANFAHRT + "\n" + z, None, None) for z in (
        "Materia1 im Stundensatz", "Mate-\nrial im Stundensatz", "Im Stundensatz: Ersatz-\nteile", "Ersatz- und Verschleißteile im Stundensatz", "Verbrauchsstoffe im Stundensatz", "Im Stundenlohn steckt auch das Silikon.", "Dübel sind in den Stundensätzen dabei")),
    *((f"Ersatzteile im Kleingedruckten sperren nicht: {z!r}", ANFAHRT + "\n" + z, None, "178.50") for z in (
        "Ersatzteile 0555-12345 teile@example.org", "rsatzteile 0555-12345 ersatzteile@example.org", "Ersatzteile können nur in Ausnahmefällen zurückgenommen werden.",
        "Ersatzteile konnen nur in Aus nah mef all en und unt er Abz ug ein er Bea rbe itu ngs geb ihr zur ick gen omm enw erd en", "Material Bezeichnung Menge Einzelpreis eto", "Material Bezeichnung Menge Einzelpreis Gesamtpreis")),
    *((f"die Ware steht gleich hinter der Floskel: {z!r}", text, None, None) for z in (
        "Leistung und Lieferung einer Wärmepumpe", "Leistung und Lieferung Haustür Eiche", "Leistung und Lieferungen von drei Heizkörpern", "Leistung/Lieferung Markise 3 x 2 m", "Leistungen und Lieferung: 1 Haustür",
        "Leistungs- und Lieferung Umwälzpumpe", "Leistung u. Lieferung der Haustür", "Lieferung und Leistung:\nHaustür Eiche", "Lieferung und Leistung\nHaustür Eiche", "Lieferung und Leistung: 1 Haustür", "Lieferung und Leistung - Haustür Eiche",
        "Lieferung und Leistung: Novoferm Garagentor", "Lieferung und Leistung: im Bad Waschtisch", "Lieferung und Leistung: 03.04.2031 Haustür Eiche", "Lieferung und Leistung am 03.04.2031\n1 Haustür Eiche", "Lieferung und Ausführung: 03.04.2031\nHaustür Eiche",
        "Für die Lieferung und Ausführung stellen wir Ihnen in Rechnung: Haustür Eiche", "Für Lieferung und Leistung stellen wir Ihnen für die Haustür in Rechnung:", "Fragen zur Lieferung: Haustür Eiche", "Material Bezeichnung Wärmepumpe",
        "Lieferdatum: 03.04.2031 Haustür Eiche", "Lieferschein Nr. 5 Haustür Eiche", "Vor Lieferung der Haustür wurde ausgemessen.", "Lieferung Haustür Eiche, Tel. 0151 2345678")
        for text in (PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), PAUSCHAL + "\n" + z)),
    *((f"im Zweifel leer, auch wenn der Satz vielleicht nur eine Floskel ist: {z!r}", PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), None, None) for z in (
        "Leistung und Lieferung: 03.04.2031", "Leistung/Lieferung: März 2031", "Lieferung und Leistung: 03.02.", "Der Zeitpunkt der Lieferung entspricht dem Rechnungsdatum.", "Fragen zur Lieferung: Tel. 0151 2345678", "Lieferung und Leistung: Februar",
        "Für Lieferungen und Leistungen gelten unsere AGB.", "Wir danken für Ihren Auftrag und liefern gern wieder.", "Zahlbar bei Lieferung, ohne Abzug.", "Die gelieferte Ware bleibt bis zur vollständigen Bezahlung unser Eigentum.", "Lieferanschrift: Musterweg 1",
        "Lieferung und Ausführung: März 2031", "Lieferung und Leistung: KW 14", "Lieferung und Leistung vom 03.04. bis 05.04.2031", "Die Lieferung/Ausführung erfolgte am 03.04.2031.", "Unsere Lieferungen/Leistungen stellen wir Ihnen wie folgt in Rechnung:")),
    *((f"die ganze Zeile ist eine bekannte Angabe ohne Ware: {z!r}", PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), None, "357.00") for z in (
        "Leistungs-/Lieferdatum: 03.04.2031", "Lieferdatum entspricht dem Rechnungsdatum", "Rechnungsdatum: 04.04.2031 Lieferdatum: 03.04.2031", "Lieferschein Nr. 5", "Ersatzteile 0555-12345 teile@example.org")),
    *((f"keine bekannte Angabe: {z!r}", PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), None, None) for z in ("Materialnummer: 4711", "Ersatzteile 0555-12345", "Ersatzteile 0555-12345 teile@example.org Haustür")),
    *((f"das Material steht getrennt: {z!r}", text, ja(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Anfahrtpauschale", "30.00", "fahrt"), ("Material", "50.00", "material")), "178.50") for z in (
        "Für Material und Arbeitszeit berechnen wir:", "Für geliefertes Material und Arbeitszeit erlauben wir uns zu berechnen:", "Material und Lohn sind getrennt ausgewiesen.", "Anfahrt kostenlos ab dem zweiten Termin, Material separat.",
        "Die Anfahrt ist Teil der Arbeitszeit, Material extra.") for text in (GETRENNT + "\n" + z, GETRENNT.replace("\nPos.", f"\n{z}\nPos.", 1))),
    *((f"gewöhnliches Kleingedrucktes sperrt nicht: {z!r}", GETRENNT + "\n" + z, None, "178.50") for z in (
        "Der Rechnungsbetrag enthält 19 % MwSt.", "Der Rechnungsbetrag enthält 38,00 EUR Mehrwertsteuer.", "In unseren Preisen ist die gesetzliche Mehrwertsteuer enthalten.", "Im Rechnungsbetrag ist die Mehrwertsteuer bereits enthalten.",
        "Unsere Leistungen beinhalten eine Gewährleistung von 2 Jahren.", "Es gelten unsere AGB einschließlich Eigentumsvorbehalt.", "Der in der Rechnung enthaltene Lohnanteil ist nach § 35a EStG absetzbar.")),
    *((f"eine übliche Floskel zur Lieferung sperrt nicht: {z!r}", PAUSCHAL.replace("\nPos.", f"\n{z}\nPos.", 1), None, "357.00") for z in (
        "Liefer- und Leistungsdatum: 03.02.",
        "Es gelten unsere Liefer- und Zahlungsbedingungen.")),
    ("der Betreff nennt die Lieferung, und das Material steht getrennt", GETRENNT.replace("\nPos.", "\nLieferung und Montage einer Umwälzpumpe\nPos.", 1), None, "178.50"),
    *((f"neben der Steuer steckt Ware im Preis: {z!r}", PAUSCHAL + "\n" + z, None, None) for z in ("Der Preis enthält die Pumpe und 19 % MwSt.", "Im Preis sind Pumpe und Mehrwertsteuer enthalten.", "Die Pauschale enthält eine Umwälzpumpe.",
        "Der Preis enthält 19 % MwSt sowie die neue Pumpe.", "Im Betrag sind die Pumpe und 19 % MwSt enthalten.", "Der Preis enthält die MwSt.\nund die neue Pumpe", "Der Preis enthält die MwSt\nund die neue Pumpe")),
    *((f"so heißt der Lohnanteil auch: {z!r}", NUR_ARBEIT + "\n" + z, None, None) for z in ("Personalkosten: 100,00 EUR", "Dienstleistungsanteil: 100,00 EUR", "Steuerlich berücksichtigungsfähig: 100,00 EUR")),
):
    pruefe(f"Positionen, {was}", positionen.lies(text, *(claude or ((), False))).wert, soll and D(soll))

# So steht es am Beleg. Die Ausschlüsse gelten weiter, auch wenn Claude Positionen nennt.
CLAUDE = roh(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Türgriff Messing", "50.00", "material"))
STUNDEN = roh(("Facharbeiterstunden", "120.00", "arbeit"), ("Helferstunden", "80.00", "arbeit"))
for was, text, claude, handwerk, soll in (
    ("die Notiz nennt gezählte und nicht gezählte Positionen", TUER, CLAUDE, True, ({"Lohnanteil": "142.80"}, [
        "Lohnanteil 142,80 € aus den Positionen für Arbeit: Arbeitszeit Monteur 120,00 €; gerechnet aus 120,00 € netto und 19 % Mehrwertsteuer; nicht gezählt: Türgriff Messing 50,00 € (Material)"])),
    ("die Notiz sagt, wenn alles Arbeit ist", ANFAHRT, {}, True, ({"Lohnanteil": "178.50"}, [
        "Lohnanteil 178,50 € ist der ganze Rechnungsbetrag, nur Arbeit und Fahrt: Arbeitszeit 120,00 € netto, Anfahrt 30,00 € netto"])),
    ("ohne Steuer nennt die Notiz keine", OHNE, {}, True, ({"Lohnanteil": "120.00"}, [
        "Lohnanteil 120,00 € aus den Positionen für Arbeit: Arbeitszeit 120,00 €; nicht gezählt: Material 30,00 € (Material)"])),
    ("Werkstattarbeit steht mit Grund da", TUER, roh(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Griff polieren", "50.00", "werkstatt")), True, ({"Lohnanteil": "142.80"}, [
        "Lohnanteil 142,80 € aus den Positionen für Arbeit: Arbeitszeit Monteur 120,00 €; gerechnet aus 120,00 € netto und 19 % Mehrwertsteuer; nicht gezählt: Griff polieren 50,00 € (Arbeit in der Werkstatt)"])),
    ("steckt vielleicht etwas im Preis, steht der Grund am Beleg", NUR_ARBEIT + "\nIm Pauschalpreis ist die Farbe enthalten.", {}, True, ({}, ["Lohnanteil offen, im Preis steckt vielleicht mehr als Arbeit"])),
    ("die unklare Position steht am Beleg", TUER, roh(("Arbeitszeit Monteur", "120.00", "arbeit"), ("Türgriff Messing", "50.00", "unklar")), True,
     ({}, ["Lohnanteil offen, unklare Position: Türgriff Messing 50,00 €"])),
    ("Arbeit und Material in einer Position stehen am Beleg", GEMISCHT, roh(("Montagekosten pauschal", "300.00", "gemischt"), ("Ständer", "100.00", "material")), True,
     ({}, ["Lohnanteil offen, Arbeit und Material in einer Position"])),
    ("liest Claude sicher einen anderen Lohnanteil, bleibt er offen", ANFAHRT, {"Lohnanteil_netto": ("120.00", True)}, True,
     ({}, ["Lohnanteil offen, die Positionen ergeben 178,50 €, Claude liest 120,00 € netto"])),
    ("derselbe Nettobetrag ist kein Widerspruch", TUER, CLAUDE | {"Lohnanteil_netto": ("120.00", True)}, True, ({"Lohnanteil": "142.80"}, None)),
    ("andere Fächer bleiben leer", NUR_ARBEIT, STUNDEN, False, ({}, [])),
    ("eine Abschlagsrechnung", "1. Abschlagsrechnung\n" + NUR_ARBEIT, STUNDEN, True, ({}, [f"Lohnanteil offen, {lohn.ABSCHLAG}"])),
    *((f"eine {art}", f"{art}\n" + NUR_ARBEIT, STUNDEN, True, ({}, [f"Lohnanteil offen, {lohn.ABSCHLAG}"])) for art in ("1. Teilzahlungsrechnung", "Teilleistungsrechnung")),
    ("mehrere Rechnungen", NUR_ARBEIT + "\nRechnung Nr. 40204", STUNDEN, True, ({}, [f"Lohnanteil offen, {lohn.MEHRERE}"])),
    ("eine Übersicht", "Datum Firma Lohnkosten Rechnungsbetrag\n" + NUR_ARBEIT, STUNDEN, True, ({}, [f"Lohnanteil offen, {lohn.UEBERSICHT}"])),
    ("ein genannter Lohnanteil geht vor", "Lohnanteil brutto 100,00 EUR\n" + NUR_ARBEIT, STUNDEN, True, ({"Lohnanteil": "100.00"}, [])),
    ("eine unbrauchbare Liste zählt nicht", TUER, {"Positionen": pruefen.positionen_aus({"liste": [{"bezeichnung": "x", "betrag": "12", "art": "arbeit"}], "sicher": True})}, True,
     ({}, [f"Lohnanteil offen, {lohn.FEHLT}"])),
):
    neu, notiz = pruefen.lohnanteil(text, claude, None, False, handwerk)
    pruefe(f"am Beleg, {was}", (neu, notiz if soll[1] is not None else None), soll)
pruefe("von Hand Eingetragenes bleibt, die Notiz nennt die Positionen", pruefen.lohnanteil(NUR_ARBEIT, {}, "5.00", False, True), ({}, ["Lohnanteil bleibt 5,00 €, die Positionen ergeben 238,00 €"]))
pruefe("ein geprüfter Beleg bleibt leer", pruefen.lohnanteil(NUR_ARBEIT, {}, None, True, True), ({}, ["Lohnanteil offen, die Positionen ergeben 238,00 €"]))
pruefe("fehlt die Liste in der Antwort, ist sie leer", pruefen.positionen_aus(None), ((), False))
for was, text in (("Beträge", KOPF + "".join(f"{i} Arbeitszeit {i},10\n" for i in range(1, 9000)) + STEUER.format("200,00", "38,00", "238,00")), ("Steuerzeilen", "".join(f"{i},10 19 % MwSt {i},20\n" for i in range(100, 6000))),
                  ("Wörter", KOPF + "inkl und " * 30_000), ("Leerzeichen", KOPF + "1 Arbeitszeit" + " " * 200_000 + "x")):
    beginn = time.process_time()
    pruefe(f"Positionen, 200.000 Zeichen {was}: leer", positionen.lies(text, *STUNDEN["Positionen"]).wert, None)
    pruefe(f"Positionen, 200.000 Zeichen {was}: in wenigen Sekunden", time.process_time() - beginn < 5, True)
sys.exit(f"{fehler} Prüfungen schlagen fehl" if fehler else 0)
PY
