#!/usr/bin/env bash
# Zustimmung bei der Bank ohne echte Bank: erteilen, erneuern, widerrufen. Gilt jede Rückkehr nur einmal, und bleibt keine Zustimmung unbemerkt offen?
# Der Anbieter ist nachgebaut (bank_ersatz.py). Dauert wenige Sekunden.
set -euo pipefail
cd "$(dirname "$0")/.."
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
openssl genrsa -out "$ARBEIT/schluessel" 2048 2> /dev/null
openssl rsa -in "$ARBEIT/schluessel" -pubout -out "$ARBEIT/oeffentlich" 2> /dev/null
BANK_APP=11111111-2222-3333-4444-555555555555 BANK_PAUSEN='0 0' BANK_URL=https://archiv.example/bank/ BANK_NAME=Musterbank BANK_LAND=DE \
  PYTHONDONTWRITEBYTECODE=1 python3 - "$ARBEIT" <<'PY'
import sqlite3
import sys
import threading
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path

sys.path[:0] = ["bank", "tests"]
import ablage
import anbieter
import bank
import zustimmung
from bank_ersatz import Anbieter, umsatz

ARBEIT = Path(sys.argv[1])
anbieter.SCHLUESSEL = ARBEIT / "schluessel"
ersatz = Anbieter(str(ARBEIT / "oeffentlich"), anbieter.APP)
anbieter.API = ersatz.adresse
MUSTERBANK, ZIEL = ersatz.banken, ersatz.ziel
nummer = 0


def pruefe(gut, was):
    if not gut:
        sys.exit(f"FEHLT {was}")
    print(f"ok   {was}")


def neu():
    global nummer
    nummer += 1
    ablage.ORDNER = ARBEIT / str(nummer)
    ablage.ORDNER.mkdir()
    ablage.richte_ein()
    ersatz.banken, ersatz.ziel, ersatz.wunsch = MUSTERBANK, ZIEL, None
    ersatz.leere()


def zustand(name):
    with ablage.ablage() as db:
        return ablage.lies(db, name)


def konten():
    with ablage.ablage() as db:
        return [tuple(z) for z in db.execute("SELECT kennung, uid, historie_offen FROM konten ORDER BY kennung")]


def anzahl():
    with ablage.ablage() as db:
        return db.execute("SELECT count(*) FROM umsaetze").fetchone()[0]


def grund(schritt, *angaben):
    try:
        schritt(*angaben)
    except anbieter.Stoerung as stoerung:
        return stoerung.kennung


def sitzung(kennung, *paare, **mehr):
    """Antwort nach der Bestätigung; paare sind (gleichbleibende Kennung, uid)."""
    bis = (datetime.now(UTC) + timedelta(days=180)).isoformat()
    return {"session_id": kennung, "access": {"valid_until": bis}, "accounts": [{"identification_hash": k, "uid": u, "account_id": {"iban": "erfunden"}} for k, u in paare], **mehr}


def setze(**werte):
    with ablage.ablage() as db:
        ablage.merke(db, **werte)


def verbinde(code):
    with ablage.ablage() as db:
        marke = zustimmung.marke_von(db)
    zustimmung.verbinde(code, marke)


def geschlossen():
    return [a[1].removeprefix("/sessions/") for a in ersatz.aufrufe if a[0] == "DELETE"]


# --- Beginnen ---
neu()
pruefe(zustimmung.beginne() == ZIEL, "es geht auf der Seite der Bank weiter")
wunsch = ersatz.wunsch
pruefe(wunsch["access"]["transactions"] is True and wunsch["access"]["balances"] is False and set(wunsch["access"]) == {"valid_until", "transactions", "balances"},
       "verlangt werden nur die Umsätze, nicht der Kontostand")
rest = datetime.fromisoformat(wunsch["access"]["valid_until"]) - datetime.now(UTC)
pruefe(timedelta(days=179) < rest < timedelta(days=180, minutes=-30), "die Zustimmung gilt fast so lange, wie die eigene Bank erlaubt")
pruefe(wunsch["redirect_url"] == "https://archiv.example/bank/rueckkehr" and wunsch["aspsp"] == {"name": "Musterbank", "country": "DE"} and wunsch["psu_type"] == "personal",
       "Bank und Rückkehradresse stimmen")
