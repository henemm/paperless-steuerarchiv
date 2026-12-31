#!/usr/bin/env bash
# Bankverbindung: legt den Schlüssel für den Anbieter an und holt jeden Tag die Umsätze.
# Aufruf:
#   bank.sh schluessel [Datenordner]  ohne sudo, einmalig. Vorhandenes bleibt unverändert
#   bank.sh abrufen                   ruft der Zeitplan auf, von Hand: systemctl start steuerarchiv-bank
set -euo pipefail
umask 077

STAND=${STATE_DIRECTORY:-/var/lib/steuerarchiv}
# Zeitpunkt des letzten vollständigen Abrufs in Sekunden seit 1970, für eine Überwachung.
STEMPEL=$STAND/bank-ok
# Art und Beginn der laufenden Störung. Daneben „.gemeldet“, damit jede nur einmal hinausgeht.
STOERUNG=$STAND/bank-stoerung
# Ende der Zustimmung, an das schon erinnert wurde.
ERINNERT=$STAND/bank-erinnert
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

# Eine beendete Zustimmung zählt sofort, anderes gibt sich oft von selbst und zählt erst am dritten Tag.
merke_stoerung() {
    local art=$1 satz=$2 frist=$3 bisher='' seit=''
    [ ! -s "$STOERUNG" ] || read -r bisher seit < "$STOERUNG"
    if [ "$bisher" != "$art" ]; then
        seit=$EPOCHSECONDS
        rm -f "$STOERUNG.gemeldet"
        echo "$art $seit" > "$STOERUNG"
    fi
    if [ -e "$STOERUNG.gemeldet" ] || (( EPOCHSECONDS - seit < frist )); then return; fi
    # Scheitert die Meldung, folgt am nächsten Tag ein neuer Versuch.
    if melde "$satz"; then touch "$STOERUNG.gemeldet"; fi
}

erinnere() {
    local bis=$1 adresse=$2
    if (( bis - EPOCHSECONDS > 14 * 86400 )) || [ "$(cat "$ERINNERT" 2>/dev/null)" = "$bis" ]; then return; fi
    if melde "Die Zustimmung zur Bankverbindung des Dokumentenarchivs läuft am $(date -d "@$bis" +%d.%m.%Y) ab. Bitte erneuere sie hier: $adresse"; then
        echo "$bis" > "$ERINNERT"
    fi
}

abrufen() {
    local container ausgabe='' kennung bis verbinden adresse=''
    mkdir -p "$STAND"
    container=$(docker ps -q --filter label=com.docker.compose.project=steuerarchiv --filter label=com.docker.compose.service=bank)
    if [ -n "$container" ]; then
        # Die Adresse der Seite, für die Meldungen.
        adresse=$(docker exec "$container" printenv BANK_URL)/ || adresse=''
        # Bei einer Störung endet der Befehl mit Fehler und nennt ihre Kennung.
        ausgabe=$(timeout 100m docker exec "$container" python /app/bank.py abrufen 2>/dev/null) || true
    fi
    read -r kennung bis verbinden <<< "$ausgabe" || true
    [[ "$kennung $bis" =~ ^[A-Z0-9_]+\ [0-9]+$ ]] || { kennung=ABRUF_GESCHEITERT bis=''; }
    [ "${verbinden:--}" = - ] || echo "Zuletzt ist das Verbinden gescheitert: $verbinden"
    # Ohne Verbindung gibt es nichts zu überwachen.
    [ "$bis" != 0 ] || rm -f "$STEMPEL"
    case "$kennung" in
        OK)
            rm -f "$STOERUNG" "$STOERUNG.gemeldet"
            echo "$EPOCHSECONDS" > "$STEMPEL.neu"
            # Lesbar auch für eine Überwachung ohne root-Rechte.
            chmod 644 "$STEMPEL.neu"
            mv "$STEMPEL.neu" "$STEMPEL"
            erinnere "$bis" "$adresse"
            echo "Umsätze abgerufen." ;;
        NICHT_VERBUNDEN)
            rm -f "$STOERUNG" "$STOERUNG.gemeldet"
            echo "Es ist keine Bank verbunden." ;;
        EXPIRED_SESSION|CLOSED_SESSION|REVOKED_SESSION|SESSION_DOES_NOT_EXIST)
            merke_stoerung beendet "Die Zustimmung zur Bankverbindung des Dokumentenarchivs ist beendet, neue Umsätze kommen nicht mehr an. Bitte erneuere sie hier: $adresse" 0
            fehler "Die Zustimmung ist beendet ($kennung)" ;;
        *)
            # Zwei Tage, abzüglich der Streuung des Zeitplans.
            merke_stoerung gestoert "Die Bankverbindung des Dokumentenarchivs ist seit mehreren Tagen gestört ($kennung).${adresse:+ Den Stand zeigt $adresse}" $((2 * 86400 - 7200))
            # Auch gestört läuft die Zustimmung ab.
            [ "${bis:-0}" = 0 ] || erinnere "$bis" "$adresse"
            fehler "Abruf gestört: $kennung" ;;
    esac
}

case "${1:-}" in
    schluessel|abrufen) "$@" ;;
    *) fehler "Aufruf: bank.sh schluessel [Datenordner] oder bank.sh abrufen" ;;
esac
