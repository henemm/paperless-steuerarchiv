#!/usr/bin/env bash
# Spielt durch, wie Tabellen kopiert, umbenannt und geändert werden: Was wird eine neue Fassung, was ein eigenes Dokument?
# Der Mac ist nachgestellt (mac.sh), das Archiv auch (archiv_ersatz.py). Braucht kein Docker, dauert wenige Sekunden.
# Wie das echte Archiv damit umgeht, prüft test_tabellen.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

# shellcheck source=tests/mac.sh
. tests/mac.sh
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
gut() { echo "ok   $*"; }
schlecht() { echo "FEHLT $*" >&2; exit 1; }
export MAC_CONTAINER=archivtest$$-webserver-1 MAC_DOCKER=$PWD/tests/archiv_ersatz.py ARCHIV_ERSATZ
zeit=1700000000

# Beginnt mit leerem Mac und leerem Archiv.
ablauf() {
    ABLAUF=$1
    rm -rf "$ARBEIT/nachgestellt"
    stelle_mac_nach "$ARBEIT/nachgestellt"
    ARCHIV_ERSATZ=$NACHGESTELLT/archiv.json
    DOK=$MAC/Documents/Unterlagen
    EIGEN="$MAC/Library/Application Support/steuerarchiv"
    mkdir -p "$DOK" "$EIGEN"
    printf '%s\n' SERVER=archivserver "CONTAINER=$MAC_CONTAINER" "ORDNER=$DOK" > "$EIGEN/uebernahme.conf"
}
# $1 = Inhalt, danach Dateien. Jede Änderung hat ihre eigene Zeit, sonst fiele sie in derselben Sekunde nicht auf.
schreibe() {
    local inhalt=$1 datei
    shift
    for datei; do zeit=$((zeit + 1)); printf %s "$inhalt" > "$DOK/$datei"; touch -d "@$zeit" "$DOK/$datei"; done
}
lauf() { ausgabe=$(auf_dem_mac scripts/uebernehmen.sh lauf 2>&1) || schlecht "$ABLAUF: der Lauf gelingt ($ausgabe)"; }
# Das Archiv nimmt alles an, aber die Bestätigung kommt nicht mehr an. $1 = danach im Archiv
reisst_ab() {
    : > "$NACHGESTELLT/abriss"
    if ausgabe=$(auf_dem_mac scripts/uebernehmen.sh lauf 2>&1); then schlecht "$ABLAUF: der Abriss wird gemeldet ($ausgabe)"; fi
    rm "$NACHGESTELLT/abriss"
    im_archiv "$1"
}
# Je Dokument seine Fassungen in der Reihenfolge, in der sie kamen. Die Reihenfolge der Dokumente zählt nicht,
# sie hängt daran, wie der Rechner Dateinamen sortiert.
erwarte() { lauf; im_archiv "$1"; }
im_archiv() {
    local ist soll
    ist=$(jq -r 'map(join(" > ")) | sort | join(" | ")' "$ARCHIV_ERSATZ")
    soll=$(jq -rn --arg soll "$1" '$soll | split(" | ") | sort | join(" | ")')
    [ "$ist" = "$soll" ] || schlecht "$ABLAUF: erwartet war „$1“, im Archiv steht „$ist“ ($ausgabe)"
}

ablauf "Kopie fürs neue Jahr zuerst geändert, dann das alte Jahr nachgetragen"
schreibe 24a 2024.xlsx; erwarte 24a
cp -p "$DOK/2024.xlsx" "$DOK/2025.xlsx"; erwarte 24a
schreibe 25a 2025.xlsx; erwarte "24a | 25a"
schreibe 24b 2024.xlsx; erwarte "24a > 24b | 25a"
schreibe 25b 2025.xlsx; erwarte "24a > 24b | 25a > 25b"
gut "$ABLAUF"

ablauf "nach dem Kopieren zuerst das alte Jahr geändert"
schreibe 24a 2024.xlsx; erwarte 24a
cp -p "$DOK/2024.xlsx" "$DOK/2025.xlsx"; erwarte 24a
schreibe 24b 2024.xlsx; erwarte "24a | 24b"
schreibe 25a 2025.xlsx; erwarte "24a | 24b | 25a"
schreibe 24c 2024.xlsx; schreibe 25b 2025.xlsx; erwarte "24a | 24b > 24c | 25a > 25b"
gut "$ABLAUF: nie gemischt"

ablauf "kopiert und beide vor dem nächsten Lauf geändert"
schreibe 24a 2024.xlsx; erwarte 24a
cp -p "$DOK/2024.xlsx" "$DOK/2025.xlsx"; erwarte 24a
schreibe 25a 2025.xlsx; schreibe 24b 2024.xlsx; erwarte "24a > 24b | 25a"
gut "$ABLAUF"

