"""Feste Zuordnung: welches Steuerfach zu einem Absender und einer Belegart gehört. Kennt Paperless nicht.

Die Liste gehört zum Archiv (konfiguration/steuerfach/zuordnung.json) und wird bei jedem Beleg neu gelesen. Nennt ein
Eintrag Produkte, gilt er nur, wenn eines davon auf dem Beleg steht.
"""

import json
import re
from pathlib import Path

DATEI = Path("/usr/src/paperless/steuerfach/zuordnung.json")


def schlicht(text):
    """Umbrüche und Großschreibung zählen nicht, die Texterkennung trennt Namen oft."""
    return " ".join(text.split()).casefold()


def lade(datei=DATEI):
    """Ohne Datei eine leere Liste. Ein Fehler darin gilt für die ganze Liste: ValueError oder OSError."""
    try:
        liste = json.loads(Path(datei).read_text("utf-8"))
    except FileNotFoundError:
        return []
    text = lambda wert: isinstance(wert, str) and bool(wert.strip())  # noqa: E731
    for nummer, eintrag in enumerate(liste if isinstance(liste, list) else [None], 1):
        gut = isinstance(eintrag, dict) and eintrag.keys() <= {"absender", "art", "fach", "produkte"}
        produkte = eintrag.get("produkte", ["-"]) if gut else None
        # Ein vertipptes oder leeres „produkte“ gälte sonst für alle Käufe beim selben Absender.
        if not gut or not all(text(eintrag.get(n)) for n in ("absender", "art", "fach")) or not isinstance(produkte, list) or not produkte or not all(map(text, produkte)):
            raise ValueError(f"Eintrag {nummer} ist unvollständig oder falsch geschrieben")
    return liste


def fach(liste, absender, art, text):
    """Das Fach aus der Liste oder None, auch wenn sich passende Einträge widersprechen."""
    wer, text = (schlicht(absender or ""), schlicht(art or "")), schlicht(text)
    steht_da = lambda produkt: re.search(rf"(?<!\w){re.escape(schlicht(produkt))}(?!\w)", text)  # noqa: E731
    gefunden = {
        e["fach"] for e in liste
        if (schlicht(e["absender"]), schlicht(e["art"])) == wer and ("produkte" not in e or any(map(steht_da, e["produkte"])))}
    return gefunden.pop() if len(gefunden) == 1 else None
