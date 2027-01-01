"""Sperre für die beiden Konten von Claude. Läuft in Paperless selbst, eingebunden über PAPERLESS_APPS.

Wer in Paperless Belege ändern darf, darf dort auch den erkannten Text überschreiben, Seiten entfernen und neue
Fassungen hochladen. Deshalb gilt für diese Konten zusätzlich eine feste Liste: Was nicht darauf steht, ist verboten.
Andere Konten sind nicht betroffen.
Daneben, für alle: datum_aus_dem_inhalt() und gemeinsam_anlegen(). Beide hängen an Innereien von Paperless, es startet deshalb nur mit der geprüften Version.
"""

import re
from contextlib import ExitStack, suppress

from django.apps import AppConfig
from django.core.exceptions import ImproperlyConfigured

# Gilt auch für einordnen/apps.py. Vor dem Ändern: tests/test_konten.sh und tests/test_einordnen.sh mit der neuen Version bestehen.
VERSION = "3.6.3"
LESEN, PFLEGEN = "claude-lesen", "claude-pflegen"
# Die Gruppe der Alltagskonten, angelegt von scripts/konten.py.
ALLTAG = "alltag"
# Die Felder, angelegt von scripts/ordnung.py.
GEPRUEFT = "geprüft"
HINWEIS, ANTWORT = "Hinweis an Claude", "Antwort von Claude"

# Nur GET. Bewusst ohne Verlauf, Freigabelinks, Papierkorb, Profil (nennt den Zugangsschlüssel) und Einstellungen.
LESBAR = re.compile(
    r"/api/(documents/((?P<beleg>[0-9]+)/((metadata|preview|thumb|download|notes)/)?)?"
    r"|(tags|document_types|custom_fields|correspondents|storage_paths)/([0-9]+/)?"
    r"|statistics/)",
)
# Nur PATCH, nur einzeln: Die Sammelbearbeitung läuft im Hintergrund und könnte alle Belege auf einmal treffen.
AENDERBAR = re.compile(r"/api/documents/(?P<beleg>[0-9]+)/")


def konto_art(user):
    """LESEN, PFLEGEN oder None für alle anderen. Die Gruppe zählt mit, damit Umbenennen die Sperre nicht aufhebt."""
    if not user.is_authenticated:
        return None
    if user.username in (LESEN, PFLEGEN):
        return user.username
    # Sonst sperrte sich aus, wer sich als Verwalter selbst in eine der Gruppen setzt.
    if user.is_superuser:
        return None
    gruppen = set(user.groups.filter(name__in=(LESEN, PFLEGEN)).values_list("name", flat=True))
    return PFLEGEN if PFLEGEN in gruppen else LESEN if gruppen else None


def nur_tags_und_felder(daten):
    # Formulare kämen als anderer Typ an und sind damit auch abgelehnt.
    return (
        type(daten) is dict
        and bool(daten)
        and daten.keys() <= {"tags", "custom_fields"}
        and all(
            type(feld) is dict and feld.keys() == {"field", "value"} and type(feld["field"]) is int
            for feld in _liste(daten.get("custom_fields", []))
        )
    )


def _liste(wert):
    return wert if type(wert) is list else [None]


def ablauf_reagiert():
    """Ein Ablauf könnte auf einen gesetzten Tag hin löschen, Inhalte ändern oder Rechte vergeben."""
    from documents.models import WorkflowAction, WorkflowTrigger

    arten = WorkflowTrigger.WorkflowTriggerType
    return (
        WorkflowAction.objects.filter(
            workflows__enabled=True,
            workflows__triggers__type__in=(arten.DOCUMENT_UPDATED, arten.SCHEDULED),
        )
        .exclude(type=WorkflowAction.WorkflowActionType.EMAIL)
        .exists()
    )


