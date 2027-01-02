"""Der Lohnanteil aus den Positionen einer Rechnung, die selbst keinen nennt: nur Arbeit und Fahrt zählen, mit dem Steuersatz der Rechnung.

Zuerst ordnen Regeln die Positionen zu, was sie nicht sicher kennen, ordnet Claude zu. Gerechnet und geprüft wird immer hier: Die Positionen
müssen genau die Summe der Rechnung ergeben. Ist eine unklar oder enthält sie Arbeit und Material, bleibt der Wert leer. Kennt Paperless nicht.
"""

import re
from collections import Counter
from decimal import Decimal
from typing import NamedTuple

from . import lohn

ARBEIT, FAHRT, MATERIAL, WERKSTATT, GEMISCHT, UNKLAR = ARTEN = ("arbeit", "fahrt", "material", "werkstatt", "gemischt", "unklar")
ZAEHLT = {ARBEIT, FAHRT}
SUMMEN, VERSCHIEDEN = "die Summen der Rechnung sind nicht eindeutig", "Regeln und Claude ordnen die Positionen verschieden zu"
ERGIBT_NICHT, UNSICHER = "die Positionen ergeben nicht die Summe der Rechnung", "Claude ist bei den Positionen nicht sicher"
BEIDES, NICHT_BEGUENSTIGT = "Arbeit und Material in einer Position", "die Rechnung nennt etwas nicht begünstigt"
ANDERS_GENANNT, IM_PREIS = "die Rechnung nennt selbst einen anderen Lohnanteil", "im Preis steckt vielleicht mehr als Arbeit"
HOECHSTENS = 300  # mehr verschiedene Beträge hat keine Rechnung, die hier jemand prüfen könnte
CENT = Decimal("0.05")  # manche Rechnung rundet die Steuer auf zehn Cent

SPALTE = re.compile(r"\b(?:pos|position|(?:leistungs)?bezeichnung|beschreibung|leistung|menge|anz|anzahl|einheit|(?:e|g|einzel|gesamt)-?preis|betrag|summe)\b", re.I)
KEINE_POSITION = re.compile(r"übertrag|\bseite\s*\d+\s*(?:von|/)\s*\d+|^\W*(?:zwischen|netto|gesamt)?-?summe|(?:€|EUR)\s*(?:/|je\b|pro\b)|\bstundensatz", re.I)
EINHEIT = re.compile(r"(?<!\w)(?:[\d.,]+|[Il|])(?!\w)|\b(?:stk|stück|st|std|h|eur|psch)\b\.?|€", re.I)
MENGE = re.compile(rf"{lohn.BETRAG.pattern}\s*(?:stk|stück|st|std|stunden?|h|m|qm|m²|km)\b", re.I)
# Nur am Anfang der Bezeichnung: „Schiene für Montage“ ist Ware.
ZEIT = re.compile(
    r"(?:(?:fach|hilfs)?(?:arbeiter|arbeits|monteur|montage|gesellen|meister|helfer|techniker|handwerker|lohn)?-?(?:stunden?|zeit)|arbeits(?:kosten|lohn)|lohn(?:kosten)?|montagelohn)\b", re.I)
WEG = re.compile(r"(?:(?:an|ab)?(?:-?\s?(?:und|u\.|/)\s?(?:ab)?)?fahrt(?:s?zeit|s?kosten|s?pauschale)?|einsatzpauschale)\b", re.I)
KEHREN = re.compile(r"(?:kehrarbeit(?:en)?|grundgebühr)\b", re.I)
LEISTUNG = re.compile(r"(?:(?:de)?montage(?:kosten|arbeiten|pauschale)?|einbau|reparatur|wartung|installation|(?:glas|fenster|gebäude|treppenhaus|dachrinnen)?reinigung)\b", re.I)
# Nur diese Wörter dürfen neben der Arbeit oder Fahrt stehen; jedes andere kann eine Ware nennen, und die Regeln sind nicht mehr sicher.
NEUTRAL = re.compile(
    r"\d+|pauschale?|vor|ort|nach|aufwand|arbeit(?:en)?|für|folgende|wie|beschrieben|je|pro|und|u|an|ab|zuzüglich|zzgl|inkl|(?:an|ab)?fahrt(?:s?kosten|s?zeit|s?pauschale)?|fahrzeug|zone|km"
    r"|monteure?|gesellen?|meister|helfer|techniker|facharbeiter|angefangene|ein-?|zweiseitig|innen|außen|(?:liefer|leistungs)datum|erdgeschoss|obergeschoss", re.I)
