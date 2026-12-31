"""Zustimmung bei der Bank: beginnen, nach der Rückkehr einlösen, widerrufen."""

import hmac
import json
import os
import re
import secrets
import time
from contextlib import suppress
from datetime import UTC, datetime, timedelta

from ablage import ablage, lies, merke
from anbieter import Stoerung, rufe
from bank import schliesse

URL = os.environ.get("BANK_URL", "").rstrip("/")
BANK, LAND = (os.environ.get(name, "") for name in ("BANK_NAME", "BANK_LAND"))


def taugt(kennung):
    """Kennungen des Anbieters kommen später in die Adresse eines Aufrufs."""
    return isinstance(kennung, str) and re.fullmatch(r"[\w-]{1,64}", kennung, re.ASCII)


def marke_von(db):
    """Ändert sich mit jedem Widerruf. Was davor begonnen hat, darf danach nicht mehr verbinden."""
    return (lies(db, "widerrufe") or 0) + 1


def beginne():
    """Meldet die Bestätigung an und gibt die Adresse zurück, auf der es bei der Bank weitergeht."""
    with ablage() as db:
        marke = marke_von(db)
    banken = rufe("GET", "/aspsps", {"country": LAND}).get("aspsps")
    try:
        dauer = next((b["maximum_consent_validity"] for b in banken if (b["name"], b["country"]) == (BANK, LAND)), None)
    except (KeyError, TypeError):
        raise Stoerung("ANTWORT_UNBRAUCHBAR") from None
    if dauer is None:
        raise Stoerung("BANK_UNBEKANNT")
    if type(dauer) is not int or not 0 < dauer < 10**9:
        raise Stoerung("ANTWORT_UNBRAUCHBAR")
    merkmal = secrets.token_urlsafe(32)
    # Etwas weniger als erlaubt, damit eine abweichende Uhr nicht stört.
    bis = datetime.now(UTC) + timedelta(seconds=dauer - min(3600, dauer // 10))
    ziel = rufe("POST", "/auth", None, {
        "access": {"valid_until": bis.isoformat(timespec="seconds"), "transactions": True, "balances": False},
        "aspsp": {"name": BANK, "country": LAND}, "psu_type": "personal", "language": "de", "state": merkmal, "redirect_url": URL + "/rueckkehr",
    }).get("url")
    if not isinstance(ziel, str) or not re.fullmatch(r"https://[!-~]+", ziel):
        raise Stoerung("ANTWORT_UNBRAUCHBAR")
    with ablage() as db:
        db.execute("BEGIN IMMEDIATE")
        if marke_von(db) != marke:
            raise Stoerung("WIDERRUFEN")
        merke(db, anmeldung={"merkmal": merkmal, "bis": time.time() + 3600}, anmeldefehler=None)
    return ziel


def loese_ein(merkmal):
    """Jede Rückkehr gilt einmal und nur, wenn sie hier begonnen hat. Gibt die Marke für verbinde zurück, sonst None."""
    with ablage() as db:
        db.execute("BEGIN IMMEDIATE")
        anmeldung = lies(db, "anmeldung")
        gilt = bool(anmeldung) and time.time() < anmeldung["bis"] and hmac.compare_digest(anmeldung["merkmal"].encode(), merkmal.encode(errors="replace"))
        if not gilt:
            return None
        merke(db, anmeldung=None)
        return marke_von(db)


def deute_sitzung(antwort):
    try:
        bis = datetime.fromisoformat(antwort["access"]["valid_until"])
        bis = (bis if bis.tzinfo else bis.replace(tzinfo=UTC)).timestamp()
        # Ohne uid ist das Konto für Abrufe gesperrt, die übrigen gehen trotzdem.
        konten = [(k["identification_hash"], k.get("uid") or None, json.dumps(k, ensure_ascii=False)) for k in antwort["accounts"]]
        if bis <= time.time() or not isinstance(antwort["accounts"], list):
            raise ValueError
        if not all(isinstance(kennung, str) and kennung and (uid is None or taugt(uid)) for kennung, uid, _ in konten):
            raise ValueError
    except (KeyError, TypeError, ValueError):
        raise Stoerung("ANTWORT_UNBRAUCHBAR") from None
    if not any(uid for _, uid, _ in konten):
        raise Stoerung("NO_ACCOUNTS_ADDED")
    if len({kennung for kennung, *_ in konten}) < len(konten):
        raise Stoerung("KONTO_DOPPELT")
    return bis, konten


def verbinde(code, marke):
    """Löst den Code der Bank ein. Die neue Zustimmung ersetzt die alte, die Umsätze bleiben."""
    antwort = rufe("POST", "/sessions", None, {"code": code})
    neu, stoerung, bis, konten = antwort.get("session_id"), None, None, []
    if not taugt(neu):
        raise Stoerung("ANTWORT_UNBRAUCHBAR")
    try:
        bis, konten = deute_sitzung(antwort)
    except Stoerung as grund:
        stoerung = grund
    try:
        stoerung = lege_ab(neu, bis, konten, marke, stoerung)
    except Exception:
        # Nicht einmal vormerken ließ sie sich, etwa bei voller Platte. Dann gleich beenden.
        with suppress(Stoerung):
            rufe("DELETE", f"/sessions/{neu}")
        raise
    if stoerung:
        schliesse()
        raise stoerung


def lege_ab(neu, bis, konten, marke, stoerung):
    with ablage() as db:
        db.execute("BEGIN IMMEDIATE")
        if marke_von(db) != marke:
            stoerung = stoerung or Stoerung("WIDERRUFEN")
        # Eine unbrauchbare neue Zustimmung wird beendet, sonst bliebe sie unbemerkt offen.
        alt = (lies(db, "sitzung") or {}).get("id")
        weg = neu if stoerung else alt
        if weg and alt != neu:
            merke(db, schliessen=(lies(db, "schliessen") or []) + [weg])
        if not stoerung:
            merke(db, sitzung={"id": neu, "bis": bis}, stoerung=None, anmeldefehler=None)
            db.execute("UPDATE konten SET uid = NULL")
            # Die Kennung bleibt über jede neue Bestätigung gleich, die uid nicht.
            db.executemany("""INSERT INTO konten VALUES (?, ?, 1, NULL, ?) ON CONFLICT (kennung)
                DO UPDATE SET uid = excluded.uid, historie_offen = 1, roh = excluded.roh""", konten)
    return stoerung


def widerrufe():
    """Trennt die Verbindung. Ab hier wird nichts mehr geholt, auch wenn der Anbieter gerade nicht antwortet."""
    with ablage() as db:
        db.execute("BEGIN IMMEDIATE")
        sitzung = lies(db, "sitzung")
        # Auch eine begonnene Bestätigung gilt nicht mehr, sonst wäre nach der Rückkehr doch wieder verbunden.
        merke(db, anmeldung=None, anmeldefehler=None, widerrufe=marke_von(db))
        if sitzung:
            merke(db, sitzung=None, stoerung=None, schliessen=(lies(db, "schliessen") or []) + [sitzung["id"]])
            db.execute("UPDATE konten SET uid = NULL")
    schliesse()
