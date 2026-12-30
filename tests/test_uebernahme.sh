#!/usr/bin/env bash
# Übernimmt erfundene Belege aus nachgestellten iCloud-Ordnern in ein Wegwerf-Archiv: Neues kommt an, nichts doppelt,
# Originale unverändert, nicht geladene Dateien werden geladen oder gemeldet.
# Der Mac ist nachgestellt, siehe mac.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18779}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh
# shellcheck source=tests/mac.sh
. tests/mac.sh
stelle_mac_nach "$ARBEIT/nachgestellt"

DOK=$MAC/Documents
EIGEN="$MAC/Library/Application Support/steuerarchiv"
STEMPEL=$NACHGESTELLT/server/.local/state/steuerarchiv/uebernahme-ok-$PROJEKT-webserver-1
mkdir -p "$DOK/Unterlagen 2024" "$DOK/Unterlagen 2025/Bank" "$DOK/Anderes" "$EIGEN"

uebernehmen() { auf_dem_mac scripts/uebernehmen.sh "$@" 2>&1; }
summen() { (cd "$DOK" && find . -type f -exec sha256sum {} + -exec /usr/bin/stat -c '%Y %a %n' {} + | sort); }
enthaelt() { [[ "$ausgabe" == *"$1"* ]] || schlecht "Meldung: $1 ($ausgabe)"; }
ohne() { [[ "$ausgabe" != *"$1"* ]] || schlecht "keine Meldung: $1 ($ausgabe)"; }
gelingt() { ausgabe=$(uebernehmen "$@") || schlecht "$* gelingt ($ausgabe)"; }
scheitert() { if ausgabe=$(uebernehmen "$@"); then schlecht "$* scheitert ($ausgabe)"; fi; }
anzahl() { curl -sS -K "$ARBEIT/anmeldung" "$ADRESSE/api/documents/" | jq .count; }
konf() { printf '%s\n' "$@" > "$EIGEN/uebernahme.conf"; }

# --- Sperre: ein Probelauf erreicht nie ein echtes Archiv ---
mkdir "$ARBEIT/klein"
echo Beleg > "$ARBEIT/klein/beleg.txt"
gesperrt() { # $1 = Meldung, danach Vorgaben
    local meldung=$1 ausgabe
    shift
    if ausgabe=$(auf_dem_mac env "$@" scripts/importieren.sh --server archivserver "$ARBEIT/klein" 2>&1); then schlecht "Sperre hält ($*)"; fi
    [[ "$ausgabe" == *"SPERRE: $meldung"* ]] || schlecht "Sperre meldet $meldung ($ausgabe)"
}
gesperrt "kein Wegwerf-Container"
for name in steuerarchiv-webserver-1 paperless 4f2a9c; do gesperrt "$name ist kein Wegwerf" MAC_CONTAINER=$name MAC_DOCKER=/bin/false; done
# Ohne eigene Angabe zielt importieren.sh auf den Namen des echten Archivs.
gesperrt "nicht erlaubt" MAC_CONTAINER="$PROJEKT-webserver-1" MAC_DOCKER=/bin/false
mv "$NACHGESTELLT/bin/docker" "$ARBEIT/docker"
gesperrt "der Ersatz für docker fehlt" MAC_CONTAINER="$PROJEKT-webserver-1" MAC_DOCKER=/bin/false
mv "$ARBEIT/docker" "$NACHGESTELLT/bin/docker"
: > "$NACHGESTELLT/befehle"
gut "ohne ausdrückliche Vorgabe eines Wegwerf-Containers bricht jeder Zugriff ab"
export MAC_CONTAINER=$PROJEKT-webserver-1 MAC_DOCKER
MAC_DOCKER=$(command -v docker)
ARCHIV=CONTAINER=$MAC_CONTAINER

