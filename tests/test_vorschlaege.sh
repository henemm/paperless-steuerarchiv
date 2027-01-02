#!/usr/bin/env bash
# Steuerfelder neuer Belege im Wegwerf-Archiv: Die Regeln lesen, Claude prüft und ergänzt. Statt claude antwortet ein Ersatzprogramm.
# Drei unabhängige Teile:
#   test_vorschlaege.sh             alle Felder außer „Person“, dazu Nachtrag des Steuerfachs und Zahlungsziele
#   test_vorschlaege.sh person      das Feld „Person“
#   test_vorschlaege.sh lohnanteil  der Lohnanteil, auch an vorhandenen Rechnungen
set -euo pipefail
cd "$(dirname "$0")/.."

TEIL=${1:-}
case "$TEIL" in
    '') ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18777} ;;
    person) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18809} ;;
    lohnanteil) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18813} ;;
    *) echo "Aufruf: test_vorschlaege.sh [person | lohnanteil]" >&2; exit 1 ;;
esac
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export COMPOSE_FILE=compose.yaml:compose.vermittler.yaml:$ARBEIT/zusatz.yaml ARCHIV_KI=true
api() { local pfad=$1; shift; curl -sS --fail-with-body -K "$ARBEIT/anmeldung" "$@" "$ADRESSE/api/$pfad"; }
# Was Claude als Lohnanteil liest, zählt nur, wenn es so im Beleg steht. Die Regeln kennen das Wort „Arbeitsleistung“ nicht.
LOHNZEILE="Darin Arbeitsleistung inkl. MwSt 803,25 EUR"
mit_lohn() { sed "${LOHNZEILE:+/^Rechnungsbetrag /a $LOHNZEILE}"; }
lege_ab() { mit_lohn | lege_ein "$1.txt"; }
beleg() { api 'documents/?page_size=100' | jq --arg wort "$1" '.results[] | select(.content | contains($wort))'; }
notiz() { beleg "$1" | jq -r '[.notes[].note | select(startswith("Claude, Steuerfelder: "))] | join(" / ")'; }
# Betrag|Lohnanteil|Zahlungsdatum|Zahlungsart|Frist|Steuerjahr|Steuerkategorie|geprüft, „-“ für leer
felder() {
    beleg "$1" | jq -r --argjson f "$(api 'custom_fields/?page_size=100')" '
        [.custom_fields[] | . as $e | ($f.results[] | select(.id == $e.field)) as $feld | {
            ($feld.name): (if $e.value == null then "-" elif $feld.data_type == "select"
                then ($feld.extra_data.select_options[] | select(.id == $e.value) | .label) else ($e.value | tostring) end)}]
        | add // {} | [.["Betrag", "Lohnanteil", "Zahlungsdatum", "Zahlungsart", "Frist", "Steuerjahr", "Steuerkategorie", "geprüft"] | . // "fehlt"] | join("|")'
}
schlagwort() { api 'tags/?page_size=100' | jq --arg name "$1" '.results[] | select(.name == $name) | .id'; }
steuer() { beleg "$1" | jq --argjson tag "$(schlagwort Steuer)" '.tags | index($tag) != null'; }
# Wartet bis zu zwei Minuten auf diese Felder.
erwarte() {
    local stand=''
    for _ in $(seq 60); do
        stand=$(felder "$1")
        [ "$stand" = "$2" ] && return
        sleep 2
    done
    printf 'erwartet: %s\ngefunden: %s\nNotiz: %s\n' "$2" "$stand" "$(notiz "$1")" >&2
    schlecht "$3"
}
erwarte_notiz() {
    for _ in $(seq 60); do
        [ "$(notiz "$1")" = "$2" ] && return
        sleep 2
    done
    schlecht "$3 ($(notiz "$1"))"
}
nr() { beleg "$1" | jq .id; }
kennung() { api 'custom_fields/?page_size=100' | jq --arg name "$1" '.results[] | select(.name == $name) | .id'; }
# option <Wert> [<Feld>, sonst Person]: seine Kennung in der Auswahl, als JSON
option() { api 'custom_fields/?page_size=100' | jq --arg name "$1" --arg feld "${2:-Person}" '.results[] | select(.name == $feld) | .extra_data.select_options[] | select(.label == $name) | .id'; }
alle_fragen() { find "$ARBEIT/protokoll" -name 'KENNWORT*' ! -name KENNWORTSTUMM -exec cat {} + | wc -l; }
# steht_unter <Gruppe> <Kennwort>, in der Ausgabe eines Nachtrags ($liste)
steht_unter() { grep -qE "^$1: [0-9]+ \(Beleg (.*, )?$(nr "$2")[,)]" <<< "$liste" || schlecht "$2 steht unter „$1“ ($liste)"; }
# von_hand <Kennwort> <Feld> <Wert als JSON>
von_hand() {
    finde "$1" || schlecht "ohne Vermittler kommen Belege ins Archiv"
    api "documents/$(beleg "$1" | jq .id)/" -X PATCH -H 'Content-Type: application/json' \
        -d "$(beleg "$1" | jq --argjson feld "$(kennung "$2")" --argjson wert "$3" \
            '{custom_fields: [.custom_fields[] | if .field == $feld then .value = $wert else . end]}')" >/dev/null || schlecht "„$2“ von Hand"
}
# Felder, Schlagwörter und Notizen aller Belege, ohne den Zeitpunkt der letzten Änderung.
stand() { api 'documents/?page_size=1000' | jq -S '[.results[] | {id, tags, custom_fields, notes: [.notes[].note]}] | sort_by(.id)'; }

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
    volumes: ["$PWD/tests/vorschlaege_ersatz.py:/ersatz/claude:ro", "$ARBEIT/protokoll:/protokoll"]
YAML
archiv build --quiet vermittler >/dev/null || schlecht "Abbild bauen"
starte
lege_konto_an
ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"
VOLL="EUR1143.00|EUR803.25|2025-03-20|Überweisung|-|2025|Handwerker und Haushaltshilfe|false"
declare -A TEXTE
# lege_viele_ab <Name>...: in einem Aufruf, denn jeder einzelne dauert fast eine Minute. In welcher Reihenfolge, ist offen.
lege_viele_ab() {
    local ordner ausgabe wort
    ordner=$(mktemp -d "$ARBEIT/viele.XXXXXX")
    for wort in "$@"; do echo "KENNWORT$wort"$'\n'"${TEXTE[$wort]:-$TEXT}" | mit_lohn > "$ordner/$wort.txt"; done
    ausgabe=$(ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/importieren.sh "$ordner" 2>&1) || schlecht "Belege $* einlesen ($ausgabe)"
}

if [ "$TEIL" = person ]; then
# --- Person: erst mit der Einstellung, aus der Liste oder wenn Regeln und Claude dasselbe lesen ---
fragt_nach_person() { jq -r '.auftrag[]' "$ARBEIT/protokoll/$1" | grep -q '"Person"'; }
TEXT=$'Tom Beispiel\nWartung der Heizung\nRechnungsbetrag 1.143,00 EUR'
TEXTE=([ALLES]=$'Dachrinne erneuert\nRechnungsbetrag 1.143,00 EUR' [NIEMAND]=$'Wartung der Heizung\nRechnungsbetrag 1.143,00 EUR'
    [SPENDE]=$'Zuwendungsbestätigung\nTom Beispiel\nRechnungsbetrag 1.143,00 EUR'
    [STUMM]=$'Wartung der Heizung\nRechnungsbetrag 1.143,00 EUR' [OHNESTRASSE]=$'Monatsabo Musterzeitung\nGartenstraße 1\nRechnungsbetrag 1.143,00 EUR')
lege_viele_ab ALLES STUMM OHNESTRASSE
erwarte KENNWORTALLES "$VOLL" "ohne die Einstellung stehen die anderen Felder am Beleg"
if fragt_nach_person KENNWORTALLES; then schlecht "ohne die Einstellung fragt niemand nach der Person"; fi
PERSONEN=$DATEN/konfiguration/steuerfach/personen.json
(umask 077; cat > "$PERSONEN") <<< '{"personen": [{"person": "Tom", "namen": ["Tom Beispiel"]}, {"person": "Erika", "namen": ["Erika Beispiel"]}], "zuordnung": [{"fach": "Spenden", "person": "gemeinsam"}]}'
ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung mit Personen einrichten"
# Der Name der Person am Beleg, „-“ für leer.
wem() {
    beleg "$1" | jq -r --argjson f "$(api 'custom_fields/?page_size=100' | jq '.results[] | select(.name == "Person")')" \
        '[.custom_fields[] | select(.field == $f.id) | .value as $w | $f.extra_data.select_options[] | select(.id == $w) | .label] | first // "-"'
}
# erwarte_person <Kennwort> <Person> <Notiz ab der Person, leer für keine> <Prüfung>
erwarte_person() {
    local anfang="Claude, Steuerfelder: Frist offen, unsicher gelesen: 28.03.2025"
    erwarte_notiz "$1" "$anfang${3:+; $3}." "$4"
    [ "$(wem "$1")" = "$2" ] || schlecht "$4 ($(wem "$1"))"
}
archiv stop vermittler 2>/dev/null
lege_viele_ab EINIG STREIT OHNEWEN GEWAEHLT GELEERT SPENDE NIEMAND
von_hand KENNWORTGEWAEHLT Person "$(option Erika)"
von_hand KENNWORTGELEERT Person "$(option Erika)"
von_hand KENNWORTGELEERT Person null
archiv up -d --no-build --no-deps --wait --wait-timeout 60 vermittler 2>/dev/null || schlecht "der Vermittler startet"
erwarte_person KENNWORTEINIG Tom "" "lesen Regeln und Claude dieselbe Person, steht sie im Feld"
erwarte_person KENNWORTSTREIT - "Person offen, gelesen: Erika, die Regeln lesen Tom" "bei einem Widerspruch bleibt die Person leer"
erwarte_person KENNWORTSPENDE gemeinsam "Steuerkategorie Spenden, Claude liest Handwerker und Haushaltshilfe; Person gemeinsam laut Liste, Claude liest Tom" "die Zuordnungsliste gilt vor Claude"
erwarte_person KENNWORTNIEMAND - "Person unklar" "nennt der Beleg niemanden, steht das am Beleg"
erwarte_person KENNWORTOHNEWEN - "" "ohne „Steuer“ keine Person"
fragt_nach_person KENNWORTEINIG || schlecht "mit der Einstellung wird Claude nach der Person gefragt"
jq -r .text "$ARBEIT/protokoll/KENNWORTSTREIT" | grep -q "^Values found.*Person" && schlecht "Claude erfährt nicht, wen die Regeln lesen"
gut "„Person“ kommt aus der Liste oder wenn Regeln und Claude dasselbe lesen, sonst bleibt sie leer und steht als Notiz da"
erwarte_person KENNWORTGEWAEHLT Erika "Person bleibt Erika, Claude liest Tom" "eine von Hand gewählte Person bleibt"
erwarte_person KENNWORTGELEERT - "" "eine von Hand geleerte Person bleibt leer"
gut "von Hand gewählt oder geleert bleibt „Person“, wie sie ist"
# Neu in der Einstellung, aber noch nicht in der Auswahl des Felds: Claude kennt sie nicht und liest den Empfänger.
jq '.personen += [{"person": "Mia", "namen": ["Mia Beispiel"]}]' "$PERSONEN" > "$ARBEIT/personen" && cat "$ARBEIT/personen" > "$PERSONEN"
lege_ab neuling <<< $'KENNWORTNEULING Wartung der Heizung\nTom Beispiel\nPatientin: Mia Beispiel\nRechnungsbetrag 1.143,00 EUR'
erwarte_person KENNWORTNEULING - "„Mia“ fehlt in der Auswahl von „Person“" "wer in der Auswahl fehlt, wird nicht durch jemand anderen ersetzt"
gut "fehlt jemand in der Auswahl, bleibt „Person“ leer und der Beleg sagt es"
echo '{"personen": [' > "$PERSONEN"
lege_ab bruch <<< "KENNWORTBRUCH"$'\n'"$TEXT"
erwarte_person KENNWORTBRUCH - "die Einstellung der Personen ist nicht lesbar" "eine kaputte Einstellung steht am Beleg"
[ "$(felder KENNWORTBRUCH)" = "$VOLL" ] || schlecht "eine kaputte Einstellung hält die anderen Felder nicht auf ($(felder KENNWORTBRUCH))"
gut "eine kaputte Einstellung der Personen hält nichts auf und fällt auf"

