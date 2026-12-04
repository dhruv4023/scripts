# Cloudflare Tunnel Runner

A Bash script that automatically installs `cloudflared` on Ubuntu/Debian if it is missing, then starts a Cloudflare Tunnel.

It supports two modes:

- **With `TUNNEL_TOKEN`:** runs your existing remotely-managed tunnel.
- **Without `TUNNEL_TOKEN`:** starts a temporary Cloudflare Quick Tunnel for the local port you specify.

## Requirements

- Ubuntu or Debian for automatic installation
- Bash
- Internet access for installing `cloudflared` and connecting the tunnel
- `sudo` access if `cloudflared` needs to be installed
- A local HTTP service listening on the selected port

If `cloudflared` is already installed, the script skips installation.

## Usage

### Interactive mode

Run the script in a terminal and it shows the current `.env` values and asks
whether to use them:

- **Yes:** starts with the `.env` values, using defaults for anything missing
  (no token means Quick Tunnel; `LOCAL_PORT` defaults to `8069`).
- **No:** asks for the mode (named tunnel or Quick Tunnel), then the token
  (hidden input) or local port, and offers to save them to `.env` (saved with
  `chmod 600`). Choosing Quick Tunnel never clears a stored token.

Use `--yes` (or run without a terminal) to skip all prompts.

Make the script executable:

```bash
chmod +x run-cloudflared-tunnel.sh
```

### Quick Tunnel — no token

Run your local service on the default port (`8069`), then:

```bash
./run-cloudflared-tunnel.sh
```

Or specify any local port:

```bash
./run-cloudflared-tunnel.sh 9100
```

The script starts:

```bash
cloudflared tunnel --url http://localhost:PORT
```

Cloudflare prints a temporary public URL ending in `trycloudflare.com`. No Cloudflare dashboard login or DNS setup is needed. The URL may change when you restart the tunnel.

### Existing tunnel — with token

If an administrator has provided a tunnel token:

```bash
TUNNEL_TOKEN="YOUR_TUNNEL_TOKEN" ./run-cloudflared-tunnel.sh
```

The script starts:

```bash
cloudflared tunnel run --token "$TUNNEL_TOKEN"
```

The administrator must configure the tunnel's Public Hostname route in Cloudflare to point to the local service on this machine, such as `http://localhost:8069`.

In token mode, the hostname-to-origin mapping is configured in the Cloudflare dashboard. The optional port argument is only used by Quick Tunnel mode.

## Automatic installation

If `cloudflared` is not found, the script:

1. Updates apt package indexes.
2. Installs `curl`, `ca-certificates`, and `gnupg`.
3. Adds Cloudflare's official apt signing key and package repository.
4. Installs `cloudflared`.

It asks for `sudo` permission when run as a normal user. On distributions other than Ubuntu/Debian, install `cloudflared` manually using the [official instructions](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/).

## Security

- Treat a tunnel token like a password. Avoid putting it in shell history or shared scripts.
- Quick Tunnels create a publicly reachable URL. Anyone who has the URL may be able to access the exposed service unless the application itself requires authentication.
- A tunnel exposes the configured origin service; it does not automatically restrict access to selected application paths.
- Only expose services you intend to make reachable from the internet.

## Troubleshooting

**The script cannot install `cloudflared`**

Make sure the machine is Ubuntu/Debian, has internet access, and your user can run `sudo`.

**The public URL does not load**

Check that the local application is running and listening on the selected port:

```bash
curl -v http://localhost:8069
```

**Token mode connects but the hostname does not work**

Ask the Cloudflare administrator to verify that the tunnel's Public Hostname route points to the correct local origin and port, and that the origin protocol (`http` or `https`) matches the local service.