WARE = re.compile(r"(?:(?:klein|verbrauchs|befestigungs)?material\w*|ersatzteile?)\b", re.I)
# Eines davon neben der Arbeit, und die Regeln sind nicht mehr sicher.
DANEBEN = re.compile(
    r"material|(?:ersatz|klein|einzel|neu)teil|zubehör|\bbetrieb|\bliefer(?!datum)|geliefert|miete|\bleih|werkstatt|gerät|planung|beratung|gutacht|\b(?:inkl|incl|einschl)\w*\b(?!\W*(?:an|ab)?fahrt)", re.I)
VERBUNDEN = re.compile(r",(?!\s*(?:für jede\w* (?:volle\w* und )?angefangene|\d+ ?mal\b))|(?:\bund\b|\bu\.|[+&])(?!\s*(?:(?:an|ab)?fahrt|angefangene|innen|außen))", re.I)
TEILE = r"(?:material|ersatzteil|kleinteil)"
MIT_MATERIAL = re.compile(
    rf"(?=.*{TEILE}).*(?:\b(?:inkl|incl|einschl|samt|nebst|mit|plus)\b|\b(?:inklusiv|inclusiv|einschließ|beinhalt|umfass|enth[aä]lt|inbegriffen|abgegolten|eingerechnet|einkalkuliert|einbezogen|berücksichtigt)|\bim \w*(?:preis|pauschale)\b)"
    rf"|\b(?:arbeit|lohn|montage)\w*-?\s*(?:pauschale?\s*)?(?:und|u\.|&|\+|/)\s*\w*{TEILE}", re.I)
# Nennt der Beleg Ware, aber keine Position, steckt sie vielleicht im Preis. Nur was unter FLOSKEL steht, nennt keine.
NENNT_WARE = re.compile(rf"{TEILE}|liefer", re.I)
TAG = r"(?:\d{1,2}\.\s?\d{1,2}\.(?:\s?\d{2,4})?|(?:\d{1,2}\.\s?)?(?:jan(?:uar)?|feb(?:ruar)?|märz?|apr(?:il)?|mai|juni?|juli?|aug(?:ust)?|sept?(?:ember)?|okt(?:ober)?|nov(?:ember)?|dez(?:ember)?)\b\.?(?:\s?\d{4})?|kw\s?\d{1,2}(?:/\d{2,4})?)"
# Hinter „Lieferung und Leistung“ darf nur ein Datum oder der Anfang eines Satzes zur Rechnung stehen, sonst folgt vielleicht die Ware.
DANACH = rf"(?=\s*:?\s*(?:erfolgten?\s+)?(?:(?:am|vom|im|bis)\s+)?{TAG}(?:\s*(?:-|–|bis|und)\s*{TAG})?\W*$|\s+(?:gelten|stellen wir)\b)"
FLOSKEL = re.compile(
    rf"\bliefer(?:ung(?:en)?)?-?\s*(?:und|u\.|&|/)\s*(?:leistung|zahlung|ausführung)\w*{DANACH}|\bleistung(?:en|s-?)?\s*(?:und|u\.|&|/)\s*lieferung(?:en)?{DANACH}"
    r"|\bliefer(?:anten)?-?(?:datum|schein|nummer|nr|anschrift|adresse|zeit|termin|bedingung|monat|tag)\w*|\b(?:bei|nach|ab|vor|zeitpunkt der) lieferung\b(?!\s+(?:de[rs]|eine[rs]|von)\b)|\bliefern gern|\bliefer(?:ungs)?-?\s*(?:und|u\.|&|/)\s*zahlungsbedingung\w*"
    r"|\bgelieferte\w* (?:ware|gegenst)\w*|\bfragen zur lieferung\b|\S+@\S+|\w*teile\W+0\d{2,}\W?\d{3}|\bersatzteile k[öo]nnen nur\b|\bmaterial bezeichnung\b", re.I)
KEINE_FLOSKEL = re.compile(r"montage|montier|einbau|eingebaut|\bneue|\bware:", re.I)
INKLUSIVE = re.compile(r"\b(?:(?:inkl|incl|einschl)\w*\.?|samt|nebst|mit|plus|und|u\.)$", re.I)
# Ein Satz darüber, was im Preis steckt. Nennt er mehr als HARMLOS, kann es eine Ware sein.
STECKT_DRIN = re.compile(
    r"\b(?:inkl|incl|einschl|samt\b|nebst\b|enth[aä]lt|inbegriffen|eingerechnet|einkalkuliert|einbezogen|berücksichtigt|abgegolten|beinhalt|umfass)|\b(?:im|in der) \w*(?:preis|pauschale)\b", re.I)
