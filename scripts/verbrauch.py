#!/usr/bin/env python3
"""Fasst zusammen, was die Anfragen an Claude über den Vermittler verbraucht haben, je Tag und je Monat.

verbrauch.py [<Datenordner, Vorgabe /srv/archiv>] [--tage N]
"""

import argparse
import sys
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "vermittler"))
from vermittler import lies_protokoll, summiere  # noqa: E402

SPALTEN = ("Zweck", "Modell", "Anfragen", "gescheitert", "unbekannt", "Eingabe", "Zwischensp.", "Ausgabe",
           "Ø Eingabe", "Ø Zwischensp.", "Ø Ausgabe", "Ø Sekunden")


def reihe(schluessel, summe):
    # Durchschnitte der Tokens nur über Anfragen, zu denen Claude einen Verbrauch genannt hat.
    bekannt = summe["anfragen"] - summe["unbekannt"]
    schnitt = [str(round(summe[n] / bekannt)) if bekannt else "–" for n in ("ein", "cache", "aus")]
    zahlen = [str(summe[n]) for n in ("anfragen", "gescheitert", "unbekannt", "ein", "cache", "aus")]
    return [*schluessel.split("|"), *zahlen, *schnitt, f"{summe['sekunden'] / summe['anfragen']:.1f}"]


def zeige(titel, zeitraeume):
    print(f"{titel}\n")
    for zeitraum in sorted(zeitraeume):
        reihen = [SPALTEN] + [reihe(s, summe) for s, summe in sorted(zeitraeume[zeitraum].items())]
        breiten = [max(len(r[i]) for r in reihen) for i in range(len(SPALTEN))]
        print(zeitraum)
        for r in reihen:
            text = [wert.ljust(b) if i < 2 else wert.rjust(b) for i, (wert, b) in enumerate(zip(r, breiten))]
            print("  " + "  ".join(text))
        print()


def main():
    angaben = argparse.ArgumentParser(description="Verbrauch von Claude über den Vermittler, in Tokens")
    angaben.add_argument("daten", nargs="?", default="/srv/archiv", type=Path)
    angaben.add_argument("--tage", type=int, default=14, help="so viele Tage mit Anfragen einzeln zeigen")
    wahl = angaben.parse_args()
    try:
        zeilen, monate = lies_protokoll(wahl.daten / "verbrauch")
    except PermissionError:
        sys.exit(f"Das Protokoll unter {wahl.daten} darf nur der Besitzer des Archivs lesen.")
    except ValueError:
        sys.exit(f"Die Monatssummen in {wahl.daten / 'verbrauch' / 'monate.json'} sind unlesbar.")
    if not zeilen and not monate:
        print("Noch keine Anfragen protokolliert.")
        return
    tage = summiere(zeilen, 10)
    zeige("Je Tag", {tag: tage[tag] for tag in sorted(tage)[-max(wahl.tage, 1):]})
    zeige("Je Monat", monate | summiere(zeilen, 7))
    print("Nur Anfragen über den Vermittler. Gespräche in der Claude-App zählt die App selbst.")


if __name__ == "__main__":
    main()
