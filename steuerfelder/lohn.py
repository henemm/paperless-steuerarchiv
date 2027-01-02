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
NICHT_DA = "der gelesene Betrag steht so nicht im Beleg"
ZEILE, STELLEN, ANGABEN = 300, 7, 40  # längere Zeilen, größere Beträge und mehr Lohnzeilen liest niemand mehr eindeutig

STEUER = r"(?:mw\.?\s?-?st|ust|umsatzsteuer|mehrwertsteuer)\b"
SAETZE = {Decimal(s) for s in (5, 7, 16, 19)}
BENANNT = re.compile(
    r"lohn(?:anteil|kosten|summe|wert)|(?:montage|arbeits)lohn|arbeits(?:kosten|anteil)|(?:\blohn|\barbeits)-\s?(?:und|u\.|,|/)"
    r"|\blohn (?:und|u\.|&|\+) (?:an)?fahrt", re.I)
KEIN_LOHN = re.compile(r"einkommensteuer|bruttoarbeitslohn", re.I)
STUNDEN = re.compile(r"\d\s*(?:std|stunden?|h|aw)\b|(?:std|stunden?)\b\.?.*\d", re.I)
MATERIAL = re.compile(r"material", re.I)
PROZENT = r"(?:\d{1,2}(?:[.,]\d{1,2})?\s*%\s*)?(?:(?:der|ges\w*)\.?\s*)*"
DAZU = re.compile(rf"(?:zzgl|zuzüglich|exkl|ohne|plus)\b.{{0,30}}?{STEUER}|\+\s*{PROZENT}{STEUER}", re.I)
NETTO = re.compile(rf"netto|{DAZU.pattern}", re.I)
# Ein Betrag oder „zzgl.“ zwischen „inkl.“ und der Steuer trennt: „inkl. Anfahrt 200,00 EUR + 19 % MwSt“ ist netto.
BRUTTO = re.compile(
    rf"brutto|(?:inkl|incl|einschl|inklusive|einschließlich|mit)\b\.?\s*(?:(?:€|EUR)?\s*{BETRAG.pattern})?(?:(?!\+|\bplus\b|\bzzgl|\bzuzüglich|{BETRAG.pattern}).){{0,40}}?{STEUER}", re.I)
ENTHALTEN = re.compile(r"\b(?:im|in der) ((?:(?:brutto)?rechnungs|gesamt|end)(?:betrag|summe))\b.*(?:enthalten|lohn|arbeits)", re.I)
DARIN = re.compile(r"^\W*(?:darin|davon|hierin|hiervon|darunter)\b", re.I)
# Die Steuer auf den Lohn ist nicht der Lohn.
NUR_STEUER = re.compile(rf"{STEUER}\.?\s*(?:auf|im|in|aus|von|für)\b.{{0,30}}?(?:lohn|arbeits)|enthaltene[rn]?\s+{STEUER}", re.I)
NUR_TEIL = re.compile(r"\bvon (?:den|der|diesen) (?:lohn|arbeits|montage).*\b(?:sind|ist)\b", re.I)
# Hier beginnt etwas Neues; der Betrag darin gehört nicht mehr zur Bezeichnung in der Zeile davor.
NEUES = re.compile(
    rf"^\W*(?:rechnung|gesamt|end(?:betrag|summe)|netto|brutto(?:betrag|summe)|summe|zwischen|material|{STEUER}|[\d.,]+\s*%|zzgl|zu zahlen|bitte|iban|\d+\s+\D*[a-zäöü]{{4}})", re.I)