HARMLOS = re.compile(
    rf"{NEUTRAL.pattern}|{lohn.WORTE.pattern}|(?:inkl|incl|einschl|inbegriffen|eingerechnet|einkalkuliert|einbezogen|berücksichtigt|abgegolten|beinhalt|umfass)\w*|samt|nebst|alle[rn]?|bereits|schon|jeweils|werden|wurden?"
    r"|\w*(?:preise?n?|pauschalen?|stunden?|zeit(?:en)?)|arbeits\w+|lohn\w*|montage\w*|verstehen|sich|sie|ihre[rn]?"
    r"|im|in|ist|sind|de[rsmn]|die|das|es|eine[rn]?|von|unsere\w*|gesetzlich\w*|(?:rechnungs|gesamt|end)betrag|rechnung|leistung(?:en)?|enth[aä]lt\w*|mwst|mw|st|ust|umsatzsteuer|mehrwertsteuer|eur|gewährleistung|garantie|jahre?n?|gelten|agb|eigentumsvorbehalt|35a|a|estg|absetzbar", re.I)
MIT_STEUER = re.compile(rf"\b(?:inkl|incl|einschl|mit)\w*\.?\s*(?:der\s|ges\w*\.?\s)?(?:\d+(?:,\d+)?\s*%\s*)?{lohn.STEUER}", re.I)

# Nennt die Rechnung den Lohnanteil doch selbst, muss er zu den Positionen passen. Was nur nach Lohn klingt, kann auch eine Position sein.
GENANNT = re.compile(
    r"lohn(?:kosten)?-?anteil|arbeits-?(?:anteil|leistung)|montage-?anteil|anteil\w*\W+(?:\w+\W+)?(?:arbeit|lohn|montage)|haushaltsnah|absetzbar|dienstleistungs-?anteil|berücksichtigungsfähig|\b35\s?a\b|begünstigt|(?=.*\b(?:enthalten|darin|davon)).*(?:lohn|arbeits)", re.I)
NACH_LOHN = re.compile(r"lohn|personal-?kosten|arbeits-?(?:kosten|wert|aufwand)|handwerkerleistung", re.I)
VOLLE = re.compile(r"(?<![\d.,])(\d{1,3}(?:\.\d{3})+|\d{1,7})(?:[.,][-–—]{1,2}(?!\w)|\s*(?:€|EUR(?:O)?\b))|(?:€|\bEURO?\b)\s*(\d{1,3}(?:\.\d{3})+|\d{1,7})(?![.,]?\d)", re.I)
# Was im Gesetz steht, sagt nichts über diese Rechnung. Die 20 % gehören nur dazu, wenn der Satz vom Absetzen spricht.
ABSETZEN = re.compile(r"absetz|geltend|ermäßig|abzieh|abzug|erstatt|anrechn", re.I)
ZWANZIG = re.compile(r"\b20\s*(?:%|prozent)(?!\s*(?:der|des|vom|von der)\s+\w*(?:rechnung|gesamt|summe|betrag|gebühr|preis))", re.I)
GESETZ = re.compile(r"\b(?:höchstens|maximal|max\.?|bis zu)\s*(?:€|EUR)?\s*[\d.]+(?:,\d\d)?\s*(?:€|EUR\w*)?", re.I)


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


def volle(zeile):
    """Beträge ohne Nachkommastellen, erkennbar an der Währung: „119 €“."""
    return {Decimal((a or b).replace(".", "")) for a, b in VOLLE.findall(zeile)}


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


def neutral(text):
    return all(NEUTRAL.fullmatch(w) for w in re.findall(r"\w+", text))


def art_von(name, darunter, alles):
    """Die Art einer Position, wenn die Regeln sie sicher kennen, sonst None. darunter: ihre weiteren Zeilen, alles: der ganze Beleg."""
    text = " ".join([name, *darunter])
    if WARE.match(name):
        return None if re.search(r"arbeit|fahrt|lohn|montage|stunde", text, re.I) else MATERIAL
    if DANEBEN.search(text) or VERBUNDEN.search(name) or re.search("werkstatt", alles, re.I):
        return None
    if KEHREN.match(name):
        return ARBEIT if re.search(r"kehrarbeit|schornstein", alles, re.I) else None
    wort = WEG.match(name) or ZEIT.match(name) or LEISTUNG.match(name)
    return (FAHRT if WEG.match(name) else ARBEIT) if wort and neutral(" ".join([name[wort.end():], *map(name_von, darunter)])) else None


