# TLS certificates

Forgejo listens on plain HTTP on `127.0.0.1:3000` and the reverse proxy
terminates TLS. Forgejo's built-in HTTPS server is not used: renewals,
certificate chains and security headers are easier to manage in nginx or
Caddy.

Paths below are examples. Keep private keys readable by root only.

## Option 1: a certificate you already have (nginx)

Use this when the server cannot receive inbound traffic from the internet, or
your organization issues certificates from a commercial or internal CA.

### Files you need

- the server (leaf) certificate,
- the intermediate certificate(s) from the CA,
- the private key that was generated together with the certificate request.

A certificate without its matching private key cannot be used. A new key
cannot be derived from the certificate or the request; if the key is lost,
generate a new key and request a new certificate.

### If you received a PKCS#12 bundle (.pfx/.p12)

```sh
# Private key (written unencrypted so nginx can read it at boot)
openssl pkcs12 -in bundle.p12 -nocerts -nodes -out private.key
# Leaf certificate only
openssl pkcs12 -in bundle.p12 -clcerts -nokeys -out leaf.crt
# CA chain
openssl pkcs12 -in bundle.p12 -cacerts -nokeys -out chain.crt
```

Bundles exported by older tools often use legacy ciphers (RC2/3DES). OpenSSL 3
then fails with `unsupported` / `inner_evp_generic_fetch`. Add `-legacy` to each
command above.

If the private key is protected by a passphrase (its PEM header says
`ENCRYPTED PRIVATE KEY`), remove the passphrase so nginx can start without a
prompt:

```sh
openssl pkey -in encrypted.key -out private.key
```

### Check that key and certificate belong together

This comparison works for RSA and EC keys:

```sh
openssl pkey -in private.key -pubout | sha256sum
openssl x509 -in leaf.crt -noout -pubkey | sha256sum
```

The two hashes must be identical. `key values mismatch` from `nginx -t` means
they are not.

### Build the chain and install the files

```sh
cat leaf.crt chain.crt > fullchain.pem      # leaf first, then intermediates
sudo install -d -m 0700 /etc/ssl/forgejo
sudo install -m 0644 fullchain.pem /etc/ssl/forgejo/fullchain.pem
sudo install -m 0600 private.key   /etc/ssl/forgejo/private.key
```

Then let the installer write the HTTPS site:

```sh
sudo ./forgejo-install.sh --config /root/forgejo.env --proxy nginx \
  --domain git.example.com \
  --tls-cert /etc/ssl/forgejo/fullchain.pem --tls-key /etc/ssl/forgejo/private.key
```

The installer only writes `ROOT_URL` into a new `app.ini`. On an existing
installation, set `ROOT_URL = https://git.example.com/` in `[server]` yourself
and restart Forgejo.

### Replacing a certificate before it expires

1. Get the new leaf certificate (and chain, if it changed). If you reuse the
   existing key, check the public-key hashes as shown above.
2. Rebuild `fullchain.pem` and copy it (and the key, if new) over the old
   files with the same names and permissions.
3. Test and reload; no Forgejo restart is needed:

   ```sh
   sudo nginx -t && sudo systemctl reload nginx
   ```

4. Check what clients see:

   ```sh
   openssl s_client -connect git.example.com:443 -servername git.example.com </dev/null 2>/dev/null \
     | openssl x509 -noout -subject -enddate
   ```

### Convert PEM files back to PKCS#12

Some appliances and Windows hosts want a single bundle:

```sh
openssl pkcs12 -export -out git.example.com.p12 \
  -inkey private.key -in leaf.crt -certfile chain.crt
```

## Option 2: Let's Encrypt with certbot (nginx)

The HTTP-01 challenge needs the name to resolve publicly to this server and
inbound TCP port 80 to reach it. After running the installer with
`--proxy nginx` (without `--tls-*`):

```sh
sudo apt-get install certbot python3-certbot-nginx
sudo certbot --nginx -d git.example.com --redirect
```

If inbound port 80 is not possible, use a DNS-01 challenge with a certbot DNS
plugin for your DNS provider, or use Option 1.

## Option 3: Caddy

Caddy obtains and renews certificates automatically when the name is publicly
reachable. To use a certificate you already have, uncomment the `tls` line in
the generated snippet. See [reverse-proxy.md](reverse-proxy.md).
