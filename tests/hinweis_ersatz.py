#!/usr/bin/env python3
"""Ersatzprogramm für claude in tests/test_hinweis.sh: kein Netz, kein Abo.

Einordnen und Steuerfelder beantwortet es für jeden Beleg gleich. Bei einem Hinweis nennt der Hinweis selbst als JSON die
Werte, die Claude daraus läse. Jede Frage dazu landet unter ihrem Kennwort in /protokoll, die Antwort nennt ihre Nummer.
"""

import json
import re
import sys
import time
from pathlib import Path

VOLL = {
    "Betrag": "1143.00", "Lohnanteil": None, "Zahlungsdatum": "2025-03-20", "Zahlungsart": "Überweisung", "Frist": None,
    "Steuerjahr": 2025, "Steuerkategorie": "Handwerker und Haushaltshilfe", "Person": None}

text = sys.stdin.read()
form = json.loads(sys.argv[sys.argv.index("--json-schema") + 1])["properties"]
kennwort = re.search("KENNWORT[A-Z]+", text)[0]
ergebnis = {"type": "result", "subtype": "success", "is_error": False, "result": ""}
if "rueckfrage" in form:
    angaben, _ = json.JSONDecoder().raw_decode(text[text.index("{"):])
    with open(Path("/protokoll", kennwort), "a+") as datei:
        datei.write(json.dumps({"text": text} | angaben, ensure_ascii=False) + "\n")
        datei.seek(0)
        lesung = len(datei.readlines())
    # Bei diesem Beleg greift der Test ein, während Claude liest.
    ende = time.monotonic() + 90
    while Path("/protokoll", f"halt-{kennwort}").exists() and time.monotonic() < ende:
        time.sleep(0.2)
    if Path("/protokoll", f"stoerung-{kennwort}").exists():
        sys.exit(1)
    werte = json.loads(angaben["hint"])
    if "kaputt" not in werte:
        nichts = {name: [] if art.get("type") == "array" else None for name, art in form.items()}
        ergebnis["structured_output"] = nichts | {"begruendung": f"Lesung {lesung}."} | werte
elif "Steuerjahr" in form:
    ergebnis["structured_output"] = {feld: {"wert": VOLL.get(feld), "sicher": True} for feld in form}
else:
    nummern = {name: int(nummer) for nummer, name in re.findall(r'\{"id": (\d+), "name": "([^"]+)"\}', text)}
    ergebnis["structured_output"] = {"title": f"Titel {kennwort}", "dates": ["2025-03-14"], "storage_paths": []}
    for ziel, einzahl, name in (("correspondents", "correspondent", "Musterfirma Dachbau"), ("document_types", "document_type", "Rechnung"), ("tags", "tag", "Steuer")):
        bekannt = [name] if name in nummern else []
        ergebnis["structured_output"] |= {ziel: [name], f"matched_{ziel}": bekannt, f"{einzahl}_ids": [nummern[n] for n in bekannt]}
print(json.dumps(ergebnis))
