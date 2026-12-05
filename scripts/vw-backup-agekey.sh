#!/usr/bin/env bash
# Back up the shared-infra SOPS age identity into the LOCAL Vaultwarden as a Secure Note.
# Idempotent: skips if an item with the same name already exists.
#
#   bash scripts/vw-backup-agekey.sh <your-vaultwarden-email>
#
# Prompts for your master password (hidden) — it never touches disk, argv, or history.
# The age PRIVATE key is read from ~/.config/sops/age/keys.txt and stored in the note.
set -euo pipefail

EMAIL="${1:?usage: vw-backup-agekey.sh <vaultwarden-email>}"
BW="${BW_BIN:-$HOME/.local/share/bw-compat/node_modules/.bin/bw}"
SERVER="${VW_SERVER:-http://localhost:8200}"
AGE_KEY="${AGE_KEY:-$HOME/.config/sops/age/keys.txt}"
ITEM_NAME="shared-infra SOPS age key"

[ -x "$BW" ] || { echo "❌ bw CLI not found at $BW"; exit 1; }
[ -f "$AGE_KEY" ] || { echo "❌ age key not found at $AGE_KEY"; exit 1; }

"$BW" config server "$SERVER" >/dev/null
PUB="$(age-keygen -y "$AGE_KEY")"

read -r -s -p "Vaultwarden master password for $EMAIL: " BW_PASSWORD; echo
export BW_PASSWORD

# Log in if needed, then unlock → session token (never printed).
if [ "$("$BW" status | python3 -c 'import sys,json;print(json.load(sys.stdin)["status"])')" = "unauthenticated" ]; then
  "$BW" login "$EMAIL" --passwordenv BW_PASSWORD --raw >/tmp/.bwsess.$$ 2>/dev/null \
    || { echo "❌ login failed (wrong password, or create the account first at $SERVER)"; exit 1; }
  SESSION="$(cat /tmp/.bwsess.$$)"; rm -f /tmp/.bwsess.$$
else
  SESSION="$("$BW" unlock --passwordenv BW_PASSWORD --raw)" \
    || { echo "❌ unlock failed (wrong master password)"; exit 1; }
fi
unset BW_PASSWORD
"$BW" sync --session "$SESSION" >/dev/null

# Idempotency: bail if the item already exists.
if "$BW" list items --search "$ITEM_NAME" --session "$SESSION" \
     | python3 -c 'import sys,json;items=json.load(sys.stdin);sys.exit(0 if any(i["name"]=="'"$ITEM_NAME"'" for i in items) else 1)'; then
  echo "ℹ️  '$ITEM_NAME' already in Vaultwarden — not duplicating."
  "$BW" lock >/dev/null; exit 0
fi

NOTES="SOPS + age private identity for shared-infra (.env.sops).
Restore to: $AGE_KEY  (chmod 600), then: make infra-up
Public recipient (also in .sops.yaml): $PUB
--- keys.txt below ---
$(cat "$AGE_KEY")"

ITEM_JSON="$(python3 -c '
import json,sys
print(json.dumps({"type":2,"name":sys.argv[1],"notes":sys.argv[2],
                  "secureNote":{"type":0},"favorite":True,
                  "folderId":None,"organizationId":None,"collectionIds":None}))' "$ITEM_NAME" "$NOTES")"

echo "$ITEM_JSON" | "$BW" encode | "$BW" create item --session "$SESSION" >/dev/null
echo "✅ stored '$ITEM_NAME' in Vaultwarden ($SERVER)"
"$BW" lock >/dev/null
