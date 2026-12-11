# ADR 0003 — Public-ingress posture: DOCKER-USER firewall + Access-JWT forwardAuth

**Status:** Accepted · **Date:** 2026-12-08 · **Owner:** @KanmegneTabouguie

## Context

PLAN fix-D specifies `traefik.ports: !override ["443:443"]` to **unpublish** the host's :80/:8081 so the
Cloudflare Tunnel is the only public path. But the `!override` Compose merge tag is rejected by the
repo's YAML-validation hook (it's valid Docker Compose, not generic YAML), so the overlay cannot express
host-port removal without failing the hook.

## Decision

Achieve the **same security posture** — "tunnel-only public path + every public router gated" — by two
mechanisms already in the plan, instead of host-port removal:

1. **`DOCKER-USER` firewall (v4 + v6)** drops all NEW inbound on the public NIC (PLAN fixes A/B). So even
   though Traefik's :80 remains *published* on `0.0.0.0`, the public internet cannot reach it; only the
   outbound Cloudflare Tunnel (and, on the host, the Docker bridge for cloudflared's admin SSH route) can.
2. **Access-JWT forwardAuth** (`access-verifier`, PLAN fix C) gates every public app router: a request
   reaching `traefik:80` with a forged `Cf-Access-Jwt-Assertion` is rejected 403 (RS256 signature +
   per-app `aud` + iss checked against the team JWKS).

Net: the public internet reaches apps **only** via the edge-Access-gated tunnel; even an admin reaches a
public router through that same Access-gated path; the forged-JWT bypass test (inside the Docker network)
still returns 403. Connectivity is Cloudflare-only — see [ADR 0004](0004-cloudflare-only-connectivity.md).

## Consequences

- **Positive:** hook-clean overlay (no custom YAML tags); identical effective posture; one fewer
  file-level override to maintain.
- **Negative:** host ports stay *published* (firewalled), so the literal PLAN fix-D test
  "`curl http://<box>:80` from the Mac → refused" becomes "→ 403 from the forwardAuth" instead of
  connection-refused. The *security* is equivalent; the *test assertion* changes.
- **Revisit trigger:** if the YAML hook is taught Docker Compose merge tags, restore
  `ports: !override ["443:443"]` for literal fix-D parity (unpublish rather than firewall).
