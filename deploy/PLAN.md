# Plan — Productionise shared-infra on a Contabo VPS (always-on "prod", Mac stays "dev")

> **Status:** Approved 2026-12-05 after 5 review passes · **Owner:** @KanmegneTabouguie ·
> **Reader-facing summary:** [`docs/production.md`](../docs/production.md) (published to the docs site).
> This file is the **authoritative execution plan + follow-up tracker** — tick each phase as it lands and
> link the PR. Keep it in sync with the reader doc.

## Follow-up tracker

- [ ] **Phase 0a — Provision (Terraform)** (Contabo instance, Tailscale key+ACL, Cloudflare tunnel/Access/DNS, R2 state)
- [ ] **Phase 0b — Reach (cloud-init)** (sudo user, SSH key, python3, Tailscale up)
- [ ] **Phase 0c — Configure (Ansible)** (hardening, firewall v4+v6, Docker, systemd units)
- [ ] **Phase 1 — shared-infra as prod** (`docker-compose.prod.yml`, box age key, `make prod-up`, verify Access routes)
- [ ] **Phase 2 — Backups / real 3-2-1** (`backup-to-r2.sh`, weekly Mac pull, monthly restore-drill)
- [ ] **Phase 3 — Observability + internal HTTPS** (hostmetrics, alerts, Traefik DNS-01)
- [ ] **Phase 4 — CI/CD** (`deploy.yml`, constrained OpenSSH deploy user)
- [ ] **Phase 5 — First real tenant = Retrieva** (frontend→Vercel; backend/crew/worker→VPS; `api.retrieva.*` tunnel, CORS, mem_limits)

The next review (per the last pass) is of the **real `bootstrap.sh` + `docker-compose.prod.yml`**, not
the plan.

## 🔀 PIVOT 2026-12-08 — Contabo → Oracle Cloud Always-Free A1 (ARM), €0

After weighing cost vs goals (always-on + real infra experience + the mutualised shared-infra concept),
the prod substrate changed from a **paid Contabo VPS 8 (amd64, ~€18/mo)** to an **Oracle Cloud
Always-Free Ampere A1 VM (arm64, €0, always-on, no sleep)**. Everything else in this plan — cloud-init →
Ansible (hardening / `DOCKER-USER` firewall v4+v6 / Docker) → Tailscale → Cloudflare Tunnel/Access →
the Compose prod overlay → backups → DBeaver-over-Tailscale — **ports over unchanged**. The deltas:

| Was (Contabo) | Now (Oracle A1) |
|---|---|
| Terraform `contabo/contabo` provider, `contabo_instance` | Terraform **`oracle/oci`** provider, `oci_core_instance` (shape `VM.Standard.A1.Flex`) |
| amd64; CI builds amd64 → ghcr; box pulls | **arm64**; **Mac (dev) and box (prod) are the SAME arch** → the Mac's local arm64 build *is* the prod image. CI builds arm64 on `ubuntu-24.04-arm` runners (or Mac→ghcr). No multi-arch/buildx. |
| 8 vCPU / **24 GB** / 150 GB | ~2 OCPU / **12 GB** / up to 200 GB (this account: 1,500 OCPU-hrs + 9,000 GB-hrs/mo ≈ 2 OCPU + 12 GB run continuously) |
| Firewall = `DOCKER-USER` only (ufw can't gate published ports) | Same `DOCKER-USER` rules **plus** Oracle's VCN **Security Lists / NSG** (an extra edge layer at the cloud boundary) + the stock iptables an Oracle Ubuntu image ships (open Tailscale/egress deliberately) |
| `prevent_destroy` guards a paid contract | `prevent_destroy` still set; **flip the tenancy to Pay-As-You-Go** (stays €0 within free limits) to avoid Oracle's **idle-instance reclaim** of Always-Free compute |
| Full stack incl. Postgres 2g + Qdrant 3g + NATS, 24 GB budget | **12 GB budget (lean):** keep Postgres (PostGIS+pgvector) on box; **drop Qdrant → use pgvector**; **NATS opt-in** (`profiles:["off"]`, HR-demo only). Steady ~5 GB → ~6–7 GB for tenants. |

**Hosting split is unchanged + reinforced:** frontends → **Vercel** (free Hobby, 0 box RAM); backends +
the private data layer → the A1 box. **Neon (serverless Postgres + pgvector, free)** is the sanctioned
**future DB offload** — move the shared Postgres there if the box's 12 GB gets tight (frees ~2 GB and the
DB-backup burden); deferred now because expressing it in the Compose overlay needs `!override`/`!reset`
merge tags that the repo's YAML-validation hook rejects.

**Capacity note:** the A1 ARM shape frequently returns "Out of host capacity" in busy regions → retry, or
pick a quieter availability domain / region. This is an Oracle quota/placement quirk, not a config error.

