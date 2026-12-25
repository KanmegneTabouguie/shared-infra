# Services

## Endpoint reference

| Service | Host port | URL / access | Purpose |
|---|---|---|---|
| **Traefik** | `80` / `443` / `8081` | `http://localhost:8081` (dashboard) | Reverse proxy, routes by hostname (`*.localhost`) via the file provider. |
| **Postgres 17** | `5432` | `localhost:5432` (DBeaver) | 1 server, **1 DB + 1 role per project**. PostGIS + pgvector, native arm64. |
| **Qdrant** | `6333` / `6334` | `http://localhost:6333/dashboard` | Vector DB, **1 collection per project**. |
| **Redis** | `6379` | `localhost:6379` | Cache / BullMQ / shared logical DBs (per-project index). |
| **LiteLLM** | `4000` | `http://localhost:4000/v1` · `/health` | One OpenAI-compatible gateway → Azure + Anthropic. |
| **OTel Collector** | `4317` / `4318` | OTLP gRPC / HTTP | Telemetry ingestion → Grafana Cloud. |
| **Authentik** | `9100` / `9443` | `http://localhost:9100` | Self-hosted SSO (OIDC/SAML/LDAP). Reuses PG + Redis. |
| **NATS** | `4222` / `8222` | `http://localhost:8222` (monitor) | JetStream event bus (HR lifecycle, etc.). |
| **n8n** | `5678` | `http://n8n.localhost` · `http://localhost:5678` | Workflow automation. Reuses PG (DB `n8n`). |
| **Vaultwarden** | `8200` | `http://vault-pw.localhost` · `http://localhost:8200` | Secret vault; break-glass home for the age key. |
| **Indra** *(opt-in `ingest`)* | `8090` | `http://localhost:8090` · `/healthz` · `/convert` | OCR / parse (PDF/scan/images → Markdown). |
| **Odoo** *(opt-in `hr`)* | `8069` | `http://odoo.localhost` · `http://localhost:8069` | HR source of record; reuses PG (role `odoo`, own `odoo` DB). Emits JML events → NATS. |
| **cloudflared** *(opt-in `tunnel`)* | — | outbound tunnel | Public exposure via Cloudflare Tunnel + Access. |
| **Presidio analyzer** *(opt-in `safety`)* | `5001` | `presidio-analyzer:3000/analyze` | PII detection (content-safety / DLP). |
| **Presidio anonymizer** *(opt-in `safety`)* | `5002` | `presidio-anonymizer:3000/anonymize` | PII redaction/masking. |

> **Evals** are a one-shot runner, not a service: `make eval` runs the promptfoo suite
> (`evals/`) on the shared network with model + judge routed through LiteLLM. See
> [Content Safety & Evals](safety-evals.md).

## Cloud-free capabilities (no local container)

| Capability | Provider | Shared creds in `.env` |
|---|---|---|
| Models (chat + embeddings) | **Azure OpenAI** + **Anthropic** | `AZURE_*`, `ANTHROPIC_API_KEY` |
| App telemetry | **Grafana Cloud** (EU) | `GRAFANA_CLOUD_OTLP_*` |
| LLM observability | **Langfuse — self-hosted on the box** (`langfuse.kanmegne.com`) | `LANGFUSE_*` |
| Transactional email (outbound) | **Resend** | `RESEND_API_KEY`, `EMAIL_FROM` |
| Inbound email (routing → Gmail) | **Cloudflare Email Routing** | — (DNS/dashboard, no env) |
| Object storage (S3-compat) | **Cloudflare R2** | `R2_*` |

> Email is a two-direction capability (Resend out, Cloudflare Routing in) on one brand domain — see [Email](email.md).

## Per-project isolation — mandatory

| Capability | Isolation per project |
|---|---|
| Postgres | 1 database + 1 role — `postgres://project_x:…@postgres:5432/project_x` |
| Qdrant | 1 collection — `project_x_<usage>` |
| Redis | 1 logical DB index or key prefix |
| LiteLLM | alias (stateless) |
| Traefik / cloudflared | 1 hostname — `*.localhost` / `*.kanmegne.com` |
| Observability | 1 `service.name` + `project` resource attribute |
| Cloudflare R2 | **1 bucket per project** |
| Resend (outbound email) | tag / `from` per project (shared key) — `noreply@<proj>.kanmegne.com`, see [Email](email.md) |
| Cloudflare Email Routing (inbound) | role address via catch-all → Gmail (`<proj>@kanmegne.com`) |

## The LLM gateway (LiteLLM)

Backend = OpenAI-compatible `/v1` + aliases. One proxy translates Azure (deployments + `api-version`),
routes, and centralises keys:

```
backend → LiteLLM :4000 → tier-standard = azure/gpt-4o-mini
                        → tier-premium  = anthropic/sonnet
                        → embed         = azure/text-embedding-3-small
```

Projects set `LITELLM_BASE_URL=http://litellm:4000` and use alias names only. The gateway is also where the
**hard cost cap** lives — see [Observability & Cost](observability-cost.md).

**Adding an Azure AI Foundry model.** Foundry's niche vs Azure OpenAI is Azure-*hosted* non-OpenAI models
(Llama/Mistral/Phi). Front them with this same gateway via the `azure_ai/` provider — the config ships an
example alias **`tier-opensource`** (`model: azure_ai/<your-Foundry-deployment>`, `api_base`/`api_key` from
`AZURE_AI_*`). It's **inert until `AZURE_AI_*` are set** and doesn't affect the other aliases. Routing it
through LiteLLM keeps the **budget cap + Langfuse tracing** intact — i.e. you never bypass the cost brake.

## Gotchas worth knowing

- **Postgres init scripts run once** (on a fresh `pg_data` volume). On an already-initialised volume, a
  new per-project DB/role is created at runtime by `scripts/new-project-db.sh` (idempotent) — this is why
  the `n8n` role must be created explicitly on existing installs.
- **Traefik uses the file provider**, not Docker labels — add a route under `traefik/dynamic/<svc>.yml`.
- **LiteLLM needs ~1.5 GB** (`mem_limit: 1536m`) — a 512 MB cap OOM-kills it under request load.
- **Authentik caches auth** — a login attempted before the password is set stays cached-failed until a
  restart.
