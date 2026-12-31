#!/usr/bin/env bash
# Erprobt die Seite, über die der Schlüssel für den Vermittler ins Archiv kommt, mit einem Ersatz für claude.
# Braucht weder Docker noch Internet, läuft in Sekunden.
set -euo pipefail
cd "$(dirname "$0")/.."

ARBEIT=$(mktemp -d)
ZIEL=$ARBEIT/geheimnisse/ki
gut() { echo "ok   $*"; }
schlecht() { echo "FEHLT $*" >&2; exit 1; }
trap 'kill "${haupt:-}" 2>/dev/null || :; rm -rf "$ARBEIT"' EXIT

mkdir "$ARBEIT/geheimnisse" "$ARBEIT/bin"
# Ausgabe wie claude 2.1.358 ohne Browser, samt Steuerzeichen und Umbruch der Wörter.
cat > "$ARBEIT/bin/claude" <<'ERSATZ'
#!/usr/bin/env python3
import os, sys, time, tty
if sys.argv[1] == "-p":
    sys.exit(os.environ["CLAUDE_CODE_OAUTH_TOKEN"] != "sk-ant-oat01-" + "g" * 40)
tty.setraw(0)
def zeige(text): os.write(1, text.encode())
zeige("Browser didn't open?\x1b[23GUse the URL\r\n\x1b]8;id=x;https://claude.ai/oauth/authorize?probe-")
time.sleep(0.2)  # die Adresse kommt in zwei Stücken
zeige("adresse\x07\x1b[38mhttps://claude.ai/oauth/authorize?probe-adresse\x1b[39m\x1b]8;;\x07\r\n\x1b[2GPaste\x1b[8Gcode\x1b[13Gif\x1b[21Gprompted\r\n> ")
code = os.read(0, 999)
if os.read(0, 9) != b"\r": sys.exit(1)
if code == b"guter-code#zustand": zeige("\x1b[32msk-ant-oat01-" + "g" * 40 + "\x1b[39m\r\n")
elif code == b"probe-scheitert#zustand": zeige("sk-ant-oat01-" + "s" * 40 + "\r\n")
else: zeige("OAuth\x1b[9Gerror: That code wasn't accepted.\r\n")
time.sleep(60)
ERSATZ
chmod +x "$ARBEIT/bin/claude"

# Was am Ende scheitern würde, sagt das Programm vor der Anmeldung.
! PATH=/usr/bin:/bin HOME=$ARBEIT timeout 5 scripts/ki_anmelden.py --port 0 --ziel "$ZIEL" > "$ARBEIT/ohne" 2>&1 || schlecht "ohne claude startet nichts"
grep -q 'Claude Code fehlt' "$ARBEIT/ohne" || schlecht "ohne claude nennt es den Grund ($(cat "$ARBEIT/ohne"))"
mkdir "$ARBEIT/ordner"
! PATH=$ARBEIT/bin:$PATH timeout 5 scripts/ki_anmelden.py --port 0 --ziel "$ARBEIT/ordner" > "$ARBEIT/ohne" 2>&1 || schlecht "ein unbrauchbares Ziel startet nicht"
grep -q 'nicht beschreibbar' "$ARBEIT/ohne" || schlecht "bei unbrauchbarem Ziel nennt es den Grund ($(cat "$ARBEIT/ohne"))"
PATH=$ARBEIT/bin:$PATH setsid scripts/ki_anmelden.py --port 0 --ziel "$ZIEL" > "$ARBEIT/ohne" 2>&1 & fenster=$!
for _ in {1..50}; do grep -q http "$ARBEIT/ohne" && break; sleep 0.1; done
curl -sS -o /dev/null -d '' "$(grep -o 'http://[^ ]*' "$ARBEIT/ohne")anmelden"
kind=$(pgrep -P "$fenster" -f setup-token) || schlecht "die Anmeldung läuft"
kill -HUP "$fenster"; wait "$fenster" && schlecht "ein geschlossenes Fenster gilt nicht als Erfolg"
! kill -0 "$kind" 2>/dev/null || schlecht "ein geschlossenes Fenster beendet auch die Anmeldung"
gut "fehlendes Programm, unbrauchbares Ziel und geschlossenes Fenster"

