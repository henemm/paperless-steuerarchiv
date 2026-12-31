#!/usr/bin/env bash
# Die Seite zur Bankverbindung ohne echte Bank: verbinden, Stand, Rückkehr, trennen. Kommt sonst niemand hinein, und zeigt sie nie Kontodaten?
# Der Anbieter ist nachgebaut (bank_ersatz.py). Braucht kein Docker, dauert wenige Sekunden.
set -euo pipefail
cd "$(dirname "$0")/.."
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
openssl genrsa -out "$ARBEIT/schluessel" 2048 2> /dev/null
openssl rsa -in "$ARBEIT/schluessel" -pubout -out "$ARBEIT/oeffentlich" 2> /dev/null
export BANK_APP=11111111-2222-3333-4444-555555555555 BANK_PAUSEN='0 0' BANK_NAME=Musterbank BANK_LAND=DE PYTHONDONTWRITEBYTECODE=1 TZ=Europe/Berlin
for url in '' http://archiv.example/bank 'https://archiv.example/bank"x' 'https://nutzer@archiv.example'; do
    ! BANK_URL=$url timeout 5 python3 bank/seite.py 2> "$ARBEIT/ohne" && grep -q BANK_URL "$ARBEIT/ohne" || { echo "FEHLT mit der Adresse „$url“ startet nichts" >&2; exit 1; }
done
echo "ok   ohne brauchbare https-Adresse startet nichts"
BANK_URL=https://archiv.example/bank/ python3 - "$ARBEIT" <<'PY'
import http.client
import re
import sqlite3
import sys
import threading
import time
from datetime import UTC, datetime, timedelta
from http.server import ThreadingHTTPServer
from pathlib import Path

sys.path[:0] = ["bank", "tests"]
import ablage
import anbieter
import seite
from bank_ersatz import Anbieter, umsatz

ARBEIT = Path(sys.argv[1])
anbieter.SCHLUESSEL = ARBEIT / "schluessel"
ersatz = Anbieter(str(ARBEIT / "oeffentlich"), anbieter.APP)
anbieter.API = ersatz.adresse
ablage.ORDNER = ARBEIT / "bank"
ablage.ORDNER.mkdir()
ablage.richte_ein()
server = ThreadingHTTPServer(("127.0.0.1", 0), seite.Seite)
threading.Thread(target=server.serve_forever, daemon=True).start()
EIGEN = {"Host": "archiv.example"}
SELBST = {**EIGEN, "Origin": "https://archiv.example"}
START = "https://archiv.example/bank/"


def pruefe(gut, was):
    if not gut:
        sys.exit(f"FEHLT {was}")
    print(f"ok   {was}")


def frage(methode, pfad, koepfe=EIGEN):
    leitung = http.client.HTTPConnection("127.0.0.1", server.server_port, timeout=20)
    leitung.request(methode, pfad, headers=koepfe)
    antwort = leitung.getresponse()
    return antwort.status, antwort.headers, antwort.read().decode()


def zeige():
    return frage("GET", "/bank/")[2]


def warte():
    for _ in range(200):
        if not seite.Hintergrund.laeuft():
            return
        time.sleep(0.05)
    sys.exit("FEHLT der Abruf im Hintergrund endet")


def merke(**werte):
    with ablage.ablage() as db:
        ablage.merke(db, **werte)


def lies(name):
    with ablage.ablage() as db:
        return ablage.lies(db, name)


def sitzung(kennung, uid, tage=180):
    bis = (datetime.now(UTC) + timedelta(days=tage)).isoformat()
    return {"session_id": kennung, "access": {"valid_until": bis}, "accounts": [{"identification_hash": "giro", "uid": uid, "account_id": {"iban": "GEHEIME-NUMMER"}}]}


def kehre_zurueck(code="code-1"):
    frage("POST", "/bank/verbinden", SELBST)
    return frage("GET", f"/bank/rueckkehr?state={ersatz.wunsch['state']}&code={code}")


# --- Vor dem Verbinden ---
status, koepfe, text = frage("GET", "/bank/")
pruefe(status == 200 and "Mit der Bank verbinden" in text and "Verbindung trennen" not in text and "Umsätze</dt>" not in text, "am Anfang gibt es nur den Knopf zum Verbinden")
regeln = koepfe["Content-Security-Policy"]
pruefe("default-src 'none'" in regeln and "frame-ancestors 'none'" in regeln and "script" not in regeln + text and koepfe["Cache-Control"] == "no-store",
       "nichts von außen, keine Programme in der Seite, nichts bleibt im Browser liegen")
