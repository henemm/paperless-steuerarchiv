#!/usr/bin/env bash
# Prüft das Verbrauchsprotokoll des Vermittlers mit erfundenen Anfragen, ohne Docker und ohne Claude.
set -euo pipefail
cd "$(dirname "$0")/.."

ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
cat > "$ARBEIT/claude" <<'PY'
#!/usr/bin/env python3
import json, sys
text = sys.stdin.read()
usage = {"input_tokens": 100, "cache_creation_input_tokens": 20, "cache_read_input_tokens": 3000, "output_tokens": 40}
if "ABSTURZ" in text:
    sys.exit(139)
if "KONTINGENT" in text:
    usage = dict.fromkeys(usage, 0)
fehler = "KONTINGENT" in text or "FEHLVERSUCH" in text
print(json.dumps({"is_error": fehler, "result": "Geheime Antwort", "structured_output": {"title": "Geheimer Titel"}, "usage": usage}))
PY
chmod +x "$ARBEIT/claude"
mkdir "$ARBEIT/daten" "$ARBEIT/daten/verbrauch"
echo schluessel-der-probe > "$ARBEIT/ki"

VERMITTLER_PROGRAMM=$ARBEIT/claude VERMITTLER_PROTOKOLL=$ARBEIT/daten/verbrauch PYTHONDONTWRITEBYTECODE=1 \
    TZ=Europe/Berlin python3 - "$ARBEIT" <<'PY'
import json, subprocess, sys
from datetime import datetime
from pathlib import Path

sys.path[:0] = ["vermittler"]
import vermittler

arbeit = Path(sys.argv[1])
ordner = arbeit / "daten" / "verbrauch"
datei, monate = ordner / "anfragen.jsonl", ordner / "monate.json"
vermittler.SCHLUESSEL = arbeit / "ki"


def pruefe(bedingung, was):
    if not bedingung:
        sys.exit(f"FEHLT {was}")


def frage(text, werkzeug="DocumentClassifierSchema", modell="haiku"):
    anfrage = {"model": modell, "messages": [{"role": "user", "content": text}]}
    if werkzeug:
        anfrage["tools"] = [{"type": "function", "function": {"name": werkzeug, "parameters": {}}}]
    try:
        return 200, vermittler.beantworte(anfrage)
    except vermittler.Abgelehnt as grund:
        return grund.status, None


def zeilen():
    return [json.loads(z) for z in datei.read_text().splitlines()]


def befehl(*mehr):
    lauf = subprocess.run([sys.executable, "scripts/verbrauch.py", str(arbeit / "daten"), *mehr], capture_output=True, text=True)
    pruefe(lauf.returncode == 0, f"Befehl läuft ({lauf.stderr})")
    return lauf.stdout


pruefe("Noch keine" in befehl(), "ohne Anfragen sagt der Befehl das")

# --- Eine Anfrage, eine Zeile ---
vorgaben = Path("einordnen/apps.py").read_text()
pruefe(vermittler.VORGABEN_ANFANG in vorgaben and vermittler.PRUEFEN_ANFANG in vorgaben, "Merkmale passen zu einordnen/apps.py")
geheim = "Geheimer Beleg der Firma Muster"
status, antwort = frage(f"{geheim}\n{vermittler.VORGABEN_ANFANG}:\n- title: kurz")
pruefe(status == 200 and antwort["usage"]["prompt_tokens"] == 3120, "Antwort wie bisher")
[zeile] = zeilen()
pruefe(set(zeile) == {"zeit", "modell", "zweck", "ein", "cache", "aus", "sekunden", "gelungen"}, f"Angaben der Zeile ({zeile})")
pruefe((zeile["ein"], zeile["cache"], zeile["aus"], zeile["gelungen"]) == (120, 3000, 40, True), f"Werte von Claude ({zeile})")
pruefe(zeile["modell"] == "haiku" and zeile["zweck"] == "erster Durchgang" and zeile["sekunden"] >= 0, f"Zweck ({zeile})")
pruefe(datetime.fromisoformat(zeile["zeit"]).utcoffset() is not None, "Zeit mit Abstand zu UTC")
gut = print
gut("ok   eine Anfrage erzeugt genau eine Zeile mit den Werten aus der Antwort")

