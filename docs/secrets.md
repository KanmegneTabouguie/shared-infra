# Secrets & Vaultwarden

shared-infra keeps **all** secrets in a single gitignored **`.env`** at the repo root — Docker Compose
reads it and injects values at `docker compose up`. There's no runtime secret manager: for a single-user
local dev box that's the right amount of tooling (it's the 12-factor standard). What this page adds is
**encryption at rest** so those real cloud keys never sit in plaintext on disk or leak via a backup.

## Two injection mechanisms (both from `.env`)

1. **`env_file: [.env]`** — the whole file is injected as env vars. Used by services talking to cloud
   backends: `litellm` (Azure/Anthropic/Langfuse), `otel-collector` (Grafana), `cloudflared`.
2. **`${VAR}` interpolation** — Compose substitutes specific vars into the YAML. Used by the infra
   services: `postgres`, `authentik`, `n8n`, etc. Note the `:-default` fallbacks
   (`${POSTGRES_SUPER_PASSWORD:-postgres}`) — infra services use **dev defaults** so the stack boots even
   with a half-filled `.env`; only the real external credentials must be filled in.

## Encryption at rest — SOPS + age

The real risk on a local box isn't the dev defaults — it's the handful of **live cloud API keys** sitting
in cleartext. [SOPS](https://github.com/getsops/sops) + [age](https://github.com/FiloSottile/age) encrypt
them at rest so the encrypted file is safe to commit and safe in backups.

```
.env.example  (committed, template)
.env          (gitignored, real values — what Compose reads)
.env.sops     (committed, ENCRYPTED — only values encrypted; keys + comments stay diff-visible)
```

- The **private age identity** lives at `~/.config/sops/age/keys.txt` — **never** committed.
- The **public recipient** is in `.sops.yaml` (safe to commit).
- Only **values** are encrypted, so a rotation shows up as a clean per-line diff.

### Workflow

```bash
make secrets-edit      # decrypt → $EDITOR → re-encrypt on save (never writes plaintext to disk)
make secrets-encrypt   # .env → .env.sops   (run after editing .env directly)
make secrets-decrypt   # .env.sops → .env   (auto-run by `make infra-up` if .env is absent)
```

!!! warning "Back up the age key"
    `~/.config/sops/age/keys.txt` is the **only** thing that can decrypt `.env.sops`. Lose it and the
    encrypted file is unrecoverable. Keep at least one copy **off this machine**.

## Vaultwarden — the local secret vault & break-glass store

Vaultwarden runs **in the stack** as the local, cluster-down equivalent of a hosted password manager, and
as the break-glass home for the SOPS age key. It is deliberately built to avoid a circular dependency:

!!! danger "The circular trap it's designed around"
    If the store that holds the age key can only boot **after** the age key is present, a lost key means
    you can't start the store that holds the key. Dead end.

    ```
    need age key → to decrypt .env → to boot the store → to read the age key   ❌ circular
    ```

So this Vaultwarden is:

- **SQLite-backed** (own Docker volume) — boots even if Postgres is down.
- **Fully default-configured** via compose `${VAR:-default}` — boots with **no `.env` at all**, so it
  never depends on the secret it protects.
- Protected by **your master password** (in your head, never on disk).

### Non-circular recovery path

```
lose ~/.config/sops/age/keys.txt
  → docker compose up -d vaultwarden      (boots with no .env, no Postgres)
  → log in with your master password
  → open "shared-infra SOPS age key"  → restore keys.txt (chmod 600)
  → make infra-up  → .env.sops decrypts → full stack boots          ✅
```

### Access & operations

- Web vault: `http://vault-pw.localhost` or `http://localhost:8200`.
- Signups are **locked** by default (`SIGNUPS_ALLOWED=false`); set `VAULTWARDEN_SIGNUPS_ALLOWED=true` in
  `.env` only to re-register after a volume loss.
- Store the age key with the idempotent helper (prompts for the master password, which never touches
  disk/argv/history):

```bash
bash scripts/vw-backup-agekey.sh <your-vaultwarden-email>
```

!!! note "One machine ≠ disaster recovery"
    A local Vaultwarden on the same Mac protects against an accidental key deletion or a Docker reset —
    **not** a dead disk. For true DR, keep one copy of the 189-byte key off this machine (printed, or an
    encrypted iCloud Keychain note).
