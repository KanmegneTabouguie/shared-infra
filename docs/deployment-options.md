# Deploying to the Box — Manual (SOPS) vs Automated (GitHub Actions)

> **Scope:** the two supported ways to deploy / update a tenant app on the **Contabo box**
> (`deploy@77.216.243.98`), and — the part people get wrong — **why SOPS and GitHub Secrets are
> complementary, not alternatives.** Both are in production today. Companion to
> [Box Operations Runbook](box-operations.md) and [ADR 0006 · SOPS + age](adr/0006-sops-age-secrets-not-vault.md).

> **CI/CD + security is standardised org-wide — the DevOps/DevSecOps Golden Path.** The CI security
> backbone (gitleaks + Trivy), CodeQL, SBOM/cosign, Scorecard, DAST and DORA are **reusable workflows**
> defined once in **[`KanmegneTabouguie/.github`](https://github.com/KanmegneTabouguie/.github)** and
> consumed by thin per-repo callers (this repo's `ci.yml` + `scorecard.yml` already do). Reuse them via:
> **[the standard](https://github.com/KanmegneTabouguie/.github/blob/main/docs/golden-path.md)** ·
> **[reusable-workflow catalog](https://github.com/KanmegneTabouguie/.github/blob/main/docs/reusable-workflows.md)** (copy-paste callers) ·
> **[rollout status](https://github.com/KanmegneTabouguie/.github/blob/main/docs/rollout-status.md)** ·
> **[DORA](https://github.com/KanmegneTabouguie/.github/blob/main/docs/dora.md)**.

---

## TL;DR — the mental model

There are **two distinct kinds of secret**, and they belong in **two different places** regardless
of how you deploy:

| Kind of secret | Example | Belongs in | Consumed by |
|---|---|---|---|
| **App runtime secrets** | `DATABASE_URL`, `ADMIN_API_KEY`, R2 keys, `NEXTAUTH_SECRET` | **SOPS** (`.env.prod.sops` in the app repo → decrypted to `.env` on the box) | the running container, on the box |
| **Deploy / CI credentials** | SSH key to the box, Cloudflare Access service token, registry token | **GitHub Secrets** (tenant repo) | the GitHub Actions runner, at deploy time |

**Automating the deploy does NOT move app secrets into GitHub Secrets.** It adds a pipeline whose
*only* new secrets are the credentials to *reach* the box. The app's secrets stay in SOPS either
way. The two systems layer; they don't compete. (Full rationale: ADR 0006.)

```
                 ┌─────────────────── what each system holds ───────────────────┐
  SOPS (git) ───►│ app runtime secrets (DATABASE_URL, ADMIN_API_KEY, R2, …)      │──► .env on the box
                 └───────────────────────────────────────────────────────────────┘
                 ┌───────────────────────────────────────────────────────────────┐
GitHub Secrets ─►│ deploy creds only (BOX_SSH_PRIVATE_KEY, CF_ACCESS_CLIENT_*)    │──► the CI runner
                 └───────────────────────────────────────────────────────────────┘
```

---

## Option A — Manual deployment (SOPS)

**You are the deploy runner.** Use for: first-ever deploy of an app, a secrets change, a one-off
hotfix, anything where you want eyes on the box.

```bash
# 1. reach the box (no public SSH to ssh.int.* — direct SSH is the reliable path)
ssh -i ~/.ssh/retrieva_deploy deploy@77.216.243.98

# 2. get the app's secrets onto the box (once; never overwrites an existing .env)
cd ~/<app>
make prod-secrets-decrypt          # .env.prod.sops → .env   (needs the box age key)

# 3. deploy
git pull --ff-only
make up                            # docker compose up -d (reads .env)

# 4. a secrets change later:
make prod-secrets-edit             # $EDITOR on the decrypted values, re-encrypts on save
#   or edit .env by hand then:  make prod-secrets-encrypt   (persist the encrypted copy)
make up
```

**What travels how:** the app secrets are the **SOPS-encrypted `.env.prod.sops`** committed in the
app repo; the box decrypts them locally with its **age private key** (never in git). No GitHub, no
network dependency — the box can redeploy even if GitHub is down.

> **SOPS gotchas** (see also box-operations §3):
> - `sops --encrypt <file>` picks age recipients from the **input filename** matching `.sops.yaml`.
>   The plaintext must be named `.env.prod` (prod rule → **both** Mac + box recipients). An arbitrary
>   temp name matches no rule → `no matching creation rules found`. Use the `make` targets.
> - `git pull` on the box won't fast-forward after a local `make prod-secrets-encrypt` (SOPS writes
>   fresh ciphertext each time). The live `.env` is source of truth → `git checkout -- .env.prod.sops`,
>   `git pull --ff-only`, re-encrypt if needed. Confirm with `git log --oneline -1`.

---

## Option B — Automated deployment (GitHub Actions) — **proven, in production**

**GitHub is the deploy runner.** On merge to `main`, after CI builds the image, a tenant-repo
workflow reaches the box over **Cloudflare Access SSH** (the box has **no public SSH** — ADR 0004),
pulls the new image, health-gates it, and **auto-rolls-back** if it never goes healthy.

```
push → main ─► CI (build + push ghcr.io/…/<app>:<sha>, cosign/SBOM)
                   │  workflow_run: completed (success)
                   ▼
            deploy.yml (tenant repo)
              • cloudflared access ssh  (Access service token)
              • ssh deploy@retrieva-deploy.kanmegne.com  (dedicated key)
              • scp the prod compose  →  bash remote-deploy.sh <sha>  ON THE BOX:
                    pull → up -d → poll /api/health (~90s) → ✅  | ❌ rollback to previous tag
```

### What it needs in the tenant repo

**GitHub Secrets (the deploy credentials — NOT app secrets):**

| Secret | What it is |
|---|---|
| `BOX_SSH_PRIVATE_KEY` | private key of the box `deploy` user (one key per tenant in `~deploy/.ssh/authorized_keys`) |
| `CF_ACCESS_CLIENT_ID` | Cloudflare Access service-token Client-Id (read by `cloudflared access ssh` as `TUNNEL_SERVICE_TOKEN_ID`) |
| `CF_ACCESS_CLIENT_SECRET` | Access service-token Client-Secret (`TUNNEL_SERVICE_TOKEN_SECRET`) |

**Optional repo variables:** `BOX_SSH_HOST` (default `retrieva-deploy.kanmegne.com`),
`BOX_SSH_USER` (default `deploy`).

**Two files in the tenant repo** (copy from the reference impls):

- `.github/workflows/deploy.yml` — triggers on `workflow_run` (CI success on `main`) +
  `release: published` + `workflow_dispatch`; installs cloudflared, writes the SSH key, then
  `scp` the compose + pipe `remote-deploy.sh` to the box. Uses `-o IdentitiesOnly=yes -o BatchMode=yes`
  (otherwise the runner offers other identities → `Too many authentication failures`).
- `deploy/remote-deploy.sh` — runs **on the box**: captures the current image (rollback target),
  `pull` → `up -d`, polls `/api/health` for `{"status":"ok"}` ~90s, and on failure rolls back to the
  previous tag. **Always exits non-zero if the intended deploy failed** — even after a successful
  rollback — so a bad deploy can never report green.

### The critical edge detail

- **SSH host = `retrieva-deploy.kanmegne.com`** — a **single-level** host so Cloudflare Universal
  SSL (`*.kanmegne.com`) covers the edge TLS. **Never use `ssh.int.*`** (2-level → no edge cert →
  `tls: handshake failure`). The tunnel ingress, the `ci_deploy_ssh` Access app, and the service-token
  `allow` policy are in `terraform/cloudflare-tunnel.tf` (one app, reusable by all tenants).

### Where do the app secrets come from here?

**Still SOPS.** The automated deploy updates the **image tag only** — it runs `up -d` against the
`.env.prod` that **already lives on the box** (put there once via Option A). GitHub Secrets never
carry `DATABASE_URL`/`ADMIN_API_KEY`/etc. **A secrets change is still a SOPS edit** (`make
prod-secrets-edit` on the box, or edit + `make prod-secrets-encrypt`) — the pipeline rolls code, not
secrets.

### Reference implementations

- `retrieva-backend/.github/workflows/deploy.yml` (the original proven pipeline)
- `ktayl-iam/.github/workflows/deploy.yml` + `ktayl-iam/deploy/remote-deploy.sh`
- `shared-infra` itself deploys via `ansible-playbook site.yml --tags deploy` (same Access SSH route)
- **Frontends** don't use this path — they deploy to **Vercel** (0 RAM on the box)

---

## Which to use

| Situation | Use |
|---|---|
| First deploy of an app (secrets not yet on the box) | **A** (manual) — it seeds `.env.prod` |
| Routine code change merged to `main` | **B** (automated) — build → deploy → health-gate → rollback |
| A secrets change (rotate a key, add a var) | **A** (SOPS edit) — then B redeploys the code normally |
| Hotfix you want to watch live | **A**, or **B** via `workflow_dispatch` |
| An app with no CI image yet / investigating an incident | **A** |

They are **not mutually exclusive**: Option A seeds and maintains the SOPS `.env` on the box;
Option B automates rolling the *image* forward on top of it. The steady state is **B for code, A for
secrets.**

---

## Why not put all app secrets in GitHub Secrets and skip SOPS? (the common question)

Because it trades away the properties that make the box deployable and portable, to solve a problem
SOPS already solves:

- **The app's consumer is the box, not CI.** A GitHub Secret only exists inside a runner; it can't
  be read by a container on a hand-operated box without a pipeline to ferry it across.
- **Portability** — SOPS travels with the repo to any substrate (another box, a cluster). GitHub
  Secrets are locked to GitHub Actions; deploy from a laptop and they're gone.
- **No GitHub runtime dependency** — the box redeploys/reboots/recovers with zero calls to GitHub
  (relevant given the account-suspension risk documented in the CI rules).
- **Readable + reviewable** — `make prod-secrets-edit` shows live values; `git diff` shows *what*
  changed (keys/comments stay clear). GitHub Secrets are write-only, no diff, no history.
- **One source of truth** — 43 secrets in a versioned encrypted file beats 43 write-only entries in
  a web UI.

So the split is deliberate: **app runtime secrets → SOPS; the single SSH/Access credential the
pipeline needs → GitHub Secrets.** See [ADR 0006](adr/0006-sops-age-secrets-not-vault.md).
