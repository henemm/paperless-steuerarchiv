"""Lässt Claude die Steuerfelder neuer Belege vorschlagen. Läuft in Paperless selbst, nach dem Einordnen (einordnen/apps.py).

Die Aktion „KI-Vorschläge anwenden“ kennt keine eigenen Felder. Deshalb folgt auf sie eine eigene Aufgabe: Die Regeln lesen
den Text, Claude prüft ihre Werte und ergänzt. Gefüllt werden nur leere Felder. Unsicheres bleibt leer, das und jede
Abweichung stehen als Notiz am Beleg. „geprüft“ setzt nur ein Mensch, alle Werte sind bis dahin Vorschläge. An einem
geprüften Beleg ändert sich nichts mehr, er bekommt nur die Notiz.

Beim Fach gelten eindeutige Regeln, dann die Zuordnungsliste des Archivs (zuordnung.py), dann Claude, zuletzt Regeln mit
allgemeinen Wörtern. Finden die ersten beiden eines, ist es ein Steuerbeleg und bekommt auch das Schlagwort „Steuer“.

„Person“ gibt es nur mit personen.json (person.py) und nur an Steuerbelegen: zuerst gilt die Liste darin, sonst
Claude. Nennt der Beleg nach den Regeln jemand anderen als Claude, bleibt das Feld leer. Das und „unklar“ stehen am Beleg.

Beim Lohnanteil gelten die Regeln (lohn.py). Claude liest ihn für sich und zählt nur, wo sie nichts finden. Nennt die Rechnung
keinen, zählen ihre Positionen für Arbeit und Fahrt (positionen.py).

Was noch offen ist, steht wie beim Einordnen am Beleg und nicht in der Warteschlange, die ein Absturz leeren kann: Er trägt
die Notiz vom Einordnen, aber noch keine zu den Steuerfeldern. Solche Belege holt ein regelmäßiger Lauf nach.
"""

import json
import logging
import os
from string import ascii_uppercase

from celery import shared_task
from django.apps import AppConfig

from . import person, pruefen, regeln, zuordnung

# Wie beim Einordnen: Sekunden zwischen zwei Läufen, die Offenes nachholen.
WARTEN = int(os.environ.get("EINORDNEN_WARTEN", "900"))
# Belege je Lauf. Mit je einer Frage von höchstens zwei Minuten bleibt er unter den 30 Minuten, nach denen Paperless abbricht.
HOECHSTENS = 10
TAGE = 7
EINGEORDNET, NOTIZ = "Claude: ", "Claude, Steuerfelder: "


def felder_im_archiv():
    """Wie beim Einrichten der Ordnung zählt Groß- und Kleinschreibung nicht. Ohne personen.json ist „Person“ ein fremdes Feld."""
    from documents.models import CustomField

    typen = {name.lower(): (name, typ) for name, typ in pruefen.TYPEN.items()}
    treffer = [(*typen.get(f.name.lower(), (None, None)), f) for f in CustomField.objects.all()]
    return {name: f for name, typ, f in treffer if name and f.data_type == typ and (name != pruefen.PERSON or os.path.exists(person.DATEI))}


def auswahl(feld):
    """Bezeichnung → Kennung. Es gilt, was im Archiv zur Wahl steht, auch wenn dort jemand Fächer entfernt hat."""
    return {o["label"]: o["id"] for o in (feld.extra_data or {}).get("select_options", [])} if feld else {}


def lesbar(zeile):
    """Der Wert eines gefüllten Felds in der Form der Regeln."""
    text = zeile.value_for_search or str(zeile.value)
    return f"{float(text.lstrip(ascii_uppercase)):.2f}" if zeile.field.data_type == "monetary" else text


