"""Bankverbindung: holt über Enable Banking die Umsätze der eigenen Konten und legt sie ohne Doppel ab.

„bank.py abrufen“ holt einmal und nennt nur das Ergebnis, nie Umsätze oder Kontonummern: OK oder die Kennung der Störung,
das Ende der Zustimmung in Sekunden seit 1970 (0 ohne Verbindung) und die Kennung eines gescheiterten Verbindens vom letzten Tag, sonst „-“.

„bank.py stand“ ist für eine Überwachung und fragt niemanden: GETRENNT, VERBUNDEN oder BEENDET, dazu das Ende der Zustimmung wie oben.
"""

import json
import sys
import time
from datetime import UTC, date, datetime, timedelta

from ablage import ORDNER, ablage, allein, deute, lies, merke, richte_ein, sichere, uebernimm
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


class Abgeloest(Exception):
    pass


def gilt_noch(db, sitzung):
    """Während eines Abrufs kann getrennt oder neu verbunden werden. Mit der alten Zustimmung wird dann nichts mehr geholt oder abgelegt."""
    if lies(db, "sitzung") != sitzung:
        raise Abgeloest


def blaettere(konto, sitzung, fragen):
    def vorher():
        with ablage() as db:
            gilt_noch(db, sitzung)

    gesehen = set()
    while True:
        antwort = rufe_geduldig("GET", f"/accounts/{konto['uid']}/transactions", fragen, vorher=vorher)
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


def hole(konto, sitzung):
    heute, gebucht, andere, stoerung, vollstaendig = datetime.now(UTC).date(), [], [], None, False
    von, fragen = None, {"strategy": "longest"}
    if not konto["historie_offen"]:
        # 30 Tage Überlappung für Nachzügler. Weiter als 90 Tage zurück verlangen Banken oft eine neue Bestätigung.
        beginn = date.fromisoformat(konto["bis"]) - timedelta(days=30)
        if beginn >= heute - timedelta(days=89):
            von = beginn.isoformat()
            fragen = {"strategy": "default", "date_from": von}
    try:
        for roh in blaettere(konto, sitzung, fragen):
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
            return hole({**konto, "historie_offen": 1}, sitzung)
        stoerung = grund
    # Auch ein Teil zählt: Der Rest kommt beim nächsten Mal dazu, doppelt wird dabei nichts.
    with ablage() as db:
        db.execute("BEGIN IMMEDIATE")
        gilt_noch(db, sitzung)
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


def hole_alle(konten, sitzung):
    """Ein gestörtes Konto hält die anderen nicht auf, eine beendete Zustimmung schon. Gibt die erste Störung zurück."""
    erste = None if konten else "NO_ACCOUNTS_ADDED"
    for konto in konten:
        try:
            hole(konto, sitzung)
        except Stoerung as grund:
            if grund.kennung in BEENDET:
                return grund.kennung
            erste = erste or grund.kennung
        except Exception:  # auch Abgeloest, das prüft hole_einmal am Ende selbst
            erste = erste or "INTERN"
    return erste


def hole_einmal():
    schliesse()
    with ablage() as db:
        db.execute("BEGIN")  # Verbindung und Konten aus demselben Augenblick
        sitzung, konten = lies(db, "sitzung"), db.execute("SELECT * FROM konten WHERE uid IS NOT NULL").fetchall()
        widerruf = "WIDERRUF_OFFEN" if lies(db, "schliessen") else None
    if not sitzung:
        return widerruf or "NICHT_VERBUNDEN"
    stoerung = "EXPIRED_SESSION" if sitzung["bis"] < time.time() else hole_alle(konten, sitzung)
    with ablage() as db:
        db.execute("BEGIN IMMEDIATE")
        gilt_noch(db, sitzung)
        merke(db, stoerung=stoerung or widerruf, **({} if stoerung else {"erfolg": time.time()}))
    return stoerung or widerruf


def abrufen():
    """Holt alle Konten und gibt die Kennung der ersten Störung zurück, sonst None."""
    with allein():
        while True:
            try:
                ergebnis = hole_einmal()
            except Abgeloest:
                continue  # inzwischen getrennt oder neu verbunden, also mit dem neuen Stand noch einmal
            sichere()
            return ergebnis


def ist_beendet(sitzung, stoerung):
    return bool(sitzung) and (sitzung["bis"] < time.time() or stoerung in BEENDET)


def stand():
    # Öffnen legt eine fehlende Datei leer an, dann stellte richte_ein sie nicht mehr aus der Kopie her.
    if not (ORDNER / "umsaetze.sqlite").exists():
        sys.exit(1)
    with ablage() as db:
        sitzung, stoerung = lies(db, "sitzung"), lies(db, "stoerung")
    if not sitzung:
        return "GETRENNT 0"
    return f"{'BEENDET' if ist_beendet(sitzung, stoerung) else 'VERBUNDEN'} {int(sitzung['bis'])}"


if __name__ == "__main__" and sys.argv[1:] == ["stand"]:
    print(stand())
if __name__ == "__main__" and sys.argv[1:] == ["abrufen"]:
    richte_ein()
    kennung = abrufen()
    with ablage() as db:
        verbindung, fehler = lies(db, "sitzung"), lies(db, "anmeldefehler")
    # Auf der Seite steht der Fehler bis „bis“, eine Stunde lang. Hier zählt er einen Tag.
    frisch = fehler and time.time() < fehler["bis"] + 23 * 3600
    print(kennung or "OK", int(verbindung["bis"]) if verbindung else 0, fehler["kennung"] if frisch else "-")
    sys.exit(bool(kennung))
