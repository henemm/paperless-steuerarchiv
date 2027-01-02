"""Der Lohnanteil einer Rechnung, wie er dasteht. Nennt sie ihn nur ohne Mehrwertsteuer, wird er mit ihrem Steuersatz gerechnet.

Geschätzt wird nie: Ist etwas nicht eindeutig, bleibt der Wert leer und „grund“ sagt, warum. Ein Betrag gilt nur, wenn jedes Wort
daneben bekannt ist (WORTE); „Abschlag“, „je Termin“ oder „Küche“ könnten ihn zu etwas anderem machen. Kennt Paperless nicht.
"""

import re
from decimal import ROUND_HALF_UP, Decimal
from itertools import islice
from typing import NamedTuple

BETRAG = re.compile(r"(?<![\d.,'])(\d{1,3}(?:[.' ]\d{3})+,\d{2}|\d{1,3}(?:[,']\d{3})+\.\d{2}|\d+[.,]\d{2})(?![\d.,]*\d|\s*(?:%|Cent|ct))")

MEHRERE, UEBERSICHT, KEINE = "mehrere Rechnungen in einem Beleg", "eine Übersicht, keine Rechnung", "keine Rechnung"
FEHLT, UNGEWISS = "kein Lohnanteil genannt", "ohne Angabe, ob mit oder ohne Mehrwertsteuer"
OHNE_SATZ, STIMMT_NICHT = "nur netto genannt, ohne eindeutigen Steuersatz", "passt nicht zu den Summen der Rechnung"
VERSCHIEDEN, UNKLAR = "verschiedene Lohnanteile genannt", "Lohnangabe nicht eindeutig zu lesen"
ABSCHLAG, ANTEIL = "eine Abschlagsrechnung, es zählt die Schlussrechnung", "eine Abrechnung, von der nur ein Anteil gilt"
ZEILE, STELLEN, ANGABEN = 300, 7, 40  # längere Zeilen, größere Beträge und mehr Lohnzeilen liest niemand mehr eindeutig

STEUER = r"(?:mw\.?\s?-?st|ust|umsatzsteuer|mehrwertsteuer)\b"
SAETZE = {Decimal(s) for s in (5, 7, 16, 19)}
BENANNT = re.compile(
    r"lohn(?:anteil|kosten|summe|wert)|(?:montage|arbeits)lohn|arbeitskosten|(?:\blohn|\barbeits)-\s?(?:und|u\.|,|/)"
    r"|\blohn (?:und|u\.|&|\+) (?:an)?fahrt", re.I)
KEIN_LOHN = re.compile(r"einkommensteuer|bruttoarbeitslohn", re.I)
STUNDEN = re.compile(r"\d\s*(?:std|stunden?|h|aw)\b|\b(?:std|stunden?)\b\.?.*\d", re.I)
MATERIAL = re.compile(r"material", re.I)
NETTO = re.compile(rf"netto|(?:zzgl|zuzüglich|exkl|ohne)\b.{{0,30}}?{STEUER}", re.I)
BRUTTO = re.compile(rf"brutto|(?:inkl|incl|einschl|inklusive|einschließlich|mit)\b.{{0,40}}?{STEUER}", re.I)
ENTHALTEN = re.compile(r"\bim (?:(?:brutto)?rechnungs|gesamt|end)(?:betrag|summe)\b.*(?:enthalten|lohn|arbeits)", re.I)
DARIN = re.compile(r"^\W*(?:darin|davon|hierin|hiervon|darunter)\b", re.I)
# Hier beginnt etwas Neues; der Betrag darin gehört nicht mehr zur Bezeichnung in der Zeile davor.
NEUES = re.compile(
    rf"^\W*(?:rechnung|gesamt|end(?:betrag|summe)|netto|brutto(?:betrag|summe)|summe|zwischen|material|{STEUER}|[\d.,]+\s*%|zzgl|zu zahlen|bitte|iban|\d+\s+\D*[a-zäöü]{{4}})", re.I)
