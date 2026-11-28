#!/usr/bin/env bash
# Tests for forgejo-install.sh: argument parsing, dry-run output, helper
# functions, and (as root in the disposable container) a full stubbed install.
set -euo pipefail
# shellcheck source=tests/lib/harness.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"

INSTALL="$REPO_DIR/forgejo-install.sh"

load_install() {
  # shellcheck source=forgejo-install.sh
  source "$INSTALL"
}

test_help() {
  capture bash "$INSTALL" --help
  assert_status 0
  assert_contains "$OUT" "Usage: sudo ./forgejo-install.sh"
  assert_contains "$OUT" "--dry-run"
}

test_unknown_option() {
  capture bash "$INSTALL" --bogus
  assert_status 1
  assert_contains "$OUT" "Unknown option: --bogus"
}

test_requires_version() {
  use_test_paths
  capture bash "$INSTALL" --dry-run
  assert_status 1
  assert_contains "$OUT" "Set the Forgejo version"
  capture bash "$INSTALL" --dry-run --version 14.0
  assert_status 1
  assert_contains "$OUT" "Invalid version"
}

test_proxy_requires_domain() {
  use_test_paths
  capture bash "$INSTALL" -n -v 14.0.1 --proxy nginx
  assert_status 1
  assert_contains "$OUT" "--domain is required"
  capture bash "$INSTALL" -n -v 14.0.1 --proxy apache -d git.example.com
  assert_status 1
  assert_contains "$OUT" "Unsupported --proxy"
}

test_tls_options_validated() {
  use_test_paths
  capture bash "$INSTALL" -n -v 14.0.1 -d git.example.com --proxy nginx --tls-cert /x.pem
  assert_status 1
  assert_contains "$OUT" "must be given together"
  capture bash "$INSTALL" -n -v 14.0.1 -d git.example.com --tls-cert /x.pem --tls-key /y.key
  assert_status 1
  assert_contains "$OUT" "only used with --proxy nginx"
}

test_db_type_validated() {
  use_test_paths
  capture bash "$INSTALL" -n -v 14.0.1 --db mysql
  assert_status 1
  assert_contains "$OUT" "Unsupported --db"
}

test_fingerprint_required() {
  use_test_paths
  unset FORGEJO_GPG_FINGERPRINTS
  capture bash "$INSTALL" -n -v 14.0.1
  assert_status 1
  assert_contains "$OUT" "FORGEJO_GPG_FINGERPRINTS is empty"
  capture bash "$INSTALL" -n -v 14.0.1 --gpg-fingerprint "$TEST_PRIMARY_FPR"
  assert_status 0
}

test_config_file_and_flag_precedence() {
  load_install
  cat >"$T/forgejo.env" <<CFG
FORGEJO_VERSION=13.0.0
FORGEJO_DOMAIN=git.example.com
FORGEJO_DB_TYPE=postgres
FORGEJO_PROXY=nginx
CFG
  parse_args --config "$T/forgejo.env" --version 14.0.1 --gpg-fingerprint A --gpg-fingerprint B
  assert_eq "$FORGEJO_VERSION" 14.0.1
  assert_eq "$FORGEJO_DOMAIN" git.example.com
  assert_eq "$FORGEJO_DB_TYPE" postgres
  assert_eq "$FORGEJO_PROXY" nginx
  assert_eq "$FORGEJO_GPG_FINGERPRINTS" "A B"
}

test_db_aliases() {
  load_install
  parse_args --db postgresql
  assert_eq "$FORGEJO_DB_TYPE" postgres
  parse_args --db sqlite
  assert_eq "$FORGEJO_DB_TYPE" sqlite3
}

