#!/bin/bash
# OrbitalX module: tui

hub_node_menu_tui() {
    while true; do
        local hub_state="stopped" node_state="stopped"
        svc_is_active orbitalx-hub.service && hub_state="active"
        svc_is_active orbitalx-node.service && node_state="active"

        local choice
        choice=$(dialog --clear --title "Hub, Nodes & Telegram Bot" \
            --menu "Hub: ${hub_state} | Node Agent: ${node_state}" 18 70 8 \
            1 "Initialize / Show Main Hub & REST API" \
            2 "Setup Telegram Bot (Token + Admin IDs)" \
            3 "Add Remote Node (Get Install Command)" \
            4 "List Connected Nodes" \
            5 "Remove Remote Node" \
            6 "Connect This Server as Node to a Hub" \
            7 "Disconnect This Server from Hub" \
            8 "Back" \
            2>&1 >/dev/tty) || break

        case $choice in
            1)
                local host
                host=$(dialog --inputbox "Public IP or domain for Hub (leave blank for auto):" 8 60 "" 2>&1 >/dev/tty) || continue
                local out
                if out=$(hub_init ${host:+--host "$host"} 2>&1); then
                    dialog --title "Hub Status" --msgbox "$out" 13 76
                else
                    show_error_tui
                fi
                ;;
            2)
                local tok ids
                tok=$(dialog --inputbox "Enter Telegram Bot Token (from @BotFather):" 8 65 "" 2>&1 >/dev/tty) || continue
                ids=$(dialog --inputbox "Enter Admin numeric Telegram IDs (comma-separated):" 8 65 "" 2>&1 >/dev/tty) || continue
                if bot_setup "$tok" "$ids"; then
                    dialog --msgbox "Telegram bot configured and running!" 6 45
                else
                    show_error_tui
                fi
                ;;
            3)
                local nname
                nname=$(dialog --inputbox "Enter a name for the remote node (e.g. germany-1):" 8 55 "" 2>&1 >/dev/tty) || continue
                if [ -n "$nname" ]; then
                    local tmp
                    tmp=$(mktemp)
                    if hub_add_node "$nname" > "$tmp" 2>&1; then
                        dialog --title "Run This Command on '${nname}'" --textbox "$tmp" 14 85
                    else
                        show_error_tui
                    fi
                    rm -f "$tmp"
                fi
                ;;
            4)
                local tmp
                tmp=$(mktemp)
                if hub_list_nodes > "$tmp" 2>&1; then
                    dialog --title "Registered Nodes" --textbox "$tmp" 18 85
                else
                    show_error_tui
                fi
                rm -f "$tmp"
                ;;
            5)
                local rname
                rname=$(dialog --inputbox "Enter node name to remove:" 8 50 "" 2>&1 >/dev/tty) || continue
                if [ -n "$rname" ]; then
                    hub_remove_node "$rname" && dialog --msgbox "Node removed." 6 35 || show_error_tui
                fi
                ;;
            6)
                local haddr hpin htok
                haddr=$(dialog --inputbox "Hub address (HOST:PORT):" 8 55 "" 2>&1 >/dev/tty) || continue
                hpin=$(dialog --inputbox "Hub TLS SHA-256 Pin:" 8 70 "" 2>&1 >/dev/tty) || continue
                htok=$(dialog --inputbox "Node Token:" 8 65 "" 2>&1 >/dev/tty) || continue
                if node_install --hub "$haddr" --pin "$hpin" --token "$htok"; then
                    dialog --msgbox "Connected to Hub ${haddr}!" 6 50
                else
                    show_error_tui
                fi
                ;;
            7)
                if dialog --yesno "Disconnect this server from Hub?" 6 45; then
                    node_uninstall
                    dialog --msgbox "Node disconnected." 6 30
                fi
                ;;
            8) break ;;
        esac
    done
}

# ==================== TUI HELPERS & MENUS ====================

