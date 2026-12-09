#!/bin/bash

# ===========================================================
# OrbitalX - Hybrid Tor & Psiphon Multi-Instance Manager
# Version: Read from VERSION file
# Author: Issei-177013
# Description: Full-featured CLI & TUI manager for Tor & Psiphon instances
# ===========================================================

set -e

# ==================== GLOBALS ====================
SCRIPT_NAME="OrbitalX"
REPO_OWNER_REPO="Issei-177013/OrbitalX"
REPO_RAW_URL_SCRIPT="https://raw.githubusercontent.com/${REPO_OWNER_REPO}/main/orbitalx.sh"
REPO_RAW_URL_VERSION="https://raw.githubusercontent.com/${REPO_OWNER_REPO}/main/VERSION"
RELEASE_BASE_URL="https://github.com/${REPO_OWNER_REPO}/releases/latest/download"

SERVICE_USER="orbitalx"
CONFIG_DIR="/etc/orbitalx"
DATA_DIR="/var/lib/orbitalx"
LOG_DIR="/var/log/orbitalx"
PID_DIR="/var/run/orbitalx"
INSTANCES_FILE="${CONFIG_DIR}/instances.conf"
PORT_ALLOC_FILE="${CONFIG_DIR}/port_allocator.conf"
MONITOR_INTERVAL_FILE="${CONFIG_DIR}/monitor_interval.conf"
AUTORESTART_CONF="${CONFIG_DIR}/autorestart.conf"
LAST_AUTORESTART_FILE="${CONFIG_DIR}/last_autorestart"
PSIPHON_MODE_FILE="${CONFIG_DIR}/psiphon_mode.conf"
PSIPHON_EXTRA_CONFIG="${CONFIG_DIR}/psiphon-extra.json"
UPSTREAM_FILE="${CONFIG_DIR}/upstream.json"
UPSTREAM_XRAY_CONFIG="${CONFIG_DIR}/upstream-xray.json"
UPSTREAM_XRAY_PORT=18999
BRIDGE_FILE="${CONFIG_DIR}/bridge.json"
BRIDGE_XRAY_CONFIG="${CONFIG_DIR}/bridge-xray.json"
BRIDGE_PORT_MIN=20000
BRIDGE_PORT_MAX=20999

DEFAULT_MONITOR_INTERVAL=600
DEFAULT_PSIPHON_MODE="sticky"
TUI_MODE=0
JSON_OUTPUT=0

# Psiphon & Xray Core
CORE_DIR="/etc/psiphon"
PSIPHON_BIN="${CORE_DIR}/ConsoleClient"
PSIPHON_LEGACY_BIN="${CORE_DIR}/psiphon-tunnel-core-x86_64"
XRAY_BIN="${CORE_DIR}/xray"
CORE_VERSION_FILE="${CORE_DIR}/VERSION"
PSIPHON_DEFAULT_CONFIG="${CORE_DIR}/psiphon.config"
PSIPHON_BASE_DIR="/etc/psiphon-instances"
PSIPHON_LEGACY_BIN_URL="https://raw.githubusercontent.com/SpherionOS/PsiphonLinux/main/archive/psiphon-tunnel-core-x86_64"
PSIPHON_VALID_REGIONS=("ANY" "AT" "AU" "BE" "BG" "BR" "CA" "CH" "CZ" "DE" "DK" "EE" "ES" "FI" "FR" "GB" "HU" "ID" "IE" "IN" "IT" "JP" "LT" "LV" "NL" "NO" "PL" "RO" "RS" "SE" "SG" "SK" "US")

# Firewall chain
FW_CHAIN="ORBITALX-SOCKS"

# Global error message for TUI
LAST_ERROR=""

# Full country names mapping
declare -A FULL_NAMES=(
    ["ANY"]="Any (Auto)"
    ["TR"]="Turkey"
    ["US"]="United States"
    ["FR"]="France"
    ["AT"]="Austria"
    ["BE"]="Belgium"
    ["RO"]="Romania"
    ["CA"]="Canada"
    ["SG"]="Singapore"
    ["JP"]="Japan"
    ["IE"]="Ireland"
    ["FI"]="Finland"
    ["ES"]="Spain"
    ["PL"]="Poland"
    ["NL"]="Netherlands"
    ["IT"]="Italy"
    ["CH"]="Switzerland"
    ["SE"]="Sweden"
    ["NO"]="Norway"
    ["DK"]="Denmark"
    ["IS"]="Iceland"
    ["AU"]="Australia"
    ["IN"]="India"
    ["HK"]="Hong Kong"
    ["UA"]="Ukraine"
    ["CZ"]="Czech Republic"
    ["KR"]="South Korea"
    ["ZA"]="South Africa"
    ["MX"]="Mexico"
    ["MY"]="Malaysia"
    ["AZ"]="Azerbaijan"
    ["CY"]="Cyprus"
    ["GR"]="Greece"
    ["PT"]="Portugal"
    ["HU"]="Hungary"
    ["LU"]="Luxembourg"
    ["BG"]="Bulgaria"
    ["EE"]="Estonia"
    ["GB"]="United Kingdom"
    ["ID"]="Indonesia"
    ["LT"]="Lithuania"
    ["LV"]="Latvia"
    ["RS"]="Serbia"
    ["SK"]="Slovakia"
    ["BR"]="Brazil"
    ["DE"]="Germany"
)

TOR_COUNTRIES=("TR" "US" "FR" "AT" "BE" "RO" "CA" "SG" "JP" "IE" "FI" "ES" "PL" "NL" "IT" "CH" "SE" "NO" "DK" "IS" "AU" "IN" "HK" "UA" "CZ" "KR" "ZA" "MX" "MY" "AZ" "CY" "GR" "PT" "HU" "LU")

get_full_name() {
    local code=$1
    echo "${FULL_NAMES[$code]:-$code}"
}

get_version() {
    local script_dir
    script_dir="$(dirname "$0")"
    if [ -f "$script_dir/VERSION" ]; then
        tr -d '\n\r' < "$script_dir/VERSION"
    elif [ -f "/usr/local/bin/VERSION" ]; then
        tr -d '\n\r' < /usr/local/bin/VERSION
    elif [ -f "VERSION" ]; then
        tr -d '\n\r' < "VERSION"
    else
        echo "0.0.0"
    fi
}

VERSION=$(get_version)

if ! cd . 2>/dev/null; then
    cd /
fi

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# ==================== HELPER FUNCTIONS ====================

log() {
    local level="${2:-INFO}"
    if ! mkdir -p "$LOG_DIR" 2>/dev/null; then
        LOG_DIR="/tmp/orbitalx"
        mkdir -p "$LOG_DIR" 2>/dev/null || true
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') [$level] $1" >> "${LOG_DIR}/manager.log" 2>/dev/null || true
}

log_info() { log "$1" "INFO"; }
log_warn() { log "$1" "WARN"; }
log_error() { log "$1" "ERROR"; }

print_info() {
    log_info "$1"
    if [ $TUI_MODE -eq 0 ] && [ $JSON_OUTPUT -eq 0 ]; then
        echo -e "${GREEN}[INFO]${NC} $1"
    fi
}

print_warn() {
    log_warn "$1"
    if [ $TUI_MODE -eq 0 ] && [ $JSON_OUTPUT -eq 0 ]; then
        echo -e "${YELLOW}[WARN]${NC} $1"
    fi
}

print_error() {
    log_error "$1"
    if [ $TUI_MODE -eq 0 ] && [ $JSON_OUTPUT -eq 0 ]; then
        echo -e "${RED}[ERROR]${NC} $1" >&2
    fi
}

set_error() {
    LAST_ERROR="$1"
    log_error "$1"
}

show_error_tui() {
    if [ -n "$LAST_ERROR" ]; then
        dialog --title "Error" --msgbox "$LAST_ERROR" 12 65
        LAST_ERROR=""
    else
        dialog --title "Error" --msgbox "An unknown error occurred. Check ${LOG_DIR}/manager.log" 8 50
    fi
}

check_root() {
    if [ "$EUID" -ne 0 ]; then
        print_error "Please run as root (use sudo)."
        exit 1
    fi
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64) echo "amd64" ;;
        aarch64|arm64) echo "arm64" ;;
        *) echo "unsupported" ;;
    esac
}

detect_pkg_manager() {
    if command -v apt-get &>/dev/null; then
        echo "apt"
    elif command -v dnf &>/dev/null; then
        echo "dnf"
    elif command -v pacman &>/dev/null; then
        echo "pacman"
    else
        echo "unknown"
    fi
}

ensure_service_user() {
    if ! id -u "$SERVICE_USER" &>/dev/null; then
        local nologin_shell="/usr/sbin/nologin"
        [ -x "$nologin_shell" ] || nologin_shell="/sbin/nologin"
        [ -x "$nologin_shell" ] || nologin_shell="/bin/false"
        if command -v useradd &>/dev/null; then
            useradd --system --no-create-home --shell "$nologin_shell" "$SERVICE_USER"
        elif command -v adduser &>/dev/null; then
            adduser --system --no-create-home --group --shell "$nologin_shell" "$SERVICE_USER"
        else
            set_error "Could not create system user $SERVICE_USER"
            return 1
        fi
        print_info "Created unprivileged service user: $SERVICE_USER"
    fi
    return 0
}