test_root_url() {
  load_install
  FORGEJO_DOMAIN=git.example.com FORGEJO_HTTP_PORT=3000
  FORGEJO_PROXY=none
  assert_eq "$(root_url)" "http://git.example.com:3000/"
  FORGEJO_PROXY=nginx
  assert_eq "$(root_url)" "http://git.example.com/"
  FORGEJO_TLS_CERT=/c.pem
  assert_eq "$(root_url)" "https://git.example.com/"
  FORGEJO_TLS_CERT="" FORGEJO_PROXY=caddy
  assert_eq "$(root_url)" "https://git.example.com/"
  FORGEJO_PROXY=none FORGEJO_DOMAIN=""
  assert_eq "$(root_url)" "http://localhost:3000/"
}

test_required_packages() {
  load_install
  local pkgs
  pkgs="$(required_packages | tr '\n' ' ')"
  assert_eq "$pkgs" "git git-lfs curl ca-certificates gnupg "
  FORGEJO_DB_TYPE=postgres FORGEJO_PROXY=nginx FORGEJO_SETUP_UFW=yes
  pkgs="$(required_packages | tr '\n' ' ')"
  assert_eq "$pkgs" "git git-lfs curl ca-certificates gnupg postgresql nginx ufw "
  FORGEJO_DB_HOST=db.example.com:5432 FORGEJO_VERIFY_SIGNATURE=no
  pkgs="$(required_packages | tr '\n' ' ')"
  assert_not_contains "$pkgs" postgresql
  assert_not_contains "$pkgs" gnupg
}

test_db_settings() {
  load_install
  FORGEJO_WORK_DIR=/srv/forgejo
  assert_eq "$(db_settings)" $'DB_TYPE = sqlite3\nPATH = /srv/forgejo/data/forgejo.db'
  local example_pw="s3cr3t"
  FORGEJO_DB_TYPE=postgres FORGEJO_DB_PASSWORD="$example_pw"
  local s
  s="$(db_settings)"
  assert_contains "$s" "DB_TYPE = postgres"
  # shellcheck disable=SC2016 # backticks are Forgejo ini quoting
  assert_contains "$s" 'PASSWD = `s3cr3t`'
  assert_contains "$s" "SSL_MODE = disable"
  FORGEJO_DB_HOST=db.example.com:5432
  assert_contains "$(db_settings)" "SSL_MODE = require"
}

test_sql_quote_and_password() {
  load_install
  assert_eq "$(sql_quote "it's")" "it''s"
  local pw
  pw="$(generate_password)"
  [[ "$pw" =~ ^[A-Za-z0-9]{32}$ ]] || fail "unexpected password format"
}

test_dry_run_changes_nothing() {
  use_test_paths
  capture bash "$INSTALL" --dry-run -v 14.0.1 -d git.example.com --proxy nginx --ufw
  assert_status 0
  assert_contains "$OUT" "Dry run: no changes will be made."
  assert_contains "$OUT" "[dry-run] useradd --system --gid fjtest"
  assert_contains "$OUT" "[dry-run] mkdir -p $T/var/lib/forgejo"
  assert_contains "$OUT" "[dry-run] would download /forgejo/forgejo/releases/download/v14.0.1/forgejo-14.0.1-linux-"
  assert_contains "$OUT" "[dry-run] would create $T/etc/forgejo/app.ini"
  assert_contains "$OUT" "[dry-run] would create $T/systemd/forgejo.service"
  assert_contains "$OUT" "[dry-run] would create $T/nginx/sites-available/forgejo.conf"
  assert_contains "$OUT" "[dry-run] systemctl daemon-reload"
  assert_contains "$OUT" "[dry-run] systemctl enable --now forgejo.service"
  assert_contains "$OUT" "[dry-run] nginx -t"
  assert_contains "$OUT" "[dry-run] ufw allow OpenSSH"
  assert_contains "$OUT" "nginx will serve HTTP only"
  # Nothing was downloaded, executed, or written.
  assert_eq "$(cat "$STUB_LOG")" ""
  assert_no_file "$T/var"
  assert_no_file "$T/etc"
  assert_no_file "$T/systemd"
  assert_no_file "$T/bin/forgejo"
}

