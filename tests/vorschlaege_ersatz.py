#!/usr/bin/env python3
"""Ersatzprogramm für claude in tests/test_vorschlaege.sh: kein Netz, kein Abo.

Beim Einordnen kommt für jeden Beleg dieselbe Antwort, bei den Steuerfeldern bestimmt sie das Kennwort im Beleg.
Jede Frage nach Steuerfeldern landet unter ihrem Kennwort in /protokoll.
"""

import json
import re
import sys
import time
from pathlib import Path

VOLL = {
    "Betrag": "1143.00", "Lohnanteil": "803.25", "Zahlungsdatum": "2025-03-20", "Zahlungsart": "Überweisung",
    "Steuerjahr": 2025, "Steuerkategorie": "Handwerker und Haushaltshilfe"}
UNSICHER = {"Frist": "2025-03-28"}
# Wen Claude auf diesen Belegen liest, auf allen anderen niemanden.
PERSON = {"KENNWORTEINIG": "Tom", "KENNWORTSTREIT": "Erika", "KENNWORTSPENDE": "Tom", "KENNWORTOHNEWEN": "Tom", "KENNWORTGEWAEHLT": "Tom", "KENNWORTGELEERT": "Tom", "KENNWORTBRUCH": "Tom", "KENNWORTNEULING": "Tom"}

text = sys.stdin.read()
kennwort = re.search("KENNWORT[A-Z]+", text)[0]
ergebnis = {"type": "result", "subtype": "success", "is_error": False, "result": ""}
if '"Steuerjahr"' not in " ".join(sys.argv):
    tags = [] if kennwort.startswith(("KENNWORTPRIVAT", "KENNWORTOHNE")) else ["Steuer"]
    nummern = {name: int(nummer) for nummer, name in re.findall(r'\{"id": (\d+), "name": "([^"]+)"\}', text)}
    ergebnis["structured_output"] = {"title": f"Titel {kennwort}", "dates": ["2025-03-14"], "storage_paths": []}
    for ziel, einzahl, liste in (("correspondents", "correspondent", ["Musterfirma Dachbau"]), ("document_types", "document_type", ["Rechnung"]), ("tags", "tag", tags)):
        bekannt = [name for name in liste if name in nummern]
        ergebnis["structured_output"] |= {ziel: liste, f"matched_{ziel}": bekannt, f"{einzahl}_ids": [nummern[name] for name in bekannt]}
else:
    protokoll = Path("/protokoll", kennwort)
    erste = not protokoll.exists()
    with open(protokoll, "a") as datei:
        datei.write(json.dumps({"text": text, "auftrag": sys.argv[1:]}, ensure_ascii=False) + "\n")
    # Bei diesem Beleg greift der Test ein, während Claude liest.
    ende = time.monotonic() + 90
    while kennwort == "KENNWORTGEPRUEFT" and not Path("/protokoll/weiter").exists() and time.monotonic() < ende:
        time.sleep(0.2)
    if kennwort == "KENNWORTSPAET" and erste:
        ergebnis |= {"is_error": True, "result": "Kontingent aufgebraucht", "api_error_status": 429}
    elif kennwort not in ("KENNWORTKAPUTT", "KENNWORTSTUMM"):
        felder = json.loads(sys.argv[sys.argv.index("--json-schema") + 1])["properties"]
        ergebnis["structured_output"] = {f: {"wert": (VOLL | UNSICHER | {"Person": PERSON.get(kennwort)}).get(f), "sicher": f not in UNSICHER} for f in felder}
print(json.dumps(ergebnis))
