# Authentik App Registration (local)

How to register an application against the **local shared-infra Authentik** — the self-hosted
equivalent of a Microsoft Entra ID *app registration*. Covers both user SSO (OIDC) and
service-to-service (M2M client-credentials).

> **Why Authentik, not Entra.** Entra's *app registration* = Authentik's **Provider + Application**
> pair. You get the same primitives: a Client ID/secret, redirect URIs, scopes/claims, and a
> machine-to-machine flow. The difference is *where*: everything runs locally in the shared-infra
> Docker stack, there is **no cluster `auth.*` host anymore** (the minicloud cluster was discarded).

## Entra ID → Authentik mapping

| Entra ID (app registration) | Authentik |
|---|---|
| App registration | **Application** (catalog entry) + **Provider** (the auth engine) |
| Application (Client) ID | **Client ID** |
| Directory (Tenant) ID | implicit — one Authentik instance; config via `.well-known` |
| Client secrets / certificates | **Client secret** / **Signing Keys** |
| Redirect URIs | **Redirect URIs** (on the Provider) |
| API permissions / Expose an API | **Scopes & Scope Mappings** (property mappings) |
| Supported account types | **Policy / Group bindings** on the Application |
| Service principal (daemon app) | **client-credentials** flow + service account |

## Where Authentik lives (shared-infra)

| | Value |
|---|---|
| Services | `authentik-server` (web/API) + `authentik-worker`, image `ghcr.io/goauthentik/server:2026.8.7` |
| Backing | shared Postgres (DB `authentik`) + Redis (DB index 1) — no dedicated container |
| Admin UI (browser) | `http://localhost:9100` **or** `http://authentik.localhost` (Traefik, **HTTP only**) |
| First login | user `akadmin`, password = `AUTHENTIK_BOOTSTRAP_PASSWORD` in `.env` |
| In-cluster URL (containers) | `http://shared-authentik-server:9000` |

## OIDC endpoints a consumer will use

For a provider whose Application **slug** is `<slug>`:

```
Issuer       http://localhost:9100/application/o/<slug>/
Discovery    http://localhost:9100/application/o/<slug>/.well-known/openid-configuration
Authorize    http://localhost:9100/application/o/<slug>/authorize/
Token        http://localhost:9100/application/o/<slug>/token/
JWKS         http://localhost:9100/application/o/<slug>/jwks/
UserInfo     http://localhost:9100/application/o/<slug>/userinfo/
```

## Register an app (user SSO — OIDC)

1. **Log in** as `akadmin` on `http://localhost:9100`.
2. **Applications → Providers → Create → OAuth2/OpenID Provider**:
    - *Name*: e.g. `retrieva`
    - *Authorization flow*: `default-provider-authorization-explicit-consent`
    - *Client type*: **Confidential** (server app) or **Public** (SPA/PKCE)
    - **Redirect URIs**: your app's callback, e.g. `http://localhost:3000/api/auth/callback/authentik`
    - *Signing Key*: the default
    - → Authentik returns a **Client ID** + **Client Secret** (= Entra's Application ID + secret).
3. **Applications → Applications → Create**: set *Name* + *Slug* (`<slug>`) and bind the Provider.
   The slug fixes the endpoint URLs above.
4. **Access control**: on the Application, add a *Policy / Group binding* to decide who may log in
   (≈ Entra "supported account types" / conditional access).
5. **Custom scopes/claims** (optional): *Customization → Property Mappings → Scope Mapping*, then add
   them to the Provider (≈ Entra "Expose an API" / API permissions).

## Register a daemon app (M2M — client-credentials)

Same OAuth2 Provider, no browser. The backend requests a token directly:

```bash
curl -s http://localhost:9100/application/o/<slug>/token/ \
  -d grant_type=client_credentials \
  -d client_id=<CLIENT_ID> \
  -d client_secret=<CLIENT_SECRET> \
  -d scope=openid
```

This is the `retrieva-is-evaluator` pattern (ADR-0004): the IS authenticates **as a service**, never
as a human — a service account mints tokens, a human never selects/approves through it.

!!! warning "Issuer ≠ host — the mismatch trap"
    The browser reaches Authentik at `localhost:9100`, but a **containerised backend** reaches it at
    `shared-authentik-server:9000`. If the backend validates a JWT against a URL that differs from the
    token's `iss` claim → `invalid_token` / issuer mismatch (the trailing-slash + mint-vs-external-host
    bug we hit on `retrieva-is-evaluator`).

    **Rule:** pick **one canonical Authentik URL** (recommended: `http://localhost:9100`) and use it
    everywhere as issuer/discovery. For a Docker backend, either give it a network alias so it resolves
    `localhost:9100` → Authentik, or keep the issuer as the external URL while fetching JWKS from the
    internal URL — and make sure the expected `iss` matches **down to the trailing slash** (Authentik
    ends the issuer with `/`).

## Gotchas

- **`authentik.localhost` is HTTP only** (Traefik `web` entrypoint, no TLS). `https://localhost:9443`
  is self-signed. Local OIDC over plain HTTP is fine; don't carry these URLs to production.
- **Authentik caches auth** — a login attempted *before* the password is set stays cached-failed until
  a restart (`docker compose restart authentik-server authentik-worker`).
- **No cluster host.** Any old reference to `auth.10.0.0.200.nip.io` is dead — use the local URLs.
