#!/usr/bin/env bash
# forgejo-install.sh - install Forgejo from a signed release binary on Ubuntu.
#
# Idempotent: re-running it only changes what differs from the desired state.
# See README.md and docs/ for details.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_PREFIX="forgejo-install"
# shellcheck source=lib/forgejo-common.sh
source "$SCRIPT_DIR/lib/forgejo-common.sh"

TEMPLATE_DIR="${TEMPLATE_DIR:-$SCRIPT_DIR/templates}"
NGINX_DIR="${NGINX_DIR:-/etc/nginx}"
CADDY_SNIPPET="${CADDY_SNIPPET:-/etc/caddy/forgejo.caddy}"
FORCE=0
WORK_TMP=""

usage() {
  cat <<'EOF'
Usage: sudo ./forgejo-install.sh [options]

Install Forgejo from a GPG-verified release binary, with a dedicated system
user, a systemd unit, SQLite (default) or PostgreSQL, and an optional nginx or
Caddy reverse proxy. Safe to re-run.

Options:
  -c, --config FILE        Read KEY=VALUE settings (see config/forgejo.env.example)
  -v, --version X.Y.Z      Forgejo version to install (required)
  -d, --domain NAME        Public DNS name, e.g. git.example.com
      --db TYPE            sqlite3 (default) or postgres
      --db-host HOST:PORT  PostgreSQL server (default 127.0.0.1:5432; local
                           servers are installed and provisioned)
      --proxy TYPE         none (default), nginx or caddy
      --tls-cert FILE      Certificate chain (PEM) for nginx TLS termination
      --tls-key FILE       Private key (PEM) for nginx TLS termination
      --http-port PORT     Forgejo listen port (default 3000)
      --gpg-fingerprint F  Trusted release key fingerprint (repeatable)
      --gpg-key-file FILE  Use a release key you downloaded and checked
      --ufw                Allow OpenSSH and the web ports in UFW and enable it
      --insecure-skip-verify
                           Skip GPG verification (testing only)
      --force              Reinstall the same version that is already installed
                           (version changes always go through forgejo-upgrade.sh)
  -n, --dry-run            Print what would change; change nothing
  -h, --help               Show this help

Examples:
  sudo ./forgejo-install.sh --config /root/forgejo.env --dry-run
  sudo ./forgejo-install.sh -v 14.0.1 -d git.example.com --proxy nginx \
       --tls-cert /etc/ssl/forgejo/fullchain.pem --tls-key /etc/ssl/forgejo/private.key
EOF
}

