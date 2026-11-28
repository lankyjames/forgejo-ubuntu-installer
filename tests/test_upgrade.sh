#!/usr/bin/env bash
# Tests for forgejo-upgrade.sh: argument parsing, version decisions, dry-run
# output, and (as root in the disposable container) stubbed upgrades.
set -euo pipefail
# shellcheck source=tests/lib/harness.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"

UPGRADE="$REPO_DIR/forgejo-upgrade.sh"

load_upgrade() {
  # shellcheck source=forgejo-upgrade.sh
  source "$UPGRADE"
}

# existing_install VERSION: a fake installed Forgejo in the sandbox.
existing_install() {
  use_test_paths
  make_fake_forgejo "$1" "$FORGEJO_BIN_PATH"
  mkdir -p "$FORGEJO_CONFIG_DIR" "$FORGEJO_WORK_DIR"
  echo "[server]" >"$FORGEJO_CONFIG_DIR/app.ini"
  export HEALTH_TIMEOUT=4
}

ensure_test_user() {
  id fjtest >/dev/null 2>&1 || useradd --system --user-group --no-create-home fjtest
}

test_help() {
  capture bash "$UPGRADE" --help
  assert_status 0
  assert_contains "$OUT" "Usage: sudo ./forgejo-upgrade.sh"
}

test_target_required() {
  existing_install 14.0.0
  capture bash "$UPGRADE" -n
  assert_status 1
  assert_contains "$OUT" "Give a target"
  capture bash "$UPGRADE" -n --latest --version 14.0.1
  assert_status 1
  assert_contains "$OUT" "either --version or --latest"
  capture bash "$UPGRADE" -n --version latest
  assert_status 1
  assert_contains "$OUT" "Invalid version"
  capture bash "$UPGRADE" -n --frobnicate
  assert_status 1
}

test_decide_action() {
  load_upgrade
  assert_eq "$(decide_action 14.0.0 14.0.1 0)" upgrade
  assert_ok decide_action 14.0.0 14.0.1 0
  assert_eq "$(decide_action 14.0.1 14.0.1 0 || true)" same
  assert_fails decide_action 14.0.1 14.0.1 0
  assert_ok decide_action 14.0.1 14.0.1 1
  assert_eq "$(decide_action 14.0.1 13.0.5 0 || true)" downgrade
  assert_fails decide_action 14.0.1 13.0.5 0
  assert_ok decide_action 14.0.1 13.0.5 1
  assert_fails decide_action "" 14.0.1 1
}

test_dump_path() {
  load_upgrade
  FORGEJO_BACKUP_DIR=/var/backups/forgejo
  [[ "$(dump_path 14.0.0)" =~ ^/var/backups/forgejo/forgejo-dump-14\.0\.0-[0-9]{8}-[0-9]{6}\.zip$ ]] ||
    fail "unexpected dump path $(dump_path 14.0.0)"
}

test_requires_existing_install() {
  use_test_paths
  capture bash "$UPGRADE" -n -v 14.0.1
  assert_status 1
  assert_contains "$OUT" "run forgejo-install.sh first"
}

