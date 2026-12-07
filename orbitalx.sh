#!/bin/bash

# ===========================================================
# OrbitalX - Hybrid Tor & Psiphon Multi-Instance Manager
# Version: Read from VERSION file
# Author: Issei-177013
# Description: Modular CLI & TUI manager for Tor, Psiphon, Hub/Node & Bot
# ===========================================================

set -e

ORBITALX_DEFAULT_BRANCH="${ORBITALX_DEFAULT_BRANCH:-beta}"
if [ -z "${ORBITALX_BRANCH:-}" ] && [ -f /etc/orbitalx/branch.conf ]; then
    ORBITALX_BRANCH=$(tr -d ' \t\r\n' < /etc/orbitalx/branch.conf 2>/dev/null || true)
fi
ORBITALX_BRANCH="${ORBITALX_BRANCH:-$ORBITALX_DEFAULT_BRANCH}"
REPO_RAW_BASE="https://raw.githubusercontent.com/Issei-177013/OrbitalX/${ORBITALX_BRANCH}"
ORBITALX_MODULES=(common runtime probe tor psiphon upstream backup hub tui install monitor)

load_orbitalx_modules() {
    local self_dir=""
    if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
        self_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || true)
    fi

    if [ -n "${ORBITALX_LIB_DIR:-}" ] && [ -f "${ORBITALX_LIB_DIR}/common.sh" ]; then
        LIB_DIR="$ORBITALX_LIB_DIR"
    elif [ -n "$self_dir" ] && [ -f "${self_dir}/lib/common.sh" ]; then
        LIB_DIR="${self_dir}/lib"
    elif [ -f "/usr/local/lib/orbitalx/common.sh" ]; then
        LIB_DIR="/usr/local/lib/orbitalx"
    else
        if [ "$EUID" -eq 0 ]; then
            LIB_DIR="/usr/local/lib/orbitalx"
        else
            LIB_DIR="/tmp/orbitalx-lib-$$"
        fi
        mkdir -p "$LIB_DIR"
        local m
        for m in "${ORBITALX_MODULES[@]}"; do
            if [ ! -f "${LIB_DIR}/${m}.sh" ]; then
                curl -fsSL --max-time 20 "${REPO_RAW_BASE}/lib/${m}.sh" -o "${LIB_DIR}/${m}.sh" || {
                    echo "[ERROR] Failed to download OrbitalX module: ${m}.sh" >&2
                    exit 1
                }
            fi
        done
    fi

    local m
    for m in "${ORBITALX_MODULES[@]}"; do
        # shellcheck source=/dev/null
        source "${LIB_DIR}/${m}.sh"
    done
}

load_orbitalx_modules

# ==================== CLI COMMANDS ====================

run_instance_action() {
    local action=$1
    local target_id=$2
    local line
    line=$(grep "^${target_id}:" "$INSTANCES_FILE" 2>/dev/null || true)
    if [ -z "$line" ]; then
        print_error "Instance not found: $target_id"
        exit 1
    fi
    parse_instance_line "$line"
    if [ "$INST_TYPE" = "TOR" ]; then
        "tor_${action}_instance" "$target_id"
    else
        "psiphon_${action}_instance" "$target_id"
    fi
}

