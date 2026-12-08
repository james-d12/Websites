#!/usr/bin/env bash

# VPS Health & Status Report Script
# Runs NixOS, systemd, ACME, Docker, Fail2ban, AppArmor, disk/memory, and journal checks.
# By default, connects to the VPS defined in ../.env over SSH (single session).
# Pass --local to run directly on the VPS itself.

set -uo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

LOCAL_MODE=false
JOURNAL_PRIORITY="err"
VERBOSE=false

usage() {
    cat <<EOF
Usage: $0 [OPTIONS]

Runs a health and failure report for the NixOS VPS.
When run locally (with server/.env present), it SSHes into the VPS automatically.

Options:
  --local        Run checks on the current machine instead of SSHing to the VPS
  -w, --warnings Include journal warnings in addition to errors (-p warning)
  -v, --verbose  Show full systemctl status output for core services
  -h, --help     Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --local)
            LOCAL_MODE=true
            shift
            ;;
        -w|--warnings)
            JOURNAL_PRIORITY="warning"
            shift
            ;;
        -v|--verbose)
            VERBOSE=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo -e "${RED}Unknown option: $1${NC}" >&2
            usage >&2
            exit 1
            ;;
    esac
done

section() {
    echo ""
    echo -e "${YELLOW}═══════════════════════════════════════════════════════════════${NC}"
    echo -e "${YELLOW}$1${NC}"
    echo -e "${YELLOW}═══════════════════════════════════════════════════════════════${NC}"
}

run_local_report() {
    # Authenticate sudo once up front so subsequent checks don't re-prompt
    echo -e "${BLUE}Authenticating sudo on $(hostname)...${NC}"
    if ! sudo -v; then
        echo -e "${RED}Failed to obtain sudo privileges.${NC}" >&2
        exit 1
    fi

    local issues=0

    # 1. System & Generations
    section "1. System & NixOS Generations"
    echo -e "${BLUE}Booted system:${NC} $(readlink -f /run/current-system)"
    echo -e "${BLUE}Kernel:${NC}        $(uname -r)"
    echo -e "${BLUE}Uptime:${NC}        $(uptime -p)"
    echo ""
    echo -e "${BLUE}Generations:${NC}"
    sudo nix-env --list-generations --profile /nix/var/nix/profiles/system
    echo ""
    echo -e "${BLUE}Generation targets:${NC}"
    ls -l /nix/var/nix/profiles/system-*-link 2>/dev/null || echo "No generation links found."

    # 2. Failed Systemd Units
    section "2. Failed Systemd Units"
    local failed_units
    failed_units=$(systemctl --failed --no-legend --no-pager || true)
    if [[ -z "$failed_units" ]]; then
        echo -e "${GREEN}✓ 0 failed units${NC}"
    else
        echo -e "${RED}✗ Failed units detected:${NC}"
        systemctl --failed --no-pager
        issues=$((issues + 1))
    fi

    # 3. Core Services
    section "3. Core Services"
    local services=(
        dbus-broker
        httpd
        docker
        directus
        fail2ban
        firewall
        sshd
        NetworkManager
    )
    for svc in "${services[@]}"; do
        local state label
        state=$(systemctl is-active "$svc" 2>/dev/null || true)
        label="$svc"
        [[ "$svc" == "httpd" ]] && label="httpd (Apache)"
        if [[ "$state" == "active" ]]; then
            echo -e "  ${GREEN}✓${NC} $(printf '%-18s' "$label") ${GREEN}${state}${NC}"
        else
            echo -e "  ${RED}✗${NC} $(printf '%-18s' "$label") ${RED}${state:-unknown}${NC}"
            issues=$((issues + 1))
        fi
    done

    if [[ "$VERBOSE" == true ]]; then
        echo ""
        sudo systemctl status "${services[@]}" --no-pager || true
    fi

    # 4. ACME SSL Certificates & Timers
    section "4. ACME SSL Services & Timers"
    local failed_acme
    failed_acme=$(systemctl list-units 'acme-*' --state=failed --no-legend --no-pager || true)
    if [[ -z "$failed_acme" ]]; then
        echo -e "${GREEN}✓ No failed ACME units${NC}"
    else
        echo -e "${RED}✗ Failed ACME units detected:${NC}"
        echo "$failed_acme"
        issues=$((issues + 1))
    fi
    echo ""
    systemctl list-units 'acme-*' --all --no-pager

    # 5. Docker Containers
    section "5. Docker Containers"
    sudo docker ps -a --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Ports}}' || {
        echo -e "${RED}✗ Failed to query Docker containers${NC}"
        issues=$((issues + 1))
    }

    # 6. Disk & Memory Usage
    section "6. Disk & Memory Usage"
    echo -e "${BLUE}Disk:${NC}"
    df -h / /boot
    echo ""
    echo -e "${BLUE}Memory:${NC}"
    free -h

    # 7. AppArmor
    section "7. AppArmor Status & Denials"
    local aa_denials
    aa_denials=$(sudo dmesg -T | grep -i apparmor | grep -iE 'denied|killed|error' || true)
    if [[ -z "$aa_denials" ]]; then
        echo -e "${GREEN}✓ No AppArmor denials or kills in dmesg${NC}"
    else
        echo -e "${RED}✗ AppArmor denials/kills found:${NC}"
        echo "$aa_denials"
        issues=$((issues + 1))
    fi
    if [[ "$VERBOSE" == true ]]; then
        echo ""
        sudo dmesg -T | grep -i apparmor || true
    fi

    # 8. Fail2ban Summary
    section "8. Fail2ban Summary"
    if ! command -v fail2ban-client &>/dev/null; then
        echo -e "${YELLOW}⚠ fail2ban-client not found${NC}"
    else
        local f2b_status
        if ! f2b_status=$(sudo fail2ban-client status 2>&1); then
            echo -e "${RED}✗ Failed to query fail2ban: ${f2b_status}${NC}"
            issues=$((issues + 1))
        else
            local jail_list
            jail_list=$(echo "$f2b_status" | sed -n 's/.*Jail list:[[:space:]]*//p')
            if [[ -z "$jail_list" ]]; then
                echo -e "${YELLOW}⚠ No active fail2ban jails${NC}"
            else
                printf "${BLUE}%-20s %-18s %-14s %-18s %-14s${NC}\n" \
                    "JAIL" "CURRENT FAILED" "TOTAL FAILED" "CURRENT BANNED" "TOTAL BANNED"
                local sum_cur_banned=0
                local sum_tot_banned=0
                local jail
                while IFS= read -r jail; do
                    jail=$(echo "$jail" | tr -d '[:space:]')
                    [[ -z "$jail" ]] && continue
                    local j_out cur_failed tot_failed cur_banned tot_banned banned_ips
                    j_out=$(sudo fail2ban-client status "$jail" 2>/dev/null || true)
                    cur_failed=$(echo "$j_out" | sed -n 's/.*Currently failed:[[:space:]]*//p' | head -n 1)
                    tot_failed=$(echo "$j_out" | sed -n 's/.*Total failed:[[:space:]]*//p' | head -n 1)
                    cur_banned=$(echo "$j_out" | sed -n 's/.*Currently banned:[[:space:]]*//p' | head -n 1)
                    tot_banned=$(echo "$j_out" | sed -n 's/.*Total banned:[[:space:]]*//p' | head -n 1)
                    banned_ips=$(echo "$j_out" | sed -n 's/.*Banned IP list:[[:space:]]*//p' | head -n 1)

                    cur_failed=${cur_failed:-0}
                    tot_failed=${tot_failed:-0}
                    cur_banned=${cur_banned:-0}
                    tot_banned=${tot_banned:-0}

                    sum_cur_banned=$((sum_cur_banned + cur_banned))
                    sum_tot_banned=$((sum_tot_banned + tot_banned))

                    printf "%-20s %-18s %-14s %-18s %-14s\n" \
                        "$jail" "$cur_failed" "$tot_failed" "$cur_banned" "$tot_banned"

                    if [[ "$VERBOSE" == true && -n "$banned_ips" ]]; then
                        echo -e "  ${YELLOW}Banned IPs:${NC} ${banned_ips}"
                    fi
                done < <(echo "$jail_list" | tr ',' '\n')
                echo ""
                echo -e "${GREEN}✓ Active bans: ${sum_cur_banned} | Total banned (since restart): ${sum_tot_banned}${NC}"
            fi
        fi
    fi

    # 9. Systemd Journal
    section "9. Journal (current boot, priority >= ${JOURNAL_PRIORITY})"
    local journal_out
    journal_out=$(sudo journalctl -b -p "$JOURNAL_PRIORITY" --no-pager || true)
    if [[ -z "$journal_out" || "$journal_out" == "-- No entries --" ]]; then
        echo -e "${GREEN}✓ No journal entries at priority '${JOURNAL_PRIORITY}' or higher${NC}"
    else
        echo "$journal_out"
        if [[ "$JOURNAL_PRIORITY" == "err" ]]; then
            issues=$((issues + 1))
        fi
    fi

    # Summary
    section "Summary"
    if [[ "$issues" -eq 0 ]]; then
        echo -e "${GREEN}✓ All checks passed with no issues detected.${NC}"
    else
        echo -e "${RED}✗ ${issues} check(s) reported issues — review output above.${NC}"
        exit 1
    fi
}

