#!/usr/bin/env bash
# Prüft den Abgleich von Umsätzen und Belegen mit erfundenen Zahlungen, ohne Docker, ohne Archiv und ohne Bank.
set -euo pipefail
cd "$(dirname "$0")/.."

ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT

PYTHONDONTWRITEBYTECODE=1 python3 - "$ARBEIT" <<'PY'
import json, resource, subprocess, sys
from datetime import date, timedelta
from pathlib import Path

sys.path[:0] = ["scripts", "bank"]
import ablage
import abgleich
from abgleich import Beleg, Umsatz

arbeit = Path(sys.argv[1])
TAG = date(2031, 3, 10)


def pruefe(bedingung, was):
    if not bedingung:
        sys.exit(f"FEHLT {was}")


def gut(was):
    print("ok  ", was)


def beleg(nummer=1, betrag=11900, tag=TAG, absender="Malerbetrieb Sonnenschein GmbH", text="Rechnungsnummer: RE-2031-0815", art="Rechnung", fach=None):
    return Beleg(nummer, tag, betrag, absender, art, fach, text)


def zahlung(nummer=1, betrag=11900, tage=5, name="Malerbetrieb Sonnenschein", zweck="", eingang=False, wert=None):
    tag = TAG + timedelta(days=tage)
    return Umsatz(nummer, tag, wert or tag, betrag, eingang, name, zweck)


def erwarte(was, belege, umsaetze, *soll):
    ist = abgleich.ordne(belege, umsaetze)
    ist = [(t.stufe, t.grund, tuple(z.nummer for z in t.zahlungen)) for t in (ist[b.nummer] for b in belege)]
    for (stufe, grund, nummern), s in zip(ist, soll, strict=True):
        pruefe(stufe == s[0] and (len(s) < 2 or nummern == s[1]) and (len(s) < 3 or grund == s[2]), f"{was}: {ist} statt {soll}")


# --- Stufe 1: Betrag und Nummer ---
fremd = dict(name="Abrechnungsstelle Nord")
erwarte("Rechnungsnummer", [beleg()], [zahlung(zweck="RE 2031 0815 danke", **fremd)], (1, (1,)))
erwarte("Nummer als Teil einer längeren", [beleg(text="Rechnungsnummer: 20310815")], [zahlung(zweck="920310815", **fremd)], (3,))
erwarte("anderer Betrag, gleiche Nummer", [beleg()], [zahlung(betrag=11901, zweck="RE-2031-0815", **fremd)], (0,))
erwarte("zu kurze Nummer", [beleg(text="Rechnung Nr. 17")], [zahlung(zweck="Rechnung 17", **fremd)], (3,))
erwarte("ein Datum ist keine Nummer", [beleg(text="Rechnungsnummer: 10.03.2031")], [zahlung(zweck="vom 10.03.2031", **fremd)], (3,))
erwarte("Rechnungsnummer auch nach 60 Tagen", [beleg()], [zahlung(tage=90, zweck="RE-2031-0815", **fremd)], (1,))
kunde = "Kundennummer 4711 0815"
erwarte("Kundennummer", [beleg(text=kunde)], [zahlung(zweck="KD 47110815", **fremd)], (1,))
erwarte("Kundennummer, jeden Monat derselbe Betrag", [beleg(text=kunde)],
        [zahlung(n, tage=5 + 30 * n, zweck="KD 47110815", **fremd) for n in range(3)], (3,))
for tage, stufe in ((-32, 0), (-31, 1), (400, 1), (401, 0)):
    erwarte(f"Rechnungsnummer, Zahlung nach {tage} Tagen", [beleg()], [zahlung(tage=tage, zweck="RE-2031-0815", **fremd)], (stufe,))
erwarte("Nummer mit angehängter Stelle", [beleg(text="Rechnungsnummer: 123456")], [zahlung(zweck="123456-2", **fremd)], (3,))
erwarte("Nummer aus lauter Bruchstücken", [beleg(text="Rechnungsnummer: 20310399")], [zahlung(zweck="20 31 03 99", **fremd)], (3,))
erwarte("Postleitzahl nach leerem Feld", [beleg(text="Kundennummer:\n12345 Musterstadt")], [zahlung(zweck="12345 Musterstadt", **fremd)], (3,))
beide = "Rechnungsnummer: 2031003\nKundennummer: 111111"
erwarte("eigene Kundennummer, andere Rechnung", [beleg(text=beide)], [zahlung(zweck="Kd 111111 Rg 2031002", **fremd)], (3, (1,), "andere Nummer"))
erwarte("eigene Kundennummer und Rechnung", [beleg(text=beide)], [zahlung(zweck="Kd 111111 Rg 2031003", **fremd)], (1,))
erwarte("beide Nummern gleich lang, nur der Kunde genannt", [beleg(text="Rechnungsnummer: 222222\nKundennummer: 111111")], [zahlung(zweck="Kd 111111", **fremd)], (1,))
for zusatz in ("123456 2", "123456A", "123456 02", "123456 - 2", "123456_2", "123456+2", "123456-A", "123456 A", "123456/A1", "1 123456", "123456–2", "123456 — 2", "123456\n2", "123456\u00a02"):
    erwarte(f"{zusatz} ist eine andere Nummer", [beleg(text="Rechnungsnummer: 123456")], [zahlung(zweck=zusatz, **fremd)], (3,))
for zweck in ("123456DATUM 10.03.2031", "RE 123456 v. 10.03.2031", "123456 - 10.03.2031", "123456 f. Malerarbeiten"):
    erwarte(f"{zweck} nennt die ganze Nummer", [beleg(text="Rechnungsnummer: 123456")], [zahlung(zweck=zweck, **fremd)], (1,))
for ort in ("12345 MUSTERSTADT", "12345\nMusterstadt"):
    erwarte("Postleitzahl, anders geschrieben", [beleg(text=f"Kundennummer: {ort}")], [zahlung(zweck="12345 Musterstadt", **fremd)], (3,))