def gruppen(zeilen, nummeriert):
    """Die Zeilen je Position: nach den Nummern 1, 2, 3 davor oder je Zeile mit Betrag."""
    alle = []
    for zeile in zeilen:
        if re.match(rf"\W*0*{len(alle) + 1}\b(?![.,]\d)", zeile) if nummeriert else lohn.betraege(zeile):
            alle.append([])
        if alle:
            alle[-1].append(zeile)
    return alle


def spaltenkoepfe(zeilen):
    """Die Zeilen mit den Spaltennamen. Manche Texterkennung setzt jeden Namen in eine eigene kurze Zeile."""
    namen = [set() if lohn.betraege(z) else {w.lower() for w in SPALTE.findall(z)} for z in zeilen]
    kurz = [n if len(z.split()) <= 3 else set() for n, z in zip(namen, zeilen)]
    paare = {n for n, (a, b) in enumerate(zip(kurz, kurz[1:])) if a and b and len(a | b) > 1}
    return {n for n, w in enumerate(namen) if len(w) > 1} | paare | {n + 1 for n in paare}


def kopfende(zeilen):
    """Die Nummer der Zeile nach dem ersten Spaltenkopf, oder 0."""
    koepfe = spaltenkoepfe(zeilen)
    ende = min(koepfe, default=-1) + 1
    while ende in koepfe and len(zeilen[ende].split()) <= 3:
        ende += 1
    return ende


def geregelt(zeilen, summen):
    """Die Positionen mit ihrer Art, wenn sie zusammen genau die Summe ergeben und die Regeln jede sicher kennen, sonst ()."""
    anfang = kopfende(zeilen)
    enden = [n for n, z in enumerate(zeilen) if n >= anfang and summen & set(lohn.betraege(z))]
    for ende in enden[:5]:
        bereich = [z for z in zeilen[anfang:ende] if not KEINE_POSITION.search(z) and re.sub(r"\W", "", SPALTE.sub("", z))]
        for nummeriert in (True, False):
            teile = [(g, [b for z in g for b in lohn.betraege(z)]) for g in gruppen(bereich, nummeriert)]
            darueber = bereich[:len(bereich) - sum(len(g) for g, _ in teile)]
            if teile and all(b for _, b in teile) and sum(b[-1] for _, b in teile) in summen:
                namen = [name_von(g[0]) for g, _ in teile]
                fertig = tuple(Position(name, b[-1], art_von(name, g[1:], " ".join(zeilen))) for name, (g, b) in zip(namen, teile))
                # Der Betrag einer Zeile darunter, die selbst etwas nennt, gehört vielleicht dazu und nicht zur Arbeit.
                fremd = any(lohn.betraege(z) and not neutral(name_von(z)) for g, _ in teile for z in g[1:])
                return fertig if all(p.art for p in fertig) and not fremd and neutral(" ".join(map(name_von, darueber))) else ()
    return ()


def verlesen(a, b):
    a, b = str(a), str(b)
    return len(a) == len(b) and sum(x != y for x, y in zip(a, b)) == 1


def vollstaendig(teile, r, zeilen):
    """Steht jede Position so oft im Beleg und bleibt zwischen Spaltenkopf und Summe kein Betrag übrig, den keine Position erklärt?"""
    alle = Counter(b for z in zeilen for b in geld(z))
    summen = {r.netto, r.brutto}
    ende = max((n for n, z in enumerate(zeilen) if summen & set(geld(z))), default=0)
    erklaert = summen | {r.brutto - r.netto} | {p.betrag for p in teile}
    fremd = [p.betrag for p in teile if p.betrag not in alle]
    bereich = [z for z in zeilen[min(spaltenkoepfe(zeilen), default=0):ende] if not KEINE_POSITION.search(z) and not re.search(lohn.STEUER, z, re.I)]
    offen = [b for z in bereich if (b := {x for x in {*geld(MENGE.sub(" ", z)), *volle(z)} if x}) and not b & erklaert]
    # Ist ein Betrag verlesen, darf keine weitere Position folgen, deren Betrag niemand lesen kann.
    if fremd and any(re.match(rf"\W*0*{len(teile) + 1}\b(?![.,]\d)\W+(?:\S+\s+)*?[^\W\d]{{3}}", z) for z in bereich):
        return False
    return (all(mal <= alle[b] for b, mal in Counter(p.betrag for p in teile).items() if b in alle)
            and all(any(verlesen(b, f) for b in zeile for f in fremd) for zeile in offen))


