"""Person: wem im Haushalt ein Beleg gehört, oder „gemeinsam“. Kennt Paperless nicht.

Namen und feste Zuordnungen gehören zum Archiv (konfiguration/steuerfach/personen.json), nie ins Projekt. Im Zweifel
bleibt das Feld leer.
"""

import json
import re
from pathlib import Path

from .zuordnung import schlicht

DATEI = Path("/usr/src/paperless/steuerfach/personen.json")
GEMEINSAM = "gemeinsam"
ANGABEN = ("absender", "art", "fach")

# Jeder gefundene Name wird im Text zu einem Zeichen, das auf keinem Beleg steht, eines je Person.
ZEICHEN = 0xE000
WER = "[\ue000-\uf8ff]"
GRUPPE = rf"{WER}(?:(?:[\s,;&/]|\bund\b|\bu\.|\bHerrn?\b|\bFrau\b)*{WER})*"
LUECKE = r"(?:[^\S\n]+|[^\S\n]*\n[^\S\n]*)"
ROLLE = r"Versicherte[rn]?(?: Person)?|Patient(?:in)?|Arbeitnehmer(?:in)?|Teilnehmer(?:in)?|Spender(?:in)?|Zuwendende[nr]?"


def _text(wert):
    return isinstance(wert, str) and bool(wert.strip())


def lade(datei=DATEI):
    """Ohne Datei None, dann gibt es das Feld nicht. Ein Fehler gilt für die ganze Datei: ValueError oder OSError."""
    try:
        inhalt = json.loads(Path(datei).read_text("utf-8"))
    except FileNotFoundError:
        return None
    if not isinstance(inhalt, dict) or not inhalt.keys() <= {"personen", "zuordnung"}:
        raise ValueError("erwartet werden „personen“ und „zuordnung“")
    personen, zuordnung = inhalt.get("personen"), inhalt.setdefault("zuordnung", [])
    if not isinstance(personen, list) or not personen or not isinstance(zuordnung, list):
        raise ValueError("„personen“ und „zuordnung“ müssen Listen sein, „personen“ nicht leer")
    bekannt, vergeben = {GEMEINSAM}, set()
    for nummer, eintrag in enumerate(personen, 1):
        gut = isinstance(eintrag, dict) and eintrag.keys() == {"person", "namen"} and _text(eintrag["person"])
        namen = eintrag["namen"] if gut and isinstance(eintrag["namen"], list) else []
        # Ein Vorname allein träfe auch Fremde, derselbe Name bei zweien träfe den Falschen. „Nachname, Vorname“ findet sich selbst.
        if not namen or not all(_text(n) and len(n.split()) > 1 and "," not in n for n in namen) or vergeben & set(map(schlicht, namen)):
            raise ValueError(f"Person {nummer} ist unvollständig, doppelt oder falsch geschrieben")
        if eintrag["person"] in bekannt - {GEMEINSAM}:
            raise ValueError(f"Person {nummer} ist doppelt")
        bekannt.add(eintrag["person"])
        vergeben |= set(map(schlicht, namen))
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
    return rf"(?:{r'(?:-\n\s*)?'.join(map(re.escape, wort))}|(?-i:{r'(?: |-\n\s*)?'.join(map(re.escape, wort))}))"


def _ersetze(text, namen, form):
    """Setzt für jeden Namen das Zeichen seiner Person ein, den längsten zuerst."""
    namen = sorted(namen, key=lambda n: -len(n[0]))
    muster = "|".join(f"({form(name)})" for name, _ in namen)
    return re.sub(rf"(?<!\w)(?<!\w-)(?:{muster})(?!-?\w)", lambda m: namen[m.lastindex - 1][1], text, flags=re.I) if namen else text


def _markiere(einstellung, text):
    """Der Text mit Zeichen statt Namen, dazu je Zeichen die Person und je Vorname das Zeichen."""
    wer, namen, vornamen = {}, [], {}
    for nummer, eintrag in enumerate(einstellung["personen"]):
        zeichen = chr(ZEICHEN + nummer)
        wer[zeichen] = eintrag["person"]
        namen += [(name, zeichen) for name in eintrag["namen"]]
        if eintrag["person"] != GEMEINSAM:
            vornamen |= {(n.split()[0], n.split()[-1]): zeichen for n in eintrag["namen"] if not n.split()[0].endswith(".")}
    text = re.sub(WER, " ", text)
    # „Tom und Erika Beispiel“: Der Nachname steht nur einmal da.
    for (vorname, nachname), zeichen in vornamen.items():
        andere = "|".join(_wort(v) for v, n in vornamen if n == nachname and v != vorname)
        if andere:
            paar = rf"(?<![\w-]){_wort(vorname)}(?={LUECKE}(?:und|&|u\.){LUECKE}(?:{andere}){LUECKE}{_wort(nachname)}(?!-?\w))"
            text = re.sub(paar, zeichen, text, flags=re.I)
    text = _ersetze(text, namen, lambda name: LUECKE.join(map(_wort, name.split())))
    umgekehrt = [(f"{n} {v}", z) for (v, n), z in vornamen.items()]
    text = _ersetze(text, umgekehrt, lambda name: r"\s*[,/]\s*".join(map(_wort, name.split())))
    return text, wer, {v: z for (v, _), z in vornamen.items()}


def aus_namen(einstellung, fach, text):
    """Die Person, die der Beleg beim Namen nennt. None, sobald eine andere in Frage kommt."""
    text, wer, vornamen = _markiere(einstellung, text)

    def gemeint(gruppe):
        personen = {wer[z] for z in re.findall(WER, gruppe)}
        return personen.pop() if len(personen) == 1 else GEMEINSAM

    rolle = ROLLE + (r"|Kind(?:es)?" if fach == "Kinder" else "")
    rollen = re.findall(rf"\b(?:{rolle})\b(?:[^\w\n\ue000-\uf8ff]|\n|\b(?:Name|Herrn?|Frau)\b){{0,20}}({GRUPPE})", text, re.I)
    if rollen:
        personen = set(map(gemeint, rollen))
        return personen.pop() if len(personen) == 1 else None
    genannt = {wer[z] for z in re.findall(WER, text)}
    for vorname, zeichen in vornamen.items():
        # „Erika Muster“ ist eine Fremde, „für Erika“ nicht.
        if re.search(rf"(?<![\w-])(?:{re.escape(vorname)}|{re.escape(vorname.upper())})(?![\w-])(?![^\S\n]+[A-ZÄÖÜ])", text):
            genannt.add(wer[zeichen])
    if len(genannt) < 2:
        return genannt.pop() if re.search(WER, text) else None
    for gruppe in re.findall(GRUPPE, text):
        personen = {wer[z] for z in re.findall(WER, gruppe)}
        if gemeint(gruppe) == GEMEINSAM and genannt <= personen | {GEMEINSAM}:
            return GEMEINSAM
    return None


def person(einstellung, absender, art, fach, text):
    """Die Liste gilt vor den Namen im Beleg."""
    return aus_liste(einstellung, absender, art, fach) or aus_namen(einstellung, fach, text)
