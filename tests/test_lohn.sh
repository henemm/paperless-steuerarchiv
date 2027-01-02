#!/usr/bin/env bash
# Lohnanteil ohne Archiv und ohne Claude: Was lesen die Regeln aus erfundenen Rechnungen, was rechnen sie, und wann lassen sie es?
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import sys
import time
from decimal import Decimal

sys.path[:0] = ["."]
from steuerfelder import lohn, regeln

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
sys.exit(f"{fehler} Prüfungen schlagen fehl" if fehler else 0)
PY