**Connectivity update 2026-12-10 — Tailscale DROPPED → Cloudflare-only (ADR 0004).** The admin plane
(SSH, DBeaver→Postgres, dashboards) no longer uses Tailscale; it goes through the SAME Cloudflare Tunnel
as public ingress, behind Access (SSO): `ssh.int.*` → host sshd, `db.int.*` → `tcp://postgres:5432`,
reached with `cloudflared access ssh/tcp`. **So wherever this plan says Tailscale / `tailscale0` / the
`tag:prod` key / an ACL / DBeaver over the tailnet / Traefik `:443` + DNS-01 `*.int` LE certs for the
ADMIN plane, read Cloudflare Access instead.** The host firewall allows the **Docker bridge → host `:22`**
(for the cloudflared SSH route) in place of `tailscale0`; the bootstrap reach is a temporary public SSH via
`admin_ssh_cidr` (closed after). The DOCKER-USER public-NIC drop + the Access-JWT forward-auth are
unchanged; TLS now terminates at the Cloudflare edge → no internal LE/DNS-01.

The box-footprint `mem_limit` baseline below is re-sized for 12 GB in `docker-compose.prod.yml`
(this file's original 24 GB baseline is kept as the reference for a VPS-12-class upgrade later).

## Context

`shared-infra` is today a single Docker Compose stack of *mutualised capabilities* (Postgres 17 +
PostGIS + pgvector, Qdrant, Redis, LiteLLM, OTel, NATS, Authentik, n8n, Traefik) running **only on the
Mac M3** for local side-projects, with heavy/occasional work offloaded to cloud-free EU tiers (Azure +
Anthropic, Grafana Cloud, Langfuse, Resend, R2). The owner wants **real production-infra experience**
without abandoning shared-infra.

**Goal:** stand up an **always-on production copy of shared-infra on a Contabo Cloud VPS 8** (8 vCPU /
24 GB / 150 GB NVMe, EU/Nuremberg, ~€17/mo). The Mac keeps its **local** stack as the `dev` environment;
Contabo is the `prod` environment; the two are bridged by **Tailscale**. Emphasised requirement:
**DBeaver stays on the Mac and connects to BOTH databases** — local `dev` and remote `prod` over Tailscale.

This revision incorporates two security-review passes (design fixes #1–#11, implementation fixes A–E +
clarifications below).

**Key facts (from exploration):**
- **Custom images are built in CI → `ghcr.io`, the box pulls** (not built on the box): CI builds **amd64**
  → `ghcr.io/kanmegnetabouguie/<img>:<sha>` (public → anonymous pull, no secret; + cosign/SBOM); prod
  deploy = **`compose pull && up`**. The **Mac builds its own arm64 locally** for dev → **no multi-arch
  buildx needed** (each env its arch). Only *custom* images (the PostGIS+pgvector Postgres, indra, tenant
  backends) go to ghcr; **third-party images** (traefik/qdrant/redis/litellm/authentik/n8n/cloudflared/
  presidio/nats) are pulled from their own registries, unchanged.
- All ports bind `0.0.0.0`. **Docker's iptables chains run BEFORE ufw** → the real firewall is in
  `DOCKER-USER` (v4 **and** v6).
- Traefik is HTTP-only today (file provider, `*.localhost`). Secrets are SOPS+age (`.env.sops` committed,
  `.env` gitignored, key `~/.config/sops/age/keys.txt`). `scripts/new-project-db.sh` makes a per-project
  DB+role. Profiles: `tunnel` (cloudflared), `ingest` (indra OCR), `hr` (Odoo), **`safety` (Presidio)**.
- **New components (re-scanned 2026-12-05):** **Presidio** analyzer/anonymizer (`safety` profile, CPU-only
  PII DLP, consumed by apps at `presidio-analyzer:3000`/`anonymizer:3000`). It is **NOT** a LiteLLM
  server-side guardrail — `litellm/config.yaml` has no guardrail hook — so **LiteLLM runs without it**; the
  DLP is an **app-side pattern** (`examples/llm-guardrail/guardrail.py`, `make guardrail-demo`). `evals/`
  (promptfoo, `make eval`) + `examples/` are **dev/CI tooling, not prod runtime services**. New Makefile
  targets `safety-up/down`, `eval`, `guardrail-demo` already exist (prod-* targets are additive).
- LiteLLM carries a **global `max_budget: 5` hard cap** and a **credit-expiry fallback order** (Anthropic
  trial → Bedrock credit → Azure paid). **Prod note:** (a) the primary should not be an **expiring trial
  credit** — make the **stable paid provider (Azure) primary**; (b) a *global* cap shuts off LLM for
  **every tenant at once** → use **per-key (per-project) budgets** + a **Grafana alert at ~80% of spend**;
  (c) if `make eval` runs in CI it must target the **dev stack or a provider directly, NOT prod LiteLLM**
  (it would burn the prod budget and needs tailnet access `tag:ci` doesn't grant).

## Target architecture

```
  Mac M3 — dev                              Contabo VPS 8 — prod (always-on)
  ├─ shared-infra (local)                   ├─ shared-infra: Traefik · PG17 · Qdrant · Redis · LiteLLM
  ├─ dev app containers                     │     · OTel · NATS · Authentik · n8n   (ports bind 0.0.0.0)
  └─ DBeaver ──┐                            ├─ prod app containers (→ data by service name)
               │                            ├─ cloudflared (tunnel) → traefik:80 (Docker net only)
               │  prod conn                 └─ backups → R2 ; host+app metrics → Grafana Cloud
               └──────── Tailscale ─────────────┘
  Public:  internet → Cloudflare (TLS + Access) → cloudflared → traefik:80 → app   (0 inbound VPS ports)
  Admin:   Mac → Tailscale → traefik:443 (DNS-01 LE certs) / PG 5432 / dashboards
  FIREWALL (fix A/B): DOCKER-USER v4 AND v6 — RETURN ESTABLISHED/RELATED, DROP NEW from the public NIC
                      (container EGRESS stays up); ufw default deny incoming + allow in on tailscale0.
```

Authentik = **OIDC IdP** for Cloudflare Access + app SSO. Break-glass secrets live **off-box**.

## Hosting placement — Vercel (frontend) vs VPS (backend + data)

Default split, to keep the box lean and use the right tool per tier:

- **Frontend (SPA / static / SSR that only calls an API) → Vercel** (CDN + edge, per-PR preview deploys,
  free **Hobby** for non-commercial). Host frontends there *as much as possible*.
- **Backend, workers, and anything that needs the private data layer → the VPS.** Postgres / Qdrant /
  Redis / LiteLLM / NATS are **Tailscale-private + DOCKER-USER-firewalled** — **Vercel cannot reach the
  tailnet**, so only code *on the box* can touch them directly.
- **Monolith (frontend+backend merged, or SSR coupled to the DB) → the whole app on the VPS** as a normal
  tenant.

**Litmus: does it need direct access to the private data layer?** Yes → VPS. No (pure presentation over a
public API) → Vercel.

```
  Browser → Vercel (frontend, CDN) ──fetch──▶ api.<proj>.kanmegne.com ─▶ Cloudflare Tunnel ─▶ VPS backend ─▶ private data
```

Consequences:
- The backend API becomes a **public app via the Cloudflare Tunnel** at `api.<proj>.kanmegne.com`, authed
  by **its own app JWT** (not Cloudflare Access — Access gates *human* dashboards; a SPA/API uses app
  auth, or Access **service tokens** for pure server→server). The backend's **`ALLOWED_ORIGINS`/CORS must
  include the Vercel frontend origin**.
- **DNS (Terraform `cloudflare`):** the frontend host → **Vercel** (CNAME); `api.<proj>.*` → **Cloudflare
  Tunnel** → the box. (Vercel projects/env/domains optionally managed by the `vercel/vercel` TF provider,
  but Vercel's native git integration is the simpler default.)
- **Capacity win:** Vercel-hosted frontends consume **zero VPS RAM** and scale on Vercel's CDN, not your
  8 vCPU → the box holds more backends.
- **Config/secrets:** frontend env (API URL, public keys) lives in **Vercel's env system** (per
  Preview/Production), **not** SOPS; SOPS stays for the VPS backend. **Vercel Hobby = free
  (non-commercial)**; Pro ($20/mo) only if a project turns commercial.
- **Preview deploys** (per-PR frontend URLs) point at the **prod API** (via the tunnel) or a dedicated
  staging API.

## Toolchain (IaC) — four layers, one source of truth per concern

The box is stood up with a strict **provision → reach → configure → run** split. The discipline that
keeps TF+Ansible from becoming sprawl on a single VPS: **nothing does another layer's job.**

| Layer | Tool | Owns |
|---|---|---|
| **Provision** | **Terraform** | Contabo instance; Tailscale **auth key + ACL**; Cloudflare **tunnel + Access apps + DNS** (incl. the DNS-01 token); **R2 remote state** |
| **Reach** | **cloud-init** (TF `user_data`) | *Minimum only* — sudo user, SSH pubkey, `python3`, Tailscale up with the TF key (so Ansible connects over the tailnet, never the public IP) |
| **Configure** | **Ansible** (from the Mac, push) | Everything `bootstrap.sh` was going to do — hardening, ufw, DOCKER-USER v4+v6, Docker + `daemon.json`, systemd units, repo clone, `make prod-up` |
| **Run** | **Compose + Makefile** | the stack itself (unchanged) |

- **Ansible REPLACES `bootstrap.sh`** (don't keep both — two sources of truth for host config is the same
  trap as two firewall mechanisms). The plan's loose `deploy/*.{service,timer}` files become **Ansible
  templates placed by roles**.
- **Terraform owns the Tailscale ACL + Cloudflare tunnel/Access/DNS** (the old `tailscale/acl.hujson` and
  the Phase-1 Cloudflare clicks become `tailscale_acl` / `cloudflare_*` resources). The biggest IaC win
  here is these edges-as-code, more than the instance itself.
- **Keep SOPS+age — do NOT add `ansible-vault`.** Ansible's only secret job is to *place* the box age key
  and run `make prod-secrets-decrypt`; TF secrets (Tailscale/Cloudflare tokens) live in `terraform.tfvars`
  (gitignored, like the existing `subscription_id`) and in **private R2 remote state**.
- **Terraform doesn't beat stock-outs** (API orders from the same pool as the console) and
  **`terraform destroy` cancels the paid Contabo contract** → `lifecycle { prevent_destroy = true }` on
  the instance.

## Design decisions from review pass 1 (the load-bearing ones)

- **#1/#2 No `DATA_BIND`.** Keep `0.0.0.0` binds (no base compose change, no boot race). Security is the
  `DOCKER-USER` firewall (see A/B). Protects **all** published ports by interface (covers OTel 4317/4318,
  Authentik 9100/9443, n8n 5678 — run `docker compose config | grep -A3 ports` first, #11).
- **#3 No Tailscale lockout.** Prod node joined with a **tagged auth key** (`tag:prod`, no expiry).
  Break-glass = **Contabo web VNC + a working local sudo password**.
- **#4 Separate box age key.** `.env.prod` rule encrypts to **two recipients** (Mac + box); dev `.env`
  stays **Mac-only**.
- **#5 Off-box backup key.** Backups encrypted to a **backup pubkey whose private half is never on the
  box**; R2 bucket has **object-lock + a lifecycle expiry** and a **scoped** token.
- **#6 Tailscale ACL.** `tag:prod`; grant Mac→prod data ports; `tag:ci`→`tag:prod:22` only; CI uses a
  **constrained OpenSSH deploy user** (see clarification D).
- **#7 Close Access bypass.** Public routers run a forward-auth that **cryptographically validates the
  Cf-Access JWT** (see C) — not a header-presence check.
- **#8 Authentik is the sole public app** (in front of Access, patched); **email-OTP Access backup
  login**; keep **local admin** in n8n/Grafana.
- **#9 Redis** → `volatile-lru` + TTLs on caches; **alert on `used_memory`** before the cap (else writes
  OOM-error once full).
- **#10 Disk hygiene** → `daemon.json` log rotation; delete local Qdrant snapshot post-upload;
  **Grafana Cloud alert rule** at 80% (OTel only *ships* the metric). (Builds moved to CI/ghcr → the box
  barely builds, so a `docker builder prune` timer is now optional; a `docker image prune` for old pulled
  tags is the relevant one instead.)

## Implementation fixes from review pass 2 (must-fix before Phase 1)

- **A — `DOCKER-USER` rule must drop NEW on the public NIC, not "everything not on tailscale0".**
  `! -i tailscale0 -j DROP` also kills bridge egress (cloudflared, LiteLLM→Azure, R2, OTel). Use (confirm
  the NIC via `ip -br a`, likely `eth0`):
  ```
  -A DOCKER-USER -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  -A DOCKER-USER -i eth0 -m conntrack --ctstate NEW -j DROP
  -A DOCKER-USER -j RETURN
  ```
  **Pick ONE mechanism** — the own systemd oneshot **or** `ufw-docker`, never both (one source of truth).
- **B — IPv6.** Contabo assigns a public IPv6; Docker publishes on `[::]` and manages `ip6tables`.
  **Mirror the rules in `ip6tables`** (or disable IPv6 in Docker/host). Verification adds `nmap -6`.
- **C — Validate the Access JWT.** A `Cf-Access-Jwt-Assertion` header is attacker-settable. The
  forward-auth must **verify the signature against `https://<team>.cloudflareaccess.com/cdn-cgi/access/
  certs` and check `aud` per application** — a Traefik plugin or a tiny verifier service, not a header
  existence test.
- **D — Unpublish Traefik :80 correctly + fix the bypass test.** Compose **appends** `ports:` from
  overrides. `!reset []` would wipe the **whole** list (dropping 443 + 8081 → breaks the Tailscale admin
  path), so use **`ports: !override`** listing only what prod should expose on the host — **`"443:443"`**
  (admin websecure, Tailnet-only via DOCKER-USER) — which drops the base file's `80`/`8081`. cloudflared
  still reaches `traefik:80` over the **Docker network**. The spoof test must run **inside the Docker
  network** (`docker run --rm --network <net> curlimages/curl -H 'Host: app.kanmegne.com' http://traefik`
  → expect **401/403**), because with host :80 unpublished an external curl just gets connection-refused
  and proves nothing.
- **E — Restore drill runs on the Mac, not the box.** Since #5 the box can't decrypt backups. The
  **monthly restore-drill decrypts the weekly-pulled copy on the Mac and restores into a throwaway DB on
  dev Postgres** — a genuine off-box restore that keeps #5 intact.

### Smaller clarifications folded in
- **Tailscale SSH vs OpenSSH:** a forced-command deploy user (`command=` in `authorized_keys`) needs
  **OpenSSH** — Tailscale SSH ignores `authorized_keys`. CI → OpenSSH over the tailnet; add an `ssh`
  section to the ACL only if you *also* use Tailscale SSH for your own interactive access.
- **R2 retention:** object-lock **+ a lifecycle rule expiring after N days** (else storage grows forever).
- **DBeaver read-only:** `new-project-db.sh` makes one role → add a `<proj>_ro` role (`GRANT SELECT` +
  `ALTER DEFAULT PRIVILEGES … GRANT SELECT`) for the default prod connection.
- **unattended-upgrades:** decide the **automatic-reboot policy + window** (not 03:00 during the backup
  job).

## Repo changes (made once → shared by dev + prod)

| File | Change |
|---|---|
| `docker-compose.yml` | **No port change.** Pin floating third-party tags (`litellm:main-stable`, `otel…:latest`, `cloudflared:latest`) to versions/digests. Custom services keep `build:` (used by dev on the Mac). |
| `docker-compose.prod.yml` *(new)* | `mem_limit`/`mem_reservation` per service (below); Redis `--maxmemory … --maxmemory-policy volatile-lru`; **`traefik.ports: !override ["443:443"]`** — keeps the Tailscale admin 443, drops public 80/8081 (fix D); mount `otel/config.prod.yaml` + `traefik/dynamic.prod/`; the Access-JWT forward-auth middleware (fix C). **Pins custom images to `image: ghcr.io/kanmegnetabouguie/<img>:<sha>`** (overriding the base `build:`) → prod `compose pull && up`, no build on the box. |
| `.github/workflows/build-images.yml` *(new)* | On push to `main`: build the **custom** images (PostGIS+pgvector Postgres, indra) **amd64** → push `ghcr.io/kanmegnetabouguie/<img>:<sha>` (public) + Trivy + cosign/SBOM. Tenant backends (Retrieva) are built by **their own** repos' CI. |
| `.sops.yaml` | `.env.prod(.sops)?` rule → **two recipients** (Mac + box); dev `.env` rule Mac-only (#4). |
| `.env.prod.sops` *(new, committed)* / `.env.prod` *(gitignored)* | Prod values: strong PG superuser, Authentik secret/bootstrap, n8n encryption key, `CLOUDFLARE_TUNNEL_TOKEN`, `CF_DNS_API_TOKEN`, scoped `R2_*`, prod DB passwords, **`RESEND_API_KEY` + `EMAIL_FROM`/`RESEND_FROM_EMAIL`=`noreply@kanmegne.com`** (same Resend key as dev — see `docs/email.md`), `deployment.environment=prod`. |
| `.gitignore` | Add `.env.prod`. |
| `Makefile` | `prod-secrets-{decrypt,encrypt,edit}`, `prod-up`, `prod-down`, `prod-logs`, `prod-ps`. |
| `scripts/new-project-db.sh` | Extend to also create `<proj>_ro` (SELECT + default privileges). |
| `otel/config.prod.yaml` *(new)* | `hostmetrics` receiver → Grafana Cloud (the 80% rule lives in Grafana Cloud). |
| `traefik/dynamic.prod/*.yml` *(new)* | Public routers on `web` **behind the Access-JWT forward-auth** (C); admin routers on `websecure` + `certResolver: le` on `*.int.kanmegne.com` (Tailscale-only). |
| `scripts/backup-to-r2.sh` *(new)* | `pg_dumpall` (covers n8n — it's `DB_TYPE=postgresdb`) + Qdrant snapshot + **`nats stream backup HR_LIFECYCLE <dir>`** (consistent + saves consumer state — **not** a live-volume tar, which can catch a half-written file; tar only if NATS is stopped briefly). Run the NATS backup from a **`natsio/nats-box` container on the Docker network** — `docker run --rm --network <net> -v <dir>:/backup natsio/nats-box nats -s nats://nats:4222 stream backup HR_LIFECYCLE /backup` — so no NATS CLI on the host and no published 4222. Then `age -r <backup-pubkey>` → R2; **delete local snapshot**; healthchecks.io ping. n8n's `N8N_ENCRYPTION_KEY` decrypts its Postgres-stored credentials — keep it in `.env.prod.sops` **and** in the off-box vault (so restore doesn't depend on git + the one Mac key). |
| `scripts/restore-drill.sh` *(new, Mac-side)* | Decrypt the weekly copy + restore **all three**: Postgres dump → throwaway dev DB; Qdrant snapshot → throwaway collection; **`nats stream restore` → a throwaway NATS**; assert row/point/**message** counts (fix E + extras). |
| `terraform/versions.tf` | Add providers: `contabo/contabo`, `tailscale/tailscale` (**`cloudflare/cloudflare` is already added** — for the email block); add an **S3 backend pointed at R2** (private bucket) for remote state. |
| `terraform/contabo.tf` *(new)* | `contabo_secret` (SSH key) + `contabo_instance` (VPS 8, Ubuntu 24.04, EU/Nuremberg, `user_data = file("../deploy/cloud-init.yaml")`, `lifecycle { prevent_destroy = true }`); outputs the public + Tailscale host for the Ansible inventory. |
| `terraform/tailscale.tf` *(new)* | `tailscale_tailnet_key` (tagged `tag:prod`, reusable, **no expiry**) fed into cloud-init; `tailscale_acl` (the ACL: `tag:prod` grants, `tag:ci`→`tag:prod:22`, optional `ssh`). Replaces the doc-only `acl.hujson`. |
| `terraform/cloudflare.tf` *(the email block already exists — see `docs/email.md`)* | **Email (already authored):** `cloudflare_email_routing_settings` + `_catch_all` + `_rule` (contact@/admin@/support@ → Gmail) + `cloudflare_record`s for the Resend verification (`send.` MX/SPF, `resend._domainkey` DKIM, `_dmarc`) — **no root MX/SPF** (coexistence rule). **To add with the box:** the tunnel (`cloudflare_tunnel` + config → `http://traefik:80`), **Access apps + policies** (Authentik OIDC IdP, email-OTP backup), app DNS records — **`api.<proj>.kanmegne.com` → tunnel** (backends) and **`<proj>.kanmegne.com` → Vercel (CNAME)** (frontends), `*.int.kanmegne.com` (admin) — and the DNS-01 API token. Replaces the Phase-1 manual Cloudflare steps. The `cloudflare` provider is **already** in `versions.tf` (added for email). |
| `terraform/vercel.tf` *(new, optional)* | `vercel/vercel` provider — frontend projects, env vars (API base per Preview/Production), custom domains. Optional: Vercel's native git integration is the simpler default; use TF only if you want frontends as code too. |
| `terraform/terraform.tfvars` *(gitignored)* | Contabo API creds, Tailscale OAuth, Cloudflare token (same pattern as `subscription_id`). |
| `deploy/cloud-init.yaml` *(new)* | **Minimum reach only:** sudo user + SSH pubkey, `python3`, Tailscale up with the TF key. No hardening here (that's Ansible). |
| `deploy/ansible/` *(new)* | `inventory.ini` (one host, `ansible_host=<box-magicdns>`, from `terraform output`), `site.yml` (tags `provision-config`/`deploy`), and roles: `common` (apt, unattended-upgrades + reboot **window**), `hardening` (sshd, ufw deny + `tailscale0` + `41641/udp`), `docker` (Engine + compose + `daemon.json` log rotation), `firewall_docker` (**DOCKER-USER v4+v6 conntrack rules + the `After=docker` oneshot** — templated), `tailscale` (verify/up), `shared_infra` (read-only-deploy-key clone, place box age key + `make prod-secrets-decrypt`, `make prod-up`, install the backup + builder-prune systemd **timers as role templates**). **Replaces `bootstrap.sh` + the loose `deploy/*.{service,timer}` files.** |
| `deploy/README.md` *(new)* | Runbook: `terraform apply` → cloud-init → `ansible-playbook` order; VNC/local-sudo break-glass. |
| `renovate.json` *(new)* | Image-tag/digest + TF-provider bumps. |
| `.github/workflows/deploy.yml` *(new, Phase 4)* | push→main: Tailscale ephemeral `tag:ci` node → **`ansible-playbook site.yml --tags deploy`** (git pull + `make prod-up`) over **OpenSSH** as the constrained deploy user (D). CI also gains `ansible-lint` + `--syntax-check` (L0) and `terraform validate`/`plan` (already present). |

**`mem_limit` baseline (24 GB, steady ~7–9 GB):** postgres `2g` · qdrant `3g` · redis `768m`
(maxmemory ~640m) · litellm `768m` · otel `512m` · nats `512m` · authentik-server `1g` ·
authentik-worker `1g` · n8n `1g` · traefik `256m` · cloudflared `128m`. Opt-in profiles when enabled:
`safety` (presidio-analyzer `1.5g` + presidio-anonymizer `512m`) · `ingest` (indra `2g`) · `hr` (Odoo `~1g`, reuses shared Postgres — superseded ERPNext on 2026-12-11). All off by default — well within 24 GB even with `safety` on.

## Build runbook (phased)

**Phase 0a — Provision (Terraform)**
`terraform apply` in `terraform/` (state in **R2**): creates the **Contabo VPS 8** (Ubuntu 24.04,
EU/Nuremberg, `prevent_destroy`), the **Tailscale tagged key + ACL** (`tag:prod`, no expiry), and the
**Cloudflare tunnel + Access apps + DNS** (incl. the DNS-01 token). `user_data` = `deploy/cloud-init.yaml`.
`terraform output` feeds the box's MagicDNS host into the Ansible inventory. (If the Contabo product is
out of stock the API create errors — same pool as the console; retry/relocate.)

**Phase 0b — Reach (cloud-init)**
On first boot: sudo user **with a real password** (VNC break-glass), SSH pubkey, `python3`, Tailscale up
with the TF key. That's all — enough for Ansible to connect over the tailnet.

**Phase 0c — Configure (Ansible, from the Mac)**
`ansible-playbook site.yml --tags provision-config`: SSH key-only + sshd hardening; `ufw default deny
incoming` + `allow in on tailscale0` (+ `41641/udp` if `tailscale status` shows a DERP relay, so DBeaver
is direct WireGuard); **one** firewall mechanism = the `firewall_docker` role's **DOCKER-USER
conntrack/public-NIC rules in BOTH `iptables` and `ip6tables`** (A/B), persisted by the `After=docker`
oneshot; Docker + compose + `daemon.json` log rotation; unattended-upgrades reboot **window**.

**Phase 1 — shared-infra as prod**
`git clone` (box uses a **read-only deploy key** — it never writes git). Key flow (#4, edit on the Mac):
`age-keygen` **on the box** → copy only the **public** key to the Mac → **on the Mac** add it to
`.sops.yaml`, encrypt `.env.prod.sops`, commit → **`git pull` on the box** (`sops updatekeys` on rotation).
The `shared_infra` Ansible role runs `make prod-up` (core + Authentik + n8n + cloudflared). The Cloudflare
Tunnel → `<app>.kanmegne.com` → `http://traefik:80`, the **Access apps (every app except Authentik, #8) +
email-OTP backup login**, and DNS are **already created in Phase 0a (Terraform)** — here you just verify
the routes resolve. Turn on the **Access-JWT-validating forward-auth** (C) via the prod Traefik dynamic
config. Confirm `traefik` publishes **no :80** on the host (D).

**Phase 2 — Backups / real 3-2-1**
Nightly `backup-to-r2.sh` (age-to-off-box-key → R2, object-lock **+ lifecycle expiry**). **Weekly pull of
the latest backup to the Mac** (3rd copy). **Monthly restore-drill on the Mac** into a throwaway dev DB
(fix E) — the proof.

**Phase 3 — Observability + internal HTTPS**
`otel/config.prod.yaml` host metrics → Grafana Cloud; create the **80%-disk alert rule**, a
**`used_memory`→maxmemory** Redis alert (#9), and a **LiteLLM ~80%-of-budget spend alert** (per-key).
Then Traefik **DNS-01** (`CF_DNS_API_TOKEN`) + `websecure`
routers → LE certs on `*.int.kanmegne.com` over Tailscale.

**Phase 4 — CI/CD** (optional; start manual)
`build-images.yml` builds the custom images (amd64) → `ghcr.io` on push to `main`. Deploy: manual
`ansible-playbook site.yml --tags deploy` from the Mac (git pull + **`compose pull`** + `make prod-up`);
then `deploy.yml` runs the same playbook via a Tailscale ephemeral `tag:ci` node over **OpenSSH** as the
constrained deploy user (D). Images in ghcr are **amd64 single-arch** (the box is amd64; the Mac builds
arm64 locally) → no buildx. CI gates: `ansible-lint` + `--syntax-check`, `terraform validate`.

**Phase 5 — First real tenant = Retrieva (split frontend/backend)**
Per the hosting-placement rule, Retrieva splits: **frontend → Vercel**, **backend + crew + worker → the
VPS** (3 containers on the box, not 4 — they need the private data layer). `new-project-db.sh retrieva
<strong-pass>` (also makes `retrieva_ro`) → deploy the backend tier from
`retrieva-app/docker-compose.shared.yml` consuming shared PG/Qdrant/LiteLLM/OTel/indra. **Prod-ify it**
(its compose ships dev defaults — override via `.env.prod`, never commit real secrets):
- **Real secrets** replace the hardcoded dev ones: `JWT_ACCESS_SECRET` / `JWT_REFRESH_SECRET` /
  `ENCRYPTION_KEY` (compose has `dev_…`/`0000…abcdef`) → strong values from `.env.prod.sops`.
- **Split URLs + CORS:** backend API published at **`api.retrieva.kanmegne.com`** (Cloudflare Tunnel,
  app-JWT auth — not Access); `NODE_ENV=production`, backend **`ALLOWED_ORIGINS` = the Vercel frontend
  origin** (`https://retrieva.kanmegne.com` served by Vercel). The frontend's **API base is set in
  Vercel's env** (`→ https://api.retrieva.kanmegne.com`), not baked.
- **Telemetry markers:** `deployment.environment=prod`, `LANGFUSE_TRACING_ENVIRONMENT=production`,
  `LANGFUSE_PROMPT_LABEL=production` (the compose comment flags these).
- **OCR:** if Retrieva ingests scans, enable the **`ingest` profile** (indra) in prod.
- **DB:** strong `retrieva` password + the `retrieva_ro` role for DBeaver.
- **`mem_limit` on the three box containers** (backend/crew/worker) per the convention below; the
  **frontend runs on Vercel** (zero VPS RAM).
- **Frontend on Vercel:** connect the repo (git integration) or `vercel/vercel` TF provider; env =
  the API base; DNS `retrieva.kanmegne.com` → Vercel (CNAME), `api.retrieva.kanmegne.com` → tunnel.

## Capacity & scaling (multi-tenant)

**Budget:** shared floor (core + Authentik + n8n) ≈ 7–9 GB; keep ~3–4 GB headroom → **~12–14 GB for
tenant containers**. A tenant = *its own app containers only* (it borrows shared PG DB+role / Qdrant
collection / Redis logical DB / LiteLLM / OTel `service.name`). **Frontends on Vercel count for 0 GB
here** (hosting-placement rule) — so the box mostly holds backends/workers, which are lighter. Rough fit:
~15–20 light, ~8–12 medium backends, or ~4–6 heavy; Retrieva's *box* footprint is now 3 containers
(backend/crew/worker) ≈ 1.5–2 GB with its frontend offloaded to Vercel.

- **`mem_limit` convention (from tenant #1):** every tenant container sets `mem_limit` +
  `mem_reservation`, exactly like the shared services — so packing is deterministic and one runaway app
  can't OOM-kill Postgres. Ballpark per container: web/API `256–512m`, worker `256m`, SSR frontend
  `256m`. Document the tenant's total in its overlay.
- **pgbouncer — the first real ceiling, not RAM.** Postgres default `max_connections=100`; each tenant
  pool grabs 10–20, so **~5–8 active tenants exhausts connections** before RAM does. Add a shared
  **pgbouncer** container (transaction pooling, `~128m`) in front of Postgres once active tenants exceed
  ~6 (or proactively, since Retrieva + a couple of apps already approach it); tenants then point at
  `pgbouncer:6432` instead of `postgres:5432`. Roughly doubles practical tenant count.
- **Qdrant** memory scales with vectors, not tenants — one big-corpus tenant can outweigh ten small apps;
  its `3g mem_limit` + the disk-80% alert are the guards.
- **No load balancer.** Traefik already L7-balances across **replicas** of a service (run N replicas of a
  hot backend — e.g. Retrieva's — and Traefik round-robins + health-checks). An external/edge LB is only
  for **≥2 nodes** and would live at **Cloudflare Load Balancing**, not on the box. **Scaling levers in
  order:** (1) more replicas (Traefik balances) → (2) bigger Contabo tier (VPS 12 = 48 GB, ~€25/mo) → (3)
  a 2nd node + Cloudflare LB **only if true HA is needed** (which also requires replicated Postgres/Qdrant
  — a separate, much larger project; an LB alone gives zero HA on one box).

## DBeaver dual-access (the emphasised requirement)

- **dev** → `localhost:5432`, per-project role, `sslmode=disable` (unchanged).
- **prod** → `<box-magicdns>.ts.net:5432`, the **`<proj>_ro` role** by default, `sslmode=prefer`,
  connection marked **Production** (red, confirm-before-execute). Reachable only because the Mac is on the
  tailnet and `DOCKER-USER` permits 5432 from `tailscale0`; the public v4 **and v6** interfaces are
  firewalled, so 5432 is never internet-reachable.

## Verification

0. **IaC clean (0a/0c):** `terraform plan` shows no drift after apply; a second `ansible-playbook
   --tags provision-config` run reports **0 changed** (idempotent); `terraform output` host matches the
   Ansible inventory.
1. Dev untouched: Mac `make infra-up` up; DBeaver `localhost:5432` connects.
2. Prod up: `make prod-ps` healthy; `docker stats` < ~9 GB.
3. **No public exposure (A/B):** from off-tailnet, **`nmap <v4>` AND `nmap -6 <v6>`** → all published
   ports filtered; `psql -h <public-ip> 5432` times out. From the Mac (on-tailnet) psql connects.
4. **Egress intact (A):** from the box, `docker exec litellm` reaches Azure/Anthropic; cloudflared
   connects; a test R2 upload + OTel export succeed.
5. Enumerate ports **including profile services**: `docker compose --profile '*' -f docker-compose.yml
   -f docker-compose.prod.yml config | grep -A3 ports` matches the firewall coverage (plain `config`
   hides `safety`/`ingest`/`hr` ports).
6. **Reboot survives:** `sudo reboot` → all back untouched; `iptables -S DOCKER-USER` **and**
   `ip6tables -S DOCKER-USER` present.
7. DBeaver prod: connects to `<box-magicdns>:5432`, lists DBs, writes blocked on the `_ro` role.
8. **Access + bypass (C/D):** host publishes **443 but NOT 80** (`ss -tlnp` on the box / `curl
   http://<box>:80` from the Mac → refused); `https://<app>.kanmegne.com` → Access challenge → app;
   **inside the Docker net** `docker run --rm --network <net> curlimages/curl -H 'Host: <app>…'
   http://traefik` → **401/403** (forged JWT rejected by signature/`aud` check).
9. **Backup/restore (E):** backup lands immutably in R2; weekly copy on the Mac; **monthly Mac-side
   restore-drill** restores the PG dump → throwaway dev DB, the Qdrant snapshot → throwaway collection,
   **and the NATS stream → throwaway NATS**, asserting row/point/message counts match.
10. **Lockout drills (#3/#8):** reach the box via **Contabo VNC + local sudo**; log into Access via
    **email-OTP** with Authentik stopped.
11. Internal HTTPS (confirms 443 IS published for admin): `curl --resolve` an `*.int.kanmegne.com` host
    over Tailscale → valid LE cert.
12. Observability: host metrics + app traces in Grafana Cloud/Langfuse; **disk-80%, Redis-memory, and
    LiteLLM ~80%-spend** alerts all fire in a test.

## Out of scope / deferred
Multi-arch CI; Vaultwarden on-box; **Odoo (`hr`), Indra (`ingest`), Presidio (`safety`) all stay
opt-in profiles, off by default** — enable `safety` in prod only when a prod app uses the DLP guardrail;
`evals/` + `examples/` are dev/CI tooling (not prod runtime; `make eval` may run in CI); a deploy UI
(Dokploy/Komodo); **fail2ban dropped** (near-useless with zero public ports + Tailscale);
**pgbouncer deferred until ~6 active tenants** (add it then, see *Capacity & scaling*); **no load
balancer / no HA** on one box — Traefik balances replicas; a 2nd node + Cloudflare LB + replicated
Postgres/Qdrant is a separate future project if true HA is ever needed.
