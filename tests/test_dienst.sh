#!/usr/bin/env bash
# Spielt Laufwerk und Startdienst durch, in unabhängigen Teilen, je Wegwerf-Rechner einer:
#   test_dienst.sh anlegen   Ablehnungen, Abbruch, Start als Dienst, Anhalten, Notfall-Passwort
#   test_dienst.sh ausfall   zweiter Rechner fehlt und kommt wieder, Umwandlung von Tabellen fehlt
#   test_dienst.sh docker    Docker startet neu, stürzt ab, hält an, startet
#   test_dienst.sh netz      Container erreichen weder den Server noch andere Geräte, Verbindung für Claude, Vermittler und Bankverbindung an und aus
#   test_dienst.sh sicherung nächtliche Sicherung als Dienst, Rückspielprobe mit root-Rechten
#   test_dienst.sh umzug     Archiv aus der Sicherung auf einem neuen Laufwerk
#   test_dienst.sh geteilt   ein anderer Dienst öffnet das Laufwerk, das Archiv benutzt nur seinen Bereich darauf
# Verändert den Rechner (systemd, /etc, /srv/archiv) und läuft deshalb nur auf einem
# Wegwerf-Rechner. Braucht sudo, Docker, clevis, clevis-luks und tang,
# für die letzten drei Teile auch restic, für den letzten lvm2.
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${ARCHIV_WEGWERFRECHNER:-}" = ja ] || { echo "Nur auf einem Wegwerf-Rechner, dann mit ARCHIV_WEGWERFRECHNER=ja" >&2; exit 1; }
TEIL=${1:-}
case "$TEIL" in anlegen|ausfall|docker|netz|sicherung|umzug|geteilt) ;; *) echo "Aufruf: test_dienst.sh anlegen|ausfall|docker|netz|sicherung|umzug|geteilt" >&2; exit 1 ;; esac

TANG=http://127.0.0.1:8799
ADRESSE=http://127.0.0.1:8000
DATEN=/srv/archiv
PASSWORT="Nur ein Test 1234"
ARBEIT=$(mktemp -d)
gut() { echo "ok   $*"; }
schlecht() {
    echo "FEHLT $*" >&2
    sudo journalctl -u "steuerarchiv*" --no-pager | tail -40 >&2
    [ "$TEIL" != docker ] || sudo journalctl -u docker --no-pager | tail -40 >&2
    exit 1
}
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

pruefe_sperre() {
    local vorher ausgabe
    fassung() { sudo cat /usr/local/lib/steuerarchiv/{compose.yaml,dienst.sh,sperre/apps.py} | sha256sum; container; }
    vorher=$(fassung)
    sed -i.gut 's/^VERSION = .*/VERSION = "0.0.0"/' sperre/apps.py
    if ausgabe=$(sudo scripts/dienst.sh einrichten 2>&1); then schlecht "eine Sperre für eine andere Version wird abgelehnt"; fi
    mv sperre/apps.py.gut sperre/apps.py
    grep -q "nichts geändert" <<< "$ausgabe" || schlecht "Meldung zur falschen Sperre ($ausgabe)"
    if [ "$(fassung)" != "$vorher" ] || ! laeuft; then schlecht "nach der Ablehnung läuft das Archiv unverändert weiter"; fi

    # Ein vergessenes Gleichheitszeichen macht die ganze Datei unlesbar.
    echo "ARCHIV_CLAUDE_KONTO 4711" >> "$DATEN/konfiguration/archiv.conf"
    if ausgabe=$(sudo scripts/dienst.sh einrichten 2>&1); then schlecht "eine unlesbare Konfiguration wird abgelehnt"; fi
    sed -i '$d' "$DATEN/konfiguration/archiv.conf"
    grep -q "nichts geändert" <<< "$ausgabe" || schlecht "Meldung zur unlesbaren Konfiguration ($ausgabe)"
    if [ "$(fassung)" != "$vorher" ] || ! laeuft; then schlecht "mit unlesbarer Konfiguration läuft das Archiv unverändert weiter"; fi

    # So kommt ein älteres Archiv an: ohne den Ordner für die Zuordnungsliste der Steuerfächer.
    rmdir "$DATEN/konfiguration/steuerfach"
    echo "# geändert" >> sperre/apps.py
    sudo scripts/dienst.sh einrichten >/dev/null || schlecht "Einrichten mit geänderter Sperre"
    docker exec "$(docker ps -q --filter label=com.docker.compose.project=steuerarchiv --filter label=com.docker.compose.service=webserver)" \
        tail -n 1 /usr/src/paperless/src/steuerarchiv_sperre/apps.py | grep -q "# geändert" || schlecht "eine geänderte Sperre gilt nach dem Einrichten"
    [ "$(container | sort)" != "$(tail -n +2 <<< "$vorher" | sort)" ] || schlecht "mit geänderter Sperre startet Paperless neu"
    sed -i '$d' sperre/apps.py
    [ "$(stat -c '%u %a' "$DATEN/konfiguration/steuerfach")" = "$(stat -c %u "$DATEN/konfiguration") 700" ] || schlecht "der fehlende Ordner für die Zuordnungsliste entsteht beim Start"
    gut "eine unpassende Sperre und eine unlesbare Konfiguration werden abgelehnt, ohne das laufende Archiv anzuhalten, eine geänderte gilt sofort"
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

    # Ohne ihren Container, sonst liefe die bisherige Umwandlung einfach weiter.
    local ausgabe
    umwandlung() { docker ps -q --filter label=com.docker.compose.project=steuerarchiv --filter label=com.docker.compose.service=tika; }
    docker rm -f "$(umwandlung)" >/dev/null
    sed -i.gut "s|\(image: docker.io/apache/tika:.*@sha256:\).*|\1$(printf '0%.0s' {1..64})|" compose.yaml
    if cmp -s compose.yaml compose.yaml.gut; then schlecht "die Probe trägt ein fehlendes Abbild ein"; fi
    if ausgabe=$(sudo scripts/dienst.sh einrichten 2>&1); then schlecht "eine fehlende Umwandlung fällt beim Einrichten auf"; fi
    grep -q "Umwandlung von Tabellen startet nicht" <<< "$ausgabe" || schlecht "Meldung zur fehlenden Umwandlung ($ausgabe)"
    if ! aktiv || ! laeuft; then schlecht "ohne die Umwandlung läuft das Archiv trotzdem"; fi
    [ -z "$(umwandlung)" ] || schlecht "in der Probe fehlt die Umwandlung wirklich"
    mv compose.yaml.gut compose.yaml
    sudo scripts/dienst.sh einrichten >/dev/null || schlecht "Einrichten, sobald das Abbild wieder da ist"
    [ -n "$(umwandlung)" ] || schlecht "danach läuft die Umwandlung"
    gut "lässt sich die Umwandlung von Tabellen nicht laden, meldet das Einrichten es, und das Archiv läuft trotzdem"
}

