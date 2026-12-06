# Per-Tenant LLM Budgets (LiteLLM virtual keys)

> **Status: DESIGN (not yet applied).** Today the gateway runs **one master key with a single global
> `max_budget: 5 / 30d`** shared by every project and tenant. This page is the model for moving cost +
> rate isolation **per tenant**, so one tenant can never drain the budget for everyone.

!!! danger "The leakage this fixes"
    With a single shared budget, a runaway tenant (many users, or farmed accounts, or a loop) exhausts
    the global `$5` and LiteLLM then **refuses LLM calls for ALL tenants** — a noisy-neighbour
    cost-DoS. And spend isn't attributable per tenant. Treat **resource consumption + cost as an
    architectural requirement**, not a billing afterthought.

## Two layers of tenant isolation

| Layer | Where | What it bounds | Status |
|---|---|---|---|
| **Rate** (requests/hour per org) | the app (`ragOrgLimiter`, keyed on `organizationId`) | request *volume* — fast, cheap, in-process | ✅ shipped (retrieva-backend) |
| **Cost** (spend per org) | the gateway (LiteLLM **virtual key per tenant**, per-key `max_budget`) | actual *money* — the authoritative hard-cap | ⬜ this design |

The rate limiter stops a burst; the per-key budget stops the *spend*. You want both: a slow, expensive
loop stays under the rate limit but still needs a money cap, and a cheap flood needs the rate cap.

## The model — one LiteLLM virtual key per tenant

LiteLLM virtual keys (minted from the master key via `/key/generate`, DB-backed — the proxy is already
connected to the `litellm` Postgres DB, so key-auth + spend tracking are active) each carry their **own**
`max_budget`, `budget_duration`, `rpm_limit`/`tpm_limit`, allowed `models`, and `metadata`. Map
**one organization → one virtual key**:

```bash
# Minted by the platform (master key), once per tenant. Returns { "key": "sk-..." }.
curl -s -X POST http://litellm:4000/key/generate \
  -H "Authorization: Bearer $LITELLM_MASTER_KEY" \
  -H 'Content-Type: application/json' \
  -d '{
    "key_alias": "org-<organizationId>",
    "max_budget": 2.0,            # this tenant s share — NOT the global pool
    "budget_duration": "30d",
    "rpm_limit": 120,
    "tpm_limit": 200000,
    "models": ["tier-standard", "tier-premium", "embed"],
    "metadata": { "organization_id": "<organizationId>", "product": "retrieva" }
  }'
```

- **Budget exceeded → LiteLLM refuses that key only** (HTTP 400 `budget_exceeded`). Other tenants'
  keys are untouched — the noisy-neighbour DoS is gone. The app surfaces it as a clean
  *"your organization has reached its AI budget"* (429/402), mirroring `ragOrgLimiter`.
- **`metadata.organization_id`** ties gateway spend to the tenant; it lines up with the **`org:` tag**
  the app now puts on Langfuse traces, so you get cost attribution at both layers (gateway =
  authoritative billing, Langfuse = per-trace).
- **Teams (optional, later):** if a tenant ever needs several keys (per-env, per-service), model
  **org → LiteLLM Team** (team-level budget) with keys under it. Not needed at one-key-per-org.

## Retrieva integration (the one app change)

Retrieva currently sends the single `LITELLM_API_KEY` (the master key) on every call. Instead, resolve
the **calling org's** virtual key per request:

1. **Mint lazily** — on first LLM call for an org (or at org creation), if no key exists, call
   `/key/generate` and store the returned `sk-...` **encrypted** (Vault / the org row via the existing
   field-encryption, never plaintext). Key alias = `org-<organizationId>` makes it idempotent.
2. **Use it** — `createLLM()` reads the org's key into the OpenAI-compatible client's `Authorization`
   instead of the master key. (The gateway base URL is unchanged.)
3. **Fallback** — no org context (platform/cron/evals) → the master key (which keeps the global budget as
   a backstop). A mint failure → fail *closed* to a small shared "default-tenant" key, not the master.
4. **Offboarding** — revoke the key (`/key/delete`) when an org is deleted; rotate on incident.

## Budgeting math (sizing the per-key cap)

The box's cost brake is still the **sum** of tenant budgets ≤ what you're willing to spend. With N active
tenants and a monthly ceiling `C`, a simple start is `max_budget ≈ C / expected_active_tenants` with
headroom, tuned from real spend (LiteLLM `/spend/logs`, `/key/info`). Keep a small **platform budget** on
the master key for internal use. Alert at a fraction of each key's budget (tripwire) before it hard-caps.

## Observability

- **Gateway (authoritative):** `GET /key/info?key=...` and `/spend/logs` → spend per tenant key; the
  LiteLLM UI groups by `key_alias` / `metadata`.
- **Traces:** Langfuse traces carry `org:<id>` (shipped in retrieva-backend) → per-tenant cost + latency
  per feature. Reconcile the two: gateway = billing truth, Langfuse = where the spend came from.

## Rollout (additive, no big-bang)

1. Keep the master key + global budget as the platform backstop (no regression).
2. Mint per-org keys for Retrieva traffic; switch `createLLM()` to the per-org key with master fallback.
3. Lower the global `max_budget` once per-tenant keys carry the real load (defence in depth).
4. Wire budget-exceeded → the app's existing org-limit 429 path.

!!! note "Why this and the app rate limiter are both needed"
    The app `ragOrgLimiter` is **per-instance, request-rate** isolation (fast, free, no gateway round-trip
    to decide). The LiteLLM per-key budget is **cross-instance, spend** isolation (the money hard-cap,
    enforced at the one place every model call already passes through). Neither replaces the other.

See [Observability & Cost](observability-cost.md) and [Production (Contabo VPS)](production.md).
