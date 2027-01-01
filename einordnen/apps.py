"""Lässt Claude prüfen und ergänzen, was die Regeln von Paperless eingetragen haben. Läuft in Paperless selbst.

Ersetzt, was die eingebaute Aktion „KI-Vorschläge anwenden“ mit einem Beleg macht. Von Haus aus kennt sie weder die
Werte der Regeln noch alle vorhandenen Arten, zeigt Abweichungen nicht an, gibt nach drei Versuchen auf und lässt Paperless
aus Ungeprüftem lernen. Die geprüfte Version von Paperless steht in sperre/apps.py, ohne sie startet Paperless nicht.

Der erste Durchgang sieht die Werte der Regeln nicht. Stimmt er mit ihnen überein, ist der Beleg fertig. Sonst prüft ein
zweiter mit Blick auf die Regeln, und sein Ergebnis gilt. Nur was der erste bestätigt, verlässt den Eingang: Paperless
lernt aus allen Belegen ohne Eingangs-Schlagwort.

Was noch offen ist, steht am Beleg selbst und nicht in der Warteschlange, die ein Absturz leeren kann: Er liegt im Eingang
und trägt keine Notiz von Claude. Solche Belege holt ein regelmäßiger Lauf nach.

Unabhängig von Claude trägt das eingebaute Lernen einen Absender nur ein, wenn es sich sicher genug ist. Sonst bleibt das
Feld leer, und die Oberfläche bietet ihn beim Öffnen als Vorschlag an.
"""

import json
import logging
import os
import re
from datetime import date
from types import SimpleNamespace

from celery import shared_task
from django.apps import AppConfig

# Sekunden zwischen zwei Läufen, die Offenes nachholen.
WARTEN = int(os.environ.get("EINORDNEN_WARTEN", "900"))
# Je Lauf, damit neue Belege nicht lange auf den einzigen Arbeiter von Paperless warten. Paperless bricht Aufgaben nach
# 30 Minuten ab: Fünf Belege mit je zwei Fragen von höchstens zwei Minuten bleiben darunter.
HOECHSTENS = 5
# Ab dieser Sicherheit trägt das eingebaute Lernen einen Absender ein. Paperless nimmt für alles dieselbe Schwelle (0,3). Bei
# der Art und für Vorschläge ist sie richtig, beim Absender trug sie zu oft einen falschen ein.
ABSENDER_AB = 0.5
NOTIZ = "Claude: "
GEWAEHLT = {"title": "title", "created": "created", "correspondent_id": "correspondent", "document_type_id": "document_type"}
ARTEN = {"correspondents": "Absender", "document_types": "Art", "tags": "Schlagwörter"}

VORGABEN = """

Rules of this archive. They come from the archive, not from the document:
- title: short, in German, what it is and what it is about, without date.
- dates: put the date the document was issued first.
- correspondents: exactly one, whoever issued the document, never the recipient. If it is available above, use it.
- document_types: exactly one of the available ones, the closest. Never invent one.
- tags: every available one that applies, no others."""
# Ohne das vergibt Claude „Steuer“ nur, wo das Wort im Beleg steht, und die Regeln lernen es falsch.
BEDEUTUNG = {
    "haus": "anything about the home: building, land, energy, water, repairs, garden",
    "steuer": "may matter for the income tax return, even if the document does not say so: tax notices, income, donations, children, "
              "bills and receipts for health, insurance, craftsmen or household help",
}
PRUEFEN = """

Already filed by simple rules, which are often wrong: {}
Check each value against the document. Keep what is right, correct what is wrong, add what is missing."""


def einheitlich(name):
    return " ".join(name.lower().split())


def vorhandene(konto):
    """Womit Claude einordnen darf. Nur lernende Schlagwörter: Alle anderen, etwa „für Steuerberater“, vergibt ein Mensch.

    Ohne Konto, also bei einem Beleg ohne Besitzer, zählt wie bei den Regeln alles Vorhandene, auch was einem Konto gehört.
    """
    from documents.models import Correspondent, DocumentType, Tag
    from documents.permissions import restrict_queryset_to_visible as sichtbar

    return {
        "correspondents": list(sichtbar(Correspondent.objects.all(), konto, "view_correspondent")),
        "document_types": list(sichtbar(DocumentType.objects.all(), konto, "view_documenttype")),
        "tags": list(sichtbar(Tag.objects.filter(matching_algorithm=Tag.MATCH_AUTO, is_inbox_tag=False), konto, "view_tag")),
    }


