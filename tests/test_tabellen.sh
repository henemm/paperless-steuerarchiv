#!/usr/bin/env bash
# Übernimmt erfundene Tabellen vom nachgestellten Mac in ein Wegwerf-Archiv: alle Blätter sind auffindbar, das Original
# bleibt bitgleich, eine geänderte Tabelle wird eine neue Fassung, und ohne die Umwandlung geht nichts verloren.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18795}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh
# shellcheck source=tests/mac.sh
. tests/mac.sh
stelle_mac_nach "$ARBEIT/nachgestellt"
export MAC_CONTAINER=$PROJEKT-webserver-1 MAC_DOCKER
MAC_DOCKER=$(command -v docker)
DOK=$MAC/Documents/Unterlagen
EIGEN="$MAC/Library/Application Support/steuerarchiv"
mkdir -p "$DOK" "$EIGEN"
printf '%s\n' SERVER=archivserver "CONTAINER=$MAC_CONTAINER" "ORDNER=$DOK" > "$EIGEN/uebernahme.conf"

tabelle() { python3 tests/tabellen.py "$DOK/$1" "${@:2}"; }
lauf() { ausgabe=$(auf_dem_mac scripts/uebernehmen.sh lauf 2>&1); }
gelingt() { lauf || schlecht "der Lauf gelingt ($ausgabe)"; }
scheitert() { if lauf; then schlecht "der Lauf scheitert ($ausgabe)"; fi; }
enthaelt() { [[ "$ausgabe" == *"$1"* ]] || schlecht "Meldung: $1 ($ausgabe)"; }
api() { curl -fsS -K "$ARBEIT/anmeldung" "$ADRESSE/api/$1"; }
anzahl() { api documents/ | jq .count; }
nummer() { frage "$1" | jq '.results[0].id'; }
fassungen() { api "documents/$1/" | jq '.versions | length'; }
bitgleich() { api "documents/$1/download/?original=true" | cmp -s - "$2" || schlecht "das Original ist bitgleich herunterladbar: $2"; }

starte
lege_konto_an

# --- Ankommen: jedes Blatt, auch breit, lang und verborgen; Ergebnisse statt Formeln ---
tabelle "Übersicht 2024.xlsx"
gelingt
enthaelt "eingelesen: $DOK/Übersicht 2024.xlsx"
for wort in Kesselmann Rechtsaußen Untenangekommen Versteckfund Kellerablesung Posten0400 Woche60; do
    finde "$wort" || schlecht "auffindbar: $wort"
done
ERSTE=$(nummer Kesselmann)
api "documents/$ERSTE/" | jq -r .content > "$ARBEIT/text"
for text in "1.428,77 €" "856,80 €" 14.03.2025 4711; do grep -qF -- "$text" "$ARBEIT/text" || schlecht "im Text steht: $text"; done
if grep -q 'SUM(' "$ARBEIT/text"; then schlecht "im Text stehen Ergebnisse statt Formeln"; fi
bitgleich "$ERSTE" "$DOK/Übersicht 2024.xlsx"
api "documents/$ERSTE/preview/" > "$ARBEIT/ansicht"
[ "$(head -c 5 "$ARBEIT/ansicht")" = %PDF- ] || schlecht "es gibt eine Ansicht als PDF"
gut "alle Blätter sind auffindbar, Beträge und Datum lesbar, das Original ist bitgleich"

# --- Geändert: eine neue Fassung desselben Dokuments ---
cp "$DOK/Übersicht 2024.xlsx" "$ARBEIT/erste.xlsx"
for wort in Zweitfassung Drittfassung; do
    tabelle "Übersicht 2024.xlsx" "$wort"
    gelingt
    enthaelt "geändert, kommt als neue Fassung: $DOK/Übersicht 2024.xlsx"
    finde "$wort" || schlecht "auffindbar: $wort"
    [ "$(nummer "$wort")" = "$ERSTE" ] || schlecht "$wort gehört zum selben Dokument"
done
[ "$(anzahl)" = 1 ] || schlecht "die geänderte Tabelle steht nur einmal im Archiv"
[ "$(fassungen "$ERSTE")" = 3 ] || schlecht "alle drei Fassungen sind da"
[ "$(frage Zweitfassung | jq .count)" = 0 ] || schlecht "die Suche kennt nur die neueste Fassung"
bitgleich "$ERSTE" "$DOK/Übersicht 2024.xlsx"
api "documents/$ERSTE/download/?original=true&version=$ERSTE" | cmp -s - "$ARBEIT/erste.xlsx" || schlecht "die erste Fassung bleibt abrufbar"
gut "eine geänderte Tabelle wird eine neue Fassung, die früheren bleiben abrufbar"

