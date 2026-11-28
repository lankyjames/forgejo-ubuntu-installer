# Troubleshooting

| Symptom | Likely cause | What to do |
|---|---|---|
| `curl: (35) ... SSL_ERROR_SYSCALL` when downloading | Outbound HTTPS to the release host is blocked or intercepted. | The scripts try each host in `FORGEJO_RELEASE_HOSTS` (the project's main host, then its mirror). Check proxies (`env \| grep -i proxy`), DNS and the system clock. Download on another machine if needed. |
| `HTTP 404` on download | The version does not exist or has no build for this architecture. | Check the version number on the releases page. Only `X.Y.Z` is accepted. |
| `not signed by a trusted fingerprint` | Key rotation, or a tampered download. | See [gpg-verification.md](gpg-verification.md). Do not disable verification to get past it. |
| Blank page after login | A Content-Security-Policy header blocks the UI's scripts. | Remove or relax the CSP in the nginx headers snippet ([reverse-proxy.md](reverse-proxy.md)). |
| "cross-origin request detected ... Origin does not match Host" | The proxy changes `Host`, does not send `X-Forwarded-Proto`, or `ROOT_URL` differs from the URL in the browser. | Use the provided templates, set `ROOT_URL` to the exact external URL (scheme included), restart Forgejo. |
| `key values mismatch` from `nginx -t` | Certificate and private key do not belong together. | Compare public-key hashes ([tls-certificates.md](tls-certificates.md)). |
| Web installer asks about the database | Expected on first start. | Keep the prefilled values: SQLite needs no extra software; PostgreSQL was provisioned by the installer when selected. |
| Upgrade health check fails | New version did not start, often a migration error. | `journalctl -u forgejo -n 200`, then follow the printed rollback steps ([upgrade-and-rollback.md](upgrade-and-rollback.md)). |

Useful commands:

```sh
systemctl status forgejo
journalctl -u forgejo -n 200 --no-pager
sudo -u git forgejo doctor check --config /etc/forgejo/app.ini --work-path /var/lib/forgejo
sudo nginx -t
sudo ufw status verbose
```
