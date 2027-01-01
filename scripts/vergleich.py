# Vergleicht das laufende Paperless mit dem Export in seinem Ordner „export“: jeder Eintrag mit allen
# Feldern, die Prüfsumme jeder Datei und die Suche. Läuft im Container: manage.py shell < vergleich.py
# Meldet nur Art, Nummer und Feldname, nie Inhalte.
import json
import re
import sys
import tempfile
from pathlib import Path

from django.apps import apps
from django.contrib.auth.models import User
from django.core.management import call_command
from django.db.models import DateTimeField
from documents.models import Document
from documents.sanity_checker import check_sanity
from rest_framework.test import APIClient


# Setzt Paperless beim Einlesen selbst neu.
IMMER_ANDERS = {("documents.document", "modified")}


def lies(ordner):
    eintraege = json.loads((Path(ordner) / "manifest.json").read_text())
    return {(e["model"], e["pk"]): e["fields"] for e in eintraege}


# Liegt ein Zeitpunkt in der ersten Tausendstelsekunde, schreibt der Export „.000“, nach dem Einlesen
# fehlt der Bruchteil ganz. Gilt nur für Zeitfelder, anderer Text wird wörtlich verglichen.
def nur_nullbruch(art, feld, alt, neu):
    if not (isinstance(alt, str) and isinstance(neu, str)):
        return False
    alt, neu = (re.sub(r"\.000(?=(Z|[+-]\d\d:\d\d)$)", "", wert) for wert in (alt, neu))
    return alt == neu and isinstance(apps.get_model(art)._meta.get_field(feld), DateTimeField)


def abweichungen(soll, ist):
    for schluessel in sorted(soll.keys() | ist.keys(), key=str):
        if schluessel not in ist:
            yield (*schluessel, "fehlt")
        elif schluessel not in soll:
            yield (*schluessel, "ist überzählig")
        else:
            alt, neu = soll[schluessel], ist[schluessel]
            for feld in sorted(alt.keys() | neu.keys()):
                if alt.get(feld) == neu.get(feld) or (schluessel[0], feld) in IMMER_ANDERS:
                    continue
                if not nur_nullbruch(schluessel[0], feld, alt.get(feld), neu.get(feld)):
                    yield (*schluessel, f"Feld {feld} weicht ab")


# Sucht jedes Dokument über sein längstes Wort, wie es die Oberfläche täte. Nur ganze Wörter: Ein Stück aus
# einer längeren Kette von Buchstaben und Ziffern kennt die Suche nicht. Von mehreren Fassungen
# eines Dokuments kennt die Suche nur den Text der neuesten, unter der Nummer der ersten.
def nicht_auffindbar():
    zugang = APIClient(SERVER_NAME="localhost")
    zugang.force_authenticate(User.objects.filter(is_superuser=True).first())
    for dokument in Document.objects.filter(root_document__isnull=True):
        woerter = re.findall(r"(?<![^\W_])[^\W\d_]{6,40}(?![^\W_])", dokument.get_effective_content() or "")
        if not woerter:
            continue
        wort = max(woerter, key=len)
        antwort = zugang.get("/api/documents/", {"query": wort, "fields": "id", "page_size": 100000})
        if antwort.status_code != 200 or dokument.pk not in [t["id"] for t in antwort.data["results"]]:
            yield ("documents.document", dokument.pk, "wird von der Suche nicht gefunden")


with tempfile.TemporaryDirectory() as ordner:
    call_command("document_exporter", ordner, data_only=True, no_progress_bar=True)
    soll, ist = lies("/usr/src/paperless/export"), lies(ordner)
fehler = list(abweichungen(soll, ist)) + list(nicht_auffindbar())
for nummer, meldungen in check_sanity().iter_messages():
    fehler += [("documents.document", nummer, "Datei fehlt oder ist beschädigt") for m in meldungen if m["level"] >= 40]
for art, nummer, was in fehler[:20]:
    print(f"ABWEICHUNG {art} {nummer}: {was}")
if fehler:
    sys.exit(1)
anzahl = sum(art == "documents.document" and not felder.get("root_document") for (art, _), felder in soll.items())
print(f"Vergleich bestanden: {anzahl} Dokumente, {len(soll)} Einträge, Prüfsummen und Suche stimmen.")