# --- Neueste Fassung in der Oberfläche gelöscht: Die nächste gehört trotzdem dazu ---
LETZTE=$(api "documents/$ERSTE/" | jq '[.versions[].id] | max')
curl -fsS -o /dev/null -K "$ARBEIT/anmeldung" -X DELETE "$ADRESSE/api/documents/$ERSTE/versions/$LETZTE/"
[ "$(fassungen "$ERSTE")" = 2 ] || schlecht "die neueste Fassung ist gelöscht"
tabelle "Übersicht 2024.xlsx" Viertfassung
gelingt
finde Viertfassung || schlecht "auffindbar: Viertfassung"
[ "$(nummer Viertfassung)" = "$ERSTE" ] && [ "$(anzahl)" = 1 ] || schlecht "nach dem Löschen einer Fassung bleibt es dasselbe Dokument"
gut "ist die neueste Fassung gelöscht, bleibt eine geänderte Tabelle dasselbe Dokument"

# --- Kopiert als Vorlage fürs neue Jahr: ein eigenes Dokument ---
cp "$DOK/Übersicht 2024.xlsx" "$DOK/Übersicht 2025.xlsx"
gelingt
[ "$(anzahl)" = 1 ] || schlecht "eine gleiche Kopie kommt nicht doppelt"
tabelle "Übersicht 2025.xlsx" Neujahrsfassung
gelingt
enthaelt "geändert, kommt als neuer Beleg: $DOK/Übersicht 2025.xlsx"
finde Neujahrsfassung || schlecht "auffindbar: Neujahrsfassung"
ZWEITE=$(nummer Neujahrsfassung)
[ "$ZWEITE" != "$ERSTE" ] && [ "$(nummer Viertfassung)" = "$ERSTE" ] || schlecht "das alte Jahr bleibt neben dem neuen auffindbar"
tabelle "Übersicht 2025.xlsx" Sommerfassung
gelingt
finde Sommerfassung || schlecht "auffindbar: Sommerfassung"
[ "$(nummer Sommerfassung)" = "$ZWEITE" ] && [ "$(anzahl)" = 2 ] || schlecht "danach bekommt auch die Kopie eigene Fassungen"
gut "eine als Vorlage kopierte Tabelle wird ein eigenes Dokument"

# --- Umwandlung ausgefallen: Nichts geht verloren, auch nichts Halbes kommt an ---
for dienst in tika gotenberg; do
    archiv stop "$dienst" >/dev/null 2>&1
    tabelle "Übersicht 2025.xlsx" "Ausfall$dienst"
    echo "Nebenbei $dienst" > "$DOK/$dienst.txt"
    scheitert
    enthaelt "ACHTUNG: gescheitert: $DOK/Übersicht 2025.xlsx"
    enthaelt "eingelesen: $DOK/$dienst.txt"
    [ "$(frage "Ausfall$dienst" | jq .count)" = 0 ] || schlecht "ohne $dienst kommt nichts Halbes an"
    archiv start "$dienst" >/dev/null 2>&1
    # So, als wäre ein Tag vergangen.
    sed -i "s/^[0-9]*/$(($(date +%s) - 86500))/" "$EIGEN/gescheitert-$MAC_CONTAINER"
    for _ in $(seq 30); do archiv exec -T webserver curl -s -o /dev/null http://tika:9998/version && archiv exec -T webserver curl -s -o /dev/null http://gotenberg:3000/health && break; sleep 1; done
    gelingt
    enthaelt "eingelesen: $DOK/Übersicht 2025.xlsx"
    [ "$(nummer "Ausfall$dienst")" = "$ZWEITE" ] || schlecht "nach dem Ausfall von $dienst kommt die Fassung an"
done
[ "$(anzahl)" = 4 ] || schlecht "auch nach dem Ausfall ist nichts doppelt"
gut "ohne Umwandlung wird die Tabelle gemeldet und später nachgeholt, andere Belege kommen trotzdem an"

# --- Im Papierkorb: Die geänderte Tabelle hängt nicht an etwas Gelöschtem ---
curl -fsS -K "$ARBEIT/anmeldung" -X DELETE "$ADRESSE/api/documents/$ZWEITE/"
tabelle "Übersicht 2025.xlsx" Papierkorbfassung
gelingt
finde Papierkorbfassung || schlecht "auffindbar: Papierkorbfassung"
[ "$(nummer Papierkorbfassung)" != "$ZWEITE" ] || schlecht "Gelöschtes bleibt gelöscht"
gut "nach dem Löschen kommt eine geänderte Tabelle als eigenes Dokument"

# --- Große Tabelle: Der Speicher reicht ---
tabelle Riesig.xlsx Riesentabelle 50000
gelingt
finde Riesentabelle || schlecht "auffindbar: Riesentabelle"
finde Posten50000 || schlecht "auch die letzte Zeile ist auffindbar"
for dienst in tika gotenberg; do
    c=$(archiv ps -q "$dienst")
    echo "     $dienst: höchstens $(($(docker exec "$c" cat /sys/fs/cgroup/memory.peak) >> 20)) MB"
    docker exec "$c" grep -qx 'oom_kill 0' /sys/fs/cgroup/memory.events || schlecht "$dienst kommt mit seinem Speicher aus"
done
gut "eine Tabelle mit 50000 Zeilen kommt vollständig an"
echo "Alle Prüfungen bestanden."
