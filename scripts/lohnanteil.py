"""Trägt den Lohnanteil an vorhandenen Handwerkerrechnungen nach und nimmt ihn auf Wunsch zurück. Läuft in Paperless, aufgerufen von lohnanteil.sh.

Es gilt dasselbe wie bei neuen Belegen (pruefen.lohnanteil): erst die Regeln, Claude liest nach, was sie nicht finden, und ein Widerspruch lässt das
Feld leer. Claude bekommt dieselbe Frage wie dort, verwendet wird nur der Lohnanteil. Die Notiz hält das Ergebnis fest: Daran erkennt der nächste
Lauf, was schon gelesen ist, und die Rücknahme, was sie leeren darf.
"""

import os
import re
import sys
from collections import defaultdict

from django.core.management.base import CommandError
from django.db import transaction

from documents.models import CustomFieldInstance, Document, Note
from paperless.config import AIConfig
from steuerarchiv_steuerfelder import apps, lohn, pruefen

# Ohne den Wortlaut, denn der könnte aus einem Beleg stammen. Eigene Meldungen gibt Paperless vorher aus.
sys.excepthook = lambda art, *_: print(f"LOHNANTEIL: Gescheitert ({art.__name__})", file=sys.stderr)

MODUS = os.environ["LOHNANTEIL"]
GENANNT = {int(nummer) for nummer in os.environ.get("LOHNANTEIL_BELEGE", "").split()}
LOHN, FACH = pruefen.LOHN, pruefen.FACH
ANFANG = f"Nachtrag: {LOHN} "
WERT = re.compile(rf"{ANFANG}([\d.]+,\d\d) €")


def notizen(**filter):
    """Die eigenen, auch gelöschte, neueste zuerst. Notizen von Menschen tragen einen Benutzer."""
    return Note.global_objects.filter(user__isnull=True, note__startswith=ANFANG, **filter).order_by("-pk")


def sieh_an(nummer):
    """Sperrt erst den Beleg, dann seine Felder, wie überall im Archiv. Dazu das Feld „Lohnanteil“, ob es ein Mensch angefasst hat, und „geprüft“."""
    beleg = Document.objects.select_for_update(of=("self",)).filter(pk=nummer, root_document__isnull=True).first()
    zeilen = list(CustomFieldInstance.objects.select_for_update(of=("self",)).select_related("field").filter(document=beleg)) if beleg else []
    zeile = next((z for z in zeilen if z.field_id == FELDER[LOHN].pk), None)
    von_hand = beleg and FELDER[LOHN].pk in apps.felder_von_hand(beleg, zeilen)
    return beleg, zeilen, zeile, von_hand, any(z.value is True and z.field.name.lower() == "geprüft" for z in zeilen)


def offen(nummer):
    """Der Beleg mit seinen Feldern, und der Grund, falls er bleibt, wie er ist."""
    beleg, zeilen, zeile, von_hand, geprueft = sieh_an(nummer)
    fach = next((apps.lesbar(z) for z in zeilen if z.field_id == FELDER[FACH].pk and z.value), None)
    gruende = {
        "nicht im Archiv": beleg is None,
        f"nicht im Fach „{pruefen.HANDWERK}“, bleibt": fach != pruefen.HANDWERK,
        "hat schon einen Lohnanteil, bleibt": zeile and zeile.value,
        "geprüft, bleibt": geprueft,
        "von Hand geleert, bleibt": von_hand,
        "schon gelesen oder zurückgenommen, bleibt": nummer not in GENANNT and notizen(document=nummer).exists(),
        "ohne Text, bleibt": beleg and not (beleg.get_effective_content() or "").strip(),
    }
    return beleg, zeilen, next((grund for grund, gilt in gruende.items() if gilt), None)


def lies(beleg):
    text, ausgestellt = beleg.get_effective_content().strip(), apps.belegdatum(beleg)
    gelesen, wahl = apps.vorbereitet(text, ausgestellt, FELDER, None)
    try:
        return apps.frage(text, ausgestellt, gelesen, *wahl)
    except Exception as fehler:
        if apps.geht_spaeter(fehler):
            raise CommandError("Claude ist nicht erreichbar, angehalten. Ein neuer Aufruf macht dort weiter") from None
        return None


