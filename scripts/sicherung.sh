#!/usr/bin/env bash
# Sichert das Archiv verschlüsselt mit restic auf einen zweiten Rechner und spielt es von dort zurück.
# Aufruf mit sudo:
#   sicherung.sh einrichten      Passwort vergeben, erste Sicherung, danach jede Nacht von selbst
#   sicherung.sh sichern         eine Sicherung, ruft sonst der Zeitplan auf
#   sicherung.sh probe           letzte Sicherung in ein abgeschottetes Paperless zurückspielen, vergleichen, löschen
#   sicherung.sh zurueckspielen  letzte Sicherung auf ein neues, leeres Laufwerk holen
#   sicherung.sh staende         alle Sicherungen mit Kennung und Zeitpunkt nennen
# Ältere Sicherung statt der letzten, bei probe und zurueckspielen: --stand <Kennung>
# Zum Ausprobieren: --ohne-laufwerk <Datenordner>, mit dem COMPOSE_PROJECT_NAME des Wegwerf-Archivs
set -euo pipefail
umask 077

KONF=/etc/steuerarchiv/laufwerk.conf
# Nennt das Ziel: RESTIC_REPOSITORY, dazu je nach Ziel RESTIC_REST_USERNAME und RESTIC_REST_PASSWORD.
ZUGANG=${ARCHIV_ZUGANG:-/etc/steuerarchiv/sicherung.conf}
# Zeitpunkt der letzten vollständigen Sicherung in Sekunden seit 1970, für eine Überwachung.
STEMPEL=${STATE_DIRECTORY:-/var/lib/steuerarchiv}/sicherung-ok
# Eigenes Programm des Betreibers wie in dienst.sh, bekommt die Störung als Satz.
MELDEN=${ARCHIV_MELDEN:-/etc/steuerarchiv/melden}
WURZEL=$(cd "$(dirname "$0")/.." && pwd -P)
export COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-steuerarchiv}

fehler() { echo "SICHERUNG: $*" >&2; exit 1; }
BEFEHL=${1:-}
case "$BEFEHL" in
    einrichten|sichern|probe|zurueckspielen|staende) shift ;;
    *) fehler "Aufruf: sicherung.sh einrichten|sichern|probe|zurueckspielen|staende" ;;
esac
MIT_LAUFWERK=ja
STAND=latest
while [ $# -gt 0 ]; do
    case "$1" in
        --ohne-laufwerk) MIT_LAUFWERK=nein; ARCHIV_DATEN=$(cd "${2:?Datenordner fehlt}" && pwd -P) ;;
        --stand) STAND=${2:?Kennung fehlt} ;;
        *) fehler "Unbekannt: $1" ;;
    esac
    shift 2
