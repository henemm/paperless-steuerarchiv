#!/usr/bin/env bash
# Neue Belege im Wegwerf-Archiv: Die Regeln von Paperless ordnen ein, Claude prüft und ergänzt. Statt claude antwortet ein Ersatzprogramm.
# Zwei unabhängige Teile:
#   test_einordnen.sh pruefen   Einordnen, Freigabe, Gewähltes und Grenzen
#   test_einordnen.sh ausfall   Nachholen nach Ausfall und Absturz, Änderungen von Hand, Lernen, unsichere Absender
set -euo pipefail
cd "$(dirname "$0")/.."

TEIL=${1:-}
case "$TEIL" in
    pruefen) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18775} ;;
    ausfall) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18777} ;;
    *) echo "Aufruf: test_einordnen.sh pruefen|ausfall" >&2; exit 1 ;;
esac
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export COMPOSE_FILE=compose.yaml:compose.vermittler.yaml:$ARBEIT/zusatz.yaml ARCHIV_KI=true
api() { local pfad=$1; shift; curl -sS --fail-with-body -K "$ARBEIT/anmeldung" "$@" "$ADRESSE/api/$pfad"; }
sende() { api "$2" -X "$1" -H 'Content-Type: application/json' -d "$3" || schlecht "$1 $2"; }
ordnung() { ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten; }
verwalte() {
    # shellcheck disable=SC2016
    archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py "$@"' - "$@"
}
lege_ab() { lege_ein "$1.txt"; }
# Absender|Art|Schlagwörter|Titel|Datum des Belegs, in dem das Wort steht
liste() { api "$1/?page_size=100" | jq '[.results[] | {(.id | tostring): .name}] | add // {}'; }
beleg() {
    api 'documents/?page_size=100' | jq -r --arg wort "$1" --argjson a "$(liste correspondents)" --argjson d "$(liste document_types)" --argjson t "$(liste tags)" '
        .results[] | select(.content | contains($wort)) |
        [$a[.correspondent | tostring] // "-", $d[.document_type | tostring] // "-", ([.tags[] | $t[tostring]] | sort | join(",")), .title, .created] | join("|")'
}
notiz() { api 'documents/?page_size=100' | jq -r --arg wort "$1" '.results[] | select(.content | contains($wort)) | [.notes[].note | select(startswith("Claude: "))] | join(" / ")'; }
nummer() { api 'documents/?page_size=100' | jq --arg wort "$1" '.results[] | select(.content | contains($wort)) | .id'; }
# Wartet bis zu zwei Minuten auf diesen Stand.
erwarte() {
    local stand=''
    for _ in $(seq 60); do
        stand=$(beleg "$1")
        [ "$stand" = "$2" ] && return
        sleep 2
    done
    echo "erwartet: $2" >&2
    echo "gefunden: $stand, Notiz: $(notiz "$1")" >&2
    schlecht "$3"
}
gefragt() { if [ -e "$ARBEIT/protokoll/$1" ]; then jq -r .regeln "$ARBEIT/protokoll/$1" | paste -sd,; fi; }

mkdir "$ARBEIT/protokoll"
(umask 077; echo schluessel-der-probe > "$DATEN/geheimnisse/ki")
sed -i 's|^ARCHIV_KI_MODELL=.*|ARCHIV_KI_MODELL=sonnet|' "$KONF"
cp "$KONF" "$ARBEIT/konf"
cat > "$ARBEIT/zusatz.yaml" <<YAML
services:
  webserver:
    environment:
      EINORDNEN_WARTEN: 10
      PAPERLESS_TRAIN_TASK_CRON: disable  # sonst lernt Paperless um fünf nach voll mitten in der Probe
  vermittler:
    environment:
      VERMITTLER_PROGRAMM: /ersatz/claude
    volumes: ["$PWD/tests/einordnen_ersatz.py:/ersatz/claude:ro", "$ARBEIT/protokoll:/protokoll"]
YAML
archiv build --quiet vermittler >/dev/null || schlecht "Abbild bauen"
starte
lege_konto_an

# --- Einrichten ---
ordnung >/dev/null || schlecht "Ordnung einrichten"
if [ "$TEIL" = pruefen ]; then
    [ "$(ordnung)" = "Die Ordnung ist eingerichtet." ] || schlecht "zweites Einrichten legt nichts an"
    [ "$(api tags/ | jq -c '[.results[] | select(.is_inbox_tag) | .name]')" = '["Eingang"]' ] || schlecht "Schlagwort für den Eingang"
    gut "mit eingeschalteter KI entstehen Eingang und Ablauf, einmal"
fi
# Zwei einfache Regeln: Jeder Beleg mit diesen Wörtern gehört zu Musterfirma Dachbau und ist eine Rechnung.
sende POST correspondents/ '{"name":"Musterfirma Dachbau","matching_algorithm":1,"match":"Dachrinne"}' >/dev/null
rechnung=$(api 'document_types/?page_size=100' | jq '.results[] | select(.name == "Rechnung") | .id')
sende PATCH "document_types/$rechnung/" '{"matching_algorithm":1,"match":"Dachrinne"}' >/dev/null
HEUTE=$(TZ=Europe/Berlin date +%F)

lege_ab einig <<< "KENNWORTEINIG Dachrinne erneuert"
lege_ab falsch <<< "KENNWORTFALSCH Abschlag für Strom und Wasser, Zähler neben der Dachrinne"
# Prüft, dass Claude „geprüft“ bei keinem der Belege gesetzt hat.
ungeprueft() {
    [ "$(api documents/ -G --data-urlencode 'custom_field_query=["geprüft","exact",false]' | jq .count)" = "$1" ] || schlecht "„geprüft“ setzt Claude nie"
    gut "„geprüft“ bleibt bei allen Belegen offen"
    echo "Alle Prüfungen bestanden."
}

# --- Prüfen und ergänzen ---
if [ "$TEIL" = pruefen ]; then
    lege_ab unsicher <<< "KENNWORTUNSICHER Dachrinne gereinigt"
    lege_ab fremd <<< "KENNWORTFREMD Honorar für Beratung"
    lege_ab kaputt <<< "KENNWORTKAPUTT Dachrinne gestrichen"
    gewaehlt=$(sende POST correspondents/ '{"name":"Beim Hochladen Gewählt"}' | jq .id)
    haus=$(api 'tags/?page_size=100' | jq '.results[] | select(.name == "Haus") | .id')
    echo "KENNWORTWAHL Dachrinne vermessen" > "$ARBEIT/wahl.txt"
    api documents/post_document/ -F "document=@$ARBEIT/wahl.txt" -F "title=Mein Titel" -F "correspondent=$gewaehlt" -F "tags=$haus" -F "created=2020-01-02" >/dev/null || schlecht "Hochladen mit Angaben"
    # Gewählt ist hier dasselbe, was auch die Regeln eintragen.
    dachbau=$(api 'correspondents/?page_size=100' | jq '.results[] | select(.name == "Musterfirma Dachbau") | .id')
    echo "KENNWORTGLEICH Dachrinne geliefert" > "$ARBEIT/gleich.txt"
    api documents/post_document/ -F "document=@$ARBEIT/gleich.txt" -F "correspondent=$dachbau" -F "document_type=$rechnung" >/dev/null || schlecht "Hochladen mit Angaben wie die Regeln"
    erwarte KENNWORTEINIG "Musterfirma Dachbau|Rechnung||Titel KENNWORTEINIG|2025-03-14" "bestätigte Regelwerte bleiben, Titel und Datum kommen dazu"
    [ "$(gefragt KENNWORTEINIG)" = false ] || schlecht "wo Regeln und Claude übereinstimmen, reicht eine Frage ($(gefragt KENNWORTEINIG))"
    [ "$(notiz KENNWORTEINIG)" = "Claude: Zum Lernen freigegeben." ] || schlecht "Freigabe ist vermerkt ($(notiz KENNWORTEINIG))"
    gut "stimmen Regeln und Claude überein, bleibt der Wert, und der Beleg verlässt den Eingang"

    erwarte KENNWORTFALSCH "Stadtwerke Probe|Bescheid|Haus,Steuer|Titel KENNWORTFALSCH|2025-03-14" "falsche Regelwerte werden ersetzt"
    [ "$(gefragt KENNWORTFALSCH)" = false,true ] || schlecht "bei Abweichung prüft ein zweiter Durchgang ($(gefragt KENNWORTFALSCH))"
    [ "$(notiz KENNWORTFALSCH)" = 'Claude: Geändert: Absender „Stadtwerke Probe“ statt „Musterfirma Dachbau“; Art „Bescheid“ statt „Rechnung“; Schlagwörter „Haus“, „Steuer“ statt nichts. Zum Lernen freigegeben.' ] ||
        schlecht "Abweichung ist am Beleg sichtbar ($(notiz KENNWORTFALSCH))"
    jq -r 'select(.regeln) | .text' "$ARBEIT/protokoll/KENNWORTFALSCH" | grep -qF '{"correspondents": "Musterfirma Dachbau", "document_types": "Rechnung", "tags": []}' ||
        schlecht "der zweite Durchgang sieht die Werte der Regeln"
    gut "liegt eine Regel falsch, ersetzt Claude den Wert und nennt ihn am Beleg"

    erwarte KENNWORTUNSICHER "Musterfirma Dachbau|Rechnung|Eingang|Titel KENNWORTUNSICHER|2025-03-14" "sind sich die Durchgänge uneins, bleibt der Beleg im Eingang"
    [[ "$(notiz KENNWORTUNSICHER)" == *"Nicht zum Lernen freigegeben, der erste Durchgang las: Absender „Erfundene Quelle“"* ]] || schlecht "Grund steht am Beleg ($(notiz KENNWORTUNSICHER))"
    gut "ein falscher Vorschlag wird nicht zum Lernen freigegeben"

    vertrag=$(api 'document_types/?page_size=100' | jq '.results[] | select(.name == "Vertrag") | .id')
    [ "$(api "documents/$(nummer KENNWORTUNSICHER)/ai_suggestions/" | jq -c .document_types)" = "[$vertrag]" ] || schlecht "Vorschläge beim Öffnen eines Belegs"
    [ "$(grep -o 'KENNWORT[A-Z]*' "$ARBEIT/protokoll/KENNWORTUNSICHER" | sort -u)" = KENNWORTUNSICHER ] || schlecht "Vorschläge beim Öffnen verraten andere Belege"
    gut "beim Öffnen schlägt Claude Vorhandenes vor und sieht nur diesen Beleg"

    erwarte KENNWORTFREMD "Neue Kanzlei|-|Eingang|Titel KENNWORTFREMD|2025-03-14" "nur ein Absender darf neu entstehen"
    [ "$(liste correspondents | jq -r '[.[]] | sort | join(",")')" = "Beim Hochladen Gewählt,Musterfirma Dachbau,Neue Kanzlei,Stadtwerke Probe" ] || schlecht "Absender ($(liste correspondents))"
    [ "$(liste tags | jq -r '[.[]] | sort | join(",")')" = "Eingang,Haus,Steuer,erledigt,für Steuerberater" ] || schlecht "keine neuen Schlagwörter ($(liste tags))"
    [ "$(liste document_types | jq length)" = 7 ] || schlecht "keine neuen Arten ($(liste document_types))"
    erwarte KENNWORTWAHL "Beim Hochladen Gewählt|Bescheid|Eingang,Haus,Steuer|Mein Titel|2020-01-02" "beim Hochladen Gewähltes bleibt, der Rest wird ergänzt"
    [[ "$(notiz KENNWORTWAHL)" == *"Claude liest: Absender „Stadtwerke Probe“ statt „Beim Hochladen Gewählt“"*"Nicht zum Lernen freigegeben"* ]] || schlecht "Claude nennt seine Lesart ($(notiz KENNWORTWAHL))"
    erwarte KENNWORTGLEICH "Musterfirma Dachbau|Rechnung|Eingang,Steuer|Titel KENNWORTGLEICH|2025-03-14" "Gewähltes bleibt auch, wenn die Regeln dasselbe sagen"
    gut "was beim Hochladen gewählt war, bleibt"
    gut "neu entsteht nur ein Absender; „für Steuerberater“ vergibt Claude nie"

    # Verlässlich ist die Notiz: Eine gescheiterte Aufgabe gibt es nur, wenn das Nachholen nicht schneller war.
    for _ in $(seq 30); do [ -z "$(notiz KENNWORTKAPUTT)" ] || break; sleep 2; done
    [ "$(beleg KENNWORTKAPUTT)" = "Musterfirma Dachbau|Rechnung|Eingang|kaputt|$HEUTE" ] || schlecht "nach einer unbrauchbaren Antwort bleibt der Beleg, wie er war ($(beleg KENNWORTKAPUTT))"
    [ "$(notiz KENNWORTKAPUTT)" = "Claude: Nicht gelesen, die Antwort war nicht zu verwenden. Löschst du diese Notiz, versucht Claude es noch einmal." ] ||
        schlecht "eine unbrauchbare Antwort steht am Beleg ($(notiz KENNWORTKAPUTT))"
    gut "eine unbrauchbare Antwort kostet keinen Beleg und ist sichtbar"
    # Was jetzt noch offen wäre, fragte Claude beim Nachholen gleich mit.
    lege_ab kontingent <<< "KENNWORTKONTINGENT Dachrinne verlängert"
    erwarte KENNWORTKONTINGENT "Musterfirma Dachbau|Rechnung||Titel KENNWORTKONTINGENT|2025-03-14" "nach aufgebrauchtem Kontingent wird nachgeholt"
    gut "ist das Kontingent aufgebraucht, wird die Auswertung nachgeholt"
    verwalte shell -c "
from documents.models import WorkflowAction
from documents.tasks import apply_ai_suggestions
apply_ai_suggestions(WorkflowAction.objects.get(type=WorkflowAction.WorkflowActionType.APPLY_AI_SUGGESTIONS).pk, $(nummer KENNWORTFREMD))" >/dev/null 2>&1 || schlecht "eine doppelte Aufgabe scheitert"
    [ "$(gefragt KENNWORTKAPUTT)/$(gefragt KENNWORTFREMD)" = false/false,true ] || schlecht "Beantwortetes wird noch einmal gefragt ($(gefragt KENNWORTKAPUTT)/$(gefragt KENNWORTFREMD))"
    gut "was beantwortet ist, wird nicht noch einmal gefragt"
    # Dieser Beleg liegt nicht mehr im Eingang. Während der erste Lauf auf die Antwort wartet, wird ein zweiter fertig.
    verwalte shell -c "
import steuerarchiv_einordnen.apps as e
from documents.models import Document, WorkflowAction
aktion = WorkflowAction.objects.get(type=WorkflowAction.WorkflowActionType.APPLY_AI_SUGGESTIONS)
beleg = Document.objects.get(pk=$(nummer KENNWORTEINIG))
beleg.notes.all().delete()
echt = e.frage
def zwischendurch(*was):
    e.frage = echt
    e.ordne_ein(aktion, beleg)
    return echt(*was)
e.frage = zwischendurch
e.ordne_ein(aktion, beleg)" >/dev/null 2>&1 || schlecht "zwei Läufe zugleich scheitern"
    [ "$(notiz KENNWORTEINIG)" = "Claude: Gelesen, nichts zu ändern." ] || schlecht "jeder gelesene Beleg trägt genau eine Notiz ($(notiz KENNWORTEINIG))"
    gut "jeder gelesene Beleg trägt genau eine Notiz, auch bei zwei Läufen zugleich"
    verwalte shell -c "
import steuerarchiv_einordnen.apps as e
from documents.models import Correspondent, Document, WorkflowAction
aktion = WorkflowAction.objects.get(type=WorkflowAction.WorkflowActionType.APPLY_AI_SUGGESTIONS)
echt = e.frage
def ordne_ein(nummer, inzwischen):
    beleg = Document.objects.get(pk=nummer)
    beleg.notes.all().delete()
    def zwischendurch(*was):
        e.frage = echt
        inzwischen(Document.objects.filter(pk=nummer))
        return echt(*was)
    e.frage = zwischendurch
    e.ordne_ein(aktion, beleg)
ordne_ein($(nummer KENNWORTFALSCH), lambda beleg: beleg.update(correspondent=$dachbau))
ordne_ein($(nummer KENNWORTGLEICH), lambda beleg: beleg.get().delete())" >/dev/null 2>"$ARBEIT/fehler" || { tail -n 3 "$ARBEIT/fehler" >&2; schlecht "ein Beleg, der während der Frage in den Papierkorb kommt, scheitert"; }
    [ "$(notiz KENNWORTFALSCH)" = 'Claude: Geändert: Absender „Stadtwerke Probe“ statt „Musterfirma Dachbau“.' ] ||
        schlecht "die Notiz nennt nur, was Claude selbst geändert hat ($(notiz KENNWORTFALSCH))"
    gut "die Notiz vergleicht mit dem Stand unmittelbar vor dem Eintragen"
    geloescht=$(api trash/ | jq '.results[0].id')
    sende POST trash/ "{\"action\":\"restore\",\"documents\":[$geloescht]}" >/dev/null
    for _ in $(seq 30); do [ -z "$(notiz KENNWORTGLEICH)" ] || break; sleep 2; done
    [[ "$(notiz KENNWORTGLEICH)" == *"Claude liest: Absender „Stadtwerke Probe“"* ]] || schlecht "nach dem Wiederherstellen wird nachgeholt ($(notiz KENNWORTGLEICH))"
    gut "kommt ein Beleg während der Frage in den Papierkorb, liest Claude ihn nach dem Wiederherstellen"

    # So steht es in der README: Notiz löschen und „Eingang“ setzen. Einmal am Beleg, einmal über die Sammelbearbeitung.
    kaputt=$(nummer KENNWORTKAPUTT)
    eingang=$(api tags/ | jq '.results[] | select(.is_inbox_tag) | .id')
    sende PATCH "documents/$kaputt/" '{"tags":[]}' >/dev/null
    api "documents/$kaputt/notes/?id=$(api "documents/$kaputt/notes/" | jq '.[0].id')" -X DELETE >/dev/null || schlecht "Notiz löschen"
    sende POST documents/bulk_edit/ "{\"documents\":[$kaputt],\"method\":\"add_tag\",\"parameters\":{\"tag\":$eingang}}" >/dev/null
    erwarte KENNWORTKAPUTT "Stadtwerke Probe|Bescheid|Haus,Steuer|Titel KENNWORTKAPUTT|2025-03-14" "wer „Eingang“ setzt, hat nichts am Beleg geändert"
    gut "ohne die Notiz liest Claude noch einmal und berichtigt auch dann falsche Regelwerte"

    # Zwei Schreibweisen eines neuen Absenders sind derselbe, zwei ähnliche Namen nicht.
    [ "$(verwalte shell -c '
from steuerarchiv_einordnen.apps import einig
lesung = lambda name: {"correspondents": name, "document_types": None, "tags": set()}
for a, b in ("Kanzlei Probe", "Kanzlei Probe GmbH"), ("Gemeinde Probe, Steueramt", "Gemeinde Probe"), ("Praxis Dr. Meier", "Praxis Dr. Maier"), ("Probe AG", "Kanzlei Probe"):
    print("einig" if einig(lesung(a), lesung(b)) else "uneinig")' 2>/dev/null | grep einig | paste -sd,)" = einig,einig,uneinig,uneinig ] || schlecht "Vergleich neuer Absender"
    gut "ähnliche Namen gelten nicht als derselbe Absender"

    # --- Felder und Ansicht für Hinweise an Claude ---
    feldnummer() { api 'custom_fields/?page_size=100' | jq --arg name "$1" '.results[] | select(.name == $name) | .id'; }
    # Je Beleg, was in „Hinweis an Claude“ und „Antwort von Claude“ steht; „fehlt“, wenn das Feld nicht am Beleg hängt.
    hinweise() {
        api 'documents/?page_size=100' | jq -r --argjson h "$(feldnummer 'Hinweis an Claude')" --argjson a "$(feldnummer 'Antwort von Claude')" '
            .results[] | .custom_fields as $f | [$h, $a | . as $n | [$f[] | select(.field == $n) | .value // "leer"][0] // "fehlt"] | join("|")' | sort | uniq -c | sed 's/^ *//'
    }
    [ "$(hinweise)" = "8 leer|leer" ] || schlecht "neue Belege bekommen beide Felder leer ($(hinweise))"
    # Ein Archiv von früher: Belege und Ablauf gibt es schon, die Felder und die Ansicht nicht. Ein Beleg liegt im Papierkorb.
    verwalte shell -c "
from documents.models import CustomField, SavedView
CustomField.objects.filter(name__in=['Hinweis an Claude', 'Antwort von Claude']).delete()
SavedView.objects.filter(name='Rückfragen von Claude').delete()" >/dev/null 2>&1 || schlecht "früheren Stand herstellen"
    fremd=$(nummer KENNWORTFREMD)
    api "documents/$fremd/" -X DELETE >/dev/null || schlecht "Beleg in den Papierkorb legen"
    [ "$(ordnung | paste -sd,)" = "neu: Hinweis an Claude,neu: Antwort von Claude,neu: Rückfragen von Claude,Die Ordnung ist eingerichtet." ] || schlecht "Felder und Ansicht werden nachgetragen"
    sende POST trash/ "{\"action\":\"restore\",\"documents\":[$fremd]}" >/dev/null
    [ "$(hinweise)" = "8 leer|leer" ] || schlecht "vorhandene Belege bekommen beide Felder leer ($(hinweise))"
    [ "$(verwalte shell -c "
from auditlog.models import LogEntry
from documents.models import CustomField, CustomFieldInstance
felder = CustomField.objects.filter(name__in=['Hinweis an Claude', 'Antwort von Claude'])
nummern = CustomFieldInstance.objects.filter(field__in=felder).values_list('pk', flat=True)
print('Einträge:', LogEntry.objects.get_for_model(CustomFieldInstance).filter(object_id__in=nummern).count())" 2>/dev/null | grep Einträge)" = "Einträge: 0" ] ||
        schlecht "das Nachtragen steht nicht als Änderung im Verlauf der Belege"
    lege_ab neu <<< "KENNWORTNEU Dachrinne bestellt"
    finde KENNWORTNEU || schlecht "ein neuer Beleg kommt ins Archiv"
    for _ in $(seq 30); do [ "$(hinweise)" != "9 leer|leer" ] || break; sleep 2; done
    [ "$(hinweise)" = "9 leer|leer" ] || schlecht "auch danach bekommen neue Belege beide Felder ($(hinweise))"
    gut "die Felder für Hinweis und Antwort hängen leer an neuen und vorhandenen Belegen"

    # Was jemand wegnimmt, kommt nicht wieder; was drinsteht, bleibt.
    setze_antwort() { sende PATCH "documents/$1/" "$(jq -nc --argjson a "$(feldnummer 'Antwort von Claude')" --arg text "$2" '{custom_fields: [{field: $a, value: $text}]}')" >/dev/null; }
    setze_antwort "$fremd" "Rückfrage: Welches der beiden Daten gilt?"
    setze_antwort "$kaputt" "Geändert: Titel. Keine Rückfragen."
    [ "$(ordnung)" = "Die Ordnung ist eingerichtet." ] || schlecht "noch einmal einrichten legt nichts an"
    [ "$(hinweise | paste -sd,)" = "1 fehlt|Geändert: Titel. Keine Rückfragen.,1 fehlt|Rückfrage: Welches der beiden Daten gilt?,7 leer|leer" ] || schlecht "noch einmal einrichten ändert keinen Beleg ($(hinweise))"
    gut "ein weggenommenes Feld kommt beim nächsten Einrichten nicht wieder"
    ansicht=$(api 'saved_views/?page_size=100' | jq -c '.results[] | select(.name == "Rückfragen von Claude")')
    [ "$(jq -c '[.filter_rules[].rule_type]' <<< "$ansicht")" = '[42]' ] || schlecht "Filter der Ansicht ($ansicht)"
    [ "$(api documents/ -G --data-urlencode "custom_field_query=$(jq -r '.filter_rules[0].value' <<< "$ansicht")" | jq -c '[.results[].id]')" = "[$fremd]" ] || schlecht "die Ansicht zeigt genau die Belege mit Rückfrage"
    gut "die Ansicht „Rückfragen von Claude“ zeigt nur Belege, zu denen Claude etwas fragt"
    ungeprueft 7
    exit
fi

# --- Ausfall ---
# Daraus lernen die Regeln später.
erwarte KENNWORTEINIG "Musterfirma Dachbau|Rechnung||Titel KENNWORTEINIG|2025-03-14" "ein Beleg nach den Regeln ist freigegeben"
erwarte KENNWORTFALSCH "Stadtwerke Probe|Bescheid|Haus,Steuer|Titel KENNWORTFALSCH|2025-03-14" "ein berichtigter Beleg ist freigegeben"
archiv stop vermittler 2>/dev/null
lege_ab spaet <<< "KENNWORTSPAET Dachrinne abgedichtet"
lege_ab hand <<< "KENNWORTHAND Gebühren der Gemeinde"
lege_ab leer <<< "KENNWORTLEER Dachrinne ausgetauscht"
lege_ab tag <<< "KENNWORTTAG Abschlag für Wasser, Zähler neben der Dachrinne"
if ! finde KENNWORTSPAET || ! finde KENNWORTHAND || ! finde KENNWORTLEER || ! finde KENNWORTTAG; then schlecht "ohne Vermittler kommen Belege ins Archiv"; fi
selbst=$(sende POST correspondents/ '{"name":"Selbst Gewählt"}' | jq .id)
sende PATCH "documents/$(nummer KENNWORTHAND)/" "{\"correspondent\":$selbst}" >/dev/null
sende PATCH "documents/$(nummer KENNWORTLEER)/" '{"correspondent":null}' >/dev/null
sende PATCH "documents/$(nummer KENNWORTTAG)/" "$(api 'tags/?page_size=100' | jq -c '{tags: [.results[] | select(.name == "Haus" or .name == "Eingang") | .id]}')" >/dev/null
# Wie bei einem Stromausfall, und die Warteschlange ist danach leer.
archiv kill webserver broker db 2>/dev/null
archiv rm -f -v broker >/dev/null 2>&1
docker run --rm --network none --entrypoint sh -v "$DATEN:/daten" "$DB_IMAGE" -c 'rm -rf /daten/warteschlange/*'
archiv up -d --wait --wait-timeout 150 webserver 2>/dev/null || schlecht "das Archiv startet ohne Vermittler"
[ "$(beleg KENNWORTSPAET)" = "Musterfirma Dachbau|Rechnung|Eingang|spaet|$HEUTE" ] || schlecht "ohne Vermittler gelten die Regeln ($(beleg KENNWORTSPAET))"
[ -z "$(notiz KENNWORTSPAET)" ] || schlecht "ein Ausfall gilt nicht als Antwort ($(notiz KENNWORTSPAET))"
gut "ohne Vermittler kommen Belege ins Archiv und tragen, was die Regeln wissen"
archiv up -d --no-build --no-deps --wait --wait-timeout 60 vermittler 2>/dev/null || schlecht "der Vermittler startet"
erwarte KENNWORTSPAET "Musterfirma Dachbau|Rechnung||Titel KENNWORTSPAET|2025-03-14" "die Auswertung wird nachgeholt, auch nach einem Absturz mit leerer Warteschlange"
gut "die Auswertung wird nachgeholt, auch nach einem Absturz mit leerer Warteschlange"
erwarte KENNWORTHAND "Selbst Gewählt|Bescheid|Eingang|hand|$HEUTE" "von Hand Eingetragenes bleibt, Leeres wird gefüllt"
[[ "$(notiz KENNWORTHAND)" == *"Claude liest: Absender „Stadtwerke Probe“ statt „Selbst Gewählt“"*"Deine Angaben bleiben."* ]] || schlecht "Claude nennt seine Lesart ($(notiz KENNWORTHAND))"
erwarte KENNWORTLEER "-|Rechnung|Eingang|leer|$HEUTE" "von Hand Geleertes bleibt leer"
for _ in $(seq 30); do [ -z "$(notiz KENNWORTLEER)" ] || break; sleep 2; done
[[ "$(notiz KENNWORTLEER)" == *"Claude liest: Absender „Musterfirma Dachbau“ statt nichts. Deine Angaben bleiben."* && "$(beleg KENNWORTLEER)" == "-|"* ]] ||
    schlecht "von Hand Geleertes füllt Claude nicht wieder ($(beleg KENNWORTLEER), $(notiz KENNWORTLEER))"
erwarte KENNWORTTAG "Stadtwerke Probe|Bescheid|Eingang,Haus|Titel KENNWORTTAG|2025-03-14" "ein Schlagwort von Hand hält nur die Schlagwörter fest"
gut "was ein Mensch inzwischen geändert oder geleert hat, bleibt"

# --- Lernen ---
archiv stop vermittler 2>/dev/null
verwalte document_create_classifier >/dev/null || schlecht "Lernen"
lege_ab lernt <<< "KENNWORTLERNT Abschlag für Strom und Wasser, Zähler abgelesen"
erwarte KENNWORTLERNT "Stadtwerke Probe|Bescheid|Eingang,Haus,Steuer|lernt|$HEUTE" "die Regeln wissen allein, was Claude freigegeben hat"
gut "aus freigegebenen Belegen lernen die Regeln, auch den neuen Absender"
archiv up -d --no-build --no-deps --wait --wait-timeout 60 vermittler 2>/dev/null || schlecht "der Vermittler startet"
erwarte KENNWORTLERNT "Stadtwerke Probe|Bescheid|Eingang,Haus,Steuer|Titel KENNWORTLERNT|2025-03-14" "erkennt Claude nichts, bleiben die Regelwerte"
[[ "$(notiz KENNWORTLERNT)" == *"Claude liest: Absender nichts statt „Stadtwerke Probe“"* && "$(notiz KENNWORTLERNT)" != *"Deine Angaben"* ]] || schlecht "ohne Angaben von Hand nennt die Notiz keine ($(notiz KENNWORTLERNT))"
gut "erkennt Claude nichts, bleiben die Regelwerte, und der Beleg bleibt im Eingang"

# --- Unsichere Absender ---
# Vier bestätigte Belege von zwei weiteren Absendern, damit das Lernen sich zwischen mehreren entscheiden muss.
verwalte shell -c "
from documents.models import Correspondent, Document, DocumentType
for absender, art, texte in (
    ('Gärtnerei Probe', 'Vertrag', ('Gärtnerei: Hecke geschnitten, Rasen gemäht', 'Gärtnerei: Rasen gedüngt, Hecke gepflanzt')),
    ('Schornsteinfeger Probe', 'Wartungsprotokoll', ('Schornsteinfeger: Kamin gekehrt, Heizung gemessen', 'Schornsteinfeger: Heizung geprüft, Kamin besichtigt')),
):
    wer = Correspondent.objects.create(name=absender, matching_algorithm=Correspondent.MATCH_AUTO)
    for text in texte:
        Document.objects.create(title=text, content=text, checksum=text[:64], mime_type='text/plain', correspondent=wer, document_type=DocumentType.objects.get(name=art))" >/dev/null 2>"$ARBEIT/fehler" ||
    { tail -n 3 "$ARBEIT/fehler" >&2; schlecht "bestätigte Belege anlegen"; }
verwalte document_create_classifier >/dev/null || schlecht "Lernen aus mehreren Absendern"
lege_ab unklar <<< "KENNWORTUNKLAR Hecke und Rasen, dazu Kamin"
lege_ab klar <<< "KENNWORTKLAR Gärtnerei: Rasen gedüngt, Hecke geschnitten"
# Ohne diese Ausgangslage bewiese der Rest nichts: Absender und Art liegen zwischen der Schwelle von Paperless und der strengeren.
sicherheit=$(verwalte shell -c "
from documents.classifier import load_classifier
from documents.models import Document
lernen = load_classifier()
for wort in 'KENNWORTUNKLAR', 'KENNWORTKLAR':
    X = lernen._vectorize(Document.objects.get(content__contains=wort).suggestion_content)
    werte = [netz.predict_proba(X)[0].max() for netz in (lernen.correspondent_classifier, lernen.document_type_classifier)]
    print('Lage', 'unsicher' if all(0.3 < w < 0.5 for w in werte) else 'sicher' if all(w > 0.5 for w in werte) else 'gemischt', *werte)" 2>/dev/null | grep '^Lage')
[ "$(cut -d' ' -f2 <<< "$sicherheit" | paste -sd,)" = unsicher,sicher ] || schlecht "Ausgangslage für unsichere Absender ($sicherheit)"
# Claude erkennt bei beiden nichts, es bleibt also stehen, was das Lernen eingetragen hat.
erwarte KENNWORTUNKLAR "-|Vertrag|Eingang|Titel KENNWORTUNKLAR|2025-03-14" "ein unsicherer Absender bleibt leer, die Art nicht"
erwarte KENNWORTKLAR "Gärtnerei Probe|Vertrag|Eingang|Titel KENNWORTKLAR|2025-03-14" "ein sicherer Absender wird eingetragen"
gaertnerei=$(api 'correspondents/?page_size=100' | jq '.results[] | select(.name == "Gärtnerei Probe") | .id')
[ "$(api "documents/$(nummer KENNWORTUNKLAR)/suggestions/" | jq -c .correspondents)" = "[$gaertnerei]" ] || schlecht "der unsichere Absender steht als Vorschlag bereit"
gut "ein unsicherer Absender bleibt leer und steht beim Öffnen als Vorschlag bereit; ein sicherer wird eingetragen, die Art wie bisher"
ungeprueft 9
