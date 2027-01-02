"""Der Lohnanteil einer Rechnung, wie er dasteht. Nennt sie ihn nur ohne Mehrwertsteuer, wird er mit ihrem Steuersatz gerechnet.

Geschätzt wird nie: Ist etwas nicht eindeutig, bleibt der Wert leer und „grund“ sagt, warum. Kennt Paperless nicht.
"""

import re
from decimal import ROUND_HALF_UP, Decimal
from typing import NamedTuple

BETRAG = re.compile(r"(?<![\d.,'])(\d{1,3}(?:[.' ]\d{3})+,\d{2}|\d{1,3}(?:[,']\d{3})+\.\d{2}|\d+[.,]\d{2})(?![\d.,]*\d|\s*(?:%|Cent|ct))")

MEHRERE, UEBERSICHT, KEINE = "mehrere Rechnungen in einem Beleg", "eine Übersicht, keine Rechnung", "keine Rechnung"
FEHLT, UNGEWISS = "kein Lohnanteil genannt", "ohne Angabe, ob mit oder ohne Mehrwertsteuer"
OHNE_SATZ, STIMMT_NICHT = "nur netto genannt, ohne eindeutigen Steuersatz", "passt nicht zu den Summen der Rechnung"
VERSCHIEDEN = "verschiedene Lohnanteile genannt"

STEUER = r"(?:mw\.?\s?-?st|ust|umsatzsteuer|mehrwertsteuer)\b"
SAETZE = {Decimal(s) for s in (5, 7, 16, 19)}
BENANNT = re.compile(
    r"lohn(?:anteil|kosten|summe|wert)|(?:montage|arbeits)lohn|arbeitskosten|(?:\blohn|\barbeits)-\s?(?:und|u\.|,|/)"
    r"|\blohn (?:und|u\.|&|\+) (?:an)?fahrt|§\s?35\s?a\b", re.I)
KEIN_LOHN = re.compile(r"einkommensteuer|bruttoarbeitslohn", re.I)
STUNDEN = re.compile(r"\d\s*(?:std|stunden?|h|aw)\b|\b(?:std|stunden?)\b\.?.*\d", re.I)
MATERIAL = re.compile(r"material", re.I)
NETTO = re.compile(rf"netto|(?:zzgl|zuzüglich|exkl|ohne)\b.{{0,30}}?{STEUER}", re.I)
BRUTTO = re.compile(rf"brutto|(?:inkl|incl|einschl|inklusive|einschließlich|mit)\b.{{0,40}}?{STEUER}", re.I)
ENTHALTEN = re.compile(r"\bim (?:rechnungs|gesamt|end)(?:betrag|summe)\b.*(?:enthalten|lohn|arbeits)", re.I)
DARIN = re.compile(r"^\W*(?:darin|davon|hierin|hiervon|darunter)\b", re.I)
# Hier beginnt etwas Neues; der Betrag darin gehört nicht mehr zur Bezeichnung in der Zeile davor.
NEUES = re.compile(
    rf"^\W*(?:rechnung|gesamt|end(?:betrag|summe)|netto|brutto(?:betrag|summe)|summe|zwischen|material|{STEUER}|[\d.,]+\s*%|zzgl|zu zahlen|bitte|iban|\d+\s+\D*[a-zäöü]{{4}})", re.I)
