#!/usr/bin/env bash
# Interactive Cloudflare Tunnel launcher.
# Installs cloudflared when needed, then runs either a named tunnel
# (TUNNEL_TOKEN) or a temporary Quick Tunnel to http://localhost:LOCAL_PORT.
#
# Usage: ./run-cloudflared-tunnel.sh [-y|--yes] [-h|--help] [LOCAL_PORT]
#   -y, --yes    Non-interactive: use values from .env, falling back to defaults.
#   LOCAL_PORT   Override the local port (Quick Tunnel mode only).
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ENV_FILE="${SCRIPT_DIR}/.env"

VARS=(TUNNEL_TOKEN LOCAL_PORT)
declare -A DEFAULTS=([TUNNEL_TOKEN]="" [LOCAL_PORT]=8069)
declare -A ENV_VALS=()   # values found in .env
declare -A FINAL=()      # values that will be used
declare -A SOURCE=()     # where each final value came from

ASSUME_YES=0
PORT_ARG=""
for arg in "$@"; do
    case "$arg" in
        -y|--yes) ASSUME_YES=1 ;;
        -h|--help) sed -n '2,8s/^# \{0,1\}//p' "${BASH_SOURCE[0]}"; exit 0 ;;
        -*) echo "Unknown option: $arg (see --help)" >&2; exit 2 ;;
        *) PORT_ARG=$arg ;;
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
    local title="Cloudflare Tunnel" subtitle="expose a local app to the internet"
    local width=$(( ${#title} + ${#subtitle} + 9 )) line
    printf -v line '%*s' "$width" ''
    line=${line// /─}
    printf '\n  %s╭%s╮%s\n' "$YELLOW" "$line" "$RESET"
    printf '  %s│%s  %s%s%s  %s·  %s%s  %s│%s\n' \
        "$YELLOW" "$RESET" "$BOLD" "$title" "$RESET" "$DIM" "$subtitle" "$RESET" "$YELLOW" "$RESET"
    printf '  %s╰%s╯%s\n\n' "$YELLOW" "$line" "$RESET"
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

valid_port() { [[ $1 =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }

mask() {
    local v=$1
    if [[ -z $v ]]; then
        printf '(none)'
    elif (( ${#v} <= 10 )); then
        printf '••••••••'
    else
        printf '%s…%s' "${v:0:4}" "${v: -4}"
    fi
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
        [[ ${SOURCE[$name]} == unused ]] && continue
        if grep -qE "^[[:space:]]*(export[[:space:]]+)?${name}=" "$tmp"; then
            # Use awk so tokens with special characters are written verbatim.
            awk -v k="$name" -v v="${FINAL[$name]}" '
                $0 ~ "^[[:space:]]*(export[[:space:]]+)?" k "=" { print k "=" v; next } { print }
            ' "$tmp" >"${tmp}.new" && mv -- "${tmp}.new" "$tmp"
        else
            printf '%s=%s\n' "$name" "${FINAL[$name]}" >>"$tmp"
        fi
    done
    cat -- "$tmp" >"$ENV_FILE"
    chmod 600 "$ENV_FILE"
    rm -f -- "$tmp"
}

print_values_table() {
    local name val src color shown
    printf '\n  %s%-14s %-26s %s%s\n' "$DIM" "VARIABLE" "VALUE" "SOURCE" "$RESET"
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
        if [[ $name == TUNNEL_TOKEN ]]; then shown=$(mask "$val"); else shown=$val; fi
        # Pad by character count (printf pads by bytes, which breaks on "…").
        printf '  %s%-14s%s %s%*s %s%s%s\n' "$BOLD" "$name" "$RESET" "$shown" \
            $(( ${#shown} < 26 ? 26 - ${#shown} : 0 )) '' "$color" "$src" "$RESET"
    done
    printf '\n'
}

set_final() { FINAL[$1]=$2 SOURCE[$1]=$3; }

use_env_or_defaults() {
    local name missing=()
    for name in "${VARS[@]}"; do
        if [[ -n ${ENV_VALS[$name]+x} ]]; then
            set_final "$name" "${ENV_VALS[$name]}" ".env"
        else
            set_final "$name" "${DEFAULTS[$name]}" "default"
            missing+=("$name")
        fi
    done
    if (( ${#missing[@]} == 0 )); then
        ok "All variables found in .env."
    else
        warn "Not set in .env, using defaults: ${missing[*]}"
    fi
}

ask_port() {
    local default=$1 value
    while true; do
        read -r -e -i "$default" \
            -p "  $(rl "$CYAN")➜$(rl "$RESET") Local app port $(rl "$DIM")(LOCAL_PORT)$(rl "$RESET"): " value || exit 130
        value=${value//[[:space:]]/}
        [[ -z $value ]] && value=$default
        if valid_port "$value"; then
            if [[ -n ${ENV_VALS[LOCAL_PORT]+x} && $value == "${ENV_VALS[LOCAL_PORT]}" ]]; then
                set_final LOCAL_PORT "$value" ".env"
            elif [[ $value == "${DEFAULTS[LOCAL_PORT]}" ]]; then
                set_final LOCAL_PORT "$value" "default"
            else
                set_final LOCAL_PORT "$value" "entered"
            fi
            return
        fi
        warn "LOCAL_PORT must be a number between 1 and 65535."
    done
}

ask_token() {
    local existing=${ENV_VALS[TUNNEL_TOKEN]:-} value hint=""
    [[ -n $existing ]] && hint=" $(rl "$DIM")[Enter keeps $(mask "$existing")]$(rl "$RESET")"
    while true; do
        read -r -s -p "  $(rl "$CYAN")➜$(rl "$RESET") Tunnel token $(rl "$DIM")(TUNNEL_TOKEN, hidden)$(rl "$RESET")${hint}: " value || exit 130
        printf '\n'
        value=${value//[[:space:]]/}
        if [[ -z $value && -n $existing ]]; then
            set_final TUNNEL_TOKEN "$existing" ".env"
            return
        elif [[ -n $value ]]; then
            set_final TUNNEL_TOKEN "$value" "entered"
            return
        fi
        warn "A token is required for a named tunnel."
    done
}

ask_mode() {
    local default reply
    if [[ -n ${ENV_VALS[TUNNEL_TOKEN]+x} ]]; then default=1; else default=2; fi
    printf '\n  %sTunnel mode%s\n' "$BOLD" "$RESET"
    printf '    %s1)%s Named tunnel  %s(uses TUNNEL_TOKEN; routes set in Cloudflare dashboard)%s\n' "$CYAN" "$RESET" "$DIM" "$RESET"
    printf '    %s2)%s Quick tunnel  %s(temporary *.trycloudflare.com URL, no account)%s\n\n' "$CYAN" "$RESET" "$DIM" "$RESET"
    while true; do
        read -r -p "  $(rl "$CYAN")?$(rl "$RESET") Choose $(rl "$DIM")[${default}]$(rl "$RESET") " reply || exit 130
        reply=${reply:-$default}
        case "$reply" in
            1|2) MODE=$reply; return ;;
            *) warn "Please enter 1 or 2." ;;
        esac
    done
}

install_cloudflared() {
    if command -v cloudflared >/dev/null 2>&1; then
        ok "cloudflared $(cloudflared --version 2>/dev/null | awk '{print $3; exit}') installed"
        return
    fi

    warn "cloudflared is not installed."
    if (( INTERACTIVE )) && ! confirm "Install it now via apt?" y; then
        die "cloudflared is required."
    fi

    if ! command -v apt-get >/dev/null 2>&1; then
        die "Automatic installation supports only Ubuntu/Debian (apt). See https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/"
    fi

    local SUDO=()
    if [[ $EUID -ne 0 ]]; then
        command -v sudo >/dev/null 2>&1 || die "sudo is required to install cloudflared."
        SUDO=(sudo)
    fi

    info "Installing cloudflared…"
    "${SUDO[@]}" apt-get update
    "${SUDO[@]}" apt-get install -y curl ca-certificates gnupg

    "${SUDO[@]}" install -d -m 0755 /usr/share/keyrings
    curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg \
        | "${SUDO[@]}" tee /usr/share/keyrings/cloudflare-main.gpg >/dev/null

    echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
        | "${SUDO[@]}" tee /etc/apt/sources.list.d/cloudflared.list >/dev/null

    "${SUDO[@]}" apt-get update
    "${SUDO[@]}" apt-get install -y cloudflared

    command -v cloudflared >/dev/null 2>&1 || die "cloudflared installation did not complete successfully."
    ok "cloudflared installed successfully."
}

# ── Configuration ────────────────────────────────────────────────────────────
banner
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
    MODE=2
    ask_mode
    printf '\n'
    if [[ $MODE == 1 ]]; then
        ask_token
        # Port is not used by a named tunnel; keep whatever is stored.
        set_final LOCAL_PORT "${ENV_VALS[LOCAL_PORT]:-${DEFAULTS[LOCAL_PORT]}}" \
            "$([[ -n ${ENV_VALS[LOCAL_PORT]+x} ]] && echo .env || echo default)"
    else
        # Quick tunnel ignores the token; don't overwrite a stored one on save.
        set_final TUNNEL_TOKEN "" "unused"
        ask_port "${ENV_VALS[LOCAL_PORT]:-${DEFAULTS[LOCAL_PORT]}}"
    fi
    printf '\n'
    if confirm "Save these values to .env?" n; then
        save_env_file
        ok "Saved to ${ENV_FILE}"
    fi
fi

if [[ -n $PORT_ARG ]]; then
    set_final LOCAL_PORT "$PORT_ARG" "argument"
fi
valid_port "${FINAL[LOCAL_PORT]}" || die "LOCAL_PORT='${FINAL[LOCAL_PORT]}' must be a number between 1 and 65535."
LOCAL_PORT=$((10#${FINAL[LOCAL_PORT]}))
TUNNEL_TOKEN=${FINAL[TUNNEL_TOKEN]}

section "Values in use"
print_values_table

# ── Run ──────────────────────────────────────────────────────────────────────
section "Setup"
install_cloudflared

section "Tunnel"
if [[ -n $TUNNEL_TOKEN ]]; then
    info "Mode: ${BOLD}Named tunnel${RESET} (token $(mask "$TUNNEL_TOKEN"))"
    info "Public hostnames and origins are configured in the Cloudflare dashboard."
    CMD=(cloudflared tunnel run --token "$TUNNEL_TOKEN")
else
    info "Mode: ${BOLD}Quick tunnel${RESET} → http://localhost:${LOCAL_PORT}"
    info "Look for the public ${BOLD}https://…trycloudflare.com${RESET} URL in the output below."
    warn "Anyone with that URL can reach this app."
    CMD=(cloudflared tunnel --url "http://localhost:${LOCAL_PORT}")
fi

if (( INTERACTIVE )) && ! confirm "Start the tunnel now?" y; then
    warn "Aborted."
    exit 0
fi

info "Starting… ${DIM}(Ctrl+C to stop)${RESET}"
printf '\n'
exec "${CMD[@]}"
