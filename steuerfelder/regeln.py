"""Liest Steuerfelder ohne Sprachmodell aus dem Text eines Belegs. Was nicht eindeutig dasteht, fehlt im Ergebnis."""

import re
from datetime import date

BETRAG = re.compile(r"(?<![\d.,'])(\d{1,3}(?:[.' ]\d{3})+,\d{2}|\d{1,3}(?:[,']\d{3})+\.\d{2}|\d+[.,]\d{2})(?![\d.,]*\d|\s*(?:%|Cent|ct))")
MONATE = ["jan", "feb", "mär", "apr", "mai", "jun", "jul", "aug", "sep", "okt", "nov", "dez"]
TAG = re.compile(
    r"(?<![\d.])(?:(?P<j>20\d\d)-(?P<m>\d\d)-(?P<t>\d\d)|(?P<t2>\d{1,2})\.\s?(?:(?P<m2>\d{1,2})\.\s?|(?P<w>[A-Za-zä]{3,9})\.?\s)(?P<j2>20\d\d|\d\d))(?!\d)")

# Von eindeutig nach weniger eindeutig. Es gilt die erste Zeile dieser Liste, zu der es genau einen Betrag gibt.
SUMMEN = [re.compile(muster, re.I) for muster in (
    r"rechnungsbetrag|zu zahlender betrag|gesamtbetrag|bruttosumme|gesamtsumme|endbetrag|endsumme|bruttobetrag|gesamt brutto|summe brutto|invoice total|total amount",
    r"gutschriftbetrag|gutschriftsbetrag|erstattung|nachzahlung|jahresbeitrag|mitgliedsbeitrag|gesamtbeitrag|zu zahlen|zahlbetrag|^\s*total\b",
    r"^\s*(summe|gesamt|betrag|beitrag)\b",
    r"^[\d.,]+ kWh [\d.,]+ ?€$",
)]
KEINE_SUMME = re.compile(r"netto|skonto|enthalten|zwischensumme|restbetrag|abschlag|summe der insgesamt|mwst|ust\b|mehrwertsteuer|lohnanteil|arbeitskosten|gegeben|rückgeld", re.I)
LOHN = re.compile(r"lohnanteil|lohnkosten|arbeitskosten|lohn- (?:und|,)|arbeits- (?:und|,)|§\s?35a", re.I)
GEZAHLT = re.compile(r"abgebucht|abbuchung|eingezogen|einzug|bezahlt|gezahlt|zahlung (?:vom|am|erhalten|erfolgt)|(?:geldspende|zuwendung) vom|tag der zuwendung|belastet|dankend erhalten|(?:buchen|ziehen) wir|\bpaid\b", re.I)
ZEITRAUM = re.compile(r"zeitraum|\d\s*(?:-|–|bis)\s*\d{1,2}\.\s?\d{1,2}\.", re.I)
KEINE_ZAHLUNG = re.compile(r"\bbis\b|spätestens|fällig|kündbar|kündigung|einspruch|zahlungsziel", re.I)
# Eine Frist ist nur, was ohne Handeln verfällt. Ein Zahlungsziel ist keine.
TERMIN = re.compile(r"kündbar|kündigung|kündigen|gekündigt werden|einspr[uü]ch|widerspr[uü]ch|einzureichen|einreich|abgabefrist|abgabe bis|abzugeben|vorzulegen"
                    r"|widerrufen|widerrufsfrist|stornier|rücktritt|zurücktreten|anmeldung|\bantrag\b|\bklage\b|\breichen sie\b|\bgeben sie\b.*\bab\b", re.I)
SPAETESTENS = re.compile(r"\bbis\b|spätestens|frist|kündbar|kündigungstermin", re.I)
ZAHLEN = re.compile(r"zahl(?:bar|en|ung)|begleich|überweis|fällig|skonto|\babzug\b|\bpayment\b|\bdue\b", re.I)
# Breiter als TERMIN: Was davon in der Nähe steht, schützt einen Tag davor, als Zahlungsziel aus dem Archiv zu gehen.
SCHUTZ = re.compile(
    r"k(?:ü|ue?)nd(?:ig|bar)|einspr[uü]ch|widerspr|widerruf|klage\b|antrag|beantrag|erklärung|einreich|einzureich|\breichen sie|abgabe|abzugeben|vorzulegen"
    r"|verlänger|rücktritt|zurück(?:zu)?tret|storn|beende|anmeldung|wahlrecht|\bformular|\bcancel|\bobject|\bappeal|tax return|\bsubmit", re.I)
