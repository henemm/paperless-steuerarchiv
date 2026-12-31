#!/usr/bin/env bash
# Schickt alle Dateien eines Ordners als Kopie ins laufende Archiv. Die Originale werden nur gelesen.
# Aufruf: importieren.sh [--server <SSH-Ziel>] <Ordner>
#   --server  das Archiv läuft auf einem anderen Rechner; der Benutzer dort braucht Zugriff auf Docker
#   ARCHIV_CONTAINER  Name des Paperless-Containers, wenn er vom üblichen abweicht
#   ARCHIV_VORGAENGER Datei mit Zeilen „neue Prüfsumme<Tabulator>frühere“: Der Beleg wird eine neue Fassung des früheren
# Läuft auch auf dem Mac, deshalb nur mit Mitteln der dortigen alten bash 3.2.
set -euo pipefail

fehler() { echo "IMPORT: $*" >&2; exit 1; }
server=
if [ "${1:-}" = --server ]; then server=${2:-}; shift; shift || true; [ -n "$server" ] || fehler "Nach --server fehlt das SSH-Ziel"; fi
if [ $# != 1 ] || [ ! -d "$1" ]; then fehler "Aufruf: importieren.sh [--server <SSH-Ziel>] <vorhandener Ordner>"; fi
[[ "$server" != -* ]] || fehler "Ungültiges SSH-Ziel"
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}
[[ "$CONTAINER" =~ ^[A-Za-z0-9_.-]+$ ]] || fehler "Ungültiger Containername"
EMPFANG=$(cd "$(dirname "$0")" && pwd -P)/empfangen.py
QUELLE=$(cd "$1" && pwd -P)

# --- Abgleich-Ordner ablehnen: Dateien könnten darin fehlen, halb geladen sein oder sich gerade ändern ---
ablehnen() { fehler "$QUELLE gehört zu einem Abgleich ($1). Die Belege zuerst in einen gewöhnlichen Ordner kopieren"; }
klein=$(printf %s "$QUELLE/" | tr '[:upper:]' '[:lower:]')
case "$klein" in
    */library/mobile\ documents/*|*/icloud*) ablehnen iCloud ;;
    */library/cloudstorage/*) ablehnen Cloudspeicher ;;
    */dropbox*/*|*/onedrive*/*|*/google\ drive*/*|*/googledrive*/*|*/nextcloud*/*|*/owncloud*/*|*/syncthing*/*|*/synologydrive*/*) ablehnen Cloudspeicher ;;
esac
# Ob iCloud Schreibtisch und Dokumente abgleicht, ist von außen nicht verlässlich zu erkennen.
if [ "$(uname)" = Darwin ]; then
    case "$klein" in /users/*/desktop/*|/users/*/documents/*) ablehnen "Schreibtisch und Dokumente gleicht iCloud oft ab" ;; esac
fi
MARKEN=(.stfolder .stignore .dropbox .dropbox.cache .nextcloudsync.log .owncloudsync.log .resilio-sync)
eltern=$QUELLE
while :; do
    for marke in "${MARKEN[@]}"; do [ ! -e "$eltern/$marke" ] || ablehnen "$marke in $eltern"; done
    [ "$eltern" != / ] || break
    eltern=$(dirname "$eltern")
done
suche=()
for marke in "${MARKEN[@]}"; do suche+=(-o -name "$marke"); done
innen=$(find "$QUELLE" \( "${suche[@]:1}" \) -print)
[ -z "$innen" ] || ablehnen "${innen%%$'\n'*}"

# --- Lesen ---
if command -v sha256sum >/dev/null; then pruefsumme() { sha256sum; }; else pruefsumme() { shasum -a 256; }; fi
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
# Verstecktes wie .DS_Store ist kein Beleg. Verweise könnten in einen Abgleich-Ordner führen.
(cd "$QUELLE" && find . -name '.?*' -prune -o -type f -print0) > "$ARBEIT/liste"
verweise=$(cd "$QUELLE" && find . -name '.?*' -prune -o -type l -print)
[ -z "$verweise" ] || printf 'Verweise werden nicht gelesen:\n%s\n' "$verweise" >&2
anzahl=$(tr -dc '\0' < "$ARBEIT/liste" | wc -c | tr -d ' ')
[ "$anzahl" -gt 0 ] || fehler "In $QUELLE liegen keine Belege"

# Zuerst das Empfangsprogramm, dann je Datei eine Kopfzeile und der Inhalt.
# Nur Prüfsummen und Namen liegen hier auf der Platte, die Inhalte nie.
senden() {
    local datei summe frueher
    wc -c < "$EMPFANG" | tr -d ' '
    cat "$EMPFANG"
    echo "$anzahl"
    while IFS= read -r -d '' datei; do
        summe=$(pruefsumme < "$QUELLE/$datei")
        frueher=
        [ -z "${ARCHIV_VORGAENGER:-}" ] || frueher=$(awk -F '\t' -v s="${summe%% *}" '$1 == s { print $2; exit }' "$ARCHIV_VORGAENGER")
        printf '%s %s %s %s\0' "${summe%% *}" "${frueher:--}" "$(wc -c < "$QUELLE/$datei" | tr -d ' ')" "${datei#./}"
        cat "$QUELLE/$datei"
    done < "$ARBEIT/liste"
}

# Die Login-Shell lädt die Einstellungen des Containers.
befehl="docker exec -i $CONTAINER bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 -c \"import sys; e = sys.stdin.buffer; exec(e.read(int(e.readline())))\"'"
echo "$anzahl Dateien werden übertragen."
# Das Einlesen dauert, ohne Lebenszeichen trennt mancher Router die stille Verbindung.
# Der Befehl ist hier fertig zusammengesetzt, der Containername oben geprüft.
# shellcheck disable=SC2029
if [ -n "$server" ]; then senden | ssh -o ServerAliveInterval=30 "$server" "$befehl"; else senden | bash -c "$befehl"; fi
