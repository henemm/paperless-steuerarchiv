"""Ablage der Bankverbindung: Zustand, Konten und Umsätze in einer Datei auf dem verschlüsselten Laufwerk."""

import fcntl
import json
import re
import shutil
import sqlite3
from collections import defaultdict
from contextlib import contextmanager
from datetime import date, timedelta
from decimal import Decimal
from pathlib import Path

from anbieter import Stoerung

ORDNER = Path("/bank")


@contextmanager
def ablage():
    db = sqlite3.connect(ORDNER / "umsaetze.sqlite", timeout=30)
    db.row_factory = sqlite3.Row
    try:
        with db:
            yield db
    finally:
        db.close()


def richte_ein():
    with allein():
        if not (ORDNER / "umsaetze.sqlite").exists() and (ORDNER / "kopie.sqlite").exists():
            # Erst umbenennen, wenn alles da ist: Ein Abbruch darf keine halbe Hauptdatei hinterlassen.
            shutil.copyfile(ORDNER / "kopie.sqlite", ORDNER / "umsaetze.neu")
            (ORDNER / "umsaetze.neu").replace(ORDNER / "umsaetze.sqlite")
        with ablage() as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS zustand (name TEXT PRIMARY KEY, wert TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS konten (kennung TEXT PRIMARY KEY, uid TEXT, historie_offen INTEGER NOT NULL, bis TEXT, roh TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS umsaetze (id INTEGER PRIMARY KEY, konto TEXT NOT NULL REFERENCES konten, tag TEXT NOT NULL,
                    betrag TEXT NOT NULL, waehrung TEXT NOT NULL, richtung TEXT NOT NULL, referenz TEXT, roh TEXT NOT NULL);
                CREATE INDEX IF NOT EXISTS umsaetze_tag ON umsaetze (konto, tag);
                CREATE TABLE IF NOT EXISTS vorgemerkt (konto TEXT NOT NULL REFERENCES konten, roh TEXT NOT NULL);""")


def sichere():
    """Die Sicherung nimmt nur diese Kopie mit, denn die Hauptdatei kann sich währenddessen ändern."""
    neu = ORDNER / "kopie.neu"
    neu.unlink(missing_ok=True)
    with ablage() as db:
        db.commit()
        db.execute("VACUUM INTO ?", (str(neu),))
    neu.replace(ORDNER / "kopie.sqlite")


def lies(db, name):
    zeile = db.execute("SELECT wert FROM zustand WHERE name = ?", (name,)).fetchone()
    return json.loads(zeile["wert"]) if zeile else None


def merke(db, **werte):
    db.executemany("REPLACE INTO zustand VALUES (?, ?)", [(name, json.dumps(wert)) for name, wert in werte.items()])


@contextmanager
def allein(warten=True):
    """Immer nur ein Abruf, auch über Prozesse hinweg."""
    with open(ORDNER / "sperre", "w") as datei:
        fcntl.flock(datei, fcntl.LOCK_EX | (0 if warten else fcntl.LOCK_NB))
        yield


def deute(roh):
    try:
        betrag = roh["transaction_amount"]
        tag = date.fromisoformat(roh.get("booking_date") or roh.get("value_date") or roh.get("transaction_date")).isoformat()
        zahl, waehrung, richtung = str(betrag["amount"]), betrag["currency"], roh["credit_debit_indicator"]
        if not re.fullmatch(r"-?[0-9]{1,15}(\.[0-9]{1,10})?", zahl) or not re.fullmatch("[A-Z]{3}", waehrung) or richtung not in ("CRDT", "DBIT"):
            raise ValueError
        if tag < "2000":  # Platzhalter wie 0001-01-01
            raise ValueError
        gruppe = (tag, f"{Decimal(zahl).normalize():f}", waehrung, richtung)
        namen = [(roh.get(seite) or {}).get("name") or "" for seite in ("creditor", "debtor")]
        text = " ".join(" ".join([*(roh.get("remittance_information") or []), *namen]).casefold().split())
    except (KeyError, TypeError, ValueError, AttributeError):
        raise Stoerung("ANTWORT_UNBRAUCHBAR") from None
    return {"gruppe": gruppe, "referenz": str(roh.get("entry_reference") or "") or None, "text": text, "roh": json.dumps(roh, ensure_ascii=False)}


def verschoben(umsatz):
    """Gleich trotz anderem Buchungstag: Die Bank verlegt ihn manchmal nachträglich."""
    return umsatz["referenz"] and (*umsatz["gruppe"][1:], umsatz["referenz"])


def ordne_zu(neue, alte, vollstaendig):
    """Gibt zu jeder Stelle in neue die passende gespeicherte Zeile zurück, None heißt: noch nicht zu entscheiden."""
    paare, frei = {}, dict(alte)
    for merkmal in (lambda u: u["referenz"] and (u["gruppe"], u["referenz"]), lambda u: (u["gruppe"], u["text"]), lambda u: u["gruppe"]):
        lager = defaultdict(list)
        for nummer, umsatz in frei.items():
            lager[merkmal(umsatz)].append(nummer)
        for stelle, umsatz in enumerate(neue):
            gesucht = merkmal(umsatz)
            if stelle not in paare and gesucht and lager[gesucht]:
                paare[stelle] = lager[gesucht].pop(0)
                del frei[paare[stelle]]
        if not vollstaendig:
            # Verschoben oder neu? Das zeigt erst der fehlende Teil, darin kann der alte Umsatz noch stehen.
            bekannt = {verschoben(u) for u in alte.values()} - {None}
            paare = {**{i: None for i, u in enumerate(neue) if verschoben(u) in bekannt}, **paare}
    return paare


def tausche(neue, alte, paare, ab):
    """Sucht für jeden übrigen Umsatz eine Zeile mit verschobenem Tag, notfalls gibt ein anderer seine dafür ab."""
    zeilen, besitzer = defaultdict(list), {nummer: stelle for stelle, nummer in paare.items()}
    for nummer, umsatz in alte.items():
        zeilen[umsatz["gruppe"]].append(nummer)
        zeilen[verschoben(umsatz)].append(nummer)
    for start in [stelle for stelle in range(len(neue)) if stelle not in paare]:
        herkunft, schlange, ziel, grenze = {}, [start], None, frueher(neue[start]["gruppe"][0])
        for stelle in schlange:
            umsatz = neue[stelle]
            for nummer in [*zeilen[umsatz["gruppe"]], *(zeilen[verschoben(umsatz)] if umsatz["referenz"] else [])]:
                # Zeilen vor dem gelieferten Zeitraum fehlen zu Recht. Sie zählen nur, wenn der übrige Umsatz nah genug liegt.
                if nummer in herkunft or alte[nummer]["gruppe"][0] < min(ab, grenze):
                    continue
                herkunft[nummer] = stelle
                if nummer not in besitzer:
                    ziel = nummer
                    break
                schlange.append(besitzer[nummer])
            if ziel is not None:
                break
        while ziel is not None:
            stelle = herkunft[ziel]
            besitzer[ziel] = stelle
            paare[stelle], ziel = ziel, paare.get(stelle)


def frueher(tag):
    """Weniger als eine Woche, damit wöchentlich Wiederkehrendes mit gleicher Kennung getrennt bleibt."""
    return (date.fromisoformat(tag) - timedelta(days=5)).isoformat()


def uebernimm(db, konto, neue, ab, vollstaendig):
    """Legt gelieferte Umsätze ab, jeden genau einmal.

    Eine verlässliche Kennung gibt es nicht bei jeder Bank. Deshalb zählt die Menge: Liefert die Bank für Tag, Betrag und
    Richtung nicht mehr als gespeichert, sind es dieselben. Kennung und Text entscheiden nur, welcher zu welchem gehört.
    """
    seit = frueher(ab) if vollstaendig else ""
    alte = {z["id"]: deute(json.loads(z["roh"])) for z in db.execute("SELECT id, roh FROM umsaetze WHERE konto = ? AND tag >= ?", (konto, seit))}
    paare = ordne_zu(neue, alte, vollstaendig)
    if vollstaendig:
        tausche(neue, alte, paare, ab)
    for stelle, umsatz in enumerate(neue):
        if stelle not in paare:
            db.execute("INSERT INTO umsaetze (konto, tag, betrag, waehrung, richtung, referenz, roh) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       (konto, *umsatz["gruppe"], umsatz["referenz"], umsatz["roh"]))
        elif paare[stelle] is not None:
            db.execute("UPDATE umsaetze SET tag = ?, referenz = ?, roh = ? WHERE id = ?", (umsatz["gruppe"][0], umsatz["referenz"], umsatz["roh"], paare[stelle]))
