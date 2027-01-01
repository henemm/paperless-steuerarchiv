#!/usr/bin/env bash
# Prüft den Vermittler zwischen Archiv und Claude im echten Container. Statt claude antwortet ein Ersatzprogramm.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18774}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export COMPOSE_FILE=compose.yaml:compose.vermittler.yaml:$ARBEIT/zusatz.yaml
frage() { archiv run --rm -T --no-deps frager python "/tests/vermittler_innen.py" "$1" || schlecht "$2"; }
erreicht() { archiv exec -T vermittler python -c 'import socket, sys; socket.create_connection((sys.argv[1], int(sys.argv[2])), 4)' "$1" "$2" 2>/dev/null; }

(umask 077; echo schluessel-der-probe > "$DATEN/geheimnisse/ki")
cat > "$ARBEIT/zusatz.yaml" <<YAML
services:
  vermittler:
    environment:
      VERMITTLER_ZEITGRENZE: 3
      ANTHROPIC_API_KEY: darf-nicht-ankommen
    volumes: ["$PWD/tests/claude_ersatz.py:/ersatz/claude:ro"]
  frager:
    image: $PROJEKT-vermittler
    user: "$(id -u):$(id -g)"
    entrypoint: []
    networks: [ki]
    volumes: ["$PWD/tests:/tests:ro"]
YAML
archiv build --quiet vermittler >/dev/null || schlecht "Abbild bauen"

# --- Das echte Programm ---
# Unter denselben Einschränkungen wie im Betrieb, der Schlüssel ist erfunden.
ausgabe=$(archiv run --rm -T --no-deps --entrypoint claude vermittler --version) || schlecht "das echte Programm startet"
[[ "$ausgabe" == *"Claude Code"* ]] || schlecht "das echte Programm nennt seine Version ($ausgabe)"
gut "das echte Programm startet im abgeschotteten Container"

# Ab hier das Ersatzprogramm.
sed -i 's|^      VERMITTLER_ZEITGRENZE.*|&\n      VERMITTLER_PROGRAMM: /ersatz/claude|' "$ARBEIT/zusatz.yaml"
archiv up -d --no-build --no-deps --wait --wait-timeout 60 vermittler 2>"$ARBEIT/start" || { nenne_startgrund; schlecht "der Vermittler startet"; }

frage antworten "Antworten"
gut "eine Anfrage wie von Paperless kommt als Werkzeugaufruf zurück, ohne Werkzeuge, Ablage und fremde Schlüssel"
frage ablehnen "Ablehnen"
gut "was der Vermittler nicht kann, lehnt er ab"
frage stoerungen "Störungen"
gut "Störungen und unbrauchbare Antworten sind unterscheidbar"

# --- Verbrauchsprotokoll ---
PROTOKOLL=$DATEN/verbrauch/anfragen.jsonl
[ -s "$PROTOKOLL" ] || schlecht "das Protokoll liegt im Datenordner, trotz schreibgeschütztem Container"
[ "$(head -n 1 "$PROTOKOLL" | jq -c '[.modell, .zweck, .ein, .cache, .aus, .gelungen]')" = '["haiku","Vorschläge",7,0,5,true]' ] ||
    schlecht "die erste Zeile nennt die Werte von claude"
head -n 1 "$PROTOKOLL" | jq -e '.zeit | test("[+]0[12]:00$")' >/dev/null || schlecht "die Zeit gilt für den Ort des Archivs"
! grep -qE 'Geheimer|Größe|schluessel-der-probe' "$PROTOKOLL" || schlecht "kein Inhalt im Protokoll"
vorher=$(wc -l < "$PROTOKOLL")
archiv up -d --no-build --no-deps --force-recreate --wait --wait-timeout 60 vermittler 2>"$ARBEIT/start" || { nenne_startgrund; schlecht "neu anlegen"; }
frage antworten "Antworten nach dem Neuanlegen"
[ "$(wc -l < "$PROTOKOLL")" = $((vorher + 3)) ] || schlecht "nach dem Neuanlegen fehlt nichts und jede Anfrage steht einmal da"
scripts/verbrauch.py "$DATEN" | grep -q Vorschläge || schlecht "der Befehl fasst zusammen"
gut "je Anfrage eine Zeile ohne Inhalte, sie übersteht das Neuanlegen des Containers"

# --- Netz und Geheimnis ---
[ -z "$(docker port "$PROJEKT-vermittler-1")" ] || schlecht "auf dem Server ist kein Port offen"
[ "$(docker network inspect "${PROJEKT}_ki" | jq '.[0].Internal')" = true ] || schlecht "das Netz zum Archiv führt nirgends hin"
erreicht 1.1.1.1 443 || schlecht "der Vermittler erreicht das Internet"
if archiv run --rm -T --no-deps frager python -c 'import socket; socket.create_connection(("1.1.1.1", 443), 4)' 2>/dev/null; then
    schlecht "über das Netz zum Vermittler kommt niemand ins Internet"
fi
docker inspect "$PROJEKT-vermittler-1" > "$ARBEIT/beschreibung"
docker image inspect "$PROJEKT-vermittler" >> "$ARBEIT/beschreibung"
! grep -qF schluessel-der-probe "$ARBEIT/beschreibung" || schlecht "Docker kennt den Schlüssel nicht"
[ "$(jq -s '.[0][0].HostConfig.LogConfig.Type' "$ARBEIT/beschreibung")" = '"none"' ] || schlecht "kein Protokoll auf der Systemplatte"
gut "nur das Archiv erreicht den Vermittler, der Schlüssel steht nur auf dem verschlüsselten Laufwerk"
echo "Alle Prüfungen bestanden."
