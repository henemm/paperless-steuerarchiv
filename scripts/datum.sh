#!/usr/bin/env bash
# Zählt, was für das Belegdatum wichtig ist. Gibt nur Zahlen und Belegnummern aus, nie Namen.
#   datum.sh namen [Liste]         Schreibweisen des Datums in Dateinamen, eine Datei je Zeile, ohne Liste aus der
#                                  Standardeingabe. Vor der Übernahme, läuft auch auf einem Mac.
#   datum.sh importtag [Container] nach der Übernahme auf dem Server: Belege, bei denen Paperless kein Datum fand
#                                  und deshalb der Tag der Ankunft steht, mit ihren Nummern.
set -euo pipefail
export LC_ALL=C

case "${1:-}" in
namen)
    namen=$(cat -- "${2:--}" | sed -e 's|.*/||' -e '/^$/d')
    anzahl() { grep -cE -- "$1" <<< "$namen" || true; }
    A='(^|[^0-9])' E='([^0-9]|$)' T='(0?[1-9]|[12][0-9]|3[01])' M='(0?[1-9]|1[0-2])' J='(19|20)[0-9]{2}'
    iso="${A}${J}[.-]${M}[.-]${T}${E}"
    dicht="$A${J}_?(0[1-9]|1[0-2])_?(0[1-9]|[12][0-9]|3[01])$E"
    lang="${A}${T}[.-]${M}[.-]${J}${E}"
    kurz="${A}${T}[.-]${M}[.-][0-9]{2}$E"
    gesamt=0
    [ -z "$namen" ] || gesamt=$(anzahl '.')
    ohne=0
    [ -z "$namen" ] || ohne=$(grep -cvE -e "$iso" -e "$dicht" -e "$lang" -e "$kurz" <<< "$namen" || true)
    n_iso=$(anzahl "$iso") n_kurz=$(anzahl "$kurz")
    echo "Dateien: $gesamt"
    echo "JJJJ-MM-TT: $n_iso"
    echo "JJJJMMTT oder JJJJ_MM_TT: $(anzahl "$dicht")"
    echo "TT.MM.JJJJ: $(anzahl "$lang")"
    echo "TT.MM.JJ: $n_kurz"
    echo "ohne erkanntes Datum: $ohne"
    # Nur dann: Eingeschaltet liest Paperless 14.03.25 im Dateinamen als 2014.
    wahl=nein
    if [ $((n_iso * 2)) -gt $((gesamt - ohne)) ] && [ "$n_kurz" = 0 ]; then wahl=ja; fi
    echo "Datum aus dem Dateinamen einschalten: $wahl"
    ;;
importtag)
    docker exec "${2:-steuerarchiv-webserver-1}" bash -lc 'cd /usr/src/paperless/src && s6-setuidgid paperless python3 manage.py shell -c "
from documents.models import Document
from steuerarchiv_steuerfelder.apps import belegdatum
belege = Document.objects.filter(root_document__isnull=True).order_by(\"pk\")
treffer = [str(b.pk) for b in belege if belegdatum(b) is None]
nummern = \" (Beleg \" + \", \".join(treffer) + \")\" if treffer else \"\"
print(f\"Belege mit dem Importtag als Datum: {len(treffer)} von {len(belege)}{nummern}\")
"' | grep '^Belege mit'
    ;;
*)
    echo "Aufruf: datum.sh namen [Liste] | importtag [Container]" >&2
    exit 2
    ;;
esac
