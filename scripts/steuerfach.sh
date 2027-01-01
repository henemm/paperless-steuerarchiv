#!/usr/bin/env bash
# Trägt an Belegen, die schon im Archiv liegen, die Steuerkategorie nach festen Regeln und Zuordnungsliste nach, ohne
# Claude. Dazu kommen das Schlagwort „Steuer“ und ein leeres Steuerjahr. Geprüftes und von Hand Geändertes bleibt.
# Gibt nur Belegnummern aus, nie Namen. Aufruf, wenn nötig mit sudo:
#   steuerfach.sh zeigen      nennt, was sich ändern würde, und ändert nichts
#   steuerfach.sh eintragen   trägt es ein; vorher sichern
#   ARCHIV_CONTAINER  Name des Paperless-Containers, wenn er vom üblichen abweicht
set -euo pipefail

fehler() { echo "STEUERFACH: $*" >&2; exit 1; }
case "$*" in zeigen|eintragen) ;; *) fehler "Aufruf: steuerfach.sh zeigen | eintragen" ;; esac
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}

docker info >/dev/null 2>&1 || fehler "Kein Zugriff auf Docker, bitte mit sudo aufrufen"
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || fehler "Das Archiv läuft nicht ($CONTAINER)"

# Die Login-Shell lädt die Einstellungen des Containers.
# shellcheck disable=SC2016
docker exec -i -e "STEUERFACH=$1" "$CONTAINER" bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
    exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < "$(dirname "$0")/steuerfach.py"
