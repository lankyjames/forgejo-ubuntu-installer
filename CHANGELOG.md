# Changelog

All notable changes to this project are documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-11-27

### Added

- `forgejo-install.sh`: idempotent installer with dedicated service account,
  hardened systemd unit, SQLite (default) or PostgreSQL provisioning, initial
  `app.ini`, optional nginx (HTTP or TLS with an existing certificate) or Caddy
  reverse proxy, optional UFW rules, and `--dry-run`.
- `forgejo-upgrade.sh`: pinned or latest-stable upgrades with download and
  verification before downtime, `forgejo dump` backup, old-binary copy,
  health check, downgrade protection, and rollback guidance.
- GPG verification against user-supplied release key fingerprints in a
  temporary keyring, plus SHA-256 checksum checks, with mirror fallback.
- Validation of the PostgreSQL password (no backticks or control
  characters) and collation name.
- Safe `KEY=VALUE` config file parser and example configuration.
- Documentation for signature verification, upgrades and rollback, TLS
  certificates, reverse proxies and troubleshooting.
- Container-based test suite with stubbed system commands, and CI.
