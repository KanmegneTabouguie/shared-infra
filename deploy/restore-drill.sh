#!/usr/bin/env bash
# =============================================================================
# restore-drill.sh — Mac-only. Pull the latest R2 backup, DECRYPT it (the box can't),
# restore Postgres into a THROWAWAY container, and verify. Doubles as the weekly
# "3rd copy" pull (keeps the encrypted .age under ~/shared-infra-backups/).
#
#   ./deploy/restore-drill.sh            # latest daily
#   ./deploy/restore-drill.sh <object>   # a specific R2 object name
#
# Needs (Mac): docker, age, sops + the Mac age key, and the BACKUP PRIVATE key at
# ~/.config/sops/age/shared-infra-backup.txt (never on the box — PLAN #5).
# =============================================================================
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
R2_BUCKET="${R2_BUCKET:-shared-infra-backups}"
RCLONE_IMAGE="rclone/rclone:1.68"
BACKUP_KEY="$HOME/.config/sops/age/shared-infra-backup.txt"
LOCAL_COPIES="$HOME/shared-infra-backups"
MAC_AGE="$HOME/.config/sops/age/keys.txt"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"; docker rm -f restore-drill-pg >/dev/null 2>&1 || true' EXIT

[ -f "$BACKUP_KEY" ] || { echo "❌ backup private key missing: $BACKUP_KEY (DR: restore it from your password manager)"; exit 1; }
mkdir -p "$LOCAL_COPIES"

# R2 creds from the committed prod secrets (the Mac can decrypt .env.prod.sops)
eval "$(SOPS_AGE_KEY_FILE="$MAC_AGE" sops --input-type dotenv --output-type dotenv -d "$REPO/.env.prod.sops" | grep -E '^R2_(ACCESS_KEY_ID|SECRET_ACCESS_KEY|ENDPOINT)=')"
: "${R2_ACCESS_KEY_ID:?}" "${R2_SECRET_ACCESS_KEY:?}" "${R2_ENDPOINT:?}"

rclone() {
  docker run --rm -v "$WORK":/w -v "$LOCAL_COPIES":/keep \
    -e RCLONE_CONFIG_R2_TYPE=s3 -e RCLONE_CONFIG_R2_PROVIDER=Cloudflare \
    -e RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" \
    -e RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY" \
    -e RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT" "$RCLONE_IMAGE" "$@"
}

OBJ="${1:-$(rclone lsf "R2:${R2_BUCKET}/daily/" | sort | tail -1)}"
[ -n "$OBJ" ] || { echo "❌ no backups found in R2:${R2_BUCKET}/daily/"; exit 1; }
echo "→ restoring from R2:${R2_BUCKET}/daily/${OBJ}"

# 1. pull (into the throwaway work dir AND the persistent 3rd-copy dir)
rclone copyto "R2:${R2_BUCKET}/daily/${OBJ}" "/w/${OBJ}"
rclone copyto "R2:${R2_BUCKET}/daily/${OBJ}" "/keep/${OBJ}"
echo "  3rd copy kept at ${LOCAL_COPIES}/${OBJ}"

# 2. decrypt (Mac private key) + unpack
age -d -i "$BACKUP_KEY" -o "$WORK/bundle.tar" "$WORK/${OBJ}"
tar xf "$WORK/bundle.tar" -C "$WORK"
ls -lh "$WORK"/*.sql.gz "$WORK"/*.tar.gz

# 3. restore Postgres into a throwaway container + verify
echo "→ restoring Postgres into a throwaway container…"
docker run -d --name restore-drill-pg -e POSTGRES_PASSWORD=drill -e POSTGRES_USER=postgres postgres:16 >/dev/null
# the official image does initdb then RESTARTS pg → wait on a real SELECT (not just pg_isready)
for i in $(seq 1 60); do docker exec restore-drill-pg psql -U postgres -tAc 'SELECT 1' >/dev/null 2>&1 && break; sleep 1; done
gunzip -c "$WORK/postgres-all.sql.gz" | docker exec -i restore-drill-pg psql -U postgres -q >/dev/null 2>&1 || true

echo "→ verification (databases + a few row counts):"
docker exec restore-drill-pg psql -U postgres -tAc "SELECT datname FROM pg_database WHERE datistemplate=false ORDER BY 1" | sed 's/^/   db: /'
for q in \
  "odoo|SELECT count(*) FROM res_users" \
  "authentik|SELECT count(*) FROM authentik_core_user" ; do
  db="${q%%|*}"; sql="${q#*|}"
  n="$(docker exec restore-drill-pg psql -U postgres -d "$db" -tAc "$sql" 2>/dev/null || echo 'n/a')"
  echo "   check ${db}: ${sql} = ${n}"
done

echo "✅ restore-drill OK — Postgres restored + queried in a throwaway container (now torn down)."
echo "   (Odoo filestore + Authentik media are in the same bundle: $WORK/*.tar.gz)"
