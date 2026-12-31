#!/usr/bin/env python3
"""Steht in Probeläufen ohne Docker für den Paperless-Container, siehe MAC_DOCKER in mac.sh.

Merkt sich in der Datei ARCHIV_ERSATZ je Dokument die Inhalte seiner Fassungen und ordnet sie zu wie empfangen.py.
Liegt daneben eine Datei „abriss“, nimmt es alles an, aber die Verbindung reißt vor der Bestätigung ab.
"""

import hashlib
import json
import os
import sys
from pathlib import Path

if sys.argv[1] == "inspect":
    print(f"/{sys.argv[-1]} true")
    sys.exit()

ablage = Path(os.environ["ARCHIV_ERSATZ"])
dokumente = json.loads(ablage.read_text()) if ablage.exists() else []
eingabe = sys.stdin.buffer
eingabe.read(int(eingabe.readline()))  # das Empfangsprogramm
meldungen = []
for _ in range(int(eingabe.readline())):
    kopf = b""
    while not kopf.endswith(b"\0"):
        kopf += eingabe.read(1)
    summe, frueher, groesse, name = kopf[:-1].decode().split(" ", 3)
    inhalt = eingabe.read(int(groesse)).decode()
    if hashlib.sha256(inhalt.encode()).hexdigest() != summe:
        sys.exit("ERSATZ: Prüfsumme passt nicht")
    if any(inhalt in d for d in dokumente):
        meldungen.append(f"schon vorhanden: {name}")
        continue
    zu = [d for d in dokumente if frueher in (hashlib.sha256(f.encode()).hexdigest() for f in d)]
    if zu:
        zu[0].append(inhalt)
    else:
        dokumente.append([inhalt])
    meldungen.append(f"eingelesen: {name}")
ablage.write_text(json.dumps(dokumente))
if ablage.with_name("abriss").exists():
    sys.exit(255)
print(*meldungen, sep="\n")
