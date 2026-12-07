#!/bin/bash
# OrbitalX module: monitor

# ==================== MONITOR DAEMON ====================

restart_with_conditions() {
    local id=$1
    local type=$2
    local port=$3
    local max_latency=${4:-0}
    local require_new_ip=${5:-0}
    local require_gemini=${6:-0}
    local max_retries=${7:-5}

    local old_ip=""
    [ "$require_new_ip" -eq 1 ] && old_ip=$(get_socks_exit_ip "$port")

    local attempt
    for ((attempt = 1; attempt <= max_retries; attempt++)); do
        if [ "$type" = "TOR" ]; then
            svc_restart "orbitalx-tor-${id}"
            sleep 6
        else
            svc_restart "orbitalx-psiphon-${id}"
            wait_for_psiphon_ready "$id" "$port" 40 || true
        fi

        local res ok latency ip gemini
        res=$(probe_instance "$id" "$require_gemini" || true)
        ok=$(echo "$res" | sed -n 's/.*ok=\([^|]*\).*/\1/p')
        latency=$(echo "$res" | sed -n 's/.*latency_ms=\([^|]*\).*/\1/p')
        ip=$(echo "$res" | sed -n 's/.*ip=\([^|]*\).*/\1/p')
        gemini=$(echo "$res" | sed -n 's/.*gemini=\([^|]*\).*/\1/p')

        [ "$ok" = "1" ] || continue
        if [ "$max_latency" -gt 0 ] && [ "${latency:-99999}" -gt "$max_latency" ]; then
            continue
        fi
        if [ "$require_new_ip" -eq 1 ] && [ -n "$old_ip" ] && [ "$ip" = "$old_ip" ]; then
            continue
        fi
        if [ "$require_gemini" -eq 1 ] && [[ "$gemini" != ok* ]]; then
            continue
        fi

        [ "$type" = "TOR" ] && [ -n "$ip" ] && update_instance_record "$id" "active" "$ip"
        log_info "Auto-restart succeeded for ${id} (attempt ${attempt}, IP=${ip:-?}, latency=${latency}ms)"
        return 0
    done

    log_warn "Auto-restart reached max retries (${max_retries}) for ${id}"
    return 1
}

boot_active_services() {
    ensure_service_user || return 1
    create_dirs
    create_default_psiphon_config

    local up_mode
    up_mode=$(jq -r '.mode // "none"' "$UPSTREAM_FILE" 2>/dev/null || echo "none")
    if [ "$up_mode" = "v2ray" ] && [ -f "$UPSTREAM_XRAY_CONFIG" ]; then
        svc_start orbitalx-upstream.service || true
        sleep 1
    fi

    [ -s "$INSTANCES_FILE" ] || return 0
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        parse_instance_line "$line"
        [ "$INST_STATUS" = "stopped" ] && continue
        if [ "$INST_TYPE" = "TOR" ]; then
            local data_dir="${DATA_DIR}/${INST_ID}"
            mkdir -p "$data_dir"
            chown -R "${SERVICE_USER}:${SERVICE_USER}" "$data_dir"
            chmod 0700 "$data_dir"
            svc_start "orbitalx-tor-${INST_ID}" || true
        elif [ "$INST_TYPE" = "PSIPHON" ]; then
            render_psiphon_config "$INST_ID" "$INST_COUNTRY" "$INST_PORT" "$INST_PORT2"
            svc_start "orbitalx-psiphon-${INST_ID}" || true
        fi
    done < "$INSTANCES_FILE"
}

