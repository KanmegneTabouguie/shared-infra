# shared-infra

> One Docker Compose stack of **mutualised capabilities** shared by every project running locally on an
> Apple-Silicon Mac (16 GB RAM). Instead of each project booting its own database, vector store, proxy,
> SSO and telemetry pipeline, they all consume **one** shared set — isolated logically per project.

[![CI](https://github.com/KanmegneTabouguie/shared-infra/actions/workflows/ci.yml/badge.svg)](https://github.com/KanmegneTabouguie/shared-infra/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://github.com/KanmegneTabouguie/shared-infra/blob/main/LICENSE)

---

## The core design decision — a resource-aware local vs. cloud-free split

A single 16 GB Mac can't host a production-shaped platform *and* every side-project's containers. So the
stack splits capabilities by **how often and how heavily they're used**:

- **Local containers** — latency-sensitive, hit on every request: **Traefik** (reverse proxy, routing by
  hostname), **Postgres 17** (native-arm64, PostGIS + pgvector), **Qdrant**, **Redis**, **LiteLLM** (one
  LLM gateway), **OTel Collector**, **Authentik** (SSO), **NATS** (event bus), **n8n** (automation),
  **Vaultwarden** (secret vault), plus opt-in **Indra** (OCR) / **Odoo** (HR) / **cloudflared**.
- **Cloud-free EU** — heavy or occasional, **zero local RAM**: models (Azure + Anthropic), app telemetry
  (Grafana Cloud), transactional email (Resend), object storage (Cloudflare R2). *(LLM-trace
  observability is **self-hosted Langfuse** on the box — a tenant, not a cloud backend.)*

!!! tip "The golden rule"
    *A project keeps its **own** app containers; the **capabilities** (data, AI, network, telemetry,
    email, storage) are mutualised.* Each project is isolated logically: one DB / one Qdrant collection /
    one Traefik hostname / one OTel `service.name` / one R2 bucket.

## Why it exists

Keep the Mac's footprint minimal while still giving every side-project a **production-shaped** platform
(SSO, observability, a vector DB, an LLM gateway), with **dev/prod parity** where it matters — the local
Postgres major mirrors the former cluster's CNPG 17.

## Quick start

```bash
cp .env.example .env     # fill the cloud creds (or: make secrets-decrypt if you have the age key)
make infra-up            # bring up the shared stack
```

Then point each project at the shared network (`shared-infra-net`): `postgres:5432` · `qdrant:6333` ·
`litellm:4000` · `otel-collector:4318` · `nats:4222`.

See **[Getting Started](getting-started.md)** for the full workflow, **[Services](services.md)** for the
capability reference, and **[Secrets & Vaultwarden](secrets.md)** for the SOPS encryption model.

## At a glance

| Layer | Where | Services |
|---|---|---|
| **Lightweight local containers** | `shared-infra` (Docker) | Traefik · Postgres · Qdrant · Redis · LiteLLM · OTel Collector · Authentik · NATS · n8n · Vaultwarden · (Indra / Odoo / cloudflared opt-in) |
| **Cloud-free (shared creds)** | hosted EU, 0 local RAM | Azure + Anthropic (models) · Grafana Cloud (app telemetry) · Resend (email) · Cloudflare R2 (object storage) |
| **Self-hosted on the box** | LLM observability | **Langfuse** (tenant, `langfuse.kanmegne.com`) — LiteLLM's trace callback target (was Langfuse Cloud) |