# Was neben dem Lohnanteil stehen darf, ohne ihn in Frage zu stellen. Zuerst das, was eigene Beträge und Zahlen mitbringt.
GELD = rf"(?:€|EUR)?\s*{BETRAG.pattern}\s*(?:€|EUR\b)?"
SUMME = r"(?:rechnungs|gesamt|end|netto|brutto)-?(?:betrag|summe)"
PARAGRAF = re.compile(r"(?:§\s?)?\b35\s?a\b(?:\s*,?\s*(?:abs(?:atz|\.)?|satz|s\.|nr\.?)\s*\d)*", re.I)
NEBENHER = re.compile(r"(?:(?<=-),|\bund\b|\bu\.|[&+/]|\b(?:inkl|einschl)(?:\.|\w+)?)\s*(?:der\s)?(?:(?:an|ab)?fahrt?s?|maschinen|geräte)(?:-?kosten\b|-|\b)|\bmaterial(?:kosten)?-? und\b", re.I)
WORTE = re.compile(
    r"(?:(?:netto|brutto|gesamt)?(?:lohn(?:anteile?s?|kosten(?:anteil)?|summe|wert)?|(?:montage|arbeits)(?:lohn|kosten(?:anteil)?)?)|und|u|in|im|i|ist|sind|der|die|das|den|dem|des"
    r"|eine?[nmrs]?|diese[mrs]?|von|vom|nach|gemäß|gem|lt|laut|sinne|s|d|estg|steuerlich|(?:steuer)?begünstigte?[rsn]?|leistung(?:en)?|summe|belaufen|sich|auf|hinweis|höhe|betr(?:ag|ägt|agen)|enthalten(?:e[rnms]?)?"
    r"|ausgewiesene?[rn]?|darin|davon|hierin|hiervon|darunter|rechnung|(?:bruttorechnungs|rechnungs|gesamt|end|netto|brutto)(?:betrag|summe)|netto|brutto|inkl|incl|inklusive|einschl"
    r"|einschließlich|mit|zzgl|zuzüglich|exkl|ohne|mwst|mw|st|ust|umsatzsteuer|mehrwertsteuer|gesetzl|gesetzliche[rn]?|gesamt|insgesamt|reine?[rn]?|eur|euro)", re.I)
# Zeilen gleich über oder unter dem Lohnanteil, die ihn zu etwas anderem machen.
DARUEBER = re.compile(r"\b(?:nicht|keine?[rn]?|abz(?:üglich|ügl|gl)|abschl(?:ag|äge)\w*|anzahlung\w*)\b(?!.*\.$)", re.I)
DARUNTER = re.compile(r"^\W*(?:nicht|je|pro|monatlich|jährlich|x\s?\d+|abz(?:üglich|ügl|gl))\b", re.I)
NACHSATZ = re.compile(r"^\W*(?:inkl|incl|einschl|brutto|netto|zzgl|zuzüglich)\b", re.I)
NEBENBEI = re.compile(rf"((?:rechnungs|gesamt|end|netto|brutto)(?:betrag|summe)) (?:von|über|in höhe von)\s*(?:€|EUR)?\s*{BETRAG.pattern}", re.I)
NETTOSUMME = re.compile(r"netto(?:summe|betrag|gesamt)|(?:summe|gesamt|leistung) netto|^\W*netto\b|^\W*zwischensumme", re.I)
BRUTTOSUMME = re.compile(r"(?:rechnungs|gesamt|end|brutto)(?:betrag|summe)|(?:summe|gesamt) brutto|zu zahlen|zahlbetrag", re.I)
KEINE_SUMME = re.compile(r"abschlag|skonto|restbetrag|lohn|material|arbeits", re.I)
OHNE_STEUER = re.compile(r"§\s?19\b.{0,20}ustg|kleinunternehme|keine (?:umsatz|mehrwert)steuer", re.I)
SATZ = re.compile(
    rf"(?P<p>\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%\s*(?:ige\w*\s+)?(?:(?:gesetzl|ges)\w*\.?\s+|der\s+)?{STEUER}|{STEUER}\.?\W*(?:satz)?\W*(?:(?:von|in höhe von)\s+)?(?P<q>\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%", re.I)