cli_mode() {
    local args=() a
    for a in "$@"; do
        if [ "$a" = "--json" ]; then
            JSON_OUTPUT=1
        else
            args+=("$a")
        fi
    done
    set -- "${args[@]}"

    case "${1:-}" in
        install)
            install_core
            ;;
        uninstall)
            check_root
            local delete_data=1
            [ "${2:-}" = "--purge" ] && delete_data=0
            uninstall_core "$delete_data"
            print_info "Uninstall complete."
            ;;
        update)
            shift
            update_core "$@"
            ;;
        post-update)
            post_update_core
            ;;
        update-core)
            check_root
            install_psiphon 1
            ;;
        sync-firewall)
            check_root
            sync_firewall
            ;;
        monitor)
            check_root
            create_dirs
            monitor_daemon
            ;;
        boot-services)
            check_root
            boot_active_services
            ;;
        list)
            list_instances
            ;;
        test)
            run_test_command "${2:-all}"
            ;;
        create-tor)
            check_root; create_dirs
            shift
            [ $# -eq 0 ] && { print_error "Usage: orbitalx create-tor <COUNTRY1> [COUNTRY2] ..."; exit 1; }
            local success=0 failed=0 country
            for country in "$@"; do
                country=$(echo "$country" | tr '[:lower:]' '[:upper:]')
                print_info "Creating Tor instance for $country..."
                LAST_ERROR=""
                if tor_create_instance "$country"; then
                    success=$((success + 1))
                else
                    failed=$((failed + 1))
                    print_error "Failed Tor ($country): ${LAST_ERROR:-unknown error}"
                fi
            done
            echo "Summary: $success created, $failed failed."
            ;;
        create-psiphon)
            check_root; create_dirs
            shift
            [ $# -eq 0 ] && { print_error "Usage: orbitalx create-psiphon <COUNTRY1> [COUNTRY2] ..."; exit 1; }
            local success=0 failed=0 country
            for country in "$@"; do
                country=$(echo "$country" | tr '[:lower:]' '[:upper:]')
                print_info "Creating Psiphon instance for $country..."
                LAST_ERROR=""
                if psiphon_create_instance "$country"; then
                    success=$((success + 1))
                else
                    failed=$((failed + 1))
                    print_error "Failed Psiphon ($country): ${LAST_ERROR:-unknown error}"
                fi
            done
            echo "Summary: $success created, $failed failed."
            ;;
        create)
            check_root; create_dirs
            shift
            [ $# -eq 0 ] && { print_error "Usage: orbitalx create <COUNTRY1> [COUNTRY2] ..."; exit 1; }
            local country
            for country in "$@"; do
                country=$(echo "$country" | tr '[:lower:]' '[:upper:]')
                [ -z "${FULL_NAMES[$country]:-}" ] && { print_error "Invalid country: $country"; continue; }
                if [ "$country" != "ANY" ]; then
                    tor_create_instance "$country" || print_error "Tor ($country): $LAST_ERROR"
                fi
                local reg supported=0
                for reg in "${PSIPHON_VALID_REGIONS[@]}"; do
                    [ "$reg" = "$country" ] && { supported=1; break; }
                done
                if [ "$supported" -eq 1 ]; then
                    psiphon_create_instance "$country" || print_error "Psiphon ($country): $LAST_ERROR"
                else
                    print_warn "Skipping Psiphon for $country (not supported)"
                fi
            done
            ;;
        remove|start|stop|restart)
            check_root
            [ -z "${2:-}" ] && { print_error "Usage: orbitalx $1 <INSTANCE_ID>"; exit 1; }
            run_instance_action "$1" "$2"
            ;;
        set-interval)
            check_root; create_dirs
            if [[ "${2:-}" =~ ^[0-9]+$ ]] && [ "$2" -ge 30 ]; then
                echo "$2" > "$MONITOR_INTERVAL_FILE"
                svc_restart orbitalx-monitor 2>/dev/null || true
                print_info "Monitor interval set to ${2}s."
            else
                print_error "Usage: orbitalx set-interval <SECONDS>=30+"
                exit 1
            fi
            ;;
        set-autorestart)
            check_root; create_dirs
            if [[ "${2:-}" =~ ^[0-9]+$ ]]; then
                sed -i "s/^AUTORESTART_HOURS=.*/AUTORESTART_HOURS=${2}/" "$AUTORESTART_CONF"
                print_info "Scheduled auto-restart set to every ${2} hours."
            else
                print_error "Usage: orbitalx set-autorestart <HOURS> (0 to disable)"
                exit 1
            fi
            ;;
        set-psiphon-config)
            check_root; create_dirs
            set_psiphon_extra_config "${2:-}" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        show-psiphon-config)
            if [ -f "$PSIPHON_EXTRA_CONFIG" ]; then
                cat "$PSIPHON_EXTRA_CONFIG"
            elif [ -f "$PSIPHON_DEFAULT_CONFIG" ]; then
                cat "$PSIPHON_DEFAULT_CONFIG"
            else
                create_default_psiphon_config
                cat "$PSIPHON_DEFAULT_CONFIG"
            fi
            ;;
        set-upstream)
            check_root; create_dirs
            [ -z "${2:-}" ] && { print_error "Usage: orbitalx set-upstream <none|proxy|v2ray> [url_or_link]"; exit 1; }
            set_upstream_mode "$2" "${3:-}" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        test-upstream)
            test_upstream_connection "${2:-}" "${3:-}" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        xray-snippet)
            generate_xray_snippet
            ;;
        backup)
            check_root
            backup_config "${2:-}" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        restore)
            check_root
            restore_config "${2:-}" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        hub-init)
            check_root; shift
            hub_init "$@" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        hub-status)
            check_root
            hub_api_call GET "/api/v1/health" | jq . || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        bot-setup)
            check_root
            bot_setup "${2:-}" "${3:-}" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        node)
            check_root
            case "${2:-}" in
                add) hub_add_node "${3:-}" || { print_error "$LAST_ERROR"; exit 1; } ;;
                list) hub_list_nodes || exit 1 ;;
                remove|rm) hub_remove_node "${3:-}" || { print_error "$LAST_ERROR"; exit 1; } ;;
                *) print_error "Usage: orbitalx node <add|list|remove> [name]"; exit 1 ;;
            esac
            ;;
        node-install)
            check_root; shift
            node_install "$@" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        node-uninstall)
            check_root
            node_uninstall
            ;;
        status)
            if [ $JSON_OUTPUT -eq 1 ]; then
                list_instances
            else
                show_status_tui
            fi
            ;;
        help|--help|-h)
            cat << EOF