# --- Zweck ---
frage(f"{geheim}\n{vermittler.VORGABEN_ANFANG}:\n{vermittler.PRUEFEN_ANFANG}, which are often wrong: {{}}")
frage(geheim)
frage(geheim, "steuerfelder")
frage(geheim, "hinweis")
frage(geheim, None, "sonnet")
# Steht das Merkmal der Prüfung nur im Beleg, bleibt es beim ersten Durchgang.
frage(f"{vermittler.PRUEFEN_ANFANG}\n{vermittler.VORGABEN_ANFANG}:\n- title: kurz")
pruefe([z["zweck"] for z in zeilen()[1:]] == ["Prüfung", "Vorschläge", "Steuerfelder", "Hinweis", "sonstiges", "erster Durchgang"],
       f"Zweck ({[z['zweck'] for z in zeilen()]})")
gut("ok   der Zweck kommt aus den Merkmalen der Anfrage")

# --- Gescheitert ---
datei.unlink()
pruefe(frage("FEHLVERSUCH")[0] == 503 and frage("KONTINGENT")[0] == 503 and frage("ABSTURZ")[0] == 503, "Status wie bisher")
mit, ohne, absturz = zeilen()
pruefe(not mit["gelungen"] and (mit["ein"], mit["cache"], mit["aus"]) == (120, 3000, 40), f"Verbrauch trotz Fehlschlag ({mit})")
for z in (ohne, absturz):
    pruefe(not z["gelungen"] and z["ein"] is z["cache"] is z["aus"] is None, f"unbekannt statt null ({z})")
gut("ok   gescheiterte Anfragen sind erkennbar, ohne Angabe steht unbekannt")

# --- Nie Inhalte ---
inhalt = datei.read_text() + befehl()
for wort in ("Geheim", "Muster", "schluessel-der-probe", "ABSTURZ", "KONTINGENT"):
    pruefe(wort not in inhalt, f"kein Inhalt im Protokoll: {wort}")
gut("ok   im Protokoll steht kein Inhalt und kein Schlüssel")

# --- Abgebrochene Zeile ---
datei.write_text('{"zeit": "halb')
frage(geheim)
pruefe(json.loads(datei.read_text().splitlines()[-1])["gelungen"], "nach einer halben Zeile geht es weiter")
pruefe("erster Durchgang" not in befehl() and "Vorschläge" in befehl(), "die halbe Zeile stört den Befehl nicht")

# --- Aufbewahrung: laufender Monat und drei volle davor ---
heute = datetime.now().astimezone()


def vor(n, **mehr):
    jahr, monat = divmod(heute.year * 12 + heute.month - 1 - n, 12)
    zeit = heute.replace(year=jahr, month=monat + 1, day=15).isoformat(timespec="seconds")
    return json.dumps({"zeit": zeit, "modell": "haiku", "zweck": "Prüfung", "ein": 10, "cache": 20, "aus": 30, "sekunden": 2.0,
                       "gelungen": True} | mehr) + "\n"


datei.write_text(vor(5) + vor(5, ein=None, cache=None, aus=None, gelungen=False) + vor(4) + vor(3) + vor(0))
vermittler.verdichtet = None
frage(geheim)
pruefe(len(zeilen()) == 3, f"alte Einzelzeilen sind weg ({len(zeilen())})")
summen = json.loads(monate.read_text())
pruefe(len(summen) == 2, f"zwei alte Monate ({list(summen)})")
alt = summen[min(summen)]["Prüfung|haiku"]
pruefe(alt == {"anfragen": 2, "gescheitert": 1, "unbekannt": 1, "ein": 10, "cache": 20, "aus": 30, "sekunden": 4.0}, f"Summe ({alt})")
vermittler.verdichtet = None
frage(geheim)
pruefe(json.loads(monate.read_text()) == summen, "ein zweiter Lauf zählt nichts doppelt")
ausgabe = befehl()
pruefe(all(m in ausgabe for m in summen) and heute.strftime("%Y-%m-%d") in ausgabe, f"Tage und alte Monate ({ausgabe})")
gut("ok   alte Einzelzeilen verschwinden, die Monatssummen bleiben")

