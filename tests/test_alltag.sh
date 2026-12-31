#!/usr/bin/env bash
# Das Alltagskonto im Wegwerf-Archiv: kann alles mit Belegen, nichts an der Verwaltung; dazu der zweite Faktor.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18797}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export ARCHIV_CONTAINER=$PROJEKT-webserver-1
konten() { scripts/konten.sh "$@"; }
# Ruft als test, alltag, lesen oder pflegen auf: Methode, Pfad, weitere Angaben für curl. Die Antwort steht danach in $ARBEIT/antwort.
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
ausgabe=$(konten alltag) || schlecht "Alltagskonto einrichten"
[[ "$ausgabe" == *"neu: alltag"* ]] || schlecht "das Konto ist neu ($ausgabe)"
konto=$(lies test 'users/?page_size=50' '.results[] | select(.username == "alltag") | .id')
[ -n "$konto" ] || schlecht "es gibt das Konto alltag"
[ "$(lies test "users/$konto/" '"\(.is_superuser) \(.is_staff)"')" = "false false" ] || schlecht "das Konto hat keine Verwalterrechte"
NEU=$(head -c 18 /dev/urandom | base64 | tr -d '/+=')
printf 'user = "alltag:%s"\n' "$NEU" > "$ARBEIT/alltag"
[ "$(als alltag GET documents/)" = 401 ] || schlecht "ohne gesetztes Kennwort keine Anmeldung"
# So setzt es die Oberfläche: Verwalter, Benutzer, Kennwort.
klappt json test PATCH "users/$konto/" "{\"password\":\"$NEU\"}"
gut "das Konto entsteht ohne Kennwort, der Verwalter setzt es"

# --- Vorhandenes ---
[ "$(lies alltag documents/ .count)" = 2 ] || schlecht "alle vorhandenen Belege sind sichtbar"
[ "$(lies alltag 'documents/?query=%C3%96kostrom' .count)" = 1 ] || schlecht "die Suche findet Belege des Verwalters"
klappt als alltag GET "saved_views/$ansicht/"
klappt json alltag PATCH "documents/$S/" '{"title":"Strom 2025"}'
klappt json alltag PATCH "tags/$garten/" '{"name":"Hof"}'
klappt als alltag GET trash/
[ "$(jq .count "$ARBEIT/antwort")" = 1 ] || schlecht "der Papierkorb des Verwalters ist sichtbar"
klappt json alltag POST trash/ "{\"action\":\"restore\",\"documents\":[$H]}"
klappt als alltag DELETE "documents/$H/"
klappt json alltag POST trash/ "{\"action\":\"empty\",\"documents\":[$H]}"
[ "$(lies test trash/ .count)" = 0 ] || schlecht "der Papierkorb ist leer"
gut "vorhandene Belege, Tags, Ansichten und der Papierkorb gehen ganz ins Alltagskonto"

# --- Alltag ---
hochladen alltag "$B/Spendenbescheinigung 2025.pdf" Musterwald
N=$(lies alltag 'documents/?query=Musterwald' '.results[0].id')
for art in tags document_types correspondents; do
    klappt json alltag POST "$art/" '{"name":"Probe"}'; id=$(jq .id "$ARBEIT/antwort")
    klappt json alltag PATCH "$art/$id/" '{"name":"Probe 2"}'
    klappt als alltag DELETE "$art/$id/"
done
klappt json alltag POST storage_paths/ '{"name":"Ablage","path":"{{ title }}"}'; id=$(jq .id "$ARBEIT/antwort")
klappt als alltag DELETE "storage_paths/$id/"
klappt json alltag POST custom_fields/ '{"name":"Zimmer","data_type":"string"}'; feld=$(jq .id "$ARBEIT/antwort")
klappt json alltag PATCH "documents/$N/" "{\"custom_fields\":[{\"field\":$feld,\"value\":\"Keller\"}],\"tags\":[$garten]}"
klappt json alltag PATCH "custom_fields/$feld/" '{"name":"Raum","data_type":"string"}'
klappt als alltag DELETE "custom_fields/$feld/"
klappt json alltag POST saved_views/ '{"name":"Meine","filter_rules":[]}'; id=$(jq .id "$ARBEIT/antwort")
klappt als alltag DELETE "saved_views/$id/"
klappt json alltag POST "documents/$N/notes/" '{"note":"Eine Notiz"}'; id=$(jq '.[0].id' "$ARBEIT/antwort")
klappt als alltag DELETE "documents/$N/notes/?id=$id"
klappt json alltag POST documents/bulk_edit/ "{\"documents\":[$N],\"method\":\"remove_tag\",\"parameters\":{\"tag\":$garten}}"
for pfad in "documents/$N/history/" "documents/$N/download/" "documents/$N/metadata/" "documents/$N/suggestions/" tasks/ ui_settings/ statistics/ profile/; do
    klappt als alltag GET "$pfad"
done
klappt json alltag POST ui_settings/ '{"settings":{"language":"de-de"}}'
klappt als alltag DELETE "documents/$N/"
klappt json alltag POST trash/ "{\"action\":\"restore\",\"documents\":[$N]}"
gut "hochladen, ändern, löschen, wiederherstellen, Felder, Ansichten und Notizen gehen"