for danach in ("\nDatum: 10.03.2031", "\n\nGuten Tag Frau Beispiel,"):
    erwarte("fünfstellige Kundennummer am Zeilenende", [beleg(text=f"Kundennummer: 12345{danach}")], [zahlung(zweck="Kunde 12345", **fremd)], (1,))
gut("Stufe 1 braucht gleichen Betrag und eine ganze Rechnungs- oder Kundennummer")

# Steht bei der richtigen Nummer, dass es nur ein Teil ist, zählt auch derselbe Betrag nicht als sicher.
for zweck in ("123456 Teil 2", "123456, Teilzahlung", "2. Rate zu 123456", "RE 123456 1. Abschlag", "Abschlagsrechnung 2 RE 123456", "123456 Teil II", "II. Teil 123456", "123456 (2)", "123456 (AB)", "123456-AB", "123456 II",
              "Anzahlung 123456", "123456 Restzahlung", "3 von 4, 123456", "Ratenzahlung 123456", "Rate1 123456", "Schlussrate 123456", "Abschlagsbetrag 123456", "Akonto 123456", "a conto 123456",
              "Teilbetr. 123456", "Teilzlg 123456", "Anz. 123456", "Restsumme 123456", "Rest 123456", "123456 Teil B", "123456 Teil zwei", "123456 (1/2)", "Storno 123456",
              "Teil-Zahlung 123456", "Teilzahlg 123456", "Teilzahl. 123456", "Restzahlg 123456", "Ratenz. 123456", "Haelfte von 123456", "123456 Hälfte", "123456 Teil1v2",
              "Teilz. 123456", "TZ 123456", "Teilleistung 123456", "123456 teilweise", "Restl. Betrag 123456", "restlicher Betrag 123456", "Restforderung 123456", "123456 (Teil)",
              "123456 TZ2", "123456 Teil-2", "123456 Teil/2", "123456 Teil- zahlung", "123456 Teilrg", "Restrechnung 123456",
              "123456 Teil - 2", "123456 Teil - Zahlung", "TZ2 - 123456", "TZ-123456", "RE TZ-123456", "123456 TZ-500 EUR", "123456 TZ-100", "123456 TZ2-150,00", "123456 TZ1/2031", "123456 TZ.2031", "123456 TZ1-001",
              *(f"123456 Teil{strich}2" for strich in " – | — |\u2010|\u2011|\u2212|_|.|: | + | #|  -  |\n|\t|\u00a0| Nr. | (|\u00ad ".split("|")), "123456_Teil 2", "123456_TZ", "123456 Rate_2",
              "123456 Teil\nZahlung", "123456 Teil\tZahlung", "123456 Teil\u00a0Zahlung", "123456 Teil – Zahlung", "123456 2.-Teil", "2ter Teil 123456", "zweiter Teil 123456", "123456 Teil-B", "123456 Teil - B",
              "Teilbeitrag 123456", "Teilausgleich 123456", "Teilüberweisung 123456", "Teilueberweisung 123456", "Zwischenzahlung 123456", "Zwischenrechnung 123456", "123456 Tlg. 2", "123456 Teil,2", "123456 Teil;2", "123456 Teil=2", "123456 Teil, Zahlung",
              "123456 Ha\u0308lfte", "123456–AB"):
    erwarte(f"{zweck} ist nur ein Teil", [beleg(text="Rechnungsnummer: 123456")], [zahlung(zweck=zweck, **fremd)], (3, (1,), "andere Nummer"))
    erwarte(f"{zweck} macht auch den Namen unsicher", [beleg(text="Rechnungsnummer: 123456")], [zahlung(zweck=zweck)], (3, (1,), "andere Nummer"))
for zweck in ("123456 Malerarbeiten", "RE 123456 v. 10.03.", "123456 Ersatzteil 12", "123456 Urteil", "123456-Bau GmbH", "123456 (Malerarbeiten)", "123456 Karate 2", "123456 Restaurant", "123456 Beratung", "123456 Teil der Fassade", "123456 Konto 7", "123456 Teilerneuerung", "123456 Restaurierung", "123456 Küche", "123456-Küche",
              "123456 Teile", "123456 KFZ Teile", "123456 TEILE", "123456 Teile und Montage", "123456 Teilekatalog", "AZ 123456", "123456 Restposten", "123456 Bauteil-2", "123456 – Malerarbeiten",
              "123456\nMalerarbeiten", "123456 Teil – der Fassade", "123456 Teil-Nr. 4711", "123456 Zwischendecke", "123456 Zwischenraum 2", "123456 Teil, Montage", "123456 Ersatzteil – 12", "123456 Ku\u0308che", "Rechnung\u00a0123456"):
    erwarte(f"{zweck} meint die ganze Rechnung", [beleg(text="Rechnungsnummer: 123456")], [zahlung(zweck=zweck, **fremd)], (1, (1,), "Rechnungsnummer"))
for zweck in ("TZ24-00815", "TZ24 00815", "TZ24–00815", "TZ 24-00815", "TZ2400815"):
    erwarte(f"„TZ“ gehört zur eigenen Nummer ({zweck})", [beleg(text="Rechnungsnummer: TZ24-00815")], [zahlung(zweck=f"Rechnung {zweck}", **fremd)], (1, (1,), "Rechnungsnummer"))
