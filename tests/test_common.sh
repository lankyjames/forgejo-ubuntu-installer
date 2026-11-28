#!/usr/bin/env bash
# Function-level tests for lib/forgejo-common.sh.
set -euo pipefail
# shellcheck source=tests/lib/harness.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/harness.sh"

load_lib() {
  LOG_PREFIX="test"
  # shellcheck source=lib/forgejo-common.sh
  source "$REPO_DIR/lib/forgejo-common.sh"
}

test_map_arch() {
  load_lib
  assert_eq "$(map_arch x86_64)" amd64
  assert_eq "$(map_arch amd64)" amd64
  assert_eq "$(map_arch aarch64)" arm64
  assert_fails map_arch armv7l
}

test_version_validation() {
  load_lib
  assert_ok is_valid_version 14.0.1
  assert_ok is_valid_version 9.10.123
  assert_fails is_valid_version v14.0.1
  assert_fails is_valid_version 14.0
  assert_fails is_valid_version "14.0.1; rm -rf /"
  assert_fails is_valid_version ""
}

test_port_and_name_validation() {
  load_lib
  assert_ok is_valid_port 3000
  assert_ok is_valid_port 65535
  assert_fails is_valid_port 0
  assert_fails is_valid_port 70000
  assert_fails is_valid_port 80a
  assert_ok is_valid_name git
  assert_ok is_valid_name forgejo_db
  assert_fails is_valid_name "Robert'); DROP"
  assert_fails is_valid_name Git
}

test_domain_validation() {
  load_lib
  assert_ok is_valid_domain git.example.com
  assert_ok is_valid_domain git-1.example.com
  assert_fails is_valid_domain localhost
  assert_fails is_valid_domain https://git.example.com
  assert_fails is_valid_domain "git.example.com/path"
  assert_fails is_valid_domain "-bad.example.com"
}

test_db_value_validation() {
  load_lib
  assert_ok is_valid_collation C.UTF-8
  assert_ok is_valid_collation en_US.UTF-8
  assert_fails is_valid_collation "C'; DROP"
  assert_fails is_valid_collation ""
  assert_ok is_valid_db_password ""
  assert_ok is_valid_db_password "it's \"fine\""
  # shellcheck disable=SC2016 # literal backtick
  assert_fails is_valid_db_password 'a`b'
  assert_fails is_valid_db_password $'a\nb'
  assert_eq "$(major_version 14.0.1)" 14
}

test_version_lt() {
  load_lib
  assert_ok version_lt 14.0.0 14.0.1
  assert_ok version_lt 9.0.3 10.0.0
  assert_ok version_lt 14.0.9 14.0.10
  assert_fails version_lt 14.0.1 14.0.1
  assert_fails version_lt 15.0.0 14.9.9
}

test_parse_forgejo_version() {
  load_lib
  assert_eq "$(parse_forgejo_version 'Forgejo version 14.0.1+gitea-1.22.0 built with GNU Make 4.4.1')" 14.0.1
  assert_eq "$(parse_forgejo_version 'Forgejo version v11.0.3 built with go1.23')" 11.0.3
  assert_fails parse_forgejo_version "command not found"
}

test_installed_version() {
  load_lib
  make_fake_forgejo 13.0.2 "$T/forgejo"
  assert_eq "$(installed_version "$T/forgejo")" 13.0.2
  assert_eq "$(installed_version "$T/missing")" ""
}

test_parse_latest_tag() {
  load_lib
  local json
  json='{
    "id": 101,
    "tag_name": "v14.0.2",
    "name": "v14.0.2",
    "prerelease": false
  }'
  assert_eq "$(parse_latest_tag "$json")" 14.0.2
  assert_fails parse_latest_tag '{"message":"not found"}'
  assert_fails parse_latest_tag '{"tag_name":"nightly"}'
}

