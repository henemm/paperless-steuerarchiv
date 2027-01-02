"""Trägt „Person“ an vorhandenen Belegen nach. Läuft in Paperless selbst, aufgerufen von personen.sh.

Es gilt dieselbe Reihenfolge wie bei neuen Belegen: Zuordnungsliste, sonst Claude und die Namen im Beleg, und nur wenn sie
sich nicht widersprechen. Claude bekommt dieselbe Frage wie dort, verwendet wird nur „Person“. Das Ergebnis steht als Notiz
am Beleg, auch wenn das Feld leer bleibt. Wer schon eine hat, wird nicht noch einmal gefragt, außer seine Nummer ist genannt.
"""

import os
from collections import defaultdict

from django.core.management.base import CommandError
from django.db import transaction
from django.db.models import Q

from documents.models import CustomFieldInstance, Document, Note
from paperless.config import AIConfig
from steuerarchiv_steuerfelder import apps, person, pruefen

SCHREIBEN = os.environ["PERSONEN"] == "eintragen"
GENANNT = {int(nummer) for nummer in os.environ.get("PERSONEN_BELEGE", "").split()}
FACH, PERSON = pruefen.FACH, pruefen.PERSON
NOTIZ = "Nachtrag: "
SCHON_GELESEN = Q(note__startswith=f"{NOTIZ}{PERSON} ") | Q(note__startswith=apps.NOTIZ, note__contains=f"{PERSON} ")
# So viele Störungen hintereinander liegen nicht mehr am einzelnen Beleg.
STOERUNGEN = 3
GESTOERT = "offen, Claude war nicht erreichbar"


def sieh_an(nummer, felder, einstellung, sperren=False):
    """Der Beleg, wen Liste und Namen nennen, die Zeile des Felds, und der Grund, falls der Beleg bleibt, wie er ist."""
    belege, zeilen = Document.objects, CustomFieldInstance.objects
    if sperren:
        belege, zeilen = (m.select_for_update(of=("self",)) for m in (belege, zeilen))
    beleg = belege.filter(pk=nummer, root_document__isnull=True).first()
    if beleg is None:
        return None, None, None, None, "nicht im Archiv"
    zeilen = {z.field_id: z for z in zeilen.select_related("field").filter(document=beleg)}
    zeile, fach = zeilen.get(felder[PERSON].pk), zeilen.get(felder[FACH].pk)
    grund = None
    if not fach or not fach.value:
        grund = "ohne Steuerkategorie, bleibt"
    elif zeile and zeile.value:
        grund = "hat schon eine Person, bleibt"
    elif any(z.value is True and z.field.name.lower() == "geprüft" for z in zeilen.values()):
        grund = "geprüft, bleibt"
    elif felder[PERSON].pk in apps.felder_von_hand(beleg, zeilen.values()):
        grund = "von Hand geleert, bleibt"
    elif nummer not in GENANNT and beleg.notes.filter(SCHON_GELESEN).exists():
        grund = "schon gelesen und offen, bleibt"
    if grund:
        return beleg, None, None, zeile, grund
    return beleg, *apps.genannte(beleg, einstellung, apps.lesbar(fach)), zeile, None


def trage_ein(nummer, felder, einstellung, antwort):
    """Sieht noch einmal nach, denn während Claude las, kann ein Mensch etwas geändert haben. Gibt die Gruppe zurück."""
    with transaction.atomic():
        beleg, liste, regel, zeile, grund = sieh_an(nummer, felder, einstellung, sperren=True)
        if grund:
            return grund
        if antwort is None and not liste:
            return "während des Laufs geändert, bitte noch einmal aufrufen"
        wahl = apps.auswahl(felder[PERSON])
        neu, notiz = pruefen.wem(liste, regel, antwort or {}, None, wahl, False)
        if wer := neu.get(PERSON):
            spalte = CustomFieldInstance.get_value_field_name(felder[PERSON].data_type)
            if zeile:
                setattr(zeile, spalte, wahl[wer])
                zeile.save(update_fields=[spalte])
            elif not CustomFieldInstance.objects.get_or_create(document=beleg, field=felder[PERSON], defaults={spalte: wahl[wer]})[1]:
                return "hat schon eine Person, bleibt"
            notiz = notiz or [f"{PERSON} {wer}{' laut Liste' if liste else ''}"]
        Note.objects.create(document=beleg, note=f"{NOTIZ}{'; '.join(notiz)}.")
        beleg.save(update_fields=["modified"])
    if not wer:
        return "bleibt leer, der Grund steht als Notiz am Beleg"
    return f"eingetragen, {'laut Liste' if liste else 'Regeln und Claude lesen dieselbe Person' if regel else 'nur Claude findet jemanden'}"


