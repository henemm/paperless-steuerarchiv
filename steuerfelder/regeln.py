"""Liest Steuerfelder ohne Sprachmodell aus dem Text eines Belegs. Was nicht eindeutig dasteht, fehlt im Ergebnis."""

import re
from datetime import date

BETRAG = re.compile(r"(?<![\d.,'])(\d{1,3}(?:[.' ]\d{3})+,\d{2}|\d{1,3}(?:[,']\d{3})+\.\d{2}|\d+[.,]\d{2})(?![\d.,]*\d|\s*(?:%|Cent|ct))")
MONATE = ["jan", "feb", "mär", "apr", "mai", "jun", "jul", "aug", "sep", "okt", "nov", "dez"]
TAG = re.compile(
    r"(?<![\d.])(?:(?P<j>20\d\d)-(?P<m>\d\d)-(?P<t>\d\d)|(?P<t2>\d{1,2})\.\s?(?:(?P<m2>\d{1,2})\.\s?|(?P<w>[A-Za-zä]{3,9})\.?\s)(?P<j2>20\d\d|\d\d))(?!\d)")

# Von eindeutig nach weniger eindeutig. Es gilt die erste Zeile dieser Liste, zu der es genau einen Betrag gibt.
SUMMEN = [re.compile(muster, re.I) for muster in (
    r"rechnungsbetrag|gesamtbetrag|gesamtsumme|endbetrag|endsumme|bruttobetrag|gesamt brutto|summe brutto|invoice total|total amount",
    r"gutschriftbetrag|gutschriftsbetrag|erstattung|nachzahlung|jahresbeitrag|gesamtbeitrag|zu zahlen|zahlbetrag|^\s*total\b",
    r"^\s*(summe|gesamt|betrag|beitrag)\b",
)]
KEINE_SUMME = re.compile(r"netto|skonto|enthalten|zwischensumme|restbetrag|abschlag|mwst|ust\b|mehrwertsteuer|lohnanteil|arbeitskosten|gegeben|rückgeld", re.I)
LOHN = re.compile(r"lohnanteil|lohnkosten|arbeitskosten|lohn- (?:und|,)|arbeits- (?:und|,)|§\s?35a", re.I)
GEZAHLT = re.compile(r"abgebucht|abbuchung|eingezogen|einzug|bezahlt|gezahlt|zahlung (?:vom|am|erhalten|erfolgt)|(?:geldspende|zuwendung) vom|tag der zuwendung|belastet|dankend erhalten|(?:buchen|ziehen) wir|\bpaid\b", re.I)
ZEITRAUM = re.compile(r"zeitraum|\d\s*(?:-|–|bis)\s*\d{1,2}\.\s?\d{1,2}\.", re.I)
FRIST = re.compile(r"\bbis\b|spätestens|fällig|kündbar|kündigung|einspruch|zahlungsziel", re.I)
ARTEN = [(name, re.compile(muster, re.I)) for name, muster in (
    ("Lastschrift", r"lastschrift|abgebucht|abbuch|eingezogen|sepa-mandat|bankeinzug"),
    ("Onlinedienst", r"paypal|klarna|amazon pay|apple pay|google pay|giropay"),
    ("Karte", r"girocard|kreditkarte|ec-karte|kartenzahlung|\bvisa\b|mastercard|maestro"),
    ("Bar", r"(?<!\d )(?<!\d)\bbar\b|barzahlung"),
    ("Überweisung", r"überweis"),
)]
# Passt genau eine der eindeutigen, gilt sie; passt keine, die allgemeinen Wörter der Handwerker. Passen mehrere, bleibt es offen.
KATEGORIEN = [(name, re.compile(muster, re.I)) for name, muster in (
    ("Spenden", r"zuwendungsbestätigung|geldzuwendung|sachzuwendung|spendenbescheinigung|spendenquittung|geldspende"),
    ("Einkommen und Lohn", r"lohnsteuerbescheinigung|gehaltsabrechnung|entgeltabrechnung|rentenbezug|bescheid für 20\d\d über einkommensteuer"),
    ("Kapitalerträge", r"kapitalertr|zinsbescheinigung|zinsertr|dividende"),
    ("Kinder", r"\bkita|kindertages|\bhort\b|kinderbetreuung"),
    ("Gesundheit", r"arztpraxis|\bdr\. med|ärztin|apotheke\b|\bpat(?:ienten)?\.?-nr|\bgoä\b|\bgoz\b|physiotherap|krankenhaus|optiker|zuzahlung"),
    ("Versicherung und Vorsorge", r"haftpflicht|versicherungsschein|versicherungsnummer|versicherungsbeitrag"),
    ("Energetische Sanierung", r"wärmepumpe|wärmedämm|energetische|heizungstausch|§\s?35c"),
    ("Arbeit", r"notebook|laptop|dockingstation|docking station|fachbuch|fortbildung|seminar|arbeitsmittel|bewirtung|dienstreise"),
)]
HANDWERK = re.compile(
    r"lohnanteil|arbeitskosten|arbeitszeit|monteur|geselle|meisterbetrieb|schornstein|handwerk|wartung|haustechnik|sanitär|elektro\b|montage|maler|dachdeck"
    r"|garten|haushaltshilfe|reinigung|§\s?35a", re.I)