erstes = wunsch["state"]
setze(anmeldefehler={"kennung": "ABGEBROCHEN", "bis": time.time() + 60})
zustimmung.beginne()
pruefe(zustand("anmeldefehler") is None and 3500 < zustand("anmeldung")["bis"] - time.time() <= 3600, "ein früherer Fehler ist vergessen, die Bestätigung hat eine Stunde Zeit")
pruefe(len(erstes) >= 40 and ersatz.wunsch["state"] != erstes, "jede Anmeldung bekommt ein eigenes Merkmal")
pruefe(not zustimmung.loese_ein(erstes), "eine neuere Anmeldung löst die ältere ab")

for was, banken, kennung in (("unbekannte Bank", MUSTERBANK[:1], "BANK_UNBEKANNT"), ("unlesbare Liste", ["x"], "ANTWORT_UNBRAUCHBAR"),
                             ("Dauer als Text", [{**MUSTERBANK[1], "maximum_consent_validity": "180"}], "ANTWORT_UNBRAUCHBAR"),
                             ("Dauer null", [{**MUSTERBANK[1], "maximum_consent_validity": 0}], "ANTWORT_UNBRAUCHBAR"),
                             ("Dauer unermesslich", [{**MUSTERBANK[1], "maximum_consent_validity": 10**12}], "ANTWORT_UNBRAUCHBAR")):
    neu()
    ersatz.banken = banken
    pruefe(grund(zustimmung.beginne) == kennung and ersatz.wunsch is None, f"{was}: keine Anmeldung")
for ziel in ("http://bank.example/", "javascript:alert(1)", "https://bank.example/\r\nX: y", None):
    neu()
    ersatz.ziel = ziel
    pruefe(grund(zustimmung.beginne) == "ANTWORT_UNBRAUCHBAR" and not zustand("anmeldung"), f"Ziel {ziel!r} wird nicht angesteuert")

# --- Rückkehr ---
neu()
pruefe(not zustimmung.loese_ein(""), "ohne begonnene Anmeldung gilt keine Rückkehr")
zustimmung.beginne()
merkmal = ersatz.wunsch["state"]
pruefe(not zustimmung.loese_ein("falsch") and not zustimmung.loese_ein("") and not zustimmung.loese_ein("ü\ud83d"), "ein fremdes Merkmal gilt nicht")
pruefe(zustimmung.loese_ein(merkmal) and not zustimmung.loese_ein(merkmal), "das eigene gilt danach noch, aber nur einmal")
zustimmung.beginne()
with ablage.ablage() as db:
    ablage.merke(db, anmeldung={**ablage.lies(db, "anmeldung"), "bis": time.time() - 1})
pruefe(not zustimmung.loese_ein(ersatz.wunsch["state"]), "nach einer Stunde ist sie abgelaufen")
for _ in range(10):
    zustimmung.beginne()
    merkmal, marken = ersatz.wunsch["state"], []
    faeden = [threading.Thread(target=lambda: marken.append(zustimmung.loese_ein(merkmal))) for _ in range(8)]
    for schritt in (threading.Thread.start, threading.Thread.join):
        for faden in faeden:
            schritt(faden)
    if len(marken) != 8 or len([m for m in marken if m]) != 1:
        pruefe(False, "kommt dieselbe Rückkehr achtmal gleichzeitig, gilt sie einmal")
pruefe(True, "kommt dieselbe Rückkehr achtmal gleichzeitig, gilt sie einmal")