erwarte("„TZ“ neben der eigenen Nummer mit „TZ“", [beleg(text="Rechnungsnummer: TZ24-00815")], [zahlung(zweck="TZ24-00815 TZ-100", **fremd)], (3, (1,), "andere Nummer"))
erwarte("eine Teilzahlung mit Kürzel", [beleg(text="Rechnungsnummer: RE-2031-0815")], [zahlung(zweck="RE-2031-0815 TZ-100", **fremd)], (3, (1,), "andere Nummer"))
erwarte("Herkunft Kundennummer", [beleg(text=kunde)], [zahlung(zweck="KD 47110815", **fremd)], (1, (1,), "Kundennummer"))
erwarte("Postleitzahl mit abgekürztem Ort", [beleg(text="Kundennummer: 12345 St. Muster")], [zahlung(zweck="12345 St. Muster", **fremd)], (3,))
gut("ein Zusatz wie „Teil 2“ macht die richtige Nummer unklar")
# Wer die Nummer nennt, geht vor: Der Name allein macht daneben nichts sicher, weder beim selben Beleg noch bei einem anderen.
mit_nummer, ohne_nummer = beleg(text="Rechnungsnummer: 123456"), beleg(2, text="")
for zweck in ("123456 Teilzahlung", "123456 Zwischenzahlung"):
    erwarte(f"{zweck}, daneben eine Zahlung nur mit Namen", [mit_nummer], [zahlung(zweck=zweck, **fremd), zahlung(2, tage=9, zweck="Danke")], (3, (1,), "andere Nummer"))
for zweck in ("123456Teilzahlung", "123456Zwischenzahlung", "123456tlg"):
    erwarte(f"{zweck} gehört keinem anderen Beleg", [mit_nummer._replace(absender="Jemand Anderes"), ohne_nummer], [zahlung(zweck=zweck)], (3, (1,), "andere Nummer"), (3, (1,)))
erwarte("zwei Zahlungen mit der Nummer, eine nur mit Namen", [mit_nummer], [zahlung(zweck="123456", **fremd), zahlung(2, tage=30, zweck="123456", **fremd), zahlung(3, tage=9, zweck="Danke")], (3, (1, 2)))
gut("neben einer Zahlung mit der Nummer macht der Name allein nichts sicher")

# --- Stufe 2: Betrag, Name, Zeitraum, beides einmalig ---
ohne = dict(text="Vielen Dank")
erwarte("Name und Betrag", [beleg(**ohne)], [zahlung()], (2, (1,)))
erwarte("Umlaut anders geschrieben", [beleg(absender="Bäckerei Müßig", **ohne)], [zahlung(name="BAECKEREI MUESSIG")], (2,))
erwarte("Name nur im Verwendungszweck", [beleg(**ohne)], [zahlung(name="Zahldienst", zweck="Ihr Einkauf bei Malerbetrieb Sonnenschein")], (2,))
erwarte("nur die Rechtsform ist gleich", [beleg(absender="Blau GmbH", **ohne)], [zahlung(name="Rot GmbH")], (3,))
erwarte("ein Wort von zweien reicht nicht", [beleg(absender="Stadtwerke Musterstadt", **ohne)], [zahlung(name="Zahnarzt Musterstadt")], (3,))
erwarte("ein Wort im anderen", [beleg(absender="Rose", **ohne)], [zahlung(name="Roseneck")], (3,))
for absender, name in (("Sparkasse Bad Musterstadt", "Stadtkasse Bad Musterstadt"), ("Dr. Müller", "Klaus Müller"), ("Bauer", "Baur"), ("Erika Bauer", "Bauer"), ("M. Muster", "K. Muster"), ("E. Muster", "V. Muster"),
                       ("Muster GmbH", "Dr. Muster"), ("Muster Service GmbH", "Frau Muster"), ("Stadtwerke Bad Musterstadt", "Bad Musterstadt")):
    erwarte(f"{absender} ist nicht {name}", [beleg(absender=absender, **ohne)], [zahlung(name=name)], (3, (1,), "ohne Name"))
erwarte("ein Buchstabe im Zweck ist keine Initiale", [beleg(absender="M. Muster", **ohne)], [zahlung(name="K. Muster", zweck="Zaun 12 m")], (3, (1,), "ohne Name"))
erwarte("Initiale im Namen", [beleg(absender="M. Muster", **ohne)], [zahlung(name="Muster M")], (2,))
erwarte("Titel nur auf dem Beleg", [beleg(absender="Dr. med. Erika Muster", **ohne)], [zahlung(name="Erika Muster")], (2,))
erwarte("Verein ohne Rechtsform", [beleg(absender="Musterwald e. V.", **ohne)], [zahlung(name="Musterwald")], (2,))
erwarte("nur Allerweltswörter mehr", [beleg(absender="Deutsche Blau GmbH", **ohne)], [zahlung(name="Blau")], (2,))
erwarte("zusammengeschrieben", [beleg(absender="Grün Garten", **ohne)], [zahlung(name="GRUENGARTEN")], (2,))
erwarte("Rechnungsnummer einer anderen Rechnung", [beleg()], [zahlung(zweck="RE-2031-0999")], (3, (1,), "andere Nummer"))
erwarte("Kundennummer eines anderen Vertrags", [beleg(text="Kundennummer 111111")], [zahlung(zweck="KD 222222")], (3, (1,), "andere Nummer"))
for nummer, zweck in (("RE-2031-0815", "Rechnung 2031-0999"), ("RE-2031-0815", "RG-2031-0999"), ("2031-999", "2031-1000"), ("815123 1 von 2", "Rechnung 815999"),
                      ("20315 Datum: 10.03.2031", "Rechnung 20399"), ("20315 Seite 1", "Rechnung 20399"), ("2031003", "2031002/111111"), ("2031003", "111111-2031002"), ("2031003", "2031002-1")):
    erwarte(f"{zweck} statt {nummer}", [beleg(text=f"Rechnungsnummer: {nummer}")], [zahlung(zweck=zweck)], (3, (1,), "andere Nummer"))
