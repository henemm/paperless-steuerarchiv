#!/usr/bin/env bash
# Bankverbindung ohne Docker und ohne echte Bank: Kommt jeder erfundene Umsatz genau einmal an?
# Der Anbieter ist nachgebaut (bank_ersatz.py). Dauert wenige Sekunden.
set -euo pipefail
cd "$(dirname "$0")/.."
ARBEIT=$(mktemp -d -p /dev/shm 2> /dev/null || mktemp -d) # im Arbeitsspeicher, die Zufallsprobe schreibt viel
trap 'rm -rf "$ARBEIT"' EXIT
openssl genrsa -out "$ARBEIT/schluessel" 2048 2> /dev/null
openssl rsa -in "$ARBEIT/schluessel" -pubout -out "$ARBEIT/oeffentlich" 2> /dev/null
BANK_APP=11111111-2222-3333-4444-555555555555 BANK_PAUSEN='0 0' http_proxy=http://127.0.0.1:9 no_proxy='' PYTHONDONTWRITEBYTECODE=1 python3 - "$ARBEIT" <<'PY'
import contextlib
import io
import json
import os
import random
import runpy
import shutil
import sqlite3
import sys
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path

sys.path[:0] = ["bank", "tests"]
import ablage
import anbieter
import bank
from bank_ersatz import Anbieter, umsatz

ARBEIT = Path(sys.argv[1])
anbieter.SCHLUESSEL = ARBEIT / "schluessel"
ersatz = Anbieter(str(ARBEIT / "oeffentlich"), anbieter.APP)
anbieter.API = ersatz.adresse
nummer = 0
STARTWERTE = range(*map(int, os.environ.get("BANK_STARTWERTE", "0 12").split()))


def pruefe(gut, was):
    if not gut:
        sys.exit(f"FEHLT {was}")
    print(f"ok   {was}")


def tag(vor):
    return (datetime.now(UTC).date() - timedelta(days=vor)).isoformat()


def beginne(*umsaetze, uid="konto-a"):
    """Leere Ablage mit einer bestätigten Verbindung und einem Konto."""
    global nummer
    nummer += 1
    ablage.ORDNER = ARBEIT / str(nummer)
    ablage.ORDNER.mkdir()
    ablage.richte_ein()
    with ablage.ablage() as db:
        ablage.merke(db, sitzung={"id": "sitzung-1", "bis": time.time() + 86400})
        db.execute("INSERT INTO konten VALUES ('giro', ?, 1, NULL, '{}')", (uid,))
    ersatz.umsaetze, ersatz.seite, ersatz.leere_seite = {uid: list(umsaetze)}, 100, False
    ersatz.leere()


def frage(sql):
    with ablage.ablage() as db:
        return [tuple(z) for z in db.execute(sql)]


def zustand(name):
    with ablage.ablage() as db:
        return ablage.lies(db, name)


def bestand():
    return sorted((z[0], z[1], " ".join(json.loads(z[2])["remittance_information"])) for z in frage("SELECT tag, betrag, roh FROM umsaetze"))


def kennungen():
    return [z[0] for z in frage("SELECT id FROM umsaetze ORDER BY id")]


# --- Vollständig und genau einmal ---
viele = [umsatz(tag(i), f"{i + 1}.00", f"Zahlung {i}", f"k{i}") for i in range(250)]
beginne(*viele)
ersatz.leere_seite = True
pruefe(bank.abrufen() is None and len(bestand()) == 250, "alle Seiten kommen an, auch nach einer leeren mittendrin")
pruefe(ersatz.aufrufe[0][2] == {"strategy": "longest"} and ersatz.aufrufe[1][2] == {"strategy": "longest", "continuation_key": "seite-1"},
       "der erste Abruf verlangt die längste Historie")
vorher = kennungen()
ersatz.leere()
pruefe(bank.abrufen() is None and kennungen() == vorher, "derselbe Abruf noch einmal: nichts doppelt")
pruefe(ersatz.aufrufe[0][2] == {"strategy": "default", "date_from": tag(30)}, "danach nur noch die letzten 30 Tage")
ersatz.umsaetze["konto-a"].insert(0, umsatz(tag(0), "9.99", "Neu", "neu"))
pruefe(bank.abrufen() is None and len(bestand()) == 251, "ein neuer Umsatz kommt dazu")

