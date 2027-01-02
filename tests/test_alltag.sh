#!/usr/bin/env bash
# Die Alltagskonten im Wegwerf-Archiv: je Person eines, beide sehen und ändern dasselbe, nichts an der Verwaltung; dazu der zweite Faktor.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18797}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export ARCHIV_CONTAINER=$PROJEKT-webserver-1
konten() { scripts/konten.sh "$@"; }
# Ruft als test, anna, bert, lesen oder pflegen auf: Methode, Pfad, weitere Angaben für curl. Die Antwort steht danach in $ARBEIT/antwort.
als() {
    local wer=$1 methode=$2 pfad=$3; shift 3
    curl -sS -o "$ARBEIT/antwort" -w '%{http_code}' -X "$methode" -K "$ARBEIT/$wer" "$@" "$ADRESSE/api/$pfad"
}
json() { local wer=$1 methode=$2 pfad=$3 inhalt=$4; shift 4; als "$wer" "$methode" "$pfad" -H 'Content-Type: application/json' -d "$inhalt" "$@"; }
lies() { als "$1" GET "$2" >/dev/null; jq -r "$3" "$ARBEIT/antwort"; }
klappt() { local code; code=$("$@"); [[ "$code" = 2?? ]] || schlecht "geht: ${*:2:4} (Antwort $code: $(head -c 300 "$ARBEIT/antwort"))"; }
verboten() { local code; code=$("$@"); [ "$code" = 403 ] || schlecht "gesperrt: ${*:2:4} (Antwort $code)"; }
hochladen() { klappt als "$1" POST documents/post_document/ -F "document=@$2"; finde "$3" || schlecht "$2 wird eingelesen"; }
nummer() { frage "$1" | jq '.results[0].id'; }
# Python im Archiv, für Zustände, die sich über die Schnittstelle nicht herstellen lassen.
innen() { archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell' >/dev/null; }
# Der Webserver liest einen neuen Stand der Suche, den ein anderer Prozess geschrieben hat, erst kurz danach ein.
findet() {
    for _ in $(seq 40); do
        [ "$(lies "$1" "documents/?query=$2" .count)" = 1 ] && return 0
        sleep 0.5
    done
    return 1
}
# Legt das Kennwort so fest, wie es die Oberfläche tut: Verwalter, Benutzer, Kennwort.
kennwort_setzen() {
    local id
    id=$(lies test 'users/?page_size=50' ".results[] | select(.username == \"$1\") | .id")
    [ -n "$id" ] || schlecht "es gibt das Konto $1"
    printf 'user = "%s:%s"\n' "$1" "$NEU" > "$ARBEIT/$1"
    [ "$(als "$1" GET documents/)" = 401 ] || schlecht "ohne gesetztes Kennwort keine Anmeldung"
    klappt json test PATCH "users/$id/" "{\"password\":\"$NEU\"}"
}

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
hochladen test "$B/Stromvertrag.pdf" Ökostrom
hochladen test "$B/Haftpflicht Beitrag.pdf" Privathaftpflicht
S=$(nummer Ökostrom) H=$(nummer Privathaftpflicht)
klappt json test POST tags/ '{"name":"Garten"}'; garten=$(jq .id "$ARBEIT/antwort")
klappt json test POST saved_views/ '{"name":"Ansicht","filter_rules":[]}'; ansicht=$(jq .id "$ARBEIT/antwort")
klappt als test DELETE "documents/$H/"
konten einrichten >/dev/null || schlecht "Konten für Claude einrichten"
for wer in lesen pflegen; do
    konten schluessel $wer "$ARBEIT/schluessel-$wer" >/dev/null
    printf 'header = "Authorization: Token %s"\n' "$(cat "$ARBEIT/schluessel-$wer")" > "$ARBEIT/$wer"
done

# --- Einrichten ---
for falsch in claude-neu 'zwei Worte' test; do
    if konten alltag "$falsch" >/dev/null 2>&1; then schlecht "der Name „$falsch“ wird abgelehnt"; fi
done
if konten alltag >/dev/null 2>&1; then schlecht "ohne Namen geht es nicht"; fi
NEU=$(head -c 18 /dev/urandom | base64 | tr -d '/+=')
for person in anna bert; do
    ausgabe=$(konten alltag $person) || schlecht "Alltagskonto $person einrichten"
    [[ "$ausgabe" == *"neu: $person"* ]] || schlecht "das Konto ist neu ($ausgabe)"
    kennwort_setzen $person
done
konto=$(lies test 'users/?page_size=50' '.results[] | select(.username == "anna") | .id')
[ "$(lies test "users/$konto/" '"\(.is_superuser) \(.is_staff)"')" = "false false" ] || schlecht "das Konto hat keine Verwalterrechte"
if konten alltag Anna >/dev/null 2>&1; then schlecht "ein nur anders geschriebener Name legt kein zweites Konto an"; fi
gut "je Person ein Konto unter frei gewähltem Namen, ohne Kennwort, der Verwalter setzt es"

# --- Vorhandenes ---
[ "$(lies anna documents/ .count)" = 2 ] || schlecht "alle vorhandenen Belege sind sichtbar"
[ "$(lies anna 'documents/?query=%C3%96kostrom' .count)" = 1 ] || schlecht "die Suche findet Belege des Verwalters"
klappt als anna GET "saved_views/$ansicht/"
klappt json anna PATCH "documents/$S/" '{"title":"Strom 2025"}'
klappt json anna PATCH "tags/$garten/" '{"name":"Hof"}'
klappt als anna GET trash/
[ "$(jq .count "$ARBEIT/antwort")" = 1 ] || schlecht "der Papierkorb des Verwalters ist sichtbar"
klappt json anna POST trash/ "{\"action\":\"restore\",\"documents\":[$H]}"
klappt als anna DELETE "documents/$H/"
klappt json anna POST trash/ "{\"action\":\"empty\",\"documents\":[$H]}"
[ "$(lies test trash/ .count)" = 0 ] || schlecht "der Papierkorb ist leer"
gut "vorhandene Belege, Tags, Ansichten und der Papierkorb gehen an die Alltagskonten über"

# --- Alltag ---
hochladen anna "$B/Spendenbescheinigung 2025.pdf" Musterwald
N=$(lies anna 'documents/?query=Musterwald' '.results[0].id')
for art in tags document_types correspondents; do
    klappt json anna POST "$art/" '{"name":"Probe"}'; id=$(jq .id "$ARBEIT/antwort")
    klappt json anna PATCH "$art/$id/" '{"name":"Probe 2"}'
    klappt als anna DELETE "$art/$id/"
done
klappt json anna POST storage_paths/ '{"name":"Ablage","path":"{{ title }}"}'; id=$(jq .id "$ARBEIT/antwort")
klappt als anna DELETE "storage_paths/$id/"
klappt json anna POST custom_fields/ '{"name":"Zimmer","data_type":"string"}'; feld=$(jq .id "$ARBEIT/antwort")
klappt json anna PATCH "documents/$N/" "{\"custom_fields\":[{\"field\":$feld,\"value\":\"Keller\"}],\"tags\":[$garten]}"
klappt json anna PATCH "custom_fields/$feld/" '{"name":"Raum","data_type":"string"}'
klappt als anna DELETE "custom_fields/$feld/"
klappt json anna POST saved_views/ '{"name":"Meine","filter_rules":[]}'; id=$(jq .id "$ARBEIT/antwort")
klappt als anna DELETE "saved_views/$id/"
klappt json anna POST "documents/$N/notes/" '{"note":"Eine Notiz"}'; id=$(jq '.[0].id' "$ARBEIT/antwort")
klappt als anna DELETE "documents/$N/notes/?id=$id"
klappt json anna POST documents/bulk_edit/ "{\"documents\":[$N],\"method\":\"remove_tag\",\"parameters\":{\"tag\":$garten}}"
for pfad in "documents/$N/history/" "documents/$N/download/" "documents/$N/metadata/" "documents/$N/suggestions/" tasks/ ui_settings/ statistics/ profile/; do
    klappt als anna GET "$pfad"
done
klappt json anna POST ui_settings/ '{"settings":{"language":"de-de"}}'
klappt als anna DELETE "documents/$N/"
klappt json anna POST trash/ "{\"action\":\"restore\",\"documents\":[$N]}"
gut "hochladen, ändern, löschen, wiederherstellen, Felder, Ansichten und Notizen gehen"

# --- Eingangsweg: ohne Eigentümer, ohne erneutes Einrichten ---
mkdir "$ARBEIT/eingang"
cp "$B/Schornstein 2025.png" "$ARBEIT/eingang/"
scripts/importieren.sh "$ARBEIT/eingang" >/dev/null || schlecht "Import nach dem Einrichten"
finde Kehrarbeiten || schlecht "der neue Beleg wird eingelesen"
E=$(nummer Kehrarbeiten)
[ "$(lies test "documents/$E/" .owner)" = null ] || schlecht "Vorbedingung: der Beleg hat keinen Eigentümer"
[ "$(lies anna 'documents/?query=Kehrarbeiten' .count)" = 1 ] || schlecht "die Suche findet ihn für das Alltagskonto"
geprueft=$(lies anna 'custom_fields/?page_size=50' '.results[] | select(.name == "geprüft") | .id')
[ -n "$geprueft" ] || schlecht "es gibt das Feld geprüft"
felder=$(lies anna "documents/$E/" "{title: \"Schornsteinfeger\", custom_fields: ([.custom_fields[] | select(.field != $geprueft)] + [{field: $geprueft, value: true}])} | tostring")
klappt json anna PATCH "documents/$E/" "$felder"
[ "$(lies anna "documents/$E/" ".custom_fields[] | select(.field == $geprueft) | .value")" = true ] || schlecht "geprüft ist gesetzt"
printf 'from documents.models import Document, Note\nNote.objects.create(document=Document.objects.get(pk=%s), note="Claude: Betrag stimmt")\n' "$E" |
    archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell' >/dev/null
[ "$(lies anna "documents/$E/notes/" '.[0].note')" = "Claude: Betrag stimmt" ] || schlecht "die Notiz von Claude ist lesbar"
klappt als anna DELETE "documents/$E/"
klappt json anna POST trash/ "{\"action\":\"restore\",\"documents\":[$E]}"
klappt als anna GET "documents/$E/"
gut "ein Beleg aus dem Eingang ist ohne erneutes Einrichten bearbeitbar, samt geprüft, Notiz und Papierkorb"

# --- Verwaltung ---
for pfad in users/ groups/ config/ workflows/ mail_accounts/ mail_rules/ logs/ status/ share_links/; do verboten als anna GET "$pfad"; done
verboten json anna POST users/ '{"username":"zweites"}'
verboten json anna PATCH "users/$konto/" '{"is_superuser":true}'
verboten json anna POST groups/ '{"name":"neu","permissions":[]}'
verboten json anna PATCH config/1/ '{"app_title":"neu"}'
verboten json anna POST workflows/ '{"name":"Neu","order":2,"triggers":[{"type":3}],"actions":[{"type":6}]}'
gut "Benutzer, Einstellungen, Abläufe, Mail und Protokolle sind gesperrt"

# --- Claude ---
for wer in lesen pflegen; do
    for beleg in "$S" "$N"; do klappt als $wer GET "documents/$beleg/"; done
done
for beleg in "$S" "$N"; do
    felder=$(lies pflegen "documents/$beleg/" '{custom_fields} | tostring')
    klappt json pflegen PATCH "documents/$beleg/" "$felder"
done
gut "die Zugänge für Claude lesen und pflegen weiter, auch neue Belege"

# --- Gemeinsam: was Anna neu hochlädt oder anlegt, hat Bert, ohne neuen Aufruf ---
hochladen anna "$B/Lohnsteuerbescheinigung.pdf" Bruttoarbeitslohn
L=$(nummer Bruttoarbeitslohn)
[ "$(lies bert "documents/$L/" .owner)" = null ] || schlecht "ein neuer Beleg hat keinen Besitzer"
findet bert Bruttoarbeitslohn || schlecht "die Suche von Bert findet, was Anna hochlädt"
klappt json bert PATCH "documents/$L/" '{"title":"Gehaltsnachweis"}'
findet bert Gehaltsnachweis || schlecht "die Suche von Bert kennt den neuen Titel"
[ "$(lies anna "documents/$L/" .title)" = "Gehaltsnachweis" ] || schlecht "Anna sieht die Änderung"
klappt als bert DELETE "documents/$L/"
klappt json anna POST trash/ "{\"action\":\"restore\",\"documents\":[$L]}"
hochladen test "$B/Zahnarzt.jpg" Zahnarzt
K=$(nummer Zahnarzt)
for person in anna bert; do findet $person Zahnarzt || schlecht "$person findet, was der Verwalter hochlädt"; done
for art in tags document_types correspondents storage_paths saved_views; do
    case $art in
        storage_paths) inhalt='{"name":"Gemeinsam","path":"{{ title }}"}' ;;
        saved_views) inhalt='{"name":"Gemeinsam","filter_rules":[]}' ;;
        *) inhalt='{"name":"Gemeinsam"}' ;;
    esac
    klappt json anna POST "$art/" "$inhalt"; id=$(jq .id "$ARBEIT/antwort")
    klappt als bert GET "$art/$id/"
    klappt json bert PATCH "$art/$id/" '{"name":"Gemeinsam 2"}'
    if [ $art != saved_views ]; then
        code=$(json bert POST "$art/" "$(jq -c '.name = "Gemeinsam 2"' <<< "$inhalt")")
        [ "$code" = 400 ] || schlecht "ein vorhandener Name bei $art gibt eine Meldung (Antwort $code)"
    fi
    klappt als bert DELETE "$art/$id/"
