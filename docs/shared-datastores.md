# Shared datastores — when to share, bundle, or skip

> **TL;DR — default to Postgres.** For almost every app, the shared **Postgres** (one DB + role per
> project) is all you need. Reach for **ClickHouse** *only* when you have a genuine event-firehose +
> analytics workload Postgres can no longer serve fast enough. Redis: **dedicate a tiny one per app**
> for queues, or reuse the existing cache Redis for cache-only. Don't stand up infra you don't need.

---

## The decision rule (bundle vs share vs skip)

For any datastore a new app wants, ask in order:

1. **Can Postgres do it?** → usually **yes** → use the shared Postgres (`new-project-db.sh <app>`). Stop.
2. **Does the app truly need a different engine?** (OLAP firehose → ClickHouse; queue backend → Redis) →
   then decide **share vs bundle**:
   - **Share** (one instance, per-app logical isolation) when the engine is heavy and multi-tenant-safe
     with its own DB/user → **ClickHouse**.
   - **Bundle** (a private instance with the app) when it's light, or the app owns the schema/needs an
     unsafe-to-share config → **Redis for queues**, and **Langfuse's own ClickHouse**.
3. **Promote bundle → shared only when a 2nd consumer appears** (need-first). N=1 → bundle; N≥2 heavy →
   shared.

---

## Postgres — the default (OLTP)

Row store, transactions, joins, CRUD. Great for business entities and up to tens of millions of rows.
One shared server, one DB + role per app:

```bash
./scripts/new-project-db.sh <app>        # → postgres://<app>:…@postgres:5432/<app> (+ <app>_ro)
```

Push it a long way before reaching for anything else: indexes, partitioning, materialized views, or
extensions (this box's Postgres already runs **PostGIS + pgvector**; TimescaleDB/columnar are options).

---

## ClickHouse — OLAP, **only when you really need it** (SHARED, off by default)

Columnar store for **append-only event data** + **aggregations over huge ranges** (traces, logs, metrics,
clickstream, telemetry). It is **not** for CRUD/transactions.

**You need ClickHouse only when BOTH are true:**
1. high-volume, **append-only** data (millions+ rows, growing fast, never updated), **and**
2. **analytical** queries (`GROUP BY` / time-series / aggregations) that Postgres can no longer serve fast enough.

If an app is "business logic + CRUD + a few dashboards over moderate data" → **Postgres, not this.**
The reference example of a real ClickHouse workload is **Langfuse's traces/observations** (a firehose the
dashboards aggregate) — which is exactly why Langfuse keeps its *config* in Postgres and its *traces* in
ClickHouse.

### It's on the shelf, not running

A **shared** ClickHouse is defined in `docker-compose.yml` behind `profiles: ["clickhouse"]` — so it
**burns no RAM** until you opt in. Enable it the day a 2nd app genuinely needs OLAP:

```bash
# 1. start the shared ClickHouse (admin creds: CLICKHOUSE_ADMIN_* in .env)
docker compose --profile clickhouse up -d clickhouse

# 2. provision a per-app database + users (rw + ro), same model as Postgres
./scripts/new-clickhouse-db.sh <app>

# 3. point the app at it (NOT at Langfuse's bundled one):
#    CLICKHOUSE_URL=http://shared-clickhouse:8123  CLICKHOUSE_USER=<app>  CLICKHOUSE_DB=<app>
```

> **Do NOT point other apps at `langfuse-clickhouse`.** That instance is **private to Langfuse** —
> version-locked, schema owned and migrated by the app on boot. Coupling another app to it means a
> Langfuse upgrade can break yours. The shared instance (`shared-clickhouse`) is the one for everyone else.

**Backup duty:** a shared ClickHouse holds real data → it needs a backup (the shared Postgres already has
the nightly R2 dump; ClickHouse does not by default). Add a `BACKUP … TO S3` cron or the
`altinity/clickhouse-backup` sidecar when you enable it. See `backups.md`.

---

## Redis — dedicate per app for queues; share only for cache

Redis is tiny, so isolation is cheap. **No new shared Redis is provided** — the existing `shared-redis`
is a no-auth **cache** (Authentik uses logical DB 1).

| App's Redis use | What to do |
|---|---|
| **Queue backend** (BullMQ, etc. — needs `maxmemory-policy noeviction`) | **Bundle a small dedicated Redis** with the app (like Langfuse does). A shared `noeviction` Redis lets one tenant's backlog block everyone — not worth it. |
| **Cache only** (eviction is fine) | Reuse `shared-redis` with a distinct **key prefix** or **logical DB index** (0–15). No new service. |

Langfuse bundles its own Redis for exactly this reason (queue backend + `noeviction` + isolation).

---

## Object storage — Cloudflare R2 (two accounts → 20 GB free)

R2 is the shared S3-compatible object store (S3 API; use `region=auto` + path-style). There are **two
independent Cloudflare accounts** ([ADR 0007](adr/0007-secondary-r2-cost-capped.md)), each with its own
**10 GB free tier** — so **20 GB total free, and the design goal is to never exceed the free cap**:

| Pool | Env prefix | Free | Current use |
|---|---|---|---|
| **Primary** | `R2_*` (account `4d3a13…`) | 10 GB | `shared-infra-backups` (nightly dumps) + Langfuse blobs |
| **Secondary** | `R2_SECONDARY_*` (account `411398…`, bucket `ikip-dev`) | 10 GB | spare pool for new apps |

**How to stay free (the whole point):** R2 bills only *past* 10 GB per account. So **route each app to
whichever account keeps BOTH under 10 GB** — put a new bucket on the **secondary** account when the
primary is filling up (and vice-versa). An app points at a pool by using that pool's 4 values:

```bash
# use the SECONDARY account for a new app's bucket:
S3_ENDPOINT=$R2_SECONDARY_ENDPOINT  S3_ACCESS_KEY_ID=$R2_SECONDARY_ACCESS_KEY_ID
S3_SECRET_ACCESS_KEY=$R2_SECONDARY_SECRET_ACCESS_KEY  S3_REGION=auto  # + FORCE_PATH_STYLE=true
```

> **The hard cost guarantee:** the surest way to "never exceed cost" is to **keep no payment method on
> the Cloudflare accounts** — R2 then simply **blocks writes at the free cap** instead of billing. Also
> watch each account's usage in the Cloudflare dashboard; two accounts means two separate 10 GB meters.

Both accounts' creds live (encrypted) in `.env.prod.sops` (`R2_*` + `R2_SECONDARY_*`); placeholders in
`.env.example`. They are **two separate accounts** — R2 can't span accounts, so "20 GB" = 2×10 GB you
balance deliberately, not one 20 GB bucket.

## Summary

| Store | Model here | When |
|---|---|---|
| **Postgres** | **shared**, 1 DB/role per app | **default — almost always** |
| **ClickHouse** | **shared**, off by default (profile), 1 DB/users per app | only a real append-only + analytics firehose (Langfuse-shaped) |
| **Redis (queue)** | **bundle** a dedicated one per app | queue/BullMQ backend (needs `noeviction`) |
| **Redis (cache)** | reuse `shared-redis` (DB index/prefix) | cache-only |

See also: `box-operations.md` (ops), `deployment-options.md` (deploy), `backups.md` (backups).
