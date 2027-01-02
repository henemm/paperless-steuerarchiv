#!/usr/bin/env bash
# Verbindet Claude mit einem Wegwerf-Archiv: Anmeldung, MCP-Server und Archiv sind echt, nur GitHub ist nachgestellt.
# Wer sich anmelden darf, prüft test_verbindung.sh; hier geht es um das, was danach mit den Belegen möglich ist.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18773}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export ARCHIV_CONTAINER=$PROJEKT-webserver-1 CLAUDE_PORT=$((PORT + 1000))
TEILE=(mcp-lesen mcp-pflegen anmeldung)
api() { local pfad=$1; shift; curl -sS --fail-with-body -K "$ARBEIT/anmeldung" "$@" "$ADRESSE/api/$pfad"; }
# Aufrufe zeilenweise als [Werkzeug, Angaben], die Antworten stehen danach in $ARBEIT/antwort.
mcp() { archiv run --rm -T --no-deps --use-aliases github "$1" > "$ARBEIT/antwort" 2>"$ARBEIT/fehler" || schlecht "Zugang $1 antwortet ($(tail -n 5 "$ARBEIT/fehler"))"; }
antwort() { jq -r "$1" "$ARBEIT/antwort"; }
geht() { [ "$(antwort ".antworten[$1].geht")" = true ] || schlecht "$2 ($(antwort ".antworten[$1].inhalt" | head -c 600))"; }
geht_nicht() { [ "$(antwort ".antworten[$1].geht")" = false ] || schlecht "$2 wird abgelehnt"; }
beleg() { api "documents/$1/" | jq -S 'del(.modified)'; }
# Tags und Felder haben keine feste Reihenfolge.
sortiert() { jq -S '.tags |= sort | .custom_fields |= sort_by(.field)' "$1"; }
verlauf() { api "documents/$D/history/"; }
# Wie scripts/dienst.sh
starte_claude() { archiv up -d --no-build --no-deps --force-recreate --wait --wait-timeout 180 "$@" 2>"$ARBEIT/start"; }
# Öffnet aus einem Container der Verbindung eine Leitung: Teil, Ziel, Port
erreicht() { archiv exec -T "$1" python -c 'import socket, sys; socket.create_connection((sys.argv[1], int(sys.argv[2])), 4)' "$2" "$3" 2>/dev/null; }

# --- Aufbau ---
sed -i -e "s|^ARCHIV_CLAUDE_URL=.*|ARCHIV_CLAUDE_URL=https://archiv.example/mein-archiv|" -e "s|^ARCHIV_CLAUDE_PORT=.*|ARCHIV_CLAUDE_PORT=$CLAUDE_PORT|" \
    -e "s|^ARCHIV_CLAUDE_KONTO=.*|ARCHIV_CLAUDE_KONTO=4711|" -e "s|^ARCHIV_CLAUDE_APP=.*|ARCHIV_CLAUDE_APP=Iv1.probe|" "$KONF"
cp "$KONF" "$ARBEIT/konf"
cat > "$ARBEIT/zusatz.yaml" <<ENDE
services:
  anmeldung:
    environment:
      ANMELDUNG_GITHUB: http://github:9000
      ANMELDUNG_GITHUB_API: http://github:9000
  github:
    image: $PROJEKT-claude
    user: "$(id -u):$(id -g)"
    entrypoint: [python, /tests/zugang_innen.py]
    networks: [anmeldung]
    volumes: ["$PWD/tests:/tests:ro"]
ENDE
starte
export COMPOSE_FILE=compose.yaml:compose.claude.yaml:$ARBEIT/zusatz.yaml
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
G=$DATEN/geheimnisse
for konto in lesen pflegen; do scripts/konten.sh schluessel "$konto" "$G/archiv-$konto" >/dev/null || schlecht "Schlüssel für $konto"; done
(umask 077; echo github-geheimnis > "$G/github")
archiv build --quiet anmeldung >/dev/null || schlecht "Abbild bauen"
starte_claude "${TEILE[@]}" || { nenne_startgrund; schlecht "die Verbindung startet"; }
gut "die Verbindung startet neben dem laufenden Archiv"

