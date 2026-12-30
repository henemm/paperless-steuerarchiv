#!/usr/bin/env bash
# Erprobt die Anmeldung, über die Claude das Archiv erreicht: wer hineinkommt, wer nicht und wie man den Zugang entzieht.
# GitHub und die MCP-Server sind nachgestellt, die Container haben kein Internet. Das Archiv kommt hier nicht vor.
set -euo pipefail
cd "$(dirname "$0")/.."

ARBEIT=$(mktemp -d)
NAME=verbindungstest$$
schlecht() { echo "FEHLT $*" >&2; exit 1; }
# shellcheck disable=SC2317
aufraeumen() {
    local status=$?
    trap - EXIT
    docker rm -f "$NAME-anmeldung" "$NAME-gegenstelle" >/dev/null 2>&1 || :
    docker network rm "$NAME" >/dev/null 2>&1 || :
    docker image rm "$NAME" >/dev/null 2>&1 || :
    rm -rf "$ARBEIT"
    exit "$status"
}
trap aufraeumen EXIT

docker build -q -t "$NAME" claude >/dev/null || schlecht "Abbild bauen"
docker network create --internal "$NAME" >/dev/null
mkdir "$ARBEIT/geheimnisse" "$ARBEIT/speicher" "$ARBEIT/ausgabe"
echo github-geheimnis > "$ARBEIT/geheimnisse/github"
echo anmelde-geheimnis > "$ARBEIT/geheimnisse/anmeldung"
for zugang in lesen pflegen; do echo "interner-schluessel-$zugang" > "$ARBEIT/geheimnisse/intern-$zugang"; done

# Umleitungen, wie Docker sie aus seinen eigenen Einstellungen weiterreicht, darf der Dienst nicht beachten.
docker run -d --name "$NAME-anmeldung" --network "$NAME" --network-alias anmeldung --user "$(id -u):$(id -g)" \
    --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \
    -v "$ARBEIT/geheimnisse:/run/secrets:ro" -v "$ARBEIT/speicher:/anmeldung" \
    -e http_proxy=http://127.0.0.1:9 -e HTTPS_PROXY=http://127.0.0.1:9 -e ALL_PROXY=http://127.0.0.1:9 \
    -e ANMELDUNG_ADRESSE=https://archiv.example/mein-archiv -e ANMELDUNG_ERLAUBT=4711 -e ANMELDUNG_GITHUB_APP=Iv1.probe \
    -e ANMELDUNG_GITHUB=http://github:9000 -e ANMELDUNG_GITHUB_API=http://github:9000 "$NAME" anmeldung >/dev/null
docker run --rm --name "$NAME-gegenstelle" --network "$NAME" --network-alias github --network-alias mcp-lesen --network-alias mcp-pflegen \
    --user "$(id -u):$(id -g)" -v "$PWD/tests:/tests:ro" -v "$ARBEIT/ausgabe:/ausgabe" --entrypoint python "$NAME" /tests/verbindung_innen.py ||
    { docker logs --tail 40 "$NAME-anmeldung" >&2; schlecht "Anmeldung"; }

docker logs "$NAME-anmeldung" > "$ARBEIT/protokoll" 2>&1
printf '%s\n' github-geheimnis anmelde-geheimnis interner-schluessel-lesen interner-schluessel-pflegen >> "$ARBEIT/ausgabe/geheim"
grep -vx -- - "$ARBEIT/ausgabe/geheim" > "$ARBEIT/muster"
! grep -rqF -f "$ARBEIT/muster" "$ARBEIT/protokoll" "$ARBEIT/speicher" || schlecht "Geheimnisse stehen weder im Protokoll noch lesbar im Speicher"
[ -n "$(find "$ARBEIT/speicher" -type f -print -quit)" ] || schlecht "die Anmeldungen überstehen einen Neustart"
echo "ok   Protokoll und Speicher enthalten kein Geheimnis im Klartext"
# Registrieren kann sich jeder. Was dabei liegen bleibt, muss von selbst verschwinden.
[ -n "$(find "$ARBEIT/speicher" -path '*/S_mcp_oauth_proxy_clients-*/*.json' -print -quit)" ] || schlecht "die Registrierungen liegen im Speicher"
ewig=$(find "$ARBEIT/speicher" -path '*/S_mcp_*/*.json' -exec grep -L '"expires_at": *"' {} +) || :
[ -z "$ewig" ] || schlecht "alles Gespeicherte hat ein Ablaufdatum ($ewig)"
echo "ok   Registrierungen und Anmeldungen verschwinden von selbst"
echo "Alle Prüfungen bestanden."
