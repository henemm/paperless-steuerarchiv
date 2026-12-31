#!/usr/bin/env bash
# Startet ein Wegwerf-Archiv, liest einen erfundenen Beleg ein und prüft Suche und Abschottung.
set -euo pipefail
cd "$(dirname "$0")/.."

ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18765}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

# --- Vorlage ---
archiv config --format json > "$ARBEIT/plan.json"
pruefe() { jq -e "$2" "$ARBEIT/plan.json" >/dev/null || schlecht "$1"; gut "$1"; }
pruefe "Ports nur auf 127.0.0.1" '[.services[].ports // [] | .[]] | length > 0 and all(.host_ip == "127.0.0.1")'
pruefe "alle Daten im Datenordner, fehlende Ordner werden nicht angelegt" \
    '[.services[].volumes // [] | .[]] | length > 0 and all(.type == "bind" and .bind.create_host_path == false)'
pruefe "Images mit fester Prüfsumme" '[.services[].image] | all(test("@sha256:[0-9a-f]{64}$"))'
pruefe "keine Protokolle auf der Systemplatte" '[.services[].logging.driver] | all(. == "none")'

# --- Betrieb ---
starte
gut "Archiv startet"
[ "$(archiv ps -q | wc -l)" = 5 ] || schlecht "fünf Container laufen"
for c in $(archiv ps -q); do
    [ "$(docker exec "$c" cat /sys/fs/cgroup/memory.swap.max)" = 0 ] || schlecht "kein Auslagern in $c"
done
gut "Speicher wird nicht ausgelagert"

for c in $(archiv ps -q); do
    # Bit 13 der erlaubten Rechte ist NET_RAW, auch für root.
    (( (0x$(docker exec "$c" sed -n 's/^CapBnd:\s*//p' /proc/1/status) >> 13 & 1) == 0 )) || schlecht "keine selbst gebauten Netzpakete aus $c"
done
gut "kein Container kann Netzpakete selbst bauen"

lege_konto_an

[ "$(curl -s -o /dev/null -w '%{http_code}' "$ADRESSE/api/documents/")" = 401 ] || schlecht "ohne Anmeldung kein Zugriff"
gut "ohne Anmeldung kein Zugriff"

# So kommt eine Anfrage über tailscale serve an: außen https, innen http mit diesem Vermerk.
von_aussen() { curl -sS -i -H "X-Forwarded-Proto: https" -H "Origin: https://127.0.0.1:$PORT" "$@" "$ADRESSE/accounts/login/" | tr -d '\r'; }
von_aussen > "$ARBEIT/seite"
marke=$(sed -n 's/^set-cookie: csrftoken=\([^;]*\).*/\1/Ip' "$ARBEIT/seite")
von_aussen -H "Cookie: csrftoken=$marke" --data-urlencode "csrfmiddlewaretoken=$marke" --data-urlencode login=test \
    --data-urlencode password@- < <(printf %s "$KENNWORT") > "$ARBEIT/antwort"
grep -q '^HTTP/[0-9.]* 302' "$ARBEIT/antwort" || schlecht "Anmeldung über https ($(head -1 "$ARBEIT/antwort"))"
grep -qi '^set-cookie: sessionid=' "$ARBEIT/antwort" || schlecht "Anmeldung über https öffnet eine Sitzung"
if grep -Eqvi '; *secure' <<< "$(grep -hi '^set-cookie:' "$ARBEIT/seite" "$ARBEIT/antwort")"; then schlecht "Sitzung geht nur über https"; fi
gut "Anmeldung über https gelingt, die Sitzung geht nur über https"

