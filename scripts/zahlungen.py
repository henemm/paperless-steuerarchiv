"""Trägt Zahlungsdatum und Zahlungsart sicher zugeordneter Zahlungen am Beleg ein und nimmt sie auf Wunsch zurück. Läuft in Paperless, aufgerufen von abgleich.sh.

Was zusammengehört, steht schon im Plan auf der Standardeingabe (abgleich.py). Gefüllt werden nur vorhandene, leere Felder, die kein Mensch angefasst hat.
Geprüfte Belege bleiben. Eine Notiz hält fest, was eingetragen wurde: Daran erkennt der nächste Lauf, was erledigt ist, und die Rücknahme, was sie leeren darf.
"""

import json
import os
import re
import sys
from collections import defaultdict
from datetime import date, datetime

from django.core.management.base import CommandError
from django.db import transaction

from auditlog.models import LogEntry
from documents.models import CustomFieldInstance, Document, Note
from steuerarchiv_steuerfelder import apps

# Ohne den Wortlaut, denn der könnte aus einem Beleg stammen. Eigene Meldungen gibt Paperless vorher aus.
sys.excepthook = lambda art, *_: print(f"ABGLEICH: Das Schreiben ist gescheitert ({art.__name__})", file=sys.stderr)

MODUS = os.environ["ZAHLUNGEN"]
GENANNT = {int(nummer) for nummer in os.environ.get("ZAHLUNGEN_BELEGE", "").split()}
ANFANG = "Bank: "
DATUM, ART = "Zahlungsdatum", "Zahlungsart"
EINGETRAGEN = re.compile(rf"{ANFANG}(?:{DATUM} (\d\d\.\d\d\.\d{{4}})(?:, | eingetragen))?(?:{ART} ([^;]+?) eingetragen)?")


def lies_plan():
    """Alles vorab gelesen, damit ein unbrauchbarer Plan nichts halb einträgt."""
    try:
        plan = [{**e, "beleg": int(e["beleg"]), "tag": date.fromisoformat(e["tag"]), "wertstellung": e["wertstellung"] and date.fromisoformat(e["wertstellung"]),
                 "herkunft": f"Stufe {e['stufe']}, {e['grund']}", "art": e["art"], "warten": e["warten"]} for e in json.load(sys.stdin)]
    except (KeyError, TypeError, ValueError) as fehler:
        raise CommandError(f"Der Plan ist nicht lesbar ({type(fehler).__name__})") from None
    return {e["beleg"]: e for e in plan if not GENANNT or e["beleg"] in GENANNT}


def sperre(nummer):
    """Der Beleg, seine beiden Felder als Name → Zeile und ob er geprüft ist. Erst der Beleg, dann die Felder, wie überall im Archiv."""
    beleg = Document.objects.select_for_update(of=("self",)).filter(pk=nummer).first()
    zeilen = list(CustomFieldInstance.objects.select_for_update(of=("self",)).select_related("field").filter(document=beleg)) if beleg else []
    felder = {name: z for name in (DATUM, ART) for z in zeilen if z.field_id == FELDER[name].pk}
    return beleg, felder, any(z.value is True and z.field.name.lower() == "geprüft" for z in zeilen)


def notizen(beleg):
    """Die eigenen, auch gelöschte, neueste zuerst. Notizen von Menschen tragen einen Benutzer."""
    return Note.global_objects.filter(document=beleg, user__isnull=True, note__startswith=ANFANG).order_by("-pk")


def von_hand(zeile):
    return LogEntry.objects.get_for_object(zeile).filter(actor__isnull=False).exists()


def setze(zeile, wert):
    spalte = CustomFieldInstance.get_value_field_name(zeile.field.data_type)
    setattr(zeile, spalte, wert)
    zeile.save(update_fields=[spalte])


