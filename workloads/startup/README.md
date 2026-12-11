# startup/ — lean products

Product apps that should be **always-on** and cheap. Retrieva is the reference tenant.

## Retrieva — the reference split tenant

A **real product** (DORA third-party-ICT compliance), currently **pre-launch — no real users yet**.
Deployed **split** per the hosting-placement rule:

| Piece | Where | Why |
|---|---|---|
| Frontend (SPA/SSR) | **Vercel** | CDN + preview deploys, 0 box RAM. API base set in Vercel env → `https://api.retrieva.kanmegne.com` |
| Backend API | **box** | needs the private data layer; public via Cloudflare Tunnel at `api.retrieva.kanmegne.com` (app-JWT auth, `ALLOWED_ORIGINS` = the Vercel origin) |
| Crew + worker | **box** | background work against shared PG/pgvector/LiteLLM/Redis |

Borrows: PG DB `retrieva` + `retrieva_ro` (+ pgvector for embeddings — Qdrant is off on the 12 GB box,
so Retrieva prod uses pgvector), a LiteLLM virtual key with a budget, Redis, OTel `service.name=retrieva`,
Langfuse (`LANGFUSE_TRACING_ENVIRONMENT=production`). OCR → enable the `ingest` profile (Indra) if needed.

**Prod-ify (never commit real secrets):** replace the dev `JWT_ACCESS_SECRET` / `JWT_REFRESH_SECRET` /
`ENCRYPTION_KEY` defaults with strong values in the box `.env`; `NODE_ENV=production`; `mem_limit` on the
three box containers. Full checklist: `deploy/PLAN.md` Phase 5.

> Why not the AKS lab for Retrieva? An ephemeral cluster that self-destructs can't host a startup's
> live product. Startup prod = always-on → the Oracle box. (Retrieva *may* also appear as an AKS demo
> workload to show cloud-native deploy, but the thing with a live URL is here.)
