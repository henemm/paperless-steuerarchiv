"""Bankverbindung: holt über Enable Banking die Umsätze der eigenen Konten und legt sie ohne Doppel ab.

„bank.py abrufen“ holt einmal und nennt nur das Ergebnis, nie Umsätze oder Kontonummern.
"""

import json
import sys
import time
from datetime import UTC, date, datetime, timedelta

from ablage import ablage, allein, deute, lies, merke, richte_ein, sichere, uebernimm
from anbieter import BEENDET, Stoerung, rufe, rufe_geduldig


def schliesse():
    """Beendet abgelöste und widerrufene Zustimmungen. Was scheitert, kommt beim nächsten Abruf wieder dran."""
    with ablage() as db:
        offen = lies(db, "schliessen") or []
    for kennung in offen:
        try:
            rufe("DELETE", f"/sessions/{kennung}")
        except Exception as grund:
            if getattr(grund, "kennung", None) not in BEENDET:
                continue
        with ablage() as db:
            db.execute("BEGIN IMMEDIATE")
            merke(db, schliessen=[k for k in lies(db, "schliessen") if k != kennung])


def blaettere(konto, fragen):
    gesehen = set()
    while True:
        antwort = rufe_geduldig("GET", f"/accounts/{konto['uid']}/transactions", fragen)
        liste, weiter = antwort.get("transactions"), antwort.get("continuation_key")
        if not isinstance(liste, list) or not isinstance(weiter, str | None):
            raise Stoerung("ANTWORT_UNBRAUCHBAR")
        yield from liste
        if not weiter:
            return
        if weiter in gesehen or len(gesehen) > 2000:
            raise Stoerung("ENDLOSE_LISTE")
        gesehen.add(weiter)
        fragen = {**fragen, "continuation_key": weiter}


def hole(konto):
    heute, gebucht, andere, stoerung, vollstaendig = datetime.now(UTC).date(), [], [], None, False
    von, fragen = None, {"strategy": "longest"}
    if not konto["historie_offen"]:
        # 30 Tage Überlappung für Nachzügler. Weiter als 90 Tage zurück verlangen Banken oft eine neue Bestätigung.
        beginn = date.fromisoformat(konto["bis"]) - timedelta(days=30)
        if beginn >= heute - timedelta(days=89):
            von = beginn.isoformat()
            fragen = {"strategy": "default", "date_from": von}
    try:
        for roh in blaettere(konto, fragen):
            # Ein unlesbarer Umsatz hält die übrigen nicht auf, der Abruf gilt aber als gestört.
            try:
                if not isinstance(roh, dict) or not isinstance(roh.get("status"), str):
                    raise Stoerung("ANTWORT_UNBRAUCHBAR")
                if roh["status"] == "BOOK":
                    gebucht.append(deute(roh))
                else:
                    andere.append(roh)
            except Stoerung as grund:
                stoerung = grund
        vollstaendig = True
    except Stoerung as grund:
        if grund.kennung == "WRONG_TRANSACTIONS_PERIOD" and von:
            return hole({**konto, "historie_offen": 1})
        stoerung = grund
    # Auch ein Teil zählt: Der Rest kommt beim nächsten Mal dazu, doppelt wird dabei nichts.
    with ablage() as db:
        if gebucht:
            erster = min(u["gruppe"][0] for u in gebucht)
            uebernimm(db, konto["kennung"], gebucht, min(von or erster, erster), vollstaendig)
        if vollstaendig:
            db.execute("DELETE FROM vorgemerkt WHERE konto = ?", (konto["kennung"],))
            db.executemany("INSERT INTO vorgemerkt VALUES (?, ?)", [(konto["kennung"], json.dumps(roh, ensure_ascii=False)) for roh in andere])
        if not stoerung:
            db.execute("UPDATE konten SET historie_offen = 0, bis = ? WHERE kennung = ? AND uid = ?", (heute.isoformat(), konto["kennung"], konto["uid"]))
    if stoerung:
        raise stoerung


def hole_alle(konten):
    """Ein gestörtes Konto hält die anderen nicht auf, eine beendete Zustimmung schon. Gibt die erste Störung zurück."""
    erste = None if konten else "NO_ACCOUNTS_ADDED"
    for konto in konten:
        try:
            hole(konto)
        except Stoerung as grund:
            if grund.kennung in BEENDET:
                return grund.kennung
            erste = erste or grund.kennung
        except Exception:
            erste = erste or "INTERN"
    return erste


def abrufen():
    """Holt alle Konten und gibt die Kennung der ersten Störung zurück, sonst None."""
    with allein():
        schliesse()
        with ablage() as db:
            sitzung, konten = lies(db, "sitzung"), db.execute("SELECT * FROM konten WHERE uid IS NOT NULL").fetchall()
            widerruf = "WIDERRUF_OFFEN" if lies(db, "schliessen") else None
        if not sitzung:
            sichere()
            return widerruf or "NICHT_VERBUNDEN"
        stoerung = "EXPIRED_SESSION" if sitzung["bis"] < time.time() else hole_alle(konten)
        with ablage() as db:
            db.execute("BEGIN IMMEDIATE")
            # Während des Abrufs kann neu verbunden worden sein, dann gilt dieses Ergebnis nicht mehr.
            if lies(db, "sitzung") == sitzung:
                merke(db, stoerung=stoerung or widerruf, **({} if stoerung else {"erfolg": time.time()}))
        sichere()
        return stoerung or widerruf


if __name__ == "__main__" and sys.argv[1:] == ["abrufen"]:
    richte_ein()
    kennung = abrufen()
    print(kennung or "OK")
    sys.exit(bool(kennung))
