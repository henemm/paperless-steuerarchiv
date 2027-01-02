"""Claude handelt nach dem Feld „Hinweis an Claude“ und antwortet im Feld „Antwort von Claude“. Läuft in Paperless selbst.

Gleich nach dem Speichern eines Belegs sieht ein Empfänger nach, ob ein Hinweis offen ist, und stellt dann eine Aufgabe ein.
Offen ist er, wenn ihn laut Verlauf zuletzt ein Mensch geändert hat und dieser Eintrag noch nicht als beantwortet vermerkt
ist. Der Vermerk steht am Eintrag selbst: Derselbe Hinweis wirkt nur einmal, ein geänderter noch einmal, und was hier oder
von den Konten für Claude geschrieben wird, löst nichts aus. Notizen liest Claude dabei nicht.

Ein Hinweis geht vor Regeln und Zuordnungsliste. Ein geprüfter Beleg bleibt, ebenso was ein Mensch eingetragen hat. Solange
ein neuer Beleg noch eingeordnet wird, wartet der Hinweis, sonst überschriebe das Einordnen ihn.
"""

import logging
import os

from celery import shared_task
from django.apps import AppConfig

from . import pruefen

# Wie beim Einordnen: Sekunden zwischen zwei Läufen, die Offenes nachholen, und Belege je Lauf.
WARTEN = int(os.environ.get("EINORDNEN_WARTEN", "900"))
HOECHSTENS = 10
HINWEIS, ANTWORT = "Hinweis an Claude", "Antwort von Claude"
TEXT, BEANTWORTET = "value_long_text", "steuerarchiv_beantwortet"
GEPRUEFT = ("Nichts geändert, der Beleg ist als „geprüft“ markiert. Soll der Hinweis gelten, nimm „geprüft“ zurück und "
            "ergänze den Hinweis.")
UNLESBAR = "Nichts geändert, ich konnte den Hinweis nicht auswerten. Formuliere ihn bitte anders, dann versuche ich es noch einmal."


def ist_mensch(konto):
    from steuerarchiv_sperre.apps import ALLTAG, konto_art

    return bool(konto) and konto_art(konto) is None and (konto.is_superuser or konto.groups.filter(name=ALLTAG).exists())


def offene(**beleg):
    """Nummer des Belegs → (Eintrag im Verlauf, Hinweis)."""
    from auditlog.models import LogEntry
    from documents.models import CustomFieldInstance, Document

    zeilen = CustomFieldInstance.objects.filter(field__name__iexact=HINWEIS, document__in=Document.objects.filter(root_document=None, **beleg))
    texte = {z.pk: (z.document_id, getattr(z, TEXT)) for z in zeilen}
    verlauf = LogEntry.objects.get_for_model(CustomFieldInstance).filter(object_id__in=texte, changes__has_key=TEXT)
    letzte = {e.object_id: e for e in verlauf.select_related("actor").order_by("pk")}
    return {
        texte[zeile][0]: (e, (texte[zeile][1] or "").strip()) for zeile, e in letzte.items()
        # Der Vergleich mit dem Verlauf schließt aus, was an ihm vorbei geschrieben wurde.
        if not (e.additional_data or {}).get(BEANTWORTET) and str(e.changes[TEXT][1]) == str(texte[zeile][1]) and ist_mensch(e.actor)
    }


def wird_noch_eingeordnet(beleg):
    from documents.models import WorkflowAction
    from steuerarchiv_steuerfelder import apps as steuerfelder

    if not (beleg.get_effective_content() or "").strip():
        return False
    # Erst „Eingang“, dann die Notiz: Wird das Einordnen dazwischen fertig, ist die Notiz da.
    im_eingang = beleg.tags.filter(is_inbox_tag=True).exists()
    if beleg.notes.filter(note__startswith=steuerfelder.EINGEORDNET).exists():
        return steuerfelder.offene().filter(pk=beleg.pk).exists()
    ki = WorkflowAction.objects.filter(type=WorkflowAction.WorkflowActionType.APPLY_AI_SUGGESTIONS, workflows__enabled=True)
    return im_eingang and ki.exists()


def zeilen_von(beleg):
    from documents.models import CustomFieldInstance

    return list(CustomFieldInstance.objects.select_related("field").filter(document=beleg))


def ist_geprueft(zeilen):
    return any(z.value is True and z.field.name.lower() == "geprüft" for z in zeilen)