# Hinter einem Webserver nennt es dessen Adresse und lauscht trotzdem nur auf dem Server selbst.
PORT=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
PATH=$ARBEIT/bin:$PATH scripts/ki_anmelden.py --port "$PORT" --aussen https://archiv.example/claude-anmelden/ --ziel "$ZIEL" > "$ARBEIT/aussen" 2>&1 & haupt=$!
for _ in {1..50}; do grep -q http "$ARBEIT/aussen" && break; sleep 0.1; done
geheim=$(sed -nE 's|^Im Browser öffnen: https://archiv\.example/claude-anmelden/([A-Za-z0-9_-]{20,})/$|\1|p' "$ARBEIT/aussen")
[ -n "$geheim" ] || schlecht "hinter einem Webserver nennt es dessen Adresse ($(cat "$ARBEIT/aussen"))"
[ "$(ss -Hltn "sport = :$PORT" | awk '{print $4}')" = "127.0.0.1:$PORT" ] || schlecht "die Seite lauscht nur auf dem Server selbst"
curl -sS "http://127.0.0.1:$PORT/$geheim/" | grep -q 'Bei Claude anmelden' || schlecht "der Webserver erreicht die Seite"
kill "$haupt"; wait "$haupt" && schlecht "abgebrochen gilt nicht als Erfolg"
gut "hinter einem Webserver nennt es dessen Adresse und lauscht nur auf dem Server selbst"

PATH=$ARBEIT/bin:$PATH scripts/ki_anmelden.py --port 0 --ziel "$ZIEL" > "$ARBEIT/aus" 2>&1 & haupt=$!
for _ in {1..50}; do grep -q http "$ARBEIT/aus" && break; sleep 0.1; done
SEITE=$(grep -o 'http://[^ ]*' "$ARBEIT/aus") || schlecht "Seite startet: $(cat "$ARBEIT/aus")"
hole() { curl -sS --max-time 30 "$@"; }
sende() { hole --data-urlencode "code=$1" "${SEITE}code"; }

hole "$SEITE" | grep -q 'Bei Claude anmelden' || schlecht "die Seite zeigt den Knopf"
[ "$(hole -o /dev/null -w '%{http_code}' "${SEITE%/*/}/")" = 404 ] || schlecht "ohne den geheimen Pfad gibt es nichts"
[ "$(hole -o /dev/null -w '%{http_code}' -d '' "${SEITE%/*/}/falsch/anmelden")" = 404 ] || schlecht "mit falschem Pfad beginnt keine Anmeldung"
hole -D - -o /dev/null "$SEITE" | grep -qi '^referrer-policy: no-referrer' || schlecht "der Pfad bleibt geheim"
gut "Seite nur unter dem geheimen Pfad"

sende 'guter-code#zustand' | grep -q 'tippe zuerst auf' || schlecht "ohne Anmeldung kein Code"
hole -D - -o /dev/null -d '' "${SEITE}anmelden" | tr -d '\r' | grep -qix 'location: https://claude.ai/oauth/authorize?probe-adresse' ||
    schlecht "der Knopf führt zur vollständigen Adresse von Claude"
gut "der Knopf führt zu Claude"

sende $'boese\x1b[A\rcode' | grep -q 'nicht nach dem Code aus' || schlecht "Steuerzeichen kommen nicht bis zum Programm"
sende 'falscher-code#zustand' | grep -q 'nicht angenommen' || schlecht "ein falscher Code wird genannt"
hole -o /dev/null -d '' "${SEITE}anmelden"
sende 'probe-scheitert#zustand' | grep -q 'Probe mit der neuen Anmeldung' || schlecht "eine gescheiterte Probe wird genannt"
[ ! -e "$ZIEL" ] || schlecht "ohne gelungene Probe wird nichts abgelegt"
gut "falscher Code und gescheiterte Probe legen nichts ab"

# Der laufende Vermittler hat genau diese Datei eingebunden, sie muss dieselbe bleiben.
printf '%0200d\n' 0 > "$ZIEL"; chmod 644 "$ZIEL"; vorher=$(stat -c %i "$ZIEL")
hole -o /dev/null -d '' "${SEITE}anmelden"
sende 'guter-code#zustand' > "$ARBEIT/fertig"
grep -q 'Fertig' "$ARBEIT/fertig" || schlecht "der richtige Code führt zum Ziel"
[ "$(cat "$ZIEL")" = "sk-ant-oat01-$(printf 'g%.0s' {1..40})" ] || schlecht "der Schlüssel liegt vollständig in der Datei"
[ "$(stat -c '%a %i' "$ZIEL")" = "600 $vorher" ] || schlecht "nur für dich lesbar und dieselbe Datei"
wait "$haupt" || schlecht "das Programm endet mit Erfolg"
! grep -q 'sk-ant' "$ARBEIT/aus" "$ARBEIT/fertig" || schlecht "der Schlüssel wird nie ausgegeben"
gut "der Schlüssel liegt in der Datei, die Seite ist zu"
