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
echo "Brief" > "$DOK/Unterlagen 2025/Rechnung.docx"
echo "Betonmischer privat" > "$DOK/Anderes/fremd.txt"
echo x > "$DOK/Unterlagen 2025/.DS_Store"
UML=$(printf 'Geba\xcc\x88ude.txt')
echo "Gebäudeversicherung Beitrag" > "$DOK/Unterlagen 2025/$UML"
echo "$DOK/Unterlagen 2025/Bank/Depot.txt" > "$NACHGESTELLT/ausgelagert"
summen > "$ARBEIT/vorher"
gelingt liste
for zeile in "neu: $DOK/Unterlagen 2024/Auszug.txt" "neu, noch nicht geladen: $DOK/Unterlagen 2025/Bank/Depot.txt" "neu: $DOK/Unterlagen 2025/Notiz.md" \
    "ausgelassen: $DOK/Unterlagen 2025/$AUS" "ausgelassen: $DOK/Unterlagen 2025/GEHEIM/x.txt" "Format nicht unterstützt: $DOK/Unterlagen 2025/Rechnung.docx" \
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

# --- Dienst: der Bau ist nur auf einem Mac möglich, die Befehlszeile lässt sich überall ausführen ---
# Die Variablen gehören ins Ersatzprogramm.
# shellcheck disable=SC2016
for programm in osacompile plutil codesign launchctl; do printf '#!/bin/sh\n[ "$1" != -o ] || mkdir -p "$2"\n' > "$NACHGESTELLT/bin/$programm"; done
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$1" >> "$NACHGESTELLT/launchctl"\n' > "$NACHGESTELLT/bin/launchctl"
chmod +x "$NACHGESTELLT"/bin/*
mkdir -p "$MAC/Library/Logs"
DIENSTDATEI=$MAC/Library/LaunchAgents/de.steuerarchiv.uebernahme.plist
gelingt vorbereiten
enthaelt "Vorbereitet, läuft nicht von selbst"
grep -q MaterializeDatalessFiles "$DIENSTDATEI" || schlecht "auch ohne Zeitplan lädt der Dienst aus iCloud nach"
if grep -qE 'StartCalendarInterval|StartInterval|RunAtLoad' "$DIENSTDATEI"; then schlecht "vorbereitet läuft nichts von selbst"; fi
[ "$(tr '\n' ' ' < "$NACHGESTELLT/launchctl")" = "bootout bootstrap " ] || schlecht "Vorbereiten stößt keinen Lauf an"
gelingt einrichten
enthaelt "jede Stunde und nach jeder Anmeldung"
grep -q '<key>StartCalendarInterval</key><dict><key>Minute</key><integer>0</integer></dict>' "$DIENSTDATEI" || schlecht "eingerichtet läuft es jede Stunde"
grep -q '<key>RunAtLoad</key><true/>' "$DIENSTDATEI" || schlecht "eingerichtet läuft es nach der Anmeldung"
# Einen laufenden Dienst beendet macOS nicht sofort, so lange lässt er sich nicht neu anmelden.
cp "$NACHGESTELLT/bin/launchctl" "$ARBEIT/launchctl"; : > "$NACHGESTELLT/launchctl"
# shellcheck disable=SC2016
printf '[ "$1" != bootstrap ] || [ "$(grep -c bootstrap "$NACHGESTELLT/launchctl")" -ge 3 ]\n' >> "$NACHGESTELLT/bin/launchctl"
gelingt einrichten
[ "$(grep -c bootstrap "$NACHGESTELLT/launchctl")" = 3 ] || schlecht "das Anmelden wird wiederholt"
cp "$ARBEIT/launchctl" "$NACHGESTELLT/bin/launchctl"
gut "vorbereitet läuft nichts von selbst, eingerichtet jede Stunde und nach der Anmeldung"

# --- Mitteilungen: Was andauert, meldet sich höchstens einmal am Tag, eine fehlende Verbindung erst nach drei Tagen ---
# Ein Archiv, das da ist, aber nichts bestätigt.
printf '#!/bin/sh\ncase "$*" in inspect*) echo "/%s true" ;; *) cat >/dev/null ;; esac\n' "$MAC_CONTAINER" > "$ARBEIT/antwort"
befehl=$(sed -n 's/^set meldung to do shell script "\(.*\)"$/\1/p' "$EIGEN/programm.applescript")
[ -n "$befehl" ] || schlecht "Befehlszeile des Dienstes"
PROTOKOLL=$MAC/Library/Logs/steuerarchiv-uebernahme.log
dienst() { ausgabe=$(auf_dem_mac sh -c "${1:-$befehl}" 2>/dev/null) || schlecht "der Dienst endet ohne Fehler"; }
still() { [ -z "$ausgabe" ] || schlecht "$1 ($ausgabe)"; }
altere() { sed -i "s/^[0-9]*/$(($(date +%s) - $2))/" "$EIGEN/$1"; } # $1 = Datei, $2 = Sekunden
konf SERVER=archivserver "$ORDNER" "AUSLASEN=Firma"
dienst; enthaelt "ACHTUNG: Unbekannte Angabe"
dienst; still "dieselbe Meldung kommt nicht stündlich"
grep -q "Unbekannte Angabe" "$PROTOKOLL" || schlecht "das Protokoll nennt sie weiter"
konf SERVER=archivserver "$ORDNER" "AUSLASEN=Bank"
dienst; enthaelt "AUSLASEN=Bank"; ohne Firma
altere gemeldet 86000; dienst; still "vor Ablauf eines Tages bleibt es still"
altere gemeldet 86500; dienst; enthaelt "AUSLASEN=Bank"
cp "$ARBEIT/konf" "$EIGEN/uebernahme.conf"
touch "$NACHGESTELLT/getrennt"
for _ in 1 2 3; do dienst; still "ohne Verbindung bleibt es still"; done
grep -q "Keine Verbindung" "$PROTOKOLL" || schlecht "das Protokoll nennt die fehlende Verbindung"
altere ohne-erfolg 258000; dienst; still "vor Ablauf von drei Tagen bleibt es still"
altere ohne-erfolg 259300; dienst; enthaelt "ACHTUNG: Seit drei Tagen"
dienst; still "auch das meldet sich nicht stündlich"
altere gemeldet 86500; dienst; enthaelt "ACHTUNG: Seit drei Tagen"
# War der Mac tagelang aus und das WLAN ist nach der Anmeldung noch nicht da, ist das keine Störung.
rm "$EIGEN/"{ohne-erfolg,gemeldet}
dienst; altere ohne-erfolg 900000; dienst; still "ein einzelner Fehlversuch nach langer Pause bleibt still"
rm "$NACHGESTELLT/getrennt"
MAC_DOCKER=$ARBEIT/antwort dienst
[ ! -e "$EIGEN/ohne-erfolg" ] || schlecht "mit Verbindung beginnt das Zählen von vorn"
rm "$EIGEN/gemeldet"
# Das Skript fehlt oder stirbt ohne eigene Meldung.
dienst "${befehl//uebernehmen.sh/fehlt.sh}"; enthaelt "ACHTUNG: Die Übernahme startet nicht"
dienst "${befehl//uebernehmen.sh/fehlt.sh}"; still "auch das meldet sich nicht stündlich"
touch -d '25 hours ago' "$EIGEN/startet-nicht"
dienst "${befehl//uebernehmen.sh/fehlt.sh}"; enthaelt "ACHTUNG: Die Übernahme startet nicht"
rm "$EIGEN/startet-nicht"
mv "$NACHGESTELLT/bin/stat" "$ARBEIT/stat"
# shellcheck disable=SC2016
printf '#!/bin/sh\nkill -9 $PPID\n' > "$NACHGESTELLT/bin/stat"; chmod +x "$NACHGESTELLT/bin/stat"
MAC_DOCKER=$ARBEIT/antwort dienst; enthaelt "ACHTUNG: Die Übernahme ist abgebrochen"
mv "$ARBEIT/stat" "$NACHGESTELLT/bin/stat"
# Viele Meldungen auf einmal: Die Mitteilung nennt ihre Zahl, das Protokoll jede einzelne, auch noch nach dem nächsten Lauf.
rm "$EIGEN/gemeldet"
for i in 1 2 3 4 5; do echo x > "$DOK/Unterlagen 2025/Brief $i.docx"; done
MAC_DOCKER=$ARBEIT/antwort dienst; enthaelt " weitere Meldungen"
[ "$(wc -l <<< "$ausgabe")" = 2 ] || schlecht "die Mitteilung bleibt kurz"
MAC_DOCKER=$ARBEIT/antwort dienst
for i in 1 2 3 4 5; do grep -q "ACHTUNG: Format.*Brief $i.docx" "$PROTOKOLL" || schlecht "das Protokoll nennt Brief $i"; done
rm "$DOK/Unterlagen 2025/Brief "*.docx
# Der Server nimmt die Verbindung an, antwortet aber nie.
printf '#!/bin/sh\nexec sleep 60\n' > "$ARBEIT/stumm"; chmod +x "$ARBEIT/stumm"
SECONDS=0
UEBERNAHME_HOECHSTENS=1 MAC_DOCKER=$ARBEIT/stumm dienst; enthaelt "ACHTUNG: Die Übernahme ist abgebrochen"
[ $SECONDS -lt 20 ] || schlecht "ein hängender Lauf endet nach der Frist ($SECONDS s)"
MAC_DOCKER=$ARBEIT/antwort scheitert lauf; ohne "Es läuft schon"
# Lässt sich die Sperre nicht setzen, ist das kein laufender Lauf.
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$*" in *flock*) exit 2 ;; esac\nexec /usr/bin/perl "$@"\n' > "$NACHGESTELLT/bin/perl"; chmod +x "$NACHGESTELLT/bin/perl"
scheitert lauf; enthaelt "ACHTUNG: "; ohne "Es läuft schon"
rm "$NACHGESTELLT/bin/perl"
gut "andauernde Probleme melden sich einmal am Tag, eine fehlende Verbindung nach drei Tagen, ein Abbruch sofort"