def pruefe_felder(beleg, felder):
    """Paperless löscht Felder, die in der Liste fehlen, ohne Eintrag im Verlauf. Verweise ändern auch den anderen Beleg."""
    from documents.models import CustomField, CustomFieldInstance, Document
    from rest_framework.exceptions import PermissionDenied

    # Bis gespeichert ist, ändert niemand sonst die Felder. Erst der Beleg, dann die Zeilen: dieselbe Reihenfolge wie beim Einordnen.
    list(Document.objects.select_for_update(of=("self",)).filter(pk=beleg))
    zeilen = CustomFieldInstance.objects.select_for_update(of=("self",)).filter(document_id=beleg)
    vorhanden = {eintrag.field_id: eintrag for eintrag in zeilen}
    neu = {feld["field"]: feld["value"] for feld in felder}
    if len(neu) != len(felder) or not vorhanden.keys() <= neu.keys():
        raise PermissionDenied("Immer alle Felder des Belegs mitsenden, jedes einmal: Fehlende würde Paperless löschen.")
    for nummer in CustomField.objects.filter(pk__in=neu, data_type=CustomField.FieldDataType.DOCUMENTLINK).values_list("pk", flat=True):
        if nummer not in vorhanden or repr(vorhanden[nummer].value) != repr(neu[nummer]):
            raise PermissionDenied("Verweise auf andere Belege darf dieses Konto nicht ändern.")
    for nummer in CustomField.objects.filter(pk__in=neu, name__iexact=GEPRUEFT).values_list("pk", flat=True):
        # Typstreng, denn Paperless nimmt auch „true“ oder 1 als gesetzt.
        erlaubt = (repr(vorhanden[nummer].value),) if nummer in vorhanden else ("False", "None")
        if repr(neu[nummer]) not in erlaubt:
            raise PermissionDenied("„geprüft“ setzt und nimmt nur ein Mensch. Bitte so mitsenden, wie es am Beleg steht.")
    for name in (HINWEIS, ANTWORT):
        for nummer in CustomField.objects.filter(pk__in=neu, name__iexact=name).values_list("pk", flat=True):
            erlaubt = (repr(vorhanden[nummer].value),) if nummer in vorhanden else ("None", "''")
            if repr(neu[nummer]) not in erlaubt:
                raise PermissionDenied(f"„{name}“ ändert dieses Konto nicht. Bitte so mitsenden, wie es am Beleg steht.")


def ist_fassung(beleg, nummer):
    """Nur schlichte Ziffern: Paperless versteht auch „+4“ oder leer und liefert dann, was hier nicht geprüft wäre."""
    from django.db.models import Q
    from documents.models import Document

    return bool(re.fullmatch("[0-9]{1,9}", nummer)) and Document.global_objects.filter(
        Q(pk=beleg) | Q(root_document_id=beleg), pk=nummer, deleted_at__isnull=True,
    ).exists()


def nur_json(request):
    """Die Ansicht für Browser enthält Formulare mit den Namen anderer Konten."""
    from rest_framework.renderers import JSONRenderer

    if getattr(getattr(request, "accepted_renderer", None), "format", None) == "api":
        request.accepted_renderer, request.accepted_media_type = JSONRenderer(), JSONRenderer.media_type


def pruefe(request):
    from django.db.models import Q
    from documents.models import Document
    from rest_framework.exceptions import PermissionDenied

    art = konto_art(request.user)
    if art is None:
        return
    nur_json(request)
    if request.method == "GET" and (ziel := LESBAR.fullmatch(request.path_info)):
        # Paperless gibt Dateien auch aus dem Papierkorb heraus, mit „version“ sogar gelöschte Fassungen.
        beleg, fassungen = ziel["beleg"], request.query_params.getlist("version")
        geloescht = Q(deleted_at__isnull=False) | Q(root_document__deleted_at__isnull=False)
        if beleg and Document.global_objects.filter(geloescht, pk=beleg).exists():
            raise PermissionDenied("Dieser Beleg liegt im Papierkorb.")
        if fassungen and not (beleg and len(fassungen) == 1 and ist_fassung(beleg, fassungen[0])):
            raise PermissionDenied("Diese Fassung gibt es bei diesem Beleg nicht.")
        return
    if (
        art != PFLEGEN
        or request.method != "PATCH"
        or not (ziel := AENDERBAR.fullmatch(request.path_info))
        # „version“ träfe eine andere Fassung.
        or not request.query_params.keys() <= {"fields"}
        or not nur_tags_und_felder(request.data)
    ):
        raise PermissionDenied("Dieses Konto darf das nicht.")
    # „fields“ kürzt die Antwort, aber auch, was Paperless speichert, und zwar ohne Fehlermeldung.
    antwort = request.query_params.get("fields")
    if antwort and not request.data.keys() <= set(antwort.split(",")):
        raise PermissionDenied("„fields“ muss die geänderten Angaben enthalten, sonst speichert Paperless sie nicht.")
    if "custom_fields" in request.data:
        from django.db import transaction

        # Endet erst nach dem Speichern, siehe dispatch unten. Sonst wäre die Sperre der Zeilen sofort wieder weg.
        request._request.bis_zum_ende.enter_context(transaction.atomic())
        pruefe_felder(ziel["beleg"], request.data["custom_fields"])
    if ablauf_reagiert():
        raise PermissionDenied("Gesperrt, solange ein Arbeitsablauf auf geänderte Belege reagiert oder nach Zeitplan läuft.")


