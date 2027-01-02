"""Legt die Ordnung im Archiv an. Läuft in Paperless selbst, aufgerufen von ordnung.sh.

Ergänzt nur, was fehlt. Was es dem Namen nach schon gibt, bleibt genau so, wie es ist.
Die Steuerkategorien sind reine Sortierfächer und sagen nichts über die steuerliche Behandlung.
"""

import json

from django.conf import settings
from django.contrib.auth.models import User
from django.core.management.base import CommandError
from django.db import transaction
from django.db.models import Q
from django.utils.crypto import get_random_string

from steuerarchiv_steuerfelder import person, pruefen

from documents.models import (
    CustomField, CustomFieldInstance, Document, DocumentType, SavedView, SavedViewFilterRule, Tag, Workflow, WorkflowAction, WorkflowTrigger,
)

# Paperless lernt aus den bereits eingeordneten Belegen, rein örtlich und ohne KI-Dienst.
LERNEN = Tag.MATCH_AUTO
VON_HAND = Tag.MATCH_NONE

TAGS = [("Haus", LERNEN), ("Steuer", LERNEN), ("für Steuerberater", VON_HAND), ("erledigt", VON_HAND)]
TYPEN = ["Rechnung", "Vertrag", "Bescheid", "Bescheinigung", "Steuererklärung", "Wartungsprotokoll", "Sonstiges"]
KATEGORIEN = [
    "Einkommen und Lohn",
    "Arbeit",
    "Handwerker und Haushaltshilfe",
    "Energetische Sanierung",
    "Versicherung und Vorsorge",
    "Gesundheit",
    "Spenden",
    "Kapitalerträge",
    "Beteiligungen",
    "Vermietung",
    "Kinder",
    "Sonstiges oder unklar",
]
ZAHLUNGSARTEN = ["Überweisung", "Lastschrift", "Karte", "Onlinedienst", "Bar", "Sonstiges"]
GEPRUEFT = "geprüft"
FELDER = [
    ("Steuerjahr", "integer", None),
    ("Steuerkategorie", "select", KATEGORIEN),
    ("Betrag", "monetary", None),
    ("Lohnanteil", "monetary", None),
    ("Zahlungsdatum", "date", None),
    ("Zahlungsart", "select", ZAHLUNGSARTEN),
    ("Frist", "date", None),
    (GEPRUEFT, "boolean", None),
]
# Nur mit Claude. Die Namen stehen auch in sperre/apps.py.
HINWEIS, ANTWORT = "Hinweis an Claude", "Antwort von Claude"
# Nur, wenn konfiguration/steuerfach/personen.json sagt, wer im Haushalt lebt.
PERSON = "Person"
# Damit beginnt eine Antwort, in der Claude etwas fragt. Die Oberfläche kennt den Vergleich „beginnt mit“ nicht.
RUECKFRAGE = "Rückfrage:"
ABLAUF = "Neue Belege: Felder anlegen, ungeprüft"
EINGANG = "Eingang"
ABLAUF_KI = "Neue Belege: Claude prüft die Einordnung"
# Arten der Filterregeln, wie die Oberfläche von Paperless sie kennt.
IM_EINGANG, MIT_TAG, OHNE_TAG, SUCHE, FELDABFRAGE = 5, 6, 17, 20, 42
BIS_60_TAGE, SEIT_30_TAGEN = ("lte", "in 60 days"), ("gte", "30 days ago")


def zusatz(art, auswahl):
    if art == "monetary":
        return {"default_currency": "EUR"}
    if art == "select":
        return {"select_options": [{"id": get_random_string(16), "label": text} for text in auswahl]}
    return None


def ergaenze(modell, name, **werte):
    """Gibt den Eintrag zurück und legt ihn an, wenn es keinen mit diesem Namen gibt."""
    eintrag = modell.objects.filter(name__iexact=name).first()
    if eintrag is None:
        eintrag = modell.objects.create(name=name, **werte)
        print(f"neu: {name}")
    return eintrag


def lege_feld_an(name, art, auswahl=None):
    feld = ergaenze(CustomField, name, data_type=art, extra_data=zusatz(art, auswahl))
    if feld.data_type != art:
        raise CommandError(f"Das Feld „{feld.name}“ gibt es schon mit anderer Art ({feld.data_type}). Nichts geändert.")
    return feld


