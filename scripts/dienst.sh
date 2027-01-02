#!/usr/bin/env bash
# Schließt das Laufwerk auf und startet das Archiv, bei jedem Neustart und nur in dieser Reihenfolge.
# Aufruf mit sudo: dienst.sh einrichten   Startdienst einrichten oder nach einer neuen Version auffrischen
#   start und stop ruft nur systemd auf; von Hand: systemctl start|stop steuerarchiv
set -euo pipefail

ZIEL=/usr/local/lib/steuerarchiv
KONF=/etc/steuerarchiv/laufwerk.conf
# Eigenes Programm des Betreibers, bekommt die Störung als Satz. Fehlt es, steht sie nur im Systemprotokoll.
MELDEN=/etc/steuerarchiv/melden
STOERUNG=/run/steuerarchiv-stoerung
# Gibt es eine dieser Dateien, läuft das Archiv, aber die Verbindung für Claude, der Vermittler zu Claude, die
# Bankverbindung oder die Umwandlung von Tabellen nicht.
OHNE_CLAUDE=/run/steuerarchiv-ohne-claude
OHNE_KI=/run/steuerarchiv-ohne-ki
OHNE_BANK=/run/steuerarchiv-ohne-bank
OHNE_TABELLEN=/run/steuerarchiv-ohne-tabellen
# So viele Sekunden darf Paperless beim geordneten Anhalten einen Beleg noch fertig lesen.
LESEFRIST=300
# Netzbrücken, über die Paperless, die Anmeldung, der Vermittler und die Bankverbindung den Server erreichen.
# Haben Vorrang vor archiv.conf, damit die Sperre immer passt.
export ARCHIV_BRUECKE=br-steuerarchiv ARCHIV_BRUECKE_LOGIN=br-archiv-login ARCHIV_BRUECKE_KI=br-archiv-ki
export ARCHIV_BRUECKE_BANK=br-archiv-bank
# compose.yaml allein kennt die Container für Claude nicht und soll sie nicht als Reste melden.
export COMPOSE_IGNORE_ORPHANS=true

fehler() { echo "ARCHIV: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || fehler "Bitte mit sudo aufrufen"
[ -r "$KONF" ] || fehler "$KONF fehlt, zuerst scripts/laufwerk-anlegen.sh"
# shellcheck source=/dev/null
. "$KONF"
# Hat Vorrang vor dem Wert in archiv.conf: Die Daten landen immer auf diesem Laufwerk.
export ARCHIV_DATEN
# Teilt sich das Archiv das Laufwerk mit anderen Diensten, öffnet es einer von ihnen (ARCHIV_OEFFNET_SELBST=nein).
# Das Archiv benutzt dann nur seinen Bereich (ARCHIV_GERAET) und schließt das Laufwerk nie zu.
OFFEN=${ARCHIV_GERAET:-/dev/mapper/archiv}
SELBST=${ARCHIV_OEFFNET_SELBST:-ja}

# Gibt aus, was an diesen beiden Einstellungen falsch ist. Beim Anhalten zählt es nicht, das soll immer gelingen.
falsch_eingestellt() {
    case "$SELBST" in
        ja) [ -z "${ARCHIV_GERAET:-}" ] || echo "ARCHIV_GERAET gilt in $KONF nur zusammen mit ARCHIV_OEFFNET_SELBST=nein" ;;
        # So nennt findmnt das Gerät, nur damit lässt es sich später vergleichen.
        nein)
            if ! [[ "$OFFEN" =~ ^/dev/mapper/[A-Za-z0-9+_.-]+$ ]]; then
                echo "ARCHIV_GERAET in $KONF muss /dev/mapper/<Name> heißen, bei LVM /dev/mapper/<Gruppe>-<Bereich>, nicht $OFFEN"
            elif [ -e "$OFFEN" ] && ! lsblk -n -s -o TYPE "$OFFEN" | grep -x crypt >/dev/null; then
                echo "$OFFEN ist nicht verschlüsselt"
            fi ;;
        *) echo "ARCHIV_OEFFNET_SELBST kennt in $KONF nur ja und nein, nicht $SELBST" ;;
    esac
}

