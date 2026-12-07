#!/bin/bash
# OrbitalX module: probe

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
    if [ -z "$raw" ] && has_systemd; then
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
    if ! svc_is_active "$unit"; then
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

    if ! svc_is_active "$unit"; then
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
                state=$(svc_state "orbitalx-tor-${INST_ID}")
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
            state=$(svc_state "orbitalx-tor-${INST_ID}")
            echo "  $INST_ID ($full_name) - TOR - SOCKS: ${ORBITALX_BIND_ADDR}:$INST_PORT - IP: ${INST_IP:-?} - Status: $state"
        elif [ "$INST_TYPE" = "PSIPHON" ]; then
            state=$(get_psiphon_live_state "$INST_ID" "$INST_PORT")
            echo "  $INST_ID ($full_name) - PSIPHON - SOCKS: ${ORBITALX_BIND_ADDR}:$INST_PORT, HTTP: ${ORBITALX_BIND_ADDR}:$INST_PORT2 - Status: $state"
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