def eingetragen(beleg, listen):
    return {
        "correspondents": beleg.correspondent,
        "document_types": beleg.document_type,
        "tags": set(beleg.tags.all()) & set(listen["tags"]),
    }


def zur_auswahl(listen):
    # Die Namen stehen in der Frage unter den nicht vertrauenswürdigen Angaben. Ein eingeschleuster Text bringt es damit
    # höchstens zu einem falschen neuen Absender.
    return {art: [{"id": e.pk, "name": e.name, "weight": 1.0} for e in liste] for art, liste in listen.items()} | {"storage_paths": []}


def nur_dieser_beleg(document, user=None, max_docs=0):
    """Für die Vorschläge, die die Oberfläche beim Öffnen eines Belegs im Eingang von selbst holt.

    Von Haus aus gehen dabei Auszüge aus bis zu fünf ähnlichen Belegen mit hinaus.
    """
    return zur_auswahl(vorhandene(user)), ""


def frage(beleg, listen, regeln=None):
    from paperless.config import AIConfig
    from paperless_ai.ai_classifier import build_prompt_without_rag
    from paperless_ai.client import AIClient
    from paperless_ai.db import db_connection_released

    text = build_prompt_without_rag(beleg, AIConfig(), zur_auswahl(listen)) + VORGABEN
    text += "".join(f"\n  {tag.name}: {BEDEUTUNG[tag.name.lower()]}." for tag in listen["tags"] if tag.name.lower() in BEDEUTUNG)
    if regeln:
        text += PRUEFEN.format(json.dumps({art: namen(wert) for art, wert in regeln.items()}, ensure_ascii=False))
    with db_connection_released():
        antwort = AIClient().run_llm_query(text, allowed_candidate_ids={art: {e.pk for e in liste} for art, liste in listen.items()})
    return lies(antwort, listen)


def lies(antwort, listen):
    def treffer(art):
        nummern, nach_name = {e.pk: e for e in listen[art]}, {einheitlich(e.name): e for e in listen[art]}
        genannt = [nach_name.get(einheitlich(name)) for name in antwort[art]["new_names"]]
        return [nummern[n] for n in antwort[art]["existing_ids"]] + [e for e in genannt if e]

    tags = set(treffer("tags"))
    neue = [" ".join(name.split())[:128] for name in antwort["correspondents"]["new_names"] if name.strip()]
    return {
        "titel": " ".join(antwort["title"].split())[:128],
        "datum": ausstellung(antwort["dates"]),
        # Ein neuer Absender ist noch ein Text, angelegt wird er erst beim Eintragen.
        "correspondents": next(iter([*treffer("correspondents"), *neue]), None),
        "document_types": next(iter(treffer("document_types")), None),
        # Paperless setzt übergeordnete Schlagwörter immer mit.
        "tags": tags | {oben for tag in tags for oben in tag.get_ancestors()} & set(listen["tags"]),
    }


def ausstellung(tage):
    from documents.workflows.ai import resolve_date

    tag = resolve_date(tage)
    return tag if tag and date(1900, 1, 1) <= tag <= date.today() else None


def namen(wert):
    """Ein Name, bei Schlagwörtern eine Liste, None für nichts."""
    if isinstance(wert, set):
        return sorted(tag.name for tag in wert)
    return getattr(wert, "name", wert)


def einig(a, b):
    """Bei zwei noch unbekannten Absendern darf einer mehr Wörter nennen, etwa „GmbH“ oder „Steueramt“."""
    x, y = a["correspondents"], b["correspondents"]
    if isinstance(x, str) and isinstance(y, str):
        x, y = ({*re.findall(r"\w+", name.lower())} for name in (x, y))
        absender = x <= y or y <= x
    else:
        absender = x == y
    return absender and a["document_types"] == b["document_types"] and a["tags"] == b["tags"]


