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
    for art in tags document_types custom_fields workflows saved_views; do
        api "$art/?page_size=100" | jq -S --arg art "$art" '{($art): [.results[] | del(.document_count)] | sort_by(.id)}'
    done
}
einrichten() { ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten; }
lege_ab() { lege_ein "$1.txt"; }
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
[ "$(namen tags)" = "Haus,Steuer,erledigt,für Steuerberater" ] || schlecht "Tags ($(namen tags))"
[ "$(namen document_types)" = "Bescheid,Bescheinigung,Rechnung,Sonstiges,Steuererklärung,Vertrag,Wartungsprotokoll" ] ||
    schlecht "Dokumenttypen ($(namen document_types))"
[ "$(namen custom_fields)" = "Betrag,Frist,Lohnanteil,Steuerjahr,Steuerkategorie,Zahlungsart,Zahlungsdatum,geprüft" ] ||
    schlecht "Felder ($(namen custom_fields))"
[ "$(api tags/ | jq '.results[] | select(.name == "für Steuerberater") | .matching_algorithm')" = 0 ] ||
    schlecht "für Steuerberater wird nur von Hand vergeben"
gut "Tags, Dokumenttypen und Felder sind angelegt"
[ "$(namen saved_views)" = "Eingang – bitte prüfen,Fristen – nächste 60 Tage,Für den Steuerberater,Handwerker ohne Lohnanteil,Ohne Absender oder Art,Steuer 2026" ] ||
    schlecht "Ansichten ($(namen saved_views))"
[ "$(api 'saved_views/?page_size=100' | jq -c '[.results[].owner] | unique')" = "[null]" ] || schlecht "Ansichten gehören niemandem"
gut "die sechs Ansichten sind angelegt, ohne Besitzer"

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
[ "$(archiv exec -T webserver printenv PAPERLESS_APPS PAPERLESS_AI_ENABLED | paste -sd' ')" = "steuerarchiv_sperre,steuerarchiv_einordnen,steuerarchiv_steuerfelder,steuerarchiv_hinweis false" ] || schlecht "die Erweiterungen sind da und abgeschaltet"
einrichten >/dev/null || schlecht "Einrichten mit den Erweiterungen"
{ stand; belege; } | diff "$ARBEIT/vorher" - >&2 || schlecht "ohne Modell bleibt alles, wie es war"
gut "ohne Modell ändern die Erweiterungen weder Ordnung noch vorhandene Belege"
lege_ab danach <<< "Musterfirma Dachdeckerei, Zweitschrift"
finde Zweitschrift || schlecht "Beleg wird mit den Erweiterungen eingelesen"
# Was sonst alle 15 Minuten läuft, sofort.
# shellcheck disable=SC2016
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell -c "from steuerarchiv_einordnen import apps as a; from steuerarchiv_steuerfelder import apps as b; from steuerarchiv_hinweis import apps as c; a.nachholen(); b.nachholen(); c.nachholen()"' >/dev/null 2>&1 || schlecht "Nachholen ohne Modell"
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

# --- Was die Ansichten zeigen ---
# Die Regeln der Ansicht so abgefragt, wie die Oberfläche es tut.
zeigt() {
    local art wert angaben=()
    while IFS=$'\t' read -r art wert; do
        case $art in
            5) angaben+=(--data-urlencode "is_in_inbox=$wert") ;;
            6) angaben+=(--data-urlencode "tags__id__all=$wert") ;;
            17) angaben+=(--data-urlencode "tags__id__none=$wert") ;;
            20) angaben+=(--data-urlencode "query=$wert") ;;
            42) angaben+=(--data-urlencode "custom_field_query=$wert") ;;
            *) schlecht "unbekannte Filterregel $art" ;;
        esac
    done < <(api 'saved_views/?page_size=100' | jq -r --arg n "$1" '.results[] | select(.name == $n) | .filter_rules[] | [.rule_type, .value] | join("\t")')
    api documents/ -G "${angaben[@]}" | jq -r '[.results[].title] | sort | join(",")'
}
nr() { api "$1/?page_size=100" | jq --arg n "$2" '.results[] | select(.name == $n) | .id'; }
# Der Tag nach der Uhr des Archivs.
# shellcheck disable=SC2016
am() { archiv exec -T webserver bash -c 'TZ=$PAPERLESS_TIME_ZONE date -d "$1" +%F' - "$1"; }
belegt() { api "documents/?query=$1" | jq '.results[0].id'; }
for wort in Gestern Dreissig Einunddreissig Sechzig Einundsechzig Abgehakt; do
    lege_ab "$wort" <<< "Schreiben Kennwort$wort"
    finde "Kennwort$wort" || schlecht "Beleg $wort wird eingelesen"
