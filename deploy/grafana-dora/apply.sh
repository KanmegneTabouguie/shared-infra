#!/usr/bin/env bash
# =============================================================================
# apply.sh — import the DORA dashboard onto Grafana Cloud (stack: kanmegnea). Idempotent (overwrite
# by uid). Queries the DORA metrics emitted by dora-emit.yml via the Mimir datasource (grafanacloud-prom).
#
#   GRAFANA_URL=https://kanmegnea.grafana.net GRAFANA_TOKEN=glsa_… bash deploy/grafana-dora/apply.sh
#
# Token = the same Grafana **service account** (Admin) token used by grafana-alerts/apply.sh (NOT the
# OTLP push token). The dashboard JSON is the single source in KanmegneTabouguie/.github/dashboards/dora.json.
# =============================================================================
set -euo pipefail

: "${GRAFANA_URL:?set GRAFANA_URL}" "${GRAFANA_TOKEN:?set GRAFANA_TOKEN}"
DASH_URL="${DASH_URL:-https://raw.githubusercontent.com/KanmegneTabouguie/.github/main/dashboards/dora.json}"
DS_UID="${DS_UID:-grafanacloud-prom}"
API="$GRAFANA_URL/api"

echo "→ fetching dashboard: $DASH_URL"
dash="$(curl -fsSL "$DASH_URL")"

payload="$(python3 - "$dash" "$DS_UID" <<'PY'
import json, sys
d = json.loads(sys.argv[1]); ds = sys.argv[2]
d.pop("__comment", None); d["id"] = None
for v in d.get("templating", {}).get("list", []):
    if v.get("name") == "datasource":
        v["current"] = {"text": ds, "value": ds}
print(json.dumps({"dashboard": d, "overwrite": True}))
PY
)"

code="$(curl -sS -o /tmp/dora-resp -w '%{http_code}' -X POST "$API/dashboards/db" \
  -H "Authorization: Bearer $GRAFANA_TOKEN" -H "Content-Type: application/json" --data "$payload")"
echo "→ POST /api/dashboards/db → HTTP $code"
[ "$code" = "200" ] || { cat /tmp/dora-resp; echo; exit 1; }
url="$(python3 -c 'import json;print(json.load(open("/tmp/dora-resp")).get("url",""))' 2>/dev/null || true)"
echo "✅ DORA dashboard imported → ${GRAFANA_URL}${url}"
