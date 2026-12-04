# Local Caddy HTTP/HTTPS proxy

Run the web app on its local port, then start Caddy from any working directory:

```sh
cp .env.example .env
# Edit LOCAL_PORT and optionally CADDY_HOST in .env
./start-caddy.sh        # interactive
./start-caddy.sh --yes  # ask nothing: .env values, defaults as fallback
```

With `--yes` the launcher never prompts: it uses `.env` (defaults for anything
missing), installs missing packages and starts straight away.

If Caddy or Avahi is missing, the launcher asks before installing it with apt
(`caddy`, `avahi-daemon avahi-utils`). After a fresh Caddy install it disables
the packaged `caddy.service` so it doesn't compete for ports.

If `ufw` is active, the launcher opens `HTTP_PORT/tcp`, `HTTPS_PORT/tcp` and
`5353/udp` (mDNS) while Caddy runs and removes them on exit, including Ctrl+C.
Rules that already existed before the launcher started are left untouched.

When run in a terminal, the launcher shows the current `.env` values and asks
whether to use them. Answering **yes** starts with the `.env` values, using
defaults for anything missing. Answering **no** prompts for each variable,
prefilled with the `.env` value or default, and offers to save the result
back to `.env`. Without a terminal (or with `--yes`) it never prompts.

The launcher reads `.env` beside itself, defaults `CADDY_HOST` to the machine
hostname with a `.local` suffix, and adds `.local` to configured hostnames when
missing. `LOCAL_PORT` defaults to `8069`, `HTTP_PORT` to `8080`, and
`HTTPS_PORT` to `8443`, then starts the tracked `Caddyfile`.
Caddy stores its local CA, certificates, and keys under `.keys/caddy/` beside
the launcher. Caddy uses its internal CA to create a locally trusted
certificate for the configured host. Clients must trust Caddy's local root
certificate to avoid a browser certificate warning. The web app should be
reachable at `http://127.0.0.1:${LOCAL_PORT}` on the same machine.

The launcher also starts Avahi if it is installed but not running, then
publishes `CADDY_HOST` to the machine's LAN IPv4 address for as long as the
launcher is running. On Debian/Ubuntu, install Avahi with
`sudo apt install avahi-daemon avahi-utils` if needed. Other devices need to
support mDNS and be on a network that allows multicast DNS traffic.

Both HTTP and HTTPS are available on high ports by default: HTTP on `8080`
and HTTPS on `8443`. Each works with the advertised hostname or current LAN
IPv4 address. HTTP is unencrypted. HTTPS uses Caddy's local CA, which each
client must trust to avoid a certificate warning.
