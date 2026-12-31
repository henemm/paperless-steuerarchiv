#!/usr/bin/env python3
"""Ersatzprogramm für claude in tests/test_vermittler.sh: kein Netz, kein Abo.

Der Text bestimmt, was geschieht: „STÖRUNG <Name>“ spielt eine Störung nach, wie claude 2.1.358 sie meldet. Sonst
nennt die Antwort alles, was beim Programm angekommen ist.
"""

import json
import os
import sys
import time
from pathlib import Path

argv, text = sys.argv[1:], sys.stdin.read()
schema = argv[argv.index("--json-schema") + 1] if "--json-schema" in argv else None
fall = text.split("STÖRUNG ")[1].split()[0] if "STÖRUNG " in text else ""


def ende(status=0, **angaben):
    print(json.dumps({"type": "result", "subtype": "success", "is_error": status != 0, "result": "", **angaben}))
    sys.exit(status)


match fall:
    case "anmeldung":
        ende(1, api_error_status=401, result="Failed to authenticate. API Error: 401 OAuth access token is invalid.")
    case "kontingent":
        ende(1, api_error_status=429, result="You've hit your limit")
    case "modell":
        ende(1, api_error_status=404, result="There's an issue with the selected model")
    case "zu_lang":
        ende(1, api_error_status=None, api_error="prompt_too_long", result="Prompt is too long")
    case "form_verfehlt":
        ende(1, subtype="error_max_structured_output_retries")
    case "schema":
        print("Error: --json-schema is not a valid JSON Schema: data/type", file=sys.stderr)
        sys.exit(1)
    case "absturz":
        print("Segmentation fault", file=sys.stderr)
        sys.exit(139)
    case "ohne_ergebnis":
        ende(result="Dazu sage ich nichts.")
    case "haengt":
        # Das Kind hält die Ausgabe offen, auch wenn nur das Programm selbst beendet wird.
        os.fork()
        time.sleep(60)

gesehen = {
    "argv": argv, "text": text, "umgebung": dict(os.environ), "ordner": os.listdir(),
    "heim": os.listdir(os.environ["HOME"]), "heim_ist_ordner": Path.cwd() == Path(os.environ["HOME"]),
}
Path(os.environ["HOME"], "spur").write_text(text)
Path("spur").write_text(text)
ende(**({"structured_output": gesehen} if schema else {"result": json.dumps(gesehen)}), usage={"input_tokens": 7, "output_tokens": 5})
