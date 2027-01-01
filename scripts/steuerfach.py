"""Trägt die Steuerkategorie an vorhandenen Belegen nach. Läuft in Paperless selbst, aufgerufen von steuerfach.sh.

Es gilt dieselbe Reihenfolge wie bei neuen Belegen: eindeutige Regeln, Zuordnungsliste, was Claude schon eingetragen hat,
zuletzt Regeln mit allgemeinen Wörtern an Belegen mit dem Schlagwort „Steuer“, die Claude gelesen und offen gelassen hat. Passt nichts davon, bleibt der Beleg.
Jede Änderung steht mit dem alten Wert als Notiz am Beleg. Ein zweiter Lauf ändert nichts mehr.
"""

import os
import re
from collections import Counter

from django.core.management.base import CommandError
from django.db import transaction
from django.utils import timezone

from auditlog.models import LogEntry
from documents.models import CustomFieldInstance, Document, Note, Tag
from steuerarchiv_einordnen.apps import von_hand_geaendert
from steuerarchiv_steuerfelder import apps, pruefen, regeln, zuordnung

SCHREIBEN = os.environ["STEUERFACH"] == "eintragen"
FACH, JAHR = pruefen.FACH, "Steuerjahr"
ANDERES_FACH = re.compile(f"{FACH} offen, unsicher gelesen: (?!{pruefen.UNKLAR})")


def laesst_offen(beleg):
    """Claude war schon an dem Beleg und hat auch unsicher kein anderes Fach gelesen."""
    notizen = list(beleg.notes.filter(note__startswith=apps.NOTIZ).values_list("note", flat=True))
    return bool(notizen) and not any(ANDERES_FACH.search(n) for n in notizen)


def belegdatum(beleg):
    """Das Datum des Belegs. Fand Paperless keines, steht dort der Tag des Einlesens, und der sagt nichts über das Steuerjahr."""
    return None if beleg.created == timezone.localdate(beleg.added) else beleg.created


def felder_von_hand(beleg, zeilen):
    """Nummern der eigenen Felder, die laut Verlauf ein Mensch gefüllt, geändert, geleert oder entfernt hat."""
    verlauf = LogEntry.objects.get_for_model(CustomFieldInstance)
    angefasst = set(verlauf.filter(actor__isnull=False).values_list("object_pk", flat=True))
    nummern = {z.field_id for z in zeilen if str(z.pk) in angefasst}
    # Eine entfernte Zeile gibt es nicht mehr. Zu welchem Beleg und Feld sie gehörte, steht beim Anlegen und Entfernen.
    for angaben in verlauf.filter(object_pk__in=angefasst).exclude(action=LogEntry.Action.UPDATE).values_list("changes", flat=True):
        if str(beleg.pk) in map(str, (angaben or {}).get("document", [])):
            nummern |= {int(n) for n in angaben.get("field", []) if str(n).isdigit()}
    return nummern