pruefe(frage("GET", "/")[2] == text and frage("GET", "/bank")[2] == text, "der Webserver davor darf den Pfad kürzen oder nicht")
pruefe(frage("GET", "/bank/", {"Host": "fremd.example"})[0] == 404 and frage("GET", "/bank/anders")[0] == 404, "ein fremder Name und fremde Pfade bekommen nichts")
for was, koepfe in (("ohne Herkunft", EIGEN), ("von fremder Seite", {**EIGEN, "Origin": "https://fremd.example"}), ("mit verborgener Herkunft", {**EIGEN, "Origin": "null"}),
                    ("unter fremdem Namen", {**SELBST, "Host": "fremd.example"})):
    pruefe(all(frage("POST", f"/bank/{ziel}", koepfe)[0] == 403 for ziel in ("verbinden", "trennen")) and not ersatz.aufrufe, f"{was} löst nichts aus")
pruefe(frage("GET", "/bank/verbinden")[0] == 404 and frage("POST", "/bank/", SELBST)[0] == 403 and not ersatz.aufrufe, "ein bloßer Aufruf der Adresse löst nichts aus")

# --- Verbinden ---
status, koepfe, _ = frage("POST", "/bank/verbinden", SELBST)
pruefe(status == 303 and koepfe["Location"] == ersatz.ziel, "der Knopf führt zur Bank")
status, _, text = frage("GET", "/bank/rueckkehr?state=falsch&code=code-1")
pruefe(status == 400 and "gehört nicht hierher" in text and len(ersatz.aufrufe) == 2, "eine fremde Rückkehr wird abgewiesen, ihr Code nicht eingelöst")
status, koepfe, _ = frage("GET", f"/bank/rueckkehr?state={ersatz.wunsch['state']}&error=access_denied&error_description=GEHEIMER-TEXT")
text = zeige()
pruefe(status == 303 and koepfe["Location"] == START and "abgebrochen. Bitte versuche es noch einmal" in text and "GEHEIMER" not in text, "ein Abbruch bei der Bank wird genannt")
merke(anmeldefehler={**lies("anmeldefehler"), "bis": time.time() - 1})
pruefe("abgebrochen" not in zeige(), "und steht nicht dauerhaft da")
frage("POST", "/bank/verbinden", SELBST)
frage("GET", f"/bank/rueckkehr?state={ersatz.wunsch['state']}&error=%3Cscript%3E")
text = zeige()
pruefe("(ANTWORT_UNBRAUCHBAR)" in text and "script" not in text, "ein sonderbarer Grund kommt nicht auf die Seite")

ersatz.umsaetze = {"uid-1": [umsatz("2025-01-02", "5.00", "GEHEIMER-TEXT", "a")] + [umsatz("2026-01-03", f"{i}.00", "GEHEIMER-TEXT", f"b{i}") for i in range(1, 1234)]}
ersatz.sitzungen = {"code-1": sitzung("sitzung-1", "uid-1")}
halt = threading.Event()
ersatz.leere()
ersatz.waehrend = {4: lambda: halt.wait(20)}  # Bankliste, Anmeldung, Einlösen, erster Abruf
status, koepfe, _ = kehre_zurueck()
pruefe(status == 303 and koepfe["Location"] == START, "nach der Rückkehr steht der Code nicht mehr in der Adresse")
text = zeige()
pruefe("werden gerade geholt" in text and 'content="5"' in text, "während des Abrufs lädt sich die Seite selbst neu")
seite.Hintergrund.seit -= 61
pruefe('content="30"' in zeige(), "dauert es länger, seltener")
halt.set()
warte()
text = zeige()
ende = f"{datetime.fromtimestamp(time.time() + 180 * 86400):%d.%m.%Y}"
pruefe(all(f"<dd>{wert}</dd>" in text for wert in (ende, "1", "1.234", "02.01.2025")) and "refresh" not in text and "Störung" not in text, "danach stehen Ende, Konten, Umsätze und ältester Tag da")
pruefe("GEHEIM" not in text and "giro" not in text and "uid-1" not in text, "nie Umsätze oder Kontonummern")
pruefe('class="haupt"' not in text and "Zustimmung erneuern" in text, "Erneuern drängt sich nicht vor")
pruefe(frage("GET", f"/bank/rueckkehr?state={ersatz.wunsch['state']}&code=code-1")[0] == 400, "dieselbe Rückkehr gilt kein zweites Mal")

