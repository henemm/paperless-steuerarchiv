"""Schreibt die Umsätze als kleine Kopie, die Claude lesen darf: ohne Kontonummern, ohne Zugang zur Bank. Aufgerufen von abgleich.sh, läuft ohne Netz.

lesekopie.py <Ablage der Bankverbindung> <Ordner der Kopie>, auf der Standardeingabe der Plan aus abgleich.py mit den zugeordneten Belegen.
Heraus kommen je Umsatz nur Tage, Betrag, Richtung, Name, Verwendungszweck und Beleg. Der Rest bleibt in der Ablage, die Claude nie sieht.
"""

import json
import os
import re
import sqlite3
import sys
import tempfile
import unicodedata
from contextlib import closing
from decimal import Decimal
from pathlib import Path

ERSATZ = "[Konto]"
LAENGEN = dict(re.findall(r"([A-Z]{2})(\d\d)", (
    "AD24 AE23 AL28 AT20 AZ28 BA20 BE16 BG22 BH22 BI27 BR29 BY28 CH21 CR22 CY28 CZ24 DE22 DJ27 DK18 DO28 EE20 EG29 ES24 FI18 FK18 FO18 FR27 GB22 GE22 GI23 GL18 GR27 "
    "GT28 HR21 HU28 IE22 IL23 IQ23 IS26 IT27 JO30 KW30 KZ20 LB28 LC32 LI21 LT20 LU20 LV21 LY25 MC27 MD24 ME22 MK19 MN20 MR27 MT31 MU30 NI28 NL18 NO15 OM23 PK24 PL28 "
    "PS29 PT25 QA29 RO24 RS22 RU33 SA24 SC31 SD18 SE24 SI19 SK24 SM27 SO23 ST25 SV28 TL23 TN24 TR26 UA29 VA22 VG24 XK20 YE30")))
# In Verwendungszwecken stehen IBAN auch in Gruppen und an ein Wort geklebt, deshalb zählt die Länge und nicht die Wortgrenze. Ob es eine ist, sagt die Prüfziffer.
TRENNER = r"(?: ?[./_:,*|-] ?| )?"
IBAN = re.compile("|".join(rf"(?:(?<![A-Z0-9]){land}[ -]?|{land})\d\d(?:{TRENNER}[A-Z0-9]){{{int(laenge) - 4}}}" for land, laenge in LAENGEN.items()), re.I)
# Abgeschnitten oder mit Tippfehler verrät sie die Kontonummer ebenso. Ohne Prüfziffer zählt sie nur groß geschrieben, am Stück oder in Vierergruppen.
# Reine Ziffern zählen nur bei den Nachbarländern, denn „MD2031…“ oder „TR2031…“ sind meist Mandate und Vorgänge.
NACHBARN = ("DE", "AT", "BE", "CH", "CZ", "DK", "ES", "FR", "IT", "LI", "LU", "NL", "PL")
ANFANG = re.compile(r"(?:(?<![A-Z0-9])|(?<=IBAN))(?:%s|(?:%s)\d\d[ .-]?[A-Z]{4}(?:[ .-]?\d){6,})" % ("|".join(
    rf"{land}[ -]?\d\d(?:[ .-]?\d{{8}}[ .-]?\d{{2,{int(LAENGEN[land]) - 12}}}|(?:[ .-]\d{{4}}){{2,{int(LAENGEN[land]) // 4 - 1}}}(?:[ .-]\d{{1,4}})?)(?!\d)" for land in NACHBARN), "|".join(LAENGEN)))
# Kunden-, Steuer- und ähnliche Konten sind keine Bankkonten, ihre Nummern bleiben lesbar.
KEINE = ("kunden", "beitrags", "steuer", "vertrags", "personen", "mandanten", "mitglieds", "abgaben", "kassen", "buchungs", "verbrauchs")
GENANNT = re.compile(
    rf"((?<![^\W_])(?:(?!(?:{'|'.join(KEINE)}|s|dis)k(?:on)?t(?:o|en)){''.join(f'(?<!{wort}[ -])' for wort in KEINE)}[^\W\d_]{{0,30}}(?:konto|konten|kto|depots?)|ktn|kt(?=[ .-]{{0,2}}n)|karten|blz|bankleitzahl|iban|a/c|acct|bank account"
    r"|(?:account|acc?)(?=[ .]{1,2}(?:number|no)(?![^\W\d_]))|ac(?=[ .:]{1,2}\d{8}))"
    r"(?:verbindung|[ ._-]{0,2}(?:nummern?|number|nr|no))?(?: ?/ ?(?:blz|bankleitzahl))?(?![^\W\d_])(?: lautet)?[\s.:#*(_-]{0,5})(?:(?:DE|AT) ?)?"
    # Die weiteren Zahlen dürfen weder der Anfang eines Datums noch eines Betrags sein.
    r"(?!(?:19|20)\d\d-\d\d-\d\d(?!\d))(\[Konto\]|\d{1,3}(?:\.\d{3}){2,}(?![.,]?\d)|\d{2,}(?:(?: ?/ ?|[ -])\d{2,}(?![.,]?\d))*)", re.I)
