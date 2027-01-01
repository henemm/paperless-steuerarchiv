"""Person: wem im Haushalt ein Beleg gehört, oder „gemeinsam“. Kennt Paperless nicht.

Namen und feste Zuordnungen gehören zum Archiv (konfiguration/steuerfach/personen.json), nie ins Projekt. Im Zweifel
bleibt das Feld leer.
"""

import json
import re
import unicodedata
from pathlib import Path

from .zuordnung import schlicht

DATEI = Path("/usr/src/paperless/steuerfach/personen.json")
GEMEINSAM = "gemeinsam"
ANGABEN = ("absender", "art", "fach")

# Jeder gefundene Name wird im Text zu einem Zeichen, das auf keinem Beleg steht, eines je Person. FREMD steht für
# jemanden, der einem Mitglied nur ähnelt; dann bleibt das Feld leer.
FREMD = "\ue000"
ZEICHEN = 0xE001
WER = "[\ue001-\uf8ff]"
FUELL = r"(?:[^\w\n\ue000-\uf8ff]|\n|\b(?:Name|Herrn?|Frau)\b){0,20}"
# Über eine Leerzeile hinweg gehören zwei Namen nicht zusammen.
GRUPPE = rf"{WER}(?:(?:[^\S\n]|\n(?![^\S\n]*\n)|[,;&+/]|\bund\b|\bu\.|\bHerrn?\b|\bFrau\b)*{WER})*"
LUECKE = r"(?:[^\S\n]+|[^\S\n]*\n[^\S\n]*)"
UND = r"(?:und\b|u\.|&|\+)"
ROLLE = r"Versicherte[rn]?(?: Person)?|Patient(?:in|en)?(?:name)?|Pat|Arbeitnehmer(?:in)?|Teilnehmer(?:in)?|Spender(?:in)?|Zuwendende[nr]?"
# Nennt der Beleg nach einem dieser Wörter niemanden, den die Einstellung kennt, geht der Brief womöglich nur an ein Mitglied.
KIND = r"Kind(?:es)?|(?<!&)(?<!& )(?<!&  )Sohn(?:es)?|Tochter|Schüler(?:in)?"
WEM = rf"{ROLLE}|{KIND}|Reisende[rn]?|Mitglied|Behandelte[rn]?(?: Person)?|Behandlung von|(?:Leistung(?:en)?|Bescheinigung) für|für (?:Frau|Herrn?)|Leistungsempfänger(?:in)?|versichert(?=\s*:)"
# Steht ein anderes großes Wort vor dem Namen, ist es wohl ein weiterer Vorname: „Hans Tom Beispiel“.
ANREDE = rf"An|Für|Von|Bei|Zu|Mit|Herrn?|Frau|Familie|Fam\.|Eheleute|Tag|Hallo|Liebe[rs]?|Passenger|Name|Kind|Sohn|Tochter|Kund(?:e|in)|Mitglied|Empfänger(?:in)?|Rechnung|{ROLLE}"
GROSS = "".join(z for z in map(chr, range(0x1F00)) if z.isupper())
WORT = rf"[{GROSS}][\w’'-]*\.?"
NAMENLOS = r"Ihre?\b|\w+\.?\s*\d"
ZWEIFEL = rf"\b(?:{WEM})\b(?!-(?!Name)|{FUELL}{WER})(?:[^\n]{{0,60}}:{FUELL}|{LUECKE})(?!{NAMENLOS})(?-i:[{GROSS}])"
DAVOR = rf"(?<![\w-])(?!(?i:{ANREDE})[^\S\n]){WORT}(?:[^\S\n]{{1,2}}|{LUECKE}{UND}{LUECKE})"
DANACH = r"[^\S\n]*[-–—‐‑]\s*(?!\w+\.?\s*\d)[^\W\d_]"
# Wer für den Absender steht, dem gehört der Beleg wohl nicht.
DIENST = r"(?:Ansprechpartner|Ansprechperson|Sachbearbeiter|Bearbeiter|Berater|Kundenberater|Inhaber|Geschäftsführer)(?:in)?|Praxis|Kanzlei|Firma|gez\.|i\.\s?[AV]\."
GRUSS = rf"\bGr(?:ü|ue)(?:ß|ss)e?n?\b[^{FREMD}-\uf8ff]{{0,80}}?"
FIRMA = r"\s*(?:GmbH|gGmbH|mbH|AG|KG|OHG|UG|GbR|e\.\s?K\.|& (?:Co|Söhne|Partner))(?!\w)"