done
frist=$(nr custom_fields Frist)
fristen() { sende PATCH "documents/$(belegt "Kennwort$1")/" "{\"custom_fields\":[{\"field\":$frist,\"value\":\"$(am "$2")\"}]}"; }
fristen Gestern yesterday
fristen Dreissig "-30 days"
fristen Einunddreissig "-31 days"
fristen Sechzig "+60 days"
fristen Einundsechzig "+61 days"
fristen Abgehakt "+10 days"
[ "$(zeigt "Fristen – nächste 60 Tage")" = "Abgehakt,Dreissig,Gestern,Sechzig" ] || schlecht "Fristen ($(zeigt "Fristen – nächste 60 Tage"))"
erledigt=$(nr tags erledigt)
sende PATCH "documents/$(belegt KennwortAbgehakt)/" "{\"tags\":[$erledigt]}"
[ "$(zeigt "Fristen – nächste 60 Tage")" = "Dreissig,Gestern,Sechzig" ] || schlecht "Erledigtes verschwindet ($(zeigt "Fristen – nächste 60 Tage"))"
gut "Fristen zeigen die nächsten 60 Tage und höchstens 30 Tage Überschrittenes, Erledigtes verschwindet"
# Eine Ansicht von früher hatte nur die Grenze nach vorn.
ansicht=$(nr saved_views "Fristen – nächste 60 Tage")
neu=$(api "saved_views/$ansicht/" | jq -c .filter_rules)
mit_filter() {  # mit_filter <Bedingungen>: setzt nur die Feldabfrage der Ansicht
    sende PATCH "saved_views/$ansicht/" "$(jq -c --arg w "[\"AND\",$1]" '{filter_rules: map(if .rule_type == 42 then .value = $w else . end)}' <<< "$neu")"
}
mit_filter "[[$frist,\"lte\",\"in 60 days\"]]"
[ "$(zeigt "Fristen – nächste 60 Tage")" = "Dreissig,Einunddreissig,Gestern,Sechzig" ] || schlecht "frühere Ansicht nachgestellt ($(zeigt "Fristen – nächste 60 Tage"))"
[[ "$(einrichten)" == *"umgestellt: Fristen"* ]] || schlecht "die frühere Ansicht wird umgestellt"
[ "$(zeigt "Fristen – nächste 60 Tage")" = "Dreissig,Gestern,Sechzig" ] || schlecht "umgestellte Ansicht ($(zeigt "Fristen – nächste 60 Tage"))"
ausgabe=$(einrichten) || schlecht "erneut einrichten"
[[ "$ausgabe" != *umgestellt* ]] || schlecht "ein zweiter Lauf stellt nichts mehr um ($ausgabe)"
mit_filter "[[$frist,\"lte\",\"in 90 days\"]]"
ausgabe=$(einrichten) || schlecht "erneut einrichten"
[[ "$ausgabe" != *umgestellt* ]] || schlecht "ein selbst geänderter Filter bleibt ($ausgabe)"
[ "$(zeigt "Fristen – nächste 60 Tage")" = "Dreissig,Einunddreissig,Einundsechzig,Gestern,Sechzig" ] || schlecht "ein selbst geänderter Filter bleibt ($(zeigt "Fristen – nächste 60 Tage"))"
mit_filter "[[$frist,\"lte\",\"in 60 days\"],[$frist,\"gte\",\"30 days ago\"]]"
gut "die frühere Ansicht wird einmal umgestellt, selbst Geändertes bleibt"
jahr=$(nr custom_fields Steuerjahr)
sende PATCH "documents/$(belegt KennwortGestern)/" "{\"custom_fields\":[{\"field\":$jahr,\"value\":2026}]}"
sende PATCH "documents/$(belegt KennwortSechzig)/" "{\"custom_fields\":[{\"field\":$jahr,\"value\":2025}]}"
[ "$(zeigt "Steuer 2026")" = "Gestern" ] || schlecht "Steuer 2026 ($(zeigt "Steuer 2026"))"
sende PATCH "documents/$(belegt KennwortSechzig)/" "{\"tags\":[$(nr tags "für Steuerberater")]}"
[ "$(zeigt "Für den Steuerberater")" = "Sechzig" ] || schlecht "Steuerberater ($(zeigt "Für den Steuerberater"))"
sende POST correspondents/ '{"name":"Musterfirma"}'
absender=$(nr correspondents Musterfirma) art=$(nr document_types Rechnung)
sende PATCH "documents/$(belegt KennwortGestern)/" "{\"correspondent\":$absender,\"document_type\":$art}"
sende PATCH "documents/$(belegt KennwortSechzig)/" "{\"correspondent\":$absender}"
sende PATCH "documents/$(belegt KennwortEinundsechzig)/" "{\"document_type\":$art}"
for _ in $(seq 20); do
    luecken=$(zeigt "Ohne Absender oder Art")
    [[ ",$luecken," != *,Gestern,* ]] && break
    sleep 1
