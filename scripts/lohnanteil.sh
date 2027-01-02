#!/usr/bin/env bash
# Trägt den Lohnanteil an Rechnungen im Fach „Handwerker und Haushaltshilfe“ nach, die schon im Archiv liegen, wie bei
# neuen: aus den Regeln, sonst liest Claude. Geschätzt wird nie. Geprüftes und von Hand Eingetragenes oder Geleertes
# bleibt. Gibt nur Belegnummern aus, keine Beträge. Aufruf, wenn nötig mit sudo:
#   lohnanteil.sh zeigen         zählt, was die Regeln finden und warum nicht, ohne Claude zu fragen
#   lohnanteil.sh eintragen      trägt es ein, ein Beleg nach dem anderen; vorher sichern
#   lohnanteil.sh leeren 12 …    leert den Lohnanteil einer Übersicht oder mehrerer Rechnungen in einem Beleg, nur mit
#                                Nummern; der alte Wert steht danach als Notiz am Beleg
#   lohnanteil.sh zuruecknehmen  leert, was eintragen gefüllt hat, füllt, was leeren geleert hat, und löscht die Notizen
# Dahinter dürfen Belegnummern stehen: Dann geht es nur um diese, auch wenn sie schon gelesen oder zurückgenommen wurden.
# Ein abgebrochener Lauf macht beim nächsten Aufruf dort weiter, wo er aufgehört hat. Zwei zugleich gibt es nicht.
#   ARCHIV_CONTAINER  Name des Paperless-Containers, wenn er vom üblichen abweicht
set -euo pipefail

fehler() { echo "LOHNANTEIL: $*" >&2; exit 1; }
AUFRUF="Aufruf: lohnanteil.sh zeigen | eintragen | zuruecknehmen [Belegnummer …], leeren Belegnummer …"
case "${1:-}" in zeigen|eintragen|zuruecknehmen) ;; leeren) [ $# -gt 1 ] || fehler "$AUFRUF" ;; *) fehler "$AUFRUF" ;; esac
for nummer in "${@:2}"; do [[ $nummer =~ ^[0-9]+$ ]] || fehler "$AUFRUF"; done
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}

docker info >/dev/null 2>&1 || fehler "Kein Zugriff auf Docker, bitte mit sudo aufrufen"
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || fehler "Das Archiv läuft nicht ($CONTAINER)"

# Docker gibt einen Abbruch nicht an das Programm im Container weiter, es liefe dort unbemerkt zu Ende.
# shellcheck disable=SC2317,SC2329  # wird über trap aufgerufen
halte_an() {
    # shellcheck disable=SC2016
    docker exec "$CONTAINER" bash -c 'kill "$(cat /tmp/lohnanteil.lauf)"' 2>/dev/null || true
    fehler "Abgebrochen. Ein neuer Aufruf macht dort weiter"
}

# Die Login-Shell lädt die Einstellungen des Containers. Die Sperre hält, bis das Programm endet. Es läuft im Hintergrund,
# weil Bash einen Abbruch sonst erst danach bemerkt.
# shellcheck disable=SC2016
docker exec -i -e "LOHNANTEIL=$1" -e "LOHNANTEIL_BELEGE=${*:2}" "$CONTAINER" bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
    exec 9>>/tmp/lohnanteil.lauf && { flock -n 9 || { echo "LOHNANTEIL: Es läuft schon ein Aufruf" >&2; exit 75; }; } &&
    echo $$ > /tmp/lohnanteil.lauf &&
    exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < "$(dirname "$0")/lohnanteil.py" &
trap halte_an INT TERM HUP
wait $!