# --- Person an vorhandenen Belegen nachtragen ---
personen() { ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/personen.sh "$@" 2>"$ARBEIT/personenlauf"; }
# So endet der Lauf, ohne etwas zu ändern: bricht_ab <Meldung> <Prüfung>
bricht_ab() {
    if personen eintragen >/dev/null; then schlecht "$2"; fi
    grep -q "$1" "$ARBEIT/personenlauf" || { tail -n 5 "$ARBEIT/personenlauf" >&2; schlecht "$2: Der Grund wird genannt"; }
    [ "$(stand)" = "$vorher" ] || schlecht "$2: Es ändert sich nichts"
}
# Person und Notiz des Nachtrags
nachgelesen() { echo "$(wem "$1")|$(beleg "$1" | jq -r '[.notes[].note | select(startswith("Nachtrag: "))] | join(" / ")')"; }
fragen() { wc -l < "$ARBEIT/protokoll/$1"; }
# Alles an den Belegen außer „Person“ und den Notizen
uebriges() {
    api 'documents/?page_size=1000' | jq -S --argjson person "$(kennung Person)" '[.results[]
        | {id, title, content, created, correspondent, document_type, tags, felder: [.custom_fields[] | select(.field != $person)]}] | sort_by(.id)'
}
ohne_namen() { ! grep -qiE "Tom|Erika|gemeinsam|Beispiel|Musterfirma|Titel" <<< "$1" || schlecht "die Ausgabe nennt keine Namen ($1)"; }
# Diese Belege liest Claude noch ohne die Einstellung, also ohne „Person“.
rm "$PERSONEN"
TEXTE[NACHSPENDE]=${TEXTE[SPENDE]}
# Auf die Reihenfolge dieser vier Gruppen kommt es unten an, wenn Claude nicht erreichbar ist.
GRUPPEN=("NACHSPENDE NACHEINIG" NACHGELEERT "NACHSTREIT NACHWAHL" NACHGEPRUEFT)
# shellcheck disable=SC2086  # mehrere Namen je Gruppe
for gruppe in "${GRUPPEN[@]}"; do lege_viele_ab $gruppe; done
erwarte_person KENNWORTNACHSPENDE - "Steuerkategorie Spenden, Claude liest Handwerker und Haushaltshilfe" "ohne die Einstellung bleibt „Person“ leer"
for wort in EINIG GELEERT STREIT WAHL GEPRUEFT; do erwarte_person "KENNWORTNACH$wort" - "" "ohne die Einstellung bleibt „Person“ leer"; done
von_hand KENNWORTNACHGELEERT Person "$(option Erika)"
von_hand KENNWORTNACHGELEERT Person null
von_hand KENNWORTNACHGEPRUEFT geprüft true
# Diesen Beleg hat Claude nicht lesen können, ein Fach bekommt er von Hand.
erwarte_notiz KENNWORTSTUMM "Claude, Steuerfelder: nicht gelesen, Claude gab keine brauchbare Antwort." "eine unbrauchbare Antwort ist am Beleg sichtbar"
von_hand KENNWORTSTUMM Steuerkategorie "$(option "Handwerker und Haushaltshilfe" Steuerkategorie)"
vorher=$(stand)
bricht_ab "personen.json fehlt" "ohne die Einstellung bricht der Nachtrag ab"
(umask 077; echo '{"personen": [' > "$PERSONEN")
bricht_ab "personen.json nicht lesbar, nichts geändert" "eine kaputte Einstellung bricht den Nachtrag ab"
cat "$ARBEIT/personen" > "$PERSONEN"
bricht_ab "fehlt jemand aus personen.json, nichts geändert" "wer in der Auswahl fehlt, bricht den Nachtrag ab"
jq '.personen |= map(select(.person != "Mia"))' "$ARBEIT/personen" > "$PERSONEN"
if personen eintragen "$(nr KENNWORTNACHEINIG)x" >/dev/null; then schlecht "nur Belegnummern sind erlaubt"; fi
gut "mit einer fehlenden, kaputten oder unvollständigen Einstellung trägt der Nachtrag nichts ein und nennt den Grund"

gefragt=$(alle_fragen)
liste=$(personen zeigen) || { tail -n 5 "$ARBEIT/personenlauf" >&2; schlecht "Personen zeigen"; }
[ "$(stand)|$(alle_fragen)" = "$vorher|$gefragt" ] || schlecht "zeigen ändert nichts und fragt Claude nicht"
steht_unter "würde eingetragen, laut Liste" KENNWORTNACHSPENDE
steht_unter "Claude würde gefragt, die Regeln finden jemanden" KENNWORTNACHEINIG
steht_unter "Claude würde gefragt, die Regeln finden niemanden" KENNWORTALLES
steht_unter "hat schon eine Person, bleibt" KENNWORTEINIG
steht_unter "schon gelesen und offen, bleibt" KENNWORTSTREIT
steht_unter "von Hand geleert, bleibt" KENNWORTNACHGELEERT
steht_unter "geprüft, bleibt" KENNWORTNACHGEPRUEFT
steht_unter "ohne Steuerkategorie, bleibt" KENNWORTOHNESTRASSE
ohne_namen "$liste"
gut "zeigen zählt, was die Liste entscheidet und was Claude lesen müsste, ändert nichts und nennt keine Namen"

archiv stop vermittler 2>/dev/null
# Zwischen den Störungen liegt ein Beleg, für den Claude nicht gebraucht wird.
nummern=()
for gruppe in "${GRUPPEN[@]}"; do
    # Innerhalb einer Gruppe ist die Reihenfolge offen.
    mapfile -t -O "${#nummern[@]}" nummern < <(for wort in $gruppe; do nr "KENNWORT$wort"; done | sort -n)
done
[ "${#nummern[@]}" = 6 ] || schlecht "Vorbedingung: Alle sechs Belege liegen im Archiv"
printf '%s\n' "${nummern[@]}" | sort -nc || schlecht "Vorbedingung: Die Belege liegen in dieser Reihenfolge im Archiv"
if getan=$(personen eintragen "${nummern[@]}"); then schlecht "ohne Claude endet der Lauf mit einem Fehler"; fi
grep -q "Claude ist nicht erreichbar, angehalten" "$ARBEIT/personenlauf" || schlecht "der Lauf sagt, warum er anhält ($getan)"
! grep -qw "${nummern[5]}" <<< "$getan" || schlecht "nach drei Störungen ohne Antwort dazwischen geht es nicht weiter ($getan)"
[ "$(nachgelesen KENNWORTNACHSPENDE)" = "gemeinsam|Nachtrag: Person gemeinsam laut Liste." ] || schlecht "die Liste braucht Claude nicht ($(nachgelesen KENNWORTNACHSPENDE))"
if personen eintragen "$(nr KENNWORTNACHEINIG)" >/dev/null; then schlecht "auch eine einzelne Störung endet mit einem Fehler"; fi
grep -q "Ein neuer Aufruf holt die offenen nach" "$ARBEIT/personenlauf" || schlecht "der Lauf sagt, dass noch etwas offen ist"
for wort in EINIG STREIT WAHL; do [ "$(nachgelesen "KENNWORTNACH$wort")" = "-|" ] || schlecht "was Claude nicht gelesen hat, bleibt offen ($wort)"; done
gut "ist Claude nicht erreichbar, hält der Lauf an, und was offen ist, bleibt ohne Notiz"

