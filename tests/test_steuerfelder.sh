#!/usr/bin/env bash
# Steuerfelder ohne Archiv und ohne Claude: Was lesen die Regeln aus erfundenen Belegen, und was gilt von einer Antwort?
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import json
import re
import sys
import tempfile
from datetime import date
from decimal import Decimal

sys.path[:0] = [".", "tests"]
from messen_steuerfelder import haushalt, personen, vergleiche
from steuerfelder import person, pruefen, regeln, zuordnung


def pruefe(gut, was):
    if not gut:
        sys.exit(f"FEHLT {was}")
    print(f"ok   {was}")


for teil, mindestens, hoechstens in (("ueben", 122, 0), ("messen", 136, 5)):
    belege = json.load(open(f"tests/steuerbelege_{teil}.json"))
    werte = {n: regeln.lies("\n".join(b["zeilen"]), date.fromisoformat(b["tag"]), b["steuer"]) for n, b in belege.items()}
    zahlen = vergleiche(belege, werte).values()
    richtig, daneben = sum(z["richtig"] for z in zahlen), sum(z["falsch"] + z["zu viel"] for z in zahlen)
    pruefe(richtig >= mindestens and daneben <= hoechstens, f"Regeln an „{teil}“: {richtig} richtig, {daneben} daneben")

pruefe("Betrag" not in regeln.lies("Gesamtbetrag 10,00 EUR\nGesamtbetrag 20,00 EUR"), "zwei verschiedene Summen: kein Betrag")
pruefe("Steuerjahr" not in regeln.lies("Rechnungsbetrag 10,00 EUR", date(2025, 1, 2), steuer=False), "ohne „Steuer“ kein Steuerjahr")

# Je Regel ein kurzer erfundener Beleg: Text, was darin stehen muss (None: das Feld bleibt leer).
fach = lambda name: {"Steuerkategorie": name}  # noqa: E731
LANGE_HINWEISE = "\nHinweise: Dividenden, Haftpflicht, Kita, Zuzahlung und Fortbildung sind hier nur Beispiele."
for was, text, soll in (
    ("„Zu zahlender Betrag“ geht vor „Gesamtbeitrag“", "Zu zahlender Betrag 42,10 EUR\nGesamtbeitrag 50,00 EUR", {"Betrag": "42.10"}),
    ("„Bruttosumme“ ist eine Summe", "Bruttosumme 88,00 €\nBetrag 73,95 €", {"Betrag": "88.00"}),
    ("„Mitgliedsbeitrag“ ist eine Summe", "Mitgliedsbeitrag 36,00 EUR", {"Betrag": "36.00"}),
    ("Ladestrom: Menge und Betrag in einer Zeile", "Ladevorgang\n31,250 kWh 15,31 €", {"Betrag": "15.31"}),
    ("null ist kein Betrag", "Gesamtbetrag 0,00 EUR\nzu zahlen 12,00 EUR", {"Betrag": "12.00"}),
    ("„Summe der insgesamt …“ ist ein Gesamtstand", "Summe der insgesamt eingezahlten Beträge 9.876,54 EUR", {"Betrag": None}),
    ("Zuwendung: der Betrag steht unter den Spaltenköpfen", "Gesamtbetrag der Zu- | Gesamtbetrag der Zeitraum\nwendungen (in Ziffern) | Zuwendungen (in Buchstaben)\n"
     "*96,00* € *sechsundneunzig* 01.01.-31.12.\nMonatsbeitrag: Gesamtbetrag 8,00 EUR", {"Betrag": "96.00"}),
    ("drei Zuwendungen in einem Scan: kein Betrag", "Gesamtbetrag der Zuwendung\n20,00 EUR\nBetrag der Zuwendung\n30,00 EUR\nSumme 20,00 EUR", {"Betrag": None}),
    ("Steuerbescheinigung: der erste Betrag ab „Höhe der Kapitalerträge“", "Höhe der Kapitalerträge\nZeile 7 Anlage KAP\nEUR 21,40\nGesamtbetrag 3,00 EUR", {"Betrag": "21.40"}),
    ("Kapitalerträge von null sind kein Betrag, ein anderer gilt nicht dafür", "Höhe der Kapitalerträge EUR 0,00\nGesamtbetrag 3,00 EUR", {"Betrag": None}),
    ("Lohnsteuerbescheinigung: Euro und Cent kleben zusammen", "Lohnsteuerbescheinigung\n3. Bruttoarbeitslohn 31.24550", {"Betrag": "31245.50"}),
    ("Lohnkosten vor dem Wort", "Rechnungsbetrag 203,45 €\nDarin sind 123,45 € Lohnkosten enthalten, Material 80,00 €", {"Lohnanteil": "123.45"}),
    ("Spende: „des Zuwendenden“", "Name und Anschrift des Zuwendenden: Max Beispiel", fach("Spenden")),
    ("Beteiligung: Gesellschafterliste", "Liste der Gesellschafter der Probe GmbH", fach("Beteiligungen")),
    ("Kinder: Lerntherapie und Schulessen", "Mensaverein der Musterschule, Schulverpflegung", fach("Kinder")),
    ("Arbeit: Verpflegungsmehraufwand", "Aufstellung Verpflegungsmehraufwand", fach("Arbeit")),
    ("Vorsorge: Krankenkasse", "Ihre Krankenkasse: Beitrag 2023", fach("Versicherung und Vorsorge")),
    ("Steuerberatung hat kein eigenes Fach", "Steuerberatung Muster: Einkommensteuererklärung", fach("Sonstiges oder unklar")),
    ("auch mit „Lohn-“ im Namen des Vereins", "Lohn- und Einkommensteuer Hilfe Muster", fach("Sonstiges oder unklar")),
    ("Wallbox hat kein eigenes Fach", "Montage einer Wallbox", fach("Sonstiges oder unklar")),
    ("Grundbesitzabgaben sind kein Handwerk", "Grundbesitzabgaben: Straßenreinigung 40,00 EUR", fach(None)),
    ("der Hinweis auf Altgeräte ist kein Handwerk", "Elektro- und Elektronikgeräte gehören nicht in den Hausmüll", fach(None)),
    ("Zinsen für ein Darlehen sind kein Kapitalertrag", "Zinsbescheinigung für Ihr Darlehen", fach(None)),
    ("Steuerbescheinigung bleibt Kapitalertrag, auch mit langen Hinweisen", "Jahressteuerbescheinigung\nHöhe der Kapitalerträge EUR 21,40" + LANGE_HINWEISE, fach("Kapitalerträge")),
    ("ohne diese Überschrift bleibt es bei mehreren Fächern offen", "Kundenbrief" + LANGE_HINWEISE, fach(None)),
    ("Kapitalerträge aus einem Vorsorgevertrag bleiben offen", "Höhe der Kapitalerträge EUR 9,00\nVersicherungsnummer 1\nAltersvorsorgebeiträge", fach(None)),
    ("„Vereinigung“ ist keine Reinigung", "Vereinigung der Musterstädter Anwälte", fach(None)),
    ("eine Urkunde, die Steuerberatung nur erwähnt, ist keine", "Urkunde des Notars: Er übernimmt keine steuerliche Beratung.", fach(None)),
    ("energetische Arbeiten im Briefkopf sagen nichts über die Rechnung", "Holzbau Muster, Energetische Sanierung\nMonteur 2 Std. 90,00 EUR", fach(None)),
    ("Wärmedämmung mit Nachweis nach § 35c ist energetische Sanierung", "Wärmedämmung der Fassade, Bescheinigung nach § 35c EStG", fach("Energetische Sanierung")),
    ("Rente ist Einkommen, nicht Vorsorge", "Jahresbruttobetrag der Rente 9.000,00 EUR\nBeiträge zur Krankenversicherung 700,00 EUR", fach("Einkommen und Lohn")),
    ("der Stempel einer Praxis allein sagt nichts", "Dr. med. Erika Muster, Ärztin\nReinigung, Krankenkasse", fach(None)),
    ("Praxis und Behandlung sind Gesundheit", "Dr. med. Erika Muster, Ärztin\nBehandlung vom 03.02.2023", fach("Gesundheit")),
    ("ein Autor mit Doktortitel macht aus einem Fachbuch keine Arztrechnung", "Fachbuch von Dr. med. Erika Muster", fach("Arbeit")),
    ("ein Zahlungsziel ist keine Frist", "Bitte überweisen Sie den Betrag bis zum 15.09.2025 ohne Abzug.", {"Frist": None}),
    ("auch nicht, wenn der Tag erst in der nächsten Zeile steht", "Zahlbar bis spätestens zum\n15.09.2025 auf unser Konto", {"Frist": None}),
    ("auch nicht „fällig am“ und nicht auf Englisch", "Der Betrag ist fällig am 15.09.2025.\nPayment due by 2025-09-15", {"Frist": None}),
    ("der Einspruch zählt, das Zahlungsziel daneben nicht", "Zahlbar bis 20.10.2025.\nVielen Dank.\nEinspruch möglich bis 15.09.2025", {"Frist": "2025-09-15"}),
    ("die Kündigung zählt, auch mit dem Tag in der nächsten Zeile", "Die Kündigung muss uns spätestens am\n30.11.2025 in Textform erreichen", {"Frist": "2025-11-30"}),
    ("das Wort „Kündigung“ darf in der Zeile davor stehen", "Wir benötigen Ihre Kündigung\nbis zum 31.08.2025 schriftlich.", {"Frist": "2025-08-31"}),
    ("Unterlagen einreichen ist eine Frist", "Die Unterlagen sind bis 31.07.2025 einzureichen", {"Frist": "2025-07-31"}),
    ("auch „abzugeben“, obwohl „Abzug“ darin steckt", "Die Erklärung ist bis zum 31.07.2025 abzugeben", {"Frist": "2025-07-31"}),
    ("ein Ende ohne Handlung ist keine Frist", "Preisgarantie bis 31.10.2025", {"Frist": None}),
    ("ein gekündigter Vertrag hat keine Frist mehr", "Ihr Vertrag ist gekündigt und läuft bis 31.12.2025", {"Frist": None}),
    ("„gekündigt werden“ zählt wie „kündigen“", "Der Vertrag kann bis 30.11.2025 gekündigt werden.", {"Frist": "2025-11-30"}),
    *((f"auch das ist eine Frist: {text}", text, {"Frist": "2025-09-15"}) for text in (
        "Sie können den Vertrag bis 15.09.2025 widerrufen.", "Kostenlose Stornierung bis 15.09.2025.", "Anmeldung bis 15.09.2025",
        "Der Rücktritt vom Reisevertrag ist bis 15.09.2025 kostenfrei möglich.", "Der Antrag ist bis spätestens 15.09.2025 zu stellen.",
        "Klage kann bis 15.09.2025 erhoben werden.", "Bitte reichen Sie die Unterlagen bis 15.09.2025 bei uns ein.",
        "Bitte geben Sie die Erklärung bis zum 15.09.2025 ab.")),
    ("„Bitte zahlen Sie“ in der Zeile davor macht daraus ein Zahlungsziel", "Bitte zahlen Sie\nspätestens bis zum 15.09.2025 20,00\nlaut eingereichter Erklärung", {"Frist": None}),
    ("Zahlung und Kündigung direkt um den Tag herum: offen lassen", "Bitte begleichen Sie den Beitrag\nbis zum 31.08.2025.\nKündigung siehe Rückseite", {"Frist": None}),
):
    ist = regeln.lies(text)
    falsch = {feld: ist.get(feld) for feld, wert in soll.items() if ist.get(feld) != wert}
    pruefe(not falsch, f"{was}: {falsch}" if falsch else was)