beginne(umsatz(tag(1), "3.50", "Kaffee"), umsatz(tag(1), "3.50", "Kaffee"))
bank.abrufen(), bank.abrufen()
pruefe(len(bestand()) == 2, "zwei gleiche Umsätze am selben Tag ohne Kennung bleiben zwei")
ersatz.umsaetze["konto-a"].append(umsatz(tag(1), "3.50", "Kaffee"))
bank.abrufen(), bank.abrufen()
pruefe(len(bestand()) == 3, "ein dritter gleicher Umsatz zählt als dritter")

beginne(umsatz(tag(2), "10.00", "Miete", "1"), umsatz(tag(2), "20.00", "Strom", "2"))
bank.abrufen()
ersatz.umsaetze["konto-a"] = [umsatz(tag(1), "10.00", "Neu", "1"), umsatz(tag(2), "20.0", "Strom", "3"), umsatz(tag(2), "10", "Miete", "2")]
bank.abrufen()
pruefe(bestand() == [(tag(2), "10", "Miete"), (tag(2), "20", "Strom"), (tag(1), "10", "Neu")], "künstliche Kennungen, die sich ändern, stören nicht")

beginne(umsatz(tag(2), "12.00", "KARTE 123"))
bank.abrufen()
ersatz.umsaetze["konto-a"] = [umsatz(tag(2), "12.00", "Bäckerei am Markt", "später")]
bank.abrufen()
pruefe(bestand() == [(tag(2), "12", "Bäckerei am Markt")], "ändert die Bank Text und Kennung, bleibt es ein Umsatz")

for was, alt, neu in (
    ("der Kennung", [("Alpha", "1"), ("Beta", "2")], [("Beta neu", "2"), ("Alpha neu", "1")]),
    ("dem Text", [("Alpha", None), ("Beta", None)], [("Beta", "8"), ("Alpha", "9")]),
):
    beginne(*(umsatz(tag(2), "5.00", *u) for u in alt))
    bank.abrufen()
    ersatz.umsaetze["konto-a"] = [umsatz(tag(2), "5.00", *u) for u in neu]
    bank.abrufen()
    texte = [json.loads(z[0])["remittance_information"][0][:4] for z in frage("SELECT roh FROM umsaetze ORDER BY id")]
    pruefe(texte == ["Alph", "Beta"], f"bei gleichem Betrag und Tag wird nach {was} zugeordnet")

beginne(umsatz(tag(3), "40.00", "Versicherung", "fest"))
bank.abrufen()
vorher = kennungen()
ersatz.umsaetze["konto-a"] = [umsatz(tag(2), "40.00", "Versicherung", "fest")]
bank.abrufen()
pruefe(bestand() == [(tag(2), "40", "Versicherung")] and kennungen() == vorher, "ein verschobener Buchungstag ändert den Umsatz, statt ihn zu verdoppeln")

beginne(umsatz(tag(2), "15.00", "Einkauf", "a"), umsatz(tag(2), "15.00", "Erstattung", "b", richtung="CRDT"))
bank.abrufen()
pruefe(len(bestand()) == 2, "Ausgang und Eingang mit gleichem Betrag bleiben getrennt")

beginne(umsatz(None, "7.00", "Karte", status="PDNG", transaction_date=tag(0)))
bank.abrufen()
pruefe(not bestand() and len(frage("SELECT * FROM vorgemerkt")) == 1, "Vorgemerktes liegt getrennt")
ersatz.umsaetze["konto-a"] = [umsatz(tag(0), "7.00", "Karte")]
bank.abrufen()
pruefe(len(bestand()) == 1 and not frage("SELECT * FROM vorgemerkt"), "wird es gebucht, steht es genau einmal da")

# --- Störungen ---
beginne(*viele)
ersatz.stoerungen = {2: (400, {"error": "ASPSP_ERROR"}, {}), 3: (502, b"kaputt", {})}
pruefe(bank.abrufen() is None and len(bestand()) == 250, "eine vorübergehende Störung wird ausgesessen")

