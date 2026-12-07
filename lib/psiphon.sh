#!/bin/bash
# OrbitalX module: psiphon

create_default_psiphon_config() {
    if [ -f "$PSIPHON_DEFAULT_CONFIG" ] && jq -e '.RemoteServerListUrl' "$PSIPHON_DEFAULT_CONFIG" &>/dev/null; then
        return 0
    fi
    mkdir -p "$CORE_DIR"
    cat > "$PSIPHON_DEFAULT_CONFIG" << 'EOF'
{
  "LocalHttpProxyPort": 8081,
  "LocalSocksProxyPort": 1081,
  "EgressRegion": "US",
  "ListenInterface": "lo",
  "EmitDiagnosticNotices": true,
  "EstablishTunnelTimeoutSeconds": 0,
  "PropagationChannelId": "FFFFFFFFFFFFFFFF",
  "RemoteServerListDownloadFilename": "remote_server_list",
  "RemoteServerListSignaturePublicKey": "MIICIDANBgkqhkiG9w0BAQEFAAOCAg0AMIICCAKCAgEAt7Ls+/39r+T6zNW7GiVpJfzq/xvL9SBH5rIFnk0RXYEYavax3WS6HOD35eTAqn8AniOwiH+DOkvgSKF2caqk/y1dfq47Pdymtwzp9ikpB1C5OfAysXzBiwVJlCdajBKvBZDerV1cMvRzCKvKwRmvDmHgphQQ7WfXIGbRbmmk6opMBh3roE42KcotLFtqp0RRwLtcBRNtCdsrVsjiI1Lqz/lH+T61sGjSjQ3CHMuZYSQJZo/KrvzgQXpkaCTdbObxHqb6/+i1qaVOfEsvjoiyzTxJADvSytVtcTjijhPEV6XskJVHE1Zgl+7rATr/pDQkw6DPCNBS1+Y6fy7GstZALQXwEDN/qhQI9kWkHijT8ns+i1vGg00Mk/6J75arLhqcodWsdeG/M/moWgqQAnlZAGVtJI1OgeF5fsPpXu4kctOfuZlGjVZXQNW34aOzm8r8S0eVZitPlbhcPiR4gT/aSMz/wd8lZlzZYsje/Jr8u/YtlwjjreZrGRmG8KMOzukV3lLmMppXFMvl4bxv6YFEmIuTsOhbLTwFgh7KYNjodLj/LsqRVfwz31PgWQFTEPICV7GCvgVlPRxnofqKSjgTWI4mxDhBpVcATvaoBl1L/6WLbFvBsoAUBItWwctO2xalKxF5szhGm8lccoc5MZr8kfE0uxMgsxz4er68iCID+rsCAQM=",
  "RemoteServerListUrl": "https://s3.amazonaws.com//psiphon/web/mjr4-p23r-puwl/server_list_compressed",
  "SponsorId": "FFFFFFFFFFFFFFFF",
  "UseIndistinguishableTLS": true
}
EOF
    chmod 0640 "$PSIPHON_DEFAULT_CONFIG"
    chown root:"$SERVICE_USER" "$PSIPHON_DEFAULT_CONFIG" 2>/dev/null || true
    print_info "Default Psiphon config initialized at $PSIPHON_DEFAULT_CONFIG"
}

