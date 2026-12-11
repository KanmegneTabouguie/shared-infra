# Production (Oracle Cloud Always-Free VPS)

> shared-infra started life as a **local** stack on the Mac M3 (the `dev` environment). This page
> documents the **`prod` environment**: an always-on copy of the same stack on an **Oracle Cloud
> Always-Free Ampere A1 VM** (arm64, ~2 OCPU / 12 GB / up to 200 GB, EU, **€0**), reached by the Mac
> through **Cloudflare Access** (no inbound ports, no VPN client).

!!! abstract "One stack, two environments"
    The Mac keeps its local stack for **offline dev + dev/prod parity**; the Oracle box runs the
    **always-on prod** copy. Same `docker-compose.yml`, differentiated only by a `docker-compose.prod.yml`
    overlay. On the box, `.env` **is** the prod env (decrypted from `.env.prod.sops`). The full execution
    plan + follow-up tracker lives in
    [`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md).

!!! note "Why Oracle, not Contabo (2026-12-08 pivot)"
    An earlier revision targeted a paid **Contabo VPS 8** (amd64, 24 GB, ~€18/mo). The substrate changed
    to Oracle's **Always-Free A1** (arm64, 12 GB, €0, always-on, no sleep) — same goals, zero cost. The
    whole plan ports over unchanged except the Terraform provider (`contabo` → `oci`) and the 12 GB
    re-size (Postgres+pgvector on box, Qdrant dropped, NATS opt-in). See
    [ADR 0001](adr/0001-two-substrates.md) (why this substrate) and
    [ADR 0002](adr/0002-db-on-box-pgvector-neon-deferred.md) (the DB sizing). A nice side-effect: the Mac
    (dev) and the A1 box (prod) are **both arm64**, so there's no multi-arch build.

---

## Why a prod box at all

To get **real production-infra experience** — a hardened public Linux host, always-on data with tested
off-site backups, a private overlay network, identity-aware public ingress, and CI-driven deploys —
**without abandoning shared-infra**. The box runs the same mutualised capabilities; the latency-sensitive
data engines (Postgres/pgvector, Redis) now live next to the prod apps, and the heavy/occasional tiers
stay **cloud-free EU** (Azure + Anthropic, Grafana Cloud, Langfuse, Resend, R2) exactly as in dev.

## What runs on the box

Always-on core + SSO + automation (the `prod` scope), re-sized for the 12 GB box:

| Service | Role | `mem_limit` |
|---|---|---|
| Traefik | reverse proxy (cloudflared → `traefik:80` over the Docker net) | 192m |
| Postgres 17 (PostGIS + **pgvector**) | shared relational + vector + geo | 2g |
| Redis | shared cache/queue (`volatile-lru`, maxmemory 384m) | 512m |
| LiteLLM | one gateway → Azure + Anthropic | 768m |
| OTel Collector | traces/metrics/logs → Grafana Cloud (+ host metrics) | 384m |
| Authentik (server + worker) | OIDC IdP for Access **and** app SSO | 1g + 768m |
| n8n | workflow automation (Postgres-backed) | 768m |
| cloudflared | outbound tunnel → `traefik:80` (public apps) | 96m |
| access-verifier | validates the Cloudflare Access JWT for public routers | 128m |

Steady state ≈ 5 GB of 12 GB → ~6–7 GB left for tenants. **Opt-in / dropped on this box:** **Qdrant is
dropped** (vectors use pgvector); **NATS is opt-in** (HR-demo bus only); `safety` (Presidio PII DLP),
`ingest` (Indra OCR), `hr` (ERPNext) stay off by default.

!!! note "Not on the prod box"
    **Vaultwarden** (break-glass must live off-box), **Qdrant** (pgvector instead), **NATS/ERPNext/Indra/
    Presidio** always-on (opt-in), and the `evals/` + `examples/` tooling (dev/CI only, not runtime).

## Topology

```
  Mac M3 — dev (arm64)                      Oracle A1 — prod (arm64, always-on, €0)
  ├─ shared-infra (local)                   ├─ shared-infra: Traefik · PG17+pgvector · Redis · LiteLLM
  ├─ dev app containers                     │     · OTel · Authentik · n8n · access-verifier
  └─ DBeaver ──┐                            ├─ prod app containers (→ data by service name)
               │  cloudflared access        └─ cloudflared (tunnel, outbound) → traefik:80 / ssh / postgres
               │  (TCP/SSH, Access-gated)       backups → R2 ; host+app metrics → Grafana Cloud
               └──────── Cloudflare ────────────┘
  Public:  internet → Cloudflare (TLS + Access) → cloudflared → traefik:80 → app   (0 inbound VPS ports)
  Admin:   Mac → `cloudflared access` → Cloudflare Access → SSH (ssh.int) / Postgres (db.int) / dashboards
```

## Provisioning (IaC) — Terraform + Ansible

The box is built with a strict **provision → reach → configure → run** split — one tool per concern, so
nothing does another's job:

| Layer | Tool | Owns |
|---|---|---|
| **Provision** | **Terraform** (`oci` provider) | Oracle A1 instance + VCN/subnet/security-list; Cloudflare tunnel/Access/DNS (incl. the admin SSH + Postgres routes); **R2 remote state** |
| **Reach** | **cloud-init** | *Minimum only* — sudo user, SSH key, `python3`, a break-glass sudo password (first Ansible reach = bootstrap SSH; ongoing admin = Cloudflare Access) |
| **Configure** | **Ansible** (from the Mac) | hardening, firewall (`DOCKER-USER` v4+v6), Docker, systemd units, repo clone, `make prod-up` |
| **Run** | **Compose + Makefile** | the stack |

```bash
cd terraform && terraform apply          # 0a — A1 instance + Cloudflare tunnel/Access/DNS edges (state in R2)
# 0b — cloud-init runs on first boot (SSH key + python3 + a break-glass sudo password)
cd deploy/ansible && ansible-playbook site.yml --tags provision-config   # 0c — configure the host
```

!!! note "Design rules"
    **Ansible replaces a hand-written `bootstrap.sh`** (no two sources of truth for host config).
    **Secrets stay SOPS+age** — no `ansible-vault`; Terraform tokens live in `terraform.tfvars`
    (gitignored) + private R2 state. `terraform destroy` carries `prevent_destroy`; also flip the tenancy
    to **Pay-As-You-Go** (stays €0 within free limits) so Oracle doesn't **reclaim the idle Always-Free
    instance**. The **A1 ARM shape can return "Out of host capacity"** — retry or pick a quieter
    availability domain. **Custom images are built in CI (arm64, `ubuntu-24.04-arm`) → `ghcr.io` and
    *pulled* on the box** (`compose pull && up`) — and since the Mac is also arm64, a local `docker build`
    produces the same image (no buildx). Third-party images come from their own registries, unchanged.

## Security model

!!! danger "The firewall is `DOCKER-USER`, not ufw"
    Docker publishes ports through its own iptables chains **before** ufw runs, so ufw can't protect a
    published port. Prod enforces access in the **`DOCKER-USER`** chain, in **both `iptables` and
    `ip6tables`** (the box has a public IPv6):

    ```
    -A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
    -A DOCKER-USER -i <public-nic> -m conntrack --ctstate NEW -j DROP   # confirm the NIC: ip -br a
    -A DOCKER-USER -j RETURN
    ```

    Dropping **NEW on the public NIC** keeps container **egress** working (cloudflared's outbound
    tunnel, LiteLLM→Azure, R2, OTel). One mechanism only. Oracle's **VCN Security Lists / NSG** are an
    *additional* edge layer at the cloud boundary (egress-only in steady state).

- **0 inbound public ports.** Public apps reach Traefik only via the **Cloudflare Tunnel** (cloudflared
  is outbound-only); TLS terminates at the Cloudflare edge and **Access** gates every hostname.
- **Access can't be bypassed internally.** Public Traefik routers run the `access-verifier` forwardAuth
  that **cryptographically validates the `Cf-Access-Jwt-Assertion` JWT** (signature + per-app `aud`). On
  this box the host ports stay *published but firewalled* rather than unpublished — same posture (tunnel-
  only + JWT-gated) via firewall + forwardAuth. See [ADR 0003](adr/0003-ingress-firewall-forwardauth.md).
- **Authentik is the one internet-facing app** (its OIDC flow must reach the browser, so it sits *in
  front of* Access). It's kept patched; Access has an **email-OTP backup login** and n8n/Grafana keep
  **local admin** accounts so an Authentik outage isn't a lockout.
- **Admin is Cloudflare-Access-only.** SSH (`ssh.int`), Postgres for DBeaver (`db.int`), and the
  dashboards are **private tunnel hostnames gated by Access (SSO)** — reached with `cloudflared access
  ssh/tcp`, never a public port. TLS terminates at the Cloudflare edge, so there's **no internal
  LE/DNS-01** to manage. No VPN/Tailscale; the only host-firewall ingress is the Docker bridge → host
  `:22` (so the cloudflared container can serve the Access-gated SSH route).
- **Secrets:** SOPS+age with a **separate box age key** (dev `.env` stays Mac-only); the box clones with
  a **read-only deploy key** and never writes git.
- **Break-glass lives off-box:** the authoritative secret vault + offline age key are elsewhere; the box
  break-glass path is the **Oracle Cloud Console serial console + a local sudo password**.

## DBeaver — one client, both databases

DBeaver stays on the Mac. Prod goes through a Cloudflare Access TCP proxy (SSO-gated), not a public port:

```bash
cloudflared access tcp --hostname db.int.kanmegne.com --url 127.0.0.1:5433   # opens an Access-auth'd local proxy
```

| | Host (in DBeaver) | Role | SSL | Marked |
|---|---|---|---|---|
| **dev** | `localhost:5432` | per-project | `disable` | — |
| **prod** | `127.0.0.1:5433` (via `cloudflared access`) | `<proj>_ro` (read-only default) | `prefer` | **Production** (red, confirm-before-execute) |

Postgres has **0 public port** — it's reachable only through the Access-gated tunnel (`db.int`), so the
connection requires an Access login first. The default role is the read-only `<proj>_ro`.

## Backups — real 3-2-1

Nightly on the box: `pg_dumpall` (covers n8n, Authentik, pgvector embeddings and every tenant — all in
Postgres) → **age-encrypted to an off-box backup key** → **R2** (bucket object-lock + lifecycle expiry,
scoped token). If the opt-in `nats` service is enabled, add `nats stream backup HR_LIFECYCLE`. A **weekly
pull to the Mac** is the 3rd copy. A **monthly restore-drill runs on the Mac** (the box can't decrypt its
own backups by design), restoring Postgres into a throwaway dev DB and asserting row counts.

!!! note "No Qdrant snapshot needed here"
    Vectors live in Postgres (pgvector), so the `pg_dumpall` already captures them — one backup covers the
    whole data layer. (If a big-corpus tenant adopts Qdrant Cloud, that provider handles its own backups.)

## Hosting placement — Vercel (frontend) vs VPS (backend + data)

Frontends go to **Vercel** as much as possible; the VPS is mainly **backend + the private data layer**:

- **Frontend (SPA / static / SSR calling an API) → Vercel** — CDN + edge, preview deploys, free Hobby
  (non-commercial).
- **Backend, workers, anything needing the private data layer → the VPS.** Postgres/pgvector/Redis/
  LiteLLM have **no public port** (Docker-network-internal, Access-gated) — **Vercel can't reach them
  directly**, so only code on the box touches them.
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

A **tenant** runs only *its own* app containers; it borrows the shared Postgres (1 DB+role), a pgvector
schema, Redis (1 logical DB), LiteLLM and OTel. See the
[Workloads tenant taxonomy](workloads.md) (`enterprise` / `startup` / `ai`). After the ~5 GB shared floor,
**~6–7 GB** is left for tenants — roughly **~8–12 light, ~4–6 medium, or ~2–3 heavy** (Retrieva-class,
3 box containers ≈ 1.5–2 GB with its frontend on Vercel).

- **`mem_limit` on every tenant container** (like the shared services) — deterministic packing, no single
  app can OOM-kill Postgres. Ballpark: web/API `256–512m`, worker `256m`.
- **The first ceiling is Postgres connections, not RAM.** `max_connections=100`; each tenant pool takes
  10–20 → ~5–8 active tenants. Add a shared **pgbouncer** (transaction pooling) past ~6 tenants and point
  them at `pgbouncer:6432` — roughly doubles the count.
- **Vectors scale with corpus size, not tenants** — pgvector shares the Postgres `2g`; a big-corpus tenant
  can move to Qdrant Cloud (free tier) or the on-box `qdrant` profile (costs ~3 GB, tight on 12 GB).

!!! info "No load balancer needed"
    **Traefik already load-balances across replicas** of a service (run N replicas of a hot backend and it
    round-robins + health-checks). An external/edge LB is only for **≥2 nodes** and would live at
    **Cloudflare Load Balancing** — and an LB alone gives **zero HA** on one box. Scaling order: more
    replicas → **offload the DB to [Neon](adr/0002-db-on-box-pgvector-neon-deferred.md)** (frees ~2 GB) →
    bump the A1 Flex OCPU/RAM (within free limits) or add a 2nd Always-Free VM → a 2nd node + Cloudflare LB
    + replicated Postgres *only* if true HA is ever required (a separate, much larger project).

**Retrieva** (a real product, pre-launch) is the reference tenant, **split**: its **frontend runs on
Vercel**, and **backend + crew + worker run on the VPS** (3 containers — they need the private data
layer). Prod-ified: real secrets (not its dev `JWT`/`ENCRYPTION_KEY` defaults), backend API at
`api.retrieva.kanmegne.com` (tunnel, app-JWT auth) with `ALLOWED_ORIGINS` = the Vercel frontend origin,
`production` telemetry markers, a strong DB password + `retrieva_ro` role, pgvector for embeddings, and
`mem_limit`s on the three box containers (frontend = zero VPS RAM). Details:
[`workloads/startup/`](https://github.com/KanmegneTabouguie/shared-infra/tree/main/workloads/startup).

## Operate it

```bash
# On the box (clone of this repo, read-only deploy key — `.env` is the decrypted prod env):
make prod-up        # core + Authentik + n8n + cloudflared, with docker-compose.prod.yml
make prod-ps        # status
make prod-logs      # follow logs
make prod-down      # stop (volumes preserved)

# Secrets (prod values, encrypted to Mac + box age keys):
make prod-secrets-edit        # decrypt → $EDITOR → re-encrypt

# Deploy a change (from the Mac, SSH over Cloudflare Access — also the CI path):
cd deploy/ansible && ansible-playbook site.yml --tags deploy   # git pull + make prod-up
```

See [Getting Started](getting-started.md) for the dev workflow and [Secrets & Vaultwarden](secrets.md)
for the SOPS+age model. **Execution detail, phase tracker and the full security-review history:**
[`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md).