# Aus dem Feld „Frist“ vorhandener Belege darf nur heraus, was eindeutig ein Zahlungsziel ist.
for was, text, soll in (
    ("„zahlbar bis“ ist ein Zahlungsziel", "Zahlbar bis 15.09.2025 ohne Abzug", True),
    ("auch mit dem Tag in der nächsten Zeile", "Bitte überweisen Sie bis zum\n15.09.2025 den Betrag", True),
    ("auch mit dem Wort zur Zahlung hinter dem Tag", "Der Betrag von 20,00 EUR ist bis 15.09.2025 zu zahlen.", True),
    ("auch mit „Bitte zahlen Sie“ in der Zeile davor", "Bitte zahlen Sie\nspätestens bis zum 15.09.2025 20,00", True),
    ("ein abgeschlossener Satz davor zählt nicht", "Danke für Ihre Zahlung.\nBis 15.09.2025 gilt der alte Preis", False),
    ("ein Einspruch ist keines", "Einspruch möglich bis 15.09.2025", False),
    ("derselbe Tag für Zahlung und Kündigung ist keines", "Zahlbar bis 15.09.2025\nIhr Kundendienst\nSonstiges\nKündigung bis 15.09.2025", False),
    ("ein Tag ohne Wort zur Zahlung ist keines", "Preisgarantie bis 15.09.2025\nZahlung per Lastschrift", False),
    ("ein Tag, der nicht im Text steht, ist keines", "Zahlbar bis 16.09.2025", False),
):
    pruefe(regeln.ist_zahlungsziel(text, date(2025, 9, 15)) is soll, was)

# Neben einer echten Frist steht oft auch ein Wort zur Zahlung. Im Zweifel bleibt der Tag.
for text in (
    "Wird der Vertrag nicht bis 15.09.2025 gekündigt, wird der Jahresbeitrag fällig.",
    "Ihre Steuererklärung ist bis zum 15.09.2025 fällig.",
    "Bitte geben Sie die Erklärung bis 15.09.2025 ab, sonst wird ein Zuschlag fällig.",
    "Reichen Sie die Belege bis 15.09.2025 ein, damit die Auszahlung erfolgen kann.",
    "Der Antrag auf Auszahlung der Förderung muss bis 15.09.2025 gestellt werden.",
    "Einsprüche sind bis 15.09.2025 möglich; die Nachzahlung ist davon unberührt.",
    "Sie können bis 15.09.2025 widerrufen und erhalten die Zahlung zurück.",
    "Klage ist bis 15.09.2025 zu erheben, die Zahlungspflicht bleibt bestehen.",
    "Your tax return is due by 15.09.2025.",
    "Wenn Sie die Mitgliedschaft nicht bis 15.09.2025 beenden, wird der Beitrag fällig.",
    "Sie können bis 15.09.2025 vom Vertrag zurücktreten, die Anzahlung wird erstattet.",
    "Ihr Rücktritt ist bis 15.09.2025 möglich, danach ist der Restbetrag fällig.",
    "Kostenlose Stornierung bis 15.09.2025, danach ist der volle Preis fällig.",
    "Die Umsatzsteuer-Voranmeldung ist am 15.09.2025 fällig.",
    "Bitte senden Sie das Formular bis 15.09.2025 zurück, damit die Auszahlung erfolgt.",
    "Ihr Wahlrecht zur Kapitalzahlung üben Sie bis 15.09.2025 aus.",
    "Die Kuendigung muss bis 15.09.2025 eingehen, sonst wird der Beitrag fällig.",
    "Bitte beachten Sie die Kündi-\ngungsfrist: bis 15.09.2025, sonst Zahlung für ein Jahr.",
    "Cancel by 15.09.2025 to avoid the next payment.",
    "Gegen die Festsetzung ist der Einspruch\nmöglich. Die Frist endet für Sie\nmit Ablauf des\n15.09.2025. Eine Zahlung ist nicht erforderlich.",
    "Kündigungsfrist\nMindestlaufzeit 12 Monate\nBis 15.09.2025, danach Zahlung monatlich",
    "Wenn Sie der Beitragserhöhung nicht bis 15.09.2025 ablehnen, zahlen Sie ab Oktober mehr.",
    "Einwendungen gegen die Abrechnung sind bis 15.09.2025 möglich. Die Nachzahlung ist sofort fällig.",
    "Sie können sich bis 15.09.2025 kostenfrei abmelden, danach ist der Vereinsbeitrag fällig.",
    "Melden Sie sich bis 15.09.2025 ab, sonst wird der Jahresbeitrag fällig.",
    "Wenn Sie nicht bis 15.09.2025 absagen, wird die Reisezahlung fällig.",
    "Bitte melden Sie Ihr Kind bis 15.09.2025 an. Der Beitrag ist bei Kursbeginn fällig.",
    "Bitte legen Sie die Nachweise bis 15.09.2025 vor, sonst stellen wir die Zahlung ein.",
    "Melden Sie den Schaden bis 15.09.2025, sonst entfällt die Zahlung.",
):
    pruefe(not regeln.ist_zahlungsziel(text, date(2025, 9, 15)), f"bleibt: {text!r}")

