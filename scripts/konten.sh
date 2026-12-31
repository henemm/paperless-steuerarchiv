#!/usr/bin/env bash
# Konten im Archiv: zwei für Claude, „lesen“ und „pflegen“ (Tags und Felder ändern), und die Alltagskonten für Menschen.
# Aufruf, wenn nötig mit sudo:
#   konten.sh einrichten                               Konten und Rechte anlegen oder ergänzen, beliebig oft
#   konten.sh schluessel lesen|pflegen <neue Datei>    neuen Zugangsschlüssel in diese Datei schreiben, der alte gilt nicht mehr
#   konten.sh widerrufen lesen|pflegen                 Zugangsschlüssel ungültig machen
#   konten.sh alltag <Name>                            je Person ein Konto ohne Verwalterrechte; alle sehen und ändern dasselbe
#   ARCHIV_CONTAINER  Name des Paperless-Containers, wenn er vom üblichen abweicht
set -euo pipefail

fehler() { echo "KONTEN: $*" >&2; exit 1; }
BEFEHL=${1:-} KONTO='' datei=${3:-}
case "$BEFEHL:$#:${2:-}" in
    einrichten:1:) ;;
    alltag:2:?*) KONTO=$2 ;;
    schluessel:3:lesen|schluessel:3:pflegen|widerrufen:2:lesen|widerrufen:2:pflegen) KONTO=claude-$2 ;;
    *) fehler "Aufruf: konten.sh einrichten | alltag <Name> | schluessel lesen|pflegen <neue Datei> | widerrufen lesen|pflegen" ;;
esac
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}

docker info >/dev/null 2>&1 || fehler "Kein Zugriff auf Docker, bitte mit sudo aufrufen"
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || fehler "Das Archiv läuft nicht ($CONTAINER)"

in_paperless() {
    # Die Login-Shell lädt die Einstellungen des Containers.
    # shellcheck disable=SC2016
    docker exec -i -e BEFEHL="$BEFEHL" -e KONTO="$KONTO" "$CONTAINER" bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
        exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < <(cat "$(dirname "$0")/ansichten.py" "$(dirname "$0")/konten.py")
}
if [ "$BEFEHL" != schluessel ]; then in_paperless; exit; fi

# Der Wert geht nur in die Datei, nie auf den Bildschirm: Dort läse ihn jedes Protokoll mit.
# Zuerst die leere Datei: Lässt sie sich nicht anlegen, gilt der alte Schlüssel weiter.
(umask 077; set -C; : > "$datei") 2>/dev/null || fehler "$datei gibt es schon oder lässt sich nicht anlegen"
wert=$(in_paperless) && [[ "$wert" =~ ^[0-9a-f]{40}$ ]] || { rm -f "$datei"; fehler "Es ließ sich kein Schlüssel erzeugen"; }
printf '%s\n' "$wert" > "$datei"
[ -z "${SUDO_UID:-}" ] || chown "$SUDO_UID:${SUDO_GID:-}" "$datei"
echo "Der Schlüssel für $KONTO steht in $datei. Nach dem Übertragen löschen."