NACHSATZ = re.compile(r"^\W*(?:inkl|incl|einschl|brutto|netto|zzgl|zuzüglich)\b", re.I)
NEBENBEI = re.compile(rf"((?:rechnungs|gesamt|end|netto|brutto)(?:betrag|summe)) (?:von|über|in höhe von)\s*(?:€|EUR)?\s*{BETRAG.pattern}", re.I)
NETTOSUMME = re.compile(r"netto(?:summe|betrag|gesamt)|(?:summe|gesamt|leistung) netto|^\W*netto\b|^\W*zwischensumme", re.I)
BRUTTOSUMME = re.compile(r"(?:rechnungs|gesamt|end|brutto)(?:betrag|summe)|(?:summe|gesamt) brutto|zu zahlen", re.I)
KEINE_SUMME = re.compile(r"abschlag|skonto|restbetrag|lohn|material|arbeits", re.I)
OHNE_STEUER = re.compile(r"§\s?19\b.{0,20}ustg|kleinunternehme|keine (?:umsatz|mehrwert)steuer", re.I)
SATZ = re.compile(
    rf"(?P<p>\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%\s*(?:ige\w*\s+)?(?:(?:gesetzl|ges)\w*\.?\s+|der\s+)?{STEUER}|{STEUER}\.?\W*(?:satz)?\W*(?:(?:von|in höhe von)\s+)?(?P<q>\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%", re.I)
SATZ_VON = re.compile(rf"(\d{{1,2}}(?:[.,]\d{{1,2}})?)\s*%\s*(?:von|aus|auf)\s*(?:€|EUR)?\s*{BETRAG.pattern}\s*(?:€|EUR)?\s*=?\s*(?:€|EUR)?\s*{BETRAG.pattern}", re.I)

NUMMER = re.compile(r"(?<![\w-])(?i:rechnung|beleg)(?i:s?-?\s?(?:nr|nummer|no)\b\.?)?(?:/\w+)?\s*(?i:(?:nr|nummer|no)\b\.?)?\s*[:#]?\s*(?!EUR)((?:[A-Z]{1,4}[-/ ]?)?\d[\w/.-]*)")
TITEL = re.compile(r"^\W*(?:\w+-?)?rechnung\b", re.I)
ANDERES = re.compile(r"^\W*(?:angebot|kostenvoranschlag|auftragsbestätigung|regiebericht|arbeitsbericht)\b", re.I)
ZURUECK = re.compile(r"^\W*(?:gutschrift|storno|stornorechnung|rechnungskorrektur)\b", re.I)


class Lohn(NamedTuple):
    wert: Decimal | None = None  # mit Mehrwertsteuer
    netto: Decimal | None = None  # nur, wenn daraus gerechnet wurde
    satz: Decimal | None = None
    grund: str | None = None


def cent(text):
    ganz, rest = re.sub(r"[.,' ]", "", text[:-3]), text[-2:]
    return f"{int(ganz)}.{rest}"


def betraege(text):
    return [Decimal(cent(b)) for b in BETRAG.findall(text)]


def runde(wert):
    return wert.quantize(Decimal("0.01"), ROUND_HALF_UP)


def mit_steuer(netto, satz):
    return runde(netto * (100 + satz) / 100)


def zusammen(netto, brutto):
    """Unterscheiden sich die beiden genau um einen üblichen Steuersatz?"""
    return any(mit_steuer(netto, satz) == brutto for satz in SAETZE)


def ausschluss(zeilen):
    """Warum der Beleg als Ganzes keinen Lohnanteil haben kann, oder None."""
    nummern = {t[1].rstrip("./-") for z in zeilen for t in NUMMER.finditer(z) if not re.match(r",\d", z[t.end():])}
    nummern = {n for n in nummern if len(re.findall(r"\d", n)) >= 3 and not re.fullmatch(r"20\d\d|\d{1,2}\.\d{1,2}\.\d{2,4}|20\d\d-\d\d-\d\d", n)}
    if len(nummern) > 1:
        return MEHRERE
    if any(not BETRAG.search(z) and re.search("lohn", z, re.I) and re.search("datum", z, re.I) and re.search("betrag|brutto", z, re.I) for z in zeilen):
        return UEBERSICHT
    erste = {art: next((n for n, z in enumerate(zeilen) if art.search(z)), None) for art in (TITEL, ANDERES, ZURUECK)}
    if (erste[ZURUECK] is not None and (erste[TITEL] is None or erste[ZURUECK] <= erste[TITEL]) or erste[ANDERES] is not None and erste[TITEL] is None
            or any(re.search("lohnsteuerbescheinigung|(?:ist|dies) keine rechnung", z, re.I) for z in zeilen)):
        return KEINE
    return None


