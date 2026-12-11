# Workloads — the tenant model

A **tenant** runs its own app containers on shared-infra and **borrows** the mutualised capabilities (one
Postgres DB + role, a pgvector schema, a Redis logical DB, the LiteLLM gateway, an OTel `service.name`,
Authentik SSO). Tenants are organised into three categories — the same taxonomy as the sister Azure AKS
lab, so the mental model is identical on both substrates ([ADR 0001](adr/0001-two-substrates.md)):

| Category | What | Reference tenant |
|---|---|---|
| **enterprise** | ktayl-solution insurance IS domains (claims, HR, compliance, SSO) — the cloud view of the on-prem k3s IS | ktayl domains |
| **startup** | lean products | **Retrieva** (real product, pre-launch — no users yet) |
| **ai** | the AI platform tier (LLM gateway, RAG/pgvector, PII guardrail, tracing) | LiteLLM + Langfuse + Presidio |

**Hosting-placement litmus:** *does it need the private data layer?* **Yes → the box. No → Vercel**
(frontends cost 0 box RAM). Each tenant sets `mem_limit` on every container; LLM calls go through LiteLLM
with a per-tenant budget.

The full catalog, the rules, and the onboarding recipe live with the code:
[`workloads/`](https://github.com/KanmegneTabouguie/shared-infra/tree/main/workloads).
