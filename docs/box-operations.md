# Box Operations Runbook

> **Who this is for:** you, with no AI agent. Follow it top-to-bottom to **deploy a new
> service**, **update an existing one**, **add SSO**, or **fix** something on the production
> box. Every command here is real and was used to deploy Langfuse.

---

## 0. The mental model (read once)

The platform is **three layers, one tool each, run in different places**. Keep them separate.

| Layer | Tool | Runs where | Owns |
|---|---|---|---|
| **Provision** | Terraform | **your Mac** | the box instance + Cloudflare tunnel/DNS/Access + state |
| **Configure** | Ansible / cloud-init | → the box | OS hardening, Docker |
| **Run** | Docker Compose | **on the box** | the containers (shared-infra + each tenant app) |

!!! warning "Terraform runs from the Mac, never on the box"
    Terraform **creates** the box and the Cloudflare edge from outside, using a powerful
    Cloudflare API token that is deliberately kept **off the box** (least privilege). The box
    only runs containers. So: *edge changes (DNS/tunnel/Access) = `terraform apply` on the Mac;
    everything else = commands on the box.*

**The box is a tenant platform.** `shared-infra` provides shared capabilities (Postgres, Redis,
LiteLLM, Traefik reverse-proxy, Authentik SSO, the Cloudflare tunnel). Each **app** (Langfuse,
Retrieva, …) lives in its **own repo**, runs its **own containers**, and just *registers* at the
box's shared edge. Adding an app never means editing the shared stack's core.

---

## 1. Connect to the box

```bash
# Direct SSH (the reliable path). Box = Contabo, user `deploy`.
ssh -i ~/.ssh/retrieva_deploy deploy@77.216.243.98
```

!!! note "Why not `cloudflared access ssh`?"
    The admin host `ssh.int.kanmegne.com` is a **2-level** subdomain → Cloudflare Universal SSL
    (`*.kanmegne.com`) doesn't cover it → `tls: handshake failure`. The single-level
    `retrieva-deploy.kanmegne.com` works but is gated by a **service token** (CI only). For
    hands-on admin, **direct SSH with the `retrieva_deploy` key is the path.** (If public SSH is
    ever closed by the firewall, re-open it to your IP: set `admin_ssh_cidr="<you>/32"` in
    `terraform/terraform.tfvars` and `terraform apply` from the Mac.)

Repos on the box live under `~` as `deploy`: `~/shared-infra` (the shared stack) and one dir per
app (e.g. `~/langfuse-selfhost`).

---

## 2. Everyday operations (on the box)

```bash
cd ~/shared-infra            # or ~/<app>

# what's running + health
docker ps --format '{{.Names}}\t{{.Status}}'
docker compose -f docker-compose.yml -f docker-compose.prod.yml ps   # shared-infra (prod overlay)

# logs (follow)
docker logs -f --tail 100 <container>          # e.g. shared-litellm, langfuse-web

# restart ONE service (no data loss)
docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d --force-recreate <svc>

# health of one container
docker inspect --format '{{.State.Health.Status}}' <container>

# resources
docker stats --no-stream ; free -h ; df -h /
```

For an **app** (its own repo, one compose file), drop the `-f docker-compose.prod.yml`:
```bash
cd ~/langfuse-selfhost && docker compose -f docker-compose.yml ps
```

---

## 3. Secrets (SOPS + age)

Secrets are **encrypted at rest** in `.env.prod.sops` (committed) and decrypted to `.env`
(gitignored) only on the box. The box holds its age key at `~/.config/sops/age/keys.txt`.

```bash
cd ~/shared-infra            # or ~/<app>

# edit prod secrets in place (opens $EDITOR, re-encrypts on save)
make prod-secrets-edit

# or decrypt to .env (never overwrites an existing .env)
make prod-secrets-decrypt

# after editing .env by hand, persist the encrypted copy:
make prod-secrets-encrypt    # writes .env.prod.sops → git add + commit it
```

!!! tip "The Mac can read prod secrets too"
    `.env.prod.sops` is encrypted to **both** the box key and your Mac key, so you can
    `make prod-secrets-edit` on the Mac as well. That's how emergency values are recovered
    without logging into the box.

---

## 4. Deploy a NEW service (worked example: Langfuse)

A new app = **its own repo + containers**, registered at the box edge. Six steps.

### 4.1 Get the app repo on the box
```bash
cd ~ && git clone https://github.com/KanmegneTabouguie/<app>.git
cd ~/<app>
```

