"""Die Seite zur Bankverbindung: verbinden, Stand sehen, trennen. Sie zeigt nie Umsätze oder Kontonummern."""

import html
import re
import sys
import threading
import time
from datetime import date, datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import anbieter
from ablage import ablage, allein, lies, merke, richte_ein
from anbieter import BEENDET, Stoerung
from bank import abrufen
from zustimmung import BANK, URL, beginne, loese_ein, verbinde, widerrufe

ZUSTIMMUNGEN = "https://enablebanking.com/data-sharing-consents/"
SAETZE = {
    "ABGEBROCHEN": "Die Bestätigung bei der Bank wurde abgebrochen.",
    "ASPSP_ERROR": "Die Bank antwortet gerade nicht.",
    "ASPSP_RATE_LIMIT_EXCEEDED": "Die Bank erlaubt heute keine weiteren Abrufe.",
    "BANK_UNBEKANNT": "Die eingestellte Bank gibt es beim Anbieter nicht.",
    "KONTO_DOPPELT": "Die Bank meldet zwei Konten, die sich nicht unterscheiden lassen.",
    "NETZ": "Der Anbieter ist gerade nicht erreichbar.",
    "NO_ACCOUNTS_ADDED": "Beim Anbieter ist noch kein Konto verknüpft.",
    "REDIRECT_URI_NOT_ALLOWED": "Die Adresse dieser Seite ist beim Anbieter nicht hinterlegt.",
    "SCHLUESSEL_UNBRAUCHBAR": "Der Schlüssel für den Anbieter fehlt oder ist beschädigt.",
    "WIDERRUFEN": "Die Verbindung wurde währenddessen getrennt.",
}
VORLAGE = """<!doctype html><html lang="de"><meta charset="utf-8">{neu_laden}
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Bankverbindung</title>
<style>
body {{ font: 17px/1.5 system-ui, sans-serif; max-width: 32rem; margin: 0 auto; padding: 1.5rem; color: #1c1c1e; background: #fff }}
h1 {{ font-size: 1.5rem }} h2 {{ font-size: 1.1rem; margin: 0 }} a {{ color: #0a5fd8 }}
dl {{ display: grid; grid-template-columns: auto 1fr; gap: .4rem 1.2rem; margin: 1.5rem 0 }} dt {{ color: #5c5c61; white-space: nowrap }} dd {{ margin: 0; text-align: right }}
button {{ font: inherit; width: 100%; padding: .9rem; border-radius: .8rem; margin-top: .8rem; border: 1px solid #8a8a8e; background: #fff; color: #1c1c1e }}
.haupt {{ border-color: #0a5fd8; background: #0a5fd8; color: #fff; font-weight: 600 }} .weg {{ color: #b3261e }}
.meldung, .hinweis {{ border-radius: .8rem; padding: .9rem }} .meldung {{ background: #fdecea }} .hinweis {{ background: #eef3fb }}
[popover] {{ border: 0; border-radius: 1rem; padding: 1.5rem; width: min(24rem, 85vw); box-sizing: border-box; box-shadow: 0 1rem 3rem #0004 }}
[popover]::backdrop {{ background: #0006 }}
</style><h1>Bankverbindung</h1>{inhalt}</html>"""
ERKLAERUNG = """<p>Damit das Archiv deine Umsätze mit den Belegen vergleichen kann, braucht es deine Zustimmung bei der Bank.
Es liest nur, überweisen kann es nicht.</p>"""
TRENNEN = f"""<button class="weg" popovertarget="trennen">Verbindung trennen</button>
<div id="trennen" popover role="dialog" aria-labelledby="frage"><h2 id="frage">Verbindung trennen?</h2>
<p>Das Archiv holt dann keine neuen Umsätze mehr. Die vorhandenen bleiben.</p>
<button popovertarget="trennen" popovertargetaction="hide" autofocus>Abbrechen</button>
<form method="post" action="{html.escape(URL)}/trennen"><button class="weg">Verbindung trennen</button></form></div>"""

GESCHEITERT = f"""<p class="meldung" role="alert">Das hat nicht geklappt. Das Archiv kann den Stand der Bankverbindung gerade nicht lesen oder speichern.
Bitte versuche es später noch einmal.</p><p><a href="{html.escape(URL)}/">Zur Bankverbindung</a></p>"""


class Hintergrund:
    faden, seit, probe = None, 0, threading.Lock()

    @classmethod
    def starte(cls):
        cls.seit = time.time()
        cls.faden = threading.Thread(target=cls.hole, daemon=True)
        cls.faden.start()

    @staticmethod
    def hole():
        try:
            abrufen()
        except Exception:
            with ablage() as db:
                merke(db, stoerung="INTERN")

    @classmethod
    def laeuft(cls):
        if cls.faden and cls.faden.is_alive():
            return True
        try:
            # Die Probe nimmt die Sperre kurz selbst. Zwei zugleich hielten einander sonst für einen Abruf.
            with cls.probe, allein(warten=False):
                return False
        except BlockingIOError:
            return True


