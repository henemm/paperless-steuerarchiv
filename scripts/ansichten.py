"""Die festen Ansichten, wer sie zu sehen bekommt, und woher die Vorschläge beim Öffnen kommen.

Steht vor ordnung.py und konten.py, beides läuft als ein Programm.
"""

from documents.models import SavedView, UiSettings

# Kein gleitender Wert: Umgestellt wird, wenn die Erklärung zu diesem Jahr abgegeben ist.
STEUERJAHR = 2026
FRISTEN = "Fristen – nächste 60 Tage"
PRUEFEN = "Eingang – bitte prüfen"
STEUER = f"Steuer {STEUERJAHR}"
BERATER = "Für den Steuerberater"
LUECKEN = "Ohne Absender oder Art"
STARTSEITE = [FRISTEN, PRUEFEN]
# Nur mit Claude, die Seitenleiste zeigt die Anzahl.
RUECKFRAGEN = "Rückfragen von Claude"
OHNE_LOHN = "Handwerker ohne Lohnanteil"
ANSICHTEN = [*STARTSEITE, STEUER, BERATER, LUECKEN, RUECKFRAGEN, OHNE_LOHN]
# Steht in den Einstellungen je Konto, die Oberfläche schickt den Eintrag beim Speichern unverändert zurück.
MERKER = "steuerarchiv_ansichten"
MERKER_VORSCHLAEGE = "steuerarchiv_vorschlaege"


def zeige_ansichten(konten):
    """Jede Ansicht wird je Konto nur einmal eingeblendet: Was jemand danach ausblendet, bleibt weg."""
    nummern = {ansicht.name: ansicht.pk for ansicht in SavedView.objects.filter(name__in=ANSICHTEN, owner=None)}
    for konto in konten:
        eintrag, _ = UiSettings.objects.get_or_create(user=konto, defaults={"settings": {}})
        alles = eintrag.settings or {}
        gemerkt = alles.get(MERKER, [])
        neu = [name for name in ANSICHTEN if name in nummern and name not in gemerkt]
        if not neu:
            continue
        bisher = alles.setdefault("saved_views", {})
        for ort, namen in (("dashboard", STARTSEITE), ("sidebar", ANSICHTEN)):
            dazu = [nummern[name] for name in neu if name in namen]
            for schluessel in (f"{ort}_views_visible_ids", f"{ort}_views_sort_order"):
                liste = bisher.get(schluessel) or []
                bisher[schluessel] = liste + [nummer for nummer in dazu if nummer not in liste]
        alles[MERKER] = gemerkt + neu
        eintrag.settings = alles
        eintrag.save()


def zeige_vorschlaege(konten):
    """Mit eingeschalteter KI zeigt die Oberfläche von Haus aus nur deren Vorschläge, nicht die des eingebauten Lernens.

    Je Konto einmal auf beide gestellt. Wer nur das eingebaute Lernen gewählt hat, behält es. Ob ein Mensch „KI“ selbst
    gewählt hat, ist beim ersten Mal nicht zu erkennen, die Oberfläche speichert auch ihre Voreinstellung. Danach gilt,
    was er wählt.
    """
    for konto in konten:
        eintrag, _ = UiSettings.objects.get_or_create(user=konto, defaults={"settings": {}})
        alles = eintrag.settings or {}
        if alles.get(MERKER_VORSCHLAEGE):
            continue
        bearbeiten = alles.get("document_editing") or {}
        if bearbeiten.get("suggestion_source") != "ml":
            alles["document_editing"] = bearbeiten | {"suggestion_source": "both"}
        alles[MERKER_VORSCHLAEGE] = True
        eintrag.settings = alles
        eintrag.save()
