# ADR 0004 — Cloudflare-only connectivity (dropped Tailscale)

**Status:** Accepted · **Date:** 2026-12-10 · **Owner:** @KanmegneTabouguie

## Context

The box needs two kinds of connectivity: **public app ingress** (browser → apps) and a **private admin
plane** (SSH, DBeaver → Postgres, dashboards) — both with **0 inbound public ports**. The earlier design
used **two** providers: Cloudflare Tunnel for public ingress + **Tailscale** (WireGuard mesh) for the
admin plane (SSH over the tailnet, DBeaver → `box.ts.net:5432`, admin dashboards on Traefik `:443` with
DNS-01 LE certs).

Cloudflare can do **both**: `cloudflared` already dials out for public ingress, and the same tunnel can
serve **Access-gated private routes** (`cloudflared access ssh` / `cloudflared access tcp`).

## Decision

**Use Cloudflare for everything; remove Tailscale** (provider, tagged auth key, ACL). One tunnel on the
box serves:

| Route | Hostname | Target | Gate |
|---|---|---|---|
| public apps | `auth.*` / `api.*` | `http://traefik:80` | edge Access (except Authentik) |
| admin SSH | `ssh.int.*` | host sshd (via `host.docker.internal`) | Access (SSO) |
| admin Postgres (DBeaver) | `db.int.*` | `tcp://postgres:5432` | Access (SSO) |

Admin from the Mac = `cloudflared access ssh/tcp` (SSO login, then a local proxy). TLS terminates at the
Cloudflare edge, so there is **no internal LE/DNS-01** and **no `*.int` certs** to manage.

## Consequences

- **Positive:** one connectivity provider (less to run/learn/break), SSO on every admin path, no VPN
  client, no internal TLS/cert machinery, Zero-Trust is a strong enterprise-relevant skill.
- **Negative / trade-offs:**
  - **DBeaver** needs a `cloudflared access tcp` local proxy (vs Tailscale's always-on direct
    connection) + periodic Access re-auth (session ~24h).
  - Admin traffic takes **+1 hop** through the Cloudflare edge (fine for SSH/psql).
  - Admin now depends solely on Cloudflare — **break-glass = the OCI serial console + local sudo**.
  - **Bootstrap:** the first Ansible reach is a *temporary* public SSH limited to `admin_ssh_cidr`
    (your IP), closed again once the tunnel is up. The host firewall must also allow the **Docker bridge
    → host `:22`** so the cloudflared container can serve the `ssh.int` route.

## Alternatives rejected

- **Keep Tailscale** (the original plan) — two providers, a tagged key injected via cloud-init, an ACL to
  manage; nicer DBeaver UX but more moving parts for a single-admin box.
- **Vercel + Render + Neon free tiers** instead of a box — fragments the mutualised shared-infra, and free
  Render sleeps (cold-start kills a live demo). Vercel (frontends) + Neon (future DB offload) are kept as
  *components*, not the admin plane. See [ADR 0001](0001-two-substrates.md).