# --- Verbinden und erneuern ---
neu()
ersatz.umsaetze = {"uid-1": [umsatz("2026-01-02", "5.00", "Kaffee", "a"), umsatz("2026-01-03", "7.00", "Brot", "b")]}
ersatz.sitzungen = {"code-1": sitzung("sitzung-1", ("giro", "uid-1"), ("gesperrt", None))}
verbinde("code-1")
pruefe(zustand("sitzung")["id"] == "sitzung-1" and zustand("sitzung")["bis"] > time.time() + 179 * 86400, "die Verbindung steht mit ihrem Ende")
pruefe(konten() == [("gesperrt", None, 1), ("giro", "uid-1", 1)] and bank.abrufen() is None and anzahl() == 2, "die Umsätze kommen, ein gesperrtes Konto stört nicht")
pruefe(grund(verbinde, "code-1") == "WRONG_AUTHORIZATION_CODE" and zustand("sitzung")["id"] == "sitzung-1", "ein verbrauchter Code ändert nichts")

ersatz.umsaetze = {"uid-2": ersatz.umsaetze["uid-1"]}
ersatz.sitzungen = {"code-2": sitzung("sitzung-2", ("giro", "uid-2"))}
with ablage.ablage() as db:
    db.execute("INSERT INTO konten VALUES ('entfallen', 'uid-alt', 0, NULL, '{}')")
setze(schliessen=["sitzung-0"], stoerung="EXPIRED_SESSION", anmeldefehler={"kennung": "NETZ", "bis": time.time() + 60})
verbinde("code-2")
pruefe(zustand("schliessen") == ["sitzung-0", "sitzung-1"] and zustand("stoerung") is None and zustand("anmeldefehler") is None,
       "frühere Störungen sind erledigt, noch offene Zustimmungen bleiben vorgemerkt")
pruefe(konten()[0] == ("entfallen", None, 0), "ein nicht mehr freigegebenes Konto wird nicht weiter abgefragt")
with ablage.ablage() as db:
    db.execute("DELETE FROM konten WHERE kennung = 'entfallen'")
pruefe(konten() == [("gesperrt", None, 1), ("giro", "uid-2", 1)], "nach dem Erneuern gilt der neue Zugang zum selben Konto")
ersatz.leere()
pruefe(bank.abrufen() is None and anzahl() == 2 and geschlossen() == ["sitzung-0", "sitzung-1"], "nichts steht doppelt, und die alte Zustimmung wird beendet")
ersatz.sitzungen = {"code-3": sitzung("sitzung-2", ("giro", "uid-2"))}
verbinde("code-3")
pruefe(not zustand("schliessen"), "kommt dieselbe Zustimmung zurück, wird sie nicht beendet")

for was, antwort, kennung in (("zwei gleiche Konten", sitzung("sitzung-9", ("giro", "a"), ("giro", "b")), "KONTO_DOPPELT"), ("kein Ende", sitzung("sitzung-9", access={}), "ANTWORT_UNBRAUCHBAR"),
                              ("Konto ohne Kennung", sitzung("sitzung-9", (None, "a")), "ANTWORT_UNBRAUCHBAR"), ("Konto mit leerer Kennung", sitzung("sitzung-9", ("", "a")), "ANTWORT_UNBRAUCHBAR"),
                              ("Zugang als Zahl", sitzung("sitzung-9", ("giro", 5)), "ANTWORT_UNBRAUCHBAR"),
                              *((f"Zugang {uid[:3]!r} mit {len(uid)} Zeichen", sitzung("sitzung-9", ("giro", "a"), ("zweites", uid)), "ANTWORT_UNBRAUCHBAR") for uid in ("a/b", "ü", "a" * 65, "a\n")),
                              ("Konten als Text", sitzung("sitzung-9", accounts=["giro"]), "ANTWORT_UNBRAUCHBAR"),
                              ("Kontenliste fehlt", sitzung("sitzung-9", accounts=None), "ANTWORT_UNBRAUCHBAR"), ("Kontenliste ist keine", sitzung("sitzung-9", accounts={}), "ANTWORT_UNBRAUCHBAR"),
                              ("keine Konten", sitzung("sitzung-9"), "NO_ACCOUNTS_ADDED"), ("nur gesperrte Konten", sitzung("sitzung-9", ("giro", None)), "NO_ACCOUNTS_ADDED"),
                              ("schon abgelaufen", sitzung("sitzung-9", ("giro", "a"), access={"valid_until": "2020-01-01T00:00:00Z"}), "ANTWORT_UNBRAUCHBAR"),
                              ("Ende außerhalb des Kalenders", sitzung("sitzung-9", ("giro", "a"), access={"valid_until": "0001-01-01T00:00:00+14:00"}), "ANTWORT_UNBRAUCHBAR"),
                              ("Ende als Zahl", sitzung("sitzung-9", ("giro", "a"), access={"valid_until": 5}), "ANTWORT_UNBRAUCHBAR")):
    ersatz.leere()
    ersatz.sitzungen = {"code-9": antwort}
    pruefe(grund(verbinde, "code-9") == kennung and zustand("sitzung")["id"] == "sitzung-2" and konten()[1] == ("giro", "uid-2", 1) and geschlossen() == ["sitzung-9"],
           f"{was}: die alte Verbindung bleibt, die neue Zustimmung wird gleich beendet")