# --- Zusammenfassung ---
datei.write_text(vor(0) + vor(0, ein=30, cache=40, aus=50, sekunden=4.0) + vor(0, ein=None, cache=None, aus=None, gelungen=False))
monate.unlink()
ausgabe = befehl()
zeile = next(z for z in ausgabe.split("Je Monat")[1].splitlines() if "Prüfung" in z)
pruefe(zeile.split()[1:] == ["haiku", "3", "1", "1", "40", "60", "80", "20", "30", "40", "2.7"], f"Summe und Durchschnitt ({zeile})")
gut("ok   der Befehl fasst je Tag und Monat nach Zweck und Modell zusammen")

# --- Eine spätere einzelne Zeile verkleinert keine Monatssumme ---
datei.write_text(vor(5) + vor(5) + vor(0))
monate.unlink(missing_ok=True)
vermittler.verdichtet = None
frage(geheim)
voll = json.loads(monate.read_text())
datei.write_text(vor(5) + vor(0))
vermittler.verdichtet = None
frage(geheim)
pruefe(json.loads(monate.read_text()) == voll and len(zeilen()) == 2, f"Monatssumme bleibt ({monate.read_text()})")
gut("ok   eine Monatssumme wird nie durch eine kleinere ersetzt")

# --- Fremde Zeilen und unlesbare Monatssummen ---
monate.unlink()
datei.write_text('{}\n5\nnull\n[1]\n{"zeit": 5}\n' + vor(5) + vor(0))
pruefe("Prüfung" in befehl(), "Zeilen ohne Pflichtfelder stören den Befehl nicht")
vermittler.verdichtet = None
frage(geheim)
pruefe(len(zeilen()) == 2 and monate.exists(), "Zeilen ohne Pflichtfelder stören das Verdichten nicht")
for inhalt in ("{halb", "[1]"):
    monate.write_text(inhalt)
    lauf = subprocess.run([sys.executable, "scripts/verbrauch.py", str(arbeit / "daten")], capture_output=True, text=True)
    pruefe(lauf.returncode != 0 and "monate.json" in lauf.stderr and "Traceback" not in lauf.stderr,
           f"unlesbare Monatssummen werden genannt ({lauf.stderr})")
    vermittler.verdichtet = None
    pruefe(frage(geheim)[0] == 200 and monate.read_text() == inhalt, "unlesbare Monatssummen bleiben unberührt")
monate.unlink()
gut("ok   fremde Zeilen zählen nicht, unlesbare Monatssummen werden gemeldet")

# --- Unsinnige Zahlen ---
for wert in ("1e999", '"viel"'):
    pruefe(vermittler.gezaehlt('{"usage": {"input_tokens": %s}}' % wert, True)["ein"] is None, f"unbekannt bei {wert}")
gut("ok   unsinnige Zahlen ergeben unbekannt")

# --- Das Protokoll hält nie eine Anfrage auf ---
datei.unlink()
datei.mkdir()
pruefe(frage(geheim)[0] == 200 and frage("ABSTURZ")[0] == 503, "Anfragen trotz unbrauchbarem Protokoll")
vermittler.PROTOKOLL = arbeit / "gibt" / "es" / "nicht"
pruefe(frage(geheim)[0] == 200, "Anfragen ohne Ordner")
gut("ok   ein nicht beschreibbares Protokoll hält keine Anfrage auf")
PY
echo "Alle Prüfungen bestanden."
