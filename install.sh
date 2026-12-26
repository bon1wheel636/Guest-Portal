#!/usr/bin/env bash
# Guest Portal Proxmox installer bootstrap
# No git required on the Proxmox host.
#
# Run this from a clean root shell. Do not export BASH_ENV or ENV.
#
#   curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh -o /root/guest-portal-install.sh && env -i bash /root/guest-portal-install.sh
#
# Tagged release:
#   curl -fsSLO https://raw.githubusercontent.com/bon1wheel636/guest-portal/v1.5.0/install.sh
#   echo "<sha256>  install.sh" | sha256sum -c -
#   bash install.sh
#
# Pin a branch:
#   bash install.sh --branch main
#
# setup.sh sources scripts/lib/readout.sh. This bootstrap downloads
# setup.sh, the helper, and MANIFEST.md from the same ref, then checks
# each file's SHA-256 against that manifest before running setup.sh.
# A mismatch or a missing manifest entry aborts. Unverified remote code
# is not executed.

# Drop inherited markers before anything else. A caller-supplied
# GP_INSTALLER_CLEAN or GP_INSTALL_COPY is not proof of a clean re-exec.
_gp_nonce_in="${GP_INSTALL_NONCE-}"
_gp_dir_in="${GP_INSTALL_DIR-}"
_gp_copy_in="${GP_INSTALL_COPY-}"
_gp_funcs_in="$(declare -F)"
unset GP_INSTALLER_CLEAN GP_INSTALL_COPY GP_INSTALL_NONCE GP_INSTALL_DIR

gp_owned_mode() {
  local path="$1" want_mode="$2" want_type="$3"
  local uid mode
  [[ -e "$path" && ! -L "$path" ]] || return 1
  if [[ "$want_type" == dir ]]; then
    [[ -d "$path" ]] || return 1
  else
    [[ -f "$path" ]] || return 1
  fi
  uid="$(/usr/bin/stat -c '%u' -- "$path")" || return 1
  mode="$(/usr/bin/stat -c '%a' -- "$path")" || return 1
  [[ "$uid" == "$(/usr/bin/id -u)" && "$mode" == "$want_mode" ]]
}

gp_env_allows_clean() {
  local name
  [[ -z "${BASH_ENV:-}" && -z "${ENV:-}" ]] || return 1
  [[ -z "$_gp_funcs_in" ]] || return 1
  while IFS= read -r name; do
    case "$name" in
      PATH|HOME|TERM|LANG|USER|PWD|SHLVL|_|OLDPWD|SHELLOPTS|BASHOPTS) ;;
      GP_INSTALL_NONCE|GP_INSTALL_DIR|GP_INSTALL_COPY) ;;
      GUEST_PORTAL_REPO|GUEST_PORTAL_BRANCH|GUEST_PORTAL_RAW_BASE) ;;
      GUEST_PORTAL_INSTALL_TEST|GUEST_PORTAL_TEST_DIR|NO_COLOR) ;;
      HTTPS_PROXY|HTTP_PROXY|NO_PROXY|https_proxy|http_proxy|no_proxy) ;;
      *) return 1 ;;
    esac
  done < <(compgen -e)
}

# The clean re-exec is accepted only when this process can verify the nonce
# directory created by the parent. A matching directory is still refused when
# the environment is not the one env -i passed through.
gp_verify_clean_reexec() {
  local nonce_file nonce_got
  gp_env_allows_clean || return 1
  [[ "$_gp_dir_in" =~ ^/tmp/guest-portal-install\.[A-Za-z0-9]{8}$ ]] || return 1
  gp_owned_mode "$_gp_dir_in" 700 dir || return 1
  nonce_file="${_gp_dir_in}/nonce"
  gp_owned_mode "$nonce_file" 600 file || return 1
  nonce_got="$(<"$nonce_file")"
  nonce_got="${nonce_got//$'\n'/}"
  [[ "$nonce_got" =~ ^[0-9a-f]{32}$ ]] || return 1
  # The re-exec does not put the nonce on argv. The child reads it from the
  # 0600 file. An inherited GP_INSTALL_NONCE is accepted only when it matches.
  if [[ -n "$_gp_nonce_in" && "$nonce_got" != "$_gp_nonce_in" ]]; then
    return 1
  fi
  if [[ -n "$_gp_copy_in" ]]; then
    [[ "$_gp_copy_in" == "${_gp_dir_in}/install.sh" ]] || return 1
    gp_owned_mode "$_gp_copy_in" 700 file || return 1
  fi
}