def lege_nachtraeglich_an(*felder):
    """Auch vorhandene Belege bekommen sie, aber nur beim Anlegen: Was jemand danach wegnimmt, bleibt weg."""
    neu = [name for name, *_ in felder if not CustomField.objects.filter(name__iexact=name).exists()]
    felder = {name: lege_feld_an(name, *art) for name, *art in felder}
    for name in neu:
        for aktion in WorkflowAction.objects.filter(workflows__name__iexact=ABLAUF, type=WorkflowAction.WorkflowActionType.ASSIGNMENT):
            aktion.assign_custom_fields.add(felder[name])
        # Auch im Papierkorb, denn von dort kommen Belege zurück. So angelegt steht es nicht als Änderung im Verlauf.
        belege = Document.global_objects.filter(root_document=None)
        CustomFieldInstance.objects.bulk_create([CustomFieldInstance(document=beleg, field=felder[name]) for beleg in belege.only("pk")])
    return list(felder.values())


def feld_ist(feld, *bedingungen):
    # Über die Nummer des Felds, mit dem Namen bliebe der Filter in der Oberfläche leer.
    return (FELDABFRAGE, json.dumps(["AND", [[feld.pk, vergleich, wert] for vergleich, wert in bedingungen]]))


def stelle_fristen_um(feld):
    """Die Ansicht zeigte früher auch alles längst Überschrittene. Ein selbst geänderter Filter bleibt, wie er ist."""
    frueher = json.loads(feld_ist(feld, BIS_60_TAGE)[1])
    for regel in SavedViewFilterRule.objects.filter(saved_view__name__iexact=FRISTEN, rule_type=FELDABFRAGE):
        try:
            unveraendert = json.loads(regel.value or "") == frueher
        except ValueError:
            unveraendert = False
        if unveraendert:
            regel.value = feld_ist(feld, BIS_60_TAGE, SEIT_30_TAGEN)[1]
            regel.save(update_fields=["value"])
            print(f"umgestellt: {FRISTEN}, höchstens 30 Tage überschritten")


def lege_ansichten_an(felder, tags):
    feld = {eintrag.name.lower(): eintrag for eintrag in felder}
    spalte = {name: f"custom_field_{eintrag.pk}" for name, eintrag in feld.items()}
    # Name: Filterregeln, Spalten, Sortierung, absteigend
    inhalt = {
        FRISTEN: ([feld_ist(feld["frist"], BIS_60_TAGE, SEIT_30_TAGEN), (OHNE_TAG, str(tags["erledigt"].pk))],
                  [spalte["frist"], "title", "correspondent"], spalte["frist"], False),
        PRUEFEN: ([(IM_EINGANG, "true")], ["created", "title", "correspondent"], "created", True),
        STEUER: ([feld_ist(feld["steuerjahr"], ("exact", STEUERJAHR))],
                 ["title", spalte["steuerkategorie"], spalte["betrag"]], "created", True),
        BERATER: ([(MIT_TAG, str(tags["für Steuerberater"].pk))], ["created", "title", spalte["betrag"]], "created", True),
        LUECKEN: ([(SUCHE, "(NOT correspondent:*) OR (NOT document_type:*)")],
                  ["created", "title", "correspondent", "documenttype"], "created", True),
    }
    if ANTWORT.lower() in feld:
        antwort = ANTWORT.lower()
        inhalt[RUECKFRAGEN] = [feld_ist(feld[antwort], ("icontains", RUECKFRAGE))], ["created", "title", spalte[antwort]], "created", True
    faecher = (feld["steuerkategorie"].extra_data or {}).get("select_options", [])
    if handwerk := next((fach["id"] for fach in faecher if fach["label"] == pruefen.HANDWERK), None):
        lohn = feld["lohnanteil"].pk
        ohne = ["OR", [[lohn, "exists", False], [lohn, "isnull", True]]]
        abfrage = json.dumps(["AND", [[feld["steuerkategorie"].pk, "exact", handwerk], ohne]])
        inhalt[OHNE_LOHN] = [(FELDABFRAGE, abfrage)], ["created", "title", "correspondent", spalte["betrag"]], "created", True
    stelle_fristen_um(feld["frist"])
    for name in ANSICHTEN:
        if name not in inhalt or SavedView.objects.filter(name__iexact=name).exists():
            continue
        regeln, spalten, sortierung, absteigend = inhalt[name]
        ansicht = SavedView.objects.create(name=name, display_mode="table", display_fields=spalten,
                                           sort_field=sortierung, sort_reverse=absteigend)
        for art, wert in regeln:
            SavedViewFilterRule.objects.create(saved_view=ansicht, rule_type=art, value=wert)
        print(f"neu: {name}")