beginne(*viele)
ersatz.stoerungen = {2: (429, {"error": "ASPSP_RATE_LIMIT_EXCEEDED", "message": "DE00 geheim"}, {})}
pruefe(bank.abrufen() == "ASPSP_RATE_LIMIT_EXCEEDED" and len(ersatz.aufrufe) == 2, "eine erreichte Tagesgrenze wird nicht weiter belastet")
pruefe(len(bestand()) == 100 and zustand("stoerung") == "ASPSP_RATE_LIMIT_EXCEEDED" and not zustand("erfolg"), "der Teil bleibt, der Abruf gilt als gestört")
ersatz.leere()
pruefe(bank.abrufen() is None and len(bestand()) == 250 and ersatz.aufrufe[0][2] == {"strategy": "longest"}, "der nächste Abruf holt die Historie ganz nach")
pruefe(zustand("stoerung") is None and zustand("erfolg"), "danach ist die Störung vergessen")

beginne(umsatz(tag(5), "50.00", "Beitrag", "1"))
bank.abrufen()
ersatz.umsaetze["konto-a"] = [umsatz(tag(3), "50.00", "Beitrag", "1"), umsatz(tag(5), "50.00", "Beitrag", "2")]
ersatz.seite = 1
ersatz.leere()
ersatz.stoerungen = {2: (429, {"error": "ASPSP_RATE_LIMIT_EXCEEDED"}, {})}
bank.abrufen()
pruefe(bestand() == [(tag(5), "50", "Beitrag")], "nach einem Abbruch bleibt offen, ob ein Umsatz verschoben oder neu ist")
bank.abrufen()
pruefe(bestand() == [(tag(5), "50", "Beitrag"), (tag(3), "50", "Beitrag")], "der vollständige Abruf danach erkennt ihn als neu")

beginne(umsatz(tag(5), "50.00", "Beitrag", "1"))
bank.abrufen()
ersatz.umsaetze["konto-a"] = [umsatz(tag(3), "50.00", "Beitrag", "1"), umsatz(tag(4), "1.00", "Anderes", "2")]
ersatz.seite = 1
ersatz.leere()
ersatz.stoerungen = {2: (429, {"error": "ASPSP_RATE_LIMIT_EXCEEDED"}, {})}
bank.abrufen(), bank.abrufen()
pruefe(bestand() == [(tag(4), "1", "Anderes"), (tag(3), "50", "Beitrag")], "auch ein verschobener Umsatz steht nach Abbruch und neuem Abruf nur einmal da")

def nach(alt, *lieferungen, neu_verbunden=True, abbruch=False):
    """Bestand nach dem Abruf von alt und danach von jeder Lieferung; bei abbruch kommt zuvor nur deren erste Seite an."""
    beginne(*alt)
    bank.abrufen()
    for lieferung in lieferungen:
        ersatz.umsaetze["konto-a"] = lieferung
        ersatz.leere()
        with ablage.ablage() as db:
            db.execute("UPDATE konten SET historie_offen = ?", (int(neu_verbunden),))
        if abbruch:
            ersatz.seite, ersatz.stoerungen = 1, {2: (429, {"error": "ASPSP_RATE_LIMIT_EXCEEDED"}, {})}
            bank.abrufen()
        pruefe(bank.abrufen() is None, "   (Abruf vollständig)")
    return [(z[0], z[2]) for z in bestand()]


fest = lambda vor: umsatz(tag(vor), "50.00", "Beitrag", "fest")
pruefe(nach([fest(5)], [fest(4)]) == [(tag(4), "Beitrag")], "neu verbunden: auch der älteste Umsatz wird verschoben, nicht verdoppelt")
alt = umsatz(tag(9), "1.00", "Älter", "alt")
pruefe(nach([fest(5), alt], [fest(3), alt], abbruch=True) == [(tag(9), "Älter"), (tag(3), "Beitrag")], "neu verbunden mit Abbruch: der verschobene Umsatz steht einmal da")
beginne(fest(5))
bank.abrufen()
ersatz.umsaetze["konto-a"] = [fest(4)]
ersatz.leere()
ersatz.stoerungen = {1: (422, {"error": "WRONG_TRANSACTIONS_PERIOD"}, {})}
bank.abrufen()
pruefe([z[0] for z in bestand()] == [tag(4)], "ebenso beim größten erlaubten Zeitraum")
pruefe(len(nach([fest(12)], [umsatz(tag(5), "50.00", "Beitrag", "fest")])) == 2, "eine Woche später mit gleicher Kennung ist es ein neuer Umsatz")
gleich = lambda vor, kennung: umsatz(tag(vor), "50.00", "Beitrag", kennung)
pruefe(nach([gleich(5, "a"), gleich(3, "b")], [gleich(3, "a"), gleich(2, "b")], neu_verbunden=False) == [(tag(3), "Beitrag"), (tag(2), "Beitrag")],
       "rücken zwei gleich hohe Umsätze nacheinander weiter, bleiben es zwei")
