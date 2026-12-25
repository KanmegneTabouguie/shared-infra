# ADR 0007 — Secondary Cloudflare R2 account for a cost-capped 20 GB of free object storage

**Status:** Accepted · **Date:** 2026-12-25 · **Owner:** @KanmegneTabouguie

## Context

R2 is the platform's shared **S3-compatible object store** (backups, Langfuse blobs, future app
buckets — see [shared-datastores.md](../shared-datastores.md)). Cloudflare R2's free tier is **10 GB-month
of storage per *account*** (Class A/B op allowances too; egress is free). The box's guiding principle is
**zero recurring cloud cost** (cloud-free EU tier, per [ADR 0001](0001-two-substrates.md)) — so staying
**under the 10 GB free cap** is a real constraint as more apps store objects.

R2 storage is billed **per Cloudflare account** and **cannot be pooled across accounts** (one account's
10 GB does not extend another's). A second, independent Cloudflare account therefore brings its **own**
separate 10 GB free allowance. The owner already has a second account (bucket `ikip-dev`) available.

The question: how to grow free object-storage headroom without introducing a paid plan.

## Decision

**Register a SECOND, independent Cloudflare R2 account as a secondary pool (`R2_SECONDARY_*`), giving
2 × 10 GB = 20 GB of free storage, and route buckets deliberately so EACH account stays under its own
10 GB cap.**

- **Primary** `R2_*` (account `4d3a13…`) — `shared-infra-backups` + Langfuse blobs.
- **Secondary** `R2_SECONDARY_*` (account `411398…`, bucket `ikip-dev`) — spare pool; new apps' buckets
  land here (or on the primary) based on which keeps both accounts under 10 GB.
- Both accounts' credentials live **encrypted** in `.env.prod.sops` (two age recipients — Mac + box, per
  [ADR 0006](0006-sops-age-secrets-not-vault.md)); placeholders in `.env.example`. An app points at a pool
  by consuming that pool's four values (`*_ENDPOINT`, `*_ACCESS_KEY_ID`, `*_SECRET_ACCESS_KEY`, `region=auto`,
  `FORCE_PATH_STYLE=true`).
- **The hard cost cap = keep NO payment method on either Cloudflare account.** With no card on file, R2
  **blocks writes at the free ceiling instead of billing** — a structural guarantee, not a reminder.

## Consequences

- **Positive:** doubles free object storage to **20 GB** at **zero cost**; the no-payment-method posture
  makes "never exceed cost" structural (overage fails closed, it can't silently bill); the secondary is a
  drop-in S3 endpoint (no new software, no box disk used); fits the need-first, cloud-free box ethos.
- **Negative / trade-offs:**
  - **Manual balancing** — two separate 10 GB meters, not one 20 GB pool; an operator must choose which
    account a new bucket goes on and watch both in the Cloudflare dashboard. No automatic spillover.
  - **Two accounts to manage** — a second set of credentials to rotate/guard; a second dashboard/login.
  - **No cross-account ops** — can't `cp`/lifecycle between the two as one namespace; they're distinct S3
    endpoints.
  - **Fail-closed is a real failure** — at the cap, writes **error** (by design). An app whose bucket
    fills will break until objects are pruned or moved — acceptable given the explicit cost ceiling, but
    it must be monitored.

## Alternatives rejected

- **Single account, pay past 10 GB** — simplest operationally, but breaks the zero-cost principle; a
  runaway writer (e.g. unbounded trace/blob growth) would bill silently. Rejected.
- **MinIO on the box** — self-hosted S3 with "unlimited" capacity, but it consumes the box's finite disk
  (and RAM) and adds a stateful service to back up; R2's free tier + free egress is a better fit for a
  small VPS. Deferred unless object volume outgrows 20 GB *and* R2 cost becomes unavoidable.
- **Another object store (B2 / S3 / GCS)** — reintroduces a different vendor/credential surface for no
  gain over a second R2 account that the owner already has and that speaks the same S3 API. Rejected.