install_missing_packages() {
    local missing=()
    for cmd in tor curl nc ss pgrep pkill dialog jq tar python3; do
        if ! command -v "$cmd" &>/dev/null; then
            missing+=("$cmd")
        fi
    done

    if [ ${#missing[@]} -eq 0 ]; then
        return 0
    fi

    local pm
    pm=$(detect_pkg_manager)
    if [ "$pm" = "unknown" ]; then
        set_error "Unsupported package manager. Install manually: ${missing[*]}"
        return 1
    fi

    print_info "Missing tools: ${missing[*]} (using $pm)"

    declare -A PKG_MAP_APT=(
        ["tor"]="tor" ["curl"]="curl" ["nc"]="netcat-openbsd" ["ss"]="iproute2"
        ["pgrep"]="procps" ["pkill"]="procps" ["dialog"]="dialog" ["jq"]="jq"
        ["tar"]="tar" ["python3"]="python3"
    )
    declare -A PKG_MAP_DNF=(
        ["tor"]="tor" ["curl"]="curl" ["nc"]="nmap-ncat" ["ss"]="iproute"
        ["pgrep"]="procps-ng" ["pkill"]="procps-ng" ["dialog"]="dialog" ["jq"]="jq"
        ["tar"]="tar" ["python3"]="python3"
    )
    declare -A PKG_MAP_PACMAN=(
        ["tor"]="tor" ["curl"]="curl" ["nc"]="openbsd-netcat" ["ss"]="iproute2"
        ["pgrep"]="procps-ng" ["pkill"]="procps-ng" ["dialog"]="dialog" ["jq"]="jq"
        ["tar"]="tar" ["python3"]="python"
    )

    local pkgs=()
    for cmd in "${missing[@]}"; do
        case "$pm" in
            apt) pkgs+=("${PKG_MAP_APT[$cmd]}") ;;
            dnf) pkgs+=("${PKG_MAP_DNF[$cmd]}") ;;
            pacman) pkgs+=("${PKG_MAP_PACMAN[$cmd]}") ;;
        esac
    done
    mapfile -t pkgs < <(printf "%s\n" "${pkgs[@]}" | sort -u)

    case "$pm" in
        apt)
            DEBIAN_FRONTEND=noninteractive apt-get update -y
            DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"
            ;;
        dnf)
            dnf install -y "${pkgs[@]}"
            ;;
        pacman)
            pacman -Sy --noconfirm "${pkgs[@]}"
            ;;
    esac

    local still_missing=()
    for cmd in "${missing[@]}"; do
        if ! command -v "$cmd" &>/dev/null; then
            still_missing+=("$cmd")
        fi
    done

    if [ ${#still_missing[@]} -ne 0 ]; then
        set_error "Failed to install required tools: ${still_missing[*]}"
        return 1
    fi

    print_info "All missing packages installed successfully."
    return 0
}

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

    local url="${RELEASE_BASE_URL}/orbitalx-core-linux-${arch}.tar.gz"
    local tmp_dir
    tmp_dir=$(mktemp -d)
    local tmp_tar="${tmp_dir}/core.tar.gz"

    print_info "Downloading OrbitalX core bundle (${arch})..."
    if ! curl -fsSL --max-time 60 "$url" -o "$tmp_tar" || [ ! -s "$tmp_tar" ]; then
        rm -rf "$tmp_dir"
        return 1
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

    if [ "$force" -eq 0 ] && [ -x "$PSIPHON_BIN" ] && "$PSIPHON_BIN" -version &>/dev/null; then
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

check_prerequisites() {
    if ! install_missing_packages; then
        return 1
    fi
    ensure_service_user || return 1
    if ! install_psiphon 0; then
        print_warn "Psiphon installation failed. Tor features remain available."
    fi
    return 0
}

create_dirs() {
    ensure_service_user || true

    mkdir -p "$CONFIG_DIR" "$DATA_DIR" "$LOG_DIR" "$PID_DIR" "$PSIPHON_BASE_DIR" "$CORE_DIR"

    chown root:"$SERVICE_USER" "$CONFIG_DIR" 2>/dev/null || true
    chmod 0750 "$CONFIG_DIR"

    chown root:root "$CORE_DIR"
    chmod 0755 "$CORE_DIR"

    chown "$SERVICE_USER:$SERVICE_USER" "$DATA_DIR" "$PSIPHON_BASE_DIR" "$PID_DIR" 2>/dev/null || true
    chmod 0750 "$DATA_DIR" "$PSIPHON_BASE_DIR" "$PID_DIR"

    chown root:"$SERVICE_USER" "$LOG_DIR" 2>/dev/null || true
    chmod 0775 "$LOG_DIR"

    if [ ! -f "$INSTANCES_FILE" ]; then
        touch "$INSTANCES_FILE"
    fi
    chmod 0640 "$INSTANCES_FILE"
    chown root:"$SERVICE_USER" "$INSTANCES_FILE" 2>/dev/null || true

    if [ ! -f "$PORT_ALLOC_FILE" ]; then
        cat > "$PORT_ALLOC_FILE" << 'EOF'
TOR_MIN=9080
TOR_MAX=9999
TOR_LAST=9079
PSIPHON_SOCKS_MIN=1080
PSIPHON_SOCKS_MAX=1999
PSIPHON_SOCKS_LAST=1079
PSIPHON_HTTP_MIN=8080
PSIPHON_HTTP_MAX=8999
PSIPHON_HTTP_LAST=8079
EOF
    fi

    if [ ! -f "$MONITOR_INTERVAL_FILE" ]; then
        echo "$DEFAULT_MONITOR_INTERVAL" > "$MONITOR_INTERVAL_FILE"
    fi

    if [ ! -f "$PSIPHON_MODE_FILE" ]; then
        echo "$DEFAULT_PSIPHON_MODE" > "$PSIPHON_MODE_FILE"
        chmod 0640 "$PSIPHON_MODE_FILE"
        chown root:"$SERVICE_USER" "$PSIPHON_MODE_FILE" 2>/dev/null || true
    fi

    if [ ! -f "$AUTORESTART_CONF" ]; then
        cat > "$AUTORESTART_CONF" << 'EOF'
AUTORESTART_HOURS=0
MAX_LATENCY_MS=0
REQUIRE_NEW_IP=0
REQUIRE_GEMINI=0
MAX_RETRIES=5
EOF
    fi

    if [ ! -f "$UPSTREAM_FILE" ]; then
        echo '{"mode":"none"}' > "$UPSTREAM_FILE"
        chmod 0640 "$UPSTREAM_FILE"
        chown root:"$SERVICE_USER" "$UPSTREAM_FILE" 2>/dev/null || true
    fi

    if [ ! -f "$BRIDGE_FILE" ]; then
        echo '{"enabled":false,"protocol":"vless","instances":{}}' > "$BRIDGE_FILE"
        chmod 0640 "$BRIDGE_FILE"
        chown root:"$SERVICE_USER" "$BRIDGE_FILE" 2>/dev/null || true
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
    if [ -f "$BRIDGE_FILE" ] && jq -e --argjson p "$port" '.instances // {} | to_entries[] | select(.value.port == $p)' "$BRIDGE_FILE" &>/dev/null; then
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

    if [ -f "$BRIDGE_FILE" ] && jq -e '.enabled == true' "$BRIDGE_FILE" &>/dev/null; then
        local bp
        while IFS= read -r bp; do
            [ -n "$bp" ] && ports+=("$bp")
        done < <(jq -r '.instances // {} | to_entries[].value.port // empty' "$BRIDGE_FILE" 2>/dev/null || true)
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
    systemctl daemon-reload
    systemctl enable orbitalx-firewall.service 2>/dev/null || true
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

get_psiphon_mode() {
    local mode=""
    if [ -f "$PSIPHON_MODE_FILE" ]; then
        mode=$(tr -d ' \t\r\n' < "$PSIPHON_MODE_FILE" 2>/dev/null || true)
    fi
    case "$mode" in
        sticky|stability) echo "$mode" ;;
        *) echo "$DEFAULT_PSIPHON_MODE" ;;
    esac
}

set_psiphon_mode() {
    local mode=${1:-}
    case "$mode" in
        sticky|stability) ;;
        *)
            set_error "Invalid Psiphon priority mode '${mode}'. Use 'sticky' or 'stability'."
            return 1
            ;;
    esac
    echo "$mode" > "$PSIPHON_MODE_FILE"
    chmod 0640 "$PSIPHON_MODE_FILE"
    chown root:"$SERVICE_USER" "$PSIPHON_MODE_FILE" 2>/dev/null || true
    # Update config.json for future starts without dropping active tunnels and their current IPs
    reapply_all_psiphon_configs 0
    systemctl restart orbitalx-monitor 2>/dev/null || true
    log_info "Psiphon priority mode set to ${mode}"
    print_info "Psiphon priority mode set to '${mode}' (monitor updated immediately; active tunnels keep their current IP until next restart)."
    return 0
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

