#!/usr/bin/env bash
# Trägt „Person“ an Belegen mit Steuerkategorie nach, die schon im Archiv liegen: zuerst nach der Zuordnungsliste, sonst
# liest Claude den Beleg wie einen neuen. Geprüftes und von Hand Gewähltes oder Geleertes bleibt. Gibt nur Belegnummern
# aus, nie Namen. Aufruf, wenn nötig mit sudo:
#   personen.sh zeigen      zählt, was die Liste entscheidet und was Claude lesen müsste, ohne Claude zu fragen
#   personen.sh eintragen   trägt es ein, ein Beleg nach dem anderen; vorher sichern
# Dahinter dürfen Belegnummern stehen: Dann geht es nur um diese, auch wenn sie schon einmal gelesen wurden.
# Ein abgebrochener Lauf macht beim nächsten Aufruf dort weiter, wo er aufgehört hat. Zwei zugleich gibt es nicht.
#   ARCHIV_CONTAINER  Name des Paperless-Containers, wenn er vom üblichen abweicht
set -euo pipefail

fehler() { echo "PERSONEN: $*" >&2; exit 1; }
AUFRUF="Aufruf: personen.sh zeigen | eintragen [Belegnummer …]"
case "${1:-}" in zeigen|eintragen) ;; *) fehler "$AUFRUF" ;; esac
for nummer in "${@:2}"; do [[ $nummer =~ ^[0-9]+$ ]] || fehler "$AUFRUF"; done
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}

docker info >/dev/null 2>&1 || fehler "Kein Zugriff auf Docker, bitte mit sudo aufrufen"
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || fehler "Das Archiv läuft nicht ($CONTAINER)"

# Docker gibt einen Abbruch nicht an das Programm im Container weiter, es liefe dort unbemerkt zu Ende.
# shellcheck disable=SC2317,SC2329  # wird über trap aufgerufen
halte_an() {
    # shellcheck disable=SC2016
    docker exec "$CONTAINER" bash -c 'kill "$(cat /tmp/personen.lauf)"' 2>/dev/null || true
    fehler "Abgebrochen. Ein neuer Aufruf macht dort weiter"
}

# Die Login-Shell lädt die Einstellungen des Containers. Die Sperre hält, bis das Programm endet. Es läuft im Hintergrund,
# weil Bash einen Abbruch sonst erst danach bemerkt.
# shellcheck disable=SC2016
docker exec -i -e "PERSONEN=$1" -e "PERSONEN_BELEGE=${*:2}" "$CONTAINER" bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
    exec 9>>/tmp/personen.lauf && { flock -n 9 || { echo "PERSONEN: Es läuft schon ein Aufruf" >&2; exit 75; }; } &&
    echo $$ > /tmp/personen.lauf &&
    exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < "$(dirname "$0")/personen.py" &
trap halte_an INT TERM HUP
wait $!
