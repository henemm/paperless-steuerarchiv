"""Ordnet Belegen die passenden Zahlungen zu, nur nach Regeln, und zählt aus, wie oft das gelingt. Aufgerufen von abgleich.sh.

Liest Belege als JSON von der Standardeingabe und Umsätze aus der Ablage der Bankverbindung und trägt nichts ein. Gibt nur Zahlen aus,
mit „plan“ als zweiter Angabe stattdessen als JSON, was bei den sicheren Zahlungen am Beleg stehen soll (zahlungen.py trägt es ein).
Stufe 1, sicher: Betrag gleich, Rechnungs- oder Kundennummer im Verwendungszweck.
Stufe 2, sicher: Betrag gleich, Name passt, höchstens 60 Tage nach dem Belegdatum, und beides nur einmal.
Stufe 3, unklar: ein Vorschlag mit Grund. Stufe 0: keine passende Zahlung.
"""

import json
import re
import sqlite3
import sys
import unicodedata
from collections import Counter, defaultdict
from contextlib import closing
from datetime import date
from decimal import Decimal
from functools import lru_cache
from itertools import combinations
from typing import NamedTuple

FRIST = 60
RECHNUNGEN = ("Rechnung", "Bescheid")
HANDWERK = "Handwerker und Haushaltshilfe"
GELD = re.compile(r"(?<![\d.,])([-–−]\s?)?(\d{1,3}(?:\.\d{3})+|\d+),(\d{2})(?![\d,]|\.\d|\s*%)")
DATUM = re.compile(r"\b\d{1,2}\.\s?\d{1,2}\.\s?\d{2,4}\b|\b\d{4}-\d{2}-\d{2}\b")
WERT = r"(?:\s*(?:nummer|nr|no)\b)?[\s.:#]{0,6}((?:[A-Z]{1,6}[-/. ]?)?\d+(?:[-/.]?[A-Z]{0,3}\d+| [A-Z]{0,3}\d{2,})*)"
POSTLEITZAHL = re.compile(r"\b\d{5}(?:[^\S\n]+|\s?\n(?=[^\n:,]+(?:\n|$)))(?=[A-ZÄÖÜ](?:[A-Za-zÄÖÜäöüß]{2}|[a-zäöüß]{0,3}\. ?[A-ZÄÖÜ]))")
RECHNUNG = re.compile(r"(?:rechnungs?|beleg|invoice)[- ]?(?:nummer|nr|no|number)\b" + WERT, re.I)
KUNDE = re.compile(r"(?:(?:kunden|vertrags?|versicherungs(?:schein)?|mitglieds?|beitrags|steuer|objekt|policen)[- ]?(?:nummer|nr|konto)"
                   r"|kassenzeichen|aktenzeichen|buchungszeichen|gesch[äa]ftszeichen|vertragskonto)\b" + WERT, re.I)
SKONTO = re.compile(r"(\d(?:[.,]\d{1,2})?)\s*%\s*skonto|skonto\D{0,20}(\d(?:[.,]\d{1,2})?)\s*%", re.I)
ERSTATTUNG = re.compile(r"erstatt|gutschrift(?!\s+auf)|credit note|guthaben|r[üu]ckzahlung|auszahlung", re.I)
# Mit so einem Zusatz ist die Zahlung nur ein Teil des Ganzen, auch wenn Nummer und Betrag stimmen.
ROEMISCH = r"(?:I{1,3}|IV|VI{0,3}|IX|X)"
TEIL = re.compile(rf"\bteil\s?(?:\d{{1,2}}(?:v\d{{1,2}})?|{ROEMISCH}|[A-H]|eins|zwei|drei|vier)\b|\b(?:\d{{1,2}}|{ROEMISCH})\.\s?teil\b|\b\d{{1,2}} von \d{{1,2}}\b"
                  r"|\b(?:teil[ -]?(?:zahl\w*|rechnung|betr\w*|summe|zlg)|h(?:ä|ae?)lfte|anz(?:ahlung|ahlg|lg)?|abschl(?:ag\w*)?|a[ ./-]?[ck]onto|storn\w*|rest(?:[ -]?(?:zahl\w*|betr\w*|summe|zlg))?)\b"
                  r"|\b(?:monats|jahres|quartals|teil|erst|schluss|rest)?rate(?:n(?:z\w*)?)?\s?\d{0,2}\b", re.I)