erwarte("am 60. Tag", [beleg(**ohne)], [zahlung(tage=60)], (2,))
erwarte("am 61. Tag", [beleg(**ohne)], [zahlung(tage=61)], (0,))
erwarte("vor dem Beleg", [beleg(**ohne)], [zahlung(tage=-1)], (0,))
erwarte("zwei Zahlungen", [beleg(**ohne)], [zahlung(1), zahlung(2, tage=20)], (3, (1, 2), "mehrere Treffer"))
erwarte("zwei Belege", [beleg(1, **ohne), beleg(2, **ohne)], [zahlung()], *[(3, (1,), "zwei Belege für eine Zahlung")] * 2)
# Die passende Zahlung lag einen Tag vor der Rechnung, im Zeitraum liegt nur die des nächsten Monats.
erwarte("monatlich gleicher Betrag", [beleg(**ohne)], [zahlung(1, tage=-1), zahlung(2, tage=29)], (3, (2,), "wiederkehrender Betrag"))
# Der Doppelgänger ohne lesbare Nummer darf nicht die Zahlung des nächsten Monats bekommen.
erwarte("Foto derselben Rechnung", [beleg(1), beleg(2, **ohne)], [zahlung(1, zweck="RE-2031-0815"), zahlung(2, tage=35)], (1, (1,)), (3,))
erwarte("dieselbe Rechnung zweimal", [beleg(1), beleg(2)], [zahlung(zweck="RE-2031-0815")], (3,), (3,))
erwarte("ohne Absender", [beleg(absender=None, **ohne)], [zahlung()], (3, (1,), "ohne Name"))
erwarte("Zahlung schon über die Nummer vergeben", [beleg(1), beleg(2, **ohne)], [zahlung(zweck="RE-2031-0815")], (1, (1,)), (3, (1,), "zwei Belege für eine Zahlung"))
erwarte("ohne Datum", [beleg(tag=None, **ohne)], [zahlung()], (3, (1,), "ohne Belegdatum"))
erwarte("ein Beleg ohne Datum will dieselbe Zahlung", [beleg(1, **ohne), beleg(2, tag=None, **ohne)], [zahlung()], (3, (1,)), (3, (1,)))
erwarte("ohne Datum, mit Rechnungsnummer", [beleg(tag=None)], [zahlung(zweck="RE-2031-0815")], (1,))
erwarte("ohne Betrag", [beleg(betrag=None)], [zahlung(zweck="RE-2031-0815")], (0,))
gut("Stufe 2 braucht Betrag, Name und Zeitraum, und beides nur einmal")

# --- Eingänge ---
erwarte("Geld kam herein", [beleg(**ohne)], [zahlung(eingang=True)], (0,))
erwarte("Erstattung", [beleg(text="Ihre Erstattung")], [zahlung(eingang=True)], (3, (1,), "Eingang"))
erwarte("Gutschrift auf Englisch", [beleg(text="Credit note")], [zahlung(eingang=True)], (3, (1,), "Eingang"))
erwarte("Erstattung mit Nummer", [beleg(text="Erstattung zu Kassenzeichen 99887766")], [zahlung(eingang=True, zweck="99887766")], (3, (1,), "Eingang"))
erwarte("Rückzahlung eines Darlehens", [beleg(text="Erstattung")], [zahlung(eingang=True, zweck="Rückzahlung Darlehen Rate 3")], (0,))
for abstand in (" ", "\n"):
    erwarte("Gutschrift auf dem Konto des Absenders", [beleg(text=f"Zahlbar bis zur Gutschrift{abstand}auf unserem Konto. Rechnungsnummer: RE-2031-0815")],
            [zahlung(eingang=True, zweck="RE-2031-0815")], (0,))

# Ob der Beleg eine Erstattung ist oder sie nur nebenbei erwähnt, lässt sich am Text nicht sicher unterscheiden.
RE = "Rechnungsnummer: RE-2031-0815\n"
herein = zahlung(eingang=True, zweck="RE-2031-0815")
for text in ("Bitte überweisen. Ein Guthaben erstatten wir.", "Falls Sie kündigen, erfolgt eine Erstattung.", "Bei Widerruf volle Rückzahlung.", "Bei Rücktritt erstatten wir den Betrag.",
             "Im Falle einer Überzahlung erfolgt die Erstattung.", "Guthaben werden mit der nächsten Rechnung verrechnet.", "Gutschrift", "Ihr Guthaben überweisen wir auf Ihr Konto."):
    erwarte(f"Eingang bei „{text}“", [beleg(text=RE + text)], [herein], (3, (1,), "Eingang"))
gut("Eingänge sind nie sicher, die Rückzahlung eines Darlehens ist keine Einnahme")

# Kommt das Geld zurück, ist die Rechnung nicht bezahlt.
hinaus = zahlung(zweck="RE-2031-0815", **fremd)
for was, rueck in (("Nummer", dict(zweck="Retoure RE-2031-0815", name="Bank")), ("Empfänger der Zahlung", dict(**fremd)), ("Absender des Belegs", {}), ("Rücklastschrift", dict(name="Bank", zweck="Ruecklastschrift")),
                   *((wort, dict(name="Bank", zweck=wort)) for wort in ("Rueckbuchung", "Rückbelastung", "SEPA Reject", "Zurueck: Konto erloschen")),
                   ("Retoure nach langer Zeit", dict(zweck="RE-2031-0815", name="Bank", tage=300))):
    erwarte(f"zurück, erkennbar an: {was}", [beleg()], [hinaus, zahlung(2, eingang=True, **{"tage": 7, **rueck})], (3, (1,), "Geld kam zurück"))
erwarte("zurück, nur der Name passte", [beleg(**ohne)], [zahlung(), zahlung(2, tage=7, eingang=True)], (3, (1,), "Geld kam zurück"))
for was, anderes in (("anderer Betrag", dict(betrag=11800)), ("schon vorher", dict(tage=4)), ("jemand anderes", dict(name="Erika Beispiel", zweck="Danke"))):
    erwarte(f"Eingang, aber {was}", [beleg()], [hinaus, zahlung(2, eingang=True, **{"tage": 7, **anderes})], (1, (1,)))
