#!/usr/bin/env bash
# =============================================================================
# authentik-add-oidc-app.sh — create (idempotent) an OAuth2/OIDC provider +
# application in the shared Authentik, so ANY app that speaks OIDC can use
# Authentik for SSO. Reusable (Langfuse, and every future app). The DB-onboarding
# equivalent is new-project-db.sh.
#
#   ./scripts/authentik-add-oidc-app.sh <slug> "<Display Name>" <redirect-uri>
#   ex: ./scripts/authentik-add-oidc-app.sh langfuse "Langfuse" \
#         https://langfuse.kanmegne.com/api/auth/callback/custom
#
# Prints (capture into the APP's own .env — the secret is sensitive, don't log it):
#   CLIENT_ID=...
#   CLIENT_SECRET=...
#   ISSUER=https://auth.kanmegne.com/application/o/<slug>/
#
# Prereq: runs ON THE BOX (the authentik-server container must be up). It drives
# Authentik via `ak shell` (Django ORM) — the API-token path is dead on this
# instance, so we mirror the existing `odoo`/`ktayl-iam` providers via the ORM.
# Idempotent: re-running updates the same provider/app (safe).
# =============================================================================
set -euo pipefail

SLUG="${1:?usage: authentik-add-oidc-app.sh <slug> \"<name>\" <redirect-uri>}"
NAME="${2:?display name required}"
REDIRECT="${3:?redirect-uri required}"
AUTH_DOMAIN="${AUTH_DOMAIN:-auth.kanmegne.com}"
AK="$(docker ps --format '{{.Names}}' | grep -i authentik-server | head -1)"
[ -n "$AK" ] || { echo "❌ authentik-server container not found (is shared-infra up?)" >&2; exit 1; }

docker exec -i \
  -e AK_SLUG="$SLUG" -e AK_NAME="$NAME" -e AK_REDIRECT="$REDIRECT" -e AK_DOMAIN="$AUTH_DOMAIN" \
  "$AK" ak shell 2>/dev/null <<'PY'
import os
from authentik.providers.oauth2.models import OAuth2Provider, RedirectURI, RedirectURIMatchingMode
from authentik.core.models import Application, PropertyMapping
from authentik.flows.models import Flow
from authentik.crypto.models import CertificateKeyPair

slug = os.environ["AK_SLUG"]; name = os.environ["AK_NAME"]
url = os.environ["AK_REDIRECT"]; domain = os.environ["AK_DOMAIN"]

flow = Flow.objects.get(slug="default-provider-authorization-implicit-consent")
key = CertificateKeyPair.objects.get(name="authentik Self-signed Certificate")
names = [
    "authentik default OAuth Mapping: OpenID 'openid'",
    "authentik default OAuth Mapping: OpenID 'email'",
    "authentik default OAuth Mapping: OpenID 'profile'",
]
maps = list(PropertyMapping.objects.filter(name__in=names))

# redirect URI — tolerate both the 3-arg (typed) and 2-arg dataclass shapes across versions
try:
    from authentik.providers.oauth2.models import RedirectURIType
    ruri = RedirectURI(matching_mode=RedirectURIMatchingMode.STRICT, url=url,
                       redirect_uri_type=RedirectURIType.AUTHORIZATION)
except Exception:
    ruri = RedirectURI(RedirectURIMatchingMode.STRICT, url)

# grant_types is an explicit per-provider field in Authentik 2026.x — if left empty the
# authorize view rejects with "Invalid grant_type for provider" → "The request is otherwise
# malformed" (invalid_request). The standard web-login set:
GRANTS = ["authorization_code", "refresh_token"]

prov, _ = OAuth2Provider.objects.get_or_create(
    name=slug,
    defaults=dict(client_type="confidential", authorization_flow=flow, signing_key=key,
                  sub_mode="hashed_user_id", issuer_mode="per_provider", grant_types=GRANTS),
)
prov.authorization_flow = flow
prov.signing_key = key
prov.grant_types = GRANTS
prov.redirect_uris = [ruri]
prov.save()
prov.property_mappings.set(maps)

app, _ = Application.objects.get_or_create(slug=slug, defaults=dict(name=name, provider=prov))
if app.provider_id != prov.pk:
    app.provider = prov
    app.save()

print("CLIENT_ID=%s" % prov.client_id)
print("CLIENT_SECRET=%s" % prov.client_secret)
print("ISSUER=https://%s/application/o/%s/" % (domain, app.slug))
PY