parse_args() {
  local fprs=() opt
  # A config file is applied first so that flags override it.
  local i
  for ((i = 1; i <= $#; i++)); do
    opt="${!i}"
    if [[ "$opt" == "-c" || "$opt" == "--config" ]]; then
      i=$((i + 1))
      [[ $i -le $# ]] || die "--config needs a file"
      load_config "${!i}"
    elif [[ "$opt" == --config=* ]]; then
      load_config "${opt#--config=}"
    fi
  done

  while [[ $# -gt 0 ]]; do
    opt="$1"
    case "$opt" in
      -c | --config) shift ;;
      --config=*) ;;
      -v | --version)
        FORGEJO_VERSION="${2:?--version needs a value}"
        shift
        ;;
      -d | --domain)
        FORGEJO_DOMAIN="${2:?--domain needs a value}"
        shift
        ;;
      --db)
        FORGEJO_DB_TYPE="${2:?--db needs a value}"
        shift
        ;;
      --db-host)
        FORGEJO_DB_HOST="${2:?--db-host needs a value}"
        shift
        ;;
      --proxy)
        FORGEJO_PROXY="${2:?--proxy needs a value}"
        shift
        ;;
      --tls-cert)
        FORGEJO_TLS_CERT="${2:?--tls-cert needs a value}"
        shift
        ;;
      --tls-key)
        FORGEJO_TLS_KEY="${2:?--tls-key needs a value}"
        shift
        ;;
      --http-port)
        FORGEJO_HTTP_PORT="${2:?--http-port needs a value}"
        shift
        ;;
      --gpg-fingerprint)
        fprs+=("${2:?--gpg-fingerprint needs a value}")
        shift
        ;;
      --gpg-key-file)
        FORGEJO_GPG_KEY_FILE="${2:?--gpg-key-file needs a value}"
        shift
        ;;
      --ufw) FORGEJO_SETUP_UFW=yes ;;
      --insecure-skip-verify) FORGEJO_VERIFY_SIGNATURE=no ;;
      --force) FORCE=1 ;;
      -n | --dry-run) DRY_RUN=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "Unknown option: $opt (see --help)" ;;
    esac
    shift
  done
  if [[ ${#fprs[@]} -gt 0 ]]; then
    FORGEJO_GPG_FINGERPRINTS="${fprs[*]}"
  fi
  [[ "$FORGEJO_DB_TYPE" == "postgresql" ]] && FORGEJO_DB_TYPE=postgres
  [[ "$FORGEJO_DB_TYPE" == "sqlite" ]] && FORGEJO_DB_TYPE=sqlite3
  return 0
}

validate_settings() {
  [[ -n "$FORGEJO_VERSION" ]] || die "Set the Forgejo version with --version or FORGEJO_VERSION."
  is_valid_version "$FORGEJO_VERSION" || die "Invalid version: $FORGEJO_VERSION (expected X.Y.Z)"
  is_valid_port "$FORGEJO_HTTP_PORT" || die "Invalid port: $FORGEJO_HTTP_PORT"
  is_valid_name "$FORGEJO_USER" || die "Invalid user name: $FORGEJO_USER"
  is_valid_name "$FORGEJO_GROUP" || die "Invalid group name: $FORGEJO_GROUP"
  case "$FORGEJO_DB_TYPE" in
    sqlite3) ;;
    postgres)
      is_valid_name "$FORGEJO_DB_USER" || die "Invalid database user: $FORGEJO_DB_USER"
      is_valid_name "$FORGEJO_DB_NAME" || die "Invalid database name: $FORGEJO_DB_NAME"
      is_valid_collation "$FORGEJO_DB_COLLATION" || die "Invalid FORGEJO_DB_COLLATION: $FORGEJO_DB_COLLATION"
      # app.ini quotes the password with backticks, so it cannot contain one.
      is_valid_db_password "$FORGEJO_DB_PASSWORD" ||
        die "FORGEJO_DB_PASSWORD must not contain backticks or control characters."
      ;;
    *) die "Unsupported --db '$FORGEJO_DB_TYPE' (use sqlite3 or postgres)" ;;
  esac
  case "$FORGEJO_PROXY" in
    none | nginx | caddy) ;;
    *) die "Unsupported --proxy '$FORGEJO_PROXY' (use none, nginx or caddy)" ;;
  esac
  if [[ "$FORGEJO_PROXY" != "none" || -n "$FORGEJO_DOMAIN" ]]; then
    [[ -n "$FORGEJO_DOMAIN" ]] || die "--domain is required with --proxy $FORGEJO_PROXY"
    is_valid_domain "$FORGEJO_DOMAIN" || die "Invalid domain: $FORGEJO_DOMAIN"
  fi
  if [[ -n "$FORGEJO_TLS_CERT" || -n "$FORGEJO_TLS_KEY" ]]; then
    [[ -n "$FORGEJO_TLS_CERT" && -n "$FORGEJO_TLS_KEY" ]] ||
      die "--tls-cert and --tls-key must be given together"
    [[ "$FORGEJO_PROXY" == "nginx" ]] || die "--tls-cert/--tls-key are only used with --proxy nginx"
  fi
  case "$FORGEJO_SETUP_UFW" in yes | no) ;; *) die "FORGEJO_SETUP_UFW must be yes or no" ;; esac
  case "$FORGEJO_VERIFY_SIGNATURE" in yes | no) ;; *) die "FORGEJO_VERIFY_SIGNATURE must be yes or no" ;; esac
  validate_verification_settings
}

