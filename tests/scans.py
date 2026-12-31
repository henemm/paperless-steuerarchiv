"""Erfundene PDFs mit digitalen und gescannten Seiten. Läuft im Paperless-Container, der alle Bausteine mitbringt.

scans.py <Art>    schreibt eine Datei in die Ausgabe; „formular.fodt“ wandelt erst LibreOffice in ein PDF
Jedes Wort steht nur an einer Stelle: digital, nur als Bild oder nur in einem Formularfeld. Alles ist ausgedacht.
"""

import io
import sys

import pikepdf
from fpdf import FPDF
from PIL import Image, ImageDraw, ImageFont
from pikepdf import Array, Dictionary, Name, String

SCHRIFT = "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf"


def anschreiben(wort):
    return [f"{wort} Hausverwaltung Musterstadt", "Sehr geehrte Damen und Herren,",
            "anbei erhalten Sie die Abrechnung über 1.428,77 € für das vergangene Jahr.", "Mit freundlichen Grüßen"]


def scanbild(wort):
    bild = Image.new("L", (1654, 2339), 255)
    stift = ImageDraw.Draw(bild)
    for nummer, zeile in enumerate(["Handwerkerrechnung als Anlage", f"Leistung: {wort}", "Gesamtbetrag 238,00 EUR"]):
        stift.text((160, 200 + nummer * 120), zeile, font=ImageFont.truetype(SCHRIFT, 52), fill=0)
    return bild


def seiten(digital, scan=None, zusatz=None):
    """Eine Seite mit echtem Text, dahinter auf Wunsch eine Seite, die nur aus einem Bild besteht."""
    pdf = FPDF()
    pdf.add_font("L", "", SCHRIFT)
    pdf.set_font("L", size=12)
    pdf.add_page()
    for zeile in digital + (zusatz or []):
        pdf.cell(0, 8, zeile, new_x="LMARGIN", new_y="NEXT")
    if scan:
        pdf.add_page()
        pdf.image(scanbild(scan), 0, 0, pdf.w)
    return pikepdf.open(io.BytesIO(bytes(pdf.output())))


def feld(pdf, wert, ff, darstellung, lage):
    """Ein ausgefülltes Textfeld auf Seite 1. Mit „darstellung“ bringt es sein Aussehen mit, wie bei üblichen Programmen."""
    schrift = pdf.make_indirect(Dictionary(Type=Name.Font, Subtype=Name.Type1, BaseFont=Name.Helvetica,
                                           Encoding=Name.WinAnsiEncoding))
    mittel = Dictionary(Font=Dictionary(Helv=schrift))
    widget = pdf.make_indirect(Dictionary(
        Type=Name.Annot, Subtype=Name.Widget, FT=Name.Tx, T=String(f"feld{lage}"), V=String(wert), DA=String("/Helv 12 Tf 0 g"),
        Ff=ff, F=4, Rect=Array([60, 400 - lage * 30, 400, 420 - lage * 30]), P=pdf.pages[0].obj))
    if darstellung:
        strom = pdf.make_stream(f"/Tx BMC BT /Helv 12 Tf 0 g 2 6 Td ({wert}) Tj ET EMC".encode("cp1252"))
        strom.Type, strom.Subtype, strom.BBox, strom.Resources = Name.XObject, Name.Form, Array([0, 0, 340, 20]), mittel
        widget.AP = Dictionary(N=strom)
    seite = pdf.pages[0].obj
    seite.Annots = Array([*seite.get("/Annots", []), widget])
    if "/AcroForm" not in pdf.Root:
        pdf.Root.AcroForm = Dictionary(Fields=Array(), DR=mittel, DA=String("/Helv 12 Tf 0 g"))
    pdf.Root.AcroForm.Fields.append(widget)
    if not darstellung:
        pdf.Root.AcroForm.NeedAppearances = True


