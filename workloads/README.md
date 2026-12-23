# Workloads — the tenant catalog

A **tenant** is an app (or set of apps) that runs *on* shared-infra. It brings only **its own
containers**; it **borrows** the mutualised capabilities — one Postgres DB + role, a pgvector schema
(or a Qdrant collection if enabled), a Redis logical DB, the LiteLLM gateway, the OTel `service.name`,
and Authentik SSO. This directory is the **catalog + onboarding recipe**, not the app code — each
tenant's code lives in its own repo (e.g. `retrieva-app`) and is deployed as an overlay that joins the
`shared-infra-net` network.

> The three folders mirror the taxonomy of the sister **Azure AKS lab** (`azure-cloud-platform`):
> `enterprise/` · `startup/` · `ai/`. Same mental model on both substrates — see
> [`docs/adr/0001-two-substrates.md`](../docs/adr/0001-two-substrates.md) for *why two substrates*.

## The three categories

| Category | What it is | Reference tenant | Hosting split |
|---|---|---|---|
| **`enterprise/`** | ktayl-solution insurance IS domains (claims, HR, compliance, SSO) — the *cloud-migration / portfolio* view of the IS whose real home is the on-prem ThinkPad k3s cluster | ktayl domains | backend + data → box; UI → Vercel |
| **`startup/`** | lean product apps | **Retrieva** (real product, pre-launch) | frontend → Vercel; backend/crew/worker → box |
| **`ai/`** | the AI platform tier — LLM gateway, RAG, MCP, tracing, PII guardrail | LiteLLM + pgvector RAG + Langfuse + Presidio | mostly already shared-infra core |

## The rules every tenant follows

1. **Borrow, don't duplicate.** Use `scripts/new-project-db.sh <tenant> <pass>` → a DB + `<tenant>` (rw)
   role + `<tenant>_ro` (read-only, for DBeaver prod). Vectors → a pgvector schema in that DB (Qdrant is
   off on the 12 GB box). Cache → a Redis logical DB index. LLM → a LiteLLM **virtual key** with a
   per-tenant budget (see [`docs/per-tenant-llm-budgets.md`](../docs/per-tenant-llm-budgets.md)).
2. **`mem_limit` on every container** (like the shared services) so packing is deterministic and one
   runaway tenant can't OOM-kill Postgres. Ballpark: web/API `256–512m`, worker `256m`.
3. **Hosting-placement litmus** — *does it need the private data layer?* **Yes → the box. No → Vercel.**
   Frontends on Vercel cost **0 box RAM**.
4. **Telemetry markers** — emit to `otel-collector:4318` with a distinct `service.name` +
   `deployment.environment=prod`; LLM calls go through LiteLLM so cost + traces land in Langfuse.
5. **Leave a trace** — each tenant's repo carries its own runbook (deploy/rollback/what-broke); the
   platform-level decisions live in [`docs/adr/`](../docs/adr/).

## Onboard a tenant (recipe)

```bash
# 1. Shared data + roles (on the box):
./scripts/new-project-db.sh <tenant> "<strong-pass>"        # makes <tenant> + <tenant>_ro

# 2. LiteLLM virtual key with a budget (see docs/per-tenant-llm-budgets.md)

# 3. Deploy the tenant's own overlay (from ITS repo) onto shared-infra-net, e.g.:
#    docker compose --env-file ../shared-infra/.env -f docker-compose.shared.yml up -d

# 4. Public API via the tunnel: add api.<tenant>.kanmegne.com to the Cloudflare Tunnel config +
#    a router in traefik/dynamic.prod/<tenant>.yml (template in middlewares.yml).
#    Frontend → Vercel (CNAME <tenant>.kanmegne.com), API base set in Vercel env.

# 5. CD (auto-deploy on merge): the tenant repo's own .github/workflows/deploy.yml reaches the box
#    via `cloudflared access ssh` (single-level host retrieva-deploy.kanmegne.com — NOT ssh.int.*) with
#    the ci_deploy service token + a dedicated deploy key. Repo secrets: CF_ACCESS_CLIENT_ID/SECRET +
#    BOX_SSH_PRIVATE_KEY. Full pattern + gotchas: docs/operator-notes.md §9/§11. Refs: retrieva-backend, ktayl-iam.
```

See each category's `README.md` for its specifics.
