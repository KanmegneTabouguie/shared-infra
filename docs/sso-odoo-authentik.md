# Runbook — SSO Odoo ↔ Authentik (OpenID Connect)

> Reproducible setup for logging into **Odoo** (`erp.kanmegne.com`) through **Authentik**
> (`auth.kanmegne.com`) using OpenID Connect. Rebuild/DR replay guide. **No secrets here** — they live
> in `.env.prod.sops` / the Authentik+Odoo DBs (both backed up). Built end-to-end 2026-12-11.

## Why it's shaped this way (the two hard lessons)

1. **Odoo core `auth_oauth` is incompatible with Authentik.** It only does OAuth2 *implicit*
   (`response_type=token`), which Authentik (OIDC-strict) rejects with `unsupported_response_type`.
   → We use the **OCA `auth_oidc`** module (authorization-code flow, `response_type=code`), baked into a
   **custom Odoo image** (`odoo/Dockerfile`: stock odoo + `python-jose` + the vendored module).
2. **TLS terminates at Cloudflare; the tunnel speaks plain HTTP to Traefik.** So every app behind it
   *thinks* it's on `http://` unless told otherwise. That broke two things until fixed with a Traefik
   middleware that sets `X-Forwarded-Proto: https` (`traefik/dynamic.prod/middlewares.yml → https-proto`),
   applied to **both** the `erp` and `auth` routers:
   - Odoo built an `http://…/auth_oauth/signin` **redirect_uri** → Authentik *Redirect URI mismatch*.
   - Authentik served its flow SPA as `http://` → the browser blocked it as **mixed-content**
     ("The request failed and the interceptors did not return an alternative response").

## The request chain

```
browser (https)
  → Cloudflare Access (SSO owner-only; auth.* is NOT Access-gated — it's the IdP)
  → tunnel → Traefik  (https-proto middleware → X-Forwarded-Proto: https)
  → access-verifier   (validates the Access JWT: team domain + per-app AUD)   [erp only]
  → Odoo  → "Log in with Authentik"
  → Authentik  (OIDC authorization-code + PKCE)         login: username | email | matricule(UPN)
  → Odoo exchanges the code at token_endpoint, validates the id_token via JWKS,
    reads user_id=<matricule> → matches the Odoo user whose oauth_uid = that matricule
  → Odoo session
```