# Was neben dem Lohnanteil stehen darf, ohne ihn in Frage zu stellen. Zuerst das, was eigene Beträge und Zahlen mitbringt.
GELD = rf"(?:€|EUR)?\s*{BETRAG.pattern}\s*(?:€|EUR\b)?"
SUMME = r"(?:rechnungs|gesamt|end|netto|brutto)-?(?:betrag|summe)"
PARAGRAF = re.compile(r"(?:§\s?)?\b35\s?a\b(?:\s*,?\s*(?:abs(?:atz|\.)?|satz|s\.|nr\.?)\s*\d)*", re.I)
NEBENHER = re.compile(r"(?:(?<=-),|\bund\b|\bu\.|[&+/]|\b(?:inkl|einschl)(?:\.|\w+)?)\s*(?:der\s)?(?:(?:an|ab)?fahrt?s?|maschinen|geräte)(?:-?kosten\b|-|\b)", re.I)
WORTE = re.compile(
    r"(?:(?:netto|brutto|gesamt)?(?:lohn(?:anteile?s?|kosten(?:anteil)?|summe|wert)?|(?:montage|arbeits)(?:lohn|anteil|kosten(?:anteil)?)?)|haushaltsnahe[rn]?|dienstleistung(?:en)?|handwerkerleistung(?:en)?|absetzbare?[rsn]?|und|u|in|im|i|ist|sind|der|die|das|den|dem|des"
    r"|eine?[nmrs]?|diese[mrs]?|von|vom|nach|gemäß|gem|lt|laut|sinne|s|d|estg|steuerlich|(?:steuer)?begünstigte?[rsn]?|leistung(?:en)?|summe|belaufen|sich|auf|hinweis|höhe|betr(?:ag|ägt|agen)|enthalten(?:e[rnms]?)?"
    r"|ausgewiesene?[rn]?|darin|davon|hierin|hiervon|darunter|rechnung|(?:bruttorechnungs|rechnungs|gesamt|end|netto|brutto)(?:betrag|summe)|netto|brutto|inkl|incl|inklusive|einschl"
    r"|einschließlich|mit|plus|zzgl|zuzüglich|exkl|ohne|mwst|mw|st|ust|umsatzsteuer|mehrwertsteuer|gesetzl|gesetzliche[rn]?|gesamt|insgesamt|reine?[rn]?|eur|euro)", re.I)
# Zeilen gleich über oder unter dem Lohnanteil, die ihn zu etwas anderem machen.
DARUEBER = re.compile(
    r"(?:\b(?:nicht|keine?[rn]?|abz(?:üglich|ügl|gl)|abschl(?:ag|äge)\w*|anzahlung\w*|bereits (?:berechnet|bezahlt|abgerechnet)|vorjahr\w*|pos(?:ition)?\.? ?\d+)\b"
    r"|^\W*(?:je|pro|monatlich|jährlich)\b)(?!.*(?:\.$|skonto))", re.I)
DARUNTER = re.compile(
    r"^\W*(?:(?:davon )?nicht|je|pro|monatlich|jährlich|x\s?\d+|\d+\s*(?:x\s*)?(?:termine?|monate?|einsätze?|reinigungen|wohnungen|mal)|anzahl|rabatt|nachlass|abz(?:üglich|ügl|gl)(?!.*skonto))\b", re.I)
NICHT_BEGUENSTIGT = re.compile(r"\bnicht\b.*\bbegünstigt", re.I)
NACHSATZ = re.compile(r"^\W*(?:inkl|incl|einschl|brutto|netto|zzgl|zuzüglich)\b", re.I)
NEBENBEI = re.compile(rf"((?:rechnungs|gesamt|end|netto|brutto)(?:betrag|summe)) (?:von|über|in höhe von)\s*(?:€|EUR)?\s*{BETRAG.pattern}", re.I)
NETTOSUMME = re.compile(r"netto(?:summe|betrag|gesamt)|(?:summe|gesamt|leistung) netto|^\W*netto\b", re.I)
BRUTTOSUMME = re.compile(r"(?:rechnungs|gesamt|end|brutto)(?:betrag|summe)|(?:summe|gesamt) brutto|zu zahlen|zahlbetrag", re.I)
KEINE_SUMME = re.compile(r"abschlag|skonto|restbetrag|lohn|material|arbeits", re.I)
OHNE_STEUER = re.compile(
    rf"§\s?19\b.{{0,20}}ustg|kleinunternehme|keine (?:umsatz|mehrwert)steuer|umsatzsteuer(?:frei|befreit)|(?<![\d.,])0(?:,0+)?\s*%\s*{STEUER}|{STEUER}\W*0(?:,0+)?\s*%", re.I)
SATZ = re.compile(
    rf"(?P<p>\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%\s*(?:ige\w*\s+)?(?:(?:gesetzl|ges)\w*\.?\s+|der\s+)?{STEUER}|{STEUER}\.?\W*(?:satz)?\W*(?:(?:von|in höhe von)\s+)?(?P<q>\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%", re.I)