def rufe(werkzeug, auftrag, text, form):
    """Eine Frage an Claude über den Vermittler, die Antwort in der verlangten Form."""
    import httpx
    from paperless.config import AIConfig
    from paperless_ai.db import db_connection_released

    ki = AIConfig()
    anfrage = {
        "model": ki.llm_model,
        "messages": [{"role": "system", "content": auftrag}, {"role": "user", "content": text}],
        "tools": [{"type": "function", "function": {"name": werkzeug, "parameters": form}}],
    }
    with db_connection_released():
        antwort = httpx.post(f"{ki.llm_endpoint}/chat/completions", json=anfrage, timeout=ki.llm_request_timeout)
    antwort.raise_for_status()
    return json.loads(antwort.json()["choices"][0]["message"]["tool_calls"][0]["function"]["arguments"])


def frage(text, ausgestellt, gelesen, *wahl):
    """wahl: Zahlungsarten, Steuerkategorien und Personen, die das Archiv kennt."""
    return pruefen.lies(rufe(
        "steuerfelder", pruefen.auftrag(*wahl), pruefen.frage(text, ausgestellt, gelesen), pruefen.form(*wahl)), wahl[2])


def vorbereitet(text, ausgestellt, felder, einstellung):
    """Was „frage“ braucht: die Werte der Regeln und die Wahl aus Zahlungsarten, Steuerkategorien und Personen."""
    arten, kategorien = auswahl(felder.get("Zahlungsart")), auswahl(felder.get("Steuerkategorie"))
    schreibweisen = {e["person"]: e["namen"] for e in einstellung["personen"]} if einstellung else {}
    personen = {wer: schreibweisen.get(wer, []) for wer in auswahl(felder[pruefen.PERSON])} if einstellung else {}
    # Ob es ein Steuerbeleg ist, entscheidet sich erst beim Eintragen. Was dann nicht dazugehört, fällt dort weg.
    gelesen = {f: w for f, w in regeln.lies(text, ausgestellt).items() if f in felder}
    for feld, liste in (("Zahlungsart", arten), ("Steuerkategorie", kategorien)):
        if gelesen.get(feld) not in liste:
            gelesen.pop(feld, None)
    # Den Lohnanteil liest Claude für sich, damit sein Widerspruch etwas wert ist.
    gelesen.pop(pruefen.LOHN, None)
    return gelesen, (arten, kategorien, personen)


def geht_spaeter(fehler):
    """Wie beim Einordnen: 400 steht für eine falsche Einstellung, etwa ein vertipptes Modell."""
    from django.db import InterfaceError, OperationalError
    from httpx import HTTPStatusError, TransportError

    if isinstance(fehler, HTTPStatusError):
        return fehler.response.status_code in (400, 429) or fehler.response.status_code >= 500
    return isinstance(fehler, (TransportError, InterfaceError, OperationalError))


def vermerke(beleg, text):
    from documents.models import Note

    Note.objects.create(document=beleg, note=f"{NOTIZ}{text}.")


def vergeblich(nummer, fehler):
    """Antwortet Claude tagelang nur mit Fehlern, liegt es vielleicht am Beleg. Ohne Verbindung kostet das Warten nichts."""
    from datetime import timedelta

    from django.utils import timezone
    from documents.models import Note
    from httpx import HTTPStatusError

    seit = timezone.now() - timedelta(days=TAGE)
    notizen = Note.objects.filter(document=nummer, note__startswith=EINGEORDNET)
    return isinstance(fehler, HTTPStatusError) and notizen.exists() and not notizen.filter(created__gt=seit).exists()


def offene():
    from documents.models import Document, Note

    mit = lambda anfang: Note.objects.filter(note__startswith=anfang).values("document")  # noqa: E731
    return Document.objects.filter(pk__in=mit(EINGEORDNET)).exclude(pk__in=mit(NOTIZ)).exclude(content="")


