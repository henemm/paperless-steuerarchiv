#!/usr/bin/env bash
# Sichert ein Wegwerf-Archiv auf ein nachgestelltes, nur anfügbares Ziel, in vier unabhängigen Teilen:
#   test_sicherung.sh sichern     Verschlüsselung, Löschversuch, Störungen
#   test_sicherung.sh beschaedigt eine beschädigte Sicherung besteht die Rückspielprobe nicht
#   test_sicherung.sh probe       Rückspielprobe, Gegenproben zum Vergleich
#   test_sicherung.sh ernstfall   das Archiv ist verloren und kommt aus der Sicherung wieder
# Braucht zusätzlich restic und einen zweiten freien Port, den auf ARCHIV_TESTPORT folgenden.
set -euo pipefail
cd "$(dirname "$0")/.."
TEIL=${1:-}
case "$TEIL" in
    sichern) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18785} ;;
    probe) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18787} ;;
    ernstfall) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18789} ;;
    beschaedigt) ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18791} ;;
    *) echo "Aufruf: test_sicherung.sh sichern|beschaedigt|probe|ernstfall" >&2; exit 1 ;;
esac

# shellcheck source=tests/helfer.sh
. tests/helfer.sh
# shellcheck source=tests/ziel.sh
. tests/ziel.sh
export COMPOSE_PROJECT_NAME=$PROJEKT ARCHIV_ZUGANG=$ARBEIT/zugang
PASSWORT="Nur ein Test 1234"
STEMPEL=$DATEN/sicherung/sicherung-ok
PROTOKOLL=$DATEN/sicherung/protokoll
# Stellt das Programm des Betreibers nach: Jede Meldung wird eine Zeile.
export ARCHIV_MELDEN=$ARBEIT/melden
# shellcheck disable=SC2016 # $1 gehört ins erzeugte Programm
printf '#!/bin/sh\necho "$1" >> "%s"\n' "$ARBEIT/meldungen" > "$ARCHIV_MELDEN"
chmod +x "$ARCHIV_MELDEN"

