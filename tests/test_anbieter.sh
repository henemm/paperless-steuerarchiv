#!/usr/bin/env bash
# Aufrufe bei Enable Banking ohne echte Bank: Geht nur Lesendes hinaus, richtig unterschrieben, und bleiben fremde Texte draußen?
# Der Anbieter ist nachgebaut (bank_ersatz.py). Dauert wenige Sekunden.
set -euo pipefail
cd "$(dirname "$0")/.."
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
openssl genrsa -out "$ARBEIT/schluessel" 2048 2> /dev/null
openssl rsa -in "$ARBEIT/schluessel" -pubout -out "$ARBEIT/oeffentlich" 2> /dev/null
openssl genrsa -out "$ARBEIT/fremd" 2048 2> /dev/null
BANK_APP=11111111-2222-3333-4444-555555555555 BANK_PAUSEN='0 0' http_proxy=http://127.0.0.1:9 no_proxy='' PYTHONDONTWRITEBYTECODE=1 python3 - "$ARBEIT" <<'PY'
import sys
from pathlib import Path

sys.path[:0] = ["bank", "tests"]
import anbieter
from bank_ersatz import Anbieter, umsatz

ARBEIT = Path(sys.argv[1])
anbieter.SCHLUESSEL = ARBEIT / "schluessel"
ersatz = Anbieter(str(ARBEIT / "oeffentlich"), anbieter.APP)
anbieter.API = ersatz.adresse
ersatz.umsaetze = {"konto-a": [umsatz("2026-01-02", "5.00", "Kaffee")]}
UMSAETZE = ("GET", "/accounts/konto-a/transactions", {"strategy": "longest"})


def pruefe(gut, was):
    if not gut:
        sys.exit(f"FEHLT {was}")
    print(f"ok   {was}")


def versuche(*angaben, wie=anbieter.rufe, stoerungen=()):
    """Ergebnis oder Kennung der Störung, dazu die Zahl der Aufrufe, die wirklich hinausgingen."""
    ersatz.leere()
    ersatz.stoerungen = dict(enumerate(stoerungen, 1))
    try:
        ergebnis = wie(*angaben)
    except anbieter.Stoerung as grund:
        ergebnis = str(grund)
    return ergebnis, len(ersatz.aufrufe)


ergebnis, anzahl = versuche(*UMSAETZE)
pruefe(len(ergebnis["transactions"]) == 1 and anzahl == 1, "Umsätze kommen an, richtig unterschrieben und am Vermittler der Umgebung vorbei")

# --- Nur lesen ---
for methode, pfad in (("POST", "/payments"), ("GET", "/payments/1"), ("POST", "/accounts/a/transactions"), ("GET", "/accounts/a/balances"),
                      ("GET", "/accounts/../payments/transactions"), ("GET", "/accounts/a/transactions/../../../payments"), ("GET", "/aspsps\n"), ("DELETE", "/sessions/")):
    pruefe(versuche(methode, pfad) == ("NICHT_ERLAUBT", 0), f"{methode} {pfad!r} geht nicht hinaus")
pruefe(versuche(*UMSAETZE, stoerungen=[(302, b"", {"Location": ersatz.adresse + "/payments"})]) == ("HTTP_302", 1), "einer Umleitung wird nicht gefolgt")

# --- Schlüssel ---
anbieter.SCHLUESSEL = ARBEIT / "fehlt"
pruefe(versuche(*UMSAETZE) == ("SCHLUESSEL_UNBRAUCHBAR", 0), "ohne Schlüssel geht nichts hinaus")
anbieter.SCHLUESSEL = ARBEIT / "fremd"
pruefe(versuche(*UMSAETZE) == ("UNAUTHORIZED_ACCESS", 1), "ein fremder Schlüssel wird abgewiesen")
anbieter.SCHLUESSEL = ARBEIT / "schluessel"

# --- Antworten ---
for koerper in (b"", b"<html>", [], b'{"a": '):
    pruefe(versuche(*UMSAETZE, stoerungen=[(200, koerper, {})]) == ("ANTWORT_UNBRAUCHBAR", 1), f"Antwort {koerper!r} ist unbrauchbar")
pruefe(versuche("DELETE", "/sessions/sitzung-1", stoerungen=[(200, b"", {})]) == ({}, 1), "nur beim Beenden darf die Antwort leer sein")
pruefe(versuche(*UMSAETZE, stoerungen=[(400, {"error": "Konto DE00 gesperrt", "message": "DE00 geheim"}, {})]) == ("HTTP_400", 1), "Texte des Anbieters bleiben draußen")
grenze, anbieter.GROESSTE_ANTWORT = anbieter.GROESSTE_ANTWORT, 50
pruefe(versuche(*UMSAETZE) == ("ANTWORT_ZU_GROSS", 1), "eine übergroße Antwort wird nicht angenommen")
anbieter.GROESSTE_ANTWORT = grenze

# --- Geduld ---
geduldig = {"wie": anbieter.rufe_geduldig}
gestoert = (400, {"error": "ASPSP_ERROR"}, {})
pruefe(versuche(*UMSAETZE, **geduldig, stoerungen=[gestoert, (502, b"kaputt", {})])[1] == 3, "eine vorübergehende Störung wird ausgesessen")
pruefe(versuche(*UMSAETZE, **geduldig, stoerungen=[gestoert] * 5) == ("ASPSP_ERROR", 3), "aber nicht endlos")
for status, kennung in ((429, "ASPSP_RATE_LIMIT_EXCEEDED"), (401, "EXPIRED_SESSION")):
    pruefe(versuche(*UMSAETZE, **geduldig, stoerungen=[(status, {"error": kennung}, {})]) == (kennung, 1), f"{kennung}: kein weiterer Versuch")
ersatz.server.shutdown()
ersatz.server.server_close()
pruefe(versuche(*UMSAETZE) == ("NETZ", 0), "ist niemand erreichbar, heißt es NETZ")
PY
