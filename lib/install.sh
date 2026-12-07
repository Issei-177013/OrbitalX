#!/bin/bash
# OrbitalX module: install

# ==================== CORE INSTALL/UPDATE/UNINSTALL ====================

migrate_existing_setup() {
    ensure_service_user || return 0
    create_dirs
    echo "${ORBITALX_BRANCH:-beta}" > "${CONFIG_DIR}/branch.conf"

    # Migrate legacy SpherionOS binary if ConsoleClient not installed yet
    if [ ! -e "$PSIPHON_BIN" ] && [ -x "$PSIPHON_LEGACY_BIN" ]; then
        ln -sf "$PSIPHON_LEGACY_BIN" "$PSIPHON_BIN"
    fi

    # Fix ownership of existing Tor/Psiphon data & log directories
    [ -d "$DATA_DIR" ] && chown -R "${SERVICE_USER}:${SERVICE_USER}" "$DATA_DIR" 2>/dev/null || true
    [ -d "$PSIPHON_BASE_DIR" ] && chown -R "${SERVICE_USER}:${SERVICE_USER}" "$PSIPHON_BASE_DIR" 2>/dev/null || true
    if [ -d "$LOG_DIR" ]; then
        chown "${SERVICE_USER}:${SERVICE_USER}" "${LOG_DIR}"/tor_*.log "${LOG_DIR}"/psiphon_*.log 2>/dev/null || true
    fi

    # Refresh existing units with non-root user & hardening, and restart active ones
    local to_restart=()
    if [ -s "$INSTANCES_FILE" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            parse_instance_line "$line"
            if [ "$INST_TYPE" = "TOR" ] && [ -f "/etc/systemd/system/orbitalx-tor-${INST_ID}.service" ]; then
                svc_is_active "orbitalx-tor-${INST_ID}" && to_restart+=("orbitalx-tor-${INST_ID}")
                has_systemd && write_tor_unit "$INST_ID"
            elif [ "$INST_TYPE" = "PSIPHON" ] && [ -f "/etc/systemd/system/orbitalx-psiphon-${INST_ID}.service" ]; then
                svc_is_active "orbitalx-psiphon-${INST_ID}" && to_restart+=("orbitalx-psiphon-${INST_ID}")
                render_psiphon_config "$INST_ID" "$INST_COUNTRY" "$INST_PORT" "$INST_PORT2"
                has_systemd && write_psiphon_unit "$INST_ID"
            fi
        done < "$INSTANCES_FILE"
        svc_daemon_reload
    fi
    sync_firewall

    local unit
    for unit in "${to_restart[@]}"; do
        print_info "Restarting migrated service: $unit"
        svc_restart "$unit" 2>/dev/null || true
    done
}

install_lib_files() {
    local dst_dir="/usr/local/lib/orbitalx"
    local src_dir="${1:-}"
    mkdir -p "$dst_dir"
    local m
    for m in "${ORBITALX_MODULES[@]}"; do
        if [ -n "$src_dir" ] && [ -f "${src_dir}/${m}.sh" ] && [ "$src_dir" != "$dst_dir" ]; then
            cp "${src_dir}/${m}.sh" "${dst_dir}/${m}.sh"
            chmod 0644 "${dst_dir}/${m}.sh"
        elif [ ! -f "${dst_dir}/${m}.sh" ] || [ "${2:-0}" = "1" ]; then
            local tmp_mod="/tmp/orbitalx_mod_${m}_$$.sh"
            if curl -fsSL --max-time 20 "${REPO_RAW_BASE}/lib/${m}.sh" -o "$tmp_mod" && [ -s "$tmp_mod" ]; then
                chmod 0644 "$tmp_mod"
                mv "$tmp_mod" "${dst_dir}/${m}.sh"
            else
                rm -f "$tmp_mod"
                set_error "Failed to download module lib/${m}.sh"
                return 1
            fi
        fi
    done
}

install_core() {
    check_root
    check_prerequisites || return 1
    create_dirs
    echo "${ORBITALX_BRANCH:-beta}" > "${CONFIG_DIR}/branch.conf"

    print_info "Installing OrbitalX script and modules..."
    local script_path
    script_path=$(realpath "$0" 2>/dev/null || echo "")

    local tmp_script="/tmp/orbitalx_install.sh"
    local tmp_version="/tmp/orbitalx_version"

    if curl -fsSL --max-time 30 "$REPO_RAW_URL_SCRIPT" -o "$tmp_script" && [ -s "$tmp_script" ]; then
        if curl -fsSL --max-time 15 "$REPO_RAW_URL_VERSION" -o "$tmp_version" && [ -s "$tmp_version" ]; then
            mv "$tmp_version" /usr/local/bin/VERSION
        elif [ -f "$(dirname "$script_path")/VERSION" ]; then
            cp "$(dirname "$script_path")/VERSION" /usr/local/bin/VERSION
        else
            echo "$VERSION" > /usr/local/bin/VERSION
        fi
        chmod 0755 "$tmp_script"
        mv "$tmp_script" /usr/local/bin/orbitalx
        install_lib_files "" 1 || return 1
    elif [ -n "$script_path" ] && [ -f "$script_path" ] && [ "$script_path" != "/usr/local/bin/orbitalx" ]; then
        cp "$script_path" /usr/local/bin/orbitalx
        chmod 0755 /usr/local/bin/orbitalx
        [ -f "$(dirname "$script_path")/VERSION" ] && cp "$(dirname "$script_path")/VERSION" /usr/local/bin/VERSION
        install_lib_files "$(dirname "$script_path")/lib" 1 || return 1
    else
        set_error "Failed to install OrbitalX script."
        return 1
    fi

    if has_systemd; then
        cat > /etc/systemd/system/orbitalx-monitor.service << 'EOF'
[Unit]
Description=OrbitalX Monitor Daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/local/bin/orbitalx monitor
Restart=on-failure
RestartSec=10
User=root

[Install]
WantedBy=multi-user.target
EOF
        install_firewall_service
    fi
    migrate_existing_setup

    svc_daemon_reload
    svc_enable orbitalx-monitor.service
    svc_restart orbitalx-monitor.service 2>/dev/null || true

    VERSION=$(get_version)
    print_info "Installation complete (v${VERSION})."
    return 0
}

update_core() {
    check_root
    while [ $# -gt 0 ]; do
        case "$1" in
            --beta)
                ORBITALX_BRANCH="beta"
                mkdir -p "$CONFIG_DIR"
                echo "beta" > "${CONFIG_DIR}/branch.conf"
                shift
                ;;
            --main|--stable)
                ORBITALX_BRANCH="main"
                mkdir -p "$CONFIG_DIR"
                echo "main" > "${CONFIG_DIR}/branch.conf"
                shift
                ;;
            *) shift ;;
        esac
    done
    set_repo_urls
    print_info "Update channel: ${ORBITALX_BRANCH}"

    local current_version remote_version
    current_version=$(get_version)
    print_info "Current version: $current_version"

    remote_version=$(curl -fsSL --max-time 15 "$REPO_RAW_URL_VERSION" 2>/dev/null | tr -d '\n\r' || true)
    if [ -z "$remote_version" ]; then
        set_error "Failed to fetch remote version from GitHub (${ORBITALX_BRANCH})."
        return 1
    fi
    print_info "Latest version: $remote_version"

    if [ "$current_version" = "$remote_version" ]; then
        print_info "You already have the latest version."
        return 0
    fi

    print_info "Updating from $current_version to $remote_version..."

    local script_path script_dir="" installed_path="/usr/local/bin/orbitalx"
    script_path=$(realpath "$0" 2>/dev/null || echo "")
    [ -n "$script_path" ] && script_dir=$(dirname "$script_path")

    if [ -n "$script_dir" ] && [ -d "${script_dir}/.git" ]; then
        print_info "Git repository detected. Pulling latest changes (${ORBITALX_BRANCH})..."
        cd "$script_dir"
        if ! git fetch origin "$ORBITALX_BRANCH" || ! { git checkout "$ORBITALX_BRANCH" 2>/dev/null || git checkout -b "$ORBITALX_BRANCH" "origin/${ORBITALX_BRANCH}"; } || ! git pull origin "$ORBITALX_BRANCH"; then
            set_error "Git pull failed."
            return 1
        fi
        if [ -f "$installed_path" ]; then
            cp "$script_path" "$installed_path"
            chmod 0755 "$installed_path"
            [ -f "${script_dir}/VERSION" ] && cp "${script_dir}/VERSION" "$(dirname "$installed_path")/VERSION"
            if [ -d "${script_dir}/lib" ]; then
                install_lib_files "${script_dir}/lib" 1 || return 1
            else
                rm -rf /usr/local/lib/orbitalx
            fi
            if grep -q "post-update" "$installed_path" 2>/dev/null; then
                "$installed_path" post-update
            else
                post_update_core
            fi
            return $?
        fi
        if grep -q "post-update" "$script_path" 2>/dev/null; then
            "$script_path" post-update
        else
            post_update_core
        fi
        return $?
    else
        local tmp_script="/tmp/orbitalx_update.sh"
        local tmp_version="/tmp/orbitalx_update_version"
        if ! curl -fsSL --max-time 30 "$REPO_RAW_URL_SCRIPT" -o "$tmp_script" || [ ! -s "$tmp_script" ]; then
            rm -f "$tmp_script"
            set_error "Failed to download script."
            return 1
        fi
        curl -fsSL --max-time 15 "$REPO_RAW_URL_VERSION" -o "$tmp_version" || true

        local target_bin="$script_path"
        [ -f "$installed_path" ] && target_bin="$installed_path"

        chmod 0755 "$tmp_script"
        mv "$tmp_script" "$target_bin"
        if [ -s "$tmp_version" ]; then
            mv "$tmp_version" "$(dirname "$target_bin")/VERSION"
        fi
        rm -f "$tmp_version"
        if grep -q "load_orbitalx_modules" "$target_bin" 2>/dev/null; then
            install_lib_files "" 1 || return 1
        else
            rm -rf /usr/local/lib/orbitalx
        fi
        if grep -q "post-update" "$target_bin" 2>/dev/null; then
            "$target_bin" post-update
        else
            post_update_core
        fi
        return $?
    fi
}