ersatz.leere()
ersatz.sitzungen = {"code-9": sitzung("sitzung-9", ("giro", "a"), ("giro", "b"))}
ersatz.stoerungen = {2: (500, {"error": "ASPSP_ERROR"}, {})}
pruefe(grund(verbinde, "code-9") == "KONTO_DOPPELT" and zustand("schliessen") == ["sitzung-9"], "gelingt das Beenden nicht, bleibt es vorgemerkt")
ersatz.leere()
ersatz.sitzungen = {"code-9": sitzung("../payments")}
pruefe(grund(verbinde, "code-9") == "ANTWORT_UNBRAUCHBAR" and not geschlossen(), "eine unbrauchbare Kennung der Zustimmung wird nicht angenommen")

ersatz.leere()
ersatz.sitzungen = {"code-9": sitzung("sitzung-2", access={})}
pruefe(grund(verbinde, "code-9") == "ANTWORT_UNBRAUCHBAR" and "sitzung-2" not in geschlossen(), "eine unbrauchbare Antwort zur bestehenden Zustimmung beendet diese nicht")
ersatz.sitzungen = {"code-9": sitzung("sitzung-3", ("giro", "uid-2"), access={"valid_until": "2099-01-01T00:00:00"})}
verbinde("code-9")
pruefe(zustand("sitzung")["bis"] == datetime(2099, 1, 1, tzinfo=UTC).timestamp(), "ein Ende ohne Zeitzone gilt als Weltzeit")


def benenne(alt, neu):
    with ablage.ablage() as db:
        db.execute(f"ALTER TABLE {alt} RENAME TO {neu}")


ersatz.leere()
ersatz.sitzungen, ersatz.waehrend = {"code-9": sitzung("sitzung-9", ("giro", "a"))}, {1: lambda: benenne("konten", "weg")}
try:
    verbinde("code-9")
except sqlite3.Error:
    benenne("weg", "konten")
    pruefe(geschlossen() == ["sitzung-9"] and zustand("sitzung")["id"] == "sitzung-3", "lässt sich die neue Zustimmung nicht speichern, wird sie gleich beendet")
else:
    pruefe(False, "ein Schreibfehler beim Verbinden wird gemeldet")

# --- Widerrufen ---
neu()
ersatz.sitzungen = {"code-1": sitzung("sitzung-1", ("giro", "uid-2"))}
verbinde("code-1")
bank.abrufen()
zustimmung.beginne()
ersatz.leere()
setze(stoerung="NETZ")
zustimmung.widerrufe()
pruefe(zustand("stoerung") is None, "mit der Verbindung endet auch ihre Störung")
pruefe(zustand("sitzung") is None and geschlossen() == ["sitzung-1"] and not zustand("schliessen"), "der Widerruf beendet die Zustimmung beim Anbieter")
pruefe(anzahl() == 2 and konten() == [("giro", None, 0)], "die Umsätze bleiben, der Zugang ist weg")
pruefe(not zustimmung.loese_ein(ersatz.wunsch["state"]), "eine noch offene Bestätigung verbindet danach nicht wieder")
ersatz.leere()
pruefe(bank.abrufen() == "NICHT_VERBUNDEN" and not ersatz.aufrufe, "danach geht nichts mehr hinaus")
zustimmung.widerrufe()
pruefe(not zustand("schliessen") and not ersatz.aufrufe, "ein zweiter Widerruf tut nichts")
ersatz.sitzungen = {"code-1": sitzung("sitzung-1", ("giro", "uid-2"))}
verbinde("code-1")
ersatz.leere()
setze(schliessen=["sitzung-0"])
ersatz.stoerungen = {n: (500, {"error": "ASPSP_ERROR"}, {}) for n in (1, 2)}
zustimmung.widerrufe()
pruefe(zustand("sitzung") is None and zustand("schliessen") == ["sitzung-0", "sitzung-1"], "antwortet der Anbieter nicht, ist trotzdem getrennt und alles Offene vorgemerkt")