# --- Nie zwei Läufe zugleich ---
echo "$DOK/Unterlagen 2024/Auszug.txt" > "$NACHGESTELLT/haengt"
cp "$NACHGESTELLT/haengt" "$NACHGESTELLT/ausgelagert"
: > "$NACHGESTELLT/gelesen"
MAC_DOCKER=$ARBEIT/antwort uebernehmen lauf > "$ARBEIT/erster" &
for _ in $(seq 50); do ! grep -q Auszug "$NACHGESTELLT/gelesen" || break; sleep 0.1; done
scheitert lauf
enthaelt "Es läuft schon eine Übernahme"; ohne ACHTUNG
rm -f "$EIGEN/"{ohne-erfolg,gemeldet}
for _ in 1 2 3; do dienst; still "neben einem Lauf von Hand bleibt der Dienst still"; done
altere ohne-erfolg 259300; dienst; enthaelt "ACHTUNG: Seit drei Tagen"
wait $! || true
grep -q '^Ergebnis' "$ARBEIT/erster" || schlecht "der erste Lauf geht zu Ende"
[ "$(grep -c Auszug "$NACHGESTELLT/gelesen")" = 1 ] || schlecht "nur ein Lauf liest"
MAC_DOCKER=$ARBEIT/antwort scheitert lauf; ohne "Es läuft schon"
rm "$NACHGESTELLT/haengt"
echo "$DOK/Unterlagen 2025/Bank/Depot.txt" > "$NACHGESTELLT/ausgelagert"
gut "ein zweiter Lauf, auch von Hand, wartet nicht und überträgt nichts"

