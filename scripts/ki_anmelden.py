#!/usr/bin/env python3
"""Schlüssel für den Vermittler holen: eine kleine Seite führt durch die Anmeldung bei Claude.

Gedacht für einen Server ohne Bildschirm. Die Seite läuft nur auf dem Server selbst, nur unter einem zufälligen Pfad und
nur, bis der Schlüssel liegt. Zu anderen Geräten bringt sie der Webserver, der auch das Archiv verschlüsselt ausliefert. Dahinter arbeitet das unveränderte
`claude setup-token` in einem leeren Ordner. Der Schlüssel wird erst erprobt, dann abgelegt und nie ausgegeben."""
import argparse
import contextlib
import datetime
import hmac
import html
import os
import re
import secrets
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import termios
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs

ANSI = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
# Die Adresse steht als Verweis in der Ausgabe; nur dort ist sie sicher ohne Umbruch.
SEITE = re.compile(rb"\x1b\]8;[^;]*;(https://(?:[a-z]+\.)?claude\.(?:ai|com)/[\w.~%&=?+/:#-]+)(?:\x07|\x1b\\)")
SCHLUESSEL = re.compile(rb"(sk-ant-oat01-[\w-]{20,})\s")
CODE = re.compile(r"[\w.~#%=&-]{8,2000}", re.ASCII)
WARTEN = 60  # Sekunden je Schritt

VORLAGE = """<!doctype html><html lang="de"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Archiv mit Claude verbinden</title>
<style>
body {{ font: 17px/1.5 system-ui, sans-serif; max-width: 32rem; margin: 0 auto; padding: 1.5rem; color: #1c1c1e; background: #fff }}
h1 {{ font-size: 1.5rem }} h2 {{ font-size: 1.1rem; margin: 2rem 0 .5rem }}
button, input {{ font: inherit; width: 100%; box-sizing: border-box; padding: .9rem; border-radius: .8rem }}
button {{ border: 0; background: #0a5fd8; color: #fff; font-weight: 600 }} button:disabled {{ background: #6b6b70 }}
input {{ border: 1px solid #8a8a8e; margin-bottom: .8rem }}
.meldung {{ background: #fdecea; border-radius: .8rem; padding: .9rem }}
</style><h1>Archiv mit Claude verbinden</h1>{inhalt}</html>"""
SCHRITTE = """<p>Damit Claude neue Belege einordnen kann, braucht das Archiv einmal im Jahr deine Zustimmung.</p>{meldung}
<h2>1. Zustimmen</h2>
<p>Es öffnet sich eine Seite von Claude. Nimm dort das Konto, dessen Abo das Archiv nutzen soll, stimme zu und kopiere den Code, der danach erscheint.</p>
<form method="post" action="anmelden" target="_blank"><button>Bei Claude anmelden</button></form>
<h2>2. Code einfügen</h2>
<form method="post" action="code" onsubmit="k=this.querySelector('button');k.disabled=true;k.textContent='Wird geprüft …'">
<input name="code" aria-label="Code" placeholder="Code" required autocomplete="off" autocapitalize="off" autocorrect="off" spellcheck="false">
<button>Fertigstellen</button></form>"""


class Gescheitert(Exception):
    """Mit einem Satz, der so auf der Seite steht."""