pruefe(nach([gleich(5, "1"), gleich(3, "2")], [gleich(5, "3"), gleich(3, "1")], neu_verbunden=False) == [(tag(5), "Beitrag"), (tag(3), "Beitrag")],
       "neu vergebene Kennungen bei gleich hohen Umsätzen ebenso")
pruefe(nach([gleich(5, "a"), gleich(3, "b")], [gleich(3, "a"), gleich(2, "b")]) == [(tag(3), "Beitrag"), (tag(2), "Beitrag")], "auch neu verbunden, wenn einer davon der älteste ist")
taeglich = [gleich(i, str(i)) for i in range(1, 32)]
pruefe(len(nach(taeglich, [gleich(i, str(i + 1)) for i in range(31)], neu_verbunden=False)) == 32
       and len(nach(taeglich, [gleich(i, str(i + 1)) for i in range(20)])) == 32, "tägliche gleiche Umsätze mit fortlaufender Nummer: der neue geht nicht unter")
pruefe(nach([gleich(5, "a"), gleich(3, "b")], [gleich(3, "a"), gleich(2, "b")], neu_verbunden=False, abbruch=True) == [(tag(3), "Beitrag"), (tag(2), "Beitrag")],
       "auch wenn dazwischen ein Abruf abbricht")

pruefe(nach([fest(20)], [fest(14)], neu_verbunden=False) == [(tag(14), "Beitrag")], "im gelieferten Zeitraum darf ein Umsatz auch weiter als fünf Tage rücken")
beginne(fest(36))
bank.abrufen()
ersatz.leere()
ersatz.stoerungen = {1: (200, {"transactions": [fest(36)], "continuation_key": None}, {})}
pruefe(bank.abrufen() is None and len(bestand()) == 1, "liefert die Bank Älteres als verlangt, wird es nicht verdoppelt")
frueh = umsatz(tag(40), "1.00", "Früh", "früh")
pruefe(nach([fest(20), frueh], [fest(3), frueh], abbruch=True) == [(tag(40), "Früh"), (tag(3), "Beitrag")], "ein Abbruch vergleicht auch mit Umsätzen vor dem gelieferten Teil")
pruefe(nach([umsatz(tag(2), "12.00", "KARTE 123", "a"), alt], [umsatz(tag(2), "12.00", "Bäckerei", "b"), alt], abbruch=True) == [(tag(9), "Älter"), (tag(2), "Bäckerei")],
       "ändern sich Text und Kennung, bleibt es auch nach einem Abbruch ein Umsatz")
beginne(gleich(3, "1"), gleich(5, "1"))
bank.abrufen()
ersatz.umsaetze["konto-a"] = [gleich(3, "1"), gleich(3, "9"), gleich(5, "1")]
ersatz.leere()
ersatz.seite, ersatz.stoerungen = 2, {2: (429, {"error": "ASPSP_RATE_LIMIT_EXCEEDED"}, {})}
bank.abrufen()
pruefe([z[0] for z in bestand()] == [tag(5), tag(3), tag(3)], "ein Abbruch verschiebt keinen Umsatz, der noch kommen kann")