download_core_bundle() {
    local arch
    arch=$(detect_arch)
    if [ "$arch" = "unsupported" ]; then
        print_warn "Unsupported CPU architecture $(uname -m) for prebuilt core bundle."
        return 1
    fi

    local target_ver
    target_ver=$(get_version)
    local url="${RELEASE_BASE_URL}/orbitalx-core-linux-${arch}.tar.gz"
    local tag_url="https://github.com/${REPO_OWNER_REPO}/releases/download/v${target_ver}/orbitalx-core-linux-${arch}.tar.gz"
    local tmp_dir
    tmp_dir=$(mktemp -d)
    local tmp_tar="${tmp_dir}/core.tar.gz"

    print_info "Downloading OrbitalX core bundle (${arch})..."
    if ! curl -fsSL --max-time 60 "$tag_url" -o "$tmp_tar" || [ ! -s "$tmp_tar" ]; then
        if ! curl -fsSL --max-time 60 "$url" -o "$tmp_tar" || [ ! -s "$tmp_tar" ]; then
            rm -rf "$tmp_dir"
            return 1
        fi
    fi

    if ! tar -xzf "$tmp_tar" -C "$tmp_dir" 2>/dev/null || [ ! -f "${tmp_dir}/ConsoleClient" ]; then
        rm -rf "$tmp_dir"
        return 1
    fi

    chmod 0755 "${tmp_dir}/ConsoleClient"
    if ! "${tmp_dir}/ConsoleClient" -version &>/dev/null; then
        rm -rf "$tmp_dir"
        return 1
    fi

    mkdir -p "$CORE_DIR"
    rm -f "$PSIPHON_BIN"
    install -m 0755 -o root -g root "${tmp_dir}/ConsoleClient" "$PSIPHON_BIN"
    if [ -f "${tmp_dir}/xray" ]; then
        install -m 0755 -o root -g root "${tmp_dir}/xray" "$XRAY_BIN"
        print_info "Installed Xray-core binary to $XRAY_BIN"
    fi
    if [ -f "${tmp_dir}/orbitalx-ctl" ]; then
        install -m 0755 -o root -g root "${tmp_dir}/orbitalx-ctl" "$CTL_BIN"
        ln -sf "$CTL_BIN" /usr/local/bin/orbitalx-ctl
        print_info "Installed orbitalx-ctl binary to $CTL_BIN"
    fi
    if [ -f "${tmp_dir}/core-version.txt" ]; then
        install -m 0644 -o root -g root "${tmp_dir}/core-version.txt" "$CORE_VERSION_FILE"
    fi

    rm -rf "$tmp_dir"
    print_info "Installed Psiphon ConsoleClient to $PSIPHON_BIN"
    return 0
}

build_psiphon_from_source() {
    if ! command -v go &>/dev/null || ! command -v git &>/dev/null; then
        return 1
    fi
    print_info "Building ConsoleClient from Psiphon-Labs/psiphon-tunnel-core..."
    local build_dir
    build_dir=$(mktemp -d)
    if ! git clone --depth 1 https://github.com/Psiphon-Labs/psiphon-tunnel-core.git "$build_dir"; then
        rm -rf "$build_dir"
        return 1
    fi
    if ! (cd "${build_dir}/ConsoleClient" && CGO_ENABLED=0 go build -ldflags "-s -w" -o "${build_dir}/ConsoleClient.bin" .); then
        rm -rf "$build_dir"
        return 1
    fi
    if [ -x "$CTL_BIN" ]; then
        ln -sf "$CTL_BIN" /usr/local/bin/orbitalx-ctl
    fi
    mkdir -p "$CORE_DIR"
    install -m 0755 -o root -g root "${build_dir}/ConsoleClient.bin" "$PSIPHON_BIN"
    git -C "$build_dir" rev-parse --short HEAD > "$CORE_VERSION_FILE" 2>/dev/null || true
    rm -rf "$build_dir"
    return 0
}

install_psiphon() {
    local force="${1:-0}"
    mkdir -p "$CORE_DIR"
    chmod 0755 "$CORE_DIR"

    if [ "$force" -eq 0 ] && [ -x "$PSIPHON_BIN" ] && [ -x "$CTL_BIN" ] && "$PSIPHON_BIN" -version &>/dev/null; then
        create_default_psiphon_config
        return 0
    fi

    if download_core_bundle; then
        create_default_psiphon_config
        return 0
    fi

    print_warn "Prebuilt core bundle unavailable; trying source build..."
    if build_psiphon_from_source; then
        create_default_psiphon_config
        return 0
    fi

    if [ -x "$PSIPHON_LEGACY_BIN" ] && "$PSIPHON_LEGACY_BIN" -version &>/dev/null; then
        print_warn "Using existing legacy Psiphon binary at $PSIPHON_LEGACY_BIN"
        ln -sf "$PSIPHON_LEGACY_BIN" "$PSIPHON_BIN"
        create_default_psiphon_config
        return 0
    fi

    if [ "$(detect_arch)" = "amd64" ]; then
        print_warn "Falling back to legacy SpherionOS Psiphon binary..."
        local tmp_bin="/tmp/psiphon-legacy-$$"
        if curl -fsSL --max-time 60 "$PSIPHON_LEGACY_BIN_URL" -o "$tmp_bin" && [ -s "$tmp_bin" ]; then
            chmod 0755 "$tmp_bin"
            if "$tmp_bin" -version &>/dev/null; then
                install -m 0755 -o root -g root "$tmp_bin" "$PSIPHON_BIN"
                rm -f "$tmp_bin"
                create_default_psiphon_config
                return 0
            fi
        fi
        rm -f "$tmp_bin"
    fi

    set_error "Failed to install Psiphon ConsoleClient binary."
    return 1
}

