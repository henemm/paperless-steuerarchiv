#!/usr/bin/env bash
# Misst mit dem echten claude, wie gut neue Belege eingeordnet werden: Regeln allein, KI allein, Regeln plus Prüfung.
# Aufruf: messen_einordnen.sh [Modell] [Ordner mit Belegen und sollwerte.json]; ohne Ordner mit erfundenen Belegen.
# Läuft im Wegwerf-Archiv und nennt nur Zahlen und Dateinamen. claude antwortet mit der Anmeldung dieses Rechners.
# Die gehört nie in einen Container: Der Vermittler reicht Fragen über einen Ordner heraus. Nicht in der CI.
set -euo pipefail
cd "$(dirname "$0")/.."

MODELL=${1:-sonnet}
ARCHIV_TESTPORT=${ARCHIV_TESTPORT:-18776}
# shellcheck source=tests/helfer.sh
. tests/helfer.sh

export COMPOSE_FILE=compose.yaml:compose.vermittler.yaml:$ARBEIT/zusatz.yaml ARCHIV_KI=true
mkdir -m 700 "$ARBEIT/austausch" "$ARBEIT/belege"
BELEGE=${2:-$ARBEIT/belege}
[ -n "${2:-}" ] || python3 tests/messen_einordnen.py erfinden "$BELEGE"
(umask 077; echo unbenutzt > "$DATEN/geheimnisse/ki")
sed -i "s|^ARCHIV_KI_MODELL=.*|ARCHIV_KI_MODELL=$MODELL|" "$KONF"
cp "$KONF" "$ARBEIT/konf"
cat > "$ARBEIT/zusatz.yaml" <<YAML
services:
  vermittler:
    environment:
      VERMITTLER_PROGRAMM: /ersatz/claude
    volumes: ["$PWD/tests/messen_einordnen.py:/ersatz/claude:ro", "$ARBEIT/austausch:/austausch"]
YAML
in_paperless() {
    # shellcheck disable=SC2016
    archiv exec -T webserver bash -lc 'cd /usr/src/paperless/src && exec s6-setuidgid paperless python3 manage.py "$@"' - "$@"
}
stapel() { jq -r --arg s "$1" 'to_entries[] | select(.value.stapel == $s) | .key' "$BELEGE/sollwerte.json"; }
# Legt einen Stapel in den Eingang und wartet, bis Claude jeden Beleg gelesen hat.
lies_ein() {
    local datei fertig=0 bisher=0 ziel ruhig=0
    while read -r datei; do
        # shellcheck disable=SC2016
        archiv exec -T webserver bash -c 'cat > "/tmp/$1" && chown paperless: "/tmp/$1" && mv "/tmp/$1" /usr/src/paperless/consume/' - "$datei" < "$BELEGE/$datei"
    done < <(stapel "$1")
    ziel=$2
    # Die Liste der Aufgaben kommt seitenweise, die Anzahl steht daneben. Abbruch nach drei Minuten ohne Fortschritt.
    while [ "$ruhig" -lt 90 ]; do
        fertig=$(curl -sS -K "$ARBEIT/anmeldung" "$ADRESSE/api/tasks/?task_type=apply_ai_suggestions&status=success&page_size=1" | jq .count)
        [ "$fertig" -ge "$ziel" ] && return
        if [ "$fertig" = "$bisher" ]; then ruhig=$((ruhig + 1)); else ruhig=0; fi
        bisher=$fertig
        sleep 2
    done
    schlecht "Claude hat nur $fertig von $ziel Belegen gelesen"
}
# Was die Regeln mit dem jetzigen Lernstand zu jedem Beleg sagen, dazu der Stand im Archiv.
stand() {
    in_paperless shell 2>/dev/null <<'PY' | grep '^{'
import json
from documents.classifier import load_classifier
from documents.matching import match_correspondents, match_document_types, match_tags
from documents.models import Document, Tag
lernt = load_classifier()
erlaubt = [t.name for t in Tag.objects.filter(matching_algorithm=Tag.MATCH_AUTO)]
eins = lambda liste: liste[0].name if len(liste) == 1 else ""
print(json.dumps({d.original_filename: {
    "regeln": {"absender": eins(match_correspondents(d, lernt)), "art": eins(match_document_types(d, lernt)),
               "schlagwoerter": [t.name for t in match_tags(d, lernt) if t.name in erlaubt]},
    "ergebnis": {"absender": d.correspondent.name if d.correspondent else "", "art": d.document_type.name if d.document_type else "",
                 "schlagwoerter": [t.name for t in d.tags.all() if t.name in erlaubt], "datum": str(d.created)},
    "freigegeben": not d.tags.filter(is_inbox_tag=True).exists(), "inhalt": d.content, "erlaubt": erlaubt} for d in Document.objects.all()}))
PY
}

archiv build --quiet vermittler >/dev/null 2>&1 || schlecht "Abbild bauen"
starte
lege_konto_an
ARCHIV_CONTAINER=$PROJEKT-webserver-1 scripts/ordnung.sh einrichten >/dev/null || schlecht "Ordnung einrichten"
python3 tests/messen_einordnen.py antworten "$ARBEIT/austausch" &
trap 'touch "$ARBEIT/austausch/ende"; aufraeumen' EXIT

lernen=$(stapel lernen | wc -l) alle=$(jq length "$BELEGE/sollwerte.json")
lies_ein lernen "$lernen"
in_paperless document_create_classifier >/dev/null 2>&1 || schlecht "Lernen"
lies_ein messen "$alle"
stand > "$ARBEIT/nachher"
# Ohne gelernte Zuordnungen, also so, wie das Archiv vor der ersten Lernfreigabe steht.
# shellcheck disable=SC2016
archiv exec -T webserver bash -c 'rm -f /usr/src/paperless/data/classification_model.pickle'
stand > "$ARBEIT/vorher"
jq -s '.[0] as $v | .[1] | with_entries(.value.regeln_vorher = $v[.key].regeln | .value.regeln_nachher = .value.regeln)' "$ARBEIT/vorher" "$ARBEIT/nachher" > "$ARBEIT/stand"
echo "Modell: $MODELL, Belege zum Lernen: $lernen, zum Messen: $((alle - lernen))"
python3 tests/messen_einordnen.py auswerten "$BELEGE" "$ARBEIT/austausch" "$ARBEIT/stand"
[ -z "${MESSUNG_BEHALTEN:-}" ] || cp -r "$ARBEIT/austausch" "$ARBEIT/stand" "$MESSUNG_BEHALTEN/"