def summen(zeilen, muster, ausser):
    """Der letzte Betrag jeder Zeile, die eine Summe der ganzen Rechnung nennt."""
    return {betraege(z)[-1] for z in zeilen if muster.search(z) and not KEINE_SUMME.search(z) and not (ausser and ausser.search(z)) and BETRAG.search(z)}


def angaben(zeilen):
    """Je Zeile, die einen Lohnanteil nennt: ihre Nummer, der Text davor, der Text danach. Läuft der Satz weiter, gehört die nächste Zeile dazu."""
    for n, zeile in enumerate(zeilen):
        wort = BENANNT.search(zeile)
        if not wort or STUNDEN.search(zeile) or KEIN_LOHN.search(zeile):
            continue
        davor, danach, ende = zeile[:wort.start()], zeile[wort.start():], n + 1
        while not BETRAG.search(zeile + danach) and ende < min(n + 3, len(zeilen)) and not re.search(r"[.!]$", danach):
            if NEUES.search(zeilen[ende]) or STUNDEN.search(zeilen[ende]):
                break
            danach, ende = f"{danach} {zeilen[ende]}", ende + 1
        if ende < len(zeilen) and NACHSATZ.search(zeilen[ende]) and not BETRAG.search(zeilen[ende]):
            danach = f"{danach} {zeilen[ende]}"
        yield n, NEBENBEI.sub(r"\1", davor), NEBENBEI.sub(r"\1", MATERIAL.split(danach)[0])


def bezug(zeilen, n):
    """„Darin“, „davon“: Meint die Zeile eine Summe mit oder ohne Mehrwertsteuer?"""
    for zeile in reversed(zeilen[max(n - 3, 0):n]):
        if BETRAG.search(zeile) and not re.search(rf"^\W*(?:[\d.,]+\s*%|zzgl|darin|davon|{STEUER})", zeile, re.I):
            return "netto" if NETTOSUMME.search(zeile) else "brutto" if BRUTTOSUMME.search(zeile) else None
    return None


def ueberschrift(zeile):
    """„Lohnanteile im Endbetrag, inkl. MwSt:“ ohne eigenen Betrag gilt für die Zeile darunter."""
    wort = BENANNT.search(zeile)
    return bool(wort and BRUTTO.search(zeile) and not NETTO.search(zeile) and not BETRAG.search(MATERIAL.split(zeile[wort.start():])[0]))


def lesart(zeilen, n, davor, danach):
    """Der genannte Betrag und ob er „brutto“, „netto“ oder ungewiss (None) ist. Ohne eindeutigen Betrag None."""
    text, hinten = davor + danach, betraege(danach)
    vorn = re.search(BETRAG.pattern + r"\s*(?:€|EUR)?\s*$", davor)
    if vorn and len(hinten) == 2 and sum(hinten) == Decimal(cent(vorn[1])) and zusammen(hinten[0], sum(hinten)):
        return sum(hinten), "brutto"
    if vorn and hinten or not vorn and not hinten or len(hinten) > 3:
        return None
    if len(hinten) == 3:
        return (hinten[2], "brutto") if hinten[0] + hinten[1] == hinten[2] and zusammen(hinten[0], hinten[2]) else None
    if len(hinten) == 2:
        erster, zweiter = hinten
        return ((zweiter, "brutto") if zusammen(erster, zweiter) else (erster, "brutto") if zusammen(erster - zweiter, erster)
                else (erster, "netto") if zusammen(erster, erster + zweiter) else None)
    wert = hinten[0] if hinten else Decimal(cent(vorn[1]))
    netto = bool(NETTO.search(text))
    brutto = bool(BRUTTO.search(text)) or not netto and bool(ENTHALTEN.search(text))
    if netto or brutto:
        return wert, None if netto and brutto else "netto" if netto else "brutto"
    if n and ueberschrift(zeilen[n - 1]):
        return wert, "brutto"
    return wert, bezug(zeilen, n) if DARIN.search(davor) or DARIN.search(danach) else aus_summen(zeilen, wert)