test_fingerprint_helpers() {
  load_lib
  assert_eq "$(normalize_fpr 'aaaa bbbb cccc dddd eeee  ffff 0000 1111 2222 3333')" "$TEST_PRIMARY_FPR"
  assert_eq "$(normalize_fpr "0x$TEST_PRIMARY_FPR")" "$TEST_PRIMARY_FPR"
  assert_ok is_valid_fpr "$TEST_PRIMARY_FPR"
  assert_fails is_valid_fpr AAAABBBBCCCCDDDD
  assert_fails is_valid_fpr "${TEST_PRIMARY_FPR:0:39}Z"
}

gpg_status() {
  printf '%s\n' "[GNUPG:] NEWSIG" \
    "[GNUPG:] GOODSIG 1111222233334444 Releases" \
    "[GNUPG:] VALIDSIG $TEST_SUBKEY_FPR 2026-01-15 1768485295 0 4 0 22 10 00 $TEST_PRIMARY_FPR"
}

test_gpg_status_primary_match() {
  load_lib
  assert_eq "$(gpg_status_matches "$(gpg_status)" "$TEST_PRIMARY_FPR")" "$TEST_PRIMARY_FPR"
}

test_gpg_status_subkey_match_and_list() {
  load_lib
  local list="1234567890123456789012345678901234567890 ${TEST_SUBKEY_FPR,,}"
  assert_ok gpg_status_matches "$(gpg_status)" "$list"
}

test_gpg_status_untrusted_key() {
  load_lib
  assert_fails gpg_status_matches "$(gpg_status)" "1234567890123456789012345678901234567890"
  assert_fails gpg_status_matches "$(gpg_status)" ""
}

test_gpg_status_requires_goodsig() {
  load_lib
  local status
  status="[GNUPG:] VALIDSIG $TEST_SUBKEY_FPR 2026-01-15 1768485295 0 4 0 22 10 00 $TEST_PRIMARY_FPR"
  assert_fails gpg_status_matches "$status" "$TEST_PRIMARY_FPR"
  assert_fails gpg_status_matches "[GNUPG:] BADSIG 1111222233334444 Releases" "$TEST_PRIMARY_FPR"
}

test_gpg_status_rejects_revoked() {
  load_lib
  local status
  status="$(gpg_status)
[GNUPG:] REVKEYSIG 1111222233334444 Releases"
  assert_fails gpg_status_matches "$status" "$TEST_PRIMARY_FPR"
}

test_sha256_matches() {
  load_lib
  echo "payload" >"$T/file"
  (cd "$T" && sha256sum file >file.sha256)
  assert_ok sha256_matches "$T/file" "$T/file.sha256"
  echo "tampered" >"$T/file"
  assert_fails sha256_matches "$T/file" "$T/file.sha256"
  echo "not-a-hash  file" >"$T/bad.sha256"
  assert_fails sha256_matches "$T/file" "$T/bad.sha256"
}

test_release_path() {
  load_lib
  assert_eq "$(release_path 14.0.1 amd64)" "/forgejo/forgejo/releases/download/v14.0.1/forgejo-14.0.1-linux-amd64"
  assert_eq "$(release_path 14.0.1 arm64 .asc)" "/forgejo/forgejo/releases/download/v14.0.1/forgejo-14.0.1-linux-arm64.asc"
}

test_load_config() {
  load_lib
  cat >"$T/forgejo.env" <<'CFG'
# comment
FORGEJO_VERSION=14.0.1
FORGEJO_DOMAIN="git.example.com"   # trailing comment
FORGEJO_RELEASE_HOSTS='mirror-a.example.com mirror-b.example.com'
FORGEJO_HTTP_PORT=3001 # comment

FORGEJO_DB_PASSWORD=$(touch /tmp/should-not-exist)
CFG
  load_config "$T/forgejo.env"
  assert_eq "$FORGEJO_VERSION" 14.0.1
  assert_eq "$FORGEJO_DOMAIN" git.example.com
  assert_eq "$FORGEJO_RELEASE_HOSTS" "mirror-a.example.com mirror-b.example.com"
  assert_eq "$FORGEJO_HTTP_PORT" 3001
  # shellcheck disable=SC2016 # the literal text must survive unevaluated
  assert_eq "$FORGEJO_DB_PASSWORD" '$(touch /tmp/should-not-exist)'
  assert_no_file /tmp/should-not-exist
}