def frage(beleg, hinweis):
    from steuerarchiv_einordnen.apps import vorhandene
    from steuerarchiv_steuerfelder import apps as steuerfelder

    listen, felder, zeilen = vorhandene(beleg.owner), steuerfelder.felder_im_archiv(), zeilen_von(beleg)
    namen = {art: sorted(e.name for e in liste) for art, liste in listen.items()}
    nach_feld = {f.pk: name for name, f in felder.items()}
    ausgestellt = steuerfelder.belegdatum(beleg)
    abgelegt = {
        "titel": beleg.title, "datum": str(ausgestellt) if ausgestellt else None, "absender": getattr(beleg.correspondent, "name", None),
        "art": getattr(beleg.document_type, "name", None), "tags": sorted(tag.name for tag in beleg.tags.all()),
    } | {nach_feld[z.field_id]: steuerfelder.lesbar(z) for z in zeilen if z.field_id in nach_feld and z.value not in (None, "")}
    letzte = next((getattr(z, TEXT) for z in zeilen if z.field.name.lower() == ANTWORT.lower()), None)
    wahl = [steuerfelder.auswahl(felder.get(f)) for f in ("Zahlungsart", "Steuerkategorie", "Person")]
    return pruefen.lies(steuerfelder.rufe(
        "hinweis", pruefen.AUFTRAG,
        pruefen.frage(hinweis, letzte, abgelegt, namen["correspondents"], beleg.get_effective_content() or "", ausgestellt),
        pruefen.form(namen["document_types"], namen["tags"], *wahl)), wahl[2])


def setze_angaben(beleg, antwort, listen, fest):
    """Titel, Datum, Absender und Art. Gibt zurück, was geändert ist und was bleibt."""
    from documents.models import Correspondent
    from steuerarchiv_einordnen.apps import einheitlich

    def vorhanden(art, name):
        return next((e for e in listen[art] if name and einheitlich(e.name) == einheitlich(name)), None)

    werte = {"titel": ("title", antwort["titel"]), "datum": ("created", antwort["datum"]),
             "absender": ("correspondent", vorhanden("correspondents", antwort["absender"]) or antwort["absender"]),
             "art": ("document_type", vorhanden("document_types", antwort["art"]))}
    geaendert, bleibt = [], []
    for name, (feld, wert) in werte.items():
        alt = getattr(beleg, feld)
        if not wert or wert == alt:
            continue
        if feld in fest:
            bleibt.append(f"{pruefen.ANGABEN[name]} {pruefen.zeige(alt)}, nach dem Hinweis wäre es {pruefen.zeige(wert)}")
            continue
        geaendert.append(f"{pruefen.ANGABEN[name]} {pruefen.zeige(wert)}, vorher {pruefen.zeige(alt)}")
        if feld == "correspondent" and isinstance(wert, str):
            wert, _ = Correspondent.objects.get_or_create(name=wert, owner=beleg.owner, defaults={"matching_algorithm": Correspondent.MATCH_AUTO})
        setattr(beleg, feld, wert)
    beleg.save(update_fields=["title", "created", "correspondent", "document_type", "modified"])
    return geaendert, bleibt


def setze_tags(beleg, antwort, listen, fest, gewaehlt):
    dazu = {tag for tag in listen["tags"] if tag.name in antwort["tags_dazu"]}
    # Paperless setzt übergeordnete Schlagwörter immer mit.
    dazu |= {oben for tag in dazu for oben in tag.get_ancestors()} & {*listen["tags"]}
    bisher = {*beleg.tags.all()}
    dazu, weg = dazu - bisher, {tag for tag in bisher & {*listen["tags"]} if tag.name in antwort["tags_weg"]} - dazu
    name = lambda tags: ", ".join(sorted(pruefen.zeige(tag) for tag in tags))  # noqa: E731
    if "tags" in fest and (dazu or weg):
        return [], [f"Schlagwörter {name(bisher) or 'leer'}"]
    bleibt = {tag for tag in weg if tag.pk in gewaehlt}
    beleg.tags.add(*dazu)
    beleg.tags.remove(*(weg - bleibt))
    geaendert = [f"Schlagwort {name(tags)} {was}" for tags, was in ((dazu, "ergänzt"), (weg - bleibt, "entfernt")) if tags]
    return geaendert, [f"Schlagwort {name(bleibt)}"] if bleibt else []