gut("kommt eine Zahlung zurück, gilt sie nicht als sicher")

# --- Stufe 3: Skonto, Abschläge, Sammelzahlung ---
skonto = dict(betrag=100000, text="Zahlbar in 30 Tagen, bei Zahlung in 10 Tagen 2 % Skonto")
erwarte("Skonto gezogen", [beleg(**skonto)], [zahlung(betrag=98000)], (3, (1,), "Skonto"))
erwarte("Skonto angeboten, voll gezahlt", [beleg(**skonto)], [zahlung(betrag=100000)], (2,))
erwarte("kein Skonto angeboten", [beleg(betrag=100000, **ohne)], [zahlung(betrag=98000)], (0,))
erwarte("Skonto, fremder Name", [beleg(**skonto)], [zahlung(betrag=98000, **fremd)], (0,))
raten = [zahlung(1, 50000, 3), zahlung(2, 30000, 20), zahlung(3, 20000, 45)]
erwarte("drei Abschläge", [beleg(betrag=100000, **ohne)], raten, (3, (1, 2, 3), "mehrere Zahlungen"))
erwarte("Abschläge, ein Cent fehlt", [beleg(betrag=100001, **ohne)], raten, (0,))
erwarte("Abschläge, ein fremder Name", [beleg(betrag=100000, **ohne)], [*raten[:2], zahlung(3, 20000, 45, **fremd)], (0,))
erwarte("Nachzahlung plus laufender Beitrag", [beleg(betrag=25000, text="Nachzahlung 250,00 €\nIhr neuer Beitrag 80,50 €")],
        [zahlung(betrag=33050)], (3, (1,), "Sammelzahlung"))
erwarte("eine Zahlung für zwei Rechnungen", [beleg(1, 10000, **ohne), beleg(2, 5000, TAG + timedelta(days=2), **ohne)],
        [zahlung(betrag=15000)], (3, (1,), "Sammelzahlung"), (3, (1,), "Sammelzahlung"))
erwarte("Sammelzahlung, ein Cent daneben", [beleg(1, 10000, **ohne), beleg(2, 5000, **ohne)], [zahlung(betrag=15001)], (0,), (0,))
gut("Skonto, Abschläge und Sammelzahlungen bleiben Vorschläge, und die Summe muss stimmen")

# --- Nulllinie ---
null = abgleich.nulllinie([beleg(**ohne)], [zahlung(**fremd)])
pruefe({n: z.nummer for n, z in null.items()} == {1: 1}, "die Nulllinie nimmt Betrag und Zeitraum")
pruefe(not abgleich.nulllinie([beleg(**ohne)], [zahlung(1), zahlung(2, **fremd)]), "die Nulllinie ist nur mit einer Zahlung entschieden")
pruefe(not abgleich.nulllinie([beleg(**ohne)], [zahlung(eingang=True)]), "ein Eingang bezahlt auch in der Nulllinie keine Rechnung")
gut("die Nulllinie kennt nur Betrag, Richtung und Zeitraum")

# --- Was am Beleg eingetragen würde ---
spaeter = zahlung(99, betrag=1, tage=300, name="Kiosk")
frueher = zahlung(98, betrag=2, tage=-1, name="Kiosk")


def plane(was, soll, b, *umsaetze):
    ist = abgleich.plan([b], [frueher, *umsaetze])
    pruefe(ist == soll, f"{was}: {ist} statt {soll}")


ohne_art = dict(beleg=1, umsatz=1, tag="2031-03-15", wertstellung=None, art=None, stufe=1, grund="Rechnungsnummer", warten=False)
plane("Rechnungsnummer zählt sofort", [ohne_art], beleg(), zahlung(zweck="RE-2031-0815"))
plane("unklar steht nicht im Plan", [], beleg(**ohne), zahlung(1), zahlung(2), spaeter)
plane("vor dem ältesten Umsatz", [], beleg(tag=TAG - timedelta(days=2)), zahlung(zweck="RE-2031-0815"))
plane("keine Rechnung", [], beleg(art="Vertrag"), zahlung(zweck="RE-2031-0815"))
for tage, warten in ((104, True), (105, False)):
    neueste = zahlung(99, betrag=1, tage=tage, name="Kiosk")
    plane(f"Name, letzter Umsatz nach {tage} Tagen", [ohne_art | dict(stufe=2, grund="Name", warten=warten)], beleg(**ohne), zahlung(), neueste)
    plane(f"Kundennummer, letzter Umsatz nach {tage} Tagen", [ohne_art | dict(grund="Kundennummer", warten=warten)], beleg(text=kunde), zahlung(zweck="KD 47110815"), neueste)
plane("Buchung und Wertstellung in zwei Jahren", [ohne_art | dict(tag="2032-01-02", wertstellung="2031-12-31")], beleg(), zahlung(tage=298, wert=date(2031, 12, 31), zweck="RE-2031-0815"))
plane("Wertstellung im selben Jahr", [ohne_art], beleg(), zahlung(wert=TAG, zweck="RE-2031-0815"))
# Ohne Belegdatum zählt der Tag des Einlesens: Eine Rechnung, die am selben Tag ankam, hat sonst kein Zeitfenster.
plane("ohne Belegdatum", [], beleg(tag=None), zahlung(zweck="RE-2031-0815"))
for tage, soll in ((-32, []), (-31, [ohne_art]), (400, [ohne_art]), (401, [])):
    plane(f"ohne Belegdatum, {tage} Tage nach dem Einlesen gezahlt", soll, beleg(tag=None)._replace(gelesen=date(2031, 3, 15) - timedelta(days=tage)), zahlung(zweck="RE-2031-0815"))
gut("der Plan nennt nur Sicheres, wartet ohne Rechnungsnummer ab und lässt den Jahreswechsel offen")