### 4.2 Database on the shared Postgres (if it needs one)
```bash
~/shared-infra/scripts/new-project-db.sh <app> "$(openssl rand -base64 24 | tr -d '/+=')"
# → creates DB + role `<app>` (+ `<app>_ro`). Note the password for the app's DATABASE_URL.
```

### 4.3 Object storage bucket on R2 (if it needs one)
```bash
cd ~/shared-infra && set -a; . .env; set +a       # load R2_* creds
docker run --rm \
  -e RCLONE_CONFIG_R2_TYPE=s3 -e RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
  -e RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
  -e RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
  -e RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" \
  rclone/rclone:1.68 mkdir R2:<bucket>
```

### 4.4 Fill the app's secrets + start it
```bash
cd ~/<app>
cp .env.example .env
# generate app secrets, e.g.: openssl rand -base64 32 / openssl rand -hex 32
# set DATABASE_URL=postgresql://<app>:<pw>@postgres:5432/<app>, R2 creds, etc.
nano .env
make prod-secrets-encrypt       # persist .env.prod.sops (if the app repo uses SOPS)
make up                         # starts containers on the shared-infra-net
docker compose -f docker-compose.yml ps     # wait for healthy
```

The app's containers join the external `shared-infra-net`, so they reach `postgres`, `redis`,
`litellm`, and are reachable by Traefik — **all by service name**.

### 4.5 Register at the box edge (make it reachable at `<app>.kanmegne.com`)

**(a) Traefik route** — drop a route file into the shared stack (Traefik's file provider loads it
live, no restart):
```bash
# a human-dashboard app → Access-gated (middlewares: https-proto + access-jwt)
# a pure SPA↔API → app-JWT only (drop access-jwt). Copy an existing file as a template:
cp ~/shared-infra/traefik/dynamic.prod/langfuse.yml ~/shared-infra/traefik/dynamic.prod/<app>.yml
nano ~/shared-infra/traefik/dynamic.prod/<app>.yml   # set Host(...) + service url http://<container>:<port>
```

**(b) Cloudflare tunnel + DNS + Access** — this is **Terraform, on the Mac**. Edit
`terraform/cloudflare-tunnel.tf`:

- add an `ingress_rule { hostname = "<app>.${var.email_domain}" ; service = "http://traefik:80" }`
  **before** the catch-all 404,
- add `<app> = "<app>"` to the `local.tunnel_hostnames` map,
- (for an Access-gated app) add a `cloudflare_zero_trust_access_application` + `_policy` + an
  `output "<app>_app_aud"` — copy the `langfuse` block as a template.

Then from the **Mac**:
```bash
cd shared-infra/terraform
terraform plan -out=/tmp/p.tfplan           # REVIEW: should be only your app's resources
terraform apply /tmp/p.tfplan
terraform output -raw <app>_app_aud         # the Access app AUD (for the next step)
```

!!! warning "Review the plan — apply only your resources"
    If `plan` wants to change something unrelated (pre-existing drift), scope the apply:
    `terraform apply -target='cloudflare_record.tunnel["<app>"]' -target=... ` — never blindly
    apply a plan that touches resources you didn't mean to.

**(c) Let the access-verifier accept the new Access app** — on the box, append the AUD to
`ACCESS_AUD_TAGS` and recreate the verifier:
```bash
cd ~/shared-infra && make prod-secrets-edit     # append ,<AUD> to ACCESS_AUD_TAGS
docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d --force-recreate access-verifier
```

The Cloudflare tunnel config is **remote-managed** (token), so the new ingress is live at the edge
within seconds — **no `cloudflared` restart needed**. (If you ever change the local tunnel *file*
model, then `docker ... restart cloudflared`.)

### 4.6 Verify
```bash
# from anywhere:
curl -sI https://<app>.kanmegne.com | head -1
#   HTTP/2 302  + a location → …cloudflareaccess.com/…  == the Access gate is live (good)
```

---

## 5. Update an existing service

> This section is the **manual** path. Most apps also auto-deploy on merge to `main` via a
> tenant-repo GitHub Action (build → Cloudflare-Access SSH → pull → health-gate → auto-rollback).
> The two paths and when to use each are in **[Deploy to the Box — manual vs CI](deployment-options.md)**.

