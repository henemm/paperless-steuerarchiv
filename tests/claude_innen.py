"""Spricht für tests/test_claude.sh so mit dem Server, wie Claude Desktop es täte: startet, was dort eingetragen ist.

claude_innen.py <Eintrag>   Eingabe: je Zeile ein Aufruf als [Werkzeug, Angaben]. Ausgabe: Werkzeugliste und Antworten.
"""

import json
import os
import subprocess
import sys
from pathlib import Path

HEIM = Path.home()
eintrag = json.loads((HEIM / "Library/Application Support/Claude/claude_desktop_config.json").read_text())["mcpServers"][sys.argv[1]]
aufrufe = [json.loads(zeile) for zeile in sys.stdin if zeile.strip()]

with (HEIM / "protokoll").open("a") as protokoll:
    server = subprocess.Popen(
        [eintrag["command"], *eintrag["args"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=protokoll, text=True, cwd="/",
        env=os.environ | eintrag.get("env", {}),
    )


def sende(methode, angaben, nummer=None):
    nachricht = {"jsonrpc": "2.0", "method": methode, "params": angaben}
    server.stdin.write(json.dumps(nachricht if nummer is None else nachricht | {"id": nummer}) + "\n")
    server.stdin.flush()
    while nummer is not None:
        zeile = server.stdout.readline()
        if not zeile:
            sys.exit(f"Der Server hat sich beendet ({server.wait()})")
        antwort = json.loads(zeile)
        if antwort.get("id") == nummer:
            return antwort


sende("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "probe", "version": "1"}}, 0)
sende("notifications/initialized", {})
werkzeuge = sorted(w["name"] for w in sende("tools/list", {}, 1)["result"]["tools"])
antworten = []
for nummer, (name, angaben) in enumerate(aufrufe, 2):
    antwort = sende("tools/call", {"name": name, "arguments": angaben}, nummer)
    ergebnis = antwort.get("result", {})
    antworten.append({
        "geht": "result" in antwort and not ergebnis.get("isError", False),
        "inhalt": ergebnis.get("structuredContent") or ergebnis.get("content") or antwort.get("error"),
    })
# Was andere Programme auf demselben Rechner sehen, solange der Server läuft.
with (HEIM / "prozesse").open("ab") as prozesse:
    for datei in Path("/proc").glob("[0-9]*/cmdline"):
        try:
            prozesse.write(datei.read_bytes().replace(b"\0", b" ") + b"\n")
        except OSError:
            pass
server.stdin.close()
server.wait(20)
print(json.dumps({"werkzeuge": werkzeuge, "antworten": antworten}, ensure_ascii=False))
