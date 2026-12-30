"""Gegenstelle für tests/test_zugang.sh: meldet sich über ein nachgestelltes GitHub an und ruft Werkzeuge auf wie Claude.

zugang_innen.py lesen|pflegen   Eingabe: je Zeile ein Aufruf als [Werkzeug, Angaben]. Ausgabe: Werkzeugliste und Antworten.
"""

import json
import sys

from verbindung_innen import melde_an, pruefe, rufe, starte_github

zugang = sys.argv[1]
aufrufe = [json.loads(zeile) for zeile in sys.stdin if zeile.strip()]
starte_github()
(status, anmeldung), _ = melde_an(zugang)
pruefe(status == 200, f"Anmelden bei {zugang} ({status})")
schein = anmeldung["access_token"]
status, liste = rufe(zugang, schein)
pruefe(status == 200 and "result" in liste, f"Werkzeuge von {zugang} ({status} {liste})")
antworten = []
for name, angaben in aufrufe:
    status, antwort = rufe(zugang, schein, "tools/call", name=name, arguments=angaben)
    pruefe(status == 200, f"Aufruf von {name} ({status})")
    ergebnis = antwort.get("result", {})
    antworten.append({
        "geht": "result" in antwort and not ergebnis.get("isError", False),
        "inhalt": ergebnis.get("structuredContent") or ergebnis.get("content") or antwort.get("error"),
    })
print(json.dumps({"werkzeuge": sorted(w["name"] for w in liste["result"]["tools"]), "antworten": antworten}, ensure_ascii=False))
