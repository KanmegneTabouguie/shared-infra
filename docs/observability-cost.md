# Observability & Cost

## Telemetry — local collector, cloud-free backends (EU)

```
your apps  ──OTLP──►  shared-otel-collector  ──OTLP/HTTP──►  Grafana Cloud OTLP gateway (EU)
(SDK/Collector)        (:4317 gRPC / :4318 HTTP)              → Mimir  (metrics)
                        local fan-in, holds the creds         → Loki   (logs)
                        (256 MB)                              → Tempo  (traces)
                                                               managed/routed for you · dashboards · free tier

LLM calls  ──callback──►  LiteLLM  ──────────────────────►  self-hosted Langfuse (LLM traces, box tenant)
                                     LANGFUSE_HOST=http://langfuse-web:3000  (langfuse.kanmegne.com)
```

**Managed, not self-hosted.** There is **NO** Grafana/Prometheus/Loki/Tempo/Mimir running on the box —
only the **local OTel collector** (`shared-otel-collector`, 256 MB), hit on every request, which **fans
in** all apps' telemetry and forwards it to a **single Grafana Cloud OTLP endpoint**. Grafana Cloud runs
Mimir (metrics) / Loki (logs) / Tempo (traces) + dashboards + alerting and **manages the routing for
you** — you point at one OTLP endpoint and never operate those backends. The heavy stores are
**cloud-free EU** (zero local RAM); the one piece you run is the tiny collector (which also keeps the
Grafana Cloud credential in one place so apps don't each carry it).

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

### LLM traces → self-hosted Langfuse (on the box)

LiteLLM's trace callback now targets the **self-hosted Langfuse tenant** (`LANGFUSE_HOST=http://langfuse-web:3000`,
public `langfuse.kanmegne.com`) — **not** Langfuse Cloud (migrated; see the tenant's `box-deployment.md`).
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
| **Langfuse (self-hosted on the box)** | no cloud cap — bounded by the box's ClickHouse/Postgres/R2 | self-managed (back up ClickHouse) |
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
| `si-pg-down` | no `postgresql_backends` for 5 m (NoData → Alerting) | critical | shared Postgres down (postgresql OTel receiver) — every app depends on it |
| `si-backup-stale` | `time() - last_success > 25 h` (NoData → Alerting) | critical | the daily R2 backup silently failed (the backup job emits `shared_infra_backup_last_success_seconds`) |

**7 rules** total. Extra OTel receivers feeding them (in `otel/config.prod.yaml`, all **low-cardinality**
for the free tier): **`redis`** (`redis_*`), **`httpcheck`** (`httpcheck_status`), **`postgresql`** (cluster/db
level only — **no `databases:` list** → no per-table metrics, which would blow the 10k-series budget). The
backup freshness metric is pushed by `deploy/backup-to-r2.sh` via OTLP on each successful run.

!!! warning "Free-tier limits that actually bite (and one that doesn't)"
    The real Grafana Cloud free-tier caps are **10k active series** (we're at ~2.8k) and **14-day
    retention** — watch cardinality (that's why the postgresql receiver has no per-table metrics). There is
    **no low alert-rule-count cap** — a burst of HTTP 500s while provisioning rules was a transient Grafana
    Cloud backend hiccup, not a quota (it cleared on retry). `apply.sh` is idempotent → just re-run it.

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

Postgres health (`si-pg-down`) and backup freshness (`si-backup-stale`) are now covered too. Remaining
follow-ups are nice-to-haves only: internal HTTPS (Traefik DNS-01) and per-app deeper metrics.
