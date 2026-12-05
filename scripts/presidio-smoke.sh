#!/usr/bin/env bash
# Smoke-test the Presidio content-safety services: detect PII (analyzer) then redact it
# (anonymizer). Hits the published host ports (make safety-up).
#   ./scripts/presidio-smoke.sh ["some text with PII"]
set -euo pipefail

ANALYZER="${PRESIDIO_ANALYZER_URL:-http://localhost:5001}"
ANONYMIZER="${PRESIDIO_ANONYMIZER_URL:-http://localhost:5002}"
TEXT="${1:-My name is Jean Dupont, email jean@example.com, card 4111 1111 1111 1111}"
CURL=/usr/bin/curl

echo "→ text: $TEXT"
echo
echo "== 1) analyzer /analyze (detect PII) =="
RESULTS=$("$CURL" -s --max-time 15 -X POST "$ANALYZER/analyze" \
  -H 'Content-Type: application/json' \
  -d "$(python3 -c 'import json,sys; print(json.dumps({"text":sys.argv[1],"language":"en"}))' "$TEXT")")
echo "$RESULTS" | python3 -m json.tool

echo
echo "== 2) anonymizer /anonymize (redact using those results) =="
"$CURL" -s --max-time 15 -X POST "$ANONYMIZER/anonymize" \
  -H 'Content-Type: application/json' \
  -d "$(python3 -c 'import json,sys; print(json.dumps({"text":sys.argv[1],"analyzer_results":json.loads(sys.argv[2])}))' "$TEXT" "$RESULTS")" \
  | python3 -m json.tool
