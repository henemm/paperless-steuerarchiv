"""Vergleicht Steuerfelder mit den Sollwerten erfundener Belege. Nennt je Feld richtig, falsch, Lücke, zu viel.

messen_steuerfelder.py <Belege.json> [<Ergebnis.json>] [-v]   ohne Ergebnis: die Regeln allein
messen_steuerfelder.py person <Teil> [-v]                     nur „Person“, der Teil nennt Belege und Haushalt
„Lücke“: steht im Beleg, fehlt im Ergebnis. „Zu viel“: steht nicht im Beleg, das Ergebnis nennt trotzdem etwas.
"""

import json
import sys
from datetime import date
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent.parent))
from steuerfelder import person, regeln

FELDER = ["Betrag", "Lohnanteil", "Zahlungsdatum", "Zahlungsart", "Frist", "Steuerjahr", "Steuerkategorie"]


def haushalt(*vornamen, kurz=()):
    """Die Einstellung eines erfundenen Haushalts, alle mit demselben Nachnamen."""
    namen = lambda v: [f"{v} Beispiel"] + [f"{v[0]}. Beispiel"] * (v in kurz)  # noqa: E731
    gemeinsam = {"person": "gemeinsam", "namen": ["Familie Beispiel", "Fam. Beispiel", "Eheleute Beispiel"]}
    return {"personen": [{"person": v, "namen": namen(v)} for v in vornamen] + [gemeinsam], "zuordnung": []}


ANDERER = haushalt("Tom", "Erika", "Leon", "Karl", kurz=("Tom", "Erika"))
HAUSHALT = {"ueben": haushalt("Max", "Erika", "Mia", "Ben"), "messen": ANDERER, "person": ANDERER}


def personen(teil):
    """Belege und was die Regeln als Person lesen, allein aus dem Text und dem Steuerfach."""
    belege = json.loads((Path(__file__).parent / f"steuerbelege_{teil}.json").read_text())
    fach = lambda b: b["fach"] if "fach" in b else b["soll"]["Steuerkategorie"]  # noqa: E731
    return belege, {n: {"Person": person.person(HAUSHALT[teil], None, None, fach(b), "\n".join(b["zeilen"]))} for n, b in belege.items()}


def vergleiche(belege, ergebnis, einzeln=False, felder=FELDER):
    zahlen = {feld: dict.fromkeys(("richtig", "falsch", "Lücke", "zu viel"), 0) for feld in felder}
    for name, beleg in belege.items():
        for feld in felder:
            soll, ist = (None if w is None else str(w) for w in (beleg["soll"][feld], ergebnis[name].get(feld)))
            urteil = "richtig" if soll == ist else "Lücke" if ist is None else "zu viel" if soll is None else "falsch"
            zahlen[feld][urteil] += 1
            if einzeln and urteil != "richtig":
                print(f"   {name}: {feld} {urteil}: {ist} statt {soll}")
    return zahlen


if __name__ == "__main__":
    dateien = [a for a in sys.argv[1:] if a != "-v"]
    felder = ["Person"] if dateien[0] == "person" else FELDER
    belege = None if dateien[0] == "person" else json.loads(Path(dateien[0]).read_text())
    if belege is None:
        belege, ergebnis = personen(dateien[1])
    elif len(dateien) > 1:
        ergebnis = json.loads(Path(dateien[1]).read_text())
    else:
        ergebnis = {n: regeln.lies("\n".join(b["zeilen"]), date.fromisoformat(b["tag"]), b["steuer"]) for n, b in belege.items()}
    zahlen = vergleiche(belege, ergebnis, "-v" in sys.argv, felder)
    for feld, z in zahlen.items():
        print(f"{feld:16}" + "  ".join(f"{k} {v:2}" for k, v in z.items()))
    print(f"{'zusammen':16}" + "  ".join(f"{k} {sum(z[k] for z in zahlen.values()):2}" for k in zahlen[felder[0]]))