done
command -v restic >/dev/null || fehler "restic fehlt. Unter Debian und Ubuntu: apt install restic"
[ -r "$ZUGANG" ] || fehler "$ZUGANG fehlt oder ist nicht lesbar (mit sudo aufrufen)"
if [ "$MIT_LAUFWERK" = ja ]; then
    [ -r "$KONF" ] || fehler "$KONF fehlt, zuerst scripts/laufwerk-anlegen.sh"
    # shellcheck source=/dev/null
    . "$KONF"
    GERAET=${ARCHIV_GERAET:-/dev/mapper/archiv}
    # So nennt findmnt das Gerät.
    [[ "$GERAET" == /dev/mapper/* ]] || fehler "ARCHIV_GERAET in $KONF muss /dev/mapper/<Name> heißen, bei LVM /dev/mapper/<Gruppe>-<Bereich>, nicht $GERAET"
    # Sonst landeten Abzug und Export unverschlüsselt auf der Systemplatte.
    [ "$(findmnt -n -v -o SOURCE --mountpoint "$ARCHIV_DATEN")" = "$GERAET" ] || fehler "Das Laufwerk ist nicht eingehängt: $GERAET unter $ARCHIV_DATEN"
    [ -z "${ARCHIV_GERAET:-}" ] || lsblk -n -s -o TYPE "$GERAET" | grep -x crypt >/dev/null || fehler "$GERAET ist nicht verschlüsselt"
fi
set -a
# shellcheck source=/dev/null
. "$ZUGANG"
set +a

# Alles Zwischengelagerte bleibt auf dem Laufwerk, auch die Meldungen: Sie nennen Dateinamen.
ABLAGE=$ARCHIV_DATEN/sicherung
PROTOKOLL=$ABLAGE/protokoll
[ -z "$(find "$ARCHIV_DATEN" -maxdepth 1 -type l)" ] || fehler "In $ARCHIV_DATEN führt ein Verweis womöglich vom Laufwerk herunter"
mkdir -p "$ABLAGE/cache" "$ABLAGE/tmp"
[ "$MIT_LAUFWERK" = ja ] || STEMPEL=$ABLAGE/sicherung-ok
export RESTIC_PASSWORD_FILE=$ARCHIV_DATEN/geheimnisse/sicherung RESTIC_CACHE_DIR=$ABLAGE/cache TMPDIR=$ABLAGE/tmp
exec 9> "$ABLAGE/sperre"
flock -n 9 || fehler "Es läuft schon eine Sicherung oder Rückspielprobe"
# Das Nachsehen soll die Meldungen der letzten Nacht nicht löschen.
[ "$BEFEHL" = staende ] || : > "$PROTOKOLL"
# Ein abgebrochenes „restic check“ räumt seinen Zwischenspeicher nicht weg.
rm -rf "$ABLAGE"/cache/restic-check-cache-*

scheitert() { fehler "$*. Einzelheiten: $PROTOKOLL"; }
leise() { "$@" >> "$PROTOKOLL" 2>&1; }
# restic versucht es sonst eine Viertelstunde lang. Gelesen wird immer mit --no-lock: Eine Sperre, die ein
# abgebrochener Lauf hinterließ, darf das Zurückspielen nicht verhindern.
ziel_antwortet() { timeout "${ARCHIV_ZIELFRIST:-120}" restic cat config --no-lock; }
# Belegte MB. Verschwindet dabei eine Datei, zählt der Rest.
groesse() { { du -sm "$@" 2>/dev/null || true; } | awk '{ mb += $1 } END { print mb + 0 }'; }
# Ein volles Laufwerk träfe auch das laufende Archiv.
braucht_platz() {
    local frei
    frei=$(df --output=avail -m "$ARCHIV_DATEN" | tail -1)
    [ "$frei" -gt "$1" ] || fehler "Auf dem Laufwerk fehlt Platz: $1 MB nötig, $frei MB frei"
}

# Fragt nach dem Passwort, wenn es auf dem Laufwerk noch fehlt, und prüft es am Ziel.
oeffne_ziel() {
    local passwort nochmal neu=nein
    if [ ! -s "$RESTIC_PASSWORD_FILE" ]; then
        neu=ja
        echo "Sicherungs-Passwort: mindestens 16 Zeichen, bei einer vorhandenen Sicherung das bisherige."
        echo "Es gehört in den Passwortmanager. Ohne dieses Passwort ist die Sicherung wertlos."
        IFS= read -r -s -p "Sicherungs-Passwort: " passwort; echo
        IFS= read -r -s -p "Noch einmal: " nochmal; echo
        [ "$passwort" = "$nochmal" ] || fehler "Die Eingaben sind verschieden"
        [ "${#passwort}" -ge 16 ] || fehler "Das Passwort ist zu kurz"
        mkdir -p "$(dirname "$RESTIC_PASSWORD_FILE")"
        printf '%s\n' "$passwort" > "$RESTIC_PASSWORD_FILE"
    fi
    leise ziel_antwortet && return
    # Legt nur an, wenn dort noch nichts ist; eine vorhandene Sicherung bleibt unberührt.
    if [ "$BEFEHL" = einrichten ] && leise restic init; then return; fi
    [ "$neu" = nein ] || rm "$RESTIC_PASSWORD_FILE"
    scheitert "Das Ziel ist nicht erreichbar oder das Passwort passt nicht"
}

einrichten() {
    oeffne_ziel
    if [ "$MIT_LAUFWERK" = nein ]; then echo "Bereit zum Sichern."; return; fi
    [ -e /etc/systemd/system/steuerarchiv-sicherung.timer ] || fehler "Zuerst: sudo scripts/dienst.sh einrichten"
    # Der Dienst braucht die Sperre selbst.
    exec 9>&-
    # Zuerst der Zeitplan: Bricht die Verbindung während der ersten Sicherung ab, läuft er trotzdem.
    systemctl enable --quiet --now steuerarchiv-sicherung.timer
    echo "Die erste Sicherung läuft."
    systemctl start steuerarchiv-sicherung.service ||
        fehler "Die erste Sicherung ist gescheitert, nächste Nacht folgt ein neuer Versuch. Grund: journalctl -u steuerarchiv-sicherung"
    echo "Gesichert. Ab jetzt läuft die Sicherung jede Nacht."
}

# Mit falschem Projektnamen landete ein fremdes Archiv unverschlüsselt in diesem Ordner.
pruefe_zugehoerigkeit() {
    local quelle
    quelle=$(docker ps -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME" --filter label=com.docker.compose.service=webserver |
        xargs -r docker inspect -f '{{range .Mounts}}{{if eq .Destination "/usr/src/paperless/export"}}{{.Source}}{{end}}{{end}}')
    [ "$quelle" -ef "$ARCHIV_DATEN/export" ] || fehler "Unter dem Namen $COMPOSE_PROJECT_NAME läuft kein Archiv aus $ARCHIV_DATEN"
}

# Vergleicht jede Datei mit ihrer Prüfsumme. Der Export prüft nur seine Kopie gegen die Datenbank. Solange
# Dateien beschädigt sind, stehen Anzahl und Nummern für eine Überwachung in der Datei „beschaedigt“ neben dem
# Stempel. Gemeldet wird einmal, erneut nur, wenn ein Dokument dazukommt. Fassungen zählen beim Dokument, zu dem
# sie gehören. Nur Nummern, keine Titel. Gibt 1 zurück, wenn nicht geprüft werden konnte.
pruefe_dateien() {
    local merker ausgabe satz n neu=nein nummern=()
    merker=$(dirname "$STEMPEL")/beschaedigt
    ausgabe=$(timeout -k 60 "${ARCHIV_PRUEFFRIST:-3600}" docker compose exec -T -w /usr/src/paperless/src webserver /command/with-contenv s6-setuidgid paperless \
        python3 manage.py shell -v 0 2>> "$PROTOKOLL" <<'PY'
from documents.models import Document
from documents.sanity_checker import check_sanity

funde = check_sanity().iter_messages()
kaputt = {n for n, m in funde if n is not None and any(x["level"] >= 40 for x in m)}
paare = Document.global_objects.filter(pk__in=kaputt).values_list("pk", "root_document_id")
print("GEPRUEFT", *sorted({wurzel or pk for pk, wurzel in paare}))
PY
    ) || return 1
    grep -q '^GEPRUEFT' <<< "$ausgabe" || return 1
    read -r -a nummern <<< "$(sed -n 's/^GEPRUEFT//p' <<< "$ausgabe")"
    if [ ${#nummern[@]} = 0 ]; then rm -f "$merker" "$merker.gemeldet"; return 0; fi
    mkdir -p "$(dirname "$merker")" || return 1
    echo "${#nummern[@]} ${nummern[*]}" > "$merker" || return 1
    chmod 644 "$merker" || return 1
    satz="Im Dokumentenarchiv sind Dateien beschädigt oder fehlen. Betroffene Dokumente: ${#nummern[@]}, Nummern: ${nummern[*]}. Frühere Sicherungsstände bleiben erhalten."
    echo "SICHERUNG: $satz" >&2
    # Scheitert die Meldung, folgt in der nächsten Nacht ein neuer Versuch.
    for n in "${nummern[@]}"; do grep -qsw -- "$n" "$merker.gemeldet" || neu=ja; done
    # Ohne Neues bleibt nur gemerkt, was noch beschädigt ist: Ein neuer Schaden daran wird wieder gemeldet.
    if [ "$neu" = nein ] || { [ -x "$MELDEN" ] && timeout -k 10 60 "$MELDEN" "$satz"; }; then
        echo "${nummern[*]}" > "$merker.gemeldet" || return 1
    fi
}

sichern() {
    local ungeprueft='' bank=()
    pruefe_zugehoerigkeit
    # Umbenannte Belege schreibt der Export neu, bevor er die alten löscht, schlimmstenfalls alle.
    braucht_platz $(( $(groesse "$ARCHIV_DATEN/dokumente") + 500 ))
    # Im Projektordner läse Docker Compose die Vorlage und verlangte deren Einstellungen.
    cd "$ARCHIV_DATEN"
    leise ziel_antwortet || scheitert "Das Ziel ist nicht erreichbar oder das Passwort passt nicht"
    # Räumt nur Sperren abgebrochener Läufe weg, sie verhinderten sonst jede weitere Sicherung.
    leise restic unlock || scheitert "Alte Sperren am Ziel lassen sich nicht aufheben"
    docker compose exec -T db pg_dump -U paperless paperless > "$ABLAGE/datenbank.neu" 2>> "$PROTOKOLL" ||
        scheitert "Die Datenbank lässt sich nicht auslesen"
    mv "$ABLAGE/datenbank.neu" "$ABLAGE/datenbank.sql"
    # Vor dem Export: Fehlt eine Datei, scheitert er. Eine gescheiterte Prüfung hält die Sicherung nicht auf.
    pruefe_dateien || ungeprueft=ja
    # Mit Prüfsummen, sonst bliebe eine beschädigte Datei im Export unbemerkt.
    leise docker compose exec -T webserver document_exporter --delete --compare-checksums --no-progress-bar /usr/src/paperless/export ||
        scheitert "Paperless kann die Dokumente nicht exportieren"
    # Umsätze von der Bank, falls es welche gibt: nur die fertige Kopie, die Hauptdatei ändert sich womöglich gerade.
    [ ! -e bank/kopie.sqlite ] || bank=(bank/kopie.sqlite)
    leise restic backup --host archiv --exclude geheimnisse/sicherung export sicherung/datenbank.sql konfiguration geheimnisse "${bank[@]}" ||
        scheitert "Die Übertragung ist unvollständig"
    leise restic check || scheitert "Die Sicherung am Ziel ist beschädigt"
    mkdir -p "$(dirname "$STEMPEL")"
    date +%s > "$STEMPEL.neu"
    # Lesbar auch für eine Überwachung ohne root-Rechte.
    chmod 644 "$STEMPEL.neu"
    mv "$STEMPEL.neu" "$STEMPEL"
    [ -z "$ungeprueft" ] || scheitert "Gesichert, aber die Dateien ließen sich nicht prüfen"
    echo "Gesichert."
}

staende() {
    oeffne_ziel
    restic snapshots --no-lock --host archiv --compact
}

# Eigenes Projekt ohne Port und ohne Weg nach draußen, neben dem laufenden Archiv.
kopie() {
    ARCHIV_DATEN=$NEU docker compose -p "$COMPOSE_PROJECT_NAME-probe" -f "$WURZEL/compose.yaml" \
        -f "$WURZEL/compose.abgeschottet.yaml" --env-file "$NEU/konfiguration/archiv.conf" "$@"
}
in_kopie() { kopie exec -T -w /usr/src/paperless/src webserver /command/with-contenv s6-setuidgid paperless "$@"; }

entferne_kopie() {
    local datenbank
    [ -e "$NEU" ] || return 0
    docker ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME-probe" | xargs -r docker rm -f >/dev/null
    docker network rm "$COMPOSE_PROJECT_NAME-probe_intern" >/dev/null 2>&1 || true
    # Die Dateien der Datenbank gehören einer fremden Kennung.
    datenbank=$(ARCHIV_DATEN=/x ARCHIV_URL=x docker compose -f "$WURZEL/compose.yaml" config --format json | jq -r .services.db.image)
    docker run --rm --network none --entrypoint sh -v "$NEU:/weg" "$datenbank" -c 'find /weg -mindepth 1 -delete'
    rmdir "$NEU"
}

# Holt die Sicherung nach $NEU, füllt damit ein leeres Paperless und vergleicht.
hole_zurueck() {
    local kennung gruppe zeit als=()
    kennung=$(stat -c %u "$ARCHIV_DATEN") gruppe=$(stat -c %g "$ARCHIV_DATEN")
    [ "$kennung" != 0 ] || fehler "$ARCHIV_DATEN gehört root, soll aber dem Benutzer der Dokumente gehören"
    zeit=$(restic snapshots --no-lock --host archiv --json "$STAND" 2>> "$PROTOKOLL" | jq -er '.[0].time[0:16] | sub("T"; " ")') ||
        scheitert "Diese Sicherung gibt es am Ziel nicht: $STAND"
    leise restic restore "$STAND" --no-lock --host archiv --verify --target "$NEU" || scheitert "Die Sicherung lässt sich nicht zurückholen"
    # Den Ordner der Probe hat root angelegt, der Benutzer muss hinein.
    chown "$kennung:$gruppe" "$NEU"
    chown -R "$kennung:$gruppe" "$NEU/export" "$NEU/konfiguration" "$NEU/geheimnisse"
    [ ! -e "$NEU/bank" ] || chown -R "$kennung:$gruppe" "$NEU/bank"
    sed -i -e "s|^ARCHIV_DATEN=.*|ARCHIV_DATEN=$NEU|" -e "s|^ARCHIV_UID=.*|ARCHIV_UID=$kennung|" \
        -e "s|^ARCHIV_GID=.*|ARCHIV_GID=$gruppe|" "$NEU/konfiguration/archiv.conf"
    if [ "$(id -u)" = 0 ]; then als=(setpriv --reuid "$kennung" --regid "$gruppe" --clear-groups); fi
    leise "${als[@]}" "$WURZEL/scripts/einrichten.sh" --ohne-laufwerk "$NEU" || scheitert "Die Ordner lassen sich nicht anlegen"
    echo "Sicherung vom $zeit geholt und geprüft. Ein leeres Paperless startet und liest sie ein."
    leise kopie up -d --wait --wait-timeout 600 --quiet-pull || scheitert "Das leere Paperless startet nicht"
    leise kopie exec -T webserver document_importer --no-progress-bar /usr/src/paperless/export || scheitert "Paperless kann den Export nicht einlesen"
    in_kopie python3 manage.py shell -v 0 < "$WURZEL/scripts/vergleich.py" 2>> "$PROTOKOLL" || scheitert "Das zurückgespielte Archiv weicht ab"
}

# Zweites Netz, nur in der Probe: Auch der Datenbank-Abzug lässt sich laden und nennt dieselben Dokumente.
pruefe_abzug() {
    local im_abzug im_export
    kopie exec -T db createdb -U paperless abzug
    leise kopie exec -T db psql -q -v ON_ERROR_STOP=1 -U paperless abzug < "$NEU/sicherung/datenbank.sql" || scheitert "Der Datenbank-Abzug lässt sich nicht laden"
    im_abzug=$(kopie exec -T db psql -At -U paperless abzug -c "select id || ' ' || checksum from documents_document" | sort)
    im_export=$(jq -r '.[] | select(.model == "documents.document") | "\(.pk) \(.fields.checksum)"' "$NEU/export/manifest.json" | sort)
    [ "$im_abzug" = "$im_export" ] || scheitert "Datenbank-Abzug und Export nennen verschiedene Dokumente. Kam gerade eines hinzu, noch einmal sichern"
    echo "Der Datenbank-Abzug lässt sich laden und nennt dieselben Dokumente."
}

probe() {
    NEU=$ARCHIV_DATEN/probe
    entferne_kopie
    [ -s "$ABLAGE/datenbank.sql" ] || fehler "Hier wurde noch nie gesichert"
    braucht_platz $(( 2 * $(groesse "$ARCHIV_DATEN/export" "$ABLAGE/datenbank.sql") + 500 ))
    trap entferne_kopie EXIT
    mkdir "$NEU"
    hole_zurueck
    pruefe_abzug
    echo "Probe bestanden, die Kopie wird gelöscht."
}

zurueckspielen() {
    NEU=$ARCHIV_DATEN
    for ordner in export dokumente datenbank; do
        [ -z "$(ls -A "$NEU/$ordner" 2>/dev/null)" ] || fehler "In $NEU liegt schon ein Archiv, es bleibt unverändert"
    done
    oeffne_ziel
    trap 'kopie down >/dev/null 2>&1 || true' EXIT
    hole_zurueck
    echo "Zurückgespielt. Weiter mit: sudo scripts/dienst.sh einrichten"
}

"$BEFEHL"