class Anmeldung:
    def __init__(self, ziel):
        self.ziel, self.lauf, self.terminal, self.schloss = ziel, None, None, threading.Lock()
        self.ordner = tempfile.TemporaryDirectory(prefix="ki-anmelden-")

    def umgebung(self, **mehr):
        # Eigener leerer Ordner: Eine vorhandene Anmeldung auf diesem Rechner bleibt unberührt.
        return {"PATH": os.environ["PATH"], "HOME": self.ordner.name, "TERM": "xterm-256color", "BROWSER": "/bin/false", **mehr}

    def beende(self):
        if self.lauf:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(self.lauf.pid, signal.SIGKILL)
            self.lauf.wait()
            os.close(self.terminal)
            self.lauf = None

    def lies_bis(self, fertig):
        ausgabe, ende = b"", time.monotonic() + WARTEN
        while select.select([self.terminal], [], [], max(0, ende - time.monotonic()))[0]:
            try:
                ausgabe += os.read(self.terminal, 65536)
            except OSError:  # claude hat sich beendet
                break
            if (ergebnis := fertig(ausgabe)) is not None:
                return ergebnis
        return None

    def beginne(self):
        self.beende()
        self.terminal, innen = os.openpty()
        termios.tcsetwinsize(innen, (50, 4000))  # sehr breit, sonst bricht die Oberfläche den Schlüssel um
        self.lauf = subprocess.Popen(["claude", "setup-token"], stdin=innen, stdout=innen, stderr=innen,
                                     cwd=self.ordner.name, env=self.umgebung(), start_new_session=True)
        os.close(innen)
        # Erst wenn auch nach dem Code gefragt wird, nimmt das Programm ihn an.
        seite = self.lies_bis(lambda a: (t := SEITE.search(a)) and b"prompted" in a[t.end():] and t[1] or None)
        if not seite:
            self.beende()
            raise Gescheitert("Die Anmeldung bei Claude ließ sich nicht öffnen. Bitte versuche es noch einmal.")
        return seite.decode()

    def beende_mit(self, code):
        if not self.lauf:
            raise Gescheitert("Bitte tippe zuerst auf „Bei Claude anmelden“.")
        if not CODE.fullmatch(code):
            raise Gescheitert("Das sieht nicht nach dem Code aus. Bitte kopiere ihn noch einmal vollständig.")
        os.write(self.terminal, code.encode())
        time.sleep(0.5)  # in einem Zug gälte die Eingabetaste als Teil des Codes
        os.write(self.terminal, b"\r")

        def fertig(ausgabe):
            text = ANSI.sub(b"", ausgabe)
            return (t := SCHLUESSEL.search(text)) and t[1].decode() or (b"" if re.search(rb"OAuth\s*error", text) else None)
        schluessel = self.lies_bis(fertig)
        self.beende()
        if not schluessel:
            raise Gescheitert("Claude hat den Code nicht angenommen. Bitte melde dich noch einmal an und nimm den neuen Code.")
        self.erprobe(schluessel)
        # An Ort und Stelle, denn der laufende Vermittler hat genau diese Datei eingebunden.
        with open(os.open(self.ziel, os.O_WRONLY | os.O_CREAT, 0o600), "w", encoding="ascii") as datei:
            os.fchmod(datei.fileno(), 0o600)
            datei.write(schluessel + "\n")
            datei.truncate()

    def erprobe(self, schluessel):
        try:
            subprocess.run(["claude", "-p", "--model", "haiku", "Antworte nur mit OK."], check=True, timeout=WARTEN,
                           stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                           cwd=self.ordner.name, env=self.umgebung(CLAUDE_CODE_OAUTH_TOKEN=schluessel))
        except (subprocess.SubprocessError, OSError):
            raise Gescheitert("Die Probe mit der neuen Anmeldung ist gescheitert. Bitte versuche es später noch einmal.") from None


