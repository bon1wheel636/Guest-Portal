#!/usr/bin/env bash
# Guest Portal Proxmox installer bootstrap
# No git required on the Proxmox host.
#
# Run this from a clean root shell. Do not export BASH_ENV or ENV.
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh)"
#
# Pin a branch:
#   bash install.sh --branch main
#
# setup.sh sources scripts/lib/readout.sh. This bootstrap downloads
# setup.sh, the helper, and MANIFEST.md from the same ref, then checks
# each file's SHA-256 against that manifest before running setup.sh.
# A mismatch or a missing manifest entry aborts. Unverified remote code
# is not executed.

# Re-exec once with a minimal environment so BASH_ENV, imported functions,
# and an inherited PATH cannot run ahead of the checks below.
if [[ -z "${GP_INSTALLER_CLEAN:-}" ]]; then
  _gp_src="${BASH_SOURCE[0]:-}"
  if [[ -n "$_gp_src" && -f "$_gp_src" ]]; then
    case "$_gp_src" in
      /dev/fd/*|/proc/*/fd/*|/dev/stdin) ;;
      *)
        exec /usr/bin/env -i \
          PATH=/usr/sbin:/usr/bin:/sbin:/bin \
          HOME="${HOME:-/root}" \
          TERM="${TERM:-dumb}" \
          LANG="${LANG:-C.UTF-8}" \
          USER="${USER:-root}" \
          ${GUEST_PORTAL_REPO+GUEST_PORTAL_REPO="$GUEST_PORTAL_REPO"} \
          ${GUEST_PORTAL_BRANCH+GUEST_PORTAL_BRANCH="$GUEST_PORTAL_BRANCH"} \
          ${GUEST_PORTAL_RAW_BASE+GUEST_PORTAL_RAW_BASE="$GUEST_PORTAL_RAW_BASE"} \
          ${GUEST_PORTAL_INSTALL_TEST+GUEST_PORTAL_INSTALL_TEST="$GUEST_PORTAL_INSTALL_TEST"} \
          ${GUEST_PORTAL_TEST_DIR+GUEST_PORTAL_TEST_DIR="$GUEST_PORTAL_TEST_DIR"} \
          ${NO_COLOR+NO_COLOR="$NO_COLOR"} \
          GP_INSTALLER_CLEAN=1 \
          /bin/bash --noprofile --norc "$_gp_src" "$@"
        ;;
    esac
  fi
fi

unset BASH_ENV ENV
PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

set -euo pipefail

REPO="${GUEST_PORTAL_REPO:-bon1wheel636/guest-portal}"
BRANCH="${GUEST_PORTAL_BRANCH:-main}"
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
    echo "Refusing ${relpath}: SHA-256 does not match MANIFEST.md at ${RAW_BASE}" >&2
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
