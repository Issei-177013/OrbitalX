#!/bin/bash
# OrbitalX module: common

# ==================== GLOBALS ====================
SCRIPT_NAME="OrbitalX"
REPO_OWNER_REPO="Issei-177013/OrbitalX"
set_repo_urls() {
    local branch="${ORBITALX_BRANCH:-beta}"
    REPO_RAW_BASE="https://raw.githubusercontent.com/${REPO_OWNER_REPO}/${branch}"
    REPO_RAW_URL_SCRIPT="${REPO_RAW_BASE}/orbitalx.sh"
    REPO_RAW_URL_VERSION="${REPO_RAW_BASE}/VERSION"
}
set_repo_urls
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
PSIPHON_EXTRA_CONFIG="${CONFIG_DIR}/psiphon-extra.json"
UPSTREAM_FILE="${CONFIG_DIR}/upstream.json"
UPSTREAM_XRAY_CONFIG="${CONFIG_DIR}/upstream-xray.json"
UPSTREAM_XRAY_PORT=18999

DEFAULT_MONITOR_INTERVAL=600
TUI_MODE=0
JSON_OUTPUT=0
ORBITALX_BIND_ADDR="${ORBITALX_BIND_ADDR:-127.0.0.1}"
ORBITALX_NO_FIREWALL="${ORBITALX_NO_FIREWALL:-0}"

# Psiphon & Xray Core
CORE_DIR="/etc/psiphon"
PSIPHON_BIN="${CORE_DIR}/ConsoleClient"
PSIPHON_LEGACY_BIN="${CORE_DIR}/psiphon-tunnel-core-x86_64"
XRAY_BIN="${CORE_DIR}/xray"
CTL_BIN="${CORE_DIR}/orbitalx-ctl"
HUB_CONFIG="${CONFIG_DIR}/hub.json"
NODE_CONFIG="${CONFIG_DIR}/node.json"
NODES_FILE="${CONFIG_DIR}/nodes.json"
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
}