def trage_nach(nummer, felder, liste):
    """Was mit dem Beleg geschieht: die Gruppe für die Zählung und bei einer Änderung ihr Text."""
    beleg = Document.objects.select_for_update(of=("self",)).get(pk=nummer)
    zeilen = list(CustomFieldInstance.objects.select_for_update(of=("self",)).select_related("field").filter(document=beleg))
    werte = {z.field_id: apps.lesbar(z) for z in zeilen if z.value not in (None, "")}
    text = beleg.get_effective_content() or ""
    gelesen = regeln.lies(text, belegdatum(beleg))
    wer, art = (getattr(angabe, "name", None) for angabe in (beleg.correspondent, beleg.document_type))
    hat_steuer = beleg.tags.filter(name__iexact="Steuer").exists()
    (regel, eindeutig), alt = regeln.kategorie(text), werte.get(felder[FACH].pk)
    gelistet = None if eindeutig else zuordnung.fach(liste, wer, art, text)
    # Ein allgemeines Wort füllt nur, was offen ist, oder bestätigt, was schon dasteht.
    passt = eindeutig or hat_steuer and (alt == regel or alt in (None, pruefen.UNKLAR) and laesst_offen(beleg))
    fach = gelistet or (regel if passt else None)
    if not fach:
        bleibt = alt if alt == pruefen.UNKLAR else "das bisherige Fach" if alt else "leer"
        return f"keine Regel und kein Eintrag passt, es bleibt {bleibt}", None
    if fach not in apps.auswahl(felder[FACH]):
        return "Fach steht im Archiv nicht zur Wahl", None

    von_hand = felder_von_hand(beleg, zeilen)
    neu = {FACH: fach} if fach != alt else {}
    # Ließ Claude das Jahr offen, bleibt es das wie bei einem neuen Beleg.
    jahr_offen = beleg.notes.filter(note__startswith=apps.NOTIZ, note__contains=f"{JAHR} offen").exists()
    if JAHR in felder and felder[JAHR].pk not in werte and felder[JAHR].pk not in von_hand and not jahr_offen:
        gezahlt = werte.get(felder["Zahlungsdatum"].pk) if "Zahlungsdatum" in felder else None
        jahr = int(gezahlt[:4]) if gezahlt else gelesen.get(JAHR)
        neu |= {JAHR: jahr} if jahr else {}
    if not neu and hat_steuer:
        return "stimmt schon", None
    if any(z.value is True and z.field.name.lower() == "geprüft" for z in zeilen):
        return "geprüft, bleibt", None
    if felder[FACH].pk in von_hand or not hat_steuer and "tags" in von_hand_geaendert(beleg):
        return "von Hand geändert, bleibt", None

    teile = [f"{FACH} {fach}{' laut Liste' if gelistet else ''}, vorher {alt or 'leer'}"] if FACH in neu else []
    teile += [] if hat_steuer else ["Schlagwort „Steuer“ ergänzt"]
    teile += [f"{JAHR} {neu[JAHR]}"] if JAHR in neu else []
    if SCHREIBEN:
        apps.ist_steuerbeleg(beleg, fach, False)
        for name, wert in neu.items():
            spalte = CustomFieldInstance.get_value_field_name(felder[name].data_type)
            wert = apps.auswahl(felder[name])[wert] if name == FACH else wert
            CustomFieldInstance.objects.update_or_create(document=beleg, field=felder[name], defaults={spalte: wert})
        # Ein anderer Anfang als beim Lesen durch Claude, sonst gälte ein noch offener Beleg als gelesen.
        Note.objects.create(document=beleg, note=f"Steuerfach nachgetragen: {'; '.join(teile)}.")
        beleg.save(update_fields=["modified"])
    return "eingetragen" if SCHREIBEN else "würde geändert", "; ".join(teile)


def laufe():
    felder = apps.felder_im_archiv()
    if FACH not in felder or not Tag.objects.filter(name__iexact="Steuer").exists():
        raise CommandError("Feld „Steuerkategorie“ oder Schlagwort „Steuer“ fehlt, zuerst ordnung.sh einrichten")
    try:
        liste = zuordnung.lade()
    except (OSError, ValueError) as fehler:
        raise CommandError(f"Zuordnungsliste nicht lesbar, nichts geändert: {fehler}") from None
    if unbekannt := {e["fach"] for e in liste} - apps.auswahl(felder[FACH]).keys():
        raise CommandError(f"Zuordnungsliste nennt unbekannte Fächer, nichts geändert: {', '.join(sorted(unbekannt))}")
    gruppen = Counter()
    for nummer in Document.objects.filter(root_document__isnull=True).order_by("pk").values_list("pk", flat=True):
        with transaction.atomic():
            gruppe, aenderung = trage_nach(nummer, felder, liste)
        gruppen[gruppe] += 1
        if aenderung:
            print(f"Beleg {nummer}: {aenderung}")
            if SCHREIBEN:
                apps.mache_sichtbar(nummer)
    print(f"Einträge in der Zuordnungsliste: {len(liste)}")
    for gruppe, anzahl in sorted(gruppen.items()):
        print(f"{gruppe}: {anzahl}")


laufe()
