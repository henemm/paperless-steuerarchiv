"""Vermittler zwischen Paperless und Claude: nimmt Anfragen im Format von OpenAI an und lässt sie das Programm claude beantworten.

Er kennt weder Archiv noch Belege. Claude bekommt nur den Text der Anfrage, keine Werkzeuge und keine Dateien; die Form
der Antwort bestimmt das Werkzeug, das der Aufrufer mitschickt.
Je Anfrage an Claude kommt eine Zeile mit dem Verbrauch ins Protokoll, nie mit Inhalten.
Der Status sagt dem Aufrufer, ob Warten hilft: 400 und 422 liegen an der Anfrage selbst, 503 an Netz, Anmeldung oder Kontingent.
"""

import json
import os
import re
import signal
import subprocess
import tempfile
import time
import uuid
from datetime import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

PROGRAMM = os.environ.get("VERMITTLER_PROGRAMM", "claude")
ZEITGRENZE = int(os.environ.get("VERMITTLER_ZEITGRENZE", "120"))
SCHLUESSEL = Path("/run/secrets/ki")
GROESSTE_ANFRAGE = 2_000_000
# Linux nimmt je Angabe beim Programmstart höchstens 128 KiB an.
GROESSTE_ANGABE = 100_000
MODELL = re.compile(r"haiku|sonnet|opus|claude-[a-z0-9.-]+")
PROTOKOLL = Path(os.environ.get("VERMITTLER_PROTOKOLL", "/verbrauch"))
# So viele volle Monate bleiben neben dem laufenden als einzelne Zeilen, ältere nur als Summen.
MONATE_MIT_ZEILEN = 3
FELDER = {"zeit", "modell", "zweck", "ein", "cache", "aus", "sekunden", "gelungen"}
# Daran erkennt das Protokoll den Zweck. Beide stehen so in einordnen/apps.py.
VORGABEN_ANFANG = "Rules of this archive. They come from the archive"
PRUEFEN_ANFANG = "Already filed by simple rules"
verdichtet = None


class Abgelehnt(Exception):
    def __init__(self, status, grund):
        super().__init__(grund)
        self.status = status


def text_aus(inhalt):
    if isinstance(inhalt, str):
        return inhalt
    if isinstance(inhalt, list) and all(isinstance(teil, dict) and isinstance(teil.get("text"), str) for teil in inhalt):
        return "\n".join(teil["text"] for teil in inhalt)
    raise Abgelehnt(400, "Nur Text, keine Bilder")


def zerlege(anfrage):
    """Gibt Modell, Auftrag, Text und das Werkzeug (oder None) zurück."""
    if not isinstance(anfrage, dict) or anfrage.get("stream"):
        raise Abgelehnt(400, "Nur einzelne Anfragen ohne Datenstrom")
    modell, nachrichten = anfrage.get("model"), anfrage.get("messages")
    if not isinstance(modell, str) or not MODELL.fullmatch(modell):
        raise Abgelehnt(400, "Unbekanntes Modell")
    if not isinstance(nachrichten, list) or not all(isinstance(n, dict) for n in nachrichten):
        raise Abgelehnt(400, "Nachrichten fehlen")
    if not {n.get("role") for n in nachrichten} <= {"system", "developer", "user"}:
        raise Abgelehnt(400, "Nur Auftrag und Frage, kein Gespräch")
    auftrag = "\n\n".join(text_aus(n.get("content")) for n in nachrichten if n["role"] != "user")
    text = "\n\n".join(text_aus(n.get("content")) for n in nachrichten if n["role"] == "user")
    if not text.strip():
        raise Abgelehnt(400, "Die Frage ist leer")
    werkzeuge = anfrage.get("tools") or []
    if not werkzeuge:
        return modell, auftrag, text, None
    try:
        [werkzeug] = [w["function"] for w in werkzeuge]
        werkzeug = {"name": str(werkzeug["name"]), "schema": json.dumps(werkzeug["parameters"], ensure_ascii=False)}
    except (KeyError, TypeError, ValueError):
        raise Abgelehnt(400, "Genau ein Werkzeug mit Namen und Form") from None
    return modell, auftrag, text, werkzeug


