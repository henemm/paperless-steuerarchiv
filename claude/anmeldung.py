"""Anmeldung vor den beiden MCP-Servern: Claude meldet sich hier an, der Betreiber bestätigt es mit seinem GitHub-Konto.

Unter <Adresse>/lesen/mcp und <Adresse>/pflegen/mcp liegt je ein eigener Zugang; eine Anmeldung gilt nur für einen.
Wer nicht das eine erlaubte GitHub-Konto hat, bekommt keine Anmeldung. Dieses Programm kennt keinen Schlüssel zum Archiv.
"""

import contextlib
import os
from pathlib import Path
from urllib.parse import urlsplit

import httpx2
import uvicorn
from fastmcp.client.transports import StreamableHttpTransport
from fastmcp.server import create_proxy
from fastmcp.server.auth import AccessToken, TokenVerificationError, TokenVerifier
from fastmcp.server.auth.oauth_proxy import OAuthProxy
from fastmcp.server.auth.oauth_proxy.upstream import OAuthError
from fastmcp.server.providers.proxy import ProxyClient
from mcp.server.auth.provider import TokenError
from mcp_server_paperless.app import OwnIcon
from starlette.applications import Starlette
from starlette.middleware import Middleware
from starlette.responses import PlainTextResponse
from starlette.routing import Mount

# Öffentliche Adresse mit Pfad, ohne Schrägstrich am Ende
ADRESSE = os.environ["ANMELDUNG_ADRESSE"].rstrip("/")
# Nummer des erlaubten GitHub-Kontos. Der Name taugt nicht: Er lässt sich ändern und dann von Fremden übernehmen.
ERLAUBT = int(os.environ["ANMELDUNG_ERLAUBT"])
# Nur die Probe stellt GitHub nach.
GITHUB = os.environ.get("ANMELDUNG_GITHUB") or "https://github.com"
GITHUB_API = os.environ.get("ANMELDUNG_GITHUB_API") or "https://api.github.com"
CLAUDE = ["https://claude.ai/api/mcp/auth_callback", "https://claude.com/api/mcp/auth_callback"]
STUNDE = 3600
MONAT = 30 * 24 * STUNDE
# So groß darf eine Anfrage vor der Anmeldung sein; eine echte braucht rund 1000 Zeichen.
GRENZE = 16 * 1024


def geheimnis(name):
    return (Path("/run/secrets") / name).read_text().strip()


class Konto(TokenVerifier):
    """Fragt GitHub bei jeder Anfrage, wem die Anmeldung gehört. Wird sie dort entzogen, gilt sie sofort nicht mehr."""

    async def verify_token(self, token):
        try:
            async with httpx2.AsyncClient(timeout=10, trust_env=False) as http:
                antwort = await http.get(f"{GITHUB_API}/user", headers={"Authorization": f"Bearer {token}", "User-Agent": "steuerarchiv"})
        except httpx2.HTTPError as fehler:
            raise TokenVerificationError("GitHub ist nicht erreichbar") from fehler
        if antwort.status_code == 401:
            return None
        # Eine Störung ist keine Ablehnung: Claude soll es später noch einmal versuchen, nicht die Anmeldung wegwerfen.
        if antwort.status_code != 200:
            raise TokenVerificationError(f"GitHub antwortet mit {antwort.status_code}")
        if antwort.json().get("id") != ERLAUBT:
            return None
        return AccessToken(token=token, client_id=str(ERLAUBT), scopes=[])


class Anmeldung(OAuthProxy):
    async def exchange_authorization_code(self, client, authorization_code):
        """Weist Fremde ab, bevor etwas für sie ausgestellt oder gespeichert wird."""
        code = await self._code_store.get(key=authorization_code.code)
        if code is None or await self._token_validator.verify_token(code.idp_tokens["access_token"]) is None:
            await self._code_store.delete(key=authorization_code.code)
            raise TokenError("invalid_grant", "Dieses GitHub-Konto hat keinen Zugang")
        return await super().exchange_authorization_code(client, authorization_code)

    async def exchange_refresh_token(self, client, refresh_token, scopes):
        """Übersetzt die eigene Fehlerkennung von GitHub. Sonst sähe Claude eine Störung und böte keine neue Anmeldung an."""
        try:
            return await super().exchange_refresh_token(client, refresh_token, scopes)
        except OAuthError as fehler:
            if fehler.error != "bad_refresh_token":
                raise
            raise TokenError("invalid_grant", "Die Anmeldung ist abgelaufen oder entzogen") from fehler


