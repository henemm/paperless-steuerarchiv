"""Erfundene Tabelle mit mehreren Blättern, nur mit Bordmitteln von Python.

tabellen.py <Zieldatei> [<Wort> [<Zeilen> [<Erstellt>]]]    schreibt sie; das Wort steht zusätzlich im ersten Blatt und macht eine neue
Fassung daraus, die Zahl bestimmt die Länge des Blatts „Lang“, das Datum (JJJJ-MM-TT) steht als Erstelldatum in der Datei
Alle Namen, Nummern und Beträge sind ausgedacht.
"""

import sys
import zipfile
from xml.sax.saxutils import escape

DATUM, EURO = 1, 2  # Nummern der Formate in STILE


def spalte(nummer):
    name = ""
    while nummer:
        nummer, rest = divmod(nummer - 1, 26)
        name = chr(65 + rest) + name
    return name


def zelle(ort, wert):
    """Text, Zahl oder (Zahl, Format) oder (Zahl, Format, Formel); bei Formeln ist die Zahl das gespeicherte Ergebnis."""
    if isinstance(wert, str):
        return f'<c r="{ort}" t="inlineStr"><is><t>{escape(wert)}</t></is></c>'
    zahl, stil, formel = (*wert, None, None)[:3] if isinstance(wert, tuple) else (wert, 0, None)
    return f'<c r="{ort}" s="{stil or 0}">' + (f"<f>{escape(formel)}</f>" if formel else "") + f"<v>{zahl}</v></c>"


def blatt(zeilen):
    inhalt = "".join(
        f'<row r="{z}">' + "".join(zelle(f"{spalte(s)}{z}", wert) for s, wert in enumerate(zeile, 1)) + "</row>"
        for z, zeile in enumerate(zeilen, 1)
    )
    return f'{KOPF}<worksheet xmlns="{TABELLE}"><sheetData>{inhalt}</sheetData></worksheet>'


KOPF = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
FORMATE = "http://schemas.openxmlformats.org"
TABELLE = f"{FORMATE}/spreadsheetml/2006/main"
VERWEIS = f"{FORMATE}/officeDocument/2006/relationships"
ART = "application/vnd.openxmlformats-officedocument.spreadsheetml"
STILE = (
    f'{KOPF}<styleSheet xmlns="{TABELLE}"><numFmts count="2"><numFmt numFmtId="164" formatCode="dd\\.mm\\.yyyy"/>'
    '<numFmt numFmtId="165" formatCode="#,##0.00\\ &quot;€&quot;"/></numFmts><fonts count="1"><font/></fonts>'
    '<fills count="1"><fill/></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs>'
    '<cellXfs count="3"><xf/><xf numFmtId="164" applyNumberFormat="1"/><xf numFmtId="165" applyNumberFormat="1"/></cellXfs></styleSheet>'
)


def blaetter(wort, zeilen):
    return [
        ("Handwerker", "", [
            ["Firma", "Datum", "Betrag", "Lohnanteil"],
            ["Wärmetechnik Kesselmann", (45730, DATUM), (238, EURO), (142.8, EURO)],
            ["Dachdeckerei Firstziegel", (45918, DATUM), (1190, EURO), (714, EURO)],
            # Das gespeicherte Ergebnis zählt: Es weicht hier mit Absicht von der Rechnung ab.
            ["Summe", "", (1428.77, EURO, "SUM(C2:C3)"), (856.8, EURO, "SUM(D2:D3)")],
            *([[wort]] if wort else []),
        ]),
        # So breit wie eine Jahresübersicht mit einer Spalte je Woche.
        ("Wochen", "", [
            [f"Woche{nummer:02}" for nummer in range(1, 61)] + ["Randspalte"],
            [(nummer * 10.5, EURO) for nummer in range(1, 61)] + ["Rechtsaußen"],
        ]),
        ("Lang", "", [[f"Posten{nummer:04}", nummer] for nummer in range(1, zeilen + 1)] + [["Schlusszeile", "Untenangekommen"]]),
        ("Verborgen", ' state="hidden"', [["Nebenrechnung", "Versteckfund"]]),
        ("Letztes Blatt", "", [["Zählerstand", "Kellerablesung", 4711]]),
    ]


def schreibe(ziel, wort="", zeilen=400, erstellt=""):
    alle = blaetter(wort, int(zeilen))
    nummern = range(1, len(alle) + 1)
    teile = {
        "[Content_Types].xml": f'{KOPF}<Types xmlns="{FORMATE}/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        f'<Override PartName="/xl/workbook.xml" ContentType="{ART}.sheet.main+xml"/>'
        f'<Override PartName="/xl/styles.xml" ContentType="{ART}.styles+xml"/>'
        + "".join(f'<Override PartName="/xl/worksheets/sheet{n}.xml" ContentType="{ART}.worksheet+xml"/>' for n in nummern)
        + "</Types>",
        "_rels/.rels": f'{KOPF}<Relationships xmlns="{FORMATE}/package/2006/relationships">'
        f'<Relationship Id="rId1" Type="{VERWEIS}/officeDocument" Target="xl/workbook.xml"/></Relationships>',
        "xl/workbook.xml": f'{KOPF}<workbook xmlns="{TABELLE}" xmlns:r="{VERWEIS}"><sheets>'
        + "".join(f'<sheet name="{name}" sheetId="{n}"{art} r:id="rId{n}"/>' for n, (name, art, _) in zip(nummern, alle))
        + "</sheets></workbook>",
        "xl/_rels/workbook.xml.rels": f'{KOPF}<Relationships xmlns="{FORMATE}/package/2006/relationships">'
        + "".join(f'<Relationship Id="rId{n}" Type="{VERWEIS}/worksheet" Target="worksheets/sheet{n}.xml"/>' for n in nummern)
        + f'<Relationship Id="rId{len(alle) + 1}" Type="{VERWEIS}/styles" Target="styles.xml"/></Relationships>',
        "xl/styles.xml": STILE,
        **{f"xl/worksheets/sheet{n}.xml": blatt(zeilen) for n, (_, _, zeilen) in zip(nummern, alle)},
    }
    if erstellt:
        # So trägt eine kopierte Vorlage das Datum ihres Vorbilds mit sich.
        teile["docProps/core.xml"] = (
            f'{KOPF}<cp:coreProperties xmlns:cp="{FORMATE}/package/2006/metadata/core-properties" '
            'xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
            f'<dcterms:created xsi:type="dcterms:W3CDTF">{erstellt}T12:00:00Z</dcterms:created></cp:coreProperties>'
        )
        teile["_rels/.rels"] = teile["_rels/.rels"].replace(
            "</Relationships>",
            f'<Relationship Id="rId2" Type="{FORMATE}/package/2006/relationships/metadata/core-properties" '
            'Target="docProps/core.xml"/></Relationships>',
        )
        teile["[Content_Types].xml"] = teile["[Content_Types].xml"].replace(
            "</Types>",
            '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/></Types>',
        )
    with zipfile.ZipFile(ziel, "w", zipfile.ZIP_DEFLATED) as datei:
        for name, inhalt in teile.items():
            # Fester Zeitpunkt, damit dieselbe Tabelle immer dieselbe Prüfsumme hat.
            datei.writestr(zipfile.ZipInfo(name, (2025, 1, 1, 0, 0, 0)), inhalt, zipfile.ZIP_DEFLATED)


schreibe(sys.argv[1], *sys.argv[2:])
