"""Gegenstelle für tests/test_verbindung.sh: stellt GitHub und die beiden MCP-Server nach und meldet sich an wie Claude.
GitHub und die Anmeldung benutzt auch tests/zugang_innen.py.

Läuft im Abbild aus claude/ und erreicht die Anmeldung unter dem Namen „anmeldung“.
"""

import base64
import hashlib
import hmac
import html
import http.client
import json
import re
import secrets
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

import uvicorn
from fastmcp import FastMCP
from fastmcp.server.auth.jwt_issuer import derive_jwt_key
from fastmcp.server.dependencies import get_http_request

ADRESSE = "https://archiv.example/mein-archiv"
CLAUDE = "https://claude.ai/api/mcp/auth_callback"
ICH, FREMD = 4711, 4712


def gut(text):
    print(f"ok   {text}", flush=True)


def pruefe(bedingung, text):
    if not bedingung:
        print(f"FEHLT {text}", file=sys.stderr)
        sys.exit(1)


# --- GitHub ---
github = {"wer": ICH, "codes": {}, "zugaenge": {}, "erneuern": {}, "stoerung": False, "anfragen": []}


class GitHub(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def antworte(self, status, inhalt=None, **kopf):
        text = json.dumps(inhalt or {}).encode()
        self.send_response(status)
        for name, wert in ({"Content-Type": "application/json", "Content-Length": len(text)} | kopf).items():
            self.send_header(name, str(wert))
        self.end_headers()
        self.wfile.write(text)

    def do_GET(self):
        teile = urlsplit(self.path)
        if teile.path == "/login/oauth/authorize":
            frage = {name: werte[0] for name, werte in parse_qs(teile.query).items()}
            code = secrets.token_hex(8)
            github["codes"][code] = (github["wer"], frage["redirect_uri"], frage["code_challenge"])
            return self.antworte(302, Location=frage["redirect_uri"] + "?" + urlencode({"code": code, "state": frage["state"]}))
        if github["stoerung"]:
            return self.antworte(503)
        wer = github["zugaenge"].get(self.headers["Authorization"].removeprefix("Bearer "))
        return self.antworte(200, {"id": wer, "login": "name"}) if wer else self.antworte(401)

    def do_POST(self):
        angaben = {name: werte[0] for name, werte in parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode()).items()}
        github["anfragen"].append(angaben)
        if (angaben.get("client_id"), angaben.get("client_secret")) != ("Iv1.probe", "github-geheimnis"):
            return self.antworte(200, {"error": "incorrect_client_credentials"})
        if angaben["grant_type"] == "refresh_token":
            wer = github["erneuern"].pop(angaben["refresh_token"], None)
        else:
            wer, ziel, aufgabe = github["codes"].pop(angaben["code"])
            loesung = base64.urlsafe_b64encode(hashlib.sha256(angaben["code_verifier"].encode()).digest()).decode().rstrip("=")
            if (ziel, aufgabe) != (angaben["redirect_uri"], loesung):
                wer = None
        if not wer:
            return self.antworte(200, {"error": "bad_refresh_token"})
        zugang, erneuern = f"ghu_{secrets.token_hex(12)}", f"ghr_{secrets.token_hex(12)}"
        github["zugaenge"][zugang], github["erneuern"][erneuern] = wer, wer
        return self.antworte(200, {"access_token": zugang, "expires_in": 28800, "refresh_token": erneuern,
                                   "refresh_token_expires_in": 15897600, "scope": "", "token_type": "bearer"})


# --- MCP-Server ---
mcp = FastMCP("nachgestellt")


@mcp.tool
def wer(groesse: int = 0) -> str:
    anfrage = get_http_request()
    return f"{anfrage.headers['host']} {anfrage.headers['authorization']} " + "x" * groesse


# --- Claude ---
def hole(methode, adresse, inhalt=None, **kopf):
    """Eine Anfrage wie durch den Webserver davor: Name und Pfad der öffentlichen Adresse, örtlich ohne Verschlüsselung."""
    teile = urlsplit(adresse)
    pruefe(teile.netloc == "archiv.example", f"die Adresse {adresse} gehört zum Dienst")
    leitung = http.client.HTTPConnection("anmeldung", 8000, timeout=60)
    kopf = {"Host": teile.netloc} | {name.replace("_", "-"): wert for name, wert in kopf.items()}
    leitung.request(methode, teile.path + (f"?{teile.query}" if teile.query else ""), inhalt, kopf)
    antwort = leitung.getresponse()
    return antwort.status, antwort.headers, antwort.read().decode()


