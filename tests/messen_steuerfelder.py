"""Vergleicht Steuerfelder mit den Sollwerten erfundener Belege. Nennt je Feld richtig, falsch, Lücke, zu viel.

messen_steuerfelder.py <Belege.json> [<Ergebnis.json>] [-v]   ohne Ergebnis: die Regeln allein
„Lücke“: steht im Beleg, fehlt im Ergebnis. „Zu viel“: steht nicht im Beleg, das Ergebnis nennt trotzdem etwas.
"""

import json
import sys
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent.parent))
from steuerfelder import regeln

FELDER = ["Betrag", "Lohnanteil", "Zahlungsdatum", "Zahlungsart", "Frist", "Steuerjahr", "Steuerkategorie"]


def vergleiche(belege, ergebnis, einzeln=False):
    zahlen = {feld: dict.fromkeys(("richtig", "falsch", "Lücke", "zu viel"), 0) for feld in FELDER}
    for name, beleg in belege.items():
        for feld in FELDER:
            soll, ist = (None if w is None else str(w) for w in (beleg["soll"][feld], ergebnis[name].get(feld)))
            urteil = "richtig" if soll == ist else "Lücke" if ist is None else "zu viel" if soll is None else "falsch"
            zahlen[feld][urteil] += 1
            if einzeln and urteil != "richtig":
                print(f"   {name}: {feld} {urteil}: {ist} statt {soll}")
    return zahlen


if __name__ == "__main__":
    dateien = [a for a in sys.argv[1:] if a != "-v"]
    belege = json.loads(Path(dateien[0]).read_text())
    if len(dateien) > 1:
        ergebnis = json.loads(Path(dateien[1]).read_text())
    else:
        ergebnis = {n: regeln.lies("\n".join(b["zeilen"]), date.fromisoformat(b["tag"]), b["steuer"]) for n, b in belege.items()}
    zahlen = vergleiche(belege, ergebnis, "-v" in sys.argv)
    for feld, z in zahlen.items():
        print(f"{feld:16}" + "  ".join(f"{k} {v:2}" for k, v in z.items()))
    print(f"{'zusammen':16}" + "  ".join(f"{k} {sum(z[k] for z in zahlen.values()):2}" for k in zahlen["Betrag"]))