test_dry_run_plan() {
  existing_install 14.0.0
  capture bash "$UPGRADE" --dry-run --version 14.0.1
  assert_status 0
  assert_contains "$OUT" "Plan: upgrade Forgejo 14.0.0 -> 14.0.1"
  assert_contains "$OUT" "[dry-run] would download /forgejo/forgejo/releases/download/v14.0.1/"
  assert_contains "$OUT" "[dry-run] systemctl stop forgejo"
  assert_contains "$OUT" "[dry-run] runuser -u fjtest -- env --chdir=$T/backups $T/bin/forgejo dump --config $T/etc/forgejo/app.ini"
  assert_contains "$OUT" "--type zip --file $T/backups/forgejo-dump-14.0.0-"
  assert_contains "$OUT" "[dry-run] install -m 0755 -o root -g root"
  assert_contains "$OUT" "[dry-run] systemctl start forgejo"
  assert_contains "$OUT" "[dry-run] would wait for http://127.0.0.1:3000/api/healthz"
  # Order: stop, then dump, then install, then start.
  local order
  order="$(grep -n -e 'systemctl stop' -e ' dump ' -e 'install -m 0755' -e 'systemctl start' <<<"$OUT" | cut -d: -f1 | tr '\n' ' ')"
  [[ "$(tr ' ' '\n' <<<"$order" | grep . | sort -n | tr '\n' ' ')" == "$order" ]] || fail "steps out of order: $order"
  assert_eq "$(cat "$STUB_LOG")" ""
  assert_no_file "$T/backups"
  assert_eq "$("$FORGEJO_BIN_PATH" --version | cut -d' ' -f3)" "14.0.0+gitea-1.22.0"
}

test_same_version_is_noop() {
  existing_install 14.0.1
  capture bash "$UPGRADE" -n -v 14.0.1
  assert_status 0
  assert_contains "$OUT" "already installed. Nothing to do"
  assert_not_contains "$OUT" "systemctl stop"
}

test_downgrade_refused() {
  existing_install 14.0.1
  capture bash "$UPGRADE" -n -v 13.0.0
  assert_status 1
  assert_contains "$OUT" "Refusing to downgrade"
  capture bash "$UPGRADE" -n -v 13.0.0 --force
  assert_status 0
  assert_contains "$OUT" "Plan: downgrade"
}

test_latest_uses_api() {
  existing_install 14.0.0
  echo '{"tag_name":"v14.0.2"}' >"$STUB_FIXTURES/latest.json"
  capture bash "$UPGRADE" -n --latest
  assert_status 0
  assert_contains "$OUT" "Latest stable release: 14.0.2"
  assert_contains "$OUT" "Plan: upgrade Forgejo 14.0.0 -> 14.0.2"
  assert_contains "$(cat "$STUB_LOG")" "curl https://codeberg.org/api/v1/repos/forgejo/forgejo/releases/latest"
}

test_latest_api_failure() {
  existing_install 14.0.0
  capture bash "$UPGRADE" -n --latest
  assert_status 1
  assert_contains "$OUT" "Could not determine the latest release"
}

test_real_upgrade() {
  require_root
  existing_install 14.0.0
  ensure_test_user
  make_release 14.0.1
  capture bash "$UPGRADE" -v 14.0.1
  assert_status 0
  assert_contains "$("$FORGEJO_BIN_PATH" --version)" "version 14.0.1+"
  local dump
  dump="$(ls "$FORGEJO_BACKUP_DIR"/forgejo-dump-14.0.0-*.zip)"
  assert_eq "$(cat "$dump")" "fake dump of 14.0.0"
  assert_eq "$(stat -c '%U %a' "$dump")" "fjtest 600"
  assert_eq "$(stat -c '%a' "$FORGEJO_BACKUP_DIR")" 700
  assert_contains "$("$FORGEJO_BACKUP_DIR/forgejo-14.0.0.bin" --version)" "version 14.0.0+"
  local log
  log="$(cat "$STUB_LOG")"
  assert_contains "$log" "systemctl stop forgejo"
  assert_contains "$log" "systemctl start forgejo"
  assert_contains "$log" "curl http://127.0.0.1:3000/api/healthz"
  assert_contains "$OUT" "Upgrade complete."
}

test_real_upgrade_health_failure() {
  require_root
  existing_install 14.0.0
  ensure_test_user
  make_release 14.0.1
  export STUB_HEALTH=fail
  capture bash "$UPGRADE" -v 14.0.1
  assert_status 1
  assert_contains "$OUT" "did not become healthy"
  assert_contains "$OUT" "Rollback guidance"
  assert_contains "$OUT" "install -m 0755 $FORGEJO_BACKUP_DIR/forgejo-14.0.0.bin $FORGEJO_BIN_PATH"
  assert_contains "$OUT" "Restoring only"
}