gp_new_install_nonce() {
  _gp_dir="$(/usr/bin/mktemp -d /tmp/guest-portal-install.XXXXXXXX)"
  /bin/chmod 700 "$_gp_dir"
  local nonce
  nonce="$(/usr/bin/od -An -N16 -tx1 /dev/urandom)"
  nonce="${nonce//[[:space:]]/}"
  printf '%s\n' "$nonce" > "${_gp_dir}/nonce"
  /bin/chmod 600 "${_gp_dir}/nonce"
}

_gp_verified=0
if gp_verify_clean_reexec; then
  _gp_verified=1
  # Remove only the temp copy and nonce directory this installer created.
  if [[ -n "$_gp_copy_in" && "$_gp_copy_in" == "${_gp_dir_in}/install.sh" ]]; then
    /bin/rm -f -- "$_gp_copy_in"
  fi
  /bin/rm -f -- "${_gp_dir_in}/nonce"
  /bin/rmdir -- "$_gp_dir_in" 2>/dev/null || true
fi
unset _gp_nonce_in _gp_copy_in
if [[ "$_gp_verified" -eq 1 ]]; then
  unset _gp_dir_in
fi

# Re-exec once with a minimal environment so BASH_ENV, imported functions,
# and an inherited PATH cannot run ahead of the checks below.
# bash -c "$(curl ...)" has no script file, so copy the -c text and re-exec that.
if [[ "$_gp_verified" -ne 1 && -n "${BASH_EXECUTION_STRING:-}" ]]; then
  gp_new_install_nonce
  _gp_copy="${_gp_dir}/install.sh"
  printf '%s\n' "$BASH_EXECUTION_STRING" > "$_gp_copy"
  /bin/chmod 700 "$_gp_copy"
  _gp_env=(
    PATH=/usr/sbin:/usr/bin:/sbin:/bin
    HOME="${HOME:-/root}"
    TERM="${TERM:-dumb}"
    LANG="${LANG:-C.UTF-8}"
    USER="${USER:-root}"
    GP_INSTALL_DIR="$_gp_dir"
    GP_INSTALL_COPY="$_gp_copy"
  )
  [[ -n "${GUEST_PORTAL_REPO+x}" ]] && _gp_env+=("GUEST_PORTAL_REPO=${GUEST_PORTAL_REPO}")
  [[ -n "${GUEST_PORTAL_BRANCH+x}" ]] && _gp_env+=("GUEST_PORTAL_BRANCH=${GUEST_PORTAL_BRANCH}")
  [[ -n "${GUEST_PORTAL_RAW_BASE+x}" ]] && _gp_env+=("GUEST_PORTAL_RAW_BASE=${GUEST_PORTAL_RAW_BASE}")
  [[ -n "${GUEST_PORTAL_INSTALL_TEST+x}" ]] && _gp_env+=("GUEST_PORTAL_INSTALL_TEST=${GUEST_PORTAL_INSTALL_TEST}")
  [[ -n "${GUEST_PORTAL_TEST_DIR+x}" ]] && _gp_env+=("GUEST_PORTAL_TEST_DIR=${GUEST_PORTAL_TEST_DIR}")
  [[ -n "${NO_COLOR+x}" ]] && _gp_env+=("NO_COLOR=${NO_COLOR}")
  _gp_proxy_re='^[][A-Za-z0-9._:/@%,+-]+$'
  for _gp_proxy in HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy; do
    if [[ -n "${!_gp_proxy+x}" ]]; then
      _gp_proxy_val="${!_gp_proxy}"
      if [[ "$_gp_proxy_val" != *[$'\001'-$'\037'$'\177']* ]] \
        && [[ "$_gp_proxy_val" =~ $_gp_proxy_re ]]; then
        _gp_env+=("${_gp_proxy}=${_gp_proxy_val}")
      fi
    fi
  done
  exec /usr/bin/env -i "${_gp_env[@]}" /bin/bash --noprofile --norc "$_gp_copy" "$@"