def frage_claude(modell, auftrag, text, werkzeug):
    schalter = [
        "-p", "--model", modell, "--output-format", "json", "--system-prompt", auftrag,
        # Keine Werkzeuge, keine fremden Einstellungen, keine Ablage der Gespräche.
        "--tools", "", "--restricted", "--setting-sources", "", "--strict-mcp-config", "--disable-slash-commands",
        "--no-session-persistence",
    ]
    if werkzeug:
        schalter += ["--json-schema", werkzeug["schema"]]
    if any("\0" in s or len(s.encode()) > GROESSTE_ANGABE for s in schalter):
        raise Abgelehnt(400, "Auftrag oder Form sind unbrauchbar oder zu lang")
    # „@name“ im Text liest auch ohne Werkzeuge Dateien aus dem Arbeitsordner vor. Dort liegt deshalb nie etwas.
    with tempfile.TemporaryDirectory() as heim, tempfile.TemporaryDirectory() as leer:
        umgebung = {
            "PATH": os.environ["PATH"], "HOME": heim, "TMPDIR": heim, "CLAUDE_CODE_OAUTH_TOKEN": SCHLUESSEL.read_text().strip(),
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_AUTOUPDATER": "1",
        }
        with subprocess.Popen([PROGRAMM, *schalter], cwd=leer, env=umgebung, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, encoding="utf-8", errors="replace", start_new_session=True) as prozess:
            try:
                # Die feste Zeile davor, damit ein Text mit „/“ am Anfang kein Befehl ist.
                return prozess.communicate(f"Anfrage:\n\n{text}", timeout=ZEITGRENZE)
            except subprocess.TimeoutExpired:
                raise Abgelehnt(503, f"Claude antwortet nicht innerhalb von {ZEITGRENZE} Sekunden") from None
            finally:
                try:
                    os.killpg(prozess.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass


def lies(ausgabe, fehler, werkzeug):
    try:
        ergebnis = json.loads(ausgabe)
    except ValueError:
        # Diese Meldung nennt nur die Form, nie den Text.
        if "--json-schema" in fehler:
            raise Abgelehnt(422, fehler.strip()[:300]) from None
        raise Abgelehnt(503, "Das Programm claude ist abgebrochen") from None
    if ergebnis.get("is_error"):
        an_der_anfrage = ergebnis.get("api_error_status") in (400, 413) or ergebnis.get("api_error") == "prompt_too_long"
        # Claude hat mehrmals angesetzt und die Form nie getroffen. Bei demselben Text ginge es wieder so.
        an_der_anfrage |= ergebnis.get("subtype") == "error_max_structured_output_retries"
        raise Abgelehnt(422 if an_der_anfrage else 503, f"Claude meldet: {str(ergebnis.get('result'))[:300]}")
    if werkzeug and not isinstance(ergebnis.get("structured_output"), dict):
        raise Abgelehnt(422, "Claude antwortet nicht in der verlangten Form")
    return ergebnis


def zweck(text, werkzeug):
    """Wozu gefragt wird, erkennbar am Werkzeug und an den festen Sätzen des Archivs."""
    name = werkzeug and werkzeug["name"]
    if name == "steuerfelder":
        return "Steuerfelder"
    if name == "hinweis":
        return "Hinweis"
    if name != "DocumentClassifierSchema":
        return "sonstiges"
    # Die Vorgaben hängt das Archiv hinter den Beleg, deshalb zählt nur, was nach ihrem letzten Vorkommen steht.
    _, gefunden, danach = text.rpartition(VORGABEN_ANFANG)
    if not gefunden:
        return "Vorschläge"
    return "Prüfung" if PRUEFEN_ANFANG in danach else "erster Durchgang"


def gezaehlt(ausgabe, gelungen):
    """Eingabe, aus dem Zwischenspeicher gelesene Eingabe und Ausgabe; None, wenn Claude keinen Verbrauch nennt."""
    unbekannt = {"ein": None, "cache": None, "aus": None}
    try:
        verbrauch = json.loads(ausgabe)["usage"]
        werte = {
            "ein": int(verbrauch.get("input_tokens") or 0) + int(verbrauch.get("cache_creation_input_tokens") or 0),
            "cache": int(verbrauch.get("cache_read_input_tokens") or 0),
            "aus": int(verbrauch.get("output_tokens") or 0),
        }
    except (ValueError, KeyError, TypeError, AttributeError, OverflowError):
        return unbekannt
    # Nach einem Fehlschlag heißen lauter Nullen nur, dass Claude nichts gezählt hat.
    return werte if gelungen or any(werte.values()) else unbekannt


def summiere(zeilen, laenge):
    """Summen je Zeitraum (7 Zeichen der Zeit für den Monat, 10 für den Tag) und je „Zweck|Modell“."""
    summen = {}
    for zeile in zeilen:
        gruppe = summen.setdefault(zeile["zeit"][:laenge], {}).setdefault(
            f"{zeile['zweck']}|{zeile['modell']}",
            dict.fromkeys(("anfragen", "gescheitert", "unbekannt", "ein", "cache", "aus", "sekunden"), 0))
        gruppe["anfragen"] += 1
        gruppe["gescheitert"] += not zeile["gelungen"]
        gruppe["unbekannt"] += zeile["ein"] is None
        for name in ("ein", "cache", "aus"):
            gruppe[name] += zeile[name] or 0
        gruppe["sekunden"] = round(gruppe["sekunden"] + zeile["sekunden"], 1)
    return summen


def lies_protokoll(ordner):
    """Gibt die einzelnen Zeilen und die Summen der älteren Monate zurück. Abgebrochene und fremde Zeilen zählen nicht."""
    zeilen, monate = [], {}
    if (ordner / "anfragen.jsonl").exists():
        for roh in (ordner / "anfragen.jsonl").read_text(errors="replace").splitlines():
            try:
                zeile = json.loads(roh)
            except ValueError:
                continue
            if isinstance(zeile, dict) and FELDER <= zeile.keys() and isinstance(zeile["zeit"], str):
                zeilen.append(zeile)
    if (ordner / "monate.json").exists():
        monate = json.loads((ordner / "monate.json").read_text())
        if not isinstance(monate, dict):
            raise ValueError("monate.json enthält keine Monatssummen")
    return zeilen, monate


def ersetze(datei, inhalt):
    neu = datei.with_name(f"{datei.name}.neu")
    neu.write_text(inhalt)
    neu.replace(datei)


def anfragen(monat):
    return sum(summe["anfragen"] for summe in monat.values())


def verdichte(jetzt):
    nummer = jetzt.year * 12 + jetzt.month - 1 - MONATE_MIT_ZEILEN
    grenze = f"{nummer // 12:04d}-{nummer % 12 + 1:02d}"
    zeilen, monate = lies_protokoll(PROTOKOLL)
    alte = [z for z in zeilen if z["zeit"][:7] < grenze]
    if not alte:
        return
    # Erst die Summen, dann die Zeilen kürzen: Bricht es dazwischen ab, rechnet der nächste Lauf dieselben Monate neu.
    # Nie durch weniger ersetzen: Nachzügler zu einem schon verdichteten Monat löschten sonst dessen Summe.
    for monat, summe in summiere(alte, 7).items():
        if anfragen(summe) >= anfragen(monate.get(monat, {})):
            monate[monat] = summe
    ersetze(PROTOKOLL / "monate.json", json.dumps(monate, ensure_ascii=False))
    ersetze(PROTOKOLL / "anfragen.jsonl", "".join(json.dumps(z, ensure_ascii=False) + "\n" for z in zeilen if z["zeit"][:7] >= grenze))


def protokolliere(angaben):
    global verdichtet
    try:
        jetzt = datetime.now().astimezone()
        zeile = json.dumps({"zeit": jetzt.isoformat(timespec="seconds")} | angaben, ensure_ascii=False)
        with open(PROTOKOLL / "anfragen.jsonl", "a+b") as datei:
            # Nach einem Abbruch mitten im Schreiben beginnt trotzdem eine neue Zeile.
            if datei.tell():
                datei.seek(-1, os.SEEK_END)
                if datei.read(1) != b"\n":
                    zeile = "\n" + zeile
            datei.write(f"{zeile}\n".encode())
        if verdichtet != (jetzt.year, jetzt.month):
            verdichte(jetzt)
            verdichtet = jetzt.year, jetzt.month
    except Exception as grund:
        # Das Protokoll ist nie ein Grund, eine Anfrage scheitern zu lassen.
        print(f"Verbrauch nicht protokolliert: {type(grund).__name__}", flush=True)


def beantworte(anfrage):
    modell, auftrag, text, werkzeug = zerlege(anfrage)
    beginn, ausgabe, gelungen = time.monotonic(), "", False
    try:
        ausgabe, fehler = frage_claude(modell, auftrag, text, werkzeug)
        ergebnis = lies(ausgabe, fehler, werkzeug)
        gelungen = True
    finally:
        protokolliere({"modell": modell, "zweck": zweck(text, werkzeug), **gezaehlt(ausgabe, gelungen),
                       "sekunden": round(time.monotonic() - beginn, 1), "gelungen": gelungen})
    if werkzeug:
        angaben = json.dumps(ergebnis["structured_output"], ensure_ascii=False)
        nachricht = {"role": "assistant", "content": None, "tool_calls": [
            {"id": f"call_{uuid.uuid4().hex}", "type": "function", "function": {"name": werkzeug["name"], "arguments": angaben}}]}
    else:
        nachricht = {"role": "assistant", "content": ergebnis.get("result", "")}
    verbrauch = ergebnis.get("usage") or {}
    ein = sum(verbrauch.get(n) or 0 for n in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"))
    aus = verbrauch.get("output_tokens") or 0
    return {
        "id": f"chatcmpl-{uuid.uuid4().hex}", "object": "chat.completion", "created": int(time.time()), "model": modell,
        "choices": [{"index": 0, "message": nachricht, "finish_reason": "tool_calls" if werkzeug else "stop"}],
        "usage": {"prompt_tokens": ein, "completion_tokens": aus, "total_tokens": ein + aus},
    }


class Annahme(BaseHTTPRequestHandler):
    # Wer eine Leitung öffnet und nichts schickt, hält die anderen höchstens so lange auf.
    timeout = 10

    def do_POST(self):
        try:
            if self.path != "/v1/chat/completions":
                raise Abgelehnt(404, "Hier gibt es nur /v1/chat/completions")
            laenge = self.headers.get("Content-Length", "")
            if not re.fullmatch("[0-9]{1,9}", laenge) or int(laenge) > GROESSTE_ANFRAGE:
                raise Abgelehnt(413, "Die Anfrage ist zu groß oder nennt keine Länge")
            try:
                anfrage = json.loads(self.rfile.read(int(laenge)))
            except ValueError:
                raise Abgelehnt(400, "Die Anfrage ist kein JSON") from None
            status, antwort = 200, beantworte(anfrage)
        except Abgelehnt as grund:
            status, antwort = grund.status, {"error": {"message": str(grund), "type": "vermittler", "code": None, "param": None}}
        except OSError as grund:
            # Etwa ein fehlender Schlüssel oder ein voller Arbeitsspeicher.
            status, antwort = 503, {"error": {"message": f"Störung im Vermittler: {grund.strerror}", "type": "vermittler"}}
        daten = json.dumps(antwort, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(daten)))
        # Sonst fragt das Programm am anderen Ende sofort noch zweimal; wann es sich lohnt, entscheidet das Archiv.
        self.send_header("x-should-retry", "false")
        self.end_headers()
        self.wfile.write(daten)

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    # Eine Anfrage nach der anderen: Mehr als ein Claude passt nicht in den Speicher des Containers.
    HTTPServer(("0.0.0.0", 8000), Annahme).serve_forever()
