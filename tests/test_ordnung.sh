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
lege_ab() {
    # shellcheck disable=SC2016
    archiv exec -T webserver bash -c 'cat > "/tmp/$1.txt" && chown paperless: "/tmp/$1.txt" && mv "/tmp/$1.txt" /usr/src/paperless/consume/' - "$1"
}
namen() { api "$1/?page_size=100" | jq -r '[.results[].name] | sort | join(",")'; }

# Zuerst wie vor den Erweiterungen, mit denen Claude neue Belege einordnet und ihre Steuerfelder liest.
echo '{"services": {"webserver": {"environment": {"PAPERLESS_APPS": "steuerarchiv_sperre"}}}}' > "$ARBEIT/ohne-erweiterung.yaml"
export COMPOSE_FILE=compose.yaml:$ARBEIT/ohne-erweiterung.yaml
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
lege_ab beleg <<< "Musterfirma Dachdeckerei, Rechnung über Reparatur"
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

# --- Die Erweiterungen kommen dazu, ein Modell ist nicht eingetragen ---
belege() { api 'documents/?page_size=100' | jq -S '[.results[] | del(.__search_hit__)] | sort_by(.id)'; }
{ stand; belege; } > "$ARBEIT/vorher"
export COMPOSE_FILE=compose.yaml
starte
[ "$(archiv exec -T webserver printenv PAPERLESS_APPS PAPERLESS_AI_ENABLED | paste -sd' ')" = "steuerarchiv_sperre,steuerarchiv_einordnen,steuerarchiv_steuerfelder false" ] || schlecht "die Erweiterungen sind da und abgeschaltet"
einrichten >/dev/null || schlecht "Einrichten mit den Erweiterungen"
{ stand; belege; } | diff "$ARBEIT/vorher" - >&2 || schlecht "ohne Modell bleibt alles, wie es war"
gut "ohne Modell ändern die Erweiterungen weder Ordnung noch vorhandene Belege"
lege_ab danach <<< "Musterfirma Dachdeckerei, Zweitschrift"
finde Zweitschrift || schlecht "Beleg wird mit den Erweiterungen eingelesen"
# Was sonst alle 15 Minuten läuft, sofort.
# shellcheck disable=SC2016
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell -c "from steuerarchiv_einordnen import apps as a; from steuerarchiv_steuerfelder import apps as b; a.nachholen(); b.nachholen()"' >/dev/null 2>&1 || schlecht "Nachholen ohne Modell"
wesentlich='{tags, notes, correspondent, document_type, felder: [.custom_fields[] | {field, value}] | sort_by(.field)}'
erster=$(belege | jq -c ".[0] | $wesentlich")
for _ in $(seq 15); do
    zweiter=$(belege | jq -c ".[1] | $wesentlich")
    [ "$zweiter" = "$erster" ] && break
    sleep 2
done
[ "$zweiter" = "$erster" ] || schlecht "ein neuer Beleg sieht aus wie zuvor ($zweiter statt $erster)"
[ "$(jq -c '[.tags, .notes]' <<< "$zweiter")" = '[[],[]]' ] || schlecht "ohne Modell kein „Eingang“ und keine Notiz ($zweiter)"
gut "ohne Modell bekommt ein neuer Beleg weder „Eingang“ noch eine Notiz"
echo "Alle Prüfungen bestanden."