try:
    haushalt = person.lade()
except (OSError, ValueError) as grund:
    raise CommandError(f"Die Einstellung personen.json ist fehlerhaft: {grund}. Nichts geändert.")

# Ganz oder gar nicht: Ein Abbruch hinterlässt keine halbe Ordnung.
with transaction.atomic():
    tags = {name: ergaenze(Tag, name, matching_algorithm=zuordnung) for name, zuordnung in TAGS}
    for name in TYPEN:
        ergaenze(DocumentType, name, matching_algorithm=LERNEN)

    felder = [lege_feld_an(name, art, auswahl) for name, art, auswahl in FELDER]

    if not Workflow.objects.filter(name__iexact=ABLAUF).exists():
        ausloeser = WorkflowTrigger.objects.create(type=WorkflowTrigger.WorkflowTriggerType.DOCUMENT_ADDED)
        geprueft = next(feld for feld in felder if feld.name.lower() == GEPRUEFT)
        aktion = WorkflowAction.objects.create(
            type=WorkflowAction.WorkflowActionType.ASSIGNMENT,
            assign_custom_fields_values={str(geprueft.pk): False},
        )
        aktion.assign_custom_fields.set(felder)
        ablauf = Workflow.objects.create(name=ABLAUF, order=0, enabled=True)
        ablauf.triggers.add(ausloeser)
        ablauf.actions.add(aktion)
        print(f"neu: {ABLAUF}")

    # Paperless lernt nur aus Belegen ohne Eingangs-Schlagwort, und nur Claude nimmt es weg (einordnen/apps.py).
    # Ohne Claude lernte es also nichts mehr.
    if settings.AI_ENABLED:
        if not Tag.objects.filter(is_inbox_tag=True).exists():
            if Tag.objects.filter(name__iexact=EINGANG).exists():
                raise CommandError(f"Das Schlagwort „{EINGANG}“ gibt es schon, aber ohne die Einstellung „Posteingangs-Tag“. "
                                   "Bitte einschalten oder das Schlagwort umbenennen. Nichts geändert.")
            ergaenze(Tag, EINGANG, matching_algorithm=VON_HAND, is_inbox_tag=True)
        if not Workflow.objects.filter(name__iexact=ABLAUF_KI).exists():
            # Neu entstehen dürfen dabei nur Absender, dafür sorgt einordnen/apps.py.
            aktion = WorkflowAction.objects.create(
                type=WorkflowAction.WorkflowActionType.APPLY_AI_SUGGESTIONS,
                ai_suggestion_fields=["title", "created", "correspondent", "document_type", "tags"],
                ai_create_missing=True,
                ai_overwrite_existing=True,
            )
            ablauf = Workflow.objects.create(name=ABLAUF_KI, order=2, enabled=True)
            ablauf.triggers.add(WorkflowTrigger.objects.create(type=WorkflowTrigger.WorkflowTriggerType.DOCUMENT_ADDED))
            ablauf.actions.add(aktion)
            print(f"neu: {ABLAUF_KI}")
        felder += lege_nachtraeglich_an((HINWEIS, "longtext"), (ANTWORT, "longtext"))
    if haushalt:
        felder += lege_nachtraeglich_an((PERSON, "select", person.auswahl(haushalt)))
        # Ein vertipptes Fach passte nie, ohne dass es jemand merkt.
        kategorie = next(feld for feld in felder if feld.name.lower() == "steuerkategorie")
        bekannt = {person.schlicht(wahl["label"]) for wahl in kategorie.extra_data["select_options"]}
        for fach in {e["fach"] for e in haushalt["zuordnung"] if "fach" in e and person.schlicht(e["fach"]) not in bekannt}:
            print(f"Achtung: personen.json nennt die Steuerkategorie „{fach}“, die es im Archiv nicht gibt.")

    lege_ansichten_an(felder, tags)
    zeige_ansichten(User.objects.filter(groups__name="alltag"))
    # Auch Verwalter: Wer allein mit dem Archiv arbeitet, hat oft nur dieses Konto.
    zeige_vorschlaege(User.objects.filter(Q(is_superuser=True) | Q(groups__name="alltag")).distinct())

print("Die Ordnung ist eingerichtet.")
