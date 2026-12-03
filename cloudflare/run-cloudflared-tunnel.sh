#!/usr/bin/env bash
set -Eeuo pipefail

# Install cloudflared when needed, then:
# - use TUNNEL_TOKEN when supplied
# - otherwise start a temporary Cloudflare Quick Tunnel
#
# Reads TUNNEL_TOKEN and LOCAL_PORT from .env beside this script, regardless
# of the caller's working directory.
# Usage:
#   ./run-cloudflared-tunnel.sh [LOCAL_PORT]

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
ENV_FILE="${SCRIPT_DIR}/.env"

if [[ -f "$ENV_FILE" ]]; then
    set -a
    # shellcheck disable=SC1090
    source "$ENV_FILE"
    set +a
fi

echo "========================================================="
if [[ -n "${TUNNEL_TOKEN:-}" ]]; then
    echo "Using TUNNEL_TOKEN from .env ${ENV_FILE}."
else
    echo "No TUNNEL_TOKEN found in .env ${ENV_FILE}. Will start a temporary Cloudflare Quick Tunnel."
fi
echo "========================================================="

DEFAULT_PORT=8069
LOCAL_PORT="${1:-${LOCAL_PORT:-$DEFAULT_PORT}}"

if [[ ! "$LOCAL_PORT" =~ ^[0-9]+$ ]] || (( LOCAL_PORT < 1 || LOCAL_PORT > 65535 )); then
    echo "Error: port must be between 1 and 65535." >&2
    exit 1
fi

install_cloudflared() {
    if command -v cloudflared >/dev/null 2>&1; then
        return
    fi

    echo "cloudflared is not installed. Installing it..."

    if ! command -v apt-get >/dev/null 2>&1; then
        echo "Automatic installation is currently supported only on Ubuntu/Debian (apt)." >&2
        echo "Install cloudflared manually: https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/" >&2
        exit 1
    fi

    local SUDO=()
    if [[ "${EUID}" -ne 0 ]]; then
        if ! command -v sudo >/dev/null 2>&1; then
            echo "Error: sudo is required to install cloudflared." >&2
            exit 1
        fi
        SUDO=(sudo)
    fi

    "${SUDO[@]}" apt-get update
    "${SUDO[@]}" apt-get install -y curl ca-certificates gnupg

    "${SUDO[@]}" install -d -m 0755 /usr/share/keyrings
    curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg \
        | "${SUDO[@]}" tee /usr/share/keyrings/cloudflare-main.gpg >/dev/null

    echo "deb [signed-by=/usr/share/keyrings/cloudflare-main.gpg] https://pkg.cloudflare.com/cloudflared any main" \
        | "${SUDO[@]}" tee /etc/apt/sources.list.d/cloudflared.list >/dev/null

    "${SUDO[@]}" apt-get update
    "${SUDO[@]}" apt-get install -y cloudflared

    if ! command -v cloudflared >/dev/null 2>&1; then
        echo "Error: cloudflared installation did not complete successfully." >&2
        exit 1
    fi

    echo "cloudflared installed successfully."
}

install_cloudflared

if [[ -n "${TUNNEL_TOKEN:-}" ]]; then
    echo "Starting Cloudflare Tunnel with the provided token..."
    exec cloudflared tunnel run --token "$TUNNEL_TOKEN"
else
    echo "No TUNNEL_TOKEN provided. Starting a Cloudflare Quick Tunnel."
    echo "Local service: http://localhost:${LOCAL_PORT}"
    echo "Cloudflare will print a temporary public trycloudflare.com URL."
    echo "Press Ctrl+C to stop the tunnel."
    exec cloudflared tunnel --url "http://localhost:${LOCAL_PORT}"
fi