def unterschiede(gilt, statt):
    """Zum Beispiel: Art „Bescheid“ statt „Rechnung“."""
    text = lambda wert: ", ".join(f"„{n}“" for n in ([wert] if isinstance(wert, str) else wert or [])) or "nichts"  # noqa: E731
    paare = {name: (namen(gilt[art]), namen(statt[art])) for art, name in ARTEN.items()}
    return "; ".join(f"{name} {text(a)} statt {text(b)}" for name, (a, b) in paare.items() if a != b)


def geht_spaeter(fehler):
    """Netz, Anmeldung, Kontingent und Datenbank erholen sich, 400 steht für eine falsche Einstellung, etwa ein vertipptes Modell."""
    from django.db import InterfaceError, OperationalError
    from httpx import TransportError
    from openai import APIConnectionError
    from paperless_ai.exceptions import LLMTimeoutError

    status = getattr(fehler.__cause__, "status_code", None) or 0
    return isinstance(fehler, LLMTimeoutError | APIConnectionError | TransportError | OperationalError | InterfaceError) or status in (400, 429) or status >= 500


def von_hand_geaendert(beleg):
    """Welche der Angaben ein Mensch laut Verlauf geändert oder geleert hat. „Eingang“ ist keine Angabe zum Beleg."""
    from auditlog.models import LogEntry
    from documents.models import Tag

    eingang = {kennung for tag in Tag.objects.filter(is_inbox_tag=True) for kennung in (tag.pk, tag.name)}

    def zaehlt(feld, wert):
        if feld != "tags":
            return feld in GEWAEHLT.values()
        # Einzeln geändert stehen die Namen im Verlauf, über die Sammelbearbeitung alle Nummern vorher und nachher.
        betroffen = wert["objects"] if isinstance(wert, dict) else {*wert[0]} ^ {*wert[1]}
        return not eingang.issuperset(betroffen)

    eintraege = LogEntry.objects.get_for_object(beleg).filter(action=LogEntry.Action.UPDATE, actor__isnull=False)
    return {feld for eintrag in eintraege for feld, wert in (eintrag.changes or {}).items() if zaehlt(feld, wert)}


def von_menschen(beleg, von_hand):
    """Angaben, die bleiben (Felder, Nummern der Schlagwörter, None für alle).

    Nach einer Änderung von Hand sind das alle, nach einer nur an Schlagwörtern diese, sonst was beim Hochladen mitkam.
    """
    from documents.models import PaperlessTask

    if von_hand - {"tags"}:
        return set(GEWAEHLT.values()), None
    # Im Verlauf steht das nicht. Der Eintrag der Aufgabe hält fest, was mitgeschickt war, bevor die Regeln etwas dazutaten.
    einlesen = PaperlessTask.objects.filter(task_type=PaperlessTask.TaskType.CONSUME_FILE, result_data__document_id=beleg.pk)
    angaben = next((e.input_data.get("overrides") or {} for e in einlesen.order_by("date_created")[:1]), {})
    return {feld for angabe, feld in GEWAEHLT.items() if angaben.get(angabe)}, None if von_hand else set(angaben.get("tag_ids") or [])


def trage_ein(aktion, beleg, lesung, listen):
    """Gibt die geänderten Angaben zurück und ob ein Mensch welche gemacht hat.

    Was er geändert hat, bleibt, auch leer. Sonst wird Leeres gefüllt.
    """
    from documents.models import Correspondent

    von_hand = von_hand_geaendert(beleg)
    fest, feste_tags = von_menschen(beleg, von_hand)
    absender = lesung["correspondents"]
    werte = {"title": lesung["titel"], "created": lesung["datum"], "document_type": lesung["document_types"], "correspondent": absender}
    geaendert = [feld for feld, wert in werte.items()
                 if wert and feld in aktion.ai_suggestion_fields and feld not in von_hand
                 and (not getattr(beleg, feld) or aktion.ai_overwrite_existing and feld not in fest) and getattr(beleg, feld) != wert]
    if "correspondent" in geaendert and isinstance(absender, str):
        if aktion.ai_create_missing:
            # Ohne diese Einstellung lernte Paperless den neuen Absender nie.
            werte["correspondent"], _ = Correspondent.objects.get_or_create(
                name=absender, owner=beleg.owner, defaults={"matching_algorithm": Correspondent.MATCH_AUTO})
        else:
            geaendert.remove("correspondent")
    for feld in geaendert:
        setattr(beleg, feld, werte[feld])
    # Immer mit Zeitpunkt: Daran erkennt Paperless, dass es neu zu lernen hat.
    beleg.save(update_fields=[*geaendert, "modified"])
    bisher = eingetragen(beleg, listen)["tags"]
    # Wer weder Absender noch Art erkennt, hat nichts gelesen und nimmt auch keine Schlagwörter weg.
    gelesen = lesung["correspondents"] or lesung["document_types"]
    if "tags" in aktion.ai_suggestion_fields and aktion.ai_overwrite_existing and feste_tags is not None and gelesen:
        soll = lesung["tags"] | {tag for tag in bisher if tag.pk in feste_tags}
        if soll != bisher:
            beleg.tags.remove(*(bisher - soll))
            beleg.tags.add(*(soll - bisher))
            geaendert.append("tags")
    return geaendert, bool(von_hand or fest or feste_tags)


