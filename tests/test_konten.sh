#!/usr/bin/env bash
# Zwei Konten für Claude im Wegwerf-Archiv: „lesen“ sieht alles, „pflegen“ setzt dazu Tags und Felder, sonst geht nichts.
# Alles Verbotene wird mit gültigen Aufrufen probiert und gesammelt gemeldet: Ohne Sperre zeigt die Liste, was durchkäme.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18772}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export ARCHIV_CONTAINER=$PROJEKT-webserver-1
konten() { scripts/konten.sh "$@"; }
# Ruft als test, lesen oder pflegen auf: Methode, Pfad, weitere Angaben für curl. Die Antwort steht danach in $ARBEIT/antwort.
als() {
    local wer=$1 methode=$2 pfad=$3; shift 3
    curl -sS -o "$ARBEIT/antwort" -w '%{http_code}' -X "$methode" -K "$ARBEIT/$wer" "$@" "$ADRESSE/api/$pfad"
}
json() { local wer=$1 methode=$2 pfad=$3 inhalt=$4; shift 4; als "$wer" "$methode" "$pfad" -H 'Content-Type: application/json' -d "$inhalt" "$@"; }
lies() { als "$1" GET "$2" >/dev/null; jq -r "$3" "$ARBEIT/antwort"; }
klappt() { local code; code=$("$@"); [[ "$code" = 2?? ]] || schlecht "geht: ${*:2:4} (Antwort $code: $(head -c 300 "$ARBEIT/antwort"))"; }
offen=()
verboten() { local code; code=$("$@"); [ "$code" = 403 ] || offen+=("${*:2:4} → $code"); }
innen() {
    local zusatz=() aufgabe=$1; shift
    for paar in "$@"; do zusatz+=(-e "$paar"); done
    # shellcheck disable=SC2016
    archiv exec -T -e AUFGABE="$aufgabe" "${zusatz[@]}" webserver bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
        exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < tests/konten_innen.py
}
schluessel() {
    rm -f "$ARBEIT/schluessel-$1"
    ausgabe=$(konten schluessel "$1" "$ARBEIT/schluessel-$1" 2>&1) || schlecht "Schlüssel für $1 ($ausgabe)"
    printf 'header = "Authorization: Token %s"\n' "$(cat "$ARBEIT/schluessel-$1")" > "$ARBEIT/$1"
}
hochladen() { klappt als test POST documents/post_document/ -F "document=@$1"; finde "$2" || schlecht "$1 wird eingelesen"; }
nummer() { frage "$1" | jq '.results[0].id'; }

# --- Aufbau: ein Beleg ohne Besitzer, einer mit Besitzer, einer kommt erst nach dem Einrichten ---
starte
lege_konto_an
ln -s anmeldung "$ARBEIT/test"
scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"
B=$ARBEIT/belege
mkdir -p "$B" "$ARBEIT/import"
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 - erzeugen' < tests/belege.py | tar -x -C "$B"
cp "$B/Dachreparatur.pdf" "$ARBEIT/import/"
scripts/importieren.sh "$ARBEIT/import" >/dev/null || schlecht "Import"
finde Dachrinne || schlecht "importierter Beleg ist auffindbar"
hochladen "$B/Stromvertrag.pdf" Ökostrom
klappt json test POST tags/ '{"name":"Garten"}'
garten=$(jq .id "$ARBEIT/antwort")
klappt json test POST users/ '{"username":"familie","password":"'"$KENNWORT"'","user_permissions":["view_document","change_document"]}'
if konten schluessel lesen "$ARBEIT/zu-frueh" 2>/dev/null || [ -e "$ARBEIT/zu-frueh" ]; then schlecht "ohne Konto gibt es keinen Schlüssel"; fi

innen stand | grep -E '"username": "(test|familie)"' > "$ARBEIT/andere"
[ "$(wc -l < "$ARBEIT/andere")" = 2 ] || schlecht "zwei andere Konten"
konten einrichten >/dev/null || schlecht "Konten einrichten"
innen stand > "$ARBEIT/vorher"
grep -E '"username": "(test|familie)"' "$ARBEIT/vorher" | cmp -s - "$ARBEIT/andere" || schlecht "andere Konten bleiben unverändert"
[ "$(konten einrichten)" = "Die Konten sind eingerichtet." ] || schlecht "zweites Einrichten legt nichts an"
innen stand | diff "$ARBEIT/vorher" - >&2 || schlecht "zweites Einrichten ändert nichts"
gut "Einrichten lässt andere Konten unverändert und ist wiederholbar"