SATZ_VON = re.compile(rf"(\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%\s*(?:von|aus|auf)\s*(?:€|EUR)?\s*{BETRAG.pattern}\s*(?:€|EUR)?\s*=?\s*(?:€|EUR)?\s*{BETRAG.pattern}", re.I)

NUMMER = re.compile(
    r"(?<![\w-])(?i:(?P<art>rechnung|beleg)|(?:re|rg|r|rech|rechn)\b\.?(?=[\s-]*(?:nr|nummer|no)\b))(?P<nr>(?i:s?-?\s?(?:nr|nummer|no)\b\.?)?(?:/\w+)?\s*(?i:(?:nr|nummer|no)\b\.?)?)"
    r"\s*[:#]?\s*(?!EUR)(?P<zahl>(?:[A-Z]{1,4}[-/ ]?)?\d[\w/.-]*)")
TITEL = re.compile(r"^\W*(?:\w+-?)?rechnung\b", re.I)
ANDERES = re.compile(r"^\W*(?:(?:unser|ihr|das)\s)?(?:\w*angebot|a n g e b o t|kosten(?:voranschlag|schätzung)|auftragsbestätigung|(?:regie|arbeits)-?bericht)\b", re.I)
ZURUECK = re.compile(r"^\W*(?:gutschrift|storno|stornorechnung|rechnungs-?korrektur|korrektur-?rechnung)\b", re.I)
UNGUELTIG = re.compile(
    r"lohnsteuerbescheinigung|(?:ist|dies) keine rechnung|^\W*pro-?\s?forma|^\W*storniert\b|\bstorno (?:zu|der|von)\b|\bgutschrift\s*(?:$|-?\s?(?:nr|nummer)\b)", re.I)
TEIL = re.compile(r"\babschl(?:ag|äge)|\banzahlung|\ba[- ]?[kc]onto\b|\b(?:teil|zwischen)-?(?:zahlungs|leistungs)?-?rechnung|\bvorauszahlung|\bvorschuss", re.I)
ABZUG = re.compile(
    rf"\babz(?:üglich|ügl|gl)\b|\b(?:erhaltene|geleistete|bereits|gezahlte|bezahlte)|zahlung\w* erhalten|[-–—]\s*(?:€|EUR)?\s*{BETRAG.pattern}|{BETRAG.pattern}\s*(?:€|EUR)?\s*[-–—]", re.I)
SCHLUSS = re.compile(r"^\W*(?:schluss|end)-?rechnung\b(?!.*(?:\.$|folgt))", re.I)
EIGENER_ANTEIL = re.compile(
    r"\b(?:ihr|eigener) (?:kosten)?anteil\b|\banteil (?:wohnung|nach (?!§|35))|\bauf ihre wohnung|miteigentum|verteil(?:er|ungs)schlüssel|(?:neben|betriebs|heiz)kosten[- ]?abrechnung"
    r"|jahresabrechnung|\bumlage|haus-?geld|wohngeld|gesamtobjekt", re.I)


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


def nummern(zeilen):
    """Die Rechnungs- und Belegnummern des Belegs, ohne die abgezogener Abschläge. Kurze zählen nur hinter „Nr.“, Jahre und Daten nie."""
    darunter = [f"{a} {b}" for a, b in zip(zeilen, zeilen[1:]) if re.search(r"(?:nr|nummer|no)\b\W*$", a, re.I) and re.match(r"\W*(?:[A-Z]{1,4}[-/ ]?)?\d[\w/.-]{2}", b)]
    for zeile in zeilen + darunter:
        for t in () if ABZUG.search(zeile) and TEIL.search(zeile) else NUMMER.finditer(zeile):
            zahl = t["zahl"].rstrip("./-")
            if (not re.match(r",\d", zeile[t.end():]) and len(re.findall(r"\d", zahl)) >= (1 if t["nr"].strip() else 3)
                    and not re.fullmatch(r"20\d\d|\d{1,2}\.\d{1,2}\.\d{2,4}|20\d\d-\d\d-\d\d", zahl)):
                yield (t["art"] or "").lower() == "beleg", re.sub(r"[\W_]", "", zahl)