def aus_der_liste(beleg, kategorien):
    """Das Fach aus der Zuordnungsliste und ein Hinweis, falls an ihr etwas nicht stimmt. Sie hält das Lesen nie auf."""
    try:
        liste = zuordnung.lade()
    except (OSError, ValueError) as fehler:
        logging.getLogger("paperless.workflows.ai").warning("Zuordnungsliste der Steuerfächer nicht lesbar: %s", fehler)
        return None, ["die Zuordnungsliste ist nicht lesbar"]
    wer, art = (getattr(angabe, "name", None) for angabe in (beleg.correspondent, beleg.document_type))
    fach = zuordnung.fach(liste, wer, art, beleg.get_effective_content() or "")
    if fach and fach not in kategorien:
        return None, [f"die Zuordnungsliste nennt das unbekannte Fach „{fach}“"]
    return fach, []


def haushalt():
    """Die Einstellung der Personen oder None, und ein Hinweis, falls an ihr etwas nicht stimmt. Auch sie hält das Lesen nie auf."""
    try:
        return person.lade(), []
    except (OSError, ValueError) as fehler:
        logging.getLogger("paperless.workflows.ai").warning("Einstellung der Personen nicht lesbar: %s", fehler)
        return None, ["die Einstellung der Personen ist nicht lesbar"]


def genannte(beleg, einstellung, fach):
    """Die Person laut Liste und, wenn die Liste schweigt, laut den Namen im Beleg."""
    wer, art = (getattr(angabe, "name", None) for angabe in (beleg.correspondent, beleg.document_type))
    liste = person.aus_liste(einstellung, wer, art, fach)
    return liste, None if liste else person.aus_namen(einstellung, fach, beleg.get_effective_content() or "")


def ist_steuerbeleg(beleg, fach, geprueft):
    """Trägt das Schlagwort „Steuer“ oder bekommt es hier, weil ein Fach feststeht und kein Mensch die Schlagwörter geändert hat."""
    from documents.models import Tag
    from steuerarchiv_einordnen.apps import von_hand_geaendert

    if beleg.tags.filter(name__iexact="Steuer").exists():
        return True
    steuer = Tag.objects.filter(name__iexact="Steuer").first()
    if not fach or not steuer or geprueft or "tags" in von_hand_geaendert(beleg):
        return False
    beleg.tags.add(steuer)
    return True


def belegdatum(beleg):
    """Das Datum des Belegs oder None, wenn dort nur der Ankunftstag steht: Den nimmt Paperless, wenn es im Text keines findet.

    Er ist der Zeitstempel der Datei. Der Tag des Einlesens kann wegen Mitternacht ein anderer sein und zählt ebenso.
    """
    from contextlib import suppress
    from datetime import datetime

    from django.utils import timezone
    from documents.plugins.date_parsing import get_date_parser
    from steuerarchiv_einordnen.apps import von_hand_geaendert

    tage = {timezone.localdate(beleg.added)}
    with suppress(OSError):
        tage.add(datetime.fromtimestamp(beleg.source_path.stat().st_mtime, timezone.get_current_timezone()).date())
    if beleg.created not in tage or "created" in von_hand_geaendert(beleg):
        return beleg.created
    with get_date_parser() as leser:
        # Ein anderes Datum im Text zählt nicht, etwa „Kunde seit“ oder eines, das bei der Ankunft in der Zukunft lag.
        gefunden = any(tag.date() == beleg.created for tag in leser.parse(beleg.original_filename or "", beleg.get_effective_content() or ""))
    return beleg.created if gefunden else None