schluessel lesen
schluessel pflegen
[ "$(stat -c %a "$ARBEIT/schluessel-lesen")" = 600 ] || schlecht "nur der Eigentümer liest die Schlüsseldatei"
[[ "$ausgabe" != *"$(cat "$ARBEIT/schluessel-pflegen")"* ]] || schlecht "der Schlüssel erscheint nicht auf dem Bildschirm"
cp "$ARBEIT/lesen" "$ARBEIT/alt"
if konten schluessel lesen "$ARBEIT/schluessel-lesen" 2>/dev/null; then schlecht "eine vorhandene Datei wird nicht überschrieben"; fi
[ "$(als alt GET documents/)" = 200 ] || schlecht "nach dem abgelehnten Aufruf gilt der Schlüssel weiter"
schluessel lesen
[ "$(als alt GET documents/)" = 401 ] || schlecht "ein neuer Schlüssel ersetzt den alten"
gut "Schlüssel stehen nur in einer geschützten Datei, ein neuer ersetzt den alten"

hochladen "$B/Haftpflicht Beitrag.pdf" Privathaftpflicht
D=$(nummer Dachrinne) S=$(nummer Ökostrom) H=$(nummer Privathaftpflicht)

# --- Lesen ---
for wer in lesen pflegen; do
    # Der Ablauf gibt einen neuen Beleg erst frei, nachdem er schon auffindbar ist.
    for _ in $(seq 15); do [ "$(lies $wer documents/ .count)" = 3 ] && break; sleep 2; done
    [ "$(lies $wer documents/ .count)" = 3 ] || schlecht "$wer sieht alle drei Belege"
    for paar in "$D:Dachreparatur:Dachrinne" "$S:Stromvertrag:Ökostrom" "$H:Haftpflicht Beitrag:Privathaftpflicht"; do
        IFS=: read -r id name wort <<< "$paar"
        klappt als $wer GET documents/ -G --data-urlencode "query=$wort"
        [ "$(jq .count "$ARBEIT/antwort")" = 1 ] || schlecht "$wer findet $name im Volltext"
        lies $wer "documents/$id/" .content | grep -q "$wort" || schlecht "$wer liest den Text von $name"
        for teil in metadata preview thumb notes download; do klappt als $wer GET "documents/$id/$teil/"; done
        klappt als $wer GET "documents/$id/download/?original=true"
        cmp -s "$ARBEIT/antwort" "$B/$name.pdf" || schlecht "$wer bekommt das Original von $name"
    done
    for art in tags document_types custom_fields correspondents storage_paths statistics; do klappt als $wer GET "$art/"; done
    [ "$(lies $wer "tags/$garten/" .name)" = Garten ] || schlecht "$wer sieht auch Tags mit Besitzer"
done
gut "beide Konten sehen alle Belege samt Text, Vorschau und Original, auch später hinzugekommene"

# --- Alles andere: gültige Aufrufe, das Zerstörerische zuletzt ---
steuer=$(lies test 'tags/?name__iexact=Steuer' '.results[0].id')
geprueft=$(lies test 'custom_fields/?page_size=100' '.results[] | select(.name == "geprüft") | .id')
betrag=$(lies test 'custom_fields/?page_size=100' '.results[] | select(.name == "Betrag") | .id')
typ=$(lies test document_types/ '.results[0].id')
ablauf=$(lies test workflows/ '.results[0].id')
klappt json test POST correspondents/ '{"name":"Dachdeckerei Probe"}'; partner=$(jq .id "$ARBEIT/antwort")
klappt json test POST storage_paths/ '{"name":"Ablage","path":"{{ title }}"}'; ablage=$(jq .id "$ARBEIT/antwort")
klappt json test POST "documents/$D/notes/" '{"note":"Eine Notiz"}'; notiz=$(jq '.[0].id' "$ARBEIT/antwort")
klappt json test POST share_links/ "{\"document\":$D,\"file_version\":\"original\"}"; freigabe=$(jq .id "$ARBEIT/antwort")
klappt json test POST saved_views/ '{"name":"Ansicht","filter_rules":[]}'; ansicht=$(jq .id "$ARBEIT/antwort")
konto_id=$(lies test users/ '.results[] | select(.username == "claude-pflegen") | .id')
innen stand > "$ARBEIT/vorher"