ablauf "alter Stand unter neuem Namen abgelegt, unter dem alten Namen weitergeschrieben"
schreibe 24a Steuer.xlsx; erwarte 24a
cp -p "$DOK/Steuer.xlsx" "$DOK/Steuer 2024.xlsx"; schreibe 25a Steuer.xlsx; erwarte "24a | 25a"
schreibe 24b "Steuer 2024.xlsx"; erwarte "24a | 25a | 24b"
schreibe 25b Steuer.xlsx; erwarte "24a | 25a > 25b | 24b"
gut "$ABLAUF"

ablauf "umbenannt, auch nur in der Großschreibung, und dann geändert"
schreibe a1 alt.xlsx; erwarte a1
mv "$DOK/alt.xlsx" "$DOK/neu.xlsx"; erwarte a1
schreibe a2 neu.xlsx; erwarte "a1 > a2"
mv "$DOK/neu.xlsx" "$DOK/Neu.xlsx"
# Ein Mac findet die Datei auch unter der alten Schreibweise. Das stellt hier ein Verweis nach, den die Übernahme nicht liest.
ln -s Neu.xlsx "$DOK/neu.xlsx"
erwarte "a1 > a2"
schreibe a3 Neu.xlsx; erwarte "a1 > a2 > a3"
gut "$ABLAUF"

ablauf "umbenannt, geändert und wieder zurückbenannt"
schreibe a1 A.xlsx; erwarte a1
mv "$DOK/A.xlsx" "$DOK/B.xlsx"; erwarte a1
schreibe a2 B.xlsx; erwarte "a1 > a2"
mv "$DOK/B.xlsx" "$DOK/A.xlsx"; erwarte "a1 > a2"
schreibe a3 A.xlsx; erwarte "a1 > a2 > a3"
gut "$ABLAUF"

ablauf "der geänderte Stand liegt gleich auch als Duplikat da"
schreibe a1 Liste.xlsx; erwarte a1
schreibe a2 Liste.xlsx "Liste Kopie.xlsx"; erwarte "a1 > a2"
schreibe k1 "Liste Kopie.xlsx"; erwarte "a1 > a2 | k1"
schreibe a3 Liste.xlsx; erwarte "a1 > a2 > a3 | k1"
gut "$ABLAUF"

ablauf "das Vorbild ist nicht geladen und heißt deshalb .Name.icloud"
schreibe 24a 2024.xlsx; erwarte 24a
cp -p "$DOK/2024.xlsx" "$DOK/2025.xlsx"; erwarte 24a
mv "$DOK/2024.xlsx" "$DOK/.2024.xlsx.icloud"
schreibe 25a 2025.xlsx
if ausgabe=$(auf_dem_mac scripts/uebernehmen.sh lauf 2>&1); then schlecht "$ABLAUF: die nicht geladene Datei wird gemeldet"; fi
mv "$DOK/.2024.xlsx.icloud" "$DOK/2024.xlsx"
schreibe 24b 2024.xlsx; erwarte "24a > 24b | 25a"
gut "$ABLAUF"

ablauf "das alte Jahr steht nicht mehr in den Einstellungen"
mkdir "$DOK/neu"
schreibe 24a 2024.xlsx; cp -p "$DOK/2024.xlsx" "$DOK/neu/2025.xlsx"; erwarte 24a
sed -i "s|^ORDNER=.*|&/neu|" "$EIGEN/uebernahme.conf"
schreibe 25a neu/2025.xlsx; erwarte "24a | 25a"
gut "$ABLAUF"

ablauf "ein alter Stand taucht wieder auf, während die Tabelle unter anderem Namen weitergeht"
schreibe a1 A.xlsx; erwarte a1
schreibe a2 A.xlsx; erwarte "a1 > a2"
schreibe a1 Alt.xlsx; erwarte "a1 > a2"
schreibe a3 A.xlsx; erwarte "a1 > a2 > a3"
mv "$DOK/A.xlsx" "$DOK/C.xlsx"; erwarte "a1 > a2 > a3"
schreibe x1 Alt.xlsx; schreibe a4 C.xlsx; erwarte "a1 > a2 > a3 > a4 | x1"
schreibe a1 A.xlsx; erwarte "a1 > a2 > a3 > a4 | x1"
schreibe y1 A.xlsx; erwarte "a1 > a2 > a3 > a4 | x1 | y1"
gut "$ABLAUF: nie gemischt"