# Allgemeine Wörter stehen auch in Adressen und Anleitungen. Ob ein Fach ohne weiteres Zeichen feststeht, sagt die zweite Angabe.
for was, text, soll in (
    ("eine Spendenbescheinigung steht fest", "Spendenbescheinigung", ("Spenden", True)),
    ("Praxis und Behandlung stehen fest", "Dr. med. Erika Muster\nBehandlung vom 03.02.2023", ("Gesundheit", True)),
    ("eine Steuerbescheinigung steht fest", "Jahressteuerbescheinigung", ("Kapitalerträge", True)),
    ("eine Adresse in der Gartenstraße steht nicht fest", "Fahrradladen Muster, Gartenstraße 1", ("Handwerker und Haushaltshilfe", False)),
    ("eine Montageanleitung steht nicht fest", "Regal, Montageanleitung liegt bei", ("Handwerker und Haushaltshilfe", False)),
    ("die Krankenkasse steht nicht fest", "Ihre Krankenkasse", ("Versicherung und Vorsorge", False)),
    ("Steuerberatung steht nicht fest", "Steuerberatung Muster", ("Sonstiges oder unklar", False)),
    ("eine Adresse in der Seminarstraße steht nicht fest", "Fahrradladen Muster, Seminarstraße 4", ("Arbeit", False)),
    ("eine Adresse in der Krankenhausstraße steht nicht fest", "Fahrradladen Muster, Krankenhausstraße 12", ("Gesundheit", False)),
    ("eine Adresse an der Kita steht nicht fest", "Fahrradladen Muster, An der Kita 3", ("Kinder", False)),
    ("die Haftpflicht im Fußtext eines Betriebs steht nicht fest", "Fahrradladen Muster\nBetriebshaftpflicht: Probe AG", ("Versicherung und Vorsorge", False)),
    ("das Feld für eine Bewirtung auf jedem Kassenzettel steht nicht fest", "Gasthaus Muster\nAngaben zur Bewirtung", ("Arbeit", False)),
    ("ein Handyvertrag ohne Zuzahlung steht nicht fest", "Telefon ohne Zuzahlung", ("Gesundheit", False)),
    ("ein eindeutiges Wort neben einem alltäglichen steht fest", "Krankenhaus Muster, Patienten-Nr. 7", ("Gesundheit", True)),
    ("ein Laptop steht fest", "Laptop 14 Zoll", ("Arbeit", True)),
    ("zwei Fächer: keines", "Spendenbescheinigung der Kita", (None, False)),
    ("nichts gefunden", "Guten Tag", (None, False)),
):
    ist = regeln.kategorie(text)
    pruefe(ist == soll, was if ist == soll else f"{was}: {ist}")
pruefe(regeln.lies("Malerbetrieb Muster\nLohnanteil 200,00 EUR\nFür Ihre Einkommensteuererklärung aufbewahren").get("Steuerkategorie") == "Handwerker und Haushaltshilfe",
       "der Steuerhinweis auf einer Handwerkerrechnung ändert ihr Fach nicht")
for was, text, soll in (
    ("„für Ihre Einkommensteuererklärung“ ohne Lohnanteil", "Malerarbeiten Flur 300,00 EUR\nBitte heben Sie die Rechnung für Ihre\nEinkommensteuererklärung auf", "Handwerker und Haushaltshilfe"),
    ("„in der Einkommensteuererklärung“", "Wartung Heizung\nHaushaltsnahe Handwerkerleistungen können Sie in der Einkommensteuererklärung geltend machen", "Handwerker und Haushaltshilfe"),
    ("die Steuererklärung selbst ist kein Handwerk", "Büro Muster, Gartenstraße 1\nErstellung der Einkommensteuererklärung", "Sonstiges oder unklar"),
    ("auch nicht bei der Lohnsteuerhilfe", "Lohnsteuerhilfe Muster, Gartenstraße 1\nUnterlagen für Ihre Einkommensteuererklärung", "Sonstiges oder unklar"),
    ("ohne Handwerk bleibt der Hinweis ohne eigenes Fach", "Unterlagen für Ihre Einkommensteuererklärung", "Sonstiges oder unklar"),
):
    ist = regeln.lies(text).get("Steuerkategorie")
    pruefe(ist == soll, f"Steuerhinweis, {was}" + ("" if ist == soll else f": {ist}"))

ja = lambda wert, sicher=True: {"wert": wert, "sicher": sicher}  # noqa: E731
leer = dict.fromkeys([*pruefen.FELDER, pruefen.NETTO], ja(None))
antwort = pruefen.lies(leer | {
    "Betrag": ja("1.143,00"), "Lohnanteil": ja("803.25"), "Zahlungsdatum": ja("2025-02-30"), "Frist": ja("2025-03-28", False),
    "Steuerjahr": ja(3025), "Zahlungsart": ja(" "), "geprüft": ja("true")})
pruefe(antwort == {"Betrag": ("1.143,00", False), "Lohnanteil": ("803.25", True), "Zahlungsdatum": ("2025-02-30", False),
                   "Frist": ("2025-03-28", False), "Steuerjahr": (3025, False)},
       "was nicht ins Archiv passt, gilt als unsicher und geht nicht verloren; „geprüft“ kommt nie durch")
liste = lambda *p, sicher=True: {"Positionen": {"liste": [dict(zip(("bezeichnung", "betrag", "art"), e)) for e in p], "sicher": sicher}}  # noqa: E731
for was, dazu, soll in (
    ("mit Betrag und Art", liste(("Arbeitszeit  Monteur", "120.00", "arbeit")), {"Positionen": ([("Arbeitszeit Monteur", Decimal("120.00"), "arbeit")], True)}),
    ("ohne eine einzige", liste(), {}),
    ("eine unbekannte Art", liste(("Arbeitszeit", "120.00", "arbeit"), ("Griff", "5.00", "geschenkt")), {}),
    ("ein Betrag in fremder Form", liste(("Arbeitszeit", "1.120,00", "arbeit")), {}),
    ("nur ein Wort statt der Liste", {"Positionen": "keine"}, {}),
):
    ist = pruefen.lies(leer | dazu)
    pruefe(ist == soll, f"Positionen einer Rechnung, {was}" + ("" if ist == soll else f": {ist}"))
