#!/usr/bin/env bash
# Der tägliche Abruf bei der Bank und seine Meldungen: Kommt jede genau einmal, und keine, die sich von selbst erledigt?
# Dazu der Schlüssel für den Anbieter. Docker ist nachgestellt, dauert wenige Sekunden.
set -euo pipefail
cd "$(dirname "$0")/.."
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
export ARBEIT STATE_DIRECTORY=$ARBEIT/stand ARCHIV_MELDEN=$ARBEIT/melden PATH=$ARBEIT/bin:$PATH TZ=Europe/Berlin
STAND=$STATE_DIRECTORY
MELDUNGEN=$ARBEIT/meldungen
mkdir "$ARBEIT/bin"
# Antwortet wie der Container: seine Kennung, die Adresse der Seite, das Ergebnis des Abrufs.
cat > "$ARBEIT/bin/docker" <<'SH'
#!/usr/bin/env bash
case "$*" in
    "ps -q --filter label=com.docker.compose.project=steuerarchiv --filter label=com.docker.compose.service=bank") [ ! -e "$ARBEIT/ohne-docker" ] && cat "$ARBEIT/container" ;;
    "exec probe printenv BANK_URL") echo https://archiv.example:8443 ;;
    "exec probe python /app/bank.py abrufen") cat "$ARBEIT/antwort"; grep -q '^OK ' "$ARBEIT/antwort" ;;
    *) echo "unerwartet: docker $*" >&2; exit 1 ;;
esac
SH
# Stellt das Programm des Betreibers nach: Jede Meldung wird eine Zeile, mit der Datei „stumm“ scheitert es.
cat > "$ARCHIV_MELDEN" <<'SH'
#!/bin/sh
[ ! -e "$ARBEIT/stumm" ] || exit 1
echo "$1" >> "$ARBEIT/meldungen"
SH
chmod +x "$ARBEIT/bin/docker" "$ARCHIV_MELDEN"
echo probe > "$ARBEIT/container"
: > "$MELDUNGEN"

gut() { echo "ok   $*"; }
schlecht() { echo "FEHLT $*" >&2; exit 1; }
# Was der Abruf im Container ausgibt, und ob der Lauf gelingen soll.
ruft_ab() {
    local erwartet=$1 ende=gut
    printf '%s\n' "$2" > "$ARBEIT/antwort"
    scripts/bank.sh abrufen > "$ARBEIT/ausgabe" 2>&1 || ende=gestoert
    [ "$ende" = "$erwartet" ] || schlecht "„$2“ endet $erwartet, war $ende: $(cat "$ARBEIT/ausgabe")"
}
gemeldet() { [ "$(wc -l < "$MELDUNGEN")" = "$1" ] || schlecht "$2, Meldungen: $(cat "$MELDUNGEN")"; }
nennt() { tail -n 1 "$MELDUNGEN" | grep -qF "$1" || schlecht "die Meldung nennt „$1“: $(tail -n 1 "$MELDUNGEN")"; }
# Lässt die laufende Störung vor so vielen Stunden begonnen haben.
seit_stunden() { echo $((EPOCHSECONDS - $1 * 3600)) > "$STAND/bank-stoerung"; }
SPAETER=$((EPOCHSECONDS + 100 * 86400))
BALD=$((EPOCHSECONDS + 13 * 86400))

ruft_ab gut "OK $SPAETER -"
[ "$(stat -c %a "$STAND/bank-ok")" = 644 ] || schlecht "die Überwachung darf den Stempel lesen"
(( EPOCHSECONDS - $(cat "$STAND/bank-ok") < 60 )) || schlecht "der Stempel nennt den Zeitpunkt"
gemeldet 0 "ein gelungener Abruf meldet nichts"
gut "ein gelungener Abruf setzt den Stempel und meldet nichts"

echo 1 > "$STAND/bank-ok"
ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
seit_stunden 25
ruft_ab gestoert "ASPSP_TIMEOUT $SPAETER -"
gemeldet 0 "am ersten und zweiten Tag gibt es noch keine Meldung"
seit_stunden 47
touch "$ARBEIT/stumm"
ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
rm "$ARBEIT/stumm"
ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
gemeldet 1 "am dritten Tag genau eine Meldung, auch wenn der erste Versuch scheitert"
nennt ASPSP_ERROR
nennt https://archiv.example:8443/
[ "$(cat "$STAND/bank-ok")" = 1 ] || schlecht "eine Störung lässt den Stempel stehen"
gut "eine Störung wird erst am dritten Tag gemeldet und nur einmal, der Stempel bleibt alt"

