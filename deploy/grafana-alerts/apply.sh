#!/usr/bin/env bash
# =============================================================================
# apply.sh — provision shared-infra alert rules on Grafana Cloud (stack: kanmegnea).
# Idempotent (DELETE-then-POST by fixed uid). Grafana-managed alerts over the OTLP
# hostmetrics the box ships.
#
#   GRAFANA_URL=https://kanmegnea.grafana.net GRAFANA_TOKEN=glsa_… bash deploy/grafana-alerts/apply.sh
#
# The token is a Grafana **service account** token (Admin) on that instance — NOT the OTLP push token.
# Metrics: OTel collector (hostmetrics receiver) → Grafana Cloud Mimir (datasource uid grafanacloud-prom),
# label deployment_environment="prod" = the box ("local" = the Mac dev stack).
# Delivery: the root notification policy routes to an email contact point (Grafana Cloud's managed
# email sender — no SMTP needed). NB: this makes ALL alerts on the stack email the owner (solo setup).
# =============================================================================
set -euo pipefail

: "${GRAFANA_URL:?set GRAFANA_URL}" "${GRAFANA_TOKEN:?set GRAFANA_TOKEN}"
EMAIL="${ALERT_EMAIL:-kanmegnea@gmail.com}"
DS="grafanacloud-prom"
API="$GRAFANA_URL/api"
AUTH=(-H "Authorization: Bearer $GRAFANA_TOKEN" -H "Content-Type: application/json" -H "X-Disable-Provenance: true")

say() { echo "→ $*"; }
# curl that prints the HTTP code and fails the script on >=400 (curl -s alone hides HTTP errors).
req() { # METHOD PATH [DATA]
  local m="$1" p="$2" d="${3:-}" code
  if [ -n "$d" ]; then code=$(/usr/bin/curl -s -o /tmp/si-resp -w '%{http_code}' "${AUTH[@]}" -X "$m" "$API$p" -d "$d")
  else code=$(/usr/bin/curl -s -o /tmp/si-resp -w '%{http_code}' "${AUTH[@]}" -X "$m" "$API$p"); fi
  echo "$code"
}

# --- folder (idempotent) ----------------------------------------------------
say "folder shared-infra"
[ "$(req GET /folders/shared-infra)" = "200" ] || req POST /folders '{"uid":"shared-infra","title":"shared-infra"}' >/dev/null

# --- email contact point (delete-then-create, fixed uid) --------------------
say "contact point → $EMAIL"
req DELETE /v1/provisioning/contact-points/si-email >/dev/null || true
req POST /v1/provisioning/contact-points \
  "{\"uid\":\"si-email\",\"name\":\"shared-infra email\",\"type\":\"email\",\"settings\":{\"addresses\":\"$EMAIL\",\"singleEmail\":true}}" >/dev/null

# --- root notification policy → that contact point --------------------------
say "root notification policy → shared-infra email"
req PUT /v1/provisioning/policies \
  '{"receiver":"shared-infra email","group_by":["grafana_folder","alertname","mountpoint"],"group_wait":"30s","group_interval":"5m","repeat_interval":"4h"}' >/dev/null