def ausschluss(zeilen):
    """Warum der Beleg als Ganzes keinen Lohnanteil haben kann, oder None."""
    genannt = set(nummern(zeilen))
    if len({zahl for beleg, zahl in genannt if beleg}) > 1 or len({zahl for beleg, zahl in genannt if not beleg}) > 1:
        return MEHRERE
    if any(not BETRAG.search(z) and re.search("lohn", z, re.I) and re.search("datum", z, re.I) and re.search("betrag|brutto", z, re.I) for z in zeilen):
        return UEBERSICHT
    erste = {art: next((n for n, z in enumerate(zeilen) if art.search(z)), None) for art in (TITEL, ANDERES, ZURUECK)}
    if (erste[ZURUECK] is not None and (erste[TITEL] is None or erste[ZURUECK] <= erste[TITEL]) or erste[ANDERES] is not None and erste[TITEL] is None
            or any(UNGUELTIG.search(z) for z in zeilen)):
        return KEINE
    if any(TEIL.search(z) and not ABZUG.search(z) for z in zeilen) and not any(SCHLUSS.search(z) for z in zeilen):
        return ABSCHLAG
    return ANTEIL if any(EIGENER_ANTEIL.search(z) for z in zeilen) else None


def summen(zeilen, muster, nicht):
    """Der Betrag gleich hinter jedem Wort, das eine Summe der ganzen Rechnung nennt. Nur zur Kontrolle des Lohnanteils."""
    stellen = [(z, t.end(), BETRAG.search(z, t.end())) for z in zeilen if not KEINE_SUMME.search(z) for t in muster.finditer(z)]
    return {b for z, ende, betrag in stellen if betrag and not re.search(nicht, z[ende:betrag.start()], re.I) for b in betraege(betrag[1])}


def kontrollsummen(zeilen):
    """Die Summen der Rechnung ohne und mit Mehrwertsteuer."""
    return summen(zeilen, NETTOSUMME, "brutto"), summen(zeilen, BRUTTOSUMME, "netto|zzgl|zuzüglich")


def angaben(zeilen):
    """Je Zeile, die einen Lohnanteil nennt: ihre Nummer, der Text davor, der Text danach und ob der Betrag in eine andere Spalte gehören kann.
    Läuft der Satz weiter, gehört die nächste Zeile dazu."""
    nackt = lambda n: n < len(zeilen) and re.fullmatch(GELD, zeilen[n], re.I)  # noqa: E731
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
        darueber = zeilen[n - 1] if n and not BETRAG.search(zeilen[n - 1]) else ""
        spalte = ende > n + 1 and BETRAG.search(danach) and (nackt(ende) or re.search(rf":$|material|{STEUER}", darueber, re.I) or NEUES.search(darueber))
        if ende < len(zeilen) and NACHSATZ.search(zeilen[ende]) and not BETRAG.search(zeilen[ende]) and not zeilen[ende].endswith(":") and not nackt(ende + 1) \
                and not (DAZU.search(zeilen[ende]) and (DARIN.search(zeile) or ENTHALTEN.search(zeile))):
            danach = f"{danach} {zeilen[ende]}"
        davor = re.split(r"(?<=\w{4})[.!?] |(?<=€) (?=Enthalten)", NEBENBEI.sub(r"\1", davor))[-1]
        danach = re.split(r"(?<=[.,]\d\d)\. |(?:(?<=€|\))|(?<=EUR)|(?<=enthalten))\. ", NEBENBEI.sub(r"\1", danach))[0]
        yield n, davor, re.sub(rf"({BETRAG.pattern}.*?)\b{SUMME}\W*{GELD}.*", r"\1", MATERIAL.split(danach)[0], flags=re.I), spalte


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


def enthalten(zeilen, geld, n, text, wert):
    """Ist der Lohn in einer Summe enthalten, in der die Mehrwertsteuer sicher schon steckt? geld: die Beträge je Zeile."""
    wort = ENTHALTEN.search(text)
    orte = [i for i, z in enumerate(zeilen) if i != n and re.match(rf"\W*{wort[1]}\b", z, re.I)] if wort else [n - 1] if n and DARIN.search(text) and BRUTTOSUMME.match(zeilen[n - 1]) else []
    summe = {b for i in orte for b in geld[i]}
    if len(summe) != 1 or any(NETTO.search(zeilen[i]) for i in orte) or any(DAZU.search(z) for z in zeilen[orte[0] + 1:]):
        return False
    summe = summe.pop()
    steuer = {b for z, g in zip(zeilen, geld) if g and re.search(STEUER, z, re.I) for b in g}
    anderswo = any(wert in g and (not BENANNT.search(z) or STUNDEN.search(z)) for z, g in zip(zeilen, geld))
    return summe == max(b for g in geld for b in g) and wert <= summe and (wert == summe or not anderswo) and not any(zusammen(summe, summe + t) for t in steuer)


