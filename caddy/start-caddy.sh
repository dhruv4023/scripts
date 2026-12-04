#!/usr/bin/env bash
# Interactive launcher for the local Caddy HTTP/HTTPS proxy.
#
# Usage: ./start-caddy.sh [-y|--yes] [-h|--help]
#   -y, --yes   Ask nothing: use .env values (defaults for anything missing),
#               install missing packages and start immediately.
#
# If ufw is active, the HTTP/HTTPS ports and mDNS (5353/udp) are opened while
# Caddy runs and closed again on exit (including Ctrl+C).
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ENV_FILE="${SCRIPT_DIR}/.env"
CADDYFILE="${SCRIPT_DIR}/Caddyfile"

VARS=(CADDY_HOST LOCAL_PORT HTTP_PORT HTTPS_PORT)
declare -A DEFAULTS=(
    [CADDY_HOST]="$(hostname 2>/dev/null || true)"
    [LOCAL_PORT]=8069
    [HTTP_PORT]=80
    [HTTPS_PORT]=443
)
declare -A LABELS=(
    [CADDY_HOST]="Hostname to publish (.local is added)"
    [LOCAL_PORT]="Local web app port"
    [HTTP_PORT]="HTTP port"
    [HTTPS_PORT]="HTTPS port"
)
declare -A ENV_VALS=()   # values found in .env
declare -A FINAL=()      # values that will be used
declare -A SOURCE=()     # where each final value came from

ASSUME_YES=0
for arg in "$@"; do
    case "$arg" in
        -y|--yes) ASSUME_YES=1 ;;
        -h|--help) sed -n '2,6s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; exit 0 ;;
        *) echo "Unknown option: $arg (see --help)" >&2; exit 2 ;;
    esac
done

INTERACTIVE=0
if [[ -t 0 && -t 1 && $ASSUME_YES -eq 0 ]]; then
    INTERACTIVE=1
fi

# ── Styling ──────────────────────────────────────────────────────────────────
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    BOLD=$'\e[1m' DIM=$'\e[2m' RESET=$'\e[0m'
    RED=$'\e[31m' GREEN=$'\e[32m' YELLOW=$'\e[33m' BLUE=$'\e[34m' MAGENTA=$'\e[35m' CYAN=$'\e[36m'
else
    BOLD="" DIM="" RESET="" RED="" GREEN="" YELLOW="" BLUE="" MAGENTA="" CYAN=""
fi

banner() {
    local title="Caddy LAN Proxy" subtitle="HTTP + HTTPS over mDNS"
    local width=$(( ${#title} + ${#subtitle} + 9 )) line
    printf -v line '%*s' "$width" ''
    line=${line// /─}
    printf '\n  %s╭%s╮%s\n' "$CYAN" "$line" "$RESET"
    printf '  %s│%s  %s%s%s  %s·  %s%s  %s│%s\n' \
        "$CYAN" "$RESET" "$BOLD" "$title" "$RESET" "$DIM" "$subtitle" "$RESET" "$CYAN" "$RESET"
    printf '  %s╰%s╯%s\n\n' "$CYAN" "$line" "$RESET"
}
section() { printf '\n  %s%s▸ %s%s\n' "$BOLD" "$MAGENTA" "$1" "$RESET"; }
info()    { printf '  %s•%s %s\n' "$BLUE" "$RESET" "$*"; }
ok()      { printf '  %s✔%s %s\n' "$GREEN" "$RESET" "$*"; }
warn()    { printf '  %s!%s %s\n' "$YELLOW" "$RESET" "$*"; }
die()     { printf '  %s✖ %s%s\n' "$RED" "$*" "$RESET" >&2; exit 1; }

# Wrap escape codes so readline measures the prompt width correctly.
rl() { printf '\001%s\002' "$1"; }

# Yes/no prompt. $1 = question, $2 = default (y|n).
confirm() {
    local question=$1 default=${2:-y} hint reply
    [[ $default == y ]] && hint="Y/n" || hint="y/N"
    if (( INTERACTIVE == 0 )); then
        # --yes / no terminal: take the default answer without asking.
        [[ $default == y ]]
        return
    fi
    while true; do
        read -r -p "  $(rl "$CYAN")?$(rl "$RESET") ${question} $(rl "$DIM")[${hint}]$(rl "$RESET") " reply || exit 130
        reply=${reply:-$default}
        case "${reply,,}" in
            y|yes) return 0 ;;
            n|no)  return 1 ;;
            *) warn "Please answer y or n." ;;
        esac
    done
}

# ── Validation ───────────────────────────────────────────────────────────────
valid_port() { [[ $1 =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }
valid_host() { [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*$ ]]; }
validate() {
    case "$1" in
        CADDY_HOST) valid_host "$2" ;;
        *) valid_port "$2" ;;
    esac
}
error_for() {
    case "$1" in
        CADDY_HOST) echo "must be a hostname like 'pos' or 'pos.local'" ;;
        *) echo "must be a number between 1 and 65535" ;;
    esac
}

