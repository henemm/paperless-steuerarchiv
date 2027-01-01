"""Aufrufe bei Enable Banking, nur lesend: Was nicht in ERLAUBT steht, geht nicht hinaus, Zahlungen gehören nicht dazu."""

import base64
import json
import os
import re
import subprocess
import time
import urllib.error
import urllib.request
from http.client import HTTPException
from pathlib import Path
from urllib.parse import urlencode

API = os.environ.get("BANK_API", "https://api.enablebanking.com")
APP = os.environ.get("BANK_APP", "")
# Pausen in Sekunden, bevor ein gestörter Abruf wiederholt wird. Volle Historie gibt es oft nur in der ersten Stunde.
PAUSEN = [int(s) for s in os.environ.get("BANK_PAUSEN", "30 120 480").split()]
SCHLUESSEL = Path("/run/secrets/bank")
GROESSTE_ANTWORT = 30_000_000
ERLAUBT = re.compile(r"GET /aspsps|POST /auth|POST /sessions|DELETE /sessions/[\w-]{1,64}|GET /accounts/[\w-]{1,64}/transactions", re.ASCII)
# Mit diesen Kennungen hilft kein Warten, nur eine neue Bestätigung.
BEENDET = {"EXPIRED_SESSION", "CLOSED_SESSION", "REVOKED_SESSION", "SESSION_DOES_NOT_EXIST"}


class Stoerung(Exception):
    """Trägt nur eine Kennung. Texte des Anbieters könnten Kontodaten nennen und bleiben draußen."""

    def __init__(self, kennung):
        super().__init__(kennung)
        self.kennung = kennung


class KeineUmleitung(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


LEITUNG = urllib.request.build_opener(urllib.request.ProxyHandler({}), KeineUmleitung)


def ausweis():
    def b64(daten):
        return base64.urlsafe_b64encode(daten).rstrip(b"=")
    jetzt = int(time.time())
    kopf = {"typ": "JWT", "alg": "RS256", "kid": APP}
    inhalt = {"iss": "enablebanking.com", "aud": "api.enablebanking.com", "iat": jetzt, "exp": jetzt + 600}
    text = b".".join(b64(json.dumps(teil).encode()) for teil in (kopf, inhalt))
    unterschrift = subprocess.run(["openssl", "dgst", "-sha256", "-sign", str(SCHLUESSEL)], input=text, capture_output=True)
    if unterschrift.returncode:
        raise Stoerung("SCHLUESSEL_UNBRAUCHBAR")
    return (text + b"." + b64(unterschrift.stdout)).decode()


def rufe(methode, pfad, fragen=None, inhalt=None):
    if not ERLAUBT.fullmatch(f"{methode} {pfad}"):
        raise Stoerung("NICHT_ERLAUBT")
    anfrage = urllib.request.Request(
        API + pfad + ("?" + urlencode(fragen) if fragen else ""), method=methode,
        data=None if inhalt is None else json.dumps(inhalt).encode(),
        headers={"Authorization": f"Bearer {ausweis()}", "Content-Type": "application/json", "Accept": "application/json"})
    try:
        with LEITUNG.open(anfrage, timeout=90) as antwort:
            daten = antwort.read(GROESSTE_ANTWORT + 1)
        if len(daten) > GROESSTE_ANTWORT:
            raise Stoerung("ANTWORT_ZU_GROSS")
        # Nur beim Beenden darf die Antwort leer sein. Halbe Zeichen aus abgeschnittenen Texten ließen sich nicht speichern.
        ergebnis = json.loads(daten or (b"{}" if methode == "DELETE" else b""))
        ergebnis = json.loads(json.dumps(ergebnis, ensure_ascii=False).encode(errors="replace"))
    except urllib.error.HTTPError as fehler:
        try:
            kennung = json.loads(fehler.read(100_000))["error"]
        except (ValueError, KeyError, TypeError, OSError, HTTPException):
            kennung = None
        ist_kennung = isinstance(kennung, str) and re.fullmatch("[A-Z_]{1,60}", kennung)
        raise Stoerung(kennung if ist_kennung else f"HTTP_{fehler.code}") from None
    except (OSError, HTTPException):
        raise Stoerung("NETZ") from None
    except ValueError:
        raise Stoerung("ANTWORT_UNBRAUCHBAR") from None
    if not isinstance(ergebnis, dict):
        raise Stoerung("ANTWORT_UNBRAUCHBAR")
    return ergebnis


def rufe_geduldig(*angaben, vorher=lambda: None):
    for pause in [*PAUSEN, None]:
        try:
            vorher()
            return rufe(*angaben)
        except Stoerung as grund:
            if pause is None or not re.fullmatch("NETZ|ASPSP_ERROR|ASPSP_TIMEOUT|HTTP_5..", grund.kennung):
                raise
            # In kleinen Schritten, damit ein Widerruf die Pause beendet.
            for _ in range(pause):
                vorher()
                time.sleep(1)