ruft_ab gut "OK $SPAETER -"
ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
gemeldet 1 "nach einem gelungenen Abruf zählt die Frist neu"
seit_stunden 47
ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
gemeldet 2 "eine neue Störung wird wieder gemeldet"
gut "nach einem gelungenen Abruf beginnt alles von vorn"

ruft_ab gestoert "EXPIRED_SESSION $SPAETER -"
ruft_ab gestoert "EXPIRED_SESSION $SPAETER -"
[ ! -e "$STAND/bank-stoerung" ] || schlecht "das Ende der Zustimmung schließt die laufende Störung ab"
gemeldet 3 "eine beendete Zustimmung wird sofort und einmal gemeldet, auch nach einer anderen Störung"
nennt "ist beendet"
nennt https://archiv.example:8443/
for kennung in CLOSED_SESSION REVOKED_SESSION SESSION_DOES_NOT_EXIST; do
    ruft_ab gut "OK $SPAETER -"
    ruft_ab gestoert "$kennung $SPAETER -"
    nennt "ist beendet"
done
gemeldet 6 "jedes Ende der Zustimmung wird gemeldet"
ruft_ab gestoert ''
ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
ruft_ab gestoert "EXPIRED_SESSION $SPAETER -"
gemeldet 6 "dasselbe Ende wird nach einer anderen Störung nicht noch einmal gemeldet"
ruft_ab gestoert "EXPIRED_SESSION $((SPAETER + 60)) -"
gemeldet 7 "endet auch die nächste Zustimmung, bevor ein Abruf gelang, wird das gemeldet"
gut "eine beendete Zustimmung wird sofort gemeldet, einmal"

: > "$MELDUNGEN"
ruft_ab gut "NICHT_VERBUNDEN 0 -"
[ -z "$(find "$STAND" -type f)" ] || schlecht "ohne Verbindung bleibt nichts zu überwachen: $(find "$STAND" -type f)"
ruft_ab gut "NICHT_VERBUNDEN 0 ABGEBROCHEN"
grep -q ABGEBROCHEN "$ARBEIT/ausgabe" || schlecht "das Protokoll nennt das gescheiterte Verbinden"
ruft_ab gut "OK $SPAETER -"
ruft_ab gestoert "WIDERRUF_OFFEN 0 -"
[ ! -e "$STAND/bank-ok" ] || schlecht "getrennt gibt es keinen Stempel, auch wenn der Widerruf noch aussteht"
ruft_ab gut "OK $SPAETER -"
ruft_ab gut "OK 0 -"
ruft_ab gut "EXPIRED_SESSION 0 -"
[ -z "$(find "$STAND" -type f)" ] || schlecht "während des Abrufs getrennt: $(find "$STAND" -type f)"
gemeldet 0 "ohne Verbindung gibt es keine Meldung"
gut "ohne Verbindung ist Ruhe, auch für eine Überwachung"

touch "$ARBEIT/stumm"
ruft_ab gut "OK $BALD -"
rm "$ARBEIT/stumm"
ruft_ab gut "OK $BALD -"
ruft_ab gut "OK $BALD -"
gemeldet 1 "zwei Wochen vor dem Ende genau eine Erinnerung, auch wenn der erste Versuch scheitert"
nennt "$(date -d "@$BALD" +%d.%m.%Y)"
nennt https://archiv.example:8443/
ruft_ab gut "OK $SPAETER -"
gemeldet 1 "eine frische Zustimmung meldet nichts"
ruft_ab gestoert "ASPSP_ERROR $((BALD + 60)) -"
gemeldet 2 "die nächste Zustimmung bekommt ihre eigene Erinnerung, auch während einer Störung"
ruft_ab gut "NICHT_VERBUNDEN 0 -"
[ ! -e "$STAND/bank-erinnert" ] || schlecht "nach dem Trennen bleibt kein Merker der Erinnerung"
gut "an jede Zustimmung wird vor ihrem Ende einmal erinnert"

: > "$MELDUNGEN"
ruft_ab gut "OK $SPAETER -"
for antwort in '' 'Traceback (most recent call last):' 'OK bald -' "OK $SPAETER" "OK $SPAETER - mehr" "OK $SPAETER <b>"; do
    ruft_ab gestoert "$antwort"
    grep -q ABRUF_GESCHEITERT "$ARBEIT/ausgabe" || schlecht "„$antwort“ gilt als gescheitert: $(cat "$ARBEIT/ausgabe")"
    if grep -q Verbinden "$ARBEIT/ausgabe"; then schlecht "„$antwort“ ist kein gescheitertes Verbinden: $(cat "$ARBEIT/ausgabe")"; fi
