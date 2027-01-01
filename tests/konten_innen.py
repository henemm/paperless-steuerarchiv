"""Blick in Paperless für tests/test_konten.sh. Läuft im Container über manage.py shell, die Aufgabe steht in AUFGABE."""

import hashlib
import json
import os
import time
from pathlib import Path

from auditlog.models import LogEntry
from django.conf import settings
from django.contrib.auth import BACKEND_SESSION_KEY, HASH_SESSION_KEY, SESSION_KEY, authenticate
from django.contrib.auth.models import Group, User
from django.contrib.sessions.backends.cached_db import SessionStore
from django.core import serializers
from django.db import transaction
from django.http import HttpRequest
from guardian.models import GroupObjectPermission, UserObjectPermission
from rest_framework.authtoken.models import Token

from documents import models as m


def stand():
    """Alles, was die Konten nicht verändern dürfen. Bei Belegen fehlt nur, was „pflegen“ setzen darf, wenn OHNE_ZUORDNUNG gesetzt ist."""
    fluechtig = {"last_login", "modified"}
    if os.environ.get("OHNE_ZUORDNUNG"):
        fluechtig |= {"tags"}
    arten = [User, Group, Token, GroupObjectPermission, UserObjectPermission, m.Tag, m.DocumentType, m.Correspondent, m.StoragePath,
             m.CustomField, m.Note, m.Workflow, m.WorkflowTrigger, m.WorkflowAction, m.ShareLink, m.SavedView, m.OcrTemplate]
    mengen = [art.objects.all() for art in arten] + [m.Document.global_objects.all()]
    if not os.environ.get("OHNE_ZUORDNUNG"):
        mengen.append(m.CustomFieldInstance.global_objects.all())
    for menge in mengen:
        for eintrag in serializers.serialize("python", menge.order_by("pk")):
            eintrag["fields"] = {k: v for k, v in eintrag["fields"].items() if k not in fluechtig}
            print(json.dumps(eintrag, default=str, sort_keys=True, ensure_ascii=False))
    for datei in sorted(Path(settings.MEDIA_ROOT).rglob("*")):
        if datei.is_file() and datei.suffix != ".lock":
            print(hashlib.sha256(datei.read_bytes()).hexdigest(), datei)


def sitzung():
    """Schiebt für KONTO eine gültige Sitzung unter, als hätte die Anmeldung doch einmal geklappt."""
    konto = User.objects.get(username=os.environ["KONTO"])
    daten = SessionStore()
    daten[SESSION_KEY] = str(konto.pk)
    daten[BACKEND_SESSION_KEY] = os.environ["WEG"]
    daten[HASH_SESSION_KEY] = konto.get_session_auth_hash()
    daten.save()
    print(settings.SESSION_COOKIE_NAME, daten.session_key)


def kennwort():
    """Gibt KONTO ein Kennwort, wie es ein Verwalter versehentlich täte, und meldet, ob die Anmeldung damit ginge."""
    konto = User.objects.get(username=os.environ["KONTO"])
    konto.set_password(os.environ["KENNWORT"])
    konto.save()
    print("ja" if authenticate(HttpRequest(), username=konto.username, password=os.environ["KENNWORT"]) else "nein")


def umbenennen():
    User.objects.filter(username=os.environ["KONTO"]).update(username=os.environ["NEU"])


def urheber():
    """Wer hat BELEG zuletzt geändert, laut Verlauf?"""
    beleg = m.Document.objects.get(pk=os.environ["BELEG"])
    eintraege = [*LogEntry.objects.get_for_object(beleg), *LogEntry.objects.get_for_objects(beleg.custom_fields.all())]
    print(max(eintraege, key=lambda e: e.timestamp).actor)


def mensch_hakt():
    """Ein Mensch setzt an BELEG den Haken FELD und speichert noch nicht fertig, während ein anderer Aufruf kommt."""
    with transaction.atomic():
        zeile = m.CustomFieldInstance.objects.get(document_id=os.environ["BELEG"], field_id=os.environ["FELD"])
        zeile.value_bool = True
        zeile.save(update_fields=["value_bool"])
        print("gesperrt", flush=True)
        time.sleep(15)


{f.__name__: f for f in (stand, sitzung, kennwort, umbenennen, urheber, mensch_hakt)}[os.environ["AUFGABE"]]()