test_load_config_rejects_unknown_and_malformed() {
  load_lib
  echo "PATH=/tmp/evil" >"$T/a.env"
  capture load_config "$T/a.env"
  assert_status 1
  assert_contains "$OUT" "unknown setting 'PATH'"
  echo "export FORGEJO_VERSION=1.2.3" >"$T/b.env"
  capture load_config "$T/b.env"
  assert_status 1
  assert_contains "$OUT" "expected KEY=VALUE"
  capture load_config "$T/missing.env"
  assert_status 1
}

test_render_template() {
  load_lib
  printf 'server_name @DOMAIN@;\nproxy_pass http://127.0.0.1:@PORT@;\n' >"$T/tpl"
  local out
  out="$(render_template "$T/tpl" DOMAIN=git.example.com "PORT=3000")"
  assert_eq "$out" $'server_name git.example.com;\nproxy_pass http://127.0.0.1:3000;'
  out="$(render_template "$T/tpl" 'DOMAIN=a&b\1/c' PORT=1)"
  assert_contains "$out" 'server_name a&b\1/c;'
  capture render_template "$T/tpl" DOMAIN=x
  assert_status 1
  assert_contains "$OUT" "Unresolved placeholder @PORT@"
}

test_install_content() {
  load_lib
  local dest="$T/out/file.conf" owner
  owner="$(id -un):$(id -gn)"
  echo "one" | install_content "$dest" 0640 "$owner"
  assert_file "$dest"
  assert_eq "$(stat -c %a "$dest")" 640
  install_content "$dest" 0640 "$owner" <<<"one"
  assert_eq "$FILE_CHANGED" 0
  install_content "$dest" 0640 "$owner" <<<"two"
  assert_eq "$FILE_CHANGED" 1
  assert_eq "$(cat "$dest")" two
}

test_install_content_dry_run() {
  load_lib
  DRY_RUN=1
  local out
  out="$(install_content "$T/new.conf" 0644 root:root <<<"x" 2>&1)"
  assert_contains "$out" "[dry-run] would create $T/new.conf"
  assert_no_file "$T/new.conf"
}

test_run_dry_run() {
  load_lib
  DRY_RUN=1
  local out
  out="$(run touch "$T/created file")"
  assert_eq "$out" "[dry-run] touch $T/created\\ file"
  assert_no_file "$T/created file"
  DRY_RUN=0
  run touch "$T/real"
  assert_file "$T/real"
}

test_fetch_falls_back_to_mirror() {
  load_lib
  echo data >"$STUB_FIXTURES/asset.bin"
  export STUB_FAIL_HOSTS="primary.example.com"
  FORGEJO_RELEASE_HOSTS="primary.example.com mirror.example.com"
  fetch_release_asset /x/asset.bin "$T/asset.bin" 2>/dev/null
  assert_eq "$(cat "$T/asset.bin")" data
  assert_contains "$(cat "$STUB_LOG")" "curl https://primary.example.com/x/asset.bin"
  assert_contains "$(cat "$STUB_LOG")" "curl https://mirror.example.com/x/asset.bin"
}

test_fetch_fails_when_all_hosts_fail() {
  load_lib
  FORGEJO_RELEASE_HOSTS="a.example.com b.example.com"
  assert_fails fetch_release_asset /x/missing.bin "$T/missing.bin"
}