ANHANG = rf"(?:\s?\((?:\d{{1,2}}(?:/\d{{1,2}})?|[A-Z]{{1,3}})\)|-(?:[A-Z]{{2}}|(?-i:[A-Z]{{1,3}}))(?![A-ZÄÖÜß0-9.])|\s(?-i:{ROEMISCH})(?![A-Z0-9.]))"
# Die Zahlungsart: was der Umsatz selbst nennt, in dieser Reihenfolge, und was im Text des Belegs für oder gegen eine Überweisung spricht.
ARTEN = (("Onlinedienst", re.compile(r"paypal|klarna", re.I)), ("Karte", re.compile(r"\b(?:visa|mastercard|girocard|maestro|debitkarte|kreditkarte|kartenzahlung)\b", re.I)),
         ("Lastschrift", re.compile(r"lastschrift", re.I)))
BITTE = re.compile(r"überweis|zahlbar|begleich", re.I)
SATZ = r"(?:[^.!?]|(?<=\d)\.)"  # ein Zeichen im selben Satz, auch der Punkt in „20.03.“
ANDERS = re.compile(r"lastschrift|abbuch|abgebucht|einzug|eingezogen|einzieh|mandat|paypal|klarna|(?:kredit|ec-?|debit)[- ]?karte|kartenzahlung|girocard|(?<!nicht )(?<!nicht in )\bbar\b|barzahlung"
                    r"|visa\b|mastercard|american express|direct debit|\bpay\b|(?:apple|google|amazon|giro)pay|sofortüberweisung|\b(?:mit|per) ec\b"
                    rf"|\b(?:buch|zieh)(?:en?|t)\b{SATZ}{{0,120}}\bein\b|\b(?:buch|zieh)(?:en?|t)\b(?!{SATZ}{{0,60}}(?:skonto|%)){SATZ}{{0,120}}\bab\b"
                    rf"|\bhol(?:en?|t)\b{SATZ}{{0,60}}\b(?:betrag|konto)\b{SATZ}{{0,60}}\bab\b|\bkonto\b{SATZ}{{0,60}}(?:belast|abgezogen)|(?:belast|abgezogen){SATZ}{{0,60}}\bkonto\b"
                    rf"|verrechn{SATZ}{{0,60}}\b(?:mit|von) (?:ihrem|dem) guthaben|\b(?:mit|von) (?:ihrem|dem) guthaben{SATZ}{{0,60}}verrechn"
                    # Verneint ist die Überweisung nur, wenn das „nicht“ direkt bei ihr steht.
                    r"|\bnichts?\s+(?:(?:mehr|zu|selbst|extra)\s+){0,2}überweis|\bkeine?n?(?: (?:weitere|gesonderte|separate|betrag|geld))?\s+überweis"
                    r"|überweis\w*\s+(?:(?:sie|ist|wird|bitte|daher|also|den|diesen|betrag|rechnungsbetrag)\s+){0,5}nichts?\b"
                    rf"|\b(?:bereits|schon|vor ort)\b{SATZ}{{0,40}}\b(?:be|ge)?(?:zahlt|glichen)\b|(?:dankend|betrag) erhalten", re.I)
RUECKGABE = re.compile(r"r(?:ü|ue?)ck(?:lastschrift|gabe|überweisung|ueberweisung|buchung|belastung|zahlung)|retour|\breject|\breturn|zur(?:ü|ue?)ck|konto erloschen", re.I)
DARLEHEN = re.compile(r"darlehe?n|tilgung", re.I)
# Rechtsformen und Wörter, die in vielen Namen stehen, unterscheiden niemanden.
ALLERWELT = set("gmbh mbh ag kg kgaa ohg ug gbr eg ev se co inh und and der die das den dem des fur von vom zu zum zur im in am an bei mit dr med dent prof "
                "dipl ing herr frau firma deutschland germany deutsche deutscher europe international service services gruppe group".split())


class Beleg(NamedTuple):
    nummer: int
    tag: date | None
    betrag: int | None  # in Cent
    absender: str | None
    art: str | None
    fach: str | None
    text: str
    gelesen: date | None = None  # Tag des Einlesens


class Umsatz(NamedTuple):
    nummer: int
    buchung: date
    wert: date
    betrag: int  # in Cent, immer positiv
    eingang: bool
    name: str
    zweck: str