**App that ships container images (CI builds `:<sha>`):** bump the tag + recreate.
```bash
cd ~/<app>
# set the new image tag in .env or the tags file, then:
docker compose -f docker-compose.yml pull
docker compose -f docker-compose.yml up -d
```

**App deployed from a repo you edit (compose/config change):**
```bash
cd ~/<app> && git pull --ff-only origin main
docker compose -f docker-compose.yml up -d        # recreates only what changed
```

**A shared-infra config change** (new Traefik route, quota, etc.): `git -C ~/shared-infra pull`,
then `docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d <svc>` for the
affected service (Traefik file-routes load automatically).

!!! tip "Always let the repo be the source of truth"
    Make the change in the repo (Mac) → commit/push → `git pull` on the box → `up -d`. Avoid
    hand-editing files on the box except `.env` (which is machine-local by design).

---

## 6. Add Authentik SSO to an app

If an app speaks **OIDC**, put it behind Authentik so you log in with one identity. Two parts:
create the provider in Authentik, then point the app at it.

### 6.1 Create the OIDC provider + application (reusable tool)
```bash
# ON THE BOX — generic, idempotent; prints CLIENT_ID / CLIENT_SECRET / ISSUER:
~/shared-infra/scripts/authentik-add-oidc-app.sh <slug> "<Display Name>" <redirect-uri>

# Langfuse example (its OIDC callback is /api/auth/callback/custom):
~/shared-infra/scripts/authentik-add-oidc-app.sh langfuse "Langfuse" \
  https://langfuse.kanmegne.com/api/auth/callback/custom
```
It drives Authentik through `ak shell` (the Django ORM — the API-token path is dead on this
instance) and mirrors the existing `odoo`/`ktayl-iam` providers. **Copy the three printed values
somewhere safe — the secret is shown once in your terminal; don't paste it into chat/logs.**

!!! note "Authorize who can use it"
    New Authentik applications may need a **group → application** binding before a user can log in
    (authorization is manual in Authentik). Do it in the Authentik admin UI
    (`https://auth.kanmegne.com`) → Applications → your app → bind your user's group, if the login
    is refused.

### 6.2 Point the app at Authentik
Each app has its own SSO env. For **Langfuse** (OIDC "custom" provider), set in `~/langfuse-selfhost/.env`:
```
AUTH_CUSTOM_CLIENT_ID=<CLIENT_ID>
AUTH_CUSTOM_CLIENT_SECRET=<CLIENT_SECRET>
AUTH_CUSTOM_ISSUER=https://auth.kanmegne.com/application/o/langfuse/
AUTH_CUSTOM_NAME=Authentik
```
then:
```bash
cd ~/langfuse-selfhost
make prod-secrets-encrypt                      # persist
docker compose -f docker-compose.yml up -d langfuse-web
# verify: the Langfuse login page now shows a "Sign in with Authentik" button.
```
(First SSO login auto-provisions your Langfuse user. Afterwards set `AUTH_DISABLE_SIGNUP=true` to
close public email/password signup.)

!!! warning "A fresh SSO user has NO organization"
    An auto-provisioned SSO user lands on *"Create an organization"* — it is **not** a member of the
    `LANGFUSE_INIT` org (`platform`, which holds the `shared-infra` project where the LiteLLM gateway
    logs traces). Either create your own org in the UI, **or** grant membership to the platform org so
    you see the gateway traces:
    ```bash
    # on the box — find your user id, then add the membership (role OWNER)
    docker exec -i shared-postgres psql -U postgres -d langfuse -c \
      "select id,email from users;"
    docker exec -i shared-postgres psql -U postgres -d langfuse -c \
      "INSERT INTO organization_memberships (id,org_id,user_id,role,created_at,updated_at)
       VALUES (gen_random_uuid()::text,'platform','<USER_ID>','OWNER',now(),now());"
    ```
    Refresh Langfuse → the **Platform** org and **shared-infra** project appear.

!!! info "Two gates, one identity"
    An Access-gated app sits behind **Cloudflare Access** (edge) **and** its own **Authentik SSO**
    (app). If Cloudflare Access also uses Authentik as its IdP, you enter your Authentik password
    once and both are satisfied — defense-in-depth with a single identity.

---

## 7. Backups & restore

The box backs the shared Postgres to R2 nightly (`deploy/backup-to-r2.sh`, `rclone/rclone`
container). Each app owns its extra stores. For Langfuse's ClickHouse + its Postgres DB, see the
app repo's `docs/backups.md`. Run a **restore drill** at least once so you trust it.

