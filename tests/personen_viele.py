"""Legt für tests/test_vorschlaege.sh 400 erfundene Belege mit Steuerkategorie an. Läuft im Container über manage.py shell.

Sie entstehen direkt in der Datenbank, denn eingelesen brauchten sie Stunden. Jedes zweite Mal hat ein Mensch die Felder
gefüllt: Der Nachtrag sieht im Verlauf nach, und der wird dadurch so lang wie in einem benutzten Archiv.
"""

import hashlib
from contextlib import nullcontext
from datetime import date

from auditlog.context import set_actor
from django.contrib.auth.models import User
from django.db import transaction

from documents.models import CustomField, CustomFieldInstance, Document, Note
from steuerarchiv_steuerfelder import apps

HANDWERK = "Handwerker und Haushaltshilfe"
# Kennwort: Anzahl, Steuerkategorie und Empfänger auf dem Beleg
GRUPPEN = {
    "LISTE": (160, "Spenden", "Tom Beispiel"), "EINIG": (110, HANDWERK, "Tom Beispiel"), "CLAUDE": (60, HANDWERK, ""),
    "NIEMAND": (30, HANDWERK, ""), "STREIT": (20, HANDWERK, "Tom Beispiel"), "GEPRUEFT": (10, HANDWERK, "Tom Beispiel"),
    "GELEERT": (10, HANDWERK, "Tom Beispiel")}
ZEILEN = "\n".join(f"Position {n}: Wartung der Anlage, Arbeitszeit und Anfahrt, 12,00 EUR" for n in range(1, 46))

felder = {f.name: f for f in CustomField.objects.all()}
mensch = User.objects.get(username="test")


def setze(beleg, name, wert):
    feld = felder[name]
    spalte = CustomFieldInstance.get_value_field_name(feld.data_type)
    return CustomFieldInstance.objects.create(document=beleg, field=feld, **{spalte: wert}), spalte


def lege_an(nummer, gruppe, fach, name):
    text = f"KENNWORTVIELE{gruppe}\n{name}\nRechnung {nummer}\n{ZEILEN}\nRechnungsbetrag 540,00 EUR"
    beleg = Document.objects.create(
        title=f"Titel {nummer}", content=text, mime_type="text/plain", created=date(2025, 3, 14),
        checksum=hashlib.sha256(text.encode()).hexdigest())
    with set_actor(mensch) if nummer % 2 else nullcontext():
        setze(beleg, "Betrag", "EUR540.00")
        setze(beleg, "Zahlungsdatum", date(2025, 3, 20))
        setze(beleg, "Steuerjahr", 2025)
        setze(beleg, "Steuerkategorie", apps.auswahl(felder["Steuerkategorie"])[fach])
        setze(beleg, "geprüft", gruppe == "GEPRUEFT")
    if gruppe == "GELEERT":
        with set_actor(mensch):
            zeile, spalte = setze(beleg, "Person", apps.auswahl(felder["Person"])["Erika"])
            setattr(zeile, spalte, None)
            zeile.save()
    for notiz in (f"{apps.EINGEORDNET}gelesen.", f"{apps.NOTIZ}gelesen, nichts Auffälliges."):
        Note.objects.create(document=beleg, note=notiz)


# Gemischt, damit Belege mit und ohne Frage an Claude aufeinander folgen.
reihe = sorted((n / anzahl, gruppe) for gruppe, (anzahl, *_) in GRUPPEN.items() for n in range(anzahl))
with transaction.atomic():
    for nummer, (_, gruppe) in enumerate(reihe):
        lege_an(nummer, gruppe, *GRUPPEN[gruppe][1:])
print(len(reihe))