webserver() { docker ps -aq --filter label=com.docker.compose.project=steuerarchiv --filter label=com.docker.compose.service=webserver; }
# Hauptprozess von Paperless. Angehalten (STOP) beendet er sich nicht.
paperless() { docker inspect -f '{{.State.Pid}}' "$(webserver)"; }
# Steht Paperless 45 Sekunden, wie für einen langen Beleg, bricht der Befehl es dann nicht ab?
# Das ist länger als die Frist in compose.yaml.
wartet_auf_beleg() {
    local id pid seit
    id=$(webserver)
    pid=$(paperless)
    seit=$(date +%s)
    sudo kill -STOP "$pid"
    { sleep 45; sudo kill -CONT "$pid"; } &
    "$@"
    wait
    [ "$(docker events --since "$seit" --until "$(($(date +%s) + 1))" --filter "container=$id" --filter event=die --format '{{.Actor.Attributes.exitCode}}')" = 0 ]
}

# Etwa bei einem Update von Docker.
pruefe_docker() {
    local seit
    sudo systemctl restart docker
    warte 240 aktiv || schlecht "Archiv kommt nach einem Docker-Neustart wieder"
    laeuft || schlecht "Archiv antwortet nach einem Docker-Neustart"

    # Absturz: Docker darf beim Neustart nicht auf das Archiv warten, sonst stehen alle Container des Servers.
    # Bearbeitet Paperless gerade etwas, endet es womöglich nie von selbst, weil die Datenbank vor ihm weg ist.
    sudo kill -STOP "$(paperless)"
    seit=$SECONDS
    sudo systemctl kill -s KILL docker
    sleep 1
    warte 45 systemctl is-active --quiet docker || schlecht "Docker ist nach einem Absturz sofort wieder da"
    echo "     Docker war nach $((SECONDS - seit)) Sekunden wieder da"
    warte 240 aktiv || schlecht "Archiv kommt nach einem Absturz von Docker wieder"
    warte 60 laeuft || schlecht "Archiv antwortet nach einem Absturz von Docker"
    gut "stürzt Docker ab, hält das Archiv den Neustart nicht auf und kommt selbst wieder"

    wartet_auf_beleg sudo systemctl stop steuerarchiv || schlecht "geordnetes Anhalten wartet auf einen Beleg, der gerade gelesen wird"
    sudo systemctl start steuerarchiv
    gut "geordnetes Anhalten bricht einen Beleg nicht ab, der gerade gelesen wird"

    # Eine geänderte Sperre legt Paperless neu an, wie eine neue Version.
    echo "# geändert" | sudo tee -a /usr/local/lib/steuerarchiv/sperre/apps.py >/dev/null
    wartet_auf_beleg sudo systemctl reload steuerarchiv || schlecht "eine neue Version wartet auf einen Beleg, der gerade gelesen wird"
    gut "eine neue Version bricht einen Beleg nicht ab, der gerade gelesen wird"

    sudo systemctl stop docker.socket docker
    zu || schlecht "hält Docker an, ist das Laufwerk zu"
    sudo systemctl start docker
    warte 240 aktiv || schlecht "Archiv startet mit Docker, wie beim Serverstart"
    gut "das Archiv folgt Docker beim Neustart, beim Anhalten und beim Start"
}

# Schaltet die Verbindung für Claude ein, zuerst unvollständig.
verbinde_claude() {
    local g=$DATEN/geheimnisse konto ausgabe
    sudo scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"
    sudo scripts/konten.sh einrichten >/dev/null || schlecht "Konten einrichten"
    for konto in lesen pflegen; do sudo scripts/konten.sh schluessel "$konto" "$g/archiv-$konto" >/dev/null || schlecht "Schlüssel für $konto"; done
    sed -i -e "s|^ARCHIV_CLAUDE_URL=.*|ARCHIV_CLAUDE_URL=https://archiv.example/mein-archiv|" \
        -e "s|^ARCHIV_CLAUDE_KONTO=.*|ARCHIV_CLAUDE_KONTO=4711|" -e "s|^ARCHIV_CLAUDE_APP=.*|ARCHIV_CLAUDE_APP=Iv1.probe|" "$DATEN/konfiguration/archiv.conf"
    # Erwartete Meldung, Grund
    scheitert_allein() {
        if ausgabe=$(sudo scripts/dienst.sh einrichten 2>&1); then schlecht "$2 fällt beim Einrichten auf"; fi
        grep -q "$1" <<< "$ausgabe" || schlecht "Meldung: $2 ($ausgabe)"
        if ! aktiv || ! laeuft; then schlecht "$2: das Archiv läuft trotzdem"; fi
    }
    sed -i.gut '$a RUN false' claude/Dockerfile
    echo "# neuer Stand" >> compose.yaml
    scheitert_allein "lässt sich nicht bauen" "ein gescheiterter Bau"
    tail -n 1 /usr/local/lib/steuerarchiv/compose.yaml | grep -q "neuer Stand" || schlecht "das Archiv wird auch bei gescheitertem Bau aufgefrischt"
    mv claude/Dockerfile.gut claude/Dockerfile
    sed -i '$d' compose.yaml
    scheitert_allein "Verbindung für Claude startet nicht" "ein fehlendes Geheimnis"
    (umask 077; echo github-geheimnis > "$g/github")
    sed -i "s|^ARCHIV_CLAUDE_PORT=.*|ARCHIV_CLAUDE_PORT=80O1|" "$DATEN/konfiguration/archiv.conf"
    scheitert_allein "Verbindung mit Claude lässt sich nicht bauen" "ein vertippter Port"
    sed -i "s|^ARCHIV_CLAUDE_PORT=.*|ARCHIV_CLAUDE_PORT=8001|" "$DATEN/konfiguration/archiv.conf"
    gut "startet die Verbindung für Claude nicht, meldet das Einrichten es, und das Archiv läuft weiter"

    sudo scripts/dienst.sh einrichten >/dev/null || schlecht "Einrichten mit der Verbindung für Claude"
    verbunden || schlecht "die Anmeldung antwortet und verlangt einen Nachweis"
    gut "die Verbindung für Claude startet mit dem Dienst"
}

# Schaltet den Vermittler zu Claude ein, zuerst ohne seinen Schlüssel. Der hier ist erfunden, Claude wird nicht gefragt.
schalte_vermittler_ein() {
    sed -i "s|^ARCHIV_KI_MODELL=.*|ARCHIV_KI_MODELL=sonnet|" "$DATEN/konfiguration/archiv.conf"
    scheitert_allein "Vermittler zu Claude startet nicht" "ein fehlender Schlüssel"
    verbunden || schlecht "ohne den Vermittler läuft die Verbindung für Claude trotzdem"
    (umask 077; echo schluessel-der-probe > "$DATEN/geheimnisse/ki")
    sed -i.gut '$a RUN false' vermittler/Dockerfile
    scheitert_allein "Vermittler zu Claude lässt sich nicht bauen" "ein gescheiterter Bau des Vermittlers"
    mv vermittler/Dockerfile.gut vermittler/Dockerfile
    sudo scripts/dienst.sh einrichten >/dev/null || schlecht "Einrichten mit dem Vermittler"
    vermittelt || schlecht "Paperless erreicht den Vermittler"
    [ "$(ki_schalter)" = true ] || schlecht "mit einem Modell fragt Paperless Claude"
    gut "der Vermittler startet mit dem Dienst, ohne ihn laufen das Archiv und die Verbindung für Claude weiter"
}