# --- Was gerade noch geschrieben wird, bleibt liegen ---
echo "halb geschr" > "$DOK/Unterlagen 2025/Scan.txt"
touch -d '1 hour ago' "$DOK/Unterlagen 2024/Auszug.txt"
mkdir "$DOK/Unterlagen 2025/Beleg.pdf.download"
echo "halb geladen" > "$DOK/Unterlagen 2025/Beleg.pdf.download/Beleg.pdf"
touch -d '1 hour ago' "$DOK/Unterlagen 2025/Beleg.pdf.download/Beleg.pdf"
: > "$NACHGESTELLT/gelesen"
RUHEZEIT=600 gelingt liste
enthaelt "gerade erst geändert, kommt später: $DOK/Unterlagen 2025/Scan.txt"
enthaelt "neu: $DOK/Unterlagen 2024/Auszug.txt"
ohne "Beleg.pdf"
RUHEZEIT=600 MAC_DOCKER=$ARBEIT/antwort scheitert lauf
grep -q Auszug "$NACHGESTELLT/gelesen" || schlecht "was ruht, wird gelesen"
if grep -q Scan "$NACHGESTELLT/gelesen"; then schlecht "gerade Geändertes wird nicht gelesen"; fi
ohne "ACHTUNG: gerade"
touch -d '11 minutes ago' "$DOK/Unterlagen 2025/Scan.txt"
RUHEZEIT=600 gelingt liste; enthaelt "neu: $DOK/Unterlagen 2025/Scan.txt"
# Eine Uhrzeit in der Zukunft hält eine Datei nicht für immer zurück.
touch -d '1 year' "$DOK/Unterlagen 2025/Scan.txt"
RUHEZEIT=600 gelingt liste; enthaelt "neu: $DOK/Unterlagen 2025/Scan.txt"
rm -r "$DOK/Unterlagen 2025/"{Scan.txt,Beleg.pdf.download}
summen > "$ARBEIT/vorher"
gut "gerade erst Geändertes und halbe Downloads werden nicht übernommen und nicht als Problem gemeldet"
touch "$EIGEN/ohne-erfolg"
gelingt abschalten
[ ! -e "$EIGEN/ohne-erfolg" ] || schlecht "nach dem Abschalten beginnt das Zählen von vorn"
find "$EIGEN" -type f ! -name uebernahme.conf -delete

