# ADR 0006 — SOPS + age for secrets-at-rest (not a runtime secret manager)

**Status:** Accepted · **Date:** 2026-12-18 · **Owner:** @KanmegneTabouguie

## Context

shared-infra is a **single-box, GitOps-driven** stack (one Contabo VPS, Docker Compose, one admin). Its
secrets are a handful of **static** credentials: live cloud API keys (Grafana, Anthropic/Azure via
LiteLLM, Cloudflare), infra passwords (Postgres, Authentik, n8n), and per-tenant onboarding keys
(ktayl-iam's HMAC signing key, service key, Odoo API key). Compose reads them from a single gitignored
`.env` at `docker compose up` (the 12-factor standard). The real risk on such a box is those keys sitting
in **cleartext on disk / in a backup**, not fine-grained runtime access control.

The question is how to protect them. Two categories of tool solve this differently:

- **Secrets-as-files** — a *binary* (SOPS + age/KMS/PGP) that encrypts the values **at rest inside Git**;
  anyone with the key decrypts locally. Zero infrastructure.
- **Secrets-management-as-a-service** — a *running service* (HashiCorp Vault, Azure/GCP Key Vault) that
  stores secrets behind an authenticated API with policies, audit logs, dynamic secrets, leases and
  revocation. A server to deploy, secure, back up and unseal.

The wider ktayl platform (the k3s cluster) **does** run HashiCorp Vault (ESO → pods). The choice here is
whether to replicate that on the isolated box, or use the file-based approach.

## Decision

**Use SOPS + age for secrets-at-rest on shared-infra; do not run a runtime secret manager.**

- `.env` (gitignored) = what Compose reads · `.env.example` (committed template) · `.env.sops` /
  `.env.prod.sops` (committed, **values-only encrypted** so rotations show a clean per-line diff).
- The **prod** file `.env.prod.sops` is encrypted to **two age recipients** — the Mac (operator) **and**
  the box — so both can decrypt independently; the private identities live at
  `~/.config/sops/age/keys.txt` and are never committed.
- `make secrets-*` / `prod-secrets-decrypt` wrap the flow; `prod-secrets-decrypt` **never overwrites an
  existing `.env`** (shred first to rotate), so re-running it is safe.
- The **age key itself** is break-glass'd in the in-stack **Vaultwarden** (SQLite-backed, boots with no
  `.env`, no Postgres) — deliberately non-circular: a lost key is recoverable without needing the key to
  boot the store that holds it. See [secrets.md](../secrets.md).

The committed `*.sops` file is the **source of truth**: any secret that exists only in the box's live
`.env` must be folded back into it, or a `prod-secrets-decrypt` would lose it (this is exactly what
prompted persisting ktayl-iam's onboarding secrets back into `.env.prod.sops`).

## Consequences

- **Positive:** zero extra infrastructure (no server to deploy / secure / back up / unseal) on a box
  whose whole point is to be small; secrets are **versioned with the code** and safe to commit + safe in
  backups; two-recipient encryption gives Mac + box independent decrypt with no shared network dependency;
  fully **sovereign** (age = local key, no cloud KMS dependency); the model is GitOps-native.
- **Negative / trade-offs:**
  - **Coarse grain** — whoever can decrypt the file sees **every** secret in it (no per-secret policy).
  - **No audit trail** of who read which secret when, and **no granular/instant revocation** — rotating
    means re-encrypting + committing, and a compromised age key means rotating everything.
  - **No dynamic secrets / TTL / leases** (acceptable: the box's secrets are static).
  - **Operational footguns** proven in practice: without `SOPS_AGE_KEY_FILE` set, SOPS can silently
    decrypt to **0 lines** (lost-key = empty output), which can clobber the encrypted file if piped back
    blindly — mitigated by always backing up before re-encrypting and verifying the key/recipient count on
    round-trip.

## Alternatives rejected

- **HashiCorp Vault on the box** — what the k3s cluster uses, but a server + unseal + backup + HA story is
  overkill for one VPS with static secrets and one admin; it also adds a cold-start dependency the box
  doesn't need. Deferred until there's a real need for dynamic secrets / audit / multi-user policies
  (need-first, per [ADR 0001](0001-two-substrates.md)).
- **Cloud Key Vault (Azure / GCP / AWS KMS) as the store** — reintroduces a cloud dependency the box
  deliberately avoids. Note SOPS can *delegate its master key* to a KMS (so it is not strictly
  "SOPS **or** Key Vault" — one can have "SOPS **encrypted by** KMS"); we keep **age** (local key) to stay
  sovereign and offline-recoverable.
- **Plain gitignored `.env` only** — no encryption at rest; the live keys would sit in cleartext on disk
  and leak via any backup. Rejected — encryption at rest is the entire point.
