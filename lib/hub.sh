#!/bin/bash
# OrbitalX module: hub

build_control_from_source() {
    command -v go &>/dev/null || return 1
    local script_dir
    script_dir=$(dirname "$(realpath "$0" 2>/dev/null || echo "$0")")
    if [ ! -f "${script_dir}/control/go.mod" ]; then
        return 1
    fi
    print_info "Building orbitalx-ctl from local source..."
    mkdir -p "$CORE_DIR"
    (cd "${script_dir}/control" && CGO_ENABLED=0 go build -ldflags "-s -w -X main.Version=${VERSION}" -o "$CTL_BIN" ./cmd/orbitalx-ctl) || return 1
    chmod 0755 "$CTL_BIN"
    chown root:root "$CTL_BIN"
    ln -sf "$CTL_BIN" /usr/local/bin/orbitalx-ctl
    return 0
}

ensure_ctl_binary() {
    if [ -x "$CTL_BIN" ]; then
        ln -sf "$CTL_BIN" /usr/local/bin/orbitalx-ctl
        return 0
    fi
    download_core_bundle || build_control_from_source || {
        set_error "orbitalx-ctl binary not found. Run 'orbitalx update-core' or build release bundle."
        return 1
    }
}

# ==================== HUB, NODE & TELEGRAM BOT ====================

hub_api_call() {
    local method=$1
    local path=$2
    local body=${3:-}
    [ -f "$HUB_CONFIG" ] || { set_error "Hub not initialized. Run 'orbitalx hub-init' first."; return 1; }
    local api_listen api_token
    api_listen=$(jq -r '.api_listen // "127.0.0.1:24480"' "$HUB_CONFIG")
    api_token=$(jq -r '.api_token // ""' "$HUB_CONFIG")
    local url="http://${api_listen}${path}"
    if [ -n "$body" ]; then
        curl -fsS -X "$method" -H "Authorization: Bearer ${api_token}" -H "Content-Type: application/json" -d "$body" "$url"
    else
        curl -fsS -X "$method" -H "Authorization: Bearer ${api_token}" "$url"
    fi
}

hub_init() {
    local public_host="" grpc_listen="0.0.0.0:24443" api_listen="127.0.0.1:24480"
    while [ $# -gt 0 ]; do
        case "$1" in
            --host) public_host="${2:-}"; shift 2 ;;
            --grpc) grpc_listen="${2:-}"; shift 2 ;;
            --api) api_listen="${2:-}"; shift 2 ;;
            *) shift ;;
        esac
    done

    create_dirs
    ensure_ctl_binary || return 1

    if [ -z "$public_host" ]; then
        public_host=$(curl -fsSL --max-time 5 "https://api.ipify.org?format=text" 2>/dev/null || hostname -I | awk '{print $1}')
    fi

    local api_token="" tg_json='{"enabled":false,"token":"","admin_ids":[]}'
    if [ -f "$HUB_CONFIG" ]; then
        api_token=$(jq -r '.api_token // ""' "$HUB_CONFIG" 2>/dev/null || true)
        tg_json=$(jq -c '.telegram // {"enabled":false,"token":"","admin_ids":[]}' "$HUB_CONFIG" 2>/dev/null || echo '{"enabled":false,"token":"","admin_ids":[]}')
        [ "$grpc_listen" = "0.0.0.0:24443" ] && grpc_listen=$(jq -r '.grpc_listen // "0.0.0.0:24443"' "$HUB_CONFIG" 2>/dev/null || echo "0.0.0.0:24443")
        [ "$api_listen" = "127.0.0.1:24480" ] && api_listen=$(jq -r '.api_listen // "127.0.0.1:24480"' "$HUB_CONFIG" 2>/dev/null || echo "127.0.0.1:24480")
    fi
    if [ -z "$api_token" ]; then
        api_token=$(python3 -c 'import secrets; print(secrets.token_hex(24))')
    fi
    [ -f "$NODES_FILE" ] || echo "[]" > "$NODES_FILE"
    chmod 0600 "$NODES_FILE"

    jq -n \
        --arg grpc "$grpc_listen" \
        --arg api "$api_listen" \
        --arg host "$public_host" \
        --arg tok "$api_token" \
        --argjson tg "$tg_json" \
        '{grpc_listen:$grpc, api_listen:$api, public_host:$host, api_token:$tok, cert_path:"/etc/orbitalx/hub-cert.pem", key_path:"/etc/orbitalx/hub-key.pem", nodes_path:"/etc/orbitalx/nodes.json", telegram:$tg}' \
        > "$HUB_CONFIG"
    chmod 0600 "$HUB_CONFIG"

    if has_systemd; then
        cat > /etc/systemd/system/orbitalx-hub.service << EOF
