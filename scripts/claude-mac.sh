#!/bin/bash
# Verbindet Claude Code und Claude Desktop auf dem Mac mit dem Archiv, getrennt nach „lesen“ und „pflegen“.
#   claude-mac.sh einrichten <Adresse des Archivs>   Programm in geprüfter Fassung installieren oder erneuern
#   claude-mac.sh verbinden lesen|pflegen            Zugangsschlüssel in den Schlüsselbund legen, in Claude eintragen
#   claude-mac.sh trennen lesen|pflegen              beides wieder entfernen
#   claude-mac.sh starten lesen|pflegen              ruft Claude selbst auf
# Muss mit der alten bash des Macs laufen (3.2).
set -euo pipefail
umask 077

fehler() { echo "CLAUDE: $*" >&2; exit 1; }
ORDNER=$HOME/.local/share/steuerarchiv-claude
PYTHON=$ORDNER/programm/bin/python
DESKTOP="$HOME/Library/Application Support/Claude"
# Dorthin legt sich Claude Code selbst, der Ordner fehlt manchmal im Suchpfad.
PATH=$PATH:$HOME/.local/bin

einrichten() {
    local adresse=${1%/} hier name neu=$ORDNER/programm.neu
    # Unverschlüsselt nur auf demselben Rechner, sonst läse jeder im Netz den Schlüssel mit.
    [[ "$adresse" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ || "$adresse" =~ ^http://(localhost|127\.0\.0\.1)(:[0-9]+)?$ ]] ||
        fehler "Die Adresse muss so aussehen: https://<server>.<dein-netz>.ts.net:<Port>"
    [ "$(uname -sm)" != "Darwin x86_64" ] || fehler "Das geht nur auf einem Mac mit Apple-Chip"
    command -v uv >/dev/null || fehler "uv fehlt, zuerst installieren: brew install uv"
    hier=$(cd "$(dirname "$0")" && pwd)
    mkdir -p "$ORDNER"
    # Erst vollständig daneben aufbauen: Scheitert etwas, läuft die bisherige Fassung weiter.
    rm -rf "$neu"
    # Voreinstellungen für uv könnten andere Quellen nennen.
    for name in $(compgen -e); do case $name in UV_*) unset "$name" ;; esac; done
    # Das eigene Python von uv, denn eines aus Homebrew ändert sich mit jedem Aufräumen dort.
    uv venv --quiet --no-config --managed-python --python 3.14 "$neu"
    # Nur fertige Pakete mit passender Prüfsumme. So läuft beim Installieren kein fremder Code.
    uv pip install --quiet --no-config --python "$neu/bin/python" --only-binary :all: --require-hashes \
        --default-index https://pypi.org/simple -r "$hier/claude-mac.txt"
    rm -rf "$ORDNER/programm"
    mv "$neu" "$ORDNER/programm"
    printf '%s\n' "$adresse" > "$ORDNER/adresse"
    # Claude ruft diese Kopie auf, der Projektordner darf danach weg.
    [ "$hier" = "$ORDNER" ] || cp "$hier/claude-mac.sh" "$hier/claude-mac.txt" "$ORDNER/"
    echo "Eingerichtet. Weiter mit: claude-mac.sh verbinden lesen"
}

schluessel() { security find-generic-password -s "steuerarchiv-$1" -a claude -w 2>/dev/null; }
vergessen() { security delete-generic-password -s "steuerarchiv-$1" -a claude >/dev/null 2>&1 || :; }

# Fragt das Archiv mit dem Schlüssel $1, gibt den Text der Antwort und dahinter ihre Nummer aus.
antwort() {
    local wert=$1 pfad=$2; shift 2
    # Über die Eingabe, in der Befehlszeile sähen andere Programme den Schlüssel.
    printf 'header = "Authorization: Token %s"\n' "$wert" |
        curl -q -sS --noproxy '*' --max-time 20 -w ' %{http_code}' -K - "$@" "$(cat "$ORDNER/adresse")/api/$pfad" || :
}

# Ein vertauschter Schlüssel oder der eines Verwalters gäbe Claude mehr Rechte als gedacht. Gibt den Grund aus, wenn er nicht passt.
pruefe_schluessel() {
    local konto=$1 wert=$2 ist
    [[ "$wert" =~ ^[0-9a-f]{40}$ ]] || { echo "Das ist kein Zugangsschlüssel (40 Zeichen aus 0-9 und a-f)."; return; }
    case $(antwort "$wert" profile/ -o /dev/null) in
        *403) ;;
        *401) echo "Das Archiv kennt diesen Schlüssel nicht."; return ;;
        *200) echo "Dieser Schlüssel gehört zu keinem der beiden Konten für Claude."; return ;;
        *) echo "Das Archiv ist nicht erreichbar. Ist Tailscale verbunden?"; return ;;
    esac
    # Den Beleg 0 gibt es nie: „lesen“ wird abgewiesen, „pflegen“ dürfte und findet ihn nicht.
    # Nur an der Nummer 403 wäre „pflegen“ während einer Sperre nicht zu erkennen. Die Texte stammen von Paperless (englisch) und aus sperre/apps.py.
    case $(antwort "$wert" documents/0/ -X PATCH -H 'Content-Type: application/json' -H 'Accept-Language: en' -d '{"tags":[]}') in
        *"You do not have permission"*403|*"Dieses Konto darf das nicht"*403) ist=lesen ;;
        *"Gesperrt, solange ein Arbeitsablauf"*403) ist=gesperrt ;;
        *404) ist=pflegen ;;
        *) echo "Das Archiv antwortet anders als erwartet."; return ;;
    esac
    if [ "$konto:$ist" = pflegen:gesperrt ]; then
        echo "Das Archiv sperrt „pflegen“ gerade wegen eines eigenen Arbeitsablaufs, siehe Anleitung."
    elif [ "$konto" != "$ist" ]; then
        # Mit Klammern: Die alte bash des Macs zöge das Anführungszeichen sonst zum Namen.
        echo "Dieser Schlüssel gehört nicht zum Konto „${konto}“."
    fi
}

