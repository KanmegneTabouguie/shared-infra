# Provisioning Log — Contabo Cloud VPS 8 (prod box)

> Running record of the actual provisioning (filled step by step). The "how it works" reference is
> `docs/operator-notes.md`; the design is `deploy/PLAN.md`.

## The box
| | |
|---|---|
| Provider | Contabo **Cloud VPS 8 (2026)** — amd64, 8 vCPU / 24 GB / 300 GB SSD, EU (Hub Europe) |
| IDs | Customer **15752957** · Order **15816460** |
| IPv4 | **77.216.243.98** |
| IPv6 | `2a02:c207:2383:4932::/64` |
| OS | Ubuntu 24.04 · root login (password chosen at order — held by owner, NOT in this repo) |
| Cost | €18.60/mo (auto-debit Visa — GTC 4(4); renews auto, cancel = 4-week notice) |

## Contabo deltas vs the Oracle design (why the code changed)
- **amd64** (Oracle was arm64) → custom images (`postgres` PostGIS+pgvector, `access-verifier`) are **built
  ON the box** from their local `build:` contexts, not pulled from ghcr. `make prod-up` now does `up -d --build`.
- **No cloud-init** (Contabo gives bare root) → a **manual bootstrap** step replaces it (create deploy user
  + python3 + SSH key) before Ansible.
- **24 GB** (Oracle was 12 GB) → the 12 GB-tuned `mem_limit`s run fine (conservative); Qdrant + NATS can be
  re-enabled + limits bumped later (headroom available). Kept as-is for now to avoid doc churn.
- **Connectivity** = Cloudflare-only (tunnel/Access already created in Terraform; the tunnel is box-agnostic
  → cloudflared on this box connects it with the existing `tunnel_token`).

## Steps (ticked as executed)
- [x] **0. SSH access** — key added (via `expect`); key-only login verified. Box = `vmi3834932`, **x86_64**, Ubuntu 24.04.5 LTS.
      Root password secured: **SOPS-encrypted** at `deploy/break-glass.env.sops` (gitignored, local) + `passroot.md` shredded.
- [x] **1. Bootstrap** (as root) — `deploy` sudo user (uid 1001, passwordless sudo) + SSH key + python3.12 ✅
- [x] **2. Ansible `--tags provision-config`** — hardening (SSH key-only) + ufw + **DOCKER-USER v4+v6** + Docker (amd64) + repo cloned + box age key. ok=36 changed=15 failed=0 ✅. Box age pub: `age1r5228nnrl8cjw6sywf4pmaej4j76y5azzdlckn6sy3smj670mefq7yypz4`
- [x] **3. age-key dance** — box age pubkey added to `.sops.yaml`, `.env.prod.sops` (33 secrets) encrypted to Mac+box ✅
- [x] **4. `make prod-up`** — built amd64 on box → 10 containers up → cloudflared tunnel CONNECTED (4 edges, Frankfurt) ✅
- [x] **5. Verify** — **`auth.kanmegne.com` LIVE** (HTTP 200 → Authentik login flow, via CF tunnel). Authentik/postgres/
      redis/access-verifier healthy; LiteLLM running Prisma migrations. (`api.retrieva.*` = no backend on this box — separate product.)
