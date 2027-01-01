#!/usr/bin/env bash
# Prüft scripts/einrichten.sh in Wegwerf-Ordnern. Braucht weder Docker noch ein echtes Laufwerk.
set -euo pipefail
cd "$(dirname "$0")/.."
ARBEIT=$(mktemp -d)
trap 'rm -rf "$ARBEIT"' EXIT
gut() { echo "ok   $*"; }
schlecht() { echo "FEHLT $*" >&2; exit 1; }
# Bricht die Einrichtung mit der erwarteten Meldung ab?
lehnt_ab() {
    local was=$1 meldung=$2 ausgabe; shift 2
    if ausgabe=$("$@" 2>&1); then schlecht "$was"; fi
    [[ "$ausgabe" == *"$meldung"* ]] || schlecht "$was (Meldung: $ausgabe)"
    gut "$was"
}
A=$ARBEIT/a; mkdir "$A"
lehnt_ab "Ordner ohne eigenes Laufwerk wird abgelehnt" "kein eingehängtes Laufwerk" scripts/einrichten.sh "$A"
[ -z "$(ls -A "$A")" ] || schlecht "abgelehnte Einrichtung schreibt nichts"

# Nachgestellte Systembefehle: Unterordner eines Laufwerks, je nach ART verschlüsselt oder nicht.
mkdir "$ARBEIT/bin"
printf '#!/bin/sh\nexit 0\n' > "$ARBEIT/bin/mountpoint"
# shellcheck disable=SC2016
printf '#!/bin/sh\ncase " $* " in *" -v "*) echo /dev/probe;; *) echo "/dev/probe[/archiv]";; esac\n' > "$ARBEIT/bin/findmnt"
# shellcheck disable=SC2016
printf '#!/bin/sh\nfor a; do :; done\n[ "$a" = /dev/probe ] || exit 32\nprintf "%%s\\ndisk\\n" "$ART"\n' > "$ARBEIT/bin/lsblk"
chmod +x "$ARBEIT"/bin/*
lehnt_ab "unverschlüsseltes Laufwerk wird abgelehnt" "nicht auf einem verschlüsselten" \
    env ART=part PATH="$ARBEIT/bin:$PATH" scripts/einrichten.sh "$A"
ART=crypt PATH="$ARBEIT/bin:$PATH" scripts/einrichten.sh "$A" >/dev/null || schlecht "verschlüsseltes Laufwerk wird angenommen"
gut "verschlüsseltes Laufwerk wird angenommen, auch als eingehängter Unterordner"

KONF=$A/konfiguration/archiv.conf
[ -z "$(find "$A/geheimnisse" -perm /077)" ] || schlecht "Geheimnisse sind nur für den Besitzer lesbar"
if ! grep -qx "ARCHIV_UID=$(id -u)" "$KONF" || ! grep -qx "ARCHIV_GID=$(id -g)" "$KONF"; then schlecht "Besitzer ist eingetragen"; fi
vorher=$(cat "$A"/geheimnisse/* "$KONF" | sha256sum)
scripts/einrichten.sh --ohne-laufwerk "$A" >/dev/null
[ "$vorher" = "$(cat "$A"/geheimnisse/* "$KONF" | sha256sum)" ] || schlecht "zweite Einrichtung ändert nichts"
[ "$(stat -c %a "$A/konfiguration/steuerfach")" = 700 ] || schlecht "der Ordner für die Zuordnungsliste ist da und nur für den Besitzer lesbar"
gut "Geheimnisse sind geschützt, Besitzer stimmt, zweite Einrichtung ändert nichts"

cp -R "$A" "$ARBEIT/kopie"
lehnt_ab "kopierter Ordner, der noch auf das Original zeigt, wird abgelehnt" "gehört zu einem anderen Ordner" \
    scripts/einrichten.sh --ohne-laufwerk "$ARBEIT/kopie"
touch "$A/datenbank/x"; rm "$A/geheimnisse/datenbank"
lehnt_ab "fehlendes Kennwort zu vorhandener Datenbank wird nicht neu gewürfelt" "Kennwort fehlt" \
    scripts/einrichten.sh --ohne-laufwerk "$A"
[ ! -e "$A/geheimnisse/datenbank" ] || schlecht "Kennwort bleibt unangetastet"
mkdir "$ARBEIT/b"; ln -s "$A/daten" "$ARBEIT/b/daten"
lehnt_ab "Verweis aus dem Datenordner heraus wird abgelehnt" "ist ein Verweis" scripts/einrichten.sh --ohne-laufwerk "$ARBEIT/b"
echo "Alle Prüfungen bestanden."