class Treffer(NamedTuple):
    stufe: int
    grund: str = ""
    zahlungen: tuple = ()


@lru_cache(maxsize=None)
def woerter(text):
    """Ohne Akzente, Groß- und Kleinschreibung: „Müßig“ und „MUESSIG“ sind dasselbe Wort, „Bauer“ und „Baur“ nicht."""
    text = unicodedata.normalize("NFC", text).casefold().translate({ord("ä"): "ae", ord("ö"): "oe", ord("ü"): "ue"})
    return tuple(re.findall(r"[a-z0-9]+", "".join(z for z in unicodedata.normalize("NFKD", text) if not unicodedata.combining(z))))


@lru_cache(maxsize=None)
def rufname(absender):
    return tuple(dict.fromkeys(w for w in re.sub(r"\be v\b", "", " ".join(woerter(absender or ""))).split() if w not in ALLERWELT))


@lru_cache(maxsize=None)
def nennt(absender, zahlung):
    """Alle unterscheidenden Wörter stehen in der Zahlung, auch zusammengeschrieben. Ein einzelnes Wort muss der ganze Name sein,
    „Muster GmbH“ ist nicht „Frau Muster“, und eine Initiale zählt nur im Namen, nicht im Zweck."""
    name, ziel = rufname(absender), woerter(f"{zahlung.name} {zahlung.zweck}")
    if len(name) < 2:
        zusatz = [set(woerter(n or "")) - set(name) for n in (absender, zahlung.name)]
        return bool(name) and name == rufname(zahlung.name) and (not all(zusatz) or bool(zusatz[0] & zusatz[1]))
    if {w for w in name if len(w) == 1} - set(woerter(zahlung.name)):
        return False
    return set(name) <= set(ziel) or "".join(name) in {*ziel, *map("".join, zip(ziel, ziel[1:]))}


@lru_cache(maxsize=None)
def nummern(text, muster):
    """Die Nummern hinter einer Bezeichnung, zerlegt in Buchstaben und Ziffern."""
    funde = {tuple(re.findall(r"[A-Z]+|\d+", n.upper())) for n in muster.findall(DATUM.sub(" | ", text))}
    return tuple(n for n in funde if len("".join(n)) >= 5 and sum(z.isdigit() for z in "".join(n)) >= 4)


@lru_cache(maxsize=None)
def genau(nummer):
    """Trennzeichen dürfen nur an den Nahtstellen abweichen, und danach darf nichts mehr zur Nummer gehören."""
    return re.compile(r"(?<![A-Z0-9])(?<!\d[-/.])(?<!\b\d )" + r"[\s./-]*".join(nummer)
                      + r"(?![-/.]?\d| \d{1,2}(?![\d.])|\s?[-/._+]\s?\d|\s?[-/._+]?\s?[A-Z]\d*(?![A-ZÄÖÜß0-9.]))", re.I)


@lru_cache(maxsize=None)
def aehnlich(nummer):
    """Jede Nummer derselben Form, auch mit anderem oder ohne Kürzel und mit einer Stelle mehr oder weniger am Ende, auch wenn eine weitere Zahl daran hängt."""
    *vorn, letzte = nummer[nummer[0].isalpha():]
    teile = [re.sub(r"\d", r"\\d", t) for t in vorn] + [rf"\d{{{max(1, len(letzte) - 1)},{len(letzte) + 1}}}"]
    return re.compile(r"(?<!\d)" + r"[\s./-]*".join(teile) + r"(?!\d)", re.I)


def traegt(zahlung, gesucht):
    zweck = DATUM.sub(" | ", zahlung.zweck)
    return any(genau(n).search(zweck) for n in gesucht)


def widerspricht(beleg, zahlung):
    """Die Zahlung nennt eine andere Rechnungs- oder Kundennummer derselben Form oder zur richtigen einen Zusatz wie „Teil 2“.
    Die eigene Kundennummer entkräftet keine fremde Rechnungsnummer."""
    rechnung, kunde, rest = nummern(beleg.text, RECHNUNG), nummern(beleg.text, KUNDE), DATUM.sub(" | ", zahlung.zweck)
    if TEIL.search(rest) or any(re.search(genau(n).pattern + ANHANG, rest, re.I) for n in rechnung + kunde):
        return True
    for n in rechnung + kunde:
        rest = genau(n).sub(" | ", rest)
    fremd = () if traegt(zahlung, rechnung) else rechnung if traegt(zahlung, kunde) else rechnung + kunde
    return any(aehnlich(n).search(rest) for n in fremd)


