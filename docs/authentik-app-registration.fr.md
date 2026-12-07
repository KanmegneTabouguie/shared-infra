# Enregistrement d'app Authentik (local)

Comment enregistrer une application contre l'**Authentik local de shared-infra** — l'équivalent
auto-hébergé d'un *app registration* Microsoft Entra ID. Couvre le SSO utilisateur (OIDC) **et** le
service-à-service (M2M client-credentials).

> **Pourquoi Authentik, pas Entra.** L'*app registration* d'Entra = le couple **Provider +
> Application** d'Authentik. Mêmes primitives : Client ID/secret, redirect URIs, scopes/claims et un
> flux machine-to-machine. La différence est le *où* : tout tourne en local dans la stack Docker
> shared-infra, il n'y a **plus de host cluster `auth.*`** (le cluster minicloud a été discardé).

## Correspondance Entra ID → Authentik

| Entra ID (app registration) | Authentik |
|---|---|
| App registration | **Application** (entrée catalogue) + **Provider** (le moteur d'auth) |
| Application (Client) ID | **Client ID** |
| Directory (Tenant) ID | implicite — une seule instance Authentik ; config via `.well-known` |
| Secrets / certificats clients | **Client secret** / **Signing Keys** |
| Redirect URIs | **Redirect URIs** (sur le Provider) |
| API permissions / Expose an API | **Scopes & Scope Mappings** (property mappings) |
| Supported account types | **Bindings de policies/groupes** sur l'Application |
| Service principal (app daemon) | flux **client-credentials** + service account |

## Où tourne Authentik (shared-infra)

| | Valeur |
|---|---|
| Services | `authentik-server` (web/API) + `authentik-worker`, image `ghcr.io/goauthentik/server:2026.8.7` |
| Backing | Postgres partagé (DB `authentik`) + Redis (DB index 1) — pas de conteneur dédié |
| UI admin (navigateur) | `http://localhost:9100` **ou** `http://authentik.localhost` (Traefik, **HTTP uniquement**) |
| 1ère connexion | user `akadmin`, mot de passe = `AUTHENTIK_BOOTSTRAP_PASSWORD` dans `.env` |
| URL interne (conteneurs) | `http://shared-authentik-server:9000` |

## Endpoints OIDC qu'une app consommera

Pour un provider dont le **slug** d'Application est `<slug>` :

```
Issuer       http://localhost:9100/application/o/<slug>/
Discovery    http://localhost:9100/application/o/<slug>/.well-known/openid-configuration
Authorize    http://localhost:9100/application/o/<slug>/authorize/
Token        http://localhost:9100/application/o/<slug>/token/
JWKS         http://localhost:9100/application/o/<slug>/jwks/
UserInfo     http://localhost:9100/application/o/<slug>/userinfo/
```

## Enregistrer une app (SSO utilisateur — OIDC)

1. **Connexion** en `akadmin` sur `http://localhost:9100`.
2. **Applications → Providers → Create → OAuth2/OpenID Provider** :
    - *Name* : ex. `retrieva`
    - *Authorization flow* : `default-provider-authorization-explicit-consent`
    - *Client type* : **Confidential** (app serveur) ou **Public** (SPA/PKCE)
    - **Redirect URIs** : le callback de ton app, ex. `http://localhost:3000/api/auth/callback/authentik`
    - *Signing Key* : celle par défaut
    - → Authentik renvoie un **Client ID** + **Client Secret** (= Application ID + secret d'Entra).
3. **Applications → Applications → Create** : *Name* + *Slug* (`<slug>`) + lier le Provider.
   Le slug fixe les URLs d'endpoints ci-dessus.
4. **Contrôle d'accès** : sur l'Application, ajoute un *binding de policy/groupe* pour décider qui peut
   se connecter (≈ « supported account types » / conditional access d'Entra).
5. **Scopes/claims custom** (optionnel) : *Customization → Property Mappings → Scope Mapping*, puis
   ajoute-les au Provider (≈ « Expose an API » / API permissions d'Entra).

## Enregistrer une app daemon (M2M — client-credentials)

Même Provider OAuth2, sans navigateur. Le backend demande un token directement :

```bash
curl -s http://localhost:9100/application/o/<slug>/token/ \
  -d grant_type=client_credentials \
  -d client_id=<CLIENT_ID> \
  -d client_secret=<CLIENT_SECRET> \
  -d scope=openid
```

C'est le pattern `retrieva-is-evaluator` (ADR-0004) : l'IS s'authentifie **en tant que service**, jamais
en tant qu'humain — un service account émet les tokens, aucun humain ne sélectionne/approuve au travers.

!!! warning "Issuer ≠ host — le piège du mismatch"
    Le navigateur atteint Authentik sur `localhost:9100`, mais un **backend conteneurisé** l'atteint sur
    `shared-authentik-server:9000`. Si le backend valide un JWT contre une URL différente du claim `iss`
    du token → `invalid_token` / issuer mismatch (le bug slash-final + mint-vs-host-externe qu'on a eu
    sur `retrieva-is-evaluator`).

    **Règle :** choisis **une URL Authentik canonique** (recommandé : `http://localhost:9100`) et
    utilise-la partout comme issuer/discovery. Pour un backend Docker, soit donne-lui un alias réseau
    pour résoudre `localhost:9100` → Authentik, soit garde l'issuer = l'URL externe tout en récupérant
    le JWKS sur l'URL interne — en vérifiant que le `iss` attendu matche **jusqu'au slash final**
    (Authentik termine l'issuer par `/`).

## Gotchas

- **`authentik.localhost` est en HTTP uniquement** (entrypoint Traefik `web`, pas de TLS).
  `https://localhost:9443` est self-signed. L'OIDC local en HTTP est acceptable ; ne reporte pas ces
  URLs en production.
- **Authentik cache l'auth** — une connexion tentée *avant* la définition du mot de passe reste
  cached-failed jusqu'à un redémarrage (`docker compose restart authentik-server authentik-worker`).
- **Plus de host cluster.** Toute référence à `auth.10.0.0.200.nip.io` est morte — utilise les URLs locales.