def ueberschrift(zeile):
    """„Lohnanteile im Endbetrag, inkl. MwSt:“ ohne eigenen Betrag gilt für die Zeile darunter."""
    wort = BENANNT.search(zeile)
    return bool(wort and BRUTTO.search(zeile) and not NETTO.search(zeile) and not BETRAG.search(MATERIAL.split(zeile[wort.start():])[0]))


def lesart(zeilen, geld, n, davor, danach, spalte):
    """Der genannte Betrag und ob er „brutto“, „netto“ oder ungewiss (None) ist. Ohne Betrag None, unklar (None, UNKLAR)."""
    text, hinten = davor + danach, betraege(danach)
    vorn = re.search(BETRAG.pattern + r"\s*(?:€|EUR)?\s*$", davor)
    werte = sorted(hinten + [Decimal(cent(vorn[1]))] if vorn else hinten)
    if not werte or len(werte) == 1 and (NUR_STEUER.search(text) or NUR_STEUER.search(zeilen[n])):
        return None
    netto, brutto = bool(NETTO.search(text)), bool(BRUTTO.search(text))
    darueber = zeilen[max(n - (3 if DARIN.search(text) else 1), 0):n]
    if (spalte or not klar(text) or len(werte) > 3 or NUR_TEIL.search(text) or any(DARUEBER.search(z) for z in darueber)
            or any(DARUNTER.search(z) for z in zeilen[n + 1:n + 2]) or len(werte) == 1 and re.search(rf"{GELD}\s*{STEUER}", text, re.I)):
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
    if netto or brutto:
        return wert, None if netto and brutto else "netto" if netto else "brutto"
    return wert, "brutto" if n and ueberschrift(zeilen[n - 1]) or enthalten(zeilen, geld, n, text, wert) else None


def saetze(zeilen):
    """Die Steuersätze, die der Beleg nennt: neben dem Wort Mehrwertsteuer oder als Rechnung „19 % von 100,00 = 19,00“, wenn sie stimmt."""
    zahl = lambda text: Decimal(text.replace(",", ".")).normalize()  # noqa: E731
    genannt = {zahl(t["p"] or t["q"]) for z in zeilen for t in SATZ.finditer(z)}
    genannt |= {zahl(t[1]) for z in zeilen for t in SATZ_VON.finditer(z) if runde(Decimal(cent(t[2])) * zahl(t[1]) / 100) == Decimal(cent(t[3]))}
    return genannt & SAETZE


def rechne(zeilen, ohne, mit, netto, eigene):
    """Der Lohnanteil mit Mehrwertsteuer. ohne, mit: die Summen der Rechnung; eigene: die Zeilen, die ihn nennen, ein Satz darin geht vor."""
    alle = saetze(zeilen)
    satz = saetze(eigene) or alle
    if len(satz) != 1:
        return Lohn(grund=OHNE_SATZ)
    satz = satz.pop()
    stimmig = len(alle) > 1 or not ohne or not mit or any(mit_steuer(o, satz) + Decimal(c) / 100 in mit for o in ohne for c in range(-2, 3))
    if not stimmig or ohne and netto > max(ohne):
        return Lohn(grund=STIMMT_NICHT)
    return Lohn(mit_steuer(netto, satz), netto, satz)


def doppelt(werte, summe):
    """Steht derselbe Betrag zweimal da, können es zwei Arbeiten sein, außer beide zusammen sind mehr als die Rechnung."""
    return any(werte.count(w) > 1 and (not summe or 2 * w <= max(summe)) for w in set(werte))


def aufgeteilt(text):
    """Die Zeilen ohne überflüssigen Leerraum, „Lohn-“ und „kosten“ wieder in einer."""
    zeilen = [re.sub(r"(?<=\d),[-–—]{1,2}(?!\w)", ",00", " ".join(z.split())) for z in text.splitlines()]
    zeilen = [z for z in zeilen if 0 < len(z) <= ZEILE]
    return re.sub(r"\b(lohn|arbeits|montage)-\n(?=(?:kosten|anteil|lohn))", r"\1", "\n".join(zeilen), flags=re.I).splitlines()


