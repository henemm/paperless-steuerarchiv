#!/usr/bin/env bash
# Importiert zehn erfundene Belege in ein Wegwerf-Archiv: Originale unverändert, Doppeltes und Defektes gemeldet.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18768}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

importieren() { ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/importieren.sh "$@"; }
im_container() { archiv exec -T webserver bash -lc "cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 - $1" < tests/belege.py; }
summen() { (cd "$1" && find . -type f -exec sha256sum {} + -exec stat -c '%Y %a %n' {} + | sort); }

# --- Ablehnen, dafür braucht es kein Archiv ---
lehnt_ab() {
    local ausgabe
    if ausgabe=$(importieren "$2" 2>&1); then schlecht "$1 wird abgelehnt"; fi
    [[ "$ausgabe" == *"gehört zu einem Abgleich"* ]] || schlecht "$1 wird abgelehnt (Meldung: $ausgabe)"
}
A=$ARBEIT/abgleich
mkdir -p "$A/Library/Mobile Documents/com~apple~CloudDocs/Belege" "$A/Library/CloudStorage/Dienst/Belege" "$A/Dropbox/Belege" \
    "$A/sync/.stfolder" "$A/sync/tief/Belege" "$A/aussen/innen/.stfolder"
for ordner in "$A"/Library/*/*/Belege "$A/Dropbox/Belege" "$A/sync/tief/Belege" "$A/aussen"; do
    echo Beleg > "$ordner/beleg.txt"
    lehnt_ab "${ordner#"$A"/}" "$ordner"
done
ln -s "$A/sync/tief/Belege" "$ARBEIT/verweis"
lehnt_ab "Verweis in einen Abgleich-Ordner" "$ARBEIT/verweis"
gut "Ordner aus iCloud, Syncthing und Cloudspeichern werden abgelehnt"

# --- Importieren ---
starte
lege_konto_an
ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"
B=$ARBEIT/Belege
mkdir -p "$B/Übrige Belege"
im_container erzeugen | tar -x -C "$B"
[ "$(find "$B" -type f | wc -l)" = 10 ] || schlecht "zehn Belege erzeugt"
mv "$B/Zahnarzt.jpg" "$B/Übrige Belege/"
summen "$B" > "$ARBEIT/vorher"
ausgabe=$(importieren "$B") || schlecht "Import ($ausgabe)"
[[ "$ausgabe" == *"Ergebnis: 10 eingelesen, 0 schon vorhanden, 0 gescheitert"* ]] || schlecht "zehn Belege eingelesen ($ausgabe)"
summen "$B" | cmp -s - "$ARBEIT/vorher" || schlecht "Originale bleiben unverändert"
gut "zehn Belege sind eingelesen, die Originale unverändert"

for wort in Gastherme Kehrarbeiten Dachrinne Musterwald Privathaftpflicht Bruttoarbeitslohn Einspruch Zahnreinigung Ökostrom Rauchwarnmelder; do
    finde "$wort" || schlecht "auffindbar über: $wort"
done
gut "alle zehn sind per Volltext auffindbar, auch die ohne Textebene"

im_container einordnen || schlecht "Belege einordnen"
suche='["AND",[["Steuerjahr","exact",2025],["Betrag","exists",true],["geprüft","exact",false]]]'
[ "$(curl -sS -G -K "$ARBEIT/anmeldung" "$ADRESSE/api/documents/" --data-urlencode "custom_field_query=$suche" \
    --data-urlencode "tags__name__iexact=Steuer" | jq .count)" = 7 ] || schlecht "Filter nach Bereich, Steuerjahr und ungeprüft"
gut "eingeordnete Belege lassen sich nach Bereich, Steuerjahr und ungeprüft filtern"

# --- Doppeltes und Defektes ---
C=$ARBEIT/zweiter
mkdir -p "$C/a" "$C/b"
cp "$B/Dachreparatur.pdf" "$C/anderer Name.pdf"
echo "Gartenbau Muster, Hecke geschnitten" > "$C/a/beleg.txt"
echo "Malerbetrieb Muster, Fassade gestrichen" > "$C/b/beleg.txt"
head -c 3000 /dev/urandom > "$C/kaputt.pdf"
if ausgabe=$(importieren "$C"); then schlecht "ein gescheiterter Beleg führt zu einem Fehler"; fi
for zeile in "schon vorhanden: anderer Name.pdf (als „Dachreparatur" "eingelesen: a/beleg.txt" "eingelesen: b/beleg.txt" "gescheitert: kaputt.pdf:" \
    "Ergebnis: 2 eingelesen, 1 schon vorhanden, 1 gescheitert"; do
    [[ "$ausgabe" == *"$zeile"* ]] || schlecht "Meldung: $zeile ($ausgabe)"
done
[ "$(frage Dachrinne | jq .count)" = 1 ] || schlecht "Doppeltes wird nicht noch einmal abgelegt"
reste=$(archiv exec -T webserver find /tmp/paperless /usr/src/paperless/consume -type f ! -name import.sperre)
[ -z "$reste" ] || schlecht "keine Reste nach dem Import ($reste)"
gut "Doppeltes und Defektes wird gemeldet, gleiche Namen stören sich nicht, es bleiben keine Reste"

# --- Was im Papierkorb liegt, kommt beim nächsten Senden nicht zurück ---
D=$ARBEIT/dritter
mkdir "$D"
cp "$B/Dachreparatur.pdf" "$D/noch ein Name.pdf"
curl -sS -f -K "$ARBEIT/anmeldung" -X DELETE "$ADRESSE/api/documents/$(frage Dachrinne | jq '.results[0].id')/" || schlecht "Beleg in den Papierkorb legen"
[ "$(frage Dachrinne | jq .count)" = 0 ] || schlecht "im Papierkorb ist der Beleg nicht mehr auffindbar"
ausgabe=$(importieren "$D") || schlecht "erneutes Senden ($ausgabe)"
[[ "$ausgabe" == *"schon vorhanden: noch ein Name.pdf (als „Dachreparatur"*"liegt im Papierkorb)"*"Ergebnis: 0 eingelesen, 1 schon vorhanden"* ]] || schlecht "Meldung zum Papierkorb ($ausgabe)"
[ "$(frage Dachrinne | jq .count)" = 0 ] || schlecht "Verschobenes kommt nicht zurück"
[ "$(curl -sS -K "$ARBEIT/anmeldung" "$ADRESSE/api/trash/" | jq .count)" = 1 ] || schlecht "der Papierkorb bleibt unverändert"
gut "was im Papierkorb liegt, kommt auch unter anderem Namen nicht zurück"
echo "Alle Prüfungen bestanden."
