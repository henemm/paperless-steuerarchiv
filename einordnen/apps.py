"""Lässt Claude prüfen und ergänzen, was die Regeln von Paperless eingetragen haben. Läuft in Paperless selbst.

Ersetzt, was die eingebaute Aktion „KI-Vorschläge anwenden“ mit einem Beleg macht. Von Haus aus kennt sie weder die
Werte der Regeln noch alle vorhandenen Arten, zeigt Abweichungen nicht an, gibt nach drei Versuchen auf und lässt Paperless
aus Ungeprüftem lernen. Die geprüfte Version von Paperless steht in sperre/apps.py, ohne sie startet Paperless nicht.

Der erste Durchgang sieht die Werte der Regeln nicht. Stimmt er mit ihnen überein, ist der Beleg fertig. Sonst prüft ein
zweiter mit Blick auf die Regeln, und sein Ergebnis gilt. Nur was der erste bestätigt, verlässt den Eingang: Paperless
lernt aus allen Belegen ohne Eingangs-Schlagwort.
"""

import json
import os
import re
from datetime import date

from django.apps import AppConfig

# Sekunden bis zum nächsten Versuch, wenn Claude nicht erreichbar ist. Unter einer Stunde bleiben: Danach hielte die
# Warteschlange die Aufgabe für verloren und vergäbe sie doppelt.
WARTEN = int(os.environ.get("EINORDNEN_WARTEN", "900"))
SEHR_OFT = 1_000_000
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
    """Netz, Anmeldung und Kontingent erholen sich, 400 steht für eine falsche Einstellung, etwa ein vertipptes Modell.

    Alles andere scheitert sichtbar, der Beleg bleibt im Eingang.
    """
    from httpx import TransportError
    from openai import APIConnectionError
    from paperless_ai.exceptions import LLMTimeoutError

    status = getattr(fehler.__cause__, "status_code", None) or 0
    return isinstance(fehler, LLMTimeoutError | APIConnectionError | TransportError) or status in (400, 429) or status >= 500


def von_hand_geaendert(beleg):
    from auditlog.models import LogEntry

    return LogEntry.objects.get_for_object(beleg).filter(action=LogEntry.Action.UPDATE, actor__isnull=False).exists()


def von_menschen(beleg):
    """Angaben, die bleiben: nach einer Änderung von Hand alle, sonst was beim Hochladen mitkam (Felder, Nummern der Schlagwörter)."""
    from documents.models import PaperlessTask

    if von_hand_geaendert(beleg):
        return set(GEWAEHLT.values()), None
    # Im Verlauf steht das nicht. Der Eintrag der Aufgabe hält fest, was mitgeschickt war, bevor die Regeln etwas dazutaten.
    einlesen = PaperlessTask.objects.filter(task_type=PaperlessTask.TaskType.CONSUME_FILE, result_data__document_id=beleg.pk)
    angaben = next((e.input_data.get("overrides") or {} for e in einlesen.order_by("date_created")[:1]), {})
    return {feld for angabe, feld in GEWAEHLT.items() if angaben.get(angabe)}, set(angaben.get("tag_ids") or [])


def trage_ein(aktion, beleg, lesung, listen):
    """Gibt die geänderten Angaben zurück. Was ein Mensch inzwischen geändert hat, bleibt; nur Leeres wird gefüllt."""
    from documents.models import Correspondent

    fest, feste_tags = von_menschen(beleg)
    absender = lesung["correspondents"]
    werte = {"title": lesung["titel"], "created": lesung["datum"], "document_type": lesung["document_types"], "correspondent": absender}
    geaendert = [feld for feld, wert in werte.items()
                 if wert and feld in aktion.ai_suggestion_fields and (not getattr(beleg, feld) or aktion.ai_overwrite_existing and feld not in fest) and getattr(beleg, feld) != wert]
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
    return geaendert


def ordne_ein(aktion, beleg, logging_group=None):
    from celery import current_task
    from django.db import transaction
    from documents.models import Document, Note
    from paperless.config import AIConfig

    if not AIConfig().ai_enabled or not aktion.ai_suggestion_fields or not (beleg.get_effective_content() or "").strip():
        # Fragt in diesen Fällen niemanden, sondern vermerkt nur den Grund.
        return EINGEBAUT(aktion, beleg, logging_group)
    listen = vorhandene(beleg.owner)
    regeln = eingetragen(beleg, listen)
    try:
        erste = lesung = frage(beleg, listen)
        if not einig(erste, regeln):
            lesung = frage(beleg, listen, regeln)
    except Exception as fehler:
        if geht_spaeter(fehler):
            raise current_task.retry(exc=fehler, countdown=WARTEN, max_retries=SEHR_OFT) from None
        raise

    with transaction.atomic():
        beleg = Document.objects.select_for_update(of=("self",)).get(pk=beleg.pk)
        geaendert = trage_ein(aktion, beleg, lesung, listen)
        stand = eingetragen(beleg, listen)
        if "correspondent" in geaendert:
            stand["correspondents"] = lesung["correspondents"]
        vermerk = []
        if any(regeln.values()) and (anders := unterschiede(stand, regeln)):
            vermerk.append(f"Geändert: {anders}.")
        if anders := unterschiede(lesung, stand):
            vermerk.append(f"Claude liest: {anders}. Von Hand Eingetragenes bleibt.")
        if eingang := list(beleg.tags.filter(is_inbox_tag=True)):
            if not (stand["correspondents"] and stand["document_types"]):
                vermerk.append("Nicht zum Lernen freigegeben: Absender oder Art fehlt.")
            elif not einig(stand, erste):
                vermerk.append(f"Nicht zum Lernen freigegeben, der erste Durchgang las: {unterschiede(erste, stand)}.")
            else:
                beleg.tags.remove(*eingang)
                geaendert.append("tags")
                vermerk.append("Zum Lernen freigegeben.")
        if vermerk:
            Note.objects.create(document=beleg, note="Claude: " + " ".join(vermerk))
    return geaendert


class Einordnen(AppConfig):
    name = "steuerarchiv_einordnen"

    def ready(self):
        from documents.workflows import ai
        from paperless_ai import ai_classifier

        global EINGEBAUT
        EINGEBAUT, ai.apply_ai_suggestions_to_document = ai.apply_ai_suggestions_to_document, ordne_ein
        ai_classifier.get_taxonomy_context = nur_dieser_beleg