## Identity model
- Each person has a **6-digit matricule** (e.g. `100001`) = the stable unique ID.
- It is the Authentik user attribute `matricule` **and** `upn` (so it's typable at login), and it is
  emitted as the OIDC `user_id` claim (custom scope mapping) **inside the id_token**
  (`include_claims_in_id_token=True`) → Odoo keys the user on it (`res.users.oauth_uid`).
- Authentik login accepts **username · email · matricule(UPN)** (identification stage `user_fields`).

---

## Part A — Authentik (run in `docker exec -i shared-authentik-worker ak shell`)

### A1. Create/Update an employee (admin example)
```python
import os
from authentik.core.models import User, Group
u, _ = User.objects.update_or_create(
    username="kanmegnea",
    defaults=dict(name="Andre Kanmegne", email="kanmegnea@gmail.com", is_active=True,
        attributes={"matricule":"100001","nom":"Kanmegne","prenom":"Andre",
                    "departement":"IT","team":"IT","upn":"100001"}))   # upn=matricule → typable login
u.set_password(os.environ["PW"])      # pass the password via `docker exec -e PW=…` — never inline
u.save()
admins = Group.objects.filter(is_superuser=True).first()               # "authentik Admins"
u.ak_groups.add(admins); u.save()
```

### A2. Allow login by matricule (UPN) — once, on the identification stage
```python
from authentik.stages.identification.models import IdentificationStage
s = IdentificationStage.objects.get(name="default-authentication-identification")
s.user_fields = ["email", "username", "upn"]; s.save()      # upn carries the matricule
```

### A3. OAuth2 provider + application + the `user_id` claim mapping
```python
from authentik.providers.oauth2.models import (OAuth2Provider, ScopeMapping,
    RedirectURI, RedirectURIMatchingMode)
from authentik.flows.models import Flow
from authentik.crypto.models import CertificateKeyPair
from authentik.core.models import Application

# Odoo core expects a `user_id` claim (OIDC gives `sub`) → emit the matricule as user_id:
um, _ = ScopeMapping.objects.update_or_create(name="odoo-user_id",
    defaults=dict(scope_name="profile", description="Odoo needs user_id",
        expression='return {"user_id": request.user.attributes.get("matricule") or request.user.username}'))
std = list(ScopeMapping.objects.filter(scope_name__in=["openid","email","profile"]))
flow = Flow.objects.get(slug="default-provider-authorization-implicit-consent")
cert = CertificateKeyPair.objects.get(name__startswith="authentik Self-signed")

prov, _ = OAuth2Provider.objects.update_or_create(name="odoo", defaults=dict(
    client_type="confidential",                 # code flow uses a client_secret
    authorization_flow=flow, signing_key=cert))
prov.grant_types = ["authorization_code", "refresh_token"]
prov.include_claims_in_id_token = True          # ← puts user_id(matricule) INTO the id_token
prov.redirect_uris = [RedirectURI(RedirectURIMatchingMode.STRICT,
    "https://erp.kanmegne.com/auth_oauth/signin")]
prov.save()
prov.property_mappings.set(std + [um])
Application.objects.update_or_create(slug="odoo", defaults=dict(name="Odoo (HR/ERP)", provider=prov))
print("CLIENT_ID", prov.client_id, "CLIENT_SECRET", prov.client_secret)   # note them for Part B
```

Authentik endpoints for this app (slug `odoo`):
| | URL |
|---|---|
| authorize | `https://auth.kanmegne.com/application/o/authorize/` |
| token | `https://auth.kanmegne.com/application/o/token/` |
| userinfo | `https://auth.kanmegne.com/application/o/userinfo/` |
| JWKS | `https://auth.kanmegne.com/application/o/odoo/jwks/` |

---

## Part B — Odoo

### B1. Custom image (already in the repo)
`odoo/Dockerfile` = stock `odoo:17` + `pip install python-jose[cryptography]` + the vendored OCA
`auth_oidc` module copied to `/mnt/extra-addons` (added to `addons_path` in `odoo/odoo.conf`).
`docker-compose.yml` builds it as `shared-infra-odoo:17`. `make prod-up` builds on the box (amd64).
> Gotcha: the repo's root `.gitignore` has `data/` — a `!odoo/extra-addons/**/data/` exception keeps the
> vendored module's `data/` dir (its install would fail without `data/auth_oauth_data.xml`).

### B2. Install the module (one-shot; stop the service first, it can't run twice)
```bash
PROD="docker compose -f docker-compose.yml -f docker-compose.prod.yml --profile tunnel --profile hr"
$PROD build odoo
$PROD stop odoo
$PROD run --rm -T odoo odoo -d odoo -i auth_oidc --without-demo=all --stop-after-init
$PROD up -d odoo
```

### B3. Configure the provider (`docker exec -i shared-odoo odoo shell -d odoo --no-http --db_host=postgres --db_user=odoo --db_password=$ODOO_DB_PASSWORD`)
```python
import os
p = env["auth.oauth.provider"].search([("name","=","Authentik")], limit=1) \
    or env["auth.oauth.provider"].create({"name": "Authentik"})
p.write({
    "flow": "id_token_code",            # OIDC authorization-code (NOT the core implicit)
    "client_id": "<CLIENT_ID from A3>",
    "client_secret": os.environ["CS"],  # pass via `docker exec -e CS=…` — never inline
    "auth_endpoint":       "https://auth.kanmegne.com/application/o/authorize/",
    "token_endpoint":      "https://auth.kanmegne.com/application/o/token/",
    "jwks_uri":            "https://auth.kanmegne.com/application/o/odoo/jwks/",
    "validation_endpoint": "https://auth.kanmegne.com/application/o/userinfo/",
    "scope": "openid email profile", "enabled": True, "body": "Log in with Authentik"})
# Link the Odoo user to the matricule the id_token carries:
admin = env.ref("base.user_admin")
admin.write({"oauth_uid": "100001", "oauth_provider_id": p.id, "name": "Andre Kanmegne"})
# Make Odoo build https absolute URLs (the public entry is always https):
icp = env["ir.config_parameter"].sudo()
icp.set_param("web.base.url", "https://erp.kanmegne.com")
icp.set_param("web.base.url.freeze", "True")
env.cr.commit()
```

---

## Part C — Edge (in the repo; `terraform apply` + a box deploy)
- **Traefik** `traefik/dynamic.prod/`: `middlewares.yml` defines `https-proto`
  (`customRequestHeaders: X-Forwarded-Proto: https`); it's on the **`odoo` router** (`[https-proto,
  access-jwt]`) and the **`authentik` router** (`[https-proto]`, no access-jwt — it's the IdP).
- **Terraform** `terraform/cloudflare-tunnel.tf`: an `erp.kanmegne.com` ingress → `http://traefik:80`,
  a DNS CNAME, and an Access application+policy (owner-only). `output odoo_erp_app_aud`.
