#!/usr/bin/env bash
# Liest erfundene PDFs mit digitalen und gescannten Seiten in ein Wegwerf-Archiv ein: Jeder Text ist auffindbar, auch
# hinter Formularen, Signatur und Änderungsschutz, und das Original bleibt bitgleich.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18805}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

api() { curl -fsS -K "$ARBEIT/anmeldung" "$ADRESSE/api/$1"; }
erzeuge() { archiv exec -T webserver python3 - "$1" < tests/scans.py > "$ARBEIT/$1"; }

starte
lege_konto_an

for art in gemischt.pdf formular.pdf ohnedarstellung.pdf signiert.pdf geschuetzt.pdf formular.fodt; do erzeuge "$art"; done
archiv exec -T webserver curl -fsS -F 'files=@-;filename=office.fodt' -F exportFormFields=true \
    http://gotenberg:3000/forms/libreoffice/convert < "$ARBEIT/formular.fodt" > "$ARBEIT/office.pdf"
rm "$ARBEIT/formular.fodt"

# Art, dann die Wörter: digital, nur im Bild, nur im Feld.
declare -A WOERTER=(
    [gemischt]="Birkenhof Schornsteinpruefung"
    [formular]="Ulmenhof Dachrinnenreinigung Zitronenbaum Holunderweg"
    [ohnedarstellung]="Eschenhof Kellerabdichtung Wacholder"
    [signiert]="Erlenhof Heizkesseltausch Sanddorn"
    [geschuetzt]="Pappelhof Fensteranstrich"
    [office]="Lindenblatt Kirschholz Ahornweg"
)
ARTEN=(gemischt formular ohnedarstellung signiert geschuetzt office)

for art in "${ARTEN[@]}"; do
    curl -fsS -o /dev/null -K "$ARBEIT/anmeldung" -F "document=@$ARBEIT/$art.pdf" -F "title=$art" "$ADRESSE/api/documents/post_document/"
done
for _ in $(seq 180); do
    [ "$(api documents/ | jq .count)" = "${#ARTEN[@]}" ] && break
    sleep 2
done

fehlt=0 originale=0 ansichten=0
for art in "${ARTEN[@]}"; do
    api "documents/?title__iexact=$art" | jq '.results[0]' > "$ARBEIT/beleg"
    nummer=$(jq .id "$ARBEIT/beleg")
    [ "$nummer" != null ] || { echo "FEHLT $art ist nicht angekommen"; fehlt=1; continue; }
    jq -r .content "$ARBEIT/beleg" > "$ARBEIT/text"
    for wort in ${WOERTER[$art]}; do
        [ "$(frage "$wort" | jq .count)" = 1 ] || { echo "FEHLT $art: nicht auffindbar: $wort"; fehlt=1; }
    done
    # Der digitale Text darf beim Umwandeln nicht leiden.
    if [ "$art" != office ] && ! grep -qF "1.428,77 €" "$ARBEIT/text"; then echo "FEHLT $art: Betrag im Text"; fehlt=1; fi
    api "documents/$nummer/download/?original=true" | cmp -s - "$ARBEIT/$art.pdf" || { echo "FEHLT $art: Original ist nicht bitgleich"; fehlt=1; }
    vorher=$(stat -c %s "$ARBEIT/$art.pdf")
    nachher=$(api "documents/$nummer/metadata/" | jq '.archive_size // 0')
    echo "     $art: Original $((vorher / 1024)) kB, zusätzliche Ansicht $((nachher / 1024)) kB"
    originale=$((originale + vorher)) ansichten=$((ansichten + nachher))
done
echo "     zusammen: Originale $((originale / 1024)) kB, zusätzlich $((ansichten / 1024)) kB"
[ "$fehlt" = 0 ] || schlecht "jeder Text ist auffindbar"
gut "gescannte Seiten, Formularwerte, signierte und geschützte Belege sind auffindbar, die Originale bitgleich"
echo "Alle Prüfungen bestanden."
