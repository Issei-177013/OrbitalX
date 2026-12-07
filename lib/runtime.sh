#!/bin/bash
# OrbitalX module: runtime

has_systemd() {
    [ "${ORBITALX_RUNTIME:-auto}" = "systemd" ] && return 0
    [ "${ORBITALX_RUNTIME:-auto}" = "process" ] && return 1
    [ -d /run/systemd/system ] && command -v systemctl &>/dev/null
}

svc_norm() {
    echo "${1%.service}"
}

svc_resolve() {
    local name
    name=$(svc_norm "$1")
    SVC_CMD=""
    SVC_WORKDIR="/"
    SVC_LOG="${LOG_DIR}/${name}.log"
    SVC_USER="root"

    case "$name" in
        orbitalx-tor-*)
            local id="${name#orbitalx-tor-}"
            SVC_CMD="/usr/bin/tor -f ${DATA_DIR}/${id}/torrc --RunAsDaemon 0"
            SVC_WORKDIR="${DATA_DIR}/${id}"
            SVC_LOG="${LOG_DIR}/tor_${id}.log"
            SVC_USER="$SERVICE_USER"
            ;;
        orbitalx-psiphon-*)
            local id="${name#orbitalx-psiphon-}"
            SVC_CMD="${PSIPHON_BIN} -config ${PSIPHON_BASE_DIR}/${id}/config.json"
            SVC_WORKDIR="${PSIPHON_BASE_DIR}/${id}"
            SVC_LOG="${LOG_DIR}/psiphon_${id}.log"
            SVC_USER="$SERVICE_USER"
            ;;
        orbitalx-upstream)
            SVC_CMD="${XRAY_BIN} run -c ${UPSTREAM_XRAY_CONFIG}"
            SVC_LOG="${LOG_DIR}/upstream.log"
            SVC_USER="$SERVICE_USER"
            ;;
        orbitalx-hub)
            SVC_CMD="/usr/local/bin/orbitalx-ctl hub --config ${HUB_CONFIG}"
            SVC_LOG="${LOG_DIR}/hub.log"
            SVC_USER="root"
            ;;
        orbitalx-node)
            SVC_CMD="/usr/local/bin/orbitalx-ctl node --config ${NODE_CONFIG}"
            SVC_LOG="${LOG_DIR}/node.log"
            SVC_USER="root"
            ;;
        orbitalx-monitor)
            SVC_CMD="/usr/local/bin/orbitalx monitor"
            SVC_LOG="${LOG_DIR}/monitor.log"
            SVC_USER="root"
            ;;
        *)
            return 1
            ;;
    esac
}

svc_is_active() {
    local name
    name=$(svc_norm "$1")
    if has_systemd; then
        systemctl is-active --quiet "$name" 2>/dev/null
        return $?
    fi
    local pid_file="${PID_DIR}/${name}.pid"
    [ -f "$pid_file" ] || return 1
    local pid
    pid=$(cat "$pid_file" 2>/dev/null || true)
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    kill -0 "$pid" 2>/dev/null || return 1
    if [ -r "/proc/${pid}/stat" ] && grep -qE '^[^ ]+ \([^)]+\) Z' "/proc/${pid}/stat" 2>/dev/null; then
        return 1
    fi
    return 0
}

svc_state() {
    if svc_is_active "$1"; then
        echo "active"
    else
        echo "inactive"
    fi
}

svc_start() {
    local name
    name=$(svc_norm "$1")
    if has_systemd; then
        systemctl start "$name"
        return $?
    fi
    svc_is_active "$name" && return 0
    svc_resolve "$name" || return 1
    mkdir -p "$PID_DIR" "$LOG_DIR"
    chown "$SERVICE_USER:$SERVICE_USER" "$PID_DIR" 2>/dev/null || true
    python3 -c '
import os, pwd, shlex, subprocess, sys
cmd, cwd, log_path, user = sys.argv[1:5]
pw = pwd.getpwnam(user)
os.makedirs(os.path.dirname(log_path), exist_ok=True)
f = open(log_path, "ab", buffering=0)
p = subprocess.Popen(
    shlex.split(cmd),
    cwd=cwd if os.path.isdir(cwd) else None,
    stdout=f, stderr=f, stdin=subprocess.DEVNULL,
    user=pw.pw_uid, group=pw.pw_gid, start_new_session=True,
)
print(p.pid)
' "$SVC_CMD" "$SVC_WORKDIR" "$SVC_LOG" "$SVC_USER" > "${PID_DIR}/${name}.pid"
}