select_instance_tui() {
    local title=$1
    local prompt=$2
    if [ ! -s "$INSTANCES_FILE" ]; then
        dialog --msgbox "No instances configured." 6 40
        return 1
    fi

    local items=()
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        parse_instance_line "$line"
        local full_name
        full_name=$(get_full_name "$INST_COUNTRY")
        if [ "$INST_TYPE" = "TOR" ]; then
            items+=("$INST_ID" "$full_name [TOR] SOCKS: $INST_PORT")
        else
            items+=("$INST_ID" "$full_name [PSIPHON] SOCKS: $INST_PORT")
        fi
    done < "$INSTANCES_FILE"

    SELECTED_INSTANCE=$(dialog --clear --title "$title" \
        --menu "$prompt" 20 75 15 "${items[@]}" \
        2>&1 >/dev/tty) || return 1
    [ -n "$SELECTED_INSTANCE" ]
}

main_menu() {
    while true; do
        local choice
        choice=$(dialog --clear --title "OrbitalX v${VERSION} - Issei-177013" \
            --menu "Hybrid Tor & Psiphon Manager" 24 72 15 \
            1 "Create Instance (Tor)" \
            2 "Create Instance (Psiphon)" \
            3 "List/Manage Instances" \
            4 "Show Status" \
            5 "Test Latency, Exit IP & Gemini" \
            6 "View Live Logs" \
            7 "Stop/Start/Restart Instance" \
            8 "Remove Instance" \
            9 "Stop All Instances" \
            10 "Monitor & Auto-Restart Settings" \
            11 "Upstream Proxy / V2Ray" \
            12 "Xray / v2rayNG Snippet" \
            13 "Hub, Nodes & Telegram Bot" \
            14 "Administration" \
            15 "Exit" \
            2>&1 >/dev/tty) || { clear; exit 0; }

        case $choice in
            1) create_tor_tui ;;
            2) create_psiphon_tui ;;
            3) manage_instances_tui ;;
            4) show_status_tui ;;
            5) test_instances_tui ;;
            6) view_logs_tui ;;
            7) control_instance_tui ;;
            8) remove_instance_tui ;;
            9) stop_all_tui ;;
            10) set_interval_tui ;;
            11) upstream_menu_tui ;;
            12) show_xray_snippet_tui ;;
            13) hub_node_menu_tui ;;
            14) admin_menu ;;
            15) clear; exit 0 ;;
        esac
    done
}

create_tor_tui() {
    local countries_list=() code
    for code in "${TOR_COUNTRIES[@]}"; do
        countries_list+=("$code" "$(get_full_name "$code")")
    done

    local country
    country=$(dialog --clear --title "Create Tor Instance" \
        --menu "Select a country for Tor" 20 70 15 "${countries_list[@]}" \
        2>&1 >/dev/tty) || return

    if [ -n "$country" ]; then
        local result_file="/tmp/orbitalx_create_result_$$"
        (
            set +e
            tor_create_instance "$country" > /tmp/orbitalx_create.log 2>&1
            echo $? > /tmp/orbitalx_create.exit
        ) &
        local pid=$!
        dialog --title "Creating Tor instance..." --infobox "Please wait (verifying exit country)..." 5 48
        wait $pid
        local exit_code
        exit_code=$(cat /tmp/orbitalx_create.exit 2>/dev/null || echo 1)
        if [ "$exit_code" -eq 0 ] && [ -f "$result_file" ]; then
            # shellcheck source=/dev/null
            source "$result_file"
            local msg="Tor instance created successfully!\n\n"
            msg+="Instance ID: ${instance_id}\n"
            msg+="Country: $(get_full_name "$country")\n"
            msg+="SOCKS Port: 127.0.0.1:${port}\n"
            msg+="Exit IP: ${exit_ip}\n"
            msg+="Control Port: 127.0.0.1:${control_port}"
            dialog --msgbox "$msg" 12 60
            rm -f "$result_file"
        else
            show_error_tui
        fi
        rm -f /tmp/orbitalx_create.log /tmp/orbitalx_create.exit
    fi
}

