#!/usr/bin/env bash
# Gemeinsamer Teil der Probeläufe, wird eingebunden: stellt einen Mac nach, der sein Archiv über ssh erreicht.
# Aufruf: stelle_mac_nach <leerer Ordner>, danach auf_dem_mac <Befehl> …
# Sperre: „docker“ und „ssh“ sind immer Ersatzprogramme. Sie brechen ab, außer beides ist ausdrücklich vorgegeben:
#   MAC_CONTAINER  der eine Wegwerf-Container aus helfer.sh, in den eingelesen werden darf
#   MAC_DOCKER     das Programm, das den Aufruf dann ausführt
stelle_mac_nach() {
    export NACHGESTELLT=$1
    MAC=$NACHGESTELLT/mac
    mkdir -p "$NACHGESTELLT/bin" "$NACHGESTELLT/server" "$MAC"
    : > "$NACHGESTELLT/ausgelagert"; : > "$NACHGESTELLT/gelesen"; : > "$NACHGESTELLT/befehle"
    cat > "$NACHGESTELLT/bin/docker" <<'ENDE'
#!/bin/bash
sperre() { echo "SPERRE: $*" >&2; exit 97; }
[ -n "${MAC_CONTAINER:-}" ] && [ -n "${MAC_DOCKER:-}" ] || sperre "kein Wegwerf-Container vorgegeben"
[[ "$MAC_CONTAINER" =~ ^archivtest[0-9]+-webserver-1$ ]] || sperre "$MAC_CONTAINER ist kein Wegwerf-Container"
# Nachsehen, ob es einen Container gibt, ist auch für andere erfundene Namen erlaubt.
[[ "$*" =~ ^inspect\ .*\ archivtest[0-9]+-[a-z0-9-]+$ ]] || [ "$1 $2 $3" = "exec -i $MAC_CONTAINER" ] || sperre "nicht erlaubt: docker $1 $2 $3"
exec "$MAC_DOCKER" "$@"
ENDE
    cat > "$NACHGESTELLT/bin/ssh" <<'ENDE'
#!/bin/bash
while [ "$1" = -o ]; do shift 2; done
[ "$1" = archivserver ] || { echo "SPERRE: unbekanntes Ziel $1" >&2; exit 97; }
[ "$(command -v docker)" = "$NACHGESTELLT/bin/docker" ] || { echo "SPERRE: der Ersatz für docker fehlt" >&2; exit 97; }
[ ! -e "$NACHGESTELLT/getrennt" ] || exit 255
echo "$2" >> "$NACHGESTELLT/befehle"
HOME=$NACHGESTELLT/server exec bash -c "$2"
ENDE
    printf '#!/bin/sh\necho Darwin\n' > "$NACHGESTELLT/bin/uname"
    # Eine Datei gilt als ausgelagert, solange ihr Pfad in „ausgelagert“ steht. Lesen lädt sie.
    # Gibt es „offline“ oder steht sie in „haengt“, hängt das Laden; steht sie in „defekt“, scheitert es sofort.
    cat > "$NACHGESTELLT/bin/stat" <<'ENDE'
#!/bin/bash
[ "$1 $2" = "-f %z %m %f" ] || { echo "stat: unbekannter Aufruf $*" >&2; exit 1; }
kennzeichen=64
! grep -qxF -- "$3" "$NACHGESTELLT/ausgelagert" || kennzeichen=1073741920
echo "$(/usr/bin/stat -c '%s %Y' "$3") $kennzeichen"
ENDE
    cat > "$NACHGESTELLT/bin/cat" <<'ENDE'
#!/bin/bash
for datei; do
    echo "$datei" >> "$NACHGESTELLT/gelesen"
    if grep -qxF -- "$datei" "$NACHGESTELLT/ausgelagert"; then
        [ ! -e "$NACHGESTELLT/offline" ] || exec sleep 60
        ! grep -qsxF -- "$datei" "$NACHGESTELLT/haengt" || exec sleep 60
        ! grep -qsxF -- "$datei" "$NACHGESTELLT/defekt" || exit 1
        grep -vxF -- "$datei" "$NACHGESTELLT/ausgelagert" > "$NACHGESTELLT/rest"
        mv "$NACHGESTELLT/rest" "$NACHGESTELLT/ausgelagert"
    fi
done
exec /usr/bin/cat "$@"
ENDE
    chmod +x "$NACHGESTELLT"/bin/*
}
auf_dem_mac() {
    local programm
    for programm in docker ssh uname stat cat; do
        [ -x "$NACHGESTELLT/bin/$programm" ] || { echo "SPERRE: der Ersatz für $programm fehlt" >&2; return 97; }
    done
    HOME=$MAC PATH=$NACHGESTELLT/bin:$PATH UEBERNAHME_WARTEZEIT=2 UEBERNAHME_RUHEZEIT=${RUHEZEIT:-0} "$@"
}
