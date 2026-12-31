"""Gegenstelle für tests/test_vermittler.sh: fragt den Vermittler an wie Paperless, aus einem Container im selben Netz."""

import json
import socket
import sys
import urllib.error
import urllib.request

ADRESSE = "http://vermittler:8000/v1/chat/completions"
SCHEMA = {"type": "object", "properties": {"title": {"type": "string"}}, "required": ["title"]}
WERKZEUG = {"type": "function", "function": {"name": "DocumentClassifierSchema", "description": "x", "parameters": SCHEMA}}


def pruefe(bedingung, was):
    if not bedingung:
        sys.exit(f"FEHLT {was}")


def frage(text="Rechnung", *, roh=None, **mehr):
    anfrage = {
        "model": "haiku",
        "messages": [{"role": "system", "content": "Ordne ein."}, {"role": "user", "content": text}],
        "tools": [WERKZEUG], "tool_choice": "required", "parallel_tool_calls": True,
    } | mehr
    anfrage = {name: wert for name, wert in anfrage.items() if wert is not None}
    daten = json.dumps(anfrage).encode() if roh is None else roh
    try:
        with urllib.request.urlopen(urllib.request.Request(ADRESSE, daten, {"Content-Type": "application/json"}), timeout=30) as a:
            status, kopf, inhalt = a.status, a.headers, a.read()
    except urllib.error.HTTPError as fehler:
        status, kopf, inhalt = fehler.code, fehler.headers, fehler.read()
    pruefe(kopf["x-should-retry"] == "false", f"das Programm am anderen Ende wiederholt nicht von selbst ({status})")
    return status, json.loads(inhalt)


def gesehen(antwort):
    aufruf = antwort["choices"][0]["message"]["tool_calls"][0]
    pruefe(aufruf["type"] == "function" and aufruf["function"]["name"] == "DocumentClassifierSchema", "Name des Werkzeugs")
    return json.loads(aufruf["function"]["arguments"])


def antworten():
    status, antwort = frage("/hilfe @geheim Größe 5 m²")
    pruefe(status == 200 and antwort["choices"][0]["finish_reason"] == "tool_calls", f"Werkzeugaufruf ({status} {antwort})")
    pruefe(antwort["usage"] == {"prompt_tokens": 7, "completion_tokens": 5, "total_tokens": 12}, "Verbrauch")
    da = gesehen(antwort)
    nach = lambda name: da["argv"][da["argv"].index(name) + 1]  # noqa: E731
    pruefe(nach("--model") == "haiku" and nach("--system-prompt") == "Ordne ein." and json.loads(nach("--json-schema")) == SCHEMA,
           "Modell, Auftrag und Form kommen an")
    pruefe(da["text"].endswith("/hilfe @geheim Größe 5 m²") and da["text"][0] not in "/@!#", "der Text beginnt nie mit einem Befehl")
    pruefe(not any("Größe" in teil for teil in da["argv"]), "der Text steht nicht in der Prozessliste")
    pruefe(nach("--tools") == "" and nach("--setting-sources") == "" and {"-p", "--restricted", "--strict-mcp-config",
           "--disable-slash-commands", "--no-session-persistence"} <= set(da["argv"]), "ohne Werkzeuge, Einstellungen und Ablage")
    pruefe(da["ordner"] == da["heim"] == [] and not da["heim_ist_ordner"], "leere Ordner")
    pruefe(da["umgebung"]["CLAUDE_CODE_OAUTH_TOKEN"] == "schluessel-der-probe", "Schlüssel")
    pruefe("ANTHROPIC_API_KEY" not in da["umgebung"], "ein Schlüssel mit Kosten je Token kommt nie an")
    da = gesehen(frage([{"type": "text", "text": "Teil eins"}, {"type": "text", "text": "Teil zwei"}])[1])
    pruefe("Teil eins\nTeil zwei" in da["text"], "Text in Teilen")
    pruefe(da["ordner"] == da["heim"] == [], "von der vorigen Anfrage bleibt nichts liegen")
    status, antwort = frage(tools=None, tool_choice=None)
    pruefe(status == 200 and antwort["choices"][0]["finish_reason"] == "stop", "Antwort als Text")
    pruefe("--json-schema" not in json.loads(antwort["choices"][0]["message"]["content"])["argv"], "ohne Werkzeug keine Form")


def ablehnen():
    bild = [{"type": "image_url", "image_url": {"url": "data:,x"}}]
    for was, angaben in {
        "Bilder": {"text": bild}, "Datenstrom": {"stream": True}, "zwei Werkzeuge": {"tools": [WERKZEUG] * 2},
        "Modell als Schalter": {"model": "--mcp-config"}, "kein JSON": {"roh": b"{"}, "eine Liste": {"roh": b"[]"},
        "ohne Text": {"messages": []}, "frühere Antworten": {"messages": [{"role": "assistant", "content": "x"}]},
        "Nullzeichen im Auftrag": {"messages": [{"role": "system", "content": "a\0b"}, {"role": "user", "content": "x"}]},
    }.items():
        status, antwort = frage(**angaben)
        pruefe(status == 400 and antwort["error"]["message"], f"{was}: {status}")


def stoerungen():
    for fall, soll in {"anmeldung": 503, "kontingent": 503, "modell": 503, "absturz": 503, "haengt": 503,
                       "zu_lang": 422, "form_verfehlt": 422, "schema": 422, "ohne_ergebnis": 422}.items():
        status, antwort = frage(f"Geheimer Inhalt STÖRUNG {fall}")
        pruefe(status == soll, f"{fall}: {status} statt {soll}")
        pruefe(antwort["error"]["message"] and "Geheimer Inhalt" not in antwort["error"]["message"], f"{fall}: Grund ohne Inhalt")
    # Eine Leitung, auf der nichts kommt, hält die anderen nicht dauerhaft auf.
    with socket.create_connection(("vermittler", 8000)):
        pruefe(frage()[0] == 200, "nach allen Störungen geht es weiter")


{"antworten": antworten, "ablehnen": ablehnen, "stoerungen": stoerungen}[sys.argv[1]]()