test_latest_version_from_api() {
  load_lib
  echo '{"tag_name":"v14.0.3","prerelease":false}' >"$STUB_FIXTURES/latest.json"
  assert_eq "$(latest_version 2>/dev/null)" 14.0.3
  assert_contains "$(cat "$STUB_LOG")" "/api/v1/repos/forgejo/forgejo/releases/latest"
}

test_download_release_verifies() {
  load_lib
  make_release 14.0.1 amd64
  FORGEJO_GPG_FINGERPRINTS="$TEST_PRIMARY_FPR"
  local bin
  bin="$(download_release 14.0.1 amd64 "$T" 2>"$T/log")"
  assert_eq "$bin" "$T/forgejo-14.0.1-linux-amd64"
  assert_ok test -x "$bin"
  assert_contains "$(cat "$T/log")" "SHA-256 checksum OK"
  assert_contains "$(cat "$T/log")" "Signature OK (primary key $TEST_PRIMARY_FPR)"
  # The key is imported into a temporary keyring, never the user's keyring.
  assert_contains "$(cat "$STUB_LOG")" "--homedir"
  assert_contains "$(cat "$STUB_LOG")" "--recv-keys $TEST_PRIMARY_FPR"
}

test_download_release_uses_key_file() {
  load_lib
  make_release 14.0.1 amd64
  echo key >"$T/release.asc"
  FORGEJO_GPG_FINGERPRINTS="$TEST_PRIMARY_FPR"
  FORGEJO_GPG_KEY_FILE="$T/release.asc"
  download_release 14.0.1 amd64 "$T" >/dev/null 2>&1
  assert_contains "$(cat "$STUB_LOG")" "--import $T/release.asc"
  assert_not_contains "$(cat "$STUB_LOG")" "--recv-keys"
}

test_download_release_checksum_mismatch() {
  load_lib
  make_release 14.0.1 amd64
  echo "0000000000000000000000000000000000000000000000000000000000000000  x" \
    >"$STUB_FIXTURES/forgejo-14.0.1-linux-amd64.sha256"
  FORGEJO_GPG_FINGERPRINTS="$TEST_PRIMARY_FPR"
  capture download_release 14.0.1 amd64 "$T"
  assert_status 1
  assert_contains "$OUT" "checksum mismatch"
}

test_download_release_untrusted_signer() {
  load_lib
  make_release 14.0.1 amd64
  export STUB_GPG_FPR="1234567890123456789012345678901234567890"
  FORGEJO_GPG_FINGERPRINTS="$TEST_PRIMARY_FPR"
  capture download_release 14.0.1 amd64 "$T"
  assert_status 1
  assert_contains "$OUT" "not signed by a trusted fingerprint"
}

test_download_release_bad_and_missing_key() {
  load_lib
  make_release 14.0.1 amd64
  FORGEJO_GPG_FINGERPRINTS="$TEST_PRIMARY_FPR"
  export STUB_GPG_MODE=bad
  capture download_release 14.0.1 amd64 "$T"
  assert_status 1
  export STUB_GPG_MODE=nokey
  capture download_release 14.0.1 amd64 "$T"
  assert_status 1
  export STUB_GPG_MODE=good STUB_GPG_IMPORT=fail
  capture download_release 14.0.1 amd64 "$T"
  assert_status 1
  assert_contains "$OUT" "Could not import the Forgejo release key"
}

test_validate_verification_settings() {
  load_lib
  FORGEJO_GPG_FINGERPRINTS=""
  capture validate_verification_settings
  assert_status 1
  assert_contains "$OUT" "FORGEJO_GPG_FINGERPRINTS is empty"
  FORGEJO_GPG_FINGERPRINTS="ABCDEF12"
  capture validate_verification_settings
  assert_status 1
  FORGEJO_GPG_FINGERPRINTS="$TEST_PRIMARY_FPR $TEST_SUBKEY_FPR"
  capture validate_verification_settings
  assert_status 0
  FORGEJO_GPG_FINGERPRINTS="" FORGEJO_VERIFY_SIGNATURE=no
  capture validate_verification_settings
  assert_status 0
  assert_contains "$OUT" "DISABLED"
}