sicherung() { scripts/sicherung.sh "$1" --ohne-laufwerk "${2:-$DATEN}" "${@:3}"; }
mit_passwort() { printf '%s\n' "$PASSWORT" "$PASSWORT" | sicherung "$@"; }
vertippt() { printf '%s\n' "$PASSWORT" "vertippt vertippt" | sicherung einrichten; }
klappt() { "$@" > "$ARBEIT/ausgabe" 2>&1 || { tail -n 20 "$ARBEIT/ausgabe" "$PROTOKOLL" >&2; schlecht "$*"; }; }
# Erwartet, dass der Befehl mit genau diesem Grund scheitert und keinen neuen Stempel setzt.
scheitert_mit() {
    local grund=$1 vorher; shift
    vorher=$(cat "$STEMPEL" 2>/dev/null || true)
    if "$@" > "$ARBEIT/ausgabe" 2>&1; then schlecht "scheitert: $grund"; fi
    grep -q "$grund" "$ARBEIT/ausgabe" || { tail -n 5 "$PROTOKOLL" >&2; schlecht "erwartet war: $grund, gemeldet wurde: $(cat "$ARBEIT/ausgabe")"; }
    [ "$vorher" = "$(cat "$STEMPEL" 2>/dev/null || true)" ] || schlecht "kein Stempel nach: $grund"
}
# shellcheck source=/dev/null
am_ziel() { (set -a; . "$ARCHIV_ZUGANG"; RESTIC_PASSWORD=$PASSWORT RESTIC_CACHE_DIR=$ARBEIT/cache restic "$@"); }
# Ein abgestürzter Lauf lässt am Ziel eine Sperre liegen, die alle anderen ausschließt.
hinterlasse_sperre() {
    # shellcheck source=/dev/null
    (set -a; . "$ARCHIV_ZUGANG"; RESTIC_PASSWORD=$PASSWORT RESTIC_CACHE_DIR=$ARBEIT/cache exec restic check >/dev/null 2>&1) &
    local lauf=$!
    # shellcheck disable=SC2016
    timeout 30 docker exec "$PROJEKT-ziel" sh -c 'until [ -n "$(ls /data/archiv/locks)" ]; do sleep 0.02; done' || schlecht "Prüfung sperrt das Ziel"
    kill -9 "$lauf"
    wait "$lauf" 2>/dev/null || true
    if am_ziel cat config >/dev/null 2>&1; then schlecht "die Sperre ist liegen geblieben"; fi
}
# Legt am Ziel einen weiteren Stand aus dem Ordner $1 an und nennt seine Kennung.
lege_stand_an() { (cd "$1"; am_ziel backup --json --host archiv export sicherung/datenbank.sql konfiguration geheimnisse bank) | jq -r 'select(.message_type == "summary").snapshot_id'; }
staende() { am_ziel snapshots --json | jq length; }
api() { curl -fsS -K "$ARBEIT/anmeldung" -H 'Content-Type: application/json' -X "$1" "$ADRESSE/api/$2/" -d "$3"; }
vergleiche() {
    archiv exec -T -w /usr/src/paperless/src webserver /command/with-contenv s6-setuidgid paperless \
        python3 manage.py shell < scripts/vergleich.py 2>&1
}
weicht_ab() {
    local ausgabe
    if ausgabe=$(vergleiche); then schlecht "Vergleich bemerkt: $1"; fi
    grep -q "^ABWEICHUNG .*$1" <<< "$ausgabe" || schlecht "Vergleich nennt: $1, gemeldet wurde: $(tail -3 <<< "$ausgabe")"
}
# Setzt den Zeitpunkt, zu dem der erste Beleg dazukam, an Paperless vorbei direkt in der Datenbank.
setze_zeit() {
    archiv exec -T -w /usr/src/paperless/src webserver /command/with-contenv s6-setuidgid paperless \
        python3 manage.py shell -c "from documents.models import Document
Document.objects.filter(pk=$BELEG).update(added='2026-01-15T12:00:$1+00:00')" >/dev/null
}
keine_reste() {
    [ ! -e "$DATEN/probe" ] || schlecht "die Kopie ist gelöscht"
    [ -z "$(docker ps -aq --filter "label=com.docker.compose.project=$PROJEKT-probe")" ] || schlecht "kein Container der Kopie bleibt"
    [ -z "$(docker network ls -q --filter "name=$PROJEKT-probe")" ] || schlecht "kein Netz der Kopie bleibt"
}

# --- Ziel nachstellen, das nur Anfügen erlaubt ---
mkdir "$ARBEIT/ziel"
stelle_ziel_nach "$PROJEKT-ziel" "$((PORT + 1))" "$ARBEIT/ziel" "$ARCHIV_ZUGANG"

# --- Archiv mit erfundenen Belegen, Schlagwort und Zusatzfeld ---
starte
lege_konto_an
printf 'Musterfirma Wärmetechnik\nRechnung über die Heizungswartung\nGesamtbetrag 238,00 EUR\n' | lege_ein heizung.txt
printf 'Erfundene Versicherung\nBeitragsrechnung Gebäudeversicherung\n' | lege_ein versicherung.txt
finde Heizungswartung || schlecht "erster Beleg wird eingelesen"
finde Gebäudeversicherung || schlecht "zweiter Beleg wird eingelesen"
BELEG=$(frage Heizungswartung | jq '.results[0].id')
TAG=$(api POST tags '{"name":"Steuer 2025"}' | jq .id)
FELD=$(api POST custom_fields '{"name":"Betrag","data_type":"monetary"}' | jq .id)
api PATCH "documents/$BELEG" "{\"title\":\"Wartung\",\"tags\":[$TAG],\"custom_fields\":[{\"field\":$FELD,\"value\":\"EUR238.00\"}]}" >/dev/null

# Umsätze von der Bank: die fertige Kopie und daneben die Hauptdatei.
mkdir -p "$DATEN/bank"
echo "erfundene Umsätze" | tee "$DATEN/bank/kopie.sqlite" > "$DATEN/bank/umsaetze.sqlite"
echo "[]" > "$DATEN/konfiguration/steuerfach/zuordnung.json"

