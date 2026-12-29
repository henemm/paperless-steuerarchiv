#!/usr/bin/env bash
# Verschlüsselt ein leeres Laufwerk (LUKS) und hängt es ein. Danach gehen zwei Wege hinein:
# ein zweiter Rechner mit dem Schlüsseldienst Tang, von selbst nach jedem Neustart, und ein
# Notfall-Passwort. Einmalig, mit sudo.
# Aufruf: laufwerk-anlegen.sh <Gerät> <Tang-Adresse> <Fingerabdruck> [<Einhängepunkt>]
#   Den Fingerabdruck zeigt „tang-show-keys <Port>“ auf dem zweiten Rechner.
set -euo pipefail
umask 077

fehler() { echo "LAUFWERK: $*" >&2; exit 1; }
KONF=/etc/steuerarchiv/laufwerk.conf
# So groß ist der Kopf, den LUKS an den Anfang des Laufwerks schreibt: 16 MiB.
KOPF=16777216
[ $# = 3 ] || [ $# = 4 ] || fehler "Aufruf: laufwerk-anlegen.sh <Gerät> <Tang-Adresse> <Fingerabdruck> [<Einhängepunkt>]"
GERAET=$1 DATEN=${4:-/srv/archiv}
[ "$(id -u)" = 0 ] || fehler "Bitte mit sudo aufrufen"
BESITZER=${SUDO_USER:-root}
[ "$BESITZER" != root ] || fehler "Bitte mit sudo als der Benutzer aufrufen, dem die Dokumente gehören sollen"

# --- Erst alles prüfen: Bis zur Rückfrage wird nichts verändert ---
for befehl in clevis clevis-luks-bind cryptsetup jq mkfs.ext4 chattr cmp; do
    command -v "$befehl" >/dev/null || fehler "$befehl fehlt. Unter Debian und Ubuntu: apt install clevis clevis-luks"
done
# Zwei Aufrufe gleichzeitig dürfen sich nicht gegenseitig das Laufwerk leeren.
exec 9> /run/steuerarchiv-anlegen.lock
flock -n 9 || fehler "Das Anlegen läuft schon in einem anderen Fenster"
pruefe_leer() {
    local signatur teile
    [ ! -e "$KONF" ] || fehler "Es gibt schon ein Archivlaufwerk, siehe $KONF"
    [ ! -e /dev/mapper/archiv ] || fehler "/dev/mapper/archiv ist schon vergeben"
    [ -b "$GERAET" ] || fehler "$GERAET ist kein Laufwerk"
    signatur=$(wipefs --no-act "$GERAET") || fehler "$GERAET lässt sich nicht lesen"
    teile=$(lsblk -n -o NAME "$GERAET" | wc -l)
    if [ "$teile" != 1 ] || [ -n "$signatur" ]; then
        fehler "$GERAET ist nicht leer. Dieses Skript überschreibt nur leere Laufwerke"
    fi
    # Verschlüsselte oder rohe Daten haben keine Kennung, stehen aber nicht auf null.
    cmp -s -n "$KOPF" "$GERAET" /dev/zero || fehler "Auf $GERAET stehen Daten in unbekanntem Format.
Braucht sie sicher niemand mehr, leert dieser Befehl den Anfang: sudo dd if=/dev/zero of=$GERAET bs=$KOPF count=1"
    if mountpoint -q "$DATEN" || [ -n "$(ls -A "$DATEN" 2>/dev/null)" ]; then fehler "$DATEN ist nicht leer"; fi
}
[[ "$DATEN" =~ ^/[A-Za-z0-9/._-]+$ ]] || fehler "Im Einhängepunkt sind nur Buchstaben ohne Umlaute, Ziffern und / . _ - erlaubt"
pruefe_leer

# Einmal hin und zurück: Der Fingerabdruck stimmt, und der zweite Rechner hilft wirklich beim Aufschließen.
TANG=$(jq -n -c --arg url "$2" --arg thp "$3" '{url: $url, thp: $thp}')
probe=$(printf probe | timeout 60 clevis encrypt tang "$TANG" | timeout 60 clevis decrypt) || probe=
[ "$probe" = probe ] || fehler "Der Schlüsseldienst antwortet nicht oder der Fingerabdruck passt nicht: $2"

lsblk -o NAME,SIZE,MODEL "$GERAET"
read -r -p "Dieses Laufwerk wird verschlüsselt, alles darauf geht verloren. Weiter mit ja: " antwort
[ "$antwort" = ja ] || fehler "Abgebrochen, nichts verändert"
echo "Notfall-Passwort: mindestens 16 Zeichen, ohne Umlaute (an einer Notfallkonsole schwer zu tippen)."
echo "Jetzt im Passwortmanager ablegen. Ohne dieses Passwort und ohne den zweiten Rechner sind die Daten verloren."
IFS= read -r -s -p "Notfall-Passwort: " passwort; echo
IFS= read -r -s -p "Noch einmal: " nochmal; echo
[ "$passwort" = "$nochmal" ] || fehler "Die Eingaben sind verschieden, nichts verändert"
[ "${#passwort}" -ge 16 ] || fehler "Das Passwort ist zu kurz, nichts verändert"
if LC_ALL=C grep -q '[^ -~]' <<< "$passwort"; then fehler "Das Passwort enthält Umlaute oder andere Sonderzeichen, nichts verändert"; fi
# Während der Eingabe kann jemand das Laufwerk benutzt haben.
pruefe_leer

# Gesperrt ist der leere Ordner unter dem Laufwerk: Ohne Laufwerk kann auch root nichts hineinschreiben.
mkdir -p "$DATEN"
chattr +i "$DATEN" || fehler "$DATEN lässt sich nicht gegen Schreiben sperren, das Laufwerk ist unverändert"

# Bricht das Anlegen ab, ist das Laufwerk danach wieder leer und ein neuer Aufruf möglich.
# shellcheck disable=SC2317
zuruecknehmen() {
    trap - EXIT
    set +e
    rm -f "$KONF"
    if mountpoint -q "$DATEN"; then umount "$DATEN"; fi
    if [ -e /dev/mapper/archiv ]; then cryptsetup close archiv; fi
    if [ ! -e /dev/mapper/archiv ] && dd if=/dev/zero of="$GERAET" bs="$KOPF" count=1 conv=fsync status=none; then
        fehler "Anlegen gescheitert. $GERAET ist wieder leer, bitte noch einmal aufrufen"
    fi
    fehler "Anlegen gescheitert, und $GERAET ließ sich nicht wieder leeren"
}
trap zuruecknehmen EXIT

# --- Anlegen. printf ist in der Shell eingebaut, das Passwort erscheint in keiner Prozessliste ---
printf %s "$passwort" | cryptsetup luksFormat --batch-mode --type luks2 --key-file - "$GERAET"
printf '%s\n' "$passwort" | clevis luks bind -d "$GERAET" -k - tang "$TANG"
printf %s "$passwort" | cryptsetup open --test-passphrase --key-file - "$GERAET"
timeout 60 clevis luks unlock -d "$GERAET" -n archiv
mkfs.ext4 -q -m 0 /dev/mapper/archiv

mount -o nodev,nosuid /dev/mapper/archiv "$DATEN"
chown "$BESITZER:" "$DATEN"
chmod 700 "$DATEN"

install -d -m 755 "$(dirname "$KONF")"
printf 'ARCHIV_LAUFWERK=/dev/disk/by-uuid/%s\nARCHIV_DATEN=%s\n' "$(cryptsetup luksUUID "$GERAET")" "$DATEN" > "$KONF"
chmod 644 "$KONF"
trap - EXIT
echo "Bereit: $DATEN ist verschlüsselt und eingehängt. Weiter ohne sudo mit: scripts/einrichten.sh $DATEN"
