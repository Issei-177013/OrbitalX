#!/bin/bash
# OrbitalX module: upstream

# ==================== UPSTREAM PROXY & V2RAY ====================

build_xray_upstream_json() {
    local link_or_file=$1
    local listen_port=$2
    local out_file=$3

    python3 - "$link_or_file" "$listen_port" "$out_file" << 'PYEOF'
import base64, json, os, sys, urllib.parse

raw_input = sys.argv[1].strip()
listen_port = int(sys.argv[2])
out_path = sys.argv[3]

def b64dec(s):
    s = s.strip().replace('-', '+').replace('_', '/')
    s += '=' * (-len(s) % 4)
    return base64.b64decode(s)

def first_non_empty(*vals):
    for v in vals:
        if v:
            return v
    return ""

def build_stream(network, security, sni="", fp="", alpn="", allow_insecure=False,
                 pbk="", sid="", spx="", path="", host="", header_type="",
                 service_name="", mode="", seed="", default_host=""):
    net_map = {"h2": "http", "splithttp": "xhttp"}
    network = net_map.get(network or "tcp", network or "tcp")
    s = {"network": network, "security": security or "none"}
    if network == "ws":
        s["wsSettings"] = {"path": first_non_empty(path, "/"), "host": host}
    elif network == "grpc":
        s["grpcSettings"] = {"serviceName": service_name, "multiMode": (mode == "multi")}
    elif network == "httpupgrade":
        s["httpupgradeSettings"] = {"path": first_non_empty(path, "/"), "host": host}
    elif network == "xhttp":
        x = {"path": first_non_empty(path, "/"), "host": host}
        if mode:
            x["mode"] = mode
        s["xhttpSettings"] = x
    elif network == "http":
        h = {"path": first_non_empty(path, "/")}
        if host:
            h["host"] = host.split(",")
        s["httpSettings"] = h
    elif network == "kcp":
        k = {"header": {"type": first_non_empty(header_type, "none")}}
        if seed:
            k["seed"] = seed
        s["kcpSettings"] = k
    elif network == "tcp" and header_type == "http":
        req = {"path": [first_non_empty(path, "/")]}
        if host:
            req["headers"] = {"Host": host.split(",")}
        s["tcpSettings"] = {"header": {"type": "http", "request": req}}

    resolved_sni = first_non_empty(sni, host, default_host)
    if s["security"] == "tls":
        t = {"serverName": resolved_sni, "allowInsecure": bool(allow_insecure)}
        if fp:
            t["fingerprint"] = fp
        if alpn:
            t["alpn"] = [x.strip() for x in alpn.split(",") if x.strip()]
        s["tlsSettings"] = t
    elif s["security"] == "reality":
        s["realitySettings"] = {
            "serverName": resolved_sni,
            "fingerprint": first_non_empty(fp, "chrome"),
            "publicKey": pbk,
            "shortId": sid,
            "spiderX": spx,
        }
    return s

def parse_outbound(src):
    if os.path.isfile(src):
        with open(src, "r", encoding="utf-8") as f:
            src = f.read().strip()
    if src.startswith("{"):
        obj = json.loads(src)
        if "outbounds" in obj and isinstance(obj["outbounds"], list) and obj["outbounds"]:
            obj = obj["outbounds"][0]
        if "protocol" not in obj:
            raise ValueError("JSON outbound missing 'protocol'")
        return obj

    if src.startswith("vmess://"):
        v = json.loads(b64dec(src[8:]).decode("utf-8"))
        addr = str(v.get("add", ""))
        port = int(v.get("port", 0))
        uid = str(v.get("id", ""))
        if not addr or not port or not uid:
            raise ValueError("Invalid vmess link")
        sec = v.get("tls", "none")
        if sec not in ("tls", "reality"):
            sec = "none"
        stream = build_stream(
            network=str(v.get("net", "tcp")), security=sec,
            sni=str(v.get("sni", "")), fp=str(v.get("fp", "")), alpn=str(v.get("alpn", "")),
            path=str(v.get("path", "")), host=str(v.get("host", "")),
            header_type=str(v.get("type", "")), service_name=str(v.get("path", "")),
            default_host=addr,
        )
        return {
            "protocol": "vmess",
            "settings": {"vnext": [{"address": addr, "port": port, "users": [
                {"id": uid, "alterId": int(v.get("aid") or 0), "security": str(v.get("scy") or "auto")}
            ]}]},
            "streamSettings": stream,
        }

    if src.startswith("vless://") or src.startswith("trojan://"):
        u = urllib.parse.urlparse(src)
        q = urllib.parse.parse_qs(u.query)
        gp = lambda k, d="": q.get(k, [d])[0]
        host = u.hostname
        port = u.port
        user = urllib.parse.unquote(u.username or "")
        if not host or not port or not user:
            raise ValueError("Invalid link: missing host, port, or credentials")
        sec = gp("security", "tls" if u.scheme == "trojan" else "none")
        allow_ins = gp("allowInsecure") in ("1", "true", "yes")
        stream = build_stream(
            network=gp("type", "tcp"), security=sec,
            sni=gp("sni"), fp=gp("fp"), alpn=gp("alpn"), allow_insecure=allow_ins,
            pbk=gp("pbk"), sid=gp("sid"), spx=gp("spx"),
            path=gp("path"), host=gp("host"), header_type=gp("headerType"),
            service_name=gp("serviceName"), mode=gp("mode"), seed=gp("seed"),
            default_host=host,
        )
        if u.scheme == "vless":
            uobj = {"id": user, "encryption": gp("encryption", "none")}
            if gp("flow"):
                uobj["flow"] = gp("flow")
            return {"protocol": "vless", "settings": {"vnext": [{"address": host, "port": port, "users": [uobj]}]}, "streamSettings": stream}
        return {"protocol": "trojan", "settings": {"servers": [{"address": host, "port": port, "password": user}]}, "streamSettings": stream}

    if src.startswith("ss://"):
        body = src[5:].split("#", 1)[0].split("?", 1)[0].rstrip("/")
        if "@" in body:
            cred, hp = body.rsplit("@", 1)
            cred = urllib.parse.unquote(cred)
            if ":" not in cred:
                cred = b64dec(cred).decode("utf-8")
        else:
            cred, hp = b64dec(body).decode("utf-8").rsplit("@", 1)
        method, password = cred.split(":", 1)
        u = urllib.parse.urlparse("ss://" + hp)
        return {"protocol": "shadowsocks", "settings": {"servers": [{"address": u.hostname, "port": u.port, "method": method, "password": password}]}}

    raise ValueError("Unsupported upstream link or JSON format")

outbound = parse_outbound(raw_input)
outbound["tag"] = "upstream"
cfg = {
    "log": {"loglevel": "warning"},
    "inbounds": [{
        "tag": "socks-in",
        "listen": "127.0.0.1",
        "port": listen_port,
        "protocol": "socks",
        "settings": {"auth": "noauth", "udp": False},
    }],
    "outbounds": [outbound],
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2)
PYEOF
}