def zwischen(beleg, zahlung, von, bis):
    return beleg.tag is not None and von <= (zahlung.buchung - beleg.tag).days <= bis


def erlaubt(beleg, zahlung):
    """Ein Eingang passt nur zu einer Erstattung. Die Rückzahlung eines Darlehens ist keine."""
    return not zahlung.eingang or bool(ERSTATTUNG.search(beleg.text)) and not DARLEHEN.search(zahlung.zweck)


def kam_zurueck(beleg, zahlung, gleich_hohe):
    """Danach kam derselbe Betrag wieder herein, mit der Nummer, vom selben Gegenüber oder als Rückgabe der Bank."""
    return any(
        z.eingang and 0 <= (z.buchung - zahlung.buchung).days <= 400
        and (traegt(z, nummern(beleg.text, RECHNUNG) + nummern(beleg.text, KUNDE)) or nennt(beleg.absender, z) or rufname(z.name) == rufname(zahlung.name) != () or RUECKGABE.search(z.zweck))
        for z in gleich_hohe)


def zweifel(beleg, zahlung, gleich_hohe):
    """Was gegen eine sonst passende Zahlung spricht, oder nichts. Ein Eingang kann die Erstattung sein oder nur Geld, das zu einer bezahlten Rechnung zurückkam."""
    return ("Eingang" if zahlung.eingang else "andere Nummer" if widerspricht(beleg, zahlung)
            else "Geld kam zurück" if kam_zurueck(beleg, zahlung, gleich_hohe) else None)


def einmalig(beleg, gleiche, passt):
    """Zahlungen in der Frist. Kommt dieselbe kurz davor oder danach noch einmal vor, ist es wohl ein Dauerauftrag und keine ist sicher.
    Ein Beleg ohne Datum bekommt alle und keine sicher, denn er kann einem anderen die Zahlung streitig machen."""
    passende = [z for z in gleiche if passt(z)]
    return [z for z in passende if beleg.tag is None or zwischen(beleg, z, 0, FRIST)], sum(zwischen(beleg, z, -45, FRIST + 45) for z in passende) == 1


def eigene(beleg, muster):
    """Hinter einem leeren Feld steht oft die Anschrift, und eine Postleitzahl ist keine Nummer."""
    return nummern(POSTLEITZAHL.sub(" | ", beleg.text), muster)


def per_nummer(beleg, gleiche):
    rechnung, kunde = eigene(beleg, RECHNUNG), eigene(beleg, KUNDE)
    treffer = [z for z in gleiche if traegt(z, rechnung) and (beleg.tag is None or zwischen(beleg, z, -31, 400))]
    return (treffer, len(treffer) == 1) if treffer else einmalig(beleg, gleiche, lambda z: traegt(z, kunde))


def eindeutige(vorschlaege):
    """Aus Beleg → (Zahlungen, einmalig) nur die, bei denen auch kein zweiter Beleg dieselbe Zahlung will."""
    gewollt = Counter(z.nummer for zahlungen, _ in vorschlaege.values() for z in zahlungen)
    return {n: zahlungen[0] for n, (zahlungen, einmal) in vorschlaege.items() if einmal and len(zahlungen) == 1 and gewollt[zahlungen[0].nummer] == 1}


def skonto(beleg, zahlungen):
    saetze = {Decimal((a or b).replace(",", ".")) for a, b in SKONTO.findall(beleg.text)}
    return [z for z in zahlungen if any(0 < s and abs(beleg.betrag * (100 - s) / 100 - z.betrag) <= 1 for s in saetze)]


def raten(beleg, zahlungen):
    """Mehrere gleiche Zahlungen innerhalb eines Jahres oder zwei bis drei verschiedene in der Frist, die genau den Betrag ergeben."""
    gleiche = defaultdict(list)
    for z in zahlungen:
        gleiche[z.betrag].append(z)
    for betrag, reihe in gleiche.items():
        anzahl, rest = divmod(beleg.betrag, betrag) if betrag else (0, 0)
        if not rest and 2 <= anzahl <= min(12, len(reihe)):
            return reihe[:anzahl]
    nahe = [z for z in zahlungen if zwischen(beleg, z, 0, FRIST)]
    moeglich = [k for n in (2, 3) for k in combinations(nahe, n) if sum(z.betrag for z in k) == beleg.betrag] if len(nahe) <= 12 else []
    return list(moeglich[0]) if moeglich else []


