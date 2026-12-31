#!/usr/bin/env bash
# Prüft die Bankverbindung im echten Container: Läuft sie abgeschottet, und kommt niemand sonst heran? Der Anbieter ist nachgebaut.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18775}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export COMPOSE_FILE=compose.yaml:compose.bank.yaml
BANKPORT=$((PORT + 1))
cat >> "$KONF" <<EOF
ARCHIV_ZEITZONE=Europe/Berlin
ARCHIV_BANK_URL=https://archiv.example/bank
ARCHIV_BANK_PORT=$BANKPORT
ARCHIV_BANK_APP=11111111-2222-3333-4444-555555555555
ARCHIV_BANK_NAME=Musterbank
ARCHIV_BANK_LAND=DE
EOF
(umask 077; mkdir -p "$DATEN/bank"; openssl genrsa -out "$DATEN/geheimnisse/bank" 2048 2>/dev/null)
openssl rsa -in "$DATEN/geheimnisse/bank" -pubout -out "$ARBEIT/oeffentlich" 2>/dev/null
archiv build --quiet bank >/dev/null || schlecht "Abbild bauen"

archiv run --rm -T --no-deps -v "$PWD/tests:/tests:ro" -v "$ARBEIT/oeffentlich:/oeffentlich:ro" --entrypoint python bank /tests/bank_innen.py ||
    schlecht "der Durchlauf im Container"

# --- Die Seite, wie der Webserver davor sie holt ---
archiv up -d --no-build --no-deps --wait --wait-timeout 60 bank 2>"$ARBEIT/start" || { nenne_startgrund; schlecht "die Bankverbindung startet"; }
hole() { curl -sS --max-time 20 -H "Host: $1" "http://127.0.0.1:$BANKPORT/bank/"; }
seite=$(hole archiv.example)
[[ "$seite" == *"Verbunden bis"*"<dd>7</dd>"* ]] || schlecht "die Seite zeigt den Stand"
[[ "$(hole fremd.example)" != *"Verbunden bis"* ]] || schlecht "unter fremdem Namen zeigt sie nichts"
gut "die Seite zeigt den Stand, nur unter ihrem eigenen Namen"

# --- Netz und Geheimnis ---
[ "$(docker port "$PROJEKT-bank-1")" = "8000/tcp -> 127.0.0.1:$BANKPORT" ] || schlecht "nur der Server selbst erreicht die Seite"
docker inspect "$PROJEKT-bank-1" > "$ARBEIT/beschreibung"
[ "$(jq -c '.[0].NetworkSettings.Networks | keys' "$ARBEIT/beschreibung")" = "[\"${PROJEKT}_bank-aussen\"]" ] || schlecht "sie hängt nicht am Netz des Archivs"
[ "$(jq -r '.[0].HostConfig | "\(.LogConfig.Type) \(.ReadonlyRootfs)"' "$ARBEIT/beschreibung")" = "none true" ] || schlecht "kein Protokoll auf der Systemplatte"
[ "$(jq -c '.[0] | [.Config.User, .HostConfig.CapDrop, .HostConfig.CapAdd, .HostConfig.SecurityOpt, .HostConfig.Memory, .HostConfig.MemorySwap]' "$ARBEIT/beschreibung")" = \
    "[\"$(id -u):$(id -g)\",[\"ALL\"],null,[\"no-new-privileges:true\"],268435456,268435456]" ] || schlecht "sie läuft ohne Rechte und mit begrenztem Speicher"
docker image inspect "$PROJEKT-bank" >> "$ARBEIT/beschreibung"
! grep -qF "$(sed -n 2p "$DATEN/geheimnisse/bank")" "$ARBEIT/beschreibung" || schlecht "Docker kennt den Schlüssel nicht"
gut "ohne Rechte, kein Weg zum Archiv, kein Protokoll, der Schlüssel steht nur auf dem verschlüsselten Laufwerk"
echo "Alle Prüfungen bestanden."
