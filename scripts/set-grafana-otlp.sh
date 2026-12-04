#!/usr/bin/env bash
# Écrit l'endpoint + le token Basic64 Grafana Cloud OTLP dans shared-infra/.env, sans fuite.
#   Usage:  bash scripts/set-grafana-otlp.sh "https://otlp-gateway-<zone>.grafana.net/otlp"
#   Le token (base64 de instanceID:token) est demandé en saisie MASQUÉE (jamais dans argv/historique).
set -euo pipefail
cd "$(dirname "$0")/.."
ENDPOINT="${1:-}"
[ -z "$ENDPOINT" ] && { echo "Usage: $0 <otlp-endpoint-url>"; exit 1; }
case "$ENDPOINT" in https://*grafana.net/otlp) ;; *) echo "⚠️  endpoint inattendu (attendu https://…grafana.net/otlp) : $ENDPOINT"; esac
# token en saisie masquée (ou via env GRAFANA_OTLP_B64 pour l'automatisation)
TOKEN="${GRAFANA_OTLP_B64:-}"
if [ -z "$TOKEN" ]; then
  read -rsp "Colle le base64 (après 'Basic '): " TOKEN; echo
fi
[ -z "$TOKEN" ] && { echo "token vide — abandon"; exit 1; }
python3 - "$ENDPOINT" "$TOKEN" <<'PY'
import re,sys
endpoint,token=sys.argv[1],sys.argv[2]
s=open(".env").read()
def setkv(s,k,v):
    return re.sub(rf'^{k}=.*$',f'{k}={v}',s,flags=re.M) if re.search(rf'^{k}=',s,flags=re.M) else s.rstrip()+f"\n{k}={v}\n"
s=setkv(s,"GRAFANA_CLOUD_OTLP_ENDPOINT",endpoint)
s=setkv(s,"GRAFANA_CLOUD_OTLP_TOKEN",token)
open(".env","w").write(s)
print(f"  ✅ endpoint écrit : {endpoint}")
print(f"  ✅ token écrit    : ***{token[-6:]} (len {len(token)})")
PY
echo "→ recréation du collecteur…"
docker compose up -d --force-recreate otel-collector >/dev/null 2>&1
sleep 4
if docker logs --tail 20 shared-otel-collector 2>&1 | grep -q "empty environment variable.*GRAFANA_CLOUD_OTLP_TOKEN"; then
  echo "  ⚠️  token toujours vu comme vide — vérifie la valeur."
else
  echo "  ✅ collecteur recréé, plus de warning 'token vide'."
fi