# --- Ablauf und Störung ---
steht = lies("sitzung")
merke(sitzung={**steht, "bis": time.time() + 13 * 86400})
text = zeige()
pruefe("läuft bald ab" in text and '<button class="haupt">Zustimmung erneuern' in text, "zwei Wochen vor dem Ende bittet sie ums Erneuern")
merke(sitzung={**steht, "bis": time.time() - 1})
text = zeige()
pruefe("ist beendet" in text and '<button class="haupt">Zustimmung erneuern' in text and "Verbunden bis" not in text and "1.234" in text, "nach dem Ende gilt sie nicht mehr als verbunden")
merke(sitzung=steht, stoerung="REVOKED_SESSION")
pruefe("ist beendet" in zeige(), "ebenso, wenn die Bank die Zustimmung vorzeitig beendet hat")
merke(stoerung="ASPSP_ERROR")
pruefe("antwortet gerade nicht. Der nächste Abruf läuft von selbst" in zeige(), "bei einer Störung ist nichts zu tun")
merke(stoerung="UNBEKANNTES")
pruefe("Es gab eine Störung" in zeige(), "auch bei einer unbekannten")
merke(stoerung=None)
ersatz.leere()
ersatz.stoerungen = {1: (500, {"error": "ASPSP_ERROR", "message": "GEHEIMER-TEXT"}, {})}
status, koepfe, _ = frage("POST", "/bank/verbinden", SELBST)
text = zeige()
pruefe(status == 303 and koepfe["Location"] == START and "Bitte versuche es noch einmal" in text and "GEHEIM" not in text and ende in text, "scheitert das Erneuern, bleibt die alte Verbindung")

# --- Trennen ---
ersatz.leere()
ersatz.stoerungen = {1: (500, {}, {}), 2: (500, {}, {})}
status, koepfe, _ = frage("POST", "/bank/trennen", SELBST)
warte()
text = zeige()
pruefe(status == 303 and "Mit der Bank verbinden" in text and "noch nicht beenden" in text and seite.ZUSTIMMUNGEN in text and "1.234" in text,
       "nach dem Trennen bleiben die Umsätze, und ein offener Widerruf nennt den anderen Weg")
kopie = sqlite3.connect(ablage.ORDNER / "kopie.sqlite")
pruefe(kopie.execute("SELECT wert FROM zustand WHERE name = 'sitzung'").fetchone() == ("null",) and kopie.execute("SELECT count(*) FROM konten WHERE uid IS NOT NULL").fetchone() == (0,),
       "auch die Kopie für die Sicherung kennt die Verbindung dann nicht mehr")
kopie.close()
frage("POST", "/bank/trennen", SELBST)
warte()
text = zeige()
pruefe("noch nicht beenden" not in text and not lies("schliessen"), "der nächste Versuch holt ihn nach")
ersatz.leere()
ersatz.sitzungen = {"code-2": sitzung("sitzung-2", "uid-1")}
ersatz.waehrend = {3: lambda: frage("POST", "/bank/trennen", SELBST)}  # während der Code eingelöst wird
status, _, _ = kehre_zurueck("code-2")
warte()
text = zeige()
pruefe(status == 303 and "währenddessen getrennt" in text and "Mit der Bank verbinden" in text and not lies("sitzung")
       and ("DELETE", "/sessions/sitzung-2", {}) in ersatz.aufrufe, "wer während der Rückkehr trennt, bleibt getrennt")
seite.abrufen = lambda: 1 / 0
seite.Hintergrund.starte()
warte()
pruefe(lies("stoerung") == "INTERN", "auch ein unerwarteter Fehler beim Abruf bleibt nicht unbemerkt")
anbieter.APP = ""
text = zeige()
pruefe("noch nicht fertig" in text and "<button" not in text, "ohne fertige Einrichtung gibt es keinen Knopf")
PY