def knopf(text, art=""):
    return f'<form method="post" action="{html.escape(URL)}/verbinden"><button class="{art}">{text}</button></form>'


def melde(kennung, weiter):
    return f'<p class="meldung" role="alert">{SAETZE.get(kennung, "Es gab eine Störung.")} {weiter}</p>'


def zeige_stand():
    laeuft = Hintergrund.laeuft()
    with ablage() as db:
        sitzung, stoerung, fehler, erfolg, offen = (lies(db, n) for n in ("sitzung", "stoerung", "anmeldefehler", "erfolg", "schliessen"))
        konten = db.execute("SELECT count(*) FROM konten WHERE uid IS NOT NULL").fetchone()[0]
        anzahl, aeltester = db.execute("SELECT count(*), min(tag) FROM umsaetze").fetchone()
    # Auch nach dem Trennen läuft kurz etwas, geholt wird dann aber nichts mehr.
    laeuft = laeuft and bool(sitzung)
    if not anbieter.APP or not BANK:
        return "<p>Die Einrichtung ist noch nicht fertig. Hier ist im Moment nichts zu tun.</p>", False
    beendet = bool(sitzung) and (sitzung["bis"] < time.time() or stoerung in BEENDET)
    bald = bool(sitzung) and not beendet and sitzung["bis"] < time.time() + 14 * 86400
    # Ein gescheitertes Verbinden steht nur kurz da, danach zählt wieder der Stand der Verbindung.
    teile = [melde(fehler["kennung"], "Bitte versuche es noch einmal.")] if fehler and time.time() < fehler["bis"] else []
    if beendet:
        teile.append('<p class="meldung" role="alert">Die Zustimmung ist beendet. Bitte erneuere sie.</p>')
    elif laeuft:
        teile.append('<p class="hinweis" role="status">Die Umsätze werden gerade geholt. Das kann einige Minuten dauern.</p>')
    elif sitzung and stoerung and stoerung != "WIDERRUF_OFFEN":
        teile.append(melde(stoerung, "Der nächste Abruf läuft von selbst."))
    if offen and not laeuft:
        teile.append(f'<p class="meldung" role="alert">Eine frühere Zustimmung ließ sich noch nicht beenden. Der nächste Versuch läuft von selbst. '
                     f'Du kannst sie auch <a href="{ZUSTIMMUNGEN}">beim Anbieter</a> beenden.</p>')
    if bald:
        teile.append('<p class="hinweis">Die Zustimmung läuft bald ab. Bitte erneuere sie.</p>')
    teile.append("" if sitzung else ERKLAERUNG)
    angaben = [("Verbunden bis", f"{datetime.fromtimestamp(sitzung['bis']):%d.%m.%Y}"), ("Konten", konten)] if sitzung and not beendet else []
    if anzahl:
        angaben += [("Umsätze", f"{anzahl:,}".replace(",", ".")), ("Ältester Umsatz", f"{date.fromisoformat(aeltester):%d.%m.%Y}")]
    if erfolg:
        angaben.append(("Zuletzt abgerufen", f"{datetime.fromtimestamp(erfolg):%d.%m.%Y, %H:%M}&nbsp;Uhr"))
    teile.append("<dl>" + "".join(f"<dt>{name}</dt><dd>{wert}</dd>" for name, wert in angaben) + "</dl>" if angaben else "")
    if sitzung:
        teile += [knopf("Zustimmung erneuern", "haupt" if beendet or bald else ""), TRENNEN]
    else:
        teile.append(knopf("Mit der Bank verbinden", "haupt"))
    return "".join(teile), laeuft