# Ein beschädigtes Original wird einmal gemeldet, die gute Kopie in der Sicherung bleibt.
pruefe_meldung() {
    local original zweiter merker=$DATEN/sicherung/beschaedigt
    [ ! -e "$ARBEIT/meldungen" ] && [ ! -e "$merker" ] || schlecht "ein heiler Bestand meldet nichts"
    original=$(grep -rl Heizungswartung "$DATEN/dokumente/documents/originals")
    cp -p "$original" "$ARBEIT/original"
    printf X | dd of="$original" conv=notrunc status=none
    touch -r "$ARBEIT/original" "$original"
    klappt sicherung sichern
    klappt sicherung sichern
    [ "$(wc -l < "$ARBEIT/meldungen")" = 1 ] || schlecht "genau eine Meldung: $(cat "$ARBEIT/meldungen" 2>&1)"
    grep -q "Dokumente: 1, Nummern: $BELEG\." "$ARBEIT/meldungen" || schlecht "die Meldung nennt Anzahl und Nummer: $(cat "$ARBEIT/meldungen")"
    if grep -q "Wartung\|heizung" "$ARBEIT/meldungen" "$merker"; then schlecht "die Meldung nennt keine Titel"; fi
    [ "$(cat "$merker")" = "1 $BELEG" ] || schlecht "eine Überwachung liest Anzahl und Nummer: $(cat "$merker")"
    [ "$(stat -c %a "$merker")" = 644 ] || schlecht "die Überwachung darf den Merker lesen"
    am_ziel restore latest --target "$ARBEIT/gesichert" >/dev/null
    grep -rq Heizungswartung "$ARBEIT/gesichert/export" || schlecht "die gute Kopie bleibt in der Sicherung"
    gut "ein beschädigtes Original wird genau einmal gemeldet, die gute Kopie bleibt gesichert"

    cp -p "$ARBEIT/original" "$original"
    klappt sicherung sichern
    [ ! -e "$merker" ] && [ "$(wc -l < "$ARBEIT/meldungen")" = 1 ] || schlecht "nach der Reparatur ist Ruhe"
    printf X | dd of="$original" conv=notrunc status=none
    klappt sicherung sichern
    [ "$(wc -l < "$ARBEIT/meldungen")" = 2 ] || schlecht "eine neue Störung wird wieder gemeldet"
    gut "nach der Reparatur ist Ruhe, eine neue Störung wird wieder gemeldet"

    # Kommt zu einem gemeldeten Schaden ein zweiter, wird erneut gemeldet.
    printf 'Zweiter Beleg Dachrinne\n' > "$ARBEIT/zweiter.txt"
    lege_ein dach.txt < "$ARBEIT/zweiter.txt"
    finde Dachrinne || schlecht "dritter Beleg wird eingelesen"
    zweiter=$(grep -rl Dachrinne "$DATEN/dokumente/documents/originals")
    cp -p "$zweiter" "$ARBEIT/original2"
    printf X | dd of="$zweiter" conv=notrunc status=none
    klappt sicherung sichern
    klappt sicherung sichern
    [ "$(wc -l < "$ARBEIT/meldungen")" = 3 ] || schlecht "ein weiterer Schaden wird genau einmal gemeldet: $(cat "$ARBEIT/meldungen")"
    grep -q "^2 " "$merker" || schlecht "der Merker nennt beide: $(cat "$merker")"
    cp -p "$ARBEIT/original" "$original"
    cp -p "$ARBEIT/original2" "$zweiter"
}