def _text(wert):
    return isinstance(wert, str) and bool(wert.strip())


def _einmal(paare):
    """Dieselbe Angabe zweimal ist ein Versehen, und json nähme still die letzte."""
    if len(dict(paare)) < len(paare):
        raise ValueError("eine Angabe steht doppelt")
    return dict(paare)


def _formen(name):
    """„Prof. Dr. Erika Beispiel“ heißt auf vielen Belegen „Dr. Erika Beispiel“ oder nur „Erika Beispiel“. „E. Beispiel“ bleibt."""
    worte = name.split()
    formen = [" ".join(worte)]
    while len(worte) > 2 and (worte[0].endswith(".") or worte[0].casefold() in ("dr", "prof")):
        worte = worte[1:]
        formen.append(" ".join(worte))
    return formen


def _ohne_titel(name):
    return _formen(name)[-1]


def _voll(name):
    """Ein Vorname allein träfe auch Fremde, auch mit Titel. „Nachname, Vorname“ findet sich selbst."""
    return _text(name) and len(name.split()) > 1 and "," not in name and name.split()[-2].casefold().strip(".") not in ("dr", "prof")


def lade(datei=DATEI):
    """Ohne Datei None, dann gibt es das Feld nicht. Ein Fehler gilt für die ganze Datei: ValueError oder OSError."""
    try:
        inhalt = json.loads(Path(datei).read_text("utf-8"), object_pairs_hook=_einmal)
    except FileNotFoundError:
        return None
    except RecursionError:
        raise ValueError("die Datei ist zu tief verschachtelt") from None
    if not isinstance(inhalt, dict) or not inhalt.keys() <= {"personen", "zuordnung"}:
        raise ValueError("erwartet werden „personen“ und „zuordnung“")
    personen, zuordnung = inhalt.get("personen"), inhalt.setdefault("zuordnung", [])
    if not isinstance(personen, list) or not personen or not isinstance(zuordnung, list):
        raise ValueError("„personen“ und „zuordnung“ müssen Listen sein, „personen“ nicht leer")
    bekannt, vergeben = {GEMEINSAM}, set()
    for nummer, eintrag in enumerate(personen, 1):
        gut = isinstance(eintrag, dict) and eintrag.keys() == {"person", "namen"} and _text(eintrag["person"])
        wer = eintrag["person"] if gut else ""
        namen = eintrag["namen"] if gut and isinstance(eintrag["namen"], list) else []
        # Derselbe Name bei zweien träfe den Falschen.
        if not namen or not all(map(_voll, namen)) or vergeben & {schlicht(_ohne_titel(n)) for n in namen}:
            raise ValueError(f"Person {nummer} ist unvollständig, doppelt oder falsch geschrieben")
        if wer != GEMEINSAM and (wer != wer.strip() or schlicht(wer) in map(schlicht, bekannt)):
            raise ValueError(f"Person {nummer} ist doppelt oder falsch geschrieben")
        bekannt.add(wer)
        vergeben |= {schlicht(_ohne_titel(n)) for n in namen}
    for nummer, eintrag in enumerate(zuordnung, 1):
        gut = isinstance(eintrag, dict) and {"person"} < eintrag.keys() <= {"person", *ANGABEN}
        if not gut or not all(map(_text, eintrag.values())) or eintrag["person"] not in bekannt:
            raise ValueError(f"Zuordnung {nummer} ist unvollständig oder falsch geschrieben")
    return inhalt


def auswahl(einstellung):
    return [e["person"] for e in einstellung["personen"] if e["person"] != GEMEINSAM] + [GEMEINSAM]


def aus_liste(einstellung, absender, art, fach):
    """Die Person des genauesten passenden Eintrags: mit Absender vor ohne, dann mit mehr Angaben."""
    beleg = dict(zip(ANGABEN, (schlicht(w or "") for w in (absender, art, fach))))
    passend = [e for e in einstellung["zuordnung"] if all(schlicht(e[a]) == beleg[a] for a in ANGABEN if a in e)]
    genau = lambda e: ("absender" in e, len(e))  # noqa: E731
    gefunden = {e["person"] for e in passend if genau(e) == max(map(genau, passend))}
    return gefunden.pop() if len(gefunden) == 1 else None


def _wort(wort):
    """Ein Wort, auch am Zeilenende getrennt. In einem zerrissenen Scan („Bei spiel“) zählt die Großschreibung."""
    zeichen = ["(?:ß|ss)" if z == "ß" else re.escape(z) for z in wort]
    return rf"(?:{r'(?:-\n\s*)?'.join(zeichen)}|(?-i:{r'(?: |-\n\s*)?'.join(zeichen)}))"