# --- Erste Übernahme, eine Datei lässt sich nicht laden ---
starte
lege_konto_an
touch "$NACHGESTELLT/offline"
scheitert lauf
enthaelt "eingelesen: $DOK/Unterlagen 2024/Auszug.txt"
enthaelt "eingelesen: $DOK/Unterlagen 2025/Notiz.md"
enthaelt "ACHTUNG: nicht geladen, neuer Versuch beim nächsten Lauf: $DOK/Unterlagen 2025/Bank/Depot.txt"
enthaelt "ACHTUNG: Format nicht unterstützt, bleibt draußen: $DOK/Unterlagen 2025/Rechnung.docx"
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
# Was im Archiv in den Papierkorb kam, liegt auf dem Mac noch im Ordner und kommt trotzdem nicht zurück.
weg=$(frage Kirchensteuer | jq '.results[0].id')
curl -sS -f -K "$ARBEIT/anmeldung" -X DELETE "$ADRESSE/api/documents/$weg/" || schlecht "Beleg in den Papierkorb legen"
gelingt lauf
enthaelt "0 eingelesen, 0 schon vorhanden"
[ "$(anzahl)" = 5 ] || schlecht "Verschobenes kommt mit Merkzettel nicht zurück"
rm "$EIGEN/uebernommen-$MAC_CONTAINER"
gelingt lauf
enthaelt "0 eingelesen"
enthaelt "schon vorhanden: $DOK/Unterlagen 2026/Neu"
[ "$(anzahl)" = 5 ] || schlecht "Verschobenes kommt auch ohne Merkzettel nicht zurück"
curl -sS -f -K "$ARBEIT/anmeldung" --json "{\"action\":\"restore\",\"documents\":[$weg]}" "$ADRESSE/api/trash/" >/dev/null || schlecht "Beleg wiederherstellen"
[ "$(anzahl)" = 6 ] || schlecht "auch ohne Merkzettel nichts doppelt"
gut "ein neuer Jahresordner kommt von selbst dazu, Doppeltes bleibt aus, auch ohne Merkzettel und nach dem Papierkorb; jedes Archiv hat seinen eigenen"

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
[ "$(grep -c "Unterlagen 2026/kaputt" "$NACHGESTELLT/gelesen")" = 1 ] || schlecht "Gescheitertes wird nicht stündlich neu gesendet"
altere "gescheitert-$MAC_CONTAINER" 86500
scheitert lauf
[ "$(grep -c "Unterlagen 2026/kaputt" "$NACHGESTELLT/gelesen")" = 2 ] || schlecht "nach einem Tag gibt es einen neuen Versuch"
[ ! -e "$STEMPEL" ] || schlecht "nach Gescheitertem kein Zeitpunkt auf dem Server"
rm "$DOK/Unterlagen 2026/"{kaputt,leer}.pdf
touch "$NACHGESTELLT/getrennt"
scheitert lauf
enthaelt "Keine Verbindung zum Server"
[ ! -e "$STEMPEL" ] || schlecht "ohne Verbindung kein Zeitpunkt"
rm "$NACHGESTELLT/getrennt"
gelingt lauf
[ -e "$STEMPEL" ] || schlecht "nach behobener Störung wieder ein Zeitpunkt"
gut "Gescheitertes wird bei jedem Lauf gemeldet, der Zeitpunkt auf dem Server bleibt dann aus"

# --- Hängt erst der letzte Schritt, steht das Ergebnis schon da, und der Abbruch fällt trotzdem auf ---
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase "$*" in *uebernahme-ok*) exec sleep 60 ;; esac\nexec /usr/bin/mv "$@"\n' > "$NACHGESTELLT/bin/mv"; chmod +x "$NACHGESTELLT/bin/mv"
UEBERNAHME_HOECHSTENS=8 dienst; enthaelt "ACHTUNG: Die Übernahme ist abgebrochen"
rm "$NACHGESTELLT/bin/mv"
gut "auch ein Abbruch nach dem Ergebnis wird gemeldet"
echo "Alle Prüfungen bestanden."