# db_is_local: true when PostgreSQL runs on this host.
db_is_local() {
  case "${FORGEJO_DB_HOST%%:*}" in
    127.0.0.1 | localhost | ::1 | /*) return 0 ;;
    *) return 1 ;;
  esac
}

# root_url: the external URL Forgejo should generate links for.
root_url() {
  if [[ "$FORGEJO_PROXY" == "caddy" || -n "$FORGEJO_TLS_CERT" ]]; then
    printf 'https://%s/\n' "$FORGEJO_DOMAIN"
  elif [[ "$FORGEJO_PROXY" == "nginx" ]]; then
    printf 'http://%s/\n' "$FORGEJO_DOMAIN"
  elif [[ -n "$FORGEJO_DOMAIN" ]]; then
    printf 'http://%s:%s/\n' "$FORGEJO_DOMAIN" "$FORGEJO_HTTP_PORT"
  else
    printf 'http://localhost:%s/\n' "$FORGEJO_HTTP_PORT"
  fi
}

# required_packages: print the apt packages this configuration needs.
required_packages() {
  local pkgs=(git git-lfs curl ca-certificates)
  [[ "$FORGEJO_VERIFY_SIGNATURE" == "yes" ]] && pkgs+=(gnupg)
  if [[ "$FORGEJO_DB_TYPE" == "postgres" ]] && db_is_local; then
    pkgs+=(postgresql)
  fi
  [[ "$FORGEJO_PROXY" == "nginx" ]] && pkgs+=(nginx)
  [[ "$FORGEJO_SETUP_UFW" == "yes" ]] && pkgs+=(ufw)
  printf '%s\n' "${pkgs[@]}"
}

pkg_installed() {
  dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'
}

ensure_packages() {
  local pkg missing=()
  while IFS= read -r pkg; do
    pkg_installed "$pkg" || missing+=("$pkg")
  done < <(required_packages)
  if [[ ${#missing[@]} -eq 0 ]]; then
    log "Required packages already installed."
    return 0
  fi
  log "Installing packages: ${missing[*]}"
  run apt-get update
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}"
}

ensure_user() {
  if getent group "$FORGEJO_GROUP" >/dev/null; then
    log "Group '$FORGEJO_GROUP' exists."
  else
    run groupadd --system "$FORGEJO_GROUP"
  fi
  if id -u "$FORGEJO_USER" >/dev/null 2>&1; then
    log "User '$FORGEJO_USER' exists."
  else
    run useradd --system --gid "$FORGEJO_GROUP" --shell /bin/bash \
      --comment "Forgejo" --home-dir "$FORGEJO_HOME" --create-home "$FORGEJO_USER"
  fi
}

# ensure_dir PATH OWNER:GROUP MODE
ensure_dir() {
  local path="$1" owner="$2" mode="$3" cur
  if [[ -d "$path" ]]; then
    cur="$(stat -c '%U:%G %a' "$path")"
    if [[ "$cur" == "$owner ${mode#0}" ]]; then
      log "Directory ok: $path"
      return 0
    fi
  else
    run mkdir -p "$path"
  fi
  run chown "$owner" "$path"
  run chmod "$mode" "$path"
}

ensure_directories() {
  local u="$FORGEJO_USER:$FORGEJO_GROUP"
  ensure_dir "$FORGEJO_WORK_DIR" "$u" 0750
  ensure_dir "$FORGEJO_WORK_DIR/custom" "$u" 0750
  ensure_dir "$FORGEJO_WORK_DIR/data" "$u" 0750
  ensure_dir "$FORGEJO_WORK_DIR/log" "$u" 0750
  ensure_dir "$FORGEJO_CONFIG_DIR" "root:$FORGEJO_GROUP" 0770
  ensure_dir "$FORGEJO_BACKUP_DIR" "$u" 0700
}

BINARY_CHANGED=0
ensure_binary() {
  local current arch bin
  current="$(installed_version "$FORGEJO_BIN_PATH")"
  if [[ "$current" == "$FORGEJO_VERSION" && "$FORCE" != "1" ]]; then
    log "Forgejo $current already installed at $FORGEJO_BIN_PATH."
    return 0
  fi
  # --force never permits a version change: upgrades and downgrades need the
  # backup and checks in forgejo-upgrade.sh.
  if [[ -n "$current" && "$current" != "$FORGEJO_VERSION" ]]; then
    die "Forgejo $current is installed; use forgejo-upgrade.sh to change versions (it takes a backup first)."
  fi
  arch="$(detect_arch)"
  if is_dry_run; then
    printf '[dry-run] would download %s and verify it\n' "$(release_path "$FORGEJO_VERSION" "$arch")"
    printf '[dry-run] would install it to %s\n' "$FORGEJO_BIN_PATH"
    BINARY_CHANGED=1
    return 0
  fi
  bin="$(download_release "$FORGEJO_VERSION" "$arch" "$WORK_TMP")" || exit 1
  install -m 0755 -o root -g root "$bin" "$FORGEJO_BIN_PATH"
  log "Installed Forgejo $FORGEJO_VERSION to $FORGEJO_BIN_PATH."
  BINARY_CHANGED=1
}

# sql_quote VALUE: escape a value for a single-quoted SQL literal.
sql_quote() { printf '%s' "${1//\'/\'\'}"; }

generate_password() {
  local pw
  pw="$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32 || true)"
  [[ ${#pw} -eq 32 ]] || die "Could not generate a password."
  printf '%s\n' "$pw"
}

psql_as_postgres() { runuser -u postgres -- psql -v ON_ERROR_STOP=1 -tA "$@"; }

ensure_postgres() {
  [[ "$FORGEJO_DB_TYPE" == "postgres" ]] || return 0
  if ! db_is_local; then
    log "Using remote PostgreSQL at $FORGEJO_DB_HOST; create the role and database there."
    [[ -n "$FORGEJO_DB_PASSWORD" || -f "$FORGEJO_CONFIG_DIR/app.ini" ]] ||
      die "Set FORGEJO_DB_PASSWORD for the remote database."
    return 0
  fi
  if is_dry_run; then
    printf '[dry-run] would create PostgreSQL role %s and database %s if missing\n' \
      "$FORGEJO_DB_USER" "$FORGEJO_DB_NAME"
    return 0
  fi
  run systemctl enable --now postgresql
  local exists
  exists="$(psql_as_postgres -c "SELECT 1 FROM pg_roles WHERE rolname='$FORGEJO_DB_USER'")"
  if [[ "$exists" == "1" ]]; then
    log "PostgreSQL role '$FORGEJO_DB_USER' exists."
    [[ -n "$FORGEJO_DB_PASSWORD" || -f "$FORGEJO_CONFIG_DIR/app.ini" ]] ||
      die "Role exists but no password is known; set FORGEJO_DB_PASSWORD."
  else
    [[ -n "$FORGEJO_DB_PASSWORD" ]] || FORGEJO_DB_PASSWORD="$(generate_password)"
    # The password is passed on stdin so it never appears in the process list.
    psql_as_postgres <<SQL >/dev/null
CREATE ROLE "$FORGEJO_DB_USER" WITH LOGIN PASSWORD '$(sql_quote "$FORGEJO_DB_PASSWORD")';
SQL
    log "Created PostgreSQL role '$FORGEJO_DB_USER'."
  fi
  exists="$(psql_as_postgres -c "SELECT 1 FROM pg_database WHERE datname='$FORGEJO_DB_NAME'")"
  if [[ "$exists" == "1" ]]; then
    log "PostgreSQL database '$FORGEJO_DB_NAME' exists."
  else
    psql_as_postgres -c "CREATE DATABASE \"$FORGEJO_DB_NAME\" WITH OWNER \"$FORGEJO_DB_USER\" TEMPLATE template0 ENCODING 'UTF8' LC_COLLATE '$FORGEJO_DB_COLLATION' LC_CTYPE '$FORGEJO_DB_COLLATION'" >/dev/null
    log "Created PostgreSQL database '$FORGEJO_DB_NAME'."
  fi
}

db_settings() {
  if [[ "$FORGEJO_DB_TYPE" == "postgres" ]]; then
    # shellcheck disable=SC2016 # backticks are Forgejo's ini quoting, not shell
    printf 'DB_TYPE = postgres\nHOST = %s\nNAME = %s\nUSER = %s\nPASSWD = `%s`\nSSL_MODE = %s' \
      "$FORGEJO_DB_HOST" "$FORGEJO_DB_NAME" "$FORGEJO_DB_USER" "$FORGEJO_DB_PASSWORD" \
      "$(db_is_local && echo disable || echo require)"
  else
    printf 'DB_TYPE = sqlite3\nPATH = %s/data/forgejo.db' "$FORGEJO_WORK_DIR"
  fi
}

ensure_app_ini() {
  local ini="$FORGEJO_CONFIG_DIR/app.ini" addr=0.0.0.0 domain="${FORGEJO_DOMAIN:-localhost}"
  if [[ -f "$ini" ]]; then
    log "Keeping existing $ini."
    return 0
  fi
  [[ "$FORGEJO_PROXY" != "none" ]] && addr=127.0.0.1
  write_rendered "$ini" 0660 "root:$FORGEJO_GROUP" "$TEMPLATE_DIR/app.ini.in" \
    "USER=$FORGEJO_USER" "WORK_DIR=$FORGEJO_WORK_DIR" "DOMAIN=$domain" \
    "HTTP_ADDR=$addr" "HTTP_PORT=$FORGEJO_HTTP_PORT" "ROOT_URL=$(root_url)" \
    "DB_SETTINGS=$(db_settings)"
}

UNIT_CHANGED=0
ensure_unit() {
  local db_unit=""
  [[ "$FORGEJO_DB_TYPE" == "postgres" ]] && db_is_local && db_unit="postgresql.service"
  write_rendered "$FORGEJO_UNIT_DIR/$FORGEJO_SERVICE.service" 0644 root:root \
    "$TEMPLATE_DIR/forgejo.service.in" \
    "SERVICE=$FORGEJO_SERVICE" "USER=$FORGEJO_USER" "GROUP=$FORGEJO_GROUP" \
    "WORK_DIR=$FORGEJO_WORK_DIR" "CONFIG_DIR=$FORGEJO_CONFIG_DIR" \
    "BIN_PATH=$FORGEJO_BIN_PATH" "HOME_DIR=$FORGEJO_HOME" "DB_UNIT=$db_unit"
  UNIT_CHANGED=$FILE_CHANGED
}

ensure_service() {
  local was_active=0
  if ! is_dry_run && systemctl is-active --quiet "$FORGEJO_SERVICE.service" 2>/dev/null; then
    was_active=1
  fi
  if [[ "$UNIT_CHANGED" == "1" ]]; then
    run systemctl daemon-reload
  fi
  run systemctl enable --now "$FORGEJO_SERVICE.service"
  # A service that was already running must be restarted to pick up changes.
  if [[ "$was_active" == "1" ]] && [[ "$UNIT_CHANGED" == "1" || "$BINARY_CHANGED" == "1" ]]; then
    run systemctl restart "$FORGEJO_SERVICE.service"
  fi
}

ensure_proxy() {
  case "$FORGEJO_PROXY" in
    none)
      log "No reverse proxy requested; Forgejo listens on port $FORGEJO_HTTP_PORT."
      ;;
    nginx)
      local tpl="forgejo-http.conf.in"
      if [[ -n "$FORGEJO_TLS_CERT" ]]; then
        tpl="forgejo-https.conf.in"
        if ! is_dry_run; then
          [[ -r "$FORGEJO_TLS_CERT" ]] || die "Certificate not readable: $FORGEJO_TLS_CERT"
          [[ -r "$FORGEJO_TLS_KEY" ]] || die "Private key not readable: $FORGEJO_TLS_KEY"
        fi
      else
        warn "nginx will serve HTTP only. Add --tls-cert/--tls-key or run certbot (docs/tls-certificates.md)."
      fi
      install_content "$NGINX_DIR/snippets/forgejo-security-headers.conf" 0644 root:root \
        <"$TEMPLATE_DIR/nginx/forgejo-security-headers.conf"
      local headers_changed=$FILE_CHANGED
      write_rendered "$NGINX_DIR/sites-available/forgejo.conf" 0644 root:root \
        "$TEMPLATE_DIR/nginx/$tpl" \
        "DOMAIN=$FORGEJO_DOMAIN" "HTTP_PORT=$FORGEJO_HTTP_PORT" \
        "TLS_CERT=$FORGEJO_TLS_CERT" "TLS_KEY=$FORGEJO_TLS_KEY"
      if [[ ! -L "$NGINX_DIR/sites-enabled/forgejo.conf" ]]; then
        run mkdir -p "$NGINX_DIR/sites-enabled"
        run ln -sfn "$NGINX_DIR/sites-available/forgejo.conf" "$NGINX_DIR/sites-enabled/forgejo.conf"
        FILE_CHANGED=1
      fi
      if [[ "$FILE_CHANGED" == "1" || "$headers_changed" == "1" ]]; then
        run nginx -t
        run systemctl enable --now nginx
        run systemctl reload nginx
      fi
      ;;
    caddy)
      write_rendered "$CADDY_SNIPPET" 0644 root:root "$TEMPLATE_DIR/caddy/forgejo.caddy.in" \
        "DOMAIN=$FORGEJO_DOMAIN" "HTTP_PORT=$FORGEJO_HTTP_PORT" "CADDY_SNIPPET=$CADDY_SNIPPET"
      log "Add 'import $CADDY_SNIPPET' to your Caddyfile and reload Caddy."
      ;;
  esac
}

ensure_firewall() {
  [[ "$FORGEJO_SETUP_UFW" == "yes" ]] || return 0
  # OpenSSH first, so enabling the firewall cannot lock out the session.
  run ufw allow OpenSSH
  if [[ "$FORGEJO_PROXY" == "none" ]]; then
    run ufw allow "${FORGEJO_HTTP_PORT}/tcp"
  else
    run ufw allow 80/tcp
    run ufw allow 443/tcp
  fi
  run ufw --force enable
}

print_next_steps() {
  cat <<EOF

Next steps:
  1. Open $(root_url) and finish the web installer (create the admin account).
  2. After setup, tighten config permissions:
       chmod 750 $FORGEJO_CONFIG_DIR && chmod 640 $FORGEJO_CONFIG_DIR/app.ini
  3. Status and logs:
       systemctl status $FORGEJO_SERVICE
       journalctl -u $FORGEJO_SERVICE -n 200
EOF
}

cleanup() {
  if [[ -n "$WORK_TMP" && -d "$WORK_TMP" ]]; then
    rm -rf "$WORK_TMP"
  fi
}

main() {
  parse_args "$@"
  validate_settings
  need_root
  if is_dry_run; then
    log "Dry run: no changes will be made."
  fi
  if [[ -r /etc/os-release ]] && ! grep -q '^ID=ubuntu' /etc/os-release; then
    warn "This script targets Ubuntu; continuing anyway."
  fi
  WORK_TMP="$(mktemp -d)"
  trap cleanup EXIT

  log "Installing Forgejo $FORGEJO_VERSION (database: $FORGEJO_DB_TYPE, proxy: $FORGEJO_PROXY)"
  ensure_packages
  ensure_user
  ensure_directories
  ensure_binary
  ensure_postgres
  ensure_app_ini
  ensure_unit
  ensure_service
  ensure_proxy
  ensure_firewall
  log "Done."
  print_next_steps
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