fi

if [[ "$_gp_verified" -ne 1 ]]; then
  _gp_src="${BASH_SOURCE[0]:-}"
  if [[ -n "$_gp_src" && -f "$_gp_src" ]]; then
    case "$_gp_src" in
      /dev/fd/*|/proc/*/fd/*|/dev/stdin) ;;
      *)
        gp_new_install_nonce
        _gp_env=(
          PATH=/usr/sbin:/usr/bin:/sbin:/bin
          HOME="${HOME:-/root}"
          TERM="${TERM:-dumb}"
          LANG="${LANG:-C.UTF-8}"
          USER="${USER:-root}"
          GP_INSTALL_DIR="$_gp_dir"
        )
        [[ -n "${GUEST_PORTAL_REPO+x}" ]] && _gp_env+=("GUEST_PORTAL_REPO=${GUEST_PORTAL_REPO}")
        [[ -n "${GUEST_PORTAL_BRANCH+x}" ]] && _gp_env+=("GUEST_PORTAL_BRANCH=${GUEST_PORTAL_BRANCH}")
        [[ -n "${GUEST_PORTAL_RAW_BASE+x}" ]] && _gp_env+=("GUEST_PORTAL_RAW_BASE=${GUEST_PORTAL_RAW_BASE}")
        [[ -n "${GUEST_PORTAL_INSTALL_TEST+x}" ]] && _gp_env+=("GUEST_PORTAL_INSTALL_TEST=${GUEST_PORTAL_INSTALL_TEST}")
        [[ -n "${GUEST_PORTAL_TEST_DIR+x}" ]] && _gp_env+=("GUEST_PORTAL_TEST_DIR=${GUEST_PORTAL_TEST_DIR}")
        [[ -n "${NO_COLOR+x}" ]] && _gp_env+=("NO_COLOR=${NO_COLOR}")
        # Brackets are literal here. A backslash-escaped ] ends the class in bash.
        _gp_proxy_re='^[][A-Za-z0-9._:/@%,+-]+$'
        for _gp_proxy in HTTPS_PROXY HTTP_PROXY NO_PROXY https_proxy http_proxy no_proxy; do
          if [[ -n "${!_gp_proxy+x}" ]]; then
            _gp_proxy_val="${!_gp_proxy}"
            if [[ "$_gp_proxy_val" != *[$'\001'-$'\037'$'\177']* ]] \
              && [[ "$_gp_proxy_val" =~ $_gp_proxy_re ]]; then
              _gp_env+=("${_gp_proxy}=${_gp_proxy_val}")
            fi
          fi
        done
        exec /usr/bin/env -i "${_gp_env[@]}" /bin/bash --noprofile --norc "$_gp_src" "$@"
        ;;
    esac
  fi
fi

unset BASH_ENV ENV
PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

set -euo pipefail

REPO="${GUEST_PORTAL_REPO:-bon1wheel636/guest-portal}"
BRANCH="${GUEST_PORTAL_BRANCH:-v1.5.0}"
RAW_BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}"
BRANCH_FLAG=0

if [[ "${1:-}" == "--branch" && -n "${2:-}" ]]; then
  BRANCH="$2"
  BRANCH_FLAG=1
  RAW_BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}"
  shift 2
fi

# An override is for tests only. Production always uses the GitHub HTTPS base.
# --branch and the override cannot be combined: the override replaces the base.
if [[ -n "${GUEST_PORTAL_RAW_BASE:-}" ]]; then
  if [[ "${GUEST_PORTAL_INSTALL_TEST:-}" != "1" ]]; then
    echo "Refusing GUEST_PORTAL_RAW_BASE. The bootstrap downloads only from https://raw.githubusercontent.com." >&2
    exit 1
  fi
  if [[ "$BRANCH_FLAG" == "1" || -n "${GUEST_PORTAL_BRANCH:-}" ]]; then
    echo "Refusing GUEST_PORTAL_RAW_BASE together with --branch or GUEST_PORTAL_BRANCH." >&2
    exit 1
  fi
  case "${GUEST_PORTAL_RAW_BASE}" in
    https://raw.githubusercontent.com|https://raw.githubusercontent.com/*) ;;
    *)
      echo "Refusing GUEST_PORTAL_RAW_BASE: only https://raw.githubusercontent.com is allowed." >&2
      exit 1
      ;;
  esac
  RAW_BASE="${GUEST_PORTAL_RAW_BASE}"
fi

if [[ -n "${GUEST_PORTAL_TEST_DIR:-}" && "${GUEST_PORTAL_INSTALL_TEST:-}" != "1" ]]; then
  echo "Refusing GUEST_PORTAL_TEST_DIR without GUEST_PORTAL_INSTALL_TEST=1." >&2
  exit 1
fi

if [[ ! -x /usr/bin/curl && ! -x /bin/curl ]]; then
  echo "Error: curl is required on the Proxmox host." >&2
  exit 1
fi

gp_curl() {
  if [[ -x /usr/bin/curl ]]; then
    /usr/bin/curl "$@"
  else
    /bin/curl "$@"
  fi
}

# SHA-256 of one file, first field only. Absolute tool path, compared in bash.
gp_sha256() {
  local out=""
  out="$(/usr/bin/sha256sum -- "$1")"
  printf '%s' "${out%% *}"
}

# Read one path's hash from MANIFEST.md without awk.
manifest_sha256() {
  local manifest="$1"
  local relpath="$2"
  local line="" rest="" hash=""
  local prefix="| \`${relpath}\` |"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$prefix"* ]]; then
      rest="${line##*| \`}"
      hash="${rest%%\`*}"
      printf '%s' "$hash"
      return 0
    fi
  done < "$manifest"
  return 0
}

verify_download() {
  local file="$1"
  local relpath="$2"
  local manifest="$3"
  local expect="" got=""
  expect="$(manifest_sha256 "$manifest" "$relpath")"
  got="$(gp_sha256 "$file")"
  if [[ -z "$expect" ]]; then
    echo "Refusing ${relpath}: missing from MANIFEST.md at ${RAW_BASE}" >&2
    exit 1
  fi
  if [[ "$got" != "$expect" ]]; then
    if [[ "$relpath" == "setup.sh" ]]; then
      echo "Error: setup.sh SHA-256 does not match MANIFEST.md. Refusing to run it." >&2
    else
      echo "Refusing ${relpath}: SHA-256 does not match MANIFEST.md at ${RAW_BASE}" >&2
    fi
    exit 1
  fi
}

WORKDIR="$(/usr/bin/mktemp -d)"
cleanup() {
  /bin/rm -rf "$WORKDIR"
}
trap cleanup EXIT

/bin/mkdir -p "${WORKDIR}/scripts/lib"

if [[ -n "${GUEST_PORTAL_TEST_DIR:-}" ]]; then
  # Local files for the readout tests. Still hashed against that tree's manifest.
  RAW_BASE="test-dir"
  /bin/cp -- "${GUEST_PORTAL_TEST_DIR}/MANIFEST.md" "${WORKDIR}/MANIFEST.md"
  /bin/cp -- "${GUEST_PORTAL_TEST_DIR}/setup.sh" "${WORKDIR}/setup.sh"
  /bin/cp -- "${GUEST_PORTAL_TEST_DIR}/scripts/lib/readout.sh" "${WORKDIR}/scripts/lib/readout.sh"
else
  gp_curl -fsSL "${RAW_BASE}/MANIFEST.md" -o "${WORKDIR}/MANIFEST.md"
  gp_curl -fsSL "${RAW_BASE}/setup.sh" -o "${WORKDIR}/setup.sh"
  gp_curl -fsSL "${RAW_BASE}/scripts/lib/readout.sh" -o "${WORKDIR}/scripts/lib/readout.sh"
fi

verify_download "${WORKDIR}/setup.sh" "setup.sh" "${WORKDIR}/MANIFEST.md"
verify_download "${WORKDIR}/scripts/lib/readout.sh" "scripts/lib/readout.sh" "${WORKDIR}/MANIFEST.md"

# Hash again immediately before bash runs the downloaded script.
verify_download "${WORKDIR}/setup.sh" "setup.sh" "${WORKDIR}/MANIFEST.md"
verify_download "${WORKDIR}/scripts/lib/readout.sh" "scripts/lib/readout.sh" "${WORKDIR}/MANIFEST.md"

/bin/bash "${WORKDIR}/setup.sh" "$@"
