"""Nachgebauter Anbieter für die Bankverbindung, mit erfundenen Umsätzen. Prüft jede Unterschrift wie das Original."""

import base64
import json
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qsl, urlsplit


def umsatz(tag, betrag, text="", kennung=None, status="BOOK", richtung="DBIT", **mehr):
    return {"entry_reference": kennung, "transaction_amount": {"currency": "EUR", "amount": betrag}, "creditor": {"name": "Muster GmbH"},
            "debtor": None, "credit_debit_indicator": richtung, "status": status, "booking_date": tag,
            "remittance_information": [text], **mehr}


class Anbieter:
    def __init__(self, oeffentlich, app):
        self.oeffentlich, self.app = oeffentlich, app
        self.umsaetze = {}  # uid -> Liste, wie die Bank sie gerade liefert
        self.seite = 100
        self.leere_seite = False  # eine leere Seite mitten in der Liste, wie es die Doku beschreibt
        self.stoerungen = {}  # Nummer des Aufrufs seit leere() -> (Status, Körper, Kopfzeilen)
        self.waehrend = {}  # Nummer des Aufrufs -> was während der Antwort noch geschieht
        self.aufrufe = []
        self.banken = [{"name": "Andere Bank", "country": "DE", "maximum_consent_validity": 60}, {"name": "Musterbank", "country": "DE", "maximum_consent_validity": 180 * 86400}]
        self.wunsch = None  # Inhalt der letzten Anmeldung
        self.ziel = "https://bank.example/bestaetigen?vorgang=1"
        self.sitzungen = {}  # Code nach der Rückkehr -> Antwort, jeder gilt einmal
        aussen = self

        class Antwort(BaseHTTPRequestHandler):
            def do_GET(self):
                inhalt = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
                status, koerper, koepfe = aussen.antworte(self.command, urlsplit(self.path), self.headers, inhalt)
                daten = koerper if isinstance(koerper, bytes) else json.dumps(koerper).encode()
                self.send_response(status)
                for name, wert in {**koepfe, "Content-Length": str(len(daten))}.items():
                    self.send_header(name, wert)
                self.end_headers()
                self.wfile.write(daten)

            do_POST = do_DELETE = do_GET

            def log_message(self, *_):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Antwort)
        self.adresse = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def leere(self):
        self.aufrufe, self.stoerungen, self.waehrend = [], {}, {}

    def ausweis_gilt(self, kopf):
        try:
            text, unterschrift = kopf.removeprefix("Bearer ").rsplit(".", 1)
            lies = lambda teil: base64.urlsafe_b64decode(teil + "=" * (-len(teil) % 4))
            oben, inhalt = (json.loads(lies(teil)) for teil in text.split("."))
        except ValueError:
            return False
        with tempfile.NamedTemporaryFile() as datei:
            datei.write(lies(unterschrift))
            datei.flush()
            echt = subprocess.run(["openssl", "dgst", "-sha256", "-verify", self.oeffentlich, "-signature", datei.name],
                                  input=text.encode(), capture_output=True).returncode == 0
        return (echt and oben == {"typ": "JWT", "alg": "RS256", "kid": self.app} and inhalt["iss"] == "enablebanking.com"
                and inhalt["aud"] == "api.enablebanking.com" and inhalt["iat"] <= time.time() < inhalt["exp"] <= inhalt["iat"] + 86400)

    def antworte(self, methode, ziel, koepfe, inhalt):
        fragen = dict(parse_qsl(ziel.query))
        self.aufrufe.append((methode, ziel.path, fragen))
        if not self.ausweis_gilt(koepfe.get("Authorization", "")):
            return 401, {"error": "UNAUTHORIZED_ACCESS"}, {}
        self.waehrend.get(len(self.aufrufe), lambda: None)()
        if len(self.aufrufe) in self.stoerungen:
            return self.stoerungen[len(self.aufrufe)]
        teile = ziel.path.strip("/").split("/")
        if (methode, ziel.path) == ("GET", "/aspsps"):
            return 200, {"aspsps": [b for b in self.banken if not isinstance(b, dict) or b["country"] == fragen["country"]]}, {}
        if (methode, ziel.path) == ("POST", "/auth"):
            self.wunsch = inhalt
            return 200, {"url": self.ziel, "authorization_id": "vorgang-1", "psu_id_hash": "x"}, {}
        if (methode, ziel.path) == ("POST", "/sessions"):
            sitzung = self.sitzungen.pop(inhalt["code"], None)
            return (200, sitzung, {}) if sitzung else (422, {"error": "WRONG_AUTHORIZATION_CODE"}, {})
        if methode == "DELETE" and teile[0] == "sessions":
            return 200, {"message": "OK"}, {}
        if methode == "GET" and teile[0] == "accounts" and teile[2:] == ["transactions"] and teile[1] in self.umsaetze:
            return 200, self.blaettere(self.umsaetze[teile[1]], fragen), {}
        return 404, {"error": "ACCOUNT_DOES_NOT_EXIST"}, {}

    def blaettere(self, liste, fragen):
        ab = "" if fragen["strategy"] == "longest" else fragen["date_from"]
        liste = [u for u in liste if not isinstance(u, dict) or (u.get("booking_date") or "9") >= ab]
        seiten = [liste[i:i + self.seite] for i in range(0, len(liste), self.seite)] or [[]]
        if self.leere_seite:
            seiten.insert(1, [])
        nummer = int(fragen.get("continuation_key", "seite-0").removeprefix("seite-"))
        return {"transactions": seiten[nummer], "continuation_key": f"seite-{nummer + 1}" if nummer + 1 < len(seiten) else None}