monitor_daemon() {
    log_info "Monitor daemon started."
    # One-time migration if upgraded from a legacy version whose updater only restarted monitor
    if has_systemd && { [ ! -f /etc/systemd/system/orbitalx-firewall.service ] || [ ! -x "$PSIPHON_BIN" ] || grep -ql '^User=root$' /etc/systemd/system/orbitalx-psiphon-*.service /etc/systemd/system/orbitalx-tor-*.service 2>/dev/null; }; then
        log_info "Detected unmigrated setup; running migration..."
        install_missing_packages || true
        install_psiphon 0 || true
        install_firewall_service || true
        migrate_existing_setup || true
    fi
    while true; do
        local interval
        interval=$(get_monitor_interval)
        [[ "$interval" =~ ^[0-9]+$ ]] && [ "$interval" -ge 30 ] || interval="$DEFAULT_MONITOR_INTERVAL"

        # Scheduled auto-restart check
        local due_autorestart=0
        # shellcheck source=/dev/null
        source "$AUTORESTART_CONF" 2>/dev/null || true
        if [ "${AUTORESTART_HOURS:-0}" -gt 0 ]; then
            local now last_run=0
            now=$(date +%s)
            [ -f "$LAST_AUTORESTART_FILE" ] && last_run=$(cat "$LAST_AUTORESTART_FILE" 2>/dev/null || echo 0)
            if [ $((now - last_run)) -ge $((AUTORESTART_HOURS * 3600)) ]; then
                due_autorestart=1
                echo "$now" > "$LAST_AUTORESTART_FILE"
            fi
        fi

        if [ -s "$INSTANCES_FILE" ]; then
            while IFS= read -r line; do
                [ -z "$line" ] && continue
                parse_instance_line "$line"
                [ "$INST_STATUS" = "stopped" ] && continue

                local unit="orbitalx-psiphon-${INST_ID}"
                [ "$INST_TYPE" = "TOR" ] && unit="orbitalx-tor-${INST_ID}"

                if ! svc_is_active "$unit"; then
                    log_warn "Service $unit was inactive; restarting..."
                    svc_restart "$unit" || true
                    continue
                fi

                if [ "$due_autorestart" -eq 1 ]; then
                    restart_with_conditions "$INST_ID" "$INST_TYPE" "$INST_PORT" \
                        "${MAX_LATENCY_MS:-0}" "${REQUIRE_NEW_IP:-0}" "${REQUIRE_GEMINI:-0}" "${MAX_RETRIES:-5}" || true
                    sleep 3
                    continue
                fi

                local exit_ip
                exit_ip=$(get_socks_exit_ip "$INST_PORT")
                if [ "$INST_TYPE" = "TOR" ]; then
                    local need_rotate=0 ip_country=""
                    if [ -z "$exit_ip" ]; then
                        need_rotate=1
                    else
                        ip_country=$(get_ip_country "$exit_ip")
                        if [ -n "$ip_country" ] && [ "$ip_country" != "$INST_COUNTRY" ]; then
                            need_rotate=1
                        elif [ "$exit_ip" != "$INST_IP" ]; then
                            update_instance_record "$INST_ID" "active" "$exit_ip"
                        fi
                    fi

                    if [ "$need_rotate" -eq 1 ]; then
                        log_warn "Tor $INST_ID unreachable or country mismatch; rotating..."
                        local attempt new_ip="" new_cc="" rotated=0
                        for attempt in 1 2 3 4 5; do
                            rotate_tor_ip "$INST_PORT2" || true
                            sleep 4
                            new_ip=$(get_socks_exit_ip "$INST_PORT")
                            if [ -n "$new_ip" ]; then
                                new_cc=$(get_ip_country "$new_ip")
                                if [ -z "$new_cc" ] || [ "$new_cc" = "$INST_COUNTRY" ]; then
                                    update_instance_record "$INST_ID" "active" "$new_ip"
                                    log_info "Tor $INST_ID recovered (IP: $new_ip)"
                                    rotated=1
                                    break
                                fi
                            fi
                        done
                        [ "$rotated" -eq 0 ] && svc_restart "$unit" || true
                    fi
                else
                    if [ -z "$exit_ip" ]; then
                        log_warn "Psiphon $INST_ID tunnel unreachable; restarting..."
                        svc_restart "$unit" || true
                        wait_for_psiphon_ready "$INST_ID" "$INST_PORT" 35 || true
                    fi
                fi
            done < "$INSTANCES_FILE"
        fi

        sleep "$interval"
    done
}