- [x] **6a. Backups (Phase 2 — 3-2-1 → R2)** — DONE. Daily `shared-infra-backup.timer` (02:00 UTC):
      pg_dumpall + stateful volumes → **age-encrypted** (box can't decrypt) → R2 `shared-infra-backups/daily/`
      (14d retention). Mac `restore-drill.sh` proven end-to-end (pull → decrypt → restore → verify: 6 DBs,
      odoo res_users=5, authentik users=4). Runbook `docs/backups.md`. **Gotcha:** the R2 endpoint in secrets
      pointed at the WRONG account (`411398d1…`); the bucket is on `4d3a131c…` — corrected + Admin R2 token.
- [x] **6b. Observability (Phase 3)** — DONE. OTel ships traces+metrics+logs+**hostmetrics** → Grafana Cloud
      (stack **kanmegnea**, `deployment_environment=prod`). **Alerts** (Grafana-managed, email to owner) via
      `deploy/grafana-alerts/apply.sh`: **si-disk** (>80%), **si-mem** (>85%), **si-boxdown** (dead-man's
      switch). Verified end-to-end (self-test → email received). **Gotcha (again!):** the OTLP token in secrets
      pushes to an OLD stack (`otlp eu-west-2`, instance ~1664xx) — but the data *does* land in kanmegnea
      (3252496) where the box actually ships; curiouspasta3392 (3746028) was a red herring. Alerts built on
      kanmegnea where the data is. Follow-up: Redis/LiteLLM/app-health/backup-freshness need extra receivers.
- [ ] **7. Phase 5 — First tenant = Retrieva (split frontend/Vercel · backend+crew+worker/box)** — CODE AUTHORED,
      live apply pending. Artifacts (this session):
      - `retrieva-app/docker-compose.prod.yml` — backend + crew + worker, **ghcr images** (no build), prod env
        (NODE_ENV=production, real JWT/ENCRYPTION_KEY, `ALLOWED_ORIGINS/FRONTEND_URL=https://retrieva.kanmegne.com`,
        OTEL env=prod, Langfuse label=production). **No frontend** (→ Vercel). Container names `retrieva-{backend,crew,worker}`.
      - `docker-compose.prod.yml` — **Qdrant RE-ENABLED** (was `profiles:[off]` from the 12 GB Oracle design; Contabo
        has headroom, the backend is wired to Qdrant → no code change).
      - `traefik/dynamic.prod/retrieva.yml` — file-provider router `api.retrieva.kanmegne.com` → `retrieva-backend:3007`,
        **no `access-jwt`** (public SPA↔API, app JWT + CORS), `https-proto` on. (Tunnel ingress + DNS already exist.)
      - `Makefile` — `retrieva-prod-{up,down,logs,ps}` (pull+up via `.env` + `.env.retrieva.tags`).
      - CD: `retrieva-backend`/`retrieva-assessment-crew` `.github/workflows/deploy.yml` (build→deploy via **Cloudflare
        Access SSH + service token** → pin tag + `make retrieva-prod-up`); crew `build.yml` fixed (org→retrieva-app,
        dropped MINICLOUD_CA/Harbor/Kargo). Frontend `retrieva/.github/workflows/deploy-vercel.yml` (**Vercel CLI**,
        prod on main + PR previews); old frontend Docker `build.yml` gated to manual.
      - `terraform/cloudflare.tf` — `retrieva.kanmegne.com` CNAME → Vercel (DNS-only).
      **Remaining LIVE steps (credentialed, do together):** (a) clone `retrieva-app` beside `~/shared-infra` on the box;
      (b) `scripts/new-project-db.sh retrieva <strong-pass>` (+ `retrieva_ro`); (c) add `RETRIEVA_DB_PASSWORD`,
      `RETRIEVA_JWT_ACCESS_SECRET`, `RETRIEVA_JWT_REFRESH_SECRET`, `RETRIEVA_ENCRYPTION_KEY` to `.env.prod.sops`
      (re-encrypt Mac+box); (d) write first `.env.retrieva.tags` with current ghcr SHAs; (e) `make retrieva-prod-up`;
      (f) `terraform apply` (Vercel CNAME) + create the Vercel project (root dir `frontend`, env `API_URL=
      https://api.retrieva.kanmegne.com/api/v1`, `CHAT_ENABLED`, `BILLING_ENABLED`) + custom domain; (g) add a
      **service-token `allow` policy** to the `admin_ssh` Access app so CI can SSH; set repo secrets
      (`CF_ACCESS_CLIENT_ID/SECRET`, `BOX_SSH_PRIVATE_KEY`, `VERCEL_TOKEN/ORG_ID/PROJECT_ID`); (h) verify
      `https://api.retrieva.kanmegne.com/health` + the Vercel frontend end-to-end.

## Run record
_(filled as each step runs)_

- 2026-12-11 — box received (IP 77.216.243.98). Code adapted for Contabo/amd64 (images build-on-box,
  `prod-up` → `--build`). Compose merge validated.
- 2026-12-11 — **step 0 done**: SSH key posed + verified (key-only). Box confirmed amd64 / Ubuntu 24.04.5.
  Root password SOPS-encrypted (`deploy/break-glass.env.sops`, gitignored) + `passroot.md` shredded.
  ⚠️ Password SSH still enabled on the box until step 2 (Ansible hardening) disables it.
- 2026-12-11 — **steps 3-5 done — PROD IS LIVE**. Gotchas fixed along the way (all codified):
  - **IPv6→ghcr CDN resets** broke image pulls → disabled IPv6 (`sysctl 99-disable-ipv6.conf`), now in the Ansible `common` role.
  - **sops binary was hardcoded `linux.arm64`** → wouldn't run on amd64 → arch-aware in the `common` role.
  - **Traefik loaded dev `*.localhost` routes** → mounted `traefik/dynamic.prod` + command override to `/etc/traefik/dynamic-prod`.
  - **`authentik` + `litellm` DBs never created** (only `01-retrieva`/`02-n8n` init scripts existed) → created them on the box
    (additive) + added `03-authentik.sql` / `04-litellm.sql` for fresh boots. Authentik migrated + went healthy; `auth.kanmegne.com` → 200.
- 2026-12-11 — **ERPNext → Odoo swap + Odoo LIVE on prod**. Odoo (1 container, reuses shared Postgres,
  role `odoo` CREATEDB) tested on the Mac dev stack (base+hr, 217 tables, odoo.localhost → 200) then
  activated on the box: role created, `odoo` DB CLI-initialised (base,hr), service up (profile hr), healthy.
  Exposed publicly at **`erp.kanmegne.com`** — Cloudflare Access owner-only (AUD `8180a2fb…`) + the
  `access-jwt` forwardAuth at Traefik (forged header → 403). Hardened: web DB-manager disabled
  (`list_db=False` → `/web/database/list` = AccessDenied), admin user pw = `ODOO_ADMIN_PASSWORD` secret
  (no admin/admin). Terraform: +erp ingress/DNS/Access-app/policy. Verified: `erp.kanmegne.com` → 302 Access login.
- Next: step 6 (backups 3-2-1 → R2 + observability); Odoo Authentik OAuth2/OIDC SSO (post-first-login TODO).
- 2026-12-11 — **Phase 3 follow-up: +2 alerts + LiteLLM fix.** Added OTel `redis` + `httpcheck` receivers →
  2 new Grafana alerts: **si-redis** (Redis mem > 80% of 384 MB cap) + **si-app-down** (Odoo/Authentik/LiteLLM
  liveness). si-app-down immediately caught **LiteLLM crash-looping (330 restarts)** — root cause: the prod
  overlay's `mem_limit: 768m` (12 GB-Oracle tuning) **OOM-killed the Prisma toolchain prep** at startup
  (kernel memcg OOM, rss ~727m; `OOMKilled=false` because a child, not PID1, was killed). Fix: bumped prod
  litellm to **1536m** (Contabo has 24 GB) → healthy in 60s, 131 Prisma tables created, `/health`=200,
  si-app-down back to Normal. 5 alerts total, all green.
