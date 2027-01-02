"""Trägt den Lohnanteil an vorhandenen Handwerkerrechnungen nach und nimmt ihn auf Wunsch zurück. Läuft in Paperless, aufgerufen von lohnanteil.sh.

Es gilt dasselbe wie bei neuen Belegen (pruefen.lohnanteil): erst die Regeln, auch für die Positionen der Rechnung, Claude liest nach, was sie nicht
finden, und ein Widerspruch lässt das Feld leer. Claude bekommt dieselbe Frage wie dort, verwendet wird nur, was den Lohnanteil betrifft. Die Notiz hält das Ergebnis fest: Daran erkennt der nächste
Lauf, was schon gelesen ist, und die Rücknahme, was sie leeren darf.
"""

import os
import re
import sys
from collections import defaultdict

from auditlog.models import LogEntry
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
GELEERT = re.compile(rf"{ANFANG}geleert, vorher ([\d.]+,\d\d) €")
# So viele Störungen hintereinander liegen nicht mehr am einzelnen Beleg.
STOERUNGEN = 3
GESTOERT = "offen, Claude war nicht erreichbar"


def notizen(**filter):
    """Die eigenen, auch gelöschte, neueste zuerst. Notizen von Menschen tragen einen Benutzer."""
    return Note.global_objects.filter(user__isnull=True, note__startswith=ANFANG, **filter).order_by("-pk")


def sieh_an(nummer):
    """Sperrt erst den Beleg, dann seine Felder, wie überall im Archiv. Dazu das Feld „Lohnanteil“ und ob der Beleg geprüft ist."""
    beleg = Document.objects.select_for_update(of=("self",)).filter(pk=nummer, root_document__isnull=True).first()
    zeilen = list(CustomFieldInstance.objects.select_for_update(of=("self",)).select_related("field").filter(document=beleg)) if beleg else []
    zeile = next((z for z in zeilen if z.field_id == FELDER[LOHN].pk), None)
    return beleg, zeilen, zeile, any(z.value is True and z.field.name.lower() == "geprüft" for z in zeilen)


def von_hand(beleg, zeilen):
    return FELDER[LOHN].pk in apps.felder_von_hand(beleg, zeilen)


def geleert(zeile):
    """Ob hier schon einmal ein Wert stand. Leert ihn Claude auf einen Hinweis hin, steht im Verlauf kein Mensch."""
    spalte = CustomFieldInstance.get_value_field_name(zeile.field.data_type)
    verlauf = LogEntry.objects.get_for_object(zeile).filter(action=LogEntry.Action.UPDATE).values_list("changes", flat=True)
    return any((angaben or {}).get(spalte, [None])[-1] == "None" for angaben in verlauf)


def betrag(treffer):
    return treffer and treffer[1].replace(".", "").replace(",", ".")


def offen(nummer):
    """Der Beleg mit seinen Feldern, und der Grund, falls er bleibt, wie er ist."""
    beleg, zeilen, zeile, geprueft = sieh_an(nummer)
    grund = None
    if beleg is None:
        grund = "nicht im Archiv"
    elif next((apps.lesbar(z) for z in zeilen if z.field_id == FELDER[FACH].pk and z.value), None) != pruefen.HANDWERK:
        grund = f"nicht im Fach „{pruefen.HANDWERK}“, bleibt"
    elif zeile and zeile.value:
        grund = "hat schon einen Lohnanteil, bleibt"
    elif geprueft:
        grund = "geprüft, bleibt"
    elif (notiz := notizen(document=nummer, deleted_at__isnull=True).first()) and GELEERT.match(notiz.note):
        grund = "auf Auftrag geleert, bleibt"
    elif nummer not in GENANNT and notizen(document=nummer).exists():
        grund = "schon gelesen oder zurückgenommen, bleibt"
    elif von_hand(beleg, zeilen):
        grund = "von Hand geleert, bleibt"
    elif nummer not in GENANNT and zeile and geleert(zeile):
        grund = "früher geleert, bleibt"
    elif not (beleg.get_effective_content() or "").strip():
        grund = "ohne Text, bleibt"
    return beleg, zeilen, grund


def lies(beleg, gestoert):
    """Claudes Antwort, oder die Gruppe, falls keine kam. Nur wenn Claude antwortet, endet eine Reihe von Störungen."""
    text, ausgestellt = beleg.get_effective_content().strip(), apps.belegdatum(beleg)
    gelesen, wahl = apps.vorbereitet(text, ausgestellt, FELDER, None)
    antwort = gruppe = None
    try:
        antwort = apps.frage(text, ausgestellt, gelesen, *wahl)
    except Exception as fehler:
        if apps.geht_spaeter(fehler):
            gestoert.append(beleg.pk)
            return None, GESTOERT
        gruppe = f"offen, keine brauchbare Antwort ({type(fehler).__name__})"
    gestoert.clear()
    return antwort, gruppe


def loesche(nummer):
    for notiz in notizen(document=nummer, deleted_at__isnull=True):
        notiz.delete()