# ==================== PSIPHON & UPSTREAM FUNCTIONS ====================

get_effective_upstream_url() {
    [ -f "$UPSTREAM_FILE" ] || { echo ""; return; }
    local mode
    mode=$(jq -r '.mode // "none"' "$UPSTREAM_FILE" 2>/dev/null || echo "none")
    case "$mode" in
        proxy) jq -r '.proxy_url // ""' "$UPSTREAM_FILE" 2>/dev/null ;;
        v2ray) echo "socks5://127.0.0.1:${UPSTREAM_XRAY_PORT}" ;;
        *) echo "" ;;
    esac
}

render_psiphon_config() {
    local instance_id=$1
    local country=$2
    local socks_port=$3
    local http_port=$4

    local instance_dir="${PSIPHON_BASE_DIR}/${instance_id}"
    local config_file="${instance_dir}/config.json"
    mkdir -p "$instance_dir"
    chown -R "${SERVICE_USER}:${SERVICE_USER}" "$instance_dir"
    chmod 0700 "$instance_dir"

    local base_json="$PSIPHON_DEFAULT_CONFIG"
    if [ -f "$PSIPHON_EXTRA_CONFIG" ] && jq -e 'type == "object"' "$PSIPHON_EXTRA_CONFIG" &>/dev/null; then
        base_json="$PSIPHON_EXTRA_CONFIG"
    fi

    local egress_region="$country"
    [ "$country" = "ANY" ] && egress_region=""

    local upstream_url listen_iface="lo"
    upstream_url=$(get_effective_upstream_url)
    if [ "$ORBITALX_BIND_ADDR" != "127.0.0.1" ] && [ "$ORBITALX_BIND_ADDR" != "lo" ]; then
        listen_iface="$ORBITALX_BIND_ADDR"
    fi

    local tmp_cfg="${config_file}.tmp.$$"
    jq \
        --arg region "$egress_region" \
        --argjson socks "$socks_port" \
        --argjson http "$http_port" \
        --arg datadir "$instance_dir" \
        --arg upstream "$upstream_url" \
        --arg listen "$listen_iface" \
        '
        .UseIndistinguishableTLS = (.UseIndistinguishableTLS // true)
        | .EmitDiagnosticNotices = true
        | .EstablishTunnelTimeoutSeconds = (.EstablishTunnelTimeoutSeconds // 0)
        | .DisableLocalHTTPProxy = (.DisableLocalHTTPProxy // false)
        | (if $upstream != "" then .UpstreamProxyUrl = $upstream else . end)
        | .EgressRegion = $region
        | .LocalSocksProxyPort = $socks
        | .LocalHttpProxyPort = $http
        | .ListenInterface = $listen
        | .DisableLocalSocksProxy = false
        | .DataRootDirectory = $datadir
        ' "$base_json" > "$tmp_cfg"

    mv "$tmp_cfg" "$config_file"
    chmod 0640 "$config_file"
    chown root:"$SERVICE_USER" "$config_file" 2>/dev/null || true
}

write_psiphon_unit() {
    local instance_id=$1
    local instance_dir="${PSIPHON_BASE_DIR}/${instance_id}"
    local config_file="${instance_dir}/config.json"
    local log_file="${LOG_DIR}/psiphon_${instance_id}.log"
    local service_file="/etc/systemd/system/orbitalx-psiphon-${instance_id}.service"

    cat > "$service_file" << EOF
[Unit]
Description=OrbitalX Psiphon Instance - ${instance_id}
After=network-online.target orbitalx-upstream.service
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
WorkingDirectory=${instance_dir}
ExecStart=${PSIPHON_BIN} -config ${config_file}
StandardOutput=append:${log_file}
StandardError=append:${log_file}
Restart=always
RestartSec=10
User=${SERVICE_USER}
Group=${SERVICE_USER}
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=${instance_dir} ${LOG_DIR}
MemoryMax=512M
KillMode=process
KillSignal=SIGTERM
LimitNOFILE=65535
TimeoutStartSec=30

[Install]
WantedBy=multi-user.target
EOF
}

wait_for_psiphon_ready() {
    local instance_id=$1
    local socks_port=$2
    local max_wait=${3:-45}
    local elapsed=0
    while [ "$elapsed" -lt "$max_wait" ]; do
        if ! svc_is_active "orbitalx-psiphon-${instance_id}"; then
            return 1
        fi
        local state
        state=$(get_psiphon_live_state "$instance_id" "$socks_port")
        if [[ "$state" == active:* ]]; then
            return 0
        fi
        sleep 2
        elapsed=$((elapsed + 2))
    done
    return 2
}

psiphon_create_instance() {
    local country=$1
    ensure_service_user || return 1

    if [ ! -x "$PSIPHON_BIN" ] || ! "$PSIPHON_BIN" -version &>/dev/null; then
        set_error "Psiphon ConsoleClient not found or not executable at $PSIPHON_BIN. Run 'orbitalx install'."
        return 1
    fi

    create_default_psiphon_config

    local valid=0 reg
    for reg in "${PSIPHON_VALID_REGIONS[@]}"; do
        if [[ "$reg" == "$country" ]]; then
            valid=1
            break
        fi
    done
    if [ $valid -eq 0 ]; then
        set_error "Invalid country code for Psiphon: $country"
        return 1
    fi

    local socks_port http_port instance_id result_file
    socks_port=$(get_next_port_psiphon_socks) || return 1
    http_port=$(get_next_port_psiphon_http) || return 1
    instance_id=$(generate_instance_id "PSIPHON" "$country")
    result_file="/tmp/orbitalx_create_result_$$"

    render_psiphon_config "$instance_id" "$country" "$socks_port" "$http_port"
    if has_systemd; then
        write_psiphon_unit "$instance_id"
        svc_daemon_reload
        svc_enable "orbitalx-psiphon-${instance_id}"
    fi
    svc_start "orbitalx-psiphon-${instance_id}"

    local ready_rc=0
    wait_for_psiphon_ready "$instance_id" "$socks_port" 45 || ready_rc=$?

    if [ "$ready_rc" -eq 1 ]; then
        local error_log
        error_log=$(svc_tail_log "orbitalx-psiphon-${instance_id}" 10)
        set_error "Psiphon instance ${instance_id} failed to start.\n${error_log}"
        svc_disable "orbitalx-psiphon-${instance_id}"
        rm -f "/etc/systemd/system/orbitalx-psiphon-${instance_id}.service"
        rm -rf "${PSIPHON_BASE_DIR:?}/${instance_id}"
        svc_daemon_reload
        return 1
    fi

    echo "${instance_id}:PSIPHON:${country}:${socks_port}:${http_port}:active" >> "$INSTANCES_FILE"
    sync_firewall

    local landed
    landed=$(get_psiphon_connected_region "$instance_id")
    if [ "$ready_rc" -eq 0 ]; then
        log_info "Created Psiphon instance ${instance_id} (SOCKS: $socks_port, HTTP: $http_port, Exit: ${landed})"
        print_info "Psiphon ${instance_id} connected ($(get_full_name "$country") -> exit ${landed}) on 127.0.0.1:${socks_port}"
    else
        log_warn "Created Psiphon instance ${instance_id} (SOCKS: $socks_port) - still connecting in background"
        print_warn "Psiphon ${instance_id} started on 127.0.0.1:${socks_port} (still connecting; check 'orbitalx list')"
    fi

    cat > "$result_file" << EOF
instance_id=${instance_id}
socks_port=${socks_port}
http_port=${http_port}
country=${country}
landed_region=${landed}
type=PSIPHON
EOF
    return 0
}

psiphon_remove_instance() {
    local instance_id=$1
    if ! grep -q "^${instance_id}:" "$INSTANCES_FILE" 2>/dev/null; then
        set_error "Instance ${instance_id} not found"
        return 1
    fi

    svc_stop "orbitalx-psiphon-${instance_id}"
    svc_disable "orbitalx-psiphon-${instance_id}"
    rm -f "/etc/systemd/system/orbitalx-psiphon-${instance_id}.service"
    svc_daemon_reload

    rm -rf "${PSIPHON_BASE_DIR:?}/${instance_id}"
    sed -i "/^${instance_id}:/d" "$INSTANCES_FILE"
    sync_firewall
    log_info "Removed Psiphon instance ${instance_id}"
    print_info "Psiphon ${instance_id} removed"
    return 0
}

psiphon_start_instance() {
    local instance_id=$1
    svc_start "orbitalx-psiphon-${instance_id}"
    update_instance_record "$instance_id" "active"
    log_info "Started Psiphon ${instance_id}"
    print_info "Psiphon ${instance_id} started"
}

psiphon_stop_instance() {
    local instance_id=$1
    svc_stop "orbitalx-psiphon-${instance_id}"
    update_instance_record "$instance_id" "stopped"
    log_info "Stopped Psiphon ${instance_id}"
    print_info "Psiphon ${instance_id} stopped"
}

psiphon_restart_instance() {
    psiphon_stop_instance "$1"
    sleep 2
    psiphon_start_instance "$1"
}

psiphon_show_log() {
    local instance_id=$1
    local log_file="${LOG_DIR}/psiphon_${instance_id}.log"
    if [ ! -f "$log_file" ]; then
        dialog --msgbox "Log file not found: ${log_file}" 6 50
        return 1
    fi
    dialog --title "Psiphon Log - ${instance_id}" --tailbox "$log_file" 20 80
}

reapply_all_psiphon_configs() {
    [ -s "$INSTANCES_FILE" ] || return 0
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        parse_instance_line "$line"
        if [ "$INST_TYPE" = "PSIPHON" ]; then
            render_psiphon_config "$INST_ID" "$INST_COUNTRY" "$INST_PORT" "$INST_PORT2"
            if svc_is_active "orbitalx-psiphon-${INST_ID}"; then
                svc_restart "orbitalx-psiphon-${INST_ID}"
            fi
        fi
    done < "$INSTANCES_FILE"
}

set_psiphon_extra_config() {
    local source_arg=${1:-}
    local tmp_json
    tmp_json=$(mktemp)

    if [ "$source_arg" = "clear" ] || [ "$source_arg" = "reset" ]; then
        rm -f "$PSIPHON_EXTRA_CONFIG"
        rm -f "$tmp_json"
        print_info "Cleared custom Psiphon deployment config. Reverted to default."
        reapply_all_psiphon_configs
        return 0
    elif [ "$source_arg" = "-" ]; then
        cat > "$tmp_json"
    elif [ -n "$source_arg" ] && [ -f "$source_arg" ]; then
        cp "$source_arg" "$tmp_json"
    else
        set_error "Provide a JSON file path, '-' for stdin, or 'clear'."
        rm -f "$tmp_json"
        return 1
    fi

    if ! jq -e 'type == "object"' "$tmp_json" &>/dev/null; then
        set_error "Invalid Psiphon config: must be a valid JSON object."
        rm -f "$tmp_json"
        return 1
    fi

    mv "$tmp_json" "$PSIPHON_EXTRA_CONFIG"
    chmod 0640 "$PSIPHON_EXTRA_CONFIG"
    chown root:"$SERVICE_USER" "$PSIPHON_EXTRA_CONFIG" 2>/dev/null || true
    print_info "Saved custom Psiphon config to $PSIPHON_EXTRA_CONFIG and updated instances."
    reapply_all_psiphon_configs
    return 0
}

