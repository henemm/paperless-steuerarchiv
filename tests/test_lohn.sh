#!/usr/bin/env bash
# Lohnanteil ohne Archiv und ohne Claude: Was lesen die Regeln aus erfundenen Rechnungen, was rechnen sie, und wann lassen sie es?
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import sys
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
    ("der Lohnanteil ist der ganze Rechnungsbetrag", "Arbeitskosten 595,00 EUR" + NETTO, "595.00"),
    ("netto, Steuer und brutto in einer Zeile: brutto", "Lohnanteil 200,00 EUR 38,00 EUR 238,00 EUR" + NETTO, "238.00"),
    ("brutto und darin enthaltene Steuer", "Lohnanteil 238,00 EUR, darin MwSt 38,00 EUR" + NETTO, "238.00"),
    ("netto und brutto beide genannt: brutto", "Lohnkosten netto 200,00 EUR, brutto 238,00 EUR" + NETTO, "238.00"),
    ("netto und brutto in zwei Zeilen: brutto", "Lohnkosten netto 200,00 EUR\nLohnkosten brutto 238,00 EUR" + NETTO, "238.00"),
    ("der Rechenweg steht in Klammern dahinter", "Im Bruttobetrag sind 238,00 € Lohnkosten enthalten (200,00 € zzgl. 38,00 € Mehrwertsteuer)" + NETTO, "238.00"),
    ("„inkl. MwSt“ steht in der Überschrift darüber", "Material- und Lohnanteile im Endbetrag, inkl. MwSt: Materialanteil: EUR 300,00\nLohnanteil: EUR 238,00" + NETTO, "238.00"),
    ("ohne Mehrwertsteuer (0 %) ist netto gleich brutto", "Arbeitskosten 200,00 EUR\nMaterial 300,00 EUR\nNettosumme 500,00 EUR\nMehrwertsteuer: 0 % EUR 0,00\nEndbetrag 500,00 EUR", "200.00"),
    ("zweimal derselbe Wert", "Lohnanteil brutto 238,00 EUR" + NETTO + "\nLohnanteil nach § 35a EStG brutto 238,00 EUR", "238.00"),
    ("Kleinunternehmer: ohne Mehrwertsteuer ist der Wert der ganze", "Arbeitskosten 200,00 EUR\nRechnungsbetrag 300,00 EUR\nGemäß § 19 UStG wird keine Umsatzsteuer berechnet.", "200.00"),
    ("eine bezahlte Abschlagsrechnung macht daraus keine zweite Rechnung",
     "Schlussrechnung Nr. 2031-118\nabzüglich Abschlagsrechnung Nr. 2031-090 100,00 EUR\nLohnanteil brutto 238,00 EUR" + NETTO, "238.00"),
    ("dieselbe Nummer auf jeder Seite ist eine Rechnung", "Rechnung Nr. 2031-118\nLohnanteil brutto 238,00 EUR\nRechnung Nr. 2031-118 Seite 2" + NETTO, "238.00"),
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
    ("Lohn und Material ergeben die Nettosumme", "Arbeitskosten 200,00 EUR\nMaterial 300,00 EUR" + NETTO, "238.00", "200.00", "19"),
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
    ("der Rechenweg in Klammern geht nicht auf", "Im Bruttobetrag sind 238,00 € Lohnkosten enthalten (200,00 € zzgl. 48,00 € Mehrwertsteuer)" + NETTO, lohn.FEHLT),
    ("eine Lohnzeile darüber mit eigenem Betrag ist keine Überschrift", "Lohnkosten brutto 238,00 EUR\nLohnkosten 150,00 EUR" + NETTO, lohn.VERSCHIEDEN),
    ("netto ohne Satz auf dem Beleg", "Lohnkosten netto 200,00 EUR\nNettobetrag 500,00 EUR", lohn.OHNE_SATZ),
    ("netto mit zwei Sätzen", "Lohnkosten netto 200,00 EUR\n7 % MwSt 14,00 EUR\n19 % MwSt 38,00 EUR", lohn.OHNE_SATZ),
    ("Summen, die nicht zum Satz passen", "Lohnkosten netto 200,00 EUR\nNettobetrag 500,00 EUR\n19 % MwSt\nRechnungsbetrag 605,00 EUR", lohn.STIMMT_NICHT),
    ("mehr als der Rechnungsbetrag", "Lohnanteil brutto 695,00 EUR" + NETTO, lohn.STIMMT_NICHT),
    ("zwei verschiedene Lohnanteile", "Lohnanteil brutto 238,00 EUR\nLohnanteil brutto 119,00 EUR" + NETTO, lohn.VERSCHIEDEN),
    ("netto und brutto passen nicht zusammen", "Lohnkosten netto 200,00 EUR\nLohnkosten brutto 300,00 EUR" + NETTO, lohn.VERSCHIEDEN),
    ("mehrere Rechnungen in einem Beleg", "Rechnung Nr. 2031-118\nLohnanteil brutto 238,00 EUR" + NETTO + "\nRechnung Nr. 2031-204\nRechnungsbetrag 80,00 EUR", lohn.MEHRERE),
    ("auch mit „Rechnungsnummer“", "Rechnungsnummer: 40118\nLohnanteil brutto 238,00 EUR\nRechnungsnummer: 40204", lohn.MEHRERE),
    ("eine Übersicht über Rechnungen", "Firma Datum Betrag Lohnanteil\nMusterbau 03.03.2031 595,00 238,00\nLohnanteil brutto 238,00", lohn.UEBERSICHT),
    ("ein Angebot", "Angebot Nr. 77\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("ein Kostenvoranschlag", "Kostenvoranschlag\nLohnanteil brutto 238,00 EUR" + NETTO, lohn.KEINE),
    ("ein Regiebericht", "Regiebericht Nr. 12\nLohnkosten brutto 238,00 EUR", lohn.KEINE),
    ("eine Gutschrift zu einer Rechnung", "Gutschrift\nzu Rechnung 2031-118\nLohnanteil brutto 238,00 EUR", lohn.KEINE),
    ("eine Lohnsteuerbescheinigung", "Ausdruck der elektronischen Lohnsteuerbescheinigung für 2031\nArbeitslohn brutto 48.000,00", lohn.KEINE),
):
    pruefe(was, lohn.lies(text), lohn.Lohn(grund=grund))

pruefe("die Steuerfelder nennen den gerechneten Wert", regeln.lies("Lohnkosten netto 200,00 EUR" + NETTO).get("Lohnanteil"), "238.00")
pruefe("bei mehreren Rechnungen nennen sie keinen", regeln.lies("Rechnung Nr. 40118\nLohnanteil brutto 238,00 EUR\nRechnung Nr. 40204").get("Lohnanteil"), None)
sys.exit(f"{fehler} Prüfungen schlagen fehl" if fehler else 0)
PY