# Trägt den Zugang bei Claude Desktop ein oder aus, alles andere in der Datei bleibt.
desktop() {
    [ -d "$DESKTOP" ] || return 0
    "$PYTHON" -I - "$DESKTOP/claude_desktop_config.json" "$@" <<'PY'
import json, os, sys
from pathlib import Path

datei, name, *befehl = sys.argv[1:]
datei = Path(datei).resolve()
alt = datei.read_text("utf-8") if datei.exists() else ""
try:
    inhalt = json.loads(alt) if alt.strip() else {}
except ValueError:
    sys.exit(f"CLAUDE: {datei} ist beschädigt")
server = inhalt.setdefault("mcpServers", {})
if befehl:
    server[name] = {"command": befehl[0], "args": befehl[1:]}
else:
    server.pop(name, None)
neu = datei.with_name(datei.name + ".neu")
neu.write_text(json.dumps(inhalt, indent=2, ensure_ascii=False) + "\n", "utf-8")
os.replace(neu, datei)
PY
}

verbinden() {
    local wert grund meldung wo='' nochmal="Den Befehl bitte wiederholen, ein bisheriger Zugang bleibt unverändert."
    [ -x "$PYTHON" ] && [ -f "$ORDNER/adresse" ] || fehler "Zuerst: claude-mac.sh einrichten <Adresse des Archivs>"
    [ -d "$DESKTOP" ] || command -v claude >/dev/null || fehler "Weder Claude Desktop noch Claude Code gefunden"
    # Die alte bash ließe die Eingabe nach einem Abbruch unsichtbar.
    trap 'stty echo 2>/dev/null || :' EXIT
    read -rsp "Zugangsschlüssel für „$1“ einfügen, er wird nicht angezeigt: " wert || fehler "Kein Schlüssel eingegeben"
    echo
    # Erst prüfen, dann ablegen: Bis dahin gilt ein vorhandener Zugang unverändert weiter.
    grund=$(pruefe_schluessel "$1" "$wert")
    [ -z "$grund" ] || fehler "$grund Es wurde nichts geändert."
    if [ -d "$DESKTOP" ]; then
        desktop "archiv-$1" "$ORDNER/claude-mac.sh" starten "$1" ||
            fehler "Die Einstellungen von Claude Desktop ließen sich nicht ändern. Es wurde nichts geändert."
        wo=" Claude Desktop"
    fi
    if command -v claude >/dev/null; then
        # Ein vorhandener Eintrag lautet immer gleich und darf bleiben. Vorher entfernt, fehlte er, wenn das Eintragen scheitert.
        meldung=$(claude mcp add --scope user "archiv-$1" -- "$ORDNER/claude-mac.sh" starten "$1" 2>&1) ||
            [[ "$meldung" == *"already exists"* ]] || fehler "Claude Code nimmt den Eintrag nicht an ($meldung). $nochmal"
        wo="$wo${wo:+ und} Claude Code"
    fi
    # Als Befehl über die Eingabe, hinter -w in der Befehlszeile sähen andere Programme den Schlüssel.
    printf 'add-generic-password -U -s steuerarchiv-%s -a claude -w %s\n' "$1" "$wert" | security -i >/dev/null || :
    [ "$(schluessel "$1")" = "$wert" ] || fehler "Der Schlüsselbund hat den Schlüssel nicht gespeichert. $nochmal"
    echo "Verbunden: archiv-$1 in$wo. Claude Desktop und offene Sitzungen von Claude Code neu starten."
}