# --- Einstellungen: ein Tippfehler darf nichts durchlassen ---
ORDNER='ORDNER=~/Documents/Unterlagen 20[0-9][0-9]'
echo "Kontoauszug Muster, Sparzinsen" > "$DOK/Unterlagen 2024/Auszug.txt"
scheitert liste
enthaelt "uebernahme.conf"
for zeile in "AUSLASEN=Firma" "AUSLASSEN=  " "ORDNER=Documents" "ORDNER=~/Documents/Fehlt 20[0-9][0-9]" 'AUSLASSEN="Firma"' "AUSLASSEN=„Firma“" "AUSLASSEN=“Firma”" "AUSLASSEN=Firma # privat" \
    "CONTAINER=" "CONTAINER=  " "CONTAINER=-archiv" "CONTAINER=archiv zwei" 'CONTAINER=archiv;true' "CONTAINR=archiv"; do
    konf SERVER=archivserver "$ORDNER" "$zeile"
    scheitert liste
    ohne "neu: "
done
konf "$ORDNER"; scheitert liste; enthaelt SERVER
konf SERVER=archivserver; scheitert liste; enthaelt ORDNER
konf SERVER=archivserver CONTAINER=probe CONTAINER=archiv "$ORDNER"; scheitert liste; enthaelt "CONTAINER steht mehrfach"
gut "fehlerhafte Einstellungen halten alles an"

# --- Liste: zeigt alles, liest und sendet nichts ---
# Der Begriff steht zusammengesetzt in den Einstellungen, im Dateinamen zerlegt, wie es auf dem Mac vorkommt.
konf "# erfundene Einstellungen" SERVER=archivserver "$ORDNER" "AUSLASSEN=müllerbau " AUSLASSEN=Geheim
AUS=$(printf 'Rechnung Mu\xcc\x88llerbau.txt')
echo "Muellerbau Betonmischer" > "$DOK/Unterlagen 2025/$AUS"
mkdir "$DOK/Unterlagen 2025/GEHEIM"
echo "Verschlusssache Betonmischer" > "$DOK/Unterlagen 2025/GEHEIM/x.txt"
echo "Depot Muster, Dividende" > "$DOK/Unterlagen 2025/Bank/Depot.txt"
printf '# Notiz\n\nFahrtkosten zur *Arbeitsstelle*\n' > "$DOK/Unterlagen 2025/Notiz.md"
echo "Tabelle" > "$DOK/Unterlagen 2025/Rechnung.xlsx"
echo "Betonmischer privat" > "$DOK/Anderes/fremd.txt"
echo x > "$DOK/Unterlagen 2025/.DS_Store"
UML=$(printf 'Geba\xcc\x88ude.txt')
echo "Gebäudeversicherung Beitrag" > "$DOK/Unterlagen 2025/$UML"
echo "$DOK/Unterlagen 2025/Bank/Depot.txt" > "$NACHGESTELLT/ausgelagert"
summen > "$ARBEIT/vorher"
gelingt liste
for zeile in "neu: $DOK/Unterlagen 2024/Auszug.txt" "neu, noch nicht geladen: $DOK/Unterlagen 2025/Bank/Depot.txt" "neu: $DOK/Unterlagen 2025/Notiz.md" \
    "ausgelassen: $DOK/Unterlagen 2025/$AUS" "ausgelassen: $DOK/Unterlagen 2025/GEHEIM/x.txt" "Format nicht unterstützt: $DOK/Unterlagen 2025/Rechnung.xlsx" \
    "4 neu, 0 schon übernommen, 2 ausgelassen, 1 Format nicht unterstützt"; do
    enthaelt "$zeile"
done
ohne fremd.txt; ohne DS_Store
if grep -q "$DOK" "$NACHGESTELLT/gelesen"; then schlecht "die Liste liest keine Inhalte"; fi
[ ! -s "$NACHGESTELLT/befehle" ] && [ "$(ls "$EIGEN")" = uebernahme.conf ] || schlecht "die Liste sendet und merkt sich nichts"
gut "die Liste zeigt Neues, Ausgelassenes und fremde Formate, ohne zu lesen oder zu senden"

