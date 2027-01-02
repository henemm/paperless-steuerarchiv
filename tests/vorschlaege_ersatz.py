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
# Was Claude als Lohnanteil brutto und netto liest, auf allen anderen Belegen das aus VOLL und keinen Nettobetrag.
LOHN = dict.fromkeys(("KENNWORTNETTO", "KENNWORTNACHGELESEN", "KENNWORTLOHNOFFEN"), (None, "675.00")) | {
    "KENNWORTUNEINIG": ("300.00", None), "KENNWORTLOHNGROSS": (None, "900.00")} | dict.fromkeys(("KENNWORTLOHNSTUNDEN", "KENNWORTLOHNWARE", "KENNWORTLOHNUNKLAR"), (None, None))
# Welche Positionen Claude liest, auf allen anderen Belegen keine.
POSITIONEN = {f"KENNWORT{wort}": [{"bezeichnung": "Arbeitszeit", "betrag": "675.00", "art": "arbeit"}, {"bezeichnung": "Umwälzpumpe", "betrag": "285.50", "art": art}]
              for wort, art in (("LOHNWARE", "material"), ("LOHNUNKLAR", "unklar"))}
# Wen Claude auf diesen Belegen liest, auf allen anderen niemanden.
PERSON = dict.fromkeys((f"KENNWORT{wort}" for wort in ("STREIT", "NACHSTREIT", "VIELESTREIT", "VIELECLAUDE")), "Erika") | dict.fromkeys((f"KENNWORT{wort}" for wort in (
    "EINIG", "SPENDE", "OHNEWEN", "GEWAEHLT", "GELEERT", "BRUCH", "NEULING",
    "NACHEINIG", "NACHSPENDE", "NACHWAHL", "NACHGELEERT", "NACHGEPRUEFT",
    "VIELEEINIG", "VIELELISTE", "VIELEGEPRUEFT", "VIELEGELEERT")), "Tom")

text = sys.stdin.read()
kennwort = re.search("KENNWORT[A-Z]+", text)[0]
ergebnis = {"type": "result", "subtype": "success", "is_error": False, "result": ""}
if '"Steuerjahr"' not in " ".join(sys.argv):
    tags = [] if kennwort.startswith(("KENNWORTPRIVAT", "KENNWORTOHNE")) else ["Steuer"]
    nummern = {name: int(nummer) for nummer, name in re.findall(r'\{"id": (\d+), "name": "([^"]+)"\}', text)}
    ergebnis["structured_output"] = {"title": f"Titel {kennwort}", "dates": [] if kennwort == "KENNWORTDATUMSLOS" else ["2025-03-14"], "storage_paths": []}
    for ziel, einzahl, liste in (("correspondents", "correspondent", ["Musterfirma Dachbau"]), ("document_types", "document_type", ["Rechnung"]), ("tags", "tag", tags)):
        bekannt = [name for name in liste if name in nummern]
        ergebnis["structured_output"] |= {ziel: liste, f"matched_{ziel}": bekannt, f"{einzahl}_ids": [nummern[name] for name in bekannt]}
else:
    protokoll = Path("/protokoll", kennwort)
    erste = not protokoll.exists()
    with open(protokoll, "a") as datei:
        datei.write(json.dumps({"text": text, "auftrag": sys.argv[1:]}, ensure_ascii=False) + "\n")
    # Bei diesen Belegen greift der Test ein, während Claude liest, beim zweiten erst während des Nachtrags.
    ende = time.monotonic() + 90
    zeichen = {"KENNWORTGEPRUEFT": "weiter", "KENNWORTNACHWAHL": None if erste else "nachwahl"}.get(kennwort)
    while zeichen and not Path("/protokoll", zeichen).exists() and time.monotonic() < ende:
        time.sleep(0.2)
    if kennwort == "KENNWORTSPAET" and erste:
        ergebnis |= {"is_error": True, "result": "Kontingent aufgebraucht", "api_error_status": 429}
    elif kennwort not in ("KENNWORTKAPUTT", "KENNWORTSTUMM"):
        felder = json.loads(sys.argv[sys.argv.index("--json-schema") + 1])["properties"]
        if kennwort == "KENNWORTDATUMSLOS":
            jahr = re.search(r"Date of issue according to the archive: (\d{4})", text)
            VOLL |= {"Zahlungsdatum": None, "Steuerjahr": int(jahr[1]) if jahr else None}
        if kennwort in LOHN:
            VOLL |= dict(zip(("Lohnanteil", "Lohnanteil_netto"), LOHN[kennwort]))
        ergebnis["structured_output"] = {f: {"wert": (VOLL | UNSICHER | {"Person": PERSON.get(kennwort)}).get(f), "sicher": f not in UNSICHER} for f in felder}
        ergebnis["structured_output"]["Positionen"] = {"liste": POSITIONEN.get(kennwort, []), "sicher": True}
print(json.dumps(ergebnis))