ARTEN = [(name, re.compile(muster, re.I)) for name, muster in (
    ("Lastschrift", r"lastschrift|abgebucht|abbuch|eingezogen|sepa-mandat|bankeinzug"),
    ("Onlinedienst", r"paypal|klarna|amazon pay|apple pay|google pay|giropay"),
    ("Karte", r"girocard|kreditkarte|ec-karte|kartenzahlung|\bvisa\b|mastercard|maestro"),
    ("Bar", r"(?<!\d )(?<!\d)\bbar\b|barzahlung"),
    ("Überweisung", r"überweis"),
)]
# Passt genau eine, gilt ihr Fach; passen mehrere, bleibt es offen. Passt keine, gelten die allgemeinen Wörter weiter unten.
KATEGORIEN = [(name, re.compile(muster, re.I)) for name, muster in (
    ("Spenden", r"zuwendungsbestätigung|geldzuwendung|des zuwendenden|sachzuwendung|spendenbescheinigung|spendenquittung|geldspende"),
    ("Einkommen und Lohn", r"lohnsteuerbescheinigung|gehaltsabrechnung|entgeltabrechnung|rentenbezug|bruttobetrag der rente|bescheid für 20\d\d über einkommensteuer"),
    ("Kapitalerträge", r"kapitalertr|zinsertr|dividende"),
    ("Beteiligungen", r"anteils?tausch|liste der gesellschafter|gesellschafterliste"),
    ("Kinder", r"\bkita|kindertages|\bhort\b|kinderbetreuung|\blrs\b|legasthenie|lerntherapie|mensaverein|schulverpflegung|schülerticket"),
    ("Gesundheit", r"apotheke\b|\bpat(?:ienten)?\.?-nr|\bgoä\b|\bgoz\b|physiotherap|krankenhaus|optiker|zuzahlung"),
    ("Versicherung und Vorsorge", r"haftpflicht|versicherungsschein|versicherungsnummer|versicherungsbeitrag"),
    ("Energetische Sanierung", r"wärmepumpe|heizungstausch|§\s?35c"),
    ("Arbeit", r"notebook|laptop|dockingstation|docking station|fachbuch|fortbildung|seminar|arbeitsmittel|bewirtung|dienstreise|verpflegungsmehraufwand"),
)]
# Diese Wörter daraus stehen auch in Adressen, Fußtexten und auf Kassenzetteln. Allein legen sie das Fach nur nahe.
ALLTAG = re.compile(r"kita|kindertages|hort|krankenhaus|zuzahlung|haftpflicht|wärmepumpe|fortbildung|seminar|bewirtung", re.I)
# Der Stempel einer Praxis steht auch auf Bescheinigungen anderer Art, der Doktortitel auch auf Büchern: Das zählt nur mit einem zweiten Zeichen.
PRAXIS = re.compile(r"arztpraxis|\bdr\. med|ärztin", re.I)
BEHANDELT = re.compile(r"patient|diagnose|behandlung|untersuchung|\bbefund|\brezept|honorar|liquidation", re.I)
# Diese Überschriften trägt nur die Steuerbescheinigung einer Bank. Ihre langen Hinweise nennen viele andere Fächer.
STEUERBESCHEINIGUNG = re.compile(r"^\s*(?:h[öo]he der kapitalertr|jahressteuerbescheinigung\s*$)", re.I | re.M)
ZUWENDUNG = re.compile(r"betrag der zu(?:wendung|-)", re.I)
# Steht auch in Briefköpfen und Pflegehinweisen von Handwerkern; ohne ein eindeutiges Zeichen bleibt es offen.
VIELLEICHT_ENERGETISCH = re.compile(r"wärmedämm|energetische", re.I)
VORSORGE = re.compile(r"rentenversicherung|krankenversicherung|krankenkasse|altersvorsorgebeitr", re.I)
SONSTIGES = re.compile(r"steuerberatung|steuerliche beratung|lohnsteuerhilfe|einkommensteuer[- ]?hilfe|einkommensteuererkl[äa]rung|wallbox|ladestrom", re.I)
LOHNHINWEIS = re.compile(r"lohnanteil|lohnkosten|arbeitskosten|§\s?35a", re.I)  # enger als LOHN: „Lohn- und Einkommensteuerhilfe“ ist Steuerberatung
STEUERHINWEIS = re.compile(r"\b(?:für ihre|bei ihrer|in (?:der|ihrer))\s+einkommensteuererkl[äa]rung", re.I)
URKUNDE = re.compile(r"urkunde|\bnotar|\bamendment\b", re.I)
KEIN_HANDWERK = re.compile(r"grundbesitzabgaben|stra(?:ß|ss|B)enreinigung|elektro- und elektronikger", re.I)
HANDWERK = re.compile(
    r"lohnanteil|arbeitskosten|arbeitszeit|monteur|geselle|meisterbetrieb|schornstein|handwerk|wartung|haustechnik|sanitär|elektro\b|montage|maler|dachdeck"
    r"|garten|haushaltshilfe|(?<!ve)reinigung|§\s?35a", re.I)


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
        if (hier or darunter) and (wert := cent(hier[-1] if hier else darunter[0])) != "0.00":
            yield wert