SATZ_VON = re.compile(rf"(\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%\s*(?:von|aus|auf)\s*(?:€|EUR)?\s*{BETRAG.pattern}\s*(?:€|EUR)?\s*=?\s*(?:€|EUR)?\s*{BETRAG.pattern}", re.I)

NUMMER = re.compile(r"(?<![\w-])(?i:rechnung|beleg|(?:re|rg|rech|rechn)\b\.?(?=[\s-]*(?:nr|nummer|no)\b))(?i:s?-?\s?(?:nr|nummer|no)\b\.?)?(?:/\w+)?\s*(?i:(?:nr|nummer|no)\b\.?)?\s*[:#]?\s*(?!EUR)((?:[A-Z]{1,4}[-/ ]?)?\d[\w/.-]*)")
TITEL = re.compile(r"^\W*(?:\w+-?)?rechnung\b", re.I)
ANDERES = re.compile(r"^\W*(?:(?:unser|ihr|das)\s)?(?:\w*angebot|a n g e b o t|kosten(?:voranschlag|schätzung)|auftragsbestätigung|(?:regie|arbeits)-?bericht)\b", re.I)
ZURUECK = re.compile(r"^\W*(?:gutschrift|storno|stornorechnung|rechnungs-?korrektur|korrektur-?rechnung)\b", re.I)
UNGUELTIG = re.compile(r"lohnsteuerbescheinigung|(?:ist|dies) keine rechnung|^\W*pro-?\s?forma|^\W*storniert\b", re.I)
TEIL = re.compile(r"^\W*(?:\d+\.\s*)?(?:abschlag|anzahlung|akonto|teil-?rechnung)", re.I)
EIGENER_ANTEIL = re.compile(r"\b(?:ihr|eigener) (?:kosten)?anteil\b|miteigentum|verteil(?:er|ungs)schlüssel|(?:neben|betriebs|heiz)kostenabrechnung|haus-?geld|wohngeld|gesamtobjekt", re.I)


class Lohn(NamedTuple):
    wert: Decimal | None = None  # mit Mehrwertsteuer
    netto: Decimal | None = None  # nur, wenn daraus gerechnet wurde
    satz: Decimal | None = None
    grund: str | None = None


def cent(text):
    ganz, rest = re.sub(r"[.,' ]", "", text[:-3]), text[-2:]
    return f"{ganz.lstrip('0') or '0'}.{rest}"


def betraege(text):
    return [Decimal(cent(b)) for b in BETRAG.findall(text) if len(re.sub(r"\D", "", b)) <= STELLEN + 2]


def runde(wert):
    return wert.quantize(Decimal("0.01"), ROUND_HALF_UP)


def mit_steuer(netto, satz):
    return runde(netto * (100 + satz) / 100)


def zusammen(netto, brutto):
    """Unterscheiden sich die beiden genau um einen üblichen Steuersatz?"""
    return any(mit_steuer(netto, satz) == brutto for satz in SAETZE)