# Was der Beleg über die Zahlungsart sagt, zählt nicht: Ob er um Überweisung bittet oder abbucht, lässt sich aus seinem Text nicht sicher lesen.
for zweck, name, art in (
        ("", "PayPal Europe", "Onlinedienst"), ("Klarna Bestellung", "Laden", "Onlinedienst"), ("PAYPAL VISA", "Laden", "Onlinedienst"), ("VISA Debitkarte", "Laden", "Karte"), ("Kartenzahlung girocard", "Laden", "Karte"),
        ("SEPA-Lastschrift", "Laden", "Lastschrift"), ("Basislastschrift", "Laden", "Lastschrift"), ("Ausgleich Rücklastschrift", "Laden", None), ("RUECKLASTSCHRIFT", "Laden", None), ("Visavis Muster", "Laden", None), ("", "Laden", None),
        ("", "Maestro Pizza", None), ("", "Visa Beispiel GmbH", None), ("Lastschrift nicht eingelöst", "Laden", None), ("statt Lastschrift Überweisung", "Laden", None)):
    for text in ("", "Bitte überweisen Sie den Betrag.", "Der Betrag wird per Lastschrift eingezogen.", "Bezahlt mit PayPal"):
        plane(f"Zahlungsart bei {name} {zweck} und „{text}“", [ohne_art | dict(art=art)], beleg(text=RE + text), zahlung(name=name, zweck=f"RE-2031-0815 {zweck}"))
gut("die Zahlungsart steht nur da, wenn der Umsatz sie nennt")

# --- Abgelegte Kontoumsätze ---
auszug = "Beispielbank, Umsätze\n01.03.2031 Kiosk -3,00 €\n" + "\n".join(f"0{m}.03.2031 Gärtnerei Grün -{m}0,00 €" for m in range(1, 8))
pruefe(abgleich.ist_auszug(beleg(text=auszug, art="Sonstiges")) and abgleich.ist_auszug(beleg(text=auszug, art=None)), "Kontoumsätze sind erkennbar")
pruefe(not abgleich.ist_auszug(beleg(text="Nachweis\n100,00 €\n-5,00 €\n95,00 €", art="Sonstiges")), "einzelne Abzüge machen keinen Kontoumsatz")
for art in ("Rechnung", "Bescheid"):
    pruefe(not abgleich.ist_auszug(beleg(text=auszug, art=art)), f"{art} mit vielen Abschlägen ist kein Kontoumsatz")
gut("früher abgelegte Kontoumsätze zählen nicht als Rechnung")

# --- Der ganze Lauf über die Ablage der Bankverbindung ---
ablage.ORDNER = arbeit
ablage.richte_ein()


def roh(nummer, tag, wert, betrag, name, zweck, richtung="DBIT", waehrung="EUR"):
    ich, andere = ("debtor", "creditor") if richtung == "DBIT" else ("creditor", "debtor")
    return {"booking_date": tag, "value_date": wert, "transaction_amount": {"amount": betrag, "currency": waehrung}, "credit_debit_indicator": richtung,
            "entry_reference": f"R{nummer}", "remittance_information": [zweck], ich: {"name": "Erika Beispiel"}, andere: {"name": name}}


lieferung = [
    roh(1, "2030-02-01", "2030-02-01", "10.00", "Kiosk", ""),
    roh(2, "2031-03-15", "2031-03-15", "119.00", "Malerbetrieb Sonnenschein", "RE-2031-0815"),
    roh(3, "2032-01-02", "2031-12-31", "45.5", "Töpferei Lehm", ""),
    roh(4, "2031-06-01", "2031-06-01", "70.00", "Gärtnerei Grün", ""),
    roh(5, "2031-07-01", "2031-07-01", "1000.00", "Beispiel Firma", "Tilgung Darlehen", "CRDT"),
    roh(6, "2030-02-10", "2030-02-10", "12.00", "Töpferei Lehm", ""),
    roh(7, "2031-05-10", "2031-05-10", "33.00", "Töpferei Lehm", "", waehrung="USD"),
]
with ablage.ablage() as db:
    db.execute("INSERT INTO konten VALUES ('k', 'u', 0, NULL, '{}')")
    ablage.uebernimm(db, "k", [ablage.deute(r) for r in lieferung], "2030-01-01", True)


def eintrag(nummer, tag, betrag, absender, art="Rechnung", fach=None, text="Vielen Dank"):
    return dict(nummer=nummer, tag=tag, gelesen=tag and "2033-01-01" or "2031-03-15", betrag=betrag, absender=absender, art=art, fach=fach, text=text)


belege = [
    eintrag(901, "2031-03-10", "EUR119.00", "Malerbetrieb Sonnenschein", fach="Handwerker und Haushaltshilfe", text="Rechnungsnummer RE-2031-0815"),
    eintrag(902, "2031-12-20", "EUR45.50", "Töpferei Lehm"),
    eintrag(903, "2029-05-01", "EUR20.00", "Töpferei Lehm"),
    eintrag(904, "2031-05-01", None, "Töpferei Lehm"),
    eintrag(905, "2031-05-01", "EUR33.00", "Töpferei Lehm"),
    # Absender ist die Bank. Weiter läuft die Gärtnerei, der Kiosk steht nur einmal darin.
    eintrag(906, "2031-12-01", None, "Beispielbank", "Sonstiges", text=auszug),
    eintrag(907, "2031-05-01", "USD45.50", "Töpferei Lehm"),
    eintrag(908, "2031-05-01", "EUR33.00", "Kita", "Bescheinigung"),
    # Der erste liegt vor dem ältesten Umsatz und zählt nicht, macht dem zweiten aber die Zahlung streitig.
    eintrag(909, "2030-01-20", "EUR12.00", "Töpferei Lehm"),
    eintrag(910, "2030-02-05", "EUR12.00", "Töpferei Lehm"),
]
vorher = (arbeit / "umsaetze.sqlite").read_bytes()
lauf = subprocess.run([sys.executable, "scripts/abgleich.py", str(arbeit / "umsaetze.sqlite")], input=json.dumps(belege), capture_output=True, text=True)
pruefe(lauf.returncode == 0, f"der Befehl läuft ({lauf.stderr})")
ausgabe = {z.rsplit(None, 1)[0].strip(): z.split()[-1] for z in lauf.stdout.splitlines() if z.strip() and z.split()[-1].isdigit()}
soll = {"abgelegte Kontoumsätze": 1, "vor dem ältesten Umsatz": 2, "ohne Betrag in Euro": 2, "andere Unterlagen mit Betrag": 1,
        "Zahlungen über den Jahreswechsel (Buchung und Wertstellung)": 1, "davon einem Beleg zugeordnet": 1,
        "Umsätze vom 22.12. bis 10.01.": 1, "Eingänge aus Darlehen, keine Einnahme": 1, "Empfänger aus Kontoumsätzen, die weiterlaufen": 1}
