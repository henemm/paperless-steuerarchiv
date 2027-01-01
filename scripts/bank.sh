#!/usr/bin/env bash
# Bankverbindung: legt den Schlüssel für den Anbieter an, holt jeden Tag die Umsätze und trägt sichere Zahlungen an den Belegen ein.
# Aufruf:
#   bank.sh schluessel [Datenordner]  ohne sudo, einmalig. Vorhandenes bleibt unverändert
#   bank.sh abrufen                   ruft der Zeitplan auf, von Hand: systemctl start steuerarchiv-bank
#   bank.sh eintragen                 ruft der Zeitplan nach jedem gelungenen Abruf auf, siehe abgleich.sh
set -euo pipefail
umask 077

STAND=${STATE_DIRECTORY:-/var/lib/steuerarchiv}
# Zeitpunkt des letzten vollständigen Abrufs in Sekunden seit 1970, für eine Überwachung.
STEMPEL=$STAND/bank-ok
# Beginn der laufenden Störung. Daneben „.gemeldet“ mit dem Beginn der zuletzt gemeldeten.
STOERUNG=$STAND/bank-stoerung
# Ende der Zustimmung, an das schon erinnert wurde, und das der zuletzt als beendet gemeldeten.
ERINNERT=$STAND/bank-erinnert
BEENDET=$STAND/bank-beendet
# Eigenes Programm des Betreibers wie in dienst.sh, bekommt die Störung als Satz.
MELDEN=${ARCHIV_MELDEN:-/etc/steuerarchiv/melden}

fehler() { echo "BANK: $*" >&2; exit 1; }

schluessel() {
    local daten=${1:-/srv/archiv} schluessel zertifikat
    schluessel=$daten/geheimnisse/bank zertifikat=$daten/konfiguration/bank-zertifikat.pem
    [ "$(id -u)" != 0 ] || fehler "Bitte ohne sudo aufrufen, als Benutzer, dem die Dokumente gehören"
    if [ ! -d "$daten/geheimnisse" ] || [ ! -d "$daten/konfiguration" ]; then fehler "Zuerst: scripts/einrichten.sh $daten"; fi
    mkdir -p "$daten/bank"
    if [ ! -s "$schluessel" ]; then
        openssl genrsa -out "$schluessel.neu" 4096 2>/dev/null || fehler "Der Schlüssel lässt sich nicht anlegen"
        # Ein altes Zertifikat passt nicht zum neuen Schlüssel.
        rm -f "$zertifikat"
        mv "$schluessel.neu" "$schluessel"
    fi
    if [ ! -s "$zertifikat" ]; then
        openssl req -x509 -new -key "$schluessel" -subj /CN=Dokumentenarchiv -days 7300 -out "$zertifikat.neu" || fehler "Das Zertifikat lässt sich nicht anlegen"
        mv "$zertifikat.neu" "$zertifikat"
    fi
    echo "Bereit. Beim Anbieter hochladen, es ist nicht geheim: $zertifikat"
}

melde() { [ -x "$MELDEN" ] && timeout -k 10 60 "$MELDEN" "$1"; }

# Zu jedem Anlass genau eine Meldung, der Merker enthält den letzten. Scheitert sie, folgt am nächsten Tag ein neuer Versuch.
melde_einmal() {
    local merker=$1 anlass=$2 satz=$3
    if [ "$(cat "$merker" 2>/dev/null)" != "$anlass" ] && melde "$satz"; then echo "$anlass" > "$merker"; fi
}