for unbrauchbar in ({}, {f: w for f, w in leer.items() if f != "Frist"}, []):
    try:
        pruefen.lies(unbrauchbar)
    except (KeyError, TypeError):
        continue
    sys.exit(f"FEHLT eine unvollständige Antwort ist ein Fehler: {unbrauchbar}")
print("ok   eine unvollständige Antwort ist ein Fehler, nicht „nichts gefunden“")

wahl = {f: None for f in pruefen.FELDER if f != "Person"} | {"Zahlungsart": {"Bar": "id0"}, "Steuerkategorie": {"Spenden": "id0"}}
for was, gelesen, werte, vorhanden, geprueft, soll in (
    ("Sicheres wird eingetragen", {}, {"Betrag": ("1143.00", True)}, {}, False, ({"Betrag": "1143.00"}, [])),
    ("ein falscher Regelwert wird sichtbar korrigiert", {"Betrag": "1000.00"}, {"Betrag": ("1143.00", True)}, {}, False,
     ({"Betrag": "1143.00"}, ["Betrag 1.143,00 €, die Regeln lesen 1.000,00 €"])),
    ("bei Unsicherem steht auch der Wert der Regeln", {"Betrag": "1143.00"}, {"Betrag": ("999.00", False)}, {}, False,
     ({}, ["Betrag offen, unsicher gelesen: 999,00 €, die Regeln lesen 1.143,00 €"])),
    ("ein Wert in falscher Form steht am Beleg", {}, {"Betrag": ("1.143,00", False), "Frist": ("Ende März " * 9, False)}, {}, False,
     ({}, ["Betrag offen, unsicher gelesen: 1.143,00", "Frist offen, unsicher gelesen: " + ("Ende März " * 4)[:39] + "…"])),
    ("eine unbekannte Zahlungsart wird nicht eingetragen", {}, {"Zahlungsart": ("Scheck", True)}, {}, False,
     ({}, ["Zahlungsart offen, unsicher gelesen: Scheck"])),
    ("findet Claude nichts, steht der Wert der Regeln am Beleg", {"Betrag": "10.00"}, {}, {}, False, ({}, ["Betrag offen, nur die Regeln lesen 10,00 €"])),
    ("von Hand Eingetragenes bleibt", {}, {"Betrag": ("1143.00", True)}, {"Betrag": "5.00"}, False, ({}, ["Betrag bleibt 5,00 €, Claude liest 1.143,00 €"])),
    ("auch eine unsichere andere Lesart steht am von Hand Eingetragenen", {}, {"Betrag": ("1143.00", False), "Zahlungsart": ("Scheck", True), "Frist": ("Ende März", False)},
     {"Betrag": "5.00", "Zahlungsart": "Bar", "Frist": "2025-01-01"}, False,
     ({}, ["Betrag bleibt 5,00 €, Claude liest unsicher 1.143,00 €", "Zahlungsart bleibt Bar, Claude liest unsicher Scheck", "Frist bleibt 01.01.2025, Claude liest unsicher Ende März"])),
    ("ein Betrag von null ist lesbar", {"Betrag": "0.00"}, {"Betrag": ("1082.44", False)}, {}, False,
     ({}, ["Betrag offen, unsicher gelesen: 1.082,44 €, die Regeln lesen 0,00 €"])),
    ("ein geprüfter Beleg bekommt nur Notizen", {}, {"Betrag": ("1143.00", True), "Zahlungsart": ("Bar", True)}, {"Zahlungsart": "Bar"}, True,
     ({}, ["Betrag offen, gelesen: 1.143,00 €"])),
):
    ist = pruefen.vergleiche(gelesen, werte, vorhanden, wahl, geprueft)
    pruefe(ist == soll, was if ist == soll else f"{was}: {ist}")
pruefe(pruefen.vergleiche({"Frist": "2025-03-28"}, {"Betrag": ("1143.00", True)}, {}, {}) == ({}, []), "was im Archiv kein Feld hat, bleibt weg")

# Lohnanteil: Die Regeln gelten vor Claude. Claude liest nach, was sie nicht finden, und ein sicherer Widerspruch lässt das Feld offen.
SUMMEN = "\nSumme netto 500,00 EUR\nzzgl. 19 % MwSt 95,00 EUR\nRechnungsbetrag 595,00 EUR"
NETTO, LEISTUNG, INKL = "Lohnkosten netto 200,00 EUR" + SUMMEN, "Arbeitsleistung netto 200,00 EUR" + SUMMEN, "Darin Arbeitsleistung inkl. MwSt 238,00 EUR" + SUMMEN
ZWEI = "Rechnung Nr. 40118\nLohnanteil brutto 238,00 EUR\nRechnung Nr. 40204"
GERECHNET = "Lohnanteil 238,00 € gerechnet aus 200,00 € netto und 19 % Mehrwertsteuer"
b, n = (lambda wert, sicher=True: {"Lohnanteil": (wert, sicher)}), (lambda wert, sicher=True: {"Lohnanteil_netto": (wert, sicher)})
WERT = {"Lohnanteil": "238.00"}
for was, text, claude, hand, geprueft, handwerk, soll in (
    ("netto genannt: gerechnet und erklärt", NETTO, n("200.00"), None, False, True, (WERT, [GERECHNET])),
    ("die Regel gilt auch, wenn Claude nichts liest", NETTO, {}, None, False, True, (WERT, [GERECHNET])),
    ("brutto genannt: ohne Notiz", "Lohnkosten brutto 238,00 EUR" + SUMMEN, b("238.00"), None, False, True, (WERT, [])),
    ("liest Claude sicher etwas anderes, bleibt er offen", NETTO, b("300.00"), None, False, True,
     ({}, ["Lohnanteil offen, die Regeln lesen 238,00 €, Claude liest 300,00 €"])),
    ("auch bei einem anderen Nettobetrag", NETTO, n("210.00"), None, False, True, ({}, ["Lohnanteil offen, die Regeln lesen 238,00 €, Claude liest 210,00 € netto"])),
    ("liest Claude unsicher etwas anderes, steht es dabei", NETTO, b("300.00", False), None, False, True, (WERT, [GERECHNET + ", Claude liest unsicher 300,00 €"])),
    ("Claude liest den Nettobetrag nach", LEISTUNG, n("200.00"), None, False, True, (WERT, [GERECHNET])),
    ("Claude liest den Bruttobetrag nach", INKL, b("238.00"), None, False, True, (WERT, [])),
    ("unsicher Nachgelesenes bleibt offen", INKL, b("238.00", False), None, False, True, ({}, ["Lohnanteil offen, Claude liest unsicher 238,00 €"])),
    ("ein Betrag in falscher Form bleibt offen", INKL, b("238,00", False), None, False, True, ({}, ["Lohnanteil offen, Claude liest unsicher 238,00"])),
    ("was nicht im Beleg steht, bleibt offen", LEISTUNG, n("201.00"), None, False, True,
     ({}, ["Lohnanteil offen, der gelesene Betrag steht so nicht im Beleg, Claude liest 201,00 € netto"])),
    ("mehrere Rechnungen: offen, auch wenn Claude etwas liest", ZWEI, b("238.00"), None, False, True,
     ({}, ["Lohnanteil offen, mehrere Rechnungen in einem Beleg, Claude liest 238,00 €"])),
    ("nennt ihn niemand, steht das an der Handwerkerrechnung", "Dach" + SUMMEN, {}, None, False, True, ({}, ["Lohnanteil offen, kein Lohnanteil genannt"])),
    ("aber nicht an anderen Belegen", "Dach" + SUMMEN, {}, None, False, False, ({}, [])),
    ("von Hand Eingetragenes bleibt", INKL, b("238.00"), "5.00", False, True, ({}, ["Lohnanteil bleibt 5,00 €, Claude liest 238,00 €"])),
    ("auch gegenüber den Regeln", NETTO, {}, "5.00", False, True, ({}, ["Lohnanteil bleibt 5,00 €, die Regeln lesen 238,00 €"])),
    ("stimmt es überein, gibt es keine Notiz", NETTO, n("200.00"), "238.00", False, True, ({}, [])),
    ("ein geprüfter Beleg bekommt nur die Notiz", NETTO, {}, None, True, True, ({}, ["Lohnanteil offen, die Regeln lesen 238,00 €"])),
    ("ein geprüfter Beleg ohne Lohnanteil bleibt ohne Notiz", "Dach" + SUMMEN, {}, None, True, True, ({}, [])),
):
    ist = pruefen.lohnanteil(text, claude, hand, geprueft, handwerk)
    pruefe(ist == soll, f"Lohnanteil, {was}" + ("" if ist == soll else f": {ist}"))
