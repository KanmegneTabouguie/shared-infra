# Falco — runtime threat detection (shift-right)

**Status: READY, not running** (need-first). Detects suspicious runtime behaviour on the box — a shell
spawned in a container, writes to sensitive paths, unexpected outbound connections, package-manager runs
in prod, etc. Complements the build-time gates (which can't see runtime) and the deploy gates.

Start it **only when a prod product on the box warrants runtime monitoring.** Today the baseline is
covered by **observability (Grafana/OTel) + verify-before-deploy + health-gate/rollback** — Falco is the
deeper layer, added when there's a real target worth watching (need-first).

## Deploy
```bash
docker compose -f deploy/falco/docker-compose.yml up -d
docker logs -f falco          # JSON alerts (also captured by the box's logging → Grafana)
```
Modern eBPF → no kernel module to build (needs a recent kernel; the container runs `privileged`).

## What it watches
The shipped default ruleset (`falco_rules.yaml`) + anything you add to `falco_rules.local.yaml`. Tune
`priority` in `falco.yaml` (notice → warning) to control noise.

## Route alerts → incident-response
Out of the box, alerts go to stdout (→ docker logs → Grafana). For actionable routing (Slack/webhook/
email), add **falcosidekick** next to Falco and set `http_output.url` in `falco.yaml`; point it at the
contact in `.github/docs/incident-response.md`. A Falco alert is a **Detect** source in that runbook.

## Why off by default
Runtime detection on a platform with no prod product yet is speculative overhead (a privileged container
+ alert triage). The config is ready so turning it on is one `up -d` + an alert route — no rework.
