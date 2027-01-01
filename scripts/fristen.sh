#!/usr/bin/env bash
# Nimmt an Belegen, die schon im Archiv liegen, Zahlungsziele aus dem Feld „Frist“, ohne Claude. Der Tag steht danach als
# Notiz am Beleg. Geprüftes, von Hand Eingetragenes und alles, was kein eindeutiges Zahlungsziel ist, bleibt.
# Gibt nur Belegnummern und Tage aus, nie Namen. Aufruf, wenn nötig mit sudo:
#   fristen.sh zeigen      nennt, was sich ändern würde, und ändert nichts
#   fristen.sh entfernen   nimmt die Zahlungsziele heraus; vorher sichern
# Dahinter dürfen Belegnummern stehen: Belege, die du selbst angesehen hast und deren Frist ein Zahlungsziel ist, auch wenn
# der Lauf das nicht erkennt. Geprüftes und von Hand Eingetragenes bleibt auch dann.
#   ARCHIV_CONTAINER  Name des Paperless-Containers, wenn er vom üblichen abweicht
set -euo pipefail

fehler() { echo "FRISTEN: $*" >&2; exit 1; }
AUFRUF="Aufruf: fristen.sh zeigen | entfernen [Belegnummer …]"
case "${1:-}" in zeigen|entfernen) ;; *) fehler "$AUFRUF" ;; esac
for nummer in "${@:2}"; do [[ $nummer =~ ^[0-9]+$ ]] || fehler "$AUFRUF"; done
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}

docker info >/dev/null 2>&1 || fehler "Kein Zugriff auf Docker, bitte mit sudo aufrufen"
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || fehler "Das Archiv läuft nicht ($CONTAINER)"

# Die Login-Shell lädt die Einstellungen des Containers.
# shellcheck disable=SC2016
docker exec -i -e "FRISTEN=$1" -e "FRISTEN_BELEGE=${*:2}" "$CONTAINER" bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
    exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < "$(dirname "$0")/fristen.py"