def ausschluss(zeilen):
    """Warum der Beleg als Ganzes keinen Lohnanteil haben kann, oder None."""
    darunter = [f"{a} {b}" for a, b in zip(zeilen, zeilen[1:]) if re.search(r"(?:nr|nummer|no)\b\W*$", a, re.I)]
    nummern = {t[1].rstrip("./-") for z in zeilen + darunter for t in NUMMER.finditer(z) if not re.match(r",\d", z[t.end():])}
    nummern = {n for n in nummern if len(re.findall(r"\d", n)) >= 3 and not re.fullmatch(r"20\d\d|\d{1,2}\.\d{1,2}\.\d{2,4}|20\d\d-\d\d-\d\d", n)}
    if len(nummern) > 1:
        return MEHRERE
    if any(not BETRAG.search(z) and re.search("lohn", z, re.I) and re.search("datum", z, re.I) and re.search("betrag|brutto", z, re.I) for z in zeilen):
        return UEBERSICHT
    erste = {art: next((n for n, z in enumerate(zeilen) if art.search(z)), None) for art in (TITEL, ANDERES, ZURUECK)}
    if (erste[ZURUECK] is not None and (erste[TITEL] is None or erste[ZURUECK] <= erste[TITEL]) or erste[ANDERES] is not None and erste[TITEL] is None
            or any(UNGUELTIG.search(z) for z in zeilen)):
        return KEINE
    if any(EIGENER_ANTEIL.search(z) for z in zeilen):
        return ANTEIL
    return ABSCHLAG if any(TEIL.search(z) for z in zeilen) and not any(re.search("schluss-?rechnung", z, re.I) for z in zeilen) else None


def summen(zeilen, muster, ausser):
    """Der letzte Betrag jeder Zeile, die eine Summe der ganzen Rechnung nennt."""
    return {betraege(z)[-1] for z in zeilen if muster.search(z) and not KEINE_SUMME.search(z) and not (ausser and ausser.search(z)) and betraege(z)}


def angaben(zeilen):
    """Je Zeile, die einen Lohnanteil nennt: ihre Nummer, der Text davor, der Text danach. Läuft der Satz weiter, gehört die nächste Zeile dazu."""
    for n, zeile in enumerate(zeilen):
        wort = BENANNT.search(zeile)
        if not wort or STUNDEN.search(zeile) or KEIN_LOHN.search(zeile):
            continue
        davor, danach, ende = zeile[:wort.start()], zeile[wort.start():], n + 1
        while not BETRAG.search(zeile + danach) and ende < min(n + 3, len(zeilen)) and not re.search(r"[.!]$", danach):
            if NEUES.search(zeilen[ende]) or STUNDEN.search(zeilen[ende]) or BENANNT.search(zeilen[ende]):
                break
            if not re.match(GELD, zeilen[ende], re.I) and not klar(f"{danach} {MATERIAL.split(zeilen[ende])[0]}"):
                break
            danach, ende = f"{danach} {zeilen[ende]}", ende + 1
        if ende < len(zeilen) and NACHSATZ.search(zeilen[ende]) and not BETRAG.search(zeilen[ende]):
            danach = f"{danach} {zeilen[ende]}"
        davor = re.split(r"(?<=\w{4})[.!?] |(?<=€) (?=Enthalten)", NEBENBEI.sub(r"\1", davor))[-1]
        danach = re.split(r"(?<=[.,]\d\d)\. |(?:(?<=€|\))|(?<=EUR)|(?<=enthalten))\. ", NEBENBEI.sub(r"\1", danach))[0]
        yield n, davor, re.sub(rf"({BETRAG.pattern}.*?)\b{SUMME}\W*{GELD}.*", r"\1", MATERIAL.split(danach)[0], flags=re.I)


def klar(text):
    """Ist jedes Wort neben den Beträgen bekannt und jeder Betrag wirklich einer: kein Datum, keine Menge, kein Abzug?"""
    for t in BETRAG.finditer(text):
        davor, danach = text[:t.start()].rstrip(), text[t.end():].lstrip()
        waehrung = re.search(r"(?:€|EUR)$", davor, re.I) or re.match(r"€|EUR\b", danach, re.I)
        if (len(re.sub(r"\D", "", t[1])) > STELLEN + 2 or " " in t[1] and not re.search(r"(?:[:=€]|EUR)$", davor, re.I)
                or re.fullmatch(r"\d+\.\d\d", t[1]) and not waehrung or re.search(r"[-–—]\s*(?:€|EUR)?$", davor, re.I) or re.match(r"(?:€|EUR)?\s*[-–—]", danach, re.I)):
            return False
    rest = NEBENHER.sub(" ", PARAGRAF.sub(" ", SATZ.sub(" mwst ", BETRAG.sub(" ", text))))
    return all(WORTE.fullmatch(w) for w in re.findall(r"\w+|%", rest))