def fortsetzung(zeile, danach):
    """Die Beträge der nächsten bis zu zwei Zeilen, wenn der Satz dort weitergeht, und ob er sicher weitergeht: Die Zeile darunter beginnt klein."""
    if zeile.endswith((".", "!")):
        return set(), False
    genannt = next((g for z in danach if (g := {*lohn.betraege(z), *volle(z)})), set())
    return genannt, bool(danach) and danach[0][:1].islower()


def passt_zum_genannten(ergebnis, r, zeilen):
    """Nennt eine Zeile den Lohnanteil mit Betrag, muss es der aus den Positionen sein, mit oder ohne Mehrwertsteuer. Ein Prozentsatz passt nie."""
    summen, nackt = {r.netto, r.brutto, r.brutto - r.netto}, lambda z: re.fullmatch(rf"(?:{lohn.GELD}\s*)+", z, re.I)
    teile = {p.betrag for p in ergebnis.teile}
    for davor, zeile, danach, weiter in zip(["", *zeilen], zeilen, [*zeilen[1:], ""], [*zeilen[2:], "", ""]):
        selbst = GENANNT.search(zeile)
        if not selbst and not NACH_LOHN.search(zeile):
            continue
        satz = " ".join([zeile] if zeile.endswith(".") else [zeile, danach])
        zeile = GESETZ.sub(" ", ZWANZIG.sub(" ", zeile) if ABSETZEN.search(satz) else zeile)
        genannt = {*lohn.betraege(zeile), *volle(zeile)}
        # Ein Steuersatz darf nur neben dem Wort Mehrwertsteuer oder dem Betrag einer Position stehen.
        if re.search(r"%|\d\s*prozent", lohn.SATZ.sub(" ", zeile), re.I) and (selbst or not genannt & teile):
            return False
        if not genannt and (zeile.endswith(":") or nackt(danach)):
            genannt = {*lohn.betraege(danach), *volle(danach)}
        if not genannt and len(zeile.split()) <= 4 and nackt(davor):
            genannt = {*lohn.betraege(davor)} - summen
        passend = {ergebnis.wert, ergebnis.netto} | (set() if selbst else teile)
        if not genannt:
            genannt, sicher = fortsetzung(zeile, [z for z in (danach, weiter) if z])
            if not sicher and genannt & (passend | teile | summen):
                continue
        if genannt and not (genannt - summen or genannt) & passend:
            return False
    return True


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
        if verlesen(p.betrag, p.betrag + fehlt) and [q.betrag for q in teile].count(p.betrag) == 1:
            return teile[:n] + (p._replace(betrag=p.betrag + fehlt),) + teile[n + 1:]
    return None


def nichts_weiter(teile, zeilen):
    """Nennt keine Zeile bei den Positionen noch etwas anderes, auch keine mit ihrem Betrag? Kehrarbeiten brauchen mehrere Zeilen."""
    summe = lambda z: any(m.search(z) for m in (KEINE_POSITION, lohn.NETTOSUMME, lohn.BRUTTOSUMME, MIT_STEUER)) or re.search(lohn.STEUER, z, re.I)  # noqa: E731
    kennt = lambda z: neutral(name_von(SPALTE.sub(" ", z))) or geld(z) and art_von(re.sub(r"^\W*\d+\s+", "", name_von(z)), (), "")  # noqa: E731
    orte = [n for n, z in enumerate(zeilen) if {p.betrag for p in teile} & set(geld(z))]
    dabei = zeilen[max(orte[0] - 1, 0):orte[-1] + 2] if orte else []
    return all(KEHREN.match(p.name) for p in teile) or all(summe(z) or kennt(z) for z in dabei)


def mit_material(zeilen):
    """Sagt ein Satz, auch über zwei Zeilen, dass Material in der Arbeit oder im Preis steckt?"""
    zeilen = [MIT_STEUER.sub(" ", z) for z in zeilen]
    paare = [f"{name_von(a)} {b}" if geld(a) else f"{a} {b}" for a, b in zip(zeilen, zeilen[1:]) if not geld(b) and (not geld(a) or INKLUSIVE.search(name_von(a)))]
    return any(MIT_MATERIAL.search(z) for z in zeilen + paare)