done
gut "was Anna hochlädt oder anlegt, sieht, sucht, ändert und löscht Bert, ohne erneuten Aufruf"

# --- Feste Ansichten ---
namen_zu() { lies "$1" 'saved_views/?page_size=100' "[.results[] | {(.id | tostring): .name}] | add"; }
# Die Namen auf der Startseite oder in der Seitenleiste eines Kontos, in ihrer Reihenfolge.
sichtbar() {
    local namen; namen=$(namen_zu "$1")
    lies "$1" ui_settings/ ".settings.saved_views.$2_views_visible_ids // [] | .[]" |
        jq -rn --argjson n "$namen" '[inputs | $n[tostring]] | join(",")'
}
start="Fristen – nächste 60 Tage,Eingang – bitte prüfen"
alle="$start,Steuer 2026,Für den Steuerberater,Ohne Absender oder Art,Handwerker ohne Lohnanteil"
# anna hat ihre Einstellungen oben selbst gespeichert, sie bleiben dabei stehen.
scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung noch einmal"
for person in anna bert; do
    [ "$(sichtbar $person dashboard)" = "$start" ] || schlecht "$person: Startseite ($(sichtbar $person dashboard))"
    [ "$(sichtbar $person sidebar)" = "$alle" ] || schlecht "$person: Seitenleiste ($(sichtbar $person sidebar))"