def aus_summen(zeilen, wert):
    """Sagt die Zeile es nicht: Ist der Lohn allein oder mit dem Material zusammen genau die Summe mit oder ohne Mehrwertsteuer?"""
    netto, brutto = summen(zeilen, NETTOSUMME, None), summen(zeilen, BRUTTOSUMME, NETTO)
    moeglich = {wert} | {wert + betraege(z)[-1] for z in zeilen if MATERIAL.search(z) and not BENANNT.search(z) and BETRAG.search(z)}
    arten = {art for art, werte in (("netto", netto), ("brutto", brutto)) if moeglich & werte}
    return arten.pop() if len(arten) == 1 else "brutto" if arten and netto == brutto else None


def saetze(zeilen):
    """Die Steuersätze, die der Beleg nennt: neben dem Wort Mehrwertsteuer oder als Rechnung „19 % von 100,00 = 19,00“, wenn sie stimmt."""
    zahl = lambda text: Decimal(text.replace(",", ".")).normalize()  # noqa: E731
    genannt = {zahl(t["p"] or t["q"]) for z in zeilen for t in SATZ.finditer(z)}
    genannt |= {zahl(t[1]) for z in zeilen for t in SATZ_VON.finditer(z) if runde(Decimal(cent(t[2])) * zahl(t[1]) / 100) == Decimal(cent(t[3]))}
    return genannt & SAETZE


def rechne(zeilen, netto, eigene):
    """Der Lohnanteil mit Mehrwertsteuer. eigene: die Zeilen, die ihn nennen; ein Satz darin geht vor."""
    alle = saetze(zeilen)
    satz = saetze(eigene) or alle
    if len(satz) != 1:
        return Lohn(grund=OHNE_SATZ)
    satz = satz.pop()
    ohne, mit = summen(zeilen, NETTOSUMME, None), summen(zeilen, BRUTTOSUMME, NETTO)
    stimmig = len(alle) > 1 or not ohne or not mit or any(abs(mit_steuer(o, satz) - m) <= Decimal("0.02") for o in ohne for m in mit)
    if not stimmig or ohne and netto > max(ohne):
        return Lohn(grund=STIMMT_NICHT)
    return Lohn(mit_steuer(netto, satz), netto, satz)


def lies(text):
    zeilen = [z.strip() for z in text.splitlines() if z.strip()]
    if grund := ausschluss(zeilen):
        return Lohn(grund=grund)
    gelesen = [(lesart(zeilen, *a), a) for a in angaben(zeilen)]
    gelesen = [(g, a) for g, a in gelesen if g and g[0]]
    if not gelesen:
        return Lohn(grund=FEHLT)
    if any(OHNE_STEUER.search(z) for z in zeilen) and not saetze(zeilen):
        gelesen = [((wert, "brutto"), a) for (wert, _), a in gelesen]
    brutto, netto, offen = ({wert for (wert, art), _ in gelesen if art == gesucht} for gesucht in ("brutto", "netto", None))
    if not brutto and not netto:
        return Lohn(grund=UNGEWISS if len(offen) == 1 else VERSCHIEDEN)
    if len(brutto) > 1 or not brutto and len(netto | offen) > 1 or any(w not in brutto and not zusammen(w, b) for b in brutto for w in netto | offen):
        return Lohn(grund=VERSCHIEDEN)
    ergebnis = Lohn(brutto.pop()) if brutto else rechne(zeilen, netto.pop(), [davor + danach for _, (_, davor, danach) in gelesen])
    hoechstens = summen(zeilen, BRUTTOSUMME, NETTO)
    return Lohn(grund=STIMMT_NICHT) if ergebnis.wert and hoechstens and ergebnis.wert > max(hoechstens) else ergebnis