# Prompt for one variable with an editable, prefilled default.
ask_var() {
    local name=$1 default=$2 value
    while true; do
        read -r -e -i "$default" \
            -p "  $(rl "$CYAN")➜$(rl "$RESET") ${LABELS[$name]} $(rl "$DIM")(${name})$(rl "$RESET"): " \
            value || exit 130
        value="${value#"${value%%[![:space:]]*}"}"
        value="${value%"${value##*[![:space:]]}"}"
        [[ -z $value ]] && value=$default
        if validate "$name" "$value"; then
            FINAL[$name]=$value
            if [[ -n ${ENV_VALS[$name]+x} && $value == "${ENV_VALS[$name]}" ]]; then
                SOURCE[$name]=".env"
            elif [[ $value == "${DEFAULTS[$name]}" ]]; then
                SOURCE[$name]="default"
            else
                SOURCE[$name]="entered"
            fi
            return
        fi
        warn "${name} $(error_for "$name")."
    done
}

# ── .env handling ────────────────────────────────────────────────────────────
load_env_file() {
    [[ -f $ENV_FILE ]] || return 0
    local line key val
    # Source in a clean subshell so only values defined in the file are reported.
    while IFS= read -r -d '' line; do
        key=${line%%=*}
        val=${line#*=}
        if [[ -n $val ]]; then ENV_VALS[$key]=$val; fi
    done < <(
        unset "${VARS[@]}"
        set +u -a
        # shellcheck disable=SC1090
        source "$ENV_FILE" >/dev/null
        for v in "${VARS[@]}"; do
            if [[ -n ${!v+x} ]]; then printf '%s=%s\0' "$v" "${!v}"; fi
        done
    )
}

save_env_file() {
    local tmp name
    tmp="$(mktemp)"
    [[ -f $ENV_FILE ]] && cp -- "$ENV_FILE" "$tmp"
    for name in "${VARS[@]}"; do
        if grep -qE "^[[:space:]]*(export[[:space:]]+)?${name}=" "$tmp"; then
            sed -i -E "s|^[[:space:]]*(export[[:space:]]+)?${name}=.*|${name}=${FINAL[$name]}|" "$tmp"
        else
            printf '%s=%s\n' "$name" "${FINAL[$name]}" >>"$tmp"
        fi
    done
    cat -- "$tmp" >"$ENV_FILE"
    rm -f -- "$tmp"
}

print_values_table() {
    local name val src color
    printf '\n  %s%-12s %-28s %s%s\n' "$DIM" "VARIABLE" "VALUE" "SOURCE" "$RESET"
    printf '  %s%s%s\n' "$DIM" "──────────────────────────────────────────────────" "$RESET"
    for name in "${VARS[@]}"; do
        if [[ -n ${FINAL[$name]+x} ]]; then
            val=${FINAL[$name]} src=${SOURCE[$name]}
        elif [[ -n ${ENV_VALS[$name]+x} ]]; then
            val=${ENV_VALS[$name]} src=".env"
        else
            val=${DEFAULTS[$name]} src="default"
        fi
        case "$src" in
            .env)    color=$GREEN ;;
            default) color=$YELLOW ;;
            *)       color=$CYAN ;;
        esac
        printf '  %s%-12s%s %-28s %s%s%s\n' "$BOLD" "$name" "$RESET" "$val" "$color" "$src" "$RESET"
    done
    printf '\n'
}

