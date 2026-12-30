#!/usr/bin/env bash
# Richtet die Ordnung in einem Wegwerf-Archiv ein: vollständig, wiederholbar, ohne Eigenes anzutasten.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18767}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

api() { local pfad=$1; shift; curl -sS --fail-with-body -K "$ARBEIT/anmeldung" "$@" "$ADRESSE/api/$pfad"; }
sende() { api "$2" -X "$1" -H 'Content-Type: application/json' -d "$3" >/dev/null || schlecht "$1 $2"; }
# Alles, was zur Ordnung gehört, ohne die Zähler für Belege.
stand() {
    for art in tags document_types custom_fields workflows; do
        api "$art/?page_size=100" | jq -S --arg art "$art" '{($art): [.results[] | del(.document_count)] | sort_by(.id)}'
    done
}
einrichten() { ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten; }
namen() { api "$1/?page_size=100" | jq -r '[.results[].name] | sort | join(",")'; }

starte
lege_konto_an

# --- Abbruch ---
sende POST custom_fields/ '{"name":"Betrag","data_type":"string"}'
stand > "$ARBEIT/vorher"
if ausgabe=$(einrichten 2>&1); then schlecht "ein gleichnamiges Feld anderer Art bricht ab"; fi
[[ "$ausgabe" == *"gibt es schon mit anderer Art (string)"* ]] || schlecht "Abbruch nennt den Grund ($ausgabe)"
stand | cmp -s - "$ARBEIT/vorher" || schlecht "nach dem Abbruch bleibt keine halbe Ordnung zurück"
gut "ein gleichnamiges Feld anderer Art bricht ab, ohne etwas zu ändern"
sende DELETE "custom_fields/$(api custom_fields/ | jq '.results[0].id')/" ''

# --- Einrichten ---
einrichten >/dev/null || schlecht "Ordnung einrichten"
[ "$(namen tags)" = "Haus,Steuer,für Steuerberater" ] || schlecht "Tags ($(namen tags))"
[ "$(namen document_types)" = "Bescheid,Bescheinigung,Rechnung,Sonstiges,Steuererklärung,Vertrag,Wartungsprotokoll" ] ||
    schlecht "Dokumenttypen ($(namen document_types))"
[ "$(namen custom_fields)" = "Betrag,Frist,Lohnanteil,Steuerjahr,Steuerkategorie,Zahlungsart,Zahlungsdatum,geprüft" ] ||
    schlecht "Felder ($(namen custom_fields))"
[ "$(api tags/ | jq '.results[] | select(.name == "für Steuerberater") | .matching_algorithm')" = 0 ] ||
    schlecht "für Steuerberater wird nur von Hand vergeben"
gut "Tags, Dokumenttypen und Felder sind angelegt"

# --- Eigenes bleibt ---
sende POST tags/ '{"name":"Garten"}'
feld=$(api 'custom_fields/?page_size=100' | jq '.results[] | select(.name == "Steuerkategorie")')
sende PATCH "custom_fields/$(jq .id <<< "$feld")/" \
    "$(jq '{extra_data: {select_options: (.extra_data.select_options[1:] + [{label: "Eigenes Fach"}])}}' <<< "$feld")"
stand > "$ARBEIT/vorher"
einrichten >/dev/null || schlecht "zweites Einrichten"
stand | diff "$ARBEIT/vorher" - >&2 || schlecht "zweites Einrichten ändert nichts, Eigenes bleibt"
gut "zweites Einrichten ändert nichts, eigene Tags und Fächer bleiben"

# --- Neuer Beleg ---
archiv exec -T webserver python3 - <<'PY' || schlecht "Beleg ablegen"
import pathlib, shutil
beleg = pathlib.Path("/tmp/beleg.txt")
beleg.write_text("Musterfirma Dachdeckerei, Rechnung über Reparatur\n")
shutil.chown(beleg, "paperless", "paperless")
shutil.move(beleg, "/usr/src/paperless/consume/beleg.txt")
PY
finde Dachdeckerei || schlecht "Beleg wird eingelesen"
offen='["geprüft","exact",false]'
for _ in $(seq 15); do
    anzahl=$(api documents/ -G --data-urlencode "custom_field_query=$offen" | jq .count)
    [ "$anzahl" = 1 ] && break
    sleep 2
done
[ "$anzahl" = 1 ] || schlecht "neuer Beleg ist als ungeprüft auffindbar"
felder=$(frage Dachdeckerei | jq -c '.results[0].custom_fields | [length, (map(select(.value != null)) | length)]')
[ "$felder" = "[8,1]" ] || schlecht "neuer Beleg trägt alle Felder leer ($felder)"
gut "neuer Beleg trägt alle Felder leer und ist als ungeprüft auffindbar"
echo "Alle Prüfungen bestanden."