test_dry_run_postgres() {
  use_test_paths
  capture bash "$INSTALL" -n -v 14.0.1 --db postgres
  assert_status 0
  assert_contains "$OUT" "would create PostgreSQL role forgejo and database forgejo if missing"
  assert_contains "$OUT" "postgresql"
}

test_dry_run_refuses_version_change() {
  use_test_paths
  make_fake_forgejo 13.0.0 "$FORGEJO_BIN_PATH"
  capture bash "$INSTALL" -n -v 14.0.1
  assert_status 1
  assert_contains "$OUT" "use forgejo-upgrade.sh"
  # --force must not bypass the upgrade script (no backup otherwise).
  capture bash "$INSTALL" -n -v 14.0.1 --force
  assert_status 1
  assert_contains "$OUT" "use forgejo-upgrade.sh"
  capture bash "$INSTALL" -n -v 12.0.0 --force
  assert_status 1
}

test_force_reinstalls_same_version() {
  use_test_paths
  make_fake_forgejo 14.0.1 "$FORGEJO_BIN_PATH"
  capture bash "$INSTALL" -n -v 14.0.1
  assert_status 0
  assert_contains "$OUT" "Forgejo 14.0.1 already installed"
  capture bash "$INSTALL" -n -v 14.0.1 --force
  assert_status 0
  assert_contains "$OUT" "[dry-run] would download /forgejo/forgejo/releases/download/v14.0.1/"
}

test_db_values_validated() {
  use_test_paths
  # shellcheck disable=SC2016 # a literal backtick is the point of the test
  FORGEJO_DB_PASSWORD='abc`def' capture bash "$INSTALL" -n -v 14.0.1 --db postgres
  assert_status 1
  assert_contains "$OUT" "must not contain backticks"
  FORGEJO_DB_COLLATION="C'; DROP DATABASE x; --" capture bash "$INSTALL" -n -v 14.0.1 --db postgres
  assert_status 1
  assert_contains "$OUT" "Invalid FORGEJO_DB_COLLATION"
  FORGEJO_DB_PASSWORD="it's-fine" FORGEJO_DB_COLLATION=en_US.UTF-8 capture bash "$INSTALL" -n -v 14.0.1 --db postgres
  assert_status 0
}

