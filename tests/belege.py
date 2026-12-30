"""Zehn erfundene Belege. Läuft im Paperless-Container, der alle nötigen Bausteine mitbringt.

belege.py erzeugen    schreibt sie als tar in die Ausgabe
belege.py einordnen   trägt bei den eingelesenen Belegen Tags, Typ, Datum und Felder ein (nach ordnung.sh)
Alle Namen, Nummern und Beträge sind ausgedacht.
"""

import io
import os
import sys
import tarfile
from datetime import date

# Datei, Typ, Tags, Felder, Zeilen. PDF mit „scan“ im Namen, PNG und JPG haben keine Textebene.
BELEGE = [
    ("2025-03 Heizungswartung scan.pdf", "Rechnung", ["Haus", "Steuer"],
     {"Steuerjahr": 2025, "Steuerkategorie": "Handwerker und Haushaltshilfe", "Betrag": "238.00", "Lohnanteil": "142.80",
      "Zahlungsdatum": "2025-03-21", "Zahlungsart": "Überweisung"},
     ["Musterfirma Wärmetechnik", "Rechnung vom 14.03.2025", "Wartung der Gastherme", "Lohnanteil 142,80 EUR",
      "Gesamtbetrag 238,00 EUR", "Zahlbar per Überweisung"]),
    ("Schornstein 2025.png", "Rechnung", ["Haus", "Steuer"],
     {"Steuerjahr": 2025, "Steuerkategorie": "Handwerker und Haushaltshilfe", "Betrag": "64.26", "Lohnanteil": "64.26",
      "Zahlungsdatum": "2025-02-10", "Zahlungsart": "Lastschrift"},
     ["Schornsteinfeger Beispiel", "Rechnung vom 03.02.2025", "Abgasmessung und Kehrarbeiten", "Gesamtbetrag 64,26 EUR"]),
    ("Dachreparatur.pdf", "Rechnung", ["Haus", "Steuer"],
     {"Steuerjahr": 2025, "Steuerkategorie": "Handwerker und Haushaltshilfe", "Betrag": "1190.00", "Lohnanteil": "714.00",
      "Zahlungsdatum": "2025-10-02", "Zahlungsart": "Überweisung"},
     ["Dachdeckerei Probe", "Rechnung vom 18.09.2025", "Dachrinne erneuert, Ziegel ersetzt", "Arbeitskosten 714,00 EUR",
      "Gesamtbetrag 1.190,00 EUR"]),
    ("Spendenbescheinigung 2025.pdf", "Bescheinigung", ["Steuer"],
     {"Steuerjahr": 2025, "Steuerkategorie": "Spenden", "Betrag": "150.00", "Zahlungsdatum": "2025-12-05",
      "Zahlungsart": "Überweisung"},
     ["Verein Musterwald", "Zuwendungsbestätigung", "Geldspende vom 05.12.2025", "Betrag 150,00 EUR"]),
    ("Haftpflicht Beitrag.pdf", "Rechnung", ["Steuer"],
     {"Steuerjahr": 2025, "Steuerkategorie": "Versicherung und Vorsorge", "Betrag": "71.40", "Zahlungsdatum": "2025-01-02",
      "Zahlungsart": "Lastschrift"},
     ["Beispiel Versicherung", "Beitragsrechnung vom 02.01.2025", "Privathaftpflicht", "Jahresbeitrag 71,40 EUR"]),
    ("Lohnsteuerbescheinigung.pdf", "Bescheinigung", ["Steuer"],
     {"Steuerjahr": 2025, "Steuerkategorie": "Einkommen und Lohn", "Betrag": "48000.00"},
     ["Musterbetrieb", "Ausdruck der elektronischen Lohnsteuerbescheinigung", "Kalenderjahr 2025",
      "Bruttoarbeitslohn 48.000,00 EUR"]),
    ("Steuerbescheid scan.pdf", "Bescheid", ["Steuer"],
     {"Steuerjahr": 2024, "Steuerkategorie": "Sonstiges oder unklar", "Betrag": "312.55", "Frist": "2025-09-15"},
     ["Finanzamt Musterstadt", "Bescheid für 2024 über Einkommensteuer", "Datum 12.08.2025", "Erstattung 312,55 EUR",
      "Einspruch möglich bis 15.09.2025"]),
    ("Zahnarzt.jpg", "Rechnung", ["Steuer"],
     {"Steuerjahr": 2025, "Steuerkategorie": "Gesundheit", "Betrag": "89.90", "Zahlungsdatum": "2025-06-30",
      "Zahlungsart": "Karte"},
     ["Zahnarztpraxis Beispiel", "Rechnung vom 11.06.2025", "Professionelle Zahnreinigung", "Gesamtbetrag 89,90 EUR"]),
    ("Stromvertrag.pdf", "Vertrag", ["Haus"], {"Frist": "2026-11-30"},
     ["Stadtwerke Musterstadt", "Liefervertrag Ökostrom vom 01.12.2025", "Arbeitspreis 31,20 Cent je Kilowattstunde",
      "Kündigung bis 30.11.2026"]),
    ("Rauchmelder scan.pdf", "Wartungsprotokoll", ["Haus"], {},
     ["Prüfdienst Beispiel", "Wartungsprotokoll vom 07.11.2025", "Acht Rauchwarnmelder geprüft", "Keine Mängel"]),
]
TAGE = {"Heizungswartung": "2025-03-14", "Schornstein": "2025-02-03", "Dachreparatur": "2025-09-18", "Spenden": "2025-12-05",
        "Haftpflicht": "2025-01-02", "Lohnsteuer": "2025-12-31", "Steuerbescheid": "2025-08-12", "Zahnarzt": "2025-06-11",
        "Stromvertrag": "2025-12-01", "Rauchmelder": "2025-11-07"}