felder = json.loads(json.dumps(pruefen.form(["Bar"], ["Spenden"])))
pruefe("Lohnanteil_netto" in felder["properties"] and "Lohnanteil_netto" in felder["required"] and "- Lohnanteil_netto:" in pruefen.AUFTRAG,
       "Claude wird nach dem Lohnanteil mit und ohne Mehrwertsteuer gefragt")
art = felder["properties"]["Positionen"]["properties"]["liste"]["items"]["properties"]["art"]["enum"]
pruefe("Positionen" in felder["required"] and "- Positionen:" in pruefen.AUFTRAG and all(f"{a} (" in pruefen.AUFTRAG for a in art), "Claude wird nach den Positionen gefragt, und der Auftrag erklärt jede Art")
pruefe("Positionen" not in pruefen.FELDER, "auch dafür gibt es im Archiv kein eigenes Feld")
pruefe("Lohnanteil_netto" not in pruefen.FELDER, "im Archiv gibt es dafür kein eigenes Feld")
pruefe(all(re.fullmatch("[a-zA-Z0-9_.-]{1,64}", name) for name in pruefen.form(["Bar"], ["Spenden"], {"Tom": []})["properties"]), "die Schnittstelle von Claude nimmt jeden Feldnamen an")

fach_wahl = {"Steuerkategorie": {n: n for n in ("Arbeit", "Spenden", "Sonstiges oder unklar")}}
for was, regel, claude, liste, hand, geprueft, soll in (
    ("beim Fach gilt die Regel vor Claude", "Arbeit", fach("Spenden"), None, None, False, (fach("Arbeit"), ["Steuerkategorie Arbeit, Claude liest Spenden"])),
    ("die Regel gilt vor der Liste", "Arbeit", {}, "Spenden", None, False, (fach("Arbeit"), [])),
    ("die Liste gilt vor Claude", None, fach("Spenden"), "Arbeit", None, False, (fach("Arbeit"), ["Steuerkategorie Arbeit laut Liste, Claude liest Spenden"])),
    ("ohne Regel und Liste gilt Claude", None, fach("Spenden"), None, None, False, (fach("Spenden"), [])),
    ("„Sonstiges oder unklar“ von Claude gilt als leer", None, fach("Sonstiges oder unklar"), None, None, False, ({}, ["Steuerkategorie offen, gelesen: Sonstiges oder unklar"])),
    ("… auch gegenüber der Liste", None, fach("Sonstiges oder unklar"), "Arbeit", None, False, (fach("Arbeit"), [])),
    ("ein Fach von Hand bleibt", "Arbeit", {}, None, "Spenden", False, ({}, ["Steuerkategorie bleibt Spenden, die Regeln lesen Arbeit"])),
    ("ein Fach von Hand bleibt auch gegenüber der Liste", None, {}, "Arbeit", "Spenden", False, ({}, ["Steuerkategorie bleibt Spenden, die Liste nennt Arbeit"])),
    ("an einem geprüften Beleg bleibt das Fach leer", None, {}, "Arbeit", None, True, ({}, ["Steuerkategorie offen, die Liste nennt Arbeit"])),
):
    claude = {f: (w, True) for f, w in claude.items()}
    ist = pruefen.vergleiche(fach(regel) if regel else {}, claude, fach(hand) if hand else {}, fach_wahl, geprueft, liste)
    pruefe(ist == soll, was if ist == soll else f"{was}: {ist}")

# Ein Fach aus allgemeinen Wörtern füllt nur, was Liste, Claude und Mensch offen lassen.
for was, claude, sicher, liste, hand, geprueft, soll in (
    ("gilt, wenn Claude nichts liest", None, True, None, None, False, (fach("Arbeit"), [])),
    ("gilt, wenn Claude „Sonstiges oder unklar“ liest", "Sonstiges oder unklar", True, None, None, False, (fach("Arbeit"), [])),
    ("weicht der Liste", None, True, "Spenden", None, False, (fach("Spenden"), [])),
    ("weicht Claude", "Spenden", True, None, None, False, (fach("Spenden"), ["Steuerkategorie Spenden, die Regeln lesen Arbeit"])),
    ("gilt nicht, wenn Claude unsicher ein anderes liest", "Spenden", False, None, None, False, ({}, ["Steuerkategorie offen, unsicher gelesen: Spenden, die Regeln lesen Arbeit"])),
    ("ändert nichts von Hand", None, True, None, "Spenden", False, ({}, [])),
    ("ändert nichts Geprüftes", None, True, None, None, True, ({}, ["Steuerkategorie offen, nur die Regeln lesen Arbeit"])),
):
    ist = pruefen.vergleiche(fach("Arbeit"), fach((claude, sicher)) if claude else {}, fach(hand) if hand else {}, fach_wahl, geprueft, liste, eindeutig=False)
    pruefe(ist == soll, f"allgemeine Regel {was}" + ("" if ist == soll else f": {ist}"))

liste = [
    {"absender": "Musterverlag", "art": "Rechnung", "fach": "Arbeit"},
    {"absender": "Beispiel Abo", "art": "Rechnung", "fach": "Arbeit", "produkte": ["Notizblock 2 TB", "Plan+"]},
    {"absender": "Doppelt", "art": "Rechnung", "fach": "Arbeit"}, {"absender": "Doppelt", "art": "Rechnung", "fach": "Spenden"}]
for was, absender, art, text, soll in (
    ("Absender und Art passen", "Musterverlag", "Rechnung", "", "Arbeit"),
    ("Schreibweise und Umbrüche zählen nicht", "MUSTERVERLAG ", "rechnung", "", "Arbeit"),
    ("eine andere Art passt nicht", "Musterverlag", "Vertrag", "", None),
    ("ein längerer Name ist ein anderer Absender", "Musterverlag Nord", "Rechnung", "", None),
    ("das Produkt steht auf dem Beleg", "Beispiel Abo", "Rechnung", "Ihr Kauf: notizblock\n2 TB (monatlich)", "Arbeit"),
    ("ein Produkt mit Sonderzeichen", "Beispiel Abo", "Rechnung", "Plan+ 4,99 €", "Arbeit"),
    ("ein anderer Kauf beim selben Absender bleibt offen", "Beispiel Abo", "Rechnung", "Spiel 2,99 €", None),
    ("ein Produkt als Wortteil zählt nicht", "Beispiel Abo", "Rechnung", "Ganzplan+ 4,99 €", None),
    ("das Produkt bei einem anderen Absender zählt nicht", "Musterladen", "Rechnung", "Plan+", None),
    ("widersprüchliche Einträge: offen", "Doppelt", "Rechnung", "", None),
    ("ohne Absender und Art: offen", None, None, "Plan+", None),
):
    ist = zuordnung.fach(liste, absender, art, text)
    pruefe(ist == soll, f"Liste, {was}" + ("" if ist == soll else f": {ist}"))