[Unit]
Description=OrbitalX Central Hub, REST API & Telegram Bot
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/orbitalx-ctl hub --config ${HUB_CONFIG}
Restart=always
RestartSec=5
User=root

[Install]
WantedBy=multi-user.target
EOF
        svc_daemon_reload
        svc_enable orbitalx-hub.service
    fi
    if [ "${ORBITALX_HUB_NO_START:-0}" = "1" ]; then
        print_info "Hub config initialized at ${HUB_CONFIG}."
        return 0
    fi
    svc_restart orbitalx-hub.service
    sleep 2

    if ! svc_is_active orbitalx-hub.service; then
        set_error "orbitalx-hub failed to start. Check logs: ${LOG_DIR}/hub.log"
        return 1
    fi

    local health
    health=$(curl -fsS --max-time 5 "http://${api_listen}/api/v1/health" 2>/dev/null || true)
    local pin hub_addr
    pin=$(echo "$health" | jq -r '.pin // ""' 2>/dev/null || true)
    hub_addr=$(echo "$health" | jq -r '.hub_addr // ""' 2>/dev/null || true)

    print_info "OrbitalX Hub running!"
    echo "  gRPC Hub : ${hub_addr} (listen: ${grpc_listen})"
    echo "  REST API : http://${api_listen}"
    echo "  API Token: ${api_token}"
    [ -n "$pin" ] && echo "  TLS Pin  : ${pin}"
    return 0
}

bot_setup() {
    local token=${1:-}
    local admins_csv=${2:-}
    if [ -z "$token" ] || [[ "$token" != *:* ]] || [ -z "$admins_csv" ]; then
        set_error "Usage: orbitalx bot-setup <BOT_TOKEN> <ADMIN_ID1,ADMIN_ID2>"
        return 1
    fi
    [ -f "$HUB_CONFIG" ] || hub_init || return 1

    local admins_json
    admins_json=$(python3 -c 'import json,sys; print(json.dumps([int(x.strip()) for x in sys.argv[1].split(",") if x.strip()]))' "$admins_csv" 2>/dev/null) || {
        set_error "Admin IDs must be numeric Telegram IDs separated by commas."
        return 1
    }

    local tmp="${HUB_CONFIG}.tmp.$$"
    jq --arg tok "$token" --argjson ids "$admins_json" \
        '.telegram = {enabled:true, token:$tok, admin_ids:$ids}' "$HUB_CONFIG" > "$tmp"
    mv "$tmp" "$HUB_CONFIG"
    chmod 0600 "$HUB_CONFIG"

    if [ "${ORBITALX_HUB_NO_START:-0}" = "1" ]; then
        print_info "Hub config initialized at ${HUB_CONFIG}."
        return 0
    fi
    svc_restart orbitalx-hub.service
    sleep 2
    if ! svc_is_active orbitalx-hub.service; then
        set_error "orbitalx-hub failed after bot setup."
        return 1
    fi
    print_info "Telegram bot enabled and running inside orbitalx-hub."
}