def lies(beleg, text, felder, einstellung, gestoert):
    """Claudes Antwort, oder die Gruppe, falls keine kam. Nur wenn Claude antwortet, endet eine Reihe von Störungen."""
    ausgestellt = apps.belegdatum(beleg)
    gelesen, wahl = apps.vorbereitet(text, ausgestellt, felder, einstellung)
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


def bearbeite(nummer, felder, einstellung, gestoert):
    beleg, liste, regel, _, grund = sieh_an(nummer, felder, einstellung)
    text = (beleg.get_effective_content() or "").strip() if beleg else ""
    if grund or not liste and not text:
        return grund or "ohne Text, bleibt"
    if not SCHREIBEN:
        return "würde eingetragen, laut Liste" if liste else f"Claude würde gefragt, die Regeln finden {'jemanden' if regel else 'niemanden'}"
    antwort = None
    if not liste:
        antwort, gruppe = lies(beleg, text, felder, einstellung, gestoert)
        if gruppe:
            return gruppe
    return trage_ein(nummer, felder, einstellung, antwort)


def lade():
    felder = apps.felder_im_archiv()
    if not {FACH, PERSON} <= felder.keys():
        raise CommandError("Feld „Person“, „Steuerkategorie“ oder personen.json fehlt, zuerst beides anlegen und ordnung.sh einrichten")
    try:
        einstellung = person.lade()
    except (OSError, ValueError) as fehler:
        raise CommandError(f"personen.json nicht lesbar, nichts geändert: {fehler}") from None
    if not set(person.auswahl(einstellung)) <= apps.auswahl(felder[PERSON]).keys():
        raise CommandError("In der Auswahl von „Person“ fehlt jemand aus personen.json, nichts geändert")
    if SCHREIBEN and not AIConfig().ai_enabled:
        raise CommandError("Claude ist in diesem Archiv nicht eingeschaltet, nichts geändert")
    return felder, einstellung


def laufe():
    felder, einstellung = lade()
    gruppen, gestoert, ende = defaultdict(list), [], None
    alle = Document.objects.filter(root_document__isnull=True).order_by("pk").values_list("pk", flat=True)
    for nummer in sorted(GENANNT) or list(alle):
        gruppe = "offen, unerwarteter Fehler"
        try:
            gruppe = bearbeite(nummer, felder, einstellung, gestoert)
            if gruppe.startswith(("eingetragen", "bleibt leer")):
                apps.mache_sichtbar(nummer)
        except Exception as fehler:
            # Das liegt an Programm oder Archiv, den anderen Belegen ginge es ebenso. Die Meldung selbst könnte Namen nennen.
            ende = f"Unerwarteter Fehler bei Beleg {nummer} ({type(fehler).__name__}), angehalten"
        gruppen[gruppe].append(nummer)
        if SCHREIBEN and not gruppe.endswith("bleibt"):
            # Der Lauf dauert, deshalb gleich.
            print(f"Beleg {nummer}: {gruppe}", flush=True)
        if len(gestoert) == STOERUNGEN:
            ende = "Claude ist nicht erreichbar, angehalten. Ein neuer Aufruf macht dort weiter"
        if ende:
            break
    for gruppe, nummern in sorted(gruppen.items()):
        print(f"{gruppe}: {len(nummern)} (Beleg {', '.join(map(str, nummern))})")
    if not ende and GESTOERT in gruppen:
        ende = "Claude war nicht bei jedem Beleg erreichbar. Ein neuer Aufruf holt die offenen nach"
    if ende:
        raise CommandError(ende)


laufe()
