#!/usr/bin/env bash
# Hinweise an Claude am Beleg und seine Antworten im Wegwerf-Archiv. Statt claude antwortet ein Ersatzprogramm.
# Das Nachholen stößt der Test selbst an. So ist sicher, dass alles andere der sofortige Start erledigt.
# Zwei unabhängige Teile:
#   test_hinweis.sh antworten   Wirkung und Antwort, Rückfrage, Geprüftes und von Hand Eingetragenes
#   test_hinweis.sh ausfall     Gleichzeitiges, wer Hinweise geben darf, Störungen
set -euo pipefail
cd "$(dirname "$0")/.."

TEIL=${1:-}
case "$TEIL" in
    antworten) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18781} BELEGE='KENNWORTFACH KENNWORTVIEL KENNWORTUNKLAR KENNWORTGEPRUEFT KENNWORTMITTEN KENNWORTHAND KENNWORTJAHR' ;;
    ausfall) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18783} BELEGE='KENNWORTDOPPELT KENNWORTNEUER KENNWORTFREMD KENNWORTKAPUTT' ;;
    *) echo "Aufruf: test_hinweis.sh antworten|ausfall" >&2; exit 1 ;;
esac
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export COMPOSE_FILE=compose.yaml:compose.vermittler.yaml:$ARBEIT/zusatz.yaml ARCHIV_KI=true ARCHIV_CONTAINER=$PROJEKT-webserver-1
P=$ARBEIT/protokoll
HINWEIS='Hinweis an Claude' ANTWORT='Antwort von Claude'
# api <Konto> <Pfad> <weitere Angaben für curl>
api() { local wer=$1 pfad=$2; shift 2; curl -sS --fail-with-body -K "$ARBEIT/$wer" -H 'Content-Type: application/json' "$@" "$ADRESSE/api/$pfad"; }
beleg() { api test 'documents/?page_size=100' | jq --arg wort "$1" '.results[] | select(.content | contains($wort))'; }
nummer() { beleg "$1" | jq .id; }
kennung() { jq --arg name "$1" '.results[] | select(.name == $name) | .id' "$ARBEIT/felder"; }
# Der Wert eines Felds, bei einer Auswahl ihr Name, „-“ für leer.
wert() {
    beleg "$1" | jq -r --argjson nr "$(kennung "$2")" --slurpfile f "$ARBEIT/felder" '
        .custom_fields[] | select(.field == $nr) | .value as $w | ($f[0].results[] | select(.id == $nr)) as $feld |
        if $w == null or $w == "" then "-" elif $feld.data_type == "select" then ($feld.extra_data.select_options[] | select(.id == $w) | .label) else $w end'
}
# setze <Konto> <Kennwort> <Feld> <Wert als JSON>
setze() {
    api "$1" "documents/$(nummer "$2")/" -X PATCH -d "$(beleg "$2" | jq --argjson feld "$(kennung "$3")" --argjson wert "$4" \
        '{custom_fields: [.custom_fields[] | if .field == $feld then .value = $wert else . end]}')" >/dev/null || schlecht "„$3“ setzen"
}
hinweis() { setze anna "$1" "$HINWEIS" "$(jq -n --arg text "$2" '$text')"; }
fragen() { if [ -e "$P/$1" ]; then wc -l < "$P/$1"; else echo 0; fi; }
# Wartet bis zu einer Minute.
erwarte() {
    local stand=''
    for _ in $(seq 120); do
        stand=$(wert "$1" "$ANTWORT")
        [ "$stand" = "$2" ] && return
        sleep 0.5
    done
    printf 'erwartet: %s\ngefunden: %s\n' "$2" "$stand" >&2
    schlecht "$3"
}
erwarte_frage() {
    for _ in $(seq 120); do [ "$(fragen "$1")" = "$2" ] && return; sleep 0.5; done
    schlecht "Frage $2 zu $1 an Claude (bisher $(fragen "$1"))"
}
innen() { archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell' >/dev/null; }
hole_nach() { innen <<< "from steuerarchiv_${1:-hinweis}.apps import nachholen; nachholen()"; }
in_ansicht() {
    local abfrage
    abfrage=$(api test 'saved_views/?page_size=50' | jq -r '.results[] | select(.name == "Rückfragen von Claude") | .filter_rules[] | select(.rule_type == 42) | .value')
    [ -n "$abfrage" ] || schlecht "die Ansicht für Rückfragen gibt es"
    curl -sS --fail-with-body -G -K "$ARBEIT/test" "$ADRESSE/api/documents/" --data-urlencode "custom_field_query=$abfrage" | jq -c '[.results[].id] | sort'
}
lege_ab() { for wort; do lege_ein "$wort.txt" <<< "$wort Dachrinne erneuert"$'\nRechnungsbetrag 1.143,00 EUR'; done; }
warte_auf_einordnung() {
    local wort
    for wort; do
        for _ in $(seq 90); do
            [ "$(beleg "$wort" | jq '[.notes[].note | select(startswith("Claude, Steuerfelder: "))] | length')" = 1 ] && continue 2
            sleep 2
        done
        schlecht "$wort wird eingeordnet"
    done
}

mkdir "$P"
(umask 077; echo schluessel-der-probe > "$DATEN/geheimnisse/ki")
sed -i 's|^ARCHIV_KI_MODELL=.*|ARCHIV_KI_MODELL=sonnet|' "$KONF"
cp "$KONF" "$ARBEIT/konf"
cat > "$ARBEIT/zusatz.yaml" <<YAML
services:
  webserver:
    environment:
      PAPERLESS_TRAIN_TASK_CRON: disable  # sonst lernt Paperless um fünf nach voll mitten in der Probe
  vermittler:
    environment:
      VERMITTLER_PROGRAMM: /ersatz/claude
    volumes: ["$PWD/tests/hinweis_ersatz.py:/ersatz/claude:ro", "$P:/protokoll"]
YAML
archiv build --quiet vermittler >/dev/null || schlecht "Abbild bauen"
starte
lege_konto_an
ln -s anmeldung "$ARBEIT/test"
(umask 077; mkdir -p "$DATEN/konfiguration/steuerfach"; cat > "$DATEN/konfiguration/steuerfach/personen.json") <<< '{"personen": [{"person": "Tom", "namen": ["Tom Beispiel"]}, {"person": "Erika", "namen": ["Erika Beispiel"]}]}'
scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"
scripts/konten.sh einrichten >/dev/null || schlecht "Konten für Claude einrichten"
scripts/konten.sh alltag anna >/dev/null || schlecht "Alltagskonto einrichten"
printf 'user = "anna:%s"\n' "$KENNWORT" > "$ARBEIT/anna"
api test "users/$(api test 'users/?page_size=50' | jq '.results[] | select(.username == "anna") | .id')/" -X PATCH -d "{\"password\":\"$KENNWORT\"}" >/dev/null || schlecht "Kennwort für anna"
api test 'custom_fields/?page_size=100' > "$ARBEIT/felder"
# shellcheck disable=SC2086
lege_ab $BELEGE
# shellcheck disable=SC2086
warte_auf_einordnung $BELEGE
HANDWERK='Handwerker und Haushaltshilfe'
KINDER='{"Steuerkategorie": "Kinder"}'

if [ "$TEIL" = antworten ]; then
# --- Ein Hinweis wirkt sofort und wird beantwortet ---
api anna "documents/$(nummer KENNWORTFACH)/notes/" -d '{"note": "GEHEIMNOTIZ nur für uns"}' >/dev/null || schlecht "Notiz anlegen"
api anna "documents/$(nummer KENNWORTFACH)/" -X PATCH -d '{"archive_serial_number": 7}' >/dev/null || schlecht "etwas anderes ändern"
sleep 5
[ "$(fragen KENNWORTFACH)" = 0 ] || schlecht "eine Notiz und andere Änderungen lösen nichts aus"
anfang=$(date +%s%N)
hinweis KENNWORTFACH "$KINDER"
erwarte KENNWORTFACH "Geändert: Steuerkategorie Kinder, vorher $HANDWERK. Lesung 1." "der Hinweis wird beantwortet"
dauer=$((($(date +%s%N) - anfang) / 1000000))
[ "$(wert KENNWORTFACH Steuerkategorie)" = Kinder ] || schlecht "der Hinweis ändert das Fach"
if grep -q GEHEIMNOTIZ "$P"/*; then schlecht "Notizen bekommt Claude nicht"; fi
gut "ein Hinweis ändert das Fach und wird sofort beantwortet, hier nach $dauer ms; Notizen bleiben privat"

setze anna KENNWORTFACH "$HINWEIS" "$(jq -n --arg text "$KINDER" '$text')"
api anna "documents/$(nummer KENNWORTFACH)/" -X PATCH -d '{"title": "Von Hand"}' >/dev/null || schlecht "Titel ändern"
hole_nach
sleep 5
[ "$(fragen KENNWORTFACH)" = 1 ] || schlecht "derselbe Hinweis wirkt nur einmal"
hinweis KENNWORTFACH '{"titel": "Nach dem Hinweis", "Steuerkategorie": "Spenden"}'
erwarte KENNWORTFACH "Geändert: Steuerkategorie Spenden, vorher Kinder. Von Hand festgelegt, bleibt: Titel „Von Hand“, nach dem Hinweis wäre es „Nach dem Hinweis“. Lesung 2." "ein geänderter Hinweis wirkt noch einmal"
gut "derselbe Hinweis wirkt nur einmal, ein geänderter noch einmal"

setze test KENNWORTVIEL "$HINWEIS" "$(jq -n --arg text '{"titel": "Beitrag", "datum": "2025-02-03", "absender": "Kita Probe", "art": "Bescheid", "tags_dazu": ["Haus"], "leeren": ["Zahlungsart"], "Betrag": "20 Euro"}' '$text')"
erwarte KENNWORTVIEL "Geändert: Titel „Beitrag“, vorher „Titel KENNWORTVIEL“; Datum 03.02.2025, vorher 14.03.2025; Absender „Kita Probe“, vorher „Musterfirma Dachbau“; Art „Bescheid“, vorher „Rechnung“; Schlagwort „Haus“ ergänzt; Zahlungsart leer, vorher Überweisung. Passt so nicht ins Archiv: Betrag „20 Euro“. Lesung 1." "alle Angaben lassen sich ändern"
[ "$(beleg KENNWORTVIEL | jq -r '"\(.title) \(.created) \(.tags | length)"') $(wert KENNWORTVIEL Zahlungsart) $(wert KENNWORTVIEL Betrag)" = "Beitrag 2025-02-03 2 - EUR1143.00" ] || schlecht "die Angaben stehen am Beleg"
gut "auch der Verwalter gibt Hinweise; Titel, Datum, Absender, Art, Schlagwörter und leere Felder folgen ihnen"

# --- Steuerjahr und Fach brauchen das Schlagwort „Steuer“ ---
# Am Beleg steht dabei nur der Ankunftstag, den darf Claude nicht für sein Datum halten.
innen <<'PY' || schlecht "Schlagwort und Datum wegnehmen"
from django.utils import timezone
from documents.models import Document, Tag
beleg = Document.objects.get(content__contains="KENNWORTJAHR")
beleg.tags.remove(Tag.objects.get(name="Steuer"))
Document.objects.filter(pk=beleg.pk).update(created=timezone.localdate(beleg.added))
PY
hinweis KENNWORTJAHR '{"Steuerjahr": 2024}'
erwarte KENNWORTJAHR "Nichts geändert. Passt so nicht ins Archiv: Steuerjahr 2024, weil das Schlagwort „Steuer“ fehlt. Lesung 1." "ein Steuerjahr allein macht keinen Steuerbeleg"
[ "$(beleg KENNWORTJAHR | jq -c .tags)" = "[]" ] || schlecht "das Schlagwort „Steuer“ kommt nicht durch ein Jahr dazu"
grep -q '^Date of issue according to the archive: unknown' <<< "$(jq -r .text "$P/KENNWORTJAHR")" || schlecht "der Ankunftstag geht nicht als Belegdatum an Claude"
hinweis KENNWORTJAHR '{"Steuerjahr": 2024, "Steuerkategorie": "Kinder"}'
erwarte KENNWORTJAHR "Geändert: Steuerkategorie Kinder, vorher $HANDWERK; Steuerjahr 2024, vorher 2025; Schlagwort „Steuer“ ergänzt. Lesung 2." "Fach und Jahr zusammen machen einen Steuerbeleg"
[ "$(beleg KENNWORTJAHR | jq '.tags | length') $(wert KENNWORTJAHR Steuerjahr)" = "1 2024" ] || schlecht "Schlagwort und Jahr stehen am Beleg"
gut "ein Steuerjahr allein macht keinen Steuerbeleg, zusammen mit dem Fach schon"
hinweis KENNWORTJAHR '{"Person": "Erika"}'
erwarte KENNWORTJAHR "Geändert: Person Erika, vorher leer. Lesung 3." "ein Hinweis nennt die Person"
[ "$(wert KENNWORTJAHR Person)" = Erika ] || schlecht "die Person steht am Beleg"
hinweis KENNWORTJAHR '{"leeren": ["Person"]}'
erwarte KENNWORTJAHR "Geändert: Person leer, vorher Erika. Lesung 4." "ein Hinweis leert die Person"
gut "ein Hinweis ändert auch die Person"
# Ohne die Einstellung ist „Person“ ein eigenes Feld des Besitzers und geht Claude nichts an.
mv "$DATEN/konfiguration/steuerfach/personen.json" "$ARBEIT/personen.json"
hinweis KENNWORTJAHR '{"Person": "Erika", "Steuerjahr": 2023}'
erwarte KENNWORTJAHR "Geändert: Steuerjahr 2023, vorher 2024. Lesung 5." "ohne die Einstellung ändert ein Hinweis das Feld „Person“ nicht"
[ "$(wert KENNWORTJAHR Person)" = - ] || schlecht "ohne die Einstellung bleibt „Person“, wie es ist"
mv "$ARBEIT/personen.json" "$DATEN/konfiguration/steuerfach/personen.json"
gut "ohne die Einstellung bleibt ein Feld „Person“ unberührt"

# --- Rückfrage ---
stand() { beleg "$1" | jq -c --argjson a "$(kennung "$ANTWORT")" --argjson h "$(kennung "$HINWEIS")" '[.title, .created, .correspondent, .document_type, .tags, [.custom_fields[] | select(.field != $a and .field != $h)]]'; }
vorher=$(stand KENNWORTUNKLAR)
hinweis KENNWORTUNKLAR '{"rueckfrage": "Welches Kind ist gemeint?", "Steuerkategorie": "Kinder"}'
erwarte KENNWORTUNKLAR "Rückfrage: Welches Kind ist gemeint?" "ein unklarer Hinweis führt zu einer Rückfrage"
[ "$(stand KENNWORTUNKLAR)" = "$vorher" ] || schlecht "bei einer Rückfrage ändert sich nichts"
[ "$(in_ansicht)" = "[$(nummer KENNWORTUNKLAR)]" ] || schlecht "die Rückfrage steht in der Ansicht ($(in_ansicht))"
hinweis KENNWORTUNKLAR '{"Steuerkategorie": "Kinder", "begruendung": "Rückfrage: erledigt."}'
erwarte KENNWORTUNKLAR "Geändert: Steuerkategorie Kinder, vorher $HANDWERK. Rückfrage – erledigt." "die Ergänzung löst die Rückfrage auf"
[ "$(tail -n 1 "$P/KENNWORTUNKLAR" | jq -r .your_last_answer)" = "Rückfrage: Welches Kind ist gemeint?" ] || schlecht "Claude sieht seine Rückfrage"
[ "$(in_ansicht)" = "[]" ] || schlecht "danach ist die Ansicht leer"
hinweis KENNWORTUNKLAR '{"rueckfrage": "Und das andere?"}'
erwarte KENNWORTUNKLAR "Rückfrage: Und das andere?" "eine weitere Rückfrage"
hinweis KENNWORTUNKLAR ''
erwarte KENNWORTUNKLAR "-" "ein geleerter Hinweis nimmt die Rückfrage zurück"
[ "$(fragen KENNWORTUNKLAR)" = 3 ] || schlecht "ein geleerter Hinweis geht nicht an Claude"
gut "ein unklarer Hinweis ändert nichts und steht als Rückfrage in der Ansicht, bis er ergänzt oder geleert ist"

# --- Geprüftes und von Hand Eingetragenes ---
GEPRUEFT='Nichts geändert, der Beleg ist als „geprüft“ markiert. Soll der Hinweis gelten, nimm „geprüft“ zurück und ergänze den Hinweis.'
setze anna KENNWORTGEPRUEFT geprüft true
vorher=$(stand KENNWORTGEPRUEFT)
hinweis KENNWORTGEPRUEFT "$KINDER"
erwarte KENNWORTGEPRUEFT "$GEPRUEFT" "die Antwort sagt, dass der Beleg geprüft ist"
[ "$(stand KENNWORTGEPRUEFT)" = "$vorher" ] && [ "$(fragen KENNWORTGEPRUEFT)" = 0 ] || schlecht "ein geprüfter Beleg bleibt gleich"
touch "$P/halt-KENNWORTMITTEN"
hinweis KENNWORTMITTEN "$KINDER"
erwarte_frage KENNWORTMITTEN 1
setze anna KENNWORTMITTEN geprüft true
rm "$P/halt-KENNWORTMITTEN"
erwarte KENNWORTMITTEN "$GEPRUEFT" "geprüft, während Claude liest"
[ "$(wert KENNWORTMITTEN Steuerkategorie)" = "$HANDWERK" ] || schlecht "geprüft, während Claude liest: nichts ändert sich"
setze anna KENNWORTHAND Betrag '"EUR5.00"'
# Ein Steuerzeichen in der Antwort nähme die Datenbank nicht an.
hinweis KENNWORTHAND '{"Betrag": "7.00", "Steuerkategorie": "Kinder", "begruendung": "Bitte\u0000 so."}'
erwarte KENNWORTHAND "Geändert: Steuerkategorie Kinder, vorher $HANDWERK. Von Hand festgelegt, bleibt: Betrag 5,00 €, nach dem Hinweis wäre es 7,00 €. Bitte so." "von Hand Eingetragenes bleibt"
[ "$(wert KENNWORTHAND Betrag)" = EUR5.00 ] || schlecht "der Betrag von Hand bleibt"
gut "Geprüftes und von Hand Eingetragenes bleibt, die Antwort sagt es"
exit
fi

# --- Gleichzeitiges ---
touch "$P/halt-KENNWORTDOPPELT"
hinweis KENNWORTDOPPELT "$KINDER"
erwarte_frage KENNWORTDOPPELT 1
hole_nach & nachholen=$!
# Der Vermittler nimmt eine Frage nach der anderen, die zweite wartet dort.
sleep 20
rm "$P/halt-KENNWORTDOPPELT"
wait "$nachholen" || schlecht "das Nachholen läuft durch"
[ "$(fragen KENNWORTDOPPELT)" = 2 ] || schlecht "sofortiger Start und Nachholen treffen zusammen"
erwarte KENNWORTDOPPELT "Geändert: Steuerkategorie Kinder, vorher $HANDWERK. Lesung 1." "nur die erste Antwort wirkt"
touch "$P/halt-KENNWORTNEUER"
hinweis KENNWORTNEUER '{"Steuerkategorie": "Spenden"}'
erwarte_frage KENNWORTNEUER 1
hinweis KENNWORTNEUER "$KINDER"
rm "$P/halt-KENNWORTNEUER"
erwarte KENNWORTNEUER "Geändert: Steuerkategorie Kinder, vorher $HANDWERK. Lesung 2." "geändert, während Claude liest: nur der neue Hinweis gilt"
gut "sofortiger Start und Nachholen zusammen wirken nur einmal, ein überholter Hinweis gar nicht"

# --- Wer Hinweise geben darf ---
for konto in '"claude-pflegen"' '"claude-lesen"' None; do
    innen <<PY
from auditlog.context import set_actor
from contextlib import nullcontext
from django.contrib.auth.models import User
from documents.models import CustomFieldInstance, Document
from documents.signals import document_updated
name = $konto
zeile = CustomFieldInstance.objects.get(field__name="$HINWEIS", document__content__contains="KENNWORTFREMD")
with set_actor(User.objects.get(username=name)) if name else nullcontext():
    zeile.value_long_text = '{"Steuerkategorie": "Kinder", "von": "%s"}' % name
    zeile.save()
document_updated.send(sender=Document, document=zeile.document)
PY
    hole_nach
done
sleep 5
[ "$(fragen KENNWORTFREMD) $(wert KENNWORTFREMD "$ANTWORT")" = "0 -" ] || schlecht "nur Hinweise von Menschen zählen"
api anna documents/bulk_edit/ -d "$(jq -n --argjson beleg "$(nummer KENNWORTFREMD)" --arg feld "$(kennung "$HINWEIS")" --arg text "$KINDER" \
    '{documents: [$beleg], method: "modify_custom_fields", parameters: {add_custom_fields: {($feld): $text}, remove_custom_fields: []}}')" >/dev/null || schlecht "Sammelbearbeitung"
erwarte KENNWORTFREMD "Geändert: Steuerkategorie Kinder, vorher $HANDWERK. Lesung 1." "ein Hinweis über die Sammelbearbeitung zählt"
gut "nur ein Mensch gibt Hinweise, auch über die Sammelbearbeitung; die Konten für Claude und das Archiv selbst nicht"

# --- Störungen ---
hinweis KENNWORTKAPUTT '{"kaputt": true}'
erwarte KENNWORTKAPUTT "Nichts geändert, ich konnte den Hinweis nicht auswerten. Formuliere ihn bitte anders, dann versuche ich es noch einmal." "eine unbrauchbare Antwort ist sichtbar"
touch "$P/stoerung-KENNWORTKAPUTT"
hinweis KENNWORTKAPUTT '{"Steuerkategorie": "Spenden"}'
erwarte_frage KENNWORTKAPUTT 2
innen <<'PY'
from datetime import timedelta
from auditlog.models import LogEntry
from steuerarchiv_hinweis.apps import offene
(eintrag, _), = offene(content__contains="KENNWORTKAPUTT").values()
LogEntry.objects.filter(pk=eintrag.pk).update(timestamp=eintrag.timestamp - timedelta(days=8))
PY
hole_nach
[ "$(fragen KENNWORTKAPUTT)" = 3 ] || schlecht "Vorbedingung: Claude meldet noch einmal eine Störung"
rm "$P/stoerung-KENNWORTKAPUTT"
hole_nach
erwarte KENNWORTKAPUTT "Geändert: Steuerkategorie Spenden, vorher $HANDWERK. Lesung 4." "auch ein alter Hinweis übersteht eine Störung"
gut "eine unbrauchbare Antwort ist sichtbar, eine Störung verbraucht auch einen alten Hinweis nicht"

archiv stop vermittler 2>/dev/null
lege_ab KENNWORTFRUEH
finde KENNWORTFRUEH || schlecht "ohne Vermittler kommen Belege ins Archiv"
hinweis KENNWORTFRUEH "$KINDER"
hinweis KENNWORTKAPUTT "$KINDER"
sleep 10
[ "$(fragen KENNWORTKAPUTT)" = 4 ] || schlecht "Vorbedingung: Claude ist nicht erreichbar"
innen <<'PY' || schlecht "ein Fehler beim Nachsehen stört das Speichern nicht"
from unittest import mock
from documents.models import Document
from steuerarchiv_hinweis import apps
beleg = Document.objects.get(content__contains="KENNWORTKAPUTT")
assert beleg.pk in apps.offene()
for name in ("offene", "lies_hinweis"):
    with mock.patch.object(apps, name, mock.Mock(side_effect=OSError, delay=mock.Mock(side_effect=OSError))):
        apps.sieh_nach(document=beleg)
PY
archiv up -d --no-build --no-deps --wait --wait-timeout 60 vermittler 2>/dev/null || schlecht "der Vermittler startet"
hole_nach
erwarte KENNWORTKAPUTT "Geändert: Steuerkategorie Kinder, vorher Spenden. Lesung 5." "nach einem Ausfall wird der Hinweis nachgeholt"
# Paperless wiederholt das Einordnen nach einem Ausfall auch selbst, zu einem zufälligen Zeitpunkt.
hole_nach einordnen
erwarte KENNWORTFRUEH "Geändert: Steuerkategorie Kinder, vorher $HANDWERK. Lesung 1." "nach dem Einordnen gilt der Hinweis"
# Läuft das Einordnen zweimal, kann Claude auch zweimal gefragt werden; gewirkt hat nur eine Antwort.
[ "$(jq -rs 'map(.filed.Steuerkategorie) | unique | join("|")' "$P/KENNWORTFRUEH")" = "$HANDWERK" ] || schlecht "vor dem Einordnen wartet der Hinweis ($(jq -c .filed "$P/KENNWORTFRUEH"))"
[ "$(wert KENNWORTFRUEH Steuerkategorie)" = Kinder ] || schlecht "das Einordnen überschreibt den Hinweis nicht"
gut "nach einem Ausfall wird der Hinweis nachgeholt, und vor dem Einordnen gegeben wirkt er danach"

# --- Das Einordnen kommt erst nach dem Hinweis dran, etwa weil Paperless es nach einer Störung später wiederholt ---
offen=()
ki_ablauf() { innen <<< "from documents.models import Workflow, WorkflowAction as A; assert Workflow.objects.filter(actions__type=A.WorkflowActionType.APPLY_AI_SUGGESTIONS).update(enabled=$1) == 1" || schlecht "Ablauf für Claude umschalten"; }
ki_ablauf False
lege_ab KENNWORTWEG KENNWORTOFFEN KENNWORTFEST
for wort in KENNWORTWEG KENNWORTOFFEN KENNWORTFEST; do finde "$wort" || schlecht "ohne Einordnen kommen Belege ins Archiv"; done
ki_ablauf True
# Wie an der Oberfläche: Hinweis und Schlagwörter in einem Zug gespeichert, „Eingang“ ist danach weg.
ohne_eingang() {
    api anna "documents/$(nummer "$1")/" -X PATCH -d "$(beleg "$1" | jq --argjson feld "$(kennung "$HINWEIS")" --arg text "$2" \
        '{tags: [], custom_fields: [.custom_fields[] | if .field == $feld then .value = $text else . end]}')" >/dev/null || schlecht "Hinweis und Schlagwörter zusammen"
}
ohne_eingang KENNWORTWEG '{"titel": "Nach dem Hinweis", "Betrag": "7.00"}'
ohne_eingang KENNWORTOFFEN '{"rueckfrage": "Welches Haus?"}'
erwarte KENNWORTWEG "Geändert: Titel „Nach dem Hinweis“, vorher „KENNWORTWEG“; Betrag 7,00 €, vorher leer. Lesung 1." "ohne „Eingang“ wartet der Hinweis nicht"
erwarte KENNWORTOFFEN "Rückfrage: Welches Haus?" "ohne „Eingang“ kommt auch eine Rückfrage"
# Ein zweiter Hinweis, der nichts ändert, überschreibt die Antwort, aber nicht, was der erste geändert hat.
hinweis KENNWORTWEG '{"rueckfrage": "Und das Datum?"}'
erwarte KENNWORTWEG "Rückfrage: Und das Datum?" "nach dem zweiten Hinweis steht nur noch die Rückfrage da"
setze anna KENNWORTFEST geprüft true
ohne_eingang KENNWORTFEST "$KINDER"
erwarte KENNWORTFEST "Nichts geändert, der Beleg ist als „geprüft“ markiert. Soll der Hinweis gelten, nimm „geprüft“ zurück und ergänze den Hinweis." "geprüft und noch nicht eingeordnet"
innen <<'PY' || offen+=("nach einem Hinweis, der wirkte, liest ein spätes Einordnen auch keine Steuerfelder, nach einer Rückfrage schon")
from unittest import mock
from documents.models import Document, WorkflowAction
from documents.tasks import apply_ai_suggestions
from steuerarchiv_steuerfelder import apps
ki = WorkflowAction.objects.get(type=WorkflowAction.WorkflowActionType.APPLY_AI_SUGGESTIONS, workflows__enabled=True)
weg, fest, offen = (Document.objects.get(content__contains=wort).pk for wort in ("KENNWORTWEG", "KENNWORTFEST", "KENNWORTOFFEN"))
with mock.patch.object(apps, "lies_steuerfelder") as lies:
    for nummer in (weg, fest, offen):
        apply_ai_suggestions(ki.pk, nummer)
assert lies.delay.call_args_list == [mock.call(offen)], lies.delay.call_args_list
PY
[ "$(beleg KENNWORTWEG | jq -r .title)" = "Nach dem Hinweis" ] || offen+=("ein spätes Einordnen überschreibt den Hinweis nicht")
[ "$(beleg KENNWORTFEST | jq -r .title)" = KENNWORTFEST ] || offen+=("ein spätes Einordnen ändert einen geprüften Beleg nicht")
[ "$(beleg KENNWORTOFFEN | jq -r .title)" = "Titel KENNWORTOFFEN" ] || offen+=("nach einer Rückfrage ordnet Claude den Beleg trotzdem ein")
innen <<'PY' || offen+=("wird das Einordnen mitten im Nachsehen fertig, wartet der Hinweis trotzdem auf die Steuerfelder")
from unittest import mock
from steuerarchiv_hinweis import apps
from steuerarchiv_steuerfelder import apps as steuerfelder
# Nach dem ersten Blick in den Beleg ist das Einordnen fertig: Die Notiz ist da, „Eingang“ ist weg.
blicke = []
def sieh(vorher):
    blicke.append(1)
    return vorher if len(blicke) == 1 else not vorher
beleg = mock.Mock()
beleg.get_effective_content.return_value = "Text"
beleg.notes.filter.return_value.exists.side_effect = lambda: sieh(False)
beleg.tags.filter.return_value.exists.side_effect = lambda: sieh(True)
with mock.patch.object(steuerfelder, "offene"):
    assert apps.wird_noch_eingeordnet(beleg)
PY
[ ${#offen[@]} = 0 ] || schlecht "$(printf '%s; ' "${offen[@]}")"
gut "ein spätes Einordnen lässt stehen, was nach dem Hinweis gilt, und holt nach einer Rückfrage alles nach"