svc_stop() {
    local name
    name=$(svc_norm "$1")
    if has_systemd; then
        systemctl stop "$name" 2>/dev/null || true
        return 0
    fi
    local pid_file="${PID_DIR}/${name}.pid"
    [ -f "$pid_file" ] || return 0
    local pid
    pid=$(cat "$pid_file" 2>/dev/null || true)
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || true
        local i
        for i in 1 2 3 4 5 6; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 0.5
        done
        kill -0 "$pid" 2>/dev/null && kill -KILL "$pid" 2>/dev/null || true
    fi
    rm -f "$pid_file"
}

svc_restart() {
    local name
    name=$(svc_norm "$1")
    if has_systemd; then
        systemctl restart "$name"
        return $?
    fi
    svc_stop "$name"
    sleep 1
    svc_start "$name"
}

svc_enable() {
    if has_systemd; then
        systemctl enable "$(svc_norm "$1")" >/dev/null 2>&1 || true
    fi
}

svc_disable() {
    if has_systemd; then
        systemctl disable "$(svc_norm "$1")" 2>/dev/null || true
    fi
}

svc_daemon_reload() {
    if has_systemd; then
        systemctl daemon-reload
    fi
}

svc_tail_log() {
    local name
    name=$(svc_norm "$1")
    local lines=${2:-10}
    if svc_resolve "$name" && [ -f "$SVC_LOG" ]; then
        tail -n "$lines" "$SVC_LOG" 2>/dev/null || true
    elif has_systemd; then
        journalctl -u "$name" --no-pager -n "$lines" 2>/dev/null | tail -n "$lines" || true
    fi
}

# ==================== PORT ALLOCATION & FIREWALL ====================

is_port_busy() {
    local port=$1
    if grep -qE ":${port}:" "$INSTANCES_FILE" 2>/dev/null; then
        return 0
    fi
    if [ "$port" -eq "$UPSTREAM_XRAY_PORT" ]; then
        return 0
    fi
    if command -v ss &>/dev/null && ss -ltn "sport = :${port}" 2>/dev/null | grep -qE ":${port}\b"; then
        return 0
    fi
    return 1
}

get_next_port() {
    local kind=$1
    # shellcheck source=/dev/null
    source "$PORT_ALLOC_FILE"

    local min max last var_name
    case "$kind" in
        tor)
            min=${TOR_MIN:-9080}; max=${TOR_MAX:-9999}; last=${TOR_LAST:-9079}; var_name="TOR_LAST"
            ;;
        psiphon_socks)
            min=${PSIPHON_SOCKS_MIN:-1080}; max=${PSIPHON_SOCKS_MAX:-1999}; last=${PSIPHON_SOCKS_LAST:-1079}; var_name="PSIPHON_SOCKS_LAST"
            ;;
        psiphon_http)
            min=${PSIPHON_HTTP_MIN:-8080}; max=${PSIPHON_HTTP_MAX:-8999}; last=${PSIPHON_HTTP_LAST:-8079}; var_name="PSIPHON_HTTP_LAST"
            ;;
        *)
            return 1
            ;;
    esac

    local span=$((max - min + 1))
    local candidate=$last
    local i
    for ((i = 0; i < span; i++)); do
        candidate=$((candidate + 1))
        if [ "$candidate" -gt "$max" ] || [ "$candidate" -lt "$min" ]; then
            candidate=$min
        fi
        if ! is_port_busy "$candidate"; then
            if grep -q "^${var_name}=" "$PORT_ALLOC_FILE"; then
                sed -i "s/^${var_name}=.*/${var_name}=${candidate}/" "$PORT_ALLOC_FILE"
            else
                echo "${var_name}=${candidate}" >> "$PORT_ALLOC_FILE"
            fi
            echo "$candidate"
            return 0
        fi
    done

    set_error "No free port available in ${kind} range (${min}-${max})"
    return 1
}

get_next_port_tor() { get_next_port tor; }
get_next_port_psiphon_socks() { get_next_port psiphon_socks; }
get_next_port_psiphon_http() { get_next_port psiphon_http; }

