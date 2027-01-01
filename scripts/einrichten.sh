#!/usr/bin/env bash
# Bereitet den Datenordner vor: Unterordner, Konfiguration und zufällige interne Geheimnisse.
# Vorhandenes bleibt unverändert, ein zweiter Aufruf schadet nicht.
# Aufruf: einrichten.sh [--ohne-laufwerk] <Datenordner>
#   --ohne-laufwerk  nur zum Ausprobieren mit erfundenen Belegen: prüft nicht,
#                    ob der Ordner auf einem verschlüsselten Laufwerk liegt
set -euo pipefail
umask 077

fehler() { echo "EINRICHTUNG: $*" >&2; exit 1; }
[ "$(id -u)" != 0 ] || fehler "Bitte ohne sudo aufrufen, als Benutzer, dem die Dokumente gehören sollen"

pruefen=ja
if [ "${1:-}" = --ohne-laufwerk ]; then pruefen=nein; shift; fi
if [ $# != 1 ] || [ ! -d "$1" ]; then fehler "Aufruf: einrichten.sh [--ohne-laufwerk] <vorhandener Datenordner>"; fi
DATEN=$(cd "$1" && pwd -P)
[[ "$DATEN" =~ ^[A-Za-z0-9/._-]+$ ]] || fehler "Im Pfad sind nur Buchstaben ohne Umlaute, Ziffern und / . _ - erlaubt"
WURZEL=$(cd "$(dirname "$0")/.." && pwd -P)
[[ "$DATEN/" != "$WURZEL"/* ]] || fehler "Der Datenordner muss außerhalb des Repos liegen"

if [ "$pruefen" = ja ]; then
    mountpoint -q "$DATEN" || fehler "$DATEN ist kein eingehängtes Laufwerk"
    # -v lässt den Zusatz [/unterordner] weg, den lsblk nicht versteht.
    quelle=$(findmnt -n -v -o SOURCE --mountpoint "$DATEN")
    lsblk -n -s -o TYPE "$quelle" | grep -x crypt >/dev/null || fehler "$DATEN liegt nicht auf einem verschlüsselten Laufwerk"
fi

ORDNER=(anmeldung arbeit bank daten datenbank dokumente eingang export geheimnisse konfiguration konfiguration/steuerfach lesekopie verbrauch warteschlange)
KONF=$DATEN/konfiguration/archiv.conf

# --- Erst alles prüfen, dann schreiben ---
[ -w "$DATEN" ] || fehler "In $DATEN darf $(id -un) nicht schreiben. Einmalig: sudo chown $(id -un): $DATEN"
for ordner in "${ORDNER[@]}"; do
    [ ! -L "$DATEN/$ordner" ] || fehler "$DATEN/$ordner ist ein Verweis und könnte vom Laufwerk herunterführen"
done
# Eine kopierte Konfiguration zeigt noch auf das Original und würde dort hineinschreiben.
if [ -s "$KONF" ] && ! grep -qxF "ARCHIV_DATEN=$DATEN" "$KONF"; then
    fehler "$KONF gehört zu einem anderen Ordner. ARCHIV_DATEN dort auf $DATEN setzen"
fi
# Ein neues Kennwort passt nicht zu einer vorhandenen Datenbank.
if [ -n "$(ls -A "$DATEN/datenbank" 2>/dev/null)" ] && [ ! -s "$DATEN/geheimnisse/datenbank" ]; then
    fehler "Es gibt eine Datenbank, aber ihr Kennwort fehlt: $DATEN/geheimnisse/datenbank"
fi

# --- Anlegen ---
for ordner in "${ORDNER[@]}"; do
    mkdir -p "$DATEN/$ordner"
done
# Wie /tmp: mehrere Benutzer im Container schreiben hinein.
chmod 1777 "$DATEN/arbeit"
# Die Datenbank läuft unter eigener Kennung und muss durch den Ordner hindurch; ihre Dateien schützt sie selbst.
chmod 711 "$DATEN/datenbank"

for name in datenbank sitzungen anmeldung intern-lesen intern-pflegen; do
    datei=$DATEN/geheimnisse/$name
    [ -s "$datei" ] || head -c 48 /dev/urandom | base64 -w0 | tr '+/' '-_' > "$datei"
done

[ -s "$KONF" ] || sed -e "s|^ARCHIV_DATEN=.*|ARCHIV_DATEN=$DATEN|" \
    -e "s|^ARCHIV_UID=.*|ARCHIV_UID=$(id -u)|" -e "s|^ARCHIV_GID=.*|ARCHIV_GID=$(id -g)|" "$WURZEL/archiv.conf.example" > "$KONF"

echo "Bereit. Konfiguration prüfen: $KONF"
if [ "$pruefen" = ja ]; then echo "Danach: sudo scripts/dienst.sh einrichten"
else echo "Danach: docker compose --env-file $KONF up -d --wait"; fi