done
[ "$(lies anna ui_settings/ .settings.language)" = de-de ] || schlecht "eigene Einstellungen bleiben"
konten alltag carla >/dev/null || schlecht "späteres Alltagskonto"
kennwort_setzen carla
[ "$(sichtbar carla dashboard)" = "$start" ] || schlecht "ein später angelegtes Konto hat die Startseite"
[ "$(sichtbar carla sidebar)" = "$alle" ] || schlecht "ein später angelegtes Konto hat die Seitenleiste"
# So speichert die Oberfläche, wenn jemand etwas ausblendet: alle Einstellungen zurück, eine Liste gekürzt.
klappt json anna POST ui_settings/ "$(lies anna ui_settings/ '.settings.saved_views.dashboard_views_visible_ids |= .[1:] | {settings} | tostring')"
scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung nach dem Ausblenden"
konten alltag anna >/dev/null || schlecht "Konto nach dem Ausblenden"
[ "$(sichtbar anna dashboard)" = "Eingang – bitte prüfen" ] || schlecht "Ausgeblendetes bleibt weg ($(sichtbar anna dashboard))"
[ "$(sichtbar bert dashboard)" = "$start" ] || schlecht "bert behält seine Startseite"
gut "jedes Alltagskonto hat Startseite und Seitenleiste, auch ein späteres; Ausgeblendetes bleibt weg"