def setze_felder(beleg, antwort):
    from documents.models import CustomFieldInstance
    from steuerarchiv_steuerfelder import apps as steuerfelder
    from steuerarchiv_steuerfelder import pruefen as form

    felder, zeilen = steuerfelder.felder_im_archiv(), zeilen_von(beleg)
    von_hand, nach_feld = steuerfelder.felder_von_hand(beleg, zeilen), {z.field_id: z for z in zeilen}
    neu = dict.fromkeys(antwort["leeren"]) | antwort["felder"]
    geaendert, bleibt = [], []
    steuer_fehlt = not beleg.tags.filter(name__iexact="Steuer").exists()
    # Das Fach zuerst: Mit ihm kommt das Schlagwort „Steuer“ dazu, das auch das Steuerjahr braucht.
    for name in sorted((f for f in form.FELDER if f in neu and f in felder), key=lambda f: f != form.FACH):
        feld, wert, zeile = felder[name], neu[name], nach_feld.get(felder[name].pk)
        alt = steuerfelder.lesbar(zeile) if zeile and zeile.value not in (None, "") else None
        zeige = lambda w, name=name: form.zeige(name, int(w) if form.TYPEN[name] == "integer" else w) if w is not None else "leer"  # noqa: E731
        if str(wert) == str(alt) or feld.data_type == "select" and wert and wert not in steuerfelder.auswahl(feld):
            continue
        if feld.pk in von_hand:
            bleibt.append(f"{name} {zeige(alt)}, nach dem Hinweis wäre es {zeige(wert)}")
            continue
        if wert and name in form.NUR_STEUER and not steuerfelder.ist_steuerbeleg(beleg, name == form.FACH, False):
            antwort["unlesbar"].append(f"{name} {zeige(wert)}, weil das Schlagwort „Steuer“ fehlt")
            continue
        geaendert.append(f"{name} {zeige(wert)}, vorher {zeige(alt)}")
        if wert is not None:
            wert = f"EUR{wert}" if feld.data_type == "monetary" else steuerfelder.auswahl(feld)[wert] if feld.data_type == "select" else wert
        spalte = CustomFieldInstance.get_value_field_name(feld.data_type)
        CustomFieldInstance.objects.update_or_create(document=beleg, field=feld, defaults={spalte: wert})
    if steuer_fehlt and beleg.tags.filter(name__iexact="Steuer").exists():
        geaendert.append("Schlagwort „Steuer“ ergänzt")
    return geaendert, bleibt


def setze_um(beleg, antwort):
    """Ändert den Beleg und gibt den Text der Antwort zurück."""
    from steuerarchiv_einordnen.apps import von_hand_geaendert, von_menschen, vorhandene

    if ist_geprueft(zeilen_von(beleg)):
        return GEPRUEFT
    if antwort["rueckfrage"]:
        return f"{pruefen.RUECKFRAGE} {antwort['rueckfrage']}"
    listen, fest = vorhandene(beleg.owner), von_hand_geaendert(beleg)
    gewaehlt, tags = von_menschen(beleg, set())
    teile = [setze_angaben(beleg, antwort, listen, fest | gewaehlt), setze_tags(beleg, antwort, listen, fest, tags), setze_felder(beleg, antwort)]
    return pruefen.antworttext([t for g, _ in teile for t in g], [t for _, b in teile for t in b], antwort["unlesbar"], antwort["begruendung"])


def schliesse_ab(nummer, eintrag, mache):
    """Trägt ein, was „mache“ als Antwort zurückgibt, aber nur, wenn der Hinweis noch derselbe und noch offen ist."""
    from auditlog.models import LogEntry
    from django.db import transaction
    from documents.models import CustomField, CustomFieldInstance, Document
    from documents.signals.handlers import send_websocket_document_updated
    from steuerarchiv_steuerfelder.apps import mache_sichtbar

    with transaction.atomic():
        beleg = Document.objects.select_for_update(of=("self",)).filter(pk=nummer).first()
        # Wer gleichzeitig speichert, wartet hier, und sein Hinweis gilt als neuer.
        list(CustomFieldInstance.objects.select_for_update(of=("self",)).filter(document=nummer))
        if beleg is None or offene(pk=nummer).get(nummer, (None,))[0] != eintrag:
            return
        text, feld = mache(beleg), CustomField.objects.filter(name__iexact=ANTWORT, data_type="longtext").first()
        if text is not None and feld:
            CustomFieldInstance.objects.update_or_create(document=beleg, field=feld, defaults={TEXT: text})
        LogEntry.objects.filter(pk=eintrag.pk).update(additional_data=(eintrag.additional_data or {}) | {BEANTWORTET: True})
        beleg.save(update_fields=["modified"])
    mache_sichtbar(nummer)
    # Damit eine offene Ansicht des Belegs die Antwort zeigt.
    send_websocket_document_updated(sender=None, document=beleg)