grep -Eiq '^set-cookie: sessionid=.*; *max-age=1209600(;|$)' "$ARBEIT/antwort" || schlecht "Anmeldung im Browser gilt 14 Tage"
gut "Anmeldung im Browser gilt 14 Tage"
[ "$(curl -sS -K "$ARBEIT/anmeldung" "$ADRESSE/api/ui_settings/" | jq .settings.trash_delay)" = 365 ] || schlecht "Papierkorb hält 365 Tage"
gut "Papierkorb hält 365 Tage"
# Interne Wege: nur der zum Vermittler bleibt offen.
# shellcheck disable=SC2016
wege=$(archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py shell -c "$1"' - \
    'from django.conf import settings as s; print("WEGE", s.WEBHOOKS_ALLOW_INTERNAL_REQUESTS, s.EMAIL_ALLOW_INTERNAL_HOSTS, s.REMOTE_OCR_ALLOW_INTERNAL_ENDPOINTS, s.LLM_ALLOW_INTERNAL_ENDPOINTS)' | grep '^WEGE')
[ "$wege" = "WEGE False False False True" ] || schlecht "ungenutzte interne Wege sind zu ($wege)"
gut "ungenutzte interne Wege sind zu"
# shellcheck disable=SC2016
if archiv exec -T webserver sh -c 'grep -qa "document_consume[r]" /proc/[0-9]*/cmdline 2>/dev/null'; then schlecht "der Eingangsordner wird nicht gelesen"; fi
gut "der Eingangsordner wird nicht gelesen"

# Ein Bild ohne Textebene, damit wirklich die Texterkennung arbeitet.
archiv exec -T webserver python3 - <<'PY'
import shutil
from PIL import Image, ImageDraw, ImageFont
bild = Image.new("L", (1654, 1100), 255)
schrift = ImageFont.truetype("LiberationSans-Regular.ttf", 44)
zeilen = ["Musterfirma Wärmetechnik", "Rechnung über die Heizungswartung",
          "Invoice for annual maintenance", "Gesamtbetrag 238,00 EUR"]
for nummer, zeile in enumerate(zeilen):
    ImageDraw.Draw(bild).text((120, 120 + nummer * 120), zeile, font=schrift, fill=0)
bild.save("/tmp/beleg.png", dpi=(200, 200))
shutil.chown("/tmp/beleg.png", "paperless", "paperless")
shutil.move("/tmp/beleg.png", "/usr/src/paperless/consume/beleg.png")
PY
finde Heizungswartung || schlecht "Scan wird eingelesen"
for wort in Heizungswartung Wärmetechnik maintenance; do
    [ "$(frage "$wort" | jq .count)" = 1 ] || schlecht "Scan auffindbar über: $wort"
done
[ "$(frage Dachrinne | jq .count)" = 0 ] || schlecht "Suche nach fremdem Wort bleibt leer"
gut "Scan ist auf Deutsch und Englisch per Volltext auffindbar"

fehlercode=0
archiv exec -T webserver curl -s -o /dev/null --max-time 6 https://1.1.1.1 || fehlercode=$?
# 7 = keine Verbindung, 28 = Zeit abgelaufen. Alles andere hieße, der Versuch selbst taugt nichts.
[[ "$fehlercode" =~ ^(7|28)$ ]] || schlecht "Archiv erreicht das Internet nicht (curl: $fehlercode)"
archiv exec -T webserver getent hosts db >/dev/null || schlecht "Archiv findet seine Datenbank"
if archiv exec -T webserver getent hosts example.com >/dev/null; then schlecht "Archiv fragt keine Namen im Internet ab"; fi
gut "Archiv erreicht das Internet nicht"

# Die beiden lesen fremde Dateien. Aus ihrem Netz führt kein Weg hinaus und keiner zu Datenbank und Warteschlange.
for dienst in tika gotenberg; do
    [ "$(docker inspect -f '{{range $name, $_ := .NetworkSettings.Networks}}{{$name}} {{end}}' "$(archiv ps -q "$dienst")")" = "${PROJEKT}_umwandlung " ] ||
        schlecht "$dienst hängt nur im eigenen Netz"
    for name in example.com db broker; do
        if archiv exec -T "$dienst" getent hosts "$name" >/dev/null; then schlecht "$dienst findet $name nicht"; fi
    done
    archiv exec -T "$dienst" getent hosts webserver >/dev/null || schlecht "$dienst: die Namensprüfung taugt"
    if archiv exec -T "$dienst" touch /probe 2>/dev/null; then schlecht "$dienst schreibt nur in den Arbeitsspeicher"; fi
done
jq -e '.[0] | .Internal and .Options["com.docker.network.bridge.gateway_mode_ipv4"] == "isolated"' <<< "$(docker network inspect "${PROJEKT}_umwandlung")" >/dev/null ||
    schlecht "das Netz der Umwandlung ist abgeschottet"
gut "die Umwandlung von Tabellen erreicht weder Internet noch Datenbank und schreibt nichts auf die Platte"

# Das interne Netz hat keine IPv4-Adresse auf dem Server, sonst wären dessen Dienste darüber erreichbar.
netz=$(docker network inspect "${PROJEKT}_intern" | jq -r '.[0].IPAM.Config[0].Subnet')
if grep -qF " ${netz%.*}." <<< "$(ip -4 -o addr show)"; then schlecht "der Server hat keine IPv4-Adresse im internen Netz"; fi
gut "der Server hat keine IPv4-Adresse im internen Netz"

# Alles, was die Container außerhalb des Datenordners schreiben, läge unverschlüsselt.
# Erlaubt sind nur übersetzte Programmdateien, die Benutzerliste, leere Einhängepunkte
# und ein Ordner, der bei anderer Benutzerkennung nur den Besitzer wechselt.
for c in $(archiv ps -q); do docker diff "$c"; done > "$ARBEIT/diff"
fremd=$(grep -v -E -e '\.pyc$|/__pycache__$' \
    -e '^C /usr(/local(/lib(/python3.*)?)?|/src(/paperless(/src(/.*)?)?)?)?$' \
    -e '^A /usr/src/paperless/src/steuerarchiv_(sperre|einordnen|steuerfelder)$' -e '^C /usr/src/paperless/\.gnupg$' -e '^C /run(/postgresql)?$' -e '^(C /etc|[AC] /etc/(passwd|group|shadow|gshadow)-?)$' \
    -e '^A /run/(secrets(/(datenbank|sitzungen))?|postgresql/\.s\.PGSQL\.5432(\.lock)?)$' "$ARBEIT/diff" || true)
[ -z "$fremd" ] || { echo "$fremd" | head -20 >&2; schlecht "nichts Unerwartetes auf der Systemplatte"; }
gut "nichts Unerwartetes auf der Systemplatte"
echo "Alle Prüfungen bestanden."