ablauf "die Verbindung reißt ab, bevor das Archiv die neue Fassung bestätigt, dann wird kopiert"
schreibe a1 X.xlsx; erwarte a1
schreibe a2 X.xlsx; reisst_ab "a1 > a2"
cp -p "$DOK/X.xlsx" "$DOK/Y.xlsx"; schreibe a3 X.xlsx; erwarte "a1 > a2 | a3"
schreibe y1 Y.xlsx; erwarte "a1 > a2 | a3 | y1"
gut "$ABLAUF: nie gemischt"

ablauf "die Verbindung reißt ab, dann geht es weiter"
schreibe a1 X.xlsx; reisst_ab a1
schreibe a2 X.xlsx; reisst_ab "a1 | a2"
erwarte "a1 | a2"
schreibe a3 X.xlsx; reisst_ab "a1 | a2 > a3"
erwarte "a1 | a2 > a3"
schreibe a4 X.xlsx; erwarte "a1 | a2 > a3 > a4"
gut "$ABLAUF"

ablauf "altes Jahr umbenannt und nachgetragen, neues Jahr geändert"
schreibe 24a 2024.xlsx; erwarte 24a
cp -p "$DOK/2024.xlsx" "$DOK/2025.xlsx"; erwarte 24a
mv "$DOK/2024.xlsx" "$DOK/2024 fertig.xlsx"; schreibe 24b "2024 fertig.xlsx"; schreibe 25a 2025.xlsx; erwarte "24a | 24b | 25a"
schreibe 24c "2024 fertig.xlsx"; schreibe 25b 2025.xlsx; erwarte "24a | 24b > 24c | 25a > 25b"
gut "$ABLAUF: nie gemischt"

ablauf "altes Jahr in einen ausgelassenen Ordner verschoben, neues Jahr geändert"
echo AUSLASSEN=erledigt >> "$EIGEN/uebernahme.conf"
mkdir "$DOK/erledigt"
schreibe 24a 2024.xlsx; erwarte 24a
cp -p "$DOK/2024.xlsx" "$DOK/2025.xlsx"; mv "$DOK/2024.xlsx" "$DOK/erledigt/"; erwarte 24a
schreibe 25a 2025.xlsx; erwarte "24a | 25a"
gut "$ABLAUF: nie gemischt"

ablauf "zwei gleiche Tabellen kommen zusammen neu an, dann werden beide geändert"
schreibe 24a 2024.xlsx 2025.xlsx; erwarte 24a
schreibe 24b 2024.xlsx; schreibe 25a 2025.xlsx; erwarte "24a | 24b | 25a"
gut "$ABLAUF: nie gemischt"

ablauf "umbenannt, und unter dem alten Namen taucht ein alter Stand wieder auf"
schreibe a1 A.xlsx; erwarte a1
schreibe a2 A.xlsx; erwarte "a1 > a2"
mv "$DOK/A.xlsx" "$DOK/C.xlsx"; erwarte "a1 > a2"
schreibe a1 A.xlsx; rm "$DOK/C.xlsx"; erwarte "a1 > a2"
schreibe y1 A.xlsx; erwarte "a1 > a2 | y1"
gut "$ABLAUF: nie gemischt"

ablauf "früheren Stand wiederhergestellt und weitergearbeitet"
schreibe a1 A.xlsx; erwarte a1
schreibe a2 A.xlsx; erwarte "a1 > a2"
schreibe a1 A.xlsx; erwarte "a1 > a2"
schreibe a3 A.xlsx; erwarte "a1 > a2 > a3"
gut "$ABLAUF"

ablauf "Sonderzeichen im Namen"
# shellcheck disable=SC2016
NAME=$(printf 'Mein\\\\t "Haus"  $x '"'"'s\tU\xcc\x88.xlsx')
schreibe a1 "$NAME"; erwarte a1
schreibe a2 "$NAME"; erwarte "a1 > a2"
[[ "$ausgabe" == *"geändert, kommt als neue Fassung: $DOK/$NAME"* ]] || schlecht "$ABLAUF: die Meldung nennt den Pfad ($ausgabe)"
gut "$ABLAUF"

ablauf "in Excel geöffnet"
schreibe a1 A.xlsx; schreibe "erfundener Benutzer" "~\$A.xlsx"; erwarte a1
[[ "$ausgabe" != *"~\$A.xlsx"* ]] || schlecht "$ABLAUF: die Sperrdatei zählt nicht ($ausgabe)"
gut "$ABLAUF: die Sperrdatei bleibt draußen"

ablauf "andere Belege"
schreibe t1 Brief.txt; erwarte t1
schreibe t2 Brief.txt; erwarte "t1 | t2"
[[ "$ausgabe" == *"geändert, kommt als neuer Beleg: $DOK/Brief.txt"* ]] || schlecht "$ABLAUF: die Meldung nennt den Beleg ($ausgabe)"
gut "$ABLAUF bekommen keine Fassungen"
echo "Alle Prüfungen bestanden."
