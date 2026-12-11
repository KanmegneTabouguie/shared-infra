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
- [ ] **3. age-key dance** — `age-keygen` on box → add its PUBLIC key to `.sops.yaml` → create/encrypt
      `.env.prod.sops` (prod secrets + `CLOUDFLARE_TUNNEL_TOKEN` = `terraform output -raw tunnel_token`)
- [ ] **4. `make prod-up`** — build amd64 on box → stack up → cloudflared connects the tunnel → **apps live**
- [ ] **5. Verify** — cloudflared UP, DNS resolve (`auth`/`api.retrieva`/`ssh.int`/`db.int`), `cloudflared
      access ssh/tcp`, `iptables -S DOCKER-USER` (v4+v6), `nmap` from off-box = filtered
- [ ] **6. Backups + observability** — Phase 2 (3-2-1 → R2) · Phase 3 (OTel→Grafana + alerts)

## Run record
_(filled as each step runs)_

- 2026-12-11 — box received (IP 77.216.243.98). Code adapted for Contabo/amd64 (images build-on-box,
  `prod-up` → `--build`). Compose merge validated.
- 2026-12-11 — **step 0 done**: SSH key posed + verified (key-only). Box confirmed amd64 / Ubuntu 24.04.5.
  Root password SOPS-encrypted (`deploy/break-glass.env.sops`, gitignored) + `passroot.md` shredded.
  ⚠️ Password SSH still enabled on the box until step 2 (Ansible hardening) disables it.
- Next: step 1 (bootstrap: deploy user + python3) → step 2 (Ansible hardening/firewall/docker).
