# forgejo-ubuntu-installer

Install and upgrade [Forgejo](https://forgejo.org/) on Ubuntu from the
official release binary, with GPG signature verification, a dedicated service
account, a hardened systemd unit, SQLite or PostgreSQL, and an optional nginx
or Caddy reverse proxy. Both scripts support `--dry-run` and are safe to
re-run.

## Overview

| | |
|---|---|
| `forgejo-install.sh` | Installs packages, creates the service account and directories, downloads and verifies the pinned release, provisions PostgreSQL (optional), writes an initial `app.ini`, installs the systemd unit, and configures nginx, Caddy and UFW (optional). |
| `forgejo-upgrade.sh` | Downloads and verifies a new release while the old one keeps running, stops the service, takes a `forgejo dump` backup, keeps the old binary, swaps the binary, starts the service, runs a health check, and prints rollback steps on failure. |

## Why

The binary installation of Forgejo is a dozen manual steps: user, directories,
permissions, binary, signature check, systemd unit, database, reverse proxy,
firewall. Upgrades add a backup, a binary swap and a rollback plan. Doing this
by hand is slow and easy to get subtly wrong, for example by skipping the
signature check when the release key has rotated, or by upgrading without a
restorable backup.

## Audience

Self-hosters and administrators who want a single-server Forgejo on Ubuntu
without containers, and who want to read and understand every step the script
takes.

## Contents

| Path | Purpose | Testing status |
|---|---|---|
| `forgejo-install.sh` | Idempotent installer | **Tested**: 25 tests (arguments, dry-run, helpers, full stubbed install and re-run as root in a container) |
| `forgejo-upgrade.sh` | Upgrade with dump backup and rollback guidance | **Tested**: 17 tests (arguments, version decisions, dry-run, stubbed upgrades including failure paths) |
| `lib/forgejo-common.sh` | Shared functions: config parsing, downloads, checksum and signature checks, templating | **Tested**: 33 tests (one real-`gpg` test runs only where `gpg` is installed, such as CI) |
| `templates/forgejo.service.in` | systemd unit | **Statically validated**: rendered and checked by tests; not loaded by systemd in tests |
| `templates/app.ini.in` | Initial Forgejo configuration | **Statically validated**: rendered and checked by tests |
| `templates/nginx/`, `templates/caddy/` | Reverse proxy site and header templates | **Statically validated**: rendered and checked by tests; `nginx -t` / `caddy validate` not run in tests |
| `config/forgejo.env.example` | Example settings file | n/a |
| `docs/` | Signature verification, upgrades and rollback, TLS certificates, reverse proxy, troubleshooting | n/a |

"Tested" means the logic runs in a disposable Ubuntu 24.04 container without
network access, with `apt-get`, `systemctl`, `curl`, `gpg`, `nginx` and `ufw`
replaced by stubs and a fake Forgejo binary. Nothing here has been verified by
these tests against a real Forgejo release or a real systemd.

## Requirements

- Ubuntu 22.04 or 24.04 (other Debian-based systems may work; the script warns)
- amd64 or arm64
- root (`sudo`), except for `--dry-run`
- Outbound HTTPS to the Forgejo release hosts (or a mirror you configure)
- The Forgejo release signing key fingerprint, checked by you (see below)

Packages installed as needed: `git`, `git-lfs`, `curl`, `ca-certificates`,
`gnupg`, and optionally `postgresql`, `nginx`, `ufw`.

## Installation

```sh
git clone <this repository> forgejo-ubuntu-installer
cd forgejo-ubuntu-installer
sudo install -m 0600 config/forgejo.env.example /root/forgejo.env
sudoedit /root/forgejo.env
```

Keep the repository together: the scripts load `lib/` and `templates/` from
their own directory.

## Configuration

Settings come from, in increasing priority: built-in defaults, environment
variables, the `--config` file, command-line flags. The config file is parsed
as plain `KEY=VALUE` lines; it is never executed by the shell and unknown keys
are rejected. All keys are documented in
[`config/forgejo.env.example`](config/forgejo.env.example).

### Release signing key: check it yourself

`FORGEJO_GPG_FINGERPRINTS` has no default. Copy the release signing key
fingerprint from the Forgejo project's official download/installation page,
confirm it through a second channel, and set it in your config file. The
project rotates the key from time to time, so check again when verification
starts failing, and never trust a fingerprint only because a download was
signed with it. Details: [docs/gpg-verification.md](docs/gpg-verification.md).

## Usage

Always start with a dry run:

```sh
sudo ./forgejo-install.sh --config /root/forgejo.env --dry-run
```

SQLite, no proxy (Forgejo on port 3000):

```sh
sudo ./forgejo-install.sh --config /root/forgejo.env --version 14.0.1
```

PostgreSQL on the same host, nginx with an existing certificate, UFW:

```sh
sudo ./forgejo-install.sh --config /root/forgejo.env \
  --version 14.0.1 --domain git.example.com --db postgres \
  --proxy nginx --tls-cert /etc/ssl/forgejo/fullchain.pem \
  --tls-key /etc/ssl/forgejo/private.key --ufw
```

Then open the URL printed at the end and finish the Forgejo web installer.
Afterwards tighten the config permissions as printed
(`chmod 750 /etc/forgejo && chmod 640 /etc/forgejo/app.ini`).

Upgrade to a pinned version (recommended) or the newest stable release:

```sh
sudo ./forgejo-upgrade.sh --config /root/forgejo.env --version 14.0.2 --dry-run
sudo ./forgejo-upgrade.sh --config /root/forgejo.env --version 14.0.2
sudo ./forgejo-upgrade.sh --config /root/forgejo.env --latest
```

Run `./forgejo-install.sh --help` and `./forgejo-upgrade.sh --help` for all
options.

## Examples

Example `--dry-run` output (shortened):

```text
[forgejo-install] Dry run: no changes will be made.
[forgejo-install] Installing Forgejo 14.0.1 (database: sqlite3, proxy: nginx)
[forgejo-install] Installing packages: git git-lfs curl ca-certificates gnupg nginx
[dry-run] apt-get update
[dry-run] env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git git-lfs curl ca-certificates gnupg nginx
[dry-run] groupadd --system git
[dry-run] useradd --system --gid git --shell /bin/bash --comment Forgejo --home-dir /home/git --create-home git
[dry-run] mkdir -p /var/lib/forgejo
[dry-run] would download /forgejo/forgejo/releases/download/v14.0.1/forgejo-14.0.1-linux-amd64 and verify it
[dry-run] would install it to /usr/local/bin/forgejo
[dry-run] would create /etc/forgejo/app.ini (mode 0660, owner root:git)
[dry-run] would create /etc/systemd/system/forgejo.service (mode 0644, owner root:root)
[dry-run] systemctl enable --now forgejo.service
[dry-run] nginx -t
```

## Safety

- **Runs as root** and changes system state: packages, a system user,
  `/etc/forgejo`, `/var/lib/forgejo`, `/etc/systemd/system`, nginx sites and,
  with `--ufw`, the firewall. Read the scripts and use `--dry-run` first.
- **Signature verification is mandatory** unless `--insecure-skip-verify` is
  given (testing only). Verification uses a temporary keyring and accepts only
  the fingerprints you configure.
- **Idempotent**: existing users, directories, `app.ini`, database roles and
  unchanged files are left alone. The installer never changes an installed
  Forgejo version, not even with `--force` (which only reinstalls the same
  version); version changes go through the upgrade script and its backup.
- **Upgrades** download and verify before stopping anything, take a
  `forgejo dump` before replacing the binary, restart the old version if the
  dump fails, print rollback steps if the new version fails to start or
  becomes unhealthy, warn on major version changes, and refuse downgrades
  without `--force`. Database migrations are
  not reversible; rollback means restoring the dump
  ([docs/upgrade-and-rollback.md](docs/upgrade-and-rollback.md)).
- **UFW**: `--ufw` allows OpenSSH before enabling the firewall. If SSH listens
  on a non-standard port, allow it first or the session may be cut off.
- **Secrets**: a generated PostgreSQL password is written only to `app.ini`
  (mode 0660 root:git during setup) and is never printed.

## Limitations

- Single server, binary install only. No containers, no MySQL/MariaDB, no
  high-availability setups.
- The web installer still has to be completed in a browser (admin account,
  site settings). `INSTALL_LOCK` is left `false` on purpose.
- Certbot is not run automatically; see [docs/tls-certificates.md](docs/tls-certificates.md).
- Caddy is not installed; only a site snippet is written.
- `--latest` trusts the release host's API for the version number (the
  binary itself is still signature-checked). Pinning a version is preferred.
- Old dumps and binaries are never deleted automatically.
- Not tested against real Forgejo releases, real systemd, nginx, PostgreSQL
  or UFW by the automated tests.

## Testing

```sh
shellcheck -x forgejo-install.sh forgejo-upgrade.sh lib/*.sh tests/*.sh tests/lib/*.sh tests/stubs/*
shfmt -i 2 -ci -d .
podman run --rm --network=none -v "$PWD:/src:Z" docker.io/library/ubuntu:24.04 bash /src/tests/run.sh
```

Current result: 75 tests, 74 passed, 1 skipped in plain `ubuntu:24.04` (the
real-`gpg` round trip is skipped because the base image has no `gpg`), and
75 of 75 passed in an offline Ubuntu 24.04 image with `gnupg` added. The tests never download Forgejo: `curl` is a
stub that serves fake release files from a temporary directory. Tests that
create users and files run only as root, which is why they belong in a
disposable container. CI runs the same suite with `gnupg` installed, so the
real-`gpg` test runs there.

## AI-assisted development

These tools were developed with AI assistance: initial implementations were
generated iteratively with an AI assistant from the maintainer's requirements,
then consolidated, refactored, sanitized, and tested by the maintainer. Review
every script before use in your environment.

## License

[MIT](LICENSE)
