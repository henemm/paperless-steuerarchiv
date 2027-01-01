"""Gibt die Belege mit Datum, Betrag, Absender und Text als JSON aus, für den Abgleich. Läuft in Paperless, aufgerufen von abgleich.sh, und liest nur."""

import json
import sys

from django.utils import timezone

from documents.models import CustomFieldInstance, Document

# Ohne den Wortlaut, denn der könnte aus einem Beleg stammen.
sys.excepthook = lambda art, *_: print(f"ABGLEICH: Die Belege sind nicht lesbar ({art.__name__})", file=sys.stderr)


def feld(beleg, name):
    zeile = CustomFieldInstance.objects.select_related("field").filter(document=beleg, field__name=name).first()
    if zeile is None or zeile.value in (None, ""):
        return None
    wahl = (zeile.field.extra_data or {}).get("select_options") or []
    return next((w["label"] for w in wahl if w["id"] == zeile.value), zeile.value)


belege = []
for beleg in Document.objects.filter(root_document__isnull=True).select_related("correspondent", "document_type").order_by("pk"):
    # Fand Paperless kein Datum, steht dort der Tag des Einlesens, und der sagt nichts über die Zahlung.
    gelesen = timezone.localdate(beleg.added)
    tag = None if beleg.created == gelesen else beleg.created.isoformat()
    belege.append({"nummer": beleg.pk, "tag": tag, "gelesen": gelesen.isoformat(), "betrag": feld(beleg, "Betrag"), "fach": feld(beleg, "Steuerkategorie"),
                   "absender": getattr(beleg.correspondent, "name", None), "art": getattr(beleg.document_type, "name", None),
                   "text": beleg.get_effective_content() or ""})
print(json.dumps(belege))