def sammel(beleg, zahlungen, offene):
    """Eine Zahlung für den Beleg und einen weiteren Betrag darauf, oder für zwei bis drei Belege desselben Absenders."""
    weitere = {cent(a, b) for minus, a, b in GELD.findall(beleg.text) if not minus}
    andere = [b for b in offene if b.nummer != beleg.nummer and rufname(b.absender) == rufname(beleg.absender)]
    for z in zahlungen:
        nahe = [b.betrag for b in andere if zwischen(b, z, 0, FRIST)][:12]
        if z.betrag - beleg.betrag in weitere | {sum(k) for n in (1, 2) for k in combinations(nahe, n)} - {0}:
            return [z]
    return []


def vorschlag(beleg, gleiche, gleich_hohe, frei, offene):
    """Stufe 3: der beste Hinweis für einen Beleg ohne sichere Zahlung."""
    nach_nummer = per_nummer(beleg, gleiche)
    genau, einmal = nach_nummer if nach_nummer[0] else einmalig(beleg, gleiche, lambda z: nennt(beleg.absender, z))
    if genau:
        grund = ("ohne Belegdatum" if beleg.tag is None else zweifel(beleg, genau[0], gleich_hohe) or ("mehrere Treffer" if len(genau) > 1 else "wiederkehrender Betrag" if not einmal
                 else "zwei Belege für eine Zahlung"))
        return Treffer(3, grund, tuple(genau))
    namentlich = [z for z in frei if not z.eingang and zwischen(beleg, z, 0, 400) and nennt(beleg.absender, z)]
    nahe = [z for z in namentlich if zwischen(beleg, z, 0, FRIST)]
    ohne = [z for z in gleiche if z in frei and zwischen(beleg, z, 0, FRIST)]
    for grund, zahlungen in (("Skonto", skonto(beleg, nahe)), ("mehrere Zahlungen", raten(beleg, namentlich)),
                             ("Sammelzahlung", sammel(beleg, nahe, offene)), ("ohne Name", ohne)):
        if zahlungen:
            return Treffer(3, grund, tuple(zahlungen))
    return Treffer(0)


def ordne(belege, umsaetze):
    je_betrag = defaultdict(list)
    for z in umsaetze:
        je_betrag[z.betrag].append(z)
    mit = {b.nummer: b for b in belege if b.betrag}
    gleiche = {n: [z for z in je_betrag[b.betrag] if erlaubt(b, z)] for n, b in mit.items()}
    sicher = {n: Treffer(1, "Rechnungsnummer" if traegt(z, eigene(mit[n], RECHNUNG)) else "Kundennummer", (z,)) for n, z in eindeutige({n: per_nummer(b, gleiche[n]) for n, b in mit.items()}).items()
              if not zweifel(mit[n], z, je_betrag[z.betrag])}
    namen = {n: einmalig(b, gleiche[n], lambda z, b=b: nennt(b.absender, z)) for n, b in mit.items() if n not in sicher}
    vergeben = {t.zahlungen[0].nummer for t in sicher.values()}
    sicher |= {n: Treffer(2, "Name", (z,)) for n, z in eindeutige(namen).items() if z.nummer not in vergeben and not zweifel(mit[n], z, je_betrag[z.betrag])}
    vergeben = {t.zahlungen[0].nummer for t in sicher.values()}
    frei = {z: None for z in umsaetze if z.nummer not in vergeben}
    offene = [b for n, b in mit.items() if n not in sicher]
    return {b.nummer: sicher.get(b.nummer) or (vorschlag(b, gleiche[b.nummer], je_betrag[b.betrag], frei, offene) if b.betrag else Treffer(0)) for b in belege}


def nulllinie(belege, umsaetze):
    """Zum Vergleich: nur Betrag samt Richtung und Frist, entschieden bei genau einer Zahlung."""
    passend = {b.nummer: [z for z in umsaetze if z.betrag == b.betrag and erlaubt(b, z) and zwischen(b, z, 0, FRIST)] for b in belege if b.betrag}
    return {n: zahlungen[0] for n, zahlungen in passend.items() if len(zahlungen) == 1}


