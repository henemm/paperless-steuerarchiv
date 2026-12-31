"""Nimmt Belege von importieren.sh entgegen und lässt Paperless sie einlesen. Läuft im Paperless-Container.

Eingelesen wird erst, wenn alle Dateien vollständig angekommen sind. Die Kopien liegen bis dahin
im Arbeitsordner auf dem verschlüsselten Laufwerk.
"""

import fcntl
import hashlib
import os
import shutil
import sys
import time
from pathlib import Path

import django

os.environ.setdefault("DJANGO_SETTINGS_MODULE", "paperless.settings")
django.setup()

from django.conf import settings  # noqa: E402

from documents.data_models import ConsumableDocument, DocumentMetadataOverrides, DocumentSource  # noqa: E402
from documents.models import Document, PaperlessTask  # noqa: E402
from documents.tasks import consume_file  # noqa: E402

EINGABE = sys.stdin.buffer
WARTEZEIT = 1800  # So lange darf ein einzelner Beleg dauern, in Sekunden.


def abbruch(grund):
    sys.exit(f"IMPORT: {grund}")


def kopfzeile():
    zeile = bytearray()
    while (zeichen := EINGABE.read(1)) != b"\0":
        if not zeichen:
            abbruch("Die Übertragung ist abgebrochen, nichts wurde eingelesen")
        zeile += zeichen
    summe, vorgaenger, groesse, name = zeile.decode().split(" ", 3)
    return summe, vorgaenger, int(groesse), name


def empfange(ordner):
    """Legt jede Datei unter ihrem Namen in einen eigenen Unterordner, gleiche Namen stören sich so nicht."""
    belege = []
    for nummer in range(int(EINGABE.readline())):
        summe, vorgaenger, rest, name = kopfzeile()
        # Kopie, durchsuchbare Fassung und Export brauchen zusammen etwa das Dreifache.
        if shutil.disk_usage(ordner).free < 3 * rest + 500_000_000:
            abbruch("Auf dem Laufwerk ist zu wenig Platz, nichts wurde eingelesen")
        ziel = ordner / str(nummer) / Path(name).name
        ziel.parent.mkdir()
        rechner = hashlib.sha256()
        with ziel.open("wb") as datei:
            while rest and (stueck := EINGABE.read(min(rest, 1 << 20))):
                datei.write(stueck)
                rechner.update(stueck)
                rest -= len(stueck)
        if rest or rechner.hexdigest() != summe:
            abbruch(f"{name} kam unvollständig an oder wurde währenddessen verändert, nichts wurde eingelesen")
        belege.append((name, ziel, vorgaenger))
    return belege


def dokument_zu(summe):
    """Nummer des Dokuments, zu dem diese Fassung gehört. Unbekannt oder im Papierkorb: None, es wird ein eigenes."""
    # Auch eine einzeln gelöschte Fassung nennt noch ihr Dokument.
    nummern = [fassung.root_document_id or fassung.pk for fassung in Document.global_objects.filter(checksum=summe)]
    return Document.objects.filter(pk__in=nummern).values_list("pk", flat=True).first()


def stelle_an(ziel, vorgaenger):
    return consume_file.apply_async(
        kwargs={
            "input_doc": ConsumableDocument(source=DocumentSource.ConsumeFolder, original_file=ziel, root_document_id=dokument_zu(vorgaenger)),
            "overrides": DocumentMetadataOverrides(filename=ziel.name),
        },
        headers={"trigger_source": PaperlessTask.TriggerSource.FOLDER_CONSUME},
    ).id


def ergebnis(kennung):
    """Wartet auf Paperless und gibt Ausgang und Erläuterung zurück."""
    ende = time.monotonic() + WARTEZEIT
    while time.monotonic() < ende:
        aufgabe = PaperlessTask.objects.filter(task_id=kennung).first()
        if aufgabe and aufgabe.status in PaperlessTask.COMPLETE_STATUSES:
            daten = aufgabe.result_data or {}
            if "document_id" in daten:
                return "eingelesen", ""
            if "duplicate_of" in daten:
                titel = Document.global_objects.get(pk=daten["duplicate_of"]).title
                ort = ", liegt im Papierkorb" if daten.get("duplicate_in_trash") else ""
                return "schon vorhanden", f" (als „{titel}“{ort})"
            return "gescheitert", f": {daten.get('error_message') or daten.get('reason') or aufgabe.status}"
        time.sleep(1)
    abbruch("Paperless kommt nicht voran. Was noch wartet, liest es später ein; danach den Import wiederholen")


settings.SCRATCH_DIR.mkdir(parents=True, exist_ok=True)
sperre = (settings.SCRATCH_DIR / "import.sperre").open("w")
try:
    fcntl.flock(sperre, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    abbruch("Es läuft schon ein Import")

ordner = settings.SCRATCH_DIR / "import"
offen = PaperlessTask.objects.filter(task_type=PaperlessTask.TaskType.CONSUME_FILE).exclude(
    status__in=PaperlessTask.COMPLETE_STATUSES,
)
if ordner.exists() and offen.exists():
    abbruch("Paperless liest noch Belege aus einem früheren Import. Später noch einmal versuchen")
# Reste eines abgebrochenen Imports.
shutil.rmtree(ordner, ignore_errors=True)
ordner.mkdir()
try:
    belege = empfange(ordner)
except BaseException:
    shutil.rmtree(ordner)
    raise

aufgaben = [(name, stelle_an(ziel, vorgaenger)) for name, ziel, vorgaenger in belege]
zaehler = {"eingelesen": 0, "schon vorhanden": 0, "gescheitert": 0}
for name, kennung in aufgaben:
    ausgang, zusatz = ergebnis(kennung)
    zaehler[ausgang] += 1
    print(f"{ausgang}: {name}{zusatz}", flush=True)
shutil.rmtree(ordner)
print("Ergebnis: " + ", ".join(f"{anzahl} {ausgang}" for ausgang, anzahl in zaehler.items()))
sys.exit(1 if zaehler["gescheitert"] else 0)
