#!/usr/bin/env bash
# Shared helpers for forgejo-install.sh and forgejo-upgrade.sh.
#
# This file is sourced, not executed. It defines functions and default
# settings only; it performs no actions when sourced.

# ---------------------------------------------------------------------------
# Defaults. Every value can be overridden by the environment, by a config
# file passed with --config, or by command-line flags (in that order).
# ---------------------------------------------------------------------------
: "${FORGEJO_VERSION:=}"
: "${FORGEJO_USER:=git}"
: "${FORGEJO_GROUP:=git}"
: "${FORGEJO_HOME:=/home/git}"
: "${FORGEJO_BIN_PATH:=/usr/local/bin/forgejo}"
: "${FORGEJO_WORK_DIR:=/var/lib/forgejo}"
: "${FORGEJO_CONFIG_DIR:=/etc/forgejo}"
: "${FORGEJO_BACKUP_DIR:=/var/backups/forgejo}"
: "${FORGEJO_SERVICE:=forgejo}"
: "${FORGEJO_UNIT_DIR:=/etc/systemd/system}"
: "${FORGEJO_HTTP_PORT:=3000}"
: "${FORGEJO_DOMAIN:=}"
: "${FORGEJO_RELEASE_HOSTS:=codeberg.org code.forgejo.org}"
: "${FORGEJO_RELEASE_REPO:=forgejo/forgejo}"
: "${FORGEJO_GPG_FINGERPRINTS:=}"
: "${FORGEJO_GPG_KEY_FILE:=}"
: "${FORGEJO_GPG_KEY_URL:=}"
: "${FORGEJO_GPG_KEYSERVER:=hkps://keys.openpgp.org}"
: "${FORGEJO_VERIFY_SIGNATURE:=yes}"
: "${FORGEJO_DB_TYPE:=sqlite3}"
: "${FORGEJO_DB_HOST:=127.0.0.1:5432}"
: "${FORGEJO_DB_NAME:=forgejo}"
: "${FORGEJO_DB_USER:=forgejo}"
: "${FORGEJO_DB_PASSWORD:=}"
: "${FORGEJO_DB_COLLATION:=C.UTF-8}"
: "${FORGEJO_PROXY:=none}"
: "${FORGEJO_TLS_CERT:=}"
: "${FORGEJO_TLS_KEY:=}"
: "${FORGEJO_SETUP_UFW:=no}"
: "${FORGEJO_CURL_RETRIES:=3}"
: "${FORGEJO_CURL_CONNECT_TIMEOUT:=10}"

DRY_RUN="${DRY_RUN:-0}"
LOG_PREFIX="${LOG_PREFIX:-forgejo}"