# Erfundene Bank über viele Tage: neue und verschobene Umsätze, Abbrüche, neue Bestätigungen. Fester Startwert, also wiederholbar.
# Ohne Unterschriften, die sind oben geprüft und kosten hier nur Zeit.
unterschreibe, anbieter.ausweis = anbieter.ausweis, lambda: "ohne"
ersatz.ausweis_gilt = lambda _: True
for art in ("feste", "keine", "fortlaufende"):
    for start in STARTWERTE:
        wuerfel = random.Random(start)
        beginne()
        echte = []
        for runde in range(6):
            echte += [[wuerfel.randint(0, 25), wuerfel.choice(("5.00", "7.00")), f"e{start}-{runde}-{i}"] for i in range(wuerfel.randint(0, 3))]
            for e in echte if art == "feste" else []:
                e[0] = max(0, e[0] - wuerfel.choice((0, 0, 0, 1, 2)))
            echte.sort(key=lambda e: e[0])
            kennung = {"feste": lambda i, e: e[2], "keine": lambda i, e: None, "fortlaufende": lambda i, e: str(len(echte) - i)}[art]
            ersatz.umsaetze["konto-a"] = [umsatz(tag(e[0]), e[1], "Zahlung", kennung(i, e)) for i, e in enumerate(echte)]
            ersatz.leere()
            ersatz.seite = 2
            if wuerfel.random() < 0.3:
                with ablage.ablage() as db:
                    db.execute("UPDATE konten SET historie_offen = 1")
            if wuerfel.random() < 0.5:
                ersatz.stoerungen = {2: (429, {"error": "ASPSP_RATE_LIMIT_EXCEEDED"}, {})}
                bank.abrufen()
                ersatz.leere()
            if bank.abrufen() is not None or sorted(z[:2] for z in bestand()) != sorted((tag(e[0]), e[1][0]) for e in echte):
                sys.exit(f"FEHLT Zufallsprobe, {art} Kennungen, Start {start}, Runde {runde}")
    print(f"ok   Zufallsprobe, {art} Kennungen: jeder Umsatz genau einmal")
anbieter.ausweis = unterschreibe
del ersatz.ausweis_gilt

beginne(umsatz(tag(0), "7.00", "Karte", status="PDNG"))
bank.abrufen()
ersatz.umsaetze["konto-a"] = viele[:3]
ersatz.leere()
ersatz.seite, ersatz.stoerungen = 1, {2: (429, {"error": "ASPSP_RATE_LIMIT_EXCEEDED"}, {})}
bank.abrufen()
pruefe(len(frage("SELECT * FROM vorgemerkt")) == 1, "bei einem Abbruch bleibt Vorgemerktes stehen")

for status, kennung in ((401, "EXPIRED_SESSION"), (400, "REVOKED_SESSION")):
    beginne(*viele)
    with ablage.ablage() as db:
        db.execute("INSERT INTO konten VALUES ('spar', 'konto-b', 1, NULL, '{}')")
    ersatz.stoerungen = {1: (status, {"error": kennung}, {})}
    pruefe(bank.abrufen() == kennung and len(ersatz.aufrufe) == 1, f"{kennung}: kein weiterer Versuch, neu verbinden")

beginne(*viele)
with ablage.ablage() as db:
    db.execute("INSERT INTO konten VALUES ('fremd', 'konto-weg', 1, NULL, '{}')")
pruefe(bank.abrufen() == "ACCOUNT_DOES_NOT_EXIST" and len(bestand()) == 250, "ein gestörtes Konto hält die anderen nicht auf und wird gemeldet")

beginne(*viele[:3], "kein Umsatz", {"status": "BOOK"}, umsatz(tag(1), "viel", "Unsinn"), umsatz(None, "7.00", status="PDNG"))
pruefe(bank.abrufen() == "ANTWORT_UNBRAUCHBAR" and len(bestand()) == 3, "Unlesbares wird gemeldet, der Rest kommt an")
pruefe(len(frage("SELECT * FROM vorgemerkt")) == 1 and frage("SELECT historie_offen FROM konten") == [(1,)], "Vorgemerktes auch, die Historie bleibt offen")
geld = lambda **mehr: umsatz(tag(1), "1.00", transaction_amount={"currency": "EUR", "amount": "1.00", **mehr})
for was, unsinn in (("Betrag NaN", geld(amount="NaN")), ("Betrag Infinity", geld(amount="Infinity")), ("Betrag 1E+999999", geld(amount="1E+999999")),
                    ("Betrag null", geld(amount=None)), ("Währung null", geld(currency=None)), ("Währung als Liste", geld(currency=["EUR"])),
                    ("keine Richtung", umsatz(tag(1), "1.00", richtung=None)), ("kein Status", umsatz(tag(1), "1.00", status=None)),
                    ("Tag 0001-01-01", umsatz("0001-01-01", "1.00"))):
    beginne(unsinn, *viele[:3])
    pruefe(bank.abrufen() == "ANTWORT_UNBRAUCHBAR" and len(bestand()) == 3, f"{was} wird gemeldet, der Rest kommt an")