with tempfile.TemporaryDirectory() as ordner:
    datei = f"{ordner}/zuordnung.json"
    pruefe(zuordnung.lade(datei) == [], "ohne Datei ist die Liste leer")
    open(datei, "w").write(json.dumps(liste))
    pruefe(zuordnung.lade(datei) == liste, "die Liste wird gelesen")
    for kaputt in ('[{"absender": "A"', '{"absender": "A"}', '["A"]', '[{"absender": "A", "art": "B"}]', '[{"absender": "A", "art": "B", "fach": " "}]',
                   '[{"absender": "A", "art": "B", "fach": "C", "produkt": ["D"]}]', '[{"absender": "A", "art": "B", "fach": "C", "produkte": []}]',
                   '[{"absender": "A", "art": "B", "fach": "C", "produkte": "D"}]', '[{"absender": "A", "art": "B", "fach": "C", "produkte": [""]}]'):
        open(datei, "w").write(kaputt)
        try:
            zuordnung.lade(datei)
        except ValueError:
            continue
        sys.exit(f"FEHLT ein Fehler in der Liste fällt auf: {kaputt}")
    print("ok   ein Fehler in der Liste fällt auf")

# Person: Die Liste steht fest. Was Regeln und Claude verschieden lesen, bleibt offen.
for was, regel, claude, liste, hand, geprueft, soll in (
    ("lesen Regeln und Claude dasselbe, gilt es", "Tom", ("Tom", True), None, None, False, ({"Person": "Tom"}, [])),
    ("liest Claude jemand anderen, bleibt sie offen", "Tom", ("Erika", True), None, None, False, ({}, ["Person offen, gelesen: Erika, die Regeln lesen Tom"])),
    ("liest Claude niemanden, bleibt sie offen", "Tom", None, None, None, False, ({}, ["Person offen, nur die Regeln lesen Tom"])),
    ("ist Claude unsicher, bleibt sie offen", "Tom", ("Tom", False), None, None, False, ({}, ["Person offen, unsicher gelesen: Tom"])),
    ("finden die Regeln niemanden, gilt Claude", None, ("gemeinsam", True), None, None, False, ({"Person": "gemeinsam"}, [])),
    ("wer nicht zur Wahl steht, wird nicht eingetragen", None, ("Anna", True), None, None, False, ({}, ["Person offen, unsicher gelesen: Anna"])),
    ("weiß es niemand, steht es am Beleg", None, None, None, None, False, ({}, ["Person unklar"])),
    ("die Liste gilt vor Claude", None, ("Tom", True), "Erika", None, False, ({"Person": "Erika"}, ["Person Erika laut Liste, Claude liest Tom"])),
    ("die Liste gilt auch ohne Claude", None, None, "Erika", None, False, ({"Person": "Erika"}, [])),
    ("von Hand Eingetragenes bleibt", "Tom", ("Tom", True), None, "Erika", False, ({}, ["Person bleibt Erika, Claude liest Tom"])),
    ("auch gegenüber der Liste", None, None, "Tom", "Erika", False, ({}, ["Person bleibt Erika, die Liste nennt Tom"])),
    ("an einem geprüften Beleg bleibt sie leer", "Tom", ("Tom", True), None, None, True, ({}, ["Person offen, gelesen: Tom"])),
    ("ein geprüfter Beleg, zu dem es niemand weiß, bleibt ohne Notiz", None, None, None, None, True, ({}, [])),
):
    wem = {"Person": {n: n for n in ("Tom", "Erika", "gemeinsam")}}
    ist = pruefen.vergleiche({"Person": regel}, {"Person": claude} if claude else {}, {"Person": hand} if hand else {}, wem, geprueft, liste, False)
    pruefe(ist == soll, f"Person, {was}" + ("" if ist == soll else f": {ist}"))
# Wer in der Einstellung steht, aber nicht zur Wahl: Claude sähe ihn nicht und läse womöglich den Empfänger.
for was, liste, regel, hand, soll in (
    ("laut Regeln", None, "Mia", None, ({}, ["„Mia“ fehlt in der Auswahl von „Person“"])),
    ("laut Liste", "Mia", None, None, ({}, ["„Mia“ fehlt in der Auswahl von „Person“"])),
    ("laut Liste, von Hand gewählt", "Mia", None, "Erika", ({}, ["„Mia“ fehlt in der Auswahl von „Person“"])),
    ("niemand", None, None, None, ({"Person": "Tom"}, [])),
):
    ist = pruefen.wem(liste, regel, {"Person": ("Tom", True)}, hand, {"Tom": "1", "Erika": "2"}, False)
    pruefe(ist == soll, f"Person fehlt in der Auswahl, {was}" + ("" if ist == soll else f": {ist}"))
namen = {"Tom": ["Tom Beispiel", "T. Beispiel"], "gemeinsam": []}
ohne, mit = (json.dumps(pruefen.form(["Bar"], ["Spenden"], p)) + pruefen.auftrag(["Bar"], ["Spenden"], p) for p in ({}, namen))
pruefe("Person" not in ohne and "household" not in ohne, "ohne Personen fragt das Archiv Claude nicht danach")
pruefe('{"enum": ["Tom", "gemeinsam", null]}' in mit and "Tom (Tom Beispiel, T. Beispiel); gemeinsam." in mit, "mit Personen kennt Claude Auswahl und Schreibweisen")
pruefe(pruefen.lies(leer | {"Person": ja("Tom")}) == {} and pruefen.lies(leer | {"Person": ja("Tom")}, namen) == {"Person": ("Tom", True)}, "Claudes Person zählt nur, wenn danach gefragt war")

# Die Liste vor den Namen im Beleg. Falsch ist schlimmer als leer.
for teil, mindestens in (("ueben", 18), ("messen", 24), ("person", 13)):
    zahlen = vergleiche(*personen(teil), felder=["Person"])["Person"]
    daneben = zahlen["falsch"] + zahlen["zu viel"]
    pruefe(zahlen["richtig"] >= mindestens and not daneben, f"Person an „{teil}“: {zahlen['richtig']} richtig, {zahlen['Lücke']} offen, {daneben} daneben")