def trage_ein(nummer, gestoert):
    with transaction.atomic():
        beleg, _, grund = offen(nummer)
    if grund:
        return grund
    if MODUS == "zeigen":
        neu, notiz = pruefen.lohnanteil(beleg.get_effective_content(), {}, None, False, True)
        return "die Regeln finden einen Lohnanteil" if neu else f"die Regeln finden keinen: {notiz[0].removeprefix(f'{LOHN} offen, ')}"
    antwort, gruppe = lies(beleg, gestoert)
    if gruppe:
        return gruppe
    with transaction.atomic():
        # Während Claude las, kann ein Mensch etwas geändert haben.
        beleg, zeilen, grund = offen(nummer)
        if grund:
            return grund
        neu, notiz = pruefen.lohnanteil(beleg.get_effective_content(), antwort, None, False, True)
        if wert := neu.get(LOHN):
            apps.schreibe(beleg, FELDER[LOHN], zeilen, wert)
            notiz = notiz or [f"{LOHN} {pruefen.zeige(LOHN, wert)}"]
        loesche(nummer)
        Note.objects.create(document=beleg, note=f"Nachtrag: {'; '.join(notiz)}.")
        beleg.save(update_fields=["modified"])
    return "eingetragen" if wert else "bleibt leer, der Grund steht als Notiz am Beleg"


@transaction.atomic
def leere(nummer):
    """Nimmt einer Übersicht oder mehreren Rechnungen in einem Beleg den Lohnanteil. Der alte Wert steht in der Notiz, zuruecknehmen trägt ihn wieder ein."""
    beleg, zeilen, zeile, geprueft = sieh_an(nummer)
    if beleg is None:
        return "nicht im Archiv"
    if not (zeile and zeile.value):
        return "ohne Lohnanteil, bleibt"
    if geprueft:
        return "geprüft, bleibt"
    if von_hand(beleg, zeilen):
        return "von Hand eingetragen, bleibt"
    if notizen(document=nummer, note__regex=WERT.pattern, deleted_at__isnull=True).exists():
        return "vom Nachtrag eingetragen, dafür gibt es zuruecknehmen, bleibt"
    grund = lohn.ausschluss(lohn.aufgeteilt(beleg.get_effective_content() or ""))
    if grund not in (lohn.MEHRERE, lohn.UEBERSICHT):
        return "weder Übersicht noch mehrere Rechnungen, bleibt"
    alt = pruefen.zeige(LOHN, apps.lesbar(zeile))
    setze(zeile, None)
    loesche(nummer)
    Note.objects.create(document=beleg, note=f"{ANFANG}geleert, vorher {alt}: {grund}.")
    beleg.save(update_fields=["modified"])
    return "geleert, der alte Wert steht als Notiz am Beleg"


def setze(zeile, wert):
    spalte = CustomFieldInstance.get_value_field_name(zeile.field.data_type)
    setattr(zeile, spalte, wert)
    zeile.save(update_fields=[spalte])


@transaction.atomic
def nimm_zurueck(nummer):
    beleg, zeilen, zeile, geprueft = sieh_an(nummer)
    notiz = notizen(document=nummer).first() if beleg else None
    if notiz is None:
        return "nichts nachgetragen, bleibt" if beleg else "nicht im Archiv"
    wert, vorher = betrag(WERT.match(notiz.note)), betrag(GELEERT.match(notiz.note))
    steht = apps.lesbar(zeile) if zeile and zeile.value else None
    eigener = (wert or vorher) and zeile and steht == wert and not von_hand(beleg, zeilen)
    # Hat ein Mensch die Notiz gelöscht, ändert nur ein ausdrücklicher Auftrag den Wert.
    if notiz.deleted_at is not None and not (eigener and nummer in GENANNT):
        return "Notiz gelöscht, der Lohnanteil bleibt" if eigener else "schon zurückgenommen, bleibt"
    if geprueft:
        return "geprüft, bleibt"
    if eigener:
        setze(zeile, vorher and f"EUR{vorher}")
    loesche(nummer)
    beleg.save(update_fields=["modified"])
    return "zurückgenommen" if eigener or not (wert or vorher) else "nur die Notiz zurückgenommen, der Lohnanteil ist seither geändert"


def laufe():
    gruppen, gestoert = defaultdict(list), []
    zurueck = MODUS == "zuruecknehmen"
    alle = notizen().values_list("document", flat=True) if zurueck else Document.objects.filter(root_document__isnull=True).values_list("pk", flat=True)
    try:
        for nummer in sorted(GENANNT or set(alle)):
            gruppe = nimm_zurueck(nummer) if zurueck else leere(nummer) if MODUS == "leeren" else trage_ein(nummer, gestoert)
            gruppen[gruppe].append(nummer)
            if MODUS != "zeigen" and not gruppe.endswith("bleibt"):
                # Der Lauf dauert, deshalb gleich.
                print(f"Beleg {nummer}: {gruppe}", flush=True)
            if gruppe.startswith(("eingetragen", "bleibt leer", "zurückgenommen", "nur die Notiz", "geleert")):
                apps.mache_sichtbar(nummer)
            if len(gestoert) == STOERUNGEN:
                raise CommandError("Claude ist nicht erreichbar, angehalten. Ein neuer Aufruf macht dort weiter")
    finally:
        for gruppe, nummern in sorted(gruppen.items()):
            print(f"{gruppe}: {len(nummern)} (Beleg {', '.join(map(str, nummern))})", flush=True)
    if GESTOERT in gruppen:
        raise CommandError("Claude war nicht bei jedem Beleg erreichbar. Ein neuer Aufruf holt die offenen nach")


FELDER = apps.felder_im_archiv()
if not {LOHN, FACH} <= FELDER.keys():
    raise CommandError(f"Feld „{LOHN}“ oder „{FACH}“ fehlt, zuerst ordnung.sh einrichten")
if MODUS == "eintragen" and not AIConfig().ai_enabled:
    raise CommandError("Claude ist in diesem Archiv nicht eingeschaltet, nichts geändert")
laufe()
