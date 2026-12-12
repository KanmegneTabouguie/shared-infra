# ADR 0005 — One Langfuse project per product (log each LLM call once)

**Status:** Accepted · **Date:** 2026-12-12 · **Owner:** @KanmegneTabouguie

## Context

shared-infra's telemetry splits in two: **app traces → Grafana Cloud** (OTLP) and **LLM traces →
Langfuse Cloud**. Until now Langfuse used **one shared project** (`shared-infra`), with per-product
isolation done by **tags** (`"tags":["project:retrieva"]` / `session_id` / `user_id`) in each request's
metadata — mirroring the LiteLLM gateway's single global `langfuse_otel` callback.

Two facts force a rethink:

1. **Langfuse Cloud Hobby (free)** = **50k units/month**, **30-day** data retention, 2 users, and
   **unlimited projects**. *(The pricing page doesn't state what happens past 50k — watch the org usage
   page before you get close.)*
2. **Every observation is one unit.** If the **gateway** logs a generation for an LLM call **and** the
   **app SDK** also logs a generation for the same call, that call is billed **twice** — effectively
   halving the 50k budget.

Langfuse traces come from two owners that behave differently:

| Source | Wiring | Per-product? |
|---|---|---|
| **Gateway LLM calls** (LiteLLM `langfuse_otel` callback, `litellm/config.yaml`) | **one global** callback → one project | not without per-key config |
| **App-level SDK** (backend + crew): agent/retrieval/tool **spans** + **prompt management** | each app holds `LANGFUSE_*` keys | **yes, cleanly** (prompts are already project-scoped) |

## Decision

**One Langfuse project per product** — added to shared-infra's per-project isolation set (DB/role ·
Qdrant collection · Traefik host · OTel `service.name` · R2 bucket · **Langfuse project**). Each product
sets its **own** `<PRODUCT>_LANGFUSE_PUBLIC_KEY`/`_SECRET_KEY` in its overlay; the shared
`LANGFUSE_*` keys are reserved for shared-infra's own/platform use.

**Log each LLM call exactly once — one owner per call:**

- **Gateway owns generations** — model, tokens, **cost** (the `langfuse_otel` callback).
- **App SDK owns only its own spans** — agent steps, retrieval, tools — **plus prompt management**. The
  app must **not** also log a generation for a call the gateway already logged.

**Phased rollout:**

- **Phase 1 (now) — app-SDK per-project; gateway shared + tag-isolated.** Each product's app/agent spans
  + prompts go to **its own** project. Gateway LLM-call generations stay in the shared `shared-infra`
  project, isolated by `project:` tags (the single global LiteLLM callback is unchanged). Simplest
  coherent rule; each call still logged once (gateway = generation, app = spans).
- **Phase 2 (when complete per-product traces are wanted) — per-key logging + `trace_id` propagation.**
  Give each product a **LiteLLM virtual key** carrying **that product's** Langfuse credentials, so the
  gateway sends its generations to the **product's** project. The app passes its **`trace_id`** in the
  request metadata; the gateway generation then **nests under the app's trace, inside the same project**
  → complete traces, every call counted once, and **no per-app wiring beyond the trace id**. Costs **no
  extra units**, so the free plan is **not** a reason to defer it.

## Consequences

- **Positive:** true per-product isolation (prompts + spans scoped to each product's project); each LLM
  call counted **once** → the 50k free budget isn't silently halved by double-logging; a clean upgrade
  path (Phase 2) that adds complete nested traces at **zero** extra unit cost.
- **Negative / trade-offs:**
  - **Phase 1:** gateway generations live in the shared project, so a product's own project has spans
    **without the LLM cost/generation** until Phase 2 (cross-project nesting isn't possible).
  - Creating the per-product Langfuse project + keys is a **manual onboarding step** (see the onboarding
    checklist); the shared keys must be **overridden** in the product overlay or traces land in the
    shared project.
  - **30-day retention** — for longer-term numbers, **export the cost/latency aggregates you care about
    to Grafana** (where app telemetry already lives).

**Quota protection (both phases):** set a **sample rate** on high-volume / low-value paths; **don't trace
health checks or eval runs in prod** (`OTEL_V2=OFF` already keeps non-LLM spans out of Langfuse); treat
synthetic/dev load accordingly.

## Alternatives rejected

- **Keep one shared project, tag-only isolation** (the prior model) — fine for filtering, but no
  per-product project boundary, and no path to per-product cost ownership.
- **Send full Langfuse keys with every request** — the **most** per-app wiring and gives nothing that
  per-key logging (Phase 2, keys on the virtual key + just a `trace_id` from the app) doesn't.
- **Self-host Langfuse v3 on the box** — removes the unit cap **and** the 30-day limit, but needs
  **ClickHouse + Redis + S3-compatible storage (R2 works)** alongside the existing Postgres (~3–4 GB
  RAM) and is one more **stateful** service to back up and patch. **Escape hatch if you keep hitting
  50k — a later step, not a starting point.**

## Reference implementation

**Retrieva** — project `retrieva` in the Langfuse org `KanmegneAndre`; backend + crew point at
`RETRIEVA_LANGFUSE_*` (pending project creation + key wiring).
