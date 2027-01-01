"""Startet im Container einen der drei Teile der Verbindung: starten.py lesen|pflegen|anmeldung

Der MCP-Server nimmt seine Schlüssel nur aus der Umgebung. Stünden sie in compose.yaml oder archiv.conf,
legte Docker sie im Klartext auf die unverschlüsselte Systemplatte. Deshalb liest sie erst dieses Programm.
"""

import functools
import inspect
import os
import sys
from importlib.metadata import version
from pathlib import Path
from typing import Annotated

import umsaetze

# Für diese Fassung ist die Ergänzung in mit_wortteilen geprüft.
GEPRUEFT = "0.6.3"
NIE = "add_note,delete_note,delete_document,upload_document,create_taxonomy_item,update_taxonomy_item,delete_taxonomy_item"
# Nur Komfort für Claude: Die Grenze zieht das Archiv über das Konto.
ROLLEN = {
    "lesen": {"PAPERLESS_MCP_READ_ONLY": "true", "PAPERLESS_MCP_DISABLED_TOOLS": "get_task,run_saved_view"},
    "pflegen": {"PAPERLESS_MCP_READ_ONLY": "false", "PAPERLESS_MCP_DISABLED_TOOLS": f"get_task,run_saved_view,{NIE}"},
}


def geheimnis(name):
    return (Path("/run/secrets") / name).read_text().strip()


def mit_wortteilen():
    """Gibt search_documents den Parameter text: Die einfache Suche des Archivs findet ein Wort auch in zusammengesetzten.

    Der MCP-Server kann sie schon, bietet sie am Werkzeug aber nicht an. Alles Übrige bleibt, wie es der Hersteller vorsieht.
    """
    if version("mcp-server-paperless") != GEPRUEFT:
        sys.exit(f"Die Suche nach Wortteilen ist nur für mcp-server-paperless {GEPRUEFT} geprüft: mit_wortteilen in starten.py anpassen.")
    from mcp_server_paperless.tools import core
    from pydantic import Field

    text = Annotated[str | None, Field(pattern=r"\S", max_length=4096, description=(
        "Plain words, found in title and content also inside longer words, ignoring case: 'rinne' finds 'Dachrinne'. "
        "Several words must all occur; next to other words a number only matches from its first digit. Prefer this over query for ordinary words, above all in German; "
        "use query for operators, fields and phrases. Combines with all filters except more_like_id."
    ))]

    async def suche(ctx, *, text=None, ordering=None, page, page_size, **filter):
        namen, frage = core.SelectionFilters(**filter).parts(ordering)
        frage = frage.model_copy(update={"text": text})
        return await core.services(ctx).documents.search(namen, frage, page=page, page_size=page_size)

    # Die Hülle des Herstellers gibt Angaben zum Werkzeug weiter, die Typen aber nur, wenn sie auf der äußeren Funktion stehen.
    neu = core.boundary(functools.update_wrapper(suche, core.search_documents))
    ctx, *rest = inspect.signature(core.search_documents).parameters.values()
    zusatz = inspect.Parameter("text", inspect.Parameter.KEYWORD_ONLY, default=None, annotation=text)
    neu.__signature__ = inspect.signature(core.search_documents).replace(parameters=[ctx, zusatz, *rest])
    neu.__annotations__ = core.search_documents.__annotations__ | {"text": text}
    core.provider.remove_tool("search_documents")
    core.provider.tool(tags={core.TOOLSET}, annotations=core.ANNOTATIONS["search_documents"])(neu)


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
    os.environ.clear()
    os.environ.update(umgebung)
    mit_wortteilen()
    if rolle == "lesen":
        from mcp_server_paperless.tools import core

        umsaetze.haenge_ein(core)
    from mcp_server_paperless.cli import main_http

    main_http()


if __name__ == "__main__":
    main()
