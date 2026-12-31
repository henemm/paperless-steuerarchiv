#!/usr/bin/env bash
# Gemeinsamer Teil der Probeläufe, wird eingebunden: legt ein Wegwerf-Archiv an und räumt es am Ende weg.
# Braucht Docker, jq und curl. Freier Port: ARCHIV_TESTPORT.
PORT=${ARCHIV_TESTPORT:?}
DB_IMAGE=$(ARCHIV_DATEN=/x ARCHIV_URL=x docker compose config --format json | jq -r .services.db.image)
ARBEIT=$(mktemp -d)
DATEN=$ARBEIT/daten
KONF=$DATEN/konfiguration/archiv.conf
PROJEKT=archivtest$$
ADRESSE=http://127.0.0.1:$PORT
# Die festen Namen der Netzbrücken gehören dem echten Archiv, hier vergibt Docker selbst welche.
export ARCHIV_BRUECKE='' ARCHIV_BRUECKE_LOGIN='' ARCHIV_BRUECKE_KI=''
KENNWORT=$(head -c 18 /dev/urandom | base64 | tr -d '/+=')

archiv() { docker compose -p "$PROJEKT" --env-file "$KONF" "$@"; }
gut() { echo "ok   $*"; }
schlecht() { echo "FEHLT $*" >&2; exit 1; }
# shellcheck disable=SC2317
aufraeumen() {
    local status=$?
    trap - EXIT
    set +e
    [ -f "$ARBEIT/konf" ] && docker compose -p "$PROJEKT" --env-file "$ARBEIT/konf" down -v --timeout 20 >/dev/null 2>&1
    docker rm -f "$PROJEKT-ziel" >/dev/null 2>&1
    docker image rm "$PROJEKT-claude" "$PROJEKT-vermittler" >/dev/null 2>&1
    # Die Datenbank legt Dateien unter fremder Kennung an, deshalb räumt ein Container auf.
    docker run --rm --network none --entrypoint sh -v "$ARBEIT:/weg" "$DB_IMAGE" -c 'rm -rf /weg/*' >/dev/null 2>&1
    rm -rf "$ARBEIT"
    exit "$status"
}
trap aufraeumen EXIT

mkdir "$DATEN"
scripts/einrichten.sh --ohne-laufwerk "$DATEN" >/dev/null
sed -i -e "s|^ARCHIV_PORT=.*|ARCHIV_PORT=$PORT|" -e "s|^ARCHIV_URL=.*|ARCHIV_URL=$ADRESSE|" "$KONF"
cp "$KONF" "$ARBEIT/konf"

starte() {
    archiv up -d --wait --wait-timeout 150 --quiet-pull 2>"$ARBEIT/start" || { nenne_startgrund; schlecht "Archiv startet"; }
}
# Die Container schreiben keine Protokolle, es bleiben die Meldung von Docker und ihr Zustand.
# Nie die ganze Beschreibung eines Containers ausgeben, sie enthält seine Umgebung.
nenne_startgrund() {
    local c
    echo "Letzte Zeilen der Meldung:" >&2
    tail -n 20 "$ARBEIT/start" >&2
    echo "Zustand der Container:" >&2
    for c in $(archiv ps -aq); do
        docker inspect -f '{{.Name}} Status={{.State.Status}} Ende={{.State.ExitCode}} Speichermangel={{.State.OOMKilled}}{{with .State.Health}} Prüfung={{.Status}}{{end}} {{.State.Error}}' "$c" >&2
    done
}

# Legt das Konto „test“ an; frage() sucht damit im Volltext.
lege_konto_an() {
    # Die Login-Shell lädt die Einstellungen des Containers, das Kennwort kommt über die Eingabe.
    # shellcheck disable=SC2016
    archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && read -r DJANGO_SUPERUSER_PASSWORD &&
        export DJANGO_SUPERUSER_PASSWORD && s6-setuidgid paperless python3 manage.py createsuperuser \
        --noinput --username test --email test@example.com' <<< "$KENNWORT" >/dev/null
    printf 'user = "test:%s"\n' "$KENNWORT" > "$ARBEIT/anmeldung"
}
frage() { curl -sS -G -K "$ARBEIT/anmeldung" "$ADRESSE/api/documents/" --data-urlencode "query=$1"; }

# Paperless 3.6.3 setzt die Überwachung des Eingangs nach jedem Ereignis neu auf. Eine Datei, die genau
# dann ankommt, liest es erst bei der Nachschau nach 5 Minuten. Jede zehnte Runde beim Warten meldet
# Liegengebliebenes noch einmal; schon Angenommenes übergeht Paperless dabei. anstossen <Runde>
anstossen() {
    (($1 % 10)) || archiv exec -T webserver sh -c 'touch -c /usr/src/paperless/consume/*' >/dev/null 2>&1 || true
}
# Wartet bis zu drei Minuten, bis das Wort in genau einem Beleg steht.
finde() {
    local runde
    for runde in $(seq 90); do
        anstossen "$runde"
        [ "$(frage "$1" | jq .count)" = 1 ] && return 0
        sleep 2
    done
    return 1
}