# --- Vorschläge beim Öffnen ---
quelle() { lies "$1" ui_settings/ .settings.document_editing.suggestion_source; }
for person in anna bert carla test; do
    [ "$(quelle $person)" = both ] || schlecht "$person sieht beim Öffnen auch die Vorschläge des eingebauten Lernens ($(quelle $person))"
done
klappt json anna POST ui_settings/ "$(lies anna ui_settings/ '.settings.document_editing.suggestion_source = "ai" | {settings} | tostring')"
scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung nach eigener Wahl der Vorschläge"
konten alltag anna >/dev/null || schlecht "Konto nach eigener Wahl der Vorschläge"
[ "$(quelle anna)" = ai ] || schlecht "die eigene Wahl der Vorschläge bleibt ($(quelle anna))"
# Wie vor dem ersten Umstellen: bert hat nur das Lernen gewählt, bei carla ist der Abschnitt leer.
innen <<'EOF'
from documents.models import UiSettings
for name, wert in {"bert": {"suggestion_source": "ml"}, "carla": None}.items():
    eintrag = UiSettings.objects.get(user__username=name)
    del eintrag.settings["steuerarchiv_vorschlaege"]
    eintrag.settings["document_editing"] = wert
    eintrag.save()
EOF
scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung bei leerem Abschnitt der Einstellungen"
[ "$(quelle bert)" = ml ] || schlecht "wer nur das Lernen gewählt hat, behält es ($(quelle bert))"
[ "$(quelle carla)" = both ] || schlecht "ein leerer Abschnitt wird ergänzt ($(quelle carla))"
gut "jedes Alltagskonto und der Verwalter sehen beim Öffnen die Vorschläge des Lernens und von Claude; eine eigene Wahl bleibt"

