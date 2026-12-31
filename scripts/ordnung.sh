#!/usr/bin/env bash
# Richtet im laufenden Archiv Tags, Dokumenttypen, Felder und Ansichten für Haus und Steuer ein.
# Ergänzt nur Fehlendes, ein zweiter Aufruf ändert nichts.
# Aufruf, wenn nötig mit sudo: ordnung.sh einrichten
#   ARCHIV_CONTAINER  Name des Paperless-Containers, wenn er vom üblichen abweicht
set -euo pipefail

fehler() { echo "ORDNUNG: $*" >&2; exit 1; }
[ "$*" = einrichten ] || fehler "Aufruf: ordnung.sh einrichten"
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}

docker info >/dev/null 2>&1 || fehler "Kein Zugriff auf Docker, bitte mit sudo aufrufen"
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || fehler "Das Archiv läuft nicht ($CONTAINER)"

# Die Login-Shell lädt die Einstellungen des Containers.
# shellcheck disable=SC2016
docker exec -i "$CONTAINER" bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
    exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < <(cat "$(dirname "$0")/ansichten.py" "$(dirname "$0")/ordnung.py")
