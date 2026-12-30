"""Konten und Zugangsschlüssel für Claude. Läuft in Paperless selbst, aufgerufen von konten.sh.

Die Rechte hier sind die erste Schicht, die Sperre in sperre/apps.py die zweite.
"""

import os

from django.apps import apps
from django.contrib.auth.models import Group, Permission, User
from django.core.management.base import CommandError
from django.db import transaction

from documents.models import Correspondent, Document, DocumentType, StoragePath, Tag, Workflow, WorkflowAction, WorkflowTrigger
from documents.permissions import set_permissions_for_objects
from documents.search import get_backend
from rest_framework.authtoken.models import Token

LESEN, PFLEGEN = "claude-lesen", "claude-pflegen"
ANSEHEN = ["document", "note", "tag", "documenttype", "correspondent", "storagepath", "customfield"]
RECHTE = {LESEN: [f"view_{art}" for art in ANSEHEN], PFLEGEN: ["change_document"]}
GRUPPEN = {LESEN: [LESEN], PFLEGEN: [LESEN, PFLEGEN]}
ABLAUF = "Neue Belege: für Claude sichtbar"


def einrichten():
    gruppen = {}
    for name, rechte in RECHTE.items():
        gruppen[name], _ = Group.objects.get_or_create(name=name)
        gruppen[name].permissions.set(Permission.objects.filter(content_type__app_label="documents", codename__in=rechte))
    for name, zugehoerig in GRUPPEN.items():
        konto, neu = User.objects.get_or_create(username=name)
        konto.is_staff = konto.is_superuser = False
        if neu or konto.has_usable_password():
            konto.set_unusable_password()
        konto.save()
        konto.user_permissions.clear()
        konto.groups.set(gruppen[g] for g in zugehoerig)
        if neu:
            print(f"neu: {name}")

    # Was jemandem gehört, sehen andere nur mit eigener Freigabe. Vorhandene Freigaben bleiben.
    sehen, aendern = {"groups": [gruppen[LESEN].pk]}, {"groups": [gruppen[PFLEGEN].pk]}
    belege = Document.global_objects.values_list("pk", flat=True)
    set_permissions_for_objects({"view": sehen, "change": aendern}, Document, list(belege), merge=True)
    for modell in (Tag, DocumentType, Correspondent, StoragePath):
        eigene = modell.objects.filter(owner__isnull=False).values_list("pk", flat=True)
        set_permissions_for_objects({"view": sehen}, modell, list(eigene), merge=True)

    # Die Suche hat eigene Kopien der Freigaben, ohne das fände sie Belege mit Besitzer nicht.
    transaction.on_commit(lambda: suche_auffrischen(list(belege)))

    if not Workflow.objects.filter(name__iexact=ABLAUF).exists():
        aktion = WorkflowAction.objects.create(type=WorkflowAction.WorkflowActionType.ASSIGNMENT)
        aktion.assign_view_groups.add(gruppen[LESEN])
        aktion.assign_change_groups.add(gruppen[PFLEGEN])
        ablauf = Workflow.objects.create(name=ABLAUF, order=1, enabled=True)
        ablauf.triggers.add(WorkflowTrigger.objects.create(type=WorkflowTrigger.WorkflowTriggerType.DOCUMENT_ADDED))
        ablauf.actions.add(aktion)
        print(f"neu: {ABLAUF}")
    print("Die Konten sind eingerichtet.")


def suche_auffrischen(belege):
    with get_backend().batch_update() as suche:
        suche.add_or_update_ids(belege)


def konto():
    gefunden = User.objects.filter(username=os.environ["KONTO"]).first()
    if gefunden is None:
        raise CommandError("Das Konto fehlt, zuerst: konten.sh einrichten")
    return gefunden


def schluessel():
    Token.objects.filter(user=konto()).delete()
    print(Token.objects.create(user=konto()).key)


def widerrufen():
    anzahl, _ = Token.objects.filter(user=konto()).delete()
    print("Der Schlüssel gilt nicht mehr." if anzahl else "Es gab keinen Schlüssel.")


if not apps.is_installed("steuerarchiv_sperre"):
    raise CommandError("Paperless läuft ohne die Sperre für diese Konten, zuerst: sudo scripts/dienst.sh einrichten")
with transaction.atomic():
    {"einrichten": einrichten, "schluessel": schluessel, "widerrufen": widerrufen}[os.environ["BEFEHL"]]()
