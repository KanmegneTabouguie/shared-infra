#!/usr/bin/env bash
# =============================================================================
# hr-emit.sh — émet un événement RH J/M/L SIGNÉ sur NATS = le TWIN du producteur
# ERPNext (`erpnext_hr_lifecycle`). Permet de tester le consumer lifecycle de
# ktayl-iam SANS ERPNext/n8n (Workflow 1 Joiner / 5 Leaver du modèle Entra).
#
# Le body est du JSON CANONIQUE (python json.dumps sort_keys, separators=(",",":"),
# ensure_ascii) et la signature = HMAC-SHA256 hex de CE body — octet-pour-octet ce
# que ktayl-iam/backend/src/lifecycle/hmac.ts reconstruit + vérifie (header HR-Signature).
#
#   ./scripts/hr-emit.sh joiner EMP001 "Alice Dupont" Assurance Souscripteur CDI
#   ./scripts/hr-emit.sh mover  EMP001 "Alice Dupont" Finance   "Analyste senior"
#   ./scripts/hr-emit.sh leaver EMP001                # effective_date = aujourd'hui
#
# Clé de signature : $HR_LIFECYCLE_SIGNING_KEY (ou lue dans ./.env) ; vide = non signé
# (dev) — ne marche que si ktayl-iam a AUSSI une clé vide (sinon il rejette = term).
# Prérequis : make infra-up (shared-nats) + make hr-stream (le stream HR_LIFECYCLE).
# =============================================================================
set -euo pipefail

EVENT="${1:?usage: hr-emit.sh <joiner|mover|leaver> <matricule> [name] [department] [job] [employment_type] [contract_end_date]}"
MATRICULE="${2:?matricule requis}"
NAME="${3:-}"; DEPARTMENT="${4:-}"; JOB="${5:-}"; EMPLOYMENT_TYPE="${6:-}"; CONTRACT_END="${7:-}"

case "$EVENT" in joiner|mover|leaver) ;; *) echo "❌ event invalide: $EVENT (joiner|mover|leaver)"; exit 1 ;; esac

# Clé de signature : env > .env > vide
KEY="${HR_LIFECYCLE_SIGNING_KEY:-}"
if [[ -z "$KEY" && -f .env ]]; then KEY="$(grep -E '^HR_LIFECYCLE_SIGNING_KEY=' .env | head -1 | cut -d= -f2-)"; fi

# Construit le body canonique + la signature (exactement comme hmac.ts les attend).
IFS=$'\t' read -r BODY SIG < <(
  EVENT="$EVENT" MATRICULE="$MATRICULE" NAME="$NAME" DEPARTMENT="$DEPARTMENT" JOB="$JOB" \
  EMPLOYMENT_TYPE="$EMPLOYMENT_TYPE" CONTRACT_END="$CONTRACT_END" KEY="$KEY" python3 - <<'PY'
import os, json, hmac, hashlib, datetime
ev = os.environ["EVENT"]
subject = {"matricule": os.environ["MATRICULE"]}
for key, envname in (("employee_name","NAME"),("department","DEPARTMENT"),("job","JOB"),
                     ("employment_type","EMPLOYMENT_TYPE"),("contract_end_date","CONTRACT_END")):
    val = os.environ.get(envname, "")
    if val:
        subject[key] = val
now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")
doc = {"event": ev, "occurred_at": now, "subject": subject}
if ev == "leaver":
    doc["effective_date"] = datetime.date.today().isoformat()
body = json.dumps(doc, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
key = os.environ.get("KEY", "")
sig = hmac.new(key.encode(), body.encode(), hashlib.sha256).hexdigest() if key else ""
print(body + "\t" + sig)
PY
)

SUBJECT="hr.lifecycle.${EVENT}"
NET="${NET:-shared-infra-net}"
NATS="${NATS_URL:-nats://nats:4222}"

# Publie via nats-box ; body/sig passés en ENV (zéro souci de quoting sur le JSON).
docker run --rm --network "$NET" -e BODY="$BODY" -e SIG="$SIG" -e SUBJECT="$SUBJECT" -e NATS="$NATS" \
  natsio/nats-box:latest sh -c '
    if [ -n "$SIG" ]; then nats -s "$NATS" pub "$SUBJECT" "$BODY" -H "HR-Signature:$SIG";
    else nats -s "$NATS" pub "$SUBJECT" "$BODY"; fi'

echo "📤 $SUBJECT  matricule=$MATRICULE  signé=$([[ -n "$SIG" ]] && echo oui || echo non)"
echo "   body: $BODY"
