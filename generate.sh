#!/usr/bin/env bash
set -euo pipefail

ENV_FILE="$(dirname "$0")/.env"
[ -f "$ENV_FILE" ] || { echo "Missing .env"; exit 1; }
set -a; source "$ENV_FILE"; set +a

: "${REALITY_FINGERPRINT:=firefox}"

envsubst < "$(dirname "$0")/reality.json.tmpl" > "$(dirname "$0")/reality.json"
sudo cp "$(dirname "$0")/reality.json" /etc/sing-box/reality.json
echo "Generated reality.json"
