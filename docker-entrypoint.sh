#!/bin/bash
set -euo pipefail

ROLE="${ORBITALX_ROLE:-standalone}"

# Start existing active Tor/Psiphon/Upstream instances and ensure directories
/usr/local/bin/orbitalx boot-services

case "$ROLE" in
    standalone)
        exec /usr/local/bin/orbitalx monitor
        ;;
    hub)
        HUB_CFG="/etc/orbitalx/hub.json"
        if [ ! -f "$HUB_CFG" ]; then
            ORBITALX_HUB_NO_START=1 /usr/local/bin/orbitalx hub-init \
                ${HUB_PUBLIC_HOST:+--host "$HUB_PUBLIC_HOST"} \
                ${HUB_GRPC_LISTEN:+--grpc "$HUB_GRPC_LISTEN"} \
                ${HUB_API_LISTEN:+--api "$HUB_API_LISTEN"} || true
        fi
        if [ -n "${TELEGRAM_BOT_TOKEN:-}" ] && [ -n "${TELEGRAM_ADMIN_IDS:-}" ]; then
            ADMINS_JSON=$(python3 -c 'import json,sys; print(json.dumps([int(x.strip()) for x in sys.argv[1].split(",") if x.strip()]))' "$TELEGRAM_ADMIN_IDS")
            TMP=$(mktemp)
            jq --arg tok "$TELEGRAM_BOT_TOKEN" --argjson ids "$ADMINS_JSON" \
                '.telegram = {enabled:true, token:$tok, admin_ids:$ids}' "$HUB_CFG" > "$TMP"
            mv "$TMP" "$HUB_CFG"
            chmod 0600 "$HUB_CFG"
        fi
        /usr/local/bin/orbitalx monitor >/var/log/orbitalx/monitor.log 2>&1 &
        exec /usr/local/bin/orbitalx-ctl hub --config "$HUB_CFG"
        ;;
    node)
        NODE_CFG="/etc/orbitalx/node.json"
        if [ -n "${HUB_ADDR:-}" ] && [ -n "${HUB_PIN:-}" ] && [ -n "${NODE_TOKEN:-}" ]; then
            jq -n --arg hub "$HUB_ADDR" --arg pin "$HUB_PIN" --arg tok "$NODE_TOKEN" \
                '{hub_addr:$hub, pin:$pin, token:$tok, orbitalx_bin:"/usr/local/bin/orbitalx"}' > "$NODE_CFG"
            chmod 0600 "$NODE_CFG"
        fi
        [ -f "$NODE_CFG" ] || { echo "Missing $NODE_CFG and HUB_ADDR/HUB_PIN/NODE_TOKEN env vars" >&2; exit 1; }
        /usr/local/bin/orbitalx monitor >/var/log/orbitalx/monitor.log 2>&1 &
        exec /usr/local/bin/orbitalx-ctl node --config "$NODE_CFG"
        ;;
    *)
        exec "$@"
        ;;
esac
