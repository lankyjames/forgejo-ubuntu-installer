#!/usr/bin/env bash
# shellcheck disable=SC2034 # variables are used by the test files that source this
# Minimal test harness: TAP-like output, assertions, and stubbed commands.
# Sourced by tests/test_*.sh.

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_DIR="$(cd "$TESTS_DIR/.." && pwd)"
ORIG_PATH="$PATH"
export PATH="$TESTS_DIR/stubs:$PATH"

TESTS_RUN=0
TESTS_FAILED=0
TESTS_SKIPPED=0

# Fresh scratch directory and stub state for every test.
new_sandbox() {
  T="$(mktemp -d)"
  chmod 755 "$T"
  export STUB_LOG="$T/stub.log"
  export STUB_FIXTURES="$T/fixtures"
  mkdir -p "$STUB_FIXTURES"
  : >"$STUB_LOG"
  unset STUB_FAIL_HOSTS STUB_GPG_MODE STUB_GPG_FPR STUB_HEALTH STUB_ACTIVE
}

# t NAME FUNCTION: run FUNCTION in a subshell with errexit enabled.
t() {
  local name="$1" out rc
  shift
  TESTS_RUN=$((TESTS_RUN + 1))
  new_sandbox
  out="$T/.test-output"
  set +e
  (
    set -euo pipefail
    "$@"
  ) >"$out" 2>&1
  rc=$?
  set -e
  if [[ $rc -eq 0 ]]; then
    printf 'ok %d - %s\n' "$TESTS_RUN" "$name"
  elif [[ $rc -eq 77 ]]; then
    TESTS_SKIPPED=$((TESTS_SKIPPED + 1))
    printf 'ok %d - %s # SKIP %s\n' "$TESTS_RUN" "$name" "$(tail -n 1 "$out")"
  else
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf 'not ok %d - %s\n' "$TESTS_RUN" "$name"
    sed 's/^/#   /' "$out"
  fi
  rm -rf "$T"
}

skip() {
  echo "$*"
  exit 77
}

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# capture CMD...: run CMD, keep combined output in OUT and status in STATUS.
capture() {
  set +e
  OUT="$("$@" 2>&1)"
  STATUS=$?
  set -e
}

assert_eq() { [[ "$1" == "$2" ]] || fail "expected '$2', got '$1' ${3:-}"; }
assert_ok() { "$@" || fail "command failed: $*"; }
assert_fails() {
  if ("$@") >/dev/null 2>&1; then
    fail "command unexpectedly succeeded: $*"
  fi
}
assert_contains() { [[ "$1" == *"$2"* ]] || fail "output does not contain '$2'. Output was:
$1"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || fail "output unexpectedly contains '$2'"; }
assert_file() { [[ -f "$1" ]] || fail "missing file: $1"; }
assert_no_file() { [[ ! -e "$1" ]] || fail "file should not exist: $1"; }
assert_status() { [[ "$STATUS" == "$1" ]] || fail "expected exit status $1, got $STATUS. Output was:
$OUT"; }

require_root() {
  [[ "$(id -u)" -eq 0 ]] || skip "needs root (runs in the disposable test container)"
  # Start every root test without a leftover service account.
  userdel -r fjtest >/dev/null 2>&1 || userdel fjtest >/dev/null 2>&1 || true
  groupdel fjtest >/dev/null 2>&1 || true
}

# make_release VERSION [ARCH]: fake release assets for the curl stub.
make_release() {
  local v="$1" arch="${2:-$(uname -m | sed 's/x86_64/amd64/;s/aarch64/arm64/')}" f
  f="$STUB_FIXTURES/forgejo-${v}-linux-${arch}"
  make_fake_forgejo "$v" "$f"
  (cd "$STUB_FIXTURES" && sha256sum "forgejo-${v}-linux-${arch}" >"forgejo-${v}-linux-${arch}.sha256")
  echo "fake signature" >"$f.asc"
}

# make_fake_forgejo VERSION PATH: a shell script that behaves like the
# forgejo binary for --version and dump.
make_fake_forgejo() {
  local v="$1" path="$2"
  mkdir -p "$(dirname "$path")"
  cat >"$path" <<SCRIPT
#!/bin/sh
case "\$1" in
  --version) echo "Forgejo version ${v}+gitea-1.22.0 built with GNU Make 4.4.1, go1.23.4 : bindata, sqlite" ;;
  dump)
    shift
    while [ \$# -gt 0 ]; do
      [ "\$1" = "--file" ] && out="\$2"
      shift
    done
    echo "fake dump of ${v}" >"\$out"
    ;;
  *) exit 0 ;;
esac
SCRIPT
  chmod 755 "$path"
}

# Trusted fingerprints used by the gpg stub.
TEST_PRIMARY_FPR="AAAABBBBCCCCDDDDEEEEFFFF0000111122223333"
TEST_SUBKEY_FPR="9999888877776666555544443333222211110000"

# use_test_paths: point every install path into the sandbox.
use_test_paths() {
  export FORGEJO_BIN_PATH="$T/bin/forgejo"
  export FORGEJO_WORK_DIR="$T/var/lib/forgejo"
  export FORGEJO_CONFIG_DIR="$T/etc/forgejo"
  export FORGEJO_BACKUP_DIR="$T/backups"
  export FORGEJO_UNIT_DIR="$T/systemd"
  export FORGEJO_HOME="$T/svc/fjtest"
  export FORGEJO_USER="fjtest"
  export FORGEJO_GROUP="fjtest"
  export NGINX_DIR="$T/nginx"
  export CADDY_SNIPPET="$T/caddy/forgejo.caddy"
  export FORGEJO_GPG_FINGERPRINTS="$TEST_PRIMARY_FPR"
  mkdir -p "$T/bin"
}

finish() {
  printf '# %s: %d run, %d failed, %d skipped\n' \
    "$(basename "$0")" "$TESTS_RUN" "$TESTS_FAILED" "$TESTS_SKIPPED"
  printf 'RESULT %d %d %d\n' "$TESTS_RUN" "$TESTS_FAILED" "$TESTS_SKIPPED" >>"${RESULTS_FILE:-/dev/null}"
  [[ $TESTS_FAILED -eq 0 ]]
}
