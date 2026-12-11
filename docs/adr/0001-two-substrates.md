# ADR 0001 — Three substrates, one logical platform

**Status:** Accepted · **Date:** 2026-12-08 · **Owner:** @KanmegneTabouguie

## Context

Several goals pull in different directions and no single hosting substrate satisfies all of them:

- **Always-on products** — a real product (Retrieva, currently pre-launch) needs a live URL that never
  self-destructs.
- **Real production-infra experience** — a hardened public Linux host: firewall, private overlay,
  identity-aware ingress, backups, CI-driven deploys.
- **Cloud-native / managed-Kubernetes skills + FinOps** — AKS, Argo CD, Gateway API, Workload Identity,
  and the discipline of not paying for idle cloud.
- **Cost** — stay near €0.

An hourly-billed managed cluster (AKS) is wrong for an always-on product (idle still bills, so the
discipline there is *destroy nightly*). A single flat-rate box is wrong for demonstrating multi-node HA
and managed-k8s skills. Forcing everything onto one substrate would compromise at least one goal.

## Decision

Run **three substrates**, each for what it is best at, over the **same logical capabilities**
(Postgres, Redis, an LLM gateway, SSO, observability):

| Substrate | Repo | Lifecycle | Role |
|---|---|---|---|
| **On-prem k3s** (6-node ThinkPad `minicloud`) | `cloudplateform` | persistent, multi-node | the *real* enterprise IS (ktayl-solution); bare-metal + multi-node skills |
| **Oracle Cloud Always-Free A1** (this repo) | `shared-infra` | **persist** (always-on, €0) | always-on cloud prod for products + the shared AI platform |
| **Azure AKS ephemeral lab** | `azure-cloud-platform` | **destroy** (recreate per session, ≤30 €/mo) | managed-k8s + GitOps + FinOps skills; the choreographed demo |

**The load-bearing axis is persist-vs-destroy, and it's set by the billing model:**
flat-rate (Oracle, on-prem) → **persistence is the point**; hourly-billed (AKS) → **destroy to €0**.
Opposite philosophies, each correct for its substrate — not an inconsistency.

## Consequences

- **Positive:** a defensible "right tool per job" story; shared *logical* capabilities with
  substrate-appropriate *implementations* (e.g. SSO = Authentik here, Entra ID on AKS); the interview can
  show a live always-on app (Oracle, zero spin-up risk) **and** a cloud-native GitOps demo (AKS, with a
  recorded fallback).
- **Negative:** three surfaces to maintain; capabilities are re-implemented per substrate (mitigated by
  keeping the *logical* catalog — see [`workloads/`](https://github.com/KanmegneTabouguie/shared-infra/tree/main/workloads) — identical across them).
- **Interview framing:** the senior signal is *knowing when to use flat-rate always-on vs ephemeral
  cloud-native, and defending the cost/HA/lifecycle trade-off* — this ADR is that answer.

## Alternatives rejected

- **Everything on AKS** — an always-on product can't live on a cluster that self-destructs; keeping AKS
  always-on blows the 30 €/mo budget.
- **Everything on one VPS** — no managed-k8s / HA story; weaker cloud-native portfolio.
- **Discard the VPS, use Vercel + Render + Neon free tiers** — free Render sleeps (cold-start kills the
  "click my link" demo) and the mutualised shared-infra concept fragments into per-app SaaS. Vercel
  (frontends) + Neon (a future DB offload) are kept as *components*, not the whole prod.