def cent(text):
    ganz, rest = re.sub(r"[.,' ]", "", text[:-3]), text[-2:]
    return f"{int(ganz)}.{rest}"


def tage(zeile):
    for t in TAG.finditer(zeile):
        monat = t["m"] or t["m2"] or next((i for i, m in enumerate(MONATE, 1) if (t["w"] or "").lower().startswith(m)), 0)
        jahr = int(t["j"] or t["j2"])
        try:
            yield date(jahr + 2000 * (jahr < 100), int(monat), int(t["t"] or t["t2"]))
        except ValueError:
            continue


def einziger(werte):
    werte = set(werte)
    return werte.pop() if len(werte) == 1 else None


def betraege(zeilen, muster, ausser=None):
    """Der letzte Betrag jeder passenden Zeile; steht dort keiner, der erste der nächsten Zeile."""
    for nummer, zeile in enumerate(zeilen):
        if not muster.search(zeile) or ausser and ausser.search(zeile):
            continue
        hier = BETRAG.findall(zeile)
        darunter = BETRAG.findall(zeilen[nummer + 1]) if nummer + 1 < len(zeilen) else []
        if hier or darunter:
            yield cent(hier[-1] if hier else darunter[0])


def gezahlt_am(zeilen):
    """Der Tag aus der Zeile, die von der Zahlung spricht; fehlt er dort, aus den Zeilen direkt darüber und darunter."""
    hier = [t for z in zeilen if GEZAHLT.search(z) for t in tage(z)]
    if hier:
        return einziger(hier)
    nachbarn = {n + d for n, z in enumerate(zeilen) if GEZAHLT.search(z) for d in (-1, 1) if 0 <= n + d < len(zeilen)}
    return einziger(t for n in nachbarn if not FRIST.search(zeilen[n]) and not ZEITRAUM.search(zeilen[n]) for t in tage(zeilen[n]))


def frist(zeilen):
    """Der späteste genannte Tag. Endet die Zeile vor dem Tag („spätestens am“), zählt der Anfang der nächsten."""
    passend = [n for n, z in enumerate(zeilen) if FRIST.search(z) and not GEZAHLT.search(z) and not ZEITRAUM.search(z)]
    gefunden = [t for n in passend for t in tage(zeilen[n])]
    gefunden += [t for n in passend if re.search(r"\b(?:am|zum|bis|bis zum)$", zeilen[n]) for z in zeilen[n + 1:n + 2] for t in list(tage(z))[:1]]
    return max(gefunden, default=None)


def kategorie(text):
    passend = [name for name, muster in KATEGORIEN if muster.search(text)]
    if passend:
        return passend[0] if len(passend) == 1 else None
    return "Handwerker und Haushaltshilfe" if HANDWERK.search(text) else None


def art(text):
    gefunden = [name for name, muster in ARTEN if muster.search(text)]
    return gefunden[0] if len(gefunden) == 1 else None


def lies(text, ausgestellt=None, steuer=True):
    zeilen = [z.strip() for z in text.splitlines() if z.strip()]
    summen = [re.compile("bruttoarbeitslohn", re.I)] if re.search("lohnsteuerbescheinigung", text, re.I) else SUMMEN
    werte = {
        "Betrag": next((b for muster in summen if (b := einziger(betraege(zeilen, muster, KEINE_SUMME)))), None),
        "Lohnanteil": einziger(betraege(zeilen, LOHN, re.compile(r"netto|bruttoarbeitslohn", re.I))),
        "Zahlungsdatum": gezahlt_am(zeilen),
        "Zahlungsart": art(text),
        "Frist": frist(zeilen),
    }
    if steuer:
        fuer = re.search(r"(?:kalenderjahr|bescheid für|bescheinigung für|steuerjahr|veranlagungszeitraum|für das jahr)\s+(20\d\d)", text, re.I)
        werte["Steuerjahr"] = (
            werte["Zahlungsdatum"].year if werte["Zahlungsdatum"] else int(fuer[1]) if fuer else ausgestellt.year if ausgestellt else None)
        werte["Steuerkategorie"] = kategorie(text)
    return {feld: wert.isoformat() if isinstance(wert, date) else wert for feld, wert in werte.items() if wert is not None}
