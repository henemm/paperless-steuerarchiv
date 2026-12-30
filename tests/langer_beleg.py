"""Schreibt einen erfundenen Beleg mit 20 Seiten ohne Textebene als PDF in die Ausgabe. Läuft im Paperless-Container.

Die Texterkennung braucht dafür lange genug, um mittendrin anzuhalten.
"""

import io
import sys

from PIL import Image, ImageDraw, ImageFont

schrift = ImageFont.truetype("LiberationSans-Regular.ttf", 32)
seiten = []
for nummer in range(20):
    bild = Image.new("L", (1654, 2339), 255)
    for zeile in range(40):
        ImageDraw.Draw(bild).text((100, 80 + zeile * 54), f"Wartungsvertrag Musterfirma Seite {nummer} Zeile {zeile}", font=schrift, fill=0)
    seiten.append(bild)
# Pillow kann ein PDF nicht in eine Pipe schreiben.
pdf = io.BytesIO()
seiten[0].save(pdf, format="PDF", save_all=True, append_images=seiten[1:], resolution=200)
sys.stdout.buffer.write(pdf.getvalue())