test_download_failure_keeps_service_running() {
  require_root
  existing_install 14.0.0
  ensure_test_user
  capture bash "$UPGRADE" -v 14.0.9
  assert_status 1
  assert_contains "$OUT" "Could not download Forgejo 14.0.9"
  assert_not_contains "$(cat "$STUB_LOG")" "systemctl stop"
  assert_contains "$("$FORGEJO_BIN_PATH" --version)" "version 14.0.0+"
}

test_bad_signature_keeps_service_running() {
  require_root
  existing_install 14.0.0
  ensure_test_user
  make_release 14.0.1
  export STUB_GPG_MODE=bad
  capture bash "$UPGRADE" -v 14.0.1
  assert_status 1
  assert_not_contains "$(cat "$STUB_LOG")" "systemctl stop"
  assert_contains "$("$FORGEJO_BIN_PATH" --version)" "version 14.0.0+"
}

test_major_version_warning() {
  existing_install 13.0.4
  capture bash "$UPGRADE" -n -v 14.0.1
  assert_status 0
  assert_contains "$OUT" "Major version change (13 -> 14)"
  existing_install 14.0.0
  capture bash "$UPGRADE" -n -v 14.0.1
  assert_status 0
  assert_not_contains "$OUT" "Major version change"
}

test_start_failure_prints_rollback() {
  require_root
  existing_install 14.0.0
  ensure_test_user
  make_release 14.0.1
  export STUB_FAIL_START=yes
  capture bash "$UPGRADE" -v 14.0.1
  assert_status 1
  assert_contains "$OUT" "Upgrade failed after the new binary was installed."
  assert_contains "$OUT" "Rollback guidance"
  [[ "$(grep -c 'Rollback guidance' <<<"$OUT")" == 1 ]] || fail "guidance printed more than once"
}

test_dump_failure_restarts_old_version() {
  require_root
  existing_install 14.0.0
  ensure_test_user
  make_release 14.0.1
  # A binary whose dump command fails.
  cat >"$FORGEJO_BIN_PATH" <<'SCRIPT'
#!/bin/sh
[ "$1" = "--version" ] && echo "Forgejo version 14.0.0+gitea-1.22.0" && exit 0
exit 3
SCRIPT
  capture bash "$UPGRADE" -v 14.0.1
  assert_status 1
  assert_contains "$OUT" "forgejo dump failed"
  assert_contains "$OUT" "starting the old version again"
  local log
  log="$(cat "$STUB_LOG")"
  assert_contains "$log" "systemctl stop forgejo"
  assert_contains "$log" "systemctl start forgejo"
  assert_contains "$("$FORGEJO_BIN_PATH" --version)" "version 14.0.0+"
}

t "--help prints usage" test_help
t "a target version is required and validated" test_target_required
t "upgrade/same/downgrade decisions" test_decide_action
t "dump file naming" test_dump_path
t "upgrade requires an existing install" test_requires_existing_install
t "dry-run prints ordered plan and changes nothing" test_dry_run_plan
t "same version is a no-op" test_same_version_is_noop
t "downgrade refused without --force" test_downgrade_refused
t "--latest queries the release API" test_latest_uses_api
t "--latest fails cleanly when the API is unreachable" test_latest_api_failure
t "stubbed upgrade with dump, binary copy and health check" test_real_upgrade
t "failed health check prints rollback guidance" test_real_upgrade_health_failure
t "download failure leaves the service untouched" test_download_failure_keeps_service_running
t "bad signature leaves the service untouched" test_bad_signature_keeps_service_running
t "major version change warns" test_major_version_warning
t "failed start after the swap prints rollback guidance" test_start_failure_prints_rollback
t "dump failure restarts the old version" test_dump_failure_restarts_old_version
finish
