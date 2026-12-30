#!/usr/bin/env bash
# Verbindet Claude mit einem Wegwerf-Archiv, wie es auf dem Mac geschieht, und spricht über den eingetragenen Server mit ihm.
# Der Mac ist ein Container ohne Internet; Schlüsselbund und Claude Code sind nachgestellt, Server und Archiv sind echt.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18773}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

UV=ghcr.io/astral-sh/uv:python3.14-trixie-slim@sha256:e77ac878fd4efce2e1def4c187ce5c96b81ad57ef7a744adb29e668650479e02
PAPERLESS=$(ARCHIV_DATEN=/x ARCHIV_URL=x docker compose config --format json | jq -r .services.webserver.image)
MAC=$ARBEIT/mac
PROGRAMM=/mac/.local/share/steuerarchiv-claude
DESKTOP="$MAC/Library/Application Support/Claude/claude_desktop_config.json"
export ARCHIV_CONTAINER=$PROJEKT-webserver-1
api() { local pfad=$1; shift; curl -sS --fail-with-body -K "$ARBEIT/anmeldung" "$@" "$ADRESSE/api/$pfad"; }
# Umgebung wie in einem Programm, in dem jemand anderes Umleitungen und Einstellungen hinterlassen hat.
auf_mac() {
    docker exec -i -e PATH=/mac/bin:/usr/local/bin:/usr/bin:/bin -e HTTP_PROXY=http://127.0.0.1:9 -e http_proxy=http://127.0.0.1:9 \
        -e ALL_PROXY=http://127.0.0.1:9 -e PAPERLESS_URL=http://127.0.0.1:9 -e PAPERLESS_MCP_READ_ONLY=false \
        -e PAPERLESS_MCP_TOOLSETS=all "$PROJEKT-mac" "$@"
}
verbinde() { auf_mac "$PROGRAMM/claude-mac.sh" verbinden "$1" <<< "$2" 2>&1; }
bund() { { cat "$MAC"/schluesselbund/* 2>/dev/null || :; } | sha256sum; }
# Alles, was ein Zugang auf dem Mac hinterlässt.
zustand() { bund; sha256sum "$DESKTOP"; cat "$MAC/claude-eintraege"; }
# Aufrufe zeilenweise als [Werkzeug, Angaben], die Antworten stehen danach in $ARBEIT/antwort.
mcp() { auf_mac python3 /projekt/tests/claude_innen.py "archiv-$1" > "$ARBEIT/antwort" || schlecht "Server archiv-$1 antwortet ($(tail -n 5 "$MAC/protokoll"))"; }
antwort() { jq -r "$1" "$ARBEIT/antwort"; }
geht() { [ "$(antwort ".antworten[$1].geht")" = true ] || schlecht "$2 ($(antwort ".antworten[$1].inhalt" | head -c 600))"; }
geht_nicht() { [ "$(antwort ".antworten[$1].geht")" = false ] || schlecht "$2 wird abgelehnt"; }
beleg() { api "documents/$1/" | jq -S 'del(.modified)'; }

# --- Aufbau ---
mkdir -p "$MAC/bin" "$MAC/schluesselbund" "$(dirname "$DESKTOP")"
echo '{"theme": "hell", "mcpServers": {"anderer": {"command": "/bin/true"}}}' > "$DESKTOP"
cat > "$MAC/bin/security" <<'ENDE'
#!/bin/bash
echo "security $*" >> "$HOME/befehlszeilen"
[ "$1:$(cat "$HOME/streik" 2>/dev/null)" != -i:security ] || exit 1
# Mit -i steht der Befehl wie beim echten Programm in der Eingabe.
if [ "$1" = -i ]; then read -r -a worte; set -- "${worte[@]}"; fi
befehl=$1 name='' wert=''
while [ $# -gt 0 ]; do
    case $1 in -s) name=$2 ;; -w) wert=${2:-} ;; esac
    shift
done
datei=$HOME/schluesselbund/$name
case $befehl in
    add-generic-password) printf '%s\n' "$wert" > "$datei" ;;
    find-generic-password) [ -f "$datei" ] && cat "$datei" ;;
    delete-generic-password) rm "$datei" ;;
esac
ENDE
# Hält fest, was andere Programme sehen und was im Schlüsselbund liegt, während das Archiv den Schlüssel noch prüft.
cat > "$MAC/bin/curl" <<'ENDE'
#!/bin/bash
echo "curl $*" >> "$HOME/befehlszeilen"
cat "$HOME"/schluesselbund/* 2>/dev/null | sha256sum >> "$HOME/bund-beim-pruefen"
exec /usr/bin/curl "$@"
ENDE
cat > "$MAC/bin/claude" <<'ENDE'
#!/bin/bash
# Wie Claude Code 2.1: Ein vorhandener Eintrag wird nicht überschrieben, sondern abgelehnt.
[ "$2:$(cat "$HOME/streik" 2>/dev/null)" != add:claude ] || { echo "Invalid configuration" >&2; exit 1; }
liste=$HOME/claude-eintraege
case "$1 $2 $3 $4" in
    "mcp add --scope user")
        ! grep -q "^$5 " "$liste" || { echo "MCP server $5 already exists in user config" >&2; exit 1; }
        shift 4; echo "$*" >> "$liste" ;;
    "mcp remove --scope user") grep -q "^$5 " "$liste" && sed -i "/^$5 /d" "$liste" ;;
    *) exit 1 ;;
esac
ENDE
touch "$MAC/claude-eintraege"
chmod +x "$MAC"/bin/*

# Dieser Container hat Internet, aber keinen Weg zum Archiv. Sein eigenes Python 3.14 und die Voreinstellungen für uv darf das Skript nicht nehmen.
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/mac -e UV_PYTHON_PREFERENCE=only-system -e UV_DEFAULT_INDEX=http://127.0.0.1:9 \
    -v "$MAC:/mac" -v "$PWD:/projekt:ro" --entrypoint /projekt/scripts/claude-mac.sh "$UV" einrichten http://127.0.0.1:8000 >/dev/null ||
    schlecht "Einrichten auf dem Mac"
grep -q '^home = /mac/.local/share/uv/python/' "$MAC/${PROGRAMM#/mac/}/programm/pyvenv.cfg" || schlecht "das Python kommt von uv"
gut "der Server ist in der festen Fassung mit Prüfsummen und eigenem Python installiert"

starte
lege_konto_an
scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"
mkdir "$ARBEIT/belege"
im_archiv() { archiv exec -T webserver bash -lc "cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 - $1" < tests/belege.py; }
im_archiv erzeugen | tar -x -C "$ARBEIT/belege"
scripts/importieren.sh "$ARBEIT/belege" >/dev/null || schlecht "Belege einlesen"
im_archiv einordnen || schlecht "Belege einordnen"
finde Dachrinne || schlecht "Beleg ist auffindbar"
D=$(frage Dachrinne | jq '.results[0].id')
scripts/konten.sh einrichten >/dev/null || schlecht "Konten einrichten"
for konto in lesen pflegen; do scripts/konten.sh schluessel "$konto" "$ARBEIT/$konto" >/dev/null || schlecht "Schlüssel für $konto"; done
LESEN=$(cat "$ARBEIT/lesen") PFLEGEN=$(cat "$ARBEIT/pflegen")
api token/ -X POST --data-urlencode username=test --data-urlencode "password=$KENNWORT" | jq -r .token > "$ARBEIT/verwalter"

docker run -d --name "$PROJEKT-mac" --network "container:$PROJEKT-webserver-1" --user "$(id -u):$(id -g)" -e HOME=/mac \
    -v "$MAC:/mac" -v "$PWD:/projekt:ro" --entrypoint sleep "$PAPERLESS" infinity >/dev/null

# --- Verbinden: Der falsche Schlüssel gäbe Claude mehr Rechte als gedacht ---
weist_ab() {
    local ausgabe
    zustand > "$ARBEIT/zustand"
    if ausgabe=$(verbinde "$2" "$3"); then schlecht "$1 wird abgewiesen"; fi
    [[ "$ausgabe" == *"$4"*"Es wurde nichts geändert."* ]] || schlecht "$1: Meldung ($ausgabe)"
    zustand | diff "$ARBEIT/zustand" - >&2 || schlecht "$1 ändert nichts"
}
weist_ab "der Schlüssel für pflegen unter lesen" lesen "$PFLEGEN" "gehört nicht zum Konto „lesen“"
weist_ab "der Schlüssel für lesen unter pflegen" pflegen "$LESEN" "gehört nicht zum Konto „pflegen“"
for konto in lesen pflegen; do
    weist_ab "der Schlüssel eines Verwalters unter $konto" "$konto" "$(cat "$ARBEIT/verwalter")" "zu keinem der beiden Konten"
    weist_ab "ein unbekannter Schlüssel unter $konto" "$konto" "$(printf '0%.0s' {1..40})" "kennt diesen Schlüssel nicht"
    weist_ab "ein Tippfehler unter $konto" "$konto" "abc" "kein Zugangsschlüssel"
done
gut "vertauschte, fremde und unbekannte Schlüssel werden abgewiesen und hinterlassen nichts"

for konto in lesen pflegen; do
    vorher=$(bund)
    rm "$MAC/bund-beim-pruefen"
    ausgabe=$(verbinde "$konto" "$(cat "$ARBEIT/$konto")") || schlecht "Verbinden mit $konto ($ausgabe)"
    [[ "$ausgabe" == *"Verbunden: archiv-$konto in Claude Desktop und Claude Code."* ]] || schlecht "Meldung zu $konto ($ausgabe)"
    [ "$(sort -u "$MAC/bund-beim-pruefen")" = "$vorher" ] || schlecht "der Schlüssel für $konto wird erst nach der Prüfung abgelegt"
    [ "$(cat "$MAC/schluesselbund/steuerarchiv-$konto")" = "$(cat "$ARBEIT/$konto")" ] || schlecht "der Schlüssel für $konto liegt im Schlüsselbund"
    grep -qx -- "archiv-$konto -- $PROGRAMM/claude-mac.sh starten $konto" "$MAC/claude-eintraege" ||
        schlecht "Eintrag archiv-$konto in Claude Code"
done
[ "$(jq -r '.theme, (.mcpServers | keys | join(","))' "$DESKTOP" | paste -sd' ')" = "hell anderer,archiv-lesen,archiv-pflegen" ] ||
    schlecht "Einstellungen von Claude Desktop ($(cat "$DESKTOP"))"
gut "beide Zugänge sind nach bestandener Prüfung eingetragen, andere Einstellungen von Claude Desktop bleiben"

# --- Erneut verbinden: Ein guter Zugang darf dabei nicht kaputtgehen ---
# Ein anderer Schlüssel desselben Kontos ist hier nicht zu haben, deshalb liegt vorher ein veralteter im Schlüsselbund.
printf 'f%.0s' {1..40} > "$MAC/schluesselbund/steuerarchiv-lesen"
zustand > "$ARBEIT/zustand"
for fall in "claude:Claude Code nimmt den Eintrag nicht an" "security:Der Schlüsselbund hat den Schlüssel nicht gespeichert"; do
    echo "${fall%%:*}" > "$MAC/streik"
    if ausgabe=$(verbinde lesen "$LESEN"); then schlecht "Verbinden scheitert, wenn ${fall%%:*} streikt"; fi
    [[ "$ausgabe" == *"${fall#*:}"*"ein bisheriger Zugang bleibt unverändert"* ]] || schlecht "Meldung, wenn ${fall%%:*} streikt ($ausgabe)"
    zustand | diff "$ARBEIT/zustand" - >&2 || schlecht "der bisherige Zugang bleibt, wenn ${fall%%:*} streikt"
done
rm "$MAC/streik"
ausgabe=$(verbinde lesen "$LESEN") || schlecht "Verbinden gelingt trotz vorhandener Einträge ($ausgabe)"
[ "$(cat "$MAC/schluesselbund/steuerarchiv-lesen")" = "$LESEN" ] || schlecht "der neue Schlüssel ersetzt den alten"
weist_ab "ein vertauschter Schlüssel bei bestehendem Zugang" lesen "$PFLEGEN" "gehört nicht zum Konto „lesen“"
cp "$MAC/${PROGRAMM#/mac/}/adresse" "$ARBEIT/adresse"
echo http://127.0.0.1:9 > "$MAC/${PROGRAMM#/mac/}/adresse"
weist_ab "ein unerreichbares Archiv" lesen "$LESEN" "ist nicht erreichbar"
cp "$ARBEIT/adresse" "$MAC/${PROGRAMM#/mac/}/adresse"
cp "$DESKTOP" "$ARBEIT/desktop"
echo '{"theme": ' > "$DESKTOP"
weist_ab "eine beschädigte Datei von Claude Desktop" lesen "$LESEN" "ist beschädigt"
cp "$ARBEIT/desktop" "$DESKTOP"
# Wegen eines eigenen Arbeitsablaufs lehnt das Archiv auch „pflegen“ ab. Der Schlüssel darf dann nicht als „lesen“ durchgehen.
ablauf=$(api workflows/ --json '{"name":"Aufräumen","order":9,"enabled":true,"triggers":[{"type":3}],"actions":[{"type":6}]}' | jq .id)
weist_ab "der Schlüssel für pflegen unter lesen trotz Arbeitsablauf" lesen "$PFLEGEN" "gehört nicht zum Konto „lesen“"
weist_ab "pflegen während eines eigenen Arbeitsablaufs" pflegen "$PFLEGEN" "wegen eines eigenen Arbeitsablaufs"
api "workflows/$ablauf/" -X PATCH --json '{"enabled":false}' >/dev/null
mv "$MAC/Library" "$ARBEIT/library"
ausgabe=$(verbinde lesen "$LESEN") || schlecht "Verbinden nur mit Claude Code ($ausgabe)"
[[ "$ausgabe" == *"archiv-lesen in Claude Code."* ]] || schlecht "Meldung nur mit Claude Code ($ausgabe)"
mv "$MAC/bin/claude" "$ARBEIT/claude"
if ausgabe=$(verbinde lesen "$LESEN"); then schlecht "ohne Claude wird nichts verbunden"; fi
[[ "$ausgabe" == *"Weder Claude Desktop noch Claude Code"* ]] || schlecht "Meldung ohne Claude ($ausgabe)"
mv "$ARBEIT/claude" "$MAC/bin/claude"
mv "$ARBEIT/library" "$MAC/Library"
gut "scheitert erneutes Verbinden, bleibt der bisherige Zugang, und die Meldung nennt den Grund"

# --- Lesen ---
beleg "$D" > "$ARBEIT/vorher"
aendern="[\"update_document\",{\"document_id\":$D,\"tags_add\":[\"für Steuerberater\"]}]"
mcp lesen <<ENDE
["search_documents",{"query":"Dachrinne"}]
["get_document",{"document_id":$D}]
["get_document_content",{"document_id":$D}]
["search_documents",{"tags_all":["Steuer"],"custom_field_query":["AND",[["Steuerjahr","exact",2025],["Steuerkategorie","exact","Spenden"]]]}]
["list_taxonomy",{"kind":"custom_field"}]
["get_instance_overview",{}]
["get_document_pages",{"document_id":$D}]
["download_document",{"document_id":$D}]
$aendern
ENDE
WERKZEUGE=download_document,get_document,get_document_content,get_document_pages,get_document_thumbnail,get_instance_overview,list_taxonomy,search_documents
[ "$(antwort '.werkzeuge | join(",")')" = "$WERKZEUGE" ] || schlecht "Werkzeuge von lesen ($(antwort '.werkzeuge | join(",")'))"
for paar in "0 Suchen" "1 Angaben lesen" "2 Text lesen" "3 nach Feldern suchen" "4 Felder auflisten" "5 Überblick" "6 Seiten ansehen" "7 Herunterladen"; do
    geht "${paar%% *}" "${paar#* }"
done
[[ "$(antwort '.antworten[0].inhalt')" == *"Dachreparatur"* ]] || schlecht "die Suche nennt den Beleg"
[[ "$(antwort '.antworten[1].inhalt')" == *"1190.00"* ]] || schlecht "die Angaben nennen den Betrag"
[[ "$(antwort '.antworten[2].inhalt')" == *"Arbeitskosten 714,00 EUR"* ]] || schlecht "der Text ist lesbar"
[[ "$(antwort '.antworten[3].inhalt')" == *"Spendenbescheinigung"* ]] || schlecht "die Suche nach Feldern findet die Spende"
geht_nicht 8 "Ändern über lesen"
beleg "$D" | diff "$ARBEIT/vorher" - >&2 || schlecht "über lesen ändert sich nichts"
gut "lesen: Suchen, Beleg lesen und Angaben abfragen gelingt, Ändern wird nicht angeboten und scheitert"

# Der Schalter im Server ist nur Komfort, die Grenze zieht das Archiv.
cp "$ARBEIT/lesen" "$MAC/schluesselbund/steuerarchiv-pflegen"
mcp pflegen <<< "$aendern"
geht_nicht 0 "Ändern mit dem Schlüssel für lesen"
beleg "$D" | diff "$ARBEIT/vorher" - >&2 || schlecht "mit dem Schlüssel für lesen ändert sich nichts"
cp "$ARBEIT/pflegen" "$MAC/schluesselbund/steuerarchiv-pflegen"
gut "mit dem Schlüssel für lesen lehnt das Archiv jede Änderung ab, auch ohne Nur-Lesen-Schalter"

# --- Pflegen ---
mcp pflegen <<ENDE
["update_document",{"document_id":$D,"tags_add":["für Steuerberater"],"tags_remove":["Haus"],"custom_fields":{"Betrag":"EUR1200.00","Steuerkategorie":"Sonstiges oder unklar"}}]
["update_document",{"document_id":$D,"title":"Anderer Titel"}]
["update_document",{"document_id":$D,"tags_add":["Neuer Tag"],"create_missing_tags":true}]
["delete_document",{"document_id":$D}]
ENDE
[ "$(antwort '.werkzeuge | join(",")')" = "$WERKZEUGE,update_document" ] || schlecht "Werkzeuge von pflegen ($(antwort '.werkzeuge | join(",")'))"
geht 0 "Tag und Felder ändern"
geht_nicht 1 "Titel ändern"
geht_nicht 2 "Tag anlegen"
geht_nicht 3 "Löschen"
api 'tags/?page_size=100' > "$ARBEIT/tags"
api 'custom_fields/?page_size=100' > "$ARBEIT/felder"
# Dieselbe Änderung am alten Stand, der Rest muss genau gleich bleiben.
soll=$(jq -S --slurpfile tags "$ARBEIT/tags" --slurpfile felder "$ARBEIT/felder" '
    def tag($n): $tags[0].results[] | select(.name == $n) | .id;
    def feld($n): $felder[0].results[] | select(.name == $n);
    (feld("Steuerkategorie").extra_data.select_options[] | select(.label == "Sonstiges oder unklar") | .id) as $fach
    | .tags = ((.tags - [tag("Haus")]) + [tag("für Steuerberater")] | sort)
    | .custom_fields |= (map(if .field == feld("Betrag").id then .value = "EUR1200.00"
        elif .field == feld("Steuerkategorie").id then .value = $fach else . end) | sort_by(.field))' "$ARBEIT/vorher")
diff <(echo "$soll") <(beleg "$D" | jq -S '.tags |= sort | .custom_fields |= sort_by(.field)') >&2 || schlecht "nur Tag und Felder haben sich geändert"
gut "pflegen: Tags und Felder ändern gelingt, alles Übrige bleibt, Titel, neue Tags und Löschen scheitern"

# --- Zugangsschlüssel ---
for wert in "$LESEN" "$PFLEGEN"; do
    funde=$(grep -rlF --exclude-dir=schluesselbund -- "$wert" "$MAC" || :)
    [ -z "$funde" ] || schlecht "der Schlüssel steht nur im Schlüsselbund (gefunden in: $funde)"
done
for zeile in "curl .*/api/profile/" "security -i"; do
    grep -q "^$zeile" "$MAC/befehlszeilen" || schlecht "die Befehlszeilen beim Verbinden liegen vor ($zeile)"
done
grep -aq "mcp_server_paperless" "$MAC/prozesse" || schlecht "der Server ist unter den laufenden Programmen zu sehen"
grep -q search_documents "$MAC/protokoll" || schlecht "das Protokoll des Servers liegt vor"
grep -qiE "Dachrinne|Dachreparatur|1190" "$MAC/protokoll" && schlecht "im Protokoll steht nichts aus Belegen und Suchen"
gut "der Schlüssel steht in keiner Datei, keinem Protokoll und keiner Befehlszeile, im Protokoll nichts aus Belegen"

for konto in lesen pflegen; do auf_mac /projekt/scripts/claude-mac.sh trennen "$konto" >/dev/null || schlecht "Trennen von $konto"; done
[ -z "$(ls "$MAC/schluesselbund")" ] && jq -e '. == {theme: "hell", mcpServers: {anderer: {command: "/bin/true"}}}' "$DESKTOP" >/dev/null &&
    [ ! -s "$MAC/claude-eintraege" ] || schlecht "Trennen räumt auf"
gut "Trennen entfernt Schlüssel und Einträge, anderes bleibt"
echo "Alle Prüfungen bestanden."