create_psiphon_tui() {
    local countries_list=() code
    for code in "${PSIPHON_VALID_REGIONS[@]}"; do
        countries_list+=("$code" "$(get_full_name "$code")")
    done

    local country
    country=$(dialog --clear --title "Create Psiphon Instance" \
        --menu "Select a country for Psiphon" 20 70 15 "${countries_list[@]}" \
        2>&1 >/dev/tty) || return

    if [ -n "$country" ]; then
        local result_file="/tmp/orbitalx_create_result_$$"
        (
            set +e
            psiphon_create_instance "$country" > /tmp/orbitalx_create.log 2>&1
            echo $? > /tmp/orbitalx_create.exit
        ) &
        local pid=$!
        dialog --title "Creating Psiphon instance..." --infobox "Connecting Psiphon tunnel (up to 45s)..." 5 48
        wait $pid
        local exit_code
        exit_code=$(cat /tmp/orbitalx_create.exit 2>/dev/null || echo 1)
        if [ "$exit_code" -eq 0 ] && [ -f "$result_file" ]; then
            # shellcheck source=/dev/null
            source "$result_file"
            local msg="Psiphon instance created!\n\n"
            msg+="Instance ID: ${instance_id}\n"
            msg+="Country: $(get_full_name "$country") (Exit: ${landed_region:-connecting})\n"
            msg+="SOCKS Port: 127.0.0.1:${socks_port}\n"
            msg+="HTTP Port: 127.0.0.1:${http_port}"
            dialog --msgbox "$msg" 12 60
            rm -f "$result_file"
        else
            show_error_tui
        fi
        rm -f /tmp/orbitalx_create.log /tmp/orbitalx_create.exit
    fi
}

manage_instances_tui() {
    select_instance_tui "Instances" "Select an instance to manage" || return
    instance_menu_tui "$SELECTED_INSTANCE"
}

instance_menu_tui() {
    local instance_id=$1
    local line
    line=$(grep "^${instance_id}:" "$INSTANCES_FILE" 2>/dev/null || true)
    [ -n "$line" ] || return
    parse_instance_line "$line"

    local type_label="Psiphon"
    [ "$INST_TYPE" = "TOR" ] && type_label="Tor"

    while true; do
        local choice
        choice=$(dialog --clear --title "Manage ${instance_id} (${type_label})" \
            --menu "Select action" 16 60 6 \
            1 "Start" \
            2 "Stop" \
            3 "Restart" \
            4 "Test Latency / Exit IP / Gemini" \
            5 "View Log" \
            6 "Back" \
            2>&1 >/dev/tty) || break

        case $choice in
            1)
                if [ "$INST_TYPE" = "TOR" ]; then tor_start_instance "$instance_id"; else psiphon_start_instance "$instance_id"; fi
                dialog --msgbox "Instance started." 6 30
                ;;
            2)
                if [ "$INST_TYPE" = "TOR" ]; then tor_stop_instance "$instance_id"; else psiphon_stop_instance "$instance_id"; fi
                dialog --msgbox "Instance stopped." 6 30
                ;;
            3)
                if [ "$INST_TYPE" = "TOR" ]; then tor_restart_instance "$instance_id"; else psiphon_restart_instance "$instance_id"; fi
                dialog --msgbox "Instance restarted." 6 30
                ;;
            4)
                dialog --infobox "Testing ${instance_id}..." 5 40
                local out
                out=$(run_test_command "$instance_id")
                dialog --title "Test Result - ${instance_id}" --msgbox "$out" 10 75
                ;;
            5)
                if [ "$INST_TYPE" = "TOR" ]; then tor_show_log "$instance_id"; else psiphon_show_log "$instance_id"; fi
                ;;
            6) break ;;
        esac
    done
}