# systemd versucht es jede Minute neu. Dauert die Störung an, geht genau eine Meldung hinaus.
scheitert() {
    local seit
    read -r seit < "$STOERUNG"
    if [ -x "$MELDEN" ] && [ ! -e "$STOERUNG.gemeldet" ] && (( EPOCHSECONDS - seit >= ${ARCHIV_MELDEFRIST:-900} )); then
        if timeout 60 "$MELDEN" "Das Dokumentenarchiv startet nicht: $*"; then touch "$STOERUNG.gemeldet"; fi
    fi
    fehler "$*"
}

haenge_ein() {
    [ -z "$(ls -A "$ARCHIV_DATEN")" ] || scheitert "Unter $ARCHIV_DATEN liegen Dateien, obwohl das Laufwerk fehlt"
    chattr +i "$ARCHIV_DATEN" || scheitert "$ARCHIV_DATEN lässt sich nicht gegen Schreiben sperren"
    # Schon offen ist es, wenn jemand das Notfall-Passwort eingegeben hat.
    if [ ! -e "$OFFEN" ]; then
        [ "$SELBST" = ja ] || scheitert "$OFFEN gibt es noch nicht. Der Dienst, der das Laufwerk öffnet, ist nicht so weit, oder der Name ist falsch"
        timeout 60 clevis luks unlock -d "$ARCHIV_LAUFWERK" -n archiv ||
            scheitert "Das Laufwerk lässt sich nicht aufschließen. Ist der zweite Rechner erreichbar?"
    fi
    # Ein verwechselter Bereich gehört womöglich einem anderen Dienst: erst nur lesen, ohne einzuhängen.
    if [ "$SELBST" != ja ] && ! debugfs -c -R "stat /konfiguration/archiv.conf" "$OFFEN" 2>/dev/null | grep '^Inode' >/dev/null; then
        scheitert "Auf $OFFEN liegt kein Archiv, oder das Dateisystem ist unlesbar"
    fi
    # 1 heißt: kleine Fehler behoben.
    e2fsck -p "$OFFEN" || [ $? = 1 ] || scheitert "Das Dateisystem ist beschädigt oder wird gerade benutzt"
    mount -o nodev,nosuid "$OFFEN" "$ARCHIV_DATEN" || scheitert "Das Laufwerk lässt sich nicht einhängen"
}

unser_laufwerk() { [ "$(findmnt -n -v -o SOURCE --mountpoint "$ARCHIV_DATEN")" = "$OFFEN" ]; }

# Paperless darf nur antworten, aber keine Verbindung aufbauen: weder zum Server (input) noch zu
# anderen Geräten (forward). Die Anmeldung für Claude, der Vermittler und die Bankverbindung dürfen zusätzlich verschlüsselt
# ins Internet und dort Namen nachschlagen, aber nicht ins eigene Netz. Eigene Tabelle, damit Docker und ufw sie nicht anfassen; ersetzt in einem Zug.
sperre() {
    local aussen="\"$ARCHIV_BRUECKE_LOGIN\", \"$ARCHIV_BRUECKE_KI\", \"$ARCHIV_BRUECKE_BANK\""
    nft -f - <<EOF
table inet steuerarchiv
delete table inet steuerarchiv
table inet steuerarchiv {
    chain input {
        type filter hook input priority filter; policy accept;
        iifname { "$ARCHIV_BRUECKE", $aussen } ct state != { established, related } drop
    }
    chain forward {
        type filter hook forward priority filter; policy accept;
        iifname { "$ARCHIV_BRUECKE", $aussen } ct state { established, related } accept
        iifname { $aussen } ip daddr != { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16,
            172.16.0.0/12, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/3 } meta l4proto . th dport { tcp . 443, tcp . 53, udp . 53 } accept
        iifname { "$ARCHIV_BRUECKE", $aussen } drop
    }
}
EOF
}

