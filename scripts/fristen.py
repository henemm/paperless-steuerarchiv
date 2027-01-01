"""Nimmt Zahlungsziele aus dem Feld „Frist“ vorhandener Belege. Läuft in Paperless selbst, aufgerufen von fristen.sh.

Nur was im Text eindeutig ein Zahlungsziel ist oder wessen Nummer genannt wurde, geht heraus. Der Tag steht danach als Notiz am Beleg. Ein zweiter Lauf ändert nichts mehr.
"""

import os
from collections import defaultdict

from django.core.management.base import CommandError
from django.db import transaction

from auditlog.models import LogEntry
from documents.models import CustomFieldInstance, Document, Note
from steuerarchiv_steuerfelder import apps, regeln

SCHREIBEN = os.environ["FRISTEN"] == "entfernen"
GENANNT = {int(nummer) for nummer in os.environ.get("FRISTEN_BELEGE", "").split()}


def bearbeite(nummer, feld):
    """Was mit dem Beleg geschieht: die Gruppe und bei einer Änderung ihr Text."""
    beleg = Document.objects.select_for_update(of=("self",)).get(pk=nummer)
    zeile = CustomFieldInstance.objects.select_for_update(of=("self",)).filter(document=beleg, field=feld, value_date__isnull=False).first()
    if zeile is None:
        return None, None
    if CustomFieldInstance.objects.filter(document=beleg, field__name__iexact="geprüft", value_bool=True).exists():
        return "geprüft, bleibt", None
    if LogEntry.objects.get_for_object(zeile).filter(actor__isnull=False).exists():
        return "von Hand eingetragen, bleibt", None
    text = beleg.get_effective_content() or ""
    if nummer not in GENANNT and not regeln.ist_zahlungsziel(text, zeile.value_date):
        return "kein eindeutiges Zahlungsziel, bleibt", None

    aenderung = f"Frist entfernt: {zeile.value_date:%d.%m.%Y} ist ein Zahlungsziel"
    andere = regeln.frist([z.strip() for z in text.splitlines() if z.strip()])
    if andere and andere != zeile.value_date:
        aenderung += f"; im Text steht die Frist {andere:%d.%m.%Y}, bitte prüfen"
    if SCHREIBEN:
        zeile.value_date = None
        zeile.save(update_fields=["value_date"])
        Note.objects.create(document=beleg, note=f"{aenderung}.")
        beleg.save(update_fields=["modified"])
    return "entfernt" if SCHREIBEN else "würde entfernt", aenderung


def laufe():
    feld = apps.felder_im_archiv().get("Frist")
    if feld is None:
        raise CommandError("Feld „Frist“ fehlt, zuerst ordnung.sh einrichten")
    gruppen = defaultdict(list)
    for nummer in Document.objects.filter(root_document__isnull=True, custom_fields__field=feld).order_by("pk").values_list("pk", flat=True):
        with transaction.atomic():
            gruppe, aenderung = bearbeite(nummer, feld)
        if gruppe:
            gruppen[gruppe].append(nummer)
        if aenderung:
            print(f"Beleg {nummer}: {aenderung}")
            if SCHREIBEN:
                apps.mache_sichtbar(nummer)
    for gruppe, nummern in sorted(gruppen.items()):
        print(f"{gruppe}: {len(nummern)} (Beleg {', '.join(map(str, nummern))})")
    if not gruppen:
        print("Kein Beleg hat eine Frist")


laufe()
