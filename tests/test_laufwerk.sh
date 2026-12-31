#!/usr/bin/env bash
# Nimmt einem Wegwerf-Archiv den Datenordner weg: Dann darf nichts starten und nichts geschrieben werden.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18767}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

starte
archiv stop 2>/dev/null
mv "$DATEN" "$ARBEIT/weggenommen"
# Die Umwandlung von Tabellen kennt den Datenordner gar nicht und darf laufen. Alles, was ihn benutzt, darf nicht starten.
gesperrt=0
for c in $(docker ps -aq --filter "label=com.docker.compose.project=$PROJEKT"); do
    docker inspect -f '{{range .Mounts}}{{println .Source}}{{end}}' "$c" | grep -F "$DATEN/" >/dev/null || continue
    if docker start "$c" >/dev/null 2>&1; then schlecht "ohne Laufwerk startet kein Container mit Daten"; fi
    gesperrt=$((gesperrt + 1))
done
[ $gesperrt = 3 ] || schlecht "Paperless, Datenbank und Warteschlange liegen auf dem Laufwerk"
mkdir "$DATEN"
if docker compose -p "$PROJEKT" --env-file "$ARBEIT/konf" up -d >/dev/null 2>&1; then schlecht "ohne Laufwerk startet nichts"; fi
[ -z "$(ls -A "$DATEN")" ] || schlecht "ohne Laufwerk wird nichts geschrieben"
gut "ohne Laufwerk startet nichts und es wird nichts geschrieben"
rmdir "$DATEN"; mv "$ARBEIT/weggenommen" "$DATEN"

starte
gut "mit Laufwerk startet das Archiv wieder"
echo "Alle Prüfungen bestanden."