start() {
    local compose=(docker compose --env-file "$ARCHIV_DATEN/konfiguration/archiv.conf" -f "$ZIEL/compose.yaml") ende grund
    local liste=$ARCHIV_DATEN/konfiguration/steuerfach
    [ -s "$STOERUNG" ] || echo "$EPOCHSECONDS" > "$STOERUNG"
    # Zuerst: Beim Neuladen läuft das Archiv schon, auch mit falscher Einstellung nie ohne Sperre.
    sperre || scheitert "Die Netzsperre lässt sich nicht setzen. Ist nftables installiert?"
    grund=$(falsch_eingestellt)
    [ -z "$grund" ] || scheitert "$grund"
    mountpoint -q "$ARCHIV_DATEN" || haenge_ein
    unser_laufwerk || scheitert "Unter $ARCHIV_DATEN ist ein anderes Laufwerk eingehängt"
    [ -z "$(find "$ARCHIV_DATEN" -maxdepth 1 -type l)" ] || scheitert "In $ARCHIV_DATEN führt ein Verweis womöglich vom Laufwerk herunter"
    ARCHIV_SPERRE=$(cat "$ZIEL/sperre/apps.py" "$ZIEL/einordnen/apps.py" "$ZIEL"/steuerfelder/{apps,lohn,person,positionen,pruefen,regeln,zuordnung}.py "$ZIEL"/hinweis/{apps,pruefen}.py | sha256sum) ||
        scheitert "Eine der Erweiterungen für Paperless fehlt (sperre, einordnen, steuerfelder, hinweis)"
    export ARCHIV_SPERRE=${ARCHIV_SPERRE%% *} ARCHIV_KI=false
    # Ältere Archive und Sicherungen kennen den Ordner für die Zuordnungsliste nicht, ohne ihn startet Paperless nicht.
    [ -d "$liste" ] || install -d -m 700 -o "$(stat -c %u "${liste%/*}")" -g "$(stat -c %g "${liste%/*}")" "$liste" ||
        scheitert "$liste lässt sich nicht anlegen"
    ! ki_eingerichtet || ARCHIV_KI=true
    timeout 20m "${compose[@]}" up -d --timeout "$LESEFRIST" --quiet-pull webserver || scheitert "Docker kann Paperless nicht starten"
    # Docker hält Paperless nach gut zwei Minuten für krank. Eine Umstellung der Datenbank nach einem
    # Update dauert womöglich länger und soll nicht abgebrochen werden.
    ende=$((SECONDS + 900))
    until "${compose[@]}" up -d --timeout "$LESEFRIST" --wait --wait-timeout 300 webserver; do
        [ $SECONDS -lt $ende ] || scheitert "Paperless wird nicht gesund"
        sleep 10
    done
    rm -f "$STOERUNG" "$STOERUNG.gemeldet" "$OHNE_CLAUDE" "$OHNE_KI" "$OHNE_BANK" "$OHNE_TABELLEN"
    starte_claude || { touch "$OHNE_CLAUDE"; echo "ARCHIV: Das Archiv läuft, aber die Verbindung für Claude startet nicht" >&2; }
    starte_ki || { touch "$OHNE_KI"; echo "ARCHIV: Das Archiv läuft, aber der Vermittler zu Claude startet nicht" >&2; }
    starte_bank || { touch "$OHNE_BANK"; echo "ARCHIV: Das Archiv läuft, aber die Bankverbindung startet nicht" >&2; }
    starte_tabellen || { touch "$OHNE_TABELLEN"; echo "ARCHIV: Das Archiv läuft, aber die Umwandlung von Tabellen startet nicht" >&2; }
}

claude_eingerichtet() { grep -q '^ARCHIV_CLAUDE_URL=.' "$ARCHIV_DATEN/konfiguration/archiv.conf"; }
ki_eingerichtet() { grep -q '^ARCHIV_KI_MODELL=.' "$ARCHIV_DATEN/konfiguration/archiv.conf"; }
bank_eingerichtet() { grep -q '^ARCHIV_BANK_URL=.' "$ARCHIV_DATEN/konfiguration/archiv.conf"; }

# Bestehende Archive haben einen später dazugekommenen Ordner noch nicht, und ohne ihn startet der Container nicht.
lege_ordner_an() {
    [ -d "$ARCHIV_DATEN/$1" ] || install -d -m 700 -o "$(stat -c %u "$ARCHIV_DATEN/konfiguration")" -g "$(stat -c %g "$ARCHIV_DATEN/konfiguration")" "$ARCHIV_DATEN/$1"
}

# Erst nach dem gesunden Archiv: Die MCP-Server prüfen beim Start ihren Schlüssel. Immer neu angelegt, sonst
# liefe nach einem Wechsel der alte weiter. Eine Störung hier hält das Archiv nicht an.
starte_claude() {
    local teile=(mcp-lesen mcp-pflegen anmeldung) compose=("${compose[@]}" -f "$ZIEL/compose.claude.yaml")
    # Zum Abschalten zählt der Port nicht, auch ein unbrauchbarer soll dabei nicht stören.
    if ! claude_eingerichtet; then ARCHIV_CLAUDE_PORT=8001 "${compose[@]}" rm --stop --force "${teile[@]}"; return; fi
    lege_ordner_an lesekopie || return 1
    "${compose[@]}" up -d --no-build --no-deps --force-recreate --wait --wait-timeout 180 "${teile[@]}"
}

# Ebenso, unabhängig von der Verbindung darüber: Fehlt er, nimmt das Archiv Belege trotzdem an.
starte_ki() {
    local compose=("${compose[@]}" -f "$ZIEL/compose.vermittler.yaml")
    if ! ki_eingerichtet; then "${compose[@]}" rm --stop --force vermittler; return; fi
    lege_ordner_an verbrauch || return 1
    "${compose[@]}" up -d --no-build --no-deps --force-recreate --wait --wait-timeout 90 vermittler
}

# Ebenso. Beim Abschalten bleiben die Umsätze liegen.
starte_bank() {
    local compose=("${compose[@]}" -f "$ZIEL/compose.bank.yaml")
    if ! bank_eingerichtet; then ARCHIV_BANK_PORT=8002 "${compose[@]}" rm --stop --force bank; return; fi
    "${compose[@]}" up -d --no-build --no-deps --force-recreate --wait --wait-timeout 90 bank
}

# Zuletzt, weil beim ersten Mal gut 600 MB zu laden sind. Bis dahin und ohne sie scheitern nur Tabellen.
starte_tabellen() { timeout 10m "${compose[@]}" up -d --no-deps --quiet-pull --wait --wait-timeout 60 tika gotenberg; }

# Läuft nach jedem Anhalten und nach jedem gescheiterten Start.
stop() {
    # Ist Docker abgestürzt, wartet sein Neustart auf dieses Skript und dieses vergeblich auf Docker:
    # Alle Container des Servers stünden still. Der nächste Start kommt mit dem offenen Laufwerk zurecht.
    systemctl is-active --quiet docker.service || { echo "Docker läuft nicht, das Laufwerk bleibt offen"; return 0; }
    # Paperless zuerst und mit langer Frist. Die übrigen Container brauchen sie nicht.
    docker ps -q --filter label=com.docker.compose.project=steuerarchiv --filter label=com.docker.compose.service=webserver |
        xargs -r docker stop -t "$LESEFRIST" >/dev/null || fehler "Paperless lässt sich nicht anhalten, das Laufwerk bleibt offen"
    docker compose -p steuerarchiv stop || fehler "Paperless lässt sich nicht anhalten, das Laufwerk bleibt offen"
    if unser_laufwerk; then
        umount "$ARCHIV_DATEN" || fehler "$ARCHIV_DATEN wird noch benutzt und bleibt offen"
    elif mountpoint -q "$ARCHIV_DATEN"; then
        echo "ARCHIV: Unter $ARCHIV_DATEN ist nicht $OFFEN eingehängt, sondern etwas anderes. Es bleibt eingehängt" >&2
    fi
    # Mit ARCHIV_GERAET gehört auch ein Laufwerk namens „archiv“ womöglich einem anderen Dienst.
    if [ "$SELBST" = ja ] && [ -z "${ARCHIV_GERAET:-}" ] && [ -e "$OFFEN" ]; then cryptsetup close archiv; fi
}

# Der Dienst arbeitet mit Kopien: Änderungen im Projektordner wirken erst nach erneutem Einrichten.
einrichten() {
    local grund claude='' ki='' bank='' tabellen=''
    cd "$(dirname "$0")/.."
    grund=$(falsch_eingestellt)
    [ -z "$grund" ] || fehler "$grund, nichts geändert"
    [ -s "$ARCHIV_DATEN/konfiguration/archiv.conf" ] || fehler "Zuerst ohne sudo: scripts/einrichten.sh $ARCHIV_DATEN"
    # Sonst hielte das laufende Archiv an und startete nicht wieder.
    grep -qF "paperless-ngx:$(sed -n 's/^VERSION = "\(.*\)"$/\1/p' sperre/apps.py)@" compose.yaml ||
        fehler "Die Sperre in sperre/apps.py ist nicht für die Paperless-Version aus compose.yaml geprüft, nichts geändert"
    # Ein Schreibfehler in archiv.conf, etwa ein fehlendes Gleichheitszeichen, hielte es ebenso an.
    docker compose --env-file "$ARCHIV_DATEN/konfiguration/archiv.conf" -f compose.yaml config --quiet ||
        fehler "In $ARCHIV_DATEN/konfiguration/archiv.conf steckt ein Fehler, Grund siehe oben, nichts geändert"
    if claude_eingerichtet; then
        # Das Archiv wartet nicht darauf: Ist die Paketquelle weg, soll es trotzdem starten.
        timeout 20m docker compose --env-file "$ARCHIV_DATEN/konfiguration/archiv.conf" -f compose.yaml -f compose.claude.yaml build --quiet anmeldung ||
            claude="Das Programm für die Verbindung mit Claude lässt sich nicht bauen, Grund siehe oben. Danach noch einmal einrichten"
    fi
    if ki_eingerichtet; then
        timeout 20m docker compose --env-file "$ARCHIV_DATEN/konfiguration/archiv.conf" -f compose.yaml -f compose.vermittler.yaml build --quiet vermittler ||
            ki="Der Vermittler zu Claude lässt sich nicht bauen, Grund siehe oben. Danach noch einmal einrichten"
    fi
    if bank_eingerichtet; then
        timeout 20m docker compose --env-file "$ARCHIV_DATEN/konfiguration/archiv.conf" -f compose.yaml -f compose.bank.yaml build --quiet bank ||
            bank="Die Bankverbindung lässt sich nicht bauen, Grund siehe oben. Danach noch einmal einrichten"
    fi
    install -D -m 755 scripts/dienst.sh "$ZIEL/dienst.sh"
    install -m 755 scripts/sicherung.sh scripts/bank.sh scripts/abgleich.sh "$ZIEL/"
    install -m 644 scripts/abgleich.py scripts/abgleich_belege.py scripts/zahlungen.py scripts/lesekopie.py "$ZIEL/"
    install -m 644 compose.yaml compose.claude.yaml compose.vermittler.yaml compose.bank.yaml "$ZIEL/"
    install -d -m 755 "$ZIEL/sperre" "$ZIEL/einordnen" "$ZIEL/steuerfelder" "$ZIEL/hinweis"
    install -m 644 sperre/*.py "$ZIEL/sperre/"
    install -m 644 einordnen/*.py "$ZIEL/einordnen/"
    install -m 644 steuerfelder/*.py "$ZIEL/steuerfelder/"
    install -m 644 hinweis/*.py "$ZIEL/hinweis/"
    install -m 644 systemd/* /etc/systemd/system/
    systemctl daemon-reload
    systemctl enable --quiet steuerarchiv.service
    echo "Archiv startet, beim ersten Mal dauert das einige Minuten."
    systemctl reload-or-restart steuerarchiv.service || fehler "Start gescheitert, Grund: journalctl -u steuerarchiv"
    echo "Archiv läuft und startet künftig von selbst."
    if bank_eingerichtet; then systemctl enable --quiet --now steuerarchiv-bank.timer
    else
        systemctl disable --quiet --now steuerarchiv-bank.timer
        # Sonst hielte eine Überwachung den letzten Abruf für überfällig.
        rm -f /var/lib/steuerarchiv/bank-*
    fi
    [ -n "$claude" ] || [ ! -e "$OHNE_CLAUDE" ] || claude="Die Verbindung für Claude startet nicht, Grund: journalctl -u steuerarchiv"
    [ -n "$ki" ] || [ ! -e "$OHNE_KI" ] || ki="Der Vermittler zu Claude startet nicht, Grund: journalctl -u steuerarchiv"
    [ -n "$bank" ] || [ ! -e "$OHNE_BANK" ] || bank="Die Bankverbindung startet nicht, Grund: journalctl -u steuerarchiv"
    [ ! -e "$OHNE_TABELLEN" ] || tabellen="Die Umwandlung von Tabellen startet nicht, Grund: journalctl -u steuerarchiv. Danach noch einmal einrichten"
    [ -z "$claude" ] || echo "ARCHIV: $claude" >&2
    [ -z "$ki" ] || echo "ARCHIV: $ki" >&2
    [ -z "$bank" ] || echo "ARCHIV: $bank" >&2
    [ -z "$tabellen" ] || echo "ARCHIV: $tabellen" >&2
    [ -z "$claude$ki$bank$tabellen" ] || exit 1
}

case "${1:-}" in
    einrichten|start|stop) "$1" ;;
    *) fehler "Aufruf: dienst.sh einrichten" ;;
esac