# Config keys accepted from a --config file. Anything else is rejected.
FORGEJO_CONFIG_KEYS=(
  FORGEJO_VERSION FORGEJO_USER FORGEJO_GROUP FORGEJO_HOME FORGEJO_BIN_PATH
  FORGEJO_WORK_DIR FORGEJO_CONFIG_DIR FORGEJO_BACKUP_DIR FORGEJO_SERVICE
  FORGEJO_UNIT_DIR FORGEJO_HTTP_PORT FORGEJO_DOMAIN FORGEJO_RELEASE_HOSTS
  FORGEJO_RELEASE_REPO FORGEJO_GPG_FINGERPRINTS FORGEJO_GPG_KEY_FILE
  FORGEJO_GPG_KEY_URL FORGEJO_GPG_KEYSERVER FORGEJO_VERIFY_SIGNATURE
  FORGEJO_DB_TYPE FORGEJO_DB_HOST FORGEJO_DB_NAME FORGEJO_DB_USER
  FORGEJO_DB_PASSWORD FORGEJO_DB_COLLATION FORGEJO_PROXY FORGEJO_TLS_CERT
  FORGEJO_TLS_KEY FORGEJO_SETUP_UFW FORGEJO_CURL_RETRIES
  FORGEJO_CURL_CONNECT_TIMEOUT
)

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
log() { printf '[%s] %s\n' "$LOG_PREFIX" "$*" >&2; }
warn() { printf '[%s] WARNING: %s\n' "$LOG_PREFIX" "$*" >&2; }
die() {
  printf '[%s] ERROR: %s\n' "$LOG_PREFIX" "$*" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# Command execution with --dry-run support
# ---------------------------------------------------------------------------

# run CMD [ARGS...]: execute, or print the command when DRY_RUN=1.
run() {
  if [[ "$DRY_RUN" == "1" ]]; then
    local quoted
    printf -v quoted '%q ' "$@"
    printf '[dry-run] %s\n' "${quoted% }"
    return 0
  fi
  "$@"
}

is_dry_run() { [[ "$DRY_RUN" == "1" ]]; }

need_root() {
  if is_dry_run; then
    return 0
  fi
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || die "Run as root (for example with sudo), or use --dry-run."
}

require_cmd() {
  local c
  for c in "$@"; do
    command -v "$c" >/dev/null 2>&1 || die "Missing required command: $c"
  done
}

# ---------------------------------------------------------------------------
# Validation helpers (pure functions)
# ---------------------------------------------------------------------------

# map_arch UNAME_M: translate `uname -m` output to a Forgejo release arch.
map_arch() {
  case "$1" in
    x86_64 | amd64) echo "amd64" ;;
    aarch64 | arm64) echo "arm64" ;;
    *) return 1 ;;
  esac
}

detect_arch() {
  local m
  m="$(uname -m)"
  map_arch "$m" || die "Unsupported CPU architecture: $m"
}

# is_valid_version VERSION: a release number such as 14.0.1.
is_valid_version() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

is_valid_port() {
  [[ "$1" =~ ^[0-9]+$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535))
}

# is_valid_domain NAME: a DNS name such as git.example.com (no scheme, no path).
is_valid_domain() {
  [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$ ]]
}

is_valid_name() {
  [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]
}

# is_valid_collation NAME: a collation name such as C.UTF-8 or en_US.UTF-8.
is_valid_collation() {
  [[ "$1" =~ ^[A-Za-z0-9_.@-]{1,64}$ ]]
}

# is_valid_db_password VALUE: empty (generate one) or free of backticks and
# control characters, which would break Forgejo's backtick ini quoting.
is_valid_db_password() {
  [[ "$1" != *'`'* && ! "$1" =~ [[:cntrl:]] ]]
}

# major_version X.Y.Z: print X.
major_version() { printf '%s\n' "${1%%.*}"; }