OrbitalX v${VERSION} - Hybrid Tor & Psiphon Manager

CLI Commands:
  install                               Install systemd services, user & binaries
  uninstall [--purge]                   Remove services (--purge deletes all data)
  update [--beta|--main]                Update OrbitalX & core binaries (or switch channel)
  update-core                           Reinstall/update Psiphon ConsoleClient & Xray
  list [--json]                         List all instances and real connection state
  test [INSTANCE_ID|all] [--json]       Measure latency, Exit IP, and Gemini access
  create <COUNTRY...>                   Create Tor & Psiphon instances
  create-tor <COUNTRY...>               Create Tor instances only
  create-psiphon <COUNTRY...>           Create Psiphon instances only (supports ANY)
  start|stop|restart|remove <ID>        Manage an instance
  set-interval <SECONDS>                Set monitor probe interval (default: 600)
  set-autorestart <HOURS>               Scheduled tunnel auto-restart (0 = off)
  set-psiphon-config <file|-|clear>     Use custom Psiphon deployment JSON
  show-psiphon-config                   Print active base Psiphon config
  set-upstream <none|proxy|v2ray> [val] Route Psiphon through proxy or V2Ray link
  test-upstream [proxy|v2ray] [val]     Test upstream connectivity
  xray-snippet                          Print v2rayNG-compatible Xray JSON snippet
  backup [file.tar.gz]                  Export OrbitalX configuration archive
  restore <file.tar.gz>                 Restore configuration and recreate services
  hub-init [--host IP]                  Initialize Hub gRPC, REST API & TLS cert
  hub-status                            Show Hub REST API health & TLS pin
  bot-setup <TOKEN> <ADMIN_IDS>         Configure Telegram bot on Main Hub
  node <add|list|remove> [NAME]         Manage remote OrbitalX nodes from Hub
  node-install --hub ... --pin ... --token ...  Join server as a remote Node
  node-uninstall                        Remove remote Node agent service
  status [--json]                       Show status TUI or JSON
  help                                  Show this help

Run without arguments for interactive TUI menu.
EOF
            ;;
        *)
            print_error "Unknown command '$1'. Run 'orbitalx help' or 'orbitalx' for TUI."
            exit 1
            ;;
    esac
}

# ==================== MAIN ====================

if [ "${ORBITALX_SOURCE_ONLY:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi

if [ $# -eq 0 ]; then
    TUI_MODE=1
    check_root
    create_dirs
    check_prerequisites || exit 1
    main_menu
else
    TUI_MODE=0
    cli_mode "$@"
fi

exit 0