sync_firewall() {
    [ "${ORBITALX_NO_FIREWALL:-0}" = "1" ] && return 0
    has_systemd || return 0
    command -v iptables &>/dev/null || return 0

    iptables -N "$FW_CHAIN" 2>/dev/null || true
    if ! iptables -C INPUT -j "$FW_CHAIN" 2>/dev/null; then
        iptables -I INPUT 1 -j "$FW_CHAIN"
    fi
    iptables -F "$FW_CHAIN"

    local ports=()
    if [ -s "$INSTANCES_FILE" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            local id type country port port2 rest
            IFS=':' read -r id type country port port2 rest <<< "$line"
            [ -n "$port" ] && ports+=("$port")
            if [ "$type" = "PSIPHON" ] && [ -n "$port2" ]; then
                ports+=("$port2")
            fi
        done < "$INSTANCES_FILE"
    fi

    if [ -f "$UPSTREAM_XRAY_CONFIG" ]; then
        ports+=("$UPSTREAM_XRAY_PORT")
    fi

    local p holder
    for p in "${ports[@]}"; do
        [[ "$p" =~ ^[0-9]+$ ]] || continue
        holder=$(ss -ltnp "sport = :${p}" 2>/dev/null | tail -n +2 || true)
        if [ -n "$holder" ] && ! echo "$holder" | grep -qE "tor|ConsoleClient|xray"; then
            continue
        fi
        iptables -A "$FW_CHAIN" ! -i lo -p tcp --dport "$p" -j DROP
    done
}

install_firewall_service() {
    [ "${ORBITALX_NO_FIREWALL:-0}" = "1" ] && return 0
    has_systemd || return 0
    command -v iptables &>/dev/null || return 0
    cat > /etc/systemd/system/orbitalx-firewall.service << 'EOF'
[Unit]
Description=OrbitalX Loopback SOCKS Firewall Rules
After=network.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/orbitalx sync-firewall
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
    svc_daemon_reload
    svc_enable orbitalx-firewall.service
    sync_firewall
}

remove_firewall_rules() {
    command -v iptables &>/dev/null || return 0
    while iptables -D INPUT -j "$FW_CHAIN" 2>/dev/null; do :; done
    iptables -F "$FW_CHAIN" 2>/dev/null || true
    iptables -X "$FW_CHAIN" 2>/dev/null || true
}

get_monitor_interval() {
    if [ -f "$MONITOR_INTERVAL_FILE" ]; then
        cat "$MONITOR_INTERVAL_FILE"
    else
        echo "$DEFAULT_MONITOR_INTERVAL"
    fi
}

generate_instance_id() {
    local type=$1
    local country=$2
    local count=1
    while grep -q "^${type}-${country}-${count}:" "$INSTANCES_FILE" 2>/dev/null; do
        count=$((count + 1))
    done
    echo "${type}-${country}-${count}"
}

# Parse a single instances.conf row safely regardless of 6-field (PSIPHON) or 7-field (TOR) layout
parse_instance_line() {
    local line=$1
    IFS=':' read -r _id _type _country _port _port2 _field6 _field7 <<< "$line"
    INST_ID="$_id"
    INST_TYPE="$_type"
    INST_COUNTRY="$_country"
    INST_PORT="$_port"
    INST_PORT2="$_port2"
    if [ "$_type" = "TOR" ]; then
        INST_IP="$_field6"
        INST_STATUS="${_field7:-active}"
    else
        INST_IP=""
        INST_STATUS="${_field6:-active}"
    fi
}

update_instance_record() {
    local target_id=$1
    local new_status=$2
    local new_ip=${3:-}
    [ -f "$INSTANCES_FILE" ] || return 0

    local tmp="${INSTANCES_FILE}.tmp.$$"
    : > "$tmp"
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        parse_instance_line "$line"
        if [ "$INST_ID" = "$target_id" ]; then
            local st="${new_status:-$INST_STATUS}"
            if [ "$INST_TYPE" = "TOR" ]; then
                local ip="${new_ip:-$INST_IP}"
                echo "${INST_ID}:TOR:${INST_COUNTRY}:${INST_PORT}:${INST_PORT2}:${ip}:${st}" >> "$tmp"
            else
                echo "${INST_ID}:PSIPHON:${INST_COUNTRY}:${INST_PORT}:${INST_PORT2}:${st}" >> "$tmp"
            fi
        else
            echo "$line" >> "$tmp"
        fi
    done < "$INSTANCES_FILE"
    mv "$tmp" "$INSTANCES_FILE"
    chmod 0640 "$INSTANCES_FILE"
    chown root:"$SERVICE_USER" "$INSTANCES_FILE" 2>/dev/null || true
}