- **Secrets** (`.env.prod.sops`): `ACCESS_TEAM_DOMAIN=https://<team>.cloudflareaccess.com` (else the
  access-verifier is "not configured" → 403), `ACCESS_AUD_TAGS` must include the Odoo Access-app AUD,
  and `ODOO_DB_PASSWORD` / `ODOO_ADMIN_PASSWORD`.

## Gotchas (ranked by how long each cost)
| Symptom | Cause | Fix |
|---|---|---|
| `unsupported_response_type` at Authentik | core `auth_oauth` sends `response_type=token` | OCA `auth_oidc`, flow `id_token_code` |
| *Redirect URI mismatch* (`http://…`) | tunnel is http → Odoo builds http redirect_uri | `https-proto` on the `erp` router |
| flow SPA: *interceptors did not return…* | Authentik saw `scheme=http` → mixed-content | `https-proto` on the `auth` router |
| `access-verifier not configured` (403) | `ACCESS_TEAM_DOMAIN` empty | set it in `.env.prod.sops` |
| `oauth_error=2` Access Denied | logged in as a user with no matricule, or id_token lacks `user_id` | log in as the matching user; `include_claims_in_id_token=True` + the mapping |
| module install: *File not found data/…* | `.gitignore` `data/` dropped the vendored dir | the `!odoo/extra-addons/**/data/` exception |

## Dev stack (Mac) — the split-horizon twist
The Mac dev stack mirrors this (own Authentik instance at `authentik.localhost`, Odoo at
`odoo.localhost`, plain http — no `https-proto` needed). One difference: on `localhost` the Odoo
container can't resolve `authentik.localhost`, so the provider splits the endpoints —
**browser** redirect via `authentik.localhost`, **back-channel** (token/jwks/userinfo) via the Docker
service name `http://shared-authentik-server:9000/…`. This works because `auth_oidc` validates the
id_token `aud` (=client_id) but **not** `iss`. Dev redirect URI: `http://odoo.localhost/auth_oauth/signin`.

## Verify (headless, before the browser test)
```bash
# authorize URL must be response_type=code + https redirect_uri:
docker exec shared-odoo python3 -c "import urllib.request,re,html;from urllib.parse import urlparse,parse_qs;\
h=urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:8069/web/login',headers={'Host':'erp.kanmegne.com','X-Forwarded-Proto':'https','X-Forwarded-Host':'erp.kanmegne.com'})).read().decode();\
print(parse_qs(urlparse(html.unescape(re.search(r'href=\"(https://auth[^\"]+)\"',h).group(1))).query))"
# erp gate (no token) must be 'missing Access token', not 'not configured':
curl -s https://erp.kanmegne.com/ -o /dev/null -w '%{http_code}\n'   # 302 → Cloudflare Access
```
Then: browse `https://erp.kanmegne.com` → Access SSO → "Log in with Authentik" → Odoo.
