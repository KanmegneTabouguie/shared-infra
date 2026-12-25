# Services

## Référence des endpoints

| Service | Port hôte | URL / accès | Rôle |
|---|---|---|---|
| **Traefik** | `80` / `443` / `8081` | `http://localhost:8081` (dashboard) | Reverse proxy, route par hostname (`*.localhost`) via le provider fichier. |
| **Postgres 17** | `5432` | `localhost:5432` (DBeaver) | 1 serveur, **1 DB + 1 rôle par projet**. PostGIS + pgvector, arm64 natif. |
| **Qdrant** | `6333` / `6334` | `http://localhost:6333/dashboard` | Vector DB, **1 collection par projet**. |
| **Redis** | `6379` | `localhost:6379` | Cache / BullMQ / DB logiques partagées (index par projet). |
| **LiteLLM** | `4000` | `http://localhost:4000/v1` · `/health` | Une passerelle OpenAI-compatible → Azure + Anthropic. |
| **OTel Collector** | `4317` / `4318` | OTLP gRPC / HTTP | Ingestion de télémétrie → Grafana Cloud. |
| **Authentik** | `9100` / `9443` | `http://localhost:9100` | SSO self-hosted (OIDC/SAML/LDAP). Réutilise PG + Redis. |
| **NATS** | `4222` / `8222` | `http://localhost:8222` (monitor) | Bus d'événements JetStream (cycle de vie RH, etc.). |
| **n8n** | `5678` | `http://n8n.localhost` · `http://localhost:5678` | Automatisation de workflows. Réutilise PG (DB `n8n`). |
| **Vaultwarden** | `8200` | `http://vault-pw.localhost` · `http://localhost:8200` | Coffre secrets ; store break-glass de la clé age. |
| **Indra** *(opt-in `ingest`)* | `8090` | `http://localhost:8090` · `/healthz` · `/convert` | OCR / parse (PDF/scan/images → Markdown). |
| **Odoo** *(opt-in `hr`)* | `8069` | `http://odoo.localhost` · `http://localhost:8069` | Source RH de référence ; réutilise PG (rôle `odoo`, base `odoo` dédiée). Émet des événements JML → NATS. |
| **cloudflared** *(opt-in `tunnel`)* | — | tunnel sortant | Exposition publique via Cloudflare Tunnel + Access. |
| **Presidio analyzer** *(opt-in `safety`)* | `5001` | `presidio-analyzer:3000/analyze` | Détection PII (content-safety / DLP). |
| **Presidio anonymizer** *(opt-in `safety`)* | `5002` | `presidio-anonymizer:3000/anonymize` | Redaction / masquage PII. |

> **Les évals** sont un runner one-shot, pas un service : `make eval` lance la suite promptfoo
> (`evals/`) sur le réseau partagé, modèle + juge routés via LiteLLM. Voir
> [Content Safety & Évals](safety-evals.md).

## Capacités cloud-free (pas de conteneur local)

| Capacité | Provider | Creds partagés dans `.env` |
|---|---|---|
| Modèles (chat + embeddings) | **Azure OpenAI** + **Anthropic** | `AZURE_*`, `ANTHROPIC_API_KEY` |
| Télémétrie app | **Grafana Cloud** (EU) | `GRAFANA_CLOUD_OTLP_*` |
| Observabilité LLM | **Langfuse — auto-hébergé sur la box** (`langfuse.kanmegne.com`) | `LANGFUSE_*` |
| Email transactionnel (sortant) | **Resend** | `RESEND_API_KEY`, `EMAIL_FROM` |
| Email entrant (routing → Gmail) | **Cloudflare Email Routing** | — (DNS/dashboard, pas d'env) |
| Object storage (S3-compat) | **Cloudflare R2** | `R2_*` |

> L'e-mail est une capacité à deux sens (Resend out, Cloudflare Routing in) sur un domaine de marque — voir [E-mail](email.md).

## Isolation par projet — obligatoire

| Capacité | Isolation par projet |
|---|---|
| Postgres | 1 database + 1 rôle — `postgres://project_x:…@postgres:5432/project_x` |
| Qdrant | 1 collection — `project_x_<usage>` |
| Redis | 1 index de DB logique ou préfixe de clés |
| LiteLLM | alias (stateless) |
| Traefik / cloudflared | 1 hostname — `*.localhost` / `*.kanmegne.com` |
| Observabilité | 1 `service.name` + attribut de ressource `project` |
| Cloudflare R2 | **1 bucket par projet** |
| Resend (e-mail sortant) | tag / `from` par projet (clé partagée) — `noreply@<proj>.kanmegne.com`, voir [E-mail](email.md) |
| Cloudflare Email Routing (entrant) | adresse de rôle via catch-all → Gmail (`<proj>@kanmegne.com`) |

## La passerelle LLM (LiteLLM)

Backend = `/v1` OpenAI-compatible + alias. Un proxy traduit Azure (deployments + `api-version`), route, et
centralise les clés :

```
backend → LiteLLM :4000 → tier-standard = azure/gpt-4o-mini
                        → tier-premium  = anthropic/sonnet
                        → embed         = azure/text-embedding-3-small
```

Les projets définissent `LITELLM_BASE_URL=http://litellm:4000` et n'utilisent que les noms d'alias. La
passerelle est aussi où vit le **cap de coût dur** — voir [Observabilité & Coûts](observability-cost.md).

**Ajouter un modèle Azure AI Foundry.** La niche de Foundry vs Azure OpenAI = des modèles NON-OpenAI
*hébergés* Azure (Llama/Mistral/Phi). On les fronte avec CETTE passerelle via le provider `azure_ai/` — la
config fournit un alias exemple **`tier-opensource`** (`model: azure_ai/<ton-déploiement-Foundry>`,
`api_base`/`api_key` depuis `AZURE_AI_*`). Il est **inerte tant que `AZURE_AI_*` ne sont pas remplies** et
n'affecte pas les autres alias. Le router via LiteLLM garde le **budget cap + le tracing Langfuse** intacts
— on ne bypasse jamais le frein de coût.

## Pièges à connaître

- **Les scripts d'init Postgres tournent une seule fois** (sur un volume `pg_data` neuf). Sur un volume
  déjà initialisé, une nouvelle DB/rôle projet est créée au runtime par `scripts/new-project-db.sh`
  (idempotent) — c'est pourquoi le rôle `n8n` doit être créé explicitement sur une install existante.
- **Traefik utilise le provider fichier**, pas les labels Docker — ajoute une route sous
  `traefik/dynamic/<svc>.yml`.
- **LiteLLM a besoin d'~1,5 Go** (`mem_limit: 1536m`) — un cap à 512 Mo l'OOM-kill sous charge.
- **Authentik met l'auth en cache** — un login tenté avant que le mot de passe soit posé reste
  cached-failed jusqu'à un redémarrage.
