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
    if [[ -n "$CADDY_HOST" && "$CADDY_HOST" != *.local ]]; then
        CADDY_HOST="${CADDY_HOST}.local"
    fi
fi

if [[ -z "$CADDY_HOST" ]]; then
    echo "Error: could not determine the machine hostname. Set CADDY_HOST in ${ENV_FILE}." >&2
    exit 1
fi

LOCAL_PORT="${LOCAL_PORT:-8069}"
if [[ ! "$LOCAL_PORT" =~ ^[0-9]+$ ]] || (( LOCAL_PORT < 1 || LOCAL_PORT > 65535 )); then
    echo "Error: LOCAL_PORT must be between 1 and 65535." >&2
    exit 1
fi

HTTPS_PORT="${HTTPS_PORT:-8443}"
if [[ ! "$HTTPS_PORT" =~ ^[0-9]+$ ]] || (( HTTPS_PORT < 1 || HTTPS_PORT > 65535 )); then
    echo "Error: HTTPS_PORT must be between 1 and 65535." >&2
    exit 1
fi

export CADDY_HOST LOCAL_PORT HTTPS_PORT
mkdir -p "${SCRIPT_DIR}/.keys"
export XDG_DATA_HOME="${SCRIPT_DIR}/.keys"
export XDG_CONFIG_HOME="${SCRIPT_DIR}/.keys"
echo "Starting Caddy for https://${CADDY_HOST}:${HTTPS_PORT} -> http://127.0.0.1:${LOCAL_PORT}"
echo "Caddy certificate and key storage: ${SCRIPT_DIR}/keys/caddy"
echo "Caddy will issue a local certificate using its internal CA."
exec caddy run --config "$CADDYFILE" --adapter caddyfile
