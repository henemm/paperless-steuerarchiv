"""Der Lohnanteil aus den Positionen einer Rechnung, die selbst keinen nennt: nur Arbeit und Fahrt zählen, mit dem Steuersatz der Rechnung.

Zuerst ordnen Regeln die Positionen zu, was sie nicht sicher kennen, ordnet Claude zu. Gerechnet und geprüft wird immer hier: Die Positionen
müssen genau die Summe der Rechnung ergeben. Ist eine unklar oder enthält sie Arbeit und Material, bleibt der Wert leer. Kennt Paperless nicht.
"""

import re
from decimal import Decimal
from typing import NamedTuple

from . import lohn

ARBEIT, FAHRT, MATERIAL, WERKSTATT, GEMISCHT, UNKLAR = ARTEN = ("arbeit", "fahrt", "material", "werkstatt", "gemischt", "unklar")
ZAEHLT = {ARBEIT, FAHRT}
SUMMEN, VERSCHIEDEN = "die Summen der Rechnung sind nicht eindeutig", "Regeln und Claude ordnen die Positionen verschieden zu"
ERGIBT_NICHT, UNSICHER = "die Positionen ergeben nicht die Summe der Rechnung", "Claude ist bei den Positionen nicht sicher"
BEIDES, NICHT_BEGUENSTIGT = "Arbeit und Material in einer Position", "die Rechnung nennt etwas nicht begünstigt"
HOECHSTENS = 300  # mehr verschiedene Beträge hat keine Rechnung, die hier jemand prüfen könnte
CENT = Decimal("0.05")  # manche Rechnung rundet die Steuer auf zehn Cent

SPALTE = re.compile(r"\b(?:pos|position|(?:leistungs)?bezeichnung|beschreibung|leistung|menge|anz|anzahl|einheit|(?:e|g|einzel|gesamt)-?preis|betrag|summe)\b", re.I)
KEINE_POSITION = re.compile(r"übertrag|^\W*(?:zwischen|netto|gesamt)?-?summe|(?:€|EUR)\s*(?:/|je\b|pro\b)|\bstundensatz", re.I)
EINHEIT = re.compile(r"(?<!\w)(?:[\d.,]+|[Il|])(?!\w)|\b(?:stk|stück|st|std|h|eur|psch)\b\.?|€", re.I)
# Nur am Anfang der Bezeichnung: „Schiene für Montage“ ist Ware.
ZEIT = re.compile(
    r"(?:(?:fach|hilfs)?(?:arbeiter|arbeits|monteur|montage|gesellen|meister|helfer|techniker|handwerker|lohn)?-?(?:stunden?|zeit)|arbeits(?:kosten|lohn)|lohn(?:kosten)?|montagelohn)\b", re.I)
WEG = re.compile(r"(?:(?:an|ab)?(?:-?\s?(?:und|u\.|/)\s?(?:ab)?)?fahrt(?:s?zeit|s?kosten|s?pauschale)?|einsatzpauschale)\b", re.I)
REINIGUNG = re.compile(r"(?:glas|fenster|gebäude|treppenhaus|dachrinnen)?reinigung\b", re.I)
KEHREN = re.compile(r"(?:kehrarbeit(?:en)?|grundgebühr)\b", re.I)
EINBAU = re.compile(r"(?:(?:de)?montage(?:kosten|arbeiten|pauschale)?|einbau|reparatur|wartung|installation)\b", re.I)
STUNDEN = re.compile(r"\d\s*(?:std|stunden|h)\b", re.I)
NEUTRAL = re.compile(r"pauschale?|vor|ort|nach|aufwand|arbeiten|arbeit", re.I)
WARE = re.compile(r"(?:(?:klein|verbrauchs|befestigungs)?material\w*|ersatzteile?)\b", re.I)
# Eines davon neben der Arbeit, und die Regeln sind nicht mehr sicher.
DANEBEN = re.compile(
    r"material|ersatzteil|\bliefer(?!datum)|geliefert|miete|\bleih|werkstatt|gerät|planung|beratung|gutacht|\b(?:inkl|incl|einschl)\w*\b(?!\W*(?:an|ab)?fahrt)", re.I)
VERBUNDEN = re.compile(r",(?!\s*(?:für jede\w* (?:volle\w* und )?angefangene|\d+ ?mal\b))|(?:\bund\b|\bu\.|[+&])(?!\s*(?:(?:an|ab)?fahrt|angefangene))", re.I)
MIT_MATERIAL = re.compile(
    r"\b(?:inkl|incl|einschl)\w*\W+(?:\w+\W+){0,3}?\w*material|material\w* (?:ist )?(?:enthalten|inklusive|inbegriffen)|\b(?:arbeit|lohn|montage)\w*-?\s*(?:und|u\.|&|\+|/)\s*\w*material", re.I)