# ==================== PROBING & DIAGNOSTICS ====================

get_socks_exit_ip() {
    local port=$1
    local ip
    ip=$(curl -sS --socks5-hostname "127.0.0.1:${port}" --connect-timeout 5 --max-time 8 "https://api.ipify.org?format=text" 2>/dev/null || true)
    if [[ ! "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        ip=$(curl -sS --socks5-hostname "127.0.0.1:${port}" --connect-timeout 5 --max-time 8 "https://checkip.amazonaws.com" 2>/dev/null | tr -d ' \r\n' || true)
    fi
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "$ip"
    else
        echo ""
    fi
}

check_socks_connectivity() {
    local port=$1
    local timeout=${2:-12}
    local code url
    for url in "https://cp.cloudflare.com/generate_204" "https://www.gstatic.com/generate_204" "https://example.com"; do
        code=$(curl -sS --socks5-hostname "127.0.0.1:${port}" \
            --connect-timeout 6 --max-time "$timeout" \
            -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || echo "000")
        if [ "$code" != "000" ] && [ -n "$code" ]; then
            return 0
        fi
    done
    return 1
}

get_ip_country() {
    local ip=$1
    local country
    country=$(curl -s --max-time 4 "http://ip-api.com/line/${ip}?fields=countryCode" 2>/dev/null | tr -d '\r\n' || true)
    if [[ "$country" =~ ^[A-Z]{2}$ ]]; then
        echo "$country"
    else
        echo ""
    fi
}

get_psiphon_connected_region() {
    local instance_id=$1
    local log_file="${LOG_DIR}/psiphon_${instance_id}.log"
    local raw=""

    if [ -f "$log_file" ]; then
        raw=$(awk '/ListeningSocksProxyPort/{buf=""} {buf=buf"\n"$0} END{print buf}' "$log_file" 2>/dev/null | grep "ConnectedServerRegion" | tail -n 1 || true)
    fi
    if [ -z "$raw" ]; then
        raw=$(journalctl -u "orbitalx-psiphon-${instance_id}" -n 150 --no-pager 2>/dev/null | grep "ConnectedServerRegion" | tail -n 1 || true)
    fi
    if [ -n "$raw" ]; then
        echo "$raw" | sed -n 's/.*"region"[[:space:]]*:[[:space:]]*"\([A-Z]\{2\}\)".*/\1/p' | head -n 1
    fi
}

get_psiphon_live_state() {
    local instance_id=$1
    local port=$2
    local unit="orbitalx-psiphon-${instance_id}"
    if ! systemctl is-active --quiet "$unit" 2>/dev/null; then
        echo "inactive"
        return
    fi
    local region
    region=$(get_psiphon_connected_region "$instance_id")
    if [ -n "$region" ] && ss -ltn "sport = :${port}" 2>/dev/null | grep -qE ":${port}\b"; then
        echo "active:${region}"
    else
        echo "connecting"
    fi
}

check_gemini_via_socks() {
    local port=$1
    local hdr_file body_file
    hdr_file=$(mktemp)
    body_file=$(mktemp)

    local http_code
    http_code=$(curl -sS -L --max-redirs 4 \
        --socks5-hostname "127.0.0.1:${port}" \
        --connect-timeout 6 --max-time 12 \
        -A "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36" \
        -H "Accept: text/html,application/xhtml+xml" \
        -H "Accept-Language: en-US,en;q=0.9" \
        -D "$hdr_file" -o "$body_file" -w '%{http_code}' \
        "https://gemini.google.com/app" 2>/dev/null || echo "000")

    local headers body_lc
    headers=$(tr -d '\r' < "$hdr_file" 2>/dev/null || true)
    body_lc=$(head -c 65536 "$body_file" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)
    rm -f "$hdr_file" "$body_file"

    if [ "$http_code" = "000" ] || [ -z "$http_code" ]; then
        echo "blocked:unreachable"
        return
    fi
    if [ "$http_code" = "429" ]; then
        echo "blocked:HTTP 429 rate limit"
        return
    fi
    if [ "$http_code" -ge 400 ]; then
        echo "blocked:HTTP ${http_code}"
        return
    fi
    if echo "$headers" | grep -qiE '^location:.*(/sorry|consent\.)'; then
        if echo "$headers" | grep -qi 'consent\.'; then
            echo "ok:consent"
            return
        fi
        echo "blocked:CAPTCHA redirect"
        return
    fi
    if echo "$body_lc" | grep -qE "unusual traffic|captcha|not supported in your|isn't supported in your|not available in your|isn't available in your"; then
        echo "blocked:region/captcha block"
        return
    fi
    if echo "$headers" | grep -qi "BardChatUi" || echo "$body_lc" | grep -qE 'og:site_name" content="gemini"|<title[^>]*>.*gemini'; then
        echo "ok"
        return
    fi
    echo "blocked:unexpected page (HTTP ${http_code})"
}

probe_instance() {
    local target_id=$1
    local check_gemini=${2:-1}
    local line
    line=$(grep "^${target_id}:" "$INSTANCES_FILE" 2>/dev/null || true)
    if [ -z "$line" ]; then
        echo "ok=0|error=not_found"
        return 1
    fi
    parse_instance_line "$line"

    local unit
    if [ "$INST_TYPE" = "TOR" ]; then
        unit="orbitalx-tor-${INST_ID}"
    else
        unit="orbitalx-psiphon-${INST_ID}"
    fi

    if ! systemctl is-active --quiet "$unit" 2>/dev/null; then
        echo "id=${INST_ID}|type=${INST_TYPE}|ok=0|latency_ms=0|ip=|region=|gemini=skipped|error=service_inactive"
        return 1
    fi

    local time_sec latency_ms exit_ip landed_region gemini_status="skipped"
    time_sec=$(curl -sS --socks5-hostname "127.0.0.1:${INST_PORT}" \
        --connect-timeout 6 --max-time 10 \
        -o /dev/null -w '%{time_total}' "https://example.com" 2>/dev/null || echo "")

    if [ -z "$time_sec" ]; then
        echo "id=${INST_ID}|type=${INST_TYPE}|ok=0|latency_ms=0|ip=|region=|gemini=blocked|error=tunnel_unreachable"
        return 1
    fi

    latency_ms=$(awk -v t="$time_sec" 'BEGIN { printf "%d", t * 1000 }')
    exit_ip=$(get_socks_exit_ip "$INST_PORT")

    if [ "$INST_TYPE" = "PSIPHON" ]; then
        landed_region=$(get_psiphon_connected_region "$INST_ID")
    fi
    if [ -z "$landed_region" ] && [ -n "$exit_ip" ]; then
        landed_region=$(get_ip_country "$exit_ip")
    fi

    if [ "$check_gemini" -eq 1 ]; then
        gemini_status=$(check_gemini_via_socks "$INST_PORT")
    fi

    echo "id=${INST_ID}|type=${INST_TYPE}|ok=1|latency_ms=${latency_ms}|ip=${exit_ip}|region=${landed_region}|gemini=${gemini_status}|error="
    return 0
}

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
SocksPort 127.0.0.1:${port}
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

    write_tor_unit "$instance_id"
    systemctl daemon-reload
    systemctl enable "orbitalx-tor-${instance_id}" >/dev/null 2>&1
    systemctl start "orbitalx-tor-${instance_id}"

    sleep 5
    if ! systemctl is-active --quiet "orbitalx-tor-${instance_id}"; then
        set_error "Tor instance ${instance_id} failed to start"
        systemctl disable "orbitalx-tor-${instance_id}" 2>/dev/null || true
        rm -f "/etc/systemd/system/orbitalx-tor-${instance_id}.service"
        rm -rf "$data_dir"
        systemctl daemon-reload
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
        systemctl stop "orbitalx-tor-${instance_id}" 2>/dev/null || true
        systemctl disable "orbitalx-tor-${instance_id}" 2>/dev/null || true
        rm -f "/etc/systemd/system/orbitalx-tor-${instance_id}.service"
        rm -rf "$data_dir"
        systemctl daemon-reload
        return 1
    fi

    echo "${instance_id}:TOR:${country}:${port}:${control_port}:${exit_ip}:active" >> "$INSTANCES_FILE"
    sync_bridge_if_enabled || true
    sync_firewall
    log_info "Created Tor instance ${instance_id} on port ${port} with IP ${exit_ip}"
    print_info "Tor ${instance_id} created ($(get_full_name "$country")) on 127.0.0.1:${port} (IP: ${exit_ip})"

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

    systemctl stop "orbitalx-tor-${instance_id}" 2>/dev/null || true
    systemctl disable "orbitalx-tor-${instance_id}" 2>/dev/null || true
    rm -f "/etc/systemd/system/orbitalx-tor-${instance_id}.service"
    systemctl daemon-reload

    rm -rf "${DATA_DIR:?}/${instance_id}"
    sed -i "/^${instance_id}:/d" "$INSTANCES_FILE"
    sync_bridge_if_enabled || true
    sync_firewall
    log_info "Removed Tor instance ${instance_id}"
    print_info "Tor ${instance_id} removed"
    return 0
}

tor_start_instance() {
    local instance_id=$1
    systemctl start "orbitalx-tor-${instance_id}"
    update_instance_record "$instance_id" "active"
    log_info "Started Tor ${instance_id}"
    print_info "Tor ${instance_id} started"
}

tor_stop_instance() {
    local instance_id=$1
    systemctl stop "orbitalx-tor-${instance_id}"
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

    local upstream_url psiphon_mode
    upstream_url=$(get_effective_upstream_url)
    psiphon_mode=$(get_psiphon_mode)

    local tmp_cfg="${config_file}.tmp.$$"
    jq \
        --arg region "$egress_region" \
        --argjson socks "$socks_port" \
        --argjson http "$http_port" \
        --arg datadir "$instance_dir" \
        --arg upstream "$upstream_url" \
        --arg mode "$psiphon_mode" \
        '
        .UseIndistinguishableTLS = (.UseIndistinguishableTLS // true)
        | .EmitDiagnosticNotices = true
        | .EstablishTunnelTimeoutSeconds = (.EstablishTunnelTimeoutSeconds // 0)
        | .TunnelPoolSize = (.TunnelPoolSize // 1)
        | (if $mode == "sticky" then .EstablishTunnelServerAffinityGracePeriodMilliseconds = (.EstablishTunnelServerAffinityGracePeriodMilliseconds // 10000) else . end)
        | .DisableLocalHTTPProxy = (.DisableLocalHTTPProxy // false)
        | (if $upstream != "" then .UpstreamProxyUrl = $upstream else . end)
        | .EgressRegion = $region
        | .LocalSocksProxyPort = $socks
        | .LocalHttpProxyPort = $http
        | .ListenInterface = "lo"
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
        if ! systemctl is-active --quiet "orbitalx-psiphon-${instance_id}" 2>/dev/null; then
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
    write_psiphon_unit "$instance_id"

    systemctl daemon-reload
    systemctl enable "orbitalx-psiphon-${instance_id}" >/dev/null 2>&1
    systemctl start "orbitalx-psiphon-${instance_id}"

    local ready_rc=0
    wait_for_psiphon_ready "$instance_id" "$socks_port" 45 || ready_rc=$?

    if [ "$ready_rc" -eq 1 ]; then
        local error_log
        error_log=$(journalctl -u "orbitalx-psiphon-${instance_id}" --no-pager -n 10 2>/dev/null | tail -n 5 || true)
        set_error "Psiphon instance ${instance_id} failed to start.\n${error_log}"
        systemctl disable "orbitalx-psiphon-${instance_id}" 2>/dev/null || true
        rm -f "/etc/systemd/system/orbitalx-psiphon-${instance_id}.service"
        rm -rf "${PSIPHON_BASE_DIR:?}/${instance_id}"
        systemctl daemon-reload
        return 1
    fi

    echo "${instance_id}:PSIPHON:${country}:${socks_port}:${http_port}:active" >> "$INSTANCES_FILE"
    sync_bridge_if_enabled || true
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

    systemctl stop "orbitalx-psiphon-${instance_id}" 2>/dev/null || true
    systemctl disable "orbitalx-psiphon-${instance_id}" 2>/dev/null || true
    rm -f "/etc/systemd/system/orbitalx-psiphon-${instance_id}.service"
    systemctl daemon-reload

    rm -rf "${PSIPHON_BASE_DIR:?}/${instance_id}"
    sed -i "/^${instance_id}:/d" "$INSTANCES_FILE"
    sync_bridge_if_enabled || true
    sync_firewall
    log_info "Removed Psiphon instance ${instance_id}"
    print_info "Psiphon ${instance_id} removed"
    return 0
}

psiphon_start_instance() {
    local instance_id=$1
    systemctl start "orbitalx-psiphon-${instance_id}"
    update_instance_record "$instance_id" "active"
    log_info "Started Psiphon ${instance_id}"
    print_info "Psiphon ${instance_id} started"
}

psiphon_stop_instance() {
    local instance_id=$1
    systemctl stop "orbitalx-psiphon-${instance_id}"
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
    local restart_active=${1:-1}
    [ -s "$INSTANCES_FILE" ] || return 0
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        parse_instance_line "$line"
        if [ "$INST_TYPE" = "PSIPHON" ]; then
            render_psiphon_config "$INST_ID" "$INST_COUNTRY" "$INST_PORT" "$INST_PORT2"
            if [ "$restart_active" -eq 1 ] && systemctl is-active --quiet "orbitalx-psiphon-${INST_ID}" 2>/dev/null; then
                systemctl restart "orbitalx-psiphon-${INST_ID}"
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
            systemctl stop orbitalx-upstream.service 2>/dev/null || true
            systemctl disable orbitalx-upstream.service 2>/dev/null || true
            rm -f /etc/systemd/system/orbitalx-upstream.service "$UPSTREAM_XRAY_CONFIG"
            systemctl daemon-reload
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
            systemctl stop orbitalx-upstream.service 2>/dev/null || true
            systemctl disable orbitalx-upstream.service 2>/dev/null || true
            rm -f /etc/systemd/system/orbitalx-upstream.service "$UPSTREAM_XRAY_CONFIG"
            systemctl daemon-reload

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
            local tmp_cfg="${UPSTREAM_XRAY_CONFIG%.json}.tmp.$$.json"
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
            write_upstream_unit
            systemctl daemon-reload
            systemctl enable orbitalx-upstream.service >/dev/null 2>&1
            systemctl restart orbitalx-upstream.service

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

# ==================== XRAY OUTBOUND BRIDGE ====================

build_bridge_xray_json() {
    local proto=$1
    local bridge_file=$2
    local instances_file=$3
    local out_xray_cfg=$4
    local port_min=${5:-20000}
    local port_max=${6:-20999}

    python3 - "$proto" "$bridge_file" "$instances_file" "$out_xray_cfg" "$port_min" "$port_max" << 'PYEOF'
import json, os, secrets, socket, sys, uuid

proto, bridge_path, inst_path, out_path, pmin, pmax = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5]), int(sys.argv[6])
valid_protos = ("vless", "vmess", "trojan", "shadowsocks", "socks")
if proto not in valid_protos:
    raise ValueError(f"Unsupported bridge protocol: {proto}")

state = {"enabled": True, "protocol": proto, "instances": {}}
if os.path.isfile(bridge_path):
    try:
        with open(bridge_path, "r", encoding="utf-8") as f:
            loaded = json.load(f)
            if isinstance(loaded, dict):
                state["instances"] = loaded.get("instances") or {}
    except Exception:
        pass

instances = []
used_ports = set()
if os.path.isfile(inst_path):
    with open(inst_path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            parts = line.split(":")
            if len(parts) < 5:
                continue
            inst_id, inst_type, country, socks_port = parts[0], parts[1], parts[2], int(parts[3])
            used_ports.add(socks_port)
            if len(parts) >= 5 and parts[4].isdigit():
                used_ports.add(int(parts[4]))
            instances.append((inst_id, inst_type, country, socks_port))

for v in state["instances"].values():
    if isinstance(v, dict) and isinstance(v.get("port"), int):
        used_ports.add(v["port"])

def port_free_local(p):
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        return s.connect_ex(("127.0.0.1", p)) != 0

def alloc_port():
    for p in range(pmin, pmax + 1):
        if p not in used_ports and port_free_local(p):
            used_ports.add(p)
            return p
    raise RuntimeError(f"No free port in {pmin}-{pmax}")

new_map = {}
inbounds = []
outbounds = [
    {"tag": "DIRECT", "protocol": "freedom"},
    {"tag": "BLOCK", "protocol": "blackhole"},
    {"tag": "DNS-OUT", "protocol": "dns"},
]
rules = [
    {"type": "field", "port": 53, "network": "udp", "outboundTag": "DNS-OUT"},
    {"type": "field", "protocol": ["quic"], "outboundTag": "BLOCK"},
    {"type": "field", "network": "udp", "port": 443, "outboundTag": "BLOCK"},
]

for inst_id, inst_type, country, socks_port in instances:
    prev = state["instances"].get(inst_id) or {}
    bport = prev.get("port")
    if not isinstance(bport, int) or bport < pmin or bport > pmax:
        bport = alloc_port()
    secret = prev.get("secret")
    if proto in ("vless", "vmess"):
        try:
            uuid.UUID(str(secret))
        except Exception:
            secret = str(uuid.uuid4())
    elif proto in ("trojan", "shadowsocks"):
        if not secret or len(str(secret)) < 12:
            secret = secrets.token_urlsafe(16)
    else:
        secret = ""

    new_map[inst_id] = {"port": bport, "secret": secret, "socks_port": socks_port}
    in_tag = f"bridge-in-{inst_id}"
    out_tag = f"tunnel-{inst_id}"

    inb = {
        "tag": in_tag,
        "listen": "127.0.0.1",
        "port": bport,
        "protocol": proto,
        "sniffing": {"enabled": True, "destOverride": ["http", "tls", "quic"]},
    }
    if proto == "vless":
        inb["settings"] = {"clients": [{"id": secret}], "decryption": "none"}
        inb["streamSettings"] = {"network": "tcp", "security": "none"}
    elif proto == "vmess":
        inb["settings"] = {"clients": [{"id": secret, "alterId": 0}]}
        inb["streamSettings"] = {"network": "tcp", "security": "none"}
    elif proto == "trojan":
        inb["settings"] = {"clients": [{"password": secret}]}
        inb["streamSettings"] = {"network": "tcp", "security": "none"}
    elif proto == "shadowsocks":
        inb["settings"] = {"method": "aes-128-gcm", "password": secret, "network": "tcp,udp"}
    elif proto == "socks":
        inb["settings"] = {"auth": "noauth", "udp": True}

    inbounds.append(inb)
    outbounds.append({
        "tag": out_tag,
        "protocol": "socks",
        "settings": {"servers": [{"address": "127.0.0.1", "port": socks_port}]},
    })
    rules.append({"type": "field", "inboundTag": [in_tag], "outboundTag": out_tag})

state["instances"] = new_map
tmp_bridge = bridge_path + ".tmp"
with open(tmp_bridge, "w", encoding="utf-8") as f:
    json.dump(state, f, indent=2)
os.replace(tmp_bridge, bridge_path)

cfg = {
    "log": {"loglevel": "warning"},
    "dns": {"servers": ["https+local://1.1.1.1/dns-query", "8.8.8.8"]},
    "inbounds": inbounds,
    "outbounds": outbounds,
    "routing": {"domainStrategy": "IPIfNonMatch", "rules": rules},
}
if inbounds:
    tmp_out = out_path + ".tmp"
    with open(tmp_out, "w", encoding="utf-8") as f:
        json.dump(cfg, f, indent=2)
    os.replace(tmp_out, out_path)
elif os.path.isfile(out_path):
    os.remove(out_path)
PYEOF
}

write_bridge_unit() {
    cat > /etc/systemd/system/orbitalx-bridge.service << EOF
[Unit]
Description=OrbitalX Local Xray Multi-Protocol Bridge
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=${XRAY_BIN} run -c ${BRIDGE_XRAY_CONFIG}
Restart=always
RestartSec=5
User=${SERVICE_USER}
Group=${SERVICE_USER}
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadOnlyPaths=${BRIDGE_XRAY_CONFIG}
MemoryMax=512M
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
}

sync_bridge_if_enabled() {
    [ -f "$BRIDGE_FILE" ] || return 0
    local enabled proto
    enabled=$(jq -r '.enabled // false' "$BRIDGE_FILE" 2>/dev/null || echo "false")
    [ "$enabled" = "true" ] || return 0

    proto=$(jq -r '.protocol // "vless"' "$BRIDGE_FILE" 2>/dev/null || echo "vless")
    [ -x "$XRAY_BIN" ] || { set_error "Xray binary not found at $XRAY_BIN. Run 'orbitalx update-core'."; return 1; }

    local tmp_xray="${BRIDGE_XRAY_CONFIG%.json}.tmp.$$.json"
    build_bridge_xray_json "$proto" "$BRIDGE_FILE" "$INSTANCES_FILE" "$tmp_xray" "$BRIDGE_PORT_MIN" "$BRIDGE_PORT_MAX" || {
        rm -f "$tmp_xray"
        set_error "Failed to generate bridge Xray config."
        return 1
    }
    chmod 0640 "$BRIDGE_FILE"
    chown root:"$SERVICE_USER" "$BRIDGE_FILE" 2>/dev/null || true

    if [ ! -f "$tmp_xray" ]; then
        systemctl stop orbitalx-bridge.service 2>/dev/null || true
        systemctl disable orbitalx-bridge.service 2>/dev/null || true
        rm -f "$BRIDGE_XRAY_CONFIG"
        return 0
    fi

    local test_out
    if ! test_out=$("$XRAY_BIN" run -test -c "$tmp_xray" 2>&1); then
        rm -f "$tmp_xray"
        set_error "Xray rejected bridge config: ${test_out}"
        return 1
    fi
    mv "$tmp_xray" "$BRIDGE_XRAY_CONFIG"
    chmod 0640 "$BRIDGE_XRAY_CONFIG"
    chown root:"$SERVICE_USER" "$BRIDGE_XRAY_CONFIG" 2>/dev/null || true

    ensure_service_user || return 1
    write_bridge_unit
    systemctl daemon-reload
    systemctl enable orbitalx-bridge.service >/dev/null 2>&1
    systemctl restart orbitalx-bridge.service
    return 0
}

bridge_enable() {
    local proto="${1:-vless}"
    proto=$(echo "$proto" | tr '[:upper:]' '[:lower:]')
    [ "$proto" = "ss" ] && proto="shadowsocks"
    case "$proto" in
        vless|vmess|trojan|shadowsocks|socks) ;;
        *) set_error "Invalid protocol '$proto'. Choose: vless (recommended), vmess, trojan, shadowsocks, socks"; return 1 ;;
    esac
    [ -x "$XRAY_BIN" ] || { set_error "Xray binary not found at $XRAY_BIN. Run 'orbitalx update-core'."; return 1; }

    local tmp="${BRIDGE_FILE}.tmp.$$"
    if [ -f "$BRIDGE_FILE" ]; then
        jq --arg p "$proto" '.enabled = true | .protocol = $p' "$BRIDGE_FILE" > "$tmp"
    else
        jq -n --arg p "$proto" '{enabled:true, protocol:$p, instances:{}}' > "$tmp"
    fi
    mv "$tmp" "$BRIDGE_FILE"
    chmod 0640 "$BRIDGE_FILE"
    chown root:"$SERVICE_USER" "$BRIDGE_FILE" 2>/dev/null || true

    sync_bridge_if_enabled || return 1
    sync_firewall
    if [ -s "$INSTANCES_FILE" ]; then
        print_info "Xray Outbound Bridge enabled (protocol: ${proto})."
    else
        print_info "Xray Outbound Bridge enabled (protocol: ${proto}). It will start automatically when you create an instance."
    fi
}

bridge_disable() {
    systemctl stop orbitalx-bridge.service 2>/dev/null || true
    systemctl disable orbitalx-bridge.service 2>/dev/null || true
    rm -f /etc/systemd/system/orbitalx-bridge.service "$BRIDGE_XRAY_CONFIG"
    systemctl daemon-reload
    if [ -f "$BRIDGE_FILE" ]; then
        local tmp="${BRIDGE_FILE}.tmp.$$"
        jq '.enabled = false' "$BRIDGE_FILE" > "$tmp"
        mv "$tmp" "$BRIDGE_FILE"
        chmod 0640 "$BRIDGE_FILE"
        chown root:"$SERVICE_USER" "$BRIDGE_FILE" 2>/dev/null || true
    fi
    sync_firewall
    print_info "Xray Outbound Bridge disabled."
}

bridge_links() {
    [ -f "$BRIDGE_FILE" ] || { set_error "Bridge not configured. Run 'orbitalx bridge enable vless'."; return 1; }
    local enabled
    enabled=$(jq -r '.enabled // false' "$BRIDGE_FILE")
    [ "$enabled" = "true" ] || { set_error "Bridge is currently disabled. Run 'orbitalx bridge enable vless'."; return 1; }

    python3 - "$BRIDGE_FILE" "$JSON_OUTPUT" << 'PYEOF'
import base64, json, sys, urllib.parse

with open(sys.argv[1], "r", encoding="utf-8") as f:
    b = json.load(f)
as_json = sys.argv[2] == "1"
proto = b.get("protocol", "vless")
items = []
for inst_id, info in sorted((b.get("instances") or {}).items()):
    port = info["port"]
    sec = info.get("secret", "")
    tag = urllib.parse.quote(inst_id)
    if proto == "vless":
        link = f"vless://{sec}@127.0.0.1:{port}?type=tcp&security=none&encryption=none#{tag}"
    elif proto == "vmess":
        obj = {"v": "2", "ps": inst_id, "add": "127.0.0.1", "port": str(port), "id": sec, "aid": "0", "scy": "auto", "net": "tcp", "type": "none", "tls": "none"}
        link = "vmess://" + base64.b64encode(json.dumps(obj, separators=(",", ":")).encode()).decode()
    elif proto == "trojan":
        link = f"trojan://{urllib.parse.quote(sec)}@127.0.0.1:{port}?security=none&type=tcp#{tag}"
    elif proto == "shadowsocks":
        cred = base64.b64encode(f"aes-128-gcm:{sec}".encode()).decode()
        link = f"ss://{cred}@127.0.0.1:{port}#{tag}"
    else:
        link = f"socks://127.0.0.1:{port}#{tag}"
    items.append({"id": inst_id, "protocol": proto, "port": port, "link": link})

if as_json:
    print(json.dumps(items, indent=2))
else:
    for it in items:
        print(f"{it['id']} ({it['protocol']} 127.0.0.1:{it['port']}):\n  {it['link']}")
PYEOF
}

bridge_outbounds() {
    [ -f "$BRIDGE_FILE" ] || { set_error "Bridge not configured. Run 'orbitalx bridge enable vless'."; return 1; }
    local enabled
    enabled=$(jq -r '.enabled // false' "$BRIDGE_FILE")
    [ "$enabled" = "true" ] || { set_error "Bridge is currently disabled. Run 'orbitalx bridge enable vless'."; return 1; }

    python3 - "$BRIDGE_FILE" << 'PYEOF'
import json, sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    b = json.load(f)
proto = b.get("protocol", "vless")
outs = []
for inst_id, info in sorted((b.get("instances") or {}).items()):
    port = info["port"]
    sec = info.get("secret", "")
    tag = f"{inst_id}_{proto.upper()}"
    if proto == "vless":
        o = {
            "tag": tag, "protocol": "vless",
            "settings": {"vnext": [{"address": "127.0.0.1", "port": port, "users": [{"id": sec, "encryption": "none"}]}]},
            "streamSettings": {"network": "tcp", "security": "none"},
        }
    elif proto == "vmess":
        o = {
            "tag": tag, "protocol": "vmess",
            "settings": {"vnext": [{"address": "127.0.0.1", "port": port, "users": [{"id": sec, "alterId": 0, "security": "auto"}]}]},
            "streamSettings": {"network": "tcp", "security": "none"},
        }
    elif proto == "trojan":
        o = {
            "tag": tag, "protocol": "trojan",
            "settings": {"servers": [{"address": "127.0.0.1", "port": port, "password": sec}]},
            "streamSettings": {"network": "tcp", "security": "none"},
        }
    elif proto == "shadowsocks":
        o = {
            "tag": tag, "protocol": "shadowsocks",
            "settings": {"servers": [{"address": "127.0.0.1", "port": port, "method": "aes-128-gcm", "password": sec}]},
        }
    else:
        o = {
            "tag": tag, "protocol": "socks",
            "settings": {"servers": [{"address": "127.0.0.1", "port": port}]},
        }
    outs.append(o)

print(json.dumps({"outbounds": outs}, indent=2))
PYEOF
}

bridge_status() {
    local enabled="false" proto="vless" state="inactive" count=0
    if [ -f "$BRIDGE_FILE" ]; then
        enabled=$(jq -r '.enabled // false' "$BRIDGE_FILE" 2>/dev/null || echo "false")
        proto=$(jq -r '.protocol // "vless"' "$BRIDGE_FILE" 2>/dev/null || echo "vless")
        count=$(jq -r '.instances // {} | length' "$BRIDGE_FILE" 2>/dev/null || echo 0)
    fi
    systemctl is-active --quiet orbitalx-bridge.service 2>/dev/null && state="active"
    if [ $JSON_OUTPUT -eq 1 ]; then
        jq -n --argjson en "$enabled" --arg p "$proto" --arg st "$state" --argjson cnt "$count" \
            '{enabled:$en,protocol:$p,service:$st,instances:$cnt}'
    else
        echo "Bridge Enabled : $enabled"
        echo "Protocol       : $proto"
        echo "Service Status : $state"
        echo "Bridged Tunnels: $count"
    fi
}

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
        write_upstream_unit
        systemctl daemon-reload
        systemctl enable orbitalx-upstream.service >/dev/null 2>&1 || true
        systemctl restart orbitalx-upstream.service || true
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
SocksPort 127.0.0.1:${INST_PORT}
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
                write_tor_unit "$INST_ID"
                systemctl daemon-reload
                if [ "$INST_STATUS" = "active" ]; then
                    systemctl enable --now "orbitalx-tor-${INST_ID}" >/dev/null 2>&1 || true
                fi
            elif [ "$INST_TYPE" = "PSIPHON" ]; then
                render_psiphon_config "$INST_ID" "$INST_COUNTRY" "$INST_PORT" "$INST_PORT2"
                write_psiphon_unit "$INST_ID"
                systemctl daemon-reload
                if [ "$INST_STATUS" = "active" ]; then
                    systemctl enable --now "orbitalx-psiphon-${INST_ID}" >/dev/null 2>&1 || true
                fi
            fi
        done < "$INSTANCES_FILE"
    fi

    sync_bridge_if_enabled || true
    sync_firewall
    print_info "Restore completed successfully."
}

# ==================== GENERAL INSTANCE MANAGEMENT ====================

list_instances() {
    if [ ! -s "$INSTANCES_FILE" ]; then
        if [ $JSON_OUTPUT -eq 1 ]; then
            echo "[]"
        else
            echo "No instances configured."
        fi
        return
    fi

    if [ $JSON_OUTPUT -eq 1 ]; then
        local arr="[]"
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            parse_instance_line "$line"
            local full_name state landed=""
            full_name=$(get_full_name "$INST_COUNTRY")
            if [ "$INST_TYPE" = "TOR" ]; then
                state=$(systemctl is-active "orbitalx-tor-${INST_ID}" 2>/dev/null || echo "inactive")
                landed="$INST_COUNTRY"
            else
                state=$(get_psiphon_live_state "$INST_ID" "$INST_PORT")
                if [[ "$state" == active:* ]]; then
                    landed="${state#active:}"
                    state="active"
                fi
            fi
            arr=$(echo "$arr" | jq \
                --arg id "$INST_ID" \
                --arg type "$INST_TYPE" \
                --arg country "$INST_COUNTRY" \
                --arg country_name "$full_name" \
                --argjson port "$INST_PORT" \
                --argjson port2 "$INST_PORT2" \
                --arg status "$state" \
                --arg desired "$INST_STATUS" \
                --arg exit_ip "$INST_IP" \
                --arg landed "$landed" \
                '. + [{id:$id,type:$type,country:$country,country_name:$country_name,port:$port,port2:$port2,status:$status,desired_status:$desired,exit_ip:$exit_ip,landed_region:$landed}]')
        done < "$INSTANCES_FILE"
        echo "$arr"
        return
    fi

    echo "Instances:"
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        parse_instance_line "$line"
        local full_name state
        full_name=$(get_full_name "$INST_COUNTRY")
        if [ "$INST_TYPE" = "TOR" ]; then
            state=$(systemctl is-active "orbitalx-tor-${INST_ID}" 2>/dev/null || echo "inactive")
            echo "  $INST_ID ($full_name) - TOR - SOCKS: 127.0.0.1:$INST_PORT - IP: ${INST_IP:-?} - Status: $state"
        elif [ "$INST_TYPE" = "PSIPHON" ]; then
            state=$(get_psiphon_live_state "$INST_ID" "$INST_PORT")
            echo "  $INST_ID ($full_name) - PSIPHON - SOCKS: 127.0.0.1:$INST_PORT, HTTP: 127.0.0.1:$INST_PORT2 - Status: $state"
        fi
    done < "$INSTANCES_FILE"
}

run_test_command() {
    local target=${1:-all}
    if [ ! -s "$INSTANCES_FILE" ]; then
        if [ $JSON_OUTPUT -eq 1 ]; then echo "[]"; else echo "No instances configured."; fi
        return 0
    fi

    local ids=()
    if [ "$target" = "all" ]; then
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            parse_instance_line "$line"
            ids+=("$INST_ID")
        done < "$INSTANCES_FILE"
    else
        ids+=("$target")
    fi

    local json_arr="[]"
    local id res
    for id in "${ids[@]}"; do
        res=$(probe_instance "$id" 1 || true)
        local ok latency ip region gemini err
        ok=$(echo "$res" | sed -n 's/.*ok=\([^|]*\).*/\1/p')
        latency=$(echo "$res" | sed -n 's/.*latency_ms=\([^|]*\).*/\1/p')
        ip=$(echo "$res" | sed -n 's/.*ip=\([^|]*\).*/\1/p')
        region=$(echo "$res" | sed -n 's/.*region=\([^|]*\).*/\1/p')
        gemini=$(echo "$res" | sed -n 's/.*gemini=\([^|]*\).*/\1/p')
        err=$(echo "$res" | sed -n 's/.*error=\([^|]*\).*/\1/p')

        if [ $JSON_OUTPUT -eq 1 ]; then
            json_arr=$(echo "$json_arr" | jq \
                --arg id "$id" --argjson ok "${ok:-0}" --argjson lat "${latency:-0}" \
                --arg ip "$ip" --arg reg "$region" --arg gem "$gemini" --arg err "$err" \
                '. + [{id:$id,ok:($ok==1),latency_ms:$lat,ip:$ip,region:$reg,gemini:$gem,error:$err}]')
        else
            if [ "$ok" = "1" ]; then
                printf "  %-18s | OK | %4sms | IP: %-15s | Exit: %-4s | Gemini: %s\n" \
                    "$id" "$latency" "${ip:-?}" "${region:-?}" "$gemini"
            else
                printf "  %-18s | FAIL (%s)\n" "$id" "${err:-unknown}"
            fi
        fi
    done

    [ $JSON_OUTPUT -eq 1 ] && echo "$json_arr"
    return 0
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
            12 "Xray Outbound Bridge (VLESS/VMess/SS/...)" \
            13 "Xray / v2rayNG Snippet" \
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
            12) bridge_menu_tui ;;
            13) show_xray_snippet_tui ;;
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
            active=$(systemctl is-active "orbitalx-tor-${INST_ID}" 2>/dev/null || echo "inactive")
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
    while true; do
        local current pmode
        current=$(get_monitor_interval)
        pmode=$(get_psiphon_mode)
        # shellcheck source=/dev/null
        source "$AUTORESTART_CONF" 2>/dev/null || true

        local choice
        choice=$(dialog --clear --title "Monitor & Auto-Restart" \
            --menu "Interval: ${current}s | Auto-restart: ${AUTORESTART_HOURS:-0}h | Psiphon mode: ${pmode}" 16 70 5 \
            1 "Set Monitor Interval (seconds)" \
            2 "Set Scheduled Auto-Restart Hours (0 = off)" \
            3 "Set Psiphon Priority Mode (${pmode})" \
            4 "Back" \
            2>&1 >/dev/tty) || return

        case $choice in
            1)
                local new
                new=$(dialog --title "Monitor Interval" \
                    --inputbox "Enter monitor interval in seconds (min 30):" 10 50 "$current" \
                    2>&1 >/dev/tty) || continue
                if [[ "$new" =~ ^[0-9]+$ ]] && [ "$new" -ge 30 ]; then
                    echo "$new" > "$MONITOR_INTERVAL_FILE"
                    systemctl restart orbitalx-monitor 2>/dev/null || true
                    dialog --msgbox "Monitor interval set to ${new}s." 6 40
                else
                    dialog --msgbox "Invalid input. Enter a number >= 30." 6 45
                fi
                ;;
            2)
                local hrs
                hrs=$(dialog --title "Scheduled Auto-Restart" \
                    --inputbox "Restart active tunnels every N hours (0 to disable):" 10 55 "${AUTORESTART_HOURS:-0}" \
                    2>&1 >/dev/tty) || continue
                if [[ "$hrs" =~ ^[0-9]+$ ]]; then
                    sed -i "s/^AUTORESTART_HOURS=.*/AUTORESTART_HOURS=${hrs}/" "$AUTORESTART_CONF"
                    dialog --msgbox "Scheduled auto-restart set to ${hrs} hours." 6 45
                else
                    dialog --msgbox "Invalid number." 6 30
                fi
                ;;
            3)
                local new_mode
                new_mode=$(dialog --clear --title "Psiphon Priority Mode" \
                    --menu "Current mode: ${pmode}\nChoose whether Psiphon prioritizes keeping the same IP/location or fast recovery:" 15 76 3 \
                    "sticky" "Fixed IP / Location (3-fail threshold, 10s server affinity)" \
                    "stability" "Uptime / Fast Recovery (1-fail threshold, fast server switch)" \
                    2>&1 >/dev/tty) || continue
                if set_psiphon_mode "$new_mode" >/dev/null 2>&1; then
                    dialog --msgbox "Psiphon priority mode set to '${new_mode}'.\nMonitor updated immediately; active tunnels keep their current IP until next restart." 8 60
                else
                    show_error_tui
                fi
                ;;
            4) return ;;
        esac
    done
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