# Weitere Konten dahinter. Nach der Einzahl zählt nur „und“, denn nach Komma oder Leerzeichen folgt oft eine Rechnungsnummer.
UND, NUMMER = r" (?:und|sowie|oder|bzw\.|u\.|&) ", r"(\[Konto\]|(?:\d{6,}|\d{1,3}(?:([. ])\d{3})(?:\2\d{3})+)(?![.,]?\d))"
WEITERE = {False: re.compile(UND + NUMMER, re.I), True: re.compile(rf"(?:{UND}| ?[,;/+&] ?| ){NUMMER}", re.I)}
MEHRZAHL = re.compile(r"konten|nummern|depots", re.I)
# Ein Jahr, ein Zeitraum oder der Tag eines Datums hinter „Konto“ ist keine Kontonummer, ein kleiner Betrag auch nicht.
ZEIT = re.compile(r"\d{1,3}|(?:(?:0[1-9]|1[0-2]) ?[/-] ?)?(?:19|20)\d\d|(?:19|20)\d\d ?[/-] ?(?:19|20)?\d\d")
BETRAG = re.compile(r",\d\d(?!\d)| ?(?:EUR(?![^\W\d_])|€)(?! ?\d)", re.I)
ZWISCHEN = r"( ?[./,:;_*|+-] ?| )"
ZIFFERN = re.compile(rf"(?<!\d)\d+(?:{ZWISCHEN}\d+)*")
# Mehr Gruppen hat keine Kontonummer, auch nicht Ziffer für Ziffer mit der Bankleitzahl davor.
GRUPPEN = 24
KARTE = re.compile(r"[456]\d{15,18}|(?:2[2-7]|35)\d{14}|3[47]\d{13}|3[0689]\d{12}")
# „24.01.2031-23.02.2031“ oder eine Rechnungsnummer mit Datum hat oft so viele Ziffern wie eine Karte.
DATUM = re.compile(r"(?<!\d)\d\d([./-])\d\d\1(?:\d\d)?\d\d(?!\d)|(?<!\d)(?:19|20)\d\d-\d\d-\d\d(?!\d)")


def nackt(text):
    return re.sub(r"[^A-Z0-9]", "", str(text or "").upper())


def ist_iban(text):
    """Prüfziffer nach ISO 13616."""
    iban = nackt(text)
    return int("".join(str(int(z, 36)) for z in iban[4:] + iban[:4])) % 97 == 1


def ist_karte(text):
    """Prüfziffer nach Luhn, damit lange Rechnungsnummern stehen bleiben."""
    ziffern = [int(z) for z in text if z.isdigit()][::-1]
    return (sum(ziffern[::2]) + sum(sum(divmod(2 * z, 10)) for z in ziffern[1::2])) % 10 == 0


def ist_betrag(fund, nummer, stellen):
    return len(nummer) < stellen and BETRAG.match(fund.string, fund.end()) is not None


def ist_anderes(fund):
    # Ein „Depot“ mit kurzer Nummer ist meist das eines Paketdienstes.
    return fund[2] != ERSATZ and (ZEIT.fullmatch(fund[2]) is not None or ist_betrag(fund, fund[2], 6) or "depot" in fund[1].lower() and len(fund[2]) < 6)


def kontonummern(kennungen):
    """Die reinen Kontonummern aus bekannten IBAN, ohne führende Nullen. Andere Kennungen zählen ganz, wenn sie nur aus Ziffern bestehen."""
    stellen, reine = {"DE": 10, "AT": 11}, set()
    for k in kennungen:
        land = k[:2]
        if str(len(k)) != LAENGEN.get(land):
            reine.add(k)
        elif land in stellen:
            reine.add(k[-stellen[land]:])
        else:
            # Wo anderswo die Kontonummer beginnt, ist je Land verschieden, deshalb zählt jede Endung.
            ende = re.search(r"\d*$", k[4:])[0]
            reine.update(ende[i:] for i in range(len(ende) - 6))
    return {k.lstrip("0") for k in reine if k.isdigit() and len(k.lstrip("0")) >= 6}


def ohne_iban(text):
    stelle = 0
    while fund := IBAN.search(text, stelle):
        if ist_iban(fund[0]):
            text, stelle = text[:fund.start()] + ERSATZ + text[fund.end():], fund.start() + len(ERSATZ)
        else:
            stelle = fund.start() + 1
    return ANFANG.sub(ERSATZ, text)