done
: > "$ARBEIT/container"
seit_stunden 47
ruft_ab gestoert "OK $SPAETER -"
gemeldet 1 "ein fehlender Container wird am dritten Tag gemeldet"
nennt ABRUF_GESCHEITERT
rm "$STAND/bank-stoerung" "$STAND/bank-stoerung.gemeldet"
touch "$ARBEIT/ohne-docker"
ruft_ab gestoert "OK $SPAETER -"
rm "$ARBEIT/ohne-docker"
[ -s "$STAND/bank-stoerung" ] || schlecht "auch ohne Docker beginnt die Frist"
for merker in 'gestoert 17' 'abc def' '' 999999999999; do
    printf %s "$merker" > "$STAND/bank-stoerung"
    ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
    [[ "$(cat "$STAND/bank-stoerung")" =~ ^[0-9]{10}$ ]] || schlecht "ein beschädigter Merker „$merker“ wird ersetzt: $(cat "$STAND/bank-stoerung")"
done
gemeldet 1 "ein beschädigter Merker meldet nichts zu früh"
seit_stunden 47
ruft_ab gestoert "ASPSP_ERROR $SPAETER -"
gemeldet 2 "danach kommt die Meldung wieder"
gut "fehlt der Container oder ist seine Antwort unbrauchbar, gilt das als Störung"

rm "$ARCHIV_MELDEN" "$STAND/bank-stoerung.gemeldet"
ruft_ab gestoert ''
[ ! -e "$STAND/bank-stoerung.gemeldet" ] || schlecht "ohne Programm des Betreibers gilt nichts als gemeldet"
gut "ohne Programm des Betreibers läuft der Abruf trotzdem durch"

# --- Zahlungen eintragen, nach jedem gelungenen Abruf ---
# bank.sh ruft das Eintragen neben sich auf, hier stellt es ein kleines Programm nach.
cat > "$ARCHIV_MELDEN" <<'SH'
#!/bin/sh
echo "$1" >> "$ARBEIT/meldungen"
SH
mkdir "$ARBEIT/installiert"
cp scripts/bank.sh "$ARBEIT/installiert/"
cat > "$ARBEIT/installiert/abgleich.sh" <<'SH'
#!/bin/sh
echo "$*" >> "$ARBEIT/aufrufe"
cat "$ARBEIT/eintraege"
[ ! -e "$ARBEIT/kaputt" ] || { echo "ABGLEICH: erfundener Grund" >&2; exit 1; }
SH
chmod +x "$ARCHIV_MELDEN" "$ARBEIT/installiert/abgleich.sh"
traegt_ein() {
    local ende=gut
    "$ARBEIT/installiert/bank.sh" eintragen > "$ARBEIT/ausgabe" 2>&1 || ende=gestoert
    [ "$ende" = "$1" ] || schlecht "das Eintragen endet $1, war $ende: $(cat "$ARBEIT/ausgabe")"
}
protokoll() { [ "$(cat "$ARBEIT/ausgabe")" = "$1" ] || schlecht "im Protokoll steht „$1“: $(cat "$ARBEIT/ausgabe")"; }
: > "$MELDUNGEN"
: > "$ARBEIT/eintraege"
rm -f "$STAND"/bank-*
echo probe > "$ARBEIT/container"
traegt_ein gut
[ ! -e "$ARBEIT/aufrufe" ] || schlecht "ohne verbundene Bank wird nichts eingetragen"
ruft_ab gut "OK $SPAETER -"
printf '%s\n' "Beleg 7: eingetragen: Zahlungsdatum" "Zahlungsdatum eingetragen: 1 (Beleg 7)" "Zahlungsart steht schon da: 2 (Beleg 4, 7)" > "$ARBEIT/eintraege"
traegt_ein gut
[ "$(cat "$ARBEIT/aufrufe")" = eintragen ] || schlecht "eingetragen wird ohne Belegnummern, sonst käme Zurückgenommenes wieder: $(cat "$ARBEIT/aufrufe")"
protokoll "Beleg 7: eingetragen: Zahlungsdatum"
echo "Zahlungsart steht schon da: 2 (Beleg 4, 7)" > "$ARBEIT/eintraege"
traegt_ein gut
protokoll "Keine neue Zahlung."
printf '%s\n' "eingetragen, aber nicht mehr sicher, bitte prüfen: 1 (Beleg 7)" "Zahlungsdatum steht schon da, aber anders, bitte prüfen: 1 (Beleg 9)" > "$ARBEIT/eintraege"
traegt_ein gut
protokoll "$(cat "$ARBEIT/eintraege")"
gemeldet 0 "gelungenes Eintragen meldet nichts"
gut "nach dem Abruf wird eingetragen, das Protokoll nennt nur Neues und Unsicheres"