use_env_or_defaults() {
    local name missing=()
    for name in "${VARS[@]}"; do
        if [[ -n ${ENV_VALS[$name]+x} ]]; then
            FINAL[$name]=${ENV_VALS[$name]} SOURCE[$name]=".env"
        else
            FINAL[$name]=${DEFAULTS[$name]} SOURCE[$name]="default"
            missing+=("$name")
        fi
    done
    if (( ${#missing[@]} == 0 )); then
        ok "All variables found in .env."
    else
        warn "Not set in .env, using defaults: ${missing[*]}"
    fi
}

# ── Privileges & packages ────────────────────────────────────────────────────
if [[ $EUID -eq 0 ]]; then
    SUDO=()
elif command -v sudo >/dev/null 2>&1; then
    SUDO=(sudo)
else
    die "sudo is required to run Caddy and configure the firewall."
fi

# find_cmd NAME: print the path of NAME, also looking in sbin dirs that are
# often missing from a normal user's PATH.
find_cmd() {
    command -v "$1" 2>/dev/null && return
    local d
    for d in /usr/local/sbin /usr/sbin /sbin; do
        [[ -x $d/$1 ]] && { printf '%s\n' "$d/$1"; return; }
    done
    return 1
}

# ensure_pkg "Label" "command..." -- packages...
ensure_pkg() {
    local label=$1 cmds=() pkgs=() absent=0 c
    shift
    while [[ $# -gt 0 && $1 != -- ]]; do cmds+=("$1"); shift; done
    shift
    pkgs=("$@")
    for c in "${cmds[@]}"; do
        find_cmd "$c" >/dev/null || absent=1
    done
    if (( absent == 0 )); then
        ok "${label} installed"
        return
    fi

    warn "${label} is not installed ${DIM}(package: ${pkgs[*]})${RESET}"
    confirm "Install ${pkgs[*]} now?" y || die "${label} is required. Install it with: sudo apt install ${pkgs[*]}"
    command -v apt-get >/dev/null 2>&1 || die "Automatic installation supports only Debian/Ubuntu (apt). Install ${pkgs[*]} manually."

    info "Installing ${pkgs[*]}…"
    "${SUDO[@]}" apt-get update -qq
    "${SUDO[@]}" apt-get install -y "${pkgs[@]}" || die "Failed to install ${pkgs[*]}."
    for c in "${cmds[@]}"; do
        find_cmd "$c" >/dev/null || die "${c} is still missing after installing ${pkgs[*]}."
    done
    ok "${label} installed"
}

# ── Firewall (ufw) ───────────────────────────────────────────────────────────
UFW=""
UFW_ADDED=()   # only rules this script created; pre-existing ones are left alone

firewall_open() {
    UFW="$(find_cmd ufw || true)"
    if [[ -z $UFW ]]; then
        info "ufw not installed; skipping firewall configuration"
        return
    fi
    if ! "${SUDO[@]}" "$UFW" status 2>/dev/null | grep -q '^Status: active'; then
        info "ufw is inactive; no firewall rules needed"
        return
    fi

    local rule out
    for rule in "${HTTP_PORT}/tcp" "${HTTPS_PORT}/tcp" "5353/udp"; do
        out="$("${SUDO[@]}" "$UFW" allow "$rule" comment "caddy-lan-proxy" 2>&1)" \
            || die "ufw failed to allow ${rule}: ${out}"
        if grep -q 'Rule added' <<<"$out"; then
            UFW_ADDED+=("$rule")
            ok "ufw: opened ${BOLD}${rule}${RESET}"
        else
            info "ufw: ${rule} already allowed ${DIM}(left unchanged)${RESET}"
        fi
    done
}

firewall_close() {
    local rule
    for rule in "${UFW_ADDED[@]}"; do
        if "${SUDO[@]}" "$UFW" delete allow "$rule" >/dev/null 2>&1; then
            ok "ufw: closed ${rule}"
        else
            warn "ufw: could not remove ${rule}; remove it with: sudo ufw delete allow ${rule}"
        fi
    done
    UFW_ADDED=()
}

# ── Configuration ────────────────────────────────────────────────────────────
banner

section "Requirements"
if (( ${#SUDO[@]} )); then
    # Ask for the sudo password once, up front.
    "${SUDO[@]}" -v || die "sudo authentication failed."
fi
CADDY_WAS_INSTALLED=1
find_cmd caddy >/dev/null || CADDY_WAS_INSTALLED=0
ensure_pkg "Caddy" caddy -- caddy
if (( CADDY_WAS_INSTALLED == 0 )) && command -v systemctl >/dev/null 2>&1; then
    # The apt package enables a system-wide Caddy on :80; this launcher runs
    # its own instance, so stop the service to avoid port conflicts.
    "${SUDO[@]}" systemctl disable --now caddy.service >/dev/null 2>&1 || true
    info "Disabled the packaged caddy.service (this script runs its own Caddy)"
fi
ensure_pkg "Avahi (mDNS)" avahi-daemon avahi-publish-address -- avahi-daemon avahi-utils

load_env_file

section "Configuration"
if [[ -f $ENV_FILE ]]; then
    info "Found ${DIM}${ENV_FILE}${RESET}"
    print_values_table
else
    info "No .env file found; defaults will be offered."
fi

if (( INTERACTIVE == 0 )); then
    info "Non-interactive mode: using .env values with defaults as fallback."
    use_env_or_defaults
elif [[ -f $ENV_FILE ]] && confirm "Use the values from .env?" y; then
    use_env_or_defaults
else
    printf '\n'
    info "Enter a value or press ${BOLD}Enter${RESET} to keep the suggested one."
    printf '\n'
    for name in "${VARS[@]}"; do
        if [[ -n ${ENV_VALS[$name]+x} ]]; then
            ask_var "$name" "${ENV_VALS[$name]}"
        else
            ask_var "$name" "${DEFAULTS[$name]}"
        fi
    done
    printf '\n'
    if confirm "Save these values to .env?" n; then
        save_env_file
        ok "Saved to ${ENV_FILE}"
    fi
fi

# Final validation (also covers values coming straight from .env).
for name in "${VARS[@]}"; do
    [[ -n ${FINAL[$name]} ]] || die "${name} is empty. Set it in ${ENV_FILE}."
    validate "$name" "${FINAL[$name]}" || die "${name}='${FINAL[$name]}' $(error_for "$name")."
done

CADDY_HOST=${FINAL[CADDY_HOST]}
[[ $CADDY_HOST == *.local ]] || CADDY_HOST="${CADDY_HOST}.local"
LOCAL_PORT=$((10#${FINAL[LOCAL_PORT]}))
HTTP_PORT=$((10#${FINAL[HTTP_PORT]}))
HTTPS_PORT=$((10#${FINAL[HTTPS_PORT]}))
FINAL[CADDY_HOST]=$CADDY_HOST

section "Values in use"
print_values_table

# ── Avahi / mDNS ─────────────────────────────────────────────────────────────
section "Network"
AVAHI_DAEMON="$(find_cmd avahi-daemon)"
if ! "$AVAHI_DAEMON" --check >/dev/null 2>&1; then
    info "Avahi daemon is not running; starting it…"
    if command -v systemctl >/dev/null 2>&1; then
        "${SUDO[@]}" systemctl start avahi-daemon.service
    elif command -v service >/dev/null 2>&1; then
        "${SUDO[@]}" service avahi-daemon start
    else
        die "Cannot start Avahi automatically; start avahi-daemon manually."
    fi
fi
"$AVAHI_DAEMON" --check >/dev/null 2>&1 || die "avahi-daemon did not start successfully."
ok "Avahi daemon running"

LAN_IP=""
if command -v ip >/dev/null 2>&1; then
    LAN_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit } }')"
fi
[[ -n $LAN_IP ]] || LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
[[ -n $LAN_IP ]] || die "Could not determine a LAN IPv4 address to publish."
ok "LAN address ${BOLD}${LAN_IP}${RESET}"

export CADDY_HOST LAN_IP LOCAL_PORT HTTP_PORT HTTPS_PORT
mkdir -p "${SCRIPT_DIR}/.keys"
export XDG_DATA_HOME="${SCRIPT_DIR}/.keys"
export XDG_CONFIG_HOME="${SCRIPT_DIR}/.keys"
AVAHI_LOG="$(mktemp)"
AVAHI_PID=""
CADDY_PID=""
SUDO_KEEPALIVE_PID=""

cleanup() {
    # Ignore further Ctrl+C so cleanup always finishes.
    trap '' INT TERM HUP
    if [[ -n $CADDY_PID ]] && kill -0 "$CADDY_PID" 2>/dev/null; then
        # Caddy runs under sudo (root), so signal it with sudo too.
        "${SUDO[@]}" kill -TERM "$CADDY_PID" 2>/dev/null || true
        wait "$CADDY_PID" 2>/dev/null || true
    fi
    if [[ -n $AVAHI_PID ]]; then
        kill "$AVAHI_PID" 2>/dev/null || true
        wait "$AVAHI_PID" 2>/dev/null || true
    fi
    if (( ${#UFW_ADDED[@]} )); then
        section "Cleanup"
        firewall_close
    fi
    if [[ -n $SUDO_KEEPALIVE_PID ]]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    fi
    rm -f "$AVAHI_LOG"
}
trap cleanup EXIT
trap 'printf "\n"; warn "Stopping…"; exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# Keep the sudo timestamp fresh so cleanup can remove firewall rules even
# after Caddy has been running for a long time.
if (( ${#SUDO[@]} )); then
    while kill -0 "$$" 2>/dev/null; do
        sudo -n -v 2>/dev/null || true
        sleep 60
    done &
    SUDO_KEEPALIVE_PID=$!
fi

avahi-publish-address -R "$CADDY_HOST" "$LAN_IP" >"$AVAHI_LOG" 2>&1 &
AVAHI_PID=$!
sleep 1
if ! kill -0 "$AVAHI_PID" 2>/dev/null; then
    sed 's/^/    /' "$AVAHI_LOG" >&2
    die "Failed to publish ${CADDY_HOST} with Avahi."
fi
ok "Published ${BOLD}${CADDY_HOST}${RESET} → ${LAN_IP} via mDNS"

section "Firewall"
firewall_open

# ── Summary ──────────────────────────────────────────────────────────────────
section "Endpoints"
printf '  %sHTTP %s  http://%s:%s   %shttp://%s:%s%s\n'  "$BOLD" "$RESET" "$CADDY_HOST" "$HTTP_PORT" "$DIM" "$LAN_IP" "$HTTP_PORT" "$RESET"
printf '  %sHTTPS%s  https://%s:%s  %shttps://%s:%s%s\n' "$BOLD" "$RESET" "$CADDY_HOST" "$HTTPS_PORT" "$DIM" "$LAN_IP" "$HTTPS_PORT" "$RESET"
printf '  %sProxy%s  → http://127.0.0.1:%s\n' "$BOLD" "$RESET" "$LOCAL_PORT"
printf '  %sKeys %s  %s%s/.keys/caddy%s\n' "$BOLD" "$RESET" "$DIM" "$SCRIPT_DIR" "$RESET"
info "HTTPS uses Caddy's internal CA; clients must trust its root certificate."

if (( INTERACTIVE )) && ! confirm "Start Caddy now?" y; then
    warn "Aborted."
    exit 0
fi

section "Caddy"
info "Starting Caddy… ${DIM}(Ctrl+C to stop)${RESET}"
printf '\n'
# Pass the variables explicitly: sudo resets the environment by default,
# and the Caddyfile reads them via {$VAR} placeholders.
"${SUDO[@]}" env \
    CADDY_HOST="$CADDY_HOST" LAN_IP="$LAN_IP" LOCAL_PORT="$LOCAL_PORT" \
    HTTP_PORT="$HTTP_PORT" HTTPS_PORT="$HTTPS_PORT" \
    XDG_DATA_HOME="$XDG_DATA_HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" \
    caddy run --config "$CADDYFILE" --adapter caddyfile &
CADDY_PID=$!
wait "$CADDY_PID" || true