for name, zahl in soll.items():
    pruefe(ausgabe.get(name) == str(zahl), f"{name}: {zahl} ({lauf.stdout})")
zeile = {z.split("  ")[0].strip(): z.split()[-6:] for z in lauf.stdout.splitlines()}
pruefe(zeile["Rechnungen und Bescheide"] == ["4", "1", "1", "1", "1", "3"], f"Stufen ({lauf.stdout})")
pruefe(zeile["davon Handwerker und Haushaltshilfe"] == ["1", "1", "0", "0", "0", "1"], f"Handwerker getrennt ({lauf.stdout})")
for wort in ("Maler", "Lehm", "Grün", "Erika", "119", "45", "0815", "901", "2031"):
    pruefe(wort not in lauf.stdout + lauf.stderr, f"die Ausgabe nennt nur Zahlen, nicht {wort}")
pruefe((arbeit / "umsaetze.sqlite").read_bytes() == vorher, "die Umsätze bleiben unverändert")
gut("der ganze Lauf nennt nur Zahlen und meldet den Jahreswechsel")

geplant = subprocess.run([sys.executable, "scripts/abgleich.py", str(arbeit / "umsaetze.sqlite"), "plan"], input=json.dumps(belege), capture_output=True, text=True)
pruefe(geplant.returncode == 0 and {(e["beleg"], e["tag"], e["warten"]) for e in json.loads(geplant.stdout)} == {(901, "2031-03-15", False), (902, "2032-01-02", True)},
       f"der Plan kommt als JSON ({geplant.stdout}{geplant.stderr})")
for wort in ("Maler", "Lehm", "119", "45", "0815", "Vielen"):
    pruefe(wort not in geplant.stdout, f"der Plan nennt keine Namen, Beträge und Nummern, nicht {wort}")
gut("der Plan für das Eintragen enthält nur die Nummern von Beleg und Umsatz, Tage, Zahlungsart und Herkunft")

# Im Container ist das Dateisystem schreibgeschützt: Auch viele Umsätze müssen ohne Zwischendatei lesbar sein.
with ablage.ablage() as db:
    db.executemany("INSERT INTO umsaetze (konto, tag, betrag, waehrung, richtung, roh) VALUES ('k', '2031-08-01', '1', 'EUR', 'DBIT', ?)",
                   [(json.dumps({"fuellung": "x" * 3000}),)] * 3000)
viele = subprocess.run([sys.executable, "scripts/abgleich.py", str(arbeit / "umsaetze.sqlite")], input=json.dumps(belege), capture_output=True, text=True,
                       preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0)))
pruefe(viele.returncode == 0, f"viele Umsätze brauchen keine Zwischendatei ({viele.stderr})")
gut("der Lauf schreibt auch bei vielen Umsätzen nichts auf die Platte")

kaputt = subprocess.run([sys.executable, "scripts/abgleich.py", str(arbeit / "fehlt.sqlite")], input="[]", capture_output=True, text=True)
pruefe(kaputt.returncode != 0 and "Traceback" not in kaputt.stderr and not (arbeit / "fehlt.sqlite").exists(), "fehlende Umsätze werden gemeldet")
gut("fehlen die Umsätze, sagt der Befehl das und legt nichts an")
PY

# --- Der Aufruf: Archiv und Umsätze treffen sich nur in einem Container ohne Netz ---
mkdir "$ARBEIT/bin" "$ARBEIT/daten" "$ARBEIT/daten/bank"
cat > "$ARBEIT/bin/docker" <<'SH2'
#!/usr/bin/env bash
echo "${*//$'\n'/ }" >> "$PROTOKOLL"
case "$1" in
    inspect) echo true ;;
    exec) cat >/dev/null; [ -z "${SCHLECHT:-}" ] || exit 3; [[ "$*" != *ZAHLUNGEN=* ]] || [ -z "${KEINEINTRAG:-}" ] || exit 3; echo '[]' ;;
    run) eingabe=$(cat)
        if [[ "$*" == *" /lesekopie" ]]; then echo "kopiert: $eingabe" >> "$PROTOKOLL"; [ -z "${KEINEKOPIE:-}" ]; exit; fi
        [ -z "${KEINPLAN:-}" ] || exit 3
        echo "gelesen: $eingabe" ;;
esac
SH2
chmod +x "$ARBEIT/bin/docker"
touch "$ARBEIT/daten/bank/umsaetze.sqlite"
aufruf() { PROTOKOLL=$ARBEIT/protokoll PATH=$ARBEIT/bin:$PATH ARCHIV_DATEN=$ARBEIT/daten scripts/abgleich.sh "$@"; }
[ "$(aufruf)" = "gelesen: []" ] || { echo "FEHLT die Belege kommen beim Abgleich an"; exit 1; }
lauf=$(grep '^run ' "$ARBEIT/protokoll")
for teil in "--network none" "--read-only" "--log-driver none" "--cap-drop ALL" "$ARBEIT/daten/bank:/bank:ro" "--entrypoint python steuerarchiv-bank -c"; do
    [[ "$lauf" == *"$teil"* ]] || { echo "FEHLT beim Abgleich: $teil"; exit 1; }