show_status_tui() {
    if [ ! -s "$INSTANCES_FILE" ]; then
        dialog --msgbox "No instances configured." 6 35
        return
    fi

    local tmp_file
    tmp_file=$(mktemp)
    printf "%-18s | %-15s | %-8s | %-18s | %s\n" "Instance" "Country" "Type" "Port(s)" "Status" > "$tmp_file"
    printf "%s\n" "-------------------|-----------------|----------|--------------------|------------------" >> "$tmp_file"

    while IFS= read -r line; do
        [ -z "$line" ] && continue
        parse_instance_line "$line"
        local full_name active port_display type_display
        full_name=$(get_full_name "$INST_COUNTRY")
        if [ "$INST_TYPE" = "TOR" ]; then
            active=$(svc_state "orbitalx-tor-${INST_ID}")
            port_display="S:$INST_PORT"
            type_display="Tor"
        else
            active=$(get_psiphon_live_state "$INST_ID" "$INST_PORT")
            port_display="S:$INST_PORT H:$INST_PORT2"
            type_display="Psiphon"
        fi
        printf "%-18s | %-15s | %-8s | %-18s | %s\n" "$INST_ID" "$full_name" "$type_display" "$port_display" "$active" >> "$tmp_file"
    done < "$INSTANCES_FILE"

    dialog --title "OrbitalX Status" --textbox "$tmp_file" 22 90
    rm -f "$tmp_file"
}

test_instances_tui() {
    if [ ! -s "$INSTANCES_FILE" ]; then
        dialog --msgbox "No instances configured." 6 35
        return
    fi
    dialog --infobox "Testing all instances (latency, Exit IP, Gemini)..." 5 55
    local tmp_file
    tmp_file=$(mktemp)
    run_test_command all > "$tmp_file"
    dialog --title "OrbitalX Probe Results" --textbox "$tmp_file" 20 90
    rm -f "$tmp_file"
}

view_logs_tui() {
    select_instance_tui "View Logs" "Select an instance" || return
    local line
    line=$(grep "^${SELECTED_INSTANCE}:" "$INSTANCES_FILE")
    parse_instance_line "$line"
    if [ "$INST_TYPE" = "TOR" ]; then
        tor_show_log "$SELECTED_INSTANCE"
    else
        psiphon_show_log "$SELECTED_INSTANCE"
    fi
}

control_instance_tui() {
    select_instance_tui "Control Instance" "Select an instance" || return
    instance_menu_tui "$SELECTED_INSTANCE"
}

remove_instance_tui() {
    select_instance_tui "Remove Instance" "Select an instance to remove" || return
    if dialog --yesno "Are you sure you want to remove ${SELECTED_INSTANCE}?" 6 55; then
        local line
        line=$(grep "^${SELECTED_INSTANCE}:" "$INSTANCES_FILE")
        parse_instance_line "$line"
        if [ "$INST_TYPE" = "TOR" ]; then
            tor_remove_instance "$SELECTED_INSTANCE"
        else
            psiphon_remove_instance "$SELECTED_INSTANCE"
        fi
        dialog --msgbox "Instance removed." 6 30
    fi
}

stop_all_tui() {
    if dialog --yesno "Stop ALL instances (both Tor and Psiphon)?" 6 50; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            parse_instance_line "$line"
            if [ "$INST_TYPE" = "TOR" ]; then
                tor_stop_instance "$INST_ID" >/dev/null 2>&1 || true
            else
                psiphon_stop_instance "$INST_ID" >/dev/null 2>&1 || true
            fi
        done < "$INSTANCES_FILE"
        dialog --msgbox "All instances stopped." 6 30
    fi
}