def cent(ganze, rest):
    return int(ganze.replace(".", "") + rest)


def ist_auszug(beleg):
    """Früher als Nachweis abgelegte Umsatzlisten einer Bank: fast nur Abgänge. Auch Abrechnungen mit Abschlägen sehen so aus, sie sind aber als Rechnung eingeordnet."""
    minus = [bool(vorn) for vorn, _, _ in GELD.findall(beleg.text)]
    return beleg.art not in RECHNUNGEN and sum(minus) >= 5 and sum(minus) >= 0.6 * len(minus)


def weiterlaufende(auszuege, umsaetze):
    """Empfänger der Umsätze, die in einem abgelegten Kontoumsatz häufig stehen. Dessen Absender hilft nicht, er ist oft die Bank."""
    namen, gefunden = {rufname(z.name) for z in umsaetze if not z.eingang}, set()
    for b in auszuege:
        worte, abgaenge = Counter(woerter(b.text)), sum(bool(minus) for minus, _, _ in GELD.findall(b.text))
        gefunden |= {n for n in namen if len("".join(n)) >= 5 and all(worte[w] >= max(2, 0.3 * abgaenge) for w in n)}
    return gefunden


def lies_belege(quelle):
    for b in json.load(quelle):
        euro = re.fullmatch(r"(?:EUR)?(\d+)\.(\d{2})", b["betrag"] or "")
        yield Beleg(b["nummer"], b["tag"] and date.fromisoformat(b["tag"]), euro and cent(*euro.groups()), b["absender"], b["art"], b["fach"], b["text"] or "", date.fromisoformat(b["gelesen"]))


def lies_umsaetze(pfad):
    with closing(sqlite3.connect(f"file:{pfad}?mode=ro", uri=True)) as db:
        for nummer, tag, betrag, richtung, roh in db.execute("SELECT id, tag, betrag, richtung, roh FROM umsaetze WHERE waehrung = 'EUR'"):
            roh, eingang = json.loads(roh), richtung == "CRDT"
            yield Umsatz(nummer, date.fromisoformat(tag), date.fromisoformat(roh.get("value_date") or tag), int(abs(Decimal(betrag)) * 100), eingang,
                         (roh.get("debtor" if eingang else "creditor") or {}).get("name") or "", " ".join(roh.get("remittance_information") or []))


def gezaehlte(belege, umsaetze):
    """Rechnungen und Bescheide, davon die vor dem ältesten Umsatz, und die Treffer der übrigen mit Betrag."""
    rechnungen = [b for b in belege if b.art in RECHNUNGEN]
    beginn = min((z.buchung for z in umsaetze), default=date.max)
    frueher = [b for b in rechnungen if b.betrag and b.tag and b.tag < beginn]
    # Auch ein früherer Beleg kann die Zahlung wollen, deshalb ordnet der Abgleich alle und zählt danach.
    alle = ordne(rechnungen, umsaetze)
    return rechnungen, frueher, {b: alle[b.nummer] for b in rechnungen if b.betrag and b not in frueher}


def zahlungsart(beleg, zahlung):
    """Was Umsatz oder Beleg selbst sagen. Überweisung und Lastschrift sehen im Umsatz gleich aus, deshalb muss der Beleg um die Zahlung bitten."""
    for art, muster in ARTEN:
        if muster.search(f"{zahlung.name} {zahlung.zweck}"):
            return art
    text = unicodedata.normalize("NFC", beleg.text)
    return "Überweisung" if BITTE.search(text) and not ANDERS.search(text) else None


