# Local Caddy HTTPS proxy

Run the web app on its local port, then start Caddy from any working directory:

```sh
cp .env.example .env
# Edit LOCAL_PORT and optionally CADDY_HOST in .env
./start-caddy.sh
```

The launcher reads `.env` beside itself, defaults `CADDY_HOST` to the machine
hostname with a `.local` suffix, and adds `.local` to configured hostnames when
missing. `LOCAL_PORT` defaults to `8069` and `HTTPS_PORT` to
`8443`, then starts the
tracked `Caddyfile`. Open `https://<hostname>:8443` (or the configured HTTPS port).
Caddy stores its local CA, certificates, and keys under `.keys/caddy/` beside
the launcher. Caddy uses its internal CA to create a locally trusted
certificate for the configured host. Clients must trust Caddy's local root
certificate to avoid a browser certificate warning. The web app should be
reachable at `http://127.0.0.1:${LOCAL_PORT}` on the same machine.
