#!/usr/bin/env bash
# Findet zu Belegen die Zahlung auf dem Konto, nur nach Regeln und ohne Claude. Archiv und Bankverbindung bleiben getrennt:
# Beides trifft sich in einem Container ohne Netz, der danach verschwindet. Aufruf, wenn nötig mit sudo:
#   abgleich.sh                 misst, zu wie vielen Belegen sich eine Zahlung findet; gibt nur Zahlen aus, trägt nichts ein
#   abgleich.sh zeigen          nennt, was „eintragen“ täte, und ändert nichts
#   abgleich.sh eintragen       trägt bei sicheren Zahlungen Zahlungsdatum und Zahlungsart ein, mit Notiz; vorher sichern.
#                               Danach erneuert es die Kopie der Umsätze, in der Claude suchen darf, siehe lesekopie.py
#   abgleich.sh kopie           erneuert nur diese Kopie und ändert im Archiv nichts
#   abgleich.sh zuruecknehmen   leert, was „eintragen“ gefüllt hat, und entfernt die Notiz
# Hinter zeigen, eintragen und zuruecknehmen dürfen Belegnummern stehen, dann geht es nur um diese. Zurückgenommenes trägt „eintragen“ nur wieder
# ein, wenn die Nummer dasteht. Ausgegeben werden nur Belegnummern, Tage und Zahlungsarten.
#   ARCHIV_CONTAINER     Name des Paperless-Containers, wenn er vom üblichen abweicht
#   ARCHIV_BANK_ABBILD   Name des Abbilds der Bankverbindung, ebenso
#   ARCHIV_DATEN         Datenordner, üblich ist /srv/archiv
set -euo pipefail

fehler() { echo "ABGLEICH: $*" >&2; exit 1; }
AUFRUF="Aufruf: abgleich.sh [kopie | zeigen | eintragen | zuruecknehmen [Belegnummer …]]"
MODUS=${1:-}
case "$MODUS" in ''|zeigen|eintragen|zuruecknehmen) ;; kopie) [ $# = 1 ] || fehler "$AUFRUF" ;; *) fehler "$AUFRUF" ;; esac
for nummer in "${@:2}"; do [[ $nummer =~ ^[0-9]+$ ]] || fehler "$AUFRUF"; done
CONTAINER=${ARCHIV_CONTAINER:-steuerarchiv-webserver-1}
DATEN=${ARCHIV_DATEN:-/srv/archiv}
UMSAETZE=$DATEN/bank/umsaetze.sqlite
KOPIE=$DATEN/lesekopie
HIER=$(cd "$(dirname "$0")" && pwd)

docker info >/dev/null 2>&1 || fehler "Kein Zugriff auf Docker, bitte mit sudo aufrufen"
[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" = true ] || fehler "Das Archiv läuft nicht ($CONTAINER)"

# paperless <Programm> [Angaben für docker exec]: Das Programm geht als Text hinein, denn im Projektordner darf womöglich nur
# der Besitzer lesen. Die Login-Shell lädt die Einstellungen des Containers.
paperless() {
    # shellcheck disable=SC2016
    docker exec -i "${@:2}" "$CONTAINER" bash -lc 'cd /usr/src/paperless/src &&
        exec s6-setuidgid paperless python3 manage.py shell --no-imports -c "$1"' bash "$(cat "$HIER/$1")"
}
# ohne_netz <Ordner zum Schreiben oder leer> <Programm> [Angaben]
ohne_netz() {
    docker run --rm -i --network none --read-only --log-driver none --cap-drop ALL --security-opt no-new-privileges \
        --memory 256m --memory-swap 256m --user "$(stat -c %u:%g "$UMSAETZE")" -v "$(dirname "$UMSAETZE"):/bank:ro" ${1:+-v "$1:/lesekopie"} \
        --entrypoint python "${ARCHIV_BANK_ABBILD:-steuerarchiv-bank}" -c "$(cat "$HIER/$2")" /bank/umsaetze.sqlite "${@:3}"
}
# Scheitert das Lesen, kommt beim Abgleich nichts Gültiges an.
gleiche_ab() {
    [ -f "$UMSAETZE" ] || fehler "Es gibt noch keine Umsätze, zuerst die Bank verbinden"
    paperless abgleich_belege.py < /dev/null | ohne_netz "" abgleich.py "$@"
}
# Ein eigener Ordner neben dem der Bank: Wer die Kopie liest, sieht nichts von der Bank, und deren Container kommt nicht an die Kopie.
kopiere() {
    [ -d "$KOPIE" ] || install -d -m 700 -o "$(stat -c %u "$UMSAETZE")" -g "$(stat -c %g "$UMSAETZE")" "$KOPIE" || return 1
    ohne_netz "$KOPIE" lesekopie.py /lesekopie
}

[ -n "$MODUS" ] || { gleiche_ab; exit; }
# Erst der ganze Plan, dann das Schreiben: Scheitert vorher etwas, ändert sich nichts.
plan=''
[ "$MODUS" = zuruecknehmen ] || plan=$(gleiche_ab plan)
[ "$MODUS" != kopie ] || { kopiere <<< "$plan"; exit; }
ende=0
paperless zahlungen.py -e "ZAHLUNGEN=$MODUS" -e "ZAHLUNGEN_BELEGE=${*:2}" <<< "$plan" || ende=1
# Auch wenn das Eintragen scheitert, soll Claude die neuen Umsätze kennen, und umgekehrt.
[ "$MODUS" != eintragen ] || kopiere <<< "$plan" || ende=1
exit "$ende"