# --- Eingangsweg: ohne Eigentümer, ohne erneutes Einrichten ---
mkdir "$ARBEIT/eingang"
cp "$B/Schornstein 2025.png" "$ARBEIT/eingang/"
scripts/importieren.sh "$ARBEIT/eingang" >/dev/null || schlecht "Import nach dem Einrichten"
finde Kehrarbeiten || schlecht "der neue Beleg wird eingelesen"
E=$(nummer Kehrarbeiten)
[ "$(lies test "documents/$E/" .owner)" = null ] || schlecht "Vorbedingung: der Beleg hat keinen Eigentümer"
[ "$(lies alltag 'documents/?query=Kehrarbeiten' .count)" = 1 ] || schlecht "die Suche findet ihn für das Alltagskonto"
geprueft=$(lies alltag 'custom_fields/?page_size=50' '.results[] | select(.name == "geprüft") | .id')
[ -n "$geprueft" ] || schlecht "es gibt das Feld geprüft"
felder=$(lies alltag "documents/$E/" "{title: \"Schornsteinfeger\", custom_fields: ([.custom_fields[] | select(.field != $geprueft)] + [{field: $geprueft, value: true}])} | tostring")
klappt json alltag PATCH "documents/$E/" "$felder"
[ "$(lies alltag "documents/$E/" ".custom_fields[] | select(.field == $geprueft) | .value")" = true ] || schlecht "geprüft ist gesetzt"
printf 'from documents.models import Document, Note\nNote.objects.create(document=Document.objects.get(pk=%s), note="Claude: Betrag stimmt")\n' "$E" |
    archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell' >/dev/null
[ "$(lies alltag "documents/$E/notes/" '.[0].note')" = "Claude: Betrag stimmt" ] || schlecht "die Notiz von Claude ist lesbar"
klappt als alltag DELETE "documents/$E/"
klappt json alltag POST trash/ "{\"action\":\"restore\",\"documents\":[$E]}"
klappt als alltag GET "documents/$E/"
gut "ein Beleg aus dem Eingang ist ohne erneutes Einrichten bearbeitbar, samt geprüft, Notiz und Papierkorb"

# --- Verwaltung ---
for pfad in users/ groups/ config/ workflows/ mail_accounts/ mail_rules/ logs/ status/ share_links/; do verboten als alltag GET "$pfad"; done
verboten json alltag POST users/ '{"username":"zweites"}'
verboten json alltag PATCH "users/$konto/" '{"is_superuser":true}'
verboten json alltag POST groups/ '{"name":"neu","permissions":[]}'
verboten json alltag PATCH config/1/ '{"app_title":"neu"}'
verboten json alltag POST workflows/ '{"name":"Neu","order":2,"triggers":[{"type":3}],"actions":[{"type":6}]}'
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

# --- Noch einmal ---
hochladen test "$B/Lohnsteuerbescheinigung.pdf" Bruttoarbeitslohn
L=$(nummer Bruttoarbeitslohn)
# So bleibt es nach einem abgebrochenen Lauf: Der Beleg gehört schon dem Konto, die Suche weiß es noch nicht.
hochladen test "$B/Zahnarzt.jpg" Zahnarzt
K=$(nummer Zahnarzt)
printf 'from documents.models import Document\nfrom django.contrib.auth.models import User\nDocument.objects.filter(pk=%s).update(owner=User.objects.get(username="alltag"))\n' "$K" |
    archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell' >/dev/null
[ "$(lies alltag 'documents/?query=Zahnarzt' .count)" = 0 ] || schlecht "Vorbedingung: die Suche kennt den neuen Eigentümer noch nicht"
meldung=$(konten alltag 2>&1) || schlecht "zweiter Lauf endet ohne Fehler: $meldung"
[ "$meldung" = "Das Alltagskonto ist eingerichtet." ] || schlecht "zweites Einrichten legt nichts an"
# Der Webserver liest einen neuen Stand der Suche, den ein anderer Prozess geschrieben hat, erst kurz danach ein.
for _ in $(seq 20); do
    [ "$(lies alltag 'documents/?query=Zahnarzt' .count)" = 1 ] && break
    sleep 0.5
done
[ "$(lies alltag 'documents/?query=Zahnarzt' .count)" = 1 ] || schlecht "noch einmal aufgerufen holt die Suche Liegengebliebenes nach"
klappt als alltag DELETE "documents/$L/"
klappt als test GET "documents/$S/"
klappt json test PATCH "documents/$S/" '{"title":"Strom"}'
gut "noch einmal aufgerufen holt es Neues herüber, das Kennwort bleibt, der Verwalter arbeitet weiter"