def trage_ein(nummer, e):
    """Was mit dem Beleg geschieht: die Gruppen für die Zählung und bei einer Änderung ihr Text."""
    beleg, felder, geprueft = sperre(nummer)
    if beleg is None:
        return ["nicht mehr im Archiv"], None
    fruehere = list(notizen(beleg))
    # Auch Zurückgenommenes bleibt es, bis jemand den Beleg ausdrücklich nennt.
    if any(n.deleted_at is None for n in fruehere):
        return ["schon eingetragen"], None
    if fruehere and nummer not in GENANNT:
        return ["zurückgenommen, bleibt"], None
    if geprueft:
        return ["geprüft, bleibt"], None
    if e["warten"]:
        return ["wartet auf weitere Umsätze"], None

    gruppen, neu, offen = [], {}, ""
    for name, wert in ((DATUM, e["tag"]), (ART, e["art"])):
        zeile = felder.get(name)
        if zeile is None:
            gruppen.append(f"{name} fehlt am Beleg, bleibt so")
        elif zeile.value not in (None, ""):
            arten = apps.auswahl(FELDER[ART])
            stimmt = zeile.value == (arten.get(wert) if name == ART else wert) or wert is None and zeile.value != arten.get("Bar")
            # Dann ist es womöglich nicht diese Zahlung, und auch das andere Feld bleibt leer.
            if not stimmt:
                return [f"{name} steht schon da, aber anders, bitte prüfen"], None
            gruppen.append(f"{name} steht schon da")
        elif von_hand(zeile):
            gruppen.append(f"{name} von Hand geleert, bleibt")
        elif name == DATUM and e["wertstellung"]:
            gruppen.append(f"{name} offen, Buchung und Wertstellung in zwei Jahren")
            offen = f"{name} offen, gebucht am {wert:%d.%m.%Y}, Wertstellung {e['wertstellung']:%d.%m.%Y}"
        elif name == ART and wert not in apps.auswahl(FELDER[ART]):
            gruppen.append(f"{name} nicht erkennbar, bleibt leer")
        else:
            neu[name] = wert
    if not neu and not offen:
        return gruppen, None

    getan = ", ".join(f"{name} {wert:%d.%m.%Y}" if name == DATUM else f"{name} {wert}" for name, wert in neu.items())
    text = "; ".join(t for t in (getan and f"{getan} eingetragen", offen) if t) + f" ({e['herkunft']})"
    if MODUS == "eintragen":
        for name, wert in neu.items():
            setze(felder[name], apps.auswahl(FELDER[ART])[wert] if name == ART else wert)
        Note.objects.create(document=beleg, note=f"{ANFANG}{text}.")
        beleg.save(update_fields=["modified"])
    return [*gruppen, *(f"{name} {'eingetragen' if MODUS == 'eintragen' else 'würde eingetragen'}" for name in neu)], text


def nimm_zurueck(nummer):
    beleg, felder, geprueft = sperre(nummer)
    notiz = notizen(beleg).first() if beleg else None
    if notiz is None:
        return ["nicht mehr im Archiv" if beleg is None else "nichts eingetragen"], None
    tag, art = EINGETRAGEN.match(notiz.note).groups()
    soll = {DATUM: tag and datetime.strptime(tag, "%d.%m.%Y").date(), ART: art and apps.auswahl(FELDER[ART]).get(art)}
    eigene = [name for name, z in felder.items() if soll[name] and z.value == soll[name] and not von_hand(z)]
    # Hat ein Mensch die Notiz gelöscht, leert nur ein ausdrücklicher Auftrag die Werte.
    if notiz.deleted_at is not None and not (eigene and nummer in GENANNT):
        return ["Notiz gelöscht, die Werte stehen noch da" if eigene else "schon zurückgenommen"], None
    if geprueft:
        return ["geprüft, bleibt"], None
    for name in eigene:
        setze(felder[name], None)
    if notiz.deleted_at is None:
        notiz.delete()
    beleg.save(update_fields=["modified"])
    geaendert = [name for name, wert in ((DATUM, tag), (ART, art)) if wert and name not in eigene]
    return ["zurückgenommen", *(f"{name} seither geändert, bleibt" for name in geaendert)], f"zurückgenommen: {', '.join(eigene) or 'nur die Notiz'}"


def eingetragene():
    """Belege mit eigener Notiz. Was ein Mensch geprüft hat, ist erledigt."""
    geprueft = CustomFieldInstance.objects.filter(field__name__iexact="geprüft", value_bool=True).values("document")
    return set(Note.objects.filter(user__isnull=True, note__startswith=ANFANG, document__deleted_at__isnull=True).exclude(document__in=geprueft).values_list("document", flat=True))


def laufe():
    gruppen = defaultdict(list)
    if MODUS == "zuruecknehmen":
        nummern = GENANNT or set(Note.global_objects.filter(user__isnull=True, note__startswith=ANFANG).values_list("document", flat=True))
        arbeit = {nummer: lambda n=nummer: nimm_zurueck(n) for nummer in nummern}
    else:
        plan = lies_plan()
        arbeit = {nummer: lambda n=nummer: trage_ein(n, plan[n]) if n in plan else (["keine sichere Zahlung"], None) for nummer in GENANNT or plan}
        # Kam das Geld zurück oder tauchte eine zweite passende Zahlung auf, entscheidet ein Mensch.
        if unsicher := sorted(eingetragene() - set(plan)) if not GENANNT else []:
            gruppen["eingetragen, aber nicht mehr sicher, bitte prüfen"] = unsicher
    for nummer in sorted(arbeit):
        with transaction.atomic():
            namen, aenderung = arbeit[nummer]()
        for name in namen:
            gruppen[name].append(nummer)
        if aenderung:
            print(f"Beleg {nummer}: {aenderung}")
            if MODUS != "zeigen":
                apps.mache_sichtbar(nummer)
    for gruppe, nummern in sorted(gruppen.items()):
        print(f"{gruppe}: {len(nummern)} (Beleg {', '.join(map(str, nummern))})")
    if not gruppen:
        print("Kein Beleg hat eine sichere Zahlung" if MODUS != "zuruecknehmen" else "An keinem Beleg ist etwas eingetragen")


FELDER = apps.felder_im_archiv()
if not {DATUM, ART} <= FELDER.keys():
    raise CommandError(f"Feld „{DATUM}“ oder „{ART}“ fehlt, zuerst ordnung.sh einrichten")
laufe()