# --- Ein Konto sperren ---
anzahl=$(lies bert documents/ .count)
klappt json test PATCH "users/$konto/" '{"is_active":false}'
[ "$(als anna GET documents/)" = 401 ] || schlecht "das gesperrte Konto kommt nicht mehr hinein"
[ "$(lies bert documents/ .count)" = "$anzahl" ] || schlecht "das andere Konto sieht weiter alles"
klappt json bert PATCH "documents/$L/" '{"title":"Lohn"}'
klappt json test PATCH "users/$konto/" '{"is_active":true}'
klappt als anna GET documents/
gut "ein Konto zu sperren lässt das andere unberührt"

# --- Noch einmal ---
# So bleibt es nach einem abgebrochenen Lauf: ohne Besitzer, die Suche weiß es noch nicht.
verwalter=$(lies test 'users/?page_size=50' '.results[] | select(.username == "test") | .id')
klappt json test PATCH "documents/$K/" "{\"owner\":$verwalter}"
[ "$(lies anna 'documents/?query=Zahnarzt' .count)" = 0 ] || schlecht "Vorbedingung: der Beleg ist für Anna nicht da"
printf 'from documents.models import Document\nDocument.objects.filter(pk=%s).update(owner=None)\n' "$K" | innen
meldung=$(konten alltag anna 2>&1) || schlecht "zweiter Lauf endet ohne Fehler: $meldung"
[ "$meldung" = "Das Alltagskonto ist eingerichtet." ] || schlecht "zweites Einrichten legt nichts an"
findet anna Zahnarzt || schlecht "noch einmal aufgerufen holt die Suche Liegengebliebenes nach"
klappt json test PATCH "documents/$S/" '{"title":"Strom"}'
gut "noch einmal aufgerufen holt es Liegengebliebenes nach, das Kennwort bleibt, der Verwalter arbeitet weiter"

