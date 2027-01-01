#!/usr/bin/env python3
"""Ersatzprogramm für claude in tests/test_einordnen.sh: kein Netz, kein Abo.

Welche Antwort kommt, bestimmt das Kennwort im Beleg: zuerst die für den Durchgang ohne, dann die für den mit Blick auf
die Regeln. Jede Frage landet unter ihrem Kennwort in /protokoll.
"""

import json
import re
import sys
from pathlib import Path

RECHNUNG = ("Musterfirma Dachbau", "Rechnung", [])
ANTWORTEN = {
    # Wie die Regeln es sehen.
    "KENNWORTEINIG": [RECHNUNG],
    # Die Regeln liegen falsch, beide Durchgänge sehen dasselbe.
    "KENNWORTFALSCH": [("Stadtwerke Probe", "Bescheid", ["Haus", "Steuer"])] * 2,
    # Jeder Durchgang sieht etwas anderes.
    "KENNWORTUNSICHER": [("Erfundene Quelle", "Vertrag", []), RECHNUNG],
    # Nichts davon darf entstehen oder vergeben werden, außer dem Absender.
    "KENNWORTFREMD": [("Neue Kanzlei", "Quittung", ["für Steuerberater", "Eingang", "Ausgedacht"])] * 2,
    # Beim ersten Mal in unbrauchbarer Form.
    "KENNWORTKAPUTT": [("Stadtwerke Probe", "Bescheid", ["Haus", "Steuer"])] * 2,
    "KENNWORTSPAET": [RECHNUNG],
    # Beim ersten Mal ist das Kontingent aufgebraucht.
    "KENNWORTKONTINGENT": [RECHNUNG],
    # Beim Hochladen war schon anderes gewählt.
    "KENNWORTWAHL": [("Stadtwerke Probe", "Bescheid", ["Steuer"])] * 2,
    "KENNWORTGLEICH": [("Stadtwerke Probe", "Bescheid", ["Steuer"])] * 2,
    # Nichts erkannt.
    "KENNWORTLERNT": [(None, None, [])] * 2,
    "KENNWORTUNKLAR": [(None, None, [])] * 2,
    "KENNWORTKLAR": [(None, None, [])] * 2,
    "KENNWORTHAND": [("Stadtwerke Probe", "Bescheid", ["Steuer"])] * 2,
    "KENNWORTLEER": [RECHNUNG] * 2,
    "KENNWORTTAG": [("Stadtwerke Probe", "Bescheid", ["Steuer"])] * 2,
}

text = sys.stdin.read()
kennwort = re.search("KENNWORT[A-Z]+", text)[0]
if '"Steuerjahr"' in " ".join(sys.argv):
    # Die Frage nach den Steuerfeldern kommt danach, siehe tests/vorschlaege_ersatz.py. Hier bestätigt sie nur die Regeln.
    regeln = json.loads((re.search("^Values found by simple rules.*?: ({.*})$", text, re.M) or [0, "{}"])[1])
    felder = {f: {"wert": regeln.get(f), "sicher": True} for f in json.loads(sys.argv[sys.argv.index("--json-schema") + 1])["properties"]}
    print(json.dumps({"type": "result", "subtype": "success", "is_error": False, "result": "", "structured_output": felder}))
    sys.exit()
mit_regeln = "Already filed by simple rules" in text
protokoll = Path("/protokoll", kennwort)
if kennwort == "KENNWORTKONTINGENT" and not protokoll.exists():
    protokoll.touch()
    print(json.dumps({"type": "result", "subtype": "success", "is_error": True, "api_error_status": 429, "result": "Limit reached"}))
    sys.exit(1)
antwort = None if kennwort == "KENNWORTKAPUTT" and not protokoll.exists() else ANTWORTEN[kennwort][int(mit_regeln)]
with open(protokoll, "a") as datei:
    datei.write(json.dumps({"regeln": mit_regeln, "text": text}, ensure_ascii=False) + "\n")
ergebnis = {"type": "result", "subtype": "success", "is_error": False, "result": ""}
if antwort:
    absender, art, tags = antwort
    # Wie das echte Modell: Bei Vorhandenem steht die Nummer dabei.
    nummern = {name: int(nummer) for nummer, name in re.findall(r'\{"id": (\d+), "name": "([^"]+)"\}', text)}
    ergebnis["structured_output"] = {"title": f"Titel {kennwort}", "dates": ["2025-03-14"], "storage_paths": ["Keller"]}
    for ziel, einzahl, liste in (("correspondents", "correspondent", [absender] if absender else []), ("document_types", "document_type", [art] if art else []), ("tags", "tag", tags)):
        bekannt = [name for name in liste if name in nummern]
        ergebnis["structured_output"] |= {ziel: liste, f"matched_{ziel}": bekannt, f"{einzahl}_ids": [nummern[name] for name in bekannt]}
print(json.dumps(ergebnis))
