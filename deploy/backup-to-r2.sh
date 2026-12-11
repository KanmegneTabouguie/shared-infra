#!/usr/bin/env bash
# =============================================================================
# backup-to-r2.sh — 3-2-1 backup of the shared-infra PROD box → Cloudflare R2.
#
# Runs ON THE BOX (daily systemd timer `shared-infra-backup.timer`). It:
#   1. pg_dumpall  — ALL Postgres databases + roles (authentik/odoo/n8n/litellm/retrieva)
#   2. tars the stateful Docker volumes (Odoo filestore, Authentik media/templates, n8n data)
#   3. age-ENCRYPTS the bundle to a backup PUBLIC key whose private half is NEVER on the box
#      (PLAN #5) — a box or R2 compromise cannot read the data; restore is Mac-only.
#   4. uploads to R2 (S3-compatible) via the rclone container
#   5. prunes objects older than KEEP_DAYS (rclone --min-age)
#
# 3-2-1:  copy 1 = live box · copy 2 = R2 (offsite) · copy 3 = weekly Mac pull (see docs/backups.md).
# Restore / drill: Mac-only, see docs/backups.md (the box cannot decrypt its own backups).
# =============================================================================
set -euo pipefail

# --- config -----------------------------------------------------------------
# Backup age recipient (PUBLIC — safe here). Private half: Mac ~/.config/sops/age/shared-infra-backup.txt
BACKUP_AGE_PUBKEY="age1g9phnv6mqn24688mff5x6zaedy0ajwyct8hcsyqsylvxuz97zpzqn3ln9w"
R2_BUCKET="${R2_BUCKET:-shared-infra-backups}"
KEEP_DAYS="${KEEP_DAYS:-14}"
RCLONE_IMAGE="rclone/rclone:1.68"
PROJECT="shared-infra"                       # docker-compose project prefix for volume names
VOLUMES=(odoo_data authentik_media authentik_templates n8n_data)

STAMP="$(date -u +%Y%m%d-%H%M%S)"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
REPO="$(cd "$(dirname "$0")/.." && pwd)"

# R2 creds live in the box .env (decrypted from .env.prod.sops by `make prod-secrets-decrypt`)
set -a; . "$REPO/.env"; set +a
: "${R2_ACCESS_KEY_ID:?missing in .env}" "${R2_SECRET_ACCESS_KEY:?}" "${R2_ENDPOINT:?}"

log() { echo "[$(date -u +%H:%M:%S)] $*"; }

# --- 1. Postgres (all DBs + globals) ----------------------------------------
log "pg_dumpall…"
docker exec -i shared-postgres pg_dumpall -U "${POSTGRES_SUPER_USER:-postgres}" | gzip > "$WORK/postgres-all.sql.gz"

# --- 2. stateful volumes ----------------------------------------------------
for v in "${VOLUMES[@]}"; do
  log "tar volume ${PROJECT}_${v}…"
  docker run --rm -v "${PROJECT}_${v}":/v:ro -v "$WORK":/out alpine \
    tar czf "/out/${v}.tar.gz" -C /v . 2>/dev/null || log "  (volume ${PROJECT}_${v} missing — skipped)"
done

# --- 3. bundle + age-encrypt (box cannot decrypt) ---------------------------
log "bundle + age-encrypt…"
tar cf "$WORK/bundle.tar" -C "$WORK" $(cd "$WORK" && ls *.sql.gz *.tar.gz 2>/dev/null)
OUT="shared-infra-${STAMP}.tar.age"
age -r "$BACKUP_AGE_PUBKEY" -o "$WORK/$OUT" "$WORK/bundle.tar"
SIZE="$(du -h "$WORK/$OUT" | cut -f1)"

# --- rclone helper (R2 via env-config; no rclone.conf on disk) --------------
rclone() {
  docker run --rm -v "$WORK":/w \
    -e RCLONE_CONFIG_R2_TYPE=s3 -e RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
    -e RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
    -e RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
    -e RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" \
    -e RCLONE_CONFIG_R2_ACL=private \
    "$RCLONE_IMAGE" "$@"
}

# --- 4. upload to R2 --------------------------------------------------------
rclone mkdir "R2:${R2_BUCKET}" 2>/dev/null || true          # idempotent (first run creates the bucket)
log "upload → R2:${R2_BUCKET}/daily/${OUT} (${SIZE})…"
rclone copyto "/w/$OUT" "R2:${R2_BUCKET}/daily/${OUT}"

# --- 5. prune > KEEP_DAYS ----------------------------------------------------
log "prune objects older than ${KEEP_DAYS}d…"
rclone delete --min-age "${KEEP_DAYS}d" "R2:${R2_BUCKET}/daily/"

# --- 6. emit a freshness metric → OTel collector → Grafana Cloud -------------
# gauge shared_infra.backup.last_success = epoch of this successful run. The alert si-backup-stale
# fires when time() - max_over_time(...[26h]) > 25h (missed daily run, or the metric vanished).
NOW=$(date +%s)
PAYLOAD="{\"resourceMetrics\":[{\"resource\":{\"attributes\":[{\"key\":\"deployment.environment\",\"value\":{\"stringValue\":\"prod\"}}]},\"scopeMetrics\":[{\"metrics\":[{\"name\":\"shared_infra.backup.last_success\",\"unit\":\"s\",\"gauge\":{\"dataPoints\":[{\"asInt\":\"${NOW}\",\"timeUnixNano\":\"${NOW}000000000\"}]}}]}]}]}"
docker run --rm --network shared-infra-net curlimages/curl:8.11.1 -s -o /dev/null \
  -X POST http://otel-collector:4318/v1/metrics -H "Content-Type: application/json" -d "$PAYLOAD" \
  && log "freshness metric pushed (epoch ${NOW})" || log "freshness metric push failed (non-fatal)"

log "✅ backup done: R2:${R2_BUCKET}/daily/${OUT} (${SIZE})"