class Seite(BaseHTTPRequestHandler):
    timeout = 30

    def log_message(self, *_):
        """Kein Protokoll, in der Adresse steht bei der Rückkehr der Code der Bank."""

    def send_error(self, code, *_):
        """Die eingebaute Fehlerseite wiederholt die Anfrage, und darin kann der Code der Bank stehen."""
        self.antworte(code, "<p>Das geht hier nicht.</p>")

    def antworte(self, status, inhalt="", laeuft=False, **kopf):
        # Anfangs öfter. Dauert es länger, bleibt Zeit, eine Rückfrage zu lesen.
        pause = 5 if time.time() < Hintergrund.seit + 60 else 30
        daten = VORLAGE.format(inhalt=inhalt, neu_laden=f'<meta http-equiv="refresh" content="{pause}">' if laeuft else "").encode()
        self.send_response(status)
        # same-origin statt no-referrer: Sonst fehlt beim Absenden die Herkunft, an der fremde Seiten scheitern.
        for name, wert in {"Content-Type": "text/html; charset=utf-8", "Content-Length": str(len(daten)), "Cache-Control": "no-store",
                           "Referrer-Policy": "same-origin", "X-Frame-Options": "DENY", "X-Content-Type-Options": "nosniff",
                           "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self' https:; "
                                                      "base-uri 'none'; frame-ancestors 'none'", **kopf}.items():
            self.send_header(name, wert)
        self.end_headers()
        self.wfile.write(daten)

    def pfad(self):
        """Der Pfad hinter der eigenen Adresse, None bei fremdem Namen. Der Webserver davor reicht ihn mit oder ohne Vorsatz weiter."""
        if self.headers.get("Host", "").lower() != urlsplit(URL).netloc.lower():
            return None
        try:
            return "/" + urlsplit(self.path).path.removeprefix(urlsplit(URL).path).strip("/")
        except ValueError:
            return None

    def do_GET(self):
        self.bediene(self.zeige)

    def do_POST(self):
        self.bediene(self.erfuelle)

    def bediene(self, schritt):
        pfad = self.pfad()
        try:
            schritt(pfad)
        except (ConnectionError, TimeoutError):
            self.close_connection = True
        except Exception:
            # Etwa bei voller Platte. Nach der Rückkehr geht es erst weiter, damit der Code nicht in der Adresse bleibt.
            if pfad == "/rueckkehr":
                self.antworte(303, Location=URL + "/stoerung")
            else:
                self.antworte(500, GESCHEITERT)

    def zeige(self, pfad):
        if pfad == "/":
            return self.antworte(200, *zeige_stand())
        if pfad == "/rueckkehr":
            return self.kehre_zurueck({name: werte[0] for name, werte in parse_qs(urlsplit(self.path).query).items()})
        if pfad == "/stoerung":
            return self.antworte(500, GESCHEITERT)
        return self.antworte(404, "<p>Diese Seite gibt es nicht.</p>")

    def kehre_zurueck(self, angaben):
        marke = loese_ein(angaben.get("state", ""))
        if not marke:
            return self.antworte(400, f'<p class="meldung" role="alert">Diese Bestätigung ist abgelaufen oder gehört nicht hierher. '
                                      f'Bitte neu verbinden.</p><p><a href="{html.escape(URL)}/">Zur Bankverbindung</a></p>')
        return self.versuche(lambda: self.loese_code_ein(angaben, marke))

    @staticmethod
    def loese_code_ein(angaben, marke):
        if not angaben.get("code"):
            grund = angaben.get("error", "").upper()
            raise Stoerung("ABGEBROCHEN" if grund == "ACCESS_DENIED" else grund if re.fullmatch("[A-Z_]{1,60}", grund) else "ANTWORT_UNBRAUCHBAR")
        verbinde(angaben["code"], marke)
        Hintergrund.starte()

    def erfuelle(self, pfad):
        laenge = self.headers.get("Content-Length", "0")
        herkunft = "{0.scheme}://{0.netloc}".format(urlsplit(URL))
        if pfad not in ("/verbinden", "/trennen") or self.headers.get("Origin", "").lower() != herkunft.lower() or not re.fullmatch("[0-9]{1,4}", laenge):
            return self.antworte(403, "<p>Das geht nur von der Seite selbst aus.</p>")
        self.rfile.read(int(laenge))
        if pfad == "/verbinden":
            return self.versuche(beginne)
        return self.versuche(self.trenne)

    @staticmethod
    def trenne():
        widerrufe()
        Hintergrund.starte()

    def versuche(self, schritt):
        """Danach geht es immer weiter, zur Bank oder zurück zum Stand. So bleibt kein Code in der Adresse stehen."""
        try:
            ziel = schritt()
        except Exception as grund:
            ziel = None
            with ablage() as db:
                merke(db, anmeldefehler={"kennung": getattr(grund, "kennung", "INTERN"), "bis": time.time() + 3600})
        return self.antworte(303, Location=ziel or URL + "/")


class Server(ThreadingHTTPServer):
    def handle_error(self, *_):
        """Bricht eine Verbindung ab, ist nichts zu tun, auch hier kein Protokoll."""


if __name__ == "__main__":
    if not re.fullmatch(r"https://[\w.-]+(:[0-9]+)?(/[\w./-]*)?", URL, re.ASCII):
        sys.exit("BANK_URL muss mit https:// anfangen.")
    richte_ein()
    Server(("", 8000), Seite).serve_forever()