touch "$ARBEIT/kaputt"
echo "Beleg 8: eingetragen: Zahlungsdatum" > "$ARBEIT/eintraege"
traegt_ein gestoert
grep -q "erfundener Grund" "$ARBEIT/ausgabe" || schlecht "das Protokoll nennt den Grund: $(cat "$ARBEIT/ausgabe")"
grep -q "^Beleg 8" "$ARBEIT/ausgabe" || schlecht "auch was vor dem Fehler eingetragen wurde, steht im Protokoll: $(cat "$ARBEIT/ausgabe")"
gemeldet 0 "am ersten Tag gibt es noch keine Meldung"
echo $((EPOCHSECONDS - 47 * 3600)) > "$STAND/bank-zahlungen"
ruft_ab gut "OK $SPAETER -"
traegt_ein gestoert
traegt_ein gestoert
gemeldet 1 "am dritten Tag genau eine Meldung, der gelungene Abruf setzt die Frist nicht zurück"
nennt "Zahlungen"
rm "$ARBEIT/kaputt"
traegt_ein gut
[ -z "$(find "$STAND" -name 'bank-zahlungen*')" ] || schlecht "nach gelungenem Eintragen ist die Störung vorbei"
touch "$ARBEIT/kaputt"
traegt_ein gestoert
gemeldet 1 "eine neue Störung zählt von vorn"
ruft_ab gut "NICHT_VERBUNDEN 0 -"
traegt_ein gut
[ -z "$(find "$STAND" -type f)" ] || schlecht "ohne Verbindung bleibt nichts zu überwachen: $(find "$STAND" -type f)"
rm "$ARCHIV_MELDEN"
gut "scheitert das Eintragen, kommt am dritten Tag eine Meldung, und der Abruf bleibt davon unberührt"

# --- Schlüssel für den Anbieter ---
DATEN=$ARBEIT/daten
GEHEIM=$DATEN/geheimnisse/bank
ZERTIFIKAT=$DATEN/konfiguration/bank-zertifikat.pem
if scripts/bank.sh schluessel "$DATEN" > "$ARBEIT/ausgabe" 2>&1; then schlecht "ohne eingerichtetes Archiv entsteht kein Schlüssel"; fi
grep -q einrichten.sh "$ARBEIT/ausgabe" || schlecht "nennt den fehlenden Schritt: $(cat "$ARBEIT/ausgabe")"
mkdir -p "$DATEN/geheimnisse" "$DATEN/konfiguration"
passt() { [ "$(openssl x509 -in "$ZERTIFIKAT" -noout -pubkey)" = "$(openssl rsa -in "$GEHEIM" -pubout 2>/dev/null)" ]; }
schluessel() { scripts/bank.sh schluessel "$DATEN" > "$ARBEIT/ausgabe" 2>&1 || schlecht "Schlüssel anlegen: $(cat "$ARBEIT/ausgabe")"; }
schluessel
grep -qF "$ZERTIFIKAT" "$ARBEIT/ausgabe" || schlecht "nennt die Datei zum Hochladen"
passt || schlecht "das Zertifikat passt zum Schlüssel"
[ "$(stat -c %a "$GEHEIM")" = 600 ] || schlecht "den Schlüssel liest nur sein Besitzer"
[ "$(stat -c %a "$DATEN/bank")" = 700 ] || schlecht "in den Ordner der Umsätze kommt nur sein Besitzer"
if grep -q PRIVATE "$ZERTIFIKAT"; then schlecht "im Zertifikat steht kein geheimer Teil"; fi
openssl x509 -in "$ZERTIFIKAT" -noout -checkend $((10 * 365 * 86400)) >/dev/null || schlecht "das Zertifikat gilt mindestens zehn Jahre"
vorher=$(cat "$GEHEIM" "$ZERTIFIKAT")
schluessel
[ "$(cat "$GEHEIM" "$ZERTIFIKAT")" = "$vorher" ] || schlecht "ein zweiter Aufruf ändert nichts"
rm "$ZERTIFIKAT"
schluessel
passt || schlecht "ein fehlendes Zertifikat entsteht neu"
[[ "$vorher" == "$(cat "$GEHEIM")"* ]] || schlecht "der Schlüssel bleibt dabei"
rm "$GEHEIM"
schluessel
passt || schlecht "zu einem neuen Schlüssel gehört ein neues Zertifikat"
gut "der Schlüssel entsteht einmal, wird nie überschrieben und passt zum Zertifikat"