wir = haushalt("Tom", "Erika", "Leon", "Karl", kurz=("Tom", "Erika"))
for was, text, soll in (
    ("ein Name im Beleg", "Rechnung an\nTom Beispiel", "Tom"),
    ("Großbuchstaben und Nachname vorn", "BEISPIEL, ERIKA\nBIRKENPFAD 3", "Erika"),
    ("mit Schrägstrich", "BEISPIEL/TOM MR", "Tom"),
    ("der Name bricht am Zeilenende", "Karte von Erika Bei-\nspiel", "Erika"),
    ("ein zerrissener Scan", "Fr au\nEri ka Bei spiel", "Erika"),
    ("zwei Wörter, die nur zusammen ein Nachname wären", "Tom bei Spiel 3", None),
    ("die Kurzform aus der Einstellung", "Zahler: T. Beispiel", "Tom"),
    ("niemand genannt", "Kassenbon 4,99 EUR", None),
    ("nur der Nachname", "Sehr geehrter Herr Beispiel", None),
    ("eine Fremde mit demselben Vornamen", "Erika Muster, Musterstadt", None),
    ("eine Fremde neben einem Mitglied stört nicht", "Tom Beispiel\nIhre Beraterin: Erika Muster", "Tom"),
    ("ein Doppelname ist ein anderer Mensch", "Erika Beispiel-Muster", None),
    ("ein längerer Name ebenso", "Tom Beispielhaus", None),
    ("ein Mitglied und ein Fremder in einer Zeile", "Tom Beispiel, Karl Muster", "Tom"),
    ("zwei Vornamen vor dem Nachnamen", "Tom und Erika Beispiel", "gemeinsam"),
    ("auch mit &", "Tom & Erika Beispiel", "gemeinsam"),
    ("zwei Namen untereinander", "Herrn Tom Beispiel\nFrau Erika Beispiel\nBirkenpfad 3", "gemeinsam"),
    ("zwei Namen, Nachname vorn", "Beispiel, Tom und Beispiel, Erika", "gemeinsam"),
    ("ein gemeinsamer Name", "An Familie Beispiel", "gemeinsam"),
    ("zwei Namen an verschiedenen Stellen: offen", "Tom Beispiel\nRechnung\nAnsprechpartner vor Ort: Erika Beispiel", None),
    ("ein Mitglied und der Vorname eines anderen: offen", "Tom Beispiel\nNachhilfe für Leon, 4 Stunden", None),
    ("ein Paar und ein Dritter: offen", "Tom und Erika Beispiel\nKurs für Leon", None),
    ("die versicherte Person geht vor", "Herrn Tom Beispiel\nVersicherte Person: Erika Beispiel", "Erika"),
    ("die Patientin geht vor, Name in der nächsten Zeile", "Tom Beispiel\nPatientin:\nFrau Erika Beispiel", "Erika"),
    ("spenden beide, ist es gemeinsam", "Name des Zuwendenden: Tom und Erika Beispiel", "gemeinsam"),
    ("zwei verschiedene Patienten: offen", "Patient: Leon Beispiel\nPatient: Karl Beispiel", None),
    ("der Kontoinhaber ist keine Rolle", "Erika Beispiel\nKontoinhaber: Tom Beispiel", None),
):
    ist = person.person(wir, None, None, None, text)
    pruefe(ist == soll, f"Person, {was}" + ("" if ist == soll else f": {ist}"))
# Fremde, die einem Mitglied ähneln: Hier ist nur „offen“ richtig, oder die Person, die sonst eindeutig dasteht.
for text, soll in (
    *((f"Tom Beispiel\n{zeile}", None) for zeile in (
        "Versicherte Person: Max Muster", "Patientin: Lea Muster", "Patient Leon Müller", "Patient: Leon Beisp1el", "Versicherte Person: Erika Beispiel-Muster",
        "Patient: Hans Tom Beispiel", "für Leon Mathematik Klasse 5", "Kind: Leon Klasse 3b", "für Leons Brille", "für Leon B.", "Kurs Leon B.", "für L. Beispiel", "für leon",
        "für Hans Beispiel", "für Marie Erika Beispiel", "\n\nErika Beispiel")),
    *((name, None) for name in (
        "Erika Beispiel-\nMuster", "Erika Beispiel - Muster", "Erika Beispiel -Muster", "Erika Beispiel – Muster", "Erika Beispiel‐Muster", "Hans Tom Beispiel", "HANS TOM BEISPIEL",
        "Marie Erika Beispiel", "Beispiel, Erika Marie", "Müller Beispiel, Tom", "Lea und Tom Beispiel", "Herrn und Frau Tom Beispiel", "Dr. Tom Beispiel",
        "Ihr Ansprechpartner: Tom Beispiel", "Mit freundlichen Grüßen\nKarl Beispiel", "Praxis Dr. Tom Beispiel", "Tom Beispiel GmbH")),
    ("Patient: Tom Beispiel\n\nErika Beispiel", "Tom"), ("Tom Beispiel\nMit freundlichen Grüßen\nKarl Beispiel", None), ("Tom Beispiel\nIhre Ansprechpartnerin: Frau Erika Beispiel", None),
    ("Erika Beispiel - Birkenpfad 3", "Erika"), ("Tom Beispiel\nZahler: T. Beispiel", "Tom"), ("Leon Beispiel\nfür L. Beispiel", "Leon"), ("Herrn und Frau\nTom und Erika Beispiel", "gemeinsam"),
    ("Tom + Erika Beispiel", "gemeinsam"), ("T.Beispiel", "Tom"),
):
    ist = person.person(wir, None, None, None, text)
    pruefe(ist == soll, f"Person, kein Verwechseln: {text!r}" + ("" if ist == soll else f": {ist}"))
for text in ("Tom und Erika Beispiel\nfür das Kind Leon Jahresbetrag", "Tom Beispiel\nKind: Lea Beispiel", "Kind: Max Muster\nRechnung an Tom Beispiel", "Kind: Leon Muster, Erziehungsberechtigt: Tom Beispiel"):
    ist = person.person(wir, None, None, "Kinder", text)
    pruefe(ist is None, f"Person, ein Kind ohne bekannten Namen bleibt offen: {text!r}" + (f": {ist}" if ist else ""))
# Der Brief geht an Tom, gemeint ist jemand anderes: Die Anschrift allein genügt dann nicht.
brief = "Herrn Tom Beispiel\nBirkenpfad 3\n00000 Musterstadt\n\n"
for zeile in (
    "Beispiel, Anna  geb. 01.01.2014", "Name, Vorname: Beispiel, Anna", "BEISPIEL ANNA", "Leistungsempfänger: Beispiel Anna", "Leistungen für: Beispiel, Anna", "Patient (Name, Vorname): Beispiel, Anna",
    "Mit freundlichen Grüßen\nIhre Gesundkasse\n\nAnlage\nVersicherte Person: Erika Beispiel", "Viele Grüße\nIhr Team\n\nBescheinigung für Erika Beispiel", "Viele Grüße\nIhr Team\nBescheinigung für Erika Beispiel",
    "Behandlung in unserer Praxis\nErika Beispiel", "Patient Anna", "Patientin\nAnna", "für das Kind Anna", "für Ihre Tochter Anna", "Rechnung für die Behandlung von Anna", "Behandelte Person: Anna",
    "Schüler: Max", "Reisende: Anna Muster", "versichert: Anna Muster", "Patientin, geb. am 1.1.2000: Anna Muster", "für Émilie Beispiel", "Kind: Şule Beispiel", "Rechnung an\nAnna\nBeispiel",
    "Rechnung des Patienten Anna Muster", "Name des Patienten: Anna", "Patientenname: Anna Muster", "Betreuung Ihres Sohnes Paul", "Pat.: Anna Muster", "Pat.-Name: Anna Muster", "Rechnung für Frau Anna Muster",
):
    ist = person.person(wir, None, None, None, brief + zeile)
    pruefe(ist in (None, "Erika") if "Versicherte Person: Erika" in zeile else ist is None, f"Person, der Brief an Tom meint jemand anderen: {zeile!r}" + (f": {ist}" if ist else ""))