class Position(NamedTuple):
    name: str
    betrag: Decimal
    art: str


class Rechnung(NamedTuple):
    netto: Decimal
    brutto: Decimal
    satz: Decimal  # 0, wenn die Rechnung ohne Mehrwertsteuer ist


class Ergebnis(NamedTuple):
    wert: Decimal | None = None  # mit Mehrwertsteuer
    netto: Decimal | None = None  # nur, wenn die Positionen ohne Mehrwertsteuer dastehen
    satz: Decimal | None = None
    teile: tuple = ()
    grund: str | None = None


def geld(zeile):
    """Die Beträge einer Zeile. „1 160,00“ kann auch die Menge 1 zu 160,00 sein."""
    return lohn.betraege(zeile) + [Decimal(lohn.cent(b.rsplit(" ", 1)[1])) for b in lohn.BETRAG.findall(zeile) if " " in b]


def rechnung(zeilen):
    """Die Summe der Rechnung ohne und mit Mehrwertsteuer, oder None, wenn nicht genau ein Paar mit ihrem einen Steuersatz zusammenpasst."""
    mit_steuer = [z for z in zeilen if re.search(lohn.STEUER, z, re.I)]
    alle, steuer = ({b for z in teil for b in geld(z) if b} for teil in (zeilen, mit_steuer))
    if len(alle) > HOECHSTENS:
        return None
    satz = lohn.saetze(zeilen) | {Decimal(p.replace(",", ".")).normalize() for z in mit_steuer for p in re.findall(r"(?<![\d.,])(\d{1,2}(?:[.,]\d{1,2})?)\s*%", z)} & lohn.SAETZE
    if not satz and not steuer and any(lohn.OHNE_STEUER.search(z) for z in zeilen):
        summe = set.union(*lohn.kontrollsummen(zeilen))
        return Rechnung(*summe, *summe, Decimal(0)) if len(summe) == 1 else None
    if len(satz) != 1:
        return None
    satz = satz.pop()
    paare = {(n, b) for n in alle if (b := lohn.mit_steuer(n, satz)) in alle or b - n in steuer}
    for t in steuer:
        paare |= {(b - t, b) for b in alle if b > t and abs((b - t) * satz / 100 - t) <= CENT and (b - t in alle or lohn.mit_steuer(b - t, satz) == b)}
    return Rechnung(*paare.pop(), satz) if len(paare) == 1 else None


def name_von(zeile):
    return " ".join(EINHEIT.sub(" ", lohn.BETRAG.sub(" ", zeile)).split()).strip(" |:;=-–")


def art_von(name, text, alles):
    """Die Art einer Position, wenn die Regeln sie sicher kennen, sonst None."""
    if WARE.match(name):
        return None if re.search(r"arbeit|fahrt|lohn|montage|stunde", text, re.I) else MATERIAL
    if DANEBEN.search(text) or VERBUNDEN.search(name):
        return None
    if WEG.match(name):
        return FAHRT
    if ZEIT.match(name) or REINIGUNG.match(name) or KEHREN.match(name) and re.search(r"kehrarbeit|schornstein", alles, re.I):
        return ARBEIT
    if (einbau := EINBAU.match(name)) and (STUNDEN.search(text) or all(NEUTRAL.fullmatch(w) for w in re.findall(r"\w+", name[einbau.end():]))):
        return ARBEIT
    return None


def gruppen(zeilen, nummeriert):
    """Die Zeilen je Position: nach den Nummern 1, 2, 3 davor oder je Zeile mit Betrag."""
    alle = []
    for zeile in zeilen:
        if re.match(rf"\W*0*{len(alle) + 1}\b(?![.,]\d)", zeile) if nummeriert else lohn.betraege(zeile):
            alle.append([])
        if alle:
            alle[-1].append(zeile)
    return alle


def geregelt(zeilen, summen):
    """Die Positionen mit ihrer Art, wenn sie zusammen genau die Summe ergeben und die Regeln jede sicher kennen, sonst ()."""
    koepfe = {n for n, z in enumerate(zeilen) if not lohn.betraege(z) and len({w.lower() for w in SPALTE.findall(z)}) > 1}
    anfang = min(koepfe, default=-1) + 1
    enden = [n for n, z in enumerate(zeilen) if n >= anfang and summen & set(lohn.betraege(z))]
    for ende in enden[:5]:
        bereich = [z for n, z in enumerate(zeilen[anfang:ende], anfang) if n not in koepfe and not KEINE_POSITION.search(z)]
        for nummeriert in (True, False):
            teile = [(g, [b for z in g for b in lohn.betraege(z)]) for g in gruppen(bereich, nummeriert)]
            if teile and all(b for _, b in teile) and sum(b[-1] for _, b in teile) in summen:
                namen = [name_von(g[0]) for g, _ in teile]
                fertig = tuple(Position(name, b[-1], art_von(name, " ".join(g), " ".join(bereich))) for name, (g, b) in zip(namen, teile))
                return fertig if all(p.art for p in fertig) else ()
    return ()