pruefe_sichern() {
    [ $(( $(date +%s) - $(cat "$STEMPEL") )) -lt 60 ] || schlecht "Stempel nennt den Zeitpunkt der Sicherung"
    [ "$(staende)" = 1 ] || schlecht "am Ziel liegt ein Stand"
    am_ziel ls latest > "$ARBEIT/inhalt"
    grep -q '^/export/manifest.json$' "$ARBEIT/inhalt" || schlecht "der Export ist gesichert"
    grep -q '^/bank/kopie.sqlite$' "$ARBEIT/inhalt" || schlecht "die Kopie der Umsätze ist gesichert"
    if grep -q umsaetze.sqlite "$ARBEIT/inhalt"; then schlecht "die Hauptdatei der Umsätze, die sich gerade ändern kann, bleibt draußen"; fi
    if grep -q '^/geheimnisse/sicherung$' "$ARBEIT/inhalt"; then schlecht "das Sicherungs-Passwort liegt nicht in der Sicherung"; fi
    if docker exec "$PROJEKT-ziel" grep -rqa Heizungswartung /data; then schlecht "am Ziel ist nichts lesbar"; fi
    gut "die Sicherung ist vollständig und verschlüsselt, der Stempel stimmt"

    if am_ziel forget latest --prune > "$ARBEIT/ausgabe" 2>&1; then schlecht "Löschen am Ziel wird abgewiesen"; fi
    [ "$(staende)" = 1 ] || schlecht "der Stand ist nach dem Löschversuch noch da"
    klappt am_ziel check --read-data
    gut "Löschen am Ziel wird abgewiesen, die Sicherung bleibt lesbar"

    pruefe_meldung

    hinterlasse_sperre
    mkdir "$DATEN/sicherung/cache/restic-check-cache-1"
    klappt sicherung sichern
    [ ! -e "$DATEN/sicherung/cache/restic-check-cache-1" ] || schlecht "Reste eines abgebrochenen Laufs verschwinden"
    gut "nach einem abgestürzten Lauf wird wieder gesichert"

    # Gleiche Größe und Zeit, anderer Inhalt.
    local datei
    datei=$(find "$DATEN/export" -name '*.txt' | head -1)
    cp -p "$datei" "$ARBEIT/beleg"
    printf X | dd of="$datei" conv=notrunc status=none
    touch -r "$ARBEIT/beleg" "$datei"
    klappt sicherung sichern
    cmp -s "$ARBEIT/beleg" "$datei" || schlecht "eine beschädigte Datei im Export wird ersetzt"
    gut "eine beschädigte Datei im Export wird ersetzt"

    mkdir -p "$ARBEIT/fremd/geheimnisse" "$ARBEIT/fremd/export"
    cp "$DATEN/geheimnisse/sicherung" "$ARBEIT/fremd/geheimnisse/"
    scheitert_mit "läuft kein Archiv aus" sicherung sichern "$ARBEIT/fremd"
    [ ! -e "$ARBEIT/fremd/sicherung/datenbank.sql" ] || schlecht "das laufende Archiv landet nicht in einem fremden Ordner"
    mkdir "$ARBEIT/voll"
    printf '#!/bin/sh\nprintf "Avail\\n100\\n"\n' > "$ARBEIT/voll/df"
    chmod +x "$ARBEIT/voll/df"
    scheitert_mit "fehlt Platz" env PATH="$ARBEIT/voll:$PATH" scripts/sicherung.sh sichern --ohne-laufwerk "$DATEN"
    gut "fremder Ordner und volles Laufwerk werden abgelehnt"

    sed -i.gut 's/^RESTIC_REST_PASSWORD=.*/RESTIC_REST_PASSWORD=falsch/' "$ARCHIV_ZUGANG"
    scheitert_mit "nicht erreichbar" sicherung sichern
    mv "$ARCHIV_ZUGANG.gut" "$ARCHIV_ZUGANG"
    mv "$DATEN/geheimnisse/sicherung" "$ARBEIT/passwort"
    echo "ein falsches Passwort" > "$DATEN/geheimnisse/sicherung"
    scheitert_mit "Passwort passt nicht" sicherung sichern
    mv "$ARBEIT/passwort" "$DATEN/geheimnisse/sicherung"
    docker stop "$PROJEKT-ziel" >/dev/null
    scheitert_mit "nicht erreichbar" env ARCHIV_ZIELFRIST=10 scripts/sicherung.sh sichern --ohne-laufwerk "$DATEN"
    docker start "$PROJEKT-ziel" >/dev/null
    archiv stop db >/dev/null 2>&1
    scheitert_mit "Datenbank lässt sich nicht auslesen" sicherung sichern
    gut "Ziel weg, falscher Zugang, falsches Passwort, Datenbank weg: jedes Mal ein Fehler und kein neuer Stempel"
}