bridge_menu_tui() {
    while true; do
        local en="false" proto="vless" st="inactive"
        if [ -f "$BRIDGE_FILE" ]; then
            en=$(jq -r '.enabled // false' "$BRIDGE_FILE" 2>/dev/null || echo "false")
            proto=$(jq -r '.protocol // "vless"' "$BRIDGE_FILE" 2>/dev/null || echo "vless")
        fi
        systemctl is-active --quiet orbitalx-bridge.service 2>/dev/null && st="active"

        local choice
        choice=$(dialog --clear --title "Xray Local Outbound Bridge" \
            --menu "Enabled: ${en} | Protocol: ${proto} | Service: ${st}" 17 72 7 \
            1 "Enable / Set Protocol: VLESS (Recommended)" \
            2 "Enable / Set Protocol: VMess" \
            3 "Enable / Set Protocol: Trojan" \
            4 "Enable / Set Protocol: Shadowsocks (AES-128-GCM)" \
            5 "Enable / Set Protocol: SOCKS5 (with Xray DNS/QUIC fix)" \
            6 "View Share Links / Outbounds JSON" \
            7 "Disable Bridge" \
            8 "Back" \
            2>&1 >/dev/tty) || break

        case $choice in
            1) bridge_enable vless && dialog --msgbox "Bridge enabled (VLESS)." 6 35 || show_error_tui ;;
            2) bridge_enable vmess && dialog --msgbox "Bridge enabled (VMess)." 6 35 || show_error_tui ;;
            3) bridge_enable trojan && dialog --msgbox "Bridge enabled (Trojan)." 6 35 || show_error_tui ;;
            4) bridge_enable shadowsocks && dialog --msgbox "Bridge enabled (Shadowsocks)." 6 40 || show_error_tui ;;
            5) bridge_enable socks && dialog --msgbox "Bridge enabled (Bridged SOCKS5)." 6 42 || show_error_tui ;;
            6)
                local tmp_b
                tmp_b=$(mktemp)
                {
                    echo "=== SHARE LINKS (import into x-ui / 3x-ui) ==="
                    bridge_links 2>&1 || true
                    echo ""
                    echo "=== XRAY OUTBOUNDS JSON ==="
                    bridge_outbounds 2>&1 || true
                } > "$tmp_b"
                dialog --title "OrbitalX Bridge Outbounds" --textbox "$tmp_b" 24 85
                rm -f "$tmp_b"
                ;;
            7) bridge_disable && dialog --msgbox "Bridge disabled." 6 35 || show_error_tui ;;
            8) break ;;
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
        choice=$(dialog --clear --title "Administration" \
            --menu "OrbitalX Admin" 17 60 8 \
            1 "Install (full setup)" \
            2 "Update OrbitalX from GitHub" \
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
    dialog --infobox "Checking for updates..." 5 40
    if update_core; then
        local new_version
        new_version=$(get_version)
        dialog --msgbox "Update completed!\n\nVersion: ${new_version}\nRestarting OrbitalX..." 9 50
        exec /usr/local/bin/orbitalx
    else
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

# ==================== CORE INSTALL/UPDATE/UNINSTALL ====================

migrate_existing_setup() {
    ensure_service_user || return 0
    create_dirs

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
                systemctl is-active --quiet "orbitalx-tor-${INST_ID}" 2>/dev/null && to_restart+=("orbitalx-tor-${INST_ID}")
                write_tor_unit "$INST_ID"
            elif [ "$INST_TYPE" = "PSIPHON" ] && [ -f "/etc/systemd/system/orbitalx-psiphon-${INST_ID}.service" ]; then
                systemctl is-active --quiet "orbitalx-psiphon-${INST_ID}" 2>/dev/null && to_restart+=("orbitalx-psiphon-${INST_ID}")
                render_psiphon_config "$INST_ID" "$INST_COUNTRY" "$INST_PORT" "$INST_PORT2"
                write_psiphon_unit "$INST_ID"
            fi
        done < "$INSTANCES_FILE"
        systemctl daemon-reload
    fi
    sync_firewall

    local unit
    for unit in "${to_restart[@]}"; do
        print_info "Restarting migrated service: $unit"
        systemctl restart "$unit" 2>/dev/null || true
    done
}

install_core() {
    check_root
    check_prerequisites || return 1
    create_dirs

    print_info "Installing OrbitalX script..."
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
    elif [ -n "$script_path" ] && [ -f "$script_path" ] && [ "$script_path" != "/usr/local/bin/orbitalx" ]; then
        cp "$script_path" /usr/local/bin/orbitalx
        chmod 0755 /usr/local/bin/orbitalx
        [ -f "$(dirname "$script_path")/VERSION" ] && cp "$(dirname "$script_path")/VERSION" /usr/local/bin/VERSION
    else
        set_error "Failed to install OrbitalX script."
        return 1
    fi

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
    migrate_existing_setup

    systemctl daemon-reload
    systemctl enable orbitalx-monitor.service 2>/dev/null || true
    systemctl restart orbitalx-monitor.service 2>/dev/null || true

    VERSION=$(get_version)
    print_info "Installation complete (v${VERSION})."
    return 0
}

update_core() {
    check_root

    local current_version remote_version
    current_version=$(get_version)
    print_info "Current version: $current_version"

    remote_version=$(curl -fsSL --max-time 15 "$REPO_RAW_URL_VERSION" 2>/dev/null | tr -d '\n\r' || true)
    if [ -z "$remote_version" ]; then
        set_error "Failed to fetch remote version from GitHub."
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
        print_info "Git repository detected. Pulling latest changes..."
        cd "$script_dir"
        if ! git pull; then
            set_error "Git pull failed."
            return 1
        fi
        if [ -f "$installed_path" ]; then
            cp "$script_path" "$installed_path"
            chmod 0755 "$installed_path"
            [ -f "${script_dir}/VERSION" ] && cp "${script_dir}/VERSION" "$(dirname "$installed_path")/VERSION"
            "$installed_path" post-update
            return $?
        fi
        "$script_path" post-update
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
        "$target_bin" post-update
        return $?
    fi
}

post_update_core() {
    check_root
    install_missing_packages || true
    install_psiphon 1 || true
    install_firewall_service || true
    migrate_existing_setup
    sync_bridge_if_enabled || true
    systemctl restart orbitalx-monitor 2>/dev/null || true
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
            systemctl stop "${unit_prefix}-${INST_ID}" 2>/dev/null || true
            systemctl disable "${unit_prefix}-${INST_ID}" 2>/dev/null || true
            rm -f "/etc/systemd/system/${unit_prefix}-${INST_ID}.service"
        done < "$INSTANCES_FILE"
    fi

    systemctl stop orbitalx-monitor orbitalx-upstream orbitalx-bridge orbitalx-firewall 2>/dev/null || true
    systemctl disable orbitalx-monitor orbitalx-upstream orbitalx-bridge orbitalx-firewall 2>/dev/null || true
    rm -f /etc/systemd/system/orbitalx-monitor.service \
          /etc/systemd/system/orbitalx-upstream.service \
          /etc/systemd/system/orbitalx-bridge.service \
          /etc/systemd/system/orbitalx-firewall.service
    rm -f /usr/local/bin/orbitalx /usr/local/bin/VERSION
    remove_firewall_rules
    systemctl daemon-reload

    if [ "$delete_data" -eq 0 ]; then
        rm -rf "$DATA_DIR" "$CONFIG_DIR" "$LOG_DIR" "$PID_DIR" "$PSIPHON_BASE_DIR" "$CORE_DIR"
        if id -u "$SERVICE_USER" &>/dev/null; then
            userdel "$SERVICE_USER" 2>/dev/null || true
        fi
    fi
}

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
            systemctl restart "orbitalx-tor-${id}"
            sleep 6
        else
            systemctl restart "orbitalx-psiphon-${id}"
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

monitor_daemon() {
    log_info "Monitor daemon started."
    declare -A psiphon_fail_counts=()
    # One-time migration if upgraded from a legacy version whose updater only restarted monitor
    if [ ! -f /etc/systemd/system/orbitalx-firewall.service ] || [ ! -x "$PSIPHON_BIN" ] || grep -ql '^User=root$' /etc/systemd/system/orbitalx-psiphon-*.service /etc/systemd/system/orbitalx-tor-*.service 2>/dev/null; then
        log_info "Detected unmigrated setup; running migration..."
        install_missing_packages || true
        install_psiphon 0 || true
        install_firewall_service || true
        migrate_existing_setup || true
    fi
    while true; do
        local interval psiphon_mode fail_threshold=3
        interval=$(get_monitor_interval)
        [[ "$interval" =~ ^[0-9]+$ ]] && [ "$interval" -ge 30 ] || interval="$DEFAULT_MONITOR_INTERVAL"
        psiphon_mode=$(get_psiphon_mode)
        [ "$psiphon_mode" = "stability" ] && fail_threshold=1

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

                if ! systemctl is-active --quiet "$unit" 2>/dev/null; then
                    log_warn "Service $unit was inactive; restarting..."
                    systemctl restart "$unit" || true
                    psiphon_fail_counts["$INST_ID"]=0
                    continue
                fi

                if [ "$due_autorestart" -eq 1 ]; then
                    restart_with_conditions "$INST_ID" "$INST_TYPE" "$INST_PORT" \
                        "${MAX_LATENCY_MS:-0}" "${REQUIRE_NEW_IP:-0}" "${REQUIRE_GEMINI:-0}" "${MAX_RETRIES:-5}" || true
                    psiphon_fail_counts["$INST_ID"]=0
                    sleep 3
                    continue
                fi

                if [ "$INST_TYPE" = "TOR" ]; then
                    local exit_ip need_rotate=0 ip_country=""
                    exit_ip=$(get_socks_exit_ip "$INST_PORT")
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
                        [ "$rotated" -eq 0 ] && systemctl restart "$unit" || true
                    fi
                else
                    if check_socks_connectivity "$INST_PORT" 12; then
                        psiphon_fail_counts["$INST_ID"]=0
                    else
                        local fails=$(( ${psiphon_fail_counts["$INST_ID"]:-0} + 1 ))
                        psiphon_fail_counts["$INST_ID"]=$fails
                        log_warn "Psiphon $INST_ID connectivity check failed (${fails}/${fail_threshold}, mode=${psiphon_mode})."
                        if [ "$fails" -ge "$fail_threshold" ]; then
                            psiphon_fail_counts["$INST_ID"]=0
                            log_warn "Psiphon $INST_ID unreachable (${fails} consecutive checks); restarting..."
                            systemctl restart "$unit" || true
                            wait_for_psiphon_ready "$INST_ID" "$INST_PORT" 35 || true
                        fi
                    fi
                fi
            done < "$INSTANCES_FILE"
        fi

        sleep "$interval"
    done
}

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
    # Extract global --json flag anywhere in args
    local args=() a
    for a in "$@"; do
        if [ "$a" = "--json" ]; then
            JSON_OUTPUT=1
        else
            args+=("$a")
        fi
    done
    set -- "${args[@]}"

    case "$1" in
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
            update_core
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
                systemctl restart orbitalx-monitor 2>/dev/null || true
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
        set-psiphon-mode)
            if [ -z "${2:-}" ] || [ "${2:-}" = "show" ] || [ "${2:-}" = "status" ]; then
                echo "Current Psiphon priority mode: $(get_psiphon_mode)"
                echo "Usage: orbitalx set-psiphon-mode <sticky|stability>"
            else
                check_root; create_dirs
                set_psiphon_mode "$2" || { print_error "$LAST_ERROR"; exit 1; }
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
        bridge)
            case "${2:-status}" in
                enable)
                    check_root; create_dirs
                    bridge_enable "${3:-vless}" || { print_error "$LAST_ERROR"; exit 1; }
                    ;;
                disable)
                    check_root
                    bridge_disable
                    ;;
                links)
                    bridge_links || { print_error "$LAST_ERROR"; exit 1; }
                    ;;
                outbounds)
                    bridge_outbounds || { print_error "$LAST_ERROR"; exit 1; }
                    ;;
                status)
                    bridge_status
                    ;;
                *)
                    print_error "Usage: orbitalx bridge <enable [vless|vmess|trojan|shadowsocks|socks]|disable|links|outbounds|status>"
                    exit 1
                    ;;
            esac
            ;;
        backup)
            check_root
            backup_config "${2:-}" || { print_error "$LAST_ERROR"; exit 1; }
            ;;
        restore)
            check_root
            restore_config "${2:-}" || { print_error "$LAST_ERROR"; exit 1; }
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
  update                                Update OrbitalX & core binaries from GitHub
  update-core                           Reinstall/update Psiphon ConsoleClient & Xray
  list [--json]                         List all instances and real connection state
  test [INSTANCE_ID|all] [--json]       Measure latency, Exit IP, and Gemini access
  create <COUNTRY...>                   Create Tor & Psiphon instances
  create-tor <COUNTRY...>               Create Tor instances only
  create-psiphon <COUNTRY...>           Create Psiphon instances only (supports ANY)
  start|stop|restart|remove <ID>        Manage an instance
  set-interval <SECONDS>                Set monitor probe interval (default: 600)
  set-autorestart <HOURS>               Scheduled tunnel auto-restart (0 = off)
  set-psiphon-mode <sticky|stability>   Psiphon priority: sticky (fixed IP) or stability
  set-psiphon-config <file|-|clear>     Use custom Psiphon deployment JSON
  show-psiphon-config                   Print active base Psiphon config
  set-upstream <none|proxy|v2ray> [val] Route Psiphon through proxy or V2Ray link
  test-upstream [proxy|v2ray] [val]     Test upstream connectivity
  xray-snippet                          Print v2rayNG-compatible Xray JSON snippet
  bridge enable [vless|vmess|trojan|shadowsocks|socks]
                                        Expose tunnels as Xray outbounds on 127.0.0.1 (vless recommended)
  bridge disable|status|links|outbounds Manage local Xray Outbound Bridge
  backup [file.tar.gz]                  Export OrbitalX configuration archive
  restore <file.tar.gz>                 Restore configuration and recreate services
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
