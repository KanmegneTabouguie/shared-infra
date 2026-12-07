# Production (Contabo VPS)

> shared-infra started life as a **local** stack on the Mac M3 (the `dev` environment). This page
> documents the **`prod` environment**: an always-on copy of the same stack on a **Contabo Cloud VPS 8**
> (8 vCPU / 24 GB / 150 GB NVMe, EU/Nuremberg, ~€17/mo), bridged to the Mac by **Tailscale**.

!!! abstract "One stack, two environments"
    The Mac keeps its local stack for **offline dev + dev/prod parity**; Contabo runs the **always-on
    prod** copy. Same `docker-compose.yml`, differentiated only by a `docker-compose.prod.yml` overlay
    and a `.env.prod`. The full execution plan + follow-up tracker lives in
    [`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md).

---

## Why a prod box at all

To get **real production-infra experience** — a hardened public Linux host, always-on data with tested
off-site backups, a private overlay network, identity-aware public ingress, and CI-driven deploys —
**without abandoning shared-infra**. The box runs the same mutualised capabilities; the latency-sensitive
data engines (Postgres/Qdrant/Redis) now live next to the prod apps, and the heavy/occasional tiers stay
**cloud-free EU** (Azure + Anthropic, Grafana Cloud, Langfuse, Resend, R2) exactly as in dev.

## What runs on the box

Always-on core + SSO + automation (the `prod` scope):

| Service | Role | `mem_limit` |
|---|---|---|
| Traefik | reverse proxy; admin HTTPS on `:443` (Tailscale-only) | 256m |
| Postgres 17 (PostGIS + pgvector) | shared relational + vector + geo | 2g |
| Qdrant | shared vector store | 3g |
| Redis | shared cache/queue (`volatile-lru`) | 768m |
| LiteLLM | one gateway → Azure + Anthropic | 768m |
| OTel Collector | traces/metrics/logs → Grafana Cloud (+ host metrics) | 512m |
| NATS (JetStream) | event bus (`HR_LIFECYCLE`) | 512m |
| Authentik (server + worker) | OIDC IdP for Access **and** app SSO | 2g |
| n8n | workflow automation (Postgres-backed) | 1g |
| cloudflared | outbound tunnel → `traefik:80` (public apps) | 128m |

Steady state ≈ 7–9 GB of 24 GB. **Opt-in profiles stay off by default:** `safety` (Presidio PII DLP),
`ingest` (Indra OCR), `hr` (ERPNext). Enable `safety` in prod only when a prod app uses the guardrail.

!!! note "Not on the prod box"
    **Vaultwarden** (break-glass must live off-box), **ERPNext/Indra/Presidio** always-on (opt-in
    profiles), and the `evals/` + `examples/` tooling (dev/CI only, not runtime).

## Topology

```
  Mac M3 — dev                              Contabo VPS 8 — prod (always-on)
  ├─ shared-infra (local)                   ├─ shared-infra: Traefik · PG17 · Qdrant · Redis · LiteLLM
  ├─ dev app containers                     │     · OTel · NATS · Authentik · n8n   (ports bind 0.0.0.0)
  └─ DBeaver ──┐                            ├─ prod app containers (→ data by service name)
               │                            ├─ cloudflared (tunnel) → traefik:80 (Docker net only)
               │  prod conn                 └─ backups → R2 ; host+app metrics → Grafana Cloud
               └──────── Tailscale ─────────────┘
  Public:  internet → Cloudflare (TLS + Access) → cloudflared → traefik:80 → app   (0 inbound VPS ports)
  Admin:   Mac → Tailscale → traefik:443 (DNS-01 LE certs) / Postgres 5432 / dashboards
```

## Provisioning (IaC) — Terraform + Ansible

The box is built with a strict **provision → reach → configure → run** split — one tool per concern, so
nothing does another's job:

| Layer | Tool | Owns |
|---|---|---|
| **Provision** | **Terraform** | Contabo instance; Tailscale auth key + ACL; Cloudflare tunnel/Access/DNS; **R2 remote state** |
| **Reach** | **cloud-init** | *Minimum only* — sudo user, SSH key, `python3`, Tailscale up (so Ansible connects over the tailnet) |
| **Configure** | **Ansible** (from the Mac) | hardening, ufw, DOCKER-USER v4+v6, Docker, systemd units, repo clone, `make prod-up` |
| **Run** | **Compose + Makefile** | the stack |

```bash
cd terraform && terraform apply          # 0a — instance + Tailscale key/ACL + Cloudflare edges (state in R2)
# 0b — cloud-init runs on first boot (makes the box Ansible-reachable over Tailscale)
cd deploy/ansible && ansible-playbook site.yml --tags provision-config   # 0c — configure the host
```

!!! note "Design rules"
    **Ansible replaces a hand-written `bootstrap.sh`** (no two sources of truth for host config).
    **Secrets stay SOPS+age** — no `ansible-vault`; Terraform tokens live in `terraform.tfvars`
    (gitignored) + private R2 state. `terraform destroy` **cancels the paid Contabo contract**, so the
    instance carries `prevent_destroy`. Terraform doesn't beat Contabo stock-outs (same API pool as the
    console). **Custom images are built in CI → `ghcr.io` (public, amd64) and *pulled* on the box**
    (`compose pull && up`) — no build load or cache on the box; the Mac builds arm64 locally for dev.
    Third-party images come from their own registries, unchanged.

## Security model

!!! danger "The firewall is `DOCKER-USER`, not ufw"
    Docker publishes ports through its own iptables chains **before** ufw runs, so ufw can't protect a
    published port. Prod enforces access in the **`DOCKER-USER`** chain, in **both `iptables` and
    `ip6tables`** (Contabo gives a public IPv6):

    ```
    -A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    -A DOCKER-USER -i eth0 -m conntrack --ctstate NEW -j DROP   # eth0 = the public NIC (confirm: ip -br a)
    -A DOCKER-USER -j RETURN
    ```

    Dropping **NEW on the public NIC** (not "everything not on `tailscale0`") keeps container **egress**
    working (cloudflared, LiteLLM→Azure, R2, OTel). One mechanism only — the systemd oneshot *or*
    `ufw-docker`, never both.

- **0 inbound public ports.** Public apps reach Traefik only via the **Cloudflare Tunnel** (cloudflared
  is outbound-only); TLS terminates at the Cloudflare edge and **Access** gates every hostname.
- **Access can't be bypassed internally.** Public Traefik routers run a forward-auth that
  **cryptographically validates the `Cf-Access-Jwt-Assertion` JWT** (signature + per-app `aud`) — a
  present header is not enough.
- **Authentik is the one internet-facing app** (its OIDC flow must reach the browser, so it sits *in
  front of* Access). It's kept patched; Access has an **email-OTP backup login** and n8n/Grafana keep
  **local admin** accounts so an Authentik outage isn't a lockout.
- **Admin is Tailscale-only.** Postgres `5432`, Qdrant, dashboards and Traefik `:443` (with real
  Let's Encrypt certs via **DNS-01** on `*.int.kanmegne.com`) are reachable only over the tailnet; the
  node joins with a **tagged auth key** (`tag:prod`, no key-expiry) and a Tailscale **ACL**.
- **Secrets:** SOPS+age with a **separate box age key** (dev `.env` stays Mac-only); the box clones with
  a **read-only deploy key** and never writes git.
- **Break-glass lives off-box:** the authoritative secret vault + offline age key are elsewhere; the box
  break-glass path is the **Contabo web VNC + a local sudo password**.

## DBeaver — one client, both databases

DBeaver stays on the Mac with two connections (Tailscale is the transport — no SSH tunnel):

| | Host | Role | SSL | Marked |
|---|---|---|---|---|
| **dev** | `localhost:5432` | per-project | `disable` | — |
| **prod** | `<box-magicdns>.ts.net:5432` | `<proj>_ro` (read-only default) | `prefer` | **Production** (red, confirm-before-execute) |

Prod `5432` is reachable only because the Mac is on the tailnet and `DOCKER-USER` permits it from
`tailscale0`; the public v4 **and** v6 interfaces are firewalled, so it's never internet-reachable.

## Backups — real 3-2-1

Nightly on the box: `pg_dumpall` (covers n8n — it's `DB_TYPE=postgresdb`) + Qdrant snapshot +
`nats stream backup HR_LIFECYCLE` → **age-encrypted to an off-box backup key** → **R2** (bucket
object-lock + lifecycle expiry, scoped token). A **weekly pull to the Mac** is the 3rd copy. A
**monthly restore-drill runs on the Mac** (the box can't decrypt its own backups by design), restoring
Postgres + Qdrant + NATS into throwaways and asserting row/point/message counts.

## Hosting placement — Vercel (frontend) vs VPS (backend + data)

Frontends go to **Vercel** as much as possible; the VPS is mainly **backend + the private data layer**:

- **Frontend (SPA / static / SSR calling an API) → Vercel** — CDN + edge, preview deploys, free Hobby
  (non-commercial).
- **Backend, workers, anything needing the private data layer → the VPS.** Postgres/Qdrant/Redis/LiteLLM/
  NATS are Tailscale-private — **Vercel can't reach the tailnet**, so only code on the box touches them.
- **Monolith (frontend+backend merged) → the whole app on the VPS.**

!!! tip "Litmus"
    *Does it need direct access to the private data layer?* **Yes → VPS. No → Vercel.**

```
  Browser → Vercel (frontend) ──fetch──▶ api.<proj>.kanmegne.com ─▶ Cloudflare Tunnel ─▶ VPS backend ─▶ private data
```

The backend API is a **public app via the tunnel** (`api.<proj>.kanmegne.com`) with **its own JWT auth**
(not Cloudflare Access), and its **`ALLOWED_ORIGINS`/CORS includes the Vercel origin**. DNS: the frontend
host → Vercel (CNAME), `api.*` → the tunnel. Frontend env lives in **Vercel's env system**, not SOPS.
Vercel-hosted frontends consume **zero VPS RAM**.

## Capacity & scaling

A **tenant** runs only *its own* app containers; it borrows the shared Postgres (1 DB+role), Qdrant (1
collection), Redis (1 logical DB), LiteLLM and OTel. After the ~7–9 GB shared floor and ~3–4 GB headroom,
**~12–14 GB** is left for tenants — roughly **~15–20 light, ~8–12 medium, or ~4–6 heavy** (Retrieva-class,
4 containers ≈ 2–3 GB).

- **`mem_limit` on every tenant container** (like the shared services) — deterministic packing, no single
  app can OOM-kill Postgres. Ballpark: web/API `256–512m`, worker `256m`, SSR frontend `256m`.
- **The first ceiling is Postgres connections, not RAM.** `max_connections=100`; each tenant pool takes
  10–20 → ~5–8 active tenants. Add a shared **pgbouncer** (transaction pooling) past ~6 tenants and point
  them at `pgbouncer:6432` — roughly doubles the count.
- **Qdrant** memory scales with vectors, not tenants (its `3g` limit + the 80%-disk alert are the guards).

!!! info "No load balancer needed"
    **Traefik already load-balances across replicas** of a service (run N replicas of a hot backend and it
    round-robins + health-checks). An external/edge LB is only for **≥2 nodes** and would live at
    **Cloudflare Load Balancing** — and an LB alone gives **zero HA** on one box. Scaling order: more
    replicas → bigger Contabo tier (VPS 12 = 48 GB) → a 2nd node + Cloudflare LB + replicated
    Postgres/Qdrant *only* if true HA is ever required (a separate, much larger project).

**Retrieva** is the reference first tenant, **split**: its **frontend runs on Vercel**, and
**backend + crew + worker run on the VPS** (3 containers, since they need the private data layer).
Prod-ified: real secrets (not its dev `JWT`/`ENCRYPTION_KEY` defaults), backend API at
`api.retrieva.kanmegne.com` (tunnel, app-JWT auth) with `ALLOWED_ORIGINS` = the Vercel frontend origin,
`production` telemetry markers, the `ingest` profile if it needs OCR, a strong DB password +
`retrieva_ro` role, and `mem_limit`s on the three box containers (frontend = zero VPS RAM).

## Operate it

```bash
# On the box (clone of this repo, read-only deploy key):
make prod-up        # core + Authentik + n8n + cloudflared, with docker-compose.prod.yml + .env.prod
make prod-ps        # status
make prod-logs      # follow logs
make prod-down      # stop (volumes preserved)

# Secrets (prod values, encrypted to Mac + box age keys):
make prod-secrets-edit        # decrypt → $EDITOR → re-encrypt

# Deploy a change (from the Mac, over Tailscale — also the CI path):
cd deploy/ansible && ansible-playbook site.yml --tags deploy   # git pull + make prod-up
```

See [Getting Started](getting-started.md) for the dev workflow and [Secrets & Vaultwarden](secrets.md)
for the SOPS+age model. **Execution detail, phase tracker and the full security-review history:**
[`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md).