done
[[ ",$luecken," != *,Gestern,* && ",$luecken," == *,Sechzig,* && ",$luecken," == *,Einundsechzig,* && ",$luecken," == *,Abgehakt,* ]] ||
    schlecht "Ohne Absender oder Art ($luecken)"
[ "$(zeigt "Eingang – bitte prüfen")" = "" ] || schlecht "ohne Posteingangs-Tag bleibt der Eingang leer"
sende POST tags/ '{"name":"Probe-Eingang","is_inbox_tag":true}'
sende PATCH "documents/$(belegt KennwortAbgehakt)/" "{\"tags\":[$(nr tags Probe-Eingang)]}"
[ "$(zeigt "Eingang – bitte prüfen")" = "Abgehakt" ] || schlecht "Eingang ($(zeigt "Eingang – bitte prüfen"))"
gut "Steuer, Steuerberater, Lücken und Eingang zeigen die richtigen Belege"

# --- Person: nur, wenn die Einstellung den Haushalt nennt ---
stelle_personen_ein() { (umask 077; cat > "$DATEN/konfiguration/steuerfach/personen.json"); }
stand > "$ARBEIT/vorher"
stelle_personen_ein <<< '{"personen": [{"person": "Erika", "namen": ["Erika"]}]}'
if ausgabe=$(einrichten 2>&1); then schlecht "eine fehlerhafte Einstellung der Personen bricht ab"; fi
[[ "$ausgabe" == *"personen.json ist fehlerhaft: Person 1"* ]] || schlecht "der Abbruch nennt den Eintrag ($ausgabe)"
stand | cmp -s - "$ARBEIT/vorher" || schlecht "eine fehlerhafte Einstellung der Personen ändert nichts"
gut "eine fehlerhafte Einstellung der Personen bricht ab, ohne etwas zu ändern"
stelle_personen_ein <<< '{"personen": [{"person": "Tom", "namen": ["Tom Beispiel"]}, {"person": "Erika", "namen": ["Erika Beispiel"]}], "zuordnung": [{"fach": "Spende", "person": "Tom"}, {"fach": "kinder", "person": "Erika"}]}'
ausgabe=$(einrichten) || schlecht "Einrichten mit Personen"
[ "$(grep -o 'Steuerkategorie „[^“]*“' <<< "$ausgabe")" = "Steuerkategorie „Spende“" ] || schlecht "eine unbekannte Steuerkategorie in personen.json wird genannt ($ausgabe)"
person=$(nr custom_fields Person)
[ "$(api "custom_fields/$person/" | jq -c '[.data_type, [.extra_data.select_options[].label]]')" = '["select",["Tom","Erika","gemeinsam"]]' ] || schlecht "das Feld „Person“ mit seiner Auswahl"
leer=$(belege | jq --argjson p "$person" '[.[] | .custom_fields | map(select(.field == $p)) | length == 1 and .[0].value == null] | all')
[ "$leer" = true ] || schlecht "vorhandene Belege tragen „Person“ leer"
weg=$(belegt KennwortGestern)
sende PATCH "documents/$weg/" "$(api "documents/$weg/" | jq -c --argjson p "$person" '{custom_fields: [.custom_fields[] | select(.field != $p)]}')"
{ stand; belege; } > "$ARBEIT/vorher"
einrichten >/dev/null || schlecht "zweites Einrichten mit Personen"
{ stand; belege; } | diff "$ARBEIT/vorher" - >&2 || schlecht "zweites Einrichten mit Personen ändert nichts"
lege_ab Nachher <<< "Schreiben KennwortNachher"
finde KennwortNachher || schlecht "Beleg nach den Personen wird eingelesen"
for _ in $(seq 15); do
    hat=$(frage KennwortNachher | jq --argjson p "$person" '[.results[0].custom_fields[] | select(.field == $p)] | length')
    [ "$hat" = 1 ] && break
    sleep 2
done
[ "$hat" = 1 ] || schlecht "ein neuer Beleg trägt „Person“"
gut "„Person“ bekommen vorhandene Belege einmal und neue immer, leer"
echo "Alle Prüfungen bestanden."