set_interval_tui() {
    local current
    current=$(get_monitor_interval)
    # shellcheck source=/dev/null
    source "$AUTORESTART_CONF" 2>/dev/null || true

    local choice
    choice=$(dialog --clear --title "Monitor & Auto-Restart" \
        --menu "Current monitor interval: ${current}s | Auto-restart: ${AUTORESTART_HOURS:-0}h" 14 65 4 \
        1 "Set Monitor Interval (seconds)" \
        2 "Set Scheduled Auto-Restart Hours (0 = off)" \
        3 "Back" \
        2>&1 >/dev/tty) || return

    case $choice in
        1)
            local new
            new=$(dialog --title "Monitor Interval" \
                --inputbox "Enter monitor interval in seconds (min 30):" 10 50 "$current" \
                2>&1 >/dev/tty) || return
            if [[ "$new" =~ ^[0-9]+$ ]] && [ "$new" -ge 30 ]; then
                echo "$new" > "$MONITOR_INTERVAL_FILE"
                svc_restart orbitalx-monitor 2>/dev/null || true
                dialog --msgbox "Monitor interval set to ${new}s." 6 40
            else
                dialog --msgbox "Invalid input. Enter a number >= 30." 6 45
            fi
            ;;
        2)
            local hrs
            hrs=$(dialog --title "Scheduled Auto-Restart" \
                --inputbox "Restart active tunnels every N hours (0 to disable):" 10 55 "${AUTORESTART_HOURS:-0}" \
                2>&1 >/dev/tty) || return
            if [[ "$hrs" =~ ^[0-9]+$ ]]; then
                sed -i "s/^AUTORESTART_HOURS=.*/AUTORESTART_HOURS=${hrs}/" "$AUTORESTART_CONF"
                dialog --msgbox "Scheduled auto-restart set to ${hrs} hours." 6 45
            else
                dialog --msgbox "Invalid number." 6 30
            fi
            ;;
    esac
}

upstream_menu_tui() {
    while true; do
        local cur_mode
        cur_mode=$(jq -r '.mode // "none"' "$UPSTREAM_FILE" 2>/dev/null || echo "none")
        local choice
        choice=$(dialog --clear --title "Upstream Proxy (Current: ${cur_mode})" \
            --menu "Route Psiphon tunnels through an upstream proxy or V2Ray link" 15 70 5 \
            1 "Disable Upstream (Direct)" \
            2 "Set SOCKS/HTTP Proxy URL" \
            3 "Set V2Ray Link (vless/vmess/trojan/ss)" \
            4 "Test Current Upstream" \
            5 "Back" \
            2>&1 >/dev/tty) || break

        case $choice in
            1)
                set_upstream_mode none && dialog --msgbox "Upstream disabled." 6 35 || show_error_tui
                ;;
            2)
                local url
                url=$(dialog --inputbox "Enter proxy URL (e.g. socks5://127.0.0.1:1080):" 9 65 "" 2>&1 >/dev/tty) || continue
                if [ -n "$url" ]; then
                    set_upstream_mode proxy "$url" && dialog --msgbox "Upstream proxy applied." 6 40 || show_error_tui
                fi
                ;;
            3)
                local link
                link=$(dialog --inputbox "Paste V2Ray share link (vless://, vmess://, trojan://, ss://):" 10 75 "" 2>&1 >/dev/tty) || continue
                if [ -n "$link" ]; then
                    dialog --infobox "Validating & starting upstream Xray..." 5 45
                    set_upstream_mode v2ray "$link" && dialog --msgbox "Upstream V2Ray applied." 6 40 || show_error_tui
                fi
                ;;
            4)
                dialog --infobox "Testing upstream..." 5 35
                local out
                if out=$(test_upstream_connection 2>&1); then
                    dialog --msgbox "$out" 8 60
                else
                    show_error_tui
                fi
                ;;
            5) break ;;
        esac
    done
}

show_xray_snippet_tui() {
    local tmp_file
    tmp_file=$(mktemp)
    generate_xray_snippet > "$tmp_file"
    dialog --title "Xray / 3x-ui v2rayNG-Compatible Snippet" --textbox "$tmp_file" 24 85
    rm -f "$tmp_file"
}

