#!/usr/bin/env bash
# Hält ein Wegwerf-Archiv an, während es einen langen erfundenen Beleg liest: Der Beleg darf nicht verloren gehen.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18766}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

starte
lege_konto_an

archiv exec -T webserver python3 - <<'PY'
from PIL import Image, ImageDraw, ImageFont
schrift = ImageFont.truetype("LiberationSans-Regular.ttf", 32)
seiten = []
for nummer in range(20):
    bild = Image.new("L", (1654, 2339), 255)
    for zeile in range(40):
        ImageDraw.Draw(bild).text((100, 80 + zeile * 54), f"Wartungsvertrag Musterfirma Seite {nummer} Zeile {zeile}", font=schrift, fill=0)
    seiten.append(bild)
seiten[0].save("/tmp/lang.pdf", save_all=True, append_images=seiten[1:], resolution=200)
PY
archiv exec -T webserver cat /tmp/lang.pdf > "$ARBEIT/lang.pdf"
curl -sS -f -o /dev/null -K "$ARBEIT/anmeldung" -F "document=@$ARBEIT/lang.pdf" "$ADRESSE/api/documents/post_document/"
liest() { archiv top webserver | grep tesseract >/dev/null; }
# Zwischen zwei Seiten läuft kurz keine Texterkennung, deshalb zählt der erste Treffer.
gelesen=
for _ in $(seq 60); do
    if liest; then gelesen=ja; break; fi
    sleep 0.5
done
[ -n "$gelesen" ] || schlecht "Texterkennung läuft beim Anhalten"
# Mit der Frist, die scripts/dienst.sh im Betrieb gibt.
archiv stop --timeout 300 2>/dev/null
ende=$(docker inspect -f '{{.State.ExitCode}}' "$(archiv ps -aq webserver)")
[ "$ende" = 0 ] || schlecht "Anhalten wartet, bis der Beleg eingelesen ist (Ende mit $ende)"
gut "Anhalten wartet, bis der Beleg eingelesen ist"

starte
finde Wartungsvertrag || schlecht "beim Anhalten geht kein Beleg verloren"
gut "nach dem Neustart ist der Beleg da"
echo "Alle Prüfungen bestanden."