def _name(name):
    """Zwischen den Wörtern steht eine Lücke, nach einer Abkürzung („T.Beispiel“) nicht immer."""
    return "".join(_wort(w) + (f"{LUECKE}?" if w.endswith(".") else LUECKE) for w in name.split()[:-1]) + _wort(name.split()[-1])


def _ersetze(text, namen, form):
    """Setzt für jeden Namen das Zeichen seiner Person ein, den längsten zuerst."""
    namen = sorted(namen, key=lambda n: -len(n[0]))
    muster = "|".join(f"({form(name)})" for name, _ in namen)
    return re.sub(rf"(?<!\w)(?<!\w-)(?:{muster})(?!-?\w)", lambda m: namen[m.lastindex - 1][1], text, flags=re.I) if namen else text


def _markiere(einstellung, text):
    """Der Text mit Zeichen statt Namen, dazu je Zeichen die Person und je Vor- und Nachname das Zeichen."""
    wer, namen, vornamen = {}, {}, {}
    for nummer, eintrag in enumerate(einstellung["personen"]):
        zeichen = chr(ZEICHEN + nummer)
        wer[zeichen] = eintrag["person"]
        for name in (unicodedata.normalize("NFC", n) for n in eintrag["namen"]):
            kurz = _ohne_titel(name)
            namen |= dict.fromkeys(_formen(name), zeichen)
            if eintrag["person"] != GEMEINSAM and not kurz.split()[0].endswith("."):
                vornamen[kurz.split()[0], kurz.split()[-1]] = zeichen
    text = re.sub(f"[{FREMD}-\uf8ff]", " ", unicodedata.normalize("NFC", text))
    text = re.sub(r"(?<=\w)(?:[/:*]-?in|\(in\)|\([rn]\)|/-?[rn])(?!\w)", "", text)  # „Patient/in“, „Versicherte(r)“
    # „Tom und Erika Beispiel“: Der Nachname steht nur einmal da.
    for (vorname, nachname), zeichen in vornamen.items():
        andere = "|".join(_wort(v) for v, n in vornamen if n == nachname and v != vorname)
        if andere:
            paar = rf"(?<![\w-]){_wort(vorname)}(?={LUECKE}{UND}{LUECKE}(?:{andere}){LUECKE}{_wort(nachname)}(?!-?\w))"
            text = re.sub(paar, zeichen, text, flags=re.I)
    text = _ersetze(text, namen.items(), _name)
    umgekehrt = [(f"{n} {v}", z) for (v, n), z in vornamen.items()]
    # „Beispiel, Erika Marie“ ist jemand anderes, „BEISPIEL/TOM MR“ nicht.
    mehr = r"(?-i:(?=[^\S\n]{1,2}(?!MRS?\b|MS\b)[A-ZÄÖÜ][\w-]*(?!\w|\.?\s*\d)))"
    text = _ersetze(text, [(n, FREMD) for n, _ in umgekehrt], lambda name: r"(?:\s*[,/]\s*|[^\S\n]{1,2})".join(map(_wort, name.split())) + mehr)
    return _ersetze(text, umgekehrt, lambda name: r"(?:\s*[,/]\s*|[^\S\n]{1,2})".join(map(_wort, name.split()))), wer, vornamen


def _trenne_fremde(text, vornamen):
    """Setzt FREMD für alle, die für den Absender stehen oder einem Mitglied nur ähneln."""
    text = re.sub(rf"(?:\b(?:{DIENST})(?!\w)(?:\W|\b(?:Ihre?|Herrn?|Frau|Dr|Prof)\b){{0,30}}|{GRUSS}){GRUPPE}|{WER}{FIRMA}", FREMD, text)
    text = re.sub(rf"{DAVOR}{WER}|{WER}{DANACH}", FREMD, text)
    ehepaar = rf"\b(?:Herrn?\s+{UND}\s+Frau|Frau\s+{UND}\s+Herrn?)\s+({GRUPPE})"
    text = re.sub(ehepaar, lambda m: m[0] if len(set(re.findall(WER, m[1]))) > 1 else FREMD, text)

    def rest(treffer):
        # „L. Beispiel“ ist das Mitglied, das ohnehin dasteht, sonst jemand anderes.
        passend = {z for (v, _), z in vornamen.items() if treffer[1].endswith(".") and v.startswith(treffer[1][:-1])}
        return " " if len(passend) == 1 and passend <= set(text) else FREMD

    nachnamen = "|".join({_wort(n) for _, n in vornamen})
    if not nachnamen:
        return text
    davor = rf"(?<![\w-])(?!(?i:{ANREDE}|Dr\.|Prof\.)[^\S\n])({WORT})[^\S\n]{{0,2}}"
    text = re.sub(rf"{davor}(?<!\w)(?i:{nachnamen})(?!-?\w)", rest, text)
    # Ein Nachname ohne Anrede gehört zu einem Vornamen, den niemand kennt: „Beispiel, Anna“.
    anrede = r"\b(?:Herrn?|Hr\.|Frau|Fr\.|Familie|Fam\.|Eheleute|Dr\.|Prof\.)\s+"
    return re.sub(rf"({anrede})?(?<![\w-])(?:{nachnamen})(?!-?\w)", lambda m: m[0] if m[1] else FREMD, text, flags=re.I)