beginne(umsatz(tag(1), "1.00", "Gruß \ud83d", "k\ud83d"), umsatz(tag(0), "2.00", "\ud83d", status="PDNG"))
bank.abrufen()
pruefe(bank.abrufen() is None and bestand() == [(tag(1), "1", "Gruß ?")], "ein halbes Zeichen im Text hält nichts auf und verdoppelt nichts")
for koerper in (b"", {}, {"error": "x"}, {"transactions": False}, {"transactions": None}, b"<html>", [], {"transactions": {"a": 1}}, {"transactions": [], "continuation_key": {"a": 1}}):
    beginne()
    ersatz.stoerungen = {1: (200, koerper, {})}
    pruefe(bank.abrufen() == "ANTWORT_UNBRAUCHBAR" and not zustand("erfolg"), f"unbrauchbare Antwort {str(koerper)[:40]} gilt nicht als Erfolg")
beginne()
ersatz.stoerungen = {n: (200, {"transactions": [], "continuation_key": "immer"}, {}) for n in range(1, 9)}
pruefe(bank.abrufen() == "ENDLOSE_LISTE" and len(ersatz.aufrufe) == 2, "eine Liste ohne Ende wird abgebrochen")

beginne(*viele)
with ablage.ablage() as db:
    ablage.merke(db, sitzung={"id": "sitzung-1", "bis": time.time() - 1})
pruefe(bank.abrufen() == "EXPIRED_SESSION" and not ersatz.aufrufe, "nach Ablauf der Zustimmung geht nichts mehr hinaus")
with ablage.ablage() as db:
    ablage.merke(db, sitzung=None)
pruefe(bank.abrufen() == "NICHT_VERBUNDEN" and not ersatz.aufrufe, "ohne Verbindung geht nichts hinaus")

beginne(*viele)
with ablage.ablage() as db:
    db.execute("INSERT INTO konten VALUES ('andere', 'konto-b', 1, NULL, '{}')")
ersatz.umsaetze["konto-b"] = viele[:7]
ersatz.stoerungen = {1: (200, b"[" * 200_000, {})}
pruefe(bank.abrufen() == "INTERN" and zustand("stoerung") == "INTERN" and len(bestand()) == 7 and (ablage.ORDNER / "kopie.sqlite").exists(),
       "ein unerwarteter Fehler trifft nur ein Konto und wird gemeldet")

beginne(*viele[:3])
bank.abrufen()
ersatz.leere()
ersatz.stoerungen = {1: (422, {"error": "WRONG_TRANSACTIONS_PERIOD"}, {})}
pruefe(bank.abrufen() is None and [a[2]["strategy"] for a in ersatz.aufrufe] == ["default", "longest"], "ist der Zeitraum zu lang, gilt der größte erlaubte")
ersatz.leere()
ersatz.stoerungen = {n: (422, {"error": "WRONG_TRANSACTIONS_PERIOD"}, {}) for n in (1, 2, 3)}
pruefe(bank.abrufen() == "WRONG_TRANSACTIONS_PERIOD" and len(ersatz.aufrufe) == 2, "aber nur ein Versuch")

# --- Neue Bestätigung und lange Pause ---
beginne(*viele)
bank.abrufen()
ersatz.umsaetze = {"konto-neu": viele}
with ablage.ablage() as db:
    db.execute("UPDATE konten SET uid = 'konto-neu', historie_offen = 1")
    ablage.merke(db, sitzung={"id": "sitzung-2", "bis": time.time() + 86400}, schliessen=["sitzung-1"])
