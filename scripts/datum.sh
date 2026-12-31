#!/usr/bin/env bash
# Zählt, was für das Belegdatum wichtig ist. Gibt nur Zahlen aus, nie Namen.
#   datum.sh namen [Liste]         Schreibweisen des Datums in Dateinamen, eine Datei je Zeile, ohne Liste aus der
#                                  Standardeingabe. Vor der Übernahme, läuft auch auf einem Mac.
#   datum.sh importtag [Container] nach der Übernahme auf dem Server: Belege, deren Datum der Tag des Einlesens ist,
#                                  bei denen also meist kein Datum gefunden wurde.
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
from django.utils import timezone
from documents.models import Document
belege = Document.objects.filter(root_document__isnull=True)
treffer = sum(b.created == timezone.localtime(b.added).date() for b in belege)
print(f\"Belege mit dem Importtag als Datum: {treffer} von {len(belege)}\")
"' | grep '^Belege mit'
    ;;
*)
    echo "Aufruf: datum.sh namen [Liste] | importtag [Container]" >&2
    exit 2
    ;;
esac