write_upstream_unit() {
    cat > /etc/systemd/system/orbitalx-upstream.service << EOF
[Unit]
Description=OrbitalX Upstream Xray Proxy
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${XRAY_BIN} run -c ${UPSTREAM_XRAY_CONFIG}
Restart=always
RestartSec=5
User=${SERVICE_USER}
Group=${SERVICE_USER}
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadOnlyPaths=${UPSTREAM_XRAY_CONFIG}
MemoryMax=256M
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
}

validate_proxy_url() {
    local u=$1
    [[ "$u" =~ ^(socks5|socks4a|http)://([^:@/]+(:[^@/]+)?@)?[^:/]+:[0-9]{1,5}/?$ ]]
}

set_upstream_mode() {
    local mode=$1
    local value=${2:-}

    case "$mode" in
        none)
            svc_stop orbitalx-upstream.service
            svc_disable orbitalx-upstream.service
            rm -f /etc/systemd/system/orbitalx-upstream.service "$UPSTREAM_XRAY_CONFIG"
            svc_daemon_reload
            echo '{"mode":"none"}' > "$UPSTREAM_FILE"
            chmod 0640 "$UPSTREAM_FILE"
            chown root:"$SERVICE_USER" "$UPSTREAM_FILE" 2>/dev/null || true
            reapply_all_psiphon_configs
            sync_firewall
            print_info "Upstream proxy disabled."
            ;;
        proxy)
            if ! validate_proxy_url "$value"; then
                set_error "Invalid proxy URL. Use socks5://host:port, socks4a://host:port, or http://[user:pass@]host:port"
                return 1
            fi
            svc_stop orbitalx-upstream.service
            svc_disable orbitalx-upstream.service
            rm -f /etc/systemd/system/orbitalx-upstream.service "$UPSTREAM_XRAY_CONFIG"
            svc_daemon_reload

            jq -n --arg url "$value" '{mode:"proxy", proxy_url:$url}' > "$UPSTREAM_FILE"
            chmod 0640 "$UPSTREAM_FILE"
            chown root:"$SERVICE_USER" "$UPSTREAM_FILE" 2>/dev/null || true
            reapply_all_psiphon_configs
            sync_firewall
            print_info "Upstream SOCKS/HTTP proxy configured."
            ;;
        v2ray)
            if [ ! -x "$XRAY_BIN" ]; then
                set_error "Xray binary not found at $XRAY_BIN. Run 'orbitalx update-core' or use proxy mode."
                return 1
            fi
            local tmp_cfg="${UPSTREAM_XRAY_CONFIG}.tmp.$$"
            if ! build_xray_upstream_json "$value" "$UPSTREAM_XRAY_PORT" "$tmp_cfg"; then
                rm -f "$tmp_cfg"
                set_error "Could not parse V2Ray share link or outbound JSON."
                return 1
            fi
            local test_out
            if ! test_out=$("$XRAY_BIN" run -test -c "$tmp_cfg" 2>&1); then
                rm -f "$tmp_cfg"
                set_error "Xray rejected upstream config: ${test_out}"
                return 1
            fi
            mv "$tmp_cfg" "$UPSTREAM_XRAY_CONFIG"
            chmod 0640 "$UPSTREAM_XRAY_CONFIG"
            chown root:"$SERVICE_USER" "$UPSTREAM_XRAY_CONFIG" 2>/dev/null || true

            ensure_service_user || return 1
            if has_systemd; then
                write_upstream_unit
                svc_daemon_reload
                svc_enable orbitalx-upstream.service
            fi
            svc_restart orbitalx-upstream.service

            jq -n --arg v "$value" '{mode:"v2ray", v2ray:$v}' > "$UPSTREAM_FILE"
            chmod 0640 "$UPSTREAM_FILE"
            chown root:"$SERVICE_USER" "$UPSTREAM_FILE" 2>/dev/null || true
            reapply_all_psiphon_configs
            sync_firewall
            print_info "Upstream V2Ray proxy started on 127.0.0.1:${UPSTREAM_XRAY_PORT}."
            ;;
        *)
            set_error "Unknown upstream mode: $mode (use none, proxy, or v2ray)"
            return 1
            ;;
    esac
    return 0
}