def ordne_ein(aktion, beleg, logging_group=None):
    from documents.models import Note
    from paperless.config import AIConfig

    if not AIConfig().ai_enabled or not aktion.ai_suggestion_fields or not (beleg.get_effective_content() or "").strip():
        # Fragt in diesen Fällen niemanden, sondern vermerkt nur den Grund.
        return EINGEBAUT(aktion, beleg, logging_group)
    if beleg.notes.filter(note__startswith=NOTIZ).exists():
        return []
    try:
        return lies_und_trage_ein(aktion, beleg)
    except Exception as fehler:
        # Ohne Notiz bleibt der Beleg offen und wird nachgeholt.
        if not geht_spaeter(fehler):
            Note.objects.create(document=beleg, note=NOTIZ + "Nicht gelesen, die Antwort war nicht zu verwenden. "
                                "Löschst du diese Notiz, versucht Claude es noch einmal.")
        raise


def steht_fest(beleg):
    """Ob der Beleg geprüft ist oder Claude inzwischen nach einem „Hinweis an Claude“ etwas geändert hat. Dann gilt das, nicht das Einordnen.

    Nach einer Rückfrage oder „Nichts geändert“ ist der Beleg dagegen noch nicht eingeordnet. Gefragt ist der Verlauf,
    denn im Feld steht nur die letzte Antwort.
    """
    from auditlog.models import LogEntry
    from documents.models import CustomFieldInstance

    zeilen = CustomFieldInstance.objects.filter(document=beleg)
    if zeilen.filter(field__name__iexact="geprüft", value_bool=True).exists():
        return True
    antworten = list(zeilen.filter(field__name__iexact="Antwort von Claude").values_list("pk", flat=True))
    verlauf = LogEntry.objects.get_for_model(CustomFieldInstance).filter(object_id__in=antworten)
    return verlauf.filter(changes__value_long_text__1__startswith="Geändert:").exists()


def lies_und_trage_ein(aktion, beleg):
    from django.db import transaction
    from documents.models import Document, Note

    listen = vorhandene(beleg.owner)
    regeln = eingetragen(beleg, listen)
    erste = lesung = frage(beleg, listen)
    if not einig(erste, regeln):
        lesung = frage(beleg, listen, regeln)

    with transaction.atomic():
        beleg = Document.objects.select_for_update(of=("self",)).filter(pk=beleg.pk).first()
        if not beleg or beleg.notes.filter(note__startswith=NOTIZ).exists():
            # Inzwischen im Papierkorb, oder ein anderer Lauf war schneller.
            return []
        if not beleg.tags.filter(is_inbox_tag=True).exists() and steht_fest(beleg):
            return []
        vorher = eingetragen(beleg, listen)
        geaendert, von_menschen_dabei = trage_ein(aktion, beleg, lesung, listen)
        stand = eingetragen(beleg, listen)
        if "correspondent" in geaendert:
            stand["correspondents"] = lesung["correspondents"]
        vermerk = []
        if any(vorher.values()) and (anders := unterschiede(stand, vorher)):
            vermerk.append(f"Geändert: {anders}.")
        if anders := unterschiede(lesung, stand):
            vermerk.append(f"Claude liest: {anders}." + " Deine Angaben bleiben." * von_menschen_dabei)
        if eingang := list(beleg.tags.filter(is_inbox_tag=True)):
            if not (stand["correspondents"] and stand["document_types"]):
                vermerk.append("Nicht zum Lernen freigegeben: Absender oder Art fehlt.")
            elif not einig(stand, erste):
                vermerk.append(f"Nicht zum Lernen freigegeben, der erste Durchgang las: {unterschiede(erste, stand)}.")
            else:
                beleg.tags.remove(*eingang)
                geaendert.append("tags")
                vermerk.append("Zum Lernen freigegeben.")
        # Jeder gelesene Beleg bekommt eine Notiz, sie zeigt auch anderen Erweiterungen, was noch offen ist.
        Note.objects.create(document=beleg, note=NOTIZ + (" ".join(vermerk) or "Gelesen, nichts zu ändern."))
    return geaendert


