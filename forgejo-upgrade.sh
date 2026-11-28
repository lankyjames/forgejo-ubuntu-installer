#!/usr/bin/env bash
# forgejo-upgrade.sh - upgrade a binary Forgejo installation on Ubuntu.
#
# Order of operations: resolve the target version, download and verify it
# while the service is still running, stop the service, take a `forgejo dump`
# backup, keep a copy of the old binary, install the new one, start the
# service, and run a health check. Prints rollback steps on failure.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_PREFIX="forgejo-upgrade"
# shellcheck source=lib/forgejo-common.sh
source "$SCRIPT_DIR/lib/forgejo-common.sh"

USE_LATEST=0
FORCE=0
HEALTH_CHECK=1
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-60}"
WORK_TMP=""
SERVICE_STOPPED=0
BINARY_SWAPPED=0
CURRENT_VERSION=""
DUMP_FILE=""
OLD_BINARY_COPY=""
ROLLBACK_PRINTED=0

usage() {
  cat <<'EOF'
Usage: sudo ./forgejo-upgrade.sh (--version X.Y.Z | --latest) [options]

Upgrade a binary Forgejo installation. The new release is downloaded and
GPG-verified before the service is stopped. A `forgejo dump` backup and a copy
of the old binary are kept in the backup directory.

Options:
  -c, --config FILE        Read KEY=VALUE settings (see config/forgejo.env.example)
  -v, --version X.Y.Z      Target version (recommended: pin a version)
      --latest             Use the newest stable release reported by the
                           release host API
      --backup-dir DIR     Where dumps and old binaries go
                           (default /var/backups/forgejo)
      --gpg-fingerprint F  Trusted release key fingerprint (repeatable)
      --gpg-key-file FILE  Use a release key you downloaded and checked
      --no-health-check    Do not poll /api/healthz after starting
      --insecure-skip-verify
                           Skip GPG verification (testing only)
      --force              Allow reinstalling the same version or a downgrade
  -n, --dry-run            Print the plan; change nothing
  -h, --help               Show this help

Examples:
  sudo ./forgejo-upgrade.sh --config /root/forgejo.env --version 14.0.2 --dry-run
  sudo ./forgejo-upgrade.sh --config /root/forgejo.env --latest
EOF
}

parse_args() {
  local fprs=() opt i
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
      --latest) USE_LATEST=1 ;;
      --backup-dir)
        FORGEJO_BACKUP_DIR="${2:?--backup-dir needs a value}"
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
      --no-health-check) HEALTH_CHECK=0 ;;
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
  return 0
}

validate_settings() {
  if [[ "$USE_LATEST" == "1" && -n "$FORGEJO_VERSION" ]]; then
    die "Use either --version or --latest, not both."
  fi
  if [[ "$USE_LATEST" == "0" ]]; then
    [[ -n "$FORGEJO_VERSION" ]] || die "Give a target with --version X.Y.Z or --latest."
    is_valid_version "$FORGEJO_VERSION" || die "Invalid version: $FORGEJO_VERSION"
  fi
  is_valid_name "$FORGEJO_USER" || die "Invalid user name: $FORGEJO_USER"
  is_valid_port "$FORGEJO_HTTP_PORT" || die "Invalid port: $FORGEJO_HTTP_PORT"
  validate_verification_settings
}

# decide_action CURRENT TARGET FORCE: print upgrade, same, or downgrade.
# Exit status 1 means the action is refused without --force.
decide_action() {
  local current="$1" target="$2" force="$3"
  if [[ -z "$current" ]]; then
    echo "install"
    return 1
  fi
  if [[ "$current" == "$target" ]]; then
    echo "same"
    [[ "$force" == "1" ]]
    return
  fi
  if version_lt "$target" "$current"; then
    echo "downgrade"
    [[ "$force" == "1" ]]
    return
  fi
  echo "upgrade"
}

dump_path() {
  printf '%s/forgejo-dump-%s-%s.zip\n' "$FORGEJO_BACKUP_DIR" "$1" "$(date +%Y%m%d-%H%M%S)"
}

backup_instance() {
  DUMP_FILE="$(dump_path "${CURRENT_VERSION:-unknown}")"
  OLD_BINARY_COPY="$FORGEJO_BACKUP_DIR/forgejo-${CURRENT_VERSION:-unknown}.bin"
  if is_dry_run; then
    printf '[dry-run] would ensure %s exists (owner %s, mode 0700)\n' "$FORGEJO_BACKUP_DIR" "$FORGEJO_USER"
  else
    install -d -m 0700 -o "$FORGEJO_USER" -g "$FORGEJO_GROUP" "$FORGEJO_BACKUP_DIR"
  fi
  log "Creating forgejo dump: $DUMP_FILE"
  run runuser -u "$FORGEJO_USER" -- env --chdir="$FORGEJO_BACKUP_DIR" "$FORGEJO_BIN_PATH" dump \
    --config "$FORGEJO_CONFIG_DIR/app.ini" --work-path "$FORGEJO_WORK_DIR" \
    --tempdir "$FORGEJO_BACKUP_DIR" --type zip --file "$DUMP_FILE" ||
    die "forgejo dump failed; the binary was not changed."
  if ! is_dry_run; then
    [[ -s "$DUMP_FILE" ]] || die "Backup failed: $DUMP_FILE is missing or empty."
    chmod 0600 "$DUMP_FILE"
  fi
  run cp -p "$FORGEJO_BIN_PATH" "$OLD_BINARY_COPY"
}

