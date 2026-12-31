"""Legt die Ordnung im Archiv an. Läuft in Paperless selbst, aufgerufen von ordnung.sh.

Ergänzt nur, was fehlt. Was es dem Namen nach schon gibt, bleibt genau so, wie es ist.
Die Steuerkategorien sind reine Sortierfächer und sagen nichts über die steuerliche Behandlung.
"""

from django.conf import settings
from django.core.management.base import CommandError
from django.db import transaction
from django.utils.crypto import get_random_string

from documents.models import CustomField, DocumentType, Tag, Workflow, WorkflowAction, WorkflowTrigger

# Paperless lernt aus den bereits eingeordneten Belegen, rein örtlich und ohne KI-Dienst.
LERNEN = Tag.MATCH_AUTO
VON_HAND = Tag.MATCH_NONE

TAGS = [("Haus", LERNEN), ("Steuer", LERNEN), ("für Steuerberater", VON_HAND)]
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
ABLAUF = "Neue Belege: Felder anlegen, ungeprüft"
EINGANG = "Eingang"
ABLAUF_KI = "Neue Belege: Claude prüft die Einordnung"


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


# Ganz oder gar nicht: Ein Abbruch hinterlässt keine halbe Ordnung.
with transaction.atomic():
    for name, zuordnung in TAGS:
        ergaenze(Tag, name, matching_algorithm=zuordnung)
    for name in TYPEN:
        ergaenze(DocumentType, name, matching_algorithm=LERNEN)

    felder = []
    for name, art, auswahl in FELDER:
        feld = ergaenze(CustomField, name, data_type=art, extra_data=zusatz(art, auswahl))
        if feld.data_type != art:
            raise CommandError(f"Das Feld „{feld.name}“ gibt es schon mit anderer Art ({feld.data_type}). Nichts geändert.")
        felder.append(feld)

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

print("Die Ordnung ist eingerichtet.")