ersatz.leere()
ersatz.stoerungen = {1: (500, {"error": "ASPSP_ERROR"}, {})}
vorher = zustand("erfolg")
pruefe(bank.abrufen() == "WIDERRUF_OFFEN" and len(bestand()) == 250 and zustand("erfolg") > vorher, "nach neuer Bestätigung kommt nichts doppelt")
pruefe(zustand("schliessen") == ["sitzung-1"], "eine nicht beendete alte Zustimmung wird gemeldet und bleibt vorgemerkt")
pruefe(bank.abrufen() is None and zustand("schliessen") == [] and [a[1] for a in ersatz.aufrufe if a[0] == "DELETE"] == ["/sessions/sitzung-1"] * 2, "beim nächsten Abruf wird sie beendet")
for pause, erwartet in ((59, {"strategy": "default", "date_from": tag(89)}), (60, {"strategy": "longest"})):
    with ablage.ablage() as db:
        db.execute("UPDATE konten SET bis = ?", (tag(pause),))
    ersatz.leere()
    bank.abrufen()
    pruefe(ersatz.aufrufe[0][2] == erwartet, f"nach {pause} Tagen Pause bleibt keine Lücke")

with ablage.ablage() as db:
    ablage.merke(db, sitzung=None, schliessen=["sitzung-2"])
ersatz.leere()
ersatz.stoerungen = {1: (500, {"error": "ASPSP_ERROR"}, {})}
pruefe(bank.abrufen() == "WIDERRUF_OFFEN", "ein nicht gelungener Widerruf wird gemeldet")
pruefe(bank.abrufen() == "NICHT_VERBUNDEN" and zustand("schliessen") == [], "und beim nächsten Mal nachgeholt")
kopie = sqlite3.connect(ablage.ORDNER / "kopie.sqlite")
pruefe(dict(kopie.execute("SELECT name, wert FROM zustand"))["sitzung"] == "null", "die Sicherungskopie kennt die widerrufene Zustimmung nicht mehr")
kopie.close()
beginne()
with ablage.ablage() as db:
    ablage.merke(db, schliessen=["sitzung-0"])
ersatz.stoerungen = {1: (500, {"error": "ASPSP_ERROR"}, {})}
bank.abrufen()
pruefe(zustand("stoerung") == "WIDERRUF_OFFEN", "ein offener Widerruf steht auch im Stand")
ersatz.leere()
ersatz.stoerungen = {1: (400, {"error": "CLOSED_SESSION"}, {})}
pruefe(bank.abrufen() is None and zustand("schliessen") == [], "eine schon beendete Zustimmung gilt als erledigt")


def verbinde_neu():
    with ablage.ablage() as db:
        db.execute("UPDATE konten SET uid = 'konto-neu', historie_offen = 1")
        ablage.merke(db, sitzung={"id": "sitzung-2", "bis": time.time() + 86400}, stoerung=None)


def trenne():
    with ablage.ablage() as db:
        db.execute("UPDATE konten SET uid = NULL")
        ablage.merke(db, sitzung=None)


def zugaenge():
    return [a[1].split("/")[2] for a in ersatz.aufrufe]


for was, stoerungen in (("neu verbunden", {}), ("die alte Zustimmung beendet", {2: (401, {"error": "EXPIRED_SESSION"}, {})})):
    beginne(*viele)
    ersatz.umsaetze["konto-neu"] = viele
    ersatz.waehrend, ersatz.stoerungen = {2: verbinde_neu}, stoerungen
    pruefe(bank.abrufen() is None and zugaenge() == ["konto-a"] * 2 + ["konto-neu"] * 3 and len(bestand()) == 250 and frage("SELECT uid, historie_offen FROM konten") == [("konto-neu", 0)]
           and zustand("stoerung") is None, f"wird währenddessen {was}, beginnt der Abruf mit der neuen von vorn")
for was, wann, stoerungen in (("mitten im Blättern", 2, {}), ("bei der letzten Seite", 3, {}), ("vor einem neuen Versuch", 1, {1: (500, {"error": "ASPSP_ERROR"}, {})})):
    beginne(*viele)
    with ablage.ablage() as db:
        db.execute("INSERT INTO konten VALUES ('zweites', 'konto-b', 1, NULL, '{}')")
    ersatz.umsaetze["konto-b"] = viele
    ersatz.waehrend, ersatz.stoerungen = {wann: trenne}, stoerungen
    pruefe(bank.abrufen() == "NICHT_VERBUNDEN" and zugaenge() == ["konto-a"] * wann and not bestand() and not zustand("erfolg"), f"wird {was} getrennt, geht nichts mehr hinaus und nichts wird abgelegt")


