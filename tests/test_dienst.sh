#!/usr/bin/env bash
# Spielt Laufwerk und Startdienst durch, in drei unabhängigen Teilen, je Wegwerf-Rechner einer:
#   test_dienst.sh anlegen   Ablehnungen, Abbruch, Start als Dienst, Anhalten, Notfall-Passwort
#   test_dienst.sh ausfall   zweiter Rechner fehlt und kommt wieder
#   test_dienst.sh docker    Docker startet neu, stürzt ab, hält an, startet
# Verändert den Rechner (systemd, /etc, /srv/archiv) und läuft deshalb nur auf einem
# Wegwerf-Rechner. Braucht sudo, Docker, clevis, clevis-luks und tang.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${ARCHIV_WEGWERFRECHNER:-}" = ja ] || { echo "Nur auf einem Wegwerf-Rechner, dann mit ARCHIV_WEGWERFRECHNER=ja" >&2; exit 1; }
TEIL=${1:-}
case "$TEIL" in anlegen|ausfall|docker) ;; *) echo "Aufruf: test_dienst.sh anlegen|ausfall|docker" >&2; exit 1 ;; esac

TANG=http://127.0.0.1:8799
ADRESSE=http://127.0.0.1:8000
DATEN=/srv/archiv
PASSWORT="Nur ein Test 1234"
ARBEIT=$(mktemp -d)
gut() { echo "ok   $*"; }
schlecht() { echo "FEHLT $*" >&2; sudo journalctl -u steuerarchiv --no-pager | tail -40 >&2; exit 1; }
# Wartet bis zu $1 Sekunden, bis der restliche Befehl gelingt.
warte() { local ende=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $ende ] || return 1; sleep 2; done; }
laeuft() { curl -fsS -o /dev/null "$ADRESSE/accounts/login/" 2>/dev/null; }
aktiv() { systemctl is-active --quiet steuerarchiv; }
zu() { ! mountpoint -q "$DATEN" && [ ! -e /dev/mapper/archiv ]; }
container() { docker ps -q --filter label=com.docker.compose.project=steuerarchiv; }
ist_da() { [ -n "$(container)" ]; }
unberuehrt() { sudo cmp -s -n 16777216 "$GERAET" /dev/zero; }
leere() { sudo dd if=/dev/zero of="$GERAET" bs=16M count=1 conv=fsync status=none; }
anlegen() { printf '%s\n' ja "${2:-$PASSWORT}" "${3:-$PASSWORT}" | sudo scripts/laufwerk-anlegen.sh "$GERAET" "$TANG" "$1"; }
# Erwartet, dass das Anlegen mit genau diesem Grund scheitert.
lehnt_ab() {
    local grund=$1 ausgabe; shift
    if ausgabe=$(anlegen "$@" 2>&1); then schlecht "wird abgelehnt: $grund"; fi
    grep -q "$grund" <<< "$ausgabe" || schlecht "erwartet war: $grund, gemeldet wurde: $ausgabe"
}

# --- Schlüsseldienst und leeres Laufwerk nachstellen ---
printf '[Socket]\nListenStream=\nListenStream=127.0.0.1:8799\n' > "$ARBEIT/socket"
sudo install -D -m 644 "$ARBEIT/socket" /etc/systemd/system/tangd.socket.d/probe.conf
sudo systemctl daemon-reload
sudo systemctl restart tangd.socket
ABDRUCK=$(tang-show-keys 8799)
truncate -s 3G "$ARBEIT/laufwerk"
GERAET=$(sudo losetup --find --show "$ARBEIT/laufwerk")

