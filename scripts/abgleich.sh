#!/usr/bin/env bash
# Misst, zu wie vielen Belegen sich eine Zahlung auf dem Konto findet, nur nach Regeln und ohne Claude. Liest nur, trägt
# nichts ein und gibt nur Zahlen aus. Archiv und Bankverbindung bleiben getrennt: Beides trifft sich in einem Container
# ohne Netz, der danach verschwindet. Aufruf, wenn nötig mit sudo:
#   abgleich.sh
#   ARCHIV_CONTAINER  Name des Paperless-Containers, wenn er vom üblichen abweicht
#   ARCHIV_DATEN      Datenordner, üblich ist /srv/archiv
set -euo pipefail

fehler() { echo "ABGLEICH: $*" >&2; exit 1; }
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}
DATEN=${ARCHIV_DATEN:-/srv/archiv}
HIER=$(cd "$(dirname "$0")" && pwd)

docker info >/dev/null 2>&1 || fehler "Kein Zugriff auf Docker, bitte mit sudo aufrufen"
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || fehler "Das Archiv läuft nicht ($CONTAINER)"
[ -f "$DATEN/bank/umsaetze.sqlite" ] || fehler "Es gibt noch keine Umsätze, zuerst die Bank verbinden"

# Das Programm geht als Text hinein, denn im Projektordner darf womöglich nur der Besitzer lesen.
# Die Login-Shell lädt die Einstellungen des Containers. Scheitert das Lesen, kommt beim Abgleich nichts Gültiges an.
# shellcheck disable=SC2016
docker exec -i "$CONTAINER" bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
    exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < "$HIER/abgleich_belege.py" |
    docker run --rm -i --network none --read-only --log-driver none --cap-drop ALL --security-opt no-new-privileges \
        --memory 256m --memory-swap 256m --user 1000:1000 -v "$DATEN/bank:/bank:ro" \
        --entrypoint python steuerarchiv-bank -c "$(cat "$HIER/abgleich.py")" /bank/umsaetze.sqlite