SCHRIFT = "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf"


def bild(zeilen):
    from PIL import Image, ImageDraw, ImageFont

    seite = Image.new("L", (1654, 2339), 255)
    schrift = ImageFont.truetype(SCHRIFT, 44)
    for nummer, zeile in enumerate(zeilen):
        ImageDraw.Draw(seite).text((150, 200 + nummer * 110), zeile, font=schrift, fill=0)
    return seite


def inhalt(name, zeilen):
    ausgabe = io.BytesIO()
    if name.endswith(".pdf") and "scan" not in name:
        from fpdf import FPDF

        pdf = FPDF()
        pdf.add_font("Liberation", fname=SCHRIFT)
        pdf.set_font("Liberation", size=14)
        pdf.add_page()
        for zeile in zeilen:
            pdf.cell(0, 14, zeile, new_x="LMARGIN", new_y="NEXT")
        ausgabe.write(pdf.output())
    else:
        art = {"pdf": "PDF", "png": "PNG", "jpg": "JPEG"}[name.rsplit(".", 1)[1]]
        bild(zeilen).save(ausgabe, art, **({"resolution": 200} if art == "PDF" else {"dpi": (200, 200)}))
    return ausgabe.getvalue()


def erzeugen():
    with tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as archiv:
        for name, _, _, _, zeilen in BELEGE:
            daten = inhalt(name, zeilen)
            eintrag = tarfile.TarInfo(name)
            eintrag.size = len(daten)
            archiv.addfile(eintrag, io.BytesIO(daten))


def einordnen():
    import django

    os.environ.setdefault("DJANGO_SETTINGS_MODULE", "paperless.settings")
    django.setup()
    from documents.models import CustomField, CustomFieldInstance, Document, DocumentType, Tag

    for name, typ, tags, werte, _ in BELEGE:
        beleg = Document.objects.get(original_filename=name)
        beleg.document_type = DocumentType.objects.get(name=typ)
        beleg.created = date.fromisoformat(next(tag for wort, tag in TAGE.items() if wort in name))
        beleg.save()
        beleg.tags.set(Tag.objects.filter(name__in=tags))
        for feldname, wert in werte.items():
            feld = CustomField.objects.get(name=feldname)
            if feld.data_type == "select":
                wert = next(w["id"] for w in feld.extra_data["select_options"] if w["label"] == wert)
            elif feld.data_type == "monetary":
                wert = f"EUR{wert}"
            CustomFieldInstance.objects.update_or_create(
                document=beleg, field=feld, defaults={CustomFieldInstance.get_value_field_name(feld.data_type): wert},
            )


{"erzeugen": erzeugen, "einordnen": einordnen}[sys.argv[1]]()
