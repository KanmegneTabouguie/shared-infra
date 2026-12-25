# Architecture

![shared-infra — system design (local Mac M3)](assets/shared_infra.svg){ loading=lazy }

> Généré en **diagram-as-code** — source `diagrams/shared_infra.py` (mingrammer `diagrams` + Graphviz).
> Régénère avec `python3 diagrams/shared_infra.py` (→ PNG + SVG). Convention : **trait plein = flux
> principal · tirets = dépendance/cloud**, chaque arête porte un verbe.

## Le réseau partagé

Tout rejoint un seul réseau Docker **externe**, `shared-infra-net` (créé une fois par `make net`). Chaque
projet le déclare en `external: true` et atteint les capacités par **nom de service** :

```
shared-infra/ (compose dédié, réseau externe « shared-infra-net »)
├── traefik          :80/:443 (+ dashboard :8081)       reverse proxy, route par hostname
├── otel-collector   :4317/:4318   → Grafana Cloud       ingestion OTLP
├── litellm          :4000   → Azure + Anthropic         passerelle LLM (callback → Langfuse auto-hébergé)
├── postgres         :5432   (N databases)               1 DB + 1 rôle par projet
├── qdrant           :6333   (N collections)             1 collection par projet
├── redis            :6379                                cache / BullMQ / DB logiques partagées
├── authentik        :9100   (server + worker)           SSO self-hosted (OIDC/SAML/LDAP)
├── nats             :4222/:8222 (JetStream)             bus d'événements (cycle de vie RH, etc.)
├── n8n              :5678                                automatisation de workflows
├── vaultwarden      :8200                                coffre secrets (SQLite, autonome)
├── indra            :8090  (opt-in «ingest»)            OCR / parse (PDF/scan → Markdown)
├── cloudflared      (opt-in «tunnel», Access)           → traefik:80
└── odoo             :8069  (opt-in «hr», réutilise PG)  source RH émettant des événements JML → NATS

CLOUD-FREE (EU, creds dans .env) :
  Azure + Anthropic (modèles) · Grafana Cloud (télémétrie app)
  Resend (e-mail sortant) · Cloudflare Email Routing (entrant → Gmail) · R2 (storage)
  Observabilité des traces LLM = Langfuse AUTO-HÉBERGÉ (tenant box, langfuse.kanmegne.com) — PAS cloud

un projet (Retrieva…) → réseau partagé : Traefik(hostname) · postgres · qdrant · litellm · otel · nats
                      → cloud direct (SDK + creds) :       Resend · R2
  domaine e-mail = kanmegne.com (envoi Resend + réception Cloudflare Routing) — voir docs/email.md
```

## Pourquoi ce split

Les **data-engines à forte fréquence** (Postgres / Qdrant, touchés à chaque requête) restent **locaux** —
latence, et pas de quota cloud à cramer. Tout ce qui est **occasionnel / blob / notification / lourd**
(modèles, stores d'observabilité, fichiers, emails) part en **cloud-free**. Résultat : un footprint local
minimal qui ressemble quand même à une vraie plateforme.

C'est délibérément un **twin mono-Mac** de l'ancien cluster physique retiré : Traefik ≈ ingress ·
cloudflared ≈ tunnel · LiteLLM ≈ passerelle IA · OTel ≈ couche télémétrie · Postgres/Qdrant ≈ data.

## Dépendances entre services

- **Authentik** réutilise Postgres (DB `authentik`) + Redis (DB logique `1`) — pas de datastore en plus.
- **n8n** réutilise Postgres (DB `n8n`).
- **Odoo** réutilise Postgres (rôle `odoo` avec CREATEDB ; Odoo crée/gère sa propre base `odoo`) — pas de
  datastore dédié, contrairement à l'ERPNext qu'il remplace. Il émet les événements RH Joiner/Mover/Leaver
  sur **NATS** (`HR_LIFECYCLE`, sujet `hr.lifecycle.>`).
- **Vaultwarden** est délibérément **autonome** (SQLite dans son propre volume, pas de dépendance
  Postgres, toute la config via les défauts compose) — voir [Secrets & Vaultwarden](secrets.md) pour
  pourquoi.
- **Traefik** utilise le **provider fichier** (`traefik/dynamic/*.yml`), pas le provider Docker — l'API
  bleeding-edge de Docker Desktop n'était pas négociée par le client Docker de Traefik, donc les routes
  sont déclarées en fichiers.

## Hygiène opérationnelle (des règles, pas des services)

- **Limites mémoire** (`mem_limit`) sur chaque conteneur → un projet ne peut pas OOM le Mac de 16 Go.
- **Rotation des logs** (`max-size` / `max-file`) sur tous les services.
- **La data partagée est wipeable** — à considérer comme reseedable, ou un `pg_dump` périodique.
- **Un seul Makefile** orchestre l'infra + N projets (`make infra-up`, `make down`, …).