pruefe_beschaedigt() {
    # Im neuesten Stand am Ziel ist ein Beleg beschädigt.
    mkdir "$ARBEIT/falsch"
    am_ziel restore latest --target "$ARBEIT/falsch" >/dev/null
    echo beschädigt >> "$(find "$ARBEIT/falsch/export" -name '*.txt' | head -1)"
    lege_stand_an "$ARBEIT/falsch" >/dev/null
    scheitert_mit "Paperless kann den Export nicht einlesen\|weicht ab" sicherung probe
    keine_reste
    gut "eine beschädigte Sicherung besteht die Probe nicht, auch dann bleibt nichts liegen"
}

pruefe_probe() {
    # Eine berichtigte Fassung ersetzt den ersten Beleg, die Suche kennt dann nur noch sie.
    # Dazu Texterkennung ohne Leerzeichen: Ein Stück aus so einer Kette kennt die Suche nicht als Wort.
    printf 'Musterfirma\nRechnungsberichtigung\n12Dachbodenausbauabschlagsrechnung34\n%s\n' \
        diewartungderheizungsanlageerfolgteimdezemberohnebeanstandung > "$ARBEIT/neu.txt"
    curl -fsS -K "$ARBEIT/anmeldung" -F "document=@$ARBEIT/neu.txt" "$ADRESSE/api/documents/$BELEG/update_version/" >/dev/null
    finde Rechnungsberichtigung || schlecht "berichtigte Fassung wird eingelesen"
    # Eine Tabelle: Die Kopie wandelt nichts um, Text und Ansicht müssen aus dem Export kommen.
    python3 tests/tabellen.py "$ARBEIT/tabelle.xlsx"
    lege_ein tabelle.xlsx < "$ARBEIT/tabelle.xlsx"
    finde Untenangekommen || schlecht "Tabelle wird eingelesen"
    # In der ersten Tausendstelsekunde: der Export schreibt „.000Z“, nach dem Einlesen nur noch „Z“.
    setze_zeit 00.000500
    # Ein Name, der wie ein Zeitpunkt endet: Außerhalb der Zeitfelder gilt jeder Buchstabe.
    ENDUNG=$(api POST tags '{"name":"a.000Z"}' | jq .id)
    klappt sicherung sichern
    grep -q '12:00:00\.000Z' "$DATEN/export/manifest.json" || schlecht "der Export nennt den Zeitpunkt mit .000"
    klappt sicherung probe
    grep -q "Vergleich bestanden: 3 Dokumente" "$ARBEIT/ausgabe" || schlecht "die Probe vergleicht alle Belege"
    keine_reste
    [ "$(frage Rechnungsberichtigung | jq .count)" = 1 ] || schlecht "das laufende Archiv ist nach der Probe unverändert"
    gut "die Rückspielprobe besteht und hinterlässt nichts"

    # Der Vergleich bemerkt jede Abweichung.
    vergleiche >/dev/null || schlecht "unverändertes Archiv gleicht seinem Export"
    setze_zeit 00
    vergleiche >/dev/null || schlecht "„.000Z“ und „Z“ sind derselbe Zeitpunkt"
    setze_zeit 00.001
    weicht_ab "Feld added weicht ab"
    setze_zeit 00.000500
    gut "„.000Z“ gleicht „Z“, eine Tausendstelsekunde Abweichung fällt auf"
    api PATCH "tags/$ENDUNG" '{"name":"aZ"}' >/dev/null
    weicht_ab "Feld name weicht ab"
    api PATCH "tags/$ENDUNG" '{"name":"a.000Z"}' >/dev/null
    gut "in einem Textfeld bleibt „.000“ eine Abweichung"
    api PATCH "documents/$BELEG" '{"title":"Anderer Titel"}' >/dev/null
    weicht_ab "Feld title weicht ab"
    api PATCH "documents/$BELEG" "{\"title\":\"Wartung\",\"custom_fields\":[{\"field\":$FELD,\"value\":\"EUR239.00\"}]}" >/dev/null
    weicht_ab "Feld value_monetary weicht ab"
    api POST tags '{"name":"Neu"}' >/dev/null
    weicht_ab "ist überzählig"
    DATEI=$(find "$DATEN/dokumente/documents/originals" -type f | head -1)
    cp "$DATEI" "$ARBEIT/original"
    echo beschädigt >> "$DATEI"
    weicht_ab "Datei fehlt oder ist beschädigt"
    cp "$ARBEIT/original" "$DATEI"
    gut "geänderter Titel, geänderter Betrag, fremder Eintrag und beschädigte Datei fallen auf"

    archiv exec -T -w /usr/src/paperless/src webserver /command/with-contenv s6-setuidgid paperless \
        python3 manage.py shell -c "from documents.search import get_backend
get_backend().remove($BELEG)" >/dev/null
    weicht_ab "$BELEG: wird von der Suche nicht gefunden"
    gut "ein Beleg, der in der Suche fehlt, fällt auf"
}

