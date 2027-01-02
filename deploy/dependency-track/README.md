# Dependency-Track (post-release SBOM → CVE monitoring)

**Status: READY, not running** (need-first). The golden path already produces an SBOM per release
(`release-sbom.yml`) + per image (`sbom-sign.yml`); Dependency-Track ingests those and **continuously
re-evaluates shipped releases against new CVEs** — the "a released artifact just became vulnerable" gap
that build-time scanning + Dependabot (which watches `main`, not releases) don't cover.

Start it **only when a shipped product needs continuous post-release monitoring.** It's a **heavy Java
service (~4.5 GB)** — confirm box headroom first (`free -h`).

## Deploy

```bash
# 1. DB on the shared Postgres
scripts/new-project-db.sh dependencytrack "<pw>"
# 2. secrets (SOPS .env): DTRACK_DB_PASSWORD=<pw>
# 3. start
docker compose -f deploy/dependency-track/docker-compose.yml up -d
# 4. edge: add a Traefik route dtrack.kanmegne.com → dtrack-frontend:8080 (Access-gated) +
#    dtrack.kanmegne.com/api → dtrack-apiserver:8080 ; cloudflared DNS (see box-operations.md §3)
```

First login `admin`/`admin` → change it → create an **API team + key** (BOM_UPLOAD + VIEW permissions).

## Feed it SBOMs (from the golden path)

Add a step to a release repo's release flow to upload the SBOM that `release-sbom`/`sbom-sign` produced:

```bash
curl -s -X POST "https://dtrack.kanmegne.com/api/v1/bom" \
  -H "X-Api-Key: $DTRACK_API_KEY" \
  -F "projectName=<repo>" -F "projectVersion=${TAG}" -F "bom=@sbom.spdx.json"
```

DT then alerts (and can webhook) when a new CVE hits any ingested SBOM — route alerts to the
incident-response runbook (`.github/docs/incident-response.md`).

## Why off by default
A running Java service + DB for monitoring releases we don't yet ship is speculative complexity
(need-first). The **SBOMs are already produced and stored**, so turning this on later is purely
deploy + backfill — no rework.