archiv up -d --no-build --no-deps --wait --wait-timeout 60 vermittler 2>/dev/null || schlecht "der Vermittler startet"
# warte_auf_frage <Zahl>: so oft wurde Claude nach KENNWORTNACHWAHL gefragt
warte_auf_frage() {
    for _ in $(seq 120); do [ "$(fragen KENNWORTNACHWAHL)" = "$1" ] && return; sleep 1; done
    schlecht "Claude wird beim Nachtragen gefragt"
}
ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/personen.sh eintragen "$(nr KENNWORTNACHWAHL)" >/dev/null 2>"$ARBEIT/abgebrochen" &
lauf=$!
warte_auf_frage 2
if personen zeigen >/dev/null; then schlecht "zwei Läufe zugleich gibt es nicht"; fi
grep -q "Es läuft schon ein Aufruf" "$ARBEIT/personenlauf" || schlecht "der zweite Lauf sagt, warum er nicht beginnt"
kill "$lauf"
if wait "$lauf"; then schlecht "ein Abbruch endet mit einem Fehler"; fi
grep -q "Abgebrochen" "$ARBEIT/abgebrochen" || schlecht "der Abbruch wird gemeldet ($(cat "$ARBEIT/abgebrochen"))"
touch "$ARBEIT/protokoll/nachwahl"
sleep 5
rm "$ARBEIT/protokoll/nachwahl"
personen zeigen >/dev/null || schlecht "nach einem Abbruch läuft im Container nichts weiter ($(tail -n 1 "$ARBEIT/personenlauf"))"
[ "$(nachgelesen KENNWORTNACHWAHL)" = "-|" ] || schlecht "nach einem Abbruch wird nichts mehr eingetragen ($(nachgelesen KENNWORTNACHWAHL))"
gut "ein Abbruch hält auch das Programm im Container an, und zwei Läufe zugleich gibt es nicht"

uebrig=$(uebriges)
personen eintragen > "$ARBEIT/getan" &
lauf=$!
# Während Claude diesen Beleg liest, wählt ein Mensch selbst.
warte_auf_frage 3
von_hand KENNWORTNACHWAHL Person "$(option Erika)"
touch "$ARBEIT/protokoll/nachwahl"
wait "$lauf" || { tail -n 5 "$ARBEIT/personenlauf" >&2; schlecht "Personen eintragen"; }
getan=$(cat "$ARBEIT/getan")
[ "$(uebriges)" = "$uebrig" ] || schlecht "außer „Person“ und der Notiz ändert sich an keinem Beleg etwas"
# nachtrag_ist <Kennwort> <Person>|<Notiz> <Prüfung>
nachtrag_ist() { [ "$(nachgelesen "$1")" = "$2" ] || schlecht "$3 ($1: $(nachgelesen "$1"))"; }
nachtrag_ist KENNWORTNACHEINIG "Tom|Nachtrag: Person Tom." "lesen Regeln und Claude dieselbe Person, wird sie nachgetragen"
nachtrag_ist KENNWORTBRUCH "Tom|Nachtrag: Person Tom." "nachgeholt wird auch, was an der kaputten Einstellung hing"
nachtrag_ist KENNWORTNACHSTREIT "-|Nachtrag: Person offen, gelesen: Erika, die Regeln lesen Tom." "bei einem Widerspruch bleibt die Person leer"
nachtrag_ist KENNWORTALLES "-|Nachtrag: Person unklar." "nennt der Beleg niemanden, steht das am Beleg"
nachtrag_ist KENNWORTNACHSPENDE "gemeinsam|Nachtrag: Person gemeinsam laut Liste." "Eingetragenes bekommt keine zweite Notiz"
nachtrag_ist KENNWORTNACHWAHL "Erika|" "was ein Mensch wählt, während Claude liest, bleibt"
nachtrag_ist KENNWORTNACHGELEERT "-|" "von Hand Geleertes bleibt leer"
nachtrag_ist KENNWORTNACHGEPRUEFT "-|" "Geprüftes bleibt"
nachtrag_ist KENNWORTSTUMM "-|" "ohne brauchbare Antwort bleibt der Beleg offen"
grep -q "^Beleg $(nr KENNWORTSTUMM): offen, keine brauchbare Antwort" <<< "$getan" || schlecht "die Ausgabe nennt, was offen ist ($getan)"
[ "$(felder KENNWORTNACHEINIG)" = "$VOLL" ] || schlecht "die anderen Felder bleiben ($(felder KENNWORTNACHEINIG))"
ohne_namen "$getan"
gut "eintragen füllt „Person“ nach Liste oder Regeln und Claude; Geprüftes und von Hand Geändertes bleibt"

nachher=$(stand)
gefragt=$(alle_fragen)
personen eintragen >/dev/null || schlecht "zweiter Lauf"
[ "$(stand)|$(alle_fragen)" = "$nachher|$gefragt" ] || schlecht "ein zweiter Lauf ändert nichts und fragt nur nach dem, was offen ist"
personen eintragen "$(nr KENNWORTNACHSTREIT)" >/dev/null || schlecht "eintragen mit Nummer"
[ "$(fragen KENNWORTNACHSTREIT)|$(alle_fragen)" = "3|$((gefragt + 1))" ] || schlecht "mit Nummer liest Claude genau diesen Beleg noch einmal"
gut "ein zweiter Lauf ändert nichts mehr, mit Nummer liest Claude einen Beleg noch einmal"

