"""Startet im Container einen der drei Teile der Verbindung: starten.py lesen|pflegen|anmeldung

Der MCP-Server nimmt seine Schlüssel nur aus der Umgebung. Stünden sie in compose.yaml oder archiv.conf,
legte Docker sie im Klartext auf die unverschlüsselte Systemplatte. Deshalb liest sie erst dieses Programm.
"""

import os
import sys
from pathlib import Path

NIE = "add_note,delete_note,delete_document,upload_document,create_taxonomy_item,update_taxonomy_item,delete_taxonomy_item"
# Nur Komfort für Claude: Die Grenze zieht das Archiv über das Konto.
ROLLEN = {
    "lesen": {"PAPERLESS_MCP_READ_ONLY": "true", "PAPERLESS_MCP_DISABLED_TOOLS": "get_task,run_saved_view"},
    "pflegen": {"PAPERLESS_MCP_READ_ONLY": "false", "PAPERLESS_MCP_DISABLED_TOOLS": f"get_task,run_saved_view,{NIE}"},
}


def geheimnis(name):
    return (Path("/run/secrets") / name).read_text().strip()


def main():
    rolle = sys.argv[1]
    # Docker reicht Umleitungen aus seinen eigenen Einstellungen an jeden Container weiter.
    umgebung = {name: wert for name, wert in os.environ.items() if not name.lower().endswith("_proxy")}
    if rolle == "anmeldung":
        umgebung |= {"FASTMCP_HOME": "/anmeldung", "FASTMCP_LOG_LEVEL": "WARNING", "FASTMCP_CHECK_FOR_UPDATES": "off"}
        os.execve(sys.executable, [sys.executable, "/app/anmeldung.py"], umgebung)
    umgebung |= ROLLEN[rolle] | {
        "PAPERLESS_URL": "http://webserver:8000",
        "PAPERLESS_TOKEN": geheimnis(f"archiv-{rolle}"),
        "PAPERLESS_MCP_TOOLSETS": "core",
        "PAPERLESS_MCP_HTTP_HOST": "0.0.0.0",
        "PAPERLESS_MCP_HTTP_PORT": "8000",
        "PAPERLESS_MCP_HTTP_ALLOWED_HOSTS": f"mcp-{rolle}",
        "PAPERLESS_MCP_HTTP_AUTH_TOKENS": geheimnis(f"intern-{rolle}"),
    }
    os.execvpe("mcp-server-paperless-http", ["mcp-server-paperless-http"], umgebung)


main()