done
if SCHLECHT=1 aufruf >/dev/null 2>&1; then echo "FEHLT ein Fehler im Archiv bricht ab"; exit 1; fi

# Eintragen: lesen, rechnen ohne Netz, dann schreibt das Archiv. Scheitert vorher etwas, kommt es nicht dazu.
schreibt() { grep -c '^exec .*ZAHLUNGEN=' "$ARBEIT/protokoll" || true; }
kopiert() { grep -c '^kopiert: gelesen: ' "$ARBEIT/protokoll" || true; }
: > "$ARBEIT/protokoll"
aufruf zeigen 12 >/dev/null || { echo "FEHLT zeigen läuft"; exit 1; }
grep -q '^run .*--network none .*/bank/umsaetze.sqlite plan$' "$ARBEIT/protokoll" || { echo "FEHLT der Plan entsteht ohne Netz"; exit 1; }
grep -q '^exec .*ZAHLUNGEN=zeigen .*ZAHLUNGEN_BELEGE=12 ' "$ARBEIT/protokoll" || { echo "FEHLT Modus und Belegnummer kommen an"; exit 1; }
: > "$ARBEIT/protokoll"
if SCHLECHT=1 aufruf eintragen >/dev/null 2>&1 || [ "$(schreibt)" != 0 ]; then echo "FEHLT ohne Belege wird nichts eingetragen"; exit 1; fi
if KEINPLAN=1 aufruf eintragen >/dev/null 2>&1 || [ "$(schreibt)" != 0 ]; then echo "FEHLT ohne Plan wird nichts eingetragen"; exit 1; fi
: > "$ARBEIT/protokoll"
aufruf zuruecknehmen >/dev/null || { echo "FEHLT zurücknehmen läuft"; exit 1; }
if grep -q '^run ' "$ARBEIT/protokoll" || [ "$(schreibt)" != 1 ]; then echo "FEHLT zurücknehmen braucht keine Umsätze"; exit 1; fi
[ "$(kopiert)" = 0 ] || { echo "FEHLT zurücknehmen schreibt keine Kopie für Claude"; exit 1; }
[ ! -e "$ARBEIT/daten/lesekopie" ] || { echo "FEHLT ohne Eintragen entsteht kein Ordner für die Kopie"; exit 1; }

# „kopie“ erneuert nur die Kopie und fasst das Archiv nicht an.
: > "$ARBEIT/protokoll"
aufruf kopie >/dev/null || { echo "FEHLT kopie läuft"; exit 1; }
if [ "$(schreibt)" != 0 ] || [ "$(kopiert)" != 1 ]; then echo "FEHLT kopie schreibt nur die Kopie"; exit 1; fi
: > "$ARBEIT/protokoll"
if KEINPLAN=1 aufruf kopie >/dev/null 2>&1 || [ "$(kopiert)" != 0 ]; then echo "FEHLT ohne Plan bleibt die vorige Kopie"; exit 1; fi
if KEINEKOPIE=1 aufruf kopie >/dev/null 2>&1; then echo "FEHLT scheitert die Kopie, meldet kopie das"; exit 1; fi
rmdir "$ARBEIT/daten/lesekopie"
echo "ok   die Kopie für Claude entsteht auch, ohne etwas einzutragen"

# Die Kopie für Claude kommt danach. Scheitert eins von beiden, läuft das andere trotzdem, und der Aufruf meldet den Fehler.
: > "$ARBEIT/protokoll"
aufruf eintragen >/dev/null || { echo "FEHLT eintragen läuft"; exit 1; }
if [ "$(schreibt)" != 1 ] || [ "$(kopiert)" != 1 ]; then echo "FEHLT eintragen schreibt ins Archiv und die Kopie"; exit 1; fi
[[ "$(tail -n 2 "$ARBEIT/protokoll" | head -n 1)" == "run "*"--network none"*"$ARBEIT/daten/bank:/bank:ro -v $ARBEIT/daten/lesekopie:/lesekopie --entrypoint"*" /bank/umsaetze.sqlite /lesekopie" ]] ||
    { echo "FEHLT die Kopie entsteht zuletzt, ohne Netz und mit lesbaren Umsätzen"; exit 1; }
[ "$(stat -c %a "$ARBEIT/daten/lesekopie")" = 700 ] || { echo "FEHLT der Ordner der Kopie gehört nur dem Besitzer"; exit 1; }
: > "$ARBEIT/protokoll"
if KEINEINTRAG=1 aufruf eintragen >/dev/null 2>&1 || [ "$(kopiert)" != 1 ]; then echo "FEHLT scheitert das Eintragen, entsteht die Kopie trotzdem, und der Aufruf scheitert"; exit 1; fi
: > "$ARBEIT/protokoll"
if KEINEKOPIE=1 aufruf eintragen >/dev/null 2>&1 || [ "$(schreibt)" != 1 ]; then echo "FEHLT scheitert die Kopie, wird trotzdem eingetragen, und der Aufruf scheitert"; exit 1; fi
echo "ok   nach dem Eintragen entsteht die Kopie für Claude, beides unabhängig voneinander"
for falsch in "eintragen 12x" "messen" "zeigen -1" "kopie 12"; do
    # shellcheck disable=SC2086
    if aufruf $falsch >/dev/null 2>&1; then echo "FEHLT „$falsch“ wird abgelehnt"; exit 1; fi
done
rm "$ARBEIT/daten/bank/umsaetze.sqlite"
if aufruf >/dev/null 2>&1; then echo "FEHLT ohne Umsätze bricht der Aufruf ab"; exit 1; fi
echo "ok   der Abgleich läuft ohne Netz und liest nur"
echo "Alle Prüfungen bestanden."