def melde_an(zugang, wer=ICH):
    """Der ganze Weg eines Menschen im Browser. Ergebnis: Antwort auf den Tausch und die Kennung der Anmeldung von Claude."""
    basis = f"{ADRESSE}/{zugang}"
    status, kopf, _ = hole("POST", f"{basis}/mcp", "{}", Content_Type="application/json")
    pruefe(status == 401, f"ohne Anmeldung keine Auskunft ({status})")
    verweis = re.search(r'resource_metadata="([^"]+)"', kopf["WWW-Authenticate"])[1]
    angaben = json.loads(hole("GET", verweis)[2])
    pruefe(angaben["resource"] == f"{basis}/mcp", "die Auskunft nennt den Zugang")
    aussteller = urlsplit(angaben["authorization_servers"][0])
    wege = json.loads(hole("GET", f"https://{aussteller.netloc}/.well-known/oauth-authorization-server{aussteller.path}")[2])
    pruefe(not wege.get("client_id_metadata_document_supported"), "die Anmeldung lädt keine fremden Beschreibungen nach")
    neu = {"client_name": "Claude", "redirect_uris": [CLAUDE], "token_endpoint_auth_method": "none",
           "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"]}
    kunde = json.loads(hole("POST", wege["registration_endpoint"], json.dumps(neu), Content_Type="application/json")[2])["client_id"]
    loesung = secrets.token_urlsafe(48)
    aufgabe = base64.urlsafe_b64encode(hashlib.sha256(loesung.encode()).digest()).decode().rstrip("=")
    frage = {"response_type": "code", "client_id": kunde, "redirect_uri": CLAUDE, "code_challenge": aufgabe,
             "code_challenge_method": "S256", "state": "probe", "resource": f"{basis}/mcp"}
    seite = hole("GET", wege["authorization_endpoint"] + "?" + urlencode(frage))[1]["Location"]
    status, kopf, text = hole("GET", seite)
    pruefe(status == 200 and CLAUDE in html.unescape(text), "die Zustimmungsseite nennt das Ziel")
    pruefe(not re.search(r'(src="|<link[^>]*href="|url\(["\']?)(https?:)?//', text), "die Zustimmungsseite lädt nichts von fremden Adressen")
    kekse = [k.split(";")[0] for k in kopf.get_all("Set-Cookie") or []]
    felder = dict(re.findall(r'<input[^>]*name="([^"]+)"[^>]*value="([^"]*)"', text)) | {"action": "approve"}
    status, kopf, _ = hole("POST", seite, urlencode(felder), Cookie="; ".join(kekse), Origin="https://archiv.example",
                           Content_Type="application/x-www-form-urlencoded")
    pruefe(status in (302, 303), f"Zustimmen führt zu GitHub ({status})")
    kekse += [k.split(";")[0] for k in kopf.get_all("Set-Cookie") or []]
    github["wer"] = wer
    leitung = http.client.HTTPConnection("127.0.0.1", 9000)
    leitung.request("GET", kopf["Location"].removeprefix("http://github:9000"))
    zurueck = leitung.getresponse().headers["Location"]
    status, kopf, _ = hole("GET", zurueck)
    pruefe(status == 403 and "Location" not in kopf, f"in einem anderen Browser lässt sich die Anmeldung nicht beenden ({status})")
    ziel = hole("GET", zurueck, Cookie="; ".join(kekse))[1]["Location"]
    pruefe(ziel.startswith(CLAUDE + "?"), "die Anmeldung führt zurück zu Claude")
    code = parse_qs(urlsplit(ziel).query)["code"][0]
    seite = hole("GET", wege["authorization_endpoint"] + "?" + urlencode(frage), Cookie="; ".join(kekse))[1]["Location"]
    status, kopf, _ = hole("GET", seite, Cookie="; ".join(kekse), Sec_Fetch_Site="none")
    pruefe(status == 200 and "Location" not in kopf, f"auch beim nächsten Mal wird gefragt ({status})")
    return tausche(zugang, grant_type="authorization_code", code=code, redirect_uri=CLAUDE, client_id=kunde, code_verifier=loesung), kunde


def tausche(zugang, **angaben):
    status, _, text = hole("POST", f"{ADRESSE}/{zugang}/token", urlencode(angaben), Content_Type="application/x-www-form-urlencoded")
    return status, json.loads(text)


def rufe(zugang, schein, methode="tools/list", kopf=None, **angaben):
    nachricht = {"jsonrpc": "2.0", "id": 1, "method": methode, "params": angaben}
    kopf = (kopf or {}) | ({"Authorization": f"Bearer {schein}"} if schein else {})
    status, _, text = hole("POST", f"{ADRESSE}/{zugang}/mcp", json.dumps(nachricht), Content_Type="application/json",
                           Accept="application/json, text/event-stream", MCP_Protocol_Version="2025-06-18", **kopf)
    if status != 200:
        return status, text
    return status, json.loads(next(z for z in text.splitlines() if z.startswith("data: "))[6:])