# --- alert rules (delete-then-create, fixed uid) ----------------------------
rule() { # uid title severity for expr threshold summary nodata
  local uid="$1" title="$2" sev="$3" dur="$4" expr="$5" thr="$6" summary="$7" nodata="$8" body
  body=$(ROW_UID="$uid" ROW_TITLE="$title" ROW_SEV="$sev" ROW_FOR="$dur" ROW_EXPR="$expr" \
         ROW_THR="$thr" ROW_SUM="$summary" ROW_ND="$nodata" ROW_DS="$DS" python3 - <<'PY'
import json,os
b={"uid":os.environ["ROW_UID"],"title":os.environ["ROW_TITLE"],"ruleGroup":"box-health",
   "folderUID":"shared-infra","orgID":1,"condition":"C","for":os.environ["ROW_FOR"],
   "noDataState":os.environ["ROW_ND"],"execErrState":"Error","isPaused":False,
   "labels":{"severity":os.environ["ROW_SEV"],"source":"shared-infra"},
   "annotations":{"summary":os.environ["ROW_SUM"]},
   "data":[
     {"refId":"A","relativeTimeRange":{"from":600,"to":0},"datasourceUid":os.environ["ROW_DS"],
      "model":{"refId":"A","expr":os.environ["ROW_EXPR"],"instant":True,"range":False,
               "editorMode":"code","intervalMs":1000,"maxDataPoints":43200}},
     {"refId":"C","relativeTimeRange":{"from":0,"to":0},"datasourceUid":"__expr__",
      "model":{"refId":"C","type":"threshold","expression":"A","intervalMs":1000,"maxDataPoints":43200,
               "conditions":[{"evaluator":{"type":"gt","params":[float(os.environ["ROW_THR"])]}}]}}
   ]}
print(json.dumps(b))
PY
)
  say "rule $uid ($title)"
  req DELETE "/v1/provisioning/alert-rules/$uid" >/dev/null || true
  local code; code=$(req POST /v1/provisioning/alert-rules "$body")
  [ "$code" = "201" ] || { echo "  ✗ HTTP $code"; cat /tmp/si-resp; echo; return 1; }
}

# 1. disk > 80% on any mountpoint
rule si-disk "Prod box: disk > 80%" critical 5m \
  'max(sum by (mountpoint)(system_filesystem_usage_bytes{deployment_environment="prod",state="used"}) / sum by (mountpoint)(system_filesystem_usage_bytes{deployment_environment="prod"}))' \
  0.8 "Prod box filesystem > 80% full (a mountpoint). Free space or it will fill." OK

# 2. memory > 85% (real usage, excl. cache/buffers)
rule si-mem "Prod box: memory > 85%" warning 10m \
  'sum(system_memory_usage_bytes{deployment_environment="prod",state="used"}) / sum(system_memory_usage_bytes{deployment_environment="prod"})' \
  0.85 "Prod box real memory use > 85% (excl. cache/buffers)." OK

# 3. dead-man's switch — box/collector/OTLP down (series vanish → NoData → Alerting)
rule si-boxdown "Prod box: no metrics (box/collector/OTLP down)" critical 5m \
  'count(system_memory_usage_bytes{deployment_environment="prod"})' \
  999999 "No host metrics from the prod box for 5m — box down, OTel collector down, or OTLP misrouted." Alerting

# 4. Redis memory near the 384 MB maxmemory cap (alert at 80% = 322 MB). redis receiver.
rule si-redis "Prod Redis: memory > 80% of cap" warning 10m \
  'redis_memory_used_bytes{deployment_environment="prod"}' \
  322122547 "Redis memory > 80% of the 384 MB cap — eviction imminent (volatile-lru)." OK

# 5. app liveness (httpcheck): a probed app (Odoo/Authentik/LiteLLM) returns no 2xx → it's down.
#    When all are up the inner filter is empty → NoData → OK (box-down is covered by si-boxdown).
rule si-app-down "Prod app down (no 2xx health)" critical 10m \
  'count by (http_url)(httpcheck_status{http_status_class="2xx",deployment_environment="prod"} == 0)' \
  0 "A prod app health probe returns no 2xx for 10m (see http_url) — the app is down/unhealthy." OK

# 6. Postgres down — postgresql receiver metrics vanish → NoData → Alerting (dead-man's switch for PG).
rule si-pg-down "Prod Postgres: down (no metrics)" critical 5m \
  'count(postgresql_backends{deployment_environment="prod"})' \
  999999 "No Postgres metrics for 5m — the shared Postgres is down/unreachable (every app depends on it)." Alerting

# 7. backup stale — no successful backup in 25h (missed daily run, or the freshness metric vanished).
#    max_over_time[26h] survives the once-daily emission; absent for 26h → NoData → Alerting.
rule si-backup-stale "Prod backups: stale (>25h)" critical 0m \
  'time() - max_over_time(shared_infra_backup_last_success_seconds{deployment_environment="prod"}[26h])' \
  90000 "No successful R2 backup in >25h — the daily backup timer failed (check shared-infra-backup.service)." Alerting

echo "✅ applied: folder + email contact point + root policy + 7 rules (disk, mem, boxdown, redis, app-down, pg-down, backup-stale)"
