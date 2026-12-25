# Architecture

![shared-infra — system design (local Mac M3)](assets/shared_infra.svg){ loading=lazy }

> Generated as **diagram-as-code** — source `diagrams/shared_infra.py` (mingrammer `diagrams` + Graphviz).
> Regenerate with `python3 diagrams/shared_infra.py` (→ PNG + SVG). Convention: **solid line = main flow ·
> dashes = dependency/cloud**, each edge carries a verb.

## The shared network

Everything joins one **external** Docker network, `shared-infra-net` (created once by `make net`). Each
project declares it as `external: true` and reaches capabilities by **service name**:

```
shared-infra/ (dedicated compose, external network « shared-infra-net »)
├── traefik          :80/:443 (+ dashboard :8081)       reverse proxy, routes by hostname
├── otel-collector   :4317/:4318   → Grafana Cloud       OTLP ingestion
├── litellm          :4000   → Azure + Anthropic         LLM gateway (callback → self-hosted Langfuse)
├── postgres         :5432   (N databases)               1 DB + 1 role per project
├── qdrant           :6333   (N collections)             1 collection per project
├── redis            :6379                                cache / BullMQ / shared logical DBs
├── authentik        :9100   (server + worker)           self-hosted SSO (OIDC/SAML/LDAP)
├── nats             :4222/:8222 (JetStream)             event bus (HR lifecycle, etc.)
├── n8n              :5678                                workflow automation
├── vaultwarden      :8200                                secret vault (SQLite, self-contained)
├── indra            :8090  (opt-in «ingest»)            OCR / parse (PDF/scan → Markdown)
├── cloudflared      (opt-in «tunnel», Access)           → traefik:80
└── odoo             :8069  (opt-in «hr», reuses PG)     HR source emitting JML events → NATS

CLOUD-FREE (EU, creds in .env):
  Azure + Anthropic (models) · Grafana Cloud (app telemetry)
  Resend (outbound email) · Cloudflare Email Routing (inbound → Gmail) · R2 (storage)
  LLM-trace observability = SELF-HOSTED Langfuse (a box tenant, langfuse.kanmegne.com) — NOT cloud

a project (Retrieva…) → shared network: Traefik(hostname) · postgres · qdrant · litellm · otel · nats
                      → direct cloud (SDK + creds):        Resend · R2
  email domain = kanmegne.com (Resend send + Cloudflare Routing receive) — see docs/email.md
```

## Why this split

The **high-frequency data engines** (Postgres / Qdrant, hit on every request) stay **local** — latency,
and no cloud quota to burn. Everything **occasional / blob / notification / heavy** (models, observability
stores, files, emails) goes **cloud-free**. Result: a minimal local footprint that still looks like a real
platform.

This is deliberately a **single-Mac twin** of the retired physical cluster: Traefik ≈ ingress ·
cloudflared ≈ tunnel · LiteLLM ≈ AI gateway · OTel ≈ telemetry layer · Postgres/Qdrant ≈ data.

## Dependencies between services

- **Authentik** reuses Postgres (DB `authentik`) + Redis (logical DB `1`) — no extra datastore.
- **n8n** reuses Postgres (DB `n8n`).
- **Odoo** reuses Postgres (role `odoo` with CREATEDB; Odoo creates/manages its own `odoo` database) — no
  dedicated datastore, unlike the ERPNext it replaced. It emits HR Joiner/Mover/Leaver events onto **NATS**
  (`HR_LIFECYCLE`, subject `hr.lifecycle.>`).
- **Vaultwarden** is deliberately **self-contained** (SQLite in its own volume, no Postgres dependency, all
  config via compose defaults) — see [Secrets & Vaultwarden](secrets.md) for why.
- **Traefik** uses the **file provider** (`traefik/dynamic/*.yml`), not the Docker provider — Docker
  Desktop's bleeding-edge API wasn't negotiated by Traefik's Docker client, so routes are declared as files.

## Operational hygiene (rules, not services)

- **Memory limits** (`mem_limit`) on every container → one project can't OOM the 16 GB Mac.
- **Log rotation** (`max-size` / `max-file`) on all services.
- **Shared data is wipeable** — treat it as reseedable, or take a periodic `pg_dump`.
- **One Makefile** orchestrates infra + N projects (`make infra-up`, `make down`, …).
