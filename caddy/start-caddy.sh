#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ENV_FILE="${SCRIPT_DIR}/.env"
CADDYFILE="${SCRIPT_DIR}/Caddyfile"

if [[ -f "$ENV_FILE" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$ENV_FILE"
    set +a
fi

if ! command -v caddy >/dev/null 2>&1; then
    echo "Error: Caddy is not installed or not on PATH." >&2
    exit 1
fi

if [[ -z "${CADDY_HOST:-}" ]]; then
    CADDY_HOST="$(hostname 2>/dev/null || true)"
fi

if [[ -z "$CADDY_HOST" ]]; then
    echo "Error: could not determine the machine hostname. Set CADDY_HOST in ${ENV_FILE}." >&2
    exit 1
fi

if [[ "$CADDY_HOST" != *.local ]]; then
    CADDY_HOST="${CADDY_HOST}.local"
fi

LOCAL_PORT="${LOCAL_PORT:-8069}"
if [[ ! "$LOCAL_PORT" =~ ^[0-9]+$ ]] || (( LOCAL_PORT < 1 || LOCAL_PORT > 65535 )); then
    echo "Error: LOCAL_PORT must be between 1 and 65535." >&2
    exit 1
fi

HTTP_PORT="${HTTP_PORT:-8080}"
if [[ ! "$HTTP_PORT" =~ ^[0-9]+$ ]] || (( HTTP_PORT < 1 || HTTP_PORT > 65535 )); then
    echo "Error: HTTP_PORT must be between 1 and 65535." >&2
    exit 1
fi

HTTPS_PORT="${HTTPS_PORT:-8443}"
if [[ ! "$HTTPS_PORT" =~ ^[0-9]+$ ]] || (( HTTPS_PORT < 1 || HTTPS_PORT > 65535 )); then
    echo "Error: HTTPS_PORT must be between 1 and 65535." >&2
    exit 1
fi

if ! command -v avahi-daemon >/dev/null 2>&1 || ! command -v avahi-publish-address >/dev/null 2>&1; then
    echo "Error: Avahi is required to publish ${CADDY_HOST} on the LAN." >&2
    echo "On Debian/Ubuntu, install it with: sudo apt install avahi-daemon avahi-utils" >&2
    exit 1
fi

if ! avahi-daemon --check >/dev/null 2>&1; then
    echo "Avahi daemon is not running; starting it..."
    if [[ "${EUID}" -eq 0 ]]; then
        SUDO=()
    elif command -v sudo >/dev/null 2>&1; then
        SUDO=(sudo)
    else
        echo "Error: sudo is required to start avahi-daemon." >&2
        exit 1
    fi

    if command -v systemctl >/dev/null 2>&1; then
        "${SUDO[@]}" systemctl start avahi-daemon.service
    elif command -v service >/dev/null 2>&1; then
        "${SUDO[@]}" service avahi-daemon start
    else
        echo "Error: cannot start Avahi automatically; start avahi-daemon manually." >&2
        exit 1
    fi
fi

if ! avahi-daemon --check >/dev/null 2>&1; then
    echo "Error: avahi-daemon did not start successfully." >&2
    exit 1
fi

LAN_IP=""
if command -v ip >/dev/null 2>&1; then
    LAN_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit } }')"
fi
if [[ -z "$LAN_IP" ]]; then
    LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
fi
if [[ -z "$LAN_IP" ]]; then
    echo "Error: could not determine a LAN IPv4 address to publish." >&2
    exit 1
fi

export CADDY_HOST LAN_IP LOCAL_PORT HTTP_PORT HTTPS_PORT
mkdir -p "${SCRIPT_DIR}/.keys"
export XDG_DATA_HOME="${SCRIPT_DIR}/.keys"
export XDG_CONFIG_HOME="${SCRIPT_DIR}/.keys"
AVAHI_LOG="$(mktemp)"
AVAHI_PID=""
CADDY_PID=""

cleanup() {
    if [[ -n "$CADDY_PID" ]]; then
        kill "$CADDY_PID" 2>/dev/null || true
        wait "$CADDY_PID" 2>/dev/null || true
    fi
    if [[ -n "$AVAHI_PID" ]]; then
        kill "$AVAHI_PID" 2>/dev/null || true
        wait "$AVAHI_PID" 2>/dev/null || true
    fi
    rm -f "$AVAHI_LOG"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

avahi-publish-address -R "$CADDY_HOST" "$LAN_IP" >"$AVAHI_LOG" 2>&1 &
AVAHI_PID=$!
sleep 1
if ! kill -0 "$AVAHI_PID" 2>/dev/null; then
    cat "$AVAHI_LOG" >&2
    echo "Error: failed to publish ${CADDY_HOST} with Avahi." >&2
    exit 1
fi

echo "Published ${CADDY_HOST} -> ${LAN_IP} on the LAN using Avahi."
echo "HTTP:  http://${CADDY_HOST}:${HTTP_PORT} and http://${LAN_IP}:${HTTP_PORT}"
echo "HTTPS: https://${CADDY_HOST}:${HTTPS_PORT} and https://${LAN_IP}:${HTTPS_PORT}"
echo "Both proxy to http://127.0.0.1:${LOCAL_PORT}"
echo "Caddy certificate and key storage: ${SCRIPT_DIR}/.keys/caddy"
echo "Caddy will issue a local certificate using its internal CA."
caddy run --config "$CADDYFILE" --adapter caddyfile &
CADDY_PID=$!
wait "$CADDY_PID"