# Schaltet die Bankverbindung ein, zuerst ohne ihren Schlüssel. Mit einer Bank wird nichts verbunden.
schalte_bank_ein() {
    local ausgabe
    if systemctl is-enabled --quiet steuerarchiv-bank.timer; then schlecht "ohne Adresse ist der tägliche Abruf aus"; fi
    sed -i -e "s|^ARCHIV_BANK_URL=.*|ARCHIV_BANK_URL=https://bank.example|" -e "s|^ARCHIV_BANK_APP=.*|ARCHIV_BANK_APP=11111111-2222-3333-4444-555555555555|" \
        -e "s|^ARCHIV_BANK_NAME=.*|ARCHIV_BANK_NAME=Musterbank|" "$DATEN/konfiguration/archiv.conf"
    scheitert_allein "Bankverbindung startet nicht" "ein fehlender Schlüssel der Bankverbindung"
    vermittelt || schlecht "ohne die Bankverbindung läuft der Vermittler trotzdem"
    scripts/bank.sh schluessel "$DATEN" >/dev/null || schlecht "Schlüssel der Bankverbindung anlegen"
    sed -i.gut '$a RUN false' bank/Dockerfile
    scheitert_allein "Bankverbindung lässt sich nicht bauen" "ein gescheiterter Bau der Bankverbindung"
    mv bank/Dockerfile.gut bank/Dockerfile
    sudo scripts/dienst.sh einrichten >/dev/null || schlecht "Einrichten mit der Bankverbindung"
    bank_antwortet || schlecht "die Seite zur Bankverbindung antwortet"
    systemctl is-active --quiet steuerarchiv-bank.timer || schlecht "der tägliche Abruf ist eingeplant"
    sudo systemctl start steuerarchiv-bank.service || schlecht "der tägliche Abruf läuft auch ohne verbundene Bank durch"
    sudo journalctl -u steuerarchiv-bank.service --no-pager | grep -q "keine Bank verbunden" || schlecht "der Abruf fragt den Container"
    [ ! -e /var/lib/steuerarchiv/bank-ok ] || schlecht "ohne verbundene Bank gibt es keinen Stempel"
    # Als wäre eine Bank verbunden, aber noch ohne Umsätze: Die eingerichtete Fassung findet alles, was sie zum Eintragen braucht.
    echo 1 | sudo tee /var/lib/steuerarchiv/bank-ok >/dev/null
    ausgabe=$(sudo /usr/local/lib/steuerarchiv/bank.sh eintragen 2>&1) || schlecht "das Eintragen läuft nach dem Einrichten durch: $ausgabe"
    [ "$ausgabe" = "Keine neue Zahlung." ] || schlecht "ohne Umsätze wird nichts eingetragen: $ausgabe"
    sudo rm /var/lib/steuerarchiv/bank-ok
    gut "die Bankverbindung startet mit dem Dienst und ruft täglich ab, ohne sie läuft alles andere weiter"
}
bank_antwortet() { curl -fsS --max-time 10 -H 'Host: bank.example' http://127.0.0.1:8002/ | grep -q "Mit der Bank verbinden"; }

# 404 kommt vom Vermittler selbst: Er antwortet, ohne Claude zu fragen.
vermittelt() { [ "$(docker exec "$(webserver)" curl -s -o /dev/null -w '%{http_code}' --max-time 10 -X POST -d '{}' http://vermittler:8000/probe)" = 404 ]; }

ki_schalter() { docker exec "$(webserver)" printenv PAPERLESS_AI_ENABLED; }

verbunden() { [ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Host: archiv.example' http://127.0.0.1:8001/mein-archiv/lesen/mcp)" = 401 ]; }

trenne_claude() {
    sed -i -e "s|^ARCHIV_BANK_URL=.*|ARCHIV_BANK_URL=|" -e "s|^ARCHIV_BANK_PORT=.*|ARCHIV_BANK_PORT=80O2|" "$DATEN/konfiguration/archiv.conf"
    echo 1 | sudo tee /var/lib/steuerarchiv/bank-ok /var/lib/steuerarchiv/bank-stoerung.gemeldet >/dev/null
    sudo scripts/dienst.sh einrichten >/dev/null || schlecht "Einrichten ohne die Bankverbindung"
    [ -z "$(sudo find /var/lib/steuerarchiv -name 'bank-*')" ] || schlecht "abgeschaltet bleibt für eine Überwachung nichts liegen"
    [ -z "$(dienst bank)" ] || schlecht "ohne Adresse verschwindet die Bankverbindung"
    if systemctl is-enabled --quiet steuerarchiv-bank.timer || systemctl is-active --quiet steuerarchiv-bank.timer; then schlecht "ohne Adresse ist der tägliche Abruf wieder aus"; fi
    vermittelt || schlecht "ohne die Bankverbindung bleibt der Vermittler"
    sed -i "s|^ARCHIV_KI_MODELL=.*|ARCHIV_KI_MODELL=|" "$DATEN/konfiguration/archiv.conf"
    sudo scripts/dienst.sh einrichten >/dev/null || schlecht "Einrichten ohne den Vermittler"
    [ -z "$(dienst vermittler)" ] || schlecht "ohne Modell verschwindet der Vermittler"
    [ "$(ki_schalter)" = false ] || schlecht "ohne Modell fragt Paperless niemanden"
    verbunden || schlecht "ohne den Vermittler bleibt die Verbindung für Claude"
    # Abgeschaltet stört auch ein unbrauchbarer Port nicht.
    sed -i -e "s|^ARCHIV_CLAUDE_URL=.*|ARCHIV_CLAUDE_URL=|" -e "s|^ARCHIV_CLAUDE_PORT=.*|ARCHIV_CLAUDE_PORT=80O1|" "$DATEN/konfiguration/archiv.conf"
    sudo scripts/dienst.sh einrichten >/dev/null || schlecht "Einrichten ohne die Verbindung für Claude"
    laeuft || schlecht "das Archiv läuft nach dem Abschalten weiter"
    [ "$(docker ps -a --filter label=com.docker.compose.project=steuerarchiv --format '{{.Label "com.docker.compose.service"}}' | sort | xargs)" = "broker db gotenberg tika webserver" ] ||
        schlecht "nach dem Abschalten gibt es nur noch die Container des Archivs"
    gut "ohne Modell verschwindet der Vermittler, ohne Adresse die Verbindung für Claude und die zur Bank, das Archiv läuft weiter"
}

# Ein Webserver auf allen Adressen des Rechners und ein nachgestelltes anderes Gerät, das zählt, was ankommt.
# Eine Verbindung dorthin wäre das falsche Maß: Docker verwirft schon die Antworten, hinaus käme trotzdem alles.
pruefe_netz() {
    local intern beginn ziel paar wer aussen
    mkdir "$ARBEIT/seite"
    sudo ip netns add geraet
    sudo ip link add zum-geraet type veth peer name eth0 netns geraet
    sudo ip addr add 10.99.0.1/24 dev zum-geraet
    sudo ip link set zum-geraet up
    sudo ip -n geraet addr add 10.99.0.2/24 dev eth0
    sudo ip -n geraet link set eth0 up
    # Auch Tailscale und die übrigen Bereiche eigener Netze, jeder steht in der Sperre für sich.
    for ziel in 100.99.0 172.31.250 192.168.250; do
        sudo ip addr add "$ziel.1/24" dev zum-geraet
        sudo ip -n geraet addr add "$ziel.2/24" dev eth0
    done
    sudo ip -n geraet route add default via 10.99.0.1
    python3 -m http.server 8797 --bind 0.0.0.0 --directory "$ARBEIT/seite" >/dev/null 2>&1 &
    sudo ip netns exec geraet nft -f - <<< 'table ip post { chain an { type filter hook input priority 0; meta l4proto { tcp, udp } th dport { 53, 443, 8798 } counter; }; }'
    warte 20 curl -fsS -o /dev/null http://10.99.0.1:8797 2>/dev/null || schlecht "Webserver des Rechners läuft"
    verbinde_claude
    schalte_vermittler_ein
    schalte_bank_ein

    dienst() { docker ps -q --filter label=com.docker.compose.project=steuerarchiv --filter "label=com.docker.compose.service=$1"; }
    netz() { docker network inspect "steuerarchiv_$1" | jq -r '.[0].IPAM.Config[0].Subnet' | sed 's|\.[0-9]*/.*||'; }
    erreicht() { docker exec "$(dienst webserver)" curl -s -o /dev/null --max-time 4 "http://$1:8797"; }
    angekommen() { sudo ip netns exec geraet nft -j list table ip post | jq '[.. | .counter? // empty | .packets] | add'; }
    schickt() {
        local vorher
        vorher=$(angekommen)
        docker exec "$(dienst webserver)" python3 -c 'import socket; socket.socket(type=socket.SOCK_DGRAM).sendto(b"hallo", ("10.99.0.2", 8798))' || schlecht "Nachricht geht ab"
        sleep 1
        [ "$(angekommen)" -gt "$vorher" ]
    }
    # Öffnet aus einem Container eine Leitung: Container, Ziel, Port. Gelingt auch, wenn das Ziel nur ablehnt.
    leitung() {
        docker exec "$(dienst "$1")" python -c 'import socket, sys
try: socket.create_connection((sys.argv[1], int(sys.argv[2])), 4)
except ConnectionRefusedError: pass
except OSError: sys.exit(1)' "$2" "$3"
    }
    GERAETE=(10.99.0.2 100.99.0.2 172.31.250.2 192.168.250.2)
    # Container, Adresse des anderen Geräts: versucht es auch auf den Ports, die ins Internet offen sind.
    schickt_aus() {
        local vorher
        vorher=$(angekommen)
        docker exec "$(dienst "$1")" python -c 'import socket, sys
for port in 53, 8798: socket.socket(type=socket.SOCK_DGRAM).sendto(b"hallo", (sys.argv[1], port))
for port in 53, 443:
    try: socket.create_connection((sys.argv[1], port), 1)
    except OSError: pass' "$2" || schlecht "Nachrichten gehen ab ($1)"
        sleep 1
        [ "$(angekommen)" -gt "$vorher" ]
    }
    # Zeitpunkt, Container, sein Netz nach außen, die eine Adresse, die er braucht.
    begrenzt() {
        local ziel
        for ziel in $(hostname -I | tr ' ' '\n' | grep -v :) "$(netz "$3").1"; do
            if leitung "$2" "$ziel" 8797; then schlecht "$1: $2 erreicht $ziel nicht"; fi
        done
        for ziel in "${GERAETE[@]}"; do
            if schickt_aus "$2" "$ziel"; then schlecht "$1: $2 schickt nichts an $ziel"; fi
        done
        if leitung "$2" github.com 80; then schlecht "$1: $2 kommt unverschlüsselt nicht ins Internet"; fi
        leitung "$2" "$4" 443 || schlecht "$1: $2 erreicht $4"
    }
    abgeschottet() {
        local ziel
        for ziel in $(hostname -I | tr ' ' '\n' | grep -v :); do
            if erreicht "$ziel"; then schlecht "$1: Paperless erreicht $ziel nicht"; fi
        done
        if schickt; then schlecht "$1: Paperless schickt nichts an andere Geräte"; fi
        laeuft || schlecht "$1: das Archiv antwortet auf dem Server"
        begrenzt "$1" anmeldung login api.github.com
        verbunden || schlecht "$1: die Anmeldung antwortet auf dem Server"
        begrenzt "$1" vermittler ki-aussen api.anthropic.com
        vermittelt || schlecht "$1: Paperless erreicht den Vermittler"
        begrenzt "$1" bank bank-aussen api.enablebanking.com
        bank_antwortet || schlecht "$1: die Seite zur Bankverbindung antwortet auf dem Server"
    }
    abgeschottet "nach dem Start"
    # Gegenprobe: Ohne die Sperre gelingen dieselben Versuche, die Probe misst also etwas.
    sudo nft delete table inet steuerarchiv
    erreicht "$(netz zugang).1" || schlecht "Gegenprobe: ohne Sperre ist der Server erreichbar"
    schickt || schlecht "Gegenprobe: ohne Sperre kommt eine Nachricht beim anderen Gerät an"
    for paar in "anmeldung login" "vermittler ki-aussen" "bank bank-aussen"; do
        read -r wer aussen <<< "$paar"
        leitung "$wer" "$(netz "$aussen").1" 8797 || schlecht "Gegenprobe: ohne Sperre erreicht $wer den Server"
        for ziel in "${GERAETE[@]}"; do
            schickt_aus "$wer" "$ziel" || schlecht "Gegenprobe: ohne Sperre erreicht $wer $ziel"
        done
        leitung "$wer" github.com 80 || schlecht "Gegenprobe: ohne Sperre kommt $wer unverschlüsselt ins Internet"
    done
    # Das interne Netz ist auch ohne die Sperre dicht.
    intern=$(netz intern)
    if erreicht "$intern.1"; then schlecht "über das interne Netz ist der Server nicht erreichbar"; fi
    docker exec "$(dienst db)" timeout 4 bash -c '</dev/tcp/broker/6379' || schlecht "Gegenprobe: die Datenbank erreicht die Warteschlange"
    if docker exec "$(dienst db)" timeout 4 bash -c "</dev/tcp/$intern.1/8797" 2>/dev/null; then schlecht "die Datenbank erreicht den Server nicht"; fi
    if docker exec "$(dienst db)" timeout 4 bash -c "</dev/udp/10.99.0.2/8798" 2>/dev/null; then schlecht "die Datenbank hat keinen Weg zu anderen Geräten"; fi
    gut "die Container erreichen weder den Server noch andere Geräte, ohne die Sperre schon"
    gut "die Anmeldung für Claude, der Vermittler und die Bankverbindung kommen nur verschlüsselt ins Internet"

    sudo systemctl reload steuerarchiv
    abgeschottet "nach dem Auffrischen"
    sudo systemctl restart docker
    warte 240 aktiv || schlecht "Archiv kommt nach einem Docker-Neustart wieder"
    abgeschottet "nach einem Docker-Neustart"
    gut "die Sperre kommt mit jedem Start wieder und übersteht einen Docker-Neustart"
    trenne_claude

    # Neu geladen löscht nftables alle Regeln, auch die von Docker, deshalb danach ein Docker-Neustart.
    printf '#!/usr/sbin/nft -f\nflush ruleset\n' > "$ARBEIT/nftables.conf"
    sudo install -m 755 "$ARBEIT/nftables.conf" /etc/nftables.conf
    sudo systemctl start nftables
    sudo systemctl restart docker
    warte 240 aktiv || schlecht "Archiv kommt nach dem Start von nftables wieder"
    sudo nft add table inet merkmal
    sudo systemctl reload nftables
    if sudo nft list table inet merkmal >/dev/null 2>&1; then schlecht "Gegenprobe: nftables löscht beim Laden alle Regeln"; fi
    warte 60 sudo nft list table inet steuerarchiv >/dev/null 2>&1 || schlecht "die Sperre kommt nach dem Laden von nftables wieder"
    if schickt; then schlecht "nach dem Laden von nftables schickt Paperless nichts an andere Geräte"; fi
    gut "die Sperre kommt wieder, wenn nftables neu geladen wird"

    # systemd sucht hier zuerst.
    printf '#!/bin/sh\nexit 1\n' > "$ARBEIT/nft"
    sudo install -m 755 "$ARBEIT/nft" /usr/local/sbin/nft
    sudo systemctl stop steuerarchiv
    beginn=$(date +%s)
    if sudo systemctl start steuerarchiv 2>/dev/null; then schlecht "eine fehlende Sperre fällt auf"; fi
    if ! zu || [ -n "$(container)" ]; then schlecht "ohne Sperre startet nichts"; fi
    [ -z "$(docker events --since "$beginn" --until "$(date +%s)" --filter event=start --filter label=com.docker.compose.project=steuerarchiv)" ] ||
        schlecht "ohne Sperre startet auch vorübergehend kein Container"
    sudo rm /usr/local/sbin/nft
    gut "lässt sich die Sperre nicht setzen, startet nichts"
}

# Sicherungsziel, Passwort und erste Sicherung.
richte_sicherung_ein() {
    # shellcheck source=tests/ziel.sh
    . tests/ziel.sh
    mkdir "$ARBEIT/ziel"
    stelle_ziel_nach sicherungsziel 8798 "$ARBEIT/ziel" "$ARBEIT/zugang"
    sudo install -m 600 "$ARBEIT/zugang" /etc/steuerarchiv/sicherung.conf
    printf '%s\n' "$PASSWORT" "$PASSWORT" | sudo scripts/sicherung.sh einrichten || schlecht "Sicherung wird eingerichtet"
    [ $(( $(date +%s) - $(stempel) )) -lt 120 ] || schlecht "die erste Sicherung setzt den Stempel"
}
stempel() { cat /var/lib/steuerarchiv/sicherung-ok; }
neuer_stempel() { [ "$(stempel)" != "$1" ]; }
sichert() { [ "$(systemctl show -p ActiveState --value steuerarchiv-sicherung)" = activating ]; }

pruefe_sicherung() {
    local vorher
    richte_sicherung_ein
    if ! systemctl is-active --quiet steuerarchiv-sicherung.timer || ! systemctl is-enabled --quiet steuerarchiv-sicherung.timer; then schlecht "der Zeitplan läuft"; fi
    [[ "$(systemctl show -p NextElapseUSecRealtime --value steuerarchiv-sicherung.timer)" == *" 01:4"* ]] || schlecht "die nächste Sicherung ist nachts"
    if sudo journalctl -u steuerarchiv-sicherung | grep -E 'manifest|/export/'; then schlecht "das Systemprotokoll nennt keine Dateien"; fi
    gut "die Sicherung ist eingerichtet und läuft jede Nacht"

    sudo scripts/sicherung.sh probe || schlecht "Rückspielprobe mit root-Rechten"
    sudo test ! -e "$DATEN/probe" || schlecht "die Kopie ist gelöscht"
    laeuft || schlecht "das Archiv läuft nach der Probe weiter"
    gut "die Rückspielprobe besteht neben dem laufenden Archiv"

    vorher=$(stempel)
    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho "$1" >> %s/meldungen\n' "$ARBEIT" > "$ARBEIT/melden"
    sudo install -m 755 "$ARBEIT/melden" /etc/steuerarchiv/melden
    printf '[Service]\nEnvironment=ARCHIV_ZIELFRIST=10\n' > "$ARBEIT/frist"
    sudo install -D -m 644 "$ARBEIT/frist" /etc/systemd/system/steuerarchiv-sicherung.service.d/probe.conf
    printf '[Timer]\nRandomizedDelaySec=0\n' > "$ARBEIT/takt"
    sudo install -D -m 644 "$ARBEIT/takt" /etc/systemd/system/steuerarchiv-sicherung.timer.d/probe.conf
    sudo systemctl daemon-reload
    docker stop sicherungsziel >/dev/null
    if sudo systemctl start steuerarchiv-sicherung 2>/dev/null; then schlecht "ein fehlendes Ziel fällt auf"; fi
    [ "$(sudo cat "$ARBEIT/meldungen" | wc -l)" = 1 ] || schlecht "eine gescheiterte Sicherung meldet sich einmal"
    printf '[Service]\nTimeoutStartSec=3\n' > "$ARBEIT/kurz"
    sudo install -m 644 "$ARBEIT/kurz" /etc/systemd/system/steuerarchiv-sicherung.service.d/kurz.conf
    sudo systemctl daemon-reload
    if sudo systemctl start steuerarchiv-sicherung 2>/dev/null; then schlecht "eine überschrittene Frist fällt auf"; fi
    [ "$(systemctl show -p Result --value steuerarchiv-sicherung)" = timeout ] || schlecht "die Frist bricht die Sicherung ab"
    [ "$(sudo cat "$ARBEIT/meldungen" | wc -l)" = 2 ] || schlecht "eine überschrittene Frist meldet sich"
    sudo rm /etc/systemd/system/steuerarchiv-sicherung.service.d/kurz.conf
    sudo systemctl daemon-reload
    docker start sicherungsziel >/dev/null
    gut "eine gescheiterte und eine zu lange Sicherung melden sich"

    sudo systemctl start --no-block steuerarchiv-sicherung
    warte 20 sichert || schlecht "Sicherung läuft an"
    sudo systemctl stop steuerarchiv
    if ! zu || sichert || systemctl is-active --quiet steuerarchiv-sicherung.timer; then schlecht "Anhalten beendet auch die Sicherung und schließt das Laufwerk zu"; fi
    if sudo systemctl start steuerarchiv-sicherung 2>/dev/null; then schlecht "ohne laufendes Archiv wird nicht gesichert"; fi
    [ "$(sudo cat "$ARBEIT/meldungen" | wc -l)" = 2 ] || schlecht "geordnetes Anhalten ist kein Fehlschlag"
    zu || schlecht "die Sicherung schließt das Laufwerk nicht selbst auf"
    if neuer_stempel "$vorher"; then schlecht "kein Stempel ohne vollständige Sicherung"; fi
    gut "hält das Archiv an, bricht die Sicherung ab und hält das Laufwerk nicht offen"

    # Der Server war über die Uhrzeit der Sicherung hinweg aus.
    sudo touch -d '2 days ago' /var/lib/systemd/timers/stamp-steuerarchiv-sicherung.timer
    sudo systemctl start steuerarchiv || schlecht "Archiv startet wieder"
    warte 120 neuer_stempel "$vorher" || schlecht "eine verpasste Sicherung wird nachgeholt"
    gut "eine verpasste Sicherung wird nachgeholt, sobald das Archiv wieder läuft"
}

pruefe_umzug() {
    local vorher
    # Ein Schlagwort dient als Merkmal des alten Archivs.
    datenbank() { docker exec -i "$(docker ps -q --filter label=com.docker.compose.project=steuerarchiv --filter label=com.docker.compose.service=db)" psql -At -U paperless paperless "$@"; }
    datenbank -c "insert into documents_tag (name, color, is_inbox_tag, match, matching_algorithm, is_insensitive) values ('Umzug', '#a6cee3', false, '', 1, true)" >/dev/null
    vorher=$(sudo cat "$DATEN/geheimnisse/datenbank" | sha256sum)
    richte_sicherung_ein
    sudo systemctl stop steuerarchiv
    sudo rm /etc/steuerarchiv/laufwerk.conf
    leere
    anlegen "$ABDRUCK" >/dev/null || schlecht "neues Laufwerk wird angelegt"
    printf '%s\n' "$PASSWORT" "$PASSWORT" | sudo scripts/sicherung.sh zurueckspielen || schlecht "Sicherung kommt auf das neue Laufwerk"
    sudo scripts/dienst.sh einrichten || schlecht "Startdienst nimmt das zurückgespielte Archiv"
    laeuft || schlecht "zurückgespieltes Archiv antwortet"
    [ "$(datenbank -c "select count(*) from documents_tag where name = 'Umzug'")" = 1 ] || schlecht "der Inhalt ist zurück"
    [ "$vorher" = "$(sudo cat "$DATEN/geheimnisse/datenbank" | sha256sum)" ] || schlecht "die Geheimnisse sind zurück"
    gut "auf einem neuen Laufwerk läuft das Archiv aus der Sicherung weiter"
}

# --- Geteiltes Laufwerk: Der Dienst „fremd“ öffnet es, darauf liegen die Bereiche „archiv“ und „nachbar“ ---
# Es heißt wie das eigene Laufwerk des Archivs: So fiele auf, wenn das Archiv es zuschlösse.
BEREICH=/dev/mapper/probe-archiv NACHBAR=/dev/mapper/probe-nachbar
offen() { [ -e /dev/mapper/archiv ] && [ -e "$BEREICH" ]; }
# Seit $1 (Sekunden seit 1970) ist beim Anhalten kein Befehl gescheitert, auch kein vergebliches Zuschließen.
sauber_angehalten() { sudo journalctl --sync; ! sudo journalctl -u steuerarchiv --since "@$1" | grep "Control process exited"; }
ausgehaengt() { ! mountpoint -q "$DATEN" && [ -z "$(container)" ] && [ -z "$(sudo ls -A "$DATEN")" ]; }
# Gerät, öffnet das Archiv selbst (ja oder nein), weitere Zeile
stelle_ein() {
    printf '%s\n' "ARCHIV_LAUFWERK=$GERAET" "ARCHIV_DATEN=$DATEN" "ARCHIV_GERAET=$1" "ARCHIV_OEFFNET_SELBST=$2" "${3:-}" > "$ARBEIT/laufwerk.conf"
    sudo install -D -m 644 "$ARBEIT/laufwerk.conf" /etc/steuerarchiv/laufwerk.conf
}
haenge_bereich_ein() { sudo mount -o nodev,nosuid "$BEREICH" "$DATEN"; sudo chown "$(id -un):" "$DATEN"; }

# Der Nachbar hält eine Datei in seinem Bereich offen und schreibt jede Sekunde hinein.
starte_nachbar() {
    sudo mkdir -p /srv/nachbar
    sudo mount "$NACHBAR" /srv/nachbar
    # shellcheck disable=SC2016
    sudo systemd-run --quiet --unit nachbar sh -c 'cd /srv/nachbar; while sleep 1; do date +%s%N >&3; done 3>> takt'
}
halte_nachbar_an() { sudo systemctl stop nachbar; sudo umount /srv/nachbar; }
nachbar_arbeitet() {
    local vorher
    vorher=$(sudo cat /srv/nachbar/takt | wc -l)
    sleep 3
    [ "$(sudo cat /srv/nachbar/takt | wc -l)" -gt "$vorher" ]
}

# Unverschlüsselt, aber mit der Einstellungsdatei eines Archivs.
KLAR=/dev/mapper/klar
lege_unverschluesselt_an() {
    local datei=$ARBEIT/klar geraet
    truncate -s 100M "$datei"
    mkdir -p "$ARBEIT/inhalt/konfiguration"
    echo ARCHIV_PORT=8000 > "$ARBEIT/inhalt/konfiguration/archiv.conf"
    mkfs.ext4 -q -F -d "$ARBEIT/inhalt" "$datei"
    geraet=$(sudo losetup --find --show "$datei")
    sudo dmsetup create klar --table "0 $(sudo blockdev --getsz "$geraet") linear $geraet 0"
}

teile_laufwerk() {
    printf %s "$PASSWORT" | sudo cryptsetup luksFormat --batch-mode --type luks2 --key-file - "$GERAET"
    printf '%s\n' "$PASSWORT" | sudo clevis luks bind -d "$GERAET" -k - tang "{\"url\":\"$TANG\",\"thp\":\"$ABDRUCK\"}"
    printf %s "$PASSWORT" | sudo cryptsetup open --key-file - "$GERAET" archiv
    sudo vgcreate -q probe /dev/mapper/archiv
    sudo lvcreate -q -y -L 2500M -n archiv probe
    sudo lvcreate -q -y -L 200M -n nachbar probe
    sudo mkfs.ext4 -q -m 0 "$BEREICH"
    sudo mkfs.ext4 -q "$NACHBAR"
    printf '%s\n' '[Unit]' StartLimitIntervalSec=0 '[Service]' Type=oneshot RemainAfterExit=yes Restart=on-failure RestartSec=10 \
        "ExecStart=/bin/sh -c '[ -e /dev/mapper/archiv ] || timeout 20 clevis luks unlock -d $GERAET -n archiv; vgchange -q -ay probe'" \
        "ExecStop=/bin/sh -c 'vgchange -q -an probe && cryptsetup close archiv'" > "$ARBEIT/fremd.service"
    sudo install -m 644 "$ARBEIT/fremd.service" /etc/systemd/system/fremd.service
    # So wie in der README.
    printf '[Unit]\nWants=fremd.service\nAfter=fremd.service\n' > "$ARBEIT/reihenfolge"
    sudo install -D -m 644 "$ARBEIT/reihenfolge" /etc/systemd/system/steuerarchiv.service.d/laufwerk.conf
    sudo systemctl daemon-reload
    sudo systemctl start fremd
    sudo mkdir -p "$DATEN"
    sudo chattr +i "$DATEN"
    haenge_bereich_ein
    stelle_ein "$BEREICH" nein
}

pruefe_geteilt() {
    local ausgabe vorher beginn summe
    lege_unverschluesselt_an
    [ "$(findmnt -n -v -o SOURCE --mountpoint "$DATEN")" = "$BEREICH" ] || schlecht "das Archiv liegt in seinem Bereich"
    starte_nachbar
    # Für jeden neuen Start müsste sonst der zweite Rechner helfen.
    sudo systemctl stop tangd.socket
    beginn=$(date +%s)
    sudo systemctl stop steuerarchiv || schlecht "Anhalten neben einem benutzten Nachbarbereich"
    sauber_angehalten "$beginn" || schlecht "beim Anhalten versucht das Archiv nicht, das Laufwerk zuzuschließen"
    if ! ausgehaengt || ! offen; then schlecht "Anhalten hängt nur den eigenen Bereich aus"; fi
    if sudo touch "$DATEN/probe" 2>/dev/null; then schlecht "ohne den Bereich kann auch root nichts schreiben"; fi
    nachbar_arbeitet || schlecht "der Nachbar arbeitet weiter, während das Archiv steht"
    sudo systemctl start steuerarchiv || schlecht "Archiv startet auf dem offenen Laufwerk"
    laeuft || schlecht "Archiv antwortet auf dem offenen Laufwerk"
    gut "das Archiv hält an und startet, das Laufwerk bleibt offen und der Nachbar arbeitet weiter"

    halte_nachbar_an
    sudo lvchange -an probe/nachbar
    if ! aktiv || ! laeuft; then schlecht "hält der Nachbar an, läuft das Archiv weiter"; fi
    sudo lvchange -ay probe/nachbar
    starte_nachbar
    gut "der Nachbar hält an und startet, das Archiv läuft weiter"

    sudo systemctl stop docker.socket docker
    if mountpoint -q "$DATEN"; then schlecht "hält Docker an, ist der Bereich ausgehängt"; fi
    if ! offen || ! nachbar_arbeitet; then schlecht "hält Docker an, bleibt das Laufwerk offen"; fi
    sudo systemctl start docker
    warte 240 aktiv || schlecht "Archiv startet mit Docker"
    gut "auch wenn Docker anhält, bleibt das Laufwerk für den Nachbarn offen"

    # Grund, Gerät, öffnet selbst
    abgelehnt() {
        vorher=$(container)
        stelle_ein "$2" "$3"
        if ausgabe=$(sudo scripts/dienst.sh einrichten 2>&1); then schlecht "wird abgelehnt: $2 $3"; fi
        if ! grep -q "$1" <<< "$ausgabe" || ! grep -q "nichts geändert" <<< "$ausgabe"; then schlecht "erwartet war: $1, gemeldet wurde: $ausgabe"; fi
        if [ "$(container)" != "$vorher" ] || ! aktiv || ! laeuft; then schlecht "nach der Ablehnung läuft das Archiv unverändert weiter"; fi
    }
    abgelehnt "nicht /dev/probe/archiv" /dev/probe/archiv nein
    abgelehnt "nur ja und nein" "$BEREICH" Nein
    abgelehnt "ARCHIV_OEFFNET_SELBST=nein" "$BEREICH" ja
    abgelehnt "nicht verschlüsselt" "$KLAR" nein
    # Grund, Gerät, öffnet selbst (sonst nein)
    startet_nicht() {
        stelle_ein "$2" "${3:-nein}"
        beginn=$(date +%s)
        if sudo systemctl start steuerarchiv 2>/dev/null; then schlecht "startet nicht: $1"; fi
        sudo systemctl stop steuerarchiv
        sudo journalctl -u steuerarchiv --since "@$beginn" | grep "$1" >/dev/null || schlecht "das Protokoll nennt: $1"
        sauber_angehalten "$beginn" || schlecht "nach dem gescheiterten Start räumt das Archiv ohne Fehler auf: $1"
        if ! ausgehaengt || ! offen; then schlecht "nach dem gescheiterten Start ist nichts eingehängt, nichts geschrieben und das Laufwerk offen: $1"; fi
        [ -z "$(docker events --since "$beginn" --until "$(date +%s)" --filter event=start --filter label=com.docker.compose.project=steuerarchiv)" ] ||
            schlecht "auch vorübergehend startet kein Container: $1"
    }
    stelle_ein /dev/probe/archiv nein
    beginn=$(date +%s)
    sudo systemctl stop steuerarchiv
    sudo journalctl -u steuerarchiv --since "@$beginn" | grep "bleibt eingehängt" >/dev/null || schlecht "das Protokoll nennt den Bereich, der eingehängt bleibt"
    [ -z "$(container)" ] || schlecht "Anhalten gelingt auch mit falscher Schreibweise"
    if mountpoint -q "$DATEN"; then sudo umount "$DATEN"; fi
    startet_nicht "nicht /dev/probe/archiv" /dev/probe/archiv
    startet_nicht "/dev/mapper/probe-fehlt gibt es noch nicht" /dev/mapper/probe-fehlt
    startet_nicht "nur zusammen mit ARCHIV_OEFFNET_SELBST=nein" "$BEREICH" ja
    startet_nicht "nicht verschlüsselt" "$KLAR"
    startet_nicht "liegt kein Archiv" "$NACHBAR"
    nachbar_arbeitet || schlecht "der Nachbar übersteht die Verwechslung"
    halte_nachbar_an
    summe=$(sudo sha256sum "$NACHBAR")
    startet_nicht "liegt kein Archiv" "$NACHBAR"
    [ "$(sudo sha256sum "$NACHBAR")" = "$summe" ] || schlecht "im fremden Bereich ändert sich kein Byte"
    sudo mount "$BEREICH" /srv/nachbar
    startet_nicht "beschädigt oder wird gerade benutzt" "$BEREICH"
    sudo umount /srv/nachbar
    # Ohne geöffnete Bereiche hält nichts das Laufwerk fest: Ein Zuschließen gelänge.
    sudo vgchange -q -an probe
    stelle_ein /dev/mapper/archiv nein
    if sudo systemctl start steuerarchiv 2>/dev/null; then schlecht "startet nicht mit dem ganzen Laufwerk als Bereich"; fi
    sudo systemctl stop steuerarchiv
    [ -e /dev/mapper/archiv ] || schlecht "auch ein gerade unbenutztes Laufwerk schließt das Archiv nicht zu"
    sudo vgchange -q -ay probe
    gut "ein falsches, fremdes oder fehlendes Gerät wird mit Grund abgelehnt, und nichts startet mit leerer Datenbank"

    # shellcheck disable=SC2016
    printf '#!/bin/sh\necho "$1" >> %s/meldungen\n' "$ARBEIT" > "$ARBEIT/melden"
    sudo install -m 755 "$ARBEIT/melden" /etc/steuerarchiv/melden
    printf '[Service]\nRestartSec=10\n' > "$ARBEIT/takt"
    sudo install -D -m 644 "$ARBEIT/takt" /etc/systemd/system/steuerarchiv.service.d/probe.conf
    sudo systemctl daemon-reload
    stelle_ein "$BEREICH" nein ARCHIV_MELDEFRIST=15
    sudo systemctl stop fremd
    if [ -e /dev/mapper/archiv ]; then schlecht "der andere Dienst kann das Laufwerk schließen, wenn das Archiv steht"; fi
    beginn=$(date +%s)
    sudo systemctl start --no-block steuerarchiv
    sleep 60
    if aktiv || ! ausgehaengt; then schlecht "vor dem Öffnen startet nichts, und nichts wird geschrieben"; fi
    [ "$(sudo journalctl -u steuerarchiv --since "@$beginn" | grep -c 'gibt es noch nicht')" -ge 3 ] || schlecht "es wird mehrmals versucht"
    [ "$(sudo cat "$ARBEIT/meldungen" | wc -l)" = 1 ] || schlecht "genau eine Meldung trotz mehrerer Versuche"
    sudo systemctl start tangd.socket
    warte 240 aktiv || schlecht "Archiv startet von selbst, sobald das Laufwerk offen ist"
    laeuft || schlecht "Archiv antwortet nach dem Warten"
    gut "ist das Laufwerk erst später offen, startet das Archiv von selbst und meldet sich vorher genau einmal"

    sudo systemctl stop steuerarchiv fremd tangd.socket
    # So wie in der README, das Passwort kommt hier über die Eingabe statt von der Tastatur.
    printf '%s\n' "$PASSWORT" | sudo cryptsetup open "$GERAET" archiv || schlecht "Notfall-Passwort öffnet das Laufwerk"
    sudo vgchange -q -ay probe
    sudo systemctl start steuerarchiv || schlecht "Archiv startet nach dem Notfall-Passwort"
    laeuft || schlecht "Archiv antwortet nach dem Notfall-Passwort"
    gut "das Notfall-Passwort öffnet auch das geteilte Laufwerk"

    pruefe_geteilte_sicherung
}

pruefe_geteilte_sicherung() {
    local vorher ausgabe
    richte_sicherung_ein
    vorher=$(sudo cat "$DATEN/geheimnisse/datenbank" | sha256sum)
    sudo systemctl stop steuerarchiv
    sudo mkfs.ext4 -q -F -m 0 "$BEREICH"
    # Grund
    holt_nicht() {
        if ausgabe=$(printf '%s\n' "$PASSWORT" "$PASSWORT" | sudo scripts/sicherung.sh zurueckspielen 2>&1); then schlecht "Zurückspielen scheitert: $1"; fi
        grep -q "$1" <<< "$ausgabe" || schlecht "erwartet war: $1, gemeldet wurde: $ausgabe"
    }
    holt_nicht "nicht eingehängt"
    [ -z "$(sudo ls -A "$DATEN")" ] || schlecht "ohne den Bereich holt das Zurückspielen nichts"
    sudo mount "$NACHBAR" "$DATEN"
    holt_nicht "nicht eingehängt"
    sudo umount "$DATEN"
    sudo mount "$KLAR" "$DATEN"
    stelle_ein "$KLAR" nein
    holt_nicht "nicht verschlüsselt"
    sudo umount "$DATEN"
    haenge_bereich_ein
    stelle_ein /dev/probe/archiv nein
    holt_nicht "nicht /dev/probe/archiv"
    stelle_ein "$BEREICH" nein
    printf '%s\n' "$PASSWORT" "$PASSWORT" | sudo scripts/sicherung.sh zurueckspielen || schlecht "Sicherung kommt in den leeren Bereich"
    sudo scripts/dienst.sh einrichten || schlecht "Startdienst nimmt das zurückgespielte Archiv"
    laeuft || schlecht "zurückgespieltes Archiv antwortet"
    [ "$vorher" = "$(sudo cat "$DATEN/geheimnisse/datenbank" | sha256sum)" ] || schlecht "die Geheimnisse sind zurück"
    gut "Sichern und Zurückspielen benutzen nur den Bereich des Archivs"
}

if [ "$TEIL" = anlegen ]; then pruefe_ablehnungen; fi
if [ "$TEIL" = geteilt ]; then teile_laufwerk; else anlegen "$ABDRUCK" >/dev/null || schlecht "leeres Laufwerk wird angelegt"; fi
scripts/einrichten.sh "$DATEN" >/dev/null || schlecht "Einrichtung erkennt das verschlüsselte Laufwerk"
sudo scripts/dienst.sh einrichten || schlecht "Startdienst wird eingerichtet"
laeuft || schlecht "Archiv antwortet"
sudo scripts/dienst.sh einrichten >/dev/null || schlecht "zweites Einrichten im laufenden Betrieb"
gut "Laufwerk ist angelegt, das Archiv startet als Dienst"
if [ "$TEIL" = anlegen ]; then pruefe_sperre; fi
"pruefe_$TEIL"
echo "Alle Prüfungen bestanden."