def verlesen(a, b):
    a, b = str(a), str(b)
    return len(a) == len(b) and sum(x != y for x, y in zip(a, b)) == 1


def berichtigt(teile, summe, alle):
    """Die Positionen mit den Beträgen, die zusammen die Summe ergeben, oder None.

    Ist alles Arbeit oder Fahrt, darf eine Ziffer verlesen sein: Der Lohnanteil ist dann die Summe und hängt nicht daran.
    """
    fehlt, fremd = summe - sum(p.betrag for p in teile), [p for p in teile if p.betrag not in alle]
    nur_arbeit = all(p.art in ZAEHLT for p in teile)
    if not fehlt:
        return teile if not fremd or nur_arbeit and len(fremd) == 1 and any(verlesen(fremd[0].betrag, b) for b in alle) else None
    if fremd or not nur_arbeit or fehlt in alle:
        return None
    for n, p in enumerate(teile):
        if verlesen(p.betrag, p.betrag + fehlt):
            return teile[:n] + (p._replace(betrag=p.betrag + fehlt),) + teile[n + 1:]
    return None


def werte_aus(teile, summe, r):
    """Der Lohnanteil aus vollständigen Positionen. Ohne Arbeit darin bleibt er leer, ohne Grund."""
    for p in teile:
        if p.art == GEMISCHT or p.art in ZAEHLT and WARE.search(p.name):
            return Ergebnis(teile=teile, grund=BEIDES)
    if unklar := next((p for p in teile if p.art == UNKLAR), None):
        return Ergebnis(teile=(unklar,), grund=UNKLAR)
    zaehlt = sum(p.betrag for p in teile if p.art in ZAEHLT)
    if not zaehlt:
        return Ergebnis()
    netto = zaehlt if r.satz and summe == r.netto else None
    wert = r.brutto if zaehlt == summe else lohn.mit_steuer(zaehlt, r.satz) if netto else zaehlt
    return Ergebnis(wert, netto, r.satz, teile)


def lies(text, teile=(), sicher=False):
    """teile, sicher: die Positionen, wie Claude sie liest, als (Bezeichnung, Betrag, Art)."""
    zeilen = lohn.aufgeteilt(text.replace("_", " "))
    teile, bekannt = tuple(Position(*p) for p in teile if p[1]), []
    for n, p in enumerate(teile):
        bekannt.append(art_von(p.name, p.name, " ".join(zeilen)))
        if p.art == UNKLAR and bekannt[n]:
            teile = teile[:n] + (p._replace(art=bekannt[n]),) + teile[n + 1:]
    # Geht die Liste auf und kennen die Regeln jede Bezeichnung ebenso, kommt es auf Claudes Zweifel nicht an.
    sicher = sicher or [p.art for p in teile] == bekannt
    r = rechnung(zeilen)
    if r is None:
        return Ergebnis(grund=SUMMEN if any(p.art in ZAEHLT for p in teile) else None)
    alle, summen = {b for z in zeilen for b in geld(z)}, (r.netto, r.brutto)
    regel = geregelt(zeilen, set(summen))
    claude = next(((t, s) for s in summen if (t := berichtigt(teile, s, alle))), None) if teile else None
    ergebnis = aus_regeln = werte_aus(regel, sum(p.betrag for p in regel), r) if regel else Ergebnis()
    if claude:
        aus_claude = werte_aus(*claude, r)
        if aus_regeln.wert and (aus_claude.wert or 0) != aus_regeln.wert and (sicher or aus_claude.grund):
            ergebnis = Ergebnis(grund=VERSCHIEDEN)
        elif not aus_regeln.wert:
            ergebnis = aus_claude if sicher or not aus_claude.wert else Ergebnis(grund=UNSICHER)
    elif not regel and any(p.art in ZAEHLT for p in teile):
        ergebnis = Ergebnis(grund=ERGIBT_NICHT)
    if (ergebnis.wert or ergebnis.grund) and any(MIT_MATERIAL.search(z) for z in zeilen):
        return Ergebnis(grund=BEIDES)
    return Ergebnis(grund=NICHT_BEGUENSTIGT) if ergebnis.wert and any(lohn.NICHT_BEGUENSTIGT.search(z) for z in zeilen) else ergebnis
