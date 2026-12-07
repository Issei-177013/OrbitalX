#!/bin/bash
# OrbitalX module: tor

# ==================== TOR FUNCTIONS ====================

get_tor_exit_ip() {
    get_socks_exit_ip "$1"
}

rotate_tor_ip() {
    local control_port=$1
    echo -e "AUTHENTICATE \"\"\r\nSIGNAL NEWNYM\r\nQUIT" | nc -w 3 127.0.0.1 "$control_port" > /dev/null 2>&1
    return $?
}

write_tor_unit() {
    local instance_id=$1
    local torrc_file="${DATA_DIR}/${instance_id}/torrc"
    local log_file="${LOG_DIR}/tor_${instance_id}.log"
    local service_file="/etc/systemd/system/orbitalx-tor-${instance_id}.service"

    cat > "$service_file" << EOF
[Unit]
Description=OrbitalX Tor Instance - ${instance_id}
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/tor -f ${torrc_file} --RunAsDaemon 0
StandardOutput=append:${log_file}
StandardError=append:${log_file}
Restart=on-failure
RestartSec=10
User=${SERVICE_USER}
Group=${SERVICE_USER}
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=${DATA_DIR}/${instance_id} ${LOG_DIR}
MemoryMax=512M
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
}

tor_create_instance() {
    local country=$1
    ensure_service_user || return 1

    local port control_port instance_id data_dir torrc_file result_file
    port=$(get_next_port_tor) || return 1
    control_port=$((port + 1000))
    while is_port_busy "$control_port"; do
        control_port=$((control_port + 1))
    done
    instance_id=$(generate_instance_id "TOR" "$country")
    data_dir="${DATA_DIR}/${instance_id}"
    result_file="/tmp/orbitalx_create_result_$$"
    torrc_file="${data_dir}/torrc"

    mkdir -p "$data_dir"
    cat > "$torrc_file" << EOF
SocksPort ${ORBITALX_BIND_ADDR}:${port}
ControlPort 127.0.0.1:${control_port}
DataDirectory ${data_dir}
ExitNodes {${country}}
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
    chmod 0640 "$torrc_file"

    if has_systemd; then
        write_tor_unit "$instance_id"
        svc_daemon_reload
        svc_enable "orbitalx-tor-${instance_id}"
    fi
    svc_start "orbitalx-tor-${instance_id}"

    sleep 5
    if ! svc_is_active "orbitalx-tor-${instance_id}"; then
        set_error "Tor instance ${instance_id} failed to start"
        svc_disable "orbitalx-tor-${instance_id}"
        rm -f "/etc/systemd/system/orbitalx-tor-${instance_id}.service"
        rm -rf "$data_dir"
        svc_daemon_reload
        return 1
    fi

    local exit_ip="" ip_country="" success=0 attempt
    for attempt in $(seq 1 10); do
        rotate_tor_ip "$control_port" || true
        sleep 3
        exit_ip=$(get_tor_exit_ip "$port")
        if [ -n "$exit_ip" ]; then
            ip_country=$(get_ip_country "$exit_ip")
            if [ "$ip_country" = "$country" ]; then
                success=1
                break
            fi
        fi
        sleep 2
    done

    if [ $success -eq 0 ]; then
        set_error "Could not get matching exit IP for ${instance_id} (${country})"
        svc_stop "orbitalx-tor-${instance_id}"
        svc_disable "orbitalx-tor-${instance_id}"
        rm -f "/etc/systemd/system/orbitalx-tor-${instance_id}.service"
        rm -rf "$data_dir"
        svc_daemon_reload
        return 1
    fi

    echo "${instance_id}:TOR:${country}:${port}:${control_port}:${exit_ip}:active" >> "$INSTANCES_FILE"
    sync_firewall
    log_info "Created Tor instance ${instance_id} on port ${port} with IP ${exit_ip}"
    print_info "Tor ${instance_id} created ($(get_full_name "$country")) on ${ORBITALX_BIND_ADDR}:${port} (IP: ${exit_ip})"

    cat > "$result_file" << EOF
instance_id=${instance_id}
port=${port}
exit_ip=${exit_ip}
country=${country}
type=TOR
control_port=${control_port}
EOF
    return 0
}

tor_remove_instance() {
    local instance_id=$1
    if ! grep -q "^${instance_id}:" "$INSTANCES_FILE" 2>/dev/null; then
        set_error "Instance ${instance_id} not found"
        return 1
    fi

    svc_stop "orbitalx-tor-${instance_id}"
    svc_disable "orbitalx-tor-${instance_id}"
    rm -f "/etc/systemd/system/orbitalx-tor-${instance_id}.service"
    svc_daemon_reload

    rm -rf "${DATA_DIR:?}/${instance_id}"
    sed -i "/^${instance_id}:/d" "$INSTANCES_FILE"
    sync_firewall
    log_info "Removed Tor instance ${instance_id}"
    print_info "Tor ${instance_id} removed"
    return 0
}

tor_start_instance() {
    local instance_id=$1
    svc_start "orbitalx-tor-${instance_id}"
    update_instance_record "$instance_id" "active"
    log_info "Started Tor ${instance_id}"
    print_info "Tor ${instance_id} started"
}

tor_stop_instance() {
    local instance_id=$1
    svc_stop "orbitalx-tor-${instance_id}"
    update_instance_record "$instance_id" "stopped"
    log_info "Stopped Tor ${instance_id}"
    print_info "Tor ${instance_id} stopped"
}

tor_restart_instance() {
    tor_stop_instance "$1"
    sleep 2
    tor_start_instance "$1"
}

tor_show_log() {
    local instance_id=$1
    local log_file="${LOG_DIR}/tor_${instance_id}.log"
    if [ ! -f "$log_file" ]; then
        dialog --msgbox "Log file not found: ${log_file}" 6 50
        return 1
    fi
    dialog --title "Tor Log - ${instance_id}" --tailbox "$log_file" 20 80
}