# Umstieg: Was früher einem einzelnen Alltagskonto gehörte, haben danach alle.
konten alltag alltag >/dev/null || schlecht "Konto „alltag“"
alt=$(lies test 'users/?page_size=50' '.results[] | select(.username == "alltag") | .id')
klappt json test PATCH "documents/$K/" "{\"owner\":$alt}"
printf 'from documents.models import Tag\nTag.objects.create(name="Alt", owner_id=%s)\n' "$alt" | innen
[ "$(lies bert 'tags/?name__iexact=Alt' .count)" = 0 ] || schlecht "Vorbedingung: Bert sieht das Alte nicht"
konten alltag bert >/dev/null || schlecht "Umstieg"
[ "$(lies test "documents/$K/" .owner)" = null ] || schlecht "Belege des früheren Kontos haben alle"
[ "$(lies bert 'tags/?name__iexact=Alt' .count)" = 1 ] || schlecht "Tags des früheren Kontos haben alle"
gut "was einem früheren Alltagskonto gehörte, geht an alle über"
klappt json test PATCH "users/$konto/" '{"is_superuser":true}'
if konten alltag anna >/dev/null 2>&1; then schlecht "ein Verwalterkonto bleibt unangetastet"; fi
[ "$(lies test "users/$konto/" .is_superuser)" = true ] || schlecht "es behält seine Rechte"
klappt json test PATCH "users/$konto/" '{"is_superuser":false}'
# Doppelt kann nur entstehen, was nicht über die Schnittstelle angelegt wurde.
printf 'from documents.models import Tag\nfrom django.contrib.auth.models import User\nTag.objects.create(name="Hof", owner=User.objects.get(username="test"))\n' | innen
doppelt=$(lies test 'tags/?page_size=100' '.results[] | select(.name == "Hof" and .owner != null) | .id')
[ -n "$doppelt" ] || schlecht "Vorbedingung: der Name ist doppelt"
if meldung=$(konten alltag anna 2>&1); then schlecht "ein doppelter Name bricht ab"; fi
[[ "$meldung" == *"Hof"* ]] || schlecht "die Meldung nennt den Namen ($meldung)"
[ "$(lies test "tags/$doppelt/" .owner)" != null ] || schlecht "dann ändert sich nichts"
klappt als test DELETE "tags/$doppelt/"
gut "Verwalterkonten und doppelte Namen werden abgelehnt"