# --- Widerrufen, während etwas anderes läuft ---
for vorher in (True, False):
    neu()
    if vorher:
        ersatz.sitzungen = {"code-1": sitzung("sitzung-1", ("giro", "uid-2"))}
        verbinde("code-1")
    zustimmung.beginne()
    marke = zustimmung.loese_ein(ersatz.wunsch["state"])
    ersatz.leere()
    ersatz.sitzungen, ersatz.waehrend = {"code-2": sitzung("sitzung-2", ("giro", "uid-3"))}, {1: zustimmung.widerrufe}
    pruefe(grund(zustimmung.verbinde, "code-2", marke) == "WIDERRUFEN" and zustand("sitzung") is None and geschlossen() == ["sitzung-1"] * vorher + ["sitzung-2"]
           and all(uid is None for _, uid, _ in konten()), f"Widerruf während des Verbindens, {'mit früherer' if vorher else 'ohne frühere'} Verbindung: es bleibt getrennt")
neu()
zustimmung.beginne()
marke = zustimmung.loese_ein(ersatz.wunsch["state"])
zustimmung.widerrufe()
ersatz.leere()
ersatz.sitzungen = {"code-2": sitzung("sitzung-2", ("giro", "uid-3"))}
pruefe(grund(zustimmung.verbinde, "code-2", marke) == "WIDERRUFEN" and zustand("sitzung") is None and geschlossen() == ["sitzung-2"], "auch ein Widerruf kurz davor gilt")
ersatz.leere()
ersatz.waehrend = {2: zustimmung.widerrufe}
pruefe(grund(zustimmung.beginne) == "WIDERRUFEN" and not zustand("anmeldung"), "Widerruf während der Anmeldung: sie wird nicht mehr angeboten")
ersatz.leere()
zustimmung.beginne()
ersatz.sitzungen = {"code-3": sitzung("sitzung-3", ("giro", "uid-3"))}
zustimmung.verbinde("code-3", zustimmung.loese_ein(ersatz.wunsch["state"]))
pruefe(zustand("sitzung")["id"] == "sitzung-3", "danach lässt sich wieder verbinden")

# Lesen und Schreiben dürfen nicht auseinanderfallen: Beim Lesen muss die Ablage schon für andere gesperrt sein.
gesperrt = []


def lies(db, name):
    andere = sqlite3.connect(ablage.ORDNER / "umsaetze.sqlite", timeout=0)
    try:
        andere.execute("BEGIN IMMEDIATE")
        gesperrt.append(False)
    except sqlite3.OperationalError:
        gesperrt.append(True)
    andere.close()
    return ablage.lies(db, name)


zustimmung.lies, fest = lies, []
ersatz.sitzungen = {"code-4": sitzung("sitzung-4", ("giro", "uid-3"))}
for schritt, davor in ((zustimmung.beginne, 1), (lambda: zustimmung.loese_ein(ersatz.wunsch["state"]), 0), (lambda: verbinde("code-4"), 1), (zustimmung.widerrufe, 0)):
    gesperrt.clear()
    schritt()  # davor: so oft wird vorab die Marke gelesen
    fest.append(all(gesperrt[davor:]) and len(gesperrt) > davor)
pruefe(fest == [True] * 4, "jeder Schritt hält die Ablage vom Lesen bis zum Schreiben fest")
PY
