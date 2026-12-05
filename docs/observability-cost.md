# Observability & Cost

## Telemetry — local collector, cloud-free backends (EU)

```
APP → OTLP → [OTel Collector LOCAL] → Grafana Cloud (Tempo + Loki + Mimir + dashboards, free)
LLM → callback LiteLLM           → Langfuse Cloud (free)
```

The **collector is local** (hit on every request); the heavy stores are **cloud-free EU** (zero local
RAM).

### App traces → Grafana Cloud

Apps emit OTLP to `otel-collector:4318`, which exports to Grafana Cloud. Isolation per project via
resource attributes:

```bash
OTEL_SERVICE_NAME=my-app
OTEL_RESOURCE_ATTRIBUTES=project=my-app,deployment.environment=local
```

!!! warning "An OTel SDK is required"
    The env vars alone produce nothing — the app must load an OTel SDK (e.g. `@opentelemetry/sdk-node` +
    auto-instrumentations) that reads them. Reference consumer: **retrieva-backend** (instrumented,
    spans `project=retrieva` proven through to Grafana).

The collector exports to `GRAFANA_CLOUD_OTLP_ENDPOINT` with `GRAFANA_CLOUD_OTLP_TOKEN` (= **base64** of
`instanceID:token`, **not** the raw `glc_` string). Helper to (re)set the creds without leaking:
`scripts/set-grafana-otlp.sh`.

### LLM traces → Langfuse Cloud

A `langfuse_otel` callback in `litellm/config.yaml` produces a **SPAN (proxy request) → GENERATION (LLM
call)** hierarchy. Per-project isolation via metadata on each request (`tags`, `session_id`, `user_id`).

!!! note "Known limitation — model name not shown in Langfuse"
    This LiteLLM version's `langfuse_otel` callback sends `usage` + **cost** but doesn't write the model
    name into the field Langfuse reads (`model=None`). The **cost per call is still tracked**, so a
    fallback to a premium model stays visible via cost. Real fix when needed: upgrade the LiteLLM image
    (recent versions fix the `gen_ai` mapping).

| Captured per call | ✓ / ✗ |
|---|---|
| tokens (in/out) · **cost** · input/output · session_id · user_id · tags · hierarchy | ✓ |
| model name (`model`) | ✗ (see note above) |

## Cost control — the hard cap lives in the gateway

!!! danger "Azure PAYG has no hard spending limit"
    A pay-as-you-go subscription can only **alert**, not hard-stop. So the real brake is the **LiteLLM
    gateway**, not Azure.

| LiteLLM control | Effect |
|---|---|
| `max_budget` ($5/mo on the master key) | **Refuses** calls once reached = a real hard cap |
| `rpm_limit` / `tpm_limit` | a runaway loop can't burn everything at once |
| `max_tokens` (per request) | no runaway response |
| caching | repeated dev requests aren't re-billed |
| cost tracking → Langfuse | spend visible in real time |

Plus **cheap models** (`gpt-4o-mini` + `text-embedding-3-small` = cents), **Standard** deployment (not
PTU), ideally on Azure Education credit ($100 = a natural cap).

### Hard guard-rails

- A **€1 budget alert** on every cloud account (a tripwire that rings the moment anything bills).
- **Zero standing paid resources** (no VM / NAT / LB / provisioned DB / PTU).
- **Need-first + destroyable** (IaC, one-command teardown).

## Free-tier limits to watch

| Service | Free tier | Beyond |
|---|---|---|
| **Azure OpenAI** | — (billed per token, **capped at the gateway**) | tokens billed |
| **Grafana Cloud** | 10k series · 50 GB logs/traces · 14 d | billed |
| **Langfuse Cloud** | ~50k observations/mo | upgrade |
| **Resend** | 3k/mo · 100/day | billed / blocked |
| **Cloudflare R2** | 10 GB + egress 0 | storage billed |

!!! tip "The golden cost rule"
    The only line item that can run away is **model tokens** → the **LiteLLM `max_budget`** is the brake.
    Everything else is either always-free (not deployed) or a watched free tier.