pruefe_ablehnungen() {
    lehnt_ab "Fingerabdruck passt nicht" "${ABDRUCK:0:-3}xyz"
    lehnt_ab "zu kurz" "$ABDRUCK" kurz kurz
    lehnt_ab "verschieden" "$ABDRUCK" "$PASSWORT" "$PASSWORT vertippt"
    unberuehrt || schlecht "abgelehnte Aufrufe verändern das Laufwerk nicht"
    sudo mkfs.ext4 -q "$GERAET"
    lehnt_ab "ist nicht leer" "$ABDRUCK"
    [ "$(sudo blkid -p -o value -s TYPE "$GERAET")" = ext4 ] || schlecht "benutztes Laufwerk bleibt unverändert"
    leere
    echo "Daten ohne Kennung" | sudo dd of="$GERAET" bs=1M seek=3 conv=fsync status=none
    lehnt_ab "unbekanntem Format" "$ABDRUCK"
    leere
    # Jemand benutzt das Laufwerk, während das Skript auf die Eingabe wartet.
    local ausgabe
    if ausgabe=$({ sleep 15; sudo mkfs.ext4 -q "$GERAET"; printf '%s\n' ja "$PASSWORT" "$PASSWORT"; } |
        sudo scripts/laufwerk-anlegen.sh "$GERAET" "$TANG" "$ABDRUCK" 2>&1); then schlecht "zwischendurch benutztes Laufwerk wird abgelehnt"; fi
    # MODEL steht in der Übersicht vor der Rückfrage: Die erste Prüfung war also bestanden.
    if ! grep -q MODEL <<< "$ausgabe" || ! grep -q "ist nicht leer" <<< "$ausgabe"; then schlecht "zweite Prüfung nach der Eingabe, gemeldet wurde: $ausgabe"; fi
    [ "$(sudo blkid -p -o value -s TYPE "$GERAET")" = ext4 ] || schlecht "zwischendurch benutztes Laufwerk bleibt unverändert"
    leere
    gut "falscher Fingerabdruck, schwaches Passwort und benutztes Laufwerk werden abgelehnt, ohne etwas zu verändern"

    # sudo sucht hier zuerst: Das Anlegen scheitert, nachdem das Laufwerk schon verschlüsselt und offen ist.
    printf '#!/bin/sh\nexit 1\n' > "$ARBEIT/mkfs"
    sudo install -m 755 "$ARBEIT/mkfs" /usr/local/sbin/mkfs.ext4
    lehnt_ab "ist wieder leer" "$ABDRUCK"
    sudo rm /usr/local/sbin/mkfs.ext4
    if ! zu || ! unberuehrt || [ -e /etc/steuerarchiv/laufwerk.conf ]; then schlecht "Abbruch hinterlässt keine Reste"; fi
    gut "bricht das Anlegen ab, ist das Laufwerk wieder leer"
}

pruefe_anlegen() {
    sudo systemctl stop steuerarchiv
    zu || schlecht "nach dem Anhalten ist das Laufwerk zu"
    [ -z "$(container)" ] || schlecht "nach dem Anhalten läuft kein Container"
    if sudo touch "$DATEN/probe" 2>/dev/null; then schlecht "ohne Laufwerk kann auch root nichts schreiben"; fi
    gut "Anhalten schließt das Laufwerk zu, in den leeren Ordner kann niemand schreiben"

    sudo mount -t tmpfs fremd "$DATEN"
    if sudo systemctl start steuerarchiv 2>/dev/null; then schlecht "ein fremdes Laufwerk fällt auf"; fi
    sudo systemctl stop steuerarchiv
    [ "$(findmnt -n -o SOURCE --mountpoint "$DATEN")" = fremd ] || schlecht "ein fremdes Laufwerk bleibt eingehängt"
    sudo umount "$DATEN"
    gut "auf einem fremden Laufwerk startet nichts, und es bleibt eingehängt"

    sudo systemctl stop tangd.socket
    # So wie in der README, das Passwort kommt hier über die Eingabe statt von der Tastatur.
    # shellcheck source=/dev/null
    printf '%s\n' "$PASSWORT" | sudo cryptsetup open "$(. /etc/steuerarchiv/laufwerk.conf; echo "$ARCHIV_LAUFWERK")" archiv || schlecht "Notfall-Passwort öffnet das Laufwerk"
    sudo systemctl start steuerarchiv || schlecht "Archiv startet nach dem Notfall-Passwort"
    laeuft || schlecht "Archiv antwortet nach dem Notfall-Passwort"
    gut "das Notfall-Passwort öffnet das Archiv ohne den zweiten Rechner"

    sudo systemctl start tangd.socket
    sudo systemctl stop steuerarchiv
    sudo systemctl start --no-block steuerarchiv
    warte 60 ist_da || schlecht "Container starten"
    if aktiv; then schlecht "der Start läuft beim Anhalten noch"; fi
    sudo systemctl stop steuerarchiv
    if ! zu || [ -n "$(container)" ]; then schlecht "Anhalten mitten im Start schließt alles zu"; fi
    sudo systemctl start steuerarchiv || schlecht "Archiv startet nach dem abgebrochenen Start"
    sed -i.gut '/^ARCHIV_URL=/d' "$DATEN/konfiguration/archiv.conf"
    if sudo systemctl restart steuerarchiv 2>/dev/null; then schlecht "fehlerhafte Konfiguration fällt auf"; fi
    if ! zu || [ -n "$(container)" ]; then schlecht "ein gescheiterter Start schließt alles zu"; fi
    gut "auch ein abgebrochener und ein gescheiterter Start hinterlassen kein offenes Laufwerk"
}