def bezug(zeilen, summe, n):
    """„Darin“, „davon“: Meint die Zeile eine Summe mit oder ohne Mehrwertsteuer?"""
    for zeile in reversed(zeilen[max(n - 3, 0):n]):
        if BETRAG.search(zeile) and not re.search(rf"^\W*(?:[\d.,]+\s*%|zzgl|darin|davon|{STEUER})", zeile, re.I):
            return "netto" if NETTOSUMME.search(zeile) or summe.netto & set(betraege(zeile)) - summe.brutto else "brutto" if BRUTTOSUMME.search(zeile) else None
    return None


def ueberschrift(zeile):
    """„Lohnanteile im Endbetrag, inkl. MwSt:“ ohne eigenen Betrag gilt für die Zeile darunter."""
    wort = BENANNT.search(zeile)
    return bool(wort and BRUTTO.search(zeile) and not NETTO.search(zeile) and not BETRAG.search(MATERIAL.split(zeile[wort.start():])[0]))


def lesart(zeilen, summe, n, davor, danach):
    """Der genannte Betrag und ob er „brutto“, „netto“ oder ungewiss (None) ist. Ohne Betrag None, unklar (None, UNKLAR)."""
    text, hinten = davor + danach, betraege(danach)
    vorn = re.search(BETRAG.pattern + r"\s*(?:€|EUR)?\s*$", davor)
    if not vorn and not hinten:
        return None
    netto, brutto = bool(NETTO.search(text)), bool(BRUTTO.search(text))
    werte = sorted(hinten + [Decimal(cent(vorn[1]))] if vorn else hinten)
    darueber = zeilen[max(n - 3, 0):n] if DARIN.search(text) else [z for z in zeilen[max(n - 1, 0):n] if not BETRAG.search(z)]
    if not klar(text) or len(werte) > 3 or any(DARUEBER.search(z) for z in darueber) or any(DARUNTER.search(z) for z in zeilen[n + 1:n + 2]):
        return None, UNKLAR
    if len(werte) == 3:
        return (werte[2], "brutto") if werte[0] + werte[1] == werte[2] and zusammen(werte[1], werte[2]) else (None, UNKLAR)
    if len(werte) == 2:
        kleiner, wert = werte
        arten = {("brutto", zusammen(kleiner, wert)), ("brutto", zusammen(wert - kleiner, wert)), ("netto", zusammen(wert, wert + kleiner))}
        arten = {art for art, passt in arten if passt}
        genannt = netto or brutto or re.search(STEUER, text, re.I)
        stimmig = len(arten) == 1 and genannt and not (netto != brutto and arten == {"netto" if brutto else "brutto"})
        return (wert, arten.pop()) if stimmig else (None, UNKLAR)
    wert = werte[0]
    if not netto and not brutto and ENTHALTEN.search(text):
        return wert, None if summe.doppeldeutig else "brutto"
    if netto or brutto:
        return wert, None if netto and brutto else "netto" if netto else "brutto"
    if n and ueberschrift(zeilen[n - 1]):
        return wert, "brutto"
    return wert, bezug(zeilen, summe, n) if DARIN.search(davor) or DARIN.search(danach) else aus_summen(summe, wert)


class Summen(NamedTuple):
    netto: set
    brutto: set
    material: set
    doppeldeutig: bool  # auf einen „Gesamtbetrag“ kommt noch Steuer


def aus_summen(summe, wert):
    """Sagt die Zeile es nicht: Ist der Lohn allein oder mit dem Material zusammen genau die Summe mit oder ohne Mehrwertsteuer?"""
    moeglich = {wert} | {wert + m for m in summe.material}
    arten = {art for art in ("netto", "brutto") if moeglich & getattr(summe, art)}
    return arten.pop() if len(arten) == 1 else "brutto" if arten and summe.netto == summe.brutto else None


