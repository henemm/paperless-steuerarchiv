#!/usr/bin/env bash
# Massenimport mit allen Teilen im Wegwerf-Archiv: 50 erfundene Belege, darunter große Scans und breite Tabellen, die
# Claude nacheinander einordnet (statt claude ein Ersatzprogramm). Kein Teil darf an seine Speichergrenze stoßen.
# Gibt die Spitze jedes Containers aus; sie enthält auch zwischengespeicherte Dateien, liegt also eher zu hoch.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18811}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export COMPOSE_FILE=compose.yaml:compose.vermittler.yaml:$ARBEIT/zusatz.yaml ARCHIV_KI=true
api() { curl -fsS -K "$ARBEIT/anmeldung" "$ADRESSE/api/$1"; }

mkdir "$ARBEIT/protokoll" "$ARBEIT/belege"
(umask 077; echo schluessel-der-probe > "$DATEN/geheimnisse/ki")
sed -i 's|^ARCHIV_KI_MODELL=.*|ARCHIV_KI_MODELL=sonnet|' "$KONF"
cp "$KONF" "$ARBEIT/konf"
cat > "$ARBEIT/zusatz.yaml" <<YAML
services:
  webserver:
    environment:
      EINORDNEN_WARTEN: 10
  vermittler:
    environment:
      VERMITTLER_PROGRAMM: /ersatz/claude
    volumes: ["$PWD/tests/einordnen_ersatz.py:/ersatz/claude:ro", "$ARBEIT/protokoll:/protokoll"]
YAML
archiv build --quiet vermittler >/dev/null || schlecht "Abbild bauen"

# Die Belege entstehen außerhalb des Archivs, sonst zählte ihr Speicher mit. Vier Scans mit je acht Seiten und 38 mit
# einer, alle in 300 dpi mit dem Rauschen eines Scanners.
IMAGE=$(archiv config --format json | jq -r .services.webserver.image)
docker run --rm -i --network none --user "$(id -u):$(id -g)" -v "$ARBEIT/belege:/belege" --entrypoint python3 "$IMAGE" - <<'PY'
from PIL import Image, ImageChops, ImageDraw, ImageFont

SCHRIFT = ImageFont.truetype("/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf", 48)


def seite(zeilen):
    bild = Image.new("L", (2480, 3508), 235)
    stift = ImageDraw.Draw(bild)
    for nummer, zeile in enumerate(zeilen):
        stift.text((200, 250 + nummer * 80), zeile, font=SCHRIFT, fill=20)
    return ImageChops.add(bild, Image.effect_noise(bild.size, 12), 1, -128)


for beleg in range(1, 43):
    seiten = [
        seite([f"KENNWORTLEER Dachrinne Beleg {beleg} Seite {s}"]
              + [f"Posten {beleg}.{s}.{z}: Arbeiten am Haus, {beleg * 100 + z},00 EUR" for z in range(1, 30)])
        for s in range(1, 9 if beleg <= 4 else 2)
    ]
    seiten[0].save(f"/belege/scan{beleg:02}.pdf", resolution=300, save_all=True, append_images=seiten[1:])
PY
for nummer in $(seq 8); do
    python3 tests/tabellen.py "$ARBEIT/belege/tabelle$nummer.xlsx" "KENNWORTLEER Dachrinne $nummer" $((nummer * 600))
done
anzahl=$(find "$ARBEIT/belege" -type f | wc -l)
[ "$anzahl" = 50 ] || schlecht "50 Belege erzeugt ($anzahl)"

starte
lege_konto_an
ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"

# shellcheck disable=SC2016
gleichzeitig=$(archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell -c "from django.conf import settings; print(settings.THREADS_PER_WORKER)"' | tail -n 1)
[ "$gleichzeitig" = 2 ] || schlecht "höchstens zwei Seiten werden gleichzeitig gelesen ($gleichzeitig)"
gut "höchstens zwei Seiten werden gleichzeitig gelesen"

beginn=$SECONDS
for datei in "$ARBEIT"/belege/*; do
    curl -fsS -o /dev/null -K "$ARBEIT/anmeldung" -F "document=@$datei" "$ADRESSE/api/documents/post_document/"
done
# Jeder gelesene Beleg trägt am Ende eine Notiz von Claude. Regeln gibt es hier keine, also liest Claude jeden zweimal.
# Abgebrochen wird erst, wenn fünf Minuten lang weder ein Beleg ankommt noch einer eingeordnet wird, spätestens nach 40.
gelesen=0 angekommen=0 stand='' seit=$SECONDS
while [ $((SECONDS - beginn)) -lt 2400 ] && [ $((SECONDS - seit)) -lt 300 ]; do
    belege=$(api 'documents/?page_size=100')
    angekommen=$(jq .count <<< "$belege")
    gelesen=$(jq '[.results[] | select(any(.notes[]; .note | startswith("Claude: ")))] | length' <<< "$belege")
    [ "$gelesen" = "$anzahl" ] && break
    [ "$angekommen/$gelesen" = "$stand" ] || { stand=$angekommen/$gelesen seit=$SECONDS; }
    sleep 3
done
echo "     von $anzahl Belegen $angekommen angekommen und $gelesen eingeordnet, $(((SECONDS - beginn) / 60)) Minuten"
jq -r '.results[] | select(all(.notes[]; .note | startswith("Claude: ") | not)) | "     nicht eingeordnet: \(.original_file_name)"' <<< "$belege"

fehler=0 summe=0
for name in $(archiv ps -a --format '{{.Service}}' | sort); do
    c=$PROJEKT-$name-1
    read -r neustarts abgebrochen < <(docker inspect -f '{{.RestartCount}} {{.State.OOMKilled}}' "$c")
    spitze=$(docker exec "$c" cat /sys/fs/cgroup/memory.peak)
    grenze=$(docker inspect -f '{{.HostConfig.Memory}}' "$c")
    ohne_speicher=$(docker exec "$c" awk '$1 == "oom_kill" {print $2}' /sys/fs/cgroup/memory.events)
    echo "     $name: Spitze $((spitze / 1048576)) MB von $((grenze / 1048576)) MB"
    summe=$((summe + spitze))
    [ "$neustarts/$abgebrochen/$ohne_speicher" = 0/false/0 ] || { echo "FEHLT $name: Neustarts $neustarts, Speichermangel $abgebrochen/$ohne_speicher"; fehler=1; }
done
echo "     Summe der Spitzen: $((summe / 1048576)) MB"
[ "$gelesen" = "$anzahl" ] || schlecht "alle Belege kommen an und werden eingeordnet"
[ "$fehler" = 0 ] || schlecht "kein Teil bricht wegen Speichermangels ab"
gut "50 Belege ohne Abbruch"
echo "Alle Prüfungen bestanden."