def nachgelesen(text, grund, brutto, netto):
    """Was Claude sicher liest, wo die Regeln aus diesem Grund nichts finden.

    Es gilt nur, wenn jeder Betrag so im Beleg steht, seine Zeile selbst „brutto“ oder „netto“ sagt und er keine Summe der Rechnung ist.
    Gerechnet wird wie bei den Regeln.
    """
    if grund not in (FEHLT, UNGEWISS, ANTEIL) or not (brutto or netto):
        return Lohn(grund=grund)
    zeilen = aufgeteilt(text)
    orte = {b: [z for z in zeilen if b in betraege(MATERIAL.split(z)[0]) and not STUNDEN.search(z)] for b in (brutto, netto) if b}
    if not all(orte.values()):
        return Lohn(grund=NICHT_DA)
    for wert, art, andere in ((brutto, BRUTTO, NETTO), (netto, NETTO, BRUTTO)):
        # Eine Abrechnung der Hausverwaltung nennt den Anteil in Spalten, ihre Beträge sind immer mit Mehrwertsteuer.
        spalten = grund == ANTEIL and art is BRUTTO and wert and not any(NETTO.search(z) for z in orte[wert])
        if wert and not spalten and not any(art.search(z) and (brutto and netto or not andere.search(z)) for z in orte[wert]):
            return Lohn(grund=UNGEWISS)
    if brutto and netto and not zusammen(netto, brutto):
        return Lohn(grund=VERSCHIEDEN)
    ohne, mit = kontrollsummen(zeilen)
    ergebnis = Lohn(brutto) if brutto else rechne(zeilen, ohne, mit, netto, [z for z in orte[netto] if NETTO.search(z) and not BRUTTO.search(z)])
    summe = {brutto, netto, ergebnis.wert} & (ohne | mit)
    return Lohn(grund=STIMMT_NICHT) if summe or ergebnis.wert and mit and ergebnis.wert > max(mit) else ergebnis


def lies(text):
    zeilen = aufgeteilt(text)
    if grund := ausschluss(zeilen):
        return Lohn(grund=grund)
    geld = [betraege(z) for z in zeilen]
    genannt = list(islice(angaben(zeilen), ANGABEN + 1))
    gelesen = [(g, a) for a in genannt if (g := lesart(zeilen, geld, *a)) and g[0] != 0]
    if not gelesen:
        return Lohn(grund=FEHLT)
    if len(genannt) > ANGABEN or any(art == UNKLAR for (_, art), _ in gelesen) or any(NICHT_BEGUENSTIGT.search(z) and not MATERIAL.search(z) for z in zeilen):
        return Lohn(grund=UNKLAR)
    besteuert = saetze(zeilen) or any(b for z, g in zip(zeilen, geld) if g and re.search(STEUER, z, re.I) for b in g)
    if not besteuert and any(OHNE_STEUER.search(z) for z in zeilen):
        gelesen = [((wert, "brutto"), a) for (wert, _), a in gelesen]
    ohne, mit = kontrollsummen(zeilen)
    brutto, netto, offen = ([wert for (wert, art), _ in gelesen if art == gesucht] for gesucht in ("brutto", "netto", None))
    if doppelt(brutto, mit) or doppelt(netto, ohne or mit) or doppelt(offen, mit):
        return Lohn(grund=VERSCHIEDEN)
    brutto, netto, offen = set(brutto), set(netto), set(offen)
    if not brutto and not netto:
        return Lohn(grund=UNGEWISS if len(offen) == 1 else VERSCHIEDEN)
    if len(brutto) > 1 or not brutto and len(netto | offen) > 1 or any(w not in brutto and not zusammen(w, b) for b in brutto for w in netto | offen):
        return Lohn(grund=VERSCHIEDEN)
    ergebnis = Lohn(brutto.pop()) if brutto else rechne(zeilen, ohne, mit, netto.pop(), [davor + danach for _, (_, davor, danach, _) in gelesen])
    return Lohn(grund=STIMMT_NICHT) if ergebnis.wert and mit and ergebnis.wert > max(mit) else ergebnis
