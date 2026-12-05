# Getting Started

## Prerequisites

- **Docker Desktop** (Apple Silicon) running.
- **Make** (ships with macOS Command Line Tools).
- A filled **`.env`** — either copy the template or decrypt the committed `.env.sops` (see
  [Secrets & Vaultwarden](secrets.md)).

## First boot

```bash
# 1. the external shared network (idempotent)
make net

# 2. secrets — EITHER fill the template …
cp .env.example .env && $EDITOR .env
#    … OR, if you hold the age key, decrypt the committed encrypted file
make secrets-decrypt            # .env.sops → .env

# 3. bring up the always-on stack
make infra-up
```

`make infra-up` starts: Traefik, Postgres, Qdrant, Redis, LiteLLM, OTel Collector, Authentik, NATS, n8n,
Vaultwarden — then prints the port map.

## Make targets

| Target | What it does |
|---|---|
| `make net` | Create the external `shared-infra-net` Docker network (idempotent). |
| `make infra-up` | Decrypt secrets if needed, then start the always-on stack. |
| `make infra-down` | Stop the stack (keeps volumes / data). |
| `make down` | Stop **all** profiles (tunnel + ingest + hr too). |
| `make tunnel-up` | Add cloudflared (external exposure, opt-in). |
| `make ingest-up` | Add Indra OCR (heavy, opt-in). |
| `make hr-up` | Add ERPNext HR stack (MariaDB + ~8 containers, opt-in, heavy). |
| `make ps` / `make logs` | Container status / follow logs. |
| `make secrets-decrypt` | `.env.sops` → `.env` (auto-run by `infra-up` if `.env` absent). |
| `make secrets-encrypt` | `.env` → `.env.sops` (run after editing secrets). |
| `make secrets-edit` | Edit secrets in place (decrypt → `$EDITOR` → re-encrypt on save). |

## Profiles (opt-in, not in the default stack)

Heavy or occasional services are gated behind Compose **profiles** so the default `make infra-up` stays
lean:

- **`hr`** → ERPNext (the authoritative HR source emitting JML events to NATS). `make hr-up`.
- **`ingest`** → Indra OCR proxy (PDF/scan → Markdown). `make ingest-up`.
- **`tunnel`** → cloudflared (public exposure via Cloudflare Tunnel + Access). `make tunnel-up`.

## Consuming the stack from a project

A project's compose file declares the shared network as external and points at capabilities by name:

```yaml
networks:
  shared-infra-net:
    external: true

services:
  my-app:
    networks: [shared-infra-net]
    environment:
      - DATABASE_URL=postgres://my_app:…@postgres:5432/my_app
      - QDRANT_URL=http://qdrant:6333
      - LITELLM_BASE_URL=http://litellm:4000
      - OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector:4318
```

Create the project's isolated DB + role with the helper:

```bash
./scripts/new-project-db.sh <project> <password>   # idempotent
```

See the **[Services](services.md)** reference for every endpoint and the mandatory per-project isolation
rules.