hub_add_node() {
    local name=${1:-}
    [ -n "$name" ] || { set_error "Usage: orbitalx node add <NODE_NAME>"; return 1; }
    [ -f "$HUB_CONFIG" ] || hub_init || return 1
    if ! svc_is_active orbitalx-hub.service; then
        svc_start orbitalx-hub.service
        sleep 2
    fi

    local payload resp
    payload=$(jq -n --arg name "$name" '{name:$name}')
    resp=$(hub_api_call POST "/api/v1/nodes" "$payload") || {
        set_error "Failed to register node '$name' via Hub API."
        return 1
    }
    local tok pin hub_addr
    tok=$(echo "$resp" | jq -r '.token')
    pin=$(echo "$resp" | jq -r '.pin')
    hub_addr=$(echo "$resp" | jq -r '.hub_addr')

    print_info "Node '$name' registered. Run this command on the remote server:"
    echo ""
    echo "curl -sL ${REPO_RAW_URL_SCRIPT} | sudo bash -s node-install --hub ${hub_addr} --pin ${pin} --token ${tok}"
    echo ""
}

hub_list_nodes() {
    local resp
    resp=$(hub_api_call GET "/api/v1/nodes") || { print_error "$LAST_ERROR"; return 1; }
    if [ $JSON_OUTPUT -eq 1 ]; then
        echo "$resp" | jq '.nodes'
        return 0
    fi
    echo "$resp" | jq -r '.nodes[] | "  \(if .online then "ONLINE " else "OFFLINE" end) | \(.name)\(if .is_local then " [Main]" else "" end) | tunnels: \(.active_count)/\(.total_count) | ver: \(.orbitalx_version // "-") | host: \(.hostname // "-")"'
}

hub_remove_node() {
    local name=${1:-}
    [ -n "$name" ] || { set_error "Usage: orbitalx node remove <NODE_NAME>"; return 1; }
    hub_api_call DELETE "/api/v1/nodes/${name}" >/dev/null || {
        set_error "Failed to remove node '$name'."
        return 1
    }
    print_info "Node '$name' removed and disconnected."
}

node_install() {
    local hub_addr="" pin="" token=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --hub) hub_addr="${2:-}"; shift 2 ;;
            --pin) pin="${2:-}"; shift 2 ;;
            --token) token="${2:-}"; shift 2 ;;
            *) shift ;;
        esac
    done

    if [ -z "$hub_addr" ] || [ -z "$pin" ] || [ -z "$token" ]; then
        set_error "Usage: orbitalx node-install --hub <HOST:PORT> --pin <SHA256> --token <TOKEN>"
        return 1
    fi

    if [ ! -x /usr/local/bin/orbitalx ]; then
        install_core || return 1
    else
        create_dirs
    fi
    ensure_ctl_binary || return 1

    jq -n --arg hub "$hub_addr" --arg pin "$pin" --arg tok "$token" \
        '{hub_addr:$hub, pin:$pin, token:$tok, orbitalx_bin:"/usr/local/bin/orbitalx"}' > "$NODE_CONFIG"
    chmod 0600 "$NODE_CONFIG"

    if has_systemd; then
        cat > /etc/systemd/system/orbitalx-node.service << EOF
[Unit]
Description=OrbitalX Remote Node Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/orbitalx-ctl node --config ${NODE_CONFIG}
Restart=always
RestartSec=5
User=root

[Install]
WantedBy=multi-user.target
EOF
        svc_daemon_reload
        svc_enable orbitalx-node.service
    fi
    svc_restart orbitalx-node.service
    sleep 2
    if ! svc_is_active orbitalx-node.service; then
        set_error "orbitalx-node failed to start. Check logs: ${LOG_DIR}/node.log"
        return 1
    fi
    print_info "Node agent connected to ${hub_addr} (orbitalx-node active)."
}

node_uninstall() {
    svc_stop orbitalx-node.service
    svc_disable orbitalx-node.service
    rm -f /etc/systemd/system/orbitalx-node.service "$NODE_CONFIG"
    svc_daemon_reload
    print_info "Node agent removed."
}