for text, fach_, soll in (
    ("Spende von Anna\nund Tom Beispiel", None, None),
    # Nach der Rolle steht eine Person, in der nächsten Zeile schon die nächste Angabe.
    ("Versicherte Person: Erika Beispiel\nHerrn Tom Beispiel", None, None), ("Patient: Leon Beispiel\nErika Beispiel, Birkenpfad 3", None, None), ("Kind: Leon Beispiel\nTom Beispiel", "Kinder", None),
    ("Versicherungsnehmer     Versicherte Person\nTom Beispiel     Erika Beispiel", None, None), ("Versicherungsnehmer Versicherte Person\nTom Beispiel Anna Muster", None, None),
    ("Zuwendender:\nTom Beispiel\nund Erika Beispiel", None, "gemeinsam"), ("Versicherte Person\nErika Beispiel", None, "Erika"), ("Versicherte Person: Erika Beispiel\nIhr Kind Anna ist mitversichert", None, None),
    ("Versicherte Person: Erika Beispiel\nDie versicherte Person zahlt nichts.", None, "Erika"),
    (brief + "Sehr geehrter Herr Beispiel,\nwir danken für Ihren Auftrag.\nMit freundlichen Grüßen\nMax Muster", None, "Tom"), (brief + "Mitglied: Tom Beispiel", None, "Tom"),
    # Nicht jede Angabe nach so einem Wort ist ein Mensch.
    (brief + "Mitglied: 12345", None, "Tom"), (brief + "Mitglied seit 2010: 12345", None, "Tom"), (brief + "Versichert: Birkenpfad 3", None, "Tom"), (brief + "Leistung für Ihre Wohnung", None, "Tom"),
    (brief + "Patient/in: Erika Beispiel", None, "Erika"), (brief + "Versicherte(r): Erika Beispiel", None, "Erika"), (brief + "Patientenname: Erika Beispiel", None, "Erika"),
    ("Lohnabrechnung\nBeispiel Erika\nBirkenpfad 3", None, "Erika"), ("Hans Beispiel Erika Muster", None, None), ("Beispiel Erika Marie", None, None),
):
    ist = person.person(wir, None, None, fach_, text)
    pruefe(ist == soll, f"Person, wer gemeint ist: {text!r}" + ("" if ist == soll else f": {ist}"))
andere = {"personen": [{"person": "Erika", "namen": ["Prof. Dr. Erika Weiß"]}, {"person": "Jörg", "namen": ["Jörg Weiß"]}], "zuordnung": []}
for text, soll in (("Prof. Dr. Erika Weiß", "Erika"), ("Frau Dr. Erika Weiß", "Erika"), ("Frau Erika Weiß", "Erika"), ("WEISS, ERIKA", "Erika"), ("Jo\u0308rg Weiß", "Jörg"), ("Jörg Weiß\nfür Erika", None), ("Jörg und Erika Weiß", "gemeinsam")):
    ist = person.person(andere, None, None, None, text)
    pruefe(ist == soll, f"Person, Titel und Umlaute: {text!r}" + ("" if ist == soll else f": {ist}"))
kind = "Tom und Erika Beispiel\nfür das Kind Leon Beispiel"
pruefe(person.person(wir, None, None, "Kinder", kind) == "Leon", "Person, beim Fach „Kinder“ geht das Kind vor")
pruefe(person.person(wir, None, None, "Spenden", kind) is None, "Person, bei einem anderen Fach nicht")

wir["zuordnung"] = [
    {"absender": "Musterwerke", "person": "gemeinsam"}, {"absender": "Musterwerke", "art": "Vertrag", "person": "Tom"},
    {"fach": "Arbeit", "person": "Erika"}, {"absender": "Doppelt", "person": "Tom"}, {"absender": "Doppelt", "person": "Erika"}]
for was, absender, art, fach_, text, soll in (
    ("der Absender steht in der Liste", "MUSTERWERKE", "Rechnung", None, "Erika Beispiel", "gemeinsam"),
    ("der genauere Eintrag gilt", "Musterwerke", "Vertrag", None, "", "Tom"),
    ("ein Eintrag mit Absender geht vor einem ohne", "Musterwerke", "Rechnung", "Arbeit", "", "gemeinsam"),
    ("ein Eintrag nur mit Fach", "Andere", "Rechnung", "Arbeit", "Tom Beispiel", "Erika"),
    ("bei Widerspruch gelten die Namen im Beleg", "Doppelt", None, None, "Leon Beispiel", "Leon"),
    ("kein Eintrag passt", "Andere", None, None, "", None),
):
    ist = person.person(wir, absender, art, fach_, text)
    pruefe(ist == soll, f"Person laut Liste, {was}" + ("" if ist == soll else f": {ist}"))
pruefe(person.auswahl(wir) == ["Tom", "Erika", "Leon", "Karl", "gemeinsam"], "zur Auswahl stehen alle Personen und „gemeinsam“")

with tempfile.TemporaryDirectory() as ordner:
    datei = f"{ordner}/personen.json"
    pruefe(person.lade(datei) is None, "ohne Datei gibt es keine Personen")
    open(datei, "w").write(json.dumps(wir))
    pruefe(person.lade(datei) == wir, "die Einstellung der Personen wird gelesen")
    gut = {"person": "Tom", "namen": ["Tom Beispiel"]}
    for kaputt in ([], {}, {"personen": []}, {"personen": [gut], "person": []}, {"personen": ["Tom"]}, {"personen": [{"person": "Tom"}]},
                   {"personen": [gut | {"namen": "Tom Beispiel"}]}, {"personen": [gut | {"namen": []}]}, {"personen": [gut | {"namen": ["Tom"]}]}, {"personen": [gut | {"namen": ["Beispiel, Tom"]}]},
                   {"personen": [gut, gut]}, {"personen": [gut, {"person": "Erika", "namen": ["tom  beispiel"]}]},
                   {"personen": [gut], "zuordnung": {}}, {"personen": [gut], "zuordnung": [{"person": "Tom"}]},
                   {"personen": [gut], "zuordnung": [{"fach": "Arbeit"}]}, {"personen": [gut], "zuordnung": [{"fach": "Arbeit", "person": "Erika"}]},
                   {"personen": [gut], "zuordnung": [{"fach": " ", "person": "Tom"}]}, {"personen": [gut], "zuordnung": [{"absendr": "A", "fach": "B", "person": "Tom"}]},
                   {"personen": [gut | {"person": "Gemeinsam"}]}, {"personen": [gut | {"person": "Tom "}]}, {"personen": [gut, {"person": "tom", "namen": ["Erika Beispiel"]}]},
                   {"personen": [gut, {"person": "Karl", "namen": ["Dr. Tom Beispiel"]}]}, {"personen": [gut | {"namen": ["Dr. Tom"]}]}):
        open(datei, "w").write(json.dumps(kaputt))
        try:
            person.lade(datei)
        except ValueError:
            continue
        sys.exit(f"FEHLT ein Fehler in den Personen fällt auf: {kaputt}")
    open(datei, "w").write('{"personen": [{"person": "Tom", "person": "Erika", "namen": ["Tom Beispiel"]}]}')
    try:
        sys.exit(f"FEHLT eine doppelte Angabe fällt auf: {person.lade(datei)}")
    except ValueError:
        pass
    open(datei, "w").write("[" * 200_000)
    try:
        sys.exit(f"FEHLT eine endlos verschachtelte Datei fällt auf: {person.lade(datei)}")
    except ValueError:
        pass
    print("ok   ein Fehler in den Personen fällt auf")

lang = pruefen.frage("ANFANG" + "x" * 100_000 + "ENDE", date(2025, 1, 2))
pruefe(len(lang) < 41_000 and "ANFANG" in lang and lang.endswith("ENDE"), "von sehr langen Belegen gehen Anfang und Ende an Claude")
pruefe(pruefen.frage("Text", None).startswith("Date of issue according to the archive: unknown\n"), "ohne Belegdatum nennt die Frage keines")
PY
echo "Alle Prüfungen bestanden."