pruefe_ausfall() {
    echo erfunden > "$DATEN/arbeit/merkzettel"
    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho "$1" >> %s/meldungen\n' "$ARBEIT" > "$ARBEIT/melden"
    sudo install -m 755 "$ARBEIT/melden" /etc/steuerarchiv/melden
    { cat /etc/steuerarchiv/laufwerk.conf; echo ARCHIV_MELDEFRIST=15; } > "$ARBEIT/laufwerk.conf"
    sudo install -m 644 "$ARBEIT/laufwerk.conf" /etc/steuerarchiv/laufwerk.conf
    # Dichter hintereinander als im Betrieb, damit die Probe nicht minutenlang wartet.
    printf '[Service]\nRestartSec=10\n' > "$ARBEIT/takt"
    sudo install -D -m 644 "$ARBEIT/takt" /etc/systemd/system/steuerarchiv.service.d/probe.conf
    sudo systemctl daemon-reload
    sudo systemctl stop steuerarchiv tangd.socket
    sudo systemctl start --no-block steuerarchiv
    sleep 60
    if aktiv || ! zu || [ -n "$(container)" ]; then schlecht "ohne zweiten Rechner bleibt das Archiv zu"; fi
    [ -z "$(sudo ls -A "$DATEN")" ] || schlecht "ohne zweiten Rechner wird nichts geschrieben"
    [ "$(sudo journalctl -u steuerarchiv | grep -c 'nicht aufschließen')" -ge 4 ] || schlecht "es wird mehrmals versucht"
    [ "$(sudo cat "$ARBEIT/meldungen" | wc -l)" = 1 ] || schlecht "genau eine Meldung trotz mehrerer Versuche"
    gut "ohne zweiten Rechner bleibt das Archiv zu, schreibt nichts und meldet sich genau einmal"
    sudo systemctl start tangd.socket
    warte 240 aktiv || schlecht "Archiv startet von selbst, sobald der zweite Rechner wieder da ist"
    laeuft || schlecht "Archiv antwortet nach dem Warten"
    [ "$(cat "$DATEN/arbeit/merkzettel")" = erfunden ] || schlecht "Daten sind noch da"
    gut "sobald der zweite Rechner wieder da ist, startet das Archiv von selbst"
}

# Etwa bei einem Update von Docker.
pruefe_docker() {
    sudo systemctl restart docker
    warte 240 aktiv || schlecht "Archiv kommt nach einem Docker-Neustart wieder"
    laeuft || schlecht "Archiv antwortet nach einem Docker-Neustart"

    # Absturz: Docker darf beim Neustart nicht auf das Archiv warten, sonst stehen alle Container des Servers.
    sudo systemctl kill -s KILL docker
    sleep 1
    warte 45 systemctl is-active --quiet docker || schlecht "Docker ist nach einem Absturz sofort wieder da"
    warte 240 aktiv || schlecht "Archiv kommt nach einem Absturz von Docker wieder"
    warte 60 laeuft || schlecht "Archiv antwortet nach einem Absturz von Docker"
    gut "stürzt Docker ab, hält das Archiv den Neustart nicht auf und kommt selbst wieder"

    sudo systemctl stop docker.socket docker
    zu || schlecht "hält Docker an, ist das Laufwerk zu"
    sudo systemctl start docker
    warte 240 aktiv || schlecht "Archiv startet mit Docker, wie beim Serverstart"
    gut "das Archiv folgt Docker beim Neustart, beim Anhalten und beim Start"
}

if [ "$TEIL" = anlegen ]; then pruefe_ablehnungen; fi
anlegen "$ABDRUCK" >/dev/null || schlecht "leeres Laufwerk wird angelegt"
scripts/einrichten.sh "$DATEN" >/dev/null || schlecht "Einrichtung erkennt das verschlüsselte Laufwerk"
sudo scripts/dienst.sh einrichten || schlecht "Startdienst wird eingerichtet"
laeuft || schlecht "Archiv antwortet"
sudo scripts/dienst.sh einrichten >/dev/null || schlecht "zweites Einrichten im laufenden Betrieb"
gut "Laufwerk ist angelegt, das Archiv startet als Dienst"
"pruefe_$TEIL"
echo "Alle Prüfungen bestanden."