# --- Wer erreicht wen? ---
[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Host: archiv.example' "http://127.0.0.1:$CLAUDE_PORT/mein-archiv/lesen/mcp")" = 401 ] ||
    schlecht "auf dem Server antwortet die Anmeldung und verlangt einen Nachweis"
[ "$(docker ps --filter "label=com.docker.compose.project=$PROJEKT" --format '{{.Ports}}' | grep -o '[0-9.]*:[0-9]*->' | sort)" = "$(printf '127.0.0.1:%s->\n' "$PORT" "$CLAUDE_PORT" | sort)" ] ||
    schlecht "nach außen gibt es nur die beiden örtlichen Ports"
adresse() { docker inspect "$PROJEKT-$1-1" | jq -r --arg netz "${PROJEKT}_$2" '.[0].NetworkSettings.Networks[$netz].IPAddress // empty'; }
WEB=$(adresse webserver mcp) DB=$(adresse db intern) BROKER=$(adresse broker intern)
if [ -z "$WEB" ] || [ -z "$DB" ] || [ -z "$BROKER" ]; then schlecht "die Adressen der Container sind bekannt"; fi
for teil in mcp-lesen mcp-pflegen; do
    erreicht "$teil" webserver 8000 || schlecht "$teil erreicht das Archiv"
    erreicht anmeldung "$teil" 8000 || schlecht "die Anmeldung erreicht $teil"
    for ziel in "$DB 5432" "$BROKER 6379" "1.1.1.1 443"; do
        if erreicht "$teil" "${ziel% *}" "${ziel#* }"; then schlecht "$teil erreicht $ziel nicht"; fi
    done
done
for ziel in "$WEB 8000" "$DB 5432" "$BROKER 6379"; do
    if erreicht anmeldung "${ziel% *}" "${ziel#* }"; then schlecht "die Anmeldung erreicht $ziel nicht"; fi
done
gut "die MCP-Server kommen zum Archiv, aber nicht an Datenbank, Warteschlange und Internet, die Anmeldung nicht zum Archiv"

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
["search_documents",{"text":"RINNE"}]
["search_documents",{"text":"reparatur","tags_all":["Steuer"],"created_from":"2025-09-18","created_to":"2025-09-18"}]
["search_documents",{"text":"rinne","tags_none":["Steuer"]}]
["search_documents",{"query":"rinne"}]
["search_documents",{"text":" "}]
["search_documents",{"text":"rinne","page_size":101}]
["search_documents",{"text":"rinne","query":"Ziegel"}]
["search_documents",{"text":"rinne","query":"Spendenbescheinigung"}]
["search_documents",{"text":"rinne","more_like_id":$D}]
ENDE
WERKZEUGE=download_document,get_document,get_document_content,get_document_pages,get_document_thumbnail,get_instance_overview,list_taxonomy,search_documents
[ "$(antwort '.werkzeuge | join(",")')" = "${WERKZEUGE/search_documents/search_bank_transactions,search_documents}" ] || schlecht "Werkzeuge von lesen ($(antwort '.werkzeuge | join(",")'))"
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

# „rinne“ steht im Beleg nur in „Dachrinne“, „reparatur“ nur im Titel „Dachreparatur“.
nur_der_beleg() { [ "$(antwort ".antworten[$1].inhalt | [.count, .documents[].id] | join(\" \")")" = "1 $D" ] || schlecht "$2 ($(antwort ".antworten[$1].inhalt" | head -c 600))"; }
nur_der_beleg 9 "lesen findet einen Wortteil im Text, auch groß geschrieben"
nur_der_beleg 10 "lesen findet einen Wortteil im Titel, auch zusammen mit Tag und Datum"
[ "$(antwort '.antworten[11].inhalt.count')" = 0 ] || schlecht "ein Filter grenzt die Suche nach Wortteilen ein"
[ "$(antwort '.antworten[12].inhalt.count')" = 0 ] || schlecht "die Abfragesuche sucht weiter nach ganzen Wörtern"
geht_nicht 13 "eine leere Suche nach Wortteilen"
geht_nicht 14 "mehr als 100 Belege je Seite"
nur_der_beleg 15 "Wortteil und Abfrage gelten zusammen"
[ "$(antwort '.antworten[16].inhalt.count')" = 0 ] || schlecht "die Abfrage grenzt die Suche nach Wortteilen ein"
geht_nicht 17 "ein Wortteil zusammen mit der Suche nach ähnlichen Belegen"
gut "lesen: ein Wort wird auch als Teil eines längeren Wortes gefunden, Filter und Abfragesuche bleiben"

# --- Kontoumsätze: nur über lesen, nur aus der Kopie ---
umsaetze() { mcp lesen <<< "[\"search_bank_transactions\",$1]"; }
umsaetze '{"text":"Strom"}'
geht_nicht 0 "eine Frage nach Umsätzen ohne Kopie"
[[ "$(antwort '.antworten[0].inhalt')" == *"No bank transactions are available"* ]] || schlecht "ohne Kopie steht der Grund da ($(antwort '.antworten[0].inhalt' | head -c 600))"
[ -d "$DATEN/lesekopie" ] || schlecht "einrichten.sh legt den Ordner der Kopie an"
(umask 077; jq -n --argjson d "$D" '
    def u($tag; $betrag; $eingang; $name; $zweck; $beleg; $umbuchung): {tag: $tag, wertstellung: $tag, betrag: $betrag, waehrung: "EUR", eingang: $eingang,
        name: $name, zweck: $zweck, beleg: $beleg, umbuchung: $umbuchung};
    {stand: 1940000000, umsaetze: [
        u("2031-01-05"; "0.10"; false; "Stadtwerke Probe"; "Strom Januar"; null; false),
        u("2031-02-05"; "0.20"; false; "STADTWERKE PROBE"; "Strom Februar von [Konto]"; null; false),
        u("2031-02-20"; "1190.00"; false; "Dachdeckerei Probe"; "Rechnung"; $d; false),
        u("2031-03-01"; "500.00"; false; "Probe"; "Sparen Strom"; null; true),
        u("2031-03-05"; "50.00"; true; "Stadtwerke Probe"; "Strom Gutschrift"; null; false)]}' > "$DATEN/lesekopie/umsaetze.json")
mcp lesen <<ENDE
["search_bank_transactions",{"text":"strom"}]
["search_bank_transactions",{"document_id":$D}]
["search_bank_transactions",{"text":"stadtwerke","date_from":"2031-02-01","date_to":"2031-02-28","direction":"outgoing","amount_max":1}]
["search_bank_transactions",{}]
["search_bank_transactions",{"direction":"outgoing"}]
["search_bank_transactions",{"date_from":"gestern"}]
ENDE
for paar in "0 Umsätze nach Wort" "1 Umsatz zum Beleg" "2 Umsätze nach Zeitraum, Richtung und Betrag"; do geht "${paar%% *}" "${paar#* }"; done
[ "$(antwort '.antworten[0].inhalt | [.count, .truncated, .totals.EUR.outgoing.sum, .totals.EUR.incoming.sum, .totals.EUR.without_own_transfers.outgoing.sum, .data_from, .data_to, (.by_counterparty | length)] | map(tostring) | join(" ")')" = \
    "4 false 500.30 50.00 0.30 2031-01-05 2031-03-05 1" ] || schlecht "Treffer, Summen und Zeitraum stimmen ($(antwort '.antworten[0].inhalt' | head -c 900))"
[ "$(antwort '.antworten[1].inhalt | [.count, .transactions[0].amount, .transactions[0].document_id] | map(tostring) | join(" ")')" = "1 1190.00 $D" ] || schlecht "der Umsatz nennt seinen Beleg"
[ "$(antwort '.antworten[2].inhalt | [.count, .transactions[0].date] | map(tostring) | join(" ")')" = "1 2031-02-05" ] || schlecht "alle Filter gelten zusammen"
for n in 3 4; do geht_nicht "$n" "eine Frage nach allen Umsätzen"; done
geht_nicht 5 "ein Tag, der keiner ist"
gut "lesen: Claude findet Umsätze nach Wort, Zeitraum, Betrag und Beleg, mit Summen, aber nie alle auf einmal"

# So viele wie in einer echten Ablage, mit langen Zwecken: 5000 zu je 0,01, dazu die fünf von oben.
jq '.umsaetze += [range(5000) | {tag: "2031-04-\(. % 28 + 101 | tostring[1:])", wertstellung: "2031-04-01", betrag: "0.01", waehrung: "EUR", eingang: (. % 5 == 0), name: "Laden \(. % 30)",
    zweck: ("Position laut Auftrag 302-\(.), Artikel \(. * 7). " * 20), beleg: null, umbuchung: false}]' "$DATEN/lesekopie/umsaetze.json" > "$ARBEIT/gross.json"
cat "$ARBEIT/gross.json" > "$DATEN/lesekopie/umsaetze.json"
mcp lesen <<ENDE
["search_bank_transactions",{"text":"auftrag"}]
["search_bank_transactions",{"text":"302-4711"}]
["search_bank_transactions",{"text":"strom"}]
ENDE
for n in 0 1 2; do geht "$n" "eine Frage in einer großen Kopie"; done
[ "$(antwort '.antworten[0].inhalt | [.count, .shown, (.transactions | length), .truncated, .totals.EUR.outgoing.sum, .totals.EUR.incoming.sum, (.by_counterparty | length), .counterparties_truncated] | map(tostring) | join(" ")')" = \
    "5000 50 50 true 40.00 10.00 20 true" ] || schlecht "Kürzung und Summen stimmen auch bei 5000 Treffern ($(antwort '.antworten[0].inhalt | del(.transactions)' | head -c 900))"
[ "$(antwort '.antworten[1].inhalt.count') $(antwort '.antworten[2].inhalt.count')" = "1 4" ] || schlecht "in einer großen Kopie findet die Suche genau das Gesuchte"
gut "auch 5000 Umsätze mit langen Zwecken sind durchsucht, summiert und auf 50 gekürzt (Spitzenspeicher $(($(archiv exec -T mcp-lesen cat /sys/fs/cgroup/memory.peak) / 1048576)) von 384 MB)"

summe=$(sha256sum "$DATEN/lesekopie/umsaetze.json")
archiv exec -T mcp-lesen python -c 'open("/lesekopie/umsaetze.json")' || schlecht "mcp-lesen liest die Kopie"
for versuch in 'open("/lesekopie/umsaetze.json", "a")' 'open("/lesekopie/neu", "w")' 'import os; os.remove("/lesekopie/umsaetze.json")'; do
    if archiv exec -T mcp-lesen python -c "$versuch" 2>/dev/null; then schlecht "mcp-lesen ändert nichts an der Kopie"; fi
done
[ "$(sha256sum "$DATEN/lesekopie/umsaetze.json")" = "$summe" ] || schlecht "die Kopie ist unverändert"
for teil in mcp-pflegen anmeldung; do
    archiv exec -T "$teil" python -c 'import os, sys; sys.exit(os.path.exists("/lesekopie"))' || schlecht "$teil sieht die Kopie nicht"
done
archiv exec -T webserver sh -c '! test -e /lesekopie' || schlecht "das Archiv sieht die Kopie nicht"
for container in $(archiv ps -aq); do docker inspect "$container" | jq -r '.[0] | .Name as $n | .Mounts[] | "\($n) \(.Source)"'; done | grep -F "$DATEN/lesekopie" > "$ARBEIT/mit_kopie"
[ "$(cat "$ARBEIT/mit_kopie")" = "/$PROJEKT-mcp-lesen-1 $DATEN/lesekopie" ] || schlecht "nur mcp-lesen bekommt die Kopie ($(cat "$ARBEIT/mit_kopie"))"
if archiv exec -T mcp-lesen python -c 'import os, sys; sys.exit(not any(os.path.exists(p) for p in ("/bank", "/run/secrets/bank", "/lesekopie/umsaetze.sqlite")))'; then schlecht "mcp-lesen sieht nichts von der Bank"; fi
gut "die Kopie der Umsätze sieht nur der Zugang lesen, und er kann sie nicht ändern"

# --- Pflegen ---
verlauf > "$ARBEIT/verlauf"
mcp pflegen <<ENDE
["update_document",{"document_id":$D,"tags_add":["für Steuerberater"],"tags_remove":["Haus"],"custom_fields":{"Betrag":"EUR1200.00","Steuerkategorie":"Sonstiges oder unklar"}}]
["update_document",{"document_id":$D,"title":"Anderer Titel"}]
["update_document",{"document_id":$D,"tags_add":["Neuer Tag"],"create_missing_tags":true}]
["delete_document",{"document_id":$D}]
["search_documents",{"text":"rinne"}]
["search_bank_transactions",{"text":"strom"}]
ENDE
[ "$(antwort '.werkzeuge | join(",")')" = "$WERKZEUGE,update_document" ] || schlecht "Werkzeuge von pflegen ($(antwort '.werkzeuge | join(",")'))"
geht 0 "Tag und Felder ändern"
geht_nicht 1 "Titel ändern"
geht_nicht 2 "Tag anlegen"
geht_nicht 3 "Löschen"
nur_der_beleg 4 "pflegen findet einen Wortteil"
geht_nicht 5 "eine Frage nach Umsätzen über pflegen"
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
beleg "$D" > "$ARBEIT/gepflegt"
diff <(echo "$soll") <(sortiert "$ARBEIT/gepflegt") >&2 || schlecht "nur Tag und Felder haben sich geändert"
gut "pflegen: Tags und Felder ändern gelingt, alles Übrige bleibt, Titel, neue Tags und Löschen scheitern"
verlauf | jq -r --slurpfile vorher "$ARBEIT/verlauf" '(map(.id) - ($vorher[0] | map(.id))) as $neu | .[] | select(IN(.id; $neu[]))
    | "\(.actor.username) \(.changes | keys[] as $art | [$art, (.[$art].field? // empty)] | join(" "))"' | sort -u > "$ARBEIT/spur"
for teil in tags "custom_fields Betrag" "custom_fields Steuerkategorie"; do
    grep -qxF "claude-pflegen $teil" "$ARBEIT/spur" || schlecht "der Verlauf nennt claude-pflegen für $teil ($(cat "$ARBEIT/spur"))"
done
! grep -qv '^claude-pflegen ' "$ARBEIT/spur" || schlecht "der Verlauf nennt nur claude-pflegen ($(cat "$ARBEIT/spur"))"
mcp pflegen <<< "[\"update_document\",{\"document_id\":$D,\"tags_add\":[\"Haus\"],\"tags_remove\":[\"für Steuerberater\"],\"custom_fields\":{\"Betrag\":\"EUR1190.00\",\"Steuerkategorie\":\"Handwerker und Haushaltshilfe\"}}]"
geht 0 "Änderung zurücknehmen"
beleg "$D" > "$ARBEIT/zurueck"
diff <(sortiert "$ARBEIT/vorher") <(sortiert "$ARBEIT/zurueck") >&2 || schlecht "nach dem Zurücknehmen ist der Beleg wie zuvor"
gut "pflegen: der Verlauf nennt das Konto bei jeder Änderung, zurückgenommen ist der Beleg wieder genau wie zuvor"

# „geprüft“ setzt und nimmt nur ein Mensch; der MCP-Server sendet die übrigen Felder mit ihrem Stand mit.
geprueft=$(api 'custom_fields/?page_size=100' | jq '.results[] | select(.name == "geprüft") | .id')
haken() { beleg "$D" | jq ".custom_fields[] | select(.field == $geprueft) | .value"; }
aendere() { mcp pflegen <<< "[\"update_document\",{\"document_id\":$D,\"custom_fields\":{$1}}]"; }
aendere '"geprüft":true'
geht_nicht 0 "„geprüft“ setzen"
[ "$(haken)" = false ] || schlecht "der Haken bleibt aus ($(haken))"
api "documents/$D/" -X PATCH -H 'Content-Type: application/json' \
    -d "$(api "documents/$D/" | jq -c --argjson f "$geprueft" '{custom_fields: (.custom_fields | map(if .field == $f then .value = true else . end))}')" >/dev/null
aendere '"Betrag":"EUR1200.00"'
geht 0 "Betrag an einem geprüften Beleg ändern"
[[ "$(beleg "$D")" == *"1200.00"* ]] || schlecht "der Betrag ist geändert"
[ "$(haken)" = true ] || schlecht "der Haken bleibt gesetzt ($(haken))"
aendere '"geprüft":false'
geht_nicht 0 "„geprüft“ zurücknehmen"
[ "$(haken)" = true ] || schlecht "der Haken eines Menschen bleibt ($(haken))"
aendere '"Betrag":"EUR1190.00"'
geht 0 "Betrag zurücksetzen"
api "documents/$D/" -X PATCH -H 'Content-Type: application/json' \
    -d "$(api "documents/$D/" | jq -c --argjson f "$geprueft" '{custom_fields: (.custom_fields | map(if .field == $f then .value = false else . end))}')" >/dev/null
beleg "$D" > "$ARBEIT/zurueck"

# --- Zugangsschlüssel ---
for datei in "$G"/{archiv-lesen,archiv-pflegen,intern-lesen,intern-pflegen,github,anmeldung}; do cat "$datei"; echo; done | grep . > "$ARBEIT/muster"
[ "$(wc -l < "$ARBEIT/muster")" = 6 ] || schlecht "sechs Geheimnisse"
for container in $(archiv ps -aq); do docker inspect "$container"; done > "$ARBEIT/beschreibung"
docker image inspect "$PROJEKT-claude" >> "$ARBEIT/beschreibung"
! grep -qF -f "$ARBEIT/muster" "$ARBEIT/beschreibung" || schlecht "Docker kennt kein Geheimnis"
[ "$(jq -s '[.[][] | select(.HostConfig) | .HostConfig.LogConfig.Type] | unique | join(",")' "$ARBEIT/beschreibung")" = '"none"' ] || schlecht "kein Container schreibt ein Protokoll auf die Systemplatte"
! grep -rqF -f "$ARBEIT/muster" "$DATEN/anmeldung" || schlecht "bei den Anmeldungen liegt kein Geheimnis"
gut "die Geheimnisse stehen nur im Ordner auf dem verschlüsselten Laufwerk"

# Der Schalter im MCP-Server ist nur Komfort, die Grenze zieht das Archiv.
cp "$G/archiv-lesen" "$G/archiv-pflegen"
starte_claude mcp-pflegen || { nenne_startgrund; schlecht "Neustart mit dem Schlüssel für lesen"; }
mcp pflegen <<< "$aendern"
geht_nicht 0 "Ändern mit dem Schlüssel für lesen"
beleg "$D" | diff "$ARBEIT/zurueck" - >&2 || schlecht "mit dem Schlüssel für lesen ändert sich nichts"
gut "mit dem Schlüssel für lesen lehnt das Archiv jede Änderung ab, auch ohne Nur-Lesen-Schalter"

# --- Abgleich mit dem Konto: Was das Archiv dafür herausgibt ---
fuer_abgleich() {
    # Wie scripts/abgleich.sh
    # shellcheck disable=SC2016
    archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
        exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < scripts/abgleich_belege.py
}
absender=$(api correspondents/ --json '{"name":"Dachdeckerei Probe"}' | jq .id)
api "documents/$D/" -X PATCH --json "{\"correspondent\":$absender}" >/dev/null || schlecht "Absender eintragen"
# Ohne lesbares Datum trägt Paperless den Tag des Einlesens ein.
V=$(api 'documents/?title__icontains=Stromvertrag' | jq '.results[0].id')
# shellcheck disable=SC2016
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell' >/dev/null <<ENDE || schlecht "Tag des Einlesens eintragen"
from django.utils import timezone
from documents.models import Document
beleg = Document.objects.get(pk=$V)
Document.objects.filter(pk=$V).update(content="Ökostrom ohne Datum", created=timezone.localdate(beleg.added))
ENDE
fuer_abgleich > "$ARBEIT/abgleich" || schlecht "das Archiv gibt die Belege für den Abgleich heraus"
jq -e --argjson d "$D" --argjson v "$V" --arg heute "$(api "documents/$D/" | jq -r '.added[:10]')" 'length == 10
    and (.[] | select(.nummer == $d) | del(.text, .gelesen) == {nummer: $d, tag: "2025-09-18", betrag: "EUR1190.00", fach: "Handwerker und Haushaltshilfe", absender: "Dachdeckerei Probe", art: "Rechnung"}
        and (.text | contains("Arbeitskosten 714,00 EUR")) and .gelesen == $heute)
    and (.[] | select(.nummer == $v) | .tag == null and .betrag == null and .fach == null and .absender == null and .art == "Vertrag")' "$ARBEIT/abgleich" >/dev/null ||
    schlecht "Datum, Betrag, Fach, Absender, Art und Text stimmen ($(jq -c 'map(del(.text))' "$ARBEIT/abgleich"))"
gut "für den Abgleich nennt das Archiv Datum, Tag des Einlesens, Betrag, Fach, Absender, Art und Text, und ein Tag des Einlesens gilt nicht als Datum"
# --- Sperren ---
scripts/konten.sh widerrufen lesen >/dev/null || schlecht "Widerrufen von lesen"
mcp lesen <<ENDE
["search_documents",{"text":"rinne"}]
["search_bank_transactions",{"text":"strom"}]
ENDE
geht_nicht 0 "nach dem Widerruf eine Suche im Archiv"
geht_nicht 1 "nach dem Widerruf eine Frage nach Umsätzen"
if [[ "$(antwort '.antworten[1].inhalt')" == *"Stadtwerke"* ]]; then schlecht "die Ablehnung nennt keinen Umsatz"; fi
gut "ein Widerruf sperrt lesen sofort, auch für die Umsätze"
echo "Alle Prüfungen bestanden."