health_check() {
  local url="http://127.0.0.1:${FORGEJO_HTTP_PORT}/api/healthz" waited=0
  [[ "$HEALTH_CHECK" == "1" ]] || return 0
  if is_dry_run; then
    printf '[dry-run] would wait for %s (up to %ss)\n' "$url" "$HEALTH_TIMEOUT"
    return 0
  fi
  while ((waited < HEALTH_TIMEOUT)); do
    if systemctl is-active --quiet "$FORGEJO_SERVICE" &&
      curl --fail --silent --max-time 5 --output /dev/null "$url"; then
      log "Health check passed: $url"
      return 0
    fi
    sleep 2
    waited=$((waited + 2))
  done
  return 1
}

print_rollback_guidance() {
  ROLLBACK_PRINTED=1
  cat >&2 <<EOF

Rollback guidance (see docs/upgrade-and-rollback.md):
  Forgejo migrates the database when the new version starts. Restoring only
  the old binary is NOT enough once a migration has run; restore the dump too.

  1. systemctl stop $FORGEJO_SERVICE
  2. install -m 0755 ${OLD_BINARY_COPY:-<backup>/forgejo-<old>.bin} $FORGEJO_BIN_PATH
  3. Restore the database and data from ${DUMP_FILE:-<backup>/forgejo-dump-*.zip}
     (unzip it in an empty directory and follow the restore steps in the docs).
  4. systemctl start $FORGEJO_SERVICE
EOF
}

on_exit() {
  local rc=$?
  if [[ $rc -ne 0 && "$SERVICE_STOPPED" == "1" && "$BINARY_SWAPPED" == "0" ]] && ! is_dry_run; then
    warn "Upgrade aborted before the binary was replaced; starting the old version again."
    systemctl start "$FORGEJO_SERVICE" || warn "Could not start $FORGEJO_SERVICE."
  fi
  # Any failure after the binary swap (for example a failed start) gets the
  # same rollback guidance as a failed health check.
  if [[ $rc -ne 0 && "$BINARY_SWAPPED" == "1" && "$ROLLBACK_PRINTED" == "0" ]]; then
    warn "Upgrade failed after the new binary was installed."
    print_rollback_guidance
  fi
  if [[ -n "$WORK_TMP" && -d "$WORK_TMP" ]]; then
    rm -rf "$WORK_TMP"
  fi
  exit "$rc"
}

main() {
  local target action arch new_bin
  parse_args "$@"
  validate_settings
  need_root
  is_dry_run && log "Dry run: no changes will be made."
  [[ -x "$FORGEJO_BIN_PATH" ]] || die "No Forgejo binary at $FORGEJO_BIN_PATH; run forgejo-install.sh first."
  [[ -f "$FORGEJO_CONFIG_DIR/app.ini" ]] || die "No $FORGEJO_CONFIG_DIR/app.ini found."

  WORK_TMP="$(mktemp -d)"
  trap on_exit EXIT

  CURRENT_VERSION="$(installed_version "$FORGEJO_BIN_PATH")"
  [[ -n "$CURRENT_VERSION" ]] || die "Could not read the installed version from $FORGEJO_BIN_PATH --version."

  if [[ "$USE_LATEST" == "1" ]]; then
    target="$(latest_version)" || die "Could not determine the latest release; use --version."
    log "Latest stable release: $target"
  else
    target="$FORGEJO_VERSION"
  fi

  if ! action="$(decide_action "$CURRENT_VERSION" "$target" "$FORCE")"; then
    case "$action" in
      same)
        log "Forgejo $CURRENT_VERSION is already installed. Nothing to do (use --force to reinstall)."
        exit 0
        ;;
      downgrade) die "Refusing to downgrade $CURRENT_VERSION -> $target: database migrations are not reversible. Restore a dump instead, or use --force if you know it is safe." ;;
      *) die "Unexpected state ($action)." ;;
    esac
  fi
  log "Plan: $action Forgejo $CURRENT_VERSION -> $target"
  if [[ "$(major_version "$CURRENT_VERSION")" != "$(major_version "$target")" ]]; then
    warn "Major version change ($(major_version "$CURRENT_VERSION") -> $(major_version "$target")). Read the release notes of every major version in between for breaking changes before continuing."
  fi

  arch="$(detect_arch)"
  if is_dry_run; then
    printf '[dry-run] would download %s and verify it\n' "$(release_path "$target" "$arch")"
    new_bin="$WORK_TMP/forgejo-${target}-linux-${arch}"
  else
    new_bin="$(download_release "$target" "$arch" "$WORK_TMP")" || exit 1
  fi

  run systemctl stop "$FORGEJO_SERVICE"
  SERVICE_STOPPED=1
  backup_instance

  log "Installing Forgejo $target to $FORGEJO_BIN_PATH"
  run install -m 0755 -o root -g root "$new_bin" "$FORGEJO_BIN_PATH"
  BINARY_SWAPPED=1

  run systemctl start "$FORGEJO_SERVICE"
  if ! health_check; then
    warn "Forgejo did not become healthy within ${HEALTH_TIMEOUT}s. Check: journalctl -u $FORGEJO_SERVICE -n 200"
    print_rollback_guidance
    exit 1
  fi
  if ! is_dry_run; then
    log "Now running: $(installed_version "$FORGEJO_BIN_PATH")"
  fi
  log "Upgrade complete. Backup: $DUMP_FILE"
  log "Keep the dump until you have confirmed the new version works."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