def trage_ein(nummer):
    with transaction.atomic():
        beleg, _, grund = offen(nummer)
    if grund:
        return grund
    if MODUS == "zeigen":
        regel = lohn.lies(beleg.get_effective_content())
        return "die Regeln finden einen Lohnanteil" if regel.wert else f"die Regeln finden keinen: {regel.grund}"
    antwort = lies(beleg)
    if antwort is None:
        return "offen, keine brauchbare Antwort"
    with transaction.atomic():
        # Während Claude las, kann ein Mensch etwas geändert haben.
        beleg, zeilen, grund = offen(nummer)
        if grund:
            return grund
        neu, notiz = pruefen.lohnanteil(beleg.get_effective_content(), antwort, None, False, True)
        if wert := neu.get(LOHN):
            apps.schreibe(beleg, FELDER[LOHN], zeilen, wert)
            notiz = notiz or [f"{LOHN} {pruefen.zeige(LOHN, wert)}"]
        Note.objects.create(document=beleg, note=f"Nachtrag: {'; '.join(notiz)}.")
        beleg.save(update_fields=["modified"])
    return "eingetragen" if wert else "bleibt leer, der Grund steht als Notiz am Beleg"


@transaction.atomic
def nimm_zurueck(nummer):
    beleg, _, zeile, von_hand, geprueft = sieh_an(nummer)
    notiz = notizen(document=nummer).first() if beleg else None
    if notiz is None:
        return "nichts nachgetragen, bleibt" if beleg else "nicht im Archiv"
    wert = WERT.match(notiz.note)
    eigener = wert and zeile and zeile.value and not von_hand and apps.lesbar(zeile) == wert[1].replace(".", "").replace(",", ".")
    # Hat ein Mensch die Notiz gelöscht, leert nur ein ausdrücklicher Auftrag den Wert.
    if notiz.deleted_at is not None and not (eigener and nummer in GENANNT):
        return "Notiz gelöscht, der Wert steht noch da, bleibt" if eigener else "schon zurückgenommen, bleibt"
    if geprueft:
        return "geprüft, bleibt"
    if eigener:
        spalte = CustomFieldInstance.get_value_field_name(zeile.field.data_type)
        setattr(zeile, spalte, None)
        zeile.save(update_fields=[spalte])
    if notiz.deleted_at is None:
        notiz.delete()
    beleg.save(update_fields=["modified"])
    return "zurückgenommen" if eigener or not wert else "nur die Notiz zurückgenommen, der Lohnanteil ist seither geändert"


def laufe():
    gruppen = defaultdict(list)
    zurueck = MODUS == "zuruecknehmen"
    alle = notizen().values_list("document", flat=True) if zurueck else Document.objects.filter(root_document__isnull=True).values_list("pk", flat=True)
    try:
        for nummer in sorted(GENANNT or set(alle)):
            gruppe = nimm_zurueck(nummer) if zurueck else trage_ein(nummer)
            gruppen[gruppe].append(nummer)
            if MODUS != "zeigen" and not gruppe.endswith("bleibt"):
                # Der Lauf dauert, deshalb gleich.
                print(f"Beleg {nummer}: {gruppe}", flush=True)
                apps.mache_sichtbar(nummer)
    finally:
        for gruppe, nummern in sorted(gruppen.items()):
            print(f"{gruppe}: {len(nummern)} (Beleg {', '.join(map(str, nummern))})", flush=True)


FELDER = apps.felder_im_archiv()
if not {LOHN, FACH} <= FELDER.keys():
    raise CommandError(f"Feld „{LOHN}“ oder „{FACH}“ fehlt, zuerst ordnung.sh einrichten")
if MODUS == "eintragen" and not AIConfig().ai_enabled:
    raise CommandError("Claude ist in diesem Archiv nicht eingeschaltet, nichts geändert")
laufe()
