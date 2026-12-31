"""Läuft im Container der Bankverbindung: verbindet sie mit dem nachgebauten Anbieter und holt einmal. Aufruf durch test_bankdienst.sh."""

import sys
import time
from datetime import UTC, datetime, timedelta

sys.path[:0] = ["/app", "/tests"]
import ablage
import anbieter
from bank import abrufen
from bank_ersatz import Anbieter, umsatz
from zustimmung import beginne, loese_ein, verbinde


def pruefe(gut, was):
    if not gut:
        sys.exit(f"FEHLT {was}")
    print(f"ok   {was}")


pruefe(time.tzname == ("CET", "CEST"), "die Uhr zeigt die Zeit des Archivs")
# Der Schlüssel liegt dort, wo ihn der Dienst auch im Betrieb sucht. Der Ersatz prüft die Unterschrift jedes Aufrufs.
ersatz = Anbieter("/oeffentlich", anbieter.APP)
anbieter.API = ersatz.adresse
ablage.richte_ein()
ersatz.umsaetze = {"uid-1": [umsatz("2026-01-02", f"{i}.00", "Probe", f"a{i}") for i in range(1, 8)]}
bis = (datetime.now(UTC) + timedelta(days=180)).isoformat()
ersatz.sitzungen = {"code-1": {"session_id": "sitzung-1", "access": {"valid_until": bis}, "accounts": [{"identification_hash": "giro", "uid": "uid-1"}]}}
beginne()
verbinde("code-1", loese_ein(ersatz.wunsch["state"]))
pruefe(abrufen() is None and (ablage.ORDNER / "kopie.sqlite").exists(), "verbinden, abrufen und die Kopie für die Sicherung gelingen unter den Einschränkungen des Betriebs")