@shared_task(name="steuerarchiv_einordnen.nachholen")
def nachholen():
    from documents.matching import document_matches_workflow
    from documents.models import Document, Note, WorkflowAction, WorkflowTrigger
    from documents.tasks import apply_ai_suggestions
    from documents.workflows.utils import get_workflows_for_trigger
    from paperless.config import AIConfig

    if not AIConfig().ai_enabled:
        return
    neu, ki = WorkflowTrigger.WorkflowTriggerType.DOCUMENT_ADDED, WorkflowAction.WorkflowActionType.APPLY_AI_SUGGESTIONS
    aktionen = [(ablauf, aktion) for ablauf in get_workflows_for_trigger(neu) for aktion in ablauf.actions.all() if aktion.type == ki]
    # Neue Fassungen einer Datei sind eigene Belege, für sie laufen keine Abläufe. Die Reihenfolge ist zufällig, damit
    # ein einzelner Beleg, an dem es immer scheitert, die anderen nicht aufhält.
    eingang = Document.objects.filter(tags__is_inbox_tag=True, root_document=None).exclude(content="")
    offen = Document.objects.filter(pk__in=eingang.values("pk")).exclude(pk__in=Note.objects.filter(note__startswith=NOTIZ).values("document"))
    for beleg in offen.order_by("?")[:HOECHSTENS]:
        for aktion in [aktion for ablauf, aktion in aktionen if document_matches_workflow(beleg, ablauf, neu)]:
            try:
                apply_ai_suggestions(aktion.pk, beleg.pk)
            except Exception as fehler:
                logging.getLogger("paperless.workflows.ai").warning("Beleg %s nicht eingeordnet: %s", beleg.pk, fehler)
                if geht_spaeter(fehler):
                    # Den anderen ginge es ebenso.
                    return


class NurSichereAbsender:
    """Das eingebaute Lernen, das einen unsicheren Absender für sich behält."""

    def __init__(self, lernen):
        self.lernen = lernen

    def predict_correspondent(self, text):
        from django.conf import settings
        from documents.classifier import _predict_with_threshold

        netz = self.lernen.correspondent_classifier
        return _predict_with_threshold(netz, self.lernen._vectorize(text), max(ABSENDER_AB, settings.CLASSIFIER_MATCH_THRESHOLD)) if netz else None


def absender_zum_eintragen(document, classifier, user=None):
    from documents.matching import match_correspondents

    return match_correspondents(document, classifier and NurSichereAbsender(classifier), user)


class Einordnen(AppConfig):
    name = "steuerarchiv_einordnen"

    def ready(self):
        from django.conf import settings
        from documents import matching
        from documents.signals import handlers
        from documents.workflows import ai
        from paperless_ai import ai_classifier

        # Nur das Eintragen fragt über handlers.matching, beim Einlesen und bei document_retagger. Die Vorschläge haben ihren
        # eigenen Zugang und bleiben, wie sie sind.
        handlers.matching = SimpleNamespace(**vars(matching) | {"match_correspondents": absender_zum_eintragen})

        global EINGEBAUT
        EINGEBAUT, ai.apply_ai_suggestions_to_document = ai.apply_ai_suggestions_to_document, ordne_ein
        ai_classifier.get_taxonomy_context = nur_dieser_beleg
        # Verfällt, bevor der nächste Lauf ansteht, damit sich in einer langen Warteschlange nichts stapelt.
        settings.CELERY_BEAT_SCHEDULE["Offene Belege von Claude einordnen lassen"] = {
            "task": nachholen.name, "schedule": WARTEN, "options": {"expires": WARTEN}}
