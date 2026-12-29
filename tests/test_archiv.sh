#!/usr/bin/env bash
# Startet ein Wegwerf-Archiv, liest einen erfundenen Beleg ein und prüft Suche und Abschottung.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18765}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

# --- Vorlage ---
archiv config --format json > "$ARBEIT/plan.json"
pruefe() { jq -e "$2" "$ARBEIT/plan.json" >/dev/null || schlecht "$1"; gut "$1"; }
pruefe "Ports nur auf 127.0.0.1" '[.services[].ports // [] | .[]] | length > 0 and all(.host_ip == "127.0.0.1")'
pruefe "alle Daten im Datenordner, fehlende Ordner werden nicht angelegt" \
    '[.services[].volumes[]] | length > 0 and all(.type == "bind" and .bind.create_host_path == false)'
pruefe "Images mit fester Prüfsumme" '[.services[].image] | all(test("@sha256:[0-9a-f]{64}$"))'
pruefe "keine Protokolle auf der Systemplatte" '[.services[].logging.driver] | all(. == "none")'

# --- Betrieb ---
starte
gut "Archiv startet"
[ "$(archiv ps -q | wc -l)" = 3 ] || schlecht "drei Container laufen"
for c in $(archiv ps -q); do
    [ "$(docker exec "$c" cat /sys/fs/cgroup/memory.swap.max)" = 0 ] || schlecht "kein Auslagern in $c"
done
gut "Speicher wird nicht ausgelagert"

lege_konto_an

[ "$(curl -s -o /dev/null -w '%{http_code}' "$ADRESSE/api/documents/")" = 401 ] || schlecht "ohne Anmeldung kein Zugriff"
gut "ohne Anmeldung kein Zugriff"

# Ein Bild ohne Textebene, damit wirklich die Texterkennung arbeitet.
archiv exec -T webserver python3 - <<'PY'
import shutil
from PIL import Image, ImageDraw, ImageFont
bild = Image.new("L", (1654, 1100), 255)
schrift = ImageFont.truetype("LiberationSans-Regular.ttf", 44)
zeilen = ["Musterfirma Wärmetechnik", "Rechnung über die Heizungswartung",
          "Invoice for annual maintenance", "Gesamtbetrag 238,00 EUR"]
for nummer, zeile in enumerate(zeilen):
    ImageDraw.Draw(bild).text((120, 120 + nummer * 120), zeile, font=schrift, fill=0)
bild.save("/tmp/beleg.png", dpi=(200, 200))
shutil.chown("/tmp/beleg.png", "paperless", "paperless")
shutil.move("/tmp/beleg.png", "/usr/src/paperless/consume/beleg.png")
PY
finde Heizungswartung || schlecht "Scan wird eingelesen"
for wort in Heizungswartung Wärmetechnik maintenance; do
    [ "$(frage "$wort" | jq .count)" = 1 ] || schlecht "Scan auffindbar über: $wort"
done
[ "$(frage Dachrinne | jq .count)" = 0 ] || schlecht "Suche nach fremdem Wort bleibt leer"
gut "Scan ist auf Deutsch und Englisch per Volltext auffindbar"

fehlercode=0
archiv exec -T webserver curl -s -o /dev/null --max-time 6 https://1.1.1.1 || fehlercode=$?
# 7 = keine Verbindung, 28 = Zeit abgelaufen. Alles andere hieße, der Versuch selbst taugt nichts.
[[ "$fehlercode" =~ ^(7|28)$ ]] || schlecht "Archiv erreicht das Internet nicht (curl: $fehlercode)"
archiv exec -T webserver getent hosts db >/dev/null || schlecht "Archiv findet seine Datenbank"
if archiv exec -T webserver getent hosts example.com >/dev/null; then schlecht "Archiv fragt keine Namen im Internet ab"; fi
gut "Archiv erreicht das Internet nicht"

# Alles, was die Container außerhalb des Datenordners schreiben, läge unverschlüsselt.
# Erlaubt sind nur übersetzte Programmdateien, die Benutzerliste, leere Einhängepunkte
# und ein Ordner, der bei anderer Benutzerkennung nur den Besitzer wechselt.
for c in $(archiv ps -q); do docker diff "$c"; done > "$ARBEIT/diff"
fremd=$(grep -v -E -e '\.pyc$|/__pycache__$' \
    -e '^C /usr(/local(/lib(/python3.*)?)?|/src(/paperless(/src(/.*)?)?)?)?$' \
    -e '^C /usr/src/paperless/\.gnupg$' -e '^C /run(/postgresql)?$' -e '^(C /etc|[AC] /etc/(passwd|group|shadow|gshadow)-?)$' \
    -e '^A /run/(secrets(/(datenbank|sitzungen))?|postgresql/\.s\.PGSQL\.5432(\.lock)?)$' "$ARBEIT/diff" || true)
[ -z "$fremd" ] || { echo "$fremd" | head -20 >&2; schlecht "nichts Unerwartetes auf der Systemplatte"; }
gut "nichts Unerwartetes auf der Systemplatte"
echo "Alle Prüfungen bestanden."