# Main
if [[ "$LOCAL_MODE" == true ]]; then
    run_local_report
    exit 0
fi

# Remote mode: load connection details from server/.env
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/../.env"

if [[ ! -f "$ENV_FILE" ]]; then
    echo -e "${RED}Error: ${ENV_FILE} not found.${NC}" >&2
    echo "Run with --local if you are executing this directly on the VPS." >&2
    exit 1
fi

# shellcheck disable=SC1090
set -a
source "$ENV_FILE"
set +a

for var in TARGET_HOST USER PORT; do
    if [[ -z "${!var:-}" ]]; then
        echo -e "${RED}Error: ${var} is not set in ${ENV_FILE}.${NC}" >&2
        exit 1
    fi
done

remote_flags="--local"
[[ "$JOURNAL_PRIORITY" == "warning" ]] && remote_flags+=" --warnings"
[[ "$VERBOSE" == true ]] && remote_flags+=" --verbose"

echo -e "${BLUE}Running VPS health report on ${USER}@${TARGET_HOST}:${PORT}...${NC}"
encoded_script=$(base64 < "$0" | tr -d '\n')

ssh -t -p "$PORT" "${USER}@${TARGET_HOST}" \
    "tmp=\$(mktemp /tmp/vps-health.XXXXXX.sh) && trap 'rm -f \"\$tmp\"' EXIT && printf '%s' '${encoded_script}' | base64 -d > \"\$tmp\" && bash \"\$tmp\" ${remote_flags}"