def nimm_rueckfrage_zurueck(beleg):
    """Wer den Hinweis leert, will auch keine Rückfrage mehr dazu."""
    antwort = next((getattr(z, TEXT) or "" for z in zeilen_von(beleg) if z.field.name.lower() == ANTWORT.lower()), "")
    return "" if antwort.startswith(pruefen.RUECKFRAGE) else None


@shared_task
def lies_hinweis(nummer):
    from documents.models import Document
    from paperless.config import AIConfig
    from steuerarchiv_steuerfelder.apps import geht_spaeter

    beleg, (eintrag, hinweis) = Document.objects.filter(pk=nummer).first(), offene(pk=nummer).get(nummer, (None, ""))
    if not beleg or not eintrag or not AIConfig().ai_enabled:
        return
    if not hinweis:
        return schliesse_ab(nummer, eintrag, nimm_rueckfrage_zurueck)
    if ist_geprueft(zeilen_von(beleg)):
        return schliesse_ab(nummer, eintrag, lambda _: GEPRUEFT)
    if wird_noch_eingeordnet(beleg):
        return
    try:
        antwort = frage(beleg, hinweis)
    except Exception as fehler:
        # Eine Störung verbraucht den Hinweis nie. Liegt es an ihm, meldet der Vermittler das eigens.
        if not geht_spaeter(fehler):
            schliesse_ab(nummer, eintrag, lambda _: UNLESBAR)
        raise
    schliesse_ab(nummer, eintrag, lambda beleg: setze_um(beleg, antwort))


@shared_task(name="steuerarchiv_hinweis.nachholen")
def nachholen():
    from documents.models import Document
    from steuerarchiv_steuerfelder.apps import geht_spaeter

    # Zufällig, damit ein Beleg, an dem es immer scheitert, die anderen nicht aufhält.
    for nummer in Document.objects.filter(pk__in=offene()).order_by("?").values_list("pk", flat=True)[:HOECHSTENS]:
        try:
            lies_hinweis(nummer)
        except Exception as fehler:
            logging.getLogger("paperless.workflows.ai").warning("Hinweis an Beleg %s nicht bearbeitet: %s", nummer, fehler)
            if geht_spaeter(fehler):
                # Den anderen ginge es ebenso.
                return


def sieh_nach(sender=None, document=None, **_):
    """Nach jedem Speichern eines Belegs, einzeln oder über die Sammelbearbeitung. Scheitert es hier, holt es das Nachholen nach."""
    from django.db import transaction

    try:
        nummer = document.root_document_id or document.pk
        if nummer in offene(pk=nummer):
            transaction.on_commit(lambda: lies_hinweis.delay(nummer), robust=True)
    except Exception:
        logging.getLogger("paperless.workflows.ai").exception("Hinweis an Beleg %s nicht angestoßen", document.pk)


def nach_dem_einordnen(sender=None, **_):
    """Ein Hinweis, der auf das Einordnen gewartet hat."""
    nummer = sender.request.args[0]
    if nummer in offene(pk=nummer):
        lies_hinweis.delay(nummer)


class Hinweis(AppConfig):
    name = "steuerarchiv_hinweis"

    def ready(self):
        from celery.signals import task_postrun
        from django.conf import settings
        from documents.signals import document_updated
        from steuerarchiv_steuerfelder.apps import lies_steuerfelder

        document_updated.connect(sieh_nach)
        task_postrun.connect(nach_dem_einordnen, sender=lies_steuerfelder)
        settings.CELERY_BEAT_SCHEDULE["Offene Hinweise von Claude bearbeiten lassen"] = {
            "task": nachholen.name, "schedule": WARTEN, "options": {"expires": WARTEN}}
