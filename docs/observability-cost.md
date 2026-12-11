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

## Alerting (Grafana Cloud — done 2026-12-11, Phase 3)

Metrics flow **box → OTel collector (hostmetrics receiver) → Grafana Cloud** (stack **`kanmegnea`**, Mimir
datasource `grafanacloud-prom`), labelled `deployment_environment="prod"` (the box) / `"local"` (Mac dev).
Alerting is **Grafana-managed** (Grafana Cloud's hosted Alertmanager — same mechanics as a self-hosted
Prometheus+Alertmanager, just managed; see the note below). Delivery = **email** to the owner via Grafana
Cloud's managed sender (no SMTP). Rules live as code in **`deploy/grafana-alerts/apply.sh`** (idempotent).

| Rule (uid) | Condition | Sev | Why |
|---|---|---|---|
| `si-disk` | any mountpoint > 80 % full, 5 m | critical | the classic disk-fill |
| `si-mem` | real memory > 85 % (excl. cache/buffers), 10 m | warning | OOM early-warning |
| `si-boxdown` | no host metrics for 5 m (NoData → Alerting) | critical | **dead-man's switch** — catches the box / OTel collector down, or OTLP misrouted (the bug that sent metrics to the wrong stack) |
| `si-redis` | `redis_memory_used_bytes` > 80 % of the 384 MB cap, 10 m | warning | eviction imminent (redis OTel receiver) |
| `si-app-down` | an app health probe returns no 2xx for 10 m (`http_url`) | critical | Odoo / Authentik / LiteLLM liveness (httpcheck OTel receiver) |

Extra receivers feeding these (in `otel/config.prod.yaml`, low cardinality for the free tier): **`redis`**
(`redis_*`) and **`httpcheck`** (`httpcheck_status{http_url,http_status_class}`). The box's OTel collector
scrapes Redis + probes the apps, ships to Grafana Cloud like the hostmetrics.

**Re-apply / add rules:**
```bash
GRAFANA_URL=https://kanmegnea.grafana.net GRAFANA_TOKEN=<grafana SA admin token> \
  bash deploy/grafana-alerts/apply.sh
```
The token is a **Grafana service-account (Admin) token** on that instance (NOT the OTLP push token) —
keep it in your password manager / a gitignored file, pass via env. Verified end-to-end (a self-test rule
fired → email arrived).

!!! note "Grafana Cloud alerting *is* an Alertmanager"
    This is the same 3-layer chain as the minicloud k3s cluster (Prometheus rules → Alertmanager → email) —
    only here the Prometheus+Alertmanager layer is **managed by Grafana Cloud** instead of running on the
    box. Chosen deliberately: the box ships metrics out (lean, no local monitoring stack to run/back up).

**LiteLLM spend** has NO Grafana alert by design: the OSS image exposes no Prometheus `/metrics` (that
callback is enterprise), so spend is tracked in **Langfuse** (real-time) and hard-stopped by LiteLLM's
`max_budget` cap. Grafana only watches LiteLLM **liveness** (via `si-app-down`).

**Still not alerted (follow-up):** Postgres-specific health (add the `postgresql` receiver + creds) and
**backup freshness** (needs the backup job to emit a metric, e.g. push a timestamp via OTLP).
