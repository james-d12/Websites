#!/usr/bin/env bash

# Domain health checker script
# Checks DNS, SSL, HTTP->HTTPS redirect, and HTTPS response for configured sites.
# With no arguments, automatically loads all sites from config/modules/web/default.nix.

set -uo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
DIM='\033[2m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WEB_CONFIG="${SCRIPT_DIR}/../config/modules/web/default.nix"

list_only=false
verbose=false
file_arg=""
positional=()

usage() {
    cat <<EOF
Usage: $0 [OPTIONS] [domain1 domain2 ...]

With no arguments, checks all websites defined in config/modules/web/default.nix.

Options:
  -f <file>    Read domains from a file (one per line)
  -v, --verbose Show full DNS records, SSL issuer, and redirect URLs
  --list       List domains that would be checked without running checks
  -h, --help   Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --list)
            list_only=true
            shift
            ;;
        -v|--verbose)
            verbose=true
            shift
            ;;
        -f)
            file_arg="${2:-}"
            if [[ -z "$file_arg" || ! -f "$file_arg" ]]; then
                echo -e "${RED}Error: File not found or not specified${NC}" >&2
                exit 1
            fi
            shift 2
            ;;
        *)
            positional+=("$1")
            shift
            ;;
    esac
done

hosts=()

if [[ -n "$file_arg" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        clean=$(echo "$line" | sed 's|https\?://||' | sed 's|/.*||' | sed 's/^www\.//')
        hosts+=("$clean" "www.${clean}")
    done < "$file_arg"
elif [[ ${#positional[@]} -gt 0 ]]; then
    for d in "${positional[@]}"; do
        clean=$(echo "$d" | sed 's|https\?://||' | sed 's|/.*||' | sed 's/^www\.//')
        hosts+=("$clean" "www.${clean}")
    done
else
    if [[ ! -f "$WEB_CONFIG" ]]; then
        echo -e "${RED}Error: Web config not found at ${WEB_CONFIG}${NC}" >&2
        usage >&2
        exit 1
    fi
    while IFS= read -r site; do
        [[ -z "$site" ]] && continue
        hosts+=("$site")
        if grep -Fq "\"www.${site}\"" "$WEB_CONFIG"; then
            hosts+=("www.${site}")
        fi
    done < <(sed -n 's/^[[:space:]]*name = "\([^"]*\)";.*/\1/p' "$WEB_CONFIG")
fi

if [[ ${#hosts[@]} -eq 0 ]]; then
    echo -e "${RED}Error: No domains found to check.${NC}" >&2
    exit 1
fi

if [[ "$list_only" == true ]]; then
    printf '%s\n' "${hosts[@]}"
    exit 0
fi

# Check required tools
for cmd in curl openssl dig; do
    if ! command -v "$cmd" &>/dev/null; then
        echo -e "${RED}Error: $cmd is required but not installed.${NC}" >&2
        exit 1
    fi
done

fmt_cell() {
    local color=$1
    local icon=$2
    local width=$3
    local text=$4
    printf "${color}%s %-${width}s${NC}" "$icon" "$text"
}

passed=0
failed=0
failures=()

echo -e "${YELLOW}Domain Health Check (${#hosts[@]} hosts)${NC}"
printf "${DIM}%-36s %-19s %-18s %-14s %-10s${NC}\n" "HOST" "DNS" "SSL" "HTTP->HTTPS" "HTTPS"
printf "${DIM}%.0s─" {1..99}
printf "${NC}\n"

for host in "${hosts[@]}"; do
    host_errors=()

    # 1. DNS
    a_records=$(dig +short A "$host" 2>/dev/null | grep -E '^[0-9]+\.' || true)
    aaaa_records=$(dig +short AAAA "$host" 2>/dev/null || true)
    cname=$(dig +short CNAME "$host" 2>/dev/null || true)

    if [[ -n "$a_records" ]]; then
        first_ip=$(echo "$a_records" | head -n 1)
        ip_count=$(echo "$a_records" | wc -l | tr -d ' ')
        if [[ "$ip_count" -gt 1 ]]; then
            dns_cell=$(fmt_cell "$GREEN" "✓" 17 "${first_ip}+")
        else
            dns_cell=$(fmt_cell "$GREEN" "✓" 17 "${first_ip}")
        fi
    elif [[ -n "$aaaa_records" ]]; then
        dns_cell=$(fmt_cell "$GREEN" "✓" 17 "IPv6")
    elif [[ -n "$cname" ]]; then
        dns_cell=$(fmt_cell "$GREEN" "✓" 17 "CNAME")
    else
        dns_cell=$(fmt_cell "$RED" "✗" 17 "none")
        host_errors+=("DNS missing")
    fi

    # 2. SSL
    ssl_output=$(echo | openssl s_client -servername "$host" -connect "${host}:443" 2>/dev/null || true)
    expiry=""
    issuer=""
    if echo "$ssl_output" | grep -q "Verify return code: 0"; then
        expiry=$(echo "$ssl_output" | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2 || true)
        issuer=$(echo "$ssl_output" | openssl x509 -noout -issuer 2>/dev/null | sed 's/^issuer=//' || true)
        short_exp=$(echo "$expiry" | awk '{print $1, $2, $4}')
        ssl_cell=$(fmt_cell "$GREEN" "✓" 16 "${short_exp:-valid}")
    else
        err_code=$(echo "$ssl_output" | grep "Verify return code:" | head -n 1 | sed 's/^[[:space:]]*//' || true)
        ssl_cell=$(fmt_cell "$RED" "✗" 16 "invalid")
        host_errors+=("SSL invalid${err_code:+ (${err_code})}")
    fi

    # 3. HTTP -> HTTPS redirect
    http_resp=$(curl -sI -o /dev/null -w "%{http_code} %{redirect_url}" --max-time 10 "http://${host}" 2>/dev/null || echo "000 ")
    http_code=$(echo "$http_resp" | awk '{print $1}')
    redirect_url=$(echo "$http_resp" | awk '{print $2}')

    if [[ "$http_code" =~ ^(301|302|307|308)$ ]]; then
        if [[ "$redirect_url" == https://* ]]; then
            http_cell=$(fmt_cell "$GREEN" "✓" 12 "${http_code}")
        else
            http_cell=$(fmt_cell "$YELLOW" "⚠" 12 "${http_code} (http)")
            host_errors+=("HTTP redirects to non-HTTPS (${redirect_url})")
        fi
    elif [[ "$http_code" == "200" ]]; then
        http_cell=$(fmt_cell "$RED" "✗" 12 "no redir")
        host_errors+=("HTTP returned 200 (no HTTPS redirect)")
    else
        http_cell=$(fmt_cell "$RED" "✗" 12 "${http_code:-err}")
        host_errors+=("HTTP failed (${http_code:-err})")
    fi

    # 4. HTTPS response
    https_code=$(curl -sI -o /dev/null -w "%{http_code}" --max-time 10 "https://${host}" 2>/dev/null || echo "000")
    if [[ "$https_code" =~ ^(200|301|302|307|308)$ ]]; then
        https_cell=$(fmt_cell "$GREEN" "✓" 8 "${https_code}")
    else
        https_cell=$(fmt_cell "$RED" "✗" 8 "${https_code:-err}")
        host_errors+=("HTTPS failed (${https_code:-err})")
    fi

    # Print row
    printf "%-36s %b %b %b %b\n" "$host" "$dns_cell" "$ssl_cell" "$http_cell" "$https_cell"

    if [[ "$verbose" == true ]]; then
        [[ -n "$aaaa_records" ]] && echo -e "  ${DIM}AAAA: $(echo "$aaaa_records" | tr '\n' ' ')${NC}"
        [[ -n "$cname" ]] && echo -e "  ${DIM}CNAME: ${cname}${NC}"
        [[ -n "$issuer" ]] && echo -e "  ${DIM}SSL Issuer: ${issuer} (expires ${expiry})${NC}"
        [[ -n "$redirect_url" ]] && echo -e "  ${DIM}HTTP -> ${redirect_url}${NC}"
    fi

    if [[ ${#host_errors[@]} -eq 0 ]]; then
        passed=$((passed + 1))
    else
        failed=$((failed + 1))
        failures+=("${host}: $(IFS=', '; echo "${host_errors[*]}")")
    fi
done

# Summary
printf "${DIM}%.0s─" {1..99}
printf "${NC}\n"
if [[ "$failed" -eq 0 ]]; then
    echo -e "${GREEN}Summary: ${passed}/${#hosts[@]} hosts passed (0 failed)${NC}"
else
    echo -e "${RED}Summary: ${passed}/${#hosts[@]} hosts passed (${failed} failed)${NC}"
    for f in "${failures[@]}"; do
        echo -e "  ${RED}✗ ${f}${NC}"
    done
    exit 1
fi