# --- Nachtrag an einem gefüllten Archiv ---
# shellcheck disable=SC2016
angelegt=$(archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && programm=$(cat) &&
    exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$programm"' < tests/personen_viele.py) || schlecht "viele Belege anlegen"
[ "$angelegt" = 400 ] || schlecht "Vorbedingung: 400 weitere Belege liegen im Archiv ($angelegt)"
# Je Zeile: Anzahl, Kennwort, Person und Notiz des Nachtrags
lage() {
    api 'documents/?page_size=1000' | jq -r --argjson f "$(api 'custom_fields/?page_size=100' | jq '.results[] | select(.name == "Person")')" '
        ($f.extra_data.select_options | map({(.id): .label}) | add) as $namen | .results[] | select(.content | startswith("KENNWORTVIELE"))
        | [(.content | split("\n")[0] | ltrimstr("KENNWORTVIELE")), ([.custom_fields[] | select(.field == $f.id) | .value | values | $namen[.]] | first // "-"),
           ([.notes[].note | select(startswith("Nachtrag: "))] | join(" / "))] | join("|")' | LC_ALL=C sort | uniq -c | sed 's/^ *//'
}
vorher=$(stand)
uebrig=$(uebriges)
gefragt=$(alle_fragen)
SECONDS=0
liste=$(personen zeigen) || { tail -n 5 "$ARBEIT/personenlauf" >&2; schlecht "Personen in einem gefüllten Archiv zeigen"; }
echo "     Zeigen: $SECONDS Sekunden"
[ "$(stand)|$(alle_fragen)" = "$vorher|$gefragt" ] || schlecht "zeigen ändert auch in einem gefüllten Archiv nichts"
# KENNWORTSTUMM ist noch offen und zählt mit.
for zeile in "würde eingetragen, laut Liste: 160" "Claude würde gefragt, die Regeln finden jemanden: 130" "Claude würde gefragt, die Regeln finden niemanden: 91"; do
    grep -q "^$zeile (" <<< "$liste" || schlecht "zeigen zählt richtig: $zeile ($liste)"
done
SECONDS=0
getan=$(personen eintragen) || { tail -n 5 "$ARBEIT/personenlauf" >&2; schlecht "Personen in einem gefüllten Archiv eintragen"; }
echo "     Eintragen: $SECONDS Sekunden"
erwartet='160 LISTE|gemeinsam|Nachtrag: Person gemeinsam laut Liste.
110 EINIG|Tom|Nachtrag: Person Tom.
60 CLAUDE|Erika|Nachtrag: Person Erika.
30 NIEMAND|-|Nachtrag: Person unklar.
20 STREIT|-|Nachtrag: Person offen, gelesen: Erika, die Regeln lesen Tom.
10 GEPRUEFT|-|
10 GELEERT|-|'
diff <(sort <<< "$erwartet") <(lage | sort) >&2 || schlecht "jeder der vielen Belege bekommt genau das Richtige"
[ "$(uebriges)" = "$uebrig" ] || schlecht "außer „Person“ und der Notiz ändert sich auch an vielen Belegen nichts"
[ "$(alle_fragen)" = "$((gefragt + 220))" ] || schlecht "Claude liest jeden Beleg genau einmal ($gefragt, $(alle_fragen))"
ohne_namen "$getan"
nachher=$(stand)
personen eintragen >/dev/null || schlecht "zweiter Lauf in einem gefüllten Archiv"
[ "$(stand)|$(alle_fragen)" = "$nachher|$((gefragt + 220))" ] || schlecht "ein zweiter Lauf ändert auch in einem gefüllten Archiv nichts"
gut "auch an 400 weiteren Belegen stimmt jede „Person“, und sonst ändert sich nichts"
echo "Alle Prüfungen bestanden."
exit
fi

if [ "$TEIL" = lohnanteil ]; then
# --- Lohnanteil: Die Regeln gelten, Claude liest nur nach, was sie nicht finden. Gerechnet wird im Programm, auch aus Positionen. ---
MIT_STEUER=$'Summe netto 960,50 EUR\nzzgl. 19 % MwSt 182,50 EUR\nRechnungsbetrag 1.143,00 EUR'
TEXTE=([NETTO]=$'Wartung der Heizung\nLohnkosten netto 675,00 EUR\n'"$MIT_STEUER" [NACHGELESEN]=$'Wartung der Heizung\nArbeitsleistung netto 675,00 EUR\n'"$MIT_STEUER"
    [UNEINIG]=$'Wartung der Heizung\nLohnkosten netto 675,00 EUR\n'"$MIT_STEUER" [MEHRERE]=$'Rechnung Nr. 47110\nWartung der Heizung\nRechnung Nr. 47220\nRechnungsbetrag 1.143,00 EUR'
    [LOHNOFFEN]=$'Wartung der Heizung\nArbeitsleistung 675,00 EUR\n'"$MIT_STEUER")
for wort in LOHNHAND LOHNGEPRUEFT LOHNVOLL LOHNGELEERT; do TEXTE[$wort]=${TEXTE[NETTO]}; done
TEXTE[LOHNGROSS]=${TEXTE[NETTO]/675,00/900,00}
# Ohne Lohnanteil, aber mit Positionen: „Material“ kennen die Regeln, die Pumpe ordnet Claude zu.
TEXTE[LOHNSTUNDEN]=$'Wartung der Heizung\nPos. Bezeichnung Menge Gesamtpreis\n1 Arbeitszeit 9 Std 675,00\n2 Material 285,50\n'"$MIT_STEUER"
for wort in LOHNWARE LOHNUNKLAR; do TEXTE[$wort]=${TEXTE[LOHNSTUNDEN]/Material/Umwälzpumpe}; done
# Nicht im Fach für Handwerker, und einer, auf den Claude unbrauchbar antwortet.
TEXTE[LOHNFREMD]=$'Zuwendungsbestätigung\nRechnungsbetrag 1.143,00 EUR' TEXTE[STUMM]=$'Wartung der Heizung\nRechnungsbetrag 1.143,00 EUR'
LOHNZEILE='' lege_viele_ab "${!TEXTE[@]}"
# erwarte_lohn <Kennwort> <Lohnanteil> <Notiz zum Lohnanteil> <Prüfung>
erwarte_lohn() {
    erwarte_notiz "$1" "Claude, Steuerfelder: Frist offen, unsicher gelesen: 28.03.2025; Lohnanteil $3." "$4"
    [ "$(felder "$1")" = "${VOLL/EUR803.25/$2}" ] || schlecht "$4 ($(felder "$1"))"
}
GERECHNET="803,25 € gerechnet aus 675,00 € netto und 19 % Mehrwertsteuer"
TAUSENDER="1.071,00 € gerechnet aus 900,00 € netto und 19 % Mehrwertsteuer"
WIDERSPRUCH="offen, die Regeln lesen 803,25 €, Claude liest 300,00 €"
SAMMELBELEG="offen, mehrere Rechnungen in einem Beleg, Claude liest 803,25 €"
UNGEWISS="offen, ohne Angabe, ob mit oder ohne Mehrwertsteuer, Claude liest 675,00 € netto"
AUSZEILEN="803,25 € aus den Positionen für Arbeit: Arbeitszeit 675,00 €; gerechnet aus 675,00 € netto und 19 % Mehrwertsteuer; nicht gezählt: %s 285,50 € (Material)"
REGELZEILEN=${AUSZEILEN/\%s/Material} CLAUDEZEILEN=${AUSZEILEN/\%s/Umwälzpumpe}
UNKLAREZEILE="offen, unklare Position: Umwälzpumpe 285,50 €"
erwarte_lohn KENNWORTNETTO EUR803.25 "$GERECHNET" "aus dem Nettobetrag der Regeln wird brutto"
erwarte_lohn KENNWORTNACHGELESEN EUR803.25 "$GERECHNET" "auch aus dem Nettobetrag, den nur Claude findet"
erwarte_lohn KENNWORTUNEINIG - "$WIDERSPRUCH" "bei einem Widerspruch bleibt der Lohnanteil leer"
erwarte_lohn KENNWORTMEHRERE - "$SAMMELBELEG" "mehrere Rechnungen in einem Beleg ergeben keinen Lohnanteil"
erwarte_lohn KENNWORTLOHNOFFEN - "$UNGEWISS" "ohne „netto“ im Beleg rechnet niemand"
erwarte_lohn KENNWORTLOHNSTUNDEN EUR803.25 "$REGELZEILEN" "aus den Arbeitszeilen, die die Regeln kennen"
erwarte_lohn KENNWORTLOHNWARE EUR803.25 "$CLAUDEZEILEN" "auch wenn Claude die Ware zuordnet"
erwarte_lohn KENNWORTLOHNUNKLAR - "$UNKLAREZEILE" "mit einer unklaren Position bleibt der Lohnanteil leer"
for wort in LOHNHAND LOHNGEPRUEFT LOHNVOLL LOHNGELEERT; do erwarte_lohn "KENNWORT$wort" EUR803.25 "$GERECHNET" "Vorbedingung für den Nachtrag"; done
erwarte_lohn KENNWORTLOHNGROSS EUR1071.00 "$TAUSENDER" "auch ein Betrag über tausend Euro"
erwarte KENNWORTLOHNFREMD "EUR1143.00|-|2025-03-20|Überweisung|-|2025|Spenden|false" "Vorbedingung: nicht im Fach für Handwerker"
erwarte_notiz KENNWORTSTUMM "Claude, Steuerfelder: nicht gelesen, Claude gab keine brauchbare Antwort." "Vorbedingung: eine unbrauchbare Antwort"
gut "der Lohnanteil kommt aus den Regeln oder wörtlich aus dem Beleg, sonst bleibt er leer und der Grund steht am Beleg"

# --- Lohnanteil an vorhandenen Rechnungen nachtragen und zurücknehmen ---
lohnlauf() { ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/lohnanteil.sh "$@" 2>"$ARBEIT/lohnlauf"; }
# ist <Kennwort> <Lohnanteil> <Notiz des Nachtrags> <Prüfung>
ist() {
    local gefunden
    gefunden=$(beleg "$1" | jq -r --argjson feld "$(kennung Lohnanteil)" '(.custom_fields[] | select(.field == $feld) | .value // "-")
        + "|" + ([.notes[].note | select(startswith("Nachtrag: "))] | join(" / "))')
    [ "$gefunden" = "$2|${3:+Nachtrag: Lohnanteil $3.}" ] || schlecht "$4 ($1: $gefunden)"
}
# Der Stand ohne den Lohnanteil und die Notizen des Nachtrags
uebriges() {
    stand | jq -S --argjson feld "$(kennung Lohnanteil)" 'map(.custom_fields |= map(select(.field != $feld)) | .notes |= map(select(startswith("Nachtrag: ") | not)))'
}
# Die ersten stehen für Belege, die schon vor dem Lohnanteil im Archiv lagen: leer und ohne Spur im Verlauf. Den letzten hat
# Claude auf einen Hinweis hin geleert, das steht ohne Konto im Verlauf.
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell --no-imports' >/dev/null <<'PY' || schlecht "Lohnanteil leeren"
from documents.models import CustomFieldInstance
zeilen = CustomFieldInstance.objects.filter(field__name="Lohnanteil")
zeilen.filter(document__content__regex="KENNWORT(NETTO|NACHGELESEN|LOHNGEPRUEFT|LOHNGROSS|LOHNSTUNDEN|LOHNWARE)").update(value_monetary=None)
zeile = zeilen.get(document__content__contains="KENNWORTLOHNGELEERT")
zeile.value_monetary = None
zeile.save(update_fields=["value_monetary"])
PY
von_hand KENNWORTLOHNHAND Lohnanteil null
von_hand KENNWORTLOHNGEPRUEFT geprüft true
von_hand KENNWORTSTUMM Steuerkategorie "$(option "Handwerker und Haushaltshilfe" Steuerkategorie)"
UNBERUEHRT="KENNWORTLOHNHAND KENNWORTLOHNGELEERT KENNWORTLOHNGEPRUEFT KENNWORTLOHNFREMD KENNWORTSTUMM"
vorher=$(stand)
sonst=$(uebriges)
gefragt=$(alle_fragen)

liste=$(lohnlauf zeigen) || { tail -n 5 "$ARBEIT/lohnlauf" >&2; schlecht "Lohnanteil zeigen"; }
[ "$(stand)|$(alle_fragen)" = "$vorher|$gefragt" ] || schlecht "zeigen ändert nichts und fragt Claude nicht"
steht_unter "die Regeln finden einen Lohnanteil" KENNWORTNETTO
steht_unter "die Regeln finden einen Lohnanteil" KENNWORTUNEINIG
steht_unter "die Regeln finden einen Lohnanteil" KENNWORTLOHNSTUNDEN
steht_unter "die Regeln finden keinen: kein Lohnanteil genannt" KENNWORTLOHNWARE
steht_unter "die Regeln finden keinen: kein Lohnanteil genannt" KENNWORTNACHGELESEN
steht_unter "die Regeln finden keinen: mehrere Rechnungen in einem Beleg" KENNWORTMEHRERE
steht_unter "hat schon einen Lohnanteil, bleibt" KENNWORTLOHNVOLL
steht_unter "von Hand geleert, bleibt" KENNWORTLOHNHAND
steht_unter "früher geleert, bleibt" KENNWORTLOHNGELEERT
steht_unter "geprüft, bleibt" KENNWORTLOHNGEPRUEFT
steht_unter "nicht im Fach „Handwerker und Haushaltshilfe“, bleibt" KENNWORTLOHNFREMD
! grep -qE "[0-9],[0-9]{2}|Musterfirma|Titel" <<< "$liste" || schlecht "die Ausgabe nennt keine Beträge und Namen ($liste)"
if lohnlauf eintragen "$(nr KENNWORTNETTO)x" >/dev/null; then schlecht "nur Belegnummern sind erlaubt"; fi
gut "zeigen zählt, was die Regeln finden und was warum bleibt, ändert nichts und fragt Claude nicht"

abfrage=$(api 'saved_views/?page_size=100' | jq -r '.results[] | select(.name == "Handwerker ohne Lohnanteil") | .filter_rules[] | select(.rule_type == 42) | .value')
in_ansicht() { api documents/ -G --data-urlencode "custom_field_query=$abfrage" --data-urlencode page_size=100 | jq -c '[.results[].id] | sort'; }
nummern() { for wort; do nr "KENNWORT$wort"; done | jq -sc sort; }
[ "$(in_ansicht)" = "$(nummern NETTO NACHGELESEN LOHNGROSS LOHNSTUNDEN LOHNWARE LOHNUNKLAR UNEINIG MEHRERE LOHNOFFEN LOHNHAND LOHNGELEERT LOHNGEPRUEFT STUMM)" ] || schlecht "die Ansicht zeigt genau die Rechnungen ohne Lohnanteil ($(in_ansicht))"

archiv stop vermittler 2>/dev/null
if getan=$(lohnlauf eintragen); then schlecht "ohne Claude endet der Lauf mit einem Fehler"; fi
[ "$(grep -c '^Beleg [0-9]*: offen, Claude war nicht erreichbar$' <<< "$getan")" = 3 ] || schlecht "nach drei Störungen hintereinander geht es nicht weiter ($getan)"
grep -q "Claude ist nicht erreichbar, angehalten" "$ARBEIT/lohnlauf" || schlecht "der Lauf sagt, warum er anhält ($(tail -n 3 "$ARBEIT/lohnlauf"))"
if lohnlauf eintragen "$(nr KENNWORTNETTO)" >/dev/null; then schlecht "auch eine einzelne Störung endet mit einem Fehler"; fi
grep -q "Ein neuer Aufruf holt die offenen nach" "$ARBEIT/lohnlauf" || schlecht "der Lauf sagt, dass noch etwas offen ist"
[ "$(stand)" = "$vorher" ] || schlecht "ohne Claude ändert sich nichts"
archiv up -d --no-build --no-deps --wait --wait-timeout 60 vermittler 2>/dev/null || schlecht "der Vermittler startet"
gut "ist Claude nicht erreichbar, hält der Lauf an und ändert nichts"

getan=$(lohnlauf eintragen) || { tail -n 5 "$ARBEIT/lohnlauf" >&2; schlecht "Lohnanteil eintragen"; }
! grep -qE "[0-9],[0-9]{2}|Musterfirma|Titel" <<< "$getan" || schlecht "die Ausgabe nennt keine Beträge und Namen ($getan)"
ist KENNWORTNETTO EUR803.25 "$GERECHNET" "aus dem Nettobetrag der Regeln wird brutto"
ist KENNWORTNACHGELESEN EUR803.25 "$GERECHNET" "was die Regeln nicht finden, liest Claude"
ist KENNWORTUNEINIG - "$WIDERSPRUCH" "bei einem Widerspruch bleibt der Lohnanteil leer"
ist KENNWORTMEHRERE - "$SAMMELBELEG" "mehrere Rechnungen in einem Beleg ergeben keinen Lohnanteil"
ist KENNWORTLOHNOFFEN - "$UNGEWISS" "ohne „netto“ im Beleg rechnet niemand"
ist KENNWORTLOHNGROSS EUR1071.00 "$TAUSENDER" "auch ein Betrag über tausend Euro"
ist KENNWORTLOHNSTUNDEN EUR803.25 "$REGELZEILEN" "aus den Arbeitszeilen, die die Regeln kennen"
ist KENNWORTLOHNWARE EUR803.25 "$CLAUDEZEILEN" "auch wenn Claude die Ware zuordnet"
ist KENNWORTLOHNUNKLAR - "$UNKLAREZEILE" "mit einer unklaren Position bleibt der Lohnanteil leer"
ist KENNWORTLOHNVOLL EUR803.25 "" "Vorhandenes bleibt"
for wort in $UNBERUEHRT; do ist "$wort" - "" "bleibt, wie es war"; done
[ "$(uebriges)" = "$sonst" ] || schlecht "sonst ändert sich nichts"
[ "$(in_ansicht)" = "$(nummern UNEINIG MEHRERE LOHNOFFEN LOHNUNKLAR LOHNHAND LOHNGELEERT LOHNGEPRUEFT STUMM)" ] || schlecht "Eingetragenes verlässt die Ansicht ($(in_ansicht))"
gut "eintragen füllt den Lohnanteil nach denselben Regeln wie bei neuen Belegen; Vorhandenes, Geprüftes und Geleertes bleibt"

nachher=$(stand)
gefragt=$(alle_fragen)
lohnlauf eintragen >/dev/null || schlecht "zweiter Lauf"
[ "$(stand)|$(alle_fragen)" = "$nachher|$gefragt" ] || schlecht "ein zweiter Lauf ändert nichts und fragt nicht noch einmal"
lohnlauf eintragen "$(nr KENNWORTUNEINIG)" >/dev/null || schlecht "offenen Beleg erneut lesen"
ist KENNWORTUNEINIG - "$WIDERSPRUCH" "erneut gelesen trägt ein Beleg nur die neue Notiz"
[ "$(alle_fragen)" -gt "$gefragt" ] || schlecht "mit Nummer liest Claude noch einmal"
gut "ein zweiter Lauf ändert nichts mehr, mit Nummer wird neu gelesen"

von_hand KENNWORTNACHGELESEN Lohnanteil '"EUR5.00"'
lohnlauf zuruecknehmen >/dev/null || { tail -n 5 "$ARBEIT/lohnlauf" >&2; schlecht "Lohnanteil zurücknehmen"; }
ist KENNWORTNACHGELESEN EUR5.00 "" "von Hand Geändertes bleibt beim Zurücknehmen"
ohne_geaenderten() { jq --argjson nummer "$(nr KENNWORTNACHGELESEN)" 'map(select(.id != $nummer))'; }
[ "$(stand | ohne_geaenderten)" = "$(ohne_geaenderten <<< "$vorher")" ] || schlecht "nach dem Zurücknehmen ist alles wie vor dem Nachtrag"
nachher=$(stand)
lohnlauf eintragen >/dev/null || schlecht "Lauf nach dem Zurücknehmen"
[ "$(stand)" = "$nachher" ] || schlecht "Zurückgenommenes kommt nicht von selbst wieder"
lohnlauf eintragen "$(nr KENNWORTNETTO)" >/dev/null || schlecht "eintragen mit Nummer"
ist KENNWORTNETTO EUR803.25 "$GERECHNET" "mit Nummer wird Zurückgenommenes wieder eingetragen"
ist KENNWORTUNEINIG - "" "andere bleiben dabei, wie sie sind"
gut "zuruecknehmen stellt den Stand vor dem Nachtrag her, von Hand Geändertes bleibt"

nimm_zurueck() { lohnlauf zuruecknehmen "$@" >/dev/null || { tail -n 5 "$ARBEIT/lohnlauf" >&2; schlecht "Lohnanteil zurücknehmen $*"; }; }
von_hand KENNWORTNETTO geprüft true
nimm_zurueck "$(nr KENNWORTNETTO)"
ist KENNWORTNETTO EUR803.25 "$GERECHNET" "seither Geprüftes bleibt beim Zurücknehmen"
von_hand KENNWORTNETTO geprüft false
api "documents/$(nr KENNWORTNETTO)/notes/?id=$(beleg KENNWORTNETTO | jq '.notes[] | select(.note | startswith("Nachtrag: ")) | .id')" -X DELETE >/dev/null || schlecht "Notiz von Hand löschen"
nimm_zurueck
ist KENNWORTNETTO EUR803.25 "" "ist die Notiz von Hand gelöscht, bleibt der Wert ohne Nummer stehen"
nimm_zurueck "$(nr KENNWORTNETTO)"
ist KENNWORTNETTO - "" "mit Nummer geht es auch ohne die Notiz zurück"
nachher=$(stand)
nimm_zurueck
[ "$(stand)" = "$nachher" ] || schlecht "ein zweites Zurücknehmen ändert nichts"
gut "zuruecknehmen lässt Geprüftes stehen und leert ohne Notiz nur auf ausdrücklichen Auftrag"

# --- Der Lohnanteil eines Sammelbelegs wird auf Auftrag geleert, der alte Wert steht in der Notiz ---
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell --no-imports' >/dev/null <<'PY' || schlecht "Lohnanteil am Sammelbeleg"
from documents.models import CustomFieldInstance
zeile = CustomFieldInstance.objects.get(field__name="Lohnanteil", document__content__contains="KENNWORTMEHRERE")
zeile.value_monetary = "EUR1300.50"
zeile.save(update_fields=["value_monetary"])
PY
leere() { getan=$(lohnlauf leeren "$@") || { tail -n 5 "$ARBEIT/lohnlauf" >&2; schlecht "Lohnanteil leeren $*"; }; }
SAMMEL=$(nr KENNWORTMEHRERE)
GELEERT="geleert, vorher 1.300,50 €: mehrere Rechnungen in einem Beleg"
vorher=$(stand)
sonst=$(uebriges)
gefragt=$(alle_fragen)
if lohnlauf leeren >/dev/null; then schlecht "leeren verlangt eine Belegnummer"; fi
von_hand KENNWORTMEHRERE geprüft true
leere "$SAMMEL"
ist KENNWORTMEHRERE EUR1300.50 "" "Geprüftes wird nicht geleert"
von_hand KENNWORTMEHRERE geprüft false
[ "$(stand)" = "$vorher" ] || schlecht "bis hierher ist nichts geleert"
leere "$SAMMEL" "$(nr KENNWORTLOHNVOLL)" "$(nr KENNWORTNETTO)"
! grep -qE "[0-9],[0-9]{2}|Musterfirma|Titel" <<< "$getan" || schlecht "die Ausgabe nennt keine Beträge und Namen ($getan)"
ist KENNWORTMEHRERE - "$GELEERT" "der Sammelbeleg ist geleert, der alte Wert steht in der Notiz"
ist KENNWORTLOHNVOLL EUR803.25 "" "eine einzelne Rechnung wird nicht geleert"
ist KENNWORTNETTO - "" "wo nichts steht, kommt keine Notiz dazu"
[ "$(uebriges)|$(alle_fragen)" = "$sonst|$gefragt" ] || schlecht "leeren ändert sonst nichts und fragt Claude nicht"
nachher=$(stand)
leere "$SAMMEL"
lohnlauf eintragen "$SAMMEL" >/dev/null || schlecht "eintragen nach dem Leeren"
[ "$(stand)|$(alle_fragen)" = "$nachher|$gefragt" ] || schlecht "Geleertes bleibt geleert, auch beim nächsten Lauf"
nimm_zurueck
[ "$(stand)" = "$vorher" ] || schlecht "zuruecknehmen trägt den alten Wert wieder ein"
leere "$SAMMEL"
von_hand KENNWORTMEHRERE Lohnanteil '"EUR5.00"'
nimm_zurueck "$SAMMEL"
ist KENNWORTMEHRERE EUR5.00 "" "seither von Hand Geändertes bleibt beim Zurücknehmen"
leere "$SAMMEL"
ist KENNWORTMEHRERE EUR5.00 "" "von Hand Eingetragenes wird nicht geleert"
gut "leeren nimmt nur Sammelbelegen den Lohnanteil, und zuruecknehmen stellt ihn wieder her"
echo "Alle Prüfungen bestanden."
exit
fi

# --- Vorschlagen ---
lege_ab alles <<< $'KENNWORTALLES Dachrinne erneuert\nRechnungsbetrag 1.000,00 EUR'
lege_ab privat <<< $'KENNWORTPRIVAT Dachrinne erneuert\nRechnungsbetrag 1.143,00 EUR'
lege_ab spaet <<< $'KENNWORTSPAET Dachrinne erneuert\nRechnungsbetrag 1.143,00 EUR'
lege_ab kaputt <<< $'KENNWORTKAPUTT Dachrinne erneuert\nRechnungsbetrag 1.143,00 EUR'
# Auch hier antwortet Claude unbrauchbar, das Fach bleibt deshalb bis zum Nachtrag leer.
lege_ab stumm <<< $'KENNWORTSTUMM Wartung der Heizung\nRechnungsbetrag 1.143,00 EUR'
erwarte KENNWORTALLES "$VOLL" "sichere Werte stehen in den Feldern"
erwarte_notiz KENNWORTALLES "Claude, Steuerfelder: Betrag 1.143,00 €, die Regeln lesen 1.000,00 €; Frist offen, unsicher gelesen: 28.03.2025." "Abweichung und Unsicheres stehen am Beleg"
jq -r .text "$ARBEIT/protokoll/KENNWORTALLES" | grep -qF '"Betrag": "1000.00"' || schlecht "Claude sieht die Werte der Regeln"
gut "Sicheres wird eingetragen, Unsicheres bleibt leer, Abweichungen von den Regeln stehen am Beleg"

erwarte KENNWORTPRIVAT "EUR1143.00|EUR803.25|2025-03-20|Überweisung|-|-|-|false" "ohne „Steuer“ weder Steuerjahr noch Kategorie"
gut "ohne das Schlagwort „Steuer“ bleiben Steuerjahr und Steuerkategorie leer"

# Ohne Datum kennt das Archiv nur den Ankunftstag. Claude nähme hier das Jahr, das die Frage als Ausstellung nennt.
lege_ab datumslos <<< $'KENNWORTDATUMSLOS Dachrinne erneuert\nRechnungsbetrag 1.143,00 EUR'
erwarte KENNWORTDATUMSLOS "EUR1143.00|EUR803.25|-|Überweisung|-|-|Handwerker und Haushaltshilfe|false" "ohne Datum am Beleg bleibt das Steuerjahr leer"
jq -r .text "$ARBEIT/protokoll/KENNWORTDATUMSLOS" | grep -qxF "Date of issue according to the archive: unknown" || schlecht "Claude erfährt, dass das Archiv kein Datum kennt"
! jq -r .text "$ARBEIT/protokoll/KENNWORTDATUMSLOS" | grep -qF '"Steuerjahr"' || schlecht "auch die Regeln lesen kein Steuerjahr"
gut "aus dem Ankunftstag eines neuen Belegs wird kein Steuerjahr"

# --- Regeln und Zuordnungsliste vor Claude, das immer „Handwerker und Haushaltshilfe“ liest und hier kein „Steuer“ vergibt ---
LISTE=$DATEN/konfiguration/steuerfach/zuordnung.json
(umask 077; cat > "$LISTE") <<< '[{"absender": "Musterfirma Dachbau", "art": "Rechnung", "fach": "Arbeit", "produkte": ["Musterprogramm Plus"]}]'
lege_ab liste <<< $'KENNWORTOHNELISTE Monatsabo Musterprogramm\nPlus\nRechnungsbetrag 1.143,00 EUR'
lege_ab anderes <<< $'KENNWORTOHNEPRODUKT Monatsabo Musterspiel\nRechnungsbetrag 1.143,00 EUR'
lege_ab strasse <<< $'KENNWORTOHNESTRASSE Monatsabo Musterzeitung\nGartenstraße 1\nRechnungsbetrag 1.143,00 EUR'
lege_ab regel <<< $'KENNWORTOHNEREGEL Zuwendungsbestätigung\nRechnungsbetrag 1.143,00 EUR'
OHNE_FACH="EUR1143.00|EUR803.25|2025-03-20|Überweisung|-"
erwarte KENNWORTOHNELISTE "$OHNE_FACH|2025|Arbeit|false" "das Fach aus der Liste gilt"
erwarte_notiz KENNWORTOHNELISTE "Claude, Steuerfelder: Frist offen, unsicher gelesen: 28.03.2025; Steuerkategorie Arbeit laut Liste, Claude liest Handwerker und Haushaltshilfe." "das Fach aus der Liste steht am Beleg"
[ "$(steuer KENNWORTOHNELISTE)" = true ] || schlecht "mit dem Fach aus der Liste kommt das Schlagwort „Steuer“"
erwarte KENNWORTOHNEREGEL "$OHNE_FACH|2025|Spenden|false" "das Fach der Regeln gilt"
erwarte_notiz KENNWORTOHNEREGEL "Claude, Steuerfelder: Frist offen, unsicher gelesen: 28.03.2025; Steuerkategorie Spenden, Claude liest Handwerker und Haushaltshilfe." "Claudes andere Lesart steht am Beleg"
[ "$(steuer KENNWORTOHNEREGEL)" = true ] || schlecht "mit dem Fach der Regeln kommt das Schlagwort „Steuer“"
erwarte KENNWORTOHNEPRODUKT "$OHNE_FACH|-|-|false" "ein anderes Produkt desselben Absenders bleibt ohne Fach"
[ "$(steuer KENNWORTOHNEPRODUKT)" = false ] || schlecht "ein anderes Produkt bekommt kein „Steuer“"
erwarte KENNWORTOHNESTRASSE "$OHNE_FACH|-|-|false" "ein allgemeines Wort wie „Garten“ macht noch keinen Steuerbeleg"
[ "$(steuer KENNWORTOHNESTRASSE)" = false ] || schlecht "ein allgemeines Wort bringt kein „Steuer“"
gut "das Fach kommt aus Regeln und Liste vor Claude und bringt „Steuer“ und das Steuerjahr mit"

echo '[{"absender": "Musterfirma Dachbau"' > "$LISTE"
lege_ab kaputteliste <<< $'KENNWORTOHNELESBARE Zuwendungsbestätigung\nRechnungsbetrag 1.143,00 EUR'
erwarte KENNWORTOHNELESBARE "$OHNE_FACH|2025|Spenden|false" "eine kaputte Liste hält die anderen Werte nicht auf"
erwarte_notiz KENNWORTOHNELESBARE "Claude, Steuerfelder: Frist offen, unsicher gelesen: 28.03.2025; Steuerkategorie Spenden, Claude liest Handwerker und Haushaltshilfe; die Zuordnungsliste ist nicht lesbar." "die kaputte Liste steht am Beleg"
rm "$LISTE"
gut "eine kaputte Zuordnungsliste hält nichts auf und fällt auf"

erwarte_notiz KENNWORTKAPUTT "Claude, Steuerfelder: nicht gelesen, Claude gab keine brauchbare Antwort." "eine unbrauchbare Antwort ist am Beleg sichtbar"
[ "$(felder KENNWORTKAPUTT)" = "-|-|-|-|-|-|-|false" ] || schlecht "eine unbrauchbare Antwort trägt nichts ein ($(felder KENNWORTKAPUTT))"
gut "eine unbrauchbare Antwort trägt nichts ein und ist sichtbar"

erwarte KENNWORTSPAET "$VOLL" "nach einer Störung fragt das Archiv noch einmal"
[ "$(wc -l < "$ARBEIT/protokoll/KENNWORTSPAET")" = 2 ] || schlecht "nach einer Störung genau eine weitere Frage"
gut "ist Claude gerade nicht erreichbar, wird die Frage nachgeholt"

# Nach einem Absturz ist die Warteschlange leer. Offen ist dann, was keine Notiz trägt.
nummer=$(beleg KENNWORTSPAET | jq '.notes[] | select(.note | startswith("Claude, Steuerfelder: ")) | .id')
api "documents/$(beleg KENNWORTSPAET | jq .id)/notes/?id=$nummer" -X DELETE >/dev/null || schlecht "Notiz löschen"
erwarte_notiz KENNWORTSPAET "Claude, Steuerfelder: Frist offen, unsicher gelesen: 28.03.2025." "ein offener Beleg wird ohne Warteschlange nachgeholt"
[ "$(wc -l < "$ARBEIT/protokoll/KENNWORTSPAET")" = 3 ] || schlecht "nachgeholt wird genau einmal"
gut "was offen blieb, holt das Archiv auch ohne Warteschlange nach"

# --- Von Hand Eingetragenes ---
archiv stop vermittler 2>/dev/null
lege_ab hand <<< $'KENNWORTHAND Dachrinne erneuert\nRechnungsbetrag 1.143,00 EUR'
von_hand KENNWORTHAND Betrag '"EUR5.00"'
# Ein Mensch hat die Schlagwörter gewählt, „Steuer“ ist nicht dabei.
lege_ab ohnesteuer <<< $'KENNWORTOHNESTEUER Zuwendungsbestätigung\nRechnungsbetrag 1.143,00 EUR'
finde KENNWORTOHNESTEUER || schlecht "ohne Vermittler kommen Belege ins Archiv"
privates=$(api tags/ -H 'Content-Type: application/json' -d '{"name": "Privates"}' | jq .id)
api "documents/$(beleg KENNWORTOHNESTEUER | jq .id)/" -X PATCH -H 'Content-Type: application/json' \
    -d "$(beleg KENNWORTOHNESTEUER | jq --argjson tag "$privates" '{tags: (.tags + [$tag])}')" >/dev/null || schlecht "Schlagwort von Hand"
archiv up -d --no-build --no-deps --wait --wait-timeout 60 vermittler 2>/dev/null || schlecht "der Vermittler startet"
erwarte KENNWORTHAND "EUR5.00${VOLL#EUR1143.00}" "von Hand Eingetragenes bleibt, Leeres wird gefüllt"
erwarte_notiz KENNWORTHAND "Claude, Steuerfelder: Betrag bleibt 5,00 €, Claude liest 1.143,00 €; Frist offen, unsicher gelesen: 28.03.2025." "Claude nennt seine Lesart"
erwarte KENNWORTOHNESTEUER "$OHNE_FACH|-|-|false" "von Hand gewählte Schlagwörter bleiben, ohne „Steuer“ kein Fach"
[ "$(steuer KENNWORTOHNESTEUER)" = false ] || schlecht "„Steuer“ kommt nicht gegen die Wahl eines Menschen dazu"
gut "von Hand Eingetragenes bleibt, die andere Lesart steht am Beleg"

# Auf „geprüft“ gesetzt, während Claude gerade liest.
lege_ab geprueft <<< $'KENNWORTGEPRUEFT Dachrinne erneuert\nRechnungsbetrag 1.143,00 EUR'
for _ in $(seq 120); do [ -e "$ARBEIT/protokoll/KENNWORTGEPRUEFT" ] && break; sleep 1; done
[ -e "$ARBEIT/protokoll/KENNWORTGEPRUEFT" ] || schlecht "Claude wird nach dem Beleg gefragt"
von_hand KENNWORTGEPRUEFT Betrag '"EUR5.00"'
von_hand KENNWORTGEPRUEFT geprüft true
[ -z "$(notiz KENNWORTGEPRUEFT)" ] || schlecht "die Änderung kommt vor der Antwort"
touch "$ARBEIT/protokoll/weiter"
erwarte_notiz KENNWORTGEPRUEFT "Claude, Steuerfelder: Betrag bleibt 5,00 €, Claude liest 1.143,00 €; Zahlungsdatum offen, gelesen: 20.03.2025; Zahlungsart offen, gelesen: Überweisung; Frist offen, unsicher gelesen: 28.03.2025; Steuerjahr offen, gelesen: 2025; Steuerkategorie offen, gelesen: Handwerker und Haushaltshilfe; Lohnanteil offen, Claude liest 803,25 €." "Lesart am geprüften Beleg"
[ "$(felder KENNWORTGEPRUEFT)" = "EUR5.00|-|-|-|-|-|-|true" ] || schlecht "ein geprüfter Beleg bleibt, wie er war ($(felder KENNWORTGEPRUEFT))"
gut "wird ein Beleg geprüft, während Claude liest, ändert sich nichts, er bekommt nur die Notiz"

# --- Steuerfach an vorhandenen Belegen nachtragen, ohne Claude ---
erwarte_notiz KENNWORTSTUMM "Claude, Steuerfelder: nicht gelesen, Claude gab keine brauchbare Antwort." "ohne Antwort bleibt das Fach leer"
archiv stop vermittler 2>/dev/null
nachtrag() { ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/steuerfach.sh "$@" 2>"$ARBEIT/nachtrag"; }
nachgetragen() { beleg "$1" | jq -r '[.notes[].note | select(startswith("Steuerfach nachgetragen: "))] | join(" / ")'; }
von_hand KENNWORTOHNELESBARE Steuerkategorie "$(api 'custom_fields/?page_size=100' | jq '.results[] | select(.name == "Steuerkategorie") | .extra_data.select_options[] | select(.label == "Kinder") | .id')"
von_hand KENNWORTOHNEREGEL Steuerkategorie null
von_hand KENNWORTSPAET Steuerjahr null
# Bei diesem Beleg hat ein Mensch das Feld ganz entfernt.
api "documents/$(beleg KENNWORTHAND | jq .id)/" -X PATCH -H 'Content-Type: application/json' \
    -d "$(beleg KENNWORTHAND | jq --argjson feld "$(kennung Steuerkategorie)" '{custom_fields: [.custom_fields[] | select(.field != $feld)]}')" >/dev/null || schlecht "Feld entfernen"
# Zwei Steuerbelege mit einem allgemeinen Wort: Einen hat Claude nie gelesen, beim anderen las es unsicher ein anderes Fach.
lege_ab ungelesen <<< $'KENNWORTUNGELESEN Wartung der Heizung\nRechnungsbetrag 1.143,00 EUR'
lege_ab unsicher <<< $'KENNWORTUNSICHER Wartung der Heizung\nRechnungsbetrag 1.143,00 EUR'
for wort in KENNWORTUNGELESEN KENNWORTUNSICHER; do
    finde "$wort" || schlecht "ohne Vermittler kommen Belege ins Archiv"
    api "documents/$(beleg "$wort" | jq .id)/" -X PATCH -H 'Content-Type: application/json' \
        -d "$(beleg "$wort" | jq --argjson tag "$(schlagwort Steuer)" '{tags: (.tags + [$tag] | unique)}')" >/dev/null || schlecht "„Steuer“ von Hand"
done
api "documents/$(beleg KENNWORTUNSICHER | jq .id)/notes/" -H 'Content-Type: application/json' \
    -d '{"note": "Claude, Steuerfelder: Steuerkategorie offen, unsicher gelesen: Spenden, die Regeln lesen Handwerker und Haushaltshilfe."}' >/dev/null || schlecht "Notiz anlegen"
# Belege, deren Steuerjahr nicht feststeht: Zwei tragen kein Datum, beim dritten ließ Claude das Jahr offen.
lege_ab ohnedatum <<< $'KENNWORTOHNEDATUM Zuwendungsbestätigung\nRechnungsbetrag 1.143,00 EUR'
lege_ab mitternacht <<< $'KENNWORTOHNEMITTERNACHT Zuwendungsbestätigung\nRechnungsbetrag 1.143,00 EUR'
lege_ab ohnejahr <<< $'KENNWORTOHNEJAHR Zuwendungsbestätigung vom 14.03.2025\nRechnungsbetrag 1.143,00 EUR'
for wort in KENNWORTOHNEDATUM KENNWORTOHNEMITTERNACHT KENNWORTOHNEJAHR; do finde "$wort" || schlecht "ohne Vermittler kommen Belege ins Archiv"; done
# Vor Mitternacht angekommen, danach eingelesen.
# shellcheck disable=SC2016
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell' >/dev/null <<ENDE || schlecht "Einlesen auf den nächsten Tag legen"
from datetime import timedelta
from django.db.models import F
from documents.models import Document
Document.objects.filter(pk=$(nr KENNWORTOHNEMITTERNACHT)).update(added=F("added") + timedelta(days=1))
ENDE
api "documents/$(beleg KENNWORTOHNEJAHR | jq .id)/notes/" -H 'Content-Type: application/json' \
    -d '{"note": "Claude, Steuerfelder: Steuerjahr offen, unsicher gelesen: 2024, die Regeln lesen 2025."}' >/dev/null || schlecht "Notiz anlegen"
vorher=$(stand)

echo '[{"absender": "Musterfirma Dachbau"' > "$LISTE"
if nachtrag eintragen >/dev/null; then schlecht "eine kaputte Liste bricht den Nachtrag ab"; fi
grep -q "Zuordnungsliste nicht lesbar, nichts geändert" "$ARBEIT/nachtrag" || schlecht "die kaputte Liste wird genannt"
echo '[{"absender": "Musterfirma Dachbau", "art": "Rechnung", "fach": "Abreit"}]' > "$LISTE"
if nachtrag eintragen >/dev/null; then schlecht "ein unbekanntes Fach bricht den Nachtrag ab"; fi
grep -q "unbekannte Fächer, nichts geändert: Abreit" "$ARBEIT/nachtrag" || schlecht "das unbekannte Fach wird genannt"
[ "$(stand)" = "$vorher" ] || schlecht "mit einer falschen Liste ändert sich nichts"
gut "mit einer falschen Zuordnungsliste trägt der Nachtrag nichts ein und nennt den Grund"

echo '[{"absender": "Musterfirma Dachbau", "art": "Rechnung", "fach": "Arbeit", "produkte": ["Musterspiel", "Dachrinne"]}]' > "$LISTE"
liste=$(nachtrag zeigen) || { tail -n 5 "$ARBEIT/nachtrag" >&2; schlecht "Nachtrag zeigen"; }
[ "$(stand)" = "$vorher" ] || schlecht "zeigen ändert nichts"
grep -qxF "Beleg $(nr KENNWORTOHNEPRODUKT): Steuerkategorie Arbeit laut Liste, vorher leer; Schlagwort „Steuer“ ergänzt; Steuerjahr 2025" <<< "$liste" || schlecht "zeigen nennt Fach, Schlagwort und Jahr ($liste)"
grep -qxF "Beleg $(nr KENNWORTALLES): Steuerkategorie Arbeit laut Liste, vorher Handwerker und Haushaltshilfe" <<< "$liste" || schlecht "zeigen nennt das bisherige Fach ($liste)"
grep -qxF "Beleg $(nr KENNWORTSTUMM): Steuerkategorie Handwerker und Haushaltshilfe, vorher leer; Steuerjahr 2025" <<< "$liste" || schlecht "ein allgemeines Wort füllt das leere Fach eines Steuerbelegs ($liste)"
! grep -q "^Beleg $(nr KENNWORTOHNESTRASSE):" <<< "$liste" || schlecht "ein allgemeines Wort macht auch beim Nachtragen keinen Steuerbeleg"
for wort in KENNWORTUNGELESEN KENNWORTUNSICHER; do
    ! grep -q "^Beleg $(nr "$wort"):" <<< "$liste" || schlecht "$wort: Ein allgemeines Wort kommt Claude nicht zuvor und widerspricht ihm nicht"
done
for wort in KENNWORTOHNEDATUM KENNWORTOHNEMITTERNACHT KENNWORTOHNEJAHR; do
    grep -qxF "Beleg $(nr "$wort"): Steuerkategorie Spenden, vorher leer; Schlagwort „Steuer“ ergänzt" <<< "$liste" || schlecht "$wort: Ein Steuerjahr, das nicht feststeht, bleibt leer ($liste)"
done
! grep -qi "musterfirma\|titel" <<< "$liste" || schlecht "die Ausgabe nennt keine Namen"
gut "zeigen nennt jede Änderung und ändert nichts"

getan=$(nachtrag eintragen) || { tail -n 5 "$ARBEIT/nachtrag" >&2; schlecht "Nachtrag eintragen"; }
[ "$(grep '^Beleg' <<< "$getan")" = "$(grep '^Beleg' <<< "$liste")" ] || schlecht "eingetragen wird genau das Gezeigte"
[ "$(felder KENNWORTOHNEPRODUKT)" = "$OHNE_FACH|2025|Arbeit|false" ] || schlecht "das Fach der Liste steht am Beleg ($(felder KENNWORTOHNEPRODUKT))"
[ "$(steuer KENNWORTOHNEPRODUKT)" = true ] || schlecht "„Steuer“ kommt dazu"
[ "$(nachgetragen KENNWORTOHNEPRODUKT)" = "Steuerfach nachgetragen: Steuerkategorie Arbeit laut Liste, vorher leer; Schlagwort „Steuer“ ergänzt; Steuerjahr 2025." ] || schlecht "die Notiz nennt den alten Wert ($(nachgetragen KENNWORTOHNEPRODUKT))"
[ "$(felder KENNWORTALLES)" = "${VOLL%|Handwerker*}|Arbeit|false" ] || schlecht "das Fach der Liste ersetzt das von Claude ($(felder KENNWORTALLES))"
gut "eintragen schreibt Fach, „Steuer“ und Steuerjahr und hält den alten Wert am Beleg fest"

[ "$(felder KENNWORTOHNELESBARE)" = "$OHNE_FACH|2025|Kinder|false" ] || schlecht "ein von Hand gewähltes Fach bleibt ($(felder KENNWORTOHNELESBARE))"
[ "$(felder KENNWORTOHNEREGEL)" = "$OHNE_FACH|2025|-|false" ] || schlecht "ein von Hand geleertes Fach bleibt leer ($(felder KENNWORTOHNEREGEL))"
[ "$(felder KENNWORTHAND)" = "EUR5.00|EUR803.25|2025-03-20|Überweisung|-|2025|fehlt|false" ] || schlecht "ein von Hand entferntes Feld kommt nicht zurück ($(felder KENNWORTHAND))"
[ "$(felder KENNWORTSPAET)" = "$OHNE_FACH|-|Arbeit|false" ] || schlecht "ein von Hand geleertes Steuerjahr bleibt leer ($(felder KENNWORTSPAET))"
[ "$(felder KENNWORTOHNESTEUER)" = "$OHNE_FACH|-|-|false" ] || schlecht "ohne „Steuer“ nach Wahl eines Menschen kein Fach ($(felder KENNWORTOHNESTEUER))"
[ "$(felder KENNWORTGEPRUEFT)" = "EUR5.00|-|-|-|-|-|-|true" ] || schlecht "Geprüftes bleibt ($(felder KENNWORTGEPRUEFT))"
for wort in KENNWORTOHNELESBARE KENNWORTOHNEREGEL KENNWORTHAND KENNWORTOHNESTEUER KENNWORTGEPRUEFT; do
    [ -z "$(nachgetragen "$wort")" ] || schlecht "$wort bekommt keine Notiz"
done
gut "Geprüftes und von Hand Geändertes, Geleertes oder Entferntes bleibt"

nachher=$(stand)
if nachtrag eintragen | grep '^Beleg'; then schlecht "ein zweiter Lauf ändert nichts mehr"; fi
[ "$(stand)" = "$nachher" ] || schlecht "nach einem zweiten Lauf ist alles gleich"
gut "ein zweiter Lauf ändert nichts mehr"

# --- Zahlungsziele aus dem Feld „Frist“ vorhandener Belege nehmen, ohne Claude ---
fristen() { ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/fristen.sh "$@" 2>"$ARBEIT/fristen"; }
frist() { beleg "$1" | jq -r --argjson f "$(kennung Frist)" '.custom_fields[] | select(.field == $f) | .value // "-"'; }
entfernt() { beleg "$1" | jq -r '[.notes[].note | select(startswith("Frist entfernt: "))] | join(" / ")'; }
lege_ab ziel <<< $'KENNWORTZIEL Dachrinne\nZahlbar bis 15.09.2025 ohne Abzug'
lege_ab zielgeprueft <<< $'KENNWORTBEZAHLT Dachrinne\nZahlbar bis 15.09.2025 ohne Abzug'
lege_ab zielhand <<< $'KENNWORTSELBST Dachrinne\nZahlbar bis 15.09.2025 ohne Abzug'
lege_ab einspruch <<< $'KENNWORTEINSPRUCH Bescheid\nEinspruch möglich bis 15.09.2025'
lege_ab garantie <<< $'KENNWORTGARANTIE Vertrag\nPreisgarantie bis 15.09.2025'
lege_ab beides <<< $'KENNWORTBEIDES Bescheid\nEinspruch möglich bis 01.09.2025\nVielen Dank\nIhr Team\nRechnung\nDachrinne\nZahlbar bis 15.09.2025 ohne Abzug'
FRISTBELEGE="KENNWORTZIEL KENNWORTBEZAHLT KENNWORTSELBST KENNWORTEINSPRUCH KENNWORTGARANTIE KENNWORTBEIDES"
for wort in $FRISTBELEGE; do finde "$wort" || schlecht "ohne Vermittler kommen Belege ins Archiv"; done
# So trägt das Archiv selbst einen Wert ein: ohne Benutzer im Verlauf.
archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell --no-imports' >/dev/null <<'PY' || schlecht "Fristen eintragen"
from datetime import date
from documents.models import CustomField, CustomFieldInstance, Document
feld = CustomField.objects.get(name="Frist")
for beleg in Document.objects.filter(content__regex="KENNWORT(ZIEL|BEZAHLT|EINSPRUCH|GARANTIE|BEIDES)"): CustomFieldInstance.objects.update_or_create(document=beleg, field=feld, defaults={"value_date": date(2025, 9, 15)})
PY
von_hand KENNWORTSELBST Frist '"2025-09-15"'
von_hand KENNWORTBEZAHLT geprüft true
for wort in $FRISTBELEGE; do [ "$(frist "$wort")" = 2025-09-15 ] || schlecht "$wort hat vorher eine Frist"; done
vorher=$(stand)
liste=$(fristen zeigen) || { tail -n 5 "$ARBEIT/fristen" >&2; schlecht "Fristen zeigen"; }
[ "$(stand)" = "$vorher" ] || schlecht "zeigen ändert nichts"
[ "$(grep '^Beleg' <<< "$liste" | sort)" = "$(sort <<< "Beleg $(nr KENNWORTZIEL): Frist entfernt: 15.09.2025 ist ein Zahlungsziel
Beleg $(nr KENNWORTBEIDES): Frist entfernt: 15.09.2025 ist ein Zahlungsziel; im Text steht die Frist 01.09.2025, bitte prüfen")" ] || schlecht "zeigen nennt genau die Zahlungsziele ($liste)"
grep -q "^kein eindeutiges Zahlungsziel, bleibt: 2 (Beleg .*\b$(nr KENNWORTEINSPRUCH)\b" <<< "$liste" || schlecht "zeigen nennt, was unklar bleibt ($liste)"
getan=$(fristen entfernen) || { tail -n 5 "$ARBEIT/fristen" >&2; schlecht "Fristen entfernen"; }
[ "$(grep '^Beleg' <<< "$getan")" = "$(grep '^Beleg' <<< "$liste")" ] || schlecht "entfernt wird genau das Gezeigte"
[ "$(frist KENNWORTZIEL)|$(frist KENNWORTBEIDES)" = "-|-" ] || schlecht "das Feld ist danach leer"
[ "$(entfernt KENNWORTZIEL)" = "Frist entfernt: 15.09.2025 ist ein Zahlungsziel." ] || schlecht "der Tag steht als Notiz am Beleg ($(entfernt KENNWORTZIEL))"
for wort in KENNWORTBEZAHLT KENNWORTSELBST KENNWORTEINSPRUCH KENNWORTGARANTIE; do
    [ "$(frist "$wort")|$(entfernt "$wort")" = "2025-09-15|" ] || schlecht "$wort bleibt, wie es war"
done
nachher=$(stand)
getan=$(fristen entfernen) || schlecht "zweiter Lauf"
! grep -q '^Beleg' <<< "$getan" || schlecht "ein zweiter Lauf entfernt nichts mehr"
[ "$(stand)" = "$nachher" ] || schlecht "nach einem zweiten Lauf ist alles gleich"
if fristen entfernen "$(nr KENNWORTGARANTIE)x" >/dev/null; then schlecht "nur Belegnummern sind erlaubt"; fi
genannt=$(fristen zeigen "$(nr KENNWORTGARANTIE)" "$(nr KENNWORTSELBST)" "$(nr KENNWORTBEZAHLT)") || schlecht "zeigen mit Nummern"
[ "$(grep '^Beleg' <<< "$genannt")" = "Beleg $(nr KENNWORTGARANTIE): Frist entfernt: 15.09.2025 ist ein Zahlungsziel" ] || schlecht "zeigen nennt den genannten Beleg ($genannt)"
[ "$(stand)" = "$nachher" ] || schlecht "zeigen mit Nummern ändert nichts"
fristen entfernen "$(nr KENNWORTGARANTIE)" "$(nr KENNWORTSELBST)" "$(nr KENNWORTBEZAHLT)" >/dev/null || schlecht "entfernen mit Nummern"
[ "$(frist KENNWORTGARANTIE)|$(entfernt KENNWORTGARANTIE)" = "-|Frist entfernt: 15.09.2025 ist ein Zahlungsziel." ] || schlecht "ein genannter Beleg verliert das Zahlungsziel"
for wort in KENNWORTBEZAHLT KENNWORTSELBST KENNWORTEINSPRUCH; do
    [ "$(frist "$wort")|$(entfernt "$wort")" = "2025-09-15|" ] || schlecht "$wort bleibt, auch wenn andere genannt sind"
done
gut "Zahlungsziele gehen aus „Frist“, der Tag bleibt als Notiz; Geprüftes, von Hand Eingetragenes und andere Fristen bleiben"
echo "Alle Prüfungen bestanden."
