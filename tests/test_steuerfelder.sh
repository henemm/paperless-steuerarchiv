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

ja = lambda wert, sicher=True: {"wert": wert, "sicher": sicher}  # noqa: E731
leer = dict.fromkeys(pruefen.FELDER, ja(None))
antwort = pruefen.lies(leer | {
    "Betrag": ja("1.143,00"), "Lohnanteil": ja("803.25"), "Zahlungsdatum": ja("2025-02-30"), "Frist": ja("2025-03-28", False),
    "Steuerjahr": ja(3025), "Zahlungsart": ja(" "), "geprüft": ja("true")})
pruefe(antwort == {"Betrag": ("1.143,00", False), "Lohnanteil": ("803.25", True), "Zahlungsdatum": ("2025-02-30", False),
                   "Frist": ("2025-03-28", False), "Steuerjahr": (3025, False)},
       "was nicht ins Archiv passt, gilt als unsicher und geht nicht verloren; „geprüft“ kommt nie durch")
for unbrauchbar in ({}, {f: w for f, w in leer.items() if f != "Frist"}, []):
    try:
        pruefen.lies(unbrauchbar)
    except (KeyError, TypeError):
        continue
    sys.exit(f"FEHLT eine unvollständige Antwort ist ein Fehler: {unbrauchbar}")
print("ok   eine unvollständige Antwort ist ein Fehler, nicht „nichts gefunden“")

wahl = dict.fromkeys(pruefen.FELDER) | {"Zahlungsart": {"Bar": "id0"}, "Steuerkategorie": {"Spenden": "id0"}}
for was, gelesen, werte, vorhanden, geprueft, soll in (
    ("Sicheres wird eingetragen", {}, {"Betrag": ("1143.00", True)}, {}, False, ({"Betrag": "1143.00"}, [])),
    ("ein falscher Regelwert wird sichtbar korrigiert", {"Betrag": "1000.00"}, {"Betrag": ("1143.00", True)}, {}, False,
     ({"Betrag": "1143.00"}, ["Betrag 1.143,00 €, die Regeln lesen 1.000,00 €"])),
    ("bei Unsicherem steht auch der Wert der Regeln", {"Betrag": "1143.00"}, {"Betrag": ("999.00", False)}, {}, False,
     ({}, ["Betrag offen, unsicher gelesen: 999,00 €, die Regeln lesen 1.143,00 €"])),
    ("ein Wert in falscher Form steht am Beleg", {}, {"Betrag": ("1.143,00", False), "Frist": ("Ende März " * 9, False)}, {}, False,
     ({}, ["Betrag offen, unsicher gelesen: 1.143,00", "Frist offen, unsicher gelesen: " + ("Ende März " * 4)[:39] + "…"])),
    ("eine unbekannte Zahlungsart wird nicht eingetragen", {}, {"Zahlungsart": ("Scheck", True)}, {}, False,
     ({}, ["Zahlungsart offen, unsicher gelesen: Scheck"])),
    ("findet Claude nichts, steht der Wert der Regeln am Beleg", {"Betrag": "10.00"}, {}, {}, False, ({}, ["Betrag offen, nur die Regeln lesen 10,00 €"])),
    ("von Hand Eingetragenes bleibt", {}, {"Betrag": ("1143.00", True)}, {"Betrag": "5.00"}, False, ({}, ["Betrag bleibt 5,00 €, Claude liest 1.143,00 €"])),
    ("auch eine unsichere andere Lesart steht am von Hand Eingetragenen", {}, {"Betrag": ("1143.00", False), "Zahlungsart": ("Scheck", True), "Frist": ("Ende März", False)},
     {"Betrag": "5.00", "Zahlungsart": "Bar", "Frist": "2025-01-01"}, False,
     ({}, ["Betrag bleibt 5,00 €, Claude liest unsicher 1.143,00 €", "Zahlungsart bleibt Bar, Claude liest unsicher Scheck", "Frist bleibt 01.01.2025, Claude liest unsicher Ende März"])),
    ("ein Betrag von null ist lesbar", {"Betrag": "0.00"}, {"Betrag": ("1082.44", False)}, {}, False,
     ({}, ["Betrag offen, unsicher gelesen: 1.082,44 €, die Regeln lesen 0,00 €"])),
    ("ein geprüfter Beleg bekommt nur Notizen", {}, {"Betrag": ("1143.00", True), "Zahlungsart": ("Bar", True)}, {"Zahlungsart": "Bar"}, True,
     ({}, ["Betrag offen, gelesen: 1.143,00 €"])),
):
    ist = pruefen.vergleiche(gelesen, werte, vorhanden, wahl, geprueft)
    pruefe(ist == soll, was if ist == soll else f"{was}: {ist}")
pruefe(pruefen.vergleiche({"Frist": "2025-03-28"}, {"Betrag": ("1143.00", True)}, {}, {}) == ({}, []), "was im Archiv kein Feld hat, bleibt weg")

lang = pruefen.frage("ANFANG" + "x" * 100_000 + "ENDE", date(2025, 1, 2))
pruefe(len(lang) < 41_000 and "ANFANG" in lang and lang.endswith("ENDE"), "von sehr langen Belegen gehen Anfang und Ende an Claude")
PY
echo "Alle Prüfungen bestanden."
