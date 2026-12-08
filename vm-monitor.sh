#!/bin/sh
# ============================================================
#  VM Monitor — shared monitor for every bot in this folder
#
#  setup   : ask for a Discord webhook (saved to .vm-monitor.conf)
#  check   : one CPU/RAM check; suspends VPS if above 70%
#  loop    : background daemon — checks every 60 seconds
#  status  : show current CPU/RAM usage
#
#  Rule: if the VPS goes over 70% RAM or 70% CPU, the VMs,
#  Docker containers, LXC containers and PRoot sessions are
#  stopped and an alert is posted to the Discord webhook.
# ============================================================

MONITOR_CONF="$(dirname "$0")/.vm-monitor.conf"
LOG_FILE="/var/log/vm-monitor.log"
CHECK_INTERVAL=60
CPU_THRESHOLD=70
RAM_THRESHOLD=70

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
RESET='\033[0m'

HNAME="$(hostname 2>/dev/null || echo unknown)"

now() { date '+%Y-%m-%d %H:%M:%S'; }
log() { printf '[%s] %s\n' "$(now)" "$*" >> "$LOG_FILE" 2>/dev/null; printf '[%s] %s\n' "$(now)" "$*"; }

json_escape() { printf '%s' "$*" | sed 's/\\/\\\\/g; s/"/\\"/g'; }

load_webhook() { WEBHOOK_URL=""; [ -f "$MONITOR_CONF" ] && WEBHOOK_URL=$(cat "$MONITOR_CONF"); }

save_webhook() {
    printf '%s' "$1" > "$MONITOR_CONF"
    chmod 600 "$MONITOR_CONF" 2>/dev/null
}

prompt_webhook() {
    echo "${CYAN}== VM Monitor ==${RESET}"
    echo "No Discord webhook URL has been configured yet."
    printf "${CYAN}Enter Discord webhook URL for monitoring alerts:${RESET} "
    read -r WEBHOOK_URL
    WEBHOOK_URL=$(printf '%s' "$WEBHOOK_URL" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    if [ -z "$WEBHOOK_URL" ]; then
        echo "${RED}Webhook left empty — monitoring alerts disabled.${RESET}"
    else
        save_webhook "$WEBHOOK_URL"
        echo "${GREEN}Webhook saved in $MONITOR_CONF${RESET}"
    fi
}

setup() {
    if [ -f "$MONITOR_CONF" ] && [ -s "$MONITOR_CONF" ]; then
        load_webhook
        if [ -n "$WEBHOOK_URL" ]; then
            echo "${GREEN}VM Monitor: webhook already configured ($MONITOR_CONF)${RESET}"
            return 0
        fi
    fi
    prompt_webhook
}

send_alert() {
    [ -n "$WEBHOOK_URL" ] || return 0
    escaped=$(json_escape "$*")
    body=$(printf '{"username":"VM Monitor","content":"🖥 **%s** | %s\n📊 CPU: %s%% | RAM: %s%%\n⚠ %s"}' "$HNAME" "$(now)" "${CPU_PCT:-?}" "${RAM_PCT:-?}" "$escaped")
    curl -s -m 10 -X POST -H "Content-Type: application/json" -d "$body" "$WEBHOOK_URL" >/dev/null 2>&1 || true
}

# --- CPU: two /proc/stat samples 1s apart ------------------
cpu_sample() {
    set -- $(grep '^cpu ' /proc/stat)
    shift
    CPU_USER=${1:-0}; CPU_NICE=${2:-0}; CPU_SYS=${3:-0}; CPU_IDLE=${4:-0}
    CPU_IOWAIT=${5:-0}; CPU_IRQ=${6:-0}; CPU_SOFTIRQ=${7:-0}; CPU_STEAL=${8:-0}
    CPU_GUEST=${9:-0}; CPU_GNICE=${10:-0}
    CPU_TOTAL=$((CPU_USER + CPU_NICE + CPU_SYS + CPU_IDLE + CPU_IOWAIT + CPU_IRQ + CPU_SOFTIRQ + CPU_STEAL + CPU_GUEST + CPU_GNICE))
    CPU_IDLE_ALL=$((CPU_IDLE + CPU_IOWAIT))
}

get_cpu_pct() {
    cpu_sample
    t1=$CPU_TOTAL; id1=$CPU_IDLE_ALL
    sleep 1
    cpu_sample
    dt=$((CPU_TOTAL - t1)); di=$((CPU_IDLE_ALL - id1))
    [ "$dt" -le 0 ] && { echo 0; return 0; }
    echo $(( (100 * (dt - di)) / dt ))
}

# --- RAM ---------------------------------------------------
get_ram_pct() {
    total=$(awk '/^MemTotal:/{print $2}' /proc/meminfo)
    avail=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)
    [ -n "$total" ] && [ "$total" -gt 0 ] 2>/dev/null || { echo 0; return 0; }
    [ -n "$avail" ] || avail=0
    echo $(( (total - avail) * 100 / total ))
}

suspend_vps() {
    reason="$1"
    echo -e "${RED}[MONITOR] SUSPENDING VPS — $reason${RESET}"
    log "SUSPEND: $reason"
    # VMs from vm-maker.sh
    pkill -f qemu-system-x86_64 >/dev/null 2>&1 || true
    # Docker containers from docker-installer.sh / docker-bot-installer.sh
    if command -v docker >/dev/null 2>&1; then
        docker stop $(docker ps -q 2>/dev/null) >/dev/null 2>&1 || true
    fi
    # LXC containers from lxc-setup.sh
    if command -v lxc-stop >/dev/null 2>&1; then
        lxc-stop --all >/dev/null 2>&1 || true
    fi
    # PRoot sessions from root-maker.sh
    pkill -f proot >/dev/null 2>&1 || true
    send_alert "VPS SUSPENDED — $reason (stopped QEMU / Docker / LXC / PRoot)"
}

check() {
    CPU_PCT=$(get_cpu_pct)
    RAM_PCT=$(get_ram_pct)
    log "check cpu=${CPU_PCT}% ram=${RAM_PCT}%"
    echo "CPU: ${CPU_PCT}% | RAM: ${RAM_PCT}% (suspends if over ${CPU_THRESHOLD}%)"
    if [ "$CPU_PCT" -gt "$CPU_THRESHOLD" ] || [ "$RAM_PCT" -gt "$RAM_THRESHOLD" ]; then
        suspend_vps "CPU ${CPU_PCT}% / RAM ${RAM_PCT}% over 70%"
    fi
}

loop() {
    echo "${GREEN}[MONITOR] background loop started — every ${CHECK_INTERVAL}s${RESET}"
    log "monitor loop started"
    while true; do
        check
        sleep "$CHECK_INTERVAL"
    done
}

status() {
    load_webhook
    CPU_PCT=$(get_cpu_pct); RAM_PCT=$(get_ram_pct)
    echo "CPU: ${CPU_PCT}% | RAM: ${RAM_PCT}% | webhook: ${WEBHOOK_URL:-<not set>}"
}

case "${1:-}" in
    setup) setup ;;
    check) load_webhook; check ;;
    loop) load_webhook; loop ;;
    status) status ;;
    *) echo "Usage: $0 {setup|check|loop|status}" ;;
esac