class Grenze:
    """Was Unangemeldete schicken, bleibt teils wochenlang gespeichert. Ohne Grenze füllten sie damit das Laufwerk."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        # Unter /mcp liest niemand den Inhalt, bevor die Anmeldung geprüft ist.
        if scope["type"] == "http" and not scope["path"].endswith("/mcp"):
            kopf = dict(scope["headers"])
            laenge = kopf.get(b"content-length", b"0")
            if b"transfer-encoding" in kopf or not laenge.isdigit() or int(laenge) + len(scope["query_string"]) > GRENZE:
                return await PlainTextResponse("Anfrage zu groß", 413)(scope, receive, send)
        await self.app(scope, receive, send)


def zugang(name):
    adresse = urlsplit(ADRESSE)
    anmeldung = Anmeldung(
        upstream_authorization_endpoint=f"{GITHUB}/login/oauth/authorize",
        upstream_token_endpoint=f"{GITHUB}/login/oauth/access_token",
        upstream_client_id=os.environ["ANMELDUNG_GITHUB_APP"],
        upstream_client_secret=geheimnis("github"),
        token_endpoint_auth_method="client_secret_post",
        token_verifier=Konto(),
        base_url=f"{ADRESSE}/{name}",
        allowed_client_redirect_uris=CLAUDE,
        forward_resource=False,
        enable_cimd=False,
        require_authorization_consent=True,
        # Eigener Schlüssel je Zugang: Eine Anmeldung für „lesen“ ist unter „pflegen“ wertlos.
        jwt_signing_key=f"{geheimnis('anmeldung')}-{name}",
        fastmcp_access_token_expiry_seconds=STUNDE,
        fallback_refresh_token_expiry_seconds=MONAT,
        client_registration_ttl_seconds=MONAT,
    )
    # Ohne Grenze für die Größe, sonst scheitern Seitenbilder und Dateien über 1 MB.
    ziel = StreamableHttpTransport(f"http://mcp-{name}:8000/mcp", auth=geheimnis(f"intern-{name}"), max_sse_event_size=None)
    # Kopfzeilen des Aufrufers bleiben hier. Fällt der MCP-Server aus, soll Claude einen Fehler sehen, keine leere Werkzeugliste.
    vermittler = create_proxy(
        ProxyClient(ziel, forward_incoming_headers=False),
        name=f"Dokumentenarchiv, {name}",
        auth=anmeldung,
        provider_error_strategy="raise",
    )
    app = vermittler.http_app(
        path="/mcp",
        stateless_http=True,
        host_origin_protection=True,
        allowed_hosts=[adresse.hostname],
        allowed_origins=[f"{adresse.scheme}://{adresse.netloc}"],
    )
    # Sonst führte ein Schrägstrich am Ende auf eine unverschlüsselte Adresse.
    app.router.redirect_slashes = False
    return app, [*anmeldung.get_well_known_routes("/mcp"), Mount(f"{adresse.path}/{name}", app)]


def main():
    teile = [zugang(name) for name in ("lesen", "pflegen")]

    @contextlib.asynccontextmanager
    async def laufzeit(_):
        async with contextlib.AsyncExitStack() as offen:
            for app, _wege in teile:
                await offen.enter_async_context(app.router.lifespan_context(app))
            yield

    # Ohne OwnIcon lädt die Zustimmungsseite ein Bild von einer fremden Adresse.
    app = Starlette(routes=[weg for _app, wege in teile for weg in wege], lifespan=laufzeit, middleware=[Middleware(Grenze), Middleware(OwnIcon)])
    app.router.redirect_slashes = False
    # Kein Zugriffsprotokoll: Die Adressen enthalten einmalige Anmeldecodes.
    uvicorn.run(app, host="0.0.0.0", port=8000, access_log=False, log_level="warning", server_header=False)


if __name__ == "__main__":
    main()