# --- Zweiter Faktor ---
code_zu() { python3 -c 'import base64,hmac,struct,sys,time
k=sys.argv[1]; k=base64.b32decode(k+"="*(-len(k)%8))
h=hmac.new(k,struct.pack(">Q",int(time.time())//30),"sha1").digest(); o=h[-1]&15
print("%06d"%((struct.unpack(">I",h[o:o+4])[0]&0x7fffffff)%10**6))' "$1"; }
# Name und Kennwort, dazu freiwillig der Code, gegen einen Schlüssel.
token() {
    jq -n --arg k "$NEU" --arg c "${1:-}" '{username: "anna", password: $k} + (if $c == "" then {} else {code: $c} end)' |
        curl -sS -o "$ARBEIT/antwort" -w '%{http_code}' -H 'Content-Type: application/json' -d @- "$ADRESSE/api/token/"
}
klappt token
printf 'header = "Authorization: Token %s"\n' "$(jq -r .token "$ARBEIT/antwort")" > "$ARBEIT/telefon"
klappt als anna GET profile/totp/
geheim=$(jq -r .secret "$ARBEIT/antwort")
klappt json anna POST profile/totp/ "{\"secret\":\"$geheim\",\"code\":\"$(code_zu "$geheim")\"}"
[ "$(jq '"\(.success) \(.recovery_codes | length)"' -r "$ARBEIT/antwort")" = "true 10" ] || schlecht "zweiter Faktor mit zehn Notfallcodes"
notfall=$(jq -r '.recovery_codes[0]' "$ARBEIT/antwort")
[ "$(als anna GET documents/)" = 401 ] || schlecht "Name und Kennwort allein reichen nicht mehr"
[ "$(token)" = 400 ] || schlecht "ohne Code kein Schlüssel"
[ "$(token 000000)" = 400 ] || schlecht "mit falschem Code kein Schlüssel"
klappt token "$(code_zu "$geheim")"
# Notfallcodes gelten nur bei der Anmeldung im Browser, nicht für Apps.
[ "$(token "$notfall")" = 400 ] || schlecht "ein Notfallcode gibt Apps keinen Schlüssel"
klappt als telefon GET documents/
[ "$(als lesen GET documents/)" = 200 ] || schlecht "Claude braucht keinen Code"
konten alltag anna >/dev/null
# Nicht über /api/token/: Dort bremst Paperless nach wenigen Versuchen je Minute.
[ "$(als anna GET documents/)" = 401 ] || schlecht "erneutes Einrichten lässt den zweiten Faktor stehen"
klappt als test POST "users/$konto/deactivate_totp/"
klappt als anna GET documents/
gut "mit zweitem Faktor braucht die Anmeldung den Code, bestehende Schlüssel gelten weiter, der Verwalter kann zurücksetzen"

# --- Verwalter selbst ausgesperrt ---
verwalter=$(lies test 'users/?page_size=50' '.results[] | select(.username == "test") | .id')
anzahl=$(lies test documents/ .count)
klappt als test GET profile/totp/
geheim=$(jq -r .secret "$ARBEIT/antwort")
klappt json test POST profile/totp/ "{\"secret\":\"$geheim\",\"code\":\"$(code_zu "$geheim")\"}"
[ "$(als test GET documents/)" = 401 ] || schlecht "Vorbedingung: der Verwalter braucht den zweiten Faktor"

# --- Verwalterkonto umbenennen ---
# Ein Schlüssel an der Anmeldung vorbei: Ein eben benutzter Code gilt nicht noch einmal, und /api/token/ bremst hier schon.
printf 'from django.contrib.auth.models import User\nfrom rest_framework.authtoken.models import Token\nprint(Token.objects.get_or_create(user=User.objects.get(username="test"))[0].key)\n' |
    archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell --no-imports' > "$ARBEIT/token"
printf 'header = "Authorization: Token %s"\n' "$(cat "$ARBEIT/token")" > "$ARBEIT/wartung"
stand() {
    lies wartung "users/$verwalter/" '"\(.is_superuser) \(.is_staff) \(.is_active) \(.is_mfa_enabled)"'
    lies wartung 'documents/?page_size=100' '[.results[] | "\(.id):\(.owner)"] | sort | join(",")'
}
vorher=$(stand)
klappt json wartung PATCH "users/$verwalter/" '{"username":"admin"}'
[ "$(stand)" = "$vorher" ] || schlecht "Belege, Rechte und zweiter Faktor bleiben beim Umbenennen"
printf 'user = "admin:%s"\n' "$KENNWORT" > "$ARBEIT/admin"
[ "$(als admin GET documents/)" = 401 ] || schlecht "auch unter neuem Namen braucht es den zweiten Faktor"
for wer in lesen pflegen; do klappt als $wer GET "documents/$S/"; done
felder=$(lies pflegen "documents/$S/" '{custom_fields} | tostring')
klappt json pflegen PATCH "documents/$S/" "$felder"
ausgabe=$(konten alltag test) || schlecht "Alltagskonto unter dem frei gewordenen Namen"
[[ "$ausgabe" == *"neu: test"* ]] || schlecht "es ist ein neues Konto ($ausgabe)"
neues=$(lies wartung 'users/?page_size=50' '.results[] | select(.username == "test") | "\(.id) \(.is_superuser) \(.is_mfa_enabled)"')
[[ "$neues" != "$verwalter "* && "$neues" == *" false false" ]] || schlecht "es erbt nichts vom Verwalterkonto ($neues)"
klappt json wartung PATCH "users/${neues%% *}/" "{\"password\":\"$NEU\"}"
printf 'user = "test:%s"\n' "$NEU" > "$ARBEIT/test"
[ "$(lies test documents/ .count)" = "$(lies wartung documents/ .count)" ] || schlecht "es sieht alle Belege"
verboten als test GET users/
gut "das Verwalterkonto lässt sich umbenennen, unter dem alten Namen entsteht ein Alltagskonto"
# Der Weg aus der README: ein zweites Verwalterkonto, abschalten, wieder löschen.
# shellcheck disable=SC2016
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && read -r DJANGO_SUPERUSER_PASSWORD &&
    export DJANGO_SUPERUSER_PASSWORD && s6-setuidgid paperless python3 manage.py createsuperuser \
    --noinput --username ersatz --email ersatz@example.com' <<< "$NEU" >/dev/null
printf 'user = "ersatz:%s"\n' "$NEU" > "$ARBEIT/ersatz"
klappt als ersatz POST "users/$verwalter/deactivate_totp/"
[ "$(als admin GET documents/)" = 200 ] || schlecht "der Verwalter kommt wieder ohne Code hinein"
ersatz=$(lies admin 'users/?page_size=50' '.results[] | select(.username == "ersatz") | .id')
klappt als admin DELETE "users/$ersatz/"
[ "$(als ersatz GET documents/)" = 401 ] || schlecht "das zweite Konto ist weg"
[ "$(lies admin documents/ .count)" = "$anzahl" ] || schlecht "alle Belege sind noch da"
gut "auch der Verwalter kommt über ein zweites Konto zurück"
echo "Alle Prüfungen bestanden."