trennen() {
    vergessen "$1"
    desktop "archiv-$1" || fehler "Die Einstellungen von Claude Desktop ließen sich nicht ändern"
    if command -v claude >/dev/null; then claude mcp remove --scope user "archiv-$1" >/dev/null 2>&1 || :; fi
    echo "Getrennt: archiv-$1. Claude neu starten, bis dahin läuft der Zugang dort weiter. Im Archiv gilt der Schlüssel weiter, bis konten.sh ihn dort widerruft."
}

starten() {
    local wert adresse name aus=get_task,run_saved_view
    wert=$(schluessel "$1") || fehler "Im Schlüsselbund liegt kein Zugangsschlüssel für „$1“"
    adresse=$(cat "$ORDNER/adresse")
    # Der Server läse sonst Einstellungen aus dem Ordner, in dem Claude gerade arbeitet.
    cd "$ORDNER"
    # Nichts aus der Umgebung von Claude weitergeben, auch keine Umleitung über einen Proxy. Den Benutzerordner braucht der Server.
    for name in $(compgen -e); do [ "$name" = HOME ] || unset "$name" 2>/dev/null || :; done
    export PATH=/usr/bin:/bin LC_ALL=en_US.UTF-8 no_proxy='*'
    export PAPERLESS_URL=$adresse PAPERLESS_TOKEN=$wert PAPERLESS_MCP_TOOLSETS=core
    if [ "$1" = lesen ]; then
        export PAPERLESS_MCP_READ_ONLY=true
    else
        # Vom Ändern bleibt nur update_document. Den Rest lehnte das Archiv ohnehin ab.
        aus=$aus,add_note,delete_note,delete_document,upload_document,create_taxonomy_item,update_taxonomy_item,delete_taxonomy_item
    fi
    export PAPERLESS_MCP_DISABLED_TOOLS=$aus
    exec "$PYTHON" -I -m mcp_server_paperless
}

case "${1:-}:$#:${2:-}" in
    einrichten:2:*) einrichten "$2" ;;
    verbinden:2:lesen|verbinden:2:pflegen|trennen:2:lesen|trennen:2:pflegen|starten:2:lesen|starten:2:pflegen) "$1" "$2" ;;
    *) fehler "Aufruf: claude-mac.sh einrichten <Adresse> | verbinden lesen|pflegen | trennen lesen|pflegen" ;;
esac
