#!/bin/bash
# OrbitalX module: backup

# ==================== XRAY SNIPPET & BACKUP/RESTORE ====================

generate_xray_snippet() {
    local outbounds_json="[]"
    outbounds_json=$(echo "$outbounds_json" | jq '. + [{"tag":"DIRECT","protocol":"freedom"},{"tag":"BLOCK","protocol":"blackhole"},{"tag":"DNS-OUT","protocol":"dns"}]')

    local first_tag=""
    if [ -s "$INSTANCES_FILE" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            parse_instance_line "$line"
            local tag="${INST_ID}"
            [ -z "$first_tag" ] && first_tag="$tag"
            outbounds_json=$(echo "$outbounds_json" | jq \
                --arg tag "$tag" --argjson port "$INST_PORT" \
                '. + [{"tag":$tag,"protocol":"socks","settings":{"servers":[{"address":"127.0.0.1","port":$port}]}}]')
        done < "$INSTANCES_FILE"
    fi

    local default_tag="${first_tag:-PSIPHON-DE-1}"
    jq -n --argjson outbounds "$outbounds_json" --arg sample "$default_tag" '
    {
      "_note": "Enable Inbound Sniffing (http, tls, quic) in Xray/3x-ui. Tor & Psiphon SOCKS5 are TCP-only: DNS is handled by Xray and QUIC (UDP:443) is blocked so v2rayNG works reliably.",
      "dns": {
        "servers": [
          "https+local://1.1.1.1/dns-query",
          "8.8.8.8"
        ]
      },
      "outbounds": $outbounds,
      "routing": {
        "domainStrategy": "IPIfNonMatch",
        "rules": [
          {
            "type": "field",
            "port": 53,
            "network": "udp",
            "outboundTag": "DNS-OUT"
          },
          {
            "type": "field",
            "protocol": ["quic"],
            "outboundTag": "BLOCK"
          },
          {
            "type": "field",
            "network": "udp",
            "port": 443,
            "outboundTag": "BLOCK"
          },
          {
            "type": "field",
            "inboundTag": ["sample-inbound"],
            "outboundTag": $sample
          }
        ]
      }
    }'
}

backup_config() {
    local out_path="${1:-/root/orbitalx-backup-$(date '+%Y%m%d-%H%M%S').tar.gz}"
    [ -d "$CONFIG_DIR" ] || { set_error "Config directory not found: $CONFIG_DIR"; return 1; }

    local tmp_dir
    tmp_dir=$(mktemp -d)
    mkdir -p "${tmp_dir}/orbitalx"
    cp -a "${CONFIG_DIR}/." "${tmp_dir}/orbitalx/"
    [ -f "$PSIPHON_DEFAULT_CONFIG" ] && cp -a "$PSIPHON_DEFAULT_CONFIG" "${tmp_dir}/psiphon.config"

    tar -czf "$out_path" -C "$tmp_dir" .
    chmod 0600 "$out_path"
    rm -rf "$tmp_dir"
    print_info "Backup saved to $out_path"
}

restore_config() {
    local in_path=$1
    if [ -z "$in_path" ] || [ ! -f "$in_path" ]; then
        set_error "Backup file not found: $in_path"
        return 1
    fi

    local tmp_dir
    tmp_dir=$(mktemp -d)
    if ! tar -xzf "$in_path" -C "$tmp_dir" 2>/dev/null || [ ! -d "${tmp_dir}/orbitalx" ]; then
        rm -rf "$tmp_dir"
        set_error "Invalid OrbitalX backup archive."
        return 1
    fi

    ensure_service_user || { rm -rf "$tmp_dir"; return 1; }
    create_dirs

    cp -a "${tmp_dir}/orbitalx/." "${CONFIG_DIR}/"
    if [ -f "${tmp_dir}/psiphon.config" ]; then
        cp -a "${tmp_dir}/psiphon.config" "$PSIPHON_DEFAULT_CONFIG"
        chmod 0640 "$PSIPHON_DEFAULT_CONFIG"
        chown root:"$SERVICE_USER" "$PSIPHON_DEFAULT_CONFIG" 2>/dev/null || true
    fi
    rm -rf "$tmp_dir"

    chown root:"$SERVICE_USER" "$INSTANCES_FILE" "$UPSTREAM_FILE" 2>/dev/null || true
    chmod 0640 "$INSTANCES_FILE" "$UPSTREAM_FILE" 2>/dev/null || true

    # Restore upstream service if v2ray mode
    local up_mode
    up_mode=$(jq -r '.mode // "none"' "$UPSTREAM_FILE" 2>/dev/null || echo "none")
    if [ "$up_mode" = "v2ray" ] && [ -f "$UPSTREAM_XRAY_CONFIG" ]; then
        if has_systemd; then
            write_upstream_unit
            svc_daemon_reload
            svc_enable orbitalx-upstream.service
        fi
        svc_restart orbitalx-upstream.service || true
    fi

    # Regenerate configs & units for all instances in restored instances.conf
    if [ -s "$INSTANCES_FILE" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            parse_instance_line "$line"
            if [ "$INST_TYPE" = "TOR" ]; then
                local data_dir="${DATA_DIR}/${INST_ID}"
                mkdir -p "$data_dir"
                cat > "${data_dir}/torrc" << EOF
SocksPort ${ORBITALX_BIND_ADDR}:${INST_PORT}
ControlPort 127.0.0.1:${INST_PORT2}
DataDirectory ${data_dir}
ExitNodes {${INST_COUNTRY}}
StrictNodes 1
NumEntryGuards 8
NewCircuitPeriod 86400
MaxCircuitDirtiness 86400
CircuitBuildTimeout 30
EnforceDistinctSubnets 0
LearnCircuitBuildTimeout 0
CircuitIdleTimeout 3600
EOF
                chown -R "${SERVICE_USER}:${SERVICE_USER}" "$data_dir"
                chmod 0700 "$data_dir"
                if has_systemd; then
                    write_tor_unit "$INST_ID"
                    svc_daemon_reload
                fi
                if [ "$INST_STATUS" = "active" ]; then
                    svc_enable "orbitalx-tor-${INST_ID}"
                    svc_start "orbitalx-tor-${INST_ID}" || true
                fi
            elif [ "$INST_TYPE" = "PSIPHON" ]; then
                render_psiphon_config "$INST_ID" "$INST_COUNTRY" "$INST_PORT" "$INST_PORT2"
                if has_systemd; then
                    write_psiphon_unit "$INST_ID"
                    svc_daemon_reload
                fi
                if [ "$INST_STATUS" = "active" ]; then
                    svc_enable "orbitalx-psiphon-${INST_ID}"
                    svc_start "orbitalx-psiphon-${INST_ID}" || true
                fi
            fi
        done < "$INSTANCES_FILE"
    fi

    sync_firewall
    print_info "Restore completed successfully."
}