admin_menu() {
    while true; do
        local choice
        choice=$(dialog --clear --title "Administration (Channel: ${ORBITALX_BRANCH})" \
            --menu "OrbitalX Admin" 17 64 8 \
            1 "Install (full setup)" \
            2 "Update OrbitalX / Switch Channel" \
            3 "Update Psiphon & Xray Core" \
            4 "Set Custom Psiphon Config JSON" \
            5 "Create Backup (.tar.gz)" \
            6 "Restore from Backup" \
            7 "Uninstall" \
            8 "Back" \
            2>&1 >/dev/tty) || break

        case $choice in
            1) install_tui ;;
            2) update_tui ;;
            3)
                dialog --infobox "Updating Psiphon & Xray core binaries..." 5 50
                if install_psiphon 1; then
                    dialog --msgbox "Core binaries updated." 6 40
                else
                    show_error_tui
                fi
                ;;
            4)
                local path
                path=$(dialog --inputbox "Path to Psiphon JSON config file (or 'clear' to reset):" 9 65 "" 2>&1 >/dev/tty) || continue
                if [ -n "$path" ]; then
                    set_psiphon_extra_config "$path" && dialog --msgbox "Psiphon config updated." 6 40 || show_error_tui
                fi
                ;;
            5)
                local bpath="/root/orbitalx-backup-$(date '+%Y%m%d-%H%M%S').tar.gz"
                bpath=$(dialog --inputbox "Save backup to:" 8 65 "$bpath" 2>&1 >/dev/tty) || continue
                [ -n "$bpath" ] && backup_config "$bpath" && dialog --msgbox "Backup created:\n$bpath" 8 60 || show_error_tui
                ;;
            6)
                local rpath
                rpath=$(dialog --inputbox "Enter backup .tar.gz path:" 8 65 "" 2>&1 >/dev/tty) || continue
                [ -n "$rpath" ] && restore_config "$rpath" && dialog --msgbox "Restore complete." 6 40 || show_error_tui
                ;;
            7) uninstall_tui ;;
            8) break ;;
        esac
    done
}

install_tui() {
    dialog --infobox "Installing OrbitalX..." 5 40
    if install_core; then
        dialog --msgbox "Installation complete.\nService enabled: orbitalx-monitor.service" 7 52
        exec /usr/local/bin/orbitalx
    else
        show_error_tui
    fi
}

update_tui() {
    local ch_choice
    ch_choice=$(dialog --clear --title "Update OrbitalX (Current: ${ORBITALX_BRANCH})" \
        --menu "Select update channel" 14 60 4 \
        1 "Update from current channel (${ORBITALX_BRANCH})" \
        2 "Switch & Update to Beta (beta)" \
        3 "Switch & Update to Stable (main)" \
        4 "Back" \
        2>&1 >/dev/tty) || return

    local flag=""
    case $ch_choice in
        1) flag="" ;;
        2) flag="--beta" ;;
        3) flag="--main" ;;
        4) return ;;
    esac

    dialog --infobox "Checking & updating OrbitalX..." 5 45
    local log_tmp="/tmp/orbitalx_update_tui_$$.log"
    if update_core ${flag} >"$log_tmp" 2>&1; then
        rm -f "$log_tmp"
        local new_version
        new_version=$(get_version)
        dialog --msgbox "Update completed!\n\nChannel: ${ORBITALX_BRANCH}\nVersion: ${new_version}\nRestarting OrbitalX..." 10 52
        if [ -x /usr/local/bin/orbitalx ]; then
            exec /usr/local/bin/orbitalx
        else
            exec "$0"
        fi
    else
        if [ -s "$log_tmp" ] && [ -z "$LAST_ERROR" ]; then
            LAST_ERROR=$(tail -n 10 "$log_tmp")
        fi
        rm -f "$log_tmp"
        show_error_tui
    fi
}

uninstall_tui() {
    if dialog --yesno "Are you sure you want to uninstall OrbitalX?" 6 50; then
        local delete_data=1
        if dialog --yesno "Delete all data (config, logs, Tor/Psiphon data)?" 6 55; then
            delete_data=0
        fi
        uninstall_core "$delete_data"
        dialog --msgbox "Uninstall complete." 6 30
        clear
        exit 0
    fi
}

