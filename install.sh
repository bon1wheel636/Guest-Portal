#!/usr/bin/env bash
# Guest Portal Proxmox installer bootstrap
# No git required on the Proxmox host.
#
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/bon1wheel636/guest-portal/main/install.sh)"
#
# Pin a branch or fork:
#   GUEST_PORTAL_BRANCH=main bash -c "$(curl -fsSL .../install.sh)"
#
# setup.sh sources scripts/lib/readout.sh. This bootstrap downloads
# setup.sh, the helper, and MANIFEST.md from the same ref, then checks
# each file's SHA-256 against that manifest before running setup.sh.
# A mismatch or a missing manifest entry aborts. Unverified remote code
# is not executed.

set -euo pipefail

REPO="${GUEST_PORTAL_REPO:-bon1wheel636/guest-portal}"
BRANCH="${GUEST_PORTAL_BRANCH:-main}"
RAW_BASE="${GUEST_PORTAL_RAW_BASE:-https://raw.githubusercontent.com/${REPO}/${BRANCH}}"

if [[ "${1:-}" == "--branch" && -n "${2:-}" ]]; then
  BRANCH="$2"
  RAW_BASE="${GUEST_PORTAL_RAW_BASE:-https://raw.githubusercontent.com/${REPO}/${BRANCH}}"
  shift 2
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "Error: curl is required on the Proxmox host." >&2
  exit 1
fi

manifest_sha256() {
  local manifest="$1"
  local relpath="$2"
  awk -F'`' -v path="$relpath" '$2 == path { print $4; exit }' "$manifest"
}

verify_download() {
  local file="$1"
  local relpath="$2"
  local manifest="$3"
  local expect="" got=""
  expect="$(manifest_sha256 "$manifest" "$relpath")"
  got="$(sha256sum "$file" | awk 'NR==1 { print $1 }')"
  if [[ -z "$expect" ]]; then
    echo "Refusing ${relpath}: missing from MANIFEST.md at ${RAW_BASE}" >&2
    exit 1
  fi
  if [[ "$got" != "$expect" ]]; then
    echo "Refusing ${relpath}: SHA-256 does not match MANIFEST.md at ${RAW_BASE}" >&2
    exit 1
  fi
}

WORKDIR="$(mktemp -d)"
cleanup() {
  rm -rf "$WORKDIR"
}
trap cleanup EXIT

mkdir -p "${WORKDIR}/scripts/lib"
curl -fsSL "${RAW_BASE}/MANIFEST.md" -o "${WORKDIR}/MANIFEST.md"
curl -fsSL "${RAW_BASE}/setup.sh" -o "${WORKDIR}/setup.sh"
curl -fsSL "${RAW_BASE}/scripts/lib/readout.sh" -o "${WORKDIR}/scripts/lib/readout.sh"

verify_download "${WORKDIR}/setup.sh" "setup.sh" "${WORKDIR}/MANIFEST.md"
verify_download "${WORKDIR}/scripts/lib/readout.sh" "scripts/lib/readout.sh" "${WORKDIR}/MANIFEST.md"

bash "${WORKDIR}/setup.sh" "$@"