def datum_aus_dem_inhalt():
    """Bei Tabellen und Office-Dateien nähme Paperless das Erstelldatum der Datei, das eine kopierte Vorlage behält.
    Deshalb zählt zuerst ein Datum aus Name oder Text, wie bei allen anderen Belegen. Nur ohne Fund gilt das der Datei."""
    from documents.plugins.date_parsing import get_date_parser
    from paperless.parsers.tika import TikaDocumentParser

    lesen = TikaDocumentParser.parse

    def parse(self, document_path, mime_type, **kwargs):
        lesen(self, document_path, mime_type, **kwargs)
        with get_date_parser() as suche:
            self._date = next(suche.parse(document_path.name, self.get_text()), None) or self._date

    TikaDocumentParser.parse = parse


def gemeinsam_anlegen():
    """Gibt es Alltagskonten, bleiben neue Tags, Absender, Dokumenttypen, Speicherpfade und Ansichten ohne Besitzer:
    Sonst sähe sie nur, wer sie angelegt hat. Um die Belege selbst kümmert sich ein Arbeitsablauf."""
    from django.contrib.auth.models import Group
    from documents.models import Correspondent, DocumentType, SavedView, StoragePath, Tag
    from documents.serialisers import OwnedObjectSerializer

    pruefen = OwnedObjectSerializer.validate_unique_together

    def validate_unique_together(self, validated_data, instance=None):
        arten = (Correspondent, DocumentType, SavedView, StoragePath, Tag)
        if instance is None and self.Meta.model in arten and Group.objects.filter(name=ALLTAG).exists():
            # Dasselbe Verzeichnis, das danach gespeichert wird. Vor der Prüfung, damit ein doppelter Name eine Meldung gibt.
            validated_data["owner"] = None
        pruefen(self, validated_data, instance)

    OwnedObjectSerializer.validate_unique_together = validate_unique_together


class Sperre(AppConfig):
    name = "steuerarchiv_sperre"

    def ready(self):
        from django.contrib.auth.backends import ModelBackend
        from paperless.version import __full_version_str__
        from rest_framework.exceptions import AuthenticationFailed
        from rest_framework.views import APIView

        if __full_version_str__ != VERSION:
            raise ImproperlyConfigured(
                f"Die Sperre für die Konten von Claude ist für Paperless {VERSION} geprüft, hier läuft {__full_version_str__}.",
            )

        # Kennwort und Sitzung: Oberfläche, Verwaltung und WebSocket fragen alle hier nach, auch bei bestehender Sitzung.
        darf_anmelden = ModelBackend.user_can_authenticate
        ModelBackend.user_can_authenticate = lambda self, user: darf_anmelden(self, user) and konto_art(user) is None

        # Zugangsschlüssel: gibt es nur in der Schnittstelle, und dort läuft jeder Aufruf hier durch.
        vorher = APIView.initial

        def initial(self, request, *args, **kwargs):
            try:
                vorher(self, request, *args, **kwargs)
            except Exception:
                # Auch Fehlerseiten enthalten die Formulare. Ein ungültiger Schlüssel gehört zu keinem Konto.
                with suppress(AuthenticationFailed):
                    if konto_art(request.user) is not None:
                        nur_json(request)
                raise
            pruefe(request)

        APIView.initial = initial

        verteile = APIView.dispatch

        def dispatch(self, request, *args, **kwargs):
            with ExitStack() as request.bis_zum_ende:
                return verteile(self, request, *args, **kwargs)

        APIView.dispatch = dispatch

        datum_aus_dem_inhalt()
        gemeinsam_anlegen()
