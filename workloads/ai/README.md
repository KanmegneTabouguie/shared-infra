# ai/ — the AI platform tier

The mutualised AI capabilities every tenant can call. Most already exist as shared-infra core — this
folder documents them as a coherent "AI platform" for the portfolio story.

| Capability | Component | How tenants use it |
|---|---|---|
| **LLM gateway** | LiteLLM (`litellm:4000/v1`) | one OpenAI-compatible endpoint → Azure + Anthropic, per-key budgets + the global `max_budget` cap; cost booked to the **20 €/mo token envelope** |
| **RAG** | pgvector (in shared Postgres) + an embeddings model via LiteLLM | a pgvector schema per tenant; Qdrant Cloud free or the on-box `qdrant` profile only if a corpus outgrows pgvector |
| **PII guardrail / DLP** | Presidio (`safety` profile) | app-side redact→LLM→redact (`examples/llm-guardrail/`) |
| **Tracing / eval** | Langfuse Cloud + promptfoo (`evals/`) | LiteLLM callback → Langfuse; `make eval` for offline eval (dev/CI, never prod budget) |
| **MCP** | (tenant-provided MCP servers) | exposed to agents; a shared pattern, not a shared container |

## Cost discipline (FinOps)

The AKS lab's FinOps rigour applies here too, but infra is **€0** (Oracle always-free), so the only real
spend is **LLM tokens**:
- Hard cap: LiteLLM `max_budget` (global) + **per-key budgets** per tenant (`docs/per-tenant-llm-budgets.md`).
- Azure OpenAI budget alert (Terraform `main.tf`, 80 % + 100 % at 5 €) — the cloud-side guard.
- Phase 3: a Grafana alert at ~80 % of the per-key spend. Route **all** LLM calls via LiteLLM so every
  request's cost + trace is logged (never let an app call a provider directly).