# Das alte Archiv ist weg, es gibt nur einen neuen leeren Ordner.
pruefe_ernstfall() {
    scheitert_mit "liegt schon ein Archiv" sicherung zurueckspielen
    gut "ein vorhandenes Archiv wird nicht überschrieben"

    archiv down --timeout 20 >/dev/null 2>&1
    # Der neueste Stand ist unbrauchbar. Im vorletzten passt nur der Datenbank-Abzug nicht zum Export.
    mkdir "$ARBEIT/stand" "$ARBEIT/neu"
    am_ziel restore latest --target "$ARBEIT/stand" >/dev/null
    echo "kein Abzug" > "$ARBEIT/stand/sicherung/datenbank.sql"
    STAND=$(lege_stand_an "$ARBEIT/stand")
    rm "$ARBEIT/stand/export/manifest.json"
    lege_stand_an "$ARBEIT/stand" >/dev/null
    hinterlasse_sperre
    klappt mit_passwort staende "$ARBEIT/neu"
    grep -q "^${STAND:0:8}" "$ARBEIT/ausgabe" || schlecht "ältere Stände werden genannt"
    scheitert_mit "gibt es am Ziel nicht" sicherung zurueckspielen "$ARBEIT/neu" --stand 00000000
    klappt sicherung zurueckspielen "$ARBEIT/neu" --stand "${STAND:0:8}"
    KONF=$ARBEIT/neu/konfiguration/archiv.conf
    DATEN=$ARBEIT/neu
    starte
    finde Heizungswartung || schlecht "zurückgespielter Beleg ist auffindbar"
    frage Heizungswartung | jq -e --argjson tag "$TAG" '.results[0] | .tags == [$tag] and .custom_fields[0].value == "EUR238.00"' >/dev/null ||
        schlecht "Schlagwort und Betrag sind zurück"
    [ "$(cat "$DATEN/bank/kopie.sqlite")" = "erfundene Umsätze" ] || schlecht "die Umsätze sind zurück"
    [ "$(cat "$DATEN/konfiguration/steuerfach/zuordnung.json")" = "[]" ] || schlecht "die Zuordnungsliste der Steuerfächer ist zurück"
    gut "nach dem Verlust läuft das Archiv aus der Sicherung weiter, mit demselben Konto, Schlagwort und Betrag"
    gut "ein älterer Stand lässt sich wählen, auch bei gesperrtem Ziel"
}

scheitert_mit "verschieden" vertippt
[ ! -e "$DATEN/geheimnisse/sicherung" ] || schlecht "vertipptes Passwort wird nicht gemerkt"
klappt mit_passwort einrichten
klappt sicherung sichern
"pruefe_$TEIL"
echo "Alle Prüfungen bestanden."
