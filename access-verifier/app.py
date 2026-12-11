"""access-verifier — Cloudflare Access JWT validator for Traefik forwardAuth.

Traefik's `access-jwt` middleware calls GET /verify for every request on a public router.
We validate the `Cf-Access-Jwt-Assertion` header (or the CF_Authorization cookie) that
Cloudflare Access injects for authenticated requests:

  - RS256 signature against the team JWKS (https://<team>.cloudflareaccess.com/cdn-cgi/access/certs)
  - audience (`aud`) in the allow-list (one AUD tag per Access application)
  - issuer (`iss`) == the team domain, plus exp/iat present

200 -> allow (Traefik proxies to the app); 403 -> deny. This closes the internal-bypass hole:
a forged header reaching traefik over the Docker network fails the signature/aud check (PLAN fix C).

Config (env): ACCESS_TEAM_DOMAIN=https://<team>.cloudflareaccess.com  ·  ACCESS_AUD_TAGS=tag1,tag2
"""
import os

import jwt
from flask import Flask, request
from jwt import PyJWKClient

TEAM = os.environ.get("ACCESS_TEAM_DOMAIN", "").rstrip("/")
AUDS = [a.strip() for a in os.environ.get("ACCESS_AUD_TAGS", "").split(",") if a.strip()]
CERTS_URL = f"{TEAM}/cdn-cgi/access/certs" if TEAM else ""

app = Flask(__name__)
_jwks_client = None


def _jwks():
    # Lazily build + cache the JWKS client (it caches signing keys internally).
    global _jwks_client
    if _jwks_client is None:
        _jwks_client = PyJWKClient(CERTS_URL)
    return _jwks_client


@app.get("/healthz")
def healthz():
    return ("ok", 200)


@app.get("/verify")
def verify():
    # Misconfigured (no team domain / no AUD) -> fail closed.
    if not TEAM or not AUDS:
        return ("access-verifier not configured", 403)

    token = request.headers.get("Cf-Access-Jwt-Assertion") or request.cookies.get("CF_Authorization")
    if not token:
        return ("missing Access token", 403)

    try:
        signing_key = _jwks().get_signing_key_from_jwt(token).key
        jwt.decode(
            token,
            signing_key,
            algorithms=["RS256"],
            audience=AUDS,          # token `aud` must intersect the allow-list
            issuer=TEAM,
            options={"require": ["exp", "iat", "aud", "iss"]},
        )
    except Exception:  # noqa: BLE001 — any validation failure is a 403, never a 500 that fails open
        return ("invalid Access token", 403)

    return ("ok", 200)
