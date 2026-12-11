# Demo — a 10-minute interview walkthrough

A tight, repeatable script to show the always-on platform to a recruiter / CTO / lead. The whole point
of the Oracle box is **zero spin-up risk** — it's already running, so you demo *live*. Pair it with the
AKS lab's choreographed `up → GitOps → incident → down` + its recorded video for the cloud-native half.

!!! tip "Golden rule"
    Demo the **always-on** things live (they can't fail on stage). For anything with a cold-start or a
    capacity risk (an AKS spin-up), show the **recorded** version. Never spin up AKS live in an interview.

## The 10 minutes

| Time | Beat | What you show / run | The point |
|---|---|---|---|
| 0:00 | **One-liner** | "A self-hosted, mutualised platform — Postgres/pgvector, Redis, an LLM gateway, SSO, observability — one Docker Compose stack, multi-tenant, **always-on for €0** on an Oracle free-tier box." | scope in a sentence |
| 1:00 | **Architecture** | the topology diagram + the three-substrate story ([ADR 0001](adr/0001-two-substrates.md)) | deliberate architecture, not a pile of tools |
| 2:00 | **SSO** | log into an app through **Authentik** — one identity, MFA | identity is the perimeter (BYOD / zero-trust) |
| 3:30 | **A live tenant** | Retrieva: frontend on **Vercel**, backend on the box via the Cloudflare Tunnel (`api.retrieva.kanmegne.com`) | the hosting-placement split + a real product |
| 5:00 | **AI platform** | a request through **LiteLLM** → show the **Langfuse** trace + the **per-key budget** | LLMOps + FinOps (the 20 € token cap) |
| 6:30 | **Security** | `nmap` the public IP → **0 inbound ports**; `iptables -S DOCKER-USER`; then **inside the Docker net** curl Traefik with a forged `Cf-Access-Jwt-Assertion` → **403** | tunnel-only ingress + un-bypassable Access (ADR 0003) |
| 8:00 | **Ops** | Grafana Cloud host metrics; the **restore-drill** proof (Mac-side); **DBeaver** on the Mac hitting dev + prod via `cloudflared access tcp` | real backups (tested) + an SSO-gated admin plane |
| 9:00 | **Close** | cost = **€0 infra + ≤20 € tokens**; "next step for HA = the AKS multi-cluster / a 2nd node" | cost-aware + knows the HA ceiling |

## Commands to have ready (copy-paste live)

```bash
# Liveness / the stack is really up:
make prod-ps

# 0 inbound public ports (run from any external host):
nmap <box-public-v4> ;  nmap -6 <box-public-v6>        # all filtered
iptables -S DOCKER-USER ;  ip6tables -S DOCKER-USER     # the real firewall

# Access can't be bypassed internally (forged JWT → 403):
docker run --rm --network shared-infra-net curlimages/curl \
  -s -o /dev/null -w '%{http_code}\n' -H 'Host: api.retrieva.kanmegne.com' \
  -H 'Cf-Access-Jwt-Assertion: forged.jwt.here' http://traefik          # -> 403

# DBeaver prod is read-only by default (the <proj>_ro role) — writes blocked.
```

## Bridges for likely questions

- *"How is this production if it's one box?"* → it's a real single-node prod (hardened, firewalled,
  tested backups) — **not HA**, by deliberate scope ([ADR 0001](adr/0001-two-substrates.md)); HA = a 2nd
  node + Cloudflare LB + replicated PG/Qdrant, a separate project.
- *"Show me cloud-native / k8s."* → switch to the **AKS lab** repo + its recorded `up → GitOps →
  incident → down` demo (Argo CD, Gateway API, Workload Identity, FinOps).
- *"What would you do differently at scale?"* → Neon for the DB ([ADR 0002](adr/0002-db-on-box-pgvector-neon-deferred.md)),
  pgbouncer past ~6 active tenants, a bigger tier or a 2nd node for HA.