---

## 8. Troubleshooting (seen in the wild)

| Symptom | Cause | Fix |
|---|---|---|
| deploy fails on `docker compose pull`: `failed to copy: read tcp [IPv6]…:443: read: connection reset by peer` | ghcr returns an AAAA → docker pulls over **IPv6**, which the box's upstream resets (despite `net.ipv6.conf.all.disable_ipv6=1`, a v6 default route lingers) | **prefer IPv4** in `/etc/gai.conf`: `precedence ::ffff:0:0/96  100` (applied 2026-12-31). Verify: `getent ahosts github.com` lists an IPv4 first. Transient meanwhile → re-run the deploy. |
| `tls: handshake failure` on `cloudflared access ssh ssh.int.*` | 2-level host, Universal SSL gap | use **direct SSH** (`-i ~/.ssh/retrieva_deploy deploy@77.216.243.98`) |
| container `unhealthy` but app works over the network | healthcheck probes `localhost` while the app binds the **container IP** | probe `$(hostname -i)` in the healthcheck |
| Node app crashes `JavaScript heap out of memory` on boot | Node's default old-space heap ignores the cgroup limit | set `NODE_OPTIONS=--max-old-space-size=…` + raise `mem_limit` |
| redis `unhealthy` / `NOAUTH` | healthcheck has no password in-container | pass `REDIS_AUTH` into the container env + `redis-cli -a` |
| `<app>.kanmegne.com` → 403 | the Access app's **AUD** isn't in `ACCESS_AUD_TAGS` | append it + recreate `access-verifier` |
| `<app>.kanmegne.com` → 404 / won't resolve | tunnel/DNS not applied, or no Traefik route | `terraform apply` (Mac) + add `traefik/dynamic.prod/<app>.yml` |
| trace/data not appearing | a worker/queue is down, or S3 (R2) creds/bucket wrong | check the worker logs; R2 needs `FORCE_PATH_STYLE=true` + an existing bucket |
| `git pull` on the box does nothing / won't fast-forward | the app re-encrypted `.env.prod.sops` (SOPS writes **fresh ciphertext each time**) → the tracked/untracked blob blocks the ff-merge | the **live `.env` is the source of truth**, so discard the blob: `git checkout -- .env.prod.sops` (or `rm` if untracked) → `git pull --ff-only` → re-run `make prod-secrets-encrypt` after. **Always confirm** with `git log --oneline -1` — `git pull … && echo ok` under `set -e` can *mask* a failed pull |
| a just-recreated web app times out for ~30–60s (e.g. `/api/...` → HTTP 000) then works | the container is still **warming** (migrations/init scripts) after `up -d`, even once `docker inspect` health flips | wait for `health=healthy` **and** retry the request once or twice before concluding it's broken (don't change config on the first timeout) |
| SSO: provider button missing though `.env` has `AUTH_CUSTOM_*` | the **compose** doesn't reference the vars (repo not pulled), so they never reach the container | `docker exec <web> env | grep AUTH_CUSTOM` — if empty, `git pull` the app repo so compose has the wiring, then `up -d <web>` |
| SSO login → `invalid_request` / *"The request is otherwise malformed"* on the IdP | the Authentik provider's **`grant_types` is empty** (2026.x field) → `Invalid grant_type for provider` in the authentik-server log | set it: `ak shell` → `p.grant_types=["authorization_code","refresh_token"]; p.save()`. The `authentik-add-oidc-app.sh` tool now sets this automatically |

---

## Quick reference

```bash
# connect
ssh -i ~/.ssh/retrieva_deploy deploy@77.216.243.98
# box IP 77.216.243.98 · user deploy · Contabo VPS 8 (24 GB, amd64)

# shared stack (prod overlay)
cd ~/shared-infra
docker compose -f docker-compose.yml -f docker-compose.prod.yml ps|logs|up -d <svc>
make prod-secrets-edit

# an app
cd ~/<app> && docker compose -f docker-compose.yml ps|logs|up -d <svc>

# edge change (DNS/tunnel/Access) — ON THE MAC
cd shared-infra/terraform && terraform plan -out=/tmp/p && terraform apply /tmp/p

# add a DB / an Authentik OIDC app
~/shared-infra/scripts/new-project-db.sh <name> "<pw>"
~/shared-infra/scripts/authentik-add-oidc-app.sh <slug> "<Name>" <redirect-uri>
```