# Störungen geben sich oft von selbst und zählen erst am dritten Tag: zwei Tage, abzüglich der Streuung des Zeitplans.
merke_stoerung() {
    local seit
    seit=$(cat "$STOERUNG" 2>/dev/null) || true
    # Auch ein Beginn in der Zukunft ist beschädigt, mit ihm käme nie eine Meldung.
    if ! [[ "$seit" =~ ^[0-9]{1,12}$ ]] || (( 10#$seit > EPOCHSECONDS )); then
        seit=$EPOCHSECONDS
        echo "$seit" > "$STOERUNG"
    fi
    if (( EPOCHSECONDS - 10#$seit >= 2 * 86400 - 7200 )); then melde_einmal "$STOERUNG.gemeldet" "$seit" "$1"; fi
}

erinnere() {
    local bis=$1 adresse=$2
    if (( bis - EPOCHSECONDS > 14 * 86400 )); then return; fi
    melde_einmal "$ERINNERT" "$bis" "Die Zustimmung zur Bankverbindung des Dokumentenarchivs läuft am $(date -d "@$bis" +%d.%m.%Y) ab. Bitte erneuere sie hier: $adresse"
}

abrufen() {
    local container ausgabe='' kennung bis verbinden adresse=''
    mkdir -p "$STAND"
    container=$(timeout 60 docker ps -q --filter label=com.docker.compose.project=steuerarchiv --filter label=com.docker.compose.service=bank) || container=''
    if [ -n "$container" ]; then
        # Die Adresse der Seite, für die Meldungen.
        adresse=$(timeout 60 docker exec "$container" printenv BANK_URL)/ || adresse=''
        # Bei einer Störung endet der Befehl mit Fehler und nennt ihre Kennung.
        ausgabe=$(timeout 100m docker exec "$container" python /app/bank.py abrufen 2>/dev/null) || true
    fi
    [[ "$ausgabe" =~ ^[A-Z0-9_]+\ [0-9]{1,12}\ ([A-Z0-9_]+|-)$ ]] || ausgabe='ABRUF_GESCHEITERT - -'
    read -r kennung bis verbinden <<< "$ausgabe"
    # Währenddessen getrennt.
    [[ ! "$kennung $bis" =~ ^(OK|.*SESSION.*)\ 0$ ]] || kennung=NICHT_VERBUNDEN
    [ "$verbinden" = - ] || echo "Zuletzt ist das Verbinden gescheitert: $verbinden"
    # Ohne Verbindung gibt es nichts zu überwachen.
    [ "$bis" != 0 ] || rm -f "$STEMPEL"
    case "$kennung" in
        OK)
            rm -f "$STOERUNG" "$STOERUNG.gemeldet" "$BEENDET"
            echo "$EPOCHSECONDS" > "$STEMPEL.neu"
            # Lesbar auch für eine Überwachung ohne root-Rechte.
            chmod 644 "$STEMPEL.neu"
            mv "$STEMPEL.neu" "$STEMPEL"
            erinnere "$bis" "$adresse"
            echo "Umsätze abgerufen." ;;
        NICHT_VERBUNDEN)
            rm -f "$STOERUNG" "$STOERUNG.gemeldet" "$BEENDET" "$ERINNERT"
            echo "Es ist keine Bank verbunden." ;;
        EXPIRED_SESSION|CLOSED_SESSION|REVOKED_SESSION|SESSION_DOES_NOT_EXIST)
            rm -f "$STOERUNG" "$STOERUNG.gemeldet"
            melde_einmal "$BEENDET" "$bis" "Die Zustimmung zur Bankverbindung des Dokumentenarchivs ist beendet, neue Umsätze kommen nicht mehr an. Bitte erneuere sie hier: $adresse"
            fehler "Die Zustimmung ist beendet ($kennung)" ;;
        *)
            merke_stoerung "Die Bankverbindung des Dokumentenarchivs ist seit mehreren Tagen gestört ($kennung).${adresse:+ Den Stand zeigt $adresse}"
            # Auch gestört läuft die Zustimmung ab.
            [[ "$bis" = [0-] ]] || erinnere "$bis" "$adresse"
            fehler "Abruf gestört: $kennung" ;;
    esac
}

# Ins Protokoll kommt nur, was neu eingetragen wurde oder ein Mensch prüfen soll.
eintragen() {
    local ausgabe ende=0
    # Mit eigener Frist, denn der Abruf gelingt währenddessen weiter.
    STOERUNG=$STAND/bank-zahlungen
    # Nur mit verbundener Bank kommen neue Umsätze.
    if [ -e "$STEMPEL" ]; then
        ausgabe=$(timeout -k 10 10m "$(dirname "$0")/abgleich.sh" eintragen) || ende=$?
        grep -E '^Beleg |bitte prüfen' <<< "$ausgabe" || [ "$ende" != 0 ] || echo "Keine neue Zahlung."
    fi
    if [ "$ende" != 0 ]; then
        merke_stoerung "Im Dokumentenarchiv werden neue Umsätze seit mehreren Tagen nicht verarbeitet: Zahlungen fehlen an den Belegen, oder Claude findet sie nicht. Die Umsätze kommen weiter an."
        fehler "Das Eintragen der Zahlungen oder die Kopie für Claude ist gescheitert"
    fi
    rm -f "$STOERUNG" "$STOERUNG.gemeldet"
}

case "${1:-}" in
    schluessel|abrufen|eintragen) "$@" ;;
    *) fehler "Aufruf: bank.sh schluessel [Datenordner], bank.sh abrufen oder bank.sh eintragen" ;;
esac