class Seite(BaseHTTPRequestHandler):
    timeout = 30

    def log_message(self, *_):
        """Kein Protokoll, der Pfad ist geheim."""

    def antworte(self, status, inhalt="", **kopf):
        daten = VORLAGE.format(inhalt=inhalt).encode()
        self.send_response(status)
        # Ohne Verweisangabe erfährt die Seite von Claude den geheimen Pfad nicht.
        for name, wert in {"Content-Type": "text/html; charset=utf-8", "Content-Length": str(len(daten)), "Cache-Control": "no-store",
                           "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY", **kopf}.items():
            self.send_header(name, wert)
        self.end_headers()
        self.wfile.write(daten)

    def schritt(self):
        pfad = self.path.encode()
        for name in ("", "anmelden", "code"):
            if hmac.compare_digest(pfad, f"/{self.server.geheim}/{name}".encode()):
                return name
        return None

    def do_GET(self):
        if self.schritt() is None:
            return self.antworte(404, "<p>Diese Seite gibt es nicht.</p>")
        return self.antworte(200, SCHRITTE.format(meldung=""))

    def do_POST(self):
        schritt, laenge = self.schritt(), self.headers.get("Content-Length", "")
        if not schritt or not re.fullmatch(r"\d{1,4}", laenge, re.ASCII):
            return self.antworte(404, "<p>Diese Seite gibt es nicht.</p>")
        felder = parse_qs(self.rfile.read(int(laenge)).decode(errors="replace"))
        anmeldung = self.server.anmeldung
        try:
            with anmeldung.schloss:
                if self.server.fertig:
                    raise Gescheitert("Die Anmeldung ist schon abgeschlossen.")
                if schritt == "anmelden":
                    return self.antworte(303, Location=anmeldung.beginne())
                anmeldung.beende_mit(felder.get("code", [""])[0].strip())
                self.server.fertig = True
        except Gescheitert as grund:
            return self.antworte(200, SCHRITTE.format(meldung=f'<p class="meldung" role="alert">{html.escape(str(grund))}</p>'))
        bis = datetime.date.today() + datetime.timedelta(days=365)
        self.antworte(200, f"<p><strong>Fertig.</strong> Die Anmeldung gilt bis zum {bis:%d.%m.%Y}. Du kannst diese Seite schließen.</p>")
        return threading.Thread(target=self.server.shutdown).start()


def main():
    parser = argparse.ArgumentParser(description="Schlüssel für den Vermittler über eine kleine Seite holen")
    parser.add_argument("--aussen", metavar="ADRESSE", help="unter dieser Adresse reicht der Webserver die Seite weiter, zum Beispiel "
                        "https://archiv.example/claude-anmelden/")
    parser.add_argument("--port", type=int, default=8790, help="Vorgabe %(default)s")
    parser.add_argument("--ziel", default="/srv/archiv/geheimnisse/ki", help="Vorgabe %(default)s")
    parser.add_argument("--stunden", type=float, default=1, help="so lange bleibt die Seite offen (Vorgabe %(default)s)")
    wahl = parser.parse_args()
    ordner = os.path.dirname(os.path.abspath(wahl.ziel))
    if not os.access(ordner, os.W_OK) or os.path.exists(wahl.ziel) and not (os.path.isfile(wahl.ziel) and os.access(wahl.ziel, os.W_OK)):
        sys.exit("Der Ort für den Schlüssel fehlt oder ist nicht beschreibbar.")
    if not shutil.which("claude"):
        sys.exit("Claude Code fehlt auf diesem Rechner oder liegt nicht im Suchpfad.")
    for ende in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(ende, lambda *_: sys.exit("Abgebrochen, es wurde kein Schlüssel abgelegt."))
    with ThreadingHTTPServer(("127.0.0.1", wahl.port), Seite) as server:
        server.daemon_threads = True
        server.geheim, server.fertig, server.anmeldung = secrets.token_urlsafe(16), False, Anmeldung(wahl.ziel)
        uhr = threading.Timer(wahl.stunden * 3600, server.shutdown)
        uhr.daemon = True
        uhr.start()
        aussen = (wahl.aussen or f"http://127.0.0.1:{server.server_port}").rstrip("/")
        print(f"Im Browser öffnen: {aussen}/{server.geheim}/", flush=True)
        try:
            server.serve_forever()
        finally:
            server.anmeldung.beende()
            server.anmeldung.ordner.cleanup()
    if not server.fertig:
        sys.exit("Die Zeit ist abgelaufen, es wurde kein Schlüssel abgelegt.")
    print("Fertig, der Schlüssel ist erprobt und abgelegt.")


if __name__ == "__main__":
    main()