def saetze(zeilen):
    """Die Steuersätze, die der Beleg nennt: neben dem Wort Mehrwertsteuer oder als Rechnung „19 % von 100,00 = 19,00“, wenn sie stimmt."""
    zahl = lambda text: Decimal(text.replace(",", ".")).normalize()  # noqa: E731
    genannt = {zahl(t["p"] or t["q"]) for z in zeilen for t in SATZ.finditer(z)}
    genannt |= {zahl(t[1]) for z in zeilen for t in SATZ_VON.finditer(z) if runde(Decimal(cent(t[2])) * zahl(t[1]) / 100) == Decimal(cent(t[3]))}
    return genannt & SAETZE


def rechne(zeilen, summe, netto, eigene):
    """Der Lohnanteil mit Mehrwertsteuer. eigene: die Zeilen, die ihn nennen; ein Satz darin geht vor."""
    alle = saetze(zeilen)
    satz = saetze(eigene) or alle
    if len(satz) != 1:
        return Lohn(grund=OHNE_SATZ)
    satz = satz.pop()
    ohne, mit = summe.netto, summe.brutto
    stimmig = len(alle) > 1 or not ohne or not mit or any(abs(mit_steuer(o, satz) - m) <= Decimal("0.02") for o in ohne for m in mit)
    if not stimmig or ohne and netto > max(ohne):
        return Lohn(grund=STIMMT_NICHT)
    return Lohn(mit_steuer(netto, satz), netto, satz)


def lies(text):
    zeilen = [re.sub(r"(?<=\d),[-–—]{1,2}(?!\w)", ",00", " ".join(z.split())) for z in text.splitlines()]
    zeilen = [z for z in zeilen if 0 < len(z) <= ZEILE]
    if grund := ausschluss(zeilen):
        return Lohn(grund=grund)
    material = {betraege(z)[-1] for z in zeilen if MATERIAL.search(z) and not BENANNT.search(z) and betraege(z)}
    netto, brutto = summen(zeilen, NETTOSUMME, None), summen(zeilen, BRUTTOSUMME, NETTO)
    steuer = {b for z in zeilen if re.search(STEUER, z, re.I) for b in betraege(z)}
    ohne = {b for b in brutto if any(zusammen(b, b + t) for t in steuer) or any(zusammen(b, anderer) for anderer in brutto)}
    summe = Summen(netto | ohne, brutto - ohne, material, bool(ohne))
    genannt = list(islice(angaben(zeilen), ANGABEN + 1))
    gelesen = [(g, a) for a in genannt if (g := lesart(zeilen, summe, *a)) and g[0] != 0]
    if not gelesen:
        return Lohn(grund=FEHLT)
    if len(genannt) > ANGABEN or any(art == UNKLAR for (_, art), _ in gelesen):
        return Lohn(grund=UNKLAR)
    if any(OHNE_STEUER.search(z) for z in zeilen) and not saetze(zeilen):
        gelesen = [((wert, "brutto"), a) for (wert, _), a in gelesen]
    brutto, netto, offen = ({wert for (wert, art), _ in gelesen if art == gesucht} for gesucht in ("brutto", "netto", None))
    if not brutto and not netto:
        return Lohn(grund=UNGEWISS if len(offen) == 1 else VERSCHIEDEN)
    if len(brutto) > 1 or not brutto and len(netto | offen) > 1 or any(w not in brutto and not zusammen(w, b) for b in brutto for w in netto | offen):
        return Lohn(grund=VERSCHIEDEN)
    ergebnis = Lohn(brutto.pop()) if brutto else rechne(zeilen, summe, netto.pop(), [davor + danach for _, (_, davor, danach) in gelesen])
    return Lohn(grund=STIMMT_NICHT) if ergebnis.wert and summe.brutto and ergebnis.wert > max(summe.brutto) else ergebnis
