#!/usr/bin/env bash
# Lässt den Start eines Wegwerf-Archivs absichtlich scheitern: Der Probelauf muss den Grund nennen, ohne Zugangswerte.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18771}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

# Ein fremder Container belegt den Port; aufraeumen() entfernt ihn auch bei einem Abbruch.
docker run -d --name "$PROJEKT-ziel" --network bridge -p "127.0.0.1:$PORT:80" --entrypoint sleep "$DB_IMAGE" 600 >/dev/null

if meldung=$( (starte) 2>&1 ); then schlecht "der Start hätte scheitern müssen"; fi
printf -- '--- Ausgabe des gescheiterten Starts ---\n%s\n--- Ende ---\n' "$meldung"
nennt() { grep -qE -- "$1" <<< "$meldung" || schlecht "die Ausgabe nennt $2"; }
nennt 'FEHLT Archiv startet' "den gescheiterten Schritt"
nennt 'port is already allocated' "die Ursache"
nennt 'webserver.*Status=' "den Zustand der Container"
for datei in "$DATEN"/geheimnisse/*; do
    if grep -qF -- "$(cat "$datei")" <<< "$meldung"; then schlecht "die Ausgabe enthält keine Zugangswerte"; fi
done
gut "ein gescheiterter Start nennt Grund und Zustand, ohne Zugangswerte"

docker rm -f "$PROJEKT-ziel" >/dev/null
starte > "$ARBEIT/still" 2>&1
[ ! -s "$ARBEIT/still" ] || schlecht "ein erfolgreicher Start bleibt still"
gut "ein erfolgreicher Start bleibt still"