def gezahlt_am(zeilen):
    """Der Tag aus der Zeile, die von der Zahlung spricht; fehlt er dort, aus den Zeilen direkt darüber und darunter."""
    hier = [t for z in zeilen if GEZAHLT.search(z) for t in tage(z)]
    if hier:
        return einziger(hier)
    nachbarn = {n + d for n, z in enumerate(zeilen) if GEZAHLT.search(z) for d in (-1, 1) if 0 <= n + d < len(zeilen)}
    return einziger(t for n in nachbarn if not KEINE_ZAHLUNG.search(zeilen[n]) and not ZEITRAUM.search(zeilen[n]) for t in tage(zeilen[n]))


def tage_im_satz(zeilen):
    """Je Tag die Zeile, in der er steht, und die Zeilen daneben. Läuft der Satz aus der Zeile davor weiter, gehört sie dazu."""
    for n, zeile in enumerate(zeilen):
        for stelle, tag in enumerate(tage(zeile)):
            weiter = n and not stelle and (re.search(r"\b(?:am|zum|bis)$", zeilen[n - 1])
                                           or re.match(r"(?:spätestens|bis)\b", zeile, re.I) and not re.search(r"[.!?]$", zeilen[n - 1]))
            ab = n - 1 if weiter else n
            yield tag, " ".join(zeilen[ab:n + 1]), " ".join(zeilen[max(ab - 1, 0):ab] + zeilen[n + 1:n + 2])


def frist(zeilen):
    """Der späteste Tag, bis zu dem zu kündigen, zu widersprechen oder etwas einzureichen ist."""
    return max((tag for tag, satz, daneben in tage_im_satz(zeilen)
                if SPAETESTENS.search(satz) and not ZAHLEN.search(satz) and not GEZAHLT.search(satz) and not ZEITRAUM.search(satz)
                and (TERMIN.search(satz) or TERMIN.search(daneben) and not ZAHLEN.search(daneben))), default=None)


def ist_zahlungsziel(text, gesucht):
    """Steht der Tag im selben Satzteil wie ein Wort zur Zahlung und nirgends in der Nähe einer Kündigung, eines Einspruchs oder einer Abgabe?"""
    zeilen = [z.strip() for z in text.splitlines() if z.strip()]
    umgebung = [" ".join(zeilen[max(n - 3, 0):n + 4]).replace("- ", "") for n, zeile in enumerate(zeilen) if gesucht in tage(zeile)]
    # „Sagen Sie bis … ab, sonst wird der Beitrag fällig“: Was hinter dem Komma fällig wird, macht den Tag davor nicht zum Zahlungsziel.
    satzteile = [re.split(r"[.,;!?](?:\s|$)", satz[:t.start()])[-1] + " " + re.split(r"[.,;!?](?:\s|$)", satz[t.end():])[0]
                 for tag, satz, _ in tage_im_satz(zeilen) if tag == gesucht for t in TAG.finditer(satz) if gesucht in tage(t[0])]
    return any(map(ZAHLEN.search, satzteile)) and not any(map(SCHUTZ.search, umgebung))