# version_lt A B: true when version A sorts strictly before version B.
version_lt() {
  [[ "$1" != "$2" ]] && [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" == "$1" ]]
}

# parse_forgejo_version TEXT: extract X.Y.Z from `forgejo --version` output.
# Example input: "Forgejo version 14.0.1+gitea-1.22.0 built with GNU Make ..."
parse_forgejo_version() {
  local text="$1"
  if [[ "$text" =~ [Vv]ersion[[:space:]]+v?([0-9]+\.[0-9]+\.[0-9]+) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# installed_version BIN: print the installed Forgejo version, or nothing.
installed_version() {
  local bin="$1" out
  [[ -x "$bin" ]] || return 0
  out="$("$bin" --version 2>/dev/null || true)"
  parse_forgejo_version "$out" || true
}

# parse_latest_tag JSON: extract the version from a Forgejo API release
# object ({"tag_name":"v14.0.1", ...}). Prints 14.0.1.
parse_latest_tag() {
  local json="$1" tag
  tag="$(printf '%s' "$json" | tr -d '\n' | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p')"
  is_valid_version "$tag" || return 1
  printf '%s\n' "$tag"
}

# normalize_fpr TEXT: uppercase hex with spaces and a 0x prefix removed.
normalize_fpr() {
  local f="${1// /}"
  f="${f#0x}"
  f="${f#0X}"
  printf '%s\n' "${f^^}"
}

# is_valid_fpr FPR: a full 40-hex (v4) or 64-hex (v5) fingerprint.
is_valid_fpr() {
  local f
  f="$(normalize_fpr "$1")"
  [[ "$f" =~ ^[0-9A-F]{40}$ || "$f" =~ ^[0-9A-F]{64}$ ]]
}

# gpg_status_matches STATUS FPRS: true when the gpg --status-fd output
# contains a good signature whose signing key or primary key fingerprint is
# one of the space-separated trusted fingerprints, and no revoked-key status.
gpg_status_matches() {
  local status="$1" fprs="$2" line sig_fpr primary_fpr want
  local -a fields
  grep -q '^\[GNUPG:\] GOODSIG ' <<<"$status" || return 1
  if grep -q '^\[GNUPG:\] REVKEYSIG ' <<<"$status"; then
    return 1
  fi
  while IFS= read -r line; do
    [[ "$line" == "[GNUPG:] VALIDSIG "* ]] || continue
    read -r -a fields <<<"$line"
    sig_fpr="$(normalize_fpr "${fields[2]:-}")"
    primary_fpr="$(normalize_fpr "${fields[11]:-${fields[2]:-}}")"
    for want in $fprs; do
      want="$(normalize_fpr "$want")"
      if [[ "$want" == "$sig_fpr" || "$want" == "$primary_fpr" ]]; then
        printf '%s\n' "$primary_fpr"
        return 0
      fi
    done
  done <<<"$status"
  return 1
}

# sha256_matches FILE CHECKSUM_FILE: compare the first field of a
# "<hash>  <name>" checksum file with the SHA-256 of FILE.
sha256_matches() {
  local file="$1" sumfile="$2" expected actual
  expected="$(awk 'NR==1 {print tolower($1)}' "$sumfile")"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || return 1
  actual="$(sha256sum "$file" | awk '{print $1}')"
  [[ "$expected" == "$actual" ]]
}

# release_path VERSION ARCH [SUFFIX]: path of a release asset on a host.
release_path() {
  local version="$1" arch="$2" suffix="${3:-}"
  printf '/%s/releases/download/v%s/forgejo-%s-linux-%s%s\n' \
    "$FORGEJO_RELEASE_REPO" "$version" "$version" "$arch" "$suffix"
}

# ---------------------------------------------------------------------------
# Config file loading (KEY=VALUE, no shell evaluation)
# ---------------------------------------------------------------------------

is_config_key() {
  local k
  for k in "${FORGEJO_CONFIG_KEYS[@]}"; do
    [[ "$k" == "$1" ]] && return 0
  done
  return 1
}

# load_config FILE: read KEY=VALUE lines. Values may be wrapped in single or
# double quotes. Nothing is evaluated by the shell; unknown keys are fatal.
load_config() {
  local file="$1" line key value n=0
  [[ -r "$file" ]] || die "Config file not readable: $file"
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    if [[ ! "$line" =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)=(.*)$ ]]; then
      die "$file:$n: expected KEY=VALUE"
    fi
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    is_config_key "$key" || die "$file:$n: unknown setting '$key'"
    if [[ "$value" =~ ^\"(.*)\"[[:space:]]*(#.*)?$ ]]; then
      value="${BASH_REMATCH[1]}"
    elif [[ "$value" =~ ^\'(.*)\'[[:space:]]*(#.*)?$ ]]; then
      value="${BASH_REMATCH[1]}"
    else
      value="${value%%[[:space:]]#*}"
      value="${value%"${value##*[![:space:]]}"}"
    fi
    printf -v "$key" '%s' "$value"
  done <"$file"
}

# ---------------------------------------------------------------------------
# Templates and files
# ---------------------------------------------------------------------------

# render_template FILE [KEY=VALUE...]: replace @KEY@ placeholders and print
# the result. Fails if any @UPPER_CASE@ placeholder is left unresolved.
render_template() {
  local file="$1" content pair key value
  shift
  [[ -r "$file" ]] || die "Template not found: $file"
  content="$(<"$file")"
  for pair in "$@"; do
    key="${pair%%=*}"
    value="${pair#*=}"
    # Quoted replacement: bash 5.2 would otherwise expand "&" to the match.
    content="${content//@"$key"@/"$value"}"
  done
  if [[ "$content" =~ @[A-Z][A-Z0-9_]*@ ]]; then
    warn "Unresolved placeholder ${BASH_REMATCH[0]} in $file"
    return 1
  fi
  printf '%s\n' "$content"
}

# install_content DEST MODE OWNER:GROUP < CONTENT
# Write stdin to DEST only when it differs. Sets FILE_CHANGED=1 or 0.
# shellcheck disable=SC2034 # FILE_CHANGED is read by the calling scripts
FILE_CHANGED=0
# shellcheck disable=SC2034
install_content() {
  local dest="$1" mode="$2" owner="$3" tmp
  tmp="$(mktemp)"
  cat >"$tmp"
  if [[ -f "$dest" ]] && cmp -s "$tmp" "$dest"; then
    FILE_CHANGED=0
    rm -f "$tmp"
    log "Unchanged: $dest"
    return 0
  fi
  FILE_CHANGED=1
  if is_dry_run; then
    if [[ -f "$dest" ]]; then
      printf '[dry-run] would update %s (mode %s, owner %s)\n' "$dest" "$mode" "$owner"
    else
      printf '[dry-run] would create %s (mode %s, owner %s)\n' "$dest" "$mode" "$owner"
    fi
    rm -f "$tmp"
    return 0
  fi
  install -D -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$tmp" "$dest"
  rm -f "$tmp"
  log "Wrote: $dest"
}

# write_rendered DEST MODE OWNER:GROUP TEMPLATE [KEY=VALUE...]
# Render TEMPLATE and install it with install_content (no pipeline, so
# FILE_CHANGED is visible to the caller).
write_rendered() {
  local dest="$1" mode="$2" owner="$3" tpl="$4" content
  shift 4
  content="$(render_template "$tpl" "$@")" || die "Could not render $tpl"
  install_content "$dest" "$mode" "$owner" <<<"$content"
}

# ---------------------------------------------------------------------------
# Downloads (all network access goes through fetch)
# ---------------------------------------------------------------------------

# fetch URL OUT: HTTPS-only download with retries.
fetch() {
  local url="$1" out="$2"
  curl --fail --silent --show-error --location \
    --proto '=https' --tlsv1.2 \
    --retry "$FORGEJO_CURL_RETRIES" --retry-delay 2 \
    --connect-timeout "$FORGEJO_CURL_CONNECT_TIMEOUT" \
    --output "$out" "$url"
}

# fetch_release_asset PATH OUT: try each host in FORGEJO_RELEASE_HOSTS.
fetch_release_asset() {
  local path="$1" out="$2" host
  for host in $FORGEJO_RELEASE_HOSTS; do
    log "Downloading https://${host}${path}"
    if fetch "https://${host}${path}" "$out"; then
      return 0
    fi
    warn "Download from ${host} failed."
  done
  return 1
}

# latest_version: ask the release host API for the newest stable release.
latest_version() {
  local host tmp json v
  tmp="$(mktemp)"
  for host in $FORGEJO_RELEASE_HOSTS; do
    if fetch "https://${host}/api/v1/repos/${FORGEJO_RELEASE_REPO}/releases/latest" "$tmp"; then
      json="$(<"$tmp")"
      if v="$(parse_latest_tag "$json")"; then
        rm -f "$tmp"
        printf '%s\n' "$v"
        return 0
      fi
    fi
    warn "Could not read the latest release from ${host}."
  done
  rm -f "$tmp"
  return 1
}

# ---------------------------------------------------------------------------
# Signature verification
# ---------------------------------------------------------------------------

# import_release_key GNUPGHOME: import the Forgejo release key into an
# isolated keyring from a local file, an HTTPS URL, or a keyserver.
import_release_key() {
  local home="$1" keyfile fpr
  if [[ -n "$FORGEJO_GPG_KEY_FILE" ]]; then
    log "Importing release key from file: $FORGEJO_GPG_KEY_FILE"
    gpg --homedir "$home" --batch --quiet --import "$FORGEJO_GPG_KEY_FILE"
  elif [[ -n "$FORGEJO_GPG_KEY_URL" ]]; then
    keyfile="$home/release-key.asc"
    log "Importing release key from: $FORGEJO_GPG_KEY_URL"
    fetch "$FORGEJO_GPG_KEY_URL" "$keyfile"
    gpg --homedir "$home" --batch --quiet --import "$keyfile"
  else
    for fpr in $FORGEJO_GPG_FINGERPRINTS; do
      log "Fetching release key $(normalize_fpr "$fpr") from $FORGEJO_GPG_KEYSERVER"
      gpg --homedir "$home" --batch --quiet \
        --keyserver "$FORGEJO_GPG_KEYSERVER" --recv-keys "$(normalize_fpr "$fpr")"
    done
  fi
}

# verify_signature FILE SIGFILE: verify a detached signature against the
# trusted fingerprints in FORGEJO_GPG_FINGERPRINTS using a temporary keyring.
verify_signature() {
  local file="$1" sig="$2" home status matched rc=0
  home="$(mktemp -d)"
  chmod 700 "$home"
  if ! import_release_key "$home"; then
    rm -rf "$home"
    die "Could not import the Forgejo release key. See docs/gpg-verification.md."
  fi
  status="$(gpg --homedir "$home" --batch --status-fd 1 --verify "$sig" "$file" 2>/dev/null)" || rc=$?
  rm -rf "$home"
  if matched="$(gpg_status_matches "$status" "$FORGEJO_GPG_FINGERPRINTS")"; then
    log "Signature OK (primary key ${matched})."
    return 0
  fi
  die "Signature verification failed (gpg exit ${rc}). The release is not signed by a trusted fingerprint. Check FORGEJO_GPG_FINGERPRINTS against the fingerprint published by the Forgejo project."
}

# validate_verification_settings: fail early on missing fingerprints.
validate_verification_settings() {
  local fpr
  if [[ "$FORGEJO_VERIFY_SIGNATURE" != "yes" ]]; then
    warn "Signature verification is DISABLED. Only do this for testing."
    return 0
  fi
  [[ -n "$FORGEJO_GPG_FINGERPRINTS" ]] ||
    die "FORGEJO_GPG_FINGERPRINTS is empty. Copy the release signing key fingerprint from the Forgejo project's download page, check it, and set it (see docs/gpg-verification.md)."
  for fpr in $FORGEJO_GPG_FINGERPRINTS; do
    is_valid_fpr "$fpr" || die "Not a full key fingerprint: $fpr"
  done
}

# download_release VERSION ARCH DESTDIR: download, verify, and print the path
# to the verified binary.
download_release() {
  local version="$1" arch="$2" dir="$3" bin
  bin="$dir/forgejo-${version}-linux-${arch}"
  fetch_release_asset "$(release_path "$version" "$arch")" "$bin" ||
    die "Could not download Forgejo ${version} from any host (${FORGEJO_RELEASE_HOSTS})."
  if fetch_release_asset "$(release_path "$version" "$arch" .sha256)" "$bin.sha256"; then
    sha256_matches "$bin" "$bin.sha256" || die "SHA-256 checksum mismatch for $bin"
    log "SHA-256 checksum OK."
  else
    warn "No .sha256 file found; relying on the signature only."
  fi
  if [[ "$FORGEJO_VERIFY_SIGNATURE" == "yes" ]]; then
    fetch_release_asset "$(release_path "$version" "$arch" .asc)" "$bin.asc" ||
      die "Could not download the release signature."
    verify_signature "$bin" "$bin.asc"
  fi
  chmod 0755 "$bin"
  printf '%s\n' "$bin"
}
