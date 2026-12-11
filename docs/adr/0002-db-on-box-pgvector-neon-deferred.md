# ADR 0002 — Postgres + pgvector on the box; Qdrant dropped; Neon offload deferred

**Status:** Accepted · **Date:** 2026-12-08 · **Owner:** @KanmegneTabouguie

## Context

The prod box is an Oracle Always-Free Ampere A1 with **~2 OCPU / 12 GB** (this account's allowance =
1,500 OCPU-hrs + 9,000 GB-hrs/mo run continuously), half the 24 GB the plan originally assumed for
Contabo. The full stack's `mem_limit` budget (Postgres 2g + Qdrant 3g among them) is ~11 GB — right at
the edge of 12 GB. The data layer could instead be offloaded to **Neon** (serverless Postgres + pgvector,
free tier).

## Decision

For the first iteration: **keep Postgres (PostGIS + pgvector) on the box, drop Qdrant (use pgvector),
make NATS opt-in.** Defer the Neon offload.

Rationale:
- **Fits 12 GB.** Without Qdrant (−3 GB) and NATS (opt-in), steady usage is ~5 GB, leaving ~6–7 GB for
  tenants.
- **Keeps shared-infra intact** — one shared Postgres with N project DBs is the whole point; the custom
  image already ships pgvector, so vectors stay local.
- **More infra experience** — you run + back up the DB (PLAN Phase 2), vs outsourcing it.
- **Tooling constraint on the clean alternative.** Offloading to Neon *now* means removing the base
  Compose `depends_on: [postgres]` + re-pointing hosts on Authentik/n8n/LiteLLM, which needs the
  `!override` / `!reset` Compose merge tags — and the repo's YAML-validation hook rejects those tags
  (valid Compose, not generic YAML). Doing it cleanly waits on resolving that hook.

## Consequences

- **Positive:** simplest overlay (no custom YAML tags), shared DB preserved, fits the box.
- **Negative:** 2 GB of the 12 GB is the DB; the DB-backup burden is ours (covered by PLAN Phase 2);
  pgvector instead of Qdrant (fine at Retrieva scale; a big corpus can still use Qdrant Cloud free or the
  on-box `qdrant` profile).
- **Revisit trigger (→ Neon):** if the box's RAM gets tight, move the shared Postgres to Neon — frees
  ~2 GB + the backup burden. Needs the YAML-hook fix first (or a standalone prod compose file). Neon
  pgvector then becomes the shared relational + vector layer; `new-project-db.sh` re-points at Neon.