def unterschreiben(pdf):
    """Ein Signaturfeld, wie es die Texterkennung erkennt. Kein echtes Zertifikat, für die Erkennung zählt der Vermerk."""
    wert = pdf.make_indirect(Dictionary(Type=Name.Sig, Filter=Name("/Adobe.PPKLite"), SubFilter=Name("/adbe.pkcs7.detached"),
                                        ByteRange=Array([0, 0, 0, 0]), Contents=String(bytes(256))))
    widget = pdf.make_indirect(Dictionary(Type=Name.Annot, Subtype=Name.Widget, FT=Name.Sig, T=String("Unterschrift"), V=wert,
                                          F=132, Rect=Array([0, 0, 0, 0]), P=pdf.pages[0].obj))
    seite = pdf.pages[0].obj
    seite.Annots = Array([*seite.get("/Annots", []), widget])
    if "/AcroForm" not in pdf.Root:
        pdf.Root.AcroForm = Dictionary(Fields=Array())
    pdf.Root.AcroForm.Fields.append(widget)
    pdf.Root.AcroForm.SigFlags = 3


def fodt():
    """Ein Textdokument mit zwei ausgefüllten Feldern, das zweite schreibgeschützt. LibreOffice macht daraus das Formular."""
    felder = [("Kirschholz", "false"), ("Ahornweg", "true")]
    formular = "".join(f'<form:text form:name="f{n}" form:id="c{n}" form:readonly="{schutz}" form:current-value="{wert}" '
                       f'form:value="{wert}"/>' for n, (wert, schutz) in enumerate(felder))
    rahmen = "".join(f'<text:p><draw:control draw:control="c{n}" text:anchor-type="as-char" svg:width="8cm" svg:height="0.8cm"/>'
                     "</text:p>" for n in range(len(felder)))
    text = "".join(f"<text:p>{zeile}</text:p>" for zeile in anschreiben("Lindenblatt"))
    raeume = " ".join(f'xmlns:{kurz}="urn:oasis:names:tc:opendocument:xmlns:{lang}:1.0"' for kurz, lang in (
        ("office", "office"), ("text", "text"), ("form", "form"), ("draw", "drawing"), ("svg", "svg-compatible")))
    return (f'<?xml version="1.0" encoding="UTF-8"?><office:document {raeume} office:version="1.2" '
            'office:mimetype="application/vnd.oasis.opendocument.text"><office:body><office:text>'
            f"<office:forms><form:form>{formular}</form:form></office:forms>{text}{rahmen}"
            "</office:text></office:body></office:document>").encode()


def baue(art):
    if art == "gemischt.pdf":
        return seiten(anschreiben("Birkenhof"), "Schornsteinpruefung")
    if art == "formular.pdf":
        pdf = seiten(anschreiben("Ulmenhof"), "Dachrinnenreinigung")
        feld(pdf, "Zitronenbaum", 0, True, 0)
        feld(pdf, "Holunderweg", 1, True, 1)
    elif art == "ohnedarstellung.pdf":
        pdf = seiten(anschreiben("Eschenhof"), "Kellerabdichtung")
        feld(pdf, "Wacholder", 0, False, 0)
    elif art == "signiert.pdf":
        pdf = seiten(anschreiben("Erlenhof"), "Heizkesseltausch")
        feld(pdf, "Sanddorn", 1, True, 0)
        unterschreiben(pdf)
    elif art == "geschuetzt.pdf":
        pdf = seiten(anschreiben("Pappelhof"), "Fensteranstrich")
    else:
        raise SystemExit(f"unbekannte Art: {art}")
    return pdf


if sys.argv[1] == "formular.fodt":
    sys.stdout.buffer.write(fodt())
else:
    ziel = io.BytesIO()
    # Wie bei manchen Rechnungen und Kontoauszügen: ohne Kennwort zu öffnen, aber gegen Änderungen verschlüsselt.
    schutz = pikepdf.Encryption(owner="erfunden", user="", allow=pikepdf.Permissions(modify_other=False, extract=False))
    baue(sys.argv[1]).save(ziel, encryption=schutz if sys.argv[1] == "geschuetzt.pdf" else False)
    sys.stdout.buffer.write(ziel.getvalue())