for wer in lesen pflegen; do
    vorher=${#offen[@]}
    for pfad in "documents/$D/"{history,suggestions,ai_suggestions,share_links,root}/ documents/next_asn/ "search/?query=Dachrinne" "search/autocomplete/?term=Dach" \
        trash/ profile/ profile/totp/ profile/social_account_providers/ ui_settings/ users/ groups/ "users/$konto_id/" share_links/ share_link_bundles/ saved_views/ \
        workflows/ workflow_triggers/ workflow_actions/ mail_accounts/ mail_rules/ processed_mail/ ocr_templates/ config/ logs/ tasks/ status/ \
        remote_version/ schema/; do
        verboten als $wer GET "$pfad"
    done
    verboten als $wer OPTIONS "documents/$D/"
    for beleg in "$D" "$S" "$H"; do
        for inhalt in '{"content":"überschrieben"}' '{"title":"umbenannt"}' '{"created":"2020-01-01"}' '{"owner":null}' "{\"owner\":$konto_id}" "{\"document_type\":$typ}" \
            "{\"correspondent\":$partner}" "{\"storage_path\":$ablage}" '{"archive_serial_number":7}' '{"remove_inbox_tags":true}' '{"unbekannt":1}' '{}' '[]' \
            "{\"set_permissions\":{\"view\":{\"users\":[$konto_id],\"groups\":[]},\"change\":{\"users\":[$konto_id],\"groups\":[]}}}" \
            "{\"tags\":[$steuer],\"content\":\"überschrieben\"}" "{\"tags\":[$steuer],\"unbekannt\":1}" \
            "{\"custom_fields\":[{\"field\":$geprueft,\"value\":true,\"document\":$S}]}" "{\"custom_fields\":{\"$geprueft\":true}}"; do
            verboten json $wer PATCH "documents/$beleg/" "$inhalt"
        done
        verboten json $wer PATCH "documents/$beleg/?version=$beleg" "{\"tags\":[$steuer]}"
        verboten json $wer PATCH "documents/$beleg/?fields=id&version=$beleg" "{\"tags\":[$steuer]}"
        verboten json $wer PATCH "documents/$beleg/?fields=id,content" '{"content":"überschrieben"}'
        verboten als $wer PATCH "documents/$beleg/" -F "tags=$steuer"
        verboten als $wer PATCH "documents/$beleg/" -d "content=überschrieben"
        verboten json $wer PUT "documents/$beleg/" "{\"title\":\"ersetzt\",\"content\":\"ersetzt\",\"tags\":[$steuer]}"
    done
    [ $wer = pflegen ] || verboten json $wer PATCH "documents/$D/" "{\"tags\":[$steuer]}"

    # Eigene Zugangswerte, Konten und Rechte
    verboten json $wer PATCH profile/ '{"email":"neu@example.com","first_name":"Neu","password":"'"$KENNWORT"'"}'
    verboten als $wer POST profile/generate_auth_token/
    verboten json $wer POST profile/totp/ '{"secret":"x","code":"000000"}'
    verboten als $wer DELETE profile/totp/
    verboten json $wer POST profile/disconnect_social_account/ '{"id":1}'
    verboten json $wer POST ui_settings/ '{"settings":{"language":"de"}}'
    verboten json $wer POST users/ '{"username":"zweites","password":"'"$KENNWORT"'"}'
    verboten json $wer PATCH "users/$konto_id/" '{"is_superuser":true}'
    verboten json $wer POST groups/ '{"name":"neu","permissions":[]}'
    verboten json $wer PATCH config/1/ '{"app_title":"neu"}'

    # Ordnung, Freigaben und Abläufe: anlegen, ändern, löschen
    verboten json $wer POST tags/ '{"name":"Neu"}'
    verboten json $wer POST document_types/ '{"name":"Neu"}'
    verboten json $wer POST correspondents/ '{"name":"Neu"}'
    verboten json $wer POST storage_paths/ '{"name":"Neu","path":"{{ title }}"}'
    verboten json $wer POST storage_paths/test/ "{\"path\":\"{{ title }}\",\"document\":$D}"
    verboten json $wer POST custom_fields/ '{"name":"Neu","data_type":"string"}'
    verboten json $wer POST share_links/ "{\"document\":$D,\"file_version\":\"original\"}"
    verboten json $wer POST share_link_bundles/ "{\"document_ids\":[$D],\"file_version\":\"original\"}"
    verboten json $wer POST saved_views/ '{"name":"Neu","filter_rules":[]}'
    verboten json $wer POST workflows/ '{"name":"Neu","order":2,"triggers":[{"type":3}],"actions":[{"type":6}]}'
    verboten json $wer POST workflow_triggers/ '{"type":3}'
    verboten json $wer POST workflow_actions/ '{"type":6}'
    for ziel in "tags/$garten" "document_types/$typ" "custom_fields/$betrag" "correspondents/$partner" "storage_paths/$ablage" "saved_views/$ansicht" "workflows/$ablauf"; do
        verboten json $wer PATCH "$ziel/" '{"name":"umbenannt"}'
    done
    verboten json $wer POST tasks/acknowledge/ '{"tasks":[1]}'

    # Neue Belege, Fassungen, Notizen, Versand
    verboten als $wer POST documents/post_document/ -F "document=@$B/Spendenbescheinigung 2025.pdf"
    verboten als $wer POST "documents/$D/update_version/" -F "document=@$B/Spendenbescheinigung 2025.pdf"
    verboten json $wer POST "documents/$D/notes/" '{"note":"Neu"}'
    verboten json $wer POST "documents/$D/email/" '{"addresses":"weg@example.com","subject":"x","message":"x"}'
    verboten json $wer POST documents/email/ "{\"documents\":[$D],\"addresses\":\"weg@example.com\",\"subject\":\"x\",\"message\":\"x\"}"
    verboten json $wer POST "documents/$D/run-zone-ocr/" '{}'
    verboten json $wer POST documents/selection_data/ "{\"documents\":[$D]}"
    verboten json $wer POST documents/bulk_download/ "{\"documents\":[$D]}"
    verboten json $wer POST documents/chat/ "{\"q\":\"Was steht darin?\",\"document_id\":$D}"

    # Sammelbearbeitung, alte und neue Fassung der Schnittstelle, einzeln und für alle Belege
    for fassung in 9 10; do
        for auswahl in "\"documents\":[$D]" '"all":true,"filters":{}'; do
            while IFS='|' read -r art angaben; do
                verboten json $wer POST documents/bulk_edit/ "{$auswahl,\"method\":\"$art\",\"parameters\":$angaben}" -H "Accept: application/json; version=$fassung"
            done <<LISTE
add_tag|{"tag":$garten}
remove_tag|{"tag":$garten}
modify_tags|{"add_tags":[$steuer],"remove_tags":[]}
modify_custom_fields|{"add_custom_fields":{"$geprueft":true},"remove_custom_fields":[]}
modify_custom_fields|{"add_custom_fields":{},"remove_custom_fields":[$geprueft]}
set_document_type|{"document_type":$typ}
set_correspondent|{"correspondent":$partner}
set_storage_path|{"storage_path":$ablage}
set_permissions|{"set_permissions":{"view":{"users":[$konto_id],"groups":[]},"change":{"users":[],"groups":[]}},"merge":true}
run_workflow|{"workflow":$ablauf}
reprocess|{}
rotate|{"degrees":90}
delete_pages|{"pages":[1]}
split|{"pages":[[1]]}
edit_pdf|{"operations":[{"page":1,"rotate":90}],"update_document":true}
remove_password|{"password":"x","update_document":true}
merge|{}
delete|{}
LISTE
        done
    done
    verboten json $wer POST documents/run_zone_ocr/ "{\"documents\":[$D]}"
    verboten json $wer POST documents/reprocess/ "{\"documents\":[$D]}"
    verboten json $wer POST documents/rotate/ "{\"documents\":[$D],\"degrees\":90}"
    verboten json $wer POST documents/edit_pdf/ "{\"documents\":[$D],\"operations\":[{\"page\":1,\"rotate\":90}],\"update_document\":true}"
    verboten json $wer POST documents/remove_password/ "{\"documents\":[$D],\"password\":\"x\",\"update_document\":true}"
    verboten json $wer POST documents/merge/ "{\"documents\":[$D,$S],\"delete_originals\":true}"
    verboten json $wer POST documents/merge_as_versions/ "{\"documents\":[$D,$S],\"root_document\":$D}"
    verboten json $wer POST documents/delete/ "{\"documents\":[$D]}"
    verboten json $wer POST trash/ '{"action":"empty"}'
    for art in set_permissions delete; do
        verboten json $wer POST bulk_edit_objects/ "{\"objects\":[$garten],\"object_type\":\"tags\",\"operation\":\"$art\",\"permissions\":{\"view\":{\"users\":[],\"groups\":[]},\"change\":{\"users\":[],\"groups\":[]}}}"
    done
    for ziel in "documents/$D/versions/$D" "share_links/$freigabe" "saved_views/$ansicht" "workflows/$ablauf" "tags/$garten" "document_types/$typ" \
        "custom_fields/$betrag" "correspondents/$partner" "storage_paths/$ablage" "users/$konto_id" "documents/$D" "documents/$S" "documents/$H"; do
        verboten als $wer DELETE "$ziel/"
    done
    verboten als $wer DELETE "documents/$D/notes/?id=$notiz"
    # Oberfläche und Verwaltung kennen keine Schlüssel und schicken zur Anmeldung.
    for pfad in / /admin/ /admin/documents/document/; do
        code=$(curl -sS -o /dev/null -w '%{http_code}' -K "$ARBEIT/$wer" "$ADRESSE$pfad")
        [ "$code" = 302 ] || offen+=("GET $pfad mit Schlüssel → $code")
    done
    for ((i = vorher; i < ${#offen[@]}; i++)); do offen[i]="$wer: ${offen[i]}"; done
done

# --- Anmeldung mit Kennwort und untergeschobene Sitzung ---
web() { local kopf=$1; shift; curl -sS -o /dev/null -w '%{http_code}' --http1.1 --max-time 5 -H 'X-Forwarded-Proto: https' -H "$kopf" "$@" 2>/dev/null || :; }
WS=(-H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: AAAAAAAAAAAAAAAAAAAAAA==' -H "Origin: $ADRESSE")
WEGE=(django.contrib.auth.backends.ModelBackend allauth.account.auth_backends.AuthenticationBackend)
headless=$ADRESSE/api/auth/headless/app/v1/auth/session
probiere_sitzung() {
    local name sitzung
    read -r name sitzung < <(innen sitzung "KONTO=$1" "WEG=$2")
    echo "$(web "Cookie: $name=$sitzung" "$ADRESSE/") $(web "Cookie: $name=$sitzung" "$ADRESSE/admin/") $(web "Cookie: $name=$sitzung" "$ADRESSE/api/documents/")" \
        "$(web "Cookie: $name=$sitzung" "${WS[@]}" "$ADRESSE/ws/status/") $(web "X-Session-Token: $sitzung" "$headless")"
}
for weg in "${WEGE[@]}"; do
    # Gegenprobe: Mit einem gewöhnlichen Konto wirkt die untergeschobene Sitzung überall.
    [ "$(probiere_sitzung test "$weg")" = "200 200 200 101 200" ] || schlecht "Sitzung eines anderen Kontos gilt ($(probiere_sitzung test "$weg"))"
    for konto in claude-lesen claude-pflegen; do
        codes=$(probiere_sitzung "$konto" "$weg")
        [[ "$codes" =~ ^302\ 302\ 401\ 403\ 4(01|10)$ ]] || offen+=("$konto: untergeschobene Sitzung (Oberfläche, Verwaltung, Schnittstelle, WebSocket, headless) → $codes")
    done
done
[ "$(innen kennwort KONTO=familie "KENNWORT=$KENNWORT")" = ja ] || schlecht "andere Konten melden sich mit Kennwort an"
for konto in claude-lesen claude-pflegen; do
    [ "$(innen kennwort "KONTO=$konto" "KENNWORT=$KENNWORT")" = nein ] || offen+=("$konto: Anmeldung mit Kennwort")
    printf 'user = "%s:%s"\n' "$konto" "$KENNWORT" > "$ARBEIT/kennwort"
    code=$(als kennwort GET documents/)
    [ "$code" = 401 ] || offen+=("$konto: Schnittstelle mit Kennwort → $code")
    code=$(jq -n --arg n "$konto" --arg k "$KENNWORT" '{username: $n, password: $k}' |
        curl -sS -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' -d @- "$ADRESSE/api/token/")
    [ "$code" = 400 ] || offen+=("$konto: Schlüssel gegen Kennwort → $code")
done

if [ ${#offen[@]} != 0 ]; then
    printf 'durchgekommen oder anders abgelehnt: %s\n' "${offen[@]}" >&2
    schlecht "${#offen[@]} verbotene Aufrufe werden nicht von der Sperre abgelehnt"
fi
# „familie“ und die Claude-Konten haben oben neue Kennwörter bekommen.
ohne_kennwort() { sed 's/"password": "[^"]*"//'; }
innen stand | ohne_kennwort | diff <(ohne_kennwort < "$ARBEIT/vorher") - >&2 || schlecht "nach allen Versuchen ist das Archiv unverändert"
konten einrichten >/dev/null
innen stand | grep '"username": "claude-' | grep -vq '"password": "!' && schlecht "Einrichten nimmt den Konten ein Kennwort wieder weg"
gut "alles andere ist gesperrt, in Schnittstelle, Oberfläche, Verwaltung und Anmeldung; das Archiv ist unverändert"

# --- Pflegen ---
klappt json test POST custom_fields/ '{"name":"Verweis","data_type":"documentlink"}'; verweis=$(jq .id "$ARBEIT/antwort")
felder() { lies test "documents/$1/" '.custom_fields | sort_by(.field) | tostring'; }
setze() { jq -c --argjson f "$2" --argjson w "$3" 'map(select(.field != $f)) + [{field: $f, value: $w}] | {custom_fields: .}' <<< "$1"; }
klappt json test PATCH "documents/$S/" "$(setze "$(felder "$S")" "$verweis" "[$H]")"
innen stand OHNE_ZUORDNUNG=1 > "$ARBEIT/vorher"
for beleg in "$D" "$S" "$H"; do
    alt=$(felder "$beleg")
    [ "$(jq length <<< "$alt")" -ge 8 ] || schlecht "der Beleg hat die Felder der Ordnung ($alt)"
    # Fehlende Felder löschte Paperless, unauffindbar im Verlauf; Verweise änderten auch den anderen Beleg.
    for inhalt in "{\"custom_fields\":[{\"field\":$geprueft,\"value\":true}]}" '{"custom_fields":[]}' "$(jq -c '{custom_fields: (. + [.[0]])}' <<< "$alt")" \
        "$(setze "$alt" "$verweis" "[$D,$S,$H]")" "$(setze "$alt" "$verweis" '[]')" "$(setze "$alt" "$verweis" "[$H.0]")" "$(jq -c '{custom_fields: map(.field |= tostring)}' <<< "$alt")"; do
        verboten json pflegen PATCH "documents/$beleg/" "$inhalt"
    done
    verboten json pflegen PATCH "documents/$beleg/?fields=id" "{\"tags\":[$steuer]}"
    [ "$(felder "$beleg")" = "$alt" ] || schlecht "abgelehnte Aufrufe lassen die Felder stehen"
    klappt json pflegen PATCH "documents/$beleg/?fields=id,tags" "{\"tags\":[$steuer,$garten]}"
    # „geprüft“ setzt nur ein Mensch.
    for wert in true null '"true"' 1; do verboten json pflegen PATCH "documents/$beleg/" "$(setze "$alt" "$geprueft" "$wert")"; done
    neu=$(setze "$alt" "$betrag" '"EUR12.50"')
    klappt json pflegen PATCH "documents/$beleg/" "$neu"
    [ "$(felder "$beleg" | jq -cS .)" = "$(jq -cS '.custom_fields | sort_by(.field)' <<< "$neu")" ] || schlecht "Felder sind gesetzt, alle anderen bleiben ($(felder "$beleg"))"
    [ "$(lies test "documents/$beleg/" '.tags | length')" = 2 ] || schlecht "Tags sind gesetzt"
    [ "$(innen urheber "BELEG=$beleg")" = claude-pflegen ] || schlecht "der Verlauf nennt claude-pflegen"
done
innen stand OHNE_ZUORDNUNG=1 | diff "$ARBEIT/vorher" - >&2 || schlecht "sonst ändert sich beim Pflegen nichts"
gut "das Konto zum Pflegen setzt Tags und Felder, der Verlauf nennt das Konto, Dateien, Texte und Rechte bleiben"

# Was ein Mensch geprüft hat, bleibt geprüft; alles Übrige lässt sich auch dort weiter pflegen.
klappt json test PATCH "documents/$D/" "$(setze "$(felder "$D")" "$geprueft" true)"
alt=$(felder "$D")
for wert in false null 0 '"false"' '"true"' 1; do verboten json pflegen PATCH "documents/$D/" "$(setze "$alt" "$geprueft" "$wert")"; done
grep -q 'geprüft' "$ARBEIT/antwort" || schlecht "die Ablehnung nennt „geprüft“ ($(head -c 300 "$ARBEIT/antwort"))"
[ "$(felder "$D")" = "$alt" ] || schlecht "der Haken eines Menschen bleibt stehen ($(felder "$D"))"
klappt json pflegen PATCH "documents/$D/" "{\"tags\":[$steuer]}"
klappt json pflegen PATCH "documents/$D/" "$(setze "$alt" "$betrag" '"EUR13.50"')"
[ "$(lies test "documents/$D/" ".custom_fields[] | select(.field == $geprueft) | .value")" = true ] || schlecht "nach dem Pflegen ist der Beleg weiter geprüft"
# Ohne das Feld am Beleg darf es nur ungesetzt dazukommen.
klappt json test PATCH "documents/$H/" "$(jq -c --argjson f "$geprueft" '{custom_fields: map(select(.field != $f))}' <<< "$(felder "$H")")"
alt=$(felder "$H")
for wert in true '"true"' 1; do verboten json pflegen PATCH "documents/$H/" "$(setze "$alt" "$geprueft" "$wert")"; done
klappt json pflegen PATCH "documents/$H/" "$(setze "$alt" "$geprueft" false)"
[ ${#offen[@]} = 0 ] || schlecht "${offen[*]}"
gut "„geprüft“ setzt und nimmt nur ein Mensch, auch an geprüften Belegen bleibt das Pflegen möglich"

# Setzt ein Mensch den Haken, während „pflegen“ mit dem alten Stand speichert, gilt der Haken.
alt=$(felder "$H")
innen mensch_hakt "BELEG=$H" "FELD=$geprueft" > "$ARBEIT/mensch" &
mensch=$!
for _ in $(seq 60); do grep -q gesperrt "$ARBEIT/mensch" && break; sleep 0.5; done
grep -q gesperrt "$ARBEIT/mensch" || schlecht "der Mensch setzt den Haken"
verboten json pflegen PATCH "documents/$H/" "$(setze "$alt" "$geprueft" false)"
wait "$mensch" || schlecht "der Mensch speichert den Haken"
[ "$(lies test "documents/$H/" ".custom_fields[] | select(.field == $geprueft) | .value")" = true ] || offen+=("der gleichzeitig gesetzte Haken ist weg")
gut "ein gleichzeitig gesetzter Haken bleibt"

# Ein Hinweis gilt als Wort eines Menschen, und die Antwort darauf schreibt nur das Archiv selbst.
for name in 'Hinweis an Claude' 'Antwort von Claude'; do
    klappt json test POST custom_fields/ "{\"name\":\"$name\",\"data_type\":\"longtext\"}"; feld=$(jq .id "$ARBEIT/antwort")
    alt=$(felder "$S")
    for wert in '"Steuerfach ändern"' '" "' 0 false; do verboten json pflegen PATCH "documents/$S/" "$(setze "$alt" "$feld" "$wert")"; done
    klappt json pflegen PATCH "documents/$S/" "$(setze "$alt" "$feld" null)"
    klappt json test PATCH "documents/$S/" "$(setze "$alt" "$feld" '"Von einem Menschen"')"
    alt=$(felder "$S")
    for wert in '"Steuerfach ändern"' '"Von einem Menschen "' '""' null; do verboten json pflegen PATCH "documents/$S/" "$(setze "$alt" "$feld" "$wert")"; done
    grep -q "$name" "$ARBEIT/antwort" || schlecht "die Ablehnung nennt „$name“ ($(head -c 300 "$ARBEIT/antwort"))"
    klappt json pflegen PATCH "documents/$S/" "$(setze "$alt" "$betrag" '"EUR14.50"')"
    [ "$(lies test "documents/$S/" ".custom_fields[] | select(.field == $feld) | .value")" = "Von einem Menschen" ] || schlecht "„$name“ bleibt beim Pflegen stehen"
done
[ ${#offen[@]} = 0 ] || schlecht "${offen[*]}"
gut "Hinweis und Antwort ändert das Konto zum Pflegen nie, alles Übrige weiterhin"

klappt json test POST workflows/ '{"name":"Aufräumen","order":9,"enabled":true,"triggers":[{"type":3}],"actions":[{"type":6}]}'
gefahr=$(jq .id "$ARBEIT/antwort")
verboten json pflegen PATCH "documents/$D/" "{\"tags\":[$steuer]}"
klappt json test PATCH "workflows/$gefahr/" '{"enabled":false}'
klappt json pflegen PATCH "documents/$D/" "{\"tags\":[$steuer]}"
innen umbenennen KONTO=claude-pflegen NEU=harmlos
verboten json pflegen PATCH "documents/$D/" '{"content":"überschrieben"}'
innen umbenennen KONTO=harmlos NEU=claude-pflegen
[ ${#offen[@]} = 0 ] || schlecht "${offen[*]}"
[ "$(lies test documents/ .count)" = 3 ] || schlecht "alle Belege sind noch da"
for wer in lesen pflegen; do
    for pfad in "documents/$D/?format=api" "users/?format=api" "documents/?format=api"; do
        # Mit der unbekannten Fassung der Schnittstelle scheitert der Aufruf, bevor die Sperre an der Reihe ist.
        for art in text/html 'text/html; version=1'; do
            als $wer GET "$pfad" -H "Accept: $art" >/dev/null
            jq -e . "$ARBEIT/antwort" >/dev/null 2>&1 || schlecht "$wer bekommt keine Formulare mit fremden Namen ($pfad, $art)"
        done
    done
done
gut "ein Ablauf, der auf Änderungen hin löscht, sperrt das Pflegen; Umbenennen hebt die Sperre nicht auf"

printf 'user = "familie:%s"\n' "$KENNWORT" > "$ARBEIT/familie"
klappt json familie PATCH "documents/$D/" '{"title":"Dach 2025"}'
klappt als familie GET "documents/$D/" -H 'Accept: text/html'
grep -q '<html' "$ARBEIT/antwort" || schlecht "andere Konten behalten die Ansicht für Browser"
gut "andere Konten arbeiten wie bisher"

# Eine gelöschte Fassung eines vorhandenen Belegs, dazu ein gelöschter Beleg mit einer eigenen Fassung.
fassung() {
    klappt als test POST "documents/$1/update_version/" -F "document=@$2"
    for _ in $(seq 60); do
        neu=$(lies test "documents/$1/" "[.versions[].id | select(. != $1)] | max // empty")
        [ -z "$neu" ] || return 0
        sleep 2
    done
    schlecht "neue Fassung von Beleg $1"
}
fassung "$D" "$B/Spendenbescheinigung 2025.pdf"; weg=$neu
klappt als test DELETE "documents/$D/versions/$weg/"
klappt als test GET "documents/$D/download/?original=true&version=%2B$weg"
cmp -s "$ARBEIT/antwort" "$B/Spendenbescheinigung 2025.pdf" || schlecht "Gegenprobe: Paperless selbst gibt die gelöschte Fassung heraus"
for wer in lesen pflegen; do
    for angabe in "" "$weg" "%2B$weg" "%20$weg" "0_$weg" "$H" abc 9999999999 "$D&version=$weg" "$weg&version=$D"; do
        for teil in "" metadata/ preview/ thumb/ download/; do verboten als $wer GET "documents/$D/$teil?version=$angabe"; done
    done
    verboten als $wer GET "documents/$weg/download/"
    verboten als $wer GET "documents/?version=$D"
    # So ruft auch der MCP-Server ab: immer mit der Nummer der neuesten Fassung.
    for angabe in "" "&version=$D"; do
        klappt als $wer GET "documents/$D/metadata/?$angabe"
        klappt als $wer GET "documents/$D/download/?original=true$angabe"
        cmp -s "$ARBEIT/antwort" "$B/Dachreparatur.pdf" || schlecht "$wer liest weiter die aktuelle Fassung"
    done
done
fassung "$H" "$B/Lohnsteuerbescheinigung.pdf"
for wer in lesen pflegen; do
    klappt als $wer GET "documents/$H/download/?original=true&version=$neu"
    cmp -s "$ARBEIT/antwort" "$B/Lohnsteuerbescheinigung.pdf" || schlecht "$wer liest eine vorhandene Fassung"
done
klappt als test DELETE "documents/$H/"
for wer in lesen pflegen; do
    for pfad in "$neu/download/" "$neu/download/?version=$neu" "$H/download/?version=$neu"; do verboten als $wer GET "documents/$pfad"; done
done
[ ${#offen[@]} = 0 ] || schlecht "${offen[*]}"
for wer in lesen pflegen; do
    for teil in "" metadata/ preview/ thumb/ download/ "download/?version=$H"; do
        code=$(als $wer GET "documents/$H/$teil")
        [[ "$code" = 40[34] ]] || schlecht "$wer liest keine Belege aus dem Papierkorb ($teil → $code)"
    done
    [[ "$(als $wer GET "documents/$D/download/?version=$H")" = 40[34] ]] || schlecht "$wer liest auch auf Umwegen nichts aus dem Papierkorb"
done
gut "Belege im Papierkorb sind für beide Konten unlesbar"

konten widerrufen pflegen >/dev/null
[ "$(als pflegen GET documents/)" = 401 ] || schlecht "ein widerrufener Schlüssel gilt nicht mehr"
[ "$(als lesen GET documents/)" = 200 ] || schlecht "der andere Schlüssel gilt weiter"
gut "Schlüssel lassen sich einzeln widerrufen"

# --- Ohne passende Sperre kein Start ---
mkdir "$ARBEIT/fremd"
cp -r compose.yaml sperre einordnen steuerfelder hinweis "$ARBEIT/fremd/"
sed -i 's/^VERSION = .*/VERSION = "0.0.0"/' "$ARBEIT/fremd/sperre/apps.py"
fremd() { docker compose -p "$PROJEKT" -f "$ARBEIT/fremd/compose.yaml" --env-file "$KONF" "$@"; }
archiv rm -sf webserver >/dev/null 2>&1
if ausgabe=$(fremd run --rm --no-deps -T webserver python3 manage.py check 2>&1); then schlecht "mit einer Sperre für eine andere Version startet Paperless nicht"; fi
[[ "$ausgabe" == *"ist für Paperless 0.0.0 geprüft, hier läuft"* ]] || schlecht "Meldung zur falschen Version ($(tail -n 5 <<< "$ausgabe"))"
rm -r "$ARBEIT/fremd/sperre"
if fremd up -d --no-deps webserver >/dev/null 2>&1; then schlecht "ohne Sperre startet Paperless nicht"; fi
gut "ohne die Sperre oder mit einer für eine andere Version startet Paperless nicht"
echo "Alle Prüfungen bestanden."
