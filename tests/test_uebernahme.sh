#!/usr/bin/env bash
# Übernimmt erfundene Belege aus nachgestellten iCloud-Ordnern in ein Wegwerf-Archiv: Neues kommt an, nichts doppelt,
# Originale unverändert, nicht geladene Dateien werden geladen oder gemeldet.
# Der Mac ist nachgestellt: uname, stat, cat und ssh stehen als kleine Ersatzprogramme vorn im Suchpfad.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18779}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

MAC=$ARBEIT/mac
DOK=$MAC/Documents
EIGEN="$MAC/Library/Application Support/steuerarchiv"
STEMPEL=$ARBEIT/server/.local/state/steuerarchiv/uebernahme-ok
export NACHGESTELLT=$ARBEIT/nachgestellt
mkdir -p "$DOK/Unterlagen 2024" "$DOK/Unterlagen 2025/Bank" "$DOK/Anderes" "$EIGEN" "$ARBEIT/server" "$NACHGESTELLT/bin"

# --- Ersatzprogramme ---
# Eine Datei gilt als ausgelagert, solange ihr Pfad in „ausgelagert“ steht. Lesen lädt sie, außer es gibt „offline“ (hängt).
cat > "$NACHGESTELLT/bin/uname" <<'ENDE'
#!/bin/sh
echo Darwin
ENDE
cat > "$NACHGESTELLT/bin/stat" <<'ENDE'
#!/bin/bash
[ "$1 $2" = "-f %z %m %f" ] || { echo "stat: unbekannter Aufruf $*" >&2; exit 1; }
kennzeichen=64
! grep -qxF -- "$3" "$NACHGESTELLT/ausgelagert" || kennzeichen=1073741920
echo "$(/usr/bin/stat -c '%s %Y' "$3") $kennzeichen"
ENDE
cat > "$NACHGESTELLT/bin/cat" <<'ENDE'
#!/bin/bash
for datei; do
    echo "$datei" >> "$NACHGESTELLT/gelesen"
    if grep -qxF -- "$datei" "$NACHGESTELLT/ausgelagert"; then
        [ ! -e "$NACHGESTELLT/offline" ] || exec sleep 60
        grep -vxF -- "$datei" "$NACHGESTELLT/ausgelagert" > "$NACHGESTELLT/rest"
        mv "$NACHGESTELLT/rest" "$NACHGESTELLT/ausgelagert"
    fi
done
exec /usr/bin/cat "$@"
ENDE
cat > "$NACHGESTELLT/bin/ssh" <<'ENDE'
#!/bin/bash
while [ "$1" = -o ]; do shift 2; done
[ "$1" = archivserver ] || { echo "ssh: unbekanntes Ziel $1" >&2; exit 255; }
[ ! -e "$NACHGESTELLT/getrennt" ] || exit 255
echo "$2" >> "$NACHGESTELLT/befehle"
HOME=$NACHGESTELLT/../server exec bash -c "$2"
ENDE
chmod +x "$NACHGESTELLT"/bin/*
: > "$NACHGESTELLT/ausgelagert"; : > "$NACHGESTELLT/gelesen"; : > "$NACHGESTELLT/befehle"

uebernehmen() {
    HOME=$MAC PATH=$NACHGESTELLT/bin:$PATH UEBERNAHME_WARTEZEIT=3 ARCHIV_CONTAINER=$PROJEKT-webserver-1 \
        scripts/uebernehmen.sh "$@" 2>&1
}
summen() { (cd "$DOK" && find . -type f -exec sha256sum {} + -exec /usr/bin/stat -c '%Y %a %n' {} + | sort); }
enthaelt() { [[ "$ausgabe" == *"$1"* ]] || schlecht "Meldung: $1 ($ausgabe)"; }
ohne() { [[ "$ausgabe" != *"$1"* ]] || schlecht "keine Meldung: $1 ($ausgabe)"; }
gelingt() { ausgabe=$(uebernehmen "$@") || schlecht "$* gelingt ($ausgabe)"; }
scheitert() { if ausgabe=$(uebernehmen "$@"); then schlecht "$* scheitert ($ausgabe)"; fi; }
anzahl() { curl -sS -K "$ARBEIT/anmeldung" "$ADRESSE/api/documents/" | jq .count; }
konf() { printf '%s\n' "$@" > "$EIGEN/uebernahme.conf"; }

# --- Einstellungen: ein Tippfehler darf nichts durchlassen ---
ORDNER='ORDNER=~/Documents/Unterlagen 20[0-9][0-9]'
echo "Kontoauszug Muster, Sparzinsen" > "$DOK/Unterlagen 2024/Auszug.txt"
scheitert liste
enthaelt "uebernahme.conf"
for zeile in "AUSLASEN=Firma" "AUSLASSEN=  " "ORDNER=Documents" "ORDNER=~/Documents/Fehlt 20[0-9][0-9]"; do
    konf SERVER=archivserver "$ORDNER" "$zeile"
    scheitert liste
    ohne "neu: "
done
konf "$ORDNER"; scheitert liste; enthaelt SERVER
konf SERVER=archivserver; scheitert liste; enthaelt ORDNER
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

# --- Erste Übernahme, eine Datei lässt sich nicht laden ---
starte
lege_konto_an
touch "$NACHGESTELLT/offline"
scheitert lauf
enthaelt "eingelesen: $DOK/Unterlagen 2024/Auszug.txt"
enthaelt "eingelesen: $DOK/Unterlagen 2025/Notiz.md"
enthaelt "ACHTUNG: nicht geladen, kommt beim nächsten Lauf: $DOK/Unterlagen 2025/Bank/Depot.txt"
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
rm "$EIGEN/uebernommen"
gelingt lauf
enthaelt "0 eingelesen"
[ "$(anzahl)" = 6 ] || schlecht "auch ohne Merkzettel nichts doppelt"
gut "ein neuer Jahresordner kommt von selbst dazu, Doppeltes bleibt aus, auch ohne Merkzettel"

# --- Gescheitertes, leere Datei, Server nicht erreichbar ---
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