def felder_von_hand(beleg, zeilen):
    """Nummern der eigenen Felder, die laut Verlauf ein Mensch gefüllt, geändert, geleert oder entfernt hat."""
    from auditlog.models import LogEntry
    from documents.models import CustomFieldInstance

    verlauf = LogEntry.objects.get_for_model(CustomFieldInstance)
    angefasst = set(verlauf.filter(actor__isnull=False).values_list("object_pk", flat=True))
    nummern = {z.field_id for z in zeilen if str(z.pk) in angefasst}
    # Eine entfernte Zeile gibt es nicht mehr. Zu welchem Beleg und Feld sie gehörte, steht beim Anlegen und Entfernen.
    for angaben in verlauf.filter(object_pk__in=angefasst).exclude(action=LogEntry.Action.UPDATE).values_list("changes", flat=True):
        if str(beleg.pk) in map(str, (angaben or {}).get("document", [])):
            nummern |= {int(n) for n in angaben.get("field", []) if str(n).isdigit()}
    return nummern


def schreibe(beleg, feld, zeilen, wert):
    """Füllt ein leeres Feld. zeilen: die gesperrten Felder des Belegs, wert: bei einer Auswahl die Kennung."""
    from documents.models import CustomFieldInstance

    wert = f"EUR{wert}" if feld.data_type == "monetary" else wert
    spalte = CustomFieldInstance.get_value_field_name(feld.data_type)
    if zeile := next((z for z in zeilen if z.field_id == feld.pk), None):
        setattr(zeile, spalte, wert)
        zeile.save(update_fields=[spalte])
    else:
        # Legt es im selben Moment ein Mensch an, gilt seine Eingabe.
        CustomFieldInstance.objects.get_or_create(document=beleg, field=feld, defaults={spalte: wert})


def trage_ein(nummer, gelesen, antwort, eindeutig, einstellung, hinweise_person):
    from django.db import transaction
    from documents.models import CustomFieldInstance, Document

    with transaction.atomic():
        beleg = Document.objects.select_for_update(of=("self",)).filter(pk=nummer).first()
        # Ein zweiter Lauf zur selben Zeit kann schneller gewesen sein.
        if beleg is None or beleg.notes.filter(note__startswith=NOTIZ).exists():
            return
        # Alles erst jetzt nachsehen und sperren: Während Claude las, kann ein Mensch etwas geändert haben.
        felder = felder_im_archiv()
        wahl = {name: auswahl(f) if f.data_type == "select" else None for name, f in felder.items()}
        zeilen = list(CustomFieldInstance.objects.select_for_update(of=("self",)).select_related("field").filter(document=beleg))
        gefuellt = {z.field_id: z for z in zeilen if z.value not in (None, "")}
        vorhanden = {name: lesbar(gefuellt[f.pk]) for name, f in felder.items() if f.pk in gefuellt}
        geprueft = any(z.value is True and z.field.name.lower() == "geprüft" for z in zeilen)
        fach, hinweise = aus_der_liste(beleg, wahl[pruefen.FACH]) if pruefen.FACH in wahl else (None, [])
        if not ist_steuerbeleg(beleg, eindeutig and gelesen.get(pruefen.FACH) or fach, geprueft):
            wahl = {name: w for name, w in wahl.items() if name not in pruefen.NUR_STEUER}
        personen, mit_lohn = wahl.pop(pruefen.PERSON, None), pruefen.LOHN in wahl
        wahl.pop(pruefen.LOHN, None)
        neu, notiz = pruefen.vergleiche(gelesen, antwort, vorhanden, wahl, geprueft, fach, eindeutig)
        # Lohnanteil und Person hängen auch vom Fach ab, das erst jetzt feststeht. Wer sie selbst geleert hat, will sie leer.
        fach, von_hand = vorhanden.get(pruefen.FACH) or neu.get(pruefen.FACH), felder_von_hand(beleg, zeilen)
        zaehlt = lambda name: name in vorhanden or felder[name].pk not in von_hand  # noqa: E731
        if mit_lohn and zaehlt(pruefen.LOHN):
            dazu, mehr = pruefen.lohnanteil(beleg.get_effective_content() or "", antwort, vorhanden.get(pruefen.LOHN), geprueft, fach == pruefen.HANDWERK)
            neu, notiz = neu | dazu, notiz + mehr
        if personen and einstellung and zaehlt(pruefen.PERSON):
            liste, regel = genannte(beleg, einstellung, fach)
            wahl[pruefen.PERSON] = personen
            dazu, mehr = pruefen.wem(liste, regel, antwort, vorhanden.get(pruefen.PERSON), personen, geprueft)
            neu, notiz = neu | dazu, notiz + mehr
        notiz += hinweise + (hinweise_person if personen else [])
        for name, wert in neu.items():
            schreibe(beleg, felder[name], zeilen, wahl[name][wert] if wahl.get(name) else wert)
        # Ohne Notiz gälte der Beleg weiter als offen.
        vermerke(beleg, "; ".join(notiz) or "gelesen, nichts Auffälliges")
        if neu:
            beleg.save(update_fields=["modified"])


