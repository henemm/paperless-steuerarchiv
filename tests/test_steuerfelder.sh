#!/usr/bin/env bash
# Steuerfelder ohne Archiv und ohne Claude: Was lesen die Regeln aus erfundenen Belegen, und was gilt von einer Antwort?
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import json
import sys
from datetime import date

sys.path[:0] = [".", "tests"]
from messen_steuerfelder import vergleiche
from steuerfelder import pruefen, regeln


def pruefe(gut, was):
    if not gut:
        sys.exit(f"FEHLT {was}")
    print(f"ok   {was}")


for teil, mindestens, hoechstens in (("ueben", 121, 0), ("messen", 128, 7)):
    belege = json.load(open(f"tests/steuerbelege_{teil}.json"))
    werte = {n: regeln.lies("\n".join(b["zeilen"]), date.fromisoformat(b["tag"]), b["steuer"]) for n, b in belege.items()}
    zahlen = vergleiche(belege, werte).values()
    richtig, daneben = sum(z["richtig"] for z in zahlen), sum(z["falsch"] + z["zu viel"] for z in zahlen)
    pruefe(richtig >= mindestens and daneben <= hoechstens, f"Regeln an „{teil}“: {richtig} richtig, {daneben} daneben")

pruefe("Betrag" not in regeln.lies("Gesamtbetrag 10,00 EUR\nGesamtbetrag 20,00 EUR"), "zwei verschiedene Summen: kein Betrag")
pruefe("Steuerjahr" not in regeln.lies("Rechnungsbetrag 10,00 EUR", date(2025, 1, 2), steuer=False), "ohne „Steuer“ kein Steuerjahr")

ja = lambda wert: {"wert": wert, "sicher": True}  # noqa: E731
antwort = dict.fromkeys(pruefen.FELDER, ja(None)) | {
    "Betrag": ja("1.143,00"), "Lohnanteil": ja("803.25"), "Zahlungsdatum": ja("2025-02-30"), "Frist": {"wert": "2025-03-28", "sicher": False},
    "Steuerjahr": ja(3025), "geprüft": ja("true")}
pruefe(pruefen.lies(antwort) == {"Lohnanteil": ("803.25", True), "Frist": ("2025-03-28", False)},
       "von einer Antwort gilt nur, was ins Archiv passt; Unsicheres bleibt gekennzeichnet, „geprüft“ kommt nie durch")
PY
echo "Alle Prüfungen bestanden."