klappt json test PATCH "users/$konto/" '{"is_superuser":true}'
if konten alltag >/dev/null 2>&1; then schlecht "ein Verwalterkonto namens alltag bleibt unangetastet"; fi
[ "$(lies test "users/$konto/" .is_superuser)" = true ] || schlecht "es behält seine Rechte"
klappt json test PATCH "users/$konto/" '{"is_superuser":false}'
klappt json test POST tags/ '{"name":"Hof"}'; doppelt=$(jq .id "$ARBEIT/antwort")
if meldung=$(konten alltag 2>&1); then schlecht "ein doppelter Name bricht ab"; fi
[[ "$meldung" == *"Hof"* ]] || schlecht "die Meldung nennt den Namen ($meldung)"
[ "$(lies test "tags/$doppelt/" .owner)" != "$konto" ] || schlecht "dann ändert sich nichts"
klappt als test DELETE "tags/$doppelt/"
gut "Verwalterkonto gleichen Namens und doppelte Namen werden abgelehnt"

# --- Zweiter Faktor ---
code_zu() { python3 -c 'import base64,hmac,struct,sys,time
k=sys.argv[1]; k=base64.b32decode(k+"="*(-len(k)%8))
h=hmac.new(k,struct.pack(">Q",int(time.time())//30),"sha1").digest(); o=h[-1]&15
print("%06d"%((struct.unpack(">I",h[o:o+4])[0]&0x7fffffff)%10**6))' "$1"; }
# Name und Kennwort, dazu freiwillig der Code, gegen einen Schlüssel.
token() {
    jq -n --arg k "$NEU" --arg c "${1:-}" '{username: "alltag", password: $k} + (if $c == "" then {} else {code: $c} end)' |
        curl -sS -o "$ARBEIT/antwort" -w '%{http_code}' -H 'Content-Type: application/json' -d @- "$ADRESSE/api/token/"
}
klappt token
printf 'header = "Authorization: Token %s"\n' "$(jq -r .token "$ARBEIT/antwort")" > "$ARBEIT/telefon"
klappt als alltag GET profile/totp/
geheim=$(jq -r .secret "$ARBEIT/antwort")
klappt json alltag POST profile/totp/ "{\"secret\":\"$geheim\",\"code\":\"$(code_zu "$geheim")\"}"
[ "$(jq '"\(.success) \(.recovery_codes | length)"' -r "$ARBEIT/antwort")" = "true 10" ] || schlecht "zweiter Faktor mit zehn Notfallcodes"
notfall=$(jq -r '.recovery_codes[0]' "$ARBEIT/antwort")
[ "$(als alltag GET documents/)" = 401 ] || schlecht "Name und Kennwort allein reichen nicht mehr"
[ "$(token)" = 400 ] || schlecht "ohne Code kein Schlüssel"
[ "$(token 000000)" = 400 ] || schlecht "mit falschem Code kein Schlüssel"
klappt token "$(code_zu "$geheim")"
# Notfallcodes gelten nur bei der Anmeldung im Browser, nicht für Apps.
[ "$(token "$notfall")" = 400 ] || schlecht "ein Notfallcode gibt Apps keinen Schlüssel"
klappt als telefon GET documents/
[ "$(als lesen GET documents/)" = 200 ] || schlecht "Claude braucht keinen Code"
konten alltag >/dev/null
# Nicht über /api/token/: Dort bremst Paperless nach wenigen Versuchen je Minute.
[ "$(als alltag GET documents/)" = 401 ] || schlecht "erneutes Einrichten lässt den zweiten Faktor stehen"
klappt als test POST "users/$konto/deactivate_totp/"
klappt als alltag GET documents/
gut "mit zweitem Faktor braucht die Anmeldung den Code, bestehende Schlüssel gelten weiter, der Verwalter kann zurücksetzen"

# --- Verwalter selbst ausgesperrt ---
verwalter=$(lies test 'users/?page_size=50' '.results[] | select(.username == "test") | .id')
anzahl=$(lies test documents/ .count)
klappt als test GET profile/totp/
geheim=$(jq -r .secret "$ARBEIT/antwort")
klappt json test POST profile/totp/ "{\"secret\":\"$geheim\",\"code\":\"$(code_zu "$geheim")\"}"
[ "$(als test GET documents/)" = 401 ] || schlecht "Vorbedingung: der Verwalter braucht den zweiten Faktor"
# Der Weg aus der README: ein zweites Verwalterkonto, abschalten, wieder löschen.
# shellcheck disable=SC2016
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && read -r DJANGO_SUPERUSER_PASSWORD &&
    export DJANGO_SUPERUSER_PASSWORD && s6-setuidgid paperless python3 manage.py createsuperuser \
    --noinput --username ersatz --email ersatz@example.com' <<< "$NEU" >/dev/null
printf 'user = "ersatz:%s"\n' "$NEU" > "$ARBEIT/ersatz"
klappt als ersatz POST "users/$verwalter/deactivate_totp/"
klappt als test GET documents/
ersatz=$(lies test 'users/?page_size=50' '.results[] | select(.username == "ersatz") | .id')
klappt als test DELETE "users/$ersatz/"
[ "$(als ersatz GET documents/)" = 401 ] || schlecht "das zweite Konto ist weg"
[ "$(lies test documents/ .count)" = "$anzahl" ] || schlecht "alle Belege sind noch da"
gut "auch der Verwalter kommt über ein zweites Konto zurück"
echo "Alle Prüfungen bestanden."