# Uses a real gpg binary when one is available (for example in CI); the
# minimal test container has none, so the test is skipped there.
test_real_gpg_signature() {
  local real_gpg
  real_gpg="$(PATH="$ORIG_PATH" command -v gpg || true)"
  [[ -n "$real_gpg" ]] || skip "gpg not installed"
  load_lib
  mkdir -p "$T/realbin" "$T/signer"
  chmod 700 "$T/signer"
  ln -s "$real_gpg" "$T/realbin/gpg"
  PATH="$T/realbin:$PATH"
  gpg --homedir "$T/signer" --batch --passphrase '' \
    --quick-gen-key "Test Release Signing <release@example.invalid>" ed25519 sign never 2>/dev/null
  echo "binary" >"$T/forgejo"
  gpg --homedir "$T/signer" --batch --armor --detach-sign --output "$T/forgejo.asc" "$T/forgejo" 2>/dev/null
  gpg --homedir "$T/signer" --batch --armor --export >"$T/key.asc"
  local fpr
  fpr="$(gpg --homedir "$T/signer" --batch --with-colons --list-keys | awk -F: '/^fpr:/ {print $10; exit}')"
  FORGEJO_GPG_KEY_FILE="$T/key.asc"
  FORGEJO_GPG_FINGERPRINTS="$fpr"
  verify_signature "$T/forgejo" "$T/forgejo.asc" 2>/dev/null
  FORGEJO_GPG_FINGERPRINTS="1234567890123456789012345678901234567890"
  capture verify_signature "$T/forgejo" "$T/forgejo.asc"
  assert_status 1
  FORGEJO_GPG_FINGERPRINTS="$fpr"
  echo "tampered" >"$T/forgejo"
  capture verify_signature "$T/forgejo" "$T/forgejo.asc"
  assert_status 1
}

t "map_arch translates uname values" test_map_arch
t "version validation" test_version_validation
t "port and name validation" test_port_and_name_validation
t "domain validation" test_domain_validation
t "database value validation and major version" test_db_value_validation
t "version_lt ordering" test_version_lt
t "parse forgejo --version output" test_parse_forgejo_version
t "installed_version reads the binary" test_installed_version
t "parse latest release JSON" test_parse_latest_tag
t "fingerprint normalization and validation" test_fingerprint_helpers
t "gpg status: primary fingerprint match" test_gpg_status_primary_match
t "gpg status: subkey match from a list" test_gpg_status_subkey_match_and_list
t "gpg status: untrusted signer rejected" test_gpg_status_untrusted_key
t "gpg status: GOODSIG required" test_gpg_status_requires_goodsig
t "gpg status: revoked key rejected" test_gpg_status_rejects_revoked
t "sha256 checksum comparison" test_sha256_matches
t "release asset paths" test_release_path
t "config file parsing without evaluation" test_load_config
t "config file rejects unknown keys and bad lines" test_load_config_rejects_unknown_and_malformed
t "template rendering" test_render_template
t "install_content writes only on change" test_install_content
t "install_content honours dry-run" test_install_content_dry_run
t "run prints quoted commands in dry-run" test_run_dry_run
t "download falls back to the mirror" test_fetch_falls_back_to_mirror
t "download fails when all hosts fail" test_fetch_fails_when_all_hosts_fail
t "latest version from release API" test_latest_version_from_api
t "download_release verifies checksum and signature" test_download_release_verifies
t "download_release uses a local key file" test_download_release_uses_key_file
t "download_release rejects checksum mismatch" test_download_release_checksum_mismatch
t "download_release rejects untrusted signer" test_download_release_untrusted_signer
t "download_release rejects bad signature and key errors" test_download_release_bad_and_missing_key
t "verification settings validation" test_validate_verification_settings
t "real gpg signature round trip" test_real_gpg_signature
finish