test_postgres_provisioning_functions() {
  load_install
  use_test_paths
  DRY_RUN=0
  FORGEJO_DB_TYPE=postgres FORGEJO_DB_PASSWORD=""
  # Replace psql with a recorder; queries for existing objects return nothing.
  psql_as_postgres() {
    {
      echo "psql $*"
      case " $* " in
        *" -c "*) ;;
        *) cat ;;
      esac
    } >>"$T/psql.log"
    return 0
  }
  local out
  out="$(
    ensure_postgres 2>&1
    echo "PW=${#FORGEJO_DB_PASSWORD}"
  )"
  assert_contains "$(cat "$T/psql.log")" 'CREATE ROLE "forgejo" WITH LOGIN PASSWORD'
  assert_contains "$(cat "$T/psql.log")" 'CREATE DATABASE "forgejo" WITH OWNER "forgejo"'
  assert_contains "$out" "PW=32"
  # The generated password is never printed.
  local pw
  pw="$(grep -o "PASSWORD '[A-Za-z0-9]*'" "$T/psql.log" | sed "s/PASSWORD '//;s/'//")"
  [[ ${#pw} -eq 32 ]] || fail "password not passed to psql"
  assert_not_contains "$out" "$pw"
  assert_contains "$(cat "$STUB_LOG")" "systemctl enable --now postgresql"
}

test_postgres_existing_objects_are_kept() {
  load_install
  use_test_paths
  DRY_RUN=0
  FORGEJO_DB_TYPE=postgres FORGEJO_DB_PASSWORD="known"
  psql_as_postgres() {
    echo "psql $*" >>"$T/psql.log"
    echo 1
  }
  ensure_postgres 2>"$T/out"
  assert_not_contains "$(cat "$T/psql.log")" "CREATE"
  assert_contains "$(cat "$T/out")" "role 'forgejo' exists"
}

test_service_restart_only_when_running() {
  load_install
  DRY_RUN=0 UNIT_CHANGED=1 BINARY_CHANGED=0
  export STUB_ACTIVE=no
  ensure_service 2>/dev/null
  assert_contains "$(cat "$STUB_LOG")" "systemctl daemon-reload"
  assert_contains "$(cat "$STUB_LOG")" "systemctl enable --now forgejo.service"
  assert_not_contains "$(cat "$STUB_LOG")" "restart"
  : >"$STUB_LOG"
  export STUB_ACTIVE=yes
  ensure_service 2>/dev/null
  assert_contains "$(cat "$STUB_LOG")" "systemctl restart forgejo.service"
  : >"$STUB_LOG"
  UNIT_CHANGED=0
  ensure_service 2>/dev/null
  assert_not_contains "$(cat "$STUB_LOG")" "daemon-reload"
  assert_not_contains "$(cat "$STUB_LOG")" "restart"
}

real_install() {
  bash "$INSTALL" -v 14.0.1 "$@"
}

test_full_install_is_idempotent() {
  require_root
  use_test_paths
  make_release 14.0.1
  capture real_install
  assert_status 0
  assert_eq "$(installed_version_of "$FORGEJO_BIN_PATH")" 14.0.1
  assert_ok id fjtest
  assert_eq "$(stat -c '%U:%G %a' "$FORGEJO_WORK_DIR")" "fjtest:fjtest 750"
  assert_eq "$(stat -c '%U:%G %a' "$FORGEJO_CONFIG_DIR")" "root:fjtest 770"
  assert_eq "$(stat -c '%a' "$FORGEJO_CONFIG_DIR/app.ini")" 660
  local unit ini
  unit="$(cat "$FORGEJO_UNIT_DIR/forgejo.service")"
  assert_contains "$unit" "User=fjtest"
  assert_contains "$unit" "ExecStart=$FORGEJO_BIN_PATH web --config $FORGEJO_CONFIG_DIR/app.ini"
  assert_not_contains "$unit" "@"
  ini="$(cat "$FORGEJO_CONFIG_DIR/app.ini")"
  assert_contains "$ini" "DB_TYPE = sqlite3"
  assert_contains "$ini" "HTTP_ADDR = 0.0.0.0"
  assert_contains "$ini" "INSTALL_LOCK = false"
  assert_contains "$(cat "$STUB_LOG")" "systemctl daemon-reload"
  assert_contains "$(cat "$STUB_LOG")" "systemctl enable --now forgejo.service"
  assert_contains "$(cat "$STUB_LOG")" "--recv-keys $TEST_PRIMARY_FPR"

  # Second run: nothing to download, nothing rewritten, no reload.
  echo "custom = kept" >>"$FORGEJO_CONFIG_DIR/app.ini"
  : >"$STUB_LOG"
  capture real_install
  assert_status 0
  assert_contains "$OUT" "Forgejo 14.0.1 already installed"
  assert_contains "$OUT" "User 'fjtest' exists."
  assert_contains "$OUT" "Unchanged: $FORGEJO_UNIT_DIR/forgejo.service"
  assert_contains "$OUT" "Keeping existing $FORGEJO_CONFIG_DIR/app.ini"
  assert_not_contains "$(cat "$STUB_LOG")" "curl https"
  assert_not_contains "$(cat "$STUB_LOG")" "daemon-reload"
  assert_not_contains "$(cat "$STUB_LOG")" "restart"
  assert_contains "$(cat "$FORGEJO_CONFIG_DIR/app.ini")" "custom = kept"
  userdel -r fjtest >/dev/null 2>&1 || true
}

installed_version_of() {
  "$1" --version | sed -n 's/.*version \([0-9.]*\)+.*/\1/p'
}

test_full_install_nginx_tls() {
  require_root
  use_test_paths
  make_release 14.0.1
  echo cert >"$T/fullchain.pem"
  echo key >"$T/private.key"
  capture real_install -d git.example.com --proxy nginx --tls-cert "$T/fullchain.pem" --tls-key "$T/private.key" --ufw
  assert_status 0
  local site
  site="$(cat "$NGINX_DIR/sites-available/forgejo.conf")"
  assert_contains "$site" "server_name git.example.com;"
  assert_contains "$site" "ssl_certificate     $T/fullchain.pem;"
  assert_contains "$site" "proxy_pass http://127.0.0.1:3000;"
  assert_ok test -L "$NGINX_DIR/sites-enabled/forgejo.conf"
  assert_file "$NGINX_DIR/snippets/forgejo-security-headers.conf"
  assert_contains "$(cat "$FORGEJO_CONFIG_DIR/app.ini")" "ROOT_URL = https://git.example.com/"
  assert_contains "$(cat "$FORGEJO_CONFIG_DIR/app.ini")" "HTTP_ADDR = 127.0.0.1"
  assert_contains "$(cat "$STUB_LOG")" "nginx -t"
  assert_contains "$(cat "$STUB_LOG")" "ufw allow OpenSSH"
  assert_contains "$(cat "$STUB_LOG")" "ufw allow 443/tcp"
  userdel -r fjtest >/dev/null 2>&1 || true
}

test_full_install_caddy() {
  require_root
  use_test_paths
  make_release 14.0.1
  capture real_install -d git.example.com --proxy caddy
  assert_status 0
  assert_contains "$(cat "$CADDY_SNIPPET")" "reverse_proxy 127.0.0.1:3000"
  assert_contains "$OUT" "import $CADDY_SNIPPET"
  userdel -r fjtest >/dev/null 2>&1 || true
}

test_full_install_stops_on_bad_signature() {
  require_root
  use_test_paths
  make_release 14.0.1
  export STUB_GPG_FPR="1234567890123456789012345678901234567890"
  capture real_install
  assert_status 1
  assert_contains "$OUT" "not signed by a trusted fingerprint"
  assert_no_file "$FORGEJO_BIN_PATH"
  assert_no_file "$FORGEJO_UNIT_DIR/forgejo.service"
  userdel -r fjtest >/dev/null 2>&1 || true
}

t "--help prints usage" test_help
t "unknown option is rejected" test_unknown_option
t "version is required and validated" test_requires_version
t "proxy requires a domain and a known type" test_proxy_requires_domain
t "TLS options are validated" test_tls_options_validated
t "database type is validated" test_db_type_validated
t "release key fingerprint is required" test_fingerprint_required
t "config file loads and flags override it" test_config_file_and_flag_precedence
t "database type aliases" test_db_aliases
t "ROOT_URL derivation" test_root_url
t "required package selection" test_required_packages
t "app.ini database settings" test_db_settings
t "SQL quoting and password generation" test_sql_quote_and_password
t "dry-run prints the plan and changes nothing" test_dry_run_changes_nothing
t "dry-run with PostgreSQL" test_dry_run_postgres
t "installer refuses to change an installed version, even with --force" test_dry_run_refuses_version_change
t "--force reinstalls only the same version" test_force_reinstalls_same_version
t "database password and collation are validated" test_db_values_validated
t "PostgreSQL role and database creation" test_postgres_provisioning_functions
t "PostgreSQL existing role and database kept" test_postgres_existing_objects_are_kept
t "service restarted only when it was already running" test_service_restart_only_when_running
t "full stubbed install, then idempotent re-run" test_full_install_is_idempotent
t "full stubbed install with nginx TLS and UFW" test_full_install_nginx_tls
t "full stubbed install with Caddy snippet" test_full_install_caddy
t "install stops before changes on untrusted signature" test_full_install_stops_on_bad_signature
finish
