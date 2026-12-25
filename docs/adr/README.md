# Architecture Decision Records

Short, dated records of the *why* behind load-bearing choices — the context, the decision, and the
consequences — so a reader (or an interviewer) six months later sees intent, not guesswork. Format is
lightweight [MADR](https://adr.github.io/madr/)-style.

| ADR | Decision | Status |
|---|---|---|
| [0001](0001-two-substrates.md) | Three substrates, one logical platform — Oracle *persist* vs AKS *ephemeral* vs on-prem k3s | Accepted 2026-12-08 |
| [0002](0002-db-on-box-pgvector-neon-deferred.md) | Postgres + pgvector on the box; Qdrant dropped; Neon offload deferred | Accepted 2026-12-08 |
| [0003](0003-ingress-firewall-forwardauth.md) | Public-ingress posture via DOCKER-USER firewall + Access-JWT forwardAuth (not host-port removal) | Accepted 2026-12-08 |
| [0004](0004-cloudflare-only-connectivity.md) | Cloudflare-only connectivity — dropped Tailscale; admin SSH + Postgres via the tunnel + Access | Accepted 2026-12-10 |
| [0005](0005-langfuse-project-per-product.md) | One Langfuse project per product; log each LLM call once (gateway = generations, app = spans) | Accepted 2026-12-12 |
| [0006](0006-sops-age-secrets-not-vault.md) | SOPS + age for secrets-at-rest (GitOps, zero infra); no runtime secret manager on the box | Accepted 2026-12-18 |
| [0007](0007-secondary-r2-cost-capped.md) | Secondary Cloudflare R2 account → 2×10 GB free (20 GB), cost-capped by keeping no payment method | Accepted 2026-12-25 |

> Operational design decisions #1–#11 + implementation fixes A–E are recorded inline in
> [`deploy/PLAN.md`](https://github.com/KanmegneTabouguie/shared-infra/blob/main/deploy/PLAN.md) (the
> execution plan); these ADRs capture the *cross-cutting* ones worth surfacing on their own.