# --- Schreibweisen von Ordnern und Begriffen ---
S=$DOK/Schreibweisen
mkdir -p "$S/Belege für 2024" "$S/$(printf 'Belege fu\xcc\x88r 2025')" "$S/Steuer [alt]" "$S/Steuer a"
for ordner in "$S"/*; do echo "Inhalt $ordner" > "$ordner/a.txt"; done
echo "Muster" > "$S/Steuer [alt]/GROSSHANDEL.txt"
ln -s ../a.txt "$S/Steuer [alt]/Verweis.pdf"
konf SERVER=archivserver "ORDNER=$S/Belege für 20[0-9][0-9]" "ORDNER=$S/Steuer [alt]" AUSLASSEN=Großhandel
gelingt liste
for zeile in "neu: $S/Belege für 2024/a.txt" "neu: $S/$(printf 'Belege fu\xcc\x88r 2025')/a.txt" "neu: $S/Steuer [alt]/a.txt" \
    "ausgelassen: $S/Steuer [alt]/GROSSHANDEL.txt" "Verweis, wird nicht gelesen: $S/Steuer [alt]/Verweis.pdf" "3 neu, 0 schon übernommen, 1 ausgelassen"; do
    enthaelt "$zeile"
done
ohne "Steuer a/"
for ziel in "$S/Steuer a" "$S/fehlt"; do
    ln -sfn "$ziel" "$S/Belege für 2026"
    scheitert liste
    enthaelt "$S/Belege für 2026 ist ein Verweis"
done
konf SERVER=archivserver "ORDNER=$S/Belege für 2026/"
ln -sfn "$S/Steuer a" "$S/Belege für 2026"
scheitert liste
enthaelt "ist ein Verweis"
rm -r "$S"
konf SERVER=archivserver "$ARCHIV" "$ORDNER" "AUSLASSEN=müllerbau " AUSLASSEN=Geheim
gut "Umlaute, eckige Klammern und ß gelten in jeder Schreibweise, Verweise werden genannt"

# --- Anderes Archiv: Der genannte Name gilt, und wo es ihn nicht gibt, wird nichts übertragen ---
nichts_uebertragen() {
    enthaelt "ACHTUNG: Auf dem Server läuft kein Archiv namens $1"
    if grep -q "$DOK" "$NACHGESTELLT/gelesen"; then schlecht "$1: vor dem Abbruch wird nichts gelesen"; fi
    if grep -q "docker exec" "$NACHGESTELLT/befehle"; then schlecht "$1: es wird nichts gesendet"; fi
    [ "$(ls "$EIGEN")" = uebernahme.conf ] || schlecht "$1: es wird nichts vermerkt"
}
cp "$EIGEN/uebernahme.conf" "$ARBEIT/konf"
: > "$NACHGESTELLT/gelesen"
konf SERVER=archivserver "CONTAINER=$PROJEKT-gibt-es-nicht" "$ORDNER"
scheitert lauf
nichts_uebertragen "$PROJEKT-gibt-es-nicht"
# Docker nimmt auch den Anfang einer Kennung an und fände so ein anderes Archiv; angehaltene nimmt es ebenfalls an.
cp "$ARBEIT/konf" "$EIGEN/uebernahme.conf"
for antwort in "/steuerarchiv-webserver-1 true" "/$MAC_CONTAINER false"; do
    printf '#!/bin/sh\necho "%s"\n' "$antwort" > "$ARBEIT/antwort"
    chmod +x "$ARBEIT/antwort"
    MAC_DOCKER=$ARBEIT/antwort scheitert lauf
    nichts_uebertragen "$MAC_CONTAINER"
done
gut "ein unbekannter, fremder oder angehaltener Container hält den Lauf an, bevor etwas gelesen wird"
konf SERVER=archivserver "$ORDNER"
: > "$NACHGESTELLT/befehle"
scheitert lauf
nichts_uebertragen steuerarchiv-webserver-1
enthaelt "SPERRE: nicht erlaubt: docker inspect"
grep -q ' steuerarchiv-webserver-1$' "$NACHGESTELLT/befehle" || schlecht "ohne Angabe gilt das normale Archiv"
gelingt liste
enthaelt "Ziel: steuerarchiv-webserver-1 auf archivserver"
cp "$ARBEIT/konf" "$EIGEN/uebernahme.conf"
gelingt liste
enthaelt "Ziel: $MAC_CONTAINER auf archivserver"
gut "ohne Angabe gilt das normale Archiv, die Liste nennt das Ziel"

# --- Täglicher Dienst: der Bau ist nur auf einem Mac möglich, die Befehlszeile lässt sich überall ausführen ---
# Die Variablen gehören ins Ersatzprogramm.
# shellcheck disable=SC2016
for programm in osacompile plutil codesign launchctl; do printf '#!/bin/sh\n[ "$1" != -o ] || mkdir -p "$2"\n' > "$NACHGESTELLT/bin/$programm"; done
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$1" >> "$NACHGESTELLT/launchctl"\n' > "$NACHGESTELLT/bin/launchctl"
chmod +x "$NACHGESTELLT"/bin/*
mkdir -p "$MAC/Library/Logs"
DIENSTDATEI=$MAC/Library/LaunchAgents/de.steuerarchiv.uebernahme.plist
gelingt vorbereiten
enthaelt "Vorbereitet, ohne täglichen Lauf"
grep -q MaterializeDatalessFiles "$DIENSTDATEI" || schlecht "auch ohne Zeitplan lädt der Dienst aus iCloud nach"
if grep -qE 'StartCalendarInterval|StartInterval|RunAtLoad' "$DIENSTDATEI"; then schlecht "vorbereitet läuft nichts von selbst"; fi
[ "$(tr '\n' ' ' < "$NACHGESTELLT/launchctl")" = "bootout bootstrap " ] || schlecht "Vorbereiten stößt keinen Lauf an"
gelingt einrichten
grep -q StartCalendarInterval "$DIENSTDATEI" || schlecht "eingerichtet läuft es täglich"
befehl=$(sed -n 's/^set meldung to do shell script "\(.*\)"$/\1/p' "$EIGEN/programm.applescript")
[ -n "$befehl" ] || schlecht "Befehlszeile des Dienstes"
[[ "$(sh -c "${befehl//uebernehmen.sh/fehlt.sh}")" == "ACHTUNG: "*abgebrochen* ]] || schlecht "auch ein Abbruch ohne eigene Meldung wird mitgeteilt"
printf '#!/bin/sh\necho "ACHTUNG: Format"\nexit 1\n' > "$ARBEIT/halb.sh"
chmod +x "$ARBEIT/halb.sh"
[[ "$(sh -c "${befehl//"$PWD/scripts/uebernehmen.sh"/"$ARBEIT/halb.sh"}")" == *Format*abgebrochen* ]] || schlecht "ein Abbruch nach einer anderen Meldung wird mitgeteilt"
gelingt abschalten
gut "vorbereitet läuft nichts von selbst; der Dienst teilt auch mit, wenn das Skript gar nicht erst läuft"

# --- Erste Übernahme, eine Datei lässt sich nicht laden ---
starte
lege_konto_an
touch "$NACHGESTELLT/offline"
scheitert lauf
enthaelt "eingelesen: $DOK/Unterlagen 2024/Auszug.txt"
enthaelt "eingelesen: $DOK/Unterlagen 2025/Notiz.md"
enthaelt "ACHTUNG: nicht geladen, neuer Versuch beim nächsten Lauf: $DOK/Unterlagen 2025/Bank/Depot.txt"
enthaelt "ACHTUNG: Format nicht unterstützt, bleibt draußen: $DOK/Unterlagen 2025/Rechnung.xlsx"
[ ! -e "$STEMPEL" ] || schlecht "ohne vollständigen Lauf kein Zeitpunkt auf dem Server"
finde Sparzinsen || schlecht "Beleg aus dem ersten Jahr ist auffindbar"
finde Arbeitsstelle || schlecht "MD-Datei ist auffindbar"
finde Gebäudeversicherung || schlecht "Beleg mit Umlaut im Namen ist auffindbar"
[ "$(frage Gebäudeversicherung | jq -r '.results[0].original_file_name')" = Gebäude.txt ] || schlecht "Umlaut im Namen kommt zusammengesetzt an"
[ "$(frage Dividende | jq .count)" = 0 ] || schlecht "nicht Geladenes kommt nicht halb an"
gut "Neues kommt an, was sich nicht laden lässt, wird gemeldet statt halb übertragen"

# --- Zweiter Lauf: lädt nach, sendet nichts doppelt, liest Bekanntes nicht noch einmal ---
rm "$NACHGESTELLT/offline"
: > "$NACHGESTELLT/gelesen"
gelingt lauf
enthaelt "eingelesen: $DOK/Unterlagen 2025/Bank/Depot.txt"
enthaelt "1 eingelesen, 0 schon vorhanden"
ohne ACHTUNG
if grep -q "$DOK.*Auszug" "$NACHGESTELLT/gelesen"; then schlecht "Bekanntes wird nicht noch einmal gelesen"; fi
finde Dividende || schlecht "nachgeladener Beleg ist auffindbar"
[[ "$(cat "$STEMPEL")" =~ ^[0-9]{10}\ 1$ ]] || schlecht "Zeitpunkt und Zahl fremder Formate liegen auf dem Server"
[ "$(ls "$(dirname "$STEMPEL")")" = "$(basename "$STEMPEL")" ] || schlecht "ein Probe-Archiv meldet sich nur unter seinem eigenen Namen"
summen | cmp -s - "$ARBEIT/vorher" || schlecht "Originale bleiben unverändert"
gelingt lauf
enthaelt "0 eingelesen, 0 schon vorhanden"
[ "$(anzahl)" = 4 ] || schlecht "genau vier Belege im Archiv"
[ "$(frage Betonmischer | jq .count)" = 0 ] || schlecht "Ausgelassenes und fremde Ordner bleiben draußen"
gut "der zweite Lauf holt Fehlendes nach und legt nichts doppelt an, die Originale sind unverändert"

# --- Neuer Jahresordner, gleicher Inhalt, geänderte Datei, verlorener Merkzettel ---
mkdir "$DOK/Unterlagen 2026"
echo "Kirchensteuer Muster" > "$DOK/Unterlagen 2026/Neu.txt"
cp "$DOK/Unterlagen 2026/Neu.txt" "$DOK/Unterlagen 2026/Neu Kopie.txt"
cp "$DOK/Unterlagen 2024/Auszug.txt" "$DOK/Unterlagen 2026/Auszug Kopie.txt"
echo "Kontoauszug Muster, Habenzinsen" > "$DOK/Unterlagen 2024/Auszug.txt"
gelingt lauf
enthaelt "geändert, kommt als neuer Beleg: $DOK/Unterlagen 2024/Auszug.txt"
enthaelt "2 eingelesen, 0 schon vorhanden"
finde Kirchensteuer || schlecht "Beleg aus dem neuen Jahresordner ist genau einmal da"
finde Habenzinsen || schlecht "geänderte Datei ist als neuer Beleg da"
finde Sparzinsen || schlecht "die frühere Fassung bleibt im Archiv"
# Was in einem Probe-Archiv liegt, fehlt dem richtigen noch.
cp "$EIGEN/uebernahme.conf" "$ARBEIT/konf"
konf SERVER=archivserver "$ORDNER"
gelingt liste
enthaelt " 0 schon übernommen"
cp "$ARBEIT/konf" "$EIGEN/uebernahme.conf"
rm "$EIGEN/uebernommen-$MAC_CONTAINER"
gelingt lauf
enthaelt "0 eingelesen"
[ "$(anzahl)" = 6 ] || schlecht "auch ohne Merkzettel nichts doppelt"
gut "ein neuer Jahresordner kommt von selbst dazu, Doppeltes bleibt aus, auch ohne Merkzettel; jedes Archiv hat seinen eigenen"

# --- Gescheitertes, leere Datei, Server nicht erreichbar ---
# Vier hängende Dateien vor einer gesunden: Der erste Lauf gibt auf, der zweite versucht die hängenden zuletzt.
mkdir "$DOK/Unterlagen 2026/A"
for n in 1 2 3 4; do echo "hängt $n" > "$DOK/Unterlagen 2026/A/$n.txt"; done
find "$DOK/Unterlagen 2026/A" -type f > "$NACHGESTELLT/haengt"
echo "Grundsteuer Muster" > "$DOK/Unterlagen 2026/B.txt"
{ cat "$NACHGESTELLT/haengt"; echo "$DOK/Unterlagen 2026/B.txt"; } > "$NACHGESTELLT/ausgelagert"
scheitert lauf
ohne "eingelesen: $DOK/Unterlagen 2026/B.txt"
scheitert lauf
enthaelt "eingelesen: $DOK/Unterlagen 2026/B.txt"
rm -r "$DOK/Unterlagen 2026/A"
# Dateien, die sich nie laden lassen, halten die übrigen nicht auf, ob das Laden scheitert oder hängt.
echo "hängt immer" > "$DOK/Unterlagen 2026/a-haengt.txt"
echo "$DOK/Unterlagen 2026/a-haengt.txt" > "$NACHGESTELLT/haengt"
echo "nie ladbar" > "$DOK/Unterlagen 2026/a-defekt.txt"
echo "Hundesteuer Muster" > "$DOK/Unterlagen 2026/b.txt"
printf '%s\n' "$DOK/Unterlagen 2026/"{a-defekt,a-haengt,b}.txt > "$NACHGESTELLT/ausgelagert"
echo "$DOK/Unterlagen 2026/a-defekt.txt" > "$NACHGESTELLT/defekt"
scheitert lauf
enthaelt "eingelesen: $DOK/Unterlagen 2026/b.txt"
enthaelt "ACHTUNG: nicht geladen, neuer Versuch beim nächsten Lauf: $DOK/Unterlagen 2026/a-defekt.txt"
enthaelt "ACHTUNG: nicht geladen, neuer Versuch beim nächsten Lauf: $DOK/Unterlagen 2026/a-haengt.txt"
rm "$DOK/Unterlagen 2026/"a-{defekt,haengt}.txt
head -c 3000 /dev/urandom > "$DOK/Unterlagen 2026/kaputt.pdf"
: > "$DOK/Unterlagen 2026/leer.pdf"
rm "$STEMPEL"
for _ in 1 2; do
    scheitert lauf
    enthaelt "ACHTUNG: gescheitert: $DOK/Unterlagen 2026/kaputt.pdf"
    enthaelt "ACHTUNG: leer: $DOK/Unterlagen 2026/leer.pdf"
done
[ ! -e "$STEMPEL" ] || schlecht "nach Gescheitertem kein Zeitpunkt auf dem Server"
rm "$DOK/Unterlagen 2026/"{kaputt,leer}.pdf
touch "$NACHGESTELLT/getrennt"
scheitert lauf
enthaelt "ACHTUNG: "
[ ! -e "$STEMPEL" ] || schlecht "ohne Verbindung kein Zeitpunkt"
rm "$NACHGESTELLT/getrennt"
gelingt lauf
[ -e "$STEMPEL" ] || schlecht "nach behobener Störung wieder ein Zeitpunkt"
gut "Gescheitertes wird bei jedem Lauf gemeldet, der Zeitpunkt auf dem Server bleibt dann aus"
echo "Alle Prüfungen bestanden."