def kategorie(text):
    """Das Fach und ob es feststeht. Allgemeine Wörter legen es nur nahe: „Garten“ steht auch in Adressen."""
    if STEUERBESCHEINIGUNG.search(text) and not re.search("altersvorsorgebeitr", text, re.I):
        return "Kapitalerträge", True
    treffer = {name: [t[0] for t in muster.finditer(text)] for name, muster in KATEGORIEN}
    passend = {name for name, woerter in treffer.items() if woerter}
    fest = any(not ALLTAG.fullmatch(wort) for woerter in treffer.values() for wort in woerter)
    praxis = PRAXIS.search(text)
    if praxis and BEHANDELT.search(text):
        passend.add("Gesundheit")
        fest = True
    if passend or praxis or VIELLEICHT_ENERGETISCH.search(text):
        fach = einziger(passend)
        return fach, fest and fach is not None
    if VORSORGE.search(text):
        return "Versicherung und Vorsorge", False
    handwerk = HANDWERK.search(text) and not KEIN_HANDWERK.search(text)
    # Auf Handwerkerrechnungen steht oft ein Hinweis auf die Einkommensteuererklärung.
    if SONSTIGES.search(STEUERHINWEIS.sub("", text) if handwerk else text) and not URKUNDE.search(text) and not LOHNHINWEIS.search(text):
        return "Sonstiges oder unklar", False
    return "Handwerker und Haushaltshilfe" if handwerk else None, False


def art(text):
    gefunden = [name for name, muster in ARTEN if muster.search(text)]
    return gefunden[0] if len(gefunden) == 1 else None


def brutto_lohn(zeilen):
    """„Darin sind 123,45 € Lohnkosten enthalten“: der Betrag unmittelbar vor dem Wort."""
    return einziger(cent(t[1]) for z in zeilen for t in re.finditer(r"(\d[\d.]*,\d\d)\s*(?:€|EUR)?\s*(?:lohnkosten|lohnanteil|arbeitskosten)\s+enthalten", z, re.I))


def ertrag(zeilen):
    """Steuerbescheinigung einer Bank: der erste Betrag in den vier Zeilen ab „Höhe der Kapitalerträge“."""
    for n, z in enumerate(zeilen):
        if re.match(r"h[öo]he der kapitalertr", z, re.I):
            return next((cent(b[0]) for w in zeilen[n:n + 4] if (b := BETRAG.findall(w))), None)


def zuwendungen(zeilen):
    """Spendenbescheinigung: je „Betrag der Zuwendung“ der erste Betrag in den vier Zeilen ab dort, weil die Spaltenköpfe umbrechen."""
    ab = [zeilen[n:n + 4] for n, z in enumerate(zeilen) if ZUWENDUNG.search(z)]
    return {cent(b[0][0]) for vier in ab if (b := [g for w in vier if (g := BETRAG.findall(w))])}


def arbeitslohn(zeilen):
    """Euro und Cent stehen in zwei Spalten, die Texterkennung klebt sie zusammen (31.24550)."""
    for n, z in enumerate(zeilen):
        if re.search("bruttoarbeitslohn", z, re.I):
            return next((cent(f"{t[1]},{t[2]}") for w in zeilen[n:n + 3] if (t := re.search(r"(?<![\d.])(\d{1,3}(?:\.\d{3})+)[ ,]?(\d\d)\b", w))), None)


def lies(text, ausgestellt=None, steuer=True):
    zeilen = [z.strip() for z in text.splitlines() if z.strip()]
    summen = [re.compile("bruttoarbeitslohn", re.I)] if re.search("lohnsteuerbescheinigung", text, re.I) else SUMMEN
    gespendet = zuwendungen(zeilen)
    if len(gespendet) > 1:  # mehrere Bescheinigungen in einem Scan
        summen = []
    genau = ertrag(zeilen) or einziger(gespendet) or (arbeitslohn(zeilen) if len(summen) == 1 else None)
    werte = {
        "Betrag": None if genau == "0.00" else genau or next((b for muster in summen if (b := einziger(betraege(zeilen, muster, KEINE_SUMME)))), None),
        "Lohnanteil": brutto_lohn(zeilen) or einziger(betraege(zeilen, LOHN, re.compile(r"netto|bruttoarbeitslohn", re.I))),
        "Zahlungsdatum": gezahlt_am(zeilen),
        "Zahlungsart": art(text),
        "Frist": frist(zeilen),
    }
    if steuer:
        fuer = re.search(r"(?:kalenderjahr|bescheid für|bescheinigung für|steuerjahr|veranlagungszeitraum|für das jahr)\s+(20\d\d)", text, re.I)
        werte["Steuerjahr"] = (
            werte["Zahlungsdatum"].year if werte["Zahlungsdatum"] else int(fuer[1]) if fuer else ausgestellt.year if ausgestellt else None)
        werte["Steuerkategorie"] = kategorie(text)[0]
    return {feld: wert.isoformat() if isinstance(wert, date) else wert for feld, wert in werte.items() if wert is not None}