def probiere():
    try:
        with ablage.allein(warten=False):
            frei.append(True)
    except BlockingIOError:
        frei.append(False)


frei = []
beginne(*viele)
ersatz.waehrend = {1: probiere, 3: probiere}
bank.abrufen()
probiere()
pruefe(frei == [False, False, True], "zwei Abrufe laufen nie gleichzeitig")

# --- Sicherungskopie und Befehl ---
beginne(*viele)
bank.abrufen()
for name in ("umsaetze.sqlite", "sperre"):
    (ablage.ORDNER / name).unlink()
ablage.richte_ein()
pruefe(len(bestand()) == 250 and zustand("sitzung"), "aus der Kopie entsteht der ganze Stand wieder")
(ablage.ORDNER / "umsaetze.sqlite").unlink()
kopiere = shutil.copyfile


def brich_ab(von, nach):
    Path(nach).write_bytes(Path(von).read_bytes()[:5000])
    raise OSError


shutil.copyfile = brich_ab
with contextlib.suppress(OSError):
    ablage.richte_ein()
shutil.copyfile = kopiere
ablage.richte_ein()
pruefe(len(bestand()) == 250, "auch wenn das Wiederherstellen beim ersten Mal abbricht")


def befehl(name="abrufen"):
    ausgabe = io.StringIO()
    sys.argv = ["bank.py", name]
    try:
        with contextlib.redirect_stdout(ausgabe), contextlib.redirect_stderr(ausgabe):
            runpy.run_path("bank/bank.py", run_name="__main__")
    except SystemExit as ende:
        return ausgabe.getvalue(), int(ende.code)
    return ausgabe.getvalue(), 0


def merke(**werte):
    with ablage.ablage() as db:
        ablage.merke(db, **werte)
        return ablage.lies(db, "sitzung")


ende = int(merke()["bis"])
pruefe(befehl() == (f"OK {ende} -\n", 0), "der Befehl nennt nur das Ergebnis und das Ende der Zustimmung")
merke(anmeldefehler={"kennung": "BANK_UNBEKANNT", "bis": time.time() - 22 * 3600})
pruefe(befehl() == (f"OK {ende} BANK_UNBEKANNT\n", 0), "ein gescheitertes Verbinden nennt er einen Tag lang")
merke(anmeldefehler={"kennung": "BANK_UNBEKANNT", "bis": time.time() - 24 * 3600})
ersatz.leere()
ersatz.stoerungen = {1: (400, {"error": "Konto DE00 gesperrt", "message": "DE00 geheim"}, {})}
pruefe(befehl() == (f"HTTP_400 {ende} -\n", 1), "Texte des Anbieters bleiben draußen, der Befehl endet mit Fehler")
merke(sitzung=None)
pruefe(befehl() == ("NICHT_VERBUNDEN 0 -\n", 1), "ohne Verbindung sagt er das")

# --- Stand für eine Überwachung ---
ersatz.leere()
merke(stoerung="EXPIRED_SESSION")
pruefe(befehl("stand") == ("GETRENNT 0\n", 0), "der Stand ohne Verbindung")
merke(sitzung={"id": "sitzung-1", "bis": ende}, stoerung="ASPSP_ERROR")
with ablage.allein():
    pruefe(befehl("stand") == (f"VERBUNDEN {ende}\n", 0), "der Stand mit Verbindung, auch gestört und während eines Abrufs")
for kennung in sorted(anbieter.BEENDET):
    merke(stoerung=kennung)
    pruefe(befehl("stand") == (f"BEENDET {ende}\n", 0), f"der Stand nach dem Ende der Zustimmung ({kennung})")
merke(sitzung={"id": "sitzung-1", "bis": time.time() - 60}, stoerung=None)
pruefe(befehl("stand")[0].startswith("BEENDET "), "abgelaufen gilt sofort als beendet, nicht erst nach dem nächsten Abruf")
pruefe(not ersatz.aufrufe, "der Stand kostet keinen Aufruf beim Anbieter")
(ablage.ORDNER / "umsaetze.sqlite").unlink()
pruefe(befehl("stand") == ("", 1) and not (ablage.ORDNER / "umsaetze.sqlite").exists(),
       "ohne Ablage endet er mit Fehler und legt keine leere an, die das Wiederherstellen aus der Kopie verhindern würde")
PY