test_upstream_connection() {
    local arg_mode=${1:-}
    local arg_val=${2:-}

    if [ -z "$arg_mode" ]; then
        local cur_mode cur_url
        cur_mode=$(jq -r '.mode // "none"' "$UPSTREAM_FILE" 2>/dev/null || echo "none")
        if [ "$cur_mode" = "none" ]; then
            print_info "Upstream is currently disabled (direct connection)."
            return 0
        fi
        cur_url=$(get_effective_upstream_url)
        local ip
        ip=$(curl -sS -x "$cur_url" --connect-timeout 6 --max-time 10 "https://api.ipify.org?format=text" 2>/dev/null || true)
        if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            print_info "Upstream ($cur_mode) OK - Exit IP: $ip"
            return 0
        fi
        set_error "Upstream ($cur_mode) failed to reach api.ipify.org"
        return 1
    fi

    if [ "$arg_mode" = "proxy" ]; then
        if ! validate_proxy_url "$arg_val"; then
            set_error "Invalid proxy URL"
            return 1
        fi
        local ip
        ip=$(curl -sS -x "$arg_val" --connect-timeout 6 --max-time 10 "https://api.ipify.org?format=text" 2>/dev/null || true)
        if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            print_info "Upstream proxy test OK - Exit IP: $ip"
            return 0
        fi
        set_error "Upstream proxy test failed."
        return 1
    elif [ "$arg_mode" = "v2ray" ]; then
        if [ ! -x "$XRAY_BIN" ]; then
            set_error "Xray binary not found at $XRAY_BIN."
            return 1
        fi
        local tmp_port=$((UPSTREAM_XRAY_PORT + 1))
        while is_port_busy "$tmp_port"; do tmp_port=$((tmp_port + 1)); done
        local tmp_cfg
        tmp_cfg=$(mktemp --suffix=.json)
        if ! build_xray_upstream_json "$arg_val" "$tmp_port" "$tmp_cfg"; then
            rm -f "$tmp_cfg"
            set_error "Invalid V2Ray link or JSON."
            return 1
        fi
        if ! "$XRAY_BIN" run -test -c "$tmp_cfg" >/dev/null 2>&1; then
            rm -f "$tmp_cfg"
            set_error "Xray rejected config."
            return 1
        fi
        "$XRAY_BIN" run -c "$tmp_cfg" >/dev/null 2>&1 &
        local xpid=$!
        sleep 2
        local ip=""
        ip=$(curl -sS --socks5-hostname "127.0.0.1:${tmp_port}" --connect-timeout 6 --max-time 10 "https://api.ipify.org?format=text" 2>/dev/null || true)
        kill "$xpid" 2>/dev/null || true
        wait "$xpid" 2>/dev/null || true
        rm -f "$tmp_cfg"
        if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            print_info "Upstream V2Ray test OK - Exit IP: $ip"
            return 0
        fi
        set_error "Upstream V2Ray connection failed."
        return 1
    fi
    return 1
}

