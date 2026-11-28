# Reverse proxy

Running Forgejo behind a reverse proxy gives you ports 80/443 without running
Forgejo as root, TLS termination, and security headers. With `--proxy nginx`
or `--proxy caddy`, the installer writes `HTTP_ADDR = 127.0.0.1` into a new
`app.ini`, so Forgejo is reachable only through the proxy.

## nginx (`--proxy nginx`)

The installer:

- installs the `nginx` package if needed;
- writes `/etc/nginx/snippets/forgejo-security-headers.conf`
  (from `templates/nginx/forgejo-security-headers.conf`);
- writes `/etc/nginx/sites-available/forgejo.conf` from
  `templates/nginx/forgejo-http.conf.in`, or from `forgejo-https.conf.in` when
  `--tls-cert` and `--tls-key` are given, and links it into `sites-enabled`;
- runs `nginx -t` and reloads nginx, only when a file changed.

The distribution's `default` site is left alone. Remove
`/etc/nginx/sites-enabled/default` yourself if you do not need it.

The site files are overwritten on every run with the same settings. For local
changes, copy the template, edit the copy, and stop passing `--proxy nginx`, or
add your own snippet in `/etc/nginx/conf.d/`.

Settings worth knowing:

- `client_max_body_size 512M` allows large pushes over HTTP and big release
  attachments. Raise it if you upload larger files.
- `Host $host` and `X-Forwarded-Proto` must reach Forgejo unchanged. If they do
  not, or `ROOT_URL` does not match the URL in the browser, Forgejo rejects
  form posts with "cross-origin request detected".
- WebSocket upgrade headers are forwarded for features that use them.

### Content-Security-Policy

No CSP header is sent by default. A strict policy such as
`default-src 'self'` blocks scripts the Forgejo UI needs and you get a blank
page. A commented, single-line baseline is in the headers snippet. Enable it,
test every part of the UI you use, then tighten it.

### HSTS

The HTTPS template contains a commented `Strict-Transport-Security` header.
Enable it only after HTTPS has worked reliably for this name; browsers
remember it for the whole `max-age`.

## Caddy (`--proxy caddy`)

Caddy is not installed by the script. It writes a site block to
`/etc/caddy/forgejo.caddy` (override with `CADDY_SNIPPET`) from
`templates/caddy/forgejo.caddy.in`. Include it from your main Caddyfile and
reload:

```caddyfile
import /etc/caddy/forgejo.caddy
```

```sh
sudo systemctl reload caddy
```

If Forgejo runs in a container on the same Docker network as Caddy, the same
pattern applies with the container name as upstream, for example
`reverse_proxy forgejo:3000`.

## Without a proxy (`--proxy none`)

Forgejo listens on `0.0.0.0:3000`. This is fine for a lab; for anything else
put a proxy in front, or at least restrict access with a firewall.