def _nennt(text, vorname, nachname):
    """Steht der Vorname allein da? „Erika Muster“ ist eine Fremde, „für Erika“ und „Erika B.“ nicht. „Kurs Erika Töpfern“
    sieht aus wie eine Fremde; auch deshalb gelten die Namen im Beleg nur, wenn Claude dasselbe liest."""
    name = rf"(?:{re.escape(vorname)}|{re.escape(vorname.upper())})(?:s|[’']s?)?"
    allein = rf"(?<![\w-]){name}(?![\w-])(?![^\S\n]+(?!{re.escape(nachname[0])}\.)[A-ZÄÖÜ])"
    gemeint = rf"\b(?i:für|Kind(?:es)?|Sohn(?:es)?|Tochter|Schüler(?:in)?)\b\W{{1,3}}(?i:{name})(?![\w-])"
    return re.search(f"{allein}|{gemeint}", text)


def _rollen(fach, text):
    """Wer als Patient, versicherte Person und so weiter dasteht: Gruppen bekannter Namen, leer bei einem unbekannten."""
    rolle = ROLLE + (r"|Kind(?:es)?" if fach == "Kinder" else "")
    unbekannt = rf"[^\w\n]{{0,3}}:{FUELL}[^\W\d_]|{LUECKE}(?-i:{WORT}[^\S\n]{{1,2}}{WORT})|{FUELL}{FREMD}"

    def sicher(treffer):
        weg, gruppe = treffer[1] or "", treffer[2] or ""
        # Steht der Name erst in der nächsten Zeile, kann die Rolle ein Spaltenkopf sein. Zwei Namen gehören nur mit „und“ beide dazu.
        spalte = "\n" in weg and ":" not in weg and text[:treffer.start()].rpartition("\n")[2].strip()
        return "" if spalte or not all(re.search(UND, l, re.I) for l in re.split(WER, gruppe)[1:-1]) else gruppe

    return [sicher(t) for t in re.finditer(rf"\b(?:{rolle})\b(?:({FUELL})({GRUPPE})|{unbekannt})", text, flags=re.I)]


def aus_namen(einstellung, fach, text):
    """Die Person, die der Beleg beim Namen nennt. None, sobald eine andere in Frage kommt."""
    text, wer, vornamen = _markiere(einstellung, text)
    text = _trenne_fremde(text, vornamen)

    def gemeint(gruppe):
        personen = {wer[z] for z in re.findall(WER, gruppe)}
        return personen.pop() if len(personen) == 1 else GEMEINSAM

    rollen = _rollen(fach, text)
    if rollen:
        # „Ihr Kind Anna ist mitversichert“: Der Beleg betrifft noch jemanden.
        if re.search(rf"\b(?:{KIND})[^\S\n]+(?-i:{WORT})", text, re.I):
            return None
        personen = {gemeint(r) if r else None for r in rollen}
        return personen.pop() if len(personen) == 1 else None
    if FREMD in text or not re.search(WER, text) or re.search(ZWEIFEL, text, re.I):
        return None
    genannt = {wer[z] for z in re.findall(WER, text)} | {wer[z] for name, z in vornamen.items() if _nennt(text, *name)}
    if len(genannt) == 1:
        return genannt.pop()
    for gruppe in re.findall(GRUPPE, text):
        if gemeint(gruppe) == GEMEINSAM and genannt <= {wer[z] for z in re.findall(WER, gruppe)} | {GEMEINSAM}:
            return GEMEINSAM
    return None


def person(einstellung, absender, art, fach, text):
    """Die Liste gilt vor den Namen im Beleg."""
    return aus_liste(einstellung, absender, art, fach) or aus_namen(einstellung, fach, text)