def zweifel(zeilen, summen):
    """Nennt ein Satz, auch über zwei Zeilen, etwas Unbekanntes, das im Preis steckt, oder eine Zeile bei den Positionen Material ohne Betrag?"""
    koepfe, anfang = spaltenkoepfe(zeilen), kopfende(zeilen)
    saetze = [MIT_STEUER.sub(" ", z) for n, z in enumerate(zeilen) if n not in koepfe]
    ende = max((n for n, z in enumerate(zeilen) if summen & set(geld(z))), default=0)
    if any(re.search(TEILE, z, re.I) and not geld(z) for n, z in enumerate(zeilen[:ende]) if n >= anfang and n not in koepfe):
        return True
    paare = [f"{a} {b}" for a, b in zip(saetze, saetze[1:]) if STECKT_DRIN.search(a) and not re.search(r"(?<!st)\.$", a, re.I) and not geld(b)]
    return any(STECKT_DRIN.search(z) and not all(HARMLOS.fullmatch(w) for w in re.findall(r"\w+", lohn.BETRAG.sub(" ", z))) for z in saetze + paare)


def ware_in_pauschale(teile, zeilen):
    """Nennt der Beleg Ware, aber keine Position? Steht die Arbeit nach Stunden da, zählt nur Material, keine Lieferung."""
    nach_zeit = lambda p: ZEIT.match(p.name) and re.search("stunde|zeit", p.name, re.I) and "pauschal" not in p.name.lower()  # noqa: E731
    ware = re.compile(TEILE, re.I) if all(nach_zeit(p) or WEG.match(p.name) or KEHREN.match(p.name) for p in teile) else NENNT_WARE
    return all(p.art in ZAEHLT for p in teile) and any(ware.search(z if KEINE_FLOSKEL.search(z) else FLOSKEL.sub(" ", z)) for z in zeilen)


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
        bekannt.append(art_von(p.name, (), " ".join(zeilen)))
        if p.art == UNKLAR and bekannt[n]:
            teile = teile[:n] + (p._replace(art=bekannt[n]),) + teile[n + 1:]
    r = rechnung(zeilen)
    if r is None:
        return Ergebnis(grund=SUMMEN if any(p.art in ZAEHLT for p in teile) else None)
    alle, summen = {b for z in zeilen for b in geld(z)}, (r.netto, r.brutto)
    # Geht die Liste auf und kennen die Regeln jede Bezeichnung ebenso, kommt es auf Claudes Zweifel nicht an.
    offen = zweifel(zeilen, set(summen))
    einig = sicher
    sicher = sicher or not offen and [p.art for p in teile] == bekannt and nichts_weiter(teile, zeilen)
    regel = geregelt(zeilen, set(summen))
    claude = next(((t, s) for s in summen if (t := berichtigt(teile, s, alle))), None) if teile else None
    claude = claude if claude and vollstaendig(claude[0], r, zeilen) else None
    ergebnis = aus_regeln = werte_aus(regel, sum(p.betrag for p in regel), r) if regel else Ergebnis()
    aus_claude = werte_aus(*claude, r) if claude else Ergebnis()
    if aus_regeln.wert:
        # Geht Claudes Liste nicht auf, zählt nur, ob es eine gezählte Position anders einordnet.
        gezaehlt, anders = ({p.betrag for p in liste if (p.art in ZAEHLT) == ja and p.art != UNKLAR} for liste, ja in ((regel, True), (teile, False)))
        if aus_claude.wert != aus_regeln.wert if claude else gezaehlt & anders:
            ergebnis = Ergebnis(grund=VERSCHIEDEN)
    elif claude:
        ergebnis = aus_claude if sicher or not aus_claude.wert else Ergebnis(grund=UNSICHER)
    elif not regel and any(p.art in ZAEHLT for p in teile):
        ergebnis = Ergebnis(grund=ERGIBT_NICHT)
    if ergebnis.wert and offen and not (einig and aus_claude.wert):
        ergebnis = Ergebnis(grund=IM_PREIS)
    if ergebnis.wert and ware_in_pauschale(ergebnis.teile, zeilen):
        ergebnis = Ergebnis(grund=IM_PREIS)
    if (ergebnis.wert or ergebnis.grund) and mit_material(zeilen):
        return Ergebnis(grund=BEIDES)
    if ergebnis.wert and not passt_zum_genannten(ergebnis, r, zeilen):
        return Ergebnis(grund=ANDERS_GENANNT)
    return Ergebnis(grund=NICHT_BEGUENSTIGT) if ergebnis.wert and any(lohn.NICHT_BEGUENSTIGT.search(z) for z in zeilen) else ergebnis