def ohne_nummern(text, konten):
    """Kontonummern aus dem Bestand und Kartennummern, auch in Gruppen geschrieben oder hinter der Bankleitzahl. Die längste Fassung gewinnt."""
    def ersetze(fund):
        teile, aus, i = re.split(ZWISCHEN, fund[0]), "", 0
        while i < len(teile):
            for j in range(min(len(teile), i + 2 * GRUPPEN - 1), i, -2):
                zahl = "".join(teile[i:j:2])
                if zahl.lstrip("0") in konten or (14 <= len(zahl) <= 18 and zahl[8:].lstrip("0") in konten or KARTE.fullmatch(zahl) and ist_karte(zahl)) and (
                        not DATUM.search("".join(teile[i:j]))):
                    aus += ERSATZ
                    break
            else:
                aus, j = aus + teile[i], i + 1
            aus += "".join(teile[j:j + 1])
            i = j + 1
        return aus
    return ZIFFERN.sub(ersetze, text)


def ohne_genannte(text):
    """Was hinter „Konto“, „Depot“ oder „BLZ“ steht, auch mehrere Nummern hintereinander."""
    aus, stelle = "", 0
    while fund := GENANNT.search(text, stelle):
        ende = fund.end()
        if ist_anderes(fund):
            aus += text[stelle:ende]
        else:
            weitere = WEITERE[MEHRZAHL.search(fund[1]) is not None]
            while (naechste := weitere.match(text, ende)) and not ist_betrag(naechste, naechste[1], 9):
                ende = naechste.end()
            aus += text[stelle:fund.start()] + fund[1] + ERSATZ
        stelle = ende
    return aus + text[stelle:]


def bereinige(text, konten):
    text = "".join("-" if unicodedata.category(z) == "Pd" or z == "\u2212" else z for z in unicodedata.normalize("NFKC", text) if unicodedata.category(z) != "Cf")
    return ohne_genannte(ohne_nummern(ohne_iban(" ".join(text.split())), konten))


def kennungen(konto):
    """Alle Nummern eines Kontos, wie die Bank sie nennt."""
    konto = konto or {}
    return {nackt(n) for n in (konto.get("iban"), (konto.get("other") or {}).get("identification"))} - {""}


def lies(pfad, belege):
    with closing(sqlite3.connect(f"file:{pfad}?mode=ro", uri=True)) as db:
        konten = [json.loads(roh) for roh, in db.execute("SELECT roh FROM konten")]
        zeilen = [(*z, json.loads(roh)) for *z, roh in db.execute("SELECT id, tag, betrag, waehrung, richtung, roh FROM umsaetze")]
        # Nicht in der Abfrage: SQLite legte dafür eine Zwischendatei an, und im Container ist dafür kein Platz.
        zeilen.sort(key=lambda z: (z[1], z[0]))
        erfolg = db.execute("SELECT wert FROM zustand WHERE name = 'erfolg'").fetchone()
    eigene = set().union(*(kennungen(k.get("account_id")) | {nackt(n.get("identification")) for n in k.get("all_account_ids") or []} for k in konten)) - {""}
    bekannt = kontonummern(eigene.union(*(kennungen(roh.get(seite)) for *_, roh in zeilen for seite in ("creditor_account", "debtor_account"))))
    umsaetze = []
    for nummer, tag, betrag, waehrung, richtung, roh in zeilen:
        seite = "debtor" if richtung == "CRDT" else "creditor"
        umsaetze.append({
            "tag": tag, "wertstellung": roh.get("value_date") or tag, "betrag": f"{abs(Decimal(betrag)):f}", "waehrung": waehrung, "eingang": richtung == "CRDT",
            "name": bereinige((roh.get(seite) or {}).get("name") or "", bekannt), "zweck": bereinige(" ".join(roh.get("remittance_information") or []), bekannt),
            "beleg": belege.get(nummer), "umbuchung": bool(kennungen(roh.get(f"{seite}_account")) & eigene)})
    return {"stand": erfolg and json.loads(erfolg[0]), "umsaetze": umsaetze}


def schreibe(ordner, kopie):
    """Erst daneben, dann ersetzen: Wer währenddessen liest, bekommt immer eine ganze Fassung."""
    # Ein eigener Name je Lauf, falls zwei zugleich schreiben. Lesbar nur für den Besitzer.
    nummer, neu = tempfile.mkstemp(dir=ordner, prefix="umsaetze.", suffix=".neu")
    try:
        with open(nummer, "w", encoding="utf-8") as datei:
            json.dump(kopie, datei, ensure_ascii=False)
        os.replace(neu, ordner / "umsaetze.json")
    except BaseException:
        os.unlink(neu)
        raise


if __name__ == "__main__":
    try:
        zugeordnet = {e["umsatz"]: e["beleg"] for e in json.load(sys.stdin) if not e["warten"]}
        schreibe(Path(sys.argv[2]), lies(sys.argv[1], zugeordnet))
    except (sqlite3.Error, OSError, ArithmeticError, AttributeError, KeyError, TypeError, ValueError) as fehler:
        # Ohne den Wortlaut, denn der könnte einen Betrag oder Namen nennen.
        sys.exit(f"ABGLEICH: Die Kopie für Claude ist nicht geschrieben ({type(fehler).__name__})")