def plan(belege, umsaetze):
    """Je Beleg mit sicherer Zahlung, was eingetragen werden soll. Ohne Rechnungsnummer wartet es, bis auch die Umsätze da sind, an denen
    eine wiederkehrende Zahlung auffiele. Ohne Belegdatum muss die Zahlung zum Tag des Einlesens passen, sonst fiele eine alte nicht auf. Fallen Buchung und Wertstellung in zwei Jahre, stehen beide Tage da, denn das entscheidet ein Mensch."""
    neuester = max((z.buchung for z in umsaetze), default=date.min)
    sicher = [(b, t, t.zahlungen[0]) for b, t in gezaehlte(belege, umsaetze)[2].items() if t.stufe in (1, 2)]
    sicher = [(b, t, z) for b, t, z in sicher if b.tag or b.gelesen and zwischen(b._replace(tag=b.gelesen), z, -31, 400)]
    return [{"beleg": b.nummer, "tag": z.buchung.isoformat(), "wertstellung": z.wert.isoformat() if z.wert.year != z.buchung.year else None,
             "art": zahlungsart(b, z), "stufe": t.stufe, "grund": t.grund,
             "warten": t.grund != "Rechnungsnummer" and (neuester - b.tag).days < FRIST + 45} for b, t, z in sicher]


def zeige(belege, umsaetze):
    auszuege = [b for b in belege if ist_auszug(b)]
    andere = [b for b in belege if b not in auszuege]
    rechnungen, frueher, je_beleg = gezaehlte(andere, umsaetze)
    zaehlt, treffer = list(je_beleg), {b.nummer: t for b, t in je_beleg.items()}
    null = nulllinie(zaehlt, umsaetze)

    print(f"{'':36}{'Belege':>10}{'Stufe 1':>10}{'Stufe 2':>10}{'unklar':>10}{'keine':>10}{'Nulllinie':>11}")
    for name, gruppe in (("Rechnungen und Bescheide", zaehlt), (f"davon {HANDWERK}", [b for b in zaehlt if b.fach == HANDWERK]),
                         ("davon ohne Belegdatum", [b for b in zaehlt if not b.tag])):
        stufen = Counter(treffer[b.nummer].stufe for b in gruppe)
        print(f"{name:36}{len(gruppe):10}{stufen[1]:10}{stufen[2]:10}{stufen[3]:10}{stufen[0]:10}{sum(b.nummer in null for b in gruppe):11}")
    print("\nUnklar, nach Grund")
    zahlen(Counter(t.grund for t in treffer.values() if t.stufe == 3))

    print("\nNicht mitgezählt")
    zahlen({"abgelegte Kontoumsätze": len(auszuege), "vor dem ältesten Umsatz": len(frueher), "ohne Betrag in Euro": sum(not b.betrag for b in rechnungen),
            "andere Unterlagen mit Betrag": sum(bool(b.betrag) for b in andere if b not in rechnungen)})
    print("\nAbgelegte Kontoumsätze, nach Fach")
    zahlen(Counter(b.fach or "ohne Fach" for b in auszuege))

    print("\nUmsätze")
    sicher = {z.nummer for t in treffer.values() if t.stufe in (1, 2) for z in t.zahlungen}
    wechsel = [z for z in umsaetze if z.buchung.year != z.wert.year]
    zahlen({"Zahlungen über den Jahreswechsel (Buchung und Wertstellung)": len(wechsel), "davon einem Beleg zugeordnet": sum(z.nummer in sicher for z in wechsel),
            "Umsätze vom 22.12. bis 10.01.": sum((z.buchung.month, z.buchung.day) >= (12, 22) or (z.buchung.month, z.buchung.day) <= (1, 10) for z in umsaetze),
            "Eingänge aus Darlehen, keine Einnahme": sum(z.eingang and bool(DARLEHEN.search(z.zweck)) for z in umsaetze),
            "Empfänger aus Kontoumsätzen, die weiterlaufen": len(weiterlaufende(auszuege, umsaetze))})


def zahlen(werte):
    for name, anzahl in werte.items():
        print(f"  {name:62}{anzahl:6}")


if __name__ == "__main__":
    try:
        alle_belege, alle_umsaetze = list(lies_belege(sys.stdin)), sorted(lies_umsaetze(sys.argv[1]), key=lambda z: (z.buchung, z.nummer))
        if sys.argv[2:] == ["plan"]:
            print(json.dumps(plan(alle_belege, alle_umsaetze)))
        else:
            zeige(alle_belege, alle_umsaetze)
    except (sqlite3.Error, ArithmeticError, AttributeError, KeyError, TypeError, ValueError) as fehler:
        # Ohne den Wortlaut, denn der könnte einen Betrag oder Namen nennen.
        sys.exit(f"ABGLEICH: Belege oder Umsätze sind nicht lesbar ({type(fehler).__name__})")