def mache_sichtbar(nummer):
    from documents.caching import clear_document_caches
    from documents.tasks import index_document

    clear_document_caches(nummer)
    index_document.delay(nummer)


@shared_task
def lies_steuerfelder(nummer):
    from documents.models import Document
    from paperless.config import AIConfig

    beleg = Document.objects.filter(pk=nummer).first()
    if beleg and beleg.notes.filter(note__startswith=NOTIZ).exists():
        return
    text = (beleg.get_effective_content() or "").strip() if beleg else ""
    felder = felder_im_archiv()
    if not AIConfig().ai_enabled or not text or not felder:
        return
    einstellung, hinweise = haushalt() if pruefen.PERSON in felder else (None, [])
    ausgestellt = belegdatum(beleg)
    gelesen, wahl = vorbereitet(text, ausgestellt, felder, einstellung)
    try:
        antwort = frage(text, ausgestellt, gelesen, *wahl)
    except Exception as fehler:
        spaeter = geht_spaeter(fehler)
        if not spaeter or vergeblich(nummer, fehler):
            # Paperless zeigt nur eigene Aufgaben an, ein Fehler fiele sonst niemandem auf.
            vermerke(beleg, f"nicht gelesen, Claude meldet seit {TAGE} Tagen Fehler" if spaeter else "nicht gelesen, Claude gab keine brauchbare Antwort")
            mache_sichtbar(nummer)
        raise
    trage_ein(nummer, gelesen, antwort, regeln.kategorie(text)[1], einstellung, hinweise)
    mache_sichtbar(nummer)


@shared_task(name="steuerarchiv_steuerfelder.nachholen")
def nachholen():
    # Zufällig, damit ein Beleg, an dem es immer scheitert, die anderen nicht aufhält.
    for nummer in offene().order_by("?").values_list("pk", flat=True)[:HOECHSTENS]:
        try:
            lies_steuerfelder(nummer)
        except Exception as fehler:
            logging.getLogger("paperless.workflows.ai").warning("Steuerfelder von Beleg %s nicht gelesen: %s", nummer, fehler)
            if geht_spaeter(fehler):
                # Den anderen ginge es ebenso.
                return


def und_steuerfelder(aktion, beleg, logging_group=None):
    try:
        return EINORDNEN(aktion, beleg, logging_group)
    finally:
        # Ohne Notiz ist nichts eingeordnet: Es kommt später noch einmal dran, oder ein „Hinweis an Claude“ hat schon gewirkt.
        if offene().filter(pk=beleg.pk).exists():
            lies_steuerfelder.delay(beleg.pk)


class Steuerfelder(AppConfig):
    name = "steuerarchiv_steuerfelder"

    def ready(self):
        from django.conf import settings
        from documents.workflows import ai

        global EINORDNEN
        EINORDNEN, ai.apply_ai_suggestions_to_document = ai.apply_ai_suggestions_to_document, und_steuerfelder
        settings.CELERY_BEAT_SCHEDULE["Offene Steuerfelder von Claude lesen lassen"] = {
            "task": nachholen.name, "schedule": WARTEN, "options": {"expires": WARTEN}}