def umdatiert(schein, zugang, ablauf):
    """Derselbe Schein mit anderem Ablauf, gültig unterschrieben."""
    kopf, inhalt, _ = schein.split(".")
    inhalt = json.loads(base64.urlsafe_b64decode(inhalt + "==")) | {"exp": int(ablauf)}
    schluessel = derive_jwt_key(low_entropy_material=f"anmelde-geheimnis-{zugang}", salt="fastmcp-jwt-signing-key")
    kodiert = kopf + "." + base64.urlsafe_b64encode(json.dumps(inhalt).encode()).decode().rstrip("=")
    unterschrift = hmac.new(schluessel, kodiert.encode(), hashlib.sha256).digest()
    return kodiert + "." + base64.urlsafe_b64encode(unterschrift).decode().rstrip("=")


def starte_github():
    threading.Thread(target=ThreadingHTTPServer(("0.0.0.0", 9000), GitHub).serve_forever, daemon=True).start()


def main():
    starte_github()
    ziel = mcp.http_app(path="/mcp", host_origin_protection=True, allowed_hosts=["mcp-lesen", "mcp-pflegen"])
    ziel = uvicorn.Server(uvicorn.Config(ziel, host="0.0.0.0", port=8000, log_level="error", timeout_graceful_shutdown=1))
    dienst = threading.Thread(target=ziel.run, daemon=True)
    dienst.start()
    for _ in range(60):
        try:
            hole("GET", ADRESSE)
            break
        except socket.gaierror:
            sys.exit("Die Anmeldung läuft nicht")
        except OSError:
            time.sleep(0.5)

    scheine, erneuern, kunden = {}, {}, {}
    for zugang in ("lesen", "pflegen"):
        (status, antwort), kunden[zugang] = melde_an(zugang)
        pruefe(status == 200, f"Anmelden bei {zugang} ({antwort})")
        pruefe(0 < antwort["expires_in"] <= 3600, f"die Anmeldung gilt höchstens eine Stunde ({antwort['expires_in']})")
        scheine[zugang], erneuern[zugang] = antwort["access_token"], antwort["refresh_token"]
        status, antwort = rufe(zugang, scheine[zugang], "tools/call", name="wer", arguments={"groesse": 3_000_000})
        pruefe(status == 200, f"Aufruf über {zugang} ({antwort})")
        inhalt = antwort["result"]["content"][0]["text"]
        pruefe(inhalt.startswith(f"mcp-{zugang}:8000 Bearer interner-schluessel-{zugang} "), f"{zugang} landet beim eigenen MCP-Server ({inhalt[:200]})")
        pruefe(len(inhalt) > 3_000_000, "große Antworten kommen vollständig an")
    gut("mit dem erlaubten GitHub-Konto gelingt die Anmeldung, jeder Zugang führt zu seinem eigenen MCP-Server")

    heute = time.time()
    pruefe(rufe("lesen", umdatiert(scheine["lesen"], "lesen", heute + 60))[0] == 200, "die Probe kann gültig unterschreiben")
    kopf, inhalt, _ = scheine["lesen"].split(".")
    for name, zugang, schein in [
        ("ohne Anmeldung", "lesen", None), ("mit erfundener Anmeldung", "lesen", "abc"),
        ("mit falscher Unterschrift", "lesen", f"{kopf}.{inhalt}.{'A' * 43}"),
        ("mit abgelaufener Anmeldung", "lesen", umdatiert(scheine["lesen"], "lesen", heute - 60)),
        ("mit der Anmeldung für lesen", "pflegen", scheine["lesen"]), ("mit der Anmeldung für pflegen", "lesen", scheine["pflegen"]),
        ("mit dem Schlüssel des MCP-Servers", "lesen", "interner-schluessel-lesen"),
        ("mit dem Schein von GitHub selbst", "lesen", next(iter(github["zugaenge"]))),
    ]:
        status, antwort = rufe(zugang, schein)
        pruefe(status == 401 and "wer" not in antwort.split('"'), f"{name} abgewiesen bei {zugang} ({status} {antwort})")
    gut("ohne, mit falscher, abgelaufener oder für den anderen Zugang ausgestellter Anmeldung: abgewiesen")

    (status, antwort), _ = melde_an("lesen", FREMD)
    pruefe(status in (400, 401) and "access_token" not in antwort, f"ein fremdes GitHub-Konto bekommt nichts ({status} {antwort})")
    for fremd in ("https://boese.example/zurueck", "http://localhost:4000/zurueck", "http://127.0.0.1:4000/zurueck"):
        neu = {"client_name": "Fremd", "redirect_uris": [fremd], "token_endpoint_auth_method": "none"}
        status, _, text = hole("POST", f"{ADRESSE}/lesen/register", json.dumps(neu), Content_Type="application/json")
        pruefe(status == 400, f"die Rücksprungadresse {fremd} wird nicht angenommen ({status} {text})")
    gut("ein fremdes GitHub-Konto bekommt keine Anmeldung, eine fremde Rücksprungadresse wird nicht angenommen")

    neu = {"client_name": "x" * 20_000, "redirect_uris": [CLAUDE], "token_endpoint_auth_method": "none"}
    status, _, _ = hole("POST", f"{ADRESSE}/lesen/register", json.dumps(neu), Content_Type="application/json")
    pruefe(status == 413, f"eine übergroße Registrierung wird nicht gespeichert ({status})")
    status, _, _ = hole("POST", f"{ADRESSE}/lesen/register", iter([json.dumps(neu).encode()]), Content_Type="application/json")
    pruefe(status == 413, f"auch nicht ohne Angabe der Größe ({status})")
    status, _, _ = hole("GET", f"{ADRESSE}/lesen/authorize?state=" + "x" * 20_000)
    pruefe(status == 413, f"eine übergroße Anfrage wird nicht gespeichert ({status})")
    status, kopf, _ = hole("POST", f"{ADRESSE}/lesen/mcp/", "{}")
    pruefe(status == 404 and "Location" not in kopf, f"ein Schrägstrich am Ende führt nirgendwohin ({status} {kopf.get('Location')})")
    for name, erwartet, kopf in [("Name", 421, {"Host": "boese.example"}), ("Herkunft", 403, {"Origin": "https://boese.example"})]:
        status, _ = rufe("lesen", scheine["lesen"], kopf=kopf)
        pruefe(status == erwartet, f"{name} einer fremden Seite wird abgewiesen ({status})")
    status, antwort = rufe("lesen", scheine["lesen"], kopf={"Origin": "https://archiv.example"})
    pruefe(antwort["result"]["tools"], f"Angaben des Aufrufers stören den MCP-Server nicht ({antwort})")
    gut("Übergroßes, fremde Seiten und abweichende Adressen: abgewiesen")

    status, antwort = tausche("lesen", grant_type="refresh_token", refresh_token=erneuern["lesen"], client_id=kunden["lesen"])
    pruefe(status == 200, f"Erneuern gelingt ({antwort})")
    scheine["lesen"], erneuern["lesen"] = antwort["access_token"], antwort["refresh_token"]
    pruefe(rufe("lesen", scheine["lesen"])[0] == 200, "die erneuerte Anmeldung gilt")
    github["stoerung"] = True
    status, _ = rufe("lesen", scheine["lesen"])
    pruefe(status >= 500, f"ist GitHub gestört, gibt es keine Auskunft, aber auch keine Ablehnung ({status})")
    github["stoerung"] = False
    pruefe(rufe("lesen", scheine["lesen"])[0] == 200, "nach der Störung gilt die Anmeldung weiter")
    gut("Erneuern gelingt, eine Störung bei GitHub öffnet nichts und wirft die Anmeldung nicht weg")

    ziel.should_exit = True
    dienst.join(20)
    status, antwort = rufe("lesen", scheine["lesen"])
    pruefe(status == 200 and "error" in antwort, f"fällt der MCP-Server aus, meldet die Anmeldung einen Fehler ({status} {antwort})")
    gut("ein ausgefallener MCP-Server erscheint als Fehler und nicht als leere Werkzeugliste")

    # So wirkt es, wenn der Zugang in den Einstellungen von GitHub widerrufen wird.
    github["zugaenge"].clear()
    github["erneuern"].clear()
    for zugang in ("lesen", "pflegen"):
        pruefe(rufe(zugang, scheine[zugang])[0] == 401, f"nach dem Entziehen ist {zugang} zu")
        status, antwort = tausche(zugang, grant_type="refresh_token", refresh_token=erneuern[zugang], client_id=kunden[zugang])
        pruefe(status in (400, 401) and "access_token" not in antwort, f"nach dem Entziehen lässt sich {zugang} nicht erneuern ({status})")
    gut("Entziehen bei GitHub wirkt sofort und lässt sich nicht durch Erneuern umgehen")
    Path("/ausgabe/geheim").write_text("\n".join([*scheine.values(), *erneuern.values(), *(a.get("code", "-") for a in github["anfragen"])]))


if __name__ == "__main__":
    main()