post_update_core() {
    check_root
    install_missing_packages || true
    install_psiphon 1 || true
    install_firewall_service || true
    migrate_existing_setup
    svc_restart orbitalx-monitor 2>/dev/null || true
    svc_is_active orbitalx-hub.service && svc_restart orbitalx-hub.service || true
    svc_is_active orbitalx-node.service && svc_restart orbitalx-node.service || true
    print_info "Post-update migration complete (v$(get_version))."
}

uninstall_core() {
    check_root
    local delete_data=${1:-0}

    if [ -s "$INSTANCES_FILE" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            parse_instance_line "$line"
            local unit_prefix="orbitalx-psiphon"
            [ "$INST_TYPE" = "TOR" ] && unit_prefix="orbitalx-tor"
            svc_stop "${unit_prefix}-${INST_ID}"
            svc_disable "${unit_prefix}-${INST_ID}"
            rm -f "/etc/systemd/system/${unit_prefix}-${INST_ID}.service"
        done < "$INSTANCES_FILE"
    fi

    local svc
    for svc in orbitalx-monitor orbitalx-upstream orbitalx-firewall orbitalx-hub orbitalx-node; do
        svc_stop "$svc"
        svc_disable "$svc"
    done
    rm -f /etc/systemd/system/orbitalx-monitor.service \
          /etc/systemd/system/orbitalx-upstream.service \
          /etc/systemd/system/orbitalx-firewall.service \
          /etc/systemd/system/orbitalx-hub.service \
          /etc/systemd/system/orbitalx-node.service
    rm -f /usr/local/bin/orbitalx /usr/local/bin/orbitalx-ctl /usr/local/bin/VERSION
    rm -rf /usr/local/lib/orbitalx
    remove_firewall_rules
    svc_daemon_reload

    if [ "$delete_data" -eq 0 ]; then
        rm -rf "$DATA_DIR" "$CONFIG_DIR" "$LOG_DIR" "$PID_DIR" "$PSIPHON_BASE_DIR" "$CORE_DIR"
        if id -u "$SERVICE_USER" &>/dev/null; then
            userdel "$SERVICE_USER" 2>/dev/null || true
        fi
    fi
}

